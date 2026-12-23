// Calibrated Multimodal Decision Engine powered by Gemini Decisions API (`gemini-decision-2`, v1beta).
// Evaluates 1..1,000 atomic `noul` (yes/no), `choice`, and `score` rubric questions in a single forward pass
// with zero output tokens (~150-250 ms). Strictly opt-in via GEMINI_API_KEY with graceful fallback to Vertex AI.
import assert from "node:assert/strict";
import { fileURLToPath } from "node:url";
import { GoogleGenAI } from "@google/genai";
import type { ActionItemRecord, GroundingSource } from "../types";
import { createEvent, createEventActions, emitAdkEvent } from "./adk-events";

export function emitDecisionTelemetry(
  task: string,
  summary: string,
  stateDelta: Record<string, unknown>,
  userId?: string,
): void {
  if (!userId) return;
  emitAdkEvent(
    createEvent({
      author: "decisions_api",
      invocationId: `dec-${task}-${Date.now()}`,
      content: { role: "model", parts: [{ text: summary }] },
      actions: createEventActions({
        stateDelta: {
          model: GEMINI_DECISION_MODEL,
          task,
          ...stateDelta,
        },
      }),
    }),
    userId,
  );
}

export const GEMINI_DECISION_MODEL = process.env.GEMINI_DECISION_MODEL?.trim() || "gemini-decision-2";

// Minimal structural interface matching `@google/genai` >= 3.2 `ai.decisions.create`
export interface DecisionsClientLike {
  decisions: {
    create: (body: {
      model: string;
      input: string | Array<Record<string, unknown>>;
      questions: Record<string, Record<string, unknown>>;
    }) => Promise<{
      answers?: Record<string, any>;
      usage?: {
        total_input_tokens?: number;
        total_output_tokens?: number;
        total_tokens?: number;
      };
    }>;
  };
}

let cachedClientKey = "";
let cachedClient: DecisionsClientLike | null = null;

export function isDecisionsApiEnabled(apiKeyOverride?: string): boolean {
  const key = (apiKeyOverride ?? process.env.GEMINI_API_KEY ?? "").trim();
  return key.length > 0;
}

export function getDecisionsClient(apiKeyOverride?: string): DecisionsClientLike | null {
  const key = (apiKeyOverride ?? process.env.GEMINI_API_KEY ?? "").trim();
  if (!key) return null;
  if (cachedClient && cachedClientKey === key) return cachedClient;
  // Explicitly disable Vertex AI routing even when GOOGLE_GENAI_USE_VERTEXAI=true is set in env,
  // since `gemini-decision-2` (`POST /v1beta/decisions`) is served on the Gemini Developer API.
  const ai = new GoogleGenAI({
    apiKey: key,
    vertexai: false,
    apiVersion: "v1beta",
    httpOptions: { timeout: 25_000 },
  });
  cachedClientKey = key;
  cachedClient = ai as unknown as DecisionsClientLike;
  return cachedClient;
}

function readNoul(answers: Record<string, any> | undefined, key: string): { prob: number; confidence: number } {
  const a = answers?.[key];
  if (a?.type === "noul" && Number.isFinite(a.noul)) {
    // Decision 2 uses the full probability range, including values below 0.01 and above 0.99.
    const prob = Math.max(0, Math.min(1, a.noul));
    return {
      prob,
      confidence: typeof a.confidence === "number" ? a.confidence : Math.max(prob, 1 - prob),
    };
  }
  return { prob: 0.5, confidence: 0.5 };
}

function readChoice(answers: Record<string, any> | undefined, key: string, fallback: string): {
  choice: string;
  confidence: number;
  probabilities: Record<string, number>;
} {
  const a = answers?.[key];
  if (a?.type === "choice" && typeof a.choice === "string") {
    return {
      choice: a.choice,
      confidence: typeof a.confidence === "number" ? a.confidence : 0.5,
      probabilities: (a.probabilities && typeof a.probabilities === "object") ? a.probabilities : {},
    };
  }
  return { choice: fallback, confidence: 0, probabilities: {} };
}

function readScore(answers: Record<string, any> | undefined, key: string, fallback = 2): {
  score: number;
  confidence: number;
  probabilities: Record<string, number>;
} {
  const a = answers?.[key];
  if (a?.type === "score" && typeof a.score === "number") {
    return {
      score: a.score,
      confidence: typeof a.confidence === "number" ? a.confidence : 0.5,
      probabilities: (a.probabilities && typeof a.probabilities === "object") ? a.probabilities : {},
    };
  }
  return { score: fallback, confidence: 0, probabilities: {} };
}

// ============================================================================
// 1. Calibrated Google Slides Visual QA Grader
// ============================================================================

export type SlideDecisionFixKind =
  | "clean"
  | "shrink_title"
  | "shrink_body_text"
  | "tighten_spacing"
  | "shrink_table_text";

export interface SlideThumbForQa {
  slideId: string;
  layout: string;
  pngBase64: string;
  mimeType?: "image/png" | "image/jpeg";
  hasTable?: boolean;
}

