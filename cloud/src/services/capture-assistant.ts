// Unified conversational Math, Graphing/Visual, and direct Chat engine for typed Capture & Project chats.
// Reuses the exact same Gemini 4 Hydrogen MathML synthesizer and Nano Banana 3 graphing/image engine
// that power Live Companion — without polluting the Projects tab with fake research tasks.
import assert from "node:assert/strict";
import { fileURLToPath } from "node:url";
import { ThinkingLevel } from "@google/genai";
import type { RequestedArtifactKind, SessionMathExpression, SessionVisualRecord } from "../types";
import type { DataStore } from "./firebase";
import { createGenAIClient, WHITEPAPER_FAST_MODEL } from "./whitepaper";
import { cleanJsonString } from "../utils/server-utils";
import {
  generateLiveImageAsset,
  synthesizeMathFromLiveTurn,
  type LiveImageMode,
  type NormalizedLiveGeneratedImage,
  type NormalizedLiveMathExpression,
} from "./live-companion";

export type CaptureAssistantMode = "auto" | "math" | "visual" | "math_and_visual" | "chat";

export interface CaptureHistoryTurn {
  role: "user" | "assistant";
  text: string;
}

export interface CaptureAssistantInput {
  userId: string;
  sessionId?: string;
  message: string;
  history?: CaptureHistoryTurn[];
  lastMath?: SessionMathExpression | null;
  projectContext?: string;
  preferredMode?: CaptureAssistantMode;
  timeZone?: string;
}

export interface CaptureAssistantResult {
  kind: "math" | "visual" | "math_and_visual" | "chat" | "action_plan";
  reply: string;
  requestedArtifact?: RequestedArtifactKind;
  mathExpression?: NormalizedLiveMathExpression;
  image?: NormalizedLiveGeneratedImage;
  visual?: SessionVisualRecord;
}

export interface CaptureAssistantDeps {
  store?: DataStore;
  synthesizeMath?: typeof synthesizeMathFromLiveTurn;
  generateImage?: typeof generateLiveImageAsset;
  planVisualPrompt?: (opts: {
    message: string;
    history: CaptureHistoryTurn[];
    lastMath?: SessionMathExpression | null;
    projectContext?: string;
  }) => Promise<{ title: string; prompt: string; mode: LiveImageMode; aspectRatio: "1:1" | "4:3" | "3:4" | "16:9"; caption?: string }>;
  generateChatReply?: (opts: {
    message: string;
    history: CaptureHistoryTurn[];
    lastMath?: SessionMathExpression | null;
    projectContext?: string;
  }) => Promise<string>;
}

const STUDY_DECK_DELIVERABLE_RE = /\b(?:flashcard\s*deck|study\s*deck|quiz\s*deck|drill\s+cards?|spaced[- ]repetition\s+(?:deck|cards?|flashcards?)|active[- ]recall\s+(?:deck|quiz|cards?)|(?:make|create|build|generate)\s+(?:me\s+)?(?:a\s+|an\s+|some\s+)?(?:flashcards?|(?:flashcard|study|quiz|drill)\s*(?:deck|cards?|set))|quiz\s+me\s+on\b)\b/i;

const TUTORIAL_DELIVERABLE_RE = /\b(?:tutor\s+(?:these|this)\b|(?:create|make|build|generate)\s+(?:me\s+)?(?:a\s+)?(?:step[- ]by[- ]step\s+)?(?:tutorial|study\s+guide)\b|step[- ]by[- ]step\s+tutorial\b)\b/i;

const INTERACTIVE_EXPLAINER_DELIVERABLE_RE = /\b(?:interactive\s+(?:explainer|model|simulat(?:or|ion)|sandbox|workbench)|explorable\s+explanation|what[- ]if\s+simulat(?:or|ion))\b/i;

const KNOWLEDGE_MAP_DELIVERABLE_RE = /\b(?:knowledge\s+map|concept\s+(?:map|graph)|prerequisite\s+(?:graph|map|tree)|dependency\s+graph|causal\s+(?:map|graph)|argument\s+map|mind\s*map)\b/i;

const PRACTICE_EXAM_DELIVERABLE_RE = /\b(?:practice\s+(?:exam|test)|mock\s+(?:exam|test)|timed\s+(?:exam|quiz|test)|midterm\s+(?:exam|practice)|final\s+exam\s+practice|diagnostic\s+(?:exam|test))\b/i;

