// Master Orchestrator: SequentialAgent coordinating proofread -> parallel(summary, intent) -> chrono date pass.
import assert from "node:assert/strict";
import { fileURLToPath } from "node:url";
import { BaseAgent, SequentialAgent, ParallelAgent, Runner, createEvent, createEventActions } from "@google/adk";
import type { Event, InvocationContext } from "@google/adk";
import { nextAttempt, classifyError, sleep, sessionService, proofreader, liveSummarizer, intentClassifier } from "./agents";
import { buildProofreadPrompt, parseProofread } from "./transcriber";
import { applyCorrections, cleanJsonString, resolvePlanDates } from "../utils/server-utils";
import { isMeekerSelfKnowledgeQuery } from "../utils/meeker-knowledge";
import { getMemoryService } from "../services/memory";
import { emitAdkEvent } from "../services/adk-events";

export type Stage = "proof" | "summary" | "plan";

const STAGE_OF: Record<string, Stage> = {
  proofreader: "proof",
  correction_applier: "proof",
  live_summarizer: "summary",
  intent_classifier: "plan",
  plan_resolver: "plan",
};

class Step extends BaseAgent {
  constructor(name: string, private readonly step: (state: Record<string, any>) => Record<string, unknown>) {
    super({ name });
  }
  protected async *runAsyncImpl(context: InvocationContext): AsyncGenerator<Event, void, void> {
    const stateDelta = this.step(context.session.state);
    if (!Object.keys(stateDelta).length) return;
    Object.assign(context.session.state, stateDelta);
    yield createEvent({ author: this.name, actions: createEventActions({ stateDelta }) });
  }
  protected async *runLiveImpl(): AsyncGenerator<Event, void, void> {
    throw new Error(`${this.name} has no live mode`);
  }
}

const correctionApplier = () => new Step("correction_applier", (s) => {
  if (s.proofRaw == null) return {};
  const text = String(s.rawText ?? "");
  const { corrections, words } = parseProofread(String(s.proofRaw), buildProofreadPrompt(text));
  const corrected = applyCorrections(text, words, corrections).text;
  return { corrected, proof: { text, corrected, corrections, words } };
});

export const DEFAULT_ORCHESTRATOR_TIMEOUT_MS = Number(process.env.ORCHESTRATOR_TIMEOUT_MS) || 55_000;

export function safeParsePlanJson(raw: unknown): { parsed: Record<string, any>; parseError?: string } {
  if (raw && typeof raw === "object" && !Array.isArray(raw)) {
    return { parsed: raw as Record<string, any> };
  }
  const text = typeof raw === "string" ? cleanJsonString(raw) : "";
  if (!text) {
    return { parsed: { ideasSummary: "", calendarEvents: [], tasks: [], searchQueries: [] } };
  }
  try {
    const parsed = JSON.parse(text);
    if (parsed && typeof parsed === "object" && !Array.isArray(parsed)) {
      return { parsed };
    }
    return {
      parsed: { ideasSummary: "", calendarEvents: [], tasks: [], searchQueries: [] },
      parseError: "Planner returned a non-object JSON payload; recovered safely.",
    };
  } catch (err: any) {
    return {
      parsed: { ideasSummary: "", calendarEvents: [], tasks: [], searchQueries: [] },
      parseError: `Planner returned malformed JSON (${String(err?.message || "parse error").slice(0, 80)}); recovered safely.`,
    };
  }
}

export async function withTimeout<T>(promise: Promise<T>, timeoutMs: number, label: string): Promise<T> {
  if (!Number.isFinite(timeoutMs) || timeoutMs <= 0) return promise;
  let timer: ReturnType<typeof setTimeout> | undefined;
  try {
    return await Promise.race([
      promise,
      new Promise<never>((_, reject) => {
        timer = setTimeout(() => reject(new Error(`${label} timed out after ${timeoutMs}ms`)), timeoutMs);
      }),
    ]);
  } finally {
    if (timer) clearTimeout(timer);
  }
}

import type { InfographicOrientation, RequestedArtifactKind } from "../types";

export interface DetectedDeliverableMeta {
  artifact: RequestedArtifactKind;
  slideCount?: number;
  infographicOrientation?: InfographicOrientation;
  audience?: string;
  instructions?: string;
}

const SLIDES_INTENT_RX = /\b(google\s+slides?|slide\s+deck|slides?\s+deck|presentation\s+deck|powerpoint|keynote\s+deck|\d{1,2}\s*[- ]?slides?\b|create\s+(?:a|an|me\s+a)?\s*(?:\d{1,2}\s*[- ]?slide\s+)?(?:google\s+)?(?:slide|presentation))/i;
const SHEET_INTENT_RX = /\b(google\s+sheets?|spreadsheet|make\s+(?:a|me\s+a)?\s*sheet\b|create\s+(?:a|me\s+a)?\s*(?:google\s+)?sheet\b)/i;
const INFOGRAPHIC_INTENT_RX = /\b(infographic|visual\s+poster|one[- ]?page\s+(?:visual|poster|infographic))\b/i;
const VIDEO_INTENT_RX = /\b(video\s+overview|explainer\s+video|cinematic\s+video|video\s+brief(?:ing)?|turn\s+(?:this|it|that)\s+into\s+a\s+video|(?:create|make|generate|render|produce)\s+(?:a|an|me\s+a|me\s+an)?\s*(?:short\s+|cinematic\s+|explainer\s+|vertical\s+|portrait\s+|landscape\s+|widescreen\s+)?video\b)/i;
const WHITEPAPER_INTENT_RX = /\b(white\s*paper|deep\s+research|formal\s+research\s+paper|full\s+research\s+report|(?:thorough|comprehensive|full|deep|detailed)\s+research(?:\s+(?:document|paper|report|analysis|study|briefing))?|illustrated\s+(?:research\s+)?report)\b/i;