export interface SlideVisualQaScore {
  slideId: string;
  layout: string;
  overflowProb: number;
  collisionProb: number;
  visualCropProb: number;
  contrastProb: number;
  recommendedFix: SlideDecisionFixKind;
  fixConfidence: number;
  polishScore: number; // 0..4 expected score
  selectedIssue: Exclude<SlideDecisionFixKind, "clean"> | null;
  reason?: string;
  latencyMs: number;
  inputTokens: number;
  outputTokens: number;
}

/**
 * Evaluates rendered 16:9 slide thumbnails using `gemini-decision-2` at `resolution: "high"`.
 * Each slide runs as an isolated image pass (no cross-slide bleed) in bounded parallel batches of 4,
 * scoring 6 calibrated visual-design checks simultaneously with zero output tokens.
 */
export async function evaluateSlideThumbnailsWithDecisions(
  thumbs: SlideThumbForQa[],
  opts: { client?: DecisionsClientLike | null; apiKey?: string; concurrency?: number } = {},
): Promise<SlideVisualQaScore[]> {
  const client = opts.client ?? getDecisionsClient(opts.apiKey);
  if (!client || thumbs.length === 0) return [];

  const concurrency = Math.max(1, Math.min(8, opts.concurrency ?? 4));
  const results: SlideVisualQaScore[] = [];

  const evaluateOne = async (thumb: SlideThumbForQa): Promise<SlideVisualQaScore> => {
    const t0 = Date.now();
    const fixCriteria: Record<string, string> = {
      clean: "The slide looks clean and balanced with no text overflow, element collision, or cramped overlap.",
      shrink_title: "The main slide title or hero headline overflows its region, wraps excessively, or touches the content below.",
      shrink_body_text: "Evidence, metrics, dates or captions overflow their column or run into other content.",
      tighten_spacing: "Vertical spacing between lines or bullets pushes the bottom text too close to a takeaway or the slide footer.",
      ...(thumb.hasTable
        ? { shrink_table_text: "A comparison table is overcrowded, wraps awkwardly, or pushes vertically into the takeaway or slide footer." }
        : {}),
    };

    const res = await client.decisions.create({
      model: GEMINI_DECISION_MODEL,
      input: [
        {
          type: "text",
          text: `Rendered 16:9 executive Google Slide (${thumb.layout} layout). Inspect type size, column alignment, row spacing, image cropping and legibility. Allow open space between groups.`,
        },
        {
          type: "image",
          mime_type: thumb.mimeType || "image/png",
          data: thumb.pngBase64,
          resolution: "high",
        },
      ],
      questions: {
        has_text_overflow: {
          type: "noul",
          instructions: "Does any text visibly overflow beyond its column, table cell or slide margin on this slide?",
          criteria: {
            true_description: "Letters, words, or lines are visibly clipped or run into adjacent rows or columns.",
            false_description: "All text stays legible inside the slide margins and within its column or cell.",
          },
        },
        has_element_collision: {
          type: "noul",
          instructions: "Does any text visibly overlap or collide with another text block, chart, image or footer?",
          criteria: {
            true_description: "Two elements touch or overlap visually, or text crashes into the footer or accent rule.",
            false_description: "Clear breathing space separates headings, body text, figures and the footer.",
          },
        },
        has_visual_crop_issue: {
          type: "noul",
          instructions: "Is any image, cover panel, or chart awkwardly letterboxed with uneven dark bars, stretched/distorted, or accidentally cut off?",
          criteria: {
            true_description: "A visual has distracting uneven letterboxing, stretched proportions, or cut-off chart labels.",
            false_description: "All images/charts are crisp and well-framed, or the slide is intentionally text-only.",
          },
        },
        has_contrast_issue: {
          type: "noul",
          instructions: "Is any text or label genuinely difficult to read due to low foreground-to-background color contrast?",
          criteria: {
            true_description: "Light text on a light background or dark text on a dark background makes labels hard to read.",
            false_description: "All titles, body copy, chart labels and footers have clear, legible contrast.",
          },
        },
        recommended_fix: {
          type: "choice",
          instructions: "Which single typography adjustment, if any, best resolves visual overflow or crowding on this slide?",
          criteria: fixCriteria,
        },
        polish_score: {
          type: "score",
          instructions: "Rate the overall executive boardroom visual polish and layout cleanliness of this slide.",
          criteria: [
            "Unusable: severe text overlap, clipped content, or unreadable contrast.",
            "Poor: visible overflow or a collision with another row, column or footer.",
            "Fair: minor crowding, tight margins, or awkward wrapping that would benefit from shrinking text.",
            "Good: clean, well-aligned executive slide with readable hierarchy.",
            "Boardroom ready: crisp typography, generous whitespace, balanced layout, zero defects.",
          ],
        },
      },
    });

    const latencyMs = Date.now() - t0;
    const overflow = readNoul(res.answers, "has_text_overflow");
    const collision = readNoul(res.answers, "has_element_collision");
    const visualCrop = readNoul(res.answers, "has_visual_crop_issue");
    const contrast = readNoul(res.answers, "has_contrast_issue");
    const fix = readChoice(res.answers, "recommended_fix", "clean");
    const polish = readScore(res.answers, "polish_score", 3);

    const validFixes = new Set<SlideDecisionFixKind>([
      "clean",
      "shrink_title",
      "shrink_body_text",
      "tighten_spacing",
      "shrink_table_text",
    ]);
    const recommendedFix: SlideDecisionFixKind = validFixes.has(fix.choice as SlideDecisionFixKind)
      ? (fix.choice as SlideDecisionFixKind)
      : "clean";

    // Calibrated decision policy: patch ONLY on high-signal defects to avoid over-shrinking clean slides
    const maxDefectProb = Math.max(overflow.prob, collision.prob);
    let selectedIssue: Exclude<SlideDecisionFixKind, "clean"> | null = null;
    let reason: string | undefined;

    if (recommendedFix !== "clean" && (maxDefectProb >= 0.62 || (fix.confidence >= 0.68 && polish.score < 2.6))) {
      selectedIssue = recommendedFix;
      reason = `${GEMINI_DECISION_MODEL} ${recommendedFix} (overflow=${overflow.prob.toFixed(2)}, collision=${collision.prob.toFixed(2)}, polish=${polish.score.toFixed(2)}/4)`;
    } else if (maxDefectProb >= 0.78 && polish.score < 2.4) {
      selectedIssue = thumb.hasTable ? "shrink_table_text" : "shrink_body_text";
      reason = `${GEMINI_DECISION_MODEL} defect gate (overflow=${overflow.prob.toFixed(2)}, collision=${collision.prob.toFixed(2)}, polish=${polish.score.toFixed(2)}/4)`;
    }

    return {
      slideId: thumb.slideId,
      layout: thumb.layout,
      overflowProb: overflow.prob,
      collisionProb: collision.prob,
      visualCropProb: visualCrop.prob,
      contrastProb: contrast.prob,
      recommendedFix,
      fixConfidence: fix.confidence,
      polishScore: Number(polish.score.toFixed(2)),
      selectedIssue,
      reason,
      latencyMs,
      inputTokens: res.usage?.total_input_tokens ?? 0,
      outputTokens: res.usage?.total_output_tokens ?? 0,
    };
  };

  for (let i = 0; i < thumbs.length; i += concurrency) {
    const batch = thumbs.slice(i, i + concurrency);
    const settled = await Promise.allSettled(batch.map(evaluateOne));
    for (let j = 0; j < settled.length; j++) {
      const outcome = settled[j];
      if (outcome.status === "fulfilled") {
        results.push(outcome.value);
      } else {
        console.warn(
          `[decisions] Slide QA skipped for ${batch[j]?.slideId || "unknown"}:`,
          outcome.reason instanceof Error ? outcome.reason.message : String(outcome.reason),
        );
      }
    }
  }

  return results;
}