const DECISION_MATRIX_DELIVERABLE_RE = /\b(?:decision\s+matrix|weighted\s+matrix|trade[- ]?off\s+(?:matrix|workbench|table)|vendor\s+(?:matrix|scorecard)|pros?\s+and\s+cons?\s+matrix|comparison\s+scorecard)\b/i;

const ACTION_OR_PROJECT_RE = /\b(?:remind\s+me|add\s+(?:a\s+)?(?:reminder|task|todo|to-do|event)|schedule\s+(?:a|an|my|the)?|book\s+(?:a|an|my|the)?|put\s+(?:this|that|it)\s+on\s+my\s+calendar|on\s+my\s+(?:calendar|to-?do)|move\s+(?:the\s+)?\w+\s+to\s+\d|reschedule\b|research\b|deep\s+dive\b|write\s+(?:a\s+)?white\s*paper|white\s*paper\b|slide\s*deck|google\s+slides?\b|make\s+(?:\d+\s+|six\s+|ten\s+)?slides\b|create\s+(?:a\s+|an\s+)?(?:presentation|deck|spreadsheet|google\s+sheet|data\s+workbook|infographic|video\s+overview|explainer\s+video|parallax\s+story|tutorial|study\s+guide|flashcard\s*deck|study\s*deck|quiz\s*deck|flashcards?|drill\s+cards?|interactive\s+(?:explainer|simulat(?:or|ion)|model)|knowledge\s+map|concept\s+(?:map|graph)|mind\s*map|practice\s+(?:exam|test)|mock\s+(?:exam|test)|decision\s+matrix|weighted\s+matrix|trade[- ]?off\s+matrix)|build\s+(?:a\s+|an\s+)?(?:tutorial|study\s+guide|flashcard\s*deck|study\s*deck|quiz\s*deck|flashcards?|drill\s+cards?|interactive\s+(?:explainer|simulat(?:or|ion)|model)|knowledge\s+map|concept\s+(?:map|graph)|practice\s+(?:exam|test)|mock\s+(?:exam|test)|decision\s+matrix|weighted\s+matrix|trade[- ]?off\s+matrix)|tutor\s+(?:these|this)\b|make\s+(?:me\s+)?(?:a\s+|an\s+|some\s+)?(?:tutorial|flashcards?|flashcard\s*deck|study\s*deck|quiz\s*deck|drill\s+cards?|interactive\s+(?:explainer|simulat(?:or|ion))|knowledge\s+map|concept\s+map|practice\s+(?:exam|test)|mock\s+(?:exam|test)|decision\s+matrix)\b|flashcard\s*deck|study\s*deck|quiz\s+me\s+on\b|drill\s+cards?|interactive\s+(?:explainer|simulat(?:or|ion))|knowledge\s+map|concept\s+(?:map|graph)|prerequisite\s+(?:graph|map)|practice\s+(?:exam|test)|mock\s+(?:exam|test)|decision\s+matrix|weighted\s+matrix|trade[- ]?off\s+(?:matrix|workbench)|look\s+up\b|investigate\b)\b/i;

const VISUAL_GRAPH_RE = /\b(?:graph|chart|plot|visualize|visualise|sketch\s+(?:the\s+)?(?:graph|curve|parabola|function)|draw\s+(?:the\s+)?(?:graph|curve|parabola|function|chart|plot|diagram|picture|image|illustration)|generate\s+(?:an?\s+)?(?:image|picture|photo|illustration|diagram|chart|graph)|create\s+(?:an?\s+)?(?:image|picture|illustration|diagram|chart|graph)|render\s+(?:an?\s+)?(?:image|picture|graph|chart)|turn\s+(?:this|it|that)\s+into\s+(?:manga|anime|cartoon|black\s+and\s+white|sketch|watercolor|pixel\s+art))\b/i;

const MATH_VERB_RE = /\b(?:solve|factor|factorize|integrate|differentiate|derive|simplify|expand|evaluate|compute|calculate|find\s+the\s+(?:roots?|zeros?|x-?intercepts?|y-?intercept|vertex|derivative|integral|limit|slope|discriminant|solution|value|area|domain|range|eigenvalues?|determinant|inverse)|what\s+is\s+the\s+(?:integral|derivative|limit|vertex|discriminant|solution|value|root|square\s+root)|quadratic\s+(?:equation|formula)|system\s+of\s+equations|polynomial|inequality|matrix|calculus|algebra|trigonometry|logarithm)\b/i;