const FILLER_AUDIENCE_RX = /^(?:hey|hi|hello|um|uh|so|well|like|ok|okay|please|and|the|a|an|to|for|of|that|this|it|going|forward|me|us|you)$/i;

export function sanitizeAudience(raw?: string | null): string | undefined {
  if (!raw) return undefined;
  const cleaned = raw
    .replace(/\s+\band\s+(?:we|it|make|keep|remain|should|include)\b.*$/i, "")
    .replace(/^[\s,.:;!?-]+|[\s,.:;!?-]+$/g, "")
    .trim()
    .slice(0, 80);
  if (cleaned.length < 3) return undefined;
  if (FILLER_AUDIENCE_RX.test(cleaned)) return undefined;
  // Reject fragments that are just a greeting followed by filler ("hey i'd like...")
  if (/^(?:hey|hi|hello)\b/i.test(cleaned)) return undefined;
  return cleaned;
}

export function detectDeliverableMetadata(text: string): DetectedDeliverableMeta | null {
  const combined = text.trim();
  if (!combined) return null;

  let artifact: RequestedArtifactKind | null = null;
  if (SLIDES_INTENT_RX.test(combined)) artifact = "slides";
  else if (INFOGRAPHIC_INTENT_RX.test(combined)) artifact = "infographic";
  else if (VIDEO_INTENT_RX.test(combined)) artifact = "video";
  else if (SHEET_INTENT_RX.test(combined)) artifact = "sheet";
  else if (WHITEPAPER_INTENT_RX.test(combined)) artifact = "whitepaper";
  if (!artifact) return null;

  let slideCount: number | undefined;
  if (artifact === "slides") {
    const countMatch =
      combined.match(/\b(\d{1,2})\s*[- ]?slides?\b/i)
      || combined.match(/\bdeck\s+of\s+(\d{1,2})\b/i);
    if (countMatch) {
      const parsed = Number(countMatch[1]);
      if (Number.isInteger(parsed) && parsed >= 5 && parsed <= 30) {
        slideCount = parsed;
      }
    }
  }

  let infographicOrientation: InfographicOrientation | undefined;
  if (artifact === "infographic") {
    if (/\b(landscape|widescreen|horizontal|16[:x]9|wide\s+format)\b/i.test(combined)) {
      infographicOrientation = "landscape";
    } else if (/\b(portrait|vertical|poster|tall|3[:x]4|mobile)\b/i.test(combined)) {
      infographicOrientation = "portrait";
    }
  }

  let audience: string | undefined;
  const audMatch =
    combined.match(/\baudience\s+(?:is|are|should\s+be)\s+([^.,;!\n]{2,60})/i)
    || combined.match(/\bfor\s+(college\s+freshm[ae]n|high\s+school\w*|students?|executives?|the\s+board|engineers?|developers?|beginners?|customers?|investors?|leadership)\b/i);
  if (audMatch?.[1]) {
    audience = sanitizeAudience(audMatch[1]);
  }

  return {
    artifact,
    slideCount,
    infographicOrientation,
    audience,
    instructions: combined.slice(0, 900),
  };
}

function cleanDeliverableTopic(rawTitle: string, transcript: string): string {
  const stripped = rawTitle
    .replace(/^(?:please\s+)?(?:create|build|make|generate|draft|write|render|produce)\s+(?:a|an|me\s+a|me\s+an)?\s*/i, "")
    .replace(/^(?:\d{1,2}\s*[- ]?slide\s+)?(?:portrait\s+|landscape\s+|vertical\s+|horizontal\s+|cinematic\s+|explainer\s+|short\s+)?(?:google\s+)?(?:slides?\s+deck|slide\s+deck|presentation|google\s+sheet|spreadsheet|infographic|visual\s+poster|video\s+overview|video\s+briefing|video|white\s*paper)\s*(?:on|about|of|for|:|-)?\s*/i, "")
    .trim();
  if (stripped.length >= 3) {
    return stripped.charAt(0).toUpperCase() + stripped.slice(1);
  }
  const topicMatch = transcript.match(/\btopic\s+is\s+([^.\n]{3,90})/i);
  if (topicMatch?.[1]) {
    const t = topicMatch[1].trim();
    return t.charAt(0).toUpperCase() + t.slice(1);
  }
  return rawTitle.trim();
}

const ARTIFACT_NOUN_RX: Partial<Record<RequestedArtifactKind, RegExp>> = {
  slides: /\b(slides?|deck|presentation)\b/i,
  sheet: /\b(sheet|spreadsheet)\b/i,
  infographic: /\binfographic\b/i,
  video: /\bvideo\b/i,
  whitepaper: /\bwhite\s*paper\b/i,
};

