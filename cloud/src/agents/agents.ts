// Specialist ADK LlmAgent factories + runner & retry engine.
import assert from "node:assert/strict";
import { fileURLToPath } from "node:url";
import { LlmAgent, Gemini, Runner, InMemorySessionService, GOOGLE_SEARCH } from "@google/adk";
import type { ReadonlyContext } from "@google/adk";
import { z } from "zod";
import { SKILLS, skillSchemaProperties } from "./skills";
import { PROOFREAD_CORRECT_INSTRUCTION, buildProofreadPrompt } from "./transcriber";
import { getMemoryService, memoryBankBeforeModelCallback } from "../services/memory";
import { emitAdkEvent } from "../services/adk-events";

try { (process as any).loadEnvFile?.(); } catch {}

export const MODEL = process.env.GEMINI_MODEL || process.env.MODEL || "gemini-3.8-flash";

// Default to Vertex AI ADC on GCP/Cloud Run unless explicitly disabled for API-key local mode.
if (process.env.GOOGLE_GENAI_USE_VERTEXAI !== "false") {
  process.env.GOOGLE_GENAI_USE_VERTEXAI = "true";
}

const corrected = (ctx: ReadonlyContext) => ctx.state.get<string>("corrected") ?? "";

// 40-word rolling window keeps classifier token cost flat however long the brain dump runs;
// older context arrives via liveSummary and Vertex AI Memory Bank.
const recentWindow = (ctx: ReadonlyContext): string => {
  const text = corrected(ctx), words = text.trim().split(/\s+/);
  return words.length <= 40 ? text : "..." + words.slice(-40).join(" ");
};

export function createGeminiModel(): Gemini {
  return new Gemini({ model: MODEL });
}

export type AgentFactory = () => LlmAgent;

export const liveSummarizer: AgentFactory = () => new LlmAgent({
  name: "live_summarizer",
  model: createGeminiModel(),
  instruction: (ctx) => `You are a real-time summarizing assistant for Meeker, a mobile voice-to-action app capturing unfiltered spoken thoughts.
Analyze the draft thoughts and extract a crisp Markdown outline. Output ONLY the outline.

FORMAT:
- Top-level "-" for standalone points; two-space indented "-" only for facts directly supporting the point above (max 2 levels).
- Use "1." "2." "3." ONLY for genuine sequences or steps the speaker gave.
- Bold is rare (at most one short fragment per bullet: a committed date, number, owner, or decision). Never bold topic labels or whole sentences.
- Use *italics* only for uncertainty ("*maybe* Thursday").
- No headings, no topic labels with colons ("**Budget**: ..."), no trailing summary.

Raw draft thoughts:
"${corrected(ctx)}"`,
  outputKey: "summary",
  includeContents: "none",
});

export const proofreader: AgentFactory = () => new LlmAgent({
  name: "proofreader",
  model: createGeminiModel(),
  instruction: (ctx) =>
    `${PROOFREAD_CORRECT_INSTRUCTION}\n\n${buildProofreadPrompt(ctx.state.get<string>("rawText") ?? "").contents}`,
  generateContentConfig: { responseMimeType: "application/json" },
  outputKey: "proofRaw",
  includeContents: "none",
});

export const groundedSearcher: AgentFactory = () => new LlmAgent({
  name: "grounded_searcher",
  model: createGeminiModel(),
  instruction: [
    "You are Meeker's senior personal research analyst.",
    "Always use Google Search to gather up-to-date, accurate facts, figures, locations, dates, and comparisons.",
    "Deliver publication-quality GitHub-Flavored Markdown briefs that read like an executive memo — crisp headings, bold lead-in bullets, Markdown comparison tables when weighing options, blockquotes for standout insights, and concrete next steps.",
    "Follow the exact CONDENSED / DETAILED output format requested in the user prompt.",
  ].join(" "),
  tools: [GOOGLE_SEARCH],
});

export const audioTranscriber: AgentFactory = () => new LlmAgent({
  name: "audio_transcriber",
  model: createGeminiModel(),
  instruction: `Transcribe the spoken audio verbatim. If multiple distinct speakers are talking, separate turns and prefix each turn with a speaker label ('Speaker 1: ...', 'Speaker 2: ...', or their spoken names). If only one person is speaking, transcribe verbatim without labels. Return only the transcribed speech with no markdown or commentary. If silent, return empty string.`,
  includeContents: "none",
});

export const memoryAnswerer: AgentFactory = () => new LlmAgent({
  name: "memory_answerer",
  model: createGeminiModel(),
  instruction: "You are Meeker's personal memory assistant. Based strictly on the user's past session memories provided in the prompt, answer their question clearly and concisely (1-2 sentences, suitable to be spoken aloud by Siri or shown on an iOS widget). If the memories don't contain the answer, say so briefly.",
  includeContents: "default",
});

export const dailyBriefingSynthesizer: AgentFactory = () => new LlmAgent({
  name: "daily_briefing_synthesizer",
  model: createGeminiModel(),
  instruction: `You are Meeker's personal executive organizer generating a calm, energizing daily briefing for an iOS Today view and Lock Screen widget.
Return ONLY valid JSON:
{
  "headline": "<max 60 chars punchy summary of the day>",
  "focusBullets": ["<actionable bullet 1>", "<actionable bullet 2>", "<actionable bullet 3>"]
}
Rules:
- Keep headline under 60 characters so it fits cleanly on an iOS widget.
- Return 2-4 crisp focus bullets highlighting top priorities, time-sensitive commitments, or calendar conflicts.
- Never invent tasks or events not present in the input.`,
  generateContentConfig: { responseMimeType: "application/json" },
  includeContents: "default",
});