// ============================================================================
// 2. White Paper Source Authority & Freshness Grader
// ============================================================================

export interface GradedResearchSource extends GroundingSource {
  domain: string;
  detectedYearBucket: string;
  authorityScore: number; // 0..3
  relevanceScore: number; // 0..3
  fluffProb: number; // 0..1
  qualityScore: number; // 0..100 composite
  keep: boolean;
}

export interface SourceGradingReport {
  ranked: GradedResearchSource[];
  filtered: GroundingSource[];
  droppedCount: number;
  latencyMs: number;
  inputTokens: number;
  outputTokens: number;
}

function extractDomainAndYearBucket(source: GroundingSource, currentYear: number): { domain: string; yearBucket: string } {
  let domain = "unknown";
  try {
    domain = new URL(source.uri).hostname.replace(/^www\./, "").toLowerCase();
  } catch {}
  const combined = `${source.title || ""} ${source.uri || ""}`;
  const years = [...combined.matchAll(/\b(20\d{2})\b/g)]
    .map(m => Number(m[1]))
    .filter(y => y >= 2015 && y <= currentYear + 1);
  if (!years.length) return { domain, yearBucket: "year_unspecified" };
  const newest = Math.max(...years);
  const age = currentYear - newest;
  if (age <= 0) return { domain, yearBucket: `current_${newest}` };
  if (age === 1) return { domain, yearBucket: `recent_${newest}` };
  if (age === 2) return { domain, yearBucket: `aging_${newest}` };
  return { domain, yearBucket: `dated_${newest}` };
}

/**
 * Scores up to 60 candidate white paper citations via parallel `gemini-decision-2` batches
 * (max 30 sources = 90 questions per call, ~200-350 ms total), ranking authoritative primary
 * sources ahead of SEO blogs and dropping thin/stale filler while preserving at least `minKeep`
 * sources. When `preservePrimaryDeepResearch` is true (Google Deep Research citations that were
 * already verified during autonomous multi-step browsing), keeps all credible sources and only
 * drops clear SEO spam or blatantly off-topic URLs so 24-48 verified citations are preserved.
 */