/**
 * Deterministic safety net ensuring requests asking Meeker to build a Google Slides deck,
 * Google Sheet, or White Paper are NEVER trapped as manual user checkboxes in `tasks`, and always
 * preserve requested slide counts, target audience, and rich brief instructions on `searchQueries`.
 */
export function reclassifyStudioDeliverables(plan: Record<string, any>, transcript = ""): Record<string, any> {
  const calendarEvents: any[] = Array.isArray(plan?.calendarEvents) ? plan.calendarEvents : [];
  const tasks: any[] = Array.isArray(plan?.tasks) ? [...plan.tasks] : [];
  const searchQueries: any[] = Array.isArray(plan?.searchQueries) ? [...plan.searchQueries] : [];
  const transcriptMeta = detectDeliverableMetadata(transcript);
  const countObjects = (items: any[]) => items.filter(item => item && typeof item === "object").length;
  const validCalendarEventCount = countObjects(calendarEvents);
  const isSingleItemPlanBeforeRescue =
    validCalendarEventCount + countObjects(tasks) + countObjects(searchQueries) === 1;

  // 1. Rescue any AI studio deliverable that the LLM accidentally placed in `tasks`.
  //    Run before searchQueries enrichment so single-item vs multi-item cardinality reflects rescued items.
  const remainingTasks: any[] = [];
  for (const t of tasks) {
    if (!t || typeof t !== "object") continue;
    const itemText = [t.title, t.notes, t.sourceText]
      .filter((part): part is string => typeof part === "string" && part.trim().length > 0)
      .join("\n");
    const itemDetected = detectDeliverableMetadata(itemText);
    const transcriptMatchesItemArtifact = Boolean(
      isSingleItemPlanBeforeRescue
      && transcriptMeta
      && (itemDetected
        ? transcriptMeta.artifact === itemDetected.artifact
        : Boolean(ARTIFACT_NOUN_RX[transcriptMeta.artifact]?.test(itemText))),
    );
    const detected = itemDetected
      ? {
          artifact: itemDetected.artifact,
          slideCount: itemDetected.slideCount ?? (transcriptMatchesItemArtifact ? transcriptMeta?.slideCount : undefined),
          infographicOrientation: itemDetected.infographicOrientation ?? (transcriptMatchesItemArtifact ? transcriptMeta?.infographicOrientation : undefined),
          audience: itemDetected.audience ?? (transcriptMatchesItemArtifact ? transcriptMeta?.audience : undefined),
          instructions: itemDetected.instructions,
        }
      : (transcriptMatchesItemArtifact ? transcriptMeta : null);
    // Only reclassify when the speaker asked the AI to generate a deliverable (not "review Bob's slide deck" or "email the deck")
    const looksLikeHumanChore = /\b(review|edit|send|email|share|print|present|rehearse|practice|submit|upload|feedback\s+on)\b/i.test(t.title || "");
    if (detected && !looksLikeHumanChore) {
      const cleanQuery = cleanDeliverableTopic(String(t.title || ""), transcriptMatchesItemArtifact ? transcript : itemText);
      const noteText = typeof t.notes === "string" ? t.notes.trim() : "";
      const fallbackBrief = transcriptMatchesItemArtifact
        ? transcript.trim()
        : (typeof t.sourceText === "string" ? t.sourceText.trim() : "");
      const richInstructions = [noteText, fallbackBrief && fallbackBrief !== noteText ? fallbackBrief : ""]
        .filter(Boolean)
        .join("\n")
        .slice(0, 900);

      const alreadyPresent = searchQueries.some(
        sq => String(sq?.query || "").trim().toLowerCase() === cleanQuery.toLowerCase(),
      );
      if (!alreadyPresent) {
        searchQueries.push({
          query: cleanQuery,
          explicitCommand: true,
          requestedArtifact: detected.artifact,
          ...(detected.slideCount ? { requestedSlideCount: detected.slideCount } : {}),
          ...(detected.infographicOrientation ? { requestedInfographicOrientation: detected.infographicOrientation } : {}),
          ...(detected.audience ? { audience: detected.audience } : {}),
          ...(richInstructions ? { instructions: richInstructions } : {}),
          ...(detected.artifact === "whitepaper" ? { whitePaper: true } : {}),
          sourceText: t.sourceText || (transcriptMatchesItemArtifact ? transcript.slice(0, 240) : String(t.title || "").trim().slice(0, 240)),
        });
      }
    } else if (!looksLikeHumanChore && isMeekerSelfKnowledgeQuery(itemText)) {
      const cleanQuery = String(t.title || (isSingleItemPlanBeforeRescue ? transcript : "") || "List Meeker's capabilities").trim();
      const alreadyPresent = searchQueries.some(
        sq => String(sq?.query || "").trim().toLowerCase() === cleanQuery.toLowerCase(),
      );
      if (!alreadyPresent) {
        searchQueries.push({
          query: cleanQuery,
          explicitCommand: true,
          requestedArtifact: "research",
          sourceText: t.sourceText || (isSingleItemPlanBeforeRescue && !transcriptMeta ? transcript.slice(0, 240) : cleanQuery.slice(0, 240)),
        });
      }
    } else {
      remainingTasks.push(t);
    }
  }

  // 2. Enrich searchQueries using item-local fields, gating transcript fallbacks to single-item plans
  //    whose artifact matches the transcript deliverable.
  const isSingleItemPlanAfterRescue =
    validCalendarEventCount + remainingTasks.length + countObjects(searchQueries) === 1;

  for (const q of searchQueries) {
    if (!q || typeof q !== "object") continue;
    // Join with newlines so regexes NEVER bleed across truncated field boundaries (e.g. "...the audience is\nHey, I'd like...")
    const itemProbe = [q.query, q.sourceText, q.instructions]
      .filter((part): part is string => typeof part === "string" && part.trim().length > 0)
      .join("\n");
    const itemDetected = detectDeliverableMetadata(itemProbe);
    const cleanExistingAudience = sanitizeAudience(q.audience);
    q.audience = cleanExistingAudience;
    if (!q.requestedArtifact) {
      if (q.whitePaper) q.requestedArtifact = "whitepaper";
      else if (itemDetected) q.requestedArtifact = itemDetected.artifact;
      else if (isSingleItemPlanAfterRescue && transcriptMeta) q.requestedArtifact = transcriptMeta.artifact;
    }
    if (q.requestedArtifact === "whitepaper") q.whitePaper = true;

    const transcriptMetaMatchesQuery = Boolean(
      isSingleItemPlanAfterRescue
      && transcriptMeta
      && q.requestedArtifact
      && transcriptMeta.artifact === q.requestedArtifact,
    );
    const canUseTranscriptForInstructions = Boolean(
      isSingleItemPlanAfterRescue
      && q.requestedArtifact
      && q.requestedArtifact !== "research"
      && (!transcriptMeta || transcriptMeta.artifact === q.requestedArtifact),
    );

    const itemSlideCount = itemDetected?.artifact === "slides" ? itemDetected.slideCount : undefined;
    const fallbackSlideCount = transcriptMetaMatchesQuery ? transcriptMeta?.slideCount : undefined;
    if (q.requestedArtifact === "slides" && !q.requestedSlideCount && (itemSlideCount || fallbackSlideCount)) {
      q.requestedSlideCount = itemSlideCount ?? fallbackSlideCount;
    }

    const itemOrientation = itemDetected?.artifact === "infographic" ? itemDetected.infographicOrientation : undefined;
    const fallbackOrientation = transcriptMetaMatchesQuery ? transcriptMeta?.infographicOrientation : undefined;
    if (q.requestedArtifact === "infographic" && !q.requestedInfographicOrientation && (itemOrientation || fallbackOrientation)) {
      q.requestedInfographicOrientation = itemOrientation ?? fallbackOrientation;
    }

    if (!q.audience && q.requestedArtifact && q.requestedArtifact !== "research") {
      q.audience = itemDetected?.audience ?? (transcriptMetaMatchesQuery ? transcriptMeta?.audience : undefined);
    }
    if (!q.instructions && q.requestedArtifact && q.requestedArtifact !== "research") {
      const fallbackInstructions = canUseTranscriptForInstructions
        ? transcript.trim()
        : (typeof q.sourceText === "string" ? q.sourceText.trim() : "");
      if (fallbackInstructions) {
        q.instructions = fallbackInstructions.slice(0, 900);
      }
    }
    if (q.requestedArtifact && q.requestedArtifact !== "research") {
      q.explicitCommand = true;
    }
  }

  return {
    ...plan,
    tasks: remainingTasks,
    searchQueries,
  };
}