const MATH_SYMBOL_RE = /(?:[a-zA-Z]\s*=\s*[^=\n]*[+\-*/^]|[a-zA-Z]\^\d|\d+\s*[a-zA-Z]\s*[+\-]|\\(?:int|frac|sqrt|sum|lim|sin|cos|tan|log|ln)\b|\b(?:sin|cos|tan|log|ln|sqrt)\s*\([^)]+\)|\d+\s*[\^+\-*/×÷]\s*\d+\s*=)/i;

const STEP_BY_STEP_FOLLOWUP_RE = /\b(?:step\s+by\s+step|show\s+(?:me\s+)?(?:the\s+)?(?:steps?|solution|work|derivation)|walk\s+me\s+through(?:\s+(?:it|the\s+solution|the\s+steps))?|how\s+(?:do|did)\s+(?:you|we|i)\s+(?:solve|get|factor|find)\b|solve\s+(?:it|this|that)\b|vertex|roots?|zeros?|intercepts?|discriminant|quadratic\s+formula|complete\s+the\s+square|verify|check\s+the\s+(?:answer|roots|solution))\b/i;

export function detectRequestedCaptureArtifact(message: string): RequestedArtifactKind | undefined {
  const text = (message || "").trim();
  if (!text) return undefined;
  if (INTERACTIVE_EXPLAINER_DELIVERABLE_RE.test(text)) return "interactive_explainer";
  if (KNOWLEDGE_MAP_DELIVERABLE_RE.test(text)) return "knowledge_map";
  if (PRACTICE_EXAM_DELIVERABLE_RE.test(text)) return "practice_exam";
  if (DECISION_MATRIX_DELIVERABLE_RE.test(text)) return "decision_matrix";
  if (STUDY_DECK_DELIVERABLE_RE.test(text)) return "study_deck";
  if (TUTORIAL_DELIVERABLE_RE.test(text)) return "tutorial";
  if (/\b(?:parallax\s+story|2\.5d\s+(?:parallax\s+)?story)\b/i.test(text)) return "parallax_story";
  if (/\b(?:google\s+slides?|slide\s*deck|slides?\s+deck|make\s+(?:\d+\s+|six\s+|ten\s+)?slides\b|create\s+(?:a\s+)?(?:presentation|slide\s+deck))\b/i.test(text)) return "slides";
  if (/\b(?:infographic|visual\s+poster)\b/i.test(text)) return "infographic";
  if (/\b(?:video\s+overview|explainer\s+video|cinematic\s+video)\b/i.test(text)) return "video";
  if (/\b(?:google\s+sheet|spreadsheet|data\s+workbook)\b/i.test(text)) return "sheet";
  if (/\b(?:white\s*paper|deep\s+research)\b/i.test(text)) return "whitepaper";
  return undefined;
}

export function classifyCaptureAssistantIntent(
  message: string,
  opts: {
    preferredMode?: CaptureAssistantMode;
    hasPriorMath?: boolean;
    hasHistory?: boolean;
    hasProjectContext?: boolean;
  } = {},
): "math" | "visual" | "math_and_visual" | "chat" | "action_plan" {
  const text = (message || "").trim();
  if (!text) return "chat";

  if (opts.preferredMode === "math_and_visual") return "math_and_visual";
  if (opts.preferredMode === "visual") return "visual";
  if (opts.preferredMode === "math") return "math";
  if (opts.preferredMode === "chat") return "chat";

  const isStudioDeliverable =
    STUDY_DECK_DELIVERABLE_RE.test(text)
    || TUTORIAL_DELIVERABLE_RE.test(text)
    || INTERACTIVE_EXPLAINER_DELIVERABLE_RE.test(text)
    || KNOWLEDGE_MAP_DELIVERABLE_RE.test(text)
    || PRACTICE_EXAM_DELIVERABLE_RE.test(text)
    || DECISION_MATRIX_DELIVERABLE_RE.test(text)
    || /\b(?:google\s+slides?|slide\s*deck|white\s*paper|infographic|video\s+overview|spreadsheet|google\s+sheet|data\s+workbook|parallax\s+story|tutorial|study\s+guide|tutor\s+(?:these|this))\b/i.test(text);
  const wantsVisual = !isStudioDeliverable && VISUAL_GRAPH_RE.test(text);
  const wantsMath = MATH_VERB_RE.test(text)
    || MATH_SYMBOL_RE.test(text)
    || ((opts.hasPriorMath || opts.hasHistory) && STEP_BY_STEP_FOLLOWUP_RE.test(text));

  // Combined solve + graph/chart requests (e.g. "Solve and graph y=x^2-8x+15", "Factor and plot ...")
  // must produce BOTH the step-by-step MathML card AND the plotted graph!
  if (wantsVisual && (MATH_VERB_RE.test(text) || /\bstep\s+by\s+step\b/i.test(text))) {
    return "math_and_visual";
  }

  // Explicit graph/chart/plot/image requests without a solve verb
  // (e.g. "Now graph it", "Chart it", "Plot y = x^2 - 8x + 15").
  if (wantsVisual) {
    return "visual";
  }

  // Explicit calendar, reminder, task, or multi-source research / Studio deliverable requests
  // belong to Meeker's Action / Project pipeline.
  if (!opts.hasProjectContext && ACTION_OR_PROJECT_RE.test(text)) {
    return "action_plan";
  }

  // Explicit math solving, calculus, algebra, equations, or step-by-step follow-ups.
  if (wantsMath) {
    return "math";
  }

  return "chat";
}