export async function gradeResearchSourcesWithDecisions(
  query: string,
  sources: GroundingSource[],
  opts: {
    currentYear?: number;
    minKeep?: number;
    maxSources?: number;
    preservePrimaryDeepResearch?: boolean;
    client?: DecisionsClientLike | null;
    apiKey?: string;
  } = {},
): Promise<SourceGradingReport | null> {
  const client = opts.client ?? getDecisionsClient(opts.apiKey);
  if (!client || sources.length === 0) return null;

  const currentYear = opts.currentYear ?? new Date().getFullYear();
  const preserveDeep = opts.preservePrimaryDeepResearch === true;
  const maxAllowed = Math.max(1, Math.min(60, opts.maxSources ?? (preserveDeep ? 48 : 32)));
  const minKeep = Math.max(1, opts.minKeep ?? (preserveDeep ? 24 : 6));
  const candidates = sources.slice(0, maxAllowed);
  const enriched = candidates.map((s, idx) => {
    const { domain, yearBucket } = extractDomainAndYearBucket(s, currentYear);
    return { index: idx + 1, source: s, domain, yearBucket };
  });

  // Partition into parallel batches of <= 30 sources (90 questions/call) so >30 Deep Research
  // sources are NEVER silently truncated before evaluation.
  const BATCH_SIZE = 30;
  const batches: Array<typeof enriched> = [];
  for (let start = 0; start < enriched.length; start += BATCH_SIZE) {
    batches.push(enriched.slice(start, start + BATCH_SIZE));
  }

  const t0 = Date.now();
  const batchResults = await Promise.all(
    batches.map(async batch => {
      const catalogBlock = batch
        .map(e => `[S${e.index}] domain=${e.domain} | freshness=${e.yearBucket} | title="${(e.source.title || "").slice(0, 140)}" | url=${e.source.uri.slice(0, 180)}`)
        .join("\n");

      const questions: Record<string, Record<string, unknown>> = {};
      for (const e of batch) {
        questions[`s${e.index}_auth`] = {
          type: "score",
          instructions: `For candidate source [S${e.index}] (${e.domain}, "${(e.source.title || "").slice(0, 100)}"), rate its institutional authority for an executive white paper.`,
          criteria: [
            "Low-value SEO farm, generic listicle, forum spam, or promotional fluff.",
            "Informal personal blog or derivative secondary summary.",
            "Reputable trade publication, established tech journalism, or industry analyst.",
            "Primary authoritative source: official vendor docs, standards body, peer-reviewed paper, government/academic report, or official benchmark.",
          ],
        };
        questions[`s${e.index}_rel`] = {
          type: "score",
          instructions: `Rate how directly candidate source [S${e.index}] supports answering the research topic: "${query.slice(0, 140)}".`,
          criteria: [
            "Off-topic or unrelated to the research topic.",
            "Tangential context only; weak evidence for the core topic.",
            "Directly relevant supporting reference.",
            "Core primary evidence directly answering the research question.",
          ],
        };
        questions[`s${e.index}_fluff`] = {
          type: "noul",
          instructions: `Is candidate source [S${e.index}] stale historical noise (outdated relative to ${currentYear}) or thin SEO clickbait that should be excluded from a ${currentYear} white paper?`,
          criteria: {
            true_description: "Outdated legacy coverage presented as current, generic SEO roundup, affiliate listicle, or thin content.",
            false_description: "Credible, substantive, and current or timeless primary reference suitable for citation.",
          },
        };
      }

      const res = await client.decisions.create({
        model: GEMINI_DECISION_MODEL,
        input: [
          {
            type: "text",
            text: `CURRENT YEAR: ${currentYear}\nRESEARCH TOPIC: ${query}\n\nCANDIDATE SOURCES:\n${catalogBlock}`,
          },
        ],
        questions,
      });

      const gradedBatch: GradedResearchSource[] = batch.map(e => {
        const auth = readScore(res.answers, `s${e.index}_auth`, 1.5).score;
        const rel = readScore(res.answers, `s${e.index}_rel`, 1.5).score;
        const fluff = readNoul(res.answers, `s${e.index}_fluff`).prob;
        const qualityScore = Math.round(((auth / 3) * 0.45 + (rel / 3) * 0.40 + (1 - fluff) * 0.15) * 100);
        // Deep Research sources were already read in full by the research agent; URL/title-only
        // grading should only drop obvious SEO spam or blatantly off-topic links.
        const keep = preserveDeep
          ? !(fluff >= 0.80 && auth < 1.3) && rel >= 0.55
          : !(fluff >= 0.72 && auth < 1.6) && rel >= 0.85;
        return {
          ...e.source,
          domain: e.domain,
          detectedYearBucket: e.yearBucket,
          authorityScore: Number(auth.toFixed(2)),
          relevanceScore: Number(rel.toFixed(2)),
          fluffProb: fluff,
          qualityScore,
          keep,
        };
      });

      return {
        gradedBatch,
        inputTokens: res.usage?.total_input_tokens ?? 0,
        outputTokens: res.usage?.total_output_tokens ?? 0,
      };
    }),
  );
  const latencyMs = Date.now() - t0;

  const ranked: GradedResearchSource[] = batchResults.flatMap(b => b.gradedBatch);
  const totalInputTokens = batchResults.reduce((sum, b) => sum + b.inputTokens, 0);
  const totalOutputTokens = batchResults.reduce((sum, b) => sum + b.outputTokens, 0);

  ranked.sort((a, b) => b.qualityScore - a.qualityScore);

  const kept = ranked.filter(r => r.keep);
  const finalList = kept.length >= Math.min(minKeep, ranked.length)
    ? kept
    : ranked.slice(0, Math.min(minKeep, ranked.length));

  return {
    ranked,
    filtered: finalList.map(r => ({ uri: r.uri, title: r.title })),
    droppedCount: Math.max(0, ranked.length - finalList.length),
    latencyMs,
    inputTokens: totalInputTokens,
    outputTokens: totalOutputTokens,
  };
}