const planResolver = () => new Step("plan_resolver", (s) => {
  const raw = s.planRaw;
  if (raw == null) return {};
  const { parsed, parseError } = safeParsePlanJson(raw);
  const dateResolved = resolvePlanDates(parsed, String(s.refISO ?? ""));
  const resolved = reclassifyStudioDeliverables(dateResolved, String(s.corrected ?? s.rawText ?? ""));
  return parseError ? { plan: resolved, planError: parseError } : { plan: resolved };
});

export function buildOrchestrator(stages: Set<Stage>): SequentialAgent {
  const subAgents: BaseAgent[] = [];
  if (stages.has("proof")) subAgents.push(proofreader(), correctionApplier());

  const wide: BaseAgent[] = [];
  if (stages.has("summary")) wide.push(liveSummarizer());
  if (stages.has("plan")) wide.push(intentClassifier());
  if (wide.length > 1) subAgents.push(new ParallelAgent({ name: "drafting", subAgents: wide }));
  else if (wide.length === 1) subAgents.push(wide[0]);

  if (stages.has("plan")) subAgents.push(planResolver());
  return new SequentialAgent({ name: "orchestrator", subAgents });
}

export interface OrchestratorResult {
  proof?: { text: string; corrected: string; corrections: any[]; words: any[] };
  summary?: string;
  plan?: any;
  errors: Partial<Record<Stage, string>>;
  stageTimingsMs: Partial<Record<Stage, number>>;
  totalDurationMs: number;
}

