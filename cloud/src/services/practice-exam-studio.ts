// Timed Practice Exam & Auto-Graded Diagnostics Studio (`practice_exam`)
//   - Generates exam-grade assessments from project sources (MCQ, Numeric/Symbolic, Short Answer,
//     Free-Response Ink, Clinical/Lab Vignettes)
//   - Deterministic + numeric tolerance/sig-fig + optional Gemini multimodal ink/rubric auto-grader
//   - Topic & error-taxonomy diagnostics (conceptual | calculation | sig_fig | misread)
//   - Printable US-Letter Exam Packet + Separate Answer Key HTML, nonce-CSP Web Exam Runner,
//     and 1-tap weak-spot remediation into Study Deck or Tutorial Drill
// Self-check: npx tsx src/services/practice-exam-studio.ts
import assert from "node:assert/strict";
import crypto from "node:crypto";
import { fileURLToPath } from "node:url";
import vm from "node:vm";
import { ThinkingLevel } from "@google/genai";
import type {
  ActionItemRecord,
  PracticeExamErrorCategory,
  PracticeExamMode,
  PracticeExamQuestionKind,
  PracticeExamVariant,
  ReportStyle,
  TutorialSubject,
  WhitePaperPracticeExamStatus,
  WhitePaperReport,
} from "../types";
import { cleanJsonString, safeSeg } from "../utils/server-utils";
import { registerStudioJob } from "../utils/resilience";
import { InMemoryStore, type DataStore } from "./firebase";
import { normalizeReportStyle } from "./report-html";
import { resolveVisualTheme, type VisualThemeDefinition } from "./visual-themes";
import {
  WHITEPAPER_AUTHOR_MODEL,
  WHITEPAPER_FAST_MODEL,
  buildProjectKnowledgeContext,
  createGenAIClient,
  slugifyTitle,
} from "./whitepaper";
import {
  generateStudyDeckForReport,
  normalizeStudySubject,
  renderStudyLatexToMathML,
  renderStudyMathProseToHtml,
} from "./study-deck-studio";
import { generateTutorialForReport } from "./tutorial-studio";
import { gradeBalancedChemicalEquation } from "./chemistry-reference";
import { notifyUserJobCompletePush } from "./push-notifications";
import { emitUserSyncEvent } from "./sync-events";

export const MAX_PRACTICE_EXAM_VARIANTS = 6;
export const EXAM_CSP_NONCE_TOKEN = "__MEEKER_EXAM_NONCE__";

export interface PracticeExamQuestion {
  id: string;
  number: number;
  kind: PracticeExamQuestionKind;
  topic: string;
  points: number;
  prompt: string;
  promptLatex?: string;
  choices?: string[];
  correctChoiceIndex?: number;
  expectedNumeric?: number;
  tolerance?: number;
  requiredSigFigs?: number;
  unit?: string;
  expectedEquation?: string;
  requireReducedCoefficients?: boolean;
  rubricKeywords?: string[];
  modelAnswer: string;
  explanation: string;
  commonTrap?: string;
  sourceRef?: string;
}

export interface PracticeExamSpec {
  title: string;
  subtitle: string;
  mode: PracticeExamMode;
  subject: Exclude<TutorialSubject, "auto">;
  timeLimitMinutes: number;
  totalPoints: number;
  passingPercent: number;
  instructions: string;
  questions: PracticeExamQuestion[];
}

export interface PracticeExamAttemptAnswer {
  questionId: string;
  selectedChoiceIndex?: number;
  textAnswer?: string;
  inkImageBase64?: string;
  flagged?: boolean;
  secondsSpent?: number;
}

export interface PracticeExamQuestionGrade {
  questionId: string;
  number: number;
  topic: string;
  kind: PracticeExamQuestionKind;
  pointsEarned: number;
  pointsPossible: number;
  correct: boolean;
  errorCategory?: PracticeExamErrorCategory;
  feedback: string;
  modelAnswer: string;
  explanation: string;
}

export interface PracticeExamTopicBreakdown {
  topic: string;
  earned: number;
  possible: number;
  percent: number;
}

export interface PracticeExamAttemptResult {
  attemptId: string;
  variantId: string;
  submittedAt: string;
  elapsedSeconds: number;
  scorePoints: number;
  totalPoints: number;
  scorePercent: number;
  passed: boolean;
  questionGrades: PracticeExamQuestionGrade[];
  topicBreakdown: PracticeExamTopicBreakdown[];
  errorBreakdown: Record<PracticeExamErrorCategory, number>;
  weakTopics: string[];
  summaryFeedback: string;
}

const activePracticeExamJobs = new Map<string, Promise<void>>();

function escapeHtml(s: unknown): string {
  return String(s ?? "")
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&#39;");
}

export function briefPracticeExamReportIdForItem(actionItemId: string): string {
  return `wp_exam_${safeSeg(actionItemId, "item")}`.slice(0, 64);
}

export function isPracticeExamJobInFlight(userId: string, reportId: string): boolean {
  return activePracticeExamJobs.has(`${userId}::${reportId}::practice_exam`);
}

export function normalizePracticeExamMode(raw?: string | null): PracticeExamMode {
  const c = String(raw || "").trim().toLowerCase();
  if (c === "quiz" || c === "midterm" || c === "final" || c === "clinical_practical") return c;
  if (c === "practical" || c === "clinical" || c === "checkoff") return "clinical_practical";
  if (c === "comprehensive") return "final";
  return "midterm";
}

export function resolvePracticeExamSubject(
  requestedSubject?: string | null,
  reportTutorialSubject?: string | null,
): Exclude<TutorialSubject, "auto"> {
  const requested = normalizeStudySubject(requestedSubject);
  if (requested !== "auto") return requested;
  const inherited = normalizeStudySubject(reportTutorialSubject);
  if (inherited !== "auto") return inherited;
  return "stem";
}

export function defaultTimeLimitForMode(mode: PracticeExamMode): number {
  switch (mode) {
    case "quiz": return 15;
    case "midterm": return 45;
    case "final": return 90;
    case "clinical_practical": return 30;
  }
}

export function defaultQuestionCountForMode(mode: PracticeExamMode): number {
  switch (mode) {
    case "quiz": return 8;
    case "midterm": return 12;
    case "final": return 18;
    case "clinical_practical": return 10;
  }
}

export function practiceExamModeLabel(mode: PracticeExamMode): string {
  switch (mode) {
    case "quiz": return "Timed Quiz";
    case "midterm": return "Midterm Exam";
    case "final": return "Final Exam";
    case "clinical_practical": return "Clinical Practical";
  }
}

export function getPracticeExamVariant(
  report: WhitePaperReport,
  requestedVariantId?: string,
): PracticeExamVariant | undefined {
  const variants = Array.isArray(report.practiceExamVariants) ? report.practiceExamVariants : [];
  if (variants.length === 0) return undefined;
  const clean = String(requestedVariantId || "").trim();
  if (clean) {
    const hit = variants.find(v => v.id === clean);
    if (hit) return hit;
  }
  if (report.practiceExamActiveVariantId) {
    const active = variants.find(v => v.id === report.practiceExamActiveVariantId);
    if (active) return active;
  }
  return variants[variants.length - 1];
}

export function injectPracticeExamNonce(html: string, nonce: string): string {
  return html.split(EXAM_CSP_NONCE_TOKEN).join(nonce);
}

// ---- 1. Deterministic Numeric & Significant-Figure Utilities ---------------

const SUPERSCRIPT_EXP_MAP: Record<string, string> = {
  "\u2070": "0",
  "\u00b9": "1",
  "\u00b2": "2",
  "\u00b3": "3",
  "\u2074": "4",
  "\u2075": "5",
  "\u2076": "6",
  "\u2077": "7",
  "\u2078": "8",
  "\u2079": "9",
  "\u207a": "+",
  "\u207b": "-",
};

const SUPERSCRIPT_TEN_RE = /(?<![\d.eE]|[eE][+-])10(?:\^([+-]?))?([\u207a\u207b]?[\u2070\u00b9\u00b2\u00b3\u2074-\u2079]+)/g;
const FRAC_NUMERIC_RE = /^([+-]?(?:\d+(?:\.\d*)?|\.\d+))\s*\/\s*([+-]?(?:\d+(?:\.\d*)?|\.\d+))/;
const BASE10_SCI_RE = /(?<![\d.eE]|[eE][+-])([+-]?(?:\d+(?:\.\d*)?|\.\d+))\s*(?:[\u00d7xX*\u00b7\u22c5]|\\times|\\cdot)\s*10\s*\^\s*(?:\{\s*([+-]?\d+)\s*\}|\(\s*([+-]?\d+)\s*\)|([+-]?\d+))/;
const BARE_TEN_RE = /(?<![\d.eE]|[eE][+-])([+-]?)10\s*\^\s*(?:\{\s*([+-]?\d+)\s*\}|\(\s*([+-]?\d+)\s*\)|([+-]?\d+))/;
const SCI_NUMERIC_RE = /([+-]?(?:\d+(?:\.\d*)?|\.\d+)(?:[eE][+-]?\d+)?)/;

export function defaultNumericTolerance(expectedNumeric: number): number {
  const abs = Math.abs(expectedNumeric);
  return abs === 0 ? 0.01 : abs * 0.02;
}

export function parseNumericResponse(raw: string): { value: number; numericToken: string } | null {
  const clean = String(raw || "")
    .trim()
    .replace(/,/g, "")
    .replace(/\u2212/g, "-")
    .replace(SUPERSCRIPT_TEN_RE, (_match, asciiSign: string | undefined, sup: string) => {
      let exp = asciiSign || "";
      for (const ch of sup) exp += SUPERSCRIPT_EXP_MAP[ch] ?? ch;
      return `10^${exp}`;
    });
  if (!clean) return null;

  // Support simple fraction e.g. "3/4", "-5 / 8", "−3/4"; reject zero/non-finite denominators immediately
  const fracMatch = clean.match(FRAC_NUMERIC_RE);
  if (fracMatch) {
    const num = Number(fracMatch[1]);
    const den = Number(fracMatch[2]);
    if (!Number.isFinite(num) || !Number.isFinite(den) || den === 0) return null;
    const val = num / den;
    if (!Number.isFinite(val)) return null;
    return { value: val, numericToken: fracMatch[1] };
  }

  // Textbook / LaTeX base-10 scientific notation e.g. "6.022 × 10^23", "2.50 * 10^{-4}", "1.8 · 10⁻⁵"
  const base10Match = clean.match(BASE10_SCI_RE);
  if (base10Match) {
    const mantissa = base10Match[1];
    const exp = base10Match[2] ?? base10Match[3] ?? base10Match[4];
    const token = `${mantissa}e${exp}`;
    const val = Number(token);
    if (!Number.isFinite(val)) return null;
    return { value: val, numericToken: token };
  }

  // Bare power of 10 e.g. "10^-3", "-10^2", "10^{-4}" unless preceded by an earlier numeric literal (e.g. "1.50e-2 x 10^3")
  const bareTenMatch = clean.match(BARE_TEN_RE);
  const sciMatch = clean.match(SCI_NUMERIC_RE);
  if (bareTenMatch && (!sciMatch || (bareTenMatch.index ?? 0) <= (sciMatch.index ?? 0))) {
    const sign = bareTenMatch[1] || "";
    const exp = bareTenMatch[2] ?? bareTenMatch[3] ?? bareTenMatch[4];
    const token = `${sign}1e${exp}`;
    const val = Number(token);
    if (!Number.isFinite(val)) return null;
    return { value: val, numericToken: token };
  }

  if (!sciMatch) return null;
  const val = Number(sciMatch[1]);
  if (!Number.isFinite(val)) return null;
  return { value: val, numericToken: sciMatch[1] };
}

export function countSignificantFigures(token: string): number {
  const clean = String(token || "").trim().replace(/^[+-]/, "");
  const mantissa = clean.split(/[eE]/)[0] || "";
  if (!mantissa) return 0;
  if (mantissa.includes(".")) {
    const digits = mantissa.replace(".", "").replace(/^0+/, "");
    return Math.max(1, digits.length);
  }
  const stripped = mantissa.replace(/^0+/, "").replace(/0+$/, "");
  return Math.max(1, stripped.length);
}

// ---- 2. Fallback & Normalization -------------------------------------------