// ============================================================================
// 3. Calibrated Autonomy Consent Gate, Meeting Chunk Triage & Reminders Router
// ============================================================================

export interface AutonomyGateDecision {
  explicitCommandProb: number;
  transcriptionArtifactProb: number;
  needsConfirmationProb: number;
  recommendedPriority: "low" | "medium" | "high" | "urgent";
  priorityConfidence: number;
  allowAutoExecute: boolean;
  reason: string;
  latencyMs: number;
  inputTokens: number;
  outputTokens: number;
}

/**
 * Calibrated binary & priority safety gate sitting in front of Auto/Consent action execution.
 * Prevents casual musings, jokes, third-party remarks, or speech-to-text hallucinations from
 * auto-creating Calendar events, Tasks, or Reminders.
 */
export async function evaluateAutonomyGateWithDecisions(opts: {
  transcript: string;
  item: Pick<ActionItemRecord, "kind" | "title"> & Partial<Pick<ActionItemRecord, "notes" | "start" | "dueDate">>;
  autonomyMode: "manual" | "consent" | "auto";
  client?: DecisionsClientLike | null;
  apiKey?: string;
}): Promise<AutonomyGateDecision | null> {
  const client = opts.client ?? getDecisionsClient(opts.apiKey);
  if (!client) return null;

  const t0 = Date.now();
  const payload = {
    spoken_transcript: opts.transcript.slice(0, 1200),
    proposed_action: {
      kind: opts.item.kind,
      title: opts.item.title,
      notes: opts.item.notes || "",
      start: opts.item.start || "",
      dueDate: opts.item.dueDate || "",
    },
  };

  const res = await client.decisions.create({
    model: GEMINI_DECISION_MODEL,
    input: JSON.stringify(payload),
    questions: {
      is_explicit_command: {
        type: "noul",
        instructions: "Did the speaker in `spoken_transcript` explicitly intend or commit to create/execute `proposed_action` for themselves?",
        criteria: {
          true_description: "Direct request, clear personal commitment, or unambiguous scheduling/reminder/research instruction by the user.",
          false_description: "Casual daydreaming, hypothetical 'maybe someday', joking, quoting someone else's schedule, or unrelated remark.",
        },
      },
      is_transcription_artifact: {
        type: "noul",
        instructions: "Does `proposed_action` appear to be triggered by a speech-to-text mishearing, garbled words, or accidental background chatter?",
        criteria: {
          true_description: "Nonsensical wording, obvious STT homophone error, or garbled fragment with no coherent user intent.",
          false_description: "Coherent, natural spoken intent clearly matching the proposed action.",
        },
      },
      needs_human_confirmation: {
        type: "noul",
        instructions: "Is recording `proposed_action` in the user's private task list or personal calendar ambiguous or risky enough that it must pause for confirmation first?",
        criteria: {
          true_description: "Missing/ambiguous date or time, tentative or hypothetical intent, unclear wording, or inviting external attendees without explicit permission.",
          false_description: "Unambiguous, explicitly commanded personal task reminder, research query, or private calendar block with clear details.",
        },
      },
      recommended_priority: {
        type: "choice",
        instructions: "What priority tier best fits `proposed_action` given `spoken_transcript`?",
        criteria: {
          low: "Someday, optional, or low-stakes idea with no time pressure.",
          medium: "Normal day-to-day task, event, or research query.",
          high: "Important commitment, explicit near-term deadline, or emphasized priority.",
          urgent: "Immediate today/ASAP emergency, critical deadline, or blocking escalation.",
        },
      },
    },
  });

  const latencyMs = Date.now() - t0;
  const explicit = readNoul(res.answers, "is_explicit_command");
  const artifact = readNoul(res.answers, "is_transcription_artifact");
  const needsConfirm = readNoul(res.answers, "needs_human_confirmation");
  const prio = readChoice(res.answers, "recommended_priority", "medium");
  const validPrios = new Set(["low", "medium", "high", "urgent"]);
  const recommendedPriority = (validPrios.has(prio.choice) ? prio.choice : "medium") as "low" | "medium" | "high" | "urgent";

  let allowAutoExecute = false;
  let reason = "Manual mode requires explicit user approval.";
  if (opts.autonomyMode === "auto") {
    allowAutoExecute = explicit.prob >= 0.45 && artifact.prob < 0.65;
    reason = allowAutoExecute
      ? `Auto approved (explicit=${explicit.prob.toFixed(2)}, artifact=${artifact.prob.toFixed(2)})`
      : `Held by safety gate (explicit=${explicit.prob.toFixed(2)}, artifact=${artifact.prob.toFixed(2)})`;
  } else if (opts.autonomyMode === "consent") {
    allowAutoExecute = explicit.prob >= 0.78 && artifact.prob <= 0.25 && needsConfirm.prob <= 0.55;
    reason = allowAutoExecute
      ? `Consent auto-approved (explicit=${explicit.prob.toFixed(2)}, confirm=${needsConfirm.prob.toFixed(2)})`
      : `Held for user review (explicit=${explicit.prob.toFixed(2)}, confirm=${needsConfirm.prob.toFixed(2)}, artifact=${artifact.prob.toFixed(2)})`;
  }

  return {
    explicitCommandProb: explicit.prob,
    transcriptionArtifactProb: artifact.prob,
    needsConfirmationProb: needsConfirm.prob,
    recommendedPriority,
    priorityConfidence: prio.confidence,
    allowAutoExecute,
    reason,
    latencyMs,
    inputTokens: res.usage?.total_input_tokens ?? 0,
    outputTokens: res.usage?.total_output_tokens ?? 0,
  };
}