function buildContextSummary(history: CaptureHistoryTurn[], lastMath?: SessionMathExpression | null, projectContext?: string): string {
  const blocks: string[] = [];
  if (projectContext?.trim()) {
    blocks.push(`Project context:\n${projectContext.trim().slice(0, 2400)}`);
  }
  if (lastMath) {
    const mathSummary = [
      `Most recent math solution (${lastMath.title}):`,
      lastMath.problemLatex ? `Problem: ${lastMath.problemLatex}` : "",
      lastMath.steps?.length
        ? `Steps:\n${lastMath.steps.map((s, i) => `${i + 1}. ${s.explanation}: ${s.latex}`).join("\n")}`
        : "",
      `Result: ${lastMath.resultLatex}`,
    ].filter(Boolean).join("\n");
    blocks.push(mathSummary);
  }
  const recent = history.slice(-8);
  if (recent.length > 0) {
    blocks.push(
      "Recent conversation:\n" + recent.map(t => `${t.role === "user" ? "User" : "Meeker"}: ${t.text.slice(0, 600)}`).join("\n"),
    );
  }
  return blocks.join("\n\n");
}

async function defaultPlanVisualPrompt(opts: {
  message: string;
  history: CaptureHistoryTurn[];
  lastMath?: SessionMathExpression | null;
  projectContext?: string;
}): Promise<{ title: string; prompt: string; mode: LiveImageMode; aspectRatio: "1:1" | "4:3" | "3:4" | "16:9"; caption?: string }> {
  const ai = createGenAIClient(45_000);
  const context = buildContextSummary(opts.history, opts.lastMath, opts.projectContext);
  const promptText = [
    "You are Meeker's visual & mathematical graphing planner.",
    "Convert the user's request (resolving pronouns like 'it', 'this', or 'that equation' from the conversation and most recent math solution) into an exact specification for Nano Banana 3 image generation.",
    "Return ONLY valid JSON:",
    "{",
    '  "mode": "graph" | "illustration",',
    '  "title": "Short crisp title (e.g. Graph of y = x² − 8x + 15)",',
    '  "aspect_ratio": "4:3" | "1:1" | "16:9",',
    '  "prompt": "Detailed mathematically exact specification. For graphs, explicitly include the exact equation, x-axis and y-axis numeric ranges, exact vertex coordinates, x-intercepts/roots, y-intercept, asymptotes or key inflection points, and tell the renderer to plot the smooth curve accurately through all key points with clean labels.",',
    '  "caption": "Short 1-sentence caption summarizing key points (e.g. Roots at (3, 0) and (5, 0), vertex at (4, −1), y-intercept at (0, 15).)"',
    "}",
    "",
    context,
    "",
    `User request: ${opts.message}`,
  ].join("\n");

  const response = await ai.models.generateContent({
    model: WHITEPAPER_FAST_MODEL,
    contents: [{ role: "user", parts: [{ text: promptText }] }],
    config: {
      responseMimeType: "application/json",
      temperature: 0.1,
      thinkingConfig: { thinkingLevel: ThinkingLevel.LOW },
    },
  });

  const raw = response.text || "";
  try {
    const parsed = JSON.parse(cleanJsonString(raw)) as Record<string, unknown>;
    const mode: LiveImageMode = String(parsed.mode || "").toLowerCase() === "illustration" ? "illustration" : "graph";
    const ar = String(parsed.aspect_ratio || "4:3");
    const aspectRatio: "1:1" | "4:3" | "3:4" | "16:9" =
      ar === "1:1" || ar === "3:4" || ar === "16:9" ? ar : "4:3";
    const title = String(parsed.title || "").trim().slice(0, 120)
      || (opts.lastMath?.problemLatex ? `Graph of ${opts.lastMath.problemLatex}` : "Mathematical Graph");
    const prompt = String(parsed.prompt || "").trim().slice(0, 1800) || opts.message;
    const caption = typeof parsed.caption === "string" && parsed.caption.trim()
      ? parsed.caption.trim().slice(0, 280)
      : undefined;
    return { title, prompt, mode, aspectRatio, caption };
  } catch {
    const eq = opts.lastMath?.problemLatex || opts.message;
    return {
      title: opts.lastMath?.problemLatex ? `Graph of ${opts.lastMath.problemLatex}` : "Mathematical Graph",
      prompt: `Plot ${eq} accurately on a clean 2D coordinate plane with numbered axes, gridlines, and clearly labeled intercepts, roots, and vertex.`,
      mode: "graph",
      aspectRatio: "4:3",
    };
  }
}