const analyzeCriteriaText = [
  {
    key: "ideasSummary",
    body: `(string) 3-5 flat "-" lines answering "so what was that about?" — the distilled meaning, NOT a copy of the bullet summary.
- At most 5 lines, top-level "-" only, no indentation or numbering.
- Consolidate facets of one idea into ONE line.
- Do NOT restate individual calendar events, tasks, or search queries.
- Bold at most ONE short fragment in the WHOLE list (the single hardest commitment).`,
  },
  ...SKILLS.map(s => ({ key: s.name, body: s.description })),
].map((e, i) => `${i + 1}. "${e.key}": ${e.body}`).join("\n");

const analyzeOutputSchema = z.object({
  ideasSummary: z.string().describe("3-5 flat, standalone takeaways capturing the distilled meaning of the session."),
  ...skillSchemaProperties(),
});

export const intentClassifier: AgentFactory = () => new LlmAgent({
  name: "intent_classifier",
  model: createGeminiModel(),
  instruction: (ctx) => `You are Meeker's high-fidelity intent parsing engine for an iOS voice-to-action personal assistant.
Analyze the spoken brain dump or multi-speaker dialogue and categorize segments into structured action buckets.
Be proactive in catching commitments, to-dos, appointments, follow-ups, and searchable questions.
If speaker labels exist ('You:', 'Alice:', 'Speaker 1:'), populate 'assignee', 'requestedBy', and 'speaker'.

Bullet Point Summary: "${ctx.state.get<string>("liveSummary") ?? ""}"

You MUST output strictly a JSON object with these keys and criteria:

${analyzeCriteriaText}

CRITICAL: Return empty arrays [] when no items match a category. Return ONLY valid JSON.

Current Time context: ${ctx.state.get<string>("refISO") ?? ""}

Stream of thoughts (Active Recent Window):
"${recentWindow(ctx)}"`,
  outputSchema: analyzeOutputSchema,
  outputKey: "planRaw",
  includeContents: "none",
  disallowTransferToParent: true,
  disallowTransferToPeers: true,
  beforeModelCallback: memoryBankBeforeModelCallback,
});

// ---- Runner & Bounded Backoff ----------------------------------------------

export const nextAttempt = (attempt: number, statedDelayS: number | null): number | null =>
  attempt >= 3 ? null : statedDelayS ?? 15 * attempt;

export const sessionService = new InMemorySessionService();
export const sleep = (ms: number) => new Promise(r => setTimeout(r, ms));

export function classifyError(errEvent: { errorCode?: unknown; errorMessage?: unknown }) {
  const msg = String(errEvent.errorMessage || "");
  const isQuota = String(errEvent.errorCode) === "429" || msg.includes("RESOURCE_EXHAUSTED");
  const isOverload = String(errEvent.errorCode) === "503" || ["overloaded", "high demand"].some(s => msg.includes(s));
  const stated = Number(msg.match(/retryDelay[^0-9]*(\d+)/)?.[1]) || null;
  const isAuth = /default credentials|invalid_grant|reauth|UNAUTHENTICATED|PERMISSION_DENIED/i.test(msg);
  return { msg, isQuota, isOverload, isAuth, stated };
}

export async function askAgent(
  make: AgentFactory,
  input: string | any[],
  options?: { userId?: string },
): Promise<{ text: string; grounding?: any }> {
  const parts = typeof input === "string" ? [{ text: input }] : input;
  for (let attempt = 1; ; attempt++) {
    const agent = make();
    const runner = new Runner({ appName: "meeker", agent, sessionService, memoryService: getMemoryService() });
    let out = "";
    let grounding: any;
    let errEvent: any = null;
    const effectiveUserId = options?.userId || "local";
    for await (const ev of runner.runEphemeral({
      userId: effectiveUserId,
      newMessage: { role: "user", parts },
    })) {
      emitAdkEvent(ev, effectiveUserId);
      if (ev.errorCode && String(ev.errorCode).toUpperCase() !== "STOP") errEvent = ev;
      const t = ev.content?.parts?.map((p: any) => p.text).filter(Boolean).join("") ?? "";
      if (t) out = t;
      if (ev.groundingMetadata?.groundingChunks?.length) {
        grounding = ev.groundingMetadata;
      } else if (ev.groundingMetadata && !grounding) {
        grounding = ev.groundingMetadata;
      }
    }
    if (!errEvent) return { text: out, grounding };

    const { msg, isQuota, isOverload, stated } = classifyError(errEvent);
    const sleepS = isQuota || isOverload ? nextAttempt(attempt, stated) : null;
    if (sleepS == null) throw new Error(`Model error ${errEvent.errorCode}: ${msg.slice(0, 200)}`);
    await sleep(sleepS * 1000);
  }
}

if (import.meta.url && process.argv[1] === fileURLToPath(import.meta.url)) {
  process.env.GOOGLE_CLOUD_PROJECT ||= "meeker-selfcheck";
  process.env.GOOGLE_CLOUD_LOCATION ||= "global";
  (async () => {
    assert.equal(nextAttempt(1, null), 15);
    assert.equal(nextAttempt(2, null), 30);
    assert.equal(nextAttempt(3, null), null);
    assert.equal(nextAttempt(1, 19), 19);
    assert.ok(liveSummarizer().canonicalModel instanceof Gemini);
    assert.equal(intentClassifier().canonicalBeforeModelCallbacks.length, 1);
    assert.ok(dailyBriefingSynthesizer().canonicalModel instanceof Gemini);
    console.log("agents self-check ✓");
  })();
}