export interface MeetingChunkTriageDecision {
  hasDecisionProb: number;
  hasActionItemProb: number;
  hasOpenQuestionProb: number;
  isSmallTalkProb: number;
  shouldRunExtraction: boolean;
  latencyMs: number;
  inputTokens: number;
  outputTokens: number;
}

/**
 * Fast ~150 ms triage gate for 25-second Live Meeting Mode chunks.
 * Skips heavy generative JSON extraction on pure banter / audio-check / filler segments.
 */
export async function triageMeetingChunkWithDecisions(
  chunkDialogue: string,
  opts: { client?: DecisionsClientLike | null; apiKey?: string } = {},
): Promise<MeetingChunkTriageDecision | null> {
  const client = opts.client ?? getDecisionsClient(opts.apiKey);
  if (!client || !chunkDialogue.trim()) return null;

  const t0 = Date.now();
  const res = await client.decisions.create({
    model: GEMINI_DECISION_MODEL,
    input: chunkDialogue.slice(0, 2000),
    questions: {
      has_decision: {
        type: "noul",
        instructions: "Does this meeting excerpt contain a concrete decision, agreement, or chosen direction?",
        criteria: {
          true_description: "Participants agree on a plan, pick an option, approve a change, or finalize a policy.",
          false_description: "Only casual chat, status chatter, or unresolved brainstorming with no decision.",
        },
      },
      has_action_item: {
        type: "noul",
        instructions: "Does this meeting excerpt contain a concrete task, follow-up commitment, or assigned action item for someone?",
        criteria: {
          true_description: "Someone commits to or is asked to do a specific deliverable, fix, follow-up, or schedule item.",
          false_description: "No actionable work item or ownership commitment is stated.",
        },
      },
      has_open_question: {
        type: "noul",
        instructions: "Does this meeting excerpt raise an unresolved question, blocker, or open risk that needs follow-up?",
        criteria: {
          true_description: "A substantive unanswered technical, product, legal, or schedule question is raised.",
          false_description: "Only rhetorical/social questions like 'Can you hear me?' or 'How was your weekend?'.",
        },
      },
      is_small_talk: {
        type: "noul",
        instructions: "Is this meeting excerpt purely social small talk, audio/mic checks, greetings, or filler with no substantive meeting content?",
        criteria: {
          true_description: "Greetings, weather/weekend chatter, 'you're on mute', screen-sharing setup, or goodbye pleasantries only.",
          false_description: "Contains actual work discussion, decisions, tasks, metrics, or project questions.",
        },
      },
    },
  });

  const latencyMs = Date.now() - t0;
  const hasDecision = readNoul(res.answers, "has_decision").prob;
  const hasAction = readNoul(res.answers, "has_action_item").prob;
  const hasQuestion = readNoul(res.answers, "has_open_question").prob;
  const isSmallTalk = readNoul(res.answers, "is_small_talk").prob;
  const maxSignal = Math.max(hasDecision, hasAction, hasQuestion);
  const shouldRunExtraction = maxSignal >= 0.42 && !(isSmallTalk >= 0.85 && maxSignal < 0.6);

  return {
    hasDecisionProb: hasDecision,
    hasActionItemProb: hasAction,
    hasOpenQuestionProb: hasQuestion,
    isSmallTalkProb: isSmallTalk,
    shouldRunExtraction,
    latencyMs,
    inputTokens: res.usage?.total_input_tokens ?? 0,
    outputTokens: res.usage?.total_output_tokens ?? 0,
  };
}

export interface ReminderListRouteDecision {
  matchedListName: string | null;
  confidence: number;
  probabilities: Record<string, number>;
  latencyMs: number;
}

/**
 * Routes a spoken reminder item to the best matching Apple Reminders list (2..255 lists)
 * using a calibrated `choice` question paired with a `noul` scope gate.
 */