async function defaultGenerateChatReply(opts: {
  message: string;
  history: CaptureHistoryTurn[];
  lastMath?: SessionMathExpression | null;
  projectContext?: string;
}): Promise<string> {
  const ai = createGenAIClient(45_000);
  const context = buildContextSummary(opts.history, opts.lastMath, opts.projectContext);
  const instruction = [
    "You are Meeker, a fast, sharp, genuinely helpful personal assistant inside an iOS chat.",
    "Answer the user's message directly and conversationally. Do NOT echo back their request as a numbered list or tell them to create a project.",
    "Whenever your answer includes mathematical expressions, equations, variables, or formulas, format inline math with $...$ and standalone display equations with $$...$$ so Meeker renders native MathML.",
    "Keep your reply clear, concise, and immediately useful.",
  ].join(" ");

  const prompt = [context, `User: ${opts.message}`].filter(Boolean).join("\n\n");
  const response = await ai.models.generateContent({
    model: WHITEPAPER_FAST_MODEL,
    contents: [{ role: "user", parts: [{ text: prompt }] }],
    config: {
      systemInstruction: instruction,
      temperature: 0.3,
      thinkingConfig: { thinkingLevel: ThinkingLevel.LOW },
    },
  });
  return (response.text || "").trim() || "Let me know how you'd like to follow up on that.";
}