export async function runOrchestrator(opts: {
  stages: Set<Stage>;
  text: string;
  refISO: string;
  liveSummary?: string;
  sessionId?: string;
  userId?: string;
  timeoutMs?: number;
  onStage?: (stage: Stage, payload: any) => void;
}): Promise<OrchestratorResult> {
  const { stages, text, refISO, liveSummary = "", onStage } = opts;
  const timeoutMs = opts.timeoutMs ?? DEFAULT_ORCHESTRATOR_TIMEOUT_MS;
  const startedAt = Date.now();
  const state: Record<string, any> = { rawText: text, refISO, liveSummary };
  if (!stages.has("proof")) state.corrected = text;

  const done = new Set<Stage>();
  const errors: Partial<Record<Stage, string>> = {};
  const stageTimingsMs: Partial<Record<Stage, number>> = {};
  const attempts: Record<string, number> = { proof: 0, summary: 0, plan: 0 };
  const emit = (stage: Stage, payload: any) => {
    done.add(stage);
    stageTimingsMs[stage] = Date.now() - startedAt;
    onStage?.(stage, payload);
  };

  for (;;) {
    const remaining = new Set([...stages].filter(s => !done.has(s)));
    if (!remaining.size) break;

    const runner = new Runner({ appName: "meeker", agent: buildOrchestrator(remaining), sessionService, memoryService: getMemoryService() });
    const failures = new Map<Stage, any>();
    const effectiveUserId = opts.userId || "local";

    const drainPass = async () => {
      for await (const ev of runner.runEphemeral({
        userId: effectiveUserId,
        newMessage: { role: "user", parts: [{ text }] },
        stateDelta: { ...state },
      })) {
        emitAdkEvent(ev, effectiveUserId);
        if (ev.errorCode && String(ev.errorCode).toUpperCase() !== "STOP") {
          const { msg } = classifyError(ev);
          if (!STAGE_OF[ev.author ?? ""]) throw new Error(`Model error ${ev.errorCode}: ${msg.slice(0, 200)}`);
          failures.set(STAGE_OF[ev.author ?? ""], ev);
          continue;
        }
        const delta: Record<string, any> = ev.actions?.stateDelta ?? {};
        Object.assign(state, delta);
        if (delta.proof) emit("proof", delta.proof);
        if (delta.planError) errors.plan = String(delta.planError);
        if (delta.plan) emit("plan", { text: state.corrected ?? text, plan: delta.plan });
        if (typeof delta.summary === "string") emit("summary", { summary: delta.summary.trim() });
      }
    };

    try {
      await withTimeout(drainPass(), timeoutMs, "Orchestrator stage pass");
    } catch (err: any) {
      const msg = err?.message || "Orchestrator pass failed";
      for (const s of remaining) {
        if (!done.has(s)) {
          errors[s] = msg;
          stageTimingsMs[s] = Date.now() - startedAt;
          onStage?.(s, { error: msg });
          done.add(s);
        }
      }
      break;
    }

    if (!failures.size) {
      for (const s of remaining) done.add(s);
      break;
    }

    let sleepS = 0;
    for (const [stage, ev] of failures) {
      if (done.has(stage)) continue;
      const { msg, isQuota, isOverload, isAuth, stated } = classifyError(ev);
      const wait = isQuota || isOverload ? nextAttempt(++attempts[stage], stated) : null;
      if (wait == null) {
        const message = isAuth
          ? "Vertex AI auth failed — verify GCP ADC or Cloud Run service account permissions."
          : `Model error ${ev.errorCode}: ${msg.slice(0, 200)}`;
        errors[stage] = message;
        stageTimingsMs[stage] = Date.now() - startedAt;
        onStage?.(stage, { error: message });
        done.add(stage);
        if (stage === "proof") state.corrected ??= text;
        continue;
      }
      sleepS = Math.max(sleepS, wait);
    }
    if (sleepS) await sleep(sleepS * 1000);
  }

  return {
    proof: state.proof,
    summary: state.summary,
    plan: state.plan,
    errors,
    stageTimingsMs,
    totalDurationMs: Date.now() - startedAt,
  };
}