export async function routeReminderListWithDecisions(opts: {
  itemTitle: string;
  transcript?: string;
  availableLists: string[];
  client?: DecisionsClientLike | null;
  apiKey?: string;
}): Promise<ReminderListRouteDecision | null> {
  const client = opts.client ?? getDecisionsClient(opts.apiKey);
  const lists = [...new Set(opts.availableLists.map(s => s.trim()).filter(Boolean))].slice(0, 200);
  if (!client || lists.length < 2) return null;

  const keyToName = new Map<string, string>();
  const criteria: Record<string, string> = {};
  lists.forEach((name, idx) => {
    const key = `list_${idx}`;
    keyToName.set(key, name);
    criteria[key] = `Apple Reminders list named "${name}".`;
  });

  const t0 = Date.now();
  const res = await client.decisions.create({
    model: GEMINI_DECISION_MODEL,
    input: JSON.stringify({
      reminder_item: opts.itemTitle,
      spoken_context: (opts.transcript || "").slice(0, 400),
    }),
    questions: {
      target_list: {
        type: "choice",
        instructions: "Which Apple Reminders list best fits `reminder_item` given `spoken_context`?",
        criteria,
      },
    },
  });

  const ans = readChoice(res.answers, "target_list", "");
  const matched = ans.confidence >= 0.55 ? (keyToName.get(ans.choice) ?? null) : null;
  const namedProbs: Record<string, number> = {};
  for (const [k, p] of Object.entries(ans.probabilities)) {
    const label = keyToName.get(k);
    if (label) namedProbs[label] = p;
  }
  return {
    matchedListName: matched,
    confidence: ans.confidence,
    probabilities: namedProbs,
    latencyMs: Date.now() - t0,
  };
}

// ---- Built-In Deterministic Self-Check (Zero Network Required) -------------