export async function runCaptureAssistant(
  input: CaptureAssistantInput,
  deps: CaptureAssistantDeps = {},
): Promise<CaptureAssistantResult> {
  const message = (input.message || "").trim();
  const history = (input.history ?? []).slice(-12);
  const intent = classifyCaptureAssistantIntent(message, {
    preferredMode: input.preferredMode,
    hasPriorMath: Boolean(input.lastMath),
    hasHistory: history.length > 0,
    hasProjectContext: Boolean(input.projectContext?.trim()),
  });

  if (intent === "action_plan") {
    const requestedArtifact = detectRequestedCaptureArtifact(message);
    return {
      kind: "action_plan",
      reply: "",
      ...(requestedArtifact ? { requestedArtifact } : {}),
    };
  }

  const persistVisualIfPossible = async (image: NormalizedLiveGeneratedImage): Promise<SessionVisualRecord | undefined> => {
    const assetId = `cap_vis_${image.id.replace(/[^a-zA-Z0-9_-]/g, "").slice(0, 18) || Date.now()}`;
    const ext = image.mimeType.includes("png") ? "png" : image.mimeType.includes("webp") ? "webp" : "jpg";
    if (!deps.store || !input.sessionId?.trim() || !image.imageBase64) return undefined;
    const buf = Buffer.from(image.imageBase64, "base64");
    if (buf.length === 0 || buf.length > 12 * 1024 * 1024) return undefined;
    try {
      await deps.store.saveWhitePaperAssetBlob(input.userId, input.sessionId.trim(), {
        assetId,
        fileName: `${assetId}.${ext}`,
        mimeType: image.mimeType || "image/jpeg",
        data: buf,
      });
    } catch (err) {
      console.warn("[capture-assistant] Failed to persist visual blob:", err instanceof Error ? err.message : String(err));
      // Do not return dangling assetId metadata when the blob failed to persist.
      return undefined;
    }
    return {
      id: image.id,
      assetId,
      title: image.title,
      mode: image.mode,
      mimeType: image.mimeType || "image/jpeg",
      createdAt: image.createdAt,
      ...(image.caption ? { caption: image.caption } : {}),
      ...(image.prompt ? { prompt: image.prompt.slice(0, 600) } : {}),
      ...(image.aspectRatio ? { aspectRatio: image.aspectRatio } : {}),
      ...(image.model ? { model: image.model } : {}),
    };
  };

  if (intent === "math_and_visual") {
    const solveMath = deps.synthesizeMath ?? synthesizeMathFromLiveTurn;
    const planVisual = deps.planVisualPrompt ?? defaultPlanVisualPrompt;
    const genImage = deps.generateImage ?? generateLiveImageAsset;
    const priorContext = buildContextSummary(history, input.lastMath, input.projectContext);

    const mathExpression = await solveMath({
      userText: message,
      previousUserText: priorContext || undefined,
      assistantText: "Solve this step by step in clean LaTeX.",
      videoFrame: null,
    }).catch(() => null);

    const effectiveMath = mathExpression ?? input.lastMath ?? null;
    const spec = await planVisual({
      message,
      history,
      lastMath: effectiveMath,
      projectContext: input.projectContext,
    });
    const image = await genImage({
      title: spec.title,
      prompt: spec.prompt,
      mode: spec.mode,
      aspectRatio: spec.aspectRatio,
      caption: spec.caption,
      videoFrame: null,
    });
    const visual = await persistVisualIfPossible(image);
    const reply = image.caption || mathExpression?.note || (mathExpression ? `Solved and graphed ${mathExpression.title}.` : `Here’s ${image.title}.`);
    return {
      kind: mathExpression ? "math_and_visual" : "visual",
      reply,
      ...(mathExpression ? { mathExpression } : {}),
      image,
      visual,
    };
  }

  if (intent === "visual") {
    const planVisual = deps.planVisualPrompt ?? defaultPlanVisualPrompt;
    const genImage = deps.generateImage ?? generateLiveImageAsset;
    const spec = await planVisual({
      message,
      history,
      lastMath: input.lastMath,
      projectContext: input.projectContext,
    });
    const image = await genImage({
      title: spec.title,
      prompt: spec.prompt,
      mode: spec.mode,
      aspectRatio: spec.aspectRatio,
      caption: spec.caption,
      videoFrame: null,
    });
    const visual = await persistVisualIfPossible(image);
    const reply = image.caption || `Here’s ${image.title}.`;
    return { kind: "visual", reply, image, visual };
  }

  if (intent === "math") {
    const solveMath = deps.synthesizeMath ?? synthesizeMathFromLiveTurn;
    const priorContext = buildContextSummary(history, input.lastMath, input.projectContext);
    const expr = await solveMath({
      userText: message,
      previousUserText: priorContext || undefined,
      assistantText: "Solve this step by step in clean LaTeX.",
      videoFrame: null,
    });
    if (expr) {
      const conciseReply = expr.note || `Solved ${expr.title}.`;
      return { kind: "math", reply: conciseReply, mathExpression: expr };
    }
    // Fall through cleanly to direct chat if Gemini determines it wasn't a math derivation.
  }

  const chatGen = deps.generateChatReply ?? defaultGenerateChatReply;
  const reply = await chatGen({
    message,
    history,
    lastMath: input.lastMath,
    projectContext: input.projectContext,
  });
  return { kind: "chat", reply };
}

// ---- Self-Check ------------------------------------------------------------

