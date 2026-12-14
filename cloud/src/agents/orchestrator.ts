// Master Orchestrator: SequentialAgent coordinating proofread -> parallel(summary, intent) -> chrono date pass.
import assert from "node:assert/strict";
import { fileURLToPath } from "node:url";
import { BaseAgent, SequentialAgent, ParallelAgent, Runner, createEvent, createEventActions } from "@google/adk";
import type { Event, InvocationContext } from "@google/adk";
import { nextAttempt, classifyError, sleep, sessionService, proofreader, liveSummarizer, intentClassifier } from "./agents";
import { buildProofreadPrompt, parseProofread } from "./transcriber";
import { applyCorrections, cleanJsonString, resolvePlanDates } from "../utils/server-utils";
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

export const DEFAULT_ORCHESTRATOR_TIMEOUT_MS = Number(process.env.ORCHESTRATOR_TIMEOUT_MS) || 45_000;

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

const planResolver = () => new Step("plan_resolver", (s) => {
  const raw = s.planRaw;
  if (raw == null) return {};
  const { parsed, parseError } = safeParsePlanJson(raw);
  const resolved = resolvePlanDates(parsed, String(s.refISO ?? ""));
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

    // withTimeout resolves fast work and rejects hung promises
    assert.equal(await withTimeout(Promise.resolve(42), 200, "fast"), 42);
    await assert.rejects(
      () => withTimeout(new Promise(() => {}), 25, "stalled-stage"),
      /stalled-stage timed out after 25ms/,
    );

    console.log("orchestrator self-check ✓");
  })();
}