if (import.meta.url && process.argv[1] === fileURLToPath(import.meta.url)) {
  (async () => {
    for (const noul of [0, 0.004, 0.997, 1]) {
      assert.equal(readNoul({ answer: { type: "noul", noul } }, "answer").prob, noul);
    }

    // 1. Stubbed Decisions client verifying Slides Visual QA parsing & threshold policy
    const mockSlideClient: DecisionsClientLike = {
      decisions: {
        create: async body => {
          const textBlock = Array.isArray(body.input) ? String((body.input[0] as any)?.text || "") : "";
          const isBad = textBlock.includes("recommendations_roadmap");
          return {
            answers: {
              has_text_overflow: { type: "noul", noul: isBad ? 0.91 : 0.04, confidence: isBad ? 0.91 : 0.96 },
              has_element_collision: { type: "noul", noul: isBad ? 0.78 : 0.03, confidence: isBad ? 0.78 : 0.97 },
              has_visual_crop_issue: { type: "noul", noul: 0.05, confidence: 0.95 },
              has_contrast_issue: { type: "noul", noul: 0.02, confidence: 0.98 },
              recommended_fix: {
                type: "choice",
                choice: isBad ? "shrink_body_text" : "clean",
                confidence: isBad ? 0.86 : 0.94,
                probabilities: isBad ? { shrink_body_text: 0.86, clean: 0.04 } : { clean: 0.94, shrink_body_text: 0.02 },
              },
              polish_score: {
                type: "score",
                score: isBad ? 1.1 : 3.7,
                confidence: 0.88,
                probabilities: {},
                legend: {},
              },
            },
            usage: { total_input_tokens: 420, total_output_tokens: 0, total_tokens: 420 },
          };
        },
      },
    };

    const slideResults = await evaluateSlideThumbnailsWithDecisions(
      [
        { slideId: "slide_01", layout: "cover", pngBase64: "AAAA" },
        { slideId: "slide_14", layout: "recommendations_roadmap", pngBase64: "BBBB" },
      ],
      { client: mockSlideClient },
    );
    assert.equal(slideResults.length, 2);
    assert.equal(slideResults[0].selectedIssue, null);
    assert.equal(slideResults[1].selectedIssue, "shrink_body_text");
    assert.equal(slideResults[1].outputTokens, 0);

    // 2. Source Authority & Freshness ranking + fluff dropping
    const mockSourceClient: DecisionsClientLike = {
      decisions: {
        create: async () => ({
          answers: {
            s1_auth: { type: "score", score: 2.9, confidence: 0.92 },
            s1_rel: { type: "score", score: 2.8, confidence: 0.91 },
            s1_fluff: { type: "noul", noul: 0.04, confidence: 0.96 },
            s2_auth: { type: "score", score: 0.4, confidence: 0.89 },
            s2_rel: { type: "score", score: 0.9, confidence: 0.82 },
            s2_fluff: { type: "noul", noul: 0.88, confidence: 0.88 },
          },
          usage: { total_input_tokens: 310, total_output_tokens: 0 },
        }),
      },
    };
    const graded = await gradeResearchSourcesWithDecisions(
      "Enterprise AI Agents 2026",
      [
        { uri: "https://cloud.google.com/architecture/ai-agents", title: "Google Cloud Architecture 2026" },
        { uri: "https://seo-blog.example.com/top-10-ai-2022", title: "Top 10 AI Tips 2022" },
      ],
      { currentYear: 2026, minKeep: 1, client: mockSourceClient },
    );
    assert.ok(graded);
    assert.equal(graded.filtered.length, 1);
    assert.equal(graded.droppedCount, 1);
    assert.equal(graded.filtered[0].uri, "https://cloud.google.com/architecture/ai-agents");
    assert.ok(graded.ranked[0].qualityScore > graded.ranked[1].qualityScore);

    // 2b. Deep Research parallel batching (>30 sources never silently truncated at 28)
    let batchCallCount = 0;
    const mockLargeDeepClient: DecisionsClientLike = {
      decisions: {
        create: async body => {
          batchCallCount++;
          const answers: Record<string, any> = {};
          for (const key of Object.keys(body.questions || {})) {
            const idxMatch = /^s(\d+)_(auth|rel|fluff)$/.exec(key);
            if (!idxMatch) continue;
            const idx = Number(idxMatch[1]);
            const kind = idxMatch[2];
            const isSpam = idx >= 41; // last 5 of 45 are blatant SEO spam
            if (kind === "auth") answers[key] = { type: "score", score: isSpam ? 0.4 : 2.3, confidence: 0.9 };
            else if (kind === "rel") answers[key] = { type: "score", score: isSpam ? 0.5 : 0.75, confidence: 0.85 };
            else answers[key] = { type: "noul", noul: isSpam ? 0.91 : 0.12, confidence: 0.9 };
          }
          return { answers, usage: { total_input_tokens: 450, total_output_tokens: 0 } };
        },
      },
    };
    const fortyFiveSources: GroundingSource[] = Array.from({ length: 45 }, (_, i) => ({
      uri: `https://research-${i + 1}.org/report-2026`,
      title: `Primary Study ${i + 1}`,
    }));
    const deepGraded = await gradeResearchSourcesWithDecisions(
      "AGI Transition & Labor Economics 2026",
      fortyFiveSources,
      { currentYear: 2026, maxSources: 48, minKeep: 24, preservePrimaryDeepResearch: true, client: mockLargeDeepClient },
    );
    assert.ok(deepGraded);
    assert.equal(batchCallCount, 2, "45 sources must run in 2 parallel batches (30 + 15) without truncating past 28");
    assert.equal(deepGraded.ranked.length, 45, "all 45 sources must be graded");
    assert.equal(deepGraded.filtered.length, 40, "all 40 credible Deep Research citations must be preserved while 5 spam sources are dropped");
    assert.equal(deepGraded.droppedCount, 5);
    assert.equal(deepGraded.inputTokens, 900);

    // 3. Autonomy Gate + Meeting Chunk Triage
    const mockAutonomyClient: DecisionsClientLike = {
      decisions: {
        create: async body => {
          const s = String(body.input || "");
          const isExplicit = s.includes("Schedule dentist");
          return {
            answers: {
              is_explicit_command: { type: "noul", noul: isExplicit ? 0.95 : 0.14, confidence: 0.95 },
              is_transcription_artifact: { type: "noul", noul: 0.03, confidence: 0.97 },
              needs_human_confirmation: { type: "noul", noul: isExplicit ? 0.12 : 0.88, confidence: 0.88 },
              recommended_priority: { type: "choice", choice: "high", confidence: 0.82, probabilities: { high: 0.82 } },
            },
            usage: { total_input_tokens: 180, total_output_tokens: 0 },
          };
        },
      },
    };

    const explicitRes = await evaluateAutonomyGateWithDecisions({
      transcript: "Schedule dentist appointment Friday at 3pm.",
      item: { kind: "calendarEvent", title: "Dentist Appointment", start: "2026-12-18T15:00:00" },
      autonomyMode: "consent",
      client: mockAutonomyClient,
    });
    assert.equal(explicitRes?.allowAutoExecute, true);
    assert.equal(explicitRes?.recommendedPriority, "high");

    const musingRes = await evaluateAutonomyGateWithDecisions({
      transcript: "I dunno, maybe someday I should think about seeing a dentist.",
      item: { kind: "calendarEvent", title: "Dentist Appointment" },
      autonomyMode: "consent",
      client: mockAutonomyClient,
    });
    assert.equal(musingRes?.allowAutoExecute, false);

    const mockMeetingClient: DecisionsClientLike = {
      decisions: {
        create: async body => {
          const isFiller = String(body.input || "").includes("on mute");
          return {
            answers: {
              has_decision: { type: "noul", noul: isFiller ? 0.02 : 0.89, confidence: 0.9 },
              has_action_item: { type: "noul", noul: isFiller ? 0.02 : 0.92, confidence: 0.92 },
              has_open_question: { type: "noul", noul: 0.1, confidence: 0.9 },
              is_small_talk: { type: "noul", noul: isFiller ? 0.96 : 0.05, confidence: 0.96 },
            },
            usage: { total_input_tokens: 120, total_output_tokens: 0 },
          };
        },
      },
    };

    const fillerTriage = await triageMeetingChunkWithDecisions(
      "Speaker 1: Hey can you hear me? Speaker 2: You're on mute, hold on.",
      { client: mockMeetingClient },
    );
    assert.equal(fillerTriage?.shouldRunExtraction, false);

    const workTriage = await triageMeetingChunkWithDecisions(
      "Speaker 1: Let's ship v2.1 on Friday. Speaker 2: I will update the Firestore rules by Wednesday.",
      { client: mockMeetingClient },
    );
    assert.equal(workTriage?.shouldRunExtraction, true);

    console.log("decisions self-check ✓");
  })();
}