if (import.meta.url && process.argv[1] === fileURLToPath(import.meta.url)) {
  (async () => {
    const { InMemoryStore } = await import("./firebase");
    const store = new InMemoryStore();

    // 1. Intent classification checks
    assert.equal(classifyCaptureAssistantIntent("Solve y=x^2-8x+15"), "math");
    assert.equal(classifyCaptureAssistantIntent("Solve and graph y=x^2-8x+15"), "math_and_visual");
    assert.equal(classifyCaptureAssistantIntent("Factor and plot x^2 - 5x + 6"), "math_and_visual");
    assert.equal(classifyCaptureAssistantIntent("Show me the solution step by step", { hasHistory: true }), "math");
    assert.equal(classifyCaptureAssistantIntent("Find the integral of sin(x) dx"), "math");
    assert.equal(classifyCaptureAssistantIntent("Now graph it", { hasPriorMath: true }), "visual");
    assert.equal(classifyCaptureAssistantIntent("Now chart it", { hasPriorMath: true }), "visual");
    assert.equal(classifyCaptureAssistantIntent("Plot y = sin(x) from 0 to 2pi"), "visual");
    assert.equal(classifyCaptureAssistantIntent("Remind me to call Maya tomorrow"), "action_plan");
    assert.equal(classifyCaptureAssistantIntent("Schedule dinner with Sam at 7pm"), "action_plan");
    assert.equal(classifyCaptureAssistantIntent("Research top 10 EV SUVs and write a white paper"), "action_plan");
    assert.equal(classifyCaptureAssistantIntent("Why does this parabola open upward?", { hasPriorMath: true }), "chat");

    // 1a. Study Deck & Tutorial deliverable routing checks
    assert.equal(classifyCaptureAssistantIntent("Make a flashcard deck on CHEM 110 polyatomic ions"), "action_plan");
    assert.equal(detectRequestedCaptureArtifact("Make a flashcard deck on CHEM 110 polyatomic ions"), "study_deck");
    assert.equal(classifyCaptureAssistantIntent("Build a study deck for KINES 303 CPR ratios"), "action_plan");
    assert.equal(detectRequestedCaptureArtifact("Build a study deck for KINES 303 CPR ratios"), "study_deck");
    assert.equal(classifyCaptureAssistantIntent("Make flashcards for Weimar cinema"), "action_plan");
    assert.equal(detectRequestedCaptureArtifact("Make flashcards for Weimar cinema"), "study_deck");
    assert.equal(classifyCaptureAssistantIntent("Quiz me on polyatomic ions"), "action_plan");
    assert.equal(detectRequestedCaptureArtifact("Quiz me on polyatomic ions"), "study_deck");
    assert.equal(classifyCaptureAssistantIntent("Create drill cards for AHA BLS steps"), "action_plan");
    assert.equal(detectRequestedCaptureArtifact("Create drill cards for AHA BLS steps"), "study_deck");
    assert.equal(classifyCaptureAssistantIntent("Make a flashcard deck on sine graphs"), "action_plan");
    assert.equal(detectRequestedCaptureArtifact("Create a tutorial on CHEM 110 stoichiometry"), "tutorial");
    const studyDeckResult = await runCaptureAssistant(
      { userId: "u_cap", message: "Make a flashcard deck on CHEM 110 polyatomic ions" },
      { store },
    );
    assert.equal(studyDeckResult.kind, "action_plan");
    assert.equal(studyDeckResult.requestedArtifact, "study_deck");

    // 1b. Combined "Solve and graph y=x^2-8x+15" returns BOTH mathExpression AND image/visual!
    let plannedWithMath: SessionMathExpression | null | undefined;
    const combined = await runCaptureAssistant(
      { userId: "u_cap", sessionId: "sess_cap_combo", message: "Solve and graph y=x^2-8x+15" },
      {
        store,
        synthesizeMath: async () => ({
          id: "math_combo_1",
          title: "Solving a Quadratic Equation",
          problemLatex: "y = x^2 - 8x + 15",
          resultLatex: "x = 3 \\quad \\text{or} \\quad x = 5",
          steps: [
            { id: "c1", explanation: "Set y to 0.", latex: "x^2 - 8x + 15 = 0" },
            { id: "c2", explanation: "Factor.", latex: "(x - 3)(x - 5) = 0" },
          ],
          createdAt: new Date().toISOString(),
        }),
        planVisualPrompt: async opts => {
          plannedWithMath = opts.lastMath;
          return {
            title: "Graph of y = x² − 8x + 15",
            prompt: "Plot parabola y = x^2 - 8x + 15 with roots (3,0), (5,0), vertex (4,-1).",
            mode: "graph",
            aspectRatio: "4:3",
            caption: "Roots at (3, 0) and (5, 0), vertex at (4, −1).",
          };
        },
        generateImage: async opts => ({
          id: "img_combo_1",
          title: opts.title,
          caption: opts.caption,
          prompt: opts.prompt,
          mode: opts.mode,
          mimeType: "image/jpeg",
          imageBase64: Buffer.from("fake-combo-graph").toString("base64"),
          aspectRatio: opts.aspectRatio,
          createdAt: new Date().toISOString(),
        }),
      },
    );
    assert.equal(combined.kind, "math_and_visual");
    assert.ok(combined.mathExpression && combined.mathExpression.steps.length === 2, "Combined request must include step-by-step mathExpression");
    assert.ok(combined.image && combined.visual, "Combined request must also include graph image & visual record");
    assert.equal(plannedWithMath?.id, "math_combo_1", "Graph planner must receive the freshly solved mathExpression");

    // 2. End-to-end "Solve y=x^2-8x+15" -> "Now chart it"
    const solved = await runCaptureAssistant(
      { userId: "u_cap", sessionId: "sess_cap_1", message: "Solve y=x^2-8x+15" },
      {
        store,
        synthesizeMath: async () => ({
          id: "math_cap_1",
          title: "Solving a Quadratic Equation",
          problemLatex: "y = x^2 - 8x + 15",
          resultLatex: "x = 3 \\quad \\text{or} \\quad x = 5",
          steps: [
            { id: "s1", explanation: "Set y equal to zero.", latex: "x^2 - 8x + 15 = 0" },
            { id: "s2", explanation: "Factor the quadratic.", latex: "(x - 3)(x - 5) = 0" },
          ],
          note: "Vertex is at (4, -1) and y-intercept is at (0, 15).",
          createdAt: new Date().toISOString(),
        }),
      },
    );
    assert.equal(solved.kind, "math");
    assert.equal(solved.mathExpression?.title, "Solving a Quadratic Equation");
    assert.equal(solved.mathExpression?.steps.length, 2);

    const charted = await runCaptureAssistant(
      {
        userId: "u_cap",
        sessionId: "sess_cap_1",
        message: "Now chart it",
        history: [{ role: "user", text: "Solve y=x^2-8x+15" }],
        lastMath: solved.mathExpression,
      },
      {
        store,
        planVisualPrompt: async ({ lastMath }) => {
          assert.equal(lastMath?.problemLatex, "y = x^2 - 8x + 15");
          return {
            title: "Graph of y = x² − 8x + 15",
            prompt: "Plot y = x^2 - 8x + 15 with roots (3, 0) and (5, 0), vertex (4, -1), y-intercept (0, 15).",
            mode: "graph",
            aspectRatio: "4:3",
            caption: "Parabola opening upward with roots at (3, 0) and (5, 0).",
          };
        },
        generateImage: async opts => ({
          id: "img_cap_1",
          title: opts.title,
          prompt: opts.prompt,
          mode: opts.mode,
          mimeType: "image/jpeg",
          imageBase64: Buffer.from("fake-jpeg-bytes").toString("base64"),
          aspectRatio: opts.aspectRatio,
          caption: opts.caption,
          createdAt: new Date().toISOString(),
        }),
      },
    );
    assert.equal(charted.kind, "visual");
    assert.equal(charted.image?.mode, "graph");
    assert.ok(charted.visual?.assetId);
    const savedBlob = await store.getWhitePaperAssetBlob("u_cap", "sess_cap_1", charted.visual!.assetId);
    assert.equal(savedBlob?.data.toString("utf8"), "fake-jpeg-bytes");

    const chatFollowUp = await runCaptureAssistant(
      {
        userId: "u_cap",
        sessionId: "sess_cap_1",
        message: "Why does it open upward?",
        lastMath: solved.mathExpression,
      },
      {
        store,
        generateChatReply: async () => "Because the leading coefficient $a = 1 > 0$.",
      },
    );
    assert.equal(chatFollowUp.kind, "chat");
    assert.ok(chatFollowUp.reply.includes("$a = 1 > 0$"));

    // v3.0.0 peer studio deliverable routing checks (never hijacked by visual graph or matrix math!)
    assert.equal(classifyCaptureAssistantIntent("Build an interactive explainer for supply and demand"), "action_plan");
    assert.equal(detectRequestedCaptureArtifact("Build an interactive explainer for supply and demand"), "interactive_explainer");
    assert.equal(classifyCaptureAssistantIntent("Create a knowledge map of thermodynamics"), "action_plan");
    assert.equal(detectRequestedCaptureArtifact("Create a knowledge map of thermodynamics"), "knowledge_map");
    assert.equal(classifyCaptureAssistantIntent("Create a concept graph for cell biology"), "action_plan");
    assert.equal(detectRequestedCaptureArtifact("Create a concept graph for cell biology"), "knowledge_map");
    assert.equal(classifyCaptureAssistantIntent("Make a practice exam for organic chemistry"), "action_plan");
    assert.equal(detectRequestedCaptureArtifact("Make a practice exam for organic chemistry"), "practice_exam");
    assert.equal(classifyCaptureAssistantIntent("Create a decision matrix comparing EVs"), "action_plan");
    assert.equal(detectRequestedCaptureArtifact("Create a decision matrix comparing EVs"), "decision_matrix");

    console.log("capture-assistant self-check ✓");
  })();
}