if (import.meta.url && process.argv[1] === fileURLToPath(import.meta.url)) {
  process.env.GOOGLE_CLOUD_PROJECT ||= "meeker-selfcheck";
  process.env.GOOGLE_CLOUD_LOCATION ||= "global";
  (async () => {
    const shape = (stages: Stage[]) =>
      buildOrchestrator(new Set(stages)).subAgents.map(a =>
        a instanceof ParallelAgent ? a.subAgents.map(s => s.name) : a.name);
    assert.deepEqual(shape(["proof", "summary", "plan"]), [
      "proofreader", "correction_applier", ["live_summarizer", "intent_classifier"], "plan_resolver",
    ]);
    assert.deepEqual(shape(["plan"]), ["intent_classifier", "plan_resolver"]);

    const drive = async (agent: BaseAgent, state: Record<string, any>) => {
      for await (const ev of (agent as any).runAsyncImpl({ session: { state } })) {
        Object.assign(state, ev.actions.stateDelta);
      }
      return state;
    };
    const s = await drive(planResolver(), {
      refISO: "2026-06-27T09:00:00",
      planRaw: '{"calendarEvents":[{"title":"Dentist","sourceText":"dentist tomorrow at 3pm","start":"2026-01-01T09:00:00","allDay":false}],"tasks":[]}',
    });
    assert.equal(s.plan.calendarEvents[0].start, "2026-06-28T15:00:00");
    assert.equal(s.planError, undefined);

    // Malformed / truncated JSON from LLM must recover cleanly without throwing
    const bad = await drive(planResolver(), {
      refISO: "2026-06-27T09:00:00",
      planRaw: '{"calendarEvents":[{"title":"Truncated',
    });
    assert.deepEqual(bad.plan.calendarEvents, []);
    assert.deepEqual(bad.plan.tasks, []);
    assert.ok(typeof bad.planError === "string" && bad.planError.includes("malformed JSON"));

    // Studio deliverable reclassification: a 25-slide Google Slides deck mistakenly placed in `tasks`
    // must be rescued into `searchQueries` with requestedArtifact="slides", slideCount=25, audience="college freshman"
    const deckRescued = await drive(planResolver(), {
      refISO: "2026-12-14T12:38:00",
      rawText: "Hey, I'd like you to create a Google slide deck of 25 slides. The topic is global warming. Its well accepted causes, outcomes, impacts, and potential mitigations. The audience is college freshman and we should remain factual and engaging and make sure to include speaker notes.",
      planRaw: JSON.stringify({
        ideasSummary: "Create 25-slide deck on global warming",
        calendarEvents: [],
        tasks: [{ title: "Create Google Slide deck on global warming", notes: "25 slides with speaker notes", uncertain: false, explicitCommand: true, sourceText: "create a Google slide deck of 25 slides" }],
        searchQueries: [],
      }),
    });
    assert.equal(deckRescued.plan.tasks.length, 0);
    assert.equal(deckRescued.plan.searchQueries.length, 1);
    assert.equal(deckRescued.plan.searchQueries[0].requestedArtifact, "slides");
    assert.equal(deckRescued.plan.searchQueries[0].requestedSlideCount, 25);
    assert.ok(/college freshman/i.test(deckRescued.plan.searchQueries[0].audience || ""));
    assert.equal(deckRescued.plan.searchQueries[0].explicitCommand, true);

    // Regression: truncated sourceText ending in "...the audience is" + transcript starting with "Hey, ..."
    // MUST NEVER bleed across fields and extract "Hey" as the audience!
    const noBleed = await drive(planResolver(), {
      refISO: "2026-12-14T15:40:00",
      rawText: "Hey, I'd like you to create a 25 slide Google slide presentation on climate change and its impacts going forward the audience is",
      planRaw: JSON.stringify({
        ideasSummary: "25-slide climate deck",
        calendarEvents: [],
        tasks: [],
        searchQueries: [{
          query: "Climate Change Causes, Societal Impacts, and Mitigations",
          requestedArtifact: "slides",
          requestedSlideCount: 25,
          sourceText: "create a 25 slide Google slide presentation on climate change going forward the audience is",
        }],
      }),
    });
    assert.equal(noBleed.plan.searchQueries[0].audience, undefined);

    // Regression: "thorough research document" classifies cleanly as a whitepaper deliverable
    const wpDoc = await drive(planResolver(), {
      refISO: "2026-12-14T15:40:00",
      rawText: "Perform deep research to find out what the remaining millennium problems are and make it a thorough research document",
      planRaw: JSON.stringify({
        ideasSummary: "Millennium Prize Problems research document",
        calendarEvents: [],
        tasks: [],
        searchQueries: [{ query: "Remaining Millennium Prize Problems" }],
      }),
    });
    assert.equal(wpDoc.plan.searchQueries[0].requestedArtifact, "whitepaper");
    assert.equal(wpDoc.plan.searchQueries[0].whitePaper, true);

    // Regression: plain "Do deep research on X" MUST route directly to full whitepaper / Deep Research engine
    const drDirect = await drive(planResolver(), {
      refISO: "2026-12-23T11:20:00",
      rawText: "Do deep research on solid-state battery manufacturing bottlenecks",
      planRaw: JSON.stringify({
        ideasSummary: "Solid-state battery manufacturing bottlenecks",
        calendarEvents: [],
        tasks: [],
        searchQueries: [{ query: "Solid-state battery manufacturing bottlenecks" }],
      }),
    });
    assert.equal(drDirect.plan.searchQueries[0].requestedArtifact, "whitepaper");
    assert.equal(drDirect.plan.searchQueries[0].whitePaper, true);

    // Infographic intent detection (landscape & portrait) + rescue from tasks
    const infoRescued = await drive(planResolver(), {
      refISO: "2026-12-14T16:10:00",
      rawText: "Create a landscape infographic on global renewable energy capacity growth from 2020 to 2026",
      planRaw: JSON.stringify({
        ideasSummary: "Landscape infographic on renewable energy",
        calendarEvents: [],
        tasks: [{ title: "Create landscape infographic on global renewable energy capacity growth", notes: "", explicitCommand: true }],
        searchQueries: [],
      }),
    });
    assert.equal(infoRescued.plan.tasks.length, 0);
    assert.equal(infoRescued.plan.searchQueries.length, 1);
    assert.equal(infoRescued.plan.searchQueries[0].requestedArtifact, "infographic");
    assert.equal(infoRescued.plan.searchQueries[0].requestedInfographicOrientation, "landscape");

    const portraitMeta = detectDeliverableMetadata("Make a vertical portrait infographic on solid-state battery energy density");
    assert.equal(portraitMeta?.artifact, "infographic");
    assert.equal(portraitMeta?.infographicOrientation, "portrait");

    // Video Overview intent detection + rescue from tasks
    const videoRescued = await drive(planResolver(), {
      refISO: "2026-12-15T04:00:00",
      rawText: "Make a cinematic video overview of the six unsolved Millennium Prize Problems",
      planRaw: JSON.stringify({
        ideasSummary: "Cinematic video on Millennium Prize Problems",
        calendarEvents: [],
        tasks: [{ title: "Make a cinematic video overview of the six unsolved Millennium Prize Problems", notes: "", explicitCommand: true }],
        searchQueries: [],
      }),
    });
    assert.equal(videoRescued.plan.tasks.length, 0);
    assert.equal(videoRescued.plan.searchQueries.length, 1);
    assert.equal(videoRescued.plan.searchQueries[0].requestedArtifact, "video");
    assert.ok(/Millennium Prize Problems/i.test(videoRescued.plan.searchQueries[0].query));

    // Meeker self-knowledge request accidentally placed in tasks must be rescued into searchQueries
    const selfRescued = await drive(planResolver(), {
      refISO: "2026-12-15T12:34:00",
      rawText: "Create a list of Meeker's capabilities as a bulleted list",
      planRaw: JSON.stringify({
        ideasSummary: "Bulleted list of Meeker capabilities",
        calendarEvents: [],
        tasks: [{ title: "Create a list of Meeker's capabilities as a bulleted list", notes: "", explicitCommand: true }],
        searchQueries: [],
      }),
    });
    assert.equal(selfRescued.plan.tasks.length, 0);
    assert.equal(selfRescued.plan.searchQueries.length, 1);
    assert.equal(selfRescued.plan.searchQueries[0].requestedArtifact, "research");
    assert.equal(selfRescued.plan.searchQueries[0].explicitCommand, true);

    // Regression (REL-1): whole-transcript Meeker self-knowledge question MUST NOT convert unrelated tasks into searchQueries
    const selfKnowledgeIsolated = await drive(planResolver(), {
      refISO: "2026-12-15T13:00:00",
      rawText: "What can Meeker do? Also remind me to buy milk.",
      planRaw: JSON.stringify({
        ideasSummary: "Meeker capabilities and buy milk",
        calendarEvents: [],
        tasks: [{ title: "Buy milk", notes: "", explicitCommand: true, sourceText: "remind me to buy milk" }],
        searchQueries: [],
      }),
    });
    assert.equal(selfKnowledgeIsolated.plan.tasks.length, 1);
    assert.equal(selfKnowledgeIsolated.plan.tasks[0].title, "Buy milk");
    assert.equal(selfKnowledgeIsolated.plan.searchQueries.length, 0);

    // Regression (REL-1): multi-query capture MUST NOT hijack plain research query with another item's deliverable metadata
    const multiQueryIsolated = await drive(planResolver(), {
      refISO: "2026-12-15T13:10:00",
      rawText: "Create a 12-slide presentation on Q1 revenue for executives, and also I wonder what the best coffee shops in Kyoto are.",
      planRaw: JSON.stringify({
        ideasSummary: "Q1 revenue slides and Kyoto coffee",
        calendarEvents: [],
        tasks: [],
        searchQueries: [
          {
            query: "Q1 revenue",
            requestedArtifact: "slides",
            requestedSlideCount: 12,
            sourceText: "Create a 12-slide presentation on Q1 revenue for executives",
          },
          {
            query: "best coffee shops in Kyoto",
            explicitCommand: false,
            sourceText: "I wonder what the best coffee shops in Kyoto are",
          },
        ],
      }),
    });
    const revQuery = multiQueryIsolated.plan.searchQueries.find((q: any) => q.query === "Q1 revenue");
    const kyotoQuery = multiQueryIsolated.plan.searchQueries.find((q: any) => q.query === "best coffee shops in Kyoto");
    assert.equal(revQuery.requestedArtifact, "slides");
    assert.equal(revQuery.requestedSlideCount, 12);
    assert.equal(revQuery.audience, "executives");
    assert.equal(revQuery.explicitCommand, true);
    assert.ok(!(revQuery.instructions || "").includes("Kyoto"));
    assert.equal(kyotoQuery.requestedArtifact, undefined);
    assert.equal(kyotoQuery.requestedSlideCount, undefined);
    assert.equal(kyotoQuery.audience, undefined);
    assert.equal(kyotoQuery.instructions, undefined);
    assert.equal(kyotoQuery.explicitCommand, false);

    // Regression (REL-1): task rescue runs BEFORE searchQueries enrichment so rescued deliverables do not hijack plain queries
    const rescueBeforeEnrich = await drive(planResolver(), {
      refISO: "2026-12-15T13:20:00",
      rawText: "Create a 12-slide presentation on Q1 revenue for executives, and also look up weather in Tokyo.",
      planRaw: JSON.stringify({
        ideasSummary: "Q1 revenue slides and Tokyo weather",
        calendarEvents: [],
        tasks: [{
          title: "Create 12-slide presentation on Q1 revenue",
          notes: "",
          explicitCommand: true,
          sourceText: "Create a 12-slide presentation on Q1 revenue for executives",
        }],
        searchQueries: [{
          query: "weather in Tokyo",
          explicitCommand: false,
          sourceText: "look up weather in Tokyo",
        }],
      }),
    });
    assert.equal(rescueBeforeEnrich.plan.tasks.length, 0);
    assert.equal(rescueBeforeEnrich.plan.searchQueries.length, 2);
    const rescuedRev = rescueBeforeEnrich.plan.searchQueries.find((q: any) => q.query === "Q1 revenue");
    const tokyoWeather = rescueBeforeEnrich.plan.searchQueries.find((q: any) => q.query === "weather in Tokyo");
    assert.equal(rescuedRev.requestedArtifact, "slides");
    assert.equal(rescuedRev.requestedSlideCount, 12);
    assert.equal(rescuedRev.audience, "executives");
    assert.equal(rescuedRev.explicitCommand, true);
    assert.ok(!(rescuedRev.instructions || "").includes("Tokyo"));
    assert.equal(tokyoWeather.requestedArtifact, undefined);
    assert.equal(tokyoWeather.requestedSlideCount, undefined);
    assert.equal(tokyoWeather.audience, undefined);
    assert.equal(tokyoWeather.instructions, undefined);
    assert.equal(tokyoWeather.explicitCommand, false);

    // Regression (REL-1): multi-deliverable capture isolates audience and instructions per deliverable
    const multiDeliverableIsolated = await drive(planResolver(), {
      refISO: "2026-12-15T13:30:00",
      rawText: "Create a 20-slide deck on climate policy for executives, and also make a Google Sheet of electric SUV prices.",
      planRaw: JSON.stringify({
        ideasSummary: "Climate policy deck and EV SUV sheet",
        calendarEvents: [],
        tasks: [],
        searchQueries: [
          {
            query: "Climate policy",
            requestedArtifact: "slides",
            requestedSlideCount: 20,
            sourceText: "Create a 20-slide deck on climate policy for executives",
          },
          {
            query: "Electric SUV prices",
            requestedArtifact: "sheet",
            sourceText: "make a Google Sheet of electric SUV prices",
          },
        ],
      }),
    });
    const climateDeck = multiDeliverableIsolated.plan.searchQueries.find((q: any) => q.query === "Climate policy");
    const evSheet = multiDeliverableIsolated.plan.searchQueries.find((q: any) => q.query === "Electric SUV prices");
    assert.equal(climateDeck.requestedArtifact, "slides");
    assert.equal(climateDeck.requestedSlideCount, 20);
    assert.equal(climateDeck.audience, "executives");
    assert.ok(!(climateDeck.instructions || "").includes("electric SUV"));
    assert.equal(evSheet.requestedArtifact, "sheet");
    assert.equal(evSheet.audience, undefined);
    assert.ok(!(evSheet.instructions || "").includes("20-slide"));
    assert.ok(!(evSheet.instructions || "").includes("climate policy"));

    // Regression (REL-1): noun-bearing human errands (e.g. "bed sheet") MUST NOT be hijacked into duplicate deliverables
    const nounCollisionPreserved = await drive(planResolver(), {
      refISO: "2026-12-15T13:40:00",
      rawText: "Create a 15-slide presentation on Q2 roadmap. Also pick up the bed sheet from the dry cleaner.",
      planRaw: JSON.stringify({
        ideasSummary: "Q2 roadmap presentation and dry cleaner errand",
        calendarEvents: [],
        tasks: [{
          title: "Pick up the bed sheet from the dry cleaner",
          notes: "",
          explicitCommand: true,
          sourceText: "pick up the bed sheet from the dry cleaner",
        }],
        searchQueries: [{
          query: "Q2 roadmap",
          requestedArtifact: "slides",
          requestedSlideCount: 15,
          sourceText: "Create a 15-slide presentation on Q2 roadmap",
        }],
      }),
    });
    assert.equal(nounCollisionPreserved.plan.tasks.length, 1);
    assert.equal(nounCollisionPreserved.plan.tasks[0].title, "Pick up the bed sheet from the dry cleaner");
    assert.equal(nounCollisionPreserved.plan.searchQueries.length, 1);
    assert.equal(nounCollisionPreserved.plan.searchQueries[0].query, "Q2 roadmap");

    // Regression (REL-1): even a single-item plan MUST NOT inherit transcriptMeta when the transcript artifact mismatches
    const singleItemArtifactMismatch = await drive(planResolver(), {
      refISO: "2026-12-15T13:50:00",
      rawText: "Create a 20-slide deck on climate policy for executives, and also make a Google Sheet of electric SUV prices.",
      planRaw: JSON.stringify({
        ideasSummary: "EV SUV sheet",
        calendarEvents: [],
        tasks: [],
        searchQueries: [{
          query: "Electric SUV prices",
          requestedArtifact: "sheet",
          sourceText: "make a Google Sheet of electric SUV prices",
        }],
      }),
    });
    assert.equal(singleItemArtifactMismatch.plan.searchQueries[0].requestedArtifact, "sheet");
    assert.equal(singleItemArtifactMismatch.plan.searchQueries[0].audience, undefined);
    assert.ok(!(singleItemArtifactMismatch.plan.searchQueries[0].instructions || "").includes("20-slide"));

    // withTimeout resolves fast work and rejects hung promises
    assert.equal(await withTimeout(Promise.resolve(42), 200, "fast"), 42);
    await assert.rejects(
      () => withTimeout(new Promise(() => {}), 25, "stalled-stage"),
      /stalled-stage timed out after 25ms/,
    );

    console.log("orchestrator self-check ✓");
  })();
}