export function buildFallbackPracticeExamSpec(
  report: Pick<WhitePaperReport, "title" | "subtitle" | "abstract" | "markdown" | "sources">,
  mode: PracticeExamMode,
  subject: Exclude<TutorialSubject, "auto"> = "stem",
  timeLimitMinutes?: number,
): PracticeExamSpec {
  const sections = (report.markdown || "")
    .replace(/\r\n/g, "\n")
    .split(/^##\s+/m)
    .slice(1)
    .map(chunk => {
      const lines = chunk.split("\n");
      const heading = (lines[0] || "Core Concepts").trim().slice(0, 60);
      const body = lines.slice(1).join(" ").replace(/\s+/g, " ").trim();
      return { heading, body };
    })
    .filter(s => s.heading.length > 0);

  const topics = sections.length > 0
    ? sections.slice(0, 6)
    : [{ heading: report.title || "Core Principles", body: report.abstract || "Core principles and quantitative relationships from project sources." }];

  const questions: PracticeExamQuestion[] = [];
  let qNum = 1;
  for (const sec of topics) {
    const snippet = sec.body.slice(0, 180) || report.abstract.slice(0, 180);
    questions.push({
      id: `q_${qNum}`,
      number: qNum,
      kind: mode === "clinical_practical" ? "clinical_vignette" : "mcq",
      topic: sec.heading,
      points: 10,
      prompt: `According to the material on ${sec.heading}, which statement accurately summarizes the core relationship?`,
      choices: [
        snippet.slice(0, 110) || `${sec.heading} establishes the primary governing mechanism.`,
        `${sec.heading} has no measurable dependency on prior assumptions.`,
        `${sec.heading} contradicts all empirical findings in the source brief.`,
        `${sec.heading} applies only when all boundary constraints are ignored.`,
      ],
      correctChoiceIndex: 0,
      modelAnswer: snippet.slice(0, 110) || `${sec.heading} establishes the primary governing mechanism.`,
      explanation: `Grounded directly in the "${sec.heading}" section of ${report.title}.`,
      commonTrap: "Watch for distractors that overgeneralize or invert the causal condition.",
      sourceRef: report.sources?.[0]?.title,
    });
    qNum++;
  }

  questions.push({
    id: `q_${qNum}`,
    number: qNum,
    kind: "short_answer",
    topic: topics[0].heading,
    points: 15,
    prompt: `Explain the practical implication of ${topics[0].heading} and identify one failure mode or boundary condition to watch for.`,
    rubricKeywords: topics[0].heading
      .toLowerCase()
      .split(/[^a-z0-9]+/)
      .filter(w => w.length >= 4)
      .slice(0, 5),
    modelAnswer: `${topics[0].heading}: ${topics[0].body.slice(0, 220) || report.abstract.slice(0, 220)}`,
    explanation: "Full credit requires identifying the core mechanism and citing a concrete constraint.",
  });
  qNum++;

  questions.push({
    id: `q_${qNum}`,
    number: qNum,
    kind: "free_response_ink",
    topic: topics[Math.min(1, topics.length - 1)].heading,
    points: 20,
    prompt: `Sketch or derive the step-by-step relationship governing ${topics[Math.min(1, topics.length - 1)].heading}, clearly labeling assumptions and final conclusions.`,
    rubricKeywords: [
      ...topics[Math.min(1, topics.length - 1)].heading
        .toLowerCase()
        .split(/[^a-z0-9]+/)
        .filter(w => w.length >= 4)
        .slice(0, 4),
    ],
    modelAnswer: `Step 1: State governing principle for ${topics[Math.min(1, topics.length - 1)].heading}. Step 2: Apply constraints from source notes. Step 3: Verify result consistency.`,
    explanation: "Free-response problems evaluate logical sequence, assumptions, and final synthesis.",
  });

  const totalPoints = questions.reduce((sum, q) => sum + q.points, 0);
  return {
    title: `${report.title || "Project"} — ${practiceExamModeLabel(mode)}`,
    subtitle: report.subtitle || `Timed diagnostic assessment (${questions.length} items)`,
    mode,
    subject,
    timeLimitMinutes: timeLimitMinutes ?? defaultTimeLimitForMode(mode),
    totalPoints,
    passingPercent: 75,
    instructions: "Complete all questions before time expires. Flag uncertain items to revisit, and show your reasoning clearly on free-response questions.",
    questions,
  };
}

export function normalizePracticeExamSpec(raw: unknown, fallback: PracticeExamSpec): PracticeExamSpec {
  if (!raw || typeof raw !== "object") return fallback;
  const obj = raw as Record<string, any>;
  const validKinds = new Set<PracticeExamQuestionKind>([
    "mcq",
    "numeric_symbolic",
    "balanced_equation",
    "short_answer",
    "free_response_ink",
    "clinical_vignette",
  ]);
  const rawQuestions = Array.isArray(obj.questions) ? obj.questions : [];
  const questions: PracticeExamQuestion[] = [];

  for (let i = 0; i < rawQuestions.length && questions.length < 30; i++) {
    const q = rawQuestions[i];
    if (!q || typeof q !== "object") continue;
    const prompt = String(q.prompt || "").trim();
    if (!prompt) continue;
    const rawKind = String(q.kind || "mcq").trim().toLowerCase() as PracticeExamQuestionKind;
    const kind: PracticeExamQuestionKind = validKinds.has(rawKind) ? rawKind : "mcq";
    const points = Math.max(1, Math.min(50, Math.round(Number(q.points) || (kind === "free_response_ink" ? 20 : kind === "short_answer" ? 15 : 10))));
    const choices = Array.isArray(q.choices)
      ? q.choices.map((c: unknown) => String(c || "").trim()).filter(Boolean).slice(0, 6)
      : undefined;
    let correctChoiceIndex = typeof q.correctChoiceIndex === "number" && Number.isInteger(q.correctChoiceIndex)
      ? q.correctChoiceIndex
      : undefined;
    if ((kind === "mcq" || kind === "clinical_vignette") && (!choices || choices.length < 2)) {
      continue;
    }
    if (choices && choices.length >= 2) {
      if (correctChoiceIndex === undefined || correctChoiceIndex < 0 || correctChoiceIndex >= choices.length) {
        correctChoiceIndex = 0;
      }
    }
    const expectedNumeric = typeof q.expectedNumeric === "number" && Number.isFinite(q.expectedNumeric)
      ? q.expectedNumeric
      : undefined;
    const tolerance = typeof q.tolerance === "number" && Number.isFinite(q.tolerance) && q.tolerance >= 0
      ? q.tolerance
      : expectedNumeric !== undefined
        ? defaultNumericTolerance(expectedNumeric)
        : undefined;
    const requiredSigFigs = typeof q.requiredSigFigs === "number" && Number.isInteger(q.requiredSigFigs) && q.requiredSigFigs >= 1 && q.requiredSigFigs <= 8
      ? q.requiredSigFigs
      : undefined;
    const rawExpectedEq = typeof q.expectedEquation === "string" && q.expectedEquation.trim()
      ? q.expectedEquation.trim().slice(0, 320)
      : undefined;
    const expectedEquation = rawExpectedEq
      || (kind === "balanced_equation" && /(?:->|<=>|<->|→|⇌|=)/.test(String(q.modelAnswer || ""))
        ? String(q.modelAnswer).trim().slice(0, 320)
        : undefined);
    const requireReducedCoefficients = typeof q.requireReducedCoefficients === "boolean"
      ? q.requireReducedCoefficients
      : undefined;

    const num = questions.length + 1;
    questions.push({
      id: String(q.id || `q_${num}`).replace(/[^A-Za-z0-9_-]/g, "").slice(0, 24) || `q_${num}`,
      number: num,
      kind,
      topic: String(q.topic || "Core Concepts").trim().slice(0, 64) || "Core Concepts",
      points,
      prompt: prompt.slice(0, 1200),
      promptLatex: typeof q.promptLatex === "string" && q.promptLatex.trim() ? q.promptLatex.trim().slice(0, 400) : undefined,
      choices,
      correctChoiceIndex,
      expectedNumeric,
      tolerance,
      requiredSigFigs,
      unit: typeof q.unit === "string" && q.unit.trim() ? q.unit.trim().slice(0, 32) : undefined,
      expectedEquation,
      requireReducedCoefficients,
      rubricKeywords: Array.isArray(q.rubricKeywords)
        ? q.rubricKeywords.map((k: unknown) => String(k || "").trim().toLowerCase()).filter(Boolean).slice(0, 10)
        : undefined,
      modelAnswer: String(q.modelAnswer || expectedEquation || (choices && correctChoiceIndex !== undefined ? choices[correctChoiceIndex] : "") || "See explanation.").trim().slice(0, 800),
      explanation: String(q.explanation || "Verified against project sources.").trim().slice(0, 1000),
      commonTrap: typeof q.commonTrap === "string" && q.commonTrap.trim() ? q.commonTrap.trim().slice(0, 300) : undefined,
      sourceRef: typeof q.sourceRef === "string" && q.sourceRef.trim() ? q.sourceRef.trim().slice(0, 120) : undefined,
    });
  }

  if (questions.length < 3) return fallback;
  const totalPoints = questions.reduce((sum, q) => sum + q.points, 0);
  const timeLimitMinutes = Math.max(5, Math.min(240, Math.round(Number(obj.timeLimitMinutes) || fallback.timeLimitMinutes)));
  const passingPercent = Math.max(50, Math.min(95, Math.round(Number(obj.passingPercent) || fallback.passingPercent)));

  return {
    title: String(obj.title || fallback.title).trim().slice(0, 110) || fallback.title,
    subtitle: String(obj.subtitle || fallback.subtitle).trim().slice(0, 180) || fallback.subtitle,
    mode: fallback.mode,
    subject: fallback.subject,
    timeLimitMinutes,
    totalPoints,
    passingPercent,
    instructions: String(obj.instructions || fallback.instructions).trim().slice(0, 420) || fallback.instructions,
    questions,
  };
}

// ---- 3. Auto-Grader & Diagnostic Engine ------------------------------------

async function gradeFreeResponseWithGemini(
  q: PracticeExamQuestion,
  textAnswer: string,
  inkImageBase64?: string,
): Promise<{ earnedRatio: number; errorCategory?: PracticeExamErrorCategory; feedback: string } | null> {
  if (!textAnswer.trim() && !inkImageBase64) return null;
  if (!process.env.GEMINI_API_KEY && process.env.GOOGLE_GENAI_USE_VERTEXAI === "false") return null;
  try {
    const ai = createGenAIClient();
    const parts: any[] = [
      {
        text: [
          `Grade this student's exam response strictly against the model answer.`,
          `Question: ${q.prompt}`,
          `Model Answer: ${q.modelAnswer}`,
          q.rubricKeywords?.length ? `Key concepts: ${q.rubricKeywords.join(", ")}` : "",
          textAnswer ? `Student Text Answer: ${textAnswer}` : "Student submitted handwritten ink work attached as an image.",
          `Return ONLY JSON: { "earnedRatio": 0.0 to 1.0, "errorCategory": "conceptual" | "calculation" | "sig_fig" | "misread" | null, "feedback": "1-2 concise sentences of constructive coaching" }`,
        ].filter(Boolean).join("\n"),
      },
    ];
    if (inkImageBase64) {
      const cleanB64 = inkImageBase64.replace(/^data:image\/[a-z+]+;base64,/i, "").trim();
      if (cleanB64.length > 64 && cleanB64.length < 4_000_000) {
        parts.push({ inlineData: { mimeType: "image/png", data: cleanB64 } });
      }
    }
    const res = await ai.models.generateContent({
      model: WHITEPAPER_FAST_MODEL,
      contents: [{ role: "user", parts }],
      config: {
        responseMimeType: "application/json",
        thinkingConfig: { thinkingLevel: ThinkingLevel.LOW },
        maxOutputTokens: 512,
      },
    });
    const parsed = JSON.parse(cleanJsonString(res.text || ""));
    const ratio = Math.max(0, Math.min(1, Number(parsed.earnedRatio)));
    if (!Number.isFinite(ratio)) return null;
    const validErr = new Set(["conceptual", "calculation", "sig_fig", "misread"]);
    const errCat = validErr.has(parsed.errorCategory) ? (parsed.errorCategory as PracticeExamErrorCategory) : undefined;
    return {
      earnedRatio: ratio,
      errorCategory: ratio >= 0.85 ? undefined : errCat || "conceptual",
      feedback: String(parsed.feedback || "Reviewed against grading rubric.").slice(0, 320),
    };
  } catch {
    return null;
  }
}

export async function gradePracticeExamAttempt(opts: {
  spec: PracticeExamSpec;
  variantId: string;
  answers: PracticeExamAttemptAnswer[];
  elapsedSeconds: number;
  allowAiRubric?: boolean;
}): Promise<PracticeExamAttemptResult> {
  const { spec, variantId, answers, elapsedSeconds } = opts;
  const answerByQid = new Map(answers.map(a => [a.questionId, a]));

  const questionGrades: PracticeExamQuestionGrade[] = [];
  const topicTotals = new Map<string, { earned: number; possible: number }>();
  const errorBreakdown: Record<PracticeExamErrorCategory, number> = {
    conceptual: 0,
    calculation: 0,
    sig_fig: 0,
    misread: 0,
  };

  for (const q of spec.questions) {
    const ans = answerByQid.get(q.id);
    let pointsEarned = 0;
    let correct = false;
    let errorCategory: PracticeExamErrorCategory | undefined;
    let feedback = "";

    if (q.kind === "mcq" || q.kind === "clinical_vignette") {
      const chosen = ans?.selectedChoiceIndex;
      if (chosen === undefined || chosen === null) {
        pointsEarned = 0;
        correct = false;
        errorCategory = "misread";
        feedback = "No option selected before submission.";
      } else if (chosen === q.correctChoiceIndex) {
        pointsEarned = q.points;
        correct = true;
        feedback = "Correct! " + q.explanation;
      } else {
        pointsEarned = 0;
        correct = false;
        errorCategory = q.commonTrap && /read|unit|sign|not|except/i.test(q.commonTrap) ? "misread" : "conceptual";
        feedback = q.commonTrap ? `Incorrect. Trap check: ${q.commonTrap}` : `Incorrect. ${q.explanation}`;
      }
    } else if (q.kind === "numeric_symbolic" && q.expectedNumeric !== undefined) {
      const parsed = parseNumericResponse(ans?.textAnswer || "");
      if (!parsed) {
        pointsEarned = 0;
        correct = false;
        errorCategory = "calculation";
        feedback = `Expected a numeric value near ${q.expectedNumeric}${q.unit ? ` ${q.unit}` : ""}.`;
      } else {
        const tol = typeof q.tolerance === "number" && Number.isFinite(q.tolerance) && q.tolerance >= 0
          ? q.tolerance
          : defaultNumericTolerance(q.expectedNumeric);
        const withinTolerance = Math.abs(parsed.value - q.expectedNumeric) <= tol;
        if (withinTolerance) {
          if (q.requiredSigFigs && countSignificantFigures(parsed.numericToken) !== q.requiredSigFigs) {
            pointsEarned = Math.round(q.points * 0.7);
            correct = false;
            errorCategory = "sig_fig";
            feedback = `Value is numerically right, but check significant figures (expected ${q.requiredSigFigs} sig figs; got ${countSignificantFigures(parsed.numericToken)}).`;
          } else {
            pointsEarned = q.points;
            correct = true;
            feedback = `Exact match within tolerance (${q.expectedNumeric}${q.unit ? ` ${q.unit}` : ""}).`;
          }
        } else {
          pointsEarned = 0;
          correct = false;
          // Check sign flip or order-of-magnitude misread vs calculation
          const signFlip = Math.abs(-parsed.value - q.expectedNumeric) <= tol;
          errorCategory = signFlip ? "misread" : "calculation";
          feedback = signFlip
            ? `Magnitude matches, but sign is inverted. Expected ${q.expectedNumeric}${q.unit ? ` ${q.unit}` : ""}.`
            : `Calculated ${parsed.value}; expected ${q.expectedNumeric}${q.unit ? ` ${q.unit}` : ""}. ${q.explanation}`;
        }
      }
    } else if (q.kind === "balanced_equation" && q.expectedEquation) {
      const studentRaw = String(ans?.textAnswer || "").trim();
      const eqGrade = gradeBalancedChemicalEquation(studentRaw, q.expectedEquation, {
        requireReduced: q.requireReducedCoefficients !== false,
      });
      pointsEarned = Math.round(q.points * eqGrade.earnedRatio);
      correct = eqGrade.isCorrect;
      if (!eqGrade.isCorrect) {
        if (!eqGrade.validSyntax || !eqGrade.matchesExpectedSpecies) {
          errorCategory = "conceptual";
        } else {
          errorCategory = "calculation";
        }
      }
      feedback = eqGrade.feedback;
    } else {
      // short_answer or free_response_ink
      const text = String(ans?.textAnswer || "").trim();
      const hasInk = Boolean(ans?.inkImageBase64 && ans.inkImageBase64.length > 64);
      const aiGrade = opts.allowAiRubric !== false && (text || hasInk)
        ? await gradeFreeResponseWithGemini(q, text, ans?.inkImageBase64)
        : null;

      if (aiGrade) {
        pointsEarned = Math.round(q.points * aiGrade.earnedRatio);
        correct = aiGrade.earnedRatio >= 0.8;
        errorCategory = aiGrade.errorCategory;
        feedback = aiGrade.feedback;
      } else if (!text && !hasInk) {
        pointsEarned = 0;
        correct = false;
        errorCategory = "conceptual";
        feedback = "No response entered.";
      } else {
        const keywords = (q.rubricKeywords && q.rubricKeywords.length > 0)
          ? q.rubricKeywords
          : q.modelAnswer.toLowerCase().split(/[^a-z0-9]+/).filter(w => w.length >= 5).slice(0, 6);
        const hay = text.toLowerCase();
        const hits = keywords.filter(kw => hay.includes(kw.toLowerCase())).length;
        const ratio = hasInk && !text
          ? 0.75
          : keywords.length > 0
            ? Math.min(1, hits / Math.max(1, Math.min(keywords.length, 4)))
            : (text.length >= 25 ? 0.8 : 0.4);
        pointsEarned = Math.round(q.points * ratio);
        correct = ratio >= 0.75;
        errorCategory = correct ? undefined : "conceptual";
        feedback = correct
          ? "Strong coverage of the core rubric concepts."
          : `Partial credit (${pointsEarned}/${q.points}). Compare carefully with the model solution to cover missing concepts.`;
      }
    }

    if (errorCategory) errorBreakdown[errorCategory]++;
    const t = topicTotals.get(q.topic) || { earned: 0, possible: 0 };
    t.earned += pointsEarned;
    t.possible += q.points;
    topicTotals.set(q.topic, t);

    questionGrades.push({
      questionId: q.id,
      number: q.number,
      topic: q.topic,
      kind: q.kind,
      pointsEarned,
      pointsPossible: q.points,
      correct,
      errorCategory,
      feedback,
      modelAnswer: q.modelAnswer,
      explanation: q.explanation,
    });
  }

  const scorePoints = questionGrades.reduce((s, g) => s + g.pointsEarned, 0);
  const totalPoints = Math.max(1, spec.totalPoints);
  const scorePercent = Math.round((scorePoints / totalPoints) * 100);
  const passed = scorePercent >= spec.passingPercent;

  const topicBreakdown: PracticeExamTopicBreakdown[] = Array.from(topicTotals.entries())
    .map(([topic, vals]) => ({
      topic,
      earned: vals.earned,
      possible: vals.possible,
      percent: Math.round((vals.earned / Math.max(1, vals.possible)) * 100),
    }))
    .sort((a, b) => a.percent - b.percent);

  const weakTopics = topicBreakdown.filter(t => t.percent < 75).map(t => t.topic);
  const topErr = (Object.entries(errorBreakdown) as Array<[PracticeExamErrorCategory, number]>)
    .sort((a, b) => b[1] - a[1])[0];

  const summaryFeedback = passed
    ? `Passed with ${scorePercent}% (${scorePoints}/${totalPoints} pts).${weakTopics.length ? ` Polish ${weakTopics.slice(0, 2).join(" & ")} next.` : " Strong mastery across all tested topics!"}`
    : `Scored ${scorePercent}% (${scorePoints}/${totalPoints} pts; target ${spec.passingPercent}%). Focus first on ${weakTopics.slice(0, 3).join(", ") || "missed items"}${topErr && topErr[1] > 0 ? ` — most misses were ${topErr[0].replace("_", " ")} errors.` : "."}`;

  return {
    attemptId: `att_${crypto.randomBytes(5).toString("hex")}`,
    variantId,
    submittedAt: new Date().toISOString(),
    elapsedSeconds: Math.max(0, Math.round(elapsedSeconds)),
    scorePoints,
    totalPoints,
    scorePercent,
    passed,
    questionGrades,
    topicBreakdown,
    errorBreakdown,
    weakTopics,
    summaryFeedback,
  };
}

// ---- 4. Printable Packet, Answer Key, Interactive Web Runner & Thumbnail ---

export function renderPracticeExamPacketHtml(spec: PracticeExamSpec, theme: VisualThemeDefinition): string {
  const letters = ["A", "B", "C", "D", "E", "F"];
  const itemsHtml = spec.questions.map(q => {
    const promptHtml = renderStudyMathProseToHtml(q.prompt);
    const eqHtml = q.promptLatex ? `<div class="eq">${renderStudyLatexToMathML(q.promptLatex, true)}</div>` : "";
    let bodyHtml = "";
    if (q.choices && q.choices.length > 0) {
      bodyHtml = `<ol class="choices">${q.choices.map((c, idx) =>
        `<li><span class="opt">${letters[idx] || idx + 1}</span><span>${renderStudyMathProseToHtml(c)}</span></li>`,
      ).join("")}</ol>`;
    } else if (q.kind === "numeric_symbolic") {
      bodyHtml = `<div class="ans-line">Answer: ________________________________________ ${q.unit ? `<span>(${escapeHtml(q.unit)})</span>` : ""}</div>`;
    } else if (q.kind === "balanced_equation") {
      bodyHtml = `<div class="ans-line">Balanced Equation: ________________________________________________________</div><div class="eq-hint">Write a complete balanced equation${q.requireReducedCoefficients === false ? "" : " using smallest whole-number coefficients"} (include phases/charges if requested).</div>`;
    } else {
      bodyHtml = `<div class="work-box">${q.kind === "free_response_ink" ? "Show full derivation / sketch below:" : "Write concise response below:"}</div>`;
    }
    return `<section class="q-card">
      <div class="q-meta"><strong>Question ${q.number}</strong> · ${escapeHtml(q.topic)} · ${q.points} pts</div>
      <div class="q-prompt">${promptHtml}</div>
      ${eqHtml}
      ${bodyHtml}
    </section>`;
  }).join("\n");

  return `<!doctype html>
<html lang="en"><head><meta charset="utf-8"><title>${escapeHtml(spec.title)} — Exam Packet</title>
<style>
@page { size: letter; margin: 16mm; }
body { font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif; color: #111827; margin: 0; line-height: 1.45; }
.hdr { border-bottom: 2px solid ${theme.accentHex}; padding-bottom: 10px; margin-bottom: 16px; }
.hdr h1 { margin: 0 0 4px; font-size: 18pt; }
.meta { font-size: 9.5pt; color: #4B5563; display: flex; justify-content: space-between; flex-wrap: wrap; gap: 8px; }
.student-row { display: flex; gap: 18px; margin-top: 10px; font-size: 10pt; }
.inst { background: #F8FAFC; border-left: 3px solid ${theme.accentHex}; padding: 8px 12px; font-size: 9.5pt; margin-bottom: 16px; }
.q-card { page-break-inside: avoid; margin-bottom: 16px; padding-bottom: 12px; border-bottom: 1px solid #E5E7EB; }
.q-meta { font-size: 8.5pt; color: ${theme.accentHex}; text-transform: uppercase; letter-spacing: 0.05em; margin-bottom: 4px; }
.q-prompt { font-size: 10.5pt; margin-bottom: 8px; }
.eq { margin: 8px 0; text-align: center; }
.choices { list-style: none; padding: 0; margin: 6px 0; display: grid; gap: 5px; }
.choices li { display: flex; gap: 8px; font-size: 10pt; }
.opt { font-weight: 700; min-width: 18px; }
.ans-line { margin-top: 12px; font-size: 10pt; color: #374151; }
.eq-hint { margin-top: 4px; font-size: 8.5pt; color: #6B7280; }
.work-box { border: 1px dashed #9CA3AF; border-radius: 8px; height: 110px; padding: 8px; font-size: 8.5pt; color: #6B7280; margin-top: 8px; }
</style></head><body>
<div class="hdr">
  <h1>${escapeHtml(spec.title)}</h1>
  <div class="meta"><span>${escapeHtml(practiceExamModeLabel(spec.mode))} · ${spec.questions.length} Questions · ${spec.totalPoints} Points</span><span>Time Limit: ${spec.timeLimitMinutes} min</span></div>
  <div class="student-row"><span>Name: ____________________________</span><span>Date: _______________</span><span>Score: ______ / ${spec.totalPoints}</span></div>
</div>
<div class="inst">${escapeHtml(spec.instructions)}</div>
${itemsHtml}
</body></html>`;
}

export function renderPracticeExamAnswerKeyHtml(spec: PracticeExamSpec, theme: VisualThemeDefinition): string {
  const letters = ["A", "B", "C", "D", "E", "F"];
  const rows = spec.questions.map(q => {
    const ansLabel = (q.choices && q.correctChoiceIndex !== undefined)
      ? `${letters[q.correctChoiceIndex] || q.correctChoiceIndex + 1}) ${renderStudyMathProseToHtml(q.choices[q.correctChoiceIndex] || q.modelAnswer)}`
      : q.kind === "balanced_equation" && q.expectedEquation
        ? `<code class="eq-ans">${escapeHtml(q.expectedEquation)}</code>${q.requireReducedCoefficients === false ? "" : " <span>(smallest whole-number coefficients)</span>"}`
        : q.expectedNumeric !== undefined
          ? `${q.expectedNumeric}${q.unit ? ` ${escapeHtml(q.unit)}` : ""}${q.requiredSigFigs ? ` (${q.requiredSigFigs} sig figs)` : ""}`
          : renderStudyMathProseToHtml(q.modelAnswer);
    return `<section class="key-row">
      <div class="q-meta"><strong>Q${q.number}</strong> · ${escapeHtml(q.topic)} · ${q.points} pts</div>
      <div class="ans"><strong>Model Answer:</strong> ${ansLabel}</div>
      <div class="exp">${renderStudyMathProseToHtml(q.explanation)}</div>
      ${q.commonTrap ? `<div class="trap"><strong>Common Trap:</strong> ${escapeHtml(q.commonTrap)}</div>` : ""}
    </section>`;
  }).join("\n");

  return `<!doctype html>
<html lang="en"><head><meta charset="utf-8"><title>${escapeHtml(spec.title)} — Answer Key</title>
<style>
@page { size: letter; margin: 16mm; }
body { font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif; color: #111827; margin: 0; line-height: 1.45; }
.hdr { border-bottom: 2px solid ${theme.accentHex}; padding-bottom: 10px; margin-bottom: 16px; }
.hdr h1 { margin: 0 0 4px; font-size: 17pt; }
.badge { display: inline-block; background: ${theme.accentHex}; color: #fff; font-size: 8.5pt; font-weight: 700; padding: 2px 8px; border-radius: 999px; margin-bottom: 6px; }
.key-row { page-break-inside: avoid; margin-bottom: 12px; padding: 10px 12px; background: #F9FAFB; border: 1px solid #E5E7EB; border-radius: 8px; }
.q-meta { font-size: 8.5pt; color: ${theme.accentHex}; margin-bottom: 4px; }
.ans { font-size: 10pt; margin-bottom: 4px; }
.eq-ans { font-family: ui-monospace, SFMono-Regular, Menlo, monospace; font-size: 9.5pt; background: #EEF2F7; padding: 2px 6px; border-radius: 4px; }
.exp { font-size: 9.5pt; color: #374151; }
.trap { font-size: 9pt; color: #B45309; margin-top: 4px; }
</style></head><body>
<div class="hdr">
  <span class="badge">ANSWER KEY & RUBRIC</span>
  <h1>${escapeHtml(spec.title)}</h1>
  <div>Total Points: ${spec.totalPoints} · Passing Threshold: ${spec.passingPercent}%</div>
</div>
${rows}
</body></html>`;
}

export function renderPracticeExamInteractiveHtml(spec: PracticeExamSpec, theme: VisualThemeDefinition): string {
  const safeJson = JSON.stringify(spec).replace(/</g, "\\u003c").replace(/>/g, "\\u003e");
  return `<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>${escapeHtml(spec.title)}</title>
<style>
:root { --bg: ${theme.canvasBgHex}; --surface: ${theme.surfaceBgHex}; --ink: ${theme.inkHex}; --muted: ${theme.mutedInkHex}; --accent: ${theme.accentHex}; --border: rgba(148,163,184,0.28); }
* { box-sizing: border-box; }
body { margin: 0; font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif; background: var(--bg); color: var(--ink); }
.wrap { max-width: 820px; margin: 0 auto; padding: 18px 16px 48px; }
.top { position: sticky; top: 0; z-index: 5; background: var(--surface); border-bottom: 1px solid var(--border); padding: 12px 16px; display: flex; justify-content: space-between; align-items: center; gap: 10px; }
.timer { font-variant-numeric: tabular-nums; font-weight: 800; color: var(--accent); font-size: 15px; }
.btn { border: 1px solid var(--border); background: var(--accent); color: #fff; padding: 8px 14px; border-radius: 999px; font-weight: 700; cursor: pointer; }
.card { background: var(--surface); border: 1px solid var(--border); border-radius: 14px; padding: 16px; margin: 14px 0; }
.q-head { font-size: 11px; font-weight: 800; text-transform: uppercase; letter-spacing: 0.06em; color: var(--accent); margin-bottom: 6px; }
.choice { display: flex; align-items: flex-start; gap: 8px; padding: 9px 11px; border: 1px solid var(--border); border-radius: 10px; margin: 6px 0; cursor: pointer; }
.inp { width: 100%; padding: 10px; border-radius: 10px; border: 1px solid var(--border); font-size: 14px; background: var(--bg); color: var(--ink); }
.inp-eq { font-family: ui-monospace, SFMono-Regular, Menlo, monospace; letter-spacing: 0.01em; }
.chem-toolbar { display: flex; flex-wrap: wrap; gap: 6px; margin-top: 8px; }
.chem-sym-btn { border: 1px solid var(--border); background: var(--bg); color: var(--ink); padding: 4px 10px; border-radius: 8px; font-size: 13px; font-weight: 700; cursor: pointer; font-family: ui-monospace, SFMono-Regular, Menlo, monospace; }
.chem-sym-btn:hover { border-color: var(--accent); color: var(--accent); }
.res { padding: 16px; border-radius: 14px; border: 2px solid var(--accent); background: var(--surface); margin-bottom: 16px; display: none; }
</style></head><body>
<div class="top">
  <div><strong>${escapeHtml(spec.title)}</strong></div>
  <div style="display:flex;align-items:center;gap:12px;">
    <span class="timer" id="exTimer">${spec.timeLimitMinutes}:00</span>
    <button class="btn" id="btnSubmit" type="button">Grade Exam</button>
  </div>
</div>
<div class="wrap">
  <div class="res" id="exResult"></div>
  <div id="exHost"></div>
</div>
<script nonce="${EXAM_CSP_NONCE_TOKEN}">
(function () {
  var SPEC = ${safeJson};
  var host = document.getElementById('exHost');
  var resBox = document.getElementById('exResult');
  var timerEl = document.getElementById('exTimer');
  var answers = {};
  var remSec = Math.max(60, SPEC.timeLimitMinutes * 60);
  var submitted = false;

  var iv = setInterval(function () {
    if (submitted) { clearInterval(iv); return; }
    remSec = Math.max(0, remSec - 1);
    var m = Math.floor(remSec / 60), s = remSec % 60;
    timerEl.textContent = m + ':' + (s < 10 ? '0' : '') + s;
    if (remSec === 0) gradeNow();
  }, 1000);

  SPEC.questions.forEach(function (q) {
    var card = document.createElement('div');
    card.className = 'card';
    var h = document.createElement('div');
    h.className = 'q-head';
    h.textContent = 'Q' + q.number + ' · ' + q.topic + ' · ' + q.points + ' pts';
    card.appendChild(h);
    var p = document.createElement('p');
    p.textContent = q.prompt;
    card.appendChild(p);
    if (q.choices && q.choices.length) {
      q.choices.forEach(function (c, idx) {
        var lab = document.createElement('label');
        lab.className = 'choice';
        var rb = document.createElement('input');
        rb.type = 'radio';
        rb.name = q.id;
        rb.value = String(idx);
        rb.addEventListener('change', function () { answers[q.id] = { idx: idx }; });
        lab.appendChild(rb);
        lab.appendChild(document.createTextNode(c));
        card.appendChild(lab);
      });
    } else if (q.kind === 'balanced_equation') {
      var eqInp = document.createElement('input');
      eqInp.type = 'text';
      eqInp.className = 'inp inp-eq';
      eqInp.autocomplete = 'off';
      eqInp.spellcheck = false;
      eqInp.placeholder = 'Enter balanced equation (e.g. 2 Fe(s) + 3 Cl2(g) → 2 FeCl3(s))';
      eqInp.addEventListener('input', function () { answers[q.id] = { text: eqInp.value }; });
      card.appendChild(eqInp);

      var bar = document.createElement('div');
      bar.className = 'chem-toolbar';
      ['→', '⇌', '(s)', '(l)', '(g)', '(aq)'].forEach(function (sym) {
        var b = document.createElement('button');
        b.type = 'button';
        b.className = 'chem-sym-btn';
        b.textContent = sym;
        b.setAttribute('aria-label', 'Insert ' + sym);
        b.addEventListener('click', function () {
          var start = typeof eqInp.selectionStart === 'number' ? eqInp.selectionStart : eqInp.value.length;
          var end = typeof eqInp.selectionEnd === 'number' ? eqInp.selectionEnd : eqInp.value.length;
          var isArrow = sym === '→' || sym === '⇌';
          var before = eqInp.value.slice(0, start);
          var after = eqInp.value.slice(end);
          var padL = isArrow && before.length > 0 && !/\\s$/.test(before) ? ' ' : '';
          var padR = isArrow && (after.length === 0 || !/^\\s/.test(after)) ? ' ' : '';
          var ins = padL + sym + padR;
          eqInp.value = before + ins + after;
          answers[q.id] = { text: eqInp.value };
          eqInp.focus();
          var pos = start + ins.length;
          if (typeof eqInp.setSelectionRange === 'function') eqInp.setSelectionRange(pos, pos);
        });
        bar.appendChild(b);
      });
      card.appendChild(bar);
    } else {
      var ta = document.createElement('textarea');
      ta.className = 'inp';
      ta.rows = q.kind === 'numeric_symbolic' ? 1 : 3;
      ta.placeholder = q.kind === 'numeric_symbolic' ? 'Enter numeric value' : 'Type your response...';
      ta.addEventListener('input', function () { answers[q.id] = { text: ta.value }; });
      card.appendChild(ta);
    }
    var fb = document.createElement('div');
    fb.id = 'fb_' + q.id;
    fb.style.marginTop = '8px';
    fb.style.fontSize = '13px';
    card.appendChild(fb);
    host.appendChild(card);
  });

  function normChemSide(side) {
    var s = String(side || '').trim();
    if (!s) return [];
    var parts = [], start = 0, bDepth = 0, pDepth = 0;
    for (var i = 0; i < s.length; i++) {
      var ch = s.charAt(i);
      if (ch === '{') bDepth++;
      else if (ch === '}' && bDepth > 0) bDepth--;
      else if (ch === '(') pDepth++;
      else if (ch === ')' && pDepth > 0) pDepth--;
      if (ch === '+' && bDepth === 0 && pDepth === 0) {
        var prev = i > 0 ? s.charAt(i - 1) : '';
        var rest = s.slice(i + 1);
        var sep = prev !== '^' && (i === 0 || /\\s/.test(prev) || (rest.length > 0 && !/^\\s*\\((?:aq|g|l|s)\\)/i.test(rest) && !/^\\s*\\+/.test(rest)));
        if (sep) {
          parts.push(s.slice(start, i));
          start = i + 1;
        }
      }
    }
    parts.push(s.slice(start));
    return parts.map(function (p) {
      return p.trim()
        .replace(/\\s*\\((?:aq|s|l|g)\\)\\s*$/i, '')
        .replace(/\\s+/g, '')
        .replace(/\\^\\{([^{}]+)\\}/g, '^$1');
    }).filter(Boolean).sort();
  }

  function eqSidesMatch(studentRaw, expectedRaw) {
    var clean = function (str) {
      return String(str || '').trim()
        .replace(/^\\$\\$|\\$\\$$/g, '').replace(/^\\$|\\$$/g, '').replace(/^\\\\ce\\{|\\}$/g, '')
        .replace(/<=>>|<<=>|<=>|<->|⇌|⇄/g, ' <=> ')
        .replace(/-->|->|→|=/g, ' -> ');
    };
    var sParts = clean(studentRaw).split(/\\s+(?:<=>|->)\\s+/);
    var eParts = clean(expectedRaw).split(/\\s+(?:<=>|->)\\s+/);
    if (sParts.length !== 2 || eParts.length !== 2) return false;
    var sl = normChemSide(sParts[0]), sr = normChemSide(sParts[1]);
    var el = normChemSide(eParts[0]), er = normChemSide(eParts[1]);
    return sl.join('|') === el.join('|') && sr.join('|') === er.join('|');
  }

  var SUP_EXP_MAP = ${JSON.stringify(SUPERSCRIPT_EXP_MAP)};
  var SUP_TEN_RE = ${SUPERSCRIPT_TEN_RE.toString()};
  var FRAC_NUM_RE = ${FRAC_NUMERIC_RE.toString()};
  var BASE10_NUM_RE = ${BASE10_SCI_RE.toString()};
  var BARE_TEN_NUM_RE = ${BARE_TEN_RE.toString()};
  var SCI_NUM_RE = ${SCI_NUMERIC_RE.toString()};

  function defaultNumericTol(expectedNumeric) {
    var abs = Math.abs(expectedNumeric);
    return abs === 0 ? 0.01 : abs * 0.02;
  }

  function parseNumericValue(raw) {
    var clean = String(raw || '').trim()
      .replace(/,/g, '')
      .replace(/\\u2212/g, '-')
      .replace(SUP_TEN_RE, function (_m, asciiSign, sup) {
        var exp = asciiSign || '';
        for (var i = 0; i < sup.length; i++) {
          var ch = sup.charAt(i);
          exp += SUP_EXP_MAP[ch] || ch;
        }
        return '10^' + exp;
      });
    if (!clean) return NaN;
    var fracMatch = clean.match(FRAC_NUM_RE);
    if (fracMatch) {
      var num = Number(fracMatch[1]);
      var den = Number(fracMatch[2]);
      if (!isFinite(num) || !isFinite(den) || den === 0) return NaN;
      var qv = num / den;
      return isFinite(qv) ? qv : NaN;
    }
    var base10Match = clean.match(BASE10_NUM_RE);
    if (base10Match) {
      var exp = base10Match[2] != null ? base10Match[2] : (base10Match[3] != null ? base10Match[3] : base10Match[4]);
      var bv = Number(base10Match[1] + 'e' + exp);
      return isFinite(bv) ? bv : NaN;
    }
    var bareTenMatch = clean.match(BARE_TEN_NUM_RE);
    var sciMatch = clean.match(SCI_NUM_RE);
    if (bareTenMatch && (!sciMatch || bareTenMatch.index <= sciMatch.index)) {
      var bexp = bareTenMatch[2] != null ? bareTenMatch[2] : (bareTenMatch[3] != null ? bareTenMatch[3] : bareTenMatch[4]);
      var tv = Number((bareTenMatch[1] || '') + '1e' + bexp);
      return isFinite(tv) ? tv : NaN;
    }
    if (!sciMatch) return NaN;
    var sv = Number(sciMatch[1]);
    return isFinite(sv) ? sv : NaN;
  }

  function gradeNow() {
    submitted = true;
    var earned = 0, possible = 0;
    SPEC.questions.forEach(function (q) {
      possible += q.points;
      var a = answers[q.id] || {};
      var ok = false;
      if (q.choices && q.choices.length) {
        ok = a.idx === q.correctChoiceIndex;
        if (ok) earned += q.points;
      } else if (q.kind === 'balanced_equation' && q.expectedEquation) {
        ok = eqSidesMatch(a.text || '', q.expectedEquation);
        if (ok) earned += q.points;
      } else if (typeof q.expectedNumeric === 'number') {
        var v = parseNumericValue(a.text || '');
        var tol = (typeof q.tolerance === 'number' && isFinite(q.tolerance) && q.tolerance >= 0)
          ? q.tolerance
          : defaultNumericTol(q.expectedNumeric);
        ok = isFinite(v) && Math.abs(v - q.expectedNumeric) <= tol;
        if (ok) earned += q.points;
      } else if (a.text && a.text.trim().length >= 12) {
        earned += Math.round(q.points * 0.8);
        ok = true;
      }
      var fb = document.getElementById('fb_' + q.id);
      if (fb) {
        fb.style.color = ok ? '#15803D' : '#B91C1C';
        if (q.kind === 'balanced_equation') {
          fb.textContent = (ok ? '✓ ' : '✗ ') + 'Expected Equation: ' + (q.expectedEquation || q.modelAnswer) + ' — ' + q.explanation;
        } else {
          fb.textContent = (ok ? '✓ ' : '✗ ') + 'Model Answer: ' + q.modelAnswer + ' — ' + q.explanation;
        }
      }
    });
    var pct = Math.round((earned / Math.max(1, possible)) * 100);
    resBox.style.display = 'block';
    resBox.textContent = 'Score: ' + pct + '% (' + earned + ' / ' + possible + ' pts) · ' + (pct >= SPEC.passingPercent ? 'PASSED' : 'REVIEW RECOMMENDED');
    window.scrollTo({ top: 0, behavior: 'smooth' });
  }

  document.getElementById('btnSubmit').addEventListener('click', gradeNow);
})();
</script></body></html>`;
}

export function renderPracticeExamThumbnailSvg(spec: PracticeExamSpec, theme: VisualThemeDefinition): string {
  const modeLabel = practiceExamModeLabel(spec.mode).toUpperCase();
  return `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 640 380" width="640" height="380">
  <rect width="640" height="380" rx="22" fill="${theme.darkBgHex}"/>
  <rect x="28" y="28" width="584" height="324" rx="18" fill="${theme.surfaceBgHex}" fill-opacity="0.09" stroke="${theme.accentHex}" stroke-opacity="0.45"/>
  <rect x="48" y="50" width="164" height="28" rx="14" fill="${theme.accentHex}"/>
  <text x="130" y="69" text-anchor="middle" font-family="-apple-system,sans-serif" font-size="11.5" font-weight="800" fill="#FFFFFF">${escapeHtml(modeLabel)}</text>
  <text x="48" y="122" font-family="-apple-system,sans-serif" font-size="24" font-weight="800" fill="#FFFFFF">${escapeHtml(spec.title.slice(0, 34))}</text>
  <text x="48" y="152" font-family="-apple-system,sans-serif" font-size="14" fill="#CBD5E1">${spec.questions.length} Questions · ${spec.timeLimitMinutes} Min · ${spec.totalPoints} Points</text>
  <rect x="48" y="186" width="544" height="14" rx="7" fill="#FFFFFF" fill-opacity="0.14"/>
  <rect x="48" y="186" width="420" height="14" rx="7" fill="${theme.accentHex}"/>
  <text x="48" y="236" font-family="-apple-system,sans-serif" font-size="13" fill="#E2E8F0">Auto-Graded Diagnostics · Topic &amp; Error Taxonomy · Printable Packet</text>
  <text x="48" y="326" font-family="-apple-system,sans-serif" font-size="12" font-weight="700" fill="#94A3B8">MEEKER PRACTICE EXAM STUDIO</text>
</svg>`;
}

// ---- 5. Grounded Gemini Authoring & Async Studio Pipeline ------------------

async function authorPracticeExamWithGemini(
  report: WhitePaperReport,
  mode: PracticeExamMode,
  subject: Exclude<TutorialSubject, "auto">,
  questionCount: number,
  timeLimitMinutes: number,
  instructions?: string,
): Promise<PracticeExamSpec> {
  const fallback = buildFallbackPracticeExamSpec(report, mode, subject, timeLimitMinutes);
  try {
    const ai = createGenAIClient();
    const ctx = buildProjectKnowledgeContext(report);
    const corpus = [ctx.existingReportBlock, ctx.userSourcesBlock, ctx.sourceCatalogBlock]
      .filter(Boolean)
      .join("\n\n")
      .slice(0, 62_000);

    const chemistryGuidance = subject === "chemistry"
      ? `CHEMISTRY EXAM REQUIREMENTS: Include 1–2 "balanced_equation" questions with an exact "expectedEquation" (using smallest whole-number coefficients, e.g., "2 Fe(s) + 3 Cl2(g) -> 2 FeCl3(s)" or balanced redox/net-ionic equations with explicit ionic charges like "MnO4-(aq) + 8 H+(aq) + 5 Fe^2+(aq) -> Mn^2+(aq) + 5 Fe^3+(aq) + 4 H2O(l)", and "requireReducedCoefficients": true), alongside mcq, numeric_symbolic (with requiredSigFigs & unit), and free_response_ink.`
      : "";

    const prompt = [
      `Author a rigorous, strictly grounded ${practiceExamModeLabel(mode)} for subject "${subject}" with ${questionCount} questions and a ${timeLimitMinutes}-minute time limit.`,
      instructions ? `User instructions: ${instructions}` : "",
      `Mix question kinds naturally for this subject: mcq, numeric_symbolic (with expectedNumeric, tolerance, optional requiredSigFigs & unit), balanced_equation (for chemistry reaction/redox/net-ionic balancing with expectedEquation & optional requireReducedCoefficients), short_answer (with rubricKeywords), free_response_ink (multi-step derivation/sketch), and clinical_vignette (for medical/EMT/case studies).`,
      chemistryGuidance,
      `Return ONLY valid JSON:`,
      `{
  "title": "Concise Exam Title",
  "subtitle": "One-sentence scope",
  "timeLimitMinutes": ${timeLimitMinutes},
  "passingPercent": 75,
  "instructions": "Brief exam rules",
  "questions": [{
    "id": "q_1",
    "kind": "mcq | numeric_symbolic | balanced_equation | short_answer | free_response_ink | clinical_vignette",
    "topic": "Short Topic Name",
    "points": 10,
    "prompt": "Clear exam question",
    "promptLatex": "Optional LaTeX expression",
    "choices": ["A...", "B...", "C...", "D..."],
    "correctChoiceIndex": 0,
    "expectedNumeric": 12.4,
    "tolerance": 0.2,
    "requiredSigFigs": 3,
    "unit": "mol/L",
    "expectedEquation": "2 Fe(s) + 3 Cl2(g) -> 2 FeCl3(s)",
    "requireReducedCoefficients": true,
    "rubricKeywords": ["keyword1", "keyword2"],
    "modelAnswer": "Exact concise model answer",
    "explanation": "Clear grounded rationale",
    "commonTrap": "Most common student mistake",
    "sourceRef": "Source title"
  }]
}`,
      `PROJECT MATERIAL:\n${corpus}`,
    ].filter(Boolean).join("\n\n");

    for (const model of [WHITEPAPER_AUTHOR_MODEL, WHITEPAPER_FAST_MODEL]) {
      try {
        const res = await ai.models.generateContent({
          model,
          contents: prompt,
          config: {
            responseMimeType: "application/json",
            thinkingConfig: { thinkingLevel: model === WHITEPAPER_FAST_MODEL ? ThinkingLevel.LOW : ThinkingLevel.MEDIUM },
            maxOutputTokens: 16_384,
          },
        });
        const parsed = JSON.parse(cleanJsonString(res.text || ""));
        const normalized = normalizePracticeExamSpec(parsed, fallback);
        if (normalized.questions.length >= 4) return normalized;
      } catch (err: any) {
        console.warn(`[practice-exam-studio] Model ${model} failed:`, String(err?.message || err).slice(0, 140));
      }
    }
  } catch (err: any) {
    console.warn("[practice-exam-studio] Using deterministic fallback exam:", String(err?.message || err).slice(0, 140));
  }
  return fallback;
}

export async function startPracticeExamJob(opts: {
  store: DataStore;
  userId: string;
  reportId: string;
  mode?: PracticeExamMode;
  subject?: TutorialSubject;
  questionCount?: number;
  timeLimitMinutes?: number;
  style?: ReportStyle;
  visualTheme?: string;
  instructions?: string;
}): Promise<WhitePaperReport> {
  const { store, userId, reportId } = opts;
  const report = await store.getWhitePaperReport(userId, reportId);
  if (!report) throw new Error("Project report not found");

  const mode = normalizePracticeExamMode(opts.mode);
  const subject = resolvePracticeExamSubject(opts.subject, report.tutorialSubject);
  const questionCount = Math.max(4, Math.min(25, Math.round(opts.questionCount || defaultQuestionCountForMode(mode))));
  const timeLimitMinutes = Math.max(5, Math.min(180, Math.round(opts.timeLimitMinutes || defaultTimeLimitForMode(mode))));
  const style = normalizeReportStyle(opts.style || report.style);
  const theme = resolveVisualTheme(opts.visualTheme, style);
  const instructions = opts.instructions?.trim().slice(0, 1200) || undefined;

  const jobKey = `${userId}::${reportId}::practice_exam`;
  if (activePracticeExamJobs.has(jobKey)) return report;

  const now = new Date().toISOString();
  const queued = (await store.updateWhitePaperReport(userId, reportId, latest => ({
    ...latest,
    practiceExamStatus: "queued",
    practiceExamProgress: 6,
    practiceExamStage: `Authoring ${practiceExamModeLabel(mode)} (${questionCount} questions)…`,
    practiceExamMode: mode,
    practiceExamThemeId: theme.id,
    practiceExamError: undefined,
    updatedAt: now,
  }))) || report;
  emitUserSyncEvent(userId, { type: "report_update", report: queued });

  if (queued.actionItemId) {
    const updated = await store.updateActionItem(userId, queued.actionItemId, {
      practiceExamStatus: "queued",
      practiceExamProgress: 6,
    }).catch(() => null);
    if (updated) emitUserSyncEvent(userId, { type: "action_upsert", item: updated });
  }

  const job = runPracticeExamPipeline({
    store,
    userId,
    report: queued,
    mode,
    subject,
    questionCount,
    timeLimitMinutes,
    style,
    theme,
    instructions,
  })
    .catch(err => console.error("[practice-exam-studio] Uncaught job failure:", err))
    .finally(() => activePracticeExamJobs.delete(jobKey));

  activePracticeExamJobs.set(jobKey, job);
  return queued;
}

async function runPracticeExamPipeline(opts: {
  store: DataStore;
  userId: string;
  report: WhitePaperReport;
  mode: PracticeExamMode;
  subject: Exclude<TutorialSubject, "auto">;
  questionCount: number;
  timeLimitMinutes: number;
  style: ReportStyle;
  theme: VisualThemeDefinition;
  instructions?: string;
}): Promise<void> {
  const { store, userId, mode, subject, questionCount, timeLimitMinutes, style, theme, instructions } = opts;
  let current = { ...opts.report };
  const reg = registerStudioJob({
    kind: "practice_exam",
    userId,
    reportId: current.id,
    actionItemId: current.actionItemId || undefined,
    label: `Practice Exam (${practiceExamModeLabel(mode)})`,
  });

  const checkpoint = async (
    status: WhitePaperPracticeExamStatus,
    stage: string,
    progress: number,
    extra: Partial<WhitePaperReport> = {},
    actionExtra: Partial<ActionItemRecord> = {},
  ) => {
    reg.touch();
    const saved = await store.updateWhitePaperReport(userId, current.id, latest => ({
      ...latest,
      ...extra,
      practiceExamStatus: status,
      practiceExamStage: stage,
      practiceExamProgress: progress,
      updatedAt: new Date().toISOString(),
    }));
    if (saved) {
      current = saved;
    } else {
      current = await store.upsertWhitePaperReport({
        ...current,
        ...extra,
        practiceExamStatus: status,
        practiceExamStage: stage,
        practiceExamProgress: progress,
        updatedAt: new Date().toISOString(),
      });
    }
    emitUserSyncEvent(userId, { type: "report_update", report: current });
    if (current.actionItemId) {
      const updated = await store.updateActionItem(userId, current.actionItemId, {
        practiceExamStatus: status,
        practiceExamProgress: progress,
        ...actionExtra,
      }).catch(() => null);
      if (updated) emitUserSyncEvent(userId, { type: "action_upsert", item: updated });
    }
  };

  try {
    await checkpoint("authoring", `Drafting ${questionCount} grounded questions & grading rubrics…`, 28);
    const spec = await authorPracticeExamWithGemini(current, mode, subject, questionCount, timeLimitMinutes, instructions);

    await checkpoint("rendering", "Building printable exam packet, answer key & interactive portal…", 76);
    const variantId = `ex_${crypto.randomBytes(5).toString("hex")}`;
    const specAssetId = `exam-spec-${variantId}`;
    const packetAssetId = `exam-packet-${variantId}`;
    const answerKeyAssetId = `exam-key-${variantId}`;
    const htmlAssetId = `exam-html-${variantId}`;
    const thumbnailAssetId = `exam-thumb-${variantId}`;
    const attemptsAssetId = `exam-attempts-${variantId}`;
    const slug = slugifyTitle(spec.title || current.title);

    await Promise.all([
      store.saveWhitePaperAssetBlob(userId, current.id, {
        assetId: specAssetId,
        fileName: `${slug}-exam.json`,
        mimeType: "application/json",
        data: Buffer.from(JSON.stringify(spec), "utf8"),
      }),
      store.saveWhitePaperAssetBlob(userId, current.id, {
        assetId: packetAssetId,
        fileName: `${slug}-packet.html`,
        mimeType: "text/html; charset=utf-8",
        data: Buffer.from(renderPracticeExamPacketHtml(spec, theme), "utf8"),
      }),
      store.saveWhitePaperAssetBlob(userId, current.id, {
        assetId: answerKeyAssetId,
        fileName: `${slug}-answer-key.html`,
        mimeType: "text/html; charset=utf-8",
        data: Buffer.from(renderPracticeExamAnswerKeyHtml(spec, theme), "utf8"),
      }),
      store.saveWhitePaperAssetBlob(userId, current.id, {
        assetId: htmlAssetId,
        fileName: `${slug}-interactive.html`,
        mimeType: "text/html; charset=utf-8",
        data: Buffer.from(renderPracticeExamInteractiveHtml(spec, theme), "utf8"),
      }),
      store.saveWhitePaperAssetBlob(userId, current.id, {
        assetId: thumbnailAssetId,
        fileName: `${slug}-thumb.svg`,
        mimeType: "image/svg+xml",
        data: Buffer.from(renderPracticeExamThumbnailSvg(spec, theme), "utf8"),
      }),
    ]);

    const now = new Date().toISOString();
    const newVariant: PracticeExamVariant = {
      id: variantId,
      title: spec.title,
      subtitle: spec.subtitle,
      mode: spec.mode,
      subject: spec.subject,
      style,
      visualThemeId: theme.id,
      visualThemeName: theme.name,
      questionCount: spec.questions.length,
      timeLimitMinutes: spec.timeLimitMinutes,
      totalPoints: spec.totalPoints,
      passingPercent: spec.passingPercent,
      attemptCount: 0,
      specAssetId,
      packetAssetId,
      answerKeyAssetId,
      htmlAssetId,
      thumbnailAssetId,
      attemptsAssetId,
      createdAt: now,
      updatedAt: now,
    };

    const existing = Array.isArray(current.practiceExamVariants) ? [...current.practiceExamVariants] : [];
    existing.push(newVariant);
    const evicted: PracticeExamVariant[] = [];
    while (existing.length > MAX_PRACTICE_EXAM_VARIANTS) {
      const drop = existing.shift();
      if (drop) evicted.push(drop);
    }
    if (evicted.length > 0) {
      await Promise.all(
        evicted.flatMap(v =>
          [v.specAssetId, v.packetAssetId, v.answerKeyAssetId, v.htmlAssetId, v.thumbnailAssetId, v.attemptsAssetId]
            .filter(Boolean)
            .map(aid => store.deleteWhitePaperAssetBlob(userId, current.id, aid!).catch(() => {})),
        ),
      );
    }

    await checkpoint(
      "completed",
      `Practice Exam ready · ${spec.questions.length} questions · ${spec.timeLimitMinutes} min`,
      100,
      {
        practiceExamTitle: spec.title,
        practiceExamMode: spec.mode,
        practiceExamThemeId: theme.id,
        practiceExamQuestionCount: spec.questions.length,
        practiceExamThumbnailAssetId: thumbnailAssetId,
        practiceExamActiveVariantId: variantId,
        practiceExamVariants: existing,
        practiceExamError: undefined,
      },
      {
        practiceExamCount: existing.length,
        practiceExamQuestionCount: spec.questions.length,
      },
    );

    notifyUserJobCompletePush(store, userId, {
      title: "Practice Exam Ready",
      body: `${spec.title} (${spec.questions.length} questions, ${spec.timeLimitMinutes} min) is ready to take.`,
      deepLink: `meeker://research?id=${encodeURIComponent(current.actionItemId || current.id)}`,
      threadId: "meeker-practice-exam",
    }).catch(() => {});
  } catch (err: any) {
    const msg = String(err?.message || "Practice Exam generation failed").slice(0, 260);
    console.warn(`[practice-exam-studio] Failed for ${current.id}:`, msg);
    await checkpoint("failed", "Practice Exam generation failed", 0, { practiceExamError: msg });
  } finally {
    reg.finish();
  }
}

export async function loadPracticeExamPayload(opts: {
  store: DataStore;
  userId: string;
  reportId: string;
  variantId?: string;
}): Promise<{ variant: PracticeExamVariant; spec: PracticeExamSpec; attempts: PracticeExamAttemptResult[] } | null> {
  const report = await opts.store.getWhitePaperReport(opts.userId, opts.reportId);
  if (!report) return null;
  const variant = getPracticeExamVariant(report, opts.variantId);
  if (!variant) return null;
  const specBlob = await opts.store.getWhitePaperAssetBlob(opts.userId, opts.reportId, variant.specAssetId).catch(() => null);
  if (!specBlob || !specBlob.data.byteLength) return null;
  const spec = JSON.parse(specBlob.data.toString("utf8")) as PracticeExamSpec;
  let attempts: PracticeExamAttemptResult[] = [];
  if (variant.attemptsAssetId) {
    const attBlob = await opts.store.getWhitePaperAssetBlob(opts.userId, opts.reportId, variant.attemptsAssetId).catch(() => null);
    if (attBlob && attBlob.data.byteLength > 0) {
      try {
        const parsed = JSON.parse(attBlob.data.toString("utf8"));
        if (Array.isArray(parsed)) attempts = parsed;
      } catch {}
    }
  }
  return { variant, spec, attempts };
}

export async function submitPracticeExamAttempt(opts: {
  store: DataStore;
  userId: string;
  reportId: string;
  variantId?: string;
  answers: PracticeExamAttemptAnswer[];
  elapsedSeconds: number;
}): Promise<{ result: PracticeExamAttemptResult; variant: PracticeExamVariant; report: WhitePaperReport }> {
  const loaded = await loadPracticeExamPayload(opts);
  if (!loaded) throw new Error("Practice exam not found");
  const { variant, spec, attempts } = loaded;

  const result = await gradePracticeExamAttempt({
    spec,
    variantId: variant.id,
    answers: opts.answers,
    elapsedSeconds: opts.elapsedSeconds,
  });

  const nextAttempts = [...attempts, result].slice(-20);
  const attemptsAssetId = variant.attemptsAssetId || `exam-attempts-${variant.id}`;
  await opts.store.saveWhitePaperAssetBlob(opts.userId, opts.reportId, {
    assetId: attemptsAssetId,
    fileName: `${variant.id}-attempts.json`,
    mimeType: "application/json",
    data: Buffer.from(JSON.stringify(nextAttempts), "utf8"),
  });

  const now = new Date().toISOString();
  const bestScorePercent = Math.max(variant.bestScorePercent ?? 0, result.scorePercent);
  const updatedVariant: PracticeExamVariant = {
    ...variant,
    attemptCount: nextAttempts.length,
    lastScorePercent: result.scorePercent,
    bestScorePercent,
    attemptsAssetId,
    updatedAt: now,
  };
  const updatedReport = await opts.store.updateWhitePaperReport(opts.userId, opts.reportId, latest => ({
    ...latest,
    practiceExamVariants: (latest.practiceExamVariants || []).map(v =>
      v.id === variant.id ? updatedVariant : v,
    ),
    practiceExamLastScorePercent: result.scorePercent,
    updatedAt: now,
  }));
  if (!updatedReport) throw new Error("Report not found");
  emitUserSyncEvent(opts.userId, { type: "report_update", report: updatedReport });

  return { result, variant: updatedVariant, report: updatedReport };
}

export async function remediatePracticeExamWeakSpots(opts: {
  store: DataStore;
  userId: string;
  reportId: string;
  variantId?: string;
  target: "study_deck" | "tutorial";
}): Promise<{ ok: true; target: "study_deck" | "tutorial"; weakTopics: string[] }> {
  const loaded = await loadPracticeExamPayload(opts);
  if (!loaded) throw new Error("Practice exam not found");
  const latest = loaded.attempts[loaded.attempts.length - 1];
  const weakTopics = latest?.weakTopics?.length
    ? latest.weakTopics
    : Array.from(new Set(loaded.spec.questions.map(q => q.topic))).slice(0, 4);
  const missedPrompts = latest
    ? latest.questionGrades.filter(g => !g.correct).slice(0, 6).map(g => `Q${g.number} (${g.topic}): ${g.feedback}`)
    : [];
  const focus = [
    `Targeted remediation from Practice Exam "${loaded.spec.title}"`,
    weakTopics.length ? `Priority weak topics: ${weakTopics.join(", ")}` : "",
    missedPrompts.length ? `Missed items to reinforce:\n${missedPrompts.join("\n")}` : "",
  ].filter(Boolean).join("\n").slice(0, 1200);

  if (opts.target === "tutorial") {
    void generateTutorialForReport({
      store: opts.store,
      userId: opts.userId,
      reportId: opts.reportId,
      subject: loaded.spec.subject,
      visualThemeId: loaded.variant.visualThemeId,
      instructions: focus,
      forceRegenerate: true,
    }).catch(err => console.warn("[practice-exam] Remediation tutorial failed:", err?.message || err));
  } else {
    void generateStudyDeckForReport({
      store: opts.store,
      userId: opts.userId,
      reportId: opts.reportId,
      subject: loaded.spec.subject,
      cardCount: 16,
      visualThemeId: loaded.variant.visualThemeId,
      instructions: focus,
      force: true,
    }).catch(err => console.warn("[practice-exam] Remediation study deck failed:", err?.message || err));
  }
  return { ok: true, target: opts.target, weakTopics };
}

export async function renderStoredPracticeExamHtml(opts: {
  store: DataStore;
  userId: string;
  report: WhitePaperReport;
  variantId?: string;
  kind: "interactive" | "packet" | "answer_key";
  cspNonce?: string;
}): Promise<{ html: string; variant: PracticeExamVariant } | null> {
  const variant = getPracticeExamVariant(opts.report, opts.variantId);
  if (!variant) return null;
  const assetId = opts.kind === "packet"
    ? variant.packetAssetId
    : opts.kind === "answer_key"
      ? variant.answerKeyAssetId
      : variant.htmlAssetId;
  const blob = await opts.store.getWhitePaperAssetBlob(opts.userId, opts.report.id, assetId).catch(() => null);
  if (!blob || !blob.data.byteLength) return null;
  const raw = blob.data.toString("utf8");
  return {
    html: opts.kind === "interactive" && opts.cspNonce ? injectPracticeExamNonce(raw, opts.cspNonce) : raw,
    variant,
  };
}

// ---- Offline Self-Check (`npx tsx src/services/practice-exam-studio.ts`) ---

if (import.meta.url && process.argv[1] && fileURLToPath(import.meta.url) === process.argv[1]) {
  (async () => {
    // Practice Exam subject resolution: "auto"/blank/undefined inherits report.tutorialSubject before defaulting to "stem"
    assert.equal(resolvePracticeExamSubject("auto", "chemistry"), "chemistry");
    assert.equal(resolvePracticeExamSubject("  AUTO  ", "chemistry"), "chemistry");
    assert.equal(resolvePracticeExamSubject("", "chemistry"), "chemistry");
    assert.equal(resolvePracticeExamSubject("   ", "emergency_care"), "emergency_care");
    assert.equal(resolvePracticeExamSubject(undefined, "emergency_care"), "emergency_care");
    assert.equal(resolvePracticeExamSubject(null, "film_media"), "film_media");
    assert.equal(resolvePracticeExamSubject("unknown_subject", "chemistry"), "chemistry");
    assert.equal(resolvePracticeExamSubject("auto", "  Organic_Chemistry "), "chemistry");
    assert.equal(resolvePracticeExamSubject("coding", "chemistry"), "coding");
    assert.equal(resolvePracticeExamSubject("stem", "chemistry"), "stem");
    assert.equal(resolvePracticeExamSubject("auto", "auto"), "stem");
    assert.equal(resolvePracticeExamSubject("", undefined), "stem");
    assert.equal(resolvePracticeExamSubject(undefined, undefined), "stem");
    assert.equal(resolvePracticeExamSubject("auto", "unknown_subject"), "stem");

    assert.equal(countSignificantFigures("0.0450"), 3);
    assert.equal(countSignificantFigures("6.022e23"), 4);
    assert.equal(parseNumericResponse("3/4")?.value, 0.75);

    // Textbook, LaTeX-braced, Unicode-superscript, and bare-power-of-10 scientific notation + sig-fig preservation
    const sciCases: Array<{ input: string; expectedValue: number; expectedToken: string; expectedSigFigs: number }> = [
      { input: "6.022 \u00d7 10^23", expectedValue: 6.022e23, expectedToken: "6.022e23", expectedSigFigs: 4 },
      { input: "1.50 x 10^-3 M", expectedValue: 0.0015, expectedToken: "1.50e-3", expectedSigFigs: 3 },
      { input: "1.50 X 10^-3", expectedValue: 0.0015, expectedToken: "1.50e-3", expectedSigFigs: 3 },
      { input: "2.50 * 10^{-4}", expectedValue: 2.5e-4, expectedToken: "2.50e-4", expectedSigFigs: 3 },
      { input: "2.50 \\times 10^{-4}", expectedValue: 2.5e-4, expectedToken: "2.50e-4", expectedSigFigs: 3 },
      { input: "6.022 \u00d7 10\u00b2\u00b3", expectedValue: 6.022e23, expectedToken: "6.022e23", expectedSigFigs: 4 },
      { input: "1.8 \u00b7 10\u207b\u2075", expectedValue: 1.8e-5, expectedToken: "1.8e-5", expectedSigFigs: 2 },
      { input: "1.8 \u22c5 10\u207b\u2075", expectedValue: 1.8e-5, expectedToken: "1.8e-5", expectedSigFigs: 2 },
      { input: "10^-3", expectedValue: 0.001, expectedToken: "1e-3", expectedSigFigs: 1 },
      { input: "-10^2", expectedValue: -100, expectedToken: "-1e2", expectedSigFigs: 1 },
      { input: "\u221210\u00b2", expectedValue: -100, expectedToken: "-1e2", expectedSigFigs: 1 },
      { input: "10\u207b\u00b3", expectedValue: 0.001, expectedToken: "1e-3", expectedSigFigs: 1 },
    ];
    for (const tc of sciCases) {
      const parsed = parseNumericResponse(tc.input);
      assert.ok(parsed, `Expected parseNumericResponse(${JSON.stringify(tc.input)}) to succeed`);
      assert.equal(parsed.value, tc.expectedValue, `Value mismatch for ${tc.input}`);
      assert.equal(parsed.numericToken, tc.expectedToken, `Token mismatch for ${tc.input}`);
      assert.equal(countSignificantFigures(parsed.numericToken), tc.expectedSigFigs, `Sig figs mismatch for ${tc.input}`);
    }

    // Unicode minus, zero-denominator fractions, and non-finite overflow rejection
    const uMinus = parseNumericResponse("\u22120.500");
    assert.deepEqual(uMinus, { value: -0.5, numericToken: "-0.500" });
    assert.equal(countSignificantFigures(uMinus!.numericToken), 3);
    assert.equal(parseNumericResponse("\u22123/4")?.value, -0.75);
    for (const zeroDen of ["2/0", "1/-0", "1/\u22120", "1/0.0", "1/.0", "1/0."]) {
      assert.equal(parseNumericResponse(zeroDen), null, `Expected null for zero-denominator fraction ${zeroDen}`);
    }
    for (const overflow of ["1e999", "-1e999", "1 \u00d7 10^999", "10^999"]) {
      assert.equal(parseNumericResponse(overflow), null, `Expected null for overflowing value ${overflow}`);
    }

    // Hybrid e-notation lookbehind guard + linear-time non-backtracking sanity on 8,000-char inputs
    assert.deepEqual(parseNumericResponse("1.50e2 x 10^3"), { value: 150, numericToken: "1.50e2" });
    assert.deepEqual(parseNumericResponse("1.50e-2 x 10^3"), { value: 0.015, numericToken: "1.50e-2" });
    assert.deepEqual(parseNumericResponse("1.50e+2 x 10^3"), { value: 150, numericToken: "1.50e+2" });
    assert.deepEqual(parseNumericResponse("1.50E-2 \u00d7 10\u00b2"), { value: 0.015, numericToken: "1.50E-2" });

    const longDigitRun = "1".repeat(7999) + "a";
    const longDecRun = "1".repeat(4000) + "." + "1".repeat(3998) + "a";
    const longFracRun = "1".repeat(7999) + "/";
    const t0 = performance.now();
    assert.equal(parseNumericResponse(longDigitRun), null);
    assert.equal(parseNumericResponse(longDecRun), null);
    assert.equal(parseNumericResponse(longFracRun), null);
    const elapsedMs = performance.now() - t0;
    assert.ok(elapsedMs < 50, `Expected linear-time parsing (< 50 ms) on 8,000-char inputs, took ${elapsedMs.toFixed(2)} ms`);

    // Default numeric tolerance helper: no 0.01 floor for small nonzero answers, keep 0.01 for exact zero
    assert.ok(Math.abs(defaultNumericTolerance(1.8e-5) - 3.6e-7) < 1e-18);
    assert.equal(defaultNumericTolerance(0), 0.01);
    assert.equal(defaultNumericTolerance(-0), 0.01);

    const spec: PracticeExamSpec = {
      title: "CHEM 110 Midterm Practice",
      subtitle: "Stoichiometry, Gas Laws & Acid-Base Equilibria",
      mode: "midterm",
      subject: "chemistry",
      timeLimitMinutes: 45,
      totalPoints: 70,
      passingPercent: 75,
      instructions: "Show all work and observe significant figures.",
      questions: [
        {
          id: "q_1",
          number: 1,
          kind: "mcq",
          topic: "Acid-Base",
          points: 10,
          prompt: "Which acid is a strong monoprotic acid in water?",
          choices: ["HCl", "CH3COOH", "HF", "H2CO3"],
          correctChoiceIndex: 0,
          modelAnswer: "HCl",
          explanation: "HCl dissociates completely in aqueous solution.",
        },
        {
          id: "q_2",
          number: 2,
          kind: "numeric_symbolic",
          topic: "Stoichiometry",
          points: 10,
          prompt: "Calculate molarity of 0.250 mol NaCl in 0.500 L solution (3 sig figs).",
          expectedNumeric: 0.5,
          tolerance: 0.01,
          requiredSigFigs: 3,
          unit: "M",
          modelAnswer: "0.500 M",
          explanation: "M = 0.250 / 0.500 = 0.500 M.",
        },
        {
          id: "q_3",
          number: 3,
          kind: "numeric_symbolic",
          topic: "Gas Laws",
          points: 10,
          prompt: "Find pressure P for n=1, T=273 K, V=22.4 L.",
          expectedNumeric: 1.0,
          tolerance: 0.05,
          unit: "atm",
          modelAnswer: "1.00 atm",
          explanation: "Ideal gas law PV = nRT.",
        },
        {
          id: "q_4",
          number: 4,
          kind: "short_answer",
          topic: "Thermodynamics",
          points: 10,
          prompt: "When is a reaction spontaneous at all temperatures?",
          rubricKeywords: ["exothermic", "entropy", "negative", "positive"],
          modelAnswer: "When enthalpy is negative (exothermic) and entropy change is positive.",
          explanation: "ΔG = ΔH - TΔS < 0 for all T > 0.",
        },
        {
          id: "q_5",
          number: 5,
          kind: "balanced_equation",
          topic: "Chemical Reactions",
          points: 10,
          prompt: "Write the balanced chemical equation for iron(III) chloride formation from solid iron and chlorine gas.",
          expectedEquation: "2 Fe(s) + 3 Cl2(g) -> 2 FeCl3(s)",
          requireReducedCoefficients: true,
          modelAnswer: "2 Fe(s) + 3 Cl2(g) -> 2 FeCl3(s)",
          explanation: "2 Fe and 6 Cl atoms balance on both sides with smallest whole-number coefficients.",
        },
        {
          id: "q_6",
          number: 6,
          kind: "balanced_equation",
          topic: "Redox & Synthesis",
          points: 10,
          prompt: "Write the balanced equation for water synthesis from hydrogen and oxygen gas.",
          expectedEquation: "2 H2(g) + O2(g) -> 2 H2O(l)",
          requireReducedCoefficients: true,
          modelAnswer: "2 H2(g) + O2(g) -> 2 H2O(l)",
          explanation: "Reduce coefficients to smallest whole numbers (2, 1, 2).",
        },
        {
          id: "q_7",
          number: 7,
          kind: "balanced_equation",
          topic: "Net Ionic Equations",
          points: 10,
          prompt: "Write the balanced equation for formation of hydrogen peroxide from H2 and O2.",
          expectedEquation: "H2 + O2 -> H2O2",
          requireReducedCoefficients: true,
          modelAnswer: "H2 + O2 -> H2O2",
          explanation: "Hydrogen peroxide is H2O2, not water (H2O).",
        },
      ],
    };

    // Sanitizer round-trip check for balanced_equation fields
    const sanitized = normalizePracticeExamSpec(spec, spec);
    assert.equal(sanitized.questions[4].kind, "balanced_equation");
    assert.equal(sanitized.questions[4].expectedEquation, "2 Fe(s) + 3 Cl2(g) -> 2 FeCl3(s)");
    assert.equal(sanitized.questions[4].requireReducedCoefficients, true);

    const result = await gradePracticeExamAttempt({
      spec,
      variantId: "ex_1",
      elapsedSeconds: 1200,
      allowAiRubric: false,
      answers: [
        { questionId: "q_1", selectedChoiceIndex: 0 },
        { questionId: "q_2", textAnswer: "0.5 M" }, // right value, 1 sig fig instead of 3!
        { questionId: "q_3", textAnswer: "2.4 atm" }, // calculation error
        { questionId: "q_4", textAnswer: "When exothermic (negative enthalpy) and entropy increase is positive." },
        { questionId: "q_5", textAnswer: "3 Cl2(g) + 2 Fe(s) → 2 FeCl3(s)" }, // exact balanced (reordered)
        { questionId: "q_6", textAnswer: "4 H2 + 2 O2 -> 4 H2O" }, // non-reduced multiple -> 0.75 credit (8/10), calculation
        { questionId: "q_7", textAnswer: "2 H2 + O2 -> 2 H2O" }, // wrong species -> 0 credit, conceptual
      ],
    });
    assert.equal(result.questionGrades[0].correct, true);
    assert.equal(result.questionGrades[1].errorCategory, "sig_fig");
    assert.equal(result.questionGrades[1].pointsEarned, 7);
    assert.equal(result.questionGrades[2].errorCategory, "calculation");
    assert.equal(result.questionGrades[3].correct, true);
    assert.equal(result.questionGrades[4].correct, true);
    assert.equal(result.questionGrades[4].pointsEarned, 10);
    assert.equal(result.questionGrades[5].correct, false);
    assert.equal(result.questionGrades[5].pointsEarned, 8);
    assert.equal(result.questionGrades[5].errorCategory, "calculation");
    assert.ok(result.questionGrades[5].feedback.includes("divide by 2"));
    assert.equal(result.questionGrades[6].correct, false);
    assert.equal(result.questionGrades[6].pointsEarned, 0);
    assert.equal(result.questionGrades[6].errorCategory, "conceptual");
    assert.equal(result.errorBreakdown.sig_fig, 1);
    assert.equal(result.errorBreakdown.calculation, 2);
    assert.equal(result.errorBreakdown.conceptual, 1);
    assert.ok(result.weakTopics.includes("Gas Laws"));

    const theme = resolveVisualTheme("editorial_magazine", "editorial");
    const packet = renderPracticeExamPacketHtml(spec, theme);
    const key = renderPracticeExamAnswerKeyHtml(spec, theme);
    const interactive = injectPracticeExamNonce(renderPracticeExamInteractiveHtml(spec, theme), "exam_n1");
    const thumb = renderPracticeExamThumbnailSvg(spec, theme);
    assert.ok(packet.includes("Question 1") && packet.includes("Balanced Equation:") && !packet.includes("ANSWER KEY"));
    assert.ok(key.includes("ANSWER KEY") && key.includes("0.500") && key.includes("2 Fe(s) + 3 Cl2(g) -&gt; 2 FeCl3(s)"));
    assert.ok(interactive.includes('nonce="exam_n1"') && !interactive.includes("eval("));
    assert.ok(interactive.includes("chem-sym-btn") && interactive.includes("Expected Equation:") && interactive.includes("⇌") && interactive.includes("(aq)"));
    assert.ok(thumb.startsWith("<svg") && thumb.includes("MIDTERM EXAM"));

    const store = new InMemoryStore();
    assert.ok(store);

    // Server tolerance & Unicode-minus grading parity (small nonzero Ka, exact tolerance: 0, U+2212)
    const numericParityRawSpec: PracticeExamSpec = {
      title: "Numeric Tolerance & Notation Parity Check",
      subtitle: "Equilibrium constants, Unicode minus & exact-match checks",
      mode: "quiz",
      subject: "chemistry",
      timeLimitMinutes: 15,
      totalPoints: 40,
      passingPercent: 75,
      instructions: "Enter exact numeric values.",
      questions: [
        {
          id: "q_ka",
          number: 1,
          kind: "numeric_symbolic",
          topic: "Acid Equilibria",
          points: 10,
          prompt: "State Ka for acetic acid.",
          expectedNumeric: 1.8e-5,
          modelAnswer: "1.8 × 10^-5",
          explanation: "Ka for acetic acid at 25 C is 1.8e-5.",
        },
        {
          id: "q_uminus",
          number: 2,
          kind: "numeric_symbolic",
          topic: "Electrochemistry",
          points: 10,
          prompt: "Calculate E° (3 sig figs).",
          expectedNumeric: -0.5,
          requiredSigFigs: 3,
          unit: "V",
          modelAnswer: "-0.500 V",
          explanation: "Negative potential requires minus sign and 3 sig figs.",
        },
        {
          id: "q_exact0",
          number: 3,
          kind: "numeric_symbolic",
          topic: "Stoichiometry",
          points: 10,
          prompt: "Enter exact integer stoichiometric coefficient.",
          expectedNumeric: 5,
          tolerance: 0,
          modelAnswer: "5",
          explanation: "Exact integer match required (tolerance: 0).",
        },
        {
          id: "q_zero",
          number: 4,
          kind: "numeric_symbolic",
          topic: "Equilibrium",
          points: 10,
          prompt: "Net change at equilibrium.",
          expectedNumeric: 0,
          modelAnswer: "0",
          explanation: "Default tolerance for expectedNumeric === 0 stays 0.01.",
        },
      ],
    };

    const normalizedNumericSpec = normalizePracticeExamSpec(numericParityRawSpec, numericParityRawSpec);
    assert.ok(Math.abs((normalizedNumericSpec.questions[0].tolerance ?? -1) - 3.6e-7) < 1e-18);
    assert.equal(normalizedNumericSpec.questions[2].tolerance, 0);
    assert.equal(normalizedNumericSpec.questions[3].tolerance, 0.01);

    // Grade raw spec (omitted tolerance on q_ka) AND normalized spec: '0' must fail for 1.8e-5; '1.80e-5' and '−0.500' must pass
    const kaFailGrade = await gradePracticeExamAttempt({
      spec: numericParityRawSpec,
      variantId: "ex_num_1",
      elapsedSeconds: 120,
      allowAiRubric: false,
      answers: [
        { questionId: "q_ka", textAnswer: "0" },
        { questionId: "q_uminus", textAnswer: "\u22120.500" },
        { questionId: "q_exact0", textAnswer: "5.005" },
        { questionId: "q_zero", textAnswer: "0.005" },
      ],
    });
    assert.equal(kaFailGrade.questionGrades[0].correct, false, "Expected '0' to fail against 1.8e-5 without 0.01 floor");
    assert.equal(kaFailGrade.questionGrades[0].pointsEarned, 0);
    assert.equal(kaFailGrade.questionGrades[1].correct, true, "Expected Unicode minus '−0.500' to earn full credit");
    assert.equal(kaFailGrade.questionGrades[1].pointsEarned, 10);
    assert.equal(kaFailGrade.questionGrades[1].errorCategory, undefined);
    assert.equal(kaFailGrade.questionGrades[2].correct, false, "Expected off-by-0.005 to fail when tolerance is 0");
    assert.equal(kaFailGrade.questionGrades[3].correct, true, "Expected 0.005 to pass within default 0.01 tolerance for 0");

    const kaPassGrade = await gradePracticeExamAttempt({
      spec: normalizedNumericSpec,
      variantId: "ex_num_2",
      elapsedSeconds: 120,
      allowAiRubric: false,
      answers: [
        { questionId: "q_ka", textAnswer: "1.80e-5" },
        { questionId: "q_uminus", textAnswer: "\u22120.500" },
        { questionId: "q_exact0", textAnswer: "5" },
        { questionId: "q_zero", textAnswer: "0" },
      ],
    });
    assert.equal(kaPassGrade.questionGrades[0].correct, true);
    assert.equal(kaPassGrade.questionGrades[1].correct, true);
    assert.equal(kaPassGrade.questionGrades[2].correct, true);
    assert.equal(kaPassGrade.questionGrades[3].correct, true);

    // Execute extracted inline script from renderPracticeExamInteractiveHtml in node:vm to verify web-runner numeric parity
    const webSpec: PracticeExamSpec = {
      title: "Interactive Runner Numeric Parity",
      subtitle: "Client-side numeric parsing and tolerance verification",
      mode: "quiz",
      subject: "chemistry",
      timeLimitMinutes: 15,
      totalPoints: 120,
      passingPercent: 75,
      instructions: "Complete all items.",
      questions: [
        { id: "w_frac", number: 1, kind: "numeric_symbolic", topic: "Fractions", points: 10, prompt: "3/4", expectedNumeric: 0.75, modelAnswer: "0.75", explanation: "3/4 = 0.75" },
        { id: "w_uminus", number: 2, kind: "numeric_symbolic", topic: "Signs", points: 10, prompt: "-0.500", expectedNumeric: -0.5, modelAnswer: "-0.500", explanation: "Unicode minus" },
        { id: "w_sci", number: 3, kind: "numeric_symbolic", topic: "Avogadro", points: 10, prompt: "NA", expectedNumeric: 6.022e23, modelAnswer: "6.022e23", explanation: "Textbook sci notation" },
        { id: "w_ka_pass", number: 4, kind: "numeric_symbolic", topic: "Ka pass", points: 10, prompt: "Ka", expectedNumeric: 1.8e-5, modelAnswer: "1.8e-5", explanation: "Small nonzero pass" },
        { id: "w_ka_fail", number: 5, kind: "numeric_symbolic", topic: "Ka fail", points: 10, prompt: "Ka", expectedNumeric: 1.8e-5, modelAnswer: "1.8e-5", explanation: "Small nonzero rejects 0" },
        { id: "w_bare10", number: 6, kind: "numeric_symbolic", topic: "Power10", points: 10, prompt: "10^-3", expectedNumeric: 0.001, modelAnswer: "0.001", explanation: "Bare power of 10" },
        { id: "w_bare10_neg", number: 7, kind: "numeric_symbolic", topic: "NegPower10", points: 10, prompt: "-10^2", expectedNumeric: -100, modelAnswer: "-100", explanation: "Negative bare power of 10" },
        { id: "w_exact_fail", number: 8, kind: "numeric_symbolic", topic: "Exact fail", points: 10, prompt: "Exact 5", expectedNumeric: 5, tolerance: 0, modelAnswer: "5", explanation: "tolerance: 0 rejects 5.005" },
        { id: "w_exact_pass", number: 9, kind: "numeric_symbolic", topic: "Exact pass", points: 10, prompt: "Exact 5", expectedNumeric: 5, tolerance: 0, modelAnswer: "5", explanation: "tolerance: 0 accepts 5" },
        { id: "w_zero_den", number: 10, kind: "numeric_symbolic", topic: "Zero den", points: 10, prompt: "2", expectedNumeric: 2, modelAnswer: "2", explanation: "2/0 must not parse as 2" },
        { id: "w_hybrid", number: 11, kind: "numeric_symbolic", topic: "Hybrid", points: 10, prompt: "0.015", expectedNumeric: 0.015, modelAnswer: "0.015", explanation: "Hybrid e-notation keeps 1.50e-2" },
        { id: "w_overflow", number: 12, kind: "numeric_symbolic", topic: "Overflow", points: 10, prompt: "1", expectedNumeric: 1, modelAnswer: "1", explanation: "1 x 10^999 overflows and must fail" },
      ],
    };

    const webHtml = injectPracticeExamNonce(renderPracticeExamInteractiveHtml(webSpec, theme), "exam_web_n1");
    assert.ok(webHtml.includes('nonce="exam_web_n1"') && !webHtml.includes("eval("));
    const scriptMatch = webHtml.match(/<script nonce="exam_web_n1">([\s\S]*?)<\/script>/);
    assert.ok(scriptMatch && scriptMatch[1], "Expected inline script in renderPracticeExamInteractiveHtml output");

    type MockEl = {
      tag: string;
      id: string;
      className: string;
      textContent: string;
      value: string;
      style: Record<string, string>;
      children: MockEl[];
      listeners: Record<string, Array<() => void>>;
      appendChild: (c: MockEl) => MockEl;
      setAttribute: (k: string, v: string) => void;
      addEventListener: (ev: string, fn: () => void) => void;
      focus: () => void;
    };
    const byId = new Map<string, MockEl>();
    const textareas: MockEl[] = [];
    const makeEl = (tag: string, id = ""): MockEl => {
      const el: MockEl = {
        tag,
        id,
        className: "",
        textContent: "",
        value: "",
        style: {},
        children: [],
        listeners: {},
        appendChild(c: MockEl) {
          this.children.push(c);
          if (c.id) byId.set(c.id, c);
          return c;
        },
        setAttribute() {},
        addEventListener(ev: string, fn: () => void) {
          (this.listeners[ev] ||= []).push(fn);
        },
        focus() {},
      };
      if (id) byId.set(id, el);
      if (tag === "textarea") textareas.push(el);
      return el;
    };
    makeEl("div", "exHost");
    const resBox = makeEl("div", "exResult");
    makeEl("span", "exTimer");
    const btnSubmit = makeEl("button", "btnSubmit");

    const sandbox = {
      document: {
        getElementById: (id: string) => byId.get(id) || null,
        createElement: (tag: string) => makeEl(tag),
        createTextNode: (text: string) => ({ text }),
      },
      window: { scrollTo: () => {} },
      setInterval: () => 1,
      clearInterval: () => {},
    };
    vm.runInNewContext(scriptMatch[1], sandbox);

    const webInputs = [
      "3/4",
      "\u22120.500",
      "6.022 \u00d7 10^23",
      "1.8 \u00b7 10\u207b\u2075",
      "0",
      "10^-3",
      "-10^2",
      "5.005",
      "5",
      "2/0",
      "1.50e-2 x 10^3",
      "1 \u00d7 10^999",
    ];
    assert.equal(textareas.length, webInputs.length);
    webInputs.forEach((val, idx) => {
      textareas[idx].value = val;
      for (const fn of textareas[idx].listeners.input || []) fn();
    });
    for (const fn of btnSubmit.listeners.click || []) fn();

    assert.ok(byId.get("fb_w_frac")?.textContent.startsWith("✓ "), "Web runner should accept '3/4' for 0.75");
    assert.ok(byId.get("fb_w_uminus")?.textContent.startsWith("✓ "), "Web runner should accept '−0.500' for -0.5");
    assert.ok(byId.get("fb_w_sci")?.textContent.startsWith("✓ "), "Web runner should accept '6.022 × 10^23' for 6.022e23");
    assert.ok(byId.get("fb_w_ka_pass")?.textContent.startsWith("✓ "), "Web runner should accept '1.8 · 10⁻⁵' for 1.8e-5");
    assert.ok(byId.get("fb_w_ka_fail")?.textContent.startsWith("✗ "), "Web runner should reject '0' for 1.8e-5 (no 0.01 floor)");
    assert.ok(byId.get("fb_w_bare10")?.textContent.startsWith("✓ "), "Web runner should accept '10^-3' for 0.001");
    assert.ok(byId.get("fb_w_bare10_neg")?.textContent.startsWith("✓ "), "Web runner should accept '-10^2' for -100");
    assert.ok(byId.get("fb_w_exact_fail")?.textContent.startsWith("✗ "), "Web runner should reject off-by-0.005 when tolerance is 0");
    assert.ok(byId.get("fb_w_exact_pass")?.textContent.startsWith("✓ "), "Web runner should accept exact '5' when tolerance is 0");
    assert.ok(byId.get("fb_w_zero_den")?.textContent.startsWith("✗ "), "Web runner should reject '2/0' instead of parsing numerator 2");
    assert.ok(byId.get("fb_w_hybrid")?.textContent.startsWith("✓ "), "Web runner should keep 1.50e-2 on '1.50e-2 x 10^3'");
    assert.ok(byId.get("fb_w_overflow")?.textContent.startsWith("✗ "), "Web runner should reject overflowing '1 × 10^999'");
    assert.ok(resBox.textContent.includes("(80 / 120 pts)"), `Unexpected web runner score summary: ${resBox.textContent}`);

    console.log("practice-exam-studio self-check ✓ (MCQ, numeric parsing/tolerance/sig-fig parity, ReDoS guard, balanced_equation grading, rubric grading, printable packet/key, nonce-CSP web runner & SVG thumb verified)");
  })().catch(err => {
    console.error(err);
    process.exit(1);
  });
}
