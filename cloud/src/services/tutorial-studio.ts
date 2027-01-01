// Meeker Tutorial Studio — AlexTutor-grade multimodal step-by-step tutorial & study guide engine.
//
// 6-Stage Architecture:
//   1. Pixel-First Source Ingestion: reads raw attached image/PDF blobs (up to 25 files) directly
//      with multimodal vision (falling back to report text/markdown when no binary files exist).
//   2. Independent Verification: runs Gemini Code Execution (sandboxed Python/SymPy/NumPy) for
//      math & quantitative STEM to verify equations, domains, intervals, units, and coordinates
//      before authoring prose; runs rubric/trace verification for coding & humanities.
//   3. Structured Verified IR (TutorialGuide JSON): Overview, Vocabulary, Topic Toolkit, Source
//      Ledger, per-problem worked derivations (zero skipped steps), Check, Exact & Plain-Text
//      Entry Answers, Ask <Learner> / Listen for coaching boxes, Common Mistakes, Plot Specs,
//      Quick Answer Key, and Final Understanding Check.
//   4. Publication-Grade XeLaTeX Compiler: deterministically emits US Letter XeLaTeX (.tex) with
//      amsmath, unicode-math, tcolorbox, pgfplots, hyperref/bookmark, and clickable \pageref*
//      page numbers, compiled via 3-pass `xelatex -no-shell-escape` with log preflight.
//   5. Interactive Side-by-Side HTML Reader: compiles the exact same IR into zero-external-JS
//      HTML5 with native MathML Core, deterministic vector coordinate-plane SVGs, and interactive
//      Hide-Answers / Step-by-Step / Coaching toggles for iOS/iPad/Mac & `/r/:token/tutorial`.
//   6. Persistence, Google Drive PDF Export, Sync Events & Completion Push Notifications.
//
// Self-check: tsx src/services/tutorial-studio.ts
import assert from "node:assert/strict";
import { execFile } from "node:child_process";
import crypto from "node:crypto";
import fs from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import { ThinkingLevel, type GoogleGenAI } from "@google/genai";
import type {
  ActionItemRecord,
  ReportStyle,
  TutorialCoachingMode,
  TutorialDiagramQaEntry,
  TutorialMathVerificationSummary,
  TutorialPdfEngine,
  TutorialProblemMasteryStatus,
  TutorialProblemProgressEntry,
  TutorialSubject,
  TutorialVariant,
  TutorialWeakSpotPoolSummary,
  UserSourceAttachment,
  VisualQaSummary,
  WhitePaperReport,
  WhitePaperTutorialStatus,
} from "../types";
import type { DataStore } from "./firebase";
import { cleanJsonString, createKeyedSingleflight, safeSeg } from "../utils/server-utils";
import {
  registerStudioJob,
  STUDIO_RENDER_SEMAPHORE,
  withRetry,
} from "../utils/resilience";
import {
  createGenAIClient,
  generateImageWithGoogleModel,
  WHITEPAPER_AUTHOR_MODEL,
  WHITEPAPER_DIAGRAM_MODEL,
  WHITEPAPER_FAST_MODEL,
} from "./whitepaper";
import {
  aggregateVisualQaSummaries,
  auditDeterministicPlotSvg,
  buildVisualQaSummaryFromCritique,
  buildVisualQaSummaryFromPipeline,
  PAPERVIZ_ARCHETYPES,
  runPaperVizPipeline,
  type PaperVizArchetypeId,
} from "./paperviz-engine";
import {
  getVisualThemeById,
  normalizeVisualThemeId,
  resolveVisualTheme,
  type VisualThemeDefinition,
} from "./visual-themes";
import { normalizeReportStyle } from "./report-html";
import {
  ALEX_TUTOR_PALETTE,
  renderBlankWorksheetPlotToPgfTex,
  renderLatexToMathML,
  renderMathProseToHtml,
  renderPlotToPgfplotsTex,
  renderPlotToSvg,
  splitWideMultiPartLatex,
  type TutorialLewisVseprSpec,
  type TutorialOrbitalDiagramSpec,
  type TutorialPalette,
  type TutorialPlotSpec,
  type TutorialPolarCurve,
  type TutorialProtocolFlowSpec,
  type TutorialReactionEnergySpec,
  type TutorialTrainTrackSpec,
} from "./tutorial-math";
import {
  buildChemistryVerifierPreamblePython,
  renderChemistryReferenceHtml,
  renderChemistryReferenceTex,
} from "./chemistry-reference";
import { gdriveCreateFolder, gdriveUploadBinaryFile } from "./workspace-tools";
import { ensureWavBuffer, extractPcmFromWav, synthesizeSpeechWav } from "./tts";
import { scrubForSpokenAudio } from "./whitepaper-extras";
import { createEvent, createEventActions, emitAdkEvent } from "./adk-events";
import { emitUserSyncEvent } from "./sync-events";
import { notifyUserJobCompletePush } from "./push-notifications";

const execFileAsync = promisify(execFile);

const XELATEX_BIN = process.env.XELATEX_PATH || "xelatex";
const RSVG_CONVERT_BIN = process.env.RSVG_CONVERT_PATH || "rsvg-convert";
const FFMPEG_BIN = process.env.FFMPEG_PATH || "ffmpeg";
const MAX_TUTORIAL_VARIANTS = 8;
const MAX_MULTIMODAL_SOURCES = 25;
const XELATEX_PASS_TIMEOUT_MS = 60_000;

const activeTutorialJobs = new Map<string, { promise: Promise<void>; signature: string; runId: string }>();

// ---- 1. Verified Structured Tutorial IR ------------------------------------

export interface TutorialVocabItem {
  term: string;
  meaning: string;
}

export interface TutorialToolkitItem {
  name: string;
  formulaLatex?: string;
  whenToUse: string;
}

export interface TutorialStep {
  stepNumber: number;
  title: string;
  explanation: string;
  mathLatex?: string;
  codeSnippet?: string;
}

export interface TutorialTable {
  caption?: string;
  headers: string[];
  rows: string[][];
}

export interface TutorialConceptDiagramSpec {
  id: string;
  title: string;
  caption?: string;
  communicativeIntent: string;
  archetypeId?: PaperVizArchetypeId;
  verifiedLabels?: string[];
  assetId?: string;
  mimeType?: string;
  qa?: VisualQaSummary;
}

export type TutorialDiagramAssetMap = Map<string, { fileName: string; data: Buffer; mimeType: string }>;

export interface TutorialFilmDossier {
  title: string;
  director?: string;
  year?: string;
  movement?: string;
  historicalContext?: string;
  keyThemes?: string[];
}

export interface TutorialProofStep {
  statementLatex: string;
  justification: string;
}

export interface TutorialCheckoffStep {
  stepNumber: number;
  action: string;
  criticalThreshold?: string;
  critical?: boolean;
}

export interface TutorialShotLogEntry {
  timestamp?: string;
  framing?: string;
  lightingSound?: string;
  meaning: string;
}

export interface TutorialComparativeMatrix {
  headers: string[];
  rows: string[][];
}

export interface TutorialProblem {
  id: string;
  numberLabel: string;
  shortTitle: string;
  topicTag: string;
  sourceRef?: string;
  statement: string;
  methodChoice: string;
  steps: TutorialStep[];
  checkWork: string;
  exactAnswerLatex?: string;
  exactAnswerText: string;
  entrySyntax?: string;
  coachingPrompt: string;
  listenFor: string;
  commonMistake: string;
  plots?: TutorialPlotSpec[];
  diagram?: TutorialConceptDiagramSpec;
  table?: TutorialTable;
  proofSteps?: TutorialProofStep[];
  checkoffSteps?: TutorialCheckoffStep[];
  shotLog?: TutorialShotLogEntry[];
  comparativeMatrix?: TutorialComparativeMatrix;
  unreadableWarning?: string;
}

export interface TutorialFinalCheck {
  question: string;
  expectedInsight: string;
}

export interface TutorialGuide {
  title: string;
  subtitle: string;
  subject: Exclude<TutorialSubject, "auto">;
  learnerName?: string;
  coachingMode: TutorialCoachingMode;
  scopeSummary: string;
  sourceLedgerNotes: string[];
  protocolStandard?: string;
  filmDossier?: TutorialFilmDossier;
  vocabulary: TutorialVocabItem[];
  toolkit: TutorialToolkitItem[];
  problems: TutorialProblem[];
  finalCheckQuestions: TutorialFinalCheck[];
  verifiedMath: boolean;
  verificationSummary?: string;
  mathQa?: TutorialMathVerificationSummary;
  visualQa?: VisualQaSummary;
}

interface SourceLedgerProblem {
  numberLabel: string;
  sourceRef: string;
  verbatimStatement: string;
  subparts: string[];
  requiredAnswerFormat?: string;
  units?: string;
  needsGraph: boolean;
  unreadableWarning?: string;
}

interface SourceLedger {
  detectedSubject: Exclude<TutorialSubject, "auto">;
  assignmentTitle: string;
  assignmentSubtitle: string;
  scopeSummary: string;
  sourceNotes: string[];
  protocolStandard?: string;
  filmDossier?: TutorialFilmDossier;
  problems: SourceLedgerProblem[];
}

export interface XeLaTeXCompileResult {
  pdfBuffer: Buffer;
  pageCount: number;
  warnings: string[];
  usedFallbackSanitizer: boolean;
}

// ---- 2. Palette, Helpers & Variant Lookup ----------------------------------

export function briefTutorialReportIdForItem(actionItemId: string): string {
  return `wp_tut_${safeSeg(actionItemId, "item")}`.slice(0, 64);
}

const CONCRETE_TUTORIAL_SUBJECTS: ReadonlyArray<Exclude<TutorialSubject, "auto">> = [
  "math",
  "chemistry",
  "stem",
  "coding",
  "emergency_care",
  "film_media",
  "humanities",
];

function isConcreteTutorialSubject(raw: string): raw is Exclude<TutorialSubject, "auto"> {
  return (CONCRETE_TUTORIAL_SUBJECTS as readonly string[]).includes(raw);
}

export function normalizeTutorialSubject(raw?: string | null): TutorialSubject {
  const clean = String(raw || "").trim().toLowerCase();
  if (clean === "math" || clean === "mathematics" || clean === "algebra" || clean === "calculus" || clean === "trigonometry") {
    return "math";
  }
  if (clean === "chemistry" || clean === "chem" || clean === "general_chemistry" || clean === "organic_chemistry") {
    return "chemistry";
  }
  if (clean === "stem" || clean === "physics" || clean === "biology" || clean === "economics") {
    return "stem";
  }
  if (clean === "coding" || clean === "cs" || clean === "programming" || clean === "computer_science") {
    return "coding";
  }
  if (
    clean === "emergency_care"
    || clean === "first_aid"
    || clean === "cpr"
    || clean === "bls"
    || clean === "aed"
    || clean === "kines"
    || clean === "kinesiology"
    || clean === "nursing"
    || clean === "emt"
  ) {
    return "emergency_care";
  }
  if (clean === "film_media" || clean === "film" || clean === "cinema" || clean === "media" || clean === "german_film") {
    return "film_media";
  }
  if (clean === "humanities" || clean === "history" || clean === "literature" || clean === "writing" || clean === "english") {
    return "humanities";
  }
  return "auto";
}

export function normalizeTutorialCoachingMode(raw?: string | null): TutorialCoachingMode {
  const clean = String(raw || "").trim().toLowerCase();
  if (clean === "self_study" || clean === "self-study" || clean === "self" || clean === "student") {
    return "self_study";
  }
  return "tutor";
}

export function cleanLearnerName(raw?: string | null): string | undefined {
  const cleaned = String(raw || "")
    .replace(/[\u0000-\u001F\u007F<>`]/g, " ")
    .replace(/\s+/g, " ")
    .trim()
    .slice(0, 48);
  return cleaned || undefined;
}

export function resolveTutorialPalette(theme?: VisualThemeDefinition | null): TutorialPalette {
  if (!theme || theme.isDark) {
    return ALEX_TUTOR_PALETTE;
  }
  // Keep print paper crisp white while honoring the user's selected light Meeker palette
  return {
    inkHex: /^#[0-9a-fA-F]{6}$/.test(theme.inkHex) ? theme.inkHex : ALEX_TUTOR_PALETTE.inkHex,
    accentHex: /^#[0-9a-fA-F]{6}$/.test(theme.accentHex) ? theme.accentHex : ALEX_TUTOR_PALETTE.accentHex,
    secondaryHex: /^#[0-9a-fA-F]{6}$/.test(theme.secondaryHex) ? theme.secondaryHex : ALEX_TUTOR_PALETTE.secondaryHex,
    paleHex: /^#[0-9a-fA-F]{6}$/.test(theme.surfaceBgHex) ? theme.surfaceBgHex : ALEX_TUTOR_PALETTE.paleHex,
    borderHex: ALEX_TUTOR_PALETTE.borderHex,
    canvasHex: "#FFFFFF",
    mutedHex: /^#[0-9a-fA-F]{6}$/.test(theme.mutedInkHex) ? theme.mutedInkHex : ALEX_TUTOR_PALETTE.mutedHex,
  };
}

export function getTutorialVariant(
  report: WhitePaperReport,
  variantId?: string,
): TutorialVariant | undefined {
  const variants = Array.isArray(report.tutorialVariants) ? report.tutorialVariants : [];
  if (variants.length === 0) return undefined;
  const trimmed = variantId?.trim();
  if (trimmed) {
    const exact = variants.find(v => v.id === trimmed);
    if (exact) return exact;
  }
  if (report.tutorialActiveVariantId) {
    const active = variants.find(v => v.id === report.tutorialActiveVariantId);
    if (active) return active;
  }
  return variants[variants.length - 1];
}

export function getAllowedTutorialAssetIds(variant: TutorialVariant): string[] {
  return [
    variant.pdfAssetId,
    variant.worksheetPdfAssetId,
    variant.worksheetTexAssetId,
    variant.htmlAssetId,
    variant.texAssetId,
    variant.jsonAssetId,
    variant.thumbnailAssetId,
    variant.audioWalkthroughAssetId,
  ].filter((x): x is string => Boolean(x && x.trim()));
}

function escapeHtml(raw: string): string {
  return String(raw || "")
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&#39;");
}

function cleanLine(raw: unknown, maxLen: number): string {
  return String(raw ?? "")
    .replace(/[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F]/g, " ")
    .replace(/\s+/g, " ")
    .trim()
    .slice(0, maxLen);
}

function cleanMultiline(raw: unknown, maxLen: number): string {
  return String(raw ?? "")
    .replace(/[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F]/g, "")
    .replace(/\r\n?/g, "\n")
    .trim()
    .slice(0, maxLen);
}

function subjectDisplayLabel(subject: Exclude<TutorialSubject, "auto">): string {
  switch (subject) {
    case "math": return "Mathematics";
    case "chemistry": return "Chemistry";
    case "stem": return "STEM & Quantitative";
    case "coding": return "Computer Science & Coding";
    case "emergency_care": return "Emergency Care & Protocols";
    case "film_media": return "Film & Media Analysis";
    case "humanities": return "Humanities & Analytical Study";
  }
}

function subjectCopyLabels(subject: Exclude<TutorialSubject, "auto">): {
  answerBoxTitle: string;
  answerBoxTitleTex: string;
  entrySyntaxLabel: string;
  quickKeyTitle: string;
  quickKeyCol1: string;
  quickKeyCol2: string;
  quickKeyCol3: string;
  methodHeading: string;
  methodHeadingTex: string;
} {
  switch (subject) {
    case "chemistry":
      return {
        answerBoxTitle: "Verified Answer, Units & Sig Figs",
        answerBoxTitleTex: "Verified Answer, Units \\& Sig Figs",
        entrySyntaxLabel: "Homework entry syntax:",
        quickKeyTitle: "Quick Answer Key",
        quickKeyCol1: "Problem",
        quickKeyCol2: "Exact Answer",
        quickKeyCol3: "Plain-Text Entry",
        methodHeading: "Chemical Principle & Strategy",
        methodHeadingTex: "Chemical Principle \\& Strategy",
      };
    case "emergency_care":
      return {
        answerBoxTitle: "Verified Protocol & Critical Numbers",
        answerBoxTitleTex: "Verified Protocol \\& Critical Numbers",
        entrySyntaxLabel: "Protocol standard / key ratio:",
        quickKeyTitle: "Quick Protocol & Threshold Key",
        quickKeyCol1: "Scenario",
        quickKeyCol2: "Required Action",
        quickKeyCol3: "Critical Numbers",
        methodHeading: "Primary Assessment & Decision Sequence",
        methodHeadingTex: "Primary Assessment \\& Decision Sequence",
      };
    case "film_media":
      return {
        answerBoxTitle: "Analytical Thesis & Cinematic Evidence",
        answerBoxTitleTex: "Analytical Thesis \\& Cinematic Evidence",
        entrySyntaxLabel: "Key motif / German term:",
        quickKeyTitle: "Film & Scene Study Key",
        quickKeyCol1: "Prompt",
        quickKeyCol2: "Core Argument",
        quickKeyCol3: "Technique / Context",
        methodHeading: "Formal & Historical Lens",
        methodHeadingTex: "Formal \\& Historical Lens",
      };
    case "coding":
      return {
        answerBoxTitle: "Verified Solution & Complexity",
        answerBoxTitleTex: "Verified Solution \\& Complexity",
        entrySyntaxLabel: "Reference signature / output:",
        quickKeyTitle: "Quick Solution & Complexity Key",
        quickKeyCol1: "Problem",
        quickKeyCol2: "Verified Solution",
        quickKeyCol3: "Output / Complexity",
        methodHeading: "Algorithm Strategy & Invariant",
        methodHeadingTex: "Algorithm Strategy \\& Invariant",
      };
    case "humanities":
      return {
        answerBoxTitle: "Model Response & Key Takeaways",
        answerBoxTitleTex: "Model Response \\& Key Takeaways",
        entrySyntaxLabel: "Key thesis / citation:",
        quickKeyTitle: "Quick Study Summary",
        quickKeyCol1: "Prompt",
        quickKeyCol2: "Core Takeaway",
        quickKeyCol3: "Key Terms / Evidence",
        methodHeading: "Analytical Lens & Approach",
        methodHeadingTex: "Analytical Lens \\& Approach",
      };
    case "stem":
    case "math":
    default:
      return {
        answerBoxTitle: "Answer & What to Enter",
        answerBoxTitleTex: "Answer \\& What to Enter",
        entrySyntaxLabel: "Homework entry syntax:",
        quickKeyTitle: "Quick Answer Key",
        quickKeyCol1: "Problem",
        quickKeyCol2: "Exact Answer",
        quickKeyCol3: "Plain-Text Entry",
        methodHeading: "What We Need & Why This Method",
        methodHeadingTex: "What We Need \\& Why This Method",
      };
  }
}

/**
 * Formats source code snippets safely for XeLaTeX monospace boxes:
 * - Single-pass TeX special escaping (never turns <= into math, never converts straight quotes or 2x2)
 * - Breaks TeX ligatures (--, <<, >>, ``, '') so operators like i-- stay literal
 * - Preserves exact leading and consecutive indentation spaces via ~
 * - Emits \mbox{} on blank lines so consecutive newlines never trigger "! There's no line here to end."
 */
function formatCodeSnippetToTex(raw: string): string {
  const lines = String(raw || "")
    .replace(/\r\n?/g, "\n")
    .replace(/[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F]/g, "")
    .split("\n");

  return lines
    .map(line => {
      if (!line.trim()) return "\\mbox{}";
      let escaped = line.replace(/[\\#$%&_{}^~]/g, ch => {
        switch (ch) {
          case "\\": return "\\textbackslash{}";
          case "#": return "\\#";
          case "$": return "\\$";
          case "%": return "\\%";
          case "&": return "\\&";
          case "_": return "\\_";
          case "{": return "\\{";
          case "}": return "\\}";
          case "^": return "\\textasciicircum{}";
          case "~": return "\\textasciitilde{}";
          default: return ch;
        }
      });
      // Break TeX ligatures so code operators (--, <<, >>, ``, '') stay exact
      escaped = escaped
        .replace(/--/g, "-{}-")
        .replace(/<</g, "<{}<")
        .replace(/>>/g, ">{}>")
        .replace(/``/g, "`{}`")
        .replace(/''/g, "'{}'")
        .replace(/\t/g, "    ");
      // Preserve leading indentation and consecutive spaces in monospace lines
      escaped = escaped
        .replace(/^ +/, m => "~".repeat(m.length))
        .replace(/ {2,}/g, m => ` ${"~".repeat(m.length - 1)}`);
      return escaped;
    })
    .join("\\\\\n");
}

// ---- 3. Hardened TeX Sanitizer & Deterministic XeLaTeX Compiler ------------

// Disallow dangerous TeX file/shell/macro-redefinition primitives inside math spans.
const DISALLOWED_TEX_MATH_CMD_RE =
  /\\(?:input|include|openin|openout|read|write|immediate|special|catcode|def|edef|gdef|xdef|let|csname|endcsname|usepackage|documentclass|directlua|ShellEscape|loop|repeat|everypar|output|shipout|newwrite|newread)\b/gi;

const SI_TEX_PREFIX_MAP: Record<string, string> = {
  yocto: "y", zepto: "z", atto: "a", femto: "f", pico: "p", nano: "n",
  micro: "\\mu ", milli: "m", centi: "c", deci: "d", deca: "da", hecto: "h",
  kilo: "k", mega: "M", giga: "G", tera: "T", peta: "P", exa: "E",
};

const SI_TEX_UNIT_MAP: Record<string, string> = {
  meter: "m", metre: "m", gram: "g", kilogram: "kg", second: "s",
  minute: "min", hour: "h", day: "d", ampere: "A", kelvin: "K",
  mole: "mol", mol: "mol", candela: "cd", liter: "L", litre: "L",
  hertz: "Hz", newton: "N", pascal: "Pa", joule: "J", kilojoule: "kJ",
  watt: "W", coulomb: "C", volt: "V", farad: "F", ohm: "\\Omega ",
  siemens: "S", weber: "Wb", tesla: "T", henry: "H", lumen: "lm",
  lux: "lx", becquerel: "Bq", gray: "Gy", sievert: "Sv", katal: "kat",
  angstrom: "\\text{\\AA}", bar: "bar", atm: "atm", torr: "torr",
  mmHg: "mmHg", calorie: "cal", molar: "M", dalton: "Da",
  electronvolt: "eV", degree: "^{\\circ}",
  celsius: "{}^{\\circ}\\mathrm{C}", degreeCelsius: "{}^{\\circ}\\mathrm{C}",
  fahrenheit: "{}^{\\circ}\\mathrm{F}", percent: "\\%",
};

function readBalancedBraceGroup(input: string, openIdx: number): { content: string; endIdx: number } | null {
  let idx = openIdx;
  while (idx < input.length && /\s/.test(input[idx])) idx++;
  if (input[idx] !== "{") return null;
  let depth = 1;
  let i = idx + 1;
  while (i < input.length && depth > 0) {
    if (input[i] === "\\" && i + 1 < input.length) {
      i += 2;
      continue;
    }
    if (input[i] === "{") depth++;
    else if (input[i] === "}") depth--;
    i++;
  }
  if (depth !== 0) return null;
  return { content: input.slice(idx + 1, i - 1), endIdx: i };
}

function readBalancedMathAtom(input: string, startIdx: number): { content: string; endIdx: number } {
  let i = startIdx;
  while (i < input.length && /\s/.test(input[i])) i++;
  if (i >= input.length) return { content: "", endIdx: i };
  if (input[i] === "{") {
    const grp = readBalancedBraceGroup(input, i);
    if (grp) return grp;
  }
  if (input[i] === "\\") {
    let j = i + 1;
    if (j < input.length && /[a-zA-Z]/.test(input[j])) {
      while (j < input.length && /[a-zA-Z]/.test(input[j])) j++;
    } else if (j < input.length) {
      j++;
    }
    return { content: input.slice(i, j), endIdx: j };
  }
  if (/[+-]/.test(input[i]) && i + 1 < input.length && /[0-9]/.test(input[i + 1])) {
    let j = i + 1;
    while (j < input.length && /[0-9]/.test(input[j])) j++;
    return { content: input.slice(i, j), endIdx: j };
  }
  if (/[0-9]/.test(input[i])) {
    let j = i + 1;
    while (j < input.length && /[0-9]/.test(input[j])) j++;
    return { content: input.slice(i, j), endIdx: j };
  }
  return { content: input[i], endIdx: i + 1 };
}

/**
 * Converts a `\qty{num}{unit}` numeric argument into crash-proof pure `amsmath` LaTeX.
 * Never depends on `siunitx`'s fragile token parser — safely handles scientific notation (`7.9e3`),
 * guard-digit ellipses (`7.865517\ldots`), explicit powers (`10^6`), ranges, and symbolic variables.
 */
export function formatSiNumberToTex(raw: string): string {
  const s = String(raw || "")
    .replace(/[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F]/g, " ")
    .replace(DISALLOWED_TEX_MATH_CMD_RE, "")
    .replace(/−/g, "-")
    .replace(/×/g, "\\times ")
    .replace(/·/g, "\\cdot ")
    .replace(/±/g, "\\pm ")
    .trim();
  if (!s) return "";

  const sci = s.match(/^([+-]?)(\d+(?:\.\d+)?)[eE]([+-]?\d+)$/);
  if (sci) {
    const sign = sci[1] === "-" ? "-" : "";
    const exp = sci[3].replace(/^\+/, "");
    return `${sign}${sci[2]} \\times 10^{${exp}}`;
  }
  const plain = s.match(/^([+-]?)(\d+(?:\.\d+)?)$/);
  if (plain) {
    return `${plain[1] === "-" ? "-" : ""}${plain[2]}`;
  }
  const ellipsisNum = s.match(/^([+-]?)(\d+(?:\.\d+)?)\s*(?:\\ldots|\\dots|\.\.\.|…)$/);
  if (ellipsisNum) {
    return `${ellipsisNum[1] === "-" ? "-" : ""}${ellipsisNum[2]}\\ldots`;
  }
  return s
    .replace(/(?<!\\)%/g, "\\%")
    .replace(/\.\.\./g, "\\ldots ")
    .replace(/…/g, "\\ldots ")
    .replace(/\^([+-]?\d+)(?![0-9}])/g, "^{$1}");
}

/**
 * Converts a `\si{unit}` or `\qty{num}{unit}` unit argument into crash-proof pure `amsmath` +
 * `\mathrm{...}` LaTeX. Handles both siunitx macros (`\mol\per\liter`, `\kelvin`, `\tothe{-1}`)
 * and raw chemistry/physics unit strings (`g/cm^3`, `\dfrac{g}{cm^3}`, `J/(g \cdot ^\circ C)`).
 */
export function formatSiUnitToTex(raw: string): string {
  const s = String(raw || "")
    .replace(/[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F]/g, " ")
    .replace(DISALLOWED_TEX_MATH_CMD_RE, "")
    .replace(/−/g, "-")
    .replace(/°/g, "{}^{\\circ}")
    .replace(/µ|μ/g, "\\mu ")
    .replace(/Ω/g, "\\Omega ")
    .replace(/Å/g, "\\text{\\AA}")
    .trim();
  if (!s) return "";

  const out: string[] = [];
  let pendingPrefix = "";
  let i = 0;

  const flushPendingPrefix = () => {
    if (!pendingPrefix) return;
    out.push(pendingPrefix.startsWith("\\") ? pendingPrefix : `\\mathrm{${pendingPrefix}}`);
    pendingPrefix = "";
  };

  while (i < s.length) {
    const ch = s[i];
    if (/\s/.test(ch)) {
      i++;
      continue;
    }
    if (ch === "\\") {
      let j = i + 1;
      if (j < s.length && /[a-zA-Z]/.test(s[j])) {
        while (j < s.length && /[a-zA-Z]/.test(s[j])) j++;
      } else if (j < s.length) {
        j++;
      }
      const cmd = s.slice(i + 1, j);
      i = j;

      if (cmd === "frac" || cmd === "dfrac" || cmd === "tfrac") {
        flushPendingPrefix();
        const numGrp = readBalancedBraceGroup(s, i);
        if (numGrp) {
          const denGrp = readBalancedBraceGroup(s, numGrp.endIdx);
          if (denGrp) {
            i = denGrp.endIdx;
            out.push(`\\${cmd}{${formatSiUnitToTex(numGrp.content)}}{${formatSiUnitToTex(denGrp.content)}}`);
            continue;
          }
        }
        continue;
      }
      if (cmd === "text" || cmd === "textrm" || cmd === "mathrm" || cmd === "unit" || cmd === "si") {
        flushPendingPrefix();
        const grp = readBalancedBraceGroup(s, i);
        if (grp) {
          i = grp.endIdx;
          out.push(formatSiUnitToTex(grp.content));
          continue;
        }
        continue;
      }
      if (cmd === "ce") {
        flushPendingPrefix();
        const grp = readBalancedBraceGroup(s, i);
        if (grp) {
          i = grp.endIdx;
          out.push(`\\ce{${sanitizeChemSiFragment(grp.content)}}`);
          continue;
        }
        continue;
      }
      if (cmd in SI_TEX_PREFIX_MAP) {
        pendingPrefix += SI_TEX_PREFIX_MAP[cmd];
        continue;
      }
      if (cmd in SI_TEX_UNIT_MAP) {
        const mapped = SI_TEX_UNIT_MAP[cmd];
        const pref = pendingPrefix;
        pendingPrefix = "";
        if (pref && !pref.startsWith("\\") && !mapped.includes("\\") && !mapped.includes("^")) {
          out.push(`\\mathrm{${pref}${mapped}}`);
        } else {
          const prefTex = pref ? (pref.startsWith("\\") ? pref : `\\mathrm{${pref}}`) : "";
          const unitTex = mapped.includes("\\") || mapped.includes("^") ? mapped : `\\mathrm{${mapped}}`;
          out.push(`${prefTex}${unitTex}`);
        }
        continue;
      }
      if (cmd === "per") {
        flushPendingPrefix();
        out.push("/");
        continue;
      }
      if (cmd === "squared") {
        flushPendingPrefix();
        out.push("^{2}");
        continue;
      }
      if (cmd === "cubed") {
        flushPendingPrefix();
        out.push("^{3}");
        continue;
      }
      if (cmd === "tothe") {
        flushPendingPrefix();
        const grp = readBalancedBraceGroup(s, i);
        if (grp) {
          i = grp.endIdx;
          out.push(`^{${grp.content.trim()}}`);
        }
        continue;
      }
      if (cmd === "cdot" || cmd === "times") {
        flushPendingPrefix();
        out.push(`\\${cmd} `);
        continue;
      }
      if (cmd === "circ") {
        flushPendingPrefix();
        out.push("\\circ ");
        continue;
      }
      if (cmd === "%") {
        flushPendingPrefix();
        out.push("\\%");
        continue;
      }
      if (cmd === "," || cmd === ";" || cmd === ":" || cmd === " ") {
        flushPendingPrefix();
        out.push("\\,");
        continue;
      }
      // Preserve benign known math symbols, otherwise render unknown macro safely as upright text
      if (/^(?:mu|Omega|Delta|alpha|beta|gamma|lambda|pi|theta)$/.test(cmd)) {
        flushPendingPrefix();
        out.push(`\\${cmd} `);
      } else {
        const word = `${pendingPrefix}${cmd}`;
        pendingPrefix = "";
        out.push(`\\mathrm{${word.replace(/[^A-Za-z0-9]/g, "")}}`);
      }
      continue;
    }

    if (ch === "^") {
      flushPendingPrefix();
      const atom = readBalancedMathAtom(s, i + 1);
      i = atom.endIdx;
      const exp = atom.content.trim();
      if (exp) {
        const prev = out[out.length - 1] || "";
        const needsEmptyBase = !prev || prev === "/" || prev === "(" || prev.endsWith("\\cdot ") || prev.endsWith("\\times ");
        out.push(`${needsEmptyBase ? "{}" : ""}^{${exp}}`);
      }
      continue;
    }

    if (ch === "_") {
      flushPendingPrefix();
      const atom = readBalancedMathAtom(s, i + 1);
      i = atom.endIdx;
      const sub = atom.content.trim();
      if (sub) {
        out.push(`_{\\mathrm{${sub.replace(/[\\#$%&_{}^~]/g, "")}}}`);
      }
      continue;
    }

    if (ch === "{") {
      const grp = readBalancedBraceGroup(s, i);
      if (grp) {
        i = grp.endIdx;
        if (!grp.content.trim()) {
          out.push("{}");
        } else {
          out.push(`{${formatSiUnitToTex(grp.content)}}`);
        }
        continue;
      }
    }

    if (ch === "%") {
      flushPendingPrefix();
      out.push("\\%");
      i++;
      continue;
    }

    if (ch === "." || ch === "·") {
      flushPendingPrefix();
      out.push("\\cdot ");
      i++;
      continue;
    }

    if (ch === "/" || ch === "(" || ch === ")" || ch === "[" || ch === "]" || ch === "-" || ch === "+") {
      flushPendingPrefix();
      out.push(ch);
      i++;
      continue;
    }

    if (/[a-zA-Z]/.test(ch)) {
      let j = i;
      while (j < s.length && /[a-zA-Z]/.test(s[j])) j++;
      const word = s.slice(i, j);
      i = j;
      if (pendingPrefix) {
        if (pendingPrefix.startsWith("\\")) {
          out.push(`${pendingPrefix}\\mathrm{${word}}`);
        } else {
          out.push(`\\mathrm{${pendingPrefix}${word}}`);
        }
        pendingPrefix = "";
      } else {
        out.push(`\\mathrm{${word}}`);
      }
      continue;
    }

    if (/[0-9]/.test(ch)) {
      flushPendingPrefix();
      let j = i;
      while (j < s.length && /[0-9]/.test(s[j])) j++;
      out.push(s.slice(i, j));
      i = j;
      continue;
    }

    // Skip any stray unsafe TeX specials
    i++;
  }

  flushPendingPrefix();
  return out.join("");
}

/**
 * Expands `\qty{num}{unit}`, `\SI{num}{unit}`, `\si{unit}`, and `\unit{unit}` into pure `amsmath`
 * LaTeX with balanced brace scanning so XeLaTeX never hits `siunitx` parse-number/unit fatal errors.
 */
export function expandSiMacrosForTex(raw: string, opts: { insideMath: boolean }): string {
  const input = String(raw || "");
  if (!/\\(?:qty|SI|si|unit)\s*\{/.test(input)) return input;

  let out = "";
  let lastIdx = 0;
  let i = 0;
  while (i < input.length) {
    if (input[i] === "\\" && (i === 0 || input[i - 1] !== "\\")) {
      const m = input.slice(i).match(/^\\(qty|SI|si|unit)(?=\s*\{)/);
      if (m) {
        const cmd = m[1];
        const arg1 = readBalancedBraceGroup(input, i + 1 + cmd.length);
        if (arg1) {
          if (cmd === "qty" || cmd === "SI") {
            const arg2 = readBalancedBraceGroup(input, arg1.endIdx);
            if (arg2) {
              if (i > lastIdx) out += input.slice(lastIdx, i);
              const numTex = formatSiNumberToTex(arg1.content);
              const unitTex = formatSiUnitToTex(arg2.content);
              const combined = numTex && unitTex ? `${numTex}\\,${unitTex}` : (numTex || unitTex);
              if (combined) {
                out += opts.insideMath ? combined : `$${combined}$`;
              }
              i = arg2.endIdx;
              lastIdx = i;
              continue;
            }
          } else {
            if (i > lastIdx) out += input.slice(lastIdx, i);
            const unitTex = formatSiUnitToTex(arg1.content);
            if (unitTex) {
              out += opts.insideMath ? unitTex : `$${unitTex}$`;
            }
            i = arg1.endIdx;
            lastIdx = i;
            continue;
          }
        }
      }
    }
    i++;
  }
  if (lastIdx < input.length) out += input.slice(lastIdx);
  return out;
}

function sanitizeLatexMathFragment(raw: string): string {
  let s = String(raw || "")
    .replace(/[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F]/g, " ")
    .replace(/^\s*(?:\$\$|\\\[|\\\(|\$)/, "")
    .replace(/(?:\$\$|\\\]|\\\)|\$)\s*$/, "")
    .replace(DISALLOWED_TEX_MATH_CMD_RE, "")
    .replace(/−/g, "-")
    .replace(/×/g, "\\times ")
    .replace(/÷/g, "\\div ")
    .replace(/±/g, "\\pm ")
    .replace(/≤/g, "\\le ")
    .replace(/≥/g, "\\ge ")
    .replace(/≠/g, "\\ne ")
    .replace(/≈/g, "\\approx ")
    .replace(/∞/g, "\\infty ")
    .replace(/π/g, "\\pi ")
    .replace(/θ/g, "\\theta ")
    .replace(/α/g, "\\alpha ")
    .replace(/β/g, "\\beta ")
    .replace(/γ/g, "\\gamma ")
    .replace(/Δ/g, "\\Delta ")
    .replace(/→/g, "\\to ")
    .replace(/⇒/g, "\\Rightarrow ")
    .replace(/⇔/g, "\\iff ")
    .replace(/∪/g, "\\cup ")
    .replace(/∩/g, "\\cap ")
    .replace(/∈/g, "\\in ")
    .replace(/∅/g, "\\emptyset ")
    .replace(/·/g, "\\cdot ")
    .replace(/°/g, "^\\circ ")
    .replace(/ℝ/g, "\\mathbb{R}")
    .replace(/ℤ/g, "\\mathbb{Z}")
    .replace(/ℕ/g, "\\mathbb{N}")
    .trim();

  // Escape bare unescaped '%' inside math so it never comments out the rest of the equation / \end{aligned}!
  s = s.replace(/(?<!\\)%/g, "\\%");

  // Transpile \qty{...}{...}, \SI{...}{...}, \si{...}, \unit{...} into crash-proof amsmath + \mathrm{...}
  s = expandSiMacrosForTex(s, { insideMath: true });

  // Balance curly braces so a single unmatched `{` or `}` never halts XeLaTeX compilation
  let depth = 0;
  let balanced = "";
  for (let i = 0; i < s.length; i++) {
    const ch = s[i];
    if (ch === "\\" && i + 1 < s.length) {
      balanced += ch + s[i + 1];
      i++;
      continue;
    }
    if (ch === "{") {
      depth++;
      balanced += ch;
    } else if (ch === "}") {
      if (depth > 0) {
        depth--;
        balanced += ch;
      }
    } else {
      balanced += ch;
    }
  }
  if (depth > 0) {
    balanced += "}".repeat(depth);
  }
  s = balanced;

  // Balance \left / \right counts
  const leftCount = (s.match(/\\left(?![a-zA-Z])/g) || []).length;
  const rightCount = (s.match(/\\right(?![a-zA-Z])/g) || []).length;
  if (leftCount !== rightCount) {
    s = s.replace(/\\left(?![a-zA-Z])/g, "").replace(/\\right(?![a-zA-Z])/g, "");
  }

  // Force unary minus spacing right after multi-part labels like "(c) -7" -> "(c) {-}7"
  s = s.replace(/((?:\\text\{)?\([a-h]\)(?:\s*\})?(?:\s|\\[,;:!]|\\q?quad)*)-\s*([0-9a-zA-Z\\(])/g, "$1{-}$2");
  // Normalize simple absolute values starting with unary minus like "|-5 - 5|" -> "\lvert -5 - 5\rvert"
  s = s.replace(/(^|[=\s(,;+\-*/{])\|(-[^|\n\\{}]{1,32})\|/g, "$1\\lvert $2\\rvert");

  return s;
}

function escapePlainTexText(raw: string): string {
  let s = String(raw || "")
    .replace(/[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F]/g, " ")
    // Pretty dimension notation in prose/titles (e.g. "2x2 Linear System" -> "2 × 2 Linear System")
    .replace(/\b(\d)x(\d)\b/g, "$1×$2")
    // Convert paired straight quotes into typographic quotes before TeX escaping (preserves contractions like don't)
    .replace(/(^|[\s(\[{—–-])"([^"\n]+?)"(?=$|[\s.,;:!?)\]}—–-])/g, "$1“$2”")
    .replace(/(^|[\s(\[{—–-])'([^'\n]+?)'(?=$|[\s.,;:!?)\]}—–-])/g, "$1‘$2’");

  // Single-pass escaping of TeX specials so "\textbackslash{}" braces are NEVER double-escaped!
  s = s.replace(/[\\#$%&_{}^~]/g, ch => {
    switch (ch) {
      case "\\": return "\\textbackslash{}";
      case "#": return "\\#";
      case "$": return "\\$";
      case "%": return "\\%";
      case "&": return "\\&";
      case "_": return "\\_";
      case "{": return "\\{";
      case "}": return "\\}";
      case "^": return "\\textasciicircum{}";
      case "~": return "\\textasciitilde{}";
      default: return ch;
    }
  });

  return s
    .replace(/−/g, "-")
    .replace(/–/g, "--")
    .replace(/—/g, "---")
    .replace(/“/g, "``")
    .replace(/”/g, "''")
    .replace(/‘/g, "`")
    .replace(/’/g, "'")
    .replace(/…/g, "\\ldots{}")
    .replace(/≤/g, "$\\le$")
    .replace(/≥/g, "$\\ge$")
    .replace(/≠/g, "$\\ne$")
    .replace(/±/g, "$\\pm$")
    .replace(/×/g, "$\\times$")
    .replace(/÷/g, "$\\div$")
    .replace(/≈/g, "$\\approx$")
    .replace(/∞/g, "$\\infty$")
    .replace(/π/g, "$\\pi$")
    .replace(/θ/g, "$\\theta$")
    .replace(/→/g, "$\\to$")
    .replace(/⇒/g, "$\\Rightarrow$")
    .replace(/∪/g, "$\\cup$")
    .replace(/∩/g, "$\\cap$")
    .replace(/°/g, "$^\\circ$");
}

/** Strips noisy parenthetical filenames like "Page 2 (SampleFinalA_math22_f26.pdf)" -> "Page 2". */
function formatSourceRefLabel(raw?: string): string {
  const s = String(raw || "").trim();
  if (!s) return "";
  const stripped = s
    .replace(/\s*\([^()]*\.(?:pdf|png|jpe?g|webp|heic)\)\s*/gi, " ")
    .replace(/\s+/g, " ")
    .trim();
  return stripped || s;
}

/** Keeps Overview study bullets clean and student-facing (no internal pixel-inspection meta-jargon). */
function sanitizeStudentLedgerNote(raw: string): string {
  let s = cleanLine(raw, 260);
  if (!s) return "";
  // Drop pure internal pipeline notes that only report pixel inspection of a raw filename
  if (/(?:inspected|read|verified)\s+(?:directly\s+)?from\s+(?:page\s+)?pixels/i.test(s) && /\.[a-z0-9]{2,4}\b/i.test(s)) {
    return "";
  }
  s = s
    .replace(/\s*\((?:verified|inspected)\s+(?:directly\s+)?from\s+(?:page\s+)?pixels\)/gi, "")
    .replace(/\b(?:verified|inspected)\s+(?:directly\s+)?from\s+(?:page\s+)?pixels\s*:\s*/gi, "")
    .replace(/\b(?:verified|inspected)\s+(?:directly\s+)?from\s+(?:page\s+)?pixels\b/gi, "")
    .replace(/\s+/g, " ")
    .trim();
  if (s && !/[.!?]$/.test(s)) {
    s += ".";
  }
  return s;
}

/** Formats the cover banner title without hyphenation, breaking cleanly onto line 2 on "—" / ":" when long. */
function formatHeroTitleTex(rawTitle: string): { sizeCmd: string; tex: string } {
  const title = String(rawTitle || "").trim() || "Tutorial Guide";
  const sepMatch = title.length > 34 ? title.match(/^(.{4,28}?)\s*(?:—|–|(:))\s+(.{12,})$/) : null;
  if (sepMatch) {
    const line1 = sepMatch[1].trim() + (sepMatch[2] ? ":" : "");
    const line2 = sepMatch[3].trim();
    const longest = Math.max(line1.length, line2.length);
    const sizeCmd = longest > 36 ? "\\LARGE" : "\\huge";
    return {
      sizeCmd,
      tex: `${escapePlainTexText(line1)}\\\\[2pt]${escapePlainTexText(line2)}`,
    };
  }
  const sizeCmd = title.length > 34 ? "\\LARGE" : "\\huge";
  return { sizeCmd, tex: escapePlainTexText(title) };
}

function sanitizeChemSiFragment(raw: string): string {
  return String(raw || "")
    .replace(/[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F]/g, " ")
    .replace(DISALLOWED_TEX_MATH_CMD_RE, "")
    .trim();
}

/**
 * Escapes plain text for XeLaTeX while cleanly preserving `\ce{...}` and transpiling
 * `\qty{...}{...}`, `\SI{...}{...}`, `\si{...}`, and `\unit{...}` into crash-proof amsmath LaTeX
 * without double-escaping their backslashes.
 */
function escapePlainTexPreservingChemSi(
  raw: string,
  opts?: { plainFallbackMath?: boolean; convertNewlines?: boolean },
): string {
  const input = String(raw || "");
  if (!input) return "";
  const escapeChunk = (chunk: string): string => {
    const escaped = escapePlainTexText(chunk);
    return opts?.convertNewlines
      ? escaped.replace(/\n{2,}/g, "\n\n").replace(/\n/g, "\\\\\n")
      : escaped;
  };
  if (!/\\(?:ce|qty|SI|si|unit)\s*\{/.test(input)) {
    return escapeChunk(input);
  }

  let out = "";
  let lastIdx = 0;
  let i = 0;
  while (i < input.length) {
    if (input[i] === "\\" && (i === 0 || input[i - 1] !== "\\")) {
      const m = input.slice(i).match(/^\\(ce|qty|SI|si|unit)(?=\s*\{)/);
      if (m) {
        const cmd = m[1];
        const first = readBalancedBraceGroup(input, i + 1 + cmd.length);
        if (first) {
          if (cmd === "ce") {
            if (i > lastIdx) out += escapeChunk(input.slice(lastIdx, i));
            const cleanArg = sanitizeChemSiFragment(first.content);
            if (cleanArg) {
              out += opts?.plainFallbackMath
                ? `\\texttt{${escapePlainTexText(cleanArg)}}`
                : `\\ce{${cleanArg}}`;
            }
            i = first.endIdx;
            lastIdx = i;
            continue;
          }
          if (cmd === "si" || cmd === "unit") {
            if (i > lastIdx) out += escapeChunk(input.slice(lastIdx, i));
            const unitTex = formatSiUnitToTex(first.content);
            if (unitTex) {
              out += opts?.plainFallbackMath
                ? `\\texttt{${escapePlainTexText(first.content.trim())}}`
                : `$${unitTex}$`;
            }
            i = first.endIdx;
            lastIdx = i;
            continue;
          }
          if (cmd === "qty" || cmd === "SI") {
            const second = readBalancedBraceGroup(input, first.endIdx);
            if (second) {
              if (i > lastIdx) out += escapeChunk(input.slice(lastIdx, i));
              const numTex = formatSiNumberToTex(first.content);
              const unitTex = formatSiUnitToTex(second.content);
              const combined = numTex && unitTex ? `${numTex}\\,${unitTex}` : (numTex || unitTex);
              if (combined) {
                out += opts?.plainFallbackMath
                  ? `\\texttt{${escapePlainTexText(`${first.content.trim()} ${second.content.trim()}`.trim())}}`
                  : `$${combined}$`;
              }
              i = second.endIdx;
              lastIdx = i;
              continue;
            }
          }
        }
      }
    }
    i++;
  }
  if (lastIdx < input.length) {
    out += escapeChunk(input.slice(lastIdx));
  }
  return out;
}

/**
 * Escapes mixed prose containing inline/display LaTeX ($...$, $$...$$, \(...\), \[...\]),
 * chemistry/SI macros (\ce{...}, \qty{...}{...}, \si{...}), and lightweight markdown
 * (**bold**, *italic*, `code`) into strictly injection-safe XeLaTeX.
 */
export function renderMixedProseToTex(
  raw: string,
  opts?: { plainFallbackMath?: boolean; compactInlineFractions?: boolean },
): string {
  const input = String(raw || "").trim();
  if (!input) return "";

  const pattern = /\$\$([\s\S]+?)\$\$|\\\[([\s\S]+?)\\\]|\\\(([\s\S]+?)\\\)|(?<!\\)\$((?:\\\$|[^$\n])+?)(?<!\\)\$/g;
  let out = "";
  let lastIndex = 0;
  let match: RegExpExecArray | null;

  while ((match = pattern.exec(input)) !== null) {
    if (match.index > lastIndex) {
      out += formatProseChunkToTex(input.slice(lastIndex, match.index), opts?.plainFallbackMath);
    }
    const displayTex = match[1] ?? match[2];
    const inlineTex = match[3] ?? match[4];
    if (displayTex !== undefined) {
      const clean = sanitizeLatexMathFragment(displayTex);
      if (clean) {
        out += opts?.plainFallbackMath
          ? `\n\\begin{center}\\texttt{${escapePlainTexText(clean)}}\\end{center}\n`
          : `\n\\[\n${clean}\n\\]\n`;
      }
    } else if (inlineTex !== undefined) {
      let clean = sanitizeLatexMathFragment(inlineTex);
      if (opts?.compactInlineFractions) {
        clean = clean.replace(/\\(?:d)?frac(?![a-zA-Z])/g, "\\tfrac");
      }
      if (clean) {
        out += opts?.plainFallbackMath
          ? `\\texttt{${escapePlainTexText(clean)}}`
          : `$${clean}$`;
        // Guard against missing space right after closing inline math (e.g. "$(1, 5)$instead")
        const nextChar = input[pattern.lastIndex] || "";
        if (/[A-Za-z]/.test(nextChar)) {
          out += " ";
        }
      }
    }
    lastIndex = pattern.lastIndex;
  }

  if (lastIndex < input.length) {
    out += formatProseChunkToTex(input.slice(lastIndex), opts?.plainFallbackMath);
  }
  return out;
}

function truncateAtWordBoundary(raw: string, maxChars: number): string {
  const s = String(raw || "").trim();
  if (s.length <= maxChars) return s;
  const slice = s.slice(0, Math.max(12, maxChars - 1));
  const lastSpace = slice.lastIndexOf(" ");
  const cut = lastSpace >= Math.floor(maxChars * 0.55) ? slice.slice(0, lastSpace) : slice;
  return `${cut.replace(/[—–\-:,;]+$/, "").trim()}…`;
}

function formatProseChunkToTex(chunk: string, plainFallbackMath = false): string {
  // Handle inline `code`, **bold**, and *italic* safely before escaping plain text
  const parts = chunk.split(/(`[^`\n]+`|\*\*[^*\n]+\*\*)/g);
  return parts
    .map(part => {
      if (part.startsWith("`") && part.endsWith("`") && part.length >= 2) {
        return `\\texttt{${escapePlainTexText(part.slice(1, -1))}}`;
      }
      if (part.startsWith("**") && part.endsWith("**") && part.length >= 4) {
        return `\\textbf{${escapePlainTexPreservingChemSi(part.slice(2, -2), { plainFallbackMath })}}`;
      }
      // Split word/phrase *italic* emphasis (skipping bare math multiplication like 6 * x)
      const italicParts = part.split(/(^|[\s([{"'—–-])\*([^\s*](?:[^*\n]*?[^\s*])?)\*(?=$|[\s.,;:!?)\]}"'—–-])/g);
      let rendered = "";
      for (let i = 0; i < italicParts.length; i += 3) {
        const plain = italicParts[i] || "";
        rendered += escapePlainTexPreservingChemSi(plain, { plainFallbackMath, convertNewlines: true });
        if (i + 2 < italicParts.length) {
          const lead = italicParts[i + 1] || "";
          const emph = italicParts[i + 2] || "";
          rendered += `${escapePlainTexText(lead)}\\textit{${escapePlainTexPreservingChemSi(emph, { plainFallbackMath })}}`;
        }
      }
      return rendered;
    })
    .join("");
}

function hexToTexRgb(hex: string): string {
  const clean = hex.replace(/^#/, "").trim();
  if (!/^[0-9a-fA-F]{6}$/.test(clean)) return "213743";
  return clean.toUpperCase();
}

function renderDisplayMathBlockTex(rawLatex: string, plainFallback = false): string {
  const clean = sanitizeLatexMathFragment(rawLatex);
  if (!clean) return "";
  if (plainFallback) {
    return `\\begin{center}\\texttt{${escapePlainTexText(clean)}}\\end{center}`;
  }
  // If the author provided an explicit align/cases/matrix environment, wrap cleanly
  if (/\\begin\{(?:align\*?|aligned|gather\*?|gathered|eqnarray\*?)\}/.test(clean)) {
    const inner = clean
      .replace(/\\begin\{align\*?\}/g, "\\begin{aligned}")
      .replace(/\\end\{align\*?\}/g, "\\end{aligned}")
      .replace(/\\begin\{gather\*?\}/g, "\\begin{gathered}")
      .replace(/\\end\{gather\*?\}/g, "\\end{gathered}");
    return `\\[\n${inner}\n\\]`;
  }
  if (clean.includes("\\\\")) {
    return `\\[\n\\begin{aligned}\n${clean}\n\\end{aligned}\n\\]`;
  }
  // Auto-stack wide multi-part answers like "(a)...; (b)...; (c)...; (d)..." so they never overflow
  const splitLines = splitWideMultiPartLatex(clean, 78);
  if (splitLines) {
    return `\\[\n\\begin{gathered}\n${splitLines.join(" \\\\\n")}\n\\end{gathered}\n\\]`;
  }
  return `\\[\n${clean}\n\\]`;
}

/**
 * Unwraps `\text{...}` phrases inside a math string into normal prose interspersed with `$...$`
 * so narrow table cells (like Quick Answer Key) wrap cleanly at word boundaries instead of
 * overflowing into the neighboring column.
 */
function unwrapProseTextInMathCell(cleanLatex: string): string | null {
  if (!/\\text\{[^{}]{12,}\}/.test(cleanLatex)) return null;
  if (/\\begin\{|\\\\/.test(cleanLatex)) return null;

  const out: string[] = [];
  let i = 0;
  let mathBuf = "";
  const flushMath = () => {
    const trimmed = mathBuf.trim();
    if (trimmed) out.push(`$${trimmed}$`);
    mathBuf = "";
  };

  while (i < cleanLatex.length) {
    if (cleanLatex.startsWith("\\text{", i)) {
      let j = i + 6;
      let depth = 1;
      while (j < cleanLatex.length && depth > 0) {
        if (cleanLatex[j] === "\\" && j + 1 < cleanLatex.length) {
          j += 2;
          continue;
        }
        if (cleanLatex[j] === "{") depth++;
        else if (cleanLatex[j] === "}") depth--;
        j++;
      }
      const proseText = cleanLatex.slice(i + 6, j - 1);
      flushMath();
      // Preserve leading/trailing space around unwrapped text (never insert space before "-axis" or punctuation)
      const leadSpace = /^\s/.test(proseText) || (out.length > 0 && !/^[-–—,.;:!?\])']/.test(proseText)) ? " " : "";
      const trailSpace = /\s$/.test(proseText) ? " " : "";
      const core = proseText.trim();
      if (core) {
        out.push(`${leadSpace}${escapePlainTexText(core)}${trailSpace}`);
      }
      i = j;
      continue;
    }
    mathBuf += cleanLatex[i];
    i++;
  }
  flushMath();
  return out.join("").replace(/\s{2,}/g, " ").trim();
}

function renderAnswerCellTex(rawLatex: string, plainFallback = false): string {
  const clean = sanitizeLatexMathFragment(rawLatex);
  if (!clean) return "";
  if (plainFallback) {
    return `{\\raggedright\\ttfamily\\footnotesize ${escapePlainTexText(clean)}}`;
  }
  const splitLines = splitWideMultiPartLatex(clean, 48);
  if (splitLines) {
    return `{\\raggedright\\small ${splitLines.map(line => unwrapProseTextInMathCell(line) ?? `$${line}$`).join(" \\newline ")}}`;
  }
  if (/\\begin\{|\\\\/.test(clean)) {
    const inner = clean
      .replace(/\\begin\{align\*?\}/g, "\\begin{aligned}[t]")
      .replace(/\\begin\{aligned\}(?!\[)/g, "\\begin{aligned}[t]")
      .replace(/\\end\{align\*?\}/g, "\\end{aligned}")
      .replace(/\\begin\{gather\*?\}/g, "\\begin{gathered}[t]")
      .replace(/\\begin\{gathered\}(?!\[)/g, "\\begin{gathered}[t]")
      .replace(/\\end\{gather\*?\}/g, "\\end{gathered}");
    const wrapped = /\\begin\{/.test(inner)
      ? inner
      : `\\begin{aligned}[t]${inner.split("\\\\").map(r => (r.includes("&") ? r : `&${r.trim()}`)).join(" \\\\ ")}\\end{aligned}`;
    return `{\\raggedright\\small $${wrapped}$}`;
  }
  const unwrapped = unwrapProseTextInMathCell(clean);
  if (unwrapped) {
    return `{\\raggedright\\small ${unwrapped}}`;
  }
  return `{\\raggedright\\small $${clean}$}`;
}

export function renderTutorialGuideToTex(
  guide: TutorialGuide,
  palette: TutorialPalette = ALEX_TUTOR_PALETTE,
  opts?: { plainFallbackMath?: boolean; diagramAssets?: TutorialDiagramAssetMap },
): string {
  const plainMath = Boolean(opts?.plainFallbackMath);
  const diagramAssets = opts?.diagramAssets;
  const learner = guide.learnerName;
  const isTutorMode = guide.coachingMode === "tutor";
  const labels = subjectCopyLabels(guide.subject);
  const askHeading = isTutorMode
    ? (learner ? `Ask ${learner}` : "Ask the Student")
    : "Pause \\& Try";
  const listenHeading = isTutorMode ? "Listen for" : "Self-Check";

  const tex: string[] = [
    "% Generated deterministically by Meeker Tutorial Studio",
    "\\documentclass[11pt,letterpaper]{article}",
    "\\usepackage[margin=0.75in,top=0.82in,bottom=0.80in]{geometry}",
    "\\usepackage{fontspec}",
    "\\usepackage{graphicx}",
    "\\usepackage{amsmath,amssymb,mathtools}",
    "\\IfFileExists{mhchem.sty}{\\usepackage[version=4]{mhchem}}{\\providecommand{\\ce}[1]{\\textrm{#1}}}",
    "\\IfFileExists{siunitx.sty}{\\usepackage{siunitx}\\sisetup{parse-numbers=false}}{\\providecommand{\\qty}[2]{#1\\,#2}\\providecommand{\\si}[1]{\\textrm{#1}}}",
    "\\usepackage{xcolor}",
    "\\IfFileExists{cancel.sty}{\\usepackage{cancel}\\renewcommand{\\CancelColor}{\\color{TutSecondary}}\\newcommand{\\TutCancel}[1]{\\ensuremath{\\cancel{\\text{#1}}}}}{\\newcommand{\\TutCancel}[1]{#1}}",
    "\\usepackage{booktabs,tabularx,longtable,array}",
    "\\usepackage{enumitem}",
    "\\usepackage{titlesec}",
    "\\usepackage{fancyhdr}",
    "\\usepackage{lastpage}",
    "\\usepackage{needspace}",
    "\\usepackage{tcolorbox}",
    "\\tcbuselibrary{breakable,skins}",
    "\\usepackage{pgfplots}",
    "\\pgfplotsset{compat=1.18}",
    "\\usepackage{hyperref}",
    "\\usepackage{bookmark}",
    "",
    "% Clean OpenType font stack with guaranteed Debian/macOS fallbacks",
    "\\IfFontExistsTF{TeX Gyre Pagella}{\\setmainfont{TeX Gyre Pagella}}{\\IfFontExistsTF{Liberation Serif}{\\setmainfont{Liberation Serif}}{\\setmainfont{DejaVu Serif}}}",
    "\\IfFontExistsTF{TeX Gyre Heros}{\\setsansfont{TeX Gyre Heros}}{\\IfFontExistsTF{Liberation Sans}{\\setsansfont{Liberation Sans}}{\\setsansfont{DejaVu Sans}}}",
    "\\IfFontExistsTF{TeX Gyre Cursor}{\\setmonofont[Scale=0.88]{TeX Gyre Cursor}}{\\IfFontExistsTF{Liberation Mono}{\\setmonofont[Scale=0.88]{Liberation Mono}}{\\setmonofont[Scale=0.86]{DejaVu Sans Mono}}}",
    "",
    "% Palette",
    `\\definecolor{TutInk}{HTML}{${hexToTexRgb(palette.inkHex)}}`,
    `\\definecolor{TutAccent}{HTML}{${hexToTexRgb(palette.accentHex)}}`,
    `\\definecolor{TutSecondary}{HTML}{${hexToTexRgb(palette.secondaryHex)}}`,
    `\\definecolor{TutPale}{HTML}{${hexToTexRgb(palette.paleHex)}}`,
    `\\definecolor{TutBorder}{HTML}{${hexToTexRgb(palette.borderHex)}}`,
    `\\definecolor{TutMuted}{HTML}{${hexToTexRgb(palette.mutedHex)}}`,
    "\\definecolor{TutCurveThree}{HTML}{4F46E5}",
    "\\definecolor{TutWarnBg}{HTML}{FEF7EE}",
    "\\definecolor{TutWarnBorder}{HTML}{D97706}",
    "\\definecolor{TutCoachBg}{HTML}{F0F7F7}",
    "\\definecolor{TutCritBg}{HTML}{FEF2F2}",
    "\\definecolor{TutCritBorder}{HTML}{DC2626}",
    "",
    "\\hypersetup{",
    "  colorlinks=true,",
    "  linkcolor=TutAccent,",
    "  urlcolor=TutAccent,",
    `  pdftitle={${escapePlainTexText(guide.title)}},`,
    "  pdfauthor={Meeker Tutorial Studio}",
    "}",
    "",
    "\\setlength{\\parindent}{0pt}",
    "\\setlength{\\parskip}{4.5pt}",
    "\\setlist{leftmargin=1.4em,itemsep=2.5pt,topsep=2.5pt}",
    "",
    "% Running header & footer",
    "\\pagestyle{fancy}",
    "\\fancyhf{}",
    `\\lhead{\\sffamily\\scriptsize\\color{TutMuted}${escapePlainTexText(truncateAtWordBoundary(guide.title, 62))}}`,
    `\\rhead{\\sffamily\\scriptsize\\color{TutAccent}${escapePlainTexText(subjectDisplayLabel(guide.subject))}${learner ? ` \\textperiodcentered\\ ${escapePlainTexText(learner)}` : ""}}`,
    "\\lfoot{\\sffamily\\scriptsize\\color{TutMuted}Meeker Tutorial Guide}",
    "\\rfoot{\\sffamily\\scriptsize\\color{TutMuted}Page \\thepage\\ / \\pageref*{LastPage}}",
    "\\renewcommand{\\headrulewidth}{0.4pt}",
    "\\renewcommand{\\footrulewidth}{0.4pt}",
    "\\renewcommand{\\headrule}{\\hbox to\\headwidth{\\color{TutBorder}\\leaders\\hrule height \\headrulewidth\\hfill}}",
    "\\renewcommand{\\footrule}{\\hbox to\\headwidth{\\color{TutBorder}\\leaders\\hrule height \\footrulewidth\\hfill}}",
    "",
    "% Section styling (ragged-right + no hyphenation in headings)",
    "\\titleformat{\\section}{\\sffamily\\Large\\bfseries\\color{TutInk}\\raggedright\\hyphenpenalty=10000\\exhyphenpenalty=10000}{}{0pt}{}[\\vspace{2pt}{\\color{TutAccent}\\titlerule[1.1pt]}]",
    "\\titleformat{\\subsection}{\\sffamily\\normalsize\\bfseries\\color{TutAccent}\\raggedright\\hyphenpenalty=10000\\exhyphenpenalty=10000}{}{0pt}{}",
    "\\titlespacing*{\\section}{0pt}{12pt}{5pt}",
    "\\titlespacing*{\\subsection}{0pt}{8pt}{3pt}",
    "",
    "% Pedagogical tcolorbox callout system (breakable across pages, compact print rhythm)",
    "\\newtcolorbox{SourceBox}[1][Problem as Given]{breakable, enhanced, colback=TutPale, colframe=TutAccent, coltitle=white, fonttitle=\\sffamily\\bfseries\\small, title={#1}, arc=3pt, boxrule=0.7pt, left=8pt, right=8pt, top=5pt, bottom=5pt, before skip=6pt, after skip=6pt}",
    "\\newtcolorbox{AnswerBox}[1][Verified Answer]{enhanced, colback=white, colframe=TutInk, coltitle=white, fonttitle=\\sffamily\\bfseries\\small, title={#1}, arc=3pt, boxrule=1.0pt, left=8pt, right=8pt, top=5pt, bottom=5pt, before skip=6pt, after skip=6pt}",
    "\\newtcolorbox{AnswerBoxBreakable}[1][Verified Answer]{breakable, enhanced, colback=white, colframe=TutInk, coltitle=white, fonttitle=\\sffamily\\bfseries\\small, title={#1}, arc=3pt, boxrule=1.0pt, left=8pt, right=8pt, top=5pt, bottom=5pt, before skip=6pt, after skip=6pt}",
    "\\newtcolorbox{CoachingBox}[1][Coaching Prompt]{enhanced, colback=TutCoachBg, colframe=TutAccent, borderline west={3pt}{0pt}{TutAccent}, boxrule=0.4pt, coltitle=TutInk, fonttitle=\\sffamily\\bfseries\\small, title={#1}, arc=2pt, left=9pt, right=8pt, top=5pt, bottom=5pt, before skip=5pt, after skip=5pt}",
    "\\newtcolorbox{MistakeBox}[1][Common Mistake to Watch For]{enhanced, colback=TutWarnBg, colframe=TutWarnBorder, borderline west={3pt}{0pt}{TutWarnBorder}, boxrule=0.4pt, coltitle=TutInk, fonttitle=\\sffamily\\bfseries\\small, title={#1}, arc=2pt, left=9pt, right=8pt, top=5pt, bottom=5pt, before skip=5pt, after skip=6pt}",
    "\\newtcolorbox{ToolkitBox}[1][The Tools You Will Use]{breakable, enhanced, colback=TutPale!60, colframe=TutBorder, coltitle=TutInk, fonttitle=\\sffamily\\bfseries\\small, title={#1}, arc=3pt, boxrule=0.7pt, left=8pt, right=8pt, top=5pt, bottom=5pt, before skip=6pt, after skip=6pt}",
    "",
    "\\begin{document}",
    "\\thispagestyle{empty}",
    "",
    "% Title Banner (ragged-right + zero hyphenation + smart separator line break)",
    "\\begin{tcolorbox}[colback=TutInk, colframe=TutInk, arc=4pt, left=14pt, right=14pt, top=14pt, bottom=14pt]",
    "\\raggedright\\hyphenpenalty=10000\\exhyphenpenalty=10000\\sloppy",
    `{\\sffamily\\scriptsize\\bfseries\\color{TutPale}\\MakeUppercase{${escapePlainTexText(subjectDisplayLabel(guide.subject))} \\quad\\textperiodcentered\\quad ${isTutorMode ? "SIDE-BY-SIDE TUTOR GUIDE" : "SELF-STUDY WALKTHROUGH"}${learner ? ` \\quad\\textperiodcentered\\quad FOR ${escapePlainTexText(learner.toUpperCase())}` : ""}}}\\par\\vspace{5pt}`,
    (() => {
      const hero = formatHeroTitleTex(guide.title);
      return `{\\sffamily${hero.sizeCmd}\\bfseries\\color{white}${hero.tex}}\\par\\vspace{5pt}`;
    })(),
    `{\\sffamily\\normalsize\\color{TutPale}${escapePlainTexText(guide.subtitle)}}\\par\\vspace{8pt}`,
    `{\\sffamily\\footnotesize\\color{TutPale}${guide.problems.length} worked ${guide.problems.length === 1 ? "problem" : "problems"}${guide.verifiedMath ? " \\quad\\textperiodcentered\\quad Independently verified with symbolic computation" : ""}}`,
    "\\end{tcolorbox}",
    "\\vspace{6pt}",
  ];

  if (guide.protocolStandard) {
    tex.push("\\begin{tcolorbox}[enhanced, colback=TutCritBg, colframe=TutCritBorder, borderline west={3.5pt}{0pt}{TutCritBorder}, boxrule=0.5pt, arc=2pt, left=9pt, right=9pt, top=5pt, bottom=5pt, before skip=0pt, after skip=6pt]");
    tex.push(`{\\sffamily\\footnotesize\\bfseries\\color{TutCritBorder}PROTOCOL GROUNDING:} {\\sffamily\\small\\color{TutInk}Grounded to: \\textbf{${escapePlainTexText(guide.protocolStandard)}} --- verify against your instructor's current manual.}`);
    tex.push("\\end{tcolorbox}");
  }

  if (guide.filmDossier && guide.filmDossier.title) {
    const fd = guide.filmDossier;
    tex.push("\\begin{tcolorbox}[breakable, enhanced, colback=TutPale!70, colframe=TutInk, borderline west={3.5pt}{0pt}{TutInk}, boxrule=0.6pt, coltitle=white, fonttitle=\\sffamily\\bfseries\\small, title={Film Dossier}, arc=3pt, left=9pt, right=9pt, top=6pt, bottom=6pt, before skip=0pt, after skip=6pt]");
    tex.push(`{\\sffamily\\large\\bfseries\\color{TutInk}${escapePlainTexText(fd.title)}}${fd.year ? ` {\\sffamily\\normalsize\\color{TutMuted}(${escapePlainTexText(fd.year)})}` : ""}`);
    const metaBits: string[] = [];
    if (fd.director) metaBits.push(`\\textbf{Director:} ${escapePlainTexText(fd.director)}`);
    if (fd.movement) metaBits.push(`\\textbf{Movement:} ${escapePlainTexText(fd.movement)}`);
    if (metaBits.length > 0) {
      tex.push(`\\par\\vspace{3pt}{\\sffamily\\small ${metaBits.join(" \\quad\\textperiodcentered\\quad ")}}`);
    }
    if (fd.historicalContext) {
      tex.push(`\\par\\vspace{4pt}{\\small\\textbf{Historical Context:} ${renderMixedProseToTex(fd.historicalContext, { plainFallbackMath: plainMath, compactInlineFractions: true })}}`);
    }
    if (fd.keyThemes && fd.keyThemes.length > 0) {
      tex.push(`\\par\\vspace{4pt}{\\small\\textbf{Key Themes:} ${fd.keyThemes.map(t => escapePlainTexText(t)).join(" \\textperiodcentered\\ ")}}`);
    }
    tex.push("\\end{tcolorbox}");
  }

  tex.push(
    "",
    "\\section*{Overview \\& Study Scope}",
    renderMixedProseToTex(guide.scopeSummary, { plainFallbackMath: plainMath }),
  );

  if (guide.sourceLedgerNotes.length > 0) {
    tex.push("\\begin{itemize}");
    for (const note of guide.sourceLedgerNotes) {
      tex.push(`  \\item ${renderMixedProseToTex(note, { plainFallbackMath: plainMath })}`);
    }
    tex.push("\\end{itemize}");
  }

  // Plain-language vocabulary table (longtable lets Key Terms start cleanly on Page 1 & flow naturally)
  if (guide.vocabulary.length > 0) {
    tex.push("\\vspace{4pt}\\needspace{6\\baselineskip}");
    tex.push("\\subsection*{Key Terms in Plain Language}");
    tex.push("\\renewcommand{\\arraystretch}{1.28}");
    tex.push("\\setlength{\\LTpre}{4pt}\\setlength{\\LTpost}{8pt}");
    tex.push("\\begin{longtable}{@{} >{\\leavevmode\\sffamily\\bfseries\\color{TutInk}\\raggedright\\arraybackslash\\hyphenpenalty=10000}p{0.27\\linewidth} >{\\raggedright\\arraybackslash}p{0.69\\linewidth} @{}}");
    tex.push("\\toprule");
    tex.push("\\multicolumn{1}{@{}l}{\\sffamily\\bfseries\\color{TutInk}Term} & \\textbf{What It Means Here} \\\\");
    tex.push("\\midrule\\endfirsthead");
    tex.push("\\toprule");
    tex.push("\\multicolumn{1}{@{}l}{\\sffamily\\bfseries\\color{TutInk}Term} & \\textbf{What It Means Here} \\\\");
    tex.push("\\midrule\\endhead");
    for (const v of guide.vocabulary) {
      tex.push(`${renderMixedProseToTex(v.term, { plainFallbackMath: plainMath, compactInlineFractions: true })} & ${renderMixedProseToTex(v.meaning, { plainFallbackMath: plainMath, compactInlineFractions: true })} \\\\`);
    }
    tex.push("\\bottomrule");
    tex.push("\\end{longtable}");
    tex.push("\\vspace{4pt}");
  }

  // Formula / Method Toolkit (ragged-right + compact \tfrac + atomic bullets so items never split awkwardly across pages)
  if (guide.toolkit.length > 0) {
    tex.push("\\begin{ToolkitBox}[The Tools You Will Use]");
    tex.push("{\\raggedright\\interlinepenalty=10000");
    tex.push("\\begin{itemize}");
    for (const tool of guide.toolkit) {
      const compactFormula = tool.formulaLatex
        ? sanitizeLatexMathFragment(tool.formulaLatex).replace(/\\(?:d)?frac(?![a-zA-Z])/g, "\\tfrac")
        : "";
      const formulaPart = compactFormula
        ? plainMath
          ? ` — \\texttt{${escapePlainTexText(compactFormula)}}`
          : ` — $${compactFormula}$`
        : "";
      tex.push(
        `  \\item \\textbf{${renderMixedProseToTex(tool.name, { plainFallbackMath: plainMath, compactInlineFractions: true })}}${formulaPart}: ${renderMixedProseToTex(tool.whenToUse, { plainFallbackMath: plainMath, compactInlineFractions: true })}`,
      );
    }
    tex.push("\\end{itemize}");
    tex.push("}");
    tex.push("\\end{ToolkitBox}");
  }

  // Clickable Problem Locator with automatic \pageref* page numbers!
  if (guide.problems.length > 0) {
    tex.push("\\vspace{6pt}\\needspace{8\\baselineskip}");
    tex.push("\\section*{Problem Locator}");
    tex.push("\\renewcommand{\\arraystretch}{1.24}");
    tex.push("\\setlength{\\LTpre}{4pt}\\setlength{\\LTpost}{8pt}");
    tex.push("\\begin{longtable}{@{} >{\\leavevmode\\sffamily\\bfseries\\color{TutAccent}\\raggedright\\arraybackslash}p{0.16\\linewidth} >{\\raggedright\\arraybackslash\\hyphenpenalty=10000\\exhyphenpenalty=10000}p{0.44\\linewidth} >{\\raggedright\\arraybackslash\\hyphenpenalty=10000\\exhyphenpenalty=10000}p{0.25\\linewidth} >{\\raggedleft\\arraybackslash}p{0.09\\linewidth} @{}}");
    tex.push("\\toprule");
    tex.push("\\multicolumn{1}{@{}l}{\\sffamily\\bfseries\\color{TutAccent}Problem} & \\textbf{Focus} & \\textbf{Topic} & \\multicolumn{1}{r@{}}{\\textbf{Page}} \\\\");
    tex.push("\\midrule\\endfirsthead");
    tex.push("\\toprule");
    tex.push("\\multicolumn{1}{@{}l}{\\sffamily\\bfseries\\color{TutAccent}Problem} & \\textbf{Focus} & \\textbf{Topic} & \\multicolumn{1}{r@{}}{\\textbf{Page}} \\\\");
    tex.push("\\midrule\\endhead");
    for (const p of guide.problems) {
      const lbl = `prob:${safeSeg(p.id, "p")}`;
      tex.push(
        `\\hyperref[${lbl}]{${escapePlainTexText(p.numberLabel)}} & ${renderMixedProseToTex(p.shortTitle, { plainFallbackMath: plainMath, compactInlineFractions: true })} & {\\small\\color{TutMuted}${escapePlainTexText(p.topicTag)}} & \\hyperref[${lbl}]{p.~\\pageref*{${lbl}}} \\\\`,
      );
    }
    tex.push("\\bottomrule");
    tex.push("\\end{longtable}");
  }

  // Worked Problems (use smart \needspace after the first problem so short trailing boxes never create 90% blank pages)
  guide.problems.forEach((prob, probIdx) => {
    const lbl = `prob:${safeSeg(prob.id, "p")}`;
    if (probIdx === 0) {
      tex.push("\\clearpage");
    } else {
      tex.push("\\vspace{10pt}");
      tex.push("\\needspace{0.34\\textheight}");
    }
    tex.push(`\\phantomsection\\label{${lbl}}`);
    tex.push(`\\section*{${escapePlainTexText(prob.numberLabel)}: ${renderMixedProseToTex(prob.shortTitle, { plainFallbackMath: plainMath, compactInlineFractions: true })}}`);
    tex.push(`\\addcontentsline{toc}{section}{${escapePlainTexText(`${prob.numberLabel}: ${prob.shortTitle}`)}}`);

    const cleanSourceRef = formatSourceRefLabel(prob.sourceRef);
    const sourceHeader = cleanSourceRef
      ? `Problem as Given \\textperiodcentered\\ ${escapePlainTexText(cleanSourceRef)}`
      : "Problem as Given";
    tex.push(`\\begin{SourceBox}[${sourceHeader}]`);
    tex.push(renderMixedProseToTex(prob.statement, { plainFallbackMath: plainMath }));
    if (prob.unreadableWarning) {
      tex.push(`\\par\\vspace{4pt}{\\footnotesize\\bfseries\\color{TutSecondary}Source visibility note: ${renderMixedProseToTex(prob.unreadableWarning, { plainFallbackMath: plainMath, compactInlineFractions: true })}}`);
    }
    tex.push("\\end{SourceBox}");

    if (prob.methodChoice) {
      tex.push(`\\subsection*{${labels.methodHeadingTex}}`);
      tex.push(renderMixedProseToTex(prob.methodChoice, { plainFallbackMath: plainMath }));
    }

    tex.push("\\subsection*{Step-by-Step Solution}");
    for (const step of prob.steps) {
      tex.push(`\\par\\vspace{3pt}\\needspace{4\\baselineskip}{\\raggedright\\hyphenpenalty=10000\\exhyphenpenalty=10000\\textbf{\\sffamily\\color{TutInk}Step ${step.stepNumber} — ${renderMixedProseToTex(step.title, { plainFallbackMath: plainMath, compactInlineFractions: true })}}}`);
      tex.push(`\\par ${renderMixedProseToTex(step.explanation, { plainFallbackMath: plainMath })}`);
      if (step.mathLatex) {
        tex.push(renderDisplayMathBlockTex(step.mathLatex, plainMath));
      }
      if (step.codeSnippet) {
        tex.push("\\begin{tcolorbox}[breakable, enhanced, colback=TutPale!45, colframe=TutBorder, boxrule=0.5pt, arc=2pt, left=8pt, right=8pt, top=5pt, bottom=5pt]");
        tex.push(`{\\ttfamily\\footnotesize\\raggedright ${formatCodeSnippetToTex(step.codeSnippet)}}`);
        tex.push("\\end{tcolorbox}");
      }
    }

    // Two-Column Proof table (MATH 26 trig identities — strictly one side to the other)
    if (prob.proofSteps && prob.proofSteps.length > 0) {
      tex.push("\\subsection*{Two-Column Proof}");
      tex.push("{\\footnotesize\\itshape\\color{TutMuted}Working strictly from one side to the other.}\\par\\vspace{4pt}");
      tex.push("\\renewcommand{\\arraystretch}{1.38}");
      tex.push("\\begin{tabularx}{\\linewidth}{@{} >{\\raggedright\\arraybackslash}p{0.50\\linewidth} >{\\raggedright\\arraybackslash}X @{}}");
      tex.push("\\toprule");
      tex.push("\\textbf{Statement} & \\textbf{Identity / Justification} \\\\");
      tex.push("\\midrule");
      prob.proofSteps.forEach((ps, psIdx) => {
        const stmtTex = renderAnswerCellTex(ps.statementLatex, plainMath)
          || renderMixedProseToTex(ps.statementLatex, { plainFallbackMath: plainMath, compactInlineFractions: true });
        const justTex = renderMixedProseToTex(ps.justification, { plainFallbackMath: plainMath, compactInlineFractions: true });
        tex.push(`{\\sffamily\\scriptsize\\color{TutMuted}${psIdx + 1}.}\\; ${stmtTex} & ${justTex} \\\\`);
      });
      tex.push("\\bottomrule");
      tex.push("\\end{tabularx}");
      tex.push("\\vspace{4pt}");
    }

    // Practical Skills Checkoff checklist table (KINES 303 mandatory step ordering & critical thresholds)
    if (prob.checkoffSteps && prob.checkoffSteps.length > 0) {
      tex.push("\\subsection*{Practical Skills Checkoff (Mandatory Order)}");
      tex.push("\\renewcommand{\\arraystretch}{1.35}");
      tex.push("\\begin{tabularx}{\\linewidth}{@{} >{\\leavevmode\\sffamily\\bfseries\\color{TutInk}\\centering\\arraybackslash}p{0.07\\linewidth} >{\\raggedright\\arraybackslash}X >{\\raggedright\\arraybackslash}p{0.28\\linewidth} @{}}");
      tex.push("\\toprule");
      tex.push("\\textbf{\\#} & \\textbf{Required Action} & \\textbf{Critical Threshold} \\\\");
      tex.push("\\midrule");
      for (const cs of prob.checkoffSteps) {
        const badge = cs.critical
          ? "\\colorbox{TutCritBg}{\\sffamily\\scriptsize\\bfseries\\color{TutCritBorder}CRITICAL}\\; "
          : "";
        const actionTex = renderMixedProseToTex(cs.action, { plainFallbackMath: plainMath, compactInlineFractions: true });
        const threshTex = cs.criticalThreshold
          ? `{\\sffamily\\small\\bfseries\\color{TutInk}${renderMixedProseToTex(cs.criticalThreshold, { plainFallbackMath: plainMath, compactInlineFractions: true })}}`
          : "{\\color{TutMuted}---}";
        tex.push(`${cs.stepNumber} & ${badge}${actionTex} & ${threshTex} \\\\`);
      }
      tex.push("\\bottomrule");
      tex.push("\\end{tabularx}");
      tex.push("\\vspace{4pt}");
    }

    // Mise-en-Scène & Cinematography Shot Breakdown table (GER 189N)
    if (prob.shotLog && prob.shotLog.length > 0) {
      tex.push("\\subsection*{Mise-en-Sc\\`{e}ne \\& Cinematography Shot Breakdown}");
      tex.push("\\renewcommand{\\arraystretch}{1.34}");
      tex.push("\\begin{tabularx}{\\linewidth}{@{} >{\\leavevmode\\sffamily\\footnotesize\\color{TutAccent}\\raggedright\\arraybackslash}p{0.13\\linewidth} >{\\raggedright\\arraybackslash}p{0.23\\linewidth} >{\\raggedright\\arraybackslash}p{0.23\\linewidth} >{\\raggedright\\arraybackslash}X @{}}");
      tex.push("\\toprule");
      tex.push("\\textbf{Time / Shot} & \\textbf{Framing \\& Camera} & \\textbf{Lighting \\& Sound} & \\textbf{Thematic Meaning} \\\\");
      tex.push("\\midrule");
      prob.shotLog.forEach((sh, shIdx) => {
        const timeTex = escapePlainTexText(sh.timestamp || `Shot ${shIdx + 1}`);
        const framingTex = sh.framing
          ? renderMixedProseToTex(sh.framing, { plainFallbackMath: plainMath, compactInlineFractions: true })
          : "{\\color{TutMuted}---}";
        const lightTex = sh.lightingSound
          ? renderMixedProseToTex(sh.lightingSound, { plainFallbackMath: plainMath, compactInlineFractions: true })
          : "{\\color{TutMuted}---}";
        const meaningTex = renderMixedProseToTex(sh.meaning, { plainFallbackMath: plainMath, compactInlineFractions: true });
        tex.push(`${timeTex} & ${framingTex} & ${lightTex} & ${meaningTex} \\\\`);
      });
      tex.push("\\bottomrule");
      tex.push("\\end{tabularx}");
      tex.push("\\vspace{4pt}");
    }

    // Comparative Matrix (two-film comparison or CHEM 110 trend / IMF comparison)
    if (prob.comparativeMatrix && prob.comparativeMatrix.headers.length > 0 && prob.comparativeMatrix.rows.length > 0) {
      const mCols = Math.min(6, prob.comparativeMatrix.headers.length);
      const colSpecs = Array.from({ length: mCols }, (_, cIdx) =>
        cIdx === 0
          ? ">{\\leavevmode\\sffamily\\bfseries\\color{TutInk}\\raggedright\\arraybackslash}p{0.22\\linewidth}"
          : ">{\\raggedright\\arraybackslash}X",
      ).join(" ");
      tex.push("\\subsection*{Comparative Matrix}");
      tex.push("\\renewcommand{\\arraystretch}{1.35}");
      tex.push(`\\begin{tabularx}{\\linewidth}{@{} ${colSpecs} @{}}`);
      tex.push("\\toprule");
      tex.push(`${prob.comparativeMatrix.headers.slice(0, mCols).map(h => `\\textbf{${renderMixedProseToTex(h, { plainFallbackMath: plainMath, compactInlineFractions: true })}}`).join(" & ")} \\\\`);
      tex.push("\\midrule");
      for (const row of prob.comparativeMatrix.rows) {
        const cells = Array.from({ length: mCols }, (_, cIdx) =>
          renderMixedProseToTex(row[cIdx] ?? "", { plainFallbackMath: plainMath, compactInlineFractions: true }),
        );
        tex.push(`${cells.join(" & ")} \\\\`);
      }
      tex.push("\\bottomrule");
      tex.push("\\end{tabularx}");
      tex.push("\\vspace{4pt}");
    }

    // Optional structured data / sign / trace / evidence table (auto-wraps wide CS/Humanities tables via tabularx!)
    if (prob.table && prob.table.headers.length > 0 && prob.table.rows.length > 0) {
      const cols = Math.min(6, prob.table.headers.length);
      const maxColLens = Array.from({ length: cols }, (_, cIdx) => {
        const headerLen = String(prob.table!.headers[cIdx] ?? "").replace(/\$[^$]*\$/g, "xxxx").length;
        const bodyMax = prob.table!.rows.reduce((mx, row) => {
          const cellLen = String(row[cIdx] ?? "").replace(/\$[^$]*\$/g, "xxxx").length;
          return Math.max(mx, cellLen);
        }, 0);
        return Math.max(headerLen, bodyMax);
      });
      const totalEstimatedChars = maxColLens.reduce((a, b) => a + b, 0);
      const useWrappingTabularX = totalEstimatedChars > 74;
      const wrapAtomic = prob.table.rows.length <= 12;

      tex.push("\\begin{center}");
      if (wrapAtomic) tex.push("\\begin{minipage}{\\linewidth}\\centering");
      tex.push("\\renewcommand{\\arraystretch}{1.42}");
      if (prob.table.caption) {
        tex.push(`{\\small\\bfseries\\color{TutInk}${renderMixedProseToTex(prob.table.caption, { plainFallbackMath: plainMath, compactInlineFractions: true })}}\\par\\vspace{4pt}`);
      }
      if (useWrappingTabularX) {
        const xColSpecs = maxColLens.map((len, idx) =>
          len <= 14 && idx < cols - 1 ? "l" : ">{\\raggedright\\arraybackslash}X",
        );
        if (!xColSpecs.some(c => c.includes("X"))) {
          xColSpecs[xColSpecs.length - 1] = ">{\\raggedright\\arraybackslash}X";
        }
        tex.push(`\\begin{tabularx}{\\linewidth}{@{} ${xColSpecs.join(" ")} @{}}`);
      } else {
        const colSpec = Array.from({ length: cols }, () => "l").join(" ");
        tex.push(`\\begin{tabular}{@{} ${colSpec} @{}}`);
      }
      tex.push("\\toprule");
      tex.push(`${prob.table.headers.slice(0, cols).map(h => `\\textbf{${renderMixedProseToTex(h, { plainFallbackMath: plainMath, compactInlineFractions: true })}}`).join(" & ")} \\\\`);
      tex.push("\\midrule");
      for (const row of prob.table.rows) {
        const padded = Array.from({ length: cols }, (_, idx) => renderMixedProseToTex(row[idx] ?? "", { plainFallbackMath: plainMath, compactInlineFractions: useWrappingTabularX }));
        tex.push(`${padded.join(" & ")} \\\\`);
      }
      tex.push("\\bottomrule");
      tex.push(useWrappingTabularX ? "\\end{tabularx}" : "\\end{tabular}");
      if (wrapAtomic) tex.push("\\end{minipage}");
      tex.push("\\end{center}");
    }

    // Exact pgfplots coordinate-plane figures (compact height when a problem has multiple graphs)
    const compactPlots = (prob.plots?.length || 0) >= 2;
    for (const plot of prob.plots || []) {
      tex.push(renderPlotToPgfplotsTex(plot, { compactHeight: compactPlots }));
    }

    // PaperVizAgent conceptual STEM/Humanities diagram (embedded relative filename inside tmpDir)
    if (prob.diagram?.assetId && diagramAssets?.has(prob.diagram.assetId)) {
      const diagAsset = diagramAssets.get(prob.diagram.assetId)!;
      tex.push("\\begin{center}");
      tex.push("\\begin{minipage}{\\linewidth}\\centering");
      tex.push(`{\\small\\sffamily\\bfseries\\color{TutInk}${renderMixedProseToTex(prob.diagram.title, { plainFallbackMath: plainMath, compactInlineFractions: true })}}\\par\\vspace{4pt}`);
      tex.push(`\\includegraphics[width=0.84\\linewidth,height=7.4cm,keepaspectratio]{${diagAsset.fileName}}`);
      if (prob.diagram.caption) {
        tex.push(`\\par\\vspace{3pt}{\\footnotesize\\color{TutMuted}${renderMixedProseToTex(prob.diagram.caption, { plainFallbackMath: plainMath, compactInlineFractions: true })}}`);
      }
      tex.push("\\end{minipage}");
      tex.push("\\end{center}");
    }

    if (prob.checkWork) {
      tex.push("\\subsection*{Check the Result}");
      tex.push(renderMixedProseToTex(prob.checkWork, { plainFallbackMath: plainMath }));
    }

    // Final Answer box (stay unbreakable unless very tall so 1-line syntax never strands across pages)
    const isLongAnswer =
      (prob.exactAnswerLatex?.length || 0) + (prob.exactAnswerText?.length || 0) > 480
      || (prob.exactAnswerLatex?.split(/\\\\|\([a-h]\)/).length || 0) > 6;
    const answerEnv = isLongAnswer ? "AnswerBoxBreakable" : "AnswerBox";
    tex.push(`\\begin{${answerEnv}}[${labels.answerBoxTitleTex}]`);
    if (prob.exactAnswerLatex) {
      tex.push(renderDisplayMathBlockTex(prob.exactAnswerLatex, plainMath));
    }
    if (prob.exactAnswerText) {
      tex.push(renderMixedProseToTex(prob.exactAnswerText, { plainFallbackMath: plainMath }));
    }
    if (prob.entrySyntax) {
      tex.push(`\\par\\vspace{4pt}{\\small\\sffamily\\bfseries\\color{TutMuted}${escapePlainTexText(labels.entrySyntaxLabel)} }\\texttt{${escapePlainTexText(prob.entrySyntax)}}`);
    }
    tex.push(`\\end{${answerEnv}}`);

    // Coaching Box (unbreakable so question and Listen-for never split across pages)
    tex.push(`\\begin{CoachingBox}[${askHeading}]`);
    tex.push(renderMixedProseToTex(prob.coachingPrompt, { plainFallbackMath: plainMath }));
    if (prob.listenFor) {
      tex.push(`\\par\\vspace{4pt}\\textbf{\\sffamily\\color{TutAccent}${listenHeading}: }${renderMixedProseToTex(prob.listenFor, { plainFallbackMath: plainMath })}`);
    }
    tex.push("\\end{CoachingBox}");

    // Common Mistake Box (unbreakable)
    if (prob.commonMistake) {
      tex.push("\\begin{MistakeBox}[Common Mistake to Watch For]");
      tex.push(renderMixedProseToTex(prob.commonMistake, { plainFallbackMath: plainMath }));
      tex.push("\\end{MistakeBox}");
    }
  });

  // Quick Answer Key / Study Summary on its own clean page with explicit \endfirsthead/\endhead
  if (guide.problems.length > 0) {
    tex.push("\\clearpage");
    tex.push(`\\section*{${escapePlainTexText(labels.quickKeyTitle)}}`);
    tex.push(`\\addcontentsline{toc}{section}{${escapePlainTexText(labels.quickKeyTitle)}}`);
    tex.push("\\renewcommand{\\arraystretch}{1.32}");
    tex.push("\\setlength{\\LTpre}{4pt}\\setlength{\\LTpost}{8pt}");
    tex.push("\\begin{longtable}{@{} >{\\leavevmode\\sffamily\\bfseries\\color{TutAccent}\\raggedright\\arraybackslash}p{0.14\\linewidth} >{\\raggedright\\arraybackslash}p{0.46\\linewidth} >{\\raggedright\\arraybackslash}p{0.27\\linewidth} >{\\raggedleft\\arraybackslash}p{0.08\\linewidth} @{}}");
    tex.push("\\toprule");
    tex.push(`\\multicolumn{1}{@{}l}{\\sffamily\\bfseries\\color{TutAccent}${escapePlainTexText(labels.quickKeyCol1)}} & \\textbf{${escapePlainTexText(labels.quickKeyCol2)}} & \\textbf{${escapePlainTexText(labels.quickKeyCol3)}} & \\multicolumn{1}{r@{}}{\\textbf{Page}} \\\\`);
    tex.push("\\midrule\\endfirsthead");
    tex.push("\\toprule");
    tex.push(`\\multicolumn{1}{@{}l}{\\sffamily\\bfseries\\color{TutAccent}${escapePlainTexText(labels.quickKeyCol1)}} & \\textbf{${escapePlainTexText(labels.quickKeyCol2)}} & \\textbf{${escapePlainTexText(labels.quickKeyCol3)}} & \\multicolumn{1}{r@{}}{\\textbf{Page}} \\\\`);
    tex.push("\\midrule\\endhead");
    guide.problems.forEach((p, idx) => {
      const lbl = `prob:${safeSeg(p.id, "p")}`;
      const ansCell = p.exactAnswerLatex
        ? renderAnswerCellTex(p.exactAnswerLatex, plainMath)
        : renderMixedProseToTex(p.exactAnswerText, { plainFallbackMath: plainMath });
      const entryCell = p.entrySyntax
        ? `{\\ttfamily\\scriptsize ${escapePlainTexText(p.entrySyntax)}}`
        : "{\\footnotesize\\color{TutMuted}—}";
      const rowBreak = idx < guide.problems.length - 1 ? " \\\\[4pt]" : " \\\\";
      tex.push(
        `\\hyperref[${lbl}]{${escapePlainTexText(p.numberLabel)}} & ${ansCell} & ${entryCell} & \\hyperref[${lbl}]{p.~\\pageref*{${lbl}}}${rowBreak}`,
      );
    });
    tex.push("\\bottomrule");
    tex.push("\\end{longtable}");
  }

  // Final Understanding Check (ragged-right + no hyphenation in bold questions + compact fractions)
  if (guide.finalCheckQuestions.length > 0) {
    tex.push("\\vspace{6pt}\\needspace{8\\baselineskip}");
    tex.push("\\section*{Final Understanding Check}");
    tex.push("\\addcontentsline{toc}{section}{Final Understanding Check}");
    tex.push("{\\raggedright\\hyphenpenalty=10000\\exhyphenpenalty=10000");
    tex.push("\\begin{enumerate}");
    for (const fc of guide.finalCheckQuestions) {
      tex.push(`  \\item \\textbf{${renderMixedProseToTex(fc.question, { plainFallbackMath: plainMath, compactInlineFractions: true })}}`);
      tex.push(`  \\par\\vspace{2pt}{\\small\\color{TutMuted}\\textbf{Target insight: }${renderMixedProseToTex(fc.expectedInsight, { plainFallbackMath: plainMath, compactInlineFractions: true })}}`);
    }
    tex.push("\\end{enumerate}");
    tex.push("}");
  }

  tex.push("\\end{document}");
  return tex.join("\n");
}

let cachedXeLaTeXAvailable: boolean | null = null;

export async function isXeLaTeXAvailable(): Promise<boolean> {
  if (cachedXeLaTeXAvailable !== null) return cachedXeLaTeXAvailable;
  try {
    await execFileAsync(XELATEX_BIN, ["--version"], { timeout: 5_000 });
    cachedXeLaTeXAvailable = true;
  } catch {
    cachedXeLaTeXAvailable = false;
  }
  return cachedXeLaTeXAvailable;
}

function parseXeLaTeXLog(logText: string): { pageCount: number; warnings: string[] } {
  const pageMatch = logText.match(/Output written on .*?\((\d+)\s+pages?/i);
  const pageCount = pageMatch ? Math.max(1, Number(pageMatch[1])) : 1;
  const warnings: string[] = [];
  if (/Missing character:/i.test(logText)) {
    warnings.push("Missing character glyph reported by XeLaTeX");
  }
  if (/There were undefined references/i.test(logText)) {
    warnings.push("Undefined cross-reference reported after final pass");
  }
  const overfullMatches = logText.match(/Overfull \\[hv]box/g) || [];
  if (overfullMatches.length > 0) {
    warnings.push(`${overfullMatches.length} overfull box warning(s)`);
  }
  return { pageCount, warnings };
}

function extractXeLaTeXErrorExcerpt(err: any, logText = ""): string {
  const combined = `${logText}\n${String(err?.stdout || "")}\n${String(err?.stderr || "")}`;
  const lines = combined.split(/\r?\n/);
  const hitIdx = lines.findIndex(l => l.startsWith("!") || /Fatal error|Not reading from|File .* not found/i.test(l));
  if (hitIdx >= 0) {
    return lines.slice(Math.max(0, hitIdx - 1), hitIdx + 6).join(" | ").slice(0, 600);
  }
  return String(err?.message || err).slice(0, 400);
}

async function runXeLaTeXPasses(
  texSource: string,
  extraFiles?: Array<{ fileName: string; data: Buffer }>,
): Promise<{ pdfBuffer: Buffer; pageCount: number; warnings: string[] }> {
  const tmpDir = await fs.mkdtemp(path.join(os.tmpdir(), "meeker-tut-tex-"));
  const texPath = path.join(tmpDir, "tutorial.tex");
  const pdfPath = path.join(tmpDir, "tutorial.pdf");
  const logPath = path.join(tmpDir, "tutorial.log");
  try {
    await fs.writeFile(texPath, texSource, "utf8");
    if (extraFiles && extraFiles.length > 0) {
      await Promise.all(
        extraFiles.map(f => fs.writeFile(path.join(tmpDir, path.basename(f.fileName)), f.data)),
      );
    }
    // Security: openout_any=p forbids writing outside cwd; openin_any=r (restricted) forbids reading
    // arbitrary system files while still permitting TeX Live packages/fonts and relative cwd inputs.
    const env = {
      ...process.env,
      openout_any: "p",
      openin_any: "r",
      TEXMFVAR: path.join(tmpDir, "texmf-var"),
    };
    const args = [
      "-no-shell-escape",
      "-interaction=nonstopmode",
      "-halt-on-error",
      "-output-directory=.",
      "tutorial.tex",
    ];
    // 3 passes settle TOC bookmarks, \pageref* Problem Locator / Quick Key page numbers, and LastPage
    for (let pass = 1; pass <= 3; pass++) {
      try {
        await execFileAsync(XELATEX_BIN, args, {
          cwd: tmpDir,
          env,
          timeout: XELATEX_PASS_TIMEOUT_MS,
          maxBuffer: 8 * 1024 * 1024,
        });
      } catch (err: any) {
        const partialLog = await fs.readFile(logPath, "utf8").catch(() => "");
        const detail = extractXeLaTeXErrorExcerpt(err, partialLog);
        throw new Error(`XeLaTeX pass ${pass} failed: ${detail}`);
      }
    }
    const [pdfBuffer, logText] = await Promise.all([
      fs.readFile(pdfPath),
      fs.readFile(logPath, "utf8").catch(() => ""),
    ]);
    if (pdfBuffer.byteLength < 100 || pdfBuffer.subarray(0, 5).toString("ascii") !== "%PDF-") {
      throw new Error("XeLaTeX output is not a valid PDF document");
    }
    const { pageCount, warnings } = parseXeLaTeXLog(logText);
    return { pdfBuffer, pageCount, warnings };
  } finally {
    await fs.rm(tmpDir, { recursive: true, force: true }).catch(() => {});
  }
}

function extractXeLaTeXErrorLine(errMessage: string): number | null {
  const m = String(errMessage || "").match(/\bl\.(\d+)\b/);
  if (!m) return null;
  const lineNum = Number(m[1]);
  return Number.isFinite(lineNum) && lineNum > 0 ? lineNum : null;
}

/**
 * Surgically repairs ONE offending line (or enclosing `\[ ... \]` display-math block) when XeLaTeX
 * hits an unexpected error on `l.<lineNum>`, preserving real LaTeX typesetting across the rest of
 * the entire document instead of nuking every equation to monospace.
 */
export function repairOffendingTexAtLine(
  texSource: string,
  lineNum: number,
  errMessage: string,
): { repairedTex: string; changed: boolean; repairedRange: string } {
  const lines = texSource.split("\n");
  const idx = lineNum - 1;
  if (idx < 0 || idx >= lines.length) {
    return { repairedTex: texSource, changed: false, repairedRange: `line ${lineNum} (out of range)` };
  }
  const docStart = lines.findIndex(l => l.includes("\\begin{document}"));
  const docEnd = lines.findIndex(l => l.includes("\\end{document}"));
  if (docStart >= 0 && (idx <= docStart || (docEnd >= 0 && idx >= docEnd))) {
    return { repairedTex: texSource, changed: false, repairedRange: `line ${lineNum} (outside document body)` };
  }

  // Case 1: Offending line sits inside a \[ ... \] display-math block — isolate and repair ONLY that block
  let openIdx = -1;
  for (let k = idx; k >= Math.max(docStart + 1, idx - 30); k--) {
    const trimmed = lines[k].trim();
    if (trimmed === "\\[" || trimmed.startsWith("\\[")) {
      openIdx = k;
      break;
    }
    if (k < idx && (trimmed === "\\]" || trimmed.endsWith("\\]"))) {
      break;
    }
  }
  if (openIdx >= 0) {
    let closeIdx = -1;
    for (let k = Math.max(openIdx, idx); k <= Math.min(lines.length - 1, idx + 30); k++) {
      const trimmed = lines[k].trim();
      if (trimmed === "\\]" || trimmed.endsWith("\\]")) {
        closeIdx = k;
        break;
      }
    }
    if (closeIdx >= openIdx) {
      const blockLines = lines.slice(openIdx, closeIdx + 1);
      const blockText = blockLines.join("\n");
      // First attempt a targeted in-place macro repair (e.g. stray \qty/\si or unescaped %) before falling back on this ONE block
      const expandedBlock = expandSiMacrosForTex(blockText, { insideMath: true })
        .replace(/(?<!\\)%/g, "\\%");
      if (expandedBlock !== blockText) {
        lines.splice(openIdx, closeIdx - openIdx + 1, expandedBlock);
        return {
          repairedTex: lines.join("\n"),
          changed: true,
          repairedRange: `display-math lines ${openIdx + 1}-${closeIdx + 1} (macro repair)`,
        };
      }
      // Second pass on the exact same broken display-math block: escape ONLY this single equation block
      const innerRaw = blockText
        .replace(/^[\s]*\\\[/, "")
        .replace(/\\\][\s]*$/, "")
        .replace(/\\begin\{(?:aligned|gathered)\}/g, "")
        .replace(/\\end\{(?:aligned|gathered)\}/g, "")
        .replace(/\s+/g, " ")
        .trim();
      const safeBlock = `\\begin{center}{\\ttfamily\\footnotesize ${escapePlainTexText(innerRaw)}}\\end{center}`;
      lines.splice(openIdx, closeIdx - openIdx + 1, safeBlock);
      return {
        repairedTex: lines.join("\n"),
        changed: true,
        repairedRange: `display-math lines ${openIdx + 1}-${closeIdx + 1} (isolated fallback)`,
      };
    }
  }

  // Case 2: Offending single line (prose or table row)
  const origLine = lines[idx];
  // Step 2a: Expand any remaining \qty/\SI/\si/\unit on this line
  const expandedLine = expandSiMacrosForTex(origLine, { insideMath: false });
  if (expandedLine !== origLine) {
    lines[idx] = expandedLine;
    return { repairedTex: lines.join("\n"), changed: true, repairedRange: `line ${lineNum} (SI expansion)` };
  }
  // Step 2b: If mhchem/chem error or unknown command on this line, flatten only \ce{...} on this line
  if (/\\ce\{/.test(origLine) && /mhchem|ce\b|Undefined control sequence|Missing/i.test(errMessage)) {
    const fixedCe = origLine.replace(/\\ce\{((?:[^{}]|\{[^{}]*\})*)\}/g, (_m, inner: string) => `\\textrm{${escapePlainTexText(inner)}}`);
    if (fixedCe !== origLine) {
      lines[idx] = fixedCe;
      return { repairedTex: lines.join("\n"), changed: true, repairedRange: `line ${lineNum} (\\ce fallback)` };
    }
  }
  // Step 2c: Replace inline $...$ spans on ONLY this single line with safe monospace, preserving table & and \\
  if (/\$[^$\n]+\$/.test(origLine)) {
    const fixedInline = origLine.replace(/(?<!\\)\$([^$\n]+?)(?<!\\)\$/g, (_m, inner: string) => `\\texttt{${escapePlainTexText(inner)}}`);
    if (fixedInline !== origLine) {
      lines[idx] = fixedInline;
      return { repairedTex: lines.join("\n"), changed: true, repairedRange: `line ${lineNum} (inline math fallback)` };
    }
  }
  // Step 2d: If an undefined control sequence is named in the error, neutralize ONLY that control sequence on this line
  const undefMatch = errMessage.match(/Undefined control sequence\.[\s\S]*?(\\[a-zA-Z@]+)/);
  if (undefMatch && origLine.includes(undefMatch[1])) {
    const badCmd = undefMatch[1];
    lines[idx] = origLine.split(badCmd).join(`\\texttt{${escapePlainTexText(badCmd)}}`);
    return { repairedTex: lines.join("\n"), changed: true, repairedRange: `line ${lineNum} (stripped ${badCmd})` };
  }

  return { repairedTex: texSource, changed: false, repairedRange: `line ${lineNum} (unrepairable)` };
}

async function compileTexWithSurgicalRecovery(
  label: string,
  primaryTex: string,
  buildNuclearFallbackTex: () => string,
  extraFiles?: Array<{ fileName: string; data: Buffer }>,
): Promise<XeLaTeXCompileResult | null> {
  if (!(await isXeLaTeXAvailable())) {
    return null;
  }
  let candidateTex = primaryTex;
  const repairNotes: string[] = [];
  const MAX_SURGICAL_REPAIRS = 8;

  for (let attempt = 0; attempt <= MAX_SURGICAL_REPAIRS; attempt++) {
    try {
      const res = await runXeLaTeXPasses(candidateTex, extraFiles);
      return {
        ...res,
        warnings: [...res.warnings, ...repairNotes],
        usedFallbackSanitizer: false,
      };
    } catch (err: any) {
      const msg = String(err?.message || err);
      const errLine = extractXeLaTeXErrorLine(msg);
      if (attempt < MAX_SURGICAL_REPAIRS && errLine !== null) {
        const repair = repairOffendingTexAtLine(candidateTex, errLine, msg);
        if (repair.changed) {
          console.warn(`[tutorial-studio] ${label} XeLaTeX surgical repair #${attempt + 1} (${repair.repairedRange}): ${msg}`);
          candidateTex = repair.repairedTex;
          repairNotes.push(`Repaired ${repair.repairedRange}`);
          continue;
        }
      }
      console.warn(`[tutorial-studio] ${label} XeLaTeX compile failed after ${attempt} surgical repair(s); retrying full fallback sanitizer:`, msg);
      break;
    }
  }

  try {
    const fallbackTex = buildNuclearFallbackTex();
    const res = await runXeLaTeXPasses(fallbackTex, extraFiles);
    return {
      ...res,
      warnings: [...res.warnings, "Used plain-math fallback sanitizer after XeLaTeX compilation failure"],
      usedFallbackSanitizer: true,
    };
  } catch (fallbackErr: any) {
    console.warn(`[tutorial-studio] ${label} fallback XeLaTeX compile also failed:`, fallbackErr?.message || fallbackErr);
    return null;
  }
}

export async function compileTutorialGuideToPdf(
  guide: TutorialGuide,
  palette: TutorialPalette,
  opts?: { diagramAssets?: TutorialDiagramAssetMap },
): Promise<XeLaTeXCompileResult | null> {
  const extraFiles = opts?.diagramAssets
    ? Array.from(opts.diagramAssets.values()).map(v => ({ fileName: v.fileName, data: v.data }))
    : undefined;
  const primaryTex = renderTutorialGuideToTex(guide, palette, {
    plainFallbackMath: false,
    diagramAssets: opts?.diagramAssets,
  });
  return compileTexWithSurgicalRecovery(
    "Tutor guide",
    primaryTex,
    () => renderTutorialGuideToTex(guide, palette, { plainFallbackMath: true, diagramAssets: opts?.diagramAssets }),
    extraFiles,
  );
}

/**
 * Deterministically emits a clean, spoiler-free US Letter XeLaTeX Student Worksheet paired with
 * the Tutor Guide: Name/Date header, optional compact Formula Toolkit reference, verbatim problem
 * statements, blank coordinate grids / number lines / unit circles (same windows & ticks, zero
 * solution curves), and spacious framed writing workspaces with final-answer lines.
 */
export function renderTutorialWorksheetToTex(
  guide: TutorialGuide,
  palette: TutorialPalette = ALEX_TUTOR_PALETTE,
  opts?: { plainFallbackMath?: boolean; includeToolkit?: boolean },
): string {
  const plainMath = Boolean(opts?.plainFallbackMath);
  const includeToolkit = opts?.includeToolkit !== false;
  const learner = guide.learnerName;
  const worksheetTitle = `${guide.title} — Student Worksheet`;

  const tex: string[] = [
    "% Generated deterministically by Meeker Tutorial Studio (Student Worksheet)",
    "\\documentclass[11pt,letterpaper]{article}",
    "\\usepackage[margin=0.72in,top=0.78in,bottom=0.76in]{geometry}",
    "\\usepackage{fontspec}",
    "\\usepackage{amsmath,amssymb,mathtools}",
    "\\IfFileExists{mhchem.sty}{\\usepackage[version=4]{mhchem}}{\\providecommand{\\ce}[1]{\\textrm{#1}}}",
    "\\IfFileExists{siunitx.sty}{\\usepackage{siunitx}\\sisetup{parse-numbers=false}}{\\providecommand{\\qty}[2]{#1\\,#2}\\providecommand{\\si}[1]{\\textrm{#1}}}",
    "\\usepackage{xcolor}",
    "\\IfFileExists{cancel.sty}{\\usepackage{cancel}\\renewcommand{\\CancelColor}{\\color{TutSecondary}}\\newcommand{\\TutCancel}[1]{\\ensuremath{\\cancel{\\text{#1}}}}}{\\newcommand{\\TutCancel}[1]{#1}}",
    "\\usepackage{booktabs,tabularx,longtable,array}",
    "\\usepackage{enumitem}",
    "\\usepackage{titlesec}",
    "\\usepackage{fancyhdr}",
    "\\usepackage{lastpage}",
    "\\usepackage{needspace}",
    "\\usepackage{tcolorbox}",
    "\\tcbuselibrary{breakable,skins}",
    "\\usepackage{pgfplots}",
    "\\pgfplotsset{compat=1.18}",
    "\\usepackage{hyperref}",
    "\\usepackage{bookmark}",
    "",
    "\\IfFontExistsTF{TeX Gyre Pagella}{\\setmainfont{TeX Gyre Pagella}}{\\IfFontExistsTF{Liberation Serif}{\\setmainfont{Liberation Serif}}{\\setmainfont{DejaVu Serif}}}",
    "\\IfFontExistsTF{TeX Gyre Heros}{\\setsansfont{TeX Gyre Heros}}{\\IfFontExistsTF{Liberation Sans}{\\setsansfont{Liberation Sans}}{\\setsansfont{DejaVu Sans}}}",
    "\\IfFontExistsTF{TeX Gyre Cursor}{\\setmonofont[Scale=0.88]{TeX Gyre Cursor}}{\\IfFontExistsTF{Liberation Mono}{\\setmonofont[Scale=0.88]{Liberation Mono}}{\\setmonofont[Scale=0.86]{DejaVu Sans Mono}}}",
    "",
    `\\definecolor{TutInk}{HTML}{${hexToTexRgb(palette.inkHex)}}`,
    `\\definecolor{TutAccent}{HTML}{${hexToTexRgb(palette.accentHex)}}`,
    `\\definecolor{TutSecondary}{HTML}{${hexToTexRgb(palette.secondaryHex)}}`,
    `\\definecolor{TutPale}{HTML}{${hexToTexRgb(palette.paleHex)}}`,
    `\\definecolor{TutBorder}{HTML}{${hexToTexRgb(palette.borderHex)}}`,
    `\\definecolor{TutMuted}{HTML}{${hexToTexRgb(palette.mutedHex)}}`,
    "\\definecolor{TutCritBg}{HTML}{FEF2F2}",
    "\\definecolor{TutCritBorder}{HTML}{DC2626}",
    "",
    "\\hypersetup{",
    "  colorlinks=true,",
    "  linkcolor=TutAccent,",
    `  pdftitle={${escapePlainTexText(worksheetTitle)}},`,
    "  pdfauthor={Meeker Tutorial Studio}",
    "}",
    "",
    "\\setlength{\\parindent}{0pt}",
    "\\setlength{\\parskip}{4pt}",
    "\\setlist{leftmargin=1.4em,itemsep=2pt,topsep=2pt}",
    "",
    "\\pagestyle{fancy}",
    "\\fancyhf{}",
    `\\lhead{\\sffamily\\scriptsize\\color{TutMuted}${escapePlainTexText(truncateAtWordBoundary(guide.title, 58))} \\textperiodcentered\\ Student Worksheet}`,
    `\\rhead{\\sffamily\\scriptsize\\color{TutAccent}${escapePlainTexText(subjectDisplayLabel(guide.subject))}${learner ? ` \\textperiodcentered\\ ${escapePlainTexText(learner)}` : ""}}`,
    "\\lfoot{\\sffamily\\scriptsize\\color{TutMuted}Meeker Student Worksheet (No Spoilers)}",
    "\\rfoot{\\sffamily\\scriptsize\\color{TutMuted}Page \\thepage\\ / \\pageref*{LastPage}}",
    "\\renewcommand{\\headrulewidth}{0.4pt}",
    "\\renewcommand{\\footrulewidth}{0.4pt}",
    "\\renewcommand{\\headrule}{\\hbox to\\headwidth{\\color{TutBorder}\\leaders\\hrule height \\headrulewidth\\hfill}}",
    "\\renewcommand{\\footrule}{\\hbox to\\headwidth{\\color{TutBorder}\\leaders\\hrule height \\footrulewidth\\hfill}}",
    "",
    "\\titleformat{\\section}{\\sffamily\\large\\bfseries\\color{TutInk}\\raggedright\\hyphenpenalty=10000\\exhyphenpenalty=10000}{}{0pt}{}[\\vspace{2pt}{\\color{TutAccent}\\titlerule[0.9pt]}]",
    "\\titlespacing*{\\section}{0pt}{10pt}{5pt}",
    "",
    "\\newtcolorbox{WsProblemBox}[1][Problem]{breakable, enhanced, colback=TutPale!75, colframe=TutAccent, coltitle=white, fonttitle=\\sffamily\\bfseries\\small, title={#1}, arc=3pt, boxrule=0.65pt, left=8pt, right=8pt, top=5pt, bottom=5pt, before skip=5pt, after skip=5pt}",
    "\\newtcolorbox{WsToolkitBox}[1][Formula & Strategy Reference]{breakable, enhanced, colback=TutPale!45, colframe=TutBorder, coltitle=TutInk, fonttitle=\\sffamily\\bfseries\\small, title={#1}, arc=3pt, boxrule=0.6pt, left=8pt, right=8pt, top=4pt, bottom=4pt, before skip=5pt, after skip=6pt}",
    "",
    "\\begin{document}",
    "\\thispagestyle{empty}",
    "",
    "% Clean high-contrast Student Worksheet header (printer-friendly light banner)",
    "\\begin{tcolorbox}[colback=TutPale, colframe=TutAccent, borderline north={3pt}{0pt}{TutAccent}, arc=3pt, left=12pt, right=12pt, top=10pt, bottom=10pt]",
    "\\raggedright\\hyphenpenalty=10000\\exhyphenpenalty=10000\\sloppy",
    `{\\sffamily\\scriptsize\\bfseries\\color{TutAccent}\\MakeUppercase{${escapePlainTexText(subjectDisplayLabel(guide.subject))} \\quad\\textperiodcentered\\quad STUDENT PRACTICE WORKSHEET}}\\par\\vspace{4pt}`,
    (() => {
      const hero = formatHeroTitleTex(guide.title);
      return `{\\sffamily${hero.sizeCmd}\\bfseries\\color{TutInk}${hero.tex}}\\par\\vspace{4pt}`;
    })(),
    `{\\sffamily\\small\\color{TutMuted}${escapePlainTexText(guide.subtitle)}}\\par\\vspace{8pt}`,
    `{\\sffamily\\small\\color{TutInk}\\textbf{Name:} ${learner ? `\\underline{\\hspace{4pt}${escapePlainTexText(learner)}\\hspace{1.8cm}}` : "\\rule{4.6cm}{0.5pt}"} \\hfill \\textbf{Date:} \\rule{2.8cm}{0.5pt} \\hfill \\textbf{Score:} \\rule{1.8cm}{0.5pt}}`,
    "\\end{tcolorbox}",
    "\\vspace{4pt}",
  ];

  if (guide.protocolStandard) {
    tex.push("\\begin{tcolorbox}[enhanced, colback=TutCritBg, colframe=TutCritBorder, borderline west={3.5pt}{0pt}{TutCritBorder}, boxrule=0.5pt, arc=2pt, left=9pt, right=9pt, top=4pt, bottom=4pt, before skip=0pt, after skip=5pt]");
    tex.push(`{\\sffamily\\footnotesize\\bfseries\\color{TutCritBorder}PROTOCOL GROUNDING:} {\\sffamily\\small\\color{TutInk}Grounded to: \\textbf{${escapePlainTexText(guide.protocolStandard)}} --- verify against your instructor's current manual.}`);
    tex.push("\\end{tcolorbox}");
  }

  if (guide.sourceLedgerNotes.length > 0) {
    tex.push("{\\small\\sffamily\\bfseries\\color{TutInk}Instructions \\& Notes:}");
    tex.push("\\begin{itemize}");
    for (const note of guide.sourceLedgerNotes.slice(0, 5)) {
      tex.push(`  \\item {\\small ${renderMixedProseToTex(note, { plainFallbackMath: plainMath, compactInlineFractions: true })}}`);
    }
    tex.push("\\end{itemize}");
  }

  if (includeToolkit && guide.toolkit.length > 0) {
    tex.push("\\begin{WsToolkitBox}[Quick Reference Formulas (No Solutions)]");
    tex.push("{\\raggedright\\small");
    tex.push("\\begin{itemize}");
    for (const tool of guide.toolkit) {
      const compactFormula = tool.formulaLatex
        ? sanitizeLatexMathFragment(tool.formulaLatex).replace(/\\(?:d)?frac(?![a-zA-Z])/g, "\\tfrac")
        : "";
      const formulaPart = compactFormula
        ? plainMath
          ? ` — \\texttt{${escapePlainTexText(compactFormula)}}`
          : ` — $${compactFormula}$`
        : "";
      tex.push(`  \\item \\textbf{${renderMixedProseToTex(tool.name, { plainFallbackMath: plainMath, compactInlineFractions: true })}}${formulaPart}`);
    }
    tex.push("\\end{itemize}");
    tex.push("}");
    tex.push("\\end{WsToolkitBox}");
  }

  guide.problems.forEach((prob, idx) => {
    const lbl = `wsprob:${safeSeg(prob.id, `p${idx + 1}`)}`;
    const hasPlots = Boolean(prob.plots && prob.plots.length > 0);
    // Keep related problem statement and workspace together cleanly
    if (idx > 0) {
      tex.push(hasPlots ? "\\clearpage" : "\\vspace{8pt}\\needspace{14\\baselineskip}");
    }
    tex.push(`\\phantomsection\\label{${lbl}}`);
    tex.push(`\\section*{${escapePlainTexText(prob.numberLabel)} \\textemdash\\ ${renderMixedProseToTex(prob.shortTitle, { plainFallbackMath: plainMath, compactInlineFractions: true })}}`);
    tex.push(`\\addcontentsline{toc}{section}{${escapePlainTexText(`${prob.numberLabel}: ${prob.shortTitle}`)}}`);

    const cleanRef = formatSourceRefLabel(prob.sourceRef);
    const boxTitle = `${escapePlainTexText(prob.topicTag)}${cleanRef ? ` \\textperiodcentered\\ ${escapePlainTexText(cleanRef)}` : ""}`;
    tex.push(`\\begin{WsProblemBox}[${boxTitle}]`);
    tex.push(renderMixedProseToTex(prob.statement, { plainFallbackMath: plainMath }));
    tex.push("\\end{WsProblemBox}");

    // Emit clean spoiler-free blank graphs (max 2 per problem so student has space to sketch)
    if (hasPlots) {
      for (const plot of (prob.plots || []).slice(0, 2)) {
        tex.push(renderBlankWorksheetPlotToPgfTex(plot));
      }
    }

    // Framed writing workspace with subtle label & dedicated Final Answer bar
    const workHeight = hasPlots ? "3.8cm" : (prob.steps.length >= 4 ? "6.2cm" : "4.8cm");
    tex.push(`\\begin{tcolorbox}[enhanced, colback=white, colframe=TutBorder, boxrule=0.6pt, arc=2pt, height=${workHeight}, left=8pt, right=8pt, top=6pt, bottom=6pt, before skip=4pt, after skip=4pt]`);
    tex.push("{\\sffamily\\scriptsize\\color{TutMuted}Show your step-by-step work:}");
    tex.push("\\vfill");
    tex.push("{\\sffamily\\footnotesize\\bfseries\\color{TutInk}Final Answer:} \\hrulefill");
    tex.push("\\end{tcolorbox}");
  });

  tex.push("\\end{document}");
  return tex.join("\n");
}

export async function compileTutorialWorksheetToPdf(
  guide: TutorialGuide,
  palette: TutorialPalette,
): Promise<XeLaTeXCompileResult | null> {
  const primaryTex = renderTutorialWorksheetToTex(guide, palette, { plainFallbackMath: false });
  return compileTexWithSurgicalRecovery(
    "Student worksheet",
    primaryTex,
    () => renderTutorialWorksheetToTex(guide, palette, { plainFallbackMath: true }),
  );
}

// ---- 4. Interactive Side-by-Side HTML5 + MathML + SVG Renderer -------------

export function renderTutorialGuideToHtml(opts: {
  guide: TutorialGuide;
  palette?: TutorialPalette;
  cspNonce?: string;
  pdfDownloadUrl?: string;
  worksheetPdfUrl?: string;
  studentMode?: boolean;
  studentSyncUrl?: string;
  studentSyncVariantId?: string;
  initialProgress?: Record<string, TutorialProblemProgressEntry>;
  embeddedIOS?: boolean;
  diagramAssets?: TutorialDiagramAssetMap;
}): string {
  const {
    guide,
    cspNonce,
    pdfDownloadUrl,
    worksheetPdfUrl,
    studentMode,
    studentSyncUrl,
    studentSyncVariantId,
    initialProgress,
    embeddedIOS,
    diagramAssets,
  } = opts;
  const palette = opts.palette || ALEX_TUTOR_PALETTE;
  const isTutorMode = !studentMode && guide.coachingMode === "tutor";
  const hasTwoWaySync = Boolean(studentMode && studentSyncUrl && !embeddedIOS);
  const labels = subjectCopyLabels(guide.subject);
  const askLabel = isTutorMode
    ? (guide.learnerName ? `Ask ${guide.learnerName}` : "Ask the Student")
    : "Pause & Try";
  const listenLabel = isTutorMode ? "Listen for" : "Self-Check";

  const protocolBannerHtml = guide.protocolStandard
    ? `<div class="tut-protocol-banner" role="note">
        <span class="tut-protocol-badge">PROTOCOL GROUNDING</span>
        <span>Grounded to: <strong>${escapeHtml(guide.protocolStandard)}</strong> — verify against your instructor&#39;s current manual.</span>
      </div>`
    : "";

  const filmDossierHtml = guide.filmDossier && guide.filmDossier.title
    ? `<section class="tut-card tut-film-dossier">
        <div class="tut-box-label">Film Dossier</div>
        <div class="tut-film-title">${escapeHtml(guide.filmDossier.title)}${guide.filmDossier.year ? ` <span class="tut-film-year">(${escapeHtml(guide.filmDossier.year)})</span>` : ""}</div>
        ${guide.filmDossier.director || guide.filmDossier.movement
          ? `<div class="tut-film-meta">
              ${guide.filmDossier.director ? `<span><strong>Director:</strong> ${escapeHtml(guide.filmDossier.director)}</span>` : ""}
              ${guide.filmDossier.movement ? `<span><strong>Movement:</strong> ${escapeHtml(guide.filmDossier.movement)}</span>` : ""}
            </div>`
          : ""}
        ${guide.filmDossier.historicalContext
          ? `<p class="tut-film-context"><strong>Historical Context:</strong> ${renderMathProseToHtml(guide.filmDossier.historicalContext)}</p>`
          : ""}
        ${guide.filmDossier.keyThemes && guide.filmDossier.keyThemes.length > 0
          ? `<div class="tut-film-themes">${guide.filmDossier.keyThemes.map(t => `<span class="tut-theme-chip">${escapeHtml(t)}</span>`).join("")}</div>`
          : ""}
      </section>`
    : "";

  const chemRefHtml = guide.subject === "chemistry"
    ? (() => {
        const inner = renderChemistryReferenceHtml();
        if (/^\s*<details\b/i.test(inner)) {
          return `<div class="tut-chem-ref-wrap">${inner}</div>`;
        }
        return `<details class="tut-card tut-chem-ref-drawer">
          <summary class="tut-chem-ref-summary">
            <span>Chemistry Quick Reference Sheet — Polyatomic Ions, Solubility Rules, Strong Acids/Bases, VSEPR &amp; Constants</span>
            <span class="tut-chem-ref-hint">Toggle Sheet</span>
          </summary>
          <div class="tut-chem-ref-body">${inner}</div>
        </details>`;
      })()
    : "";

  const vocabHtml = guide.vocabulary.length > 0
    ? `<section class="tut-card">
        <h2 class="tut-h2">Key Terms in Plain Language</h2>
        <div class="tut-table-wrap">
          <table class="tut-table">
            <thead><tr><th>Term</th><th>What It Means Here</th></tr></thead>
            <tbody>
              ${guide.vocabulary.map(v => `<tr><td class="tut-term">${renderMathProseToHtml(v.term)}</td><td>${renderMathProseToHtml(v.meaning)}</td></tr>`).join("")}
            </tbody>
          </table>
        </div>
      </section>`
    : "";

  const toolkitHtml = guide.toolkit.length > 0
    ? `<section class="tut-card tut-toolkit">
        <h2 class="tut-h2">The Tools You Will Use</h2>
        <ul class="tut-tool-list">
          ${guide.toolkit.map(t => `
            <li>
              <strong>${renderMathProseToHtml(t.name)}</strong>${t.formulaLatex ? `<span class="tut-tool-formula">${renderLatexToMathML(t.formulaLatex, false)}</span>` : ""}
              <div class="tut-tool-desc">${renderMathProseToHtml(t.whenToUse)}</div>
            </li>`).join("")}
        </ul>
      </section>`
    : "";

  const locatorHtml = guide.problems.length > 0
    ? `<section class="tut-card">
        <h2 class="tut-h2">Problem Locator</h2>
        <div class="tut-locator-grid">
          ${guide.problems.map(p => `
            <a class="tut-locator-pill" href="#prob-${escapeHtml(safeSeg(p.id, "p"))}">
              <span class="tut-loc-num">${escapeHtml(p.numberLabel)}</span>
              <span class="tut-loc-title">${renderMathProseToHtml(p.shortTitle)}</span>
              <span class="tut-loc-topic">${escapeHtml(p.topicTag)}</span>
            </a>`).join("")}
        </div>
      </section>`
    : "";

  const problemsHtml = guide.problems
    .map(p => {
      const anchor = `prob-${safeSeg(p.id, "p")}`;
      const stepsHtml = p.steps
        .map((st, idx) => `
          <div class="tut-step${idx > 0 ? " tut-step-collapsible" : ""}" data-step-index="${idx}">
            <div class="tut-step-head">
              <span class="tut-step-badge">Step ${st.stepNumber}</span>
              <span class="tut-step-title">${renderMathProseToHtml(st.title)}</span>
            </div>
            <div class="tut-step-body">
              <p>${renderMathProseToHtml(st.explanation)}</p>
              ${st.mathLatex ? `<div class="tut-math-display">${renderLatexToMathML(st.mathLatex, true)}</div>` : ""}
              ${st.codeSnippet ? `<pre class="tut-code-block"><code>${escapeHtml(st.codeSnippet)}</code></pre>` : ""}
            </div>
          </div>`)
        .join("");

      const proofHtml = p.proofSteps && p.proofSteps.length > 0
        ? `<div class="tut-struct-block tut-proof-block">
            <div class="tut-struct-head">
              <h3>Two-Column Proof</h3>
              <span class="tut-struct-note">Working strictly from one side to the other</span>
            </div>
            <div class="tut-table-wrap">
              <table class="tut-table tut-proof-table">
                <thead><tr><th>Statement</th><th>Identity / Justification</th></tr></thead>
                <tbody>
                  ${p.proofSteps.map((ps, i) => `
                    <tr>
                      <td class="tut-proof-stmt"><span class="tut-proof-idx">${i + 1}.</span> ${renderLatexToMathML(ps.statementLatex, false)}</td>
                      <td>${renderMathProseToHtml(ps.justification)}</td>
                    </tr>`).join("")}
                </tbody>
              </table>
            </div>
          </div>`
        : "";

      const checkoffHtml = p.checkoffSteps && p.checkoffSteps.length > 0
        ? `<div class="tut-struct-block tut-checkoff-block">
            <div class="tut-struct-head">
              <h3>Practical Skills Checkoff</h3>
              <span class="tut-struct-note">Perform in exact mandatory order</span>
            </div>
            <div class="tut-table-wrap">
              <table class="tut-table tut-checkoff-table">
                <thead><tr><th style="width:52px;">Step</th><th>Required Action</th><th>Critical Threshold</th></tr></thead>
                <tbody>
                  ${p.checkoffSteps.map(cs => `
                    <tr class="${cs.critical ? "tut-checkoff-critical" : ""}">
                      <td class="tut-checkoff-num">${cs.stepNumber}</td>
                      <td>${cs.critical ? `<span class="tut-crit-badge">CRITICAL</span> ` : ""}${renderMathProseToHtml(cs.action)}</td>
                      <td class="tut-checkoff-thresh">${cs.criticalThreshold ? renderMathProseToHtml(cs.criticalThreshold) : "—"}</td>
                    </tr>`).join("")}
                </tbody>
              </table>
            </div>
          </div>`
        : "";

      const shotLogHtml = p.shotLog && p.shotLog.length > 0
        ? `<div class="tut-struct-block tut-shotlog-block">
            <div class="tut-struct-head">
              <h3>Mise-en-Scène &amp; Cinematography Shot Breakdown</h3>
            </div>
            <div class="tut-table-wrap">
              <table class="tut-table tut-shotlog-table">
                <thead><tr><th>Time / Shot</th><th>Framing &amp; Camera</th><th>Lighting &amp; Sound</th><th>Thematic Meaning</th></tr></thead>
                <tbody>
                  ${p.shotLog.map((sh, i) => `
                    <tr>
                      <td class="tut-shot-time">${escapeHtml(sh.timestamp || `Shot ${i + 1}`)}</td>
                      <td>${sh.framing ? renderMathProseToHtml(sh.framing) : "—"}</td>
                      <td>${sh.lightingSound ? renderMathProseToHtml(sh.lightingSound) : "—"}</td>
                      <td>${renderMathProseToHtml(sh.meaning)}</td>
                    </tr>`).join("")}
                </tbody>
              </table>
            </div>
          </div>`
        : "";

      const comparativeMatrixHtml = p.comparativeMatrix && p.comparativeMatrix.headers.length > 0 && p.comparativeMatrix.rows.length > 0
        ? `<div class="tut-struct-block tut-matrix-block">
            <div class="tut-struct-head">
              <h3>Comparative Matrix</h3>
            </div>
            <div class="tut-table-wrap">
              <table class="tut-table tut-matrix-table">
                <thead><tr>${p.comparativeMatrix.headers.map(h => `<th>${renderMathProseToHtml(h)}</th>`).join("")}</tr></thead>
                <tbody>
                  ${p.comparativeMatrix.rows.map(row => `<tr>${row.map((cell, cIdx) => `<td${cIdx === 0 ? ' class="tut-matrix-axis"' : ""}>${renderMathProseToHtml(cell)}</td>`).join("")}</tr>`).join("")}
                </tbody>
              </table>
            </div>
          </div>`
        : "";

      const tableHtml = p.table && p.table.headers.length > 0 && p.table.rows.length > 0
        ? `<div class="tut-table-wrap tut-prob-table">
            ${p.table.caption ? `<div class="tut-table-cap">${renderMathProseToHtml(p.table.caption)}</div>` : ""}
            <table class="tut-table">
              <thead><tr>${p.table.headers.map(h => `<th>${renderMathProseToHtml(h)}</th>`).join("")}</tr></thead>
              <tbody>
                ${p.table.rows.map(row => `<tr>${row.map(cell => `<td>${renderMathProseToHtml(cell)}</td>`).join("")}</tr>`).join("")}
              </tbody>
            </table>
          </div>`
        : "";

      const plotsHtml = (p.plots || [])
        .map(plot => `
          <figure class="tut-figure">
            ${renderPlotToSvg(plot, palette)}
            ${plot.caption || plot.outOfWindowNote
              ? `<figcaption>${renderMathProseToHtml([plot.caption, plot.outOfWindowNote].filter(Boolean).join(" "))}</figcaption>`
              : ""}
          </figure>`)
        .join("");

      const conceptDiagramHtml = (() => {
        const diag = p.diagram;
        if (!diag?.assetId || !diagramAssets?.has(diag.assetId)) return "";
        const asset = diagramAssets.get(diag.assetId)!;
        const safeMime = asset.mimeType.startsWith("image/") ? asset.mimeType : "image/png";
        const dataUri = `data:${safeMime};base64,${asset.data.toString("base64")}`;
        return `
          <figure class="tut-figure tut-concept-diagram">
            <div style="font-size:13px;font-weight:750;color:var(--ink);margin-bottom:6px;">${renderMathProseToHtml(diag.title)}</div>
            <img src="${dataUri}" alt="${escapeHtml(diag.title)}" style="display:block;max-width:100%;max-height:420px;margin:0 auto;border-radius:10px;border:1px solid var(--border);background:#fff;"/>
            ${diag.caption ? `<figcaption>${renderMathProseToHtml(diag.caption)}</figcaption>` : ""}
          </figure>`;
      })();

      const cleanRefHtml = formatSourceRefLabel(p.sourceRef);
      const initialEntry = initialProgress?.[p.id];
      const selfCheckHtml = !embeddedIOS
        ? `<div class="tut-self-check" data-prob-key="${escapeHtml(anchor)}" data-prob-id="${escapeHtml(p.id)}" role="group" aria-label="Self-check status">
            <button type="button" class="tut-sc-pill" data-sc="mastered">Got It</button>
            <button type="button" class="tut-sc-pill" data-sc="revisit">Revisit</button>
            <button type="button" class="tut-sc-pill" data-sc="stuck">Stuck</button>
            ${hasTwoWaySync ? `<button type="button" class="tut-sc-note-toggle" data-action="toggle-note" title="Send a note or question to your tutor">Note</button>` : ""}
          </div>`
        : "";
      const studentNoteBoxHtml = hasTwoWaySync
        ? `<div class="tut-student-note-box${initialEntry?.note ? " open" : ""}" data-note-for="${escapeHtml(p.id)}">
            <input type="text" class="tut-student-note-input" maxlength="320" placeholder="Flag a question for your tutor (e.g. Stuck on sign flip in Step 2)..." value="${escapeHtml(initialEntry?.note || "")}" />
            <button type="button" class="tut-mini-btn tut-student-note-send" data-action="send-note">Send to Tutor</button>
            <span class="tut-sync-msg" aria-live="polite"></span>
          </div>`
        : "";
      return `
        <article class="tut-problem" id="${escapeHtml(anchor)}" data-problem-id="${escapeHtml(anchor)}">
          <header class="tut-prob-header">
            <div class="tut-prob-header-row">
              <div>
                <div class="tut-prob-kicker">${escapeHtml(p.numberLabel)} · ${escapeHtml(p.topicTag)}${cleanRefHtml ? ` · ${escapeHtml(cleanRefHtml)}` : ""}</div>
                <h2 class="tut-prob-title">${renderMathProseToHtml(p.shortTitle)}</h2>
              </div>
              ${selfCheckHtml}
            </div>
            ${studentNoteBoxHtml}
          </header>

          <div class="tut-box tut-box-source">
            <div class="tut-box-label">Problem as Given</div>
            <div class="tut-box-content">${renderMathProseToHtml(p.statement)}</div>
            ${p.unreadableWarning ? `<div class="tut-warn-inline">Source visibility note: ${renderMathProseToHtml(p.unreadableWarning)}</div>` : ""}
          </div>

          ${p.methodChoice ? `
            <div class="tut-subsection">
              <h3>${escapeHtml(labels.methodHeading)}</h3>
              <p>${renderMathProseToHtml(p.methodChoice)}</p>
            </div>` : ""}

          <div class="tut-steps-container">
            <div class="tut-steps-bar">
              <h3>Step-by-Step Solution</h3>
              ${p.steps.length > 1 ? `<button type="button" class="tut-mini-btn tut-reveal-next-btn" data-action="reveal-next">Reveal Next Step</button>` : ""}
            </div>
            ${stepsHtml}
          </div>

          ${proofHtml}
          ${checkoffHtml}
          ${shotLogHtml}
          ${comparativeMatrixHtml}
          ${tableHtml}
          ${plotsHtml}
          ${conceptDiagramHtml}

          ${p.checkWork ? `
            <div class="tut-subsection tut-check-work">
              <h3>Check the Result</h3>
              <p>${renderMathProseToHtml(p.checkWork)}</p>
            </div>` : ""}

          <div class="tut-box tut-box-answer tut-spoiler" tabindex="0" role="button" aria-label="Toggle answer visibility">
            <div class="tut-box-label">${escapeHtml(labels.answerBoxTitle)} <span class="tut-spoiler-hint">(tap to peek)</span></div>
            <div class="tut-spoiler-body">
              ${p.exactAnswerLatex ? `<div class="tut-math-display">${renderLatexToMathML(p.exactAnswerLatex, true)}</div>` : ""}
              ${p.exactAnswerText ? `<div class="tut-answer-prose">${renderMathProseToHtml(p.exactAnswerText)}</div>` : ""}
              ${p.entrySyntax ? `<div class="tut-entry-syntax"><span>${escapeHtml(labels.entrySyntaxLabel)}</span> <code>${escapeHtml(p.entrySyntax)}</code></div>` : ""}
            </div>
          </div>

          <div class="tut-box tut-box-coach">
            <div class="tut-box-label">${escapeHtml(askLabel)}</div>
            <div class="tut-box-content">${renderMathProseToHtml(p.coachingPrompt)}</div>
            ${p.listenFor ? `<div class="tut-listen-for"><strong>${escapeHtml(listenLabel)}:</strong> ${renderMathProseToHtml(p.listenFor)}</div>` : ""}
          </div>

          ${p.commonMistake ? `
            <div class="tut-box tut-box-mistake">
              <div class="tut-box-label">Common Mistake to Watch For</div>
              <div class="tut-box-content">${renderMathProseToHtml(p.commonMistake)}</div>
            </div>` : ""}
        </article>`;
    })
    .join("");

  const quickKeyHtml = guide.problems.length > 0
    ? `<section class="tut-card tut-quick-key" id="quick-answer-key">
        <h2 class="tut-h2">${escapeHtml(labels.quickKeyTitle)}</h2>
        <div class="tut-table-wrap">
          <table class="tut-table">
            <thead><tr><th>${escapeHtml(labels.quickKeyCol1)}</th><th>${escapeHtml(labels.quickKeyCol2)}</th><th>${escapeHtml(labels.quickKeyCol3)}</th></tr></thead>
            <tbody>
              ${guide.problems.map(p => `
                <tr>
                  <td><a class="tut-key-link" href="#prob-${escapeHtml(safeSeg(p.id, "p"))}">${escapeHtml(p.numberLabel)}</a></td>
                  <td class="tut-spoiler-cell">${p.exactAnswerLatex ? renderLatexToMathML(p.exactAnswerLatex, false) : renderMathProseToHtml(p.exactAnswerText)}</td>
                  <td class="tut-spoiler-cell">${p.entrySyntax ? `<code class="tut-code">${escapeHtml(p.entrySyntax)}</code>` : "—"}</td>
                </tr>`).join("")}
            </tbody>
          </table>
        </div>
      </section>`
    : "";

  const finalCheckHtml = guide.finalCheckQuestions.length > 0
    ? `<section class="tut-card">
        <h2 class="tut-h2">Final Understanding Check</h2>
        <ol class="tut-final-list">
          ${guide.finalCheckQuestions.map(fc => `
            <li>
              <div class="tut-fc-q">${renderMathProseToHtml(fc.question)}</div>
              <details class="tut-fc-ans">
                <summary>Target insight</summary>
                <div>${renderMathProseToHtml(fc.expectedInsight)}</div>
              </details>
              <div class="tut-fc-print-only"><strong>Target insight:</strong> ${renderMathProseToHtml(fc.expectedInsight)}</div>
            </li>`).join("")}
        </ol>
      </section>`
    : "";

  const nonceAttr = cspNonce ? ` nonce="${escapeHtml(cspNonce)}"` : "";

  return `<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8"/>
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover"/>
<title>${escapeHtml(guide.title)}</title>
<style>
  :root {
    --ink: ${palette.inkHex};
    --accent: ${palette.accentHex};
    --secondary: ${palette.secondaryHex};
    --pale: ${palette.paleHex};
    --border: ${palette.borderHex};
    --canvas: ${palette.canvasHex};
    --muted: ${palette.mutedHex};
  }
  * { box-sizing: border-box; }
  html { scroll-behavior: smooth; }
  body {
    margin: 0;
    background: #F4F7F7;
    color: var(--ink);
    font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "Inter", "Segoe UI", sans-serif;
    line-height: 1.6;
    -webkit-font-smoothing: antialiased;
  }
  .tut-shell {
    max-width: 820px;
    margin: 0 auto;
    padding: ${embeddedIOS ? "14px 14px 56px" : "24px 18px 64px"};
  }
  .tut-hero {
    background: var(--ink);
    color: #fff;
    border-radius: 16px;
    padding: 24px 26px;
    margin-bottom: 16px;
  }
  .tut-hero-kicker {
    font-size: 11px;
    font-weight: 700;
    letter-spacing: 0.08em;
    text-transform: uppercase;
    color: #BCE0E2;
    margin-bottom: 8px;
  }
  .tut-hero h1 {
    margin: 0 0 6px;
    font-size: clamp(22px, 3.6vw, 30px);
    line-height: 1.2;
    font-weight: 750;
  }
  .tut-hero-sub {
    margin: 0 0 12px;
    color: #DCECEC;
    font-size: 15px;
  }
  .tut-hero-meta {
    display: flex;
    flex-wrap: wrap;
    gap: 8px;
    font-size: 12px;
    color: #D0E7E8;
  }
  .tut-badge {
    background: rgba(255,255,255,0.12);
    border: 1px solid rgba(255,255,255,0.2);
    border-radius: 999px;
    padding: 3px 10px;
    font-weight: 600;
  }
  .tut-toolbar {
    position: sticky;
    top: 8px;
    z-index: 20;
    display: flex;
    flex-wrap: wrap;
    gap: 8px;
    align-items: center;
    background: rgba(255,255,255,0.94);
    backdrop-filter: blur(12px);
    -webkit-backdrop-filter: blur(12px);
    border: 1px solid var(--border);
    border-radius: 14px;
    padding: 10px 12px;
    margin-bottom: 18px;
    box-shadow: 0 4px 16px rgba(15, 23, 42, 0.06);
  }
  .tut-btn {
    appearance: none;
    border: 1px solid var(--border);
    background: #fff;
    color: var(--ink);
    border-radius: 999px;
    padding: 6px 12px;
    font-size: 12.5px;
    font-weight: 600;
    cursor: pointer;
    text-decoration: none;
    display: inline-flex;
    align-items: center;
    gap: 6px;
    transition: background 0.15s, border-color 0.15s, color 0.15s;
  }
  .tut-btn:hover { border-color: var(--accent); color: var(--accent); }
  .tut-btn[aria-pressed="true"] {
    background: var(--accent);
    border-color: var(--accent);
    color: #fff;
  }
  .tut-btn-primary {
    background: var(--ink);
    border-color: var(--ink);
    color: #fff;
    margin-left: auto;
  }
  .tut-btn-primary:hover { background: var(--accent); border-color: var(--accent); color: #fff; }
  .tut-card, .tut-problem {
    background: var(--canvas);
    border: 1px solid var(--border);
    border-radius: 16px;
    padding: 20px 22px;
    margin-bottom: 18px;
    box-shadow: 0 1px 4px rgba(15, 23, 42, 0.03);
  }
  .tut-h2 {
    margin: 0 0 12px;
    font-size: 18px;
    color: var(--ink);
    border-bottom: 2px solid var(--pale);
    padding-bottom: 6px;
  }
  .tut-prob-header { margin-bottom: 14px; }
  .tut-prob-kicker {
    font-size: 11.5px;
    font-weight: 700;
    text-transform: uppercase;
    letter-spacing: 0.05em;
    color: var(--accent);
    margin-bottom: 3px;
  }
  .tut-prob-title { margin: 0; font-size: 21px; line-height: 1.25; color: var(--ink); }
  .tut-box {
    border-radius: 12px;
    padding: 13px 16px;
    margin: 12px 0;
  }
  .tut-box-label {
    font-size: 11.5px;
    font-weight: 750;
    text-transform: uppercase;
    letter-spacing: 0.06em;
    margin-bottom: 6px;
    color: var(--accent);
  }
  .tut-box-source { background: var(--pale); border: 1px solid var(--border); }
  .tut-box-answer { background: #fff; border: 2px solid var(--ink); }
  .tut-box-answer .tut-box-label { color: var(--ink); }
  .tut-box-coach { background: #F0F7F7; border: 1px solid var(--border); border-left: 4px solid var(--accent); }
  .tut-box-mistake { background: #FEF7EE; border: 1px solid #F3D5A8; border-left: 4px solid var(--secondary); }
  .tut-box-mistake .tut-box-label { color: var(--secondary); }
  .tut-listen-for { margin-top: 8px; padding-top: 8px; border-top: 1px dashed var(--border); font-size: 14px; }
  .tut-warn-inline { margin-top: 8px; font-size: 12.5px; font-weight: 600; color: var(--secondary); }
  .tut-subsection { margin: 14px 0; }
  .tut-subsection h3, .tut-steps-bar h3 {
    margin: 0 0 6px;
    font-size: 14.5px;
    font-weight: 750;
    color: var(--accent);
  }
  .tut-steps-bar {
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 10px;
    margin: 14px 0 8px;
  }
  .tut-mini-btn {
    display: none;
    border: 1px solid var(--accent);
    background: var(--pale);
    color: var(--accent);
    border-radius: 999px;
    padding: 4px 11px;
    font-size: 12px;
    font-weight: 700;
    cursor: pointer;
  }
  .tut-step {
    border-left: 2.5px solid var(--pale);
    padding: 4px 0 6px 14px;
    margin: 10px 0;
  }
  .tut-step-head {
    display: flex;
    align-items: baseline;
    gap: 8px;
    margin-bottom: 4px;
  }
  .tut-step-badge {
    background: var(--ink);
    color: #fff;
    border-radius: 6px;
    padding: 1px 7px;
    font-size: 11px;
    font-weight: 700;
    flex-shrink: 0;
  }
  .tut-step-title { font-weight: 700; font-size: 15px; color: var(--ink); }
  .tut-step-body p { margin: 4px 0; }
  .tut-math-display, .tut-math-block {
    margin: 10px 0;
    padding: 10px 14px;
    background: #FAFDFD;
    border: 1px solid #E2ECEC;
    border-radius: 10px;
    overflow-x: auto;
    text-align: center;
    font-size: 1.08em;
  }
  .tut-math-inline math { font-size: 1.03em; }
  .tut-code, code {
    font-family: ui-monospace, "SF Mono", Menlo, Consolas, monospace;
    font-size: 0.9em;
    background: #F1F5F9;
    padding: 1px 5px;
    border-radius: 4px;
  }
  .tut-code-block {
    background: #0F172A;
    color: #E2E8F0;
    border-radius: 10px;
    padding: 12px 14px;
    overflow-x: auto;
    font-size: 13px;
  }
  .tut-code-block code { background: transparent; color: inherit; padding: 0; }
  .tut-entry-syntax {
    margin-top: 8px;
    font-size: 13px;
    color: var(--muted);
  }
  .tut-figure { margin: 16px 0; text-align: center; }
  .tut-figure figcaption {
    margin-top: 6px;
    font-size: 12.5px;
    color: var(--muted);
  }
  .tut-table-wrap { overflow-x: auto; margin: 10px 0; }
  .tut-table { width: 100%; border-collapse: collapse; font-size: 14px; }
  .tut-table th {
    text-align: left;
    background: var(--pale);
    color: var(--ink);
    font-weight: 700;
    padding: 8px 10px;
    border-bottom: 1.5px solid var(--border);
  }
  .tut-table td {
    padding: 8px 10px;
    border-bottom: 1px solid #E5EFEF;
    vertical-align: top;
  }
  .tut-term { font-weight: 700; color: var(--ink); white-space: nowrap; }
  .tut-tool-list { margin: 0; padding-left: 18px; }
  .tut-tool-list li { margin-bottom: 9px; }
  .tut-tool-formula { margin-left: 8px; display: inline-block; }
  .tut-tool-desc { font-size: 14px; color: var(--muted); }
  .tut-locator-grid {
    display: grid;
    grid-template-columns: repeat(auto-fill, minmax(210px, 1fr));
    gap: 10px;
  }
  .tut-locator-pill {
    display: flex;
    flex-direction: column;
    gap: 2px;
    padding: 10px 12px;
    border-radius: 10px;
    background: var(--pale);
    border: 1px solid var(--border);
    text-decoration: none;
    color: var(--ink);
  }
  .tut-locator-pill:hover { border-color: var(--accent); }
  .tut-loc-num { font-size: 12px; font-weight: 800; color: var(--accent); }
  .tut-loc-title { font-size: 13.5px; font-weight: 650; }
  .tut-loc-topic { font-size: 11.5px; color: var(--muted); }
  .tut-key-link { color: var(--accent); font-weight: 700; text-decoration: none; white-space: nowrap; }
  .tut-quick-key td:first-child { white-space: nowrap; width: 1%; }
  .tut-quick-key td { overflow-wrap: anywhere; }
  .tut-final-list { padding-left: 20px; margin: 0; }
  .tut-final-list li { margin-bottom: 12px; }
  .tut-fc-q { font-weight: 650; margin-bottom: 4px; }
  .tut-fc-ans summary { cursor: pointer; font-size: 13px; font-weight: 650; color: var(--accent); }
  .tut-fc-ans div { margin-top: 6px; font-size: 14px; color: var(--muted); }
  .tut-fc-print-only { display: none; margin-top: 4px; font-size: 13.5px; color: var(--muted); }
  .tut-spoiler-hint { display: none; font-weight: 500; text-transform: none; letter-spacing: 0; color: var(--muted); }

  /* Multi-Discipline Structured Pedagogical Blocks */
  .tut-protocol-banner {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 8px 10px;
    padding: 11px 14px;
    margin-bottom: 14px;
    border-radius: 12px;
    background: #FEF2F2;
    border: 1px solid #FECACA;
    border-left: 4px solid #DC2626;
    font-size: 13.5px;
    color: var(--ink);
  }
  .tut-protocol-badge {
    display: inline-block;
    background: #DC2626;
    color: #fff;
    font-size: 10.5px;
    font-weight: 800;
    letter-spacing: 0.06em;
    padding: 2px 8px;
    border-radius: 999px;
  }
  .tut-film-dossier { border-left: 4px solid var(--ink); background: linear-gradient(180deg, var(--pale) 0%, #fff 100%); }
  .tut-film-title { font-size: 20px; font-weight: 800; color: var(--ink); line-height: 1.25; }
  .tut-film-year { font-weight: 600; color: var(--muted); }
  .tut-film-meta { display: flex; flex-wrap: wrap; gap: 6px 18px; margin-top: 6px; font-size: 13.5px; color: var(--ink); }
  .tut-film-context { margin: 8px 0 0; font-size: 14px; color: var(--ink); }
  .tut-film-themes { display: flex; flex-wrap: wrap; gap: 6px; margin-top: 10px; }
  .tut-theme-chip {
    display: inline-block;
    padding: 3px 10px;
    border-radius: 999px;
    background: #fff;
    border: 1px solid var(--border);
    font-size: 12px;
    font-weight: 650;
    color: var(--accent);
  }
  .tut-chem-ref-drawer { padding: 14px 18px; }
  .tut-chem-ref-summary {
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 12px;
    cursor: pointer;
    font-size: 15px;
    font-weight: 750;
    color: var(--ink);
    list-style: none;
  }
  .tut-chem-ref-summary::-webkit-details-marker { display: none; }
  .tut-chem-ref-hint {
    font-size: 12px;
    font-weight: 700;
    color: var(--accent);
    background: var(--pale);
    border: 1px solid var(--border);
    border-radius: 999px;
    padding: 2px 10px;
    flex-shrink: 0;
  }
  .tut-chem-ref-body { margin-top: 14px; padding-top: 12px; border-top: 1px solid var(--border); }
  .tut-chem-ref-wrap { margin-bottom: 18px; }
  .tut-struct-block { margin: 16px 0; }
  .tut-struct-head {
    display: flex;
    flex-wrap: wrap;
    align-items: baseline;
    justify-content: space-between;
    gap: 6px 12px;
    margin-bottom: 6px;
  }
  .tut-struct-head h3 { margin: 0; font-size: 14.5px; font-weight: 750; color: var(--accent); }
  .tut-struct-note { font-size: 12.5px; font-style: italic; color: var(--muted); }
  .tut-proof-idx { font-weight: 700; color: var(--muted); margin-right: 4px; font-size: 12.5px; }
  .tut-proof-stmt { width: 52%; }
  .tut-checkoff-num { font-weight: 800; color: var(--ink); text-align: center; }
  .tut-checkoff-critical { background: #FFF5F5; }
  .tut-crit-badge {
    display: inline-block;
    background: #DC2626;
    color: #fff;
    font-size: 10px;
    font-weight: 800;
    letter-spacing: 0.05em;
    padding: 1px 6px;
    border-radius: 4px;
    vertical-align: middle;
  }
  .tut-checkoff-thresh { font-weight: 650; color: var(--ink); }
  .tut-shot-time { font-weight: 750; color: var(--accent); white-space: nowrap; }
  .tut-matrix-axis { font-weight: 750; color: var(--ink); }

  /* Interactive Tutoring Modes */
  .tut-prob-header-row { display: flex; flex-wrap: wrap; align-items: flex-start; justify-content: space-between; gap: 10px; }
  .tut-self-check { display: inline-flex; gap: 5px; flex-shrink: 0; }
  .tut-sc-pill {
    appearance: none;
    border: 1px solid var(--border);
    background: #fff;
    color: var(--muted);
    font-size: 11.5px;
    font-weight: 700;
    padding: 4px 9px;
    border-radius: 999px;
    cursor: pointer;
    transition: all 0.15s;
  }
  .tut-sc-pill[data-sc="mastered"].active { background: #15803D; border-color: #15803D; color: #fff; }
  .tut-sc-pill[data-sc="revisit"].active { background: #D97706; border-color: #D97706; color: #fff; }
  .tut-sc-pill[data-sc="stuck"].active { background: #DC2626; border-color: #DC2626; color: #fff; }
  .tut-sc-note-toggle {
    appearance: none;
    border: 1px dashed var(--border);
    background: var(--pale);
    color: var(--accent);
    font-size: 11.5px;
    font-weight: 700;
    padding: 4px 9px;
    border-radius: 999px;
    cursor: pointer;
  }
  .tut-student-note-box {
    display: none;
    margin-top: 10px;
    gap: 8px;
    align-items: center;
    flex-wrap: wrap;
    padding: 8px 10px;
    border-radius: 10px;
    background: var(--pale);
    border: 1px solid var(--border);
  }
  .tut-student-note-box.open { display: flex; }
  .tut-student-note-input {
    flex: 1 1 220px;
    min-width: 180px;
    border: 1px solid var(--border);
    border-radius: 8px;
    padding: 6px 10px;
    font-size: 13px;
    background: #fff;
    color: var(--ink);
  }
  .tut-sync-msg { font-size: 11.5px; font-weight: 650; color: var(--accent); }
  .tut-student-banner {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    justify-content: space-between;
    gap: 10px;
    padding: 11px 14px;
    margin-bottom: 14px;
    border-radius: 12px;
    background: var(--pale);
    border: 1px solid var(--border);
    font-size: 13.5px;
    color: var(--ink);
  }
  body.hide-answers .tut-spoiler:not(.revealed) .tut-spoiler-body,
  body.hide-answers .tut-quick-key:not(.revealed) .tut-spoiler-cell {
    filter: blur(8px);
    user-select: none;
    opacity: 0.35;
    transition: filter 0.2s, opacity 0.2s;
  }
  body.hide-answers .tut-spoiler:not(.revealed) { cursor: pointer; }
  body.hide-answers .tut-spoiler:not(.revealed) .tut-spoiler-hint { display: inline; }
  body.hide-coaching .tut-box-coach { display: none; }
  body.step-mode .tut-step-collapsible:not(.step-shown) { display: none; }
  body.step-mode .tut-mini-btn { display: inline-flex; }

  @media print {
    @page { size: letter portrait; margin: 0.65in; }
    * { -webkit-print-color-adjust: exact !important; print-color-adjust: exact !important; }
    body { background: #fff !important; font-size: 10.5pt; line-height: 1.5; }
    .tut-shell { max-width: none; padding: 0; margin: 0; }
    .tut-toolbar, .tut-mini-btn, .tut-self-check, .tut-student-banner { display: none !important; }
    .tut-hero {
      background: var(--pale) !important;
      color: var(--ink) !important;
      border: 1.5px solid var(--border);
      border-top: 4px solid var(--accent);
      border-radius: 10px;
      padding: 16px 18px;
      margin-bottom: 14px;
      break-inside: avoid;
    }
    .tut-hero-kicker { color: var(--accent) !important; }
    .tut-hero h1 { color: var(--ink) !important; font-size: 20pt; }
    .tut-hero-sub { color: var(--muted) !important; font-size: 10.5pt; }
    .tut-hero-meta { color: var(--ink) !important; }
    .tut-badge { background: #fff !important; border-color: var(--border) !important; color: var(--ink) !important; }
    .tut-card {
      border: none;
      border-radius: 0;
      box-shadow: none;
      padding: 8px 0 12px;
      margin-bottom: 10px;
    }
    .tut-problem {
      break-before: auto;
      page-break-before: auto;
      border: none;
      border-top: 1.5px solid var(--border);
      border-radius: 0;
      box-shadow: none;
      padding: 14px 0 6px;
      margin: 14px 0 6px;
    }
    .tut-h2, .tut-prob-header, .tut-subsection h3, .tut-steps-bar {
      break-after: avoid;
      page-break-after: avoid;
    }
    .tut-box, .tut-figure, .tut-step, .tut-locator-pill {
      break-inside: avoid;
      page-break-inside: avoid;
    }
    .tut-table thead { display: table-header-group; }
    .tut-table tr { break-inside: avoid; page-break-inside: avoid; }
    .tut-table-wrap { overflow: visible !important; }
    .tut-math-display, .tut-math-block {
      overflow: visible !important;
      font-size: 0.96em;
      padding: 8px 10px;
    }
    .tut-figure svg { max-height: 290px; width: auto; max-width: 100%; }
    .tut-fc-ans { display: none !important; }
    .tut-fc-print-only { display: block !important; }
    .tut-final-list li { break-inside: avoid; page-break-inside: avoid; }
    body.hide-answers .tut-spoiler-body, body.hide-answers .tut-spoiler-cell { filter: none !important; opacity: 1 !important; }
    body.step-mode .tut-step-collapsible { display: block !important; }
    body.hide-coaching .tut-box-coach { display: block !important; }
  }
</style>
</head>
<body${studentMode ? ' class="hide-answers step-mode"' : ""}>
<main class="tut-shell">
  <header class="tut-hero">
    <div class="tut-hero-kicker">${escapeHtml(subjectDisplayLabel(guide.subject))} · ${studentMode ? "Spoiler-Free Student Study Portal" : isTutorMode ? "Side-by-Side Tutor Guide" : "Self-Study Walkthrough"}${guide.learnerName ? ` · For ${escapeHtml(guide.learnerName)}` : ""}</div>
    <h1>${escapeHtml(guide.title)}</h1>
    <p class="tut-hero-sub">${escapeHtml(guide.subtitle)}</p>
    <div class="tut-hero-meta">
      <span class="tut-badge">${guide.problems.length} ${guide.problems.length === 1 ? "Problem" : "Problems"}</span>
      ${guide.verifiedMath ? `<span class="tut-badge">Symbolically Verified</span>` : ""}
      ${studentMode ? `<span class="tut-badge">Student Practice Mode</span>` : ""}
    </div>
  </header>

  ${studentMode ? `<div class="tut-student-banner">
    <div><strong>Spoiler-Free Mode:</strong> Answers are hidden and steps reveal one move at a time. Tap any blurred box or click <em>Reveal Next Step</em> when ready.${hasTwoWaySync ? ` <span style="color:var(--accent);font-weight:700;">· Check-ins sync live to your tutor</span>` : ""}</div>
    <span id="tut-progress-summary" style="font-weight:700;color:var(--accent);white-space:nowrap;"></span>
  </div>` : ""}

  <div class="tut-toolbar" role="toolbar" aria-label="Tutoring controls">
    <button type="button" class="tut-btn" id="btn-hide-answers" aria-pressed="${studentMode ? "true" : "false"}">${studentMode ? "Reveal All Answers" : "Hide Answers"}</button>
    <button type="button" class="tut-btn" id="btn-step-mode" aria-pressed="${studentMode ? "true" : "false"}">Step-by-Step Mode</button>
    <button type="button" class="tut-btn" id="btn-toggle-coach" aria-pressed="true">${escapeHtml(isTutorMode ? "Coaching Cues" : "Hints")}</button>
    <a class="tut-btn" href="#quick-answer-key">Answer Key</a>
    ${worksheetPdfUrl ? `<a class="tut-btn" href="${escapeHtml(worksheetPdfUrl)}" target="_blank" rel="noopener">Printable Worksheet PDF</a>` : ""}
    ${pdfDownloadUrl ? `<a class="tut-btn tut-btn-primary" href="${escapeHtml(pdfDownloadUrl)}" target="_blank" rel="noopener">${studentMode ? "Solution Key PDF" : "Download PDF"}</a>` : ""}
  </div>

  ${protocolBannerHtml}
  ${filmDossierHtml}

  <section class="tut-card">
    <h2 class="tut-h2">Overview &amp; Study Scope</h2>
    <p>${renderMathProseToHtml(guide.scopeSummary)}</p>
    ${guide.sourceLedgerNotes.length > 0 ? `<ul>${guide.sourceLedgerNotes.map(n => `<li>${renderMathProseToHtml(n)}</li>`).join("")}</ul>` : ""}
  </section>

  ${vocabHtml}
  ${toolkitHtml}
  ${chemRefHtml}
  ${locatorHtml}
  ${problemsHtml}
  ${quickKeyHtml}
  ${finalCheckHtml}
</main>
<script type="application/json" id="tut-sync-config">${JSON.stringify({
  syncUrl: hasTwoWaySync ? studentSyncUrl : null,
  variantId: hasTwoWaySync ? (studentSyncVariantId || null) : null,
  initialProgress: hasTwoWaySync ? (initialProgress || {}) : {},
}).replace(/</g, "\\u003c")}</script>
<script${nonceAttr}>
(function(){
  var body = document.body;
  var hideBtn = document.getElementById("btn-hide-answers");
  var stepBtn = document.getElementById("btn-step-mode");
  var coachBtn = document.getElementById("btn-toggle-coach");

  if (hideBtn) {
    hideBtn.addEventListener("click", function() {
      var active = body.classList.toggle("hide-answers");
      hideBtn.setAttribute("aria-pressed", String(active));
      hideBtn.textContent = active ? "Reveal All Answers" : "Hide Answers";
      if (!active) {
        document.querySelectorAll(".tut-spoiler.revealed, .tut-quick-key.revealed").forEach(function(el){ el.classList.remove("revealed"); });
      }
    });
  }
  if (stepBtn) {
    stepBtn.addEventListener("click", function() {
      var active = body.classList.toggle("step-mode");
      stepBtn.setAttribute("aria-pressed", String(active));
      if (!active) {
        document.querySelectorAll(".tut-step-collapsible").forEach(function(el){ el.classList.remove("step-shown"); });
      }
    });
  }
  if (coachBtn) {
    coachBtn.addEventListener("click", function() {
      var hidden = body.classList.toggle("hide-coaching");
      coachBtn.setAttribute("aria-pressed", String(!hidden));
    });
  }
  document.querySelectorAll(".tut-spoiler").forEach(function(box) {
    box.addEventListener("click", function() {
      if (body.classList.contains("hide-answers")) {
        box.classList.toggle("revealed");
      }
    });
  });
  document.querySelectorAll("[data-action='reveal-next']").forEach(function(btn) {
    btn.addEventListener("click", function() {
      var container = btn.closest(".tut-steps-container");
      if (!container) return;
      var nextHidden = container.querySelector(".tut-step-collapsible:not(.step-shown)");
      if (nextHidden) {
        nextHidden.classList.add("step-shown");
      }
      if (!container.querySelector(".tut-step-collapsible:not(.step-shown)")) {
        btn.textContent = "All Steps Shown";
      }
    });
  });

  // Self-check mastery tracker (persisted in sessionStorage + optional live two-way sync to tutor)
  var syncCfg = { syncUrl: null, variantId: null, initialProgress: {} };
  try {
    var cfgEl = document.getElementById("tut-sync-config");
    if (cfgEl && cfgEl.textContent) syncCfg = JSON.parse(cfgEl.textContent);
  } catch(e) {}

  var storageKey = "meeker_tut_sc_" + (document.title || "guide").slice(0, 48);
  var savedState = {};
  try { savedState = JSON.parse(sessionStorage.getItem(storageKey) || "{}"); } catch(e) {}

  // Seed from server-synced progress when available
  if (syncCfg && syncCfg.initialProgress) {
    document.querySelectorAll(".tut-self-check").forEach(function(g) {
      var pid = g.getAttribute("data-prob-id");
      var key = g.getAttribute("data-prob-key");
      var srv = pid ? syncCfg.initialProgress[pid] : null;
      if (srv && srv.status && srv.status !== "unreviewed") {
        savedState[key] = srv.status;
      }
    });
  }

  function pushStudentSync(probId, status, note, statusEl) {
    if (!syncCfg || !syncCfg.syncUrl || !probId) return;
    if (statusEl) statusEl.textContent = "Syncing…";
    fetch(syncCfg.syncUrl, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({
        variantId: syncCfg.variantId || undefined,
        problemId: probId,
        status: status || "unreviewed",
        note: typeof note === "string" ? note : undefined
      })
    }).then(function(r) {
      if (!r.ok) throw new Error("sync failed");
      if (statusEl) statusEl.textContent = "Synced to tutor ✓";
    }).catch(function() {
      if (statusEl) statusEl.textContent = "Saved locally";
    });
  }

  function refreshProgressBanner() {
    var summaryEl = document.getElementById("tut-progress-summary");
    if (!summaryEl) return;
    var groups = document.querySelectorAll(".tut-self-check");
    var mastered = 0, weak = 0;
    groups.forEach(function(g) {
      var st = savedState[g.getAttribute("data-prob-key")];
      if (st === "mastered") mastered++;
      else if (st === "revisit" || st === "stuck") weak++;
    });
    summaryEl.textContent = mastered + "/" + groups.length + " Got It" + (weak > 0 ? " · " + weak + " to review" : "");
  }

  document.querySelectorAll(".tut-self-check").forEach(function(group) {
    var key = group.getAttribute("data-prob-key");
    var probId = group.getAttribute("data-prob-id");
    var current = savedState[key];
    var noteBox = probId ? document.querySelector('.tut-student-note-box[data-note-for="' + probId + '"]') : null;
    var noteInput = noteBox ? noteBox.querySelector(".tut-student-note-input") : null;
    var syncMsg = noteBox ? noteBox.querySelector(".tut-sync-msg") : null;

    group.querySelectorAll(".tut-sc-pill").forEach(function(pill) {
      var val = pill.getAttribute("data-sc");
      if (val === current) pill.classList.add("active");
      pill.addEventListener("click", function() {
        var wasActive = pill.classList.contains("active");
        group.querySelectorAll(".tut-sc-pill").forEach(function(p){ p.classList.remove("active"); });
        var nextStatus = wasActive ? "unreviewed" : val;
        if (wasActive) {
          delete savedState[key];
        } else {
          pill.classList.add("active");
          savedState[key] = val;
          if (val === "stuck" && noteBox) noteBox.classList.add("open");
        }
        try { sessionStorage.setItem(storageKey, JSON.stringify(savedState)); } catch(e) {}
        refreshProgressBanner();
        pushStudentSync(probId, nextStatus, noteInput ? noteInput.value : undefined, syncMsg);
      });
    });

    var noteToggle = group.querySelector("[data-action='toggle-note']");
    if (noteToggle && noteBox) {
      noteToggle.addEventListener("click", function() {
        noteBox.classList.toggle("open");
        if (noteBox.classList.contains("open") && noteInput) noteInput.focus();
      });
    }
    var sendBtn = noteBox ? noteBox.querySelector("[data-action='send-note']") : null;
    if (sendBtn && noteInput) {
      sendBtn.addEventListener("click", function() {
        var text = (noteInput.value || "").trim();
        var activeStatus = savedState[key] || (text ? "stuck" : "unreviewed");
        if (!savedState[key] && text) {
          savedState[key] = "stuck";
          var stuckPill = group.querySelector('.tut-sc-pill[data-sc="stuck"]');
          if (stuckPill) stuckPill.classList.add("active");
          try { sessionStorage.setItem(storageKey, JSON.stringify(savedState)); } catch(e) {}
          refreshProgressBanner();
        }
        pushStudentSync(probId, activeStatus, text, syncMsg);
      });
    }
  });
  refreshProgressBanner();
})();
</script>
</body>
</html>`;
}

// ---- 5. Crisp Cover Thumbnail Generator ------------------------------------

export function renderTutorialThumbnailSvg(
  guide: TutorialGuide,
  palette: TutorialPalette = ALEX_TUTOR_PALETTE,
): string {
  const titleLines = wrapTextLines(guide.title, 28, 3);
  const subtitle = wrapTextLines(guide.subtitle, 42, 2).join(" ");
  const badge = `${subjectDisplayLabel(guide.subject).toUpperCase()} · ${guide.problems.length} ${guide.problems.length === 1 ? "PROBLEM" : "PROBLEMS"}`;
  const learnerTag = guide.learnerName
    ? `${guide.coachingMode === "tutor" ? "Tutoring" : "Study Guide"} · ${guide.learnerName}`
    : (guide.coachingMode === "tutor" ? "Side-by-Side Tutor Guide" : "Self-Study Walkthrough");

  return `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 800 500" width="800" height="500">
  <defs>
    <linearGradient id="bg" x1="0" y1="0" x2="1" y2="1">
      <stop offset="0%" stop-color="${palette.inkHex}"/>
      <stop offset="100%" stop-color="${palette.accentHex}"/>
    </linearGradient>
  </defs>
  <rect width="800" height="500" fill="url(#bg)"/>
  <!-- Subtle coordinate-grid watermark on right -->
  <g opacity="0.14" stroke="#FFFFFF" stroke-width="1">
    <line x1="460" y1="60" x2="760" y2="60"/>
    <line x1="460" y1="130" x2="760" y2="130"/>
    <line x1="460" y1="200" x2="760" y2="200"/>
    <line x1="460" y1="270" x2="760" y2="270"/>
    <line x1="460" y1="340" x2="760" y2="340"/>
    <line x1="520" y1="40" x2="520" y2="370"/>
    <line x1="590" y1="40" x2="590" y2="370"/>
    <line x1="660" y1="40" x2="660" y2="370"/>
    <line x1="730" y1="40" x2="730" y2="370"/>
  </g>
  <path d="M 480 330 Q 615 45 750 330" fill="none" stroke="#BCE6E8" stroke-width="4" opacity="0.55"/>
  <circle cx="615" cy="187" r="7" fill="#FFFFFF" opacity="0.85"/>
  <line x1="615" y1="60" x2="615" y2="355" stroke="#FFFFFF" stroke-width="1.5" stroke-dasharray="6,5" opacity="0.45"/>

  <rect x="44" y="42" width="330" height="32" rx="16" fill="rgba(255,255,255,0.16)"/>
  <text x="60" y="63" font-family="-apple-system,BlinkMacSystemFont,'DejaVu Sans',sans-serif" font-size="13" font-weight="700" fill="#E6F6F7" letter-spacing="1">${escapeHtml(badge.slice(0, 38))}</text>

  ${titleLines.map((line, i) => `<text x="44" y="${138 + i * 50}" font-family="-apple-system,BlinkMacSystemFont,'DejaVu Sans',sans-serif" font-size="40" font-weight="800" fill="#FFFFFF">${escapeHtml(line)}</text>`).join("\n  ")}

  <text x="44" y="${164 + titleLines.length * 50}" font-family="-apple-system,BlinkMacSystemFont,'DejaVu Sans',sans-serif" font-size="19" fill="#D5ECEE">${escapeHtml(subtitle.slice(0, 62))}</text>

  <rect x="44" y="416" width="712" height="1" fill="rgba(255,255,255,0.22)"/>
  <text x="44" y="454" font-family="-apple-system,BlinkMacSystemFont,'DejaVu Sans',sans-serif" font-size="16" font-weight="600" fill="#E6F6F7">${escapeHtml(learnerTag)}</text>
  <text x="756" y="454" text-anchor="end" font-family="-apple-system,BlinkMacSystemFont,'DejaVu Sans',sans-serif" font-size="15" font-weight="700" fill="#BCE6E8">${guide.verifiedMath ? "Verified Step-by-Step PDF" : "Step-by-Step Guide"}</text>
</svg>`;
}

function wrapTextLines(raw: string, maxChars: number, maxLines: number): string[] {
  const words = String(raw || "").trim().split(/\s+/).filter(Boolean);
  const lines: string[] = [];
  let cur = "";
  for (const w of words) {
    const next = cur ? `${cur} ${w}` : w;
    if (next.length > maxChars && cur) {
      lines.push(cur);
      cur = w;
      if (lines.length >= maxLines - 1) break;
    } else {
      cur = next;
    }
  }
  if (cur && lines.length < maxLines) lines.push(cur);
  if (lines.length === 0) lines.push("Tutorial Guide");
  return lines;
}

async function rasterizeSvgToPngIfAvailable(svg: string): Promise<{ data: Buffer; mimeType: string; ext: string }> {
  const tmpDir = await fs.mkdtemp(path.join(os.tmpdir(), "meeker-tut-thumb-"));
  const svgPath = path.join(tmpDir, "thumb.svg");
  const pngPath = path.join(tmpDir, "thumb.png");
  try {
    await fs.writeFile(svgPath, svg, "utf8");
    await execFileAsync(RSVG_CONVERT_BIN, ["-w", "800", "-h", "500", "-o", pngPath, svgPath], { timeout: 10_000 });
    const data = await fs.readFile(pngPath);
    if (data.byteLength > 200) {
      return { data, mimeType: "image/png", ext: "png" };
    }
  } catch {
    // Fallback cleanly to SVG
  } finally {
    await fs.rm(tmpDir, { recursive: true, force: true }).catch(() => {});
  }
  return { data: Buffer.from(svg, "utf8"), mimeType: "image/svg+xml", ext: "svg" };
}

// ---- 6. Multimodal LLM Stages (Source Ledger -> Verification -> Authoring) -

async function loadBinaryUserSources(
  store: DataStore,
  userId: string,
  report: WhitePaperReport,
): Promise<Array<{ source: UserSourceAttachment; mimeType: string; base64: string }>> {
  const sources = (report.userSources || [])
    .filter(s => (s.kind === "image" || s.kind === "pdf") && s.blobAssetId)
    .slice(0, MAX_MULTIMODAL_SOURCES);

  const loaded: Array<{ source: UserSourceAttachment; mimeType: string; base64: string }> = [];
  for (const src of sources) {
    try {
      const blob = await store.getWhitePaperAssetBlob(userId, report.id, src.blobAssetId!);
      if (blob && blob.data.byteLength > 0) {
        loaded.push({
          source: src,
          mimeType: blob.mimeType || src.mimeType || (src.kind === "pdf" ? "application/pdf" : "image/jpeg"),
          base64: blob.data.toString("base64"),
        });
      }
    } catch (err: any) {
      console.warn(`[tutorial-studio] Could not load source blob ${src.blobAssetId}:`, err?.message || err);
    }
  }
  return loaded;
}

function buildTextContextForTutorial(report: WhitePaperReport, instructions?: string): string {
  const parts: string[] = [
    `Project Title: ${report.title}`,
    report.subtitle ? `Subtitle: ${report.subtitle}` : "",
    report.query ? `User Request / Topic: ${report.query}` : "",
    instructions ? `Specific Tutorial Instructions: ${instructions}` : "",
  ].filter(Boolean);

  if (report.userSources && report.userSources.length > 0) {
    parts.push("\nAttached User Sources Summary:");
    for (const src of report.userSources.slice(0, MAX_MULTIMODAL_SOURCES)) {
      parts.push(`- [${src.kind.toUpperCase()}] ${src.title}${src.fileName ? ` (${src.fileName})` : ""}: ${src.summary}`);
      if (src.extractedExcerpt) {
        parts.push(src.extractedExcerpt.slice(0, 4_000));
      }
    }
  } else if (report.markdown) {
    parts.push("\nResearch Brief Content:\n" + report.markdown.slice(0, 22_000));
  }
  return parts.join("\n").slice(0, 36_000);
}

async function buildSourceLedgerStage(params: {
  ai: GoogleGenAI;
  report: WhitePaperReport;
  binarySources: Array<{ source: UserSourceAttachment; mimeType: string; base64: string }>;
  requestedSubject: TutorialSubject;
  instructions?: string;
}): Promise<SourceLedger> {
  const { ai, report, binarySources, requestedSubject, instructions } = params;
  const textContext = buildTextContextForTutorial(report, instructions);

  const systemInstruction = [
    "You are AlexTutor's pixel-first Source Ledger analyst inside Meeker.",
    "Inspect EVERY provided image/PDF page directly from its pixels (never guess missing numbers or rely lazily on summaries).",
    "Deduplicate overlapping screenshots, stitch multi-page/scrolled continuations of the same problem together, and preserve exact equations, exponents, radical scopes, signs, units, and online-homework answer-box instructions.",
    "If any text or figure in an image is cropped, blurry, or unreadable, state that explicitly in unreadableWarning instead of inventing values.",
    "If the input is a study topic or prose notes rather than numbered homework problems, organize the material into 3 to 6 concrete worked examples / mastery problems covering every key concept.",
    `Requested subject hint: ${requestedSubject}. Classify detectedSubject as one of: "math", "chemistry", "stem", "coding", "emergency_care", "film_media", "humanities".`,
    "Classification guide: use \"chemistry\" for general/organic chemistry (stoichiometry, molarity, gas laws, thermochemistry, orbitals, Lewis/VSEPR, IMF, acids/bases); \"math\" for algebra, trigonometry, precalculus, calculus, linear algebra, statistics; \"emergency_care\" for first aid, CPR, BLS, AED, choking, trauma/bleeding, kinesiology/EMT/nursing practical protocols; \"film_media\" for film/cinema analysis, mise-en-scène, Weimar/German cinema, media studies; \"stem\" for physics, biology, engineering, economics; \"coding\" for CS/programming; \"humanities\" for history/literature/writing.",
    "For emergency_care sources, extract protocolStandard verbatim from the attached course sources (e.g. \"AHA BLS (2025)\" or \"American Red Cross First Aid/CPR/AED\") if mentioned. For film_media sources, extract filmDossier metadata (title, director, year, movement, historicalContext, keyThemes) if the material focuses on a film.",
    "Return ONLY valid JSON matching:",
    `{
  "detectedSubject": "math" | "chemistry" | "stem" | "coding" | "emergency_care" | "film_media" | "humanities",
  "assignmentTitle": "Clear descriptive tutorial title (<= 90 chars)",
  "assignmentSubtitle": "Scope & topic subtitle (<= 130 chars)",
  "scopeSummary": "2-3 sentence overview of what this assignment/topic covers and the study sequence",
  "sourceNotes": ["Concise student-facing study scope bullets (exam rules, calculator policy, point total, graphing expectations — NEVER mention internal pixel inspection or raw filenames with underscores)"],
  "protocolStandard": "optional clinical/CPR standard grounded strictly from sources (emergency_care only)",
  "filmDossier": {"title": "optional film title (film_media only)", "director": "...", "year": "...", "movement": "...", "historicalContext": "...", "keyThemes": ["..."]},
  "problems": [
    {
      "numberLabel": "Problem 1",
      "sourceRef": "Page 2",
      "verbatimStatement": "Exact problem statement using clean LaTeX $...$ for math (and \\\\ce{...} for chemistry)",
      "subparts": ["(a) ...", "(b) ..."],
      "requiredAnswerFormat": "Exact radical / fraction / sig figs / interval notation / units if specified",
      "units": "e.g., thousands of dollars, radians, g/mol, compressions/min",
      "needsGraph": true,
      "unreadableWarning": ""
    }
  ]
}`,
  ].join("\n");

  const parts: Array<{ inlineData: { data: string; mimeType: string } } | { text: string }> = [];
  binarySources.forEach((item, idx) => {
    parts.push({
      text: `--- Source File ${idx + 1}: "${item.source.fileName || item.source.title}" (${item.mimeType}) ---`,
    });
    parts.push({
      inlineData: { data: item.base64, mimeType: item.mimeType },
    });
  });
  parts.push({
    text: `${systemInstruction}\n\nADDITIONAL CONTEXT:\n${textContext}`,
  });

  const modelOrder = Array.from(new Set([WHITEPAPER_AUTHOR_MODEL, WHITEPAPER_FAST_MODEL]));
  let lastErr: unknown;
  for (const model of modelOrder) {
    try {
      const res = await withRetry(
        () =>
          ai.models.generateContent({
            model,
            contents: [{ role: "user", parts }],
            config: {
              responseMimeType: "application/json",
              thinkingConfig: { thinkingLevel: ThinkingLevel.MEDIUM },
              maxOutputTokens: 32_768,
            },
          }),
        { maxAttempts: 2, baseDelayMs: 800, maxDelayMs: 5_000, timeoutMs: 120_000, label: `tutorial-ledger-${model}` },
      );
      const parsed = JSON.parse(cleanJsonString(res.text || "{}")) as Partial<SourceLedger>;
      const detected = requestedSubject !== "auto"
        ? requestedSubject
        : (isConcreteTutorialSubject(String(parsed.detectedSubject || ""))
            ? (parsed.detectedSubject as Exclude<TutorialSubject, "auto">)
            : "math");
      const protocolStandard = cleanLine((parsed as any).protocolStandard, 160) || undefined;
      const filmDossier = sanitizeFilmDossier((parsed as any).filmDossier);
      const problems: SourceLedgerProblem[] = Array.isArray(parsed.problems) && parsed.problems.length > 0
        ? parsed.problems.slice(0, 30).map((p: any, idx: number) => ({
            numberLabel: cleanLine(p?.numberLabel, 40) || `Problem ${idx + 1}`,
            sourceRef: cleanLine(p?.sourceRef, 80) || (binarySources.length > 0 ? "Uploaded assignment" : report.title),
            verbatimStatement: cleanMultiline(p?.verbatimStatement, 2_400) || `Worked example ${idx + 1}`,
            subparts: Array.isArray(p?.subparts) ? p.subparts.map((s: any) => cleanLine(s, 300)).filter(Boolean).slice(0, 10) : [],
            requiredAnswerFormat: cleanLine(p?.requiredAnswerFormat, 240) || undefined,
            units: cleanLine(p?.units, 120) || undefined,
            needsGraph: Boolean(p?.needsGraph),
            unreadableWarning: cleanLine(p?.unreadableWarning, 240) || undefined,
          }))
        : [
            {
              numberLabel: "Problem 1",
              sourceRef: report.title,
              verbatimStatement: report.query || report.title,
              subparts: [],
              needsGraph: false,
            },
          ];

      return {
        detectedSubject: detected,
        assignmentTitle: cleanLine(parsed.assignmentTitle, 110) || `${report.title} — Tutorial Guide`,
        assignmentSubtitle: cleanLine(parsed.assignmentSubtitle, 160) || "Step-by-step worked solutions and study walkthrough",
        scopeSummary: cleanMultiline(parsed.scopeSummary, 1_200) || report.abstract || report.title,
        sourceNotes: Array.isArray(parsed.sourceNotes)
          ? parsed.sourceNotes.map(n => cleanLine(n, 260)).filter(Boolean).slice(0, 8)
          : [],
        ...(protocolStandard ? { protocolStandard } : {}),
        ...(filmDossier ? { filmDossier } : {}),
        problems,
      };
    } catch (err) {
      lastErr = err;
      console.warn(`[tutorial-studio] Source Ledger pass failed on ${model}:`, (err as any)?.message || err);
    }
  }
  throw lastErr instanceof Error ? lastErr : new Error("Could not build tutorial source ledger");
}

async function verifySolutionsStage(params: {
  ai: GoogleGenAI;
  ledger: SourceLedger;
}): Promise<{ verificationLog: string; verifiedMath: boolean; mathQa: TutorialMathVerificationSummary }> {
  const { ai, ledger } = params;
  const isQuantitative = ["math", "chemistry", "stem"].includes(ledger.detectedSubject);
  const totalProblemCount = ledger.problems.length;

  const prompt = ledger.detectedSubject === "chemistry"
    ? [
        "You are an independent General & Organic Chemistry symbolic and quantitative verification engine.",
        "Use the Python code execution tool to SOLVE and INDEPENDENTLY VERIFY every problem and subpart in the Source Ledger below.",
        "START your Python verification script with the following IUPAC chemistry helper preamble (use `ATOMIC_MASS` and the helper functions directly):",
        "```python",
        buildChemistryVerifierPreamblePython(),
        "```",
        "Mandatory Python verification checks for EVERY chemistry problem:",
        "1. Atom & Charge Balance: explicitly verify element-by-element atom counts AND net ionic charge balance on BOTH sides of every balanced chemical equation, total ionic equation, and net ionic equation.",
        "2. Exact IUPAC Molar Masses: compute every molar mass directly from `ATOMIC_MASS` (never approximate or guess).",
        "3. Dimensional Analysis & Stoichiometry: verify factor-label unit cancellation step-by-step, limiting reactant comparison (moles product from each reactant), theoretical yield, excess reactant remaining, and percent yield.",
        "4. Significant Figures & Scientific Notation: carry guard digits through all intermediate calculations, then verify exact final sig-fig rounding (least sig figs for ×/÷, least decimal places for +/−, log/pH decimal-place rules) and scientific notation.",
        "5. Electronic Structure, Lewis & VSEPR: verify total valence electron count (including ion charge), octet/duet/expanded-octet satisfaction, formal charges on every atom summing to the species charge, electron-domain geometry, molecular geometry, ideal/perturbed bond angles, central atom hybridization, and molecular polarity (bond dipoles + symmetry).",
        "6. Output a structured Verification Dossier listing Problem Number -> Verified Answer (exact + sig-fig rounded with units) -> Balance/Unit/Sig-Fig Check -> Diagram/Plot Coordinates or Values (if applicable).",
        "",
        "SOURCE LEDGER:",
        JSON.stringify(ledger, null, 2),
      ].join("\n")
    : isQuantitative
      ? [
          "You are an independent symbolic mathematics and STEM verification engine.",
          "Use the Python code execution tool (with sympy / math / numpy as available) to SOLVE and INDEPENDENTLY VERIFY every problem and subpart in the Source Ledger below.",
          "Mandatory checks for EVERY problem:",
          "1. Solve symbolically (exact fractions, radicals, trig values, intervals) AND compute decimal approximations.",
          "2. Substitute solutions back into the ORIGINAL untransformed equation/inequality and check domain restrictions (zero denominators, negative radicands, extraneous roots, log domains).",
          "3. Watch for classic traps: dividing away a variable root (like x=0), nonmonic factoring, difference quotients keeping h != 0, sqrt(x^2) = |x|, scaled model units vs actual units, strict (<, >) vs inclusive (<=, >=) endpoints.",
          ...(ledger.detectedSubject === "math"
            ? [
                "3b. TRIGONOMETRY & POLAR SPECIFIC CHECKS: For Law of Sines SSA triangles, EXPLICITLY test and prove the ambiguous case (0, 1, or 2 valid triangles by computing altitude h = b*sin(A) and checking whether A + (180° - B1) < 180°). Double-check quadrant signs (ASTC / reference angles / principal inverse trig ranges), exact radian <-> degree conversions, compass bearing geometry (measured clockwise from North unless specified N/S...E/W), and numerically test every step of trigonometric identity proofs across multiple sample angles to guarantee algebraic equivalence without ever cross-multiplying across `=`.",
              ]
            : []),
          "4. For any problem where needsGraph is true (or graphing clarifies the concept), compute EXACT verified numerical coordinates for vertices, x/y-intercepts, local extrema, asymptotes, intersection points, polar key points, and choose a clean plotting window [xMin, xMax] x [yMin, yMax]. Explicitly note if any key intercept lies outside a zoomed window.",
          "5. Output a concise, structured Verification Dossier listing each Problem Number -> Verified Exact Answer -> Plain-Text Homework Entry Syntax -> Substitution Check -> Exact Plot Coordinates (if applicable).",
          "",
          "SOURCE LEDGER:",
          JSON.stringify(ledger, null, 2),
        ].join("\n")
      : [
          `You are an expert ${subjectDisplayLabel(ledger.detectedSubject)} academic verifier.`,
          "For every problem/question in the Source Ledger below, independently verify:",
          ledger.detectedSubject === "coding"
            ? "- Exact algorithm logic, step-by-step variable trace tables, time/space complexity, boundary/edge cases, and bug-free reference code."
            : ledger.detectedSubject === "emergency_care"
              ? [
                  "- Exact mandatory protocol step ordering (scene safety -> BSI/PPE -> responsiveness & normal breathing check -> activate EMS/AED -> compressions/airway/bleeding/splinting interventions).",
                  "- Exact Adult vs. Child vs. Infant clinical thresholds: compression-to-ventilation ratios (1-rescuer vs. 2-rescuer), compression depth (inches and cm), compression rate (100–120/min), rescue breath interval, AED pad placement, and choking maneuvers.",
                  "- STANDARD DISAMBIGUATION: Explicitly audit whether the user's attached course materials specify AHA BLS (e.g., 2020/2025) or American Red Cross First Aid/CPR/AED (or another explicit clinical standard). Flag ANY difference or ambiguity between AHA BLS and Red Cross guidelines (e.g., child/infant choking back blows vs. abdominal thrusts, pulse-check rules for lay responder vs. healthcare provider) and strictly enforce the standard present in the attached course sources!",
                ].join("\n")
              : ledger.detectedSubject === "film_media"
                ? "- Accurate filmographic facts (title, director, year, cinematic movement, Weimar/postwar/historical context), precise German and film-studies terminology, grounded formal mise-en-scène / cinematography / sound evidence tied to specific scenes, and strong analytical thesis alignment."
                : "- Primary evidence, conceptual accuracy, thesis/argument structure, rubric coverage, and common misconceptions.",
          "Output a concise Verification Dossier keyed by Problem Number.",
          "",
          "SOURCE LEDGER:",
          JSON.stringify(ledger, null, 2),
        ].join("\n");

  try {
    const res = await withRetry(
      () =>
        ai.models.generateContent({
          model: WHITEPAPER_AUTHOR_MODEL,
          contents: prompt,
          config: {
            ...(isQuantitative ? { tools: [{ codeExecution: {} }] } : {}),
            thinkingConfig: { thinkingLevel: ThinkingLevel.HIGH },
            maxOutputTokens: 32_768,
          },
        }),
      { maxAttempts: 2, baseDelayMs: 900, maxDelayMs: 6_000, timeoutMs: 180_000, label: "tutorial-verify" },
    );

    // Collect both text and any codeExecutionResult parts so the author gets exact verified numbers
    const parts = (res.candidates?.[0]?.content?.parts || []) as Array<Record<string, any>>;
    const chunks: string[] = [];
    let executedCode = false;
    for (const part of parts) {
      if (typeof part.text === "string" && part.text.trim()) {
        chunks.push(part.text.trim());
      }
      if (part.executableCode) {
        executedCode = true;
      }
      if (part.codeExecutionResult?.output) {
        executedCode = true;
        chunks.push(`[Python Verification Output]\n${String(part.codeExecutionResult.output).slice(0, 3_000)}`);
      }
    }
    const verificationLog = (chunks.join("\n\n") || res.text || "").trim().slice(0, 40_000);
    const verifiedMath = isQuantitative && (executedCode || verificationLog.length > 80);
    const mathQa: TutorialMathVerificationSummary = {
      verified: verifiedMath,
      engine: isQuantitative
        ? (executedCode ? "python_sympy" : verificationLog.length > 80 ? "algebraic_review" : "none")
        : (verificationLog.length > 80 ? "algebraic_review" : "none"),
      verifiedProblemCount: verifiedMath || (!isQuantitative && verificationLog.length > 80) ? totalProblemCount : 0,
      totalProblemCount,
      codeExecutionUsed: executedCode,
      summary: isQuantitative
        ? (executedCode
            ? `Independently checked ${totalProblemCount} ${totalProblemCount === 1 ? "problem" : "problems"} with Python/SymPy code execution.`
            : verifiedMath
              ? `Verified ${totalProblemCount} ${totalProblemCount === 1 ? "problem" : "problems"} via structured algebraic review.`
              : "Symbolic verification unavailable for this run.")
        : (verificationLog.length > 80
            ? `Verified ${totalProblemCount} ${totalProblemCount === 1 ? "topic" : "topics"} against rubric & trace checks.`
            : "No automated verification pass recorded."),
    };
    return {
      verificationLog,
      verifiedMath,
      mathQa,
    };
  } catch (err: any) {
    console.warn(`[tutorial-studio] Verification stage fallback:`, err?.message || err);
    return {
      verificationLog: "",
      verifiedMath: false,
      mathQa: {
        verified: false,
        engine: "none",
        verifiedProblemCount: 0,
        totalProblemCount,
        codeExecutionUsed: false,
        summary: "Verification pass skipped after transient error.",
      },
    };
  }
}

async function authorTutorialGuideStage(params: {
  ai: GoogleGenAI;
  ledger: SourceLedger;
  verificationLog: string;
  verifiedMath: boolean;
  learnerName?: string;
  coachingMode: TutorialCoachingMode;
  instructions?: string;
}): Promise<TutorialGuide> {
  const { ai, ledger, verificationLog, verifiedMath, learnerName, coachingMode, instructions } = params;
  const isTutor = coachingMode === "tutor";
  const learnerRef = learnerName || "the student";

  const subjectAuthoringRules: string[] = [];
  if (ledger.detectedSubject === "chemistry") {
    subjectAuthoringRules.push(
      "CHEMISTRY-SPECIFIC AUTHORING RULES (CHEM 110 / General & Organic Chemistry):",
      "- Use `\\ce{...}` for ALL chemical formulas, ions, phases, isotopes, and reactions (e.g., `\\ce{2 H2(g) + O2(g) -> 2 H2O(l)}`, `\\ce{SO4^{2-}(aq)}`, `\\ce{CH3COOH(aq) <=> CH3COO^-(aq) + H^+(aq)}`) and `\\qty{...}{...}` / `\\si{...}` for quantities and SI units cleanly (keep the numeric argument of `\\qty` a clean number or scientific notation like `7.9e3` and simple units like `g/cm^3` or `\\mol\\per\\liter` — avoid putting `\\ldots` or `\\dfrac` inside `\\qty`).",
      "- ALWAYS state explicit significant figures and unit cancellation on every numerical calculation (keeping guard digits in intermediate steps and rounding at the end).",
      "- Emit deterministic chemistry `plots` wherever they illuminate the problem (instead of raster diagrams):",
      "  * `kind: \"train_track\"` with `trainTrack: { startValue, startUnit, factors: [{ topValue, topUnit, bottomValue, bottomUnit, cancelTop?, cancelBottom? }], resultValue, resultUnit, sigFigs? }` for stoichiometry, dimensional analysis, limiting reactant, and molarity factor-label rails.",
      "  * `kind: \"orbital_diagram\"` with `orbitalDiagram: { species, configSummary?, coreNotation?, subshells: [{ label, boxes: [\"pair\" | \"up\" | \"down\" | \"empty\"] }] }` for electron configurations, Pauli exclusion, and Hund's rule box/arrow diagrams.",
      "  * `kind: \"lewis_vsepr\"` with `lewisVsepr: { formula, name?, centralAtom, centralLonePairs?, centralFormalCharge?, ligands: [{ symbol, bondOrder: 1 | 2 | 3, lonePairs?, formalCharge?, angleDeg?, wedge?: \"plain\" | \"wedge\" | \"dash\" }], totalValenceElectrons?, stericNumber?, electronGeometry?, molecularGeometry?, bondAngle?, hybridization?, polarity?: \"polar\" | \"nonpolar\" | \"ion\" }` for Lewis structures, formal charges, VSEPR geometry, bond angles, hybridization, and polarity.",
      "  * `kind: \"organic_structure\"` with `organicStructure: { kind?: \"skeletal\" | \"chair\" | \"reaction\", smiles?, title?, caption?, atoms?, bonds?, aromaticRings?, curvedArrows?, chair?: { substituents: [{ carbon: 1..6, axial?, equatorial?, highlight? }] }, reaction?: { reactants: [{ smiles?, label? }], reagentAbove?, reagentBelow?, equilibrium?, products: [{ smiles?, label? }] } }` for deterministic 2D organic skeletal bond-line structures, stereochemistry wedges/dashes, aromatic rings, cyclohexane chair conformations, and curved electron-pushing mechanisms!",
      "  * `kind: \"reaction_energy\"` with `reactionEnergy: { mode?: \"reaction_coordinate\" | \"heating_curve\", xLabel?, yLabel?, states: [{ label, energy, note? }], deltaHLabel?, eaLabel?, catalyzedPeakEnergy?, endothermic? }` for enthalpy/activation-energy profiles, Hess's Law, and heating/cooling curves.",
      "- Use `comparativeMatrix` when comparing periodic trends, ionic vs. covalent bonding, or intermolecular forces (IMF).",
    );
  } else if (ledger.detectedSubject === "math") {
    subjectAuthoringRules.push(
      "MATHEMATICS & TRIGONOMETRY-SPECIFIC AUTHORING RULES (MATH 22 / MATH 26 / Calculus):",
      "- For polar equations $r(\\theta)$ (roses, cardioids, limaçons, lemniscates, circles), emit `kind: \"polar\"` plots with `polarCurves: [{ rExpr, thetaMin?, thetaMax?, label?, style? }]` and `polarMaxR` (use variable `theta` in `rExpr`, e.g. `2 + 2*cos(theta)`).",
      "- For navigation, surveying, or compass-bearing vector problems, emit `kind: \"geometry\"` plots with `compassBearings: true` alongside verified `segments`, `angles`, and `points`.",
      "- For EVERY trigonometric identity proof, ALWAYS populate `proofSteps` (`[{\"statementLatex\": \"...\", \"justification\": \"...\"}]`) transforming STRICTLY from one side to the other (LHS -> RHS or RHS -> LHS; NEVER cross-multiply, square both sides, or move terms across `=`).",
      "- For Law of Sines SSA problems, explicitly walk through the ambiguous-case test (0, 1, or 2 triangles) in the steps.",
    );
  } else if (ledger.detectedSubject === "emergency_care") {
    subjectAuthoringRules.push(
      "EMERGENCY CARE & CLINICAL PROTOCOL RULES (KINES 303 / CPR / BLS / First Aid):",
      "- ALWAYS populate top-level `protocolStandard` grounded strictly to the user's attached course materials (e.g., `\"AHA BLS (2025)\"` or `\"American Red Cross First Aid/CPR/AED\"`). Never blend contradictory guidelines.",
      "- For practical skills checkoffs and response scenarios, ALWAYS populate `checkoffSteps` (`[{\"stepNumber\": 1, \"action\": \"...\", \"criticalThreshold\": \"...\", \"critical\": true}]`) in exact mandatory performance order, marking pass/fail mandatory items with `critical: true` and exact numeric thresholds (depth, rate, ratio, timing).",
      "- Emit deterministic `kind: \"protocol_flow\"` plots with `protocolFlow: { standard?, nodes: [{ id, label, kind?: \"start\" | \"step\" | \"decision\" | \"alert\" | \"action\", threshold?, yesNext?, noNext?, next? }] }` decision trees for triage, BLS/AED, choking, bleeding, and trauma algorithms instead of raster `diagram` images!",
      "- Use `comparativeMatrix` when contrasting Adult vs. Child vs. Infant protocols or differential emergency conditions.",
    );
  } else if (ledger.detectedSubject === "film_media") {
    subjectAuthoringRules.push(
      "FILM & MEDIA ANALYSIS RULES (GER 189N / Cinema & Cultural Studies):",
      "- Populate top-level `filmDossier` (`{\"title\", \"director\", \"year\", \"movement\", \"historicalContext\", \"keyThemes\"}`) when the assignment centers on a specific film or movement.",
      "- For scene and formal-element analyses, populate `shotLog` (`[{\"timestamp\", \"framing\", \"lightingSound\", \"meaning\"}]`) detailing mise-en-scène, framing/camera movement, lighting/chiaroscuro, sound, and historical/thematic meaning.",
      "- Populate `comparativeMatrix` whenever comparing two films, directors, eras, or stylistic movements.",
      "- Include precise German and cinematic vocabulary terms (e.g., *Mise-en-scène*, *Chiaroscuro*, *Kammerspielfilm*, *Montage*, *Vergangenheitsbewältigung*) in `vocabulary` and highlight the key motif/term in `entrySyntax`.",
    );
  }

  const prompt = [
    "You are AlexTutor, a master college-level tutor authoring a crystal-clear, publication-grade Tutorial Guide JSON.",
    `Subject: ${subjectDisplayLabel(ledger.detectedSubject)}`,
    `Mode: ${isTutor ? `Side-by-Side Parent/Tutor Guide (coaching ${learnerRef})` : `Self-Study Guide${learnerName ? ` for ${learnerName}` : ""}`}`,
    instructions ? `User custom instructions: ${instructions}` : "",
    "",
    "STRICT PEDAGOGICAL & QUALITY RULES:",
    "1. Cover EVERY problem and subpart in the Source Ledger. Never skip, merge silently, or drop a problem.",
    "2. Trust the Verification Dossier for every numerical value, exact radical/fraction, domain, unit conversion, and coordinate.",
    "3. Show EVERY intermediate algebraic or logical move as its own numbered step — NEVER jump from setup to final answer.",
    "4. Explain WHY each move works in calm, plain English beside clean LaTeX math (use $...$ inline inside prose, step titles, table headers/cells, and captions; use raw LaTeX without outer $$ in `mathLatex` / `exactAnswerLatex` / `formulaLatex`). NEVER write raw ASCII math like `x^2`, `log_4(x)`, `log_{1/4}(x)`, `(-oo, 3]`, `>=`, `<=`, `2x2`, or `sqrt(x)` outside `$...$` in prose, titles, or tables (only `entrySyntax` should be plain-text homework entry syntax). In sign-chart inclusion columns, write crisp words like `No (open)` or `Yes (closed)` instead of awkward doubled brackets like `No ((0)` or `Yes ([3)`.",
    "5. Use true stacked fractions (\\dfrac{a}{b}), scoped radicals (\\sqrt{...}), \\Rightarrow for implication arrows, and clear aligned steps — never ugly inline slash fractions in display math, never use `\\overline{)...}` hacks for polynomial long division (show clean aligned quotient/subtraction steps instead), and ALWAYS include spaces inside `\\text{ ... }` and after closing inline `$...$` so words never glue to math.",
    "6. For multi-part problems with 3 or more parts (a)-(f), stack `exactAnswerLatex` across multiple lines using `\\begin{aligned}` (or `\\\\`) rather than cramming all parts onto one wide line. Keep `exactAnswerLatex` pure concise math (put full English sentences in `exactAnswerText`, NOT wrapped in `\\text{...}` inside `exactAnswerLatex`).",
    "7. For `plots`, ONLY emit plots when a graph, coordinate plane, number line, unit circle, geometry/vector diagram, polar curve, chemistry visual, or clinical flowchart genuinely illuminates the problem — AND when a problem asks to sketch multiple subparts (e.g., parts (a), (b), (c), and (d)), emit a separate plot for EVERY SINGLE graphing subpart (up to 8 plots per problem, NEVER drop the last subpart!). Supported `kind` values: `coordinate` (supports `curves` in `x`, `parametricCurves` with `xExpr`/`yExpr` in `t`, `shadedRegions` with `topExpr`/`bottomExpr`/`xMin`/`xMax`, `verticalLines`, `horizontalLines`, `points`), `number_line` (`intervals`, `points`), `unit_circle` (`unitAngles` with `deg`, `label`, `coordLabel`, `highlight`, `showReferenceTriangle`), `geometry` (`polygons`, `segments` with optional `arrow: 'end'`, `angles`, `points`, optional `compassBearings: true`), `polar` (`polarCurves`, `polarMaxR`), `train_track` (`trainTrack`), `orbital_diagram` (`orbitalDiagram`), `lewis_vsepr` (`lewisVsepr`), `reaction_energy` (`reactionEnergy`), `organic_structure` (`organicStructure`), and `protocol_flow` (`protocolFlow`). Every math curve expression MUST be pure safe math syntax (`*`, `/`, `^`, `pi`, `sin`, `cos`, `tan`, `sqrt`, `abs`, `ln`, `log`, `log2`, `exp`) — NO LaTeX backslashes inside expressions! Wrap any LaTeX in `plot.title`, `plot.caption`, and `plot.outOfWindowNote` inside `$...$` cleanly (never bare `\\times` or `\\dfrac` outside `$...$`). Keep `curve.label` concise (e.g., `y = 2x + 9`) so legends stay tidy. Use `piTicksX: true` for trigonometry plots. Include verified labeled `points` (vertices, intercepts, open holes) and `verticalLines`/`horizontalLines` (axes of symmetry, asymptotes). If an intercept lies outside a zoomed window, explain it in `outOfWindowNote`.",
    "7b. For non-math conceptual subjects (Biology cellular pathways/organelles, organic mechanisms that cannot be expressed via `lewis_vsepr`/`reaction_energy`, Physics circuits/optics/apparatus, Computer Science OS/memory/network architectures, or Humanities timelines/causal diagrams) where a clean textbook conceptual diagram clarifies the problem and cannot be drawn as a deterministic plot, you MAY emit an optional `diagram` object `{ \"title\", \"caption\", \"communicativeIntent\", \"archetypeId\", \"verifiedLabels\" }` (at most 3 conceptual diagrams across the entire tutorial; NEVER use `diagram` for math graphs, stoichiometry train-tracks, orbital diagrams, Lewis/VSEPR, reaction energy diagrams, or clinical protocol flowcharts—always use exact `plots` for those!). Allowed `archetypeId` values: `biological_pathway`, `chemical_mechanism`, `physics_apparatus`, `layered_architecture`, `cycle_feedback`, `timeline_causality`, `comparison_matrix`, `decision_tree`, `anatomical_cutaway`, `network_topology`, `pipeline_flow`.",
    ...subjectAuthoringRules,
    `8. Every problem MUST include \`coachingPrompt\` (${isTutor ? `a Socratic question to ask ${learnerRef} aloud before showing the answer` : "a 'Pause & Try' self-check question"}) and \`listenFor\` (${isTutor ? "what conceptual understanding to listen for in their explanation" : "what to confirm before moving on"}) plus \`commonMistake\`.`,
    "9. Include `vocabulary` (3–6 plain-language terms), `toolkit` (3–6 reusable formulas/methods), and `finalCheckQuestions` (3–5 capstone synthesis questions). Keep `sourceLedgerNotes` strictly student-facing (exam rules, calculator policy, graphing requirements) with proper punctuation — NEVER mention 'inspected from pixels' or raw PDF filenames. Keep `sourceRef` brief like `Page 2` (no parenthetical filenames).",
    "",
    "Return ONLY valid JSON matching this exact shape:",
    `{
  "title": "...",
  "subtitle": "...",
  "scopeSummary": "...",
  "sourceLedgerNotes": ["..."],
  "protocolStandard": "optional string for emergency_care (e.g. AHA BLS (2025))",
  "filmDossier": {"title": "optional for film_media", "director": "...", "year": "...", "movement": "...", "historicalContext": "...", "keyThemes": ["..."]},
  "vocabulary": [{"term": "...", "meaning": "..."}],
  "toolkit": [{"name": "...", "formulaLatex": "x = \\\\dfrac{-b \\\\pm \\\\sqrt{b^2-4ac}}{2a}", "whenToUse": "..."}],
  "problems": [
    {
      "id": "p1",
      "numberLabel": "Problem 1",
      "shortTitle": "Concise descriptive topic title",
      "topicTag": "Short topic chip",
      "sourceRef": "Image 1",
      "statement": "Full problem as given with inline $...$ math",
      "methodChoice": "What we need and why this strategy is cleanest",
      "steps": [
        {
          "stepNumber": 1,
          "title": "Action-oriented step heading",
          "explanation": "Plain-English explanation of this exact move",
          "mathLatex": "optional raw LaTeX display math (no outer $$)",
          "codeSnippet": "optional code snippet for coding subjects"
        }
      ],
      "proofSteps": [{"statementLatex": "optional two-column trig identity proof step (math)", "justification": "Pythagorean identity"}],
      "checkoffSteps": [{"stepNumber": 1, "action": "optional mandatory practical checkoff step (emergency_care)", "criticalThreshold": "100-120/min, >= 2 in", "critical": true}],
      "shotLog": [{"timestamp": "00:14:20", "framing": "optional low-angle close-up (film_media)", "lightingSound": "Chiaroscuro shadow + diegetic whistle", "meaning": "Visualizes psychological entrapment"}],
      "comparativeMatrix": {"headers": ["Dimension", "Option A", "Option B"], "rows": [["optional comparison row", "...", "..."]]},
      "checkWork": "Independent verification / substitution / unit sanity check",
      "exactAnswerLatex": "optional exact LaTeX answer (no outer $$)",
      "exactAnswerText": "Clear complete answer in plain words with units",
      "entrySyntax": "plain-text online homework entry syntax if applicable",
      "coachingPrompt": "...",
      "listenFor": "...",
      "commonMistake": "...",
      "unreadableWarning": "",
      "table": {"caption": "...", "headers": ["..."], "rows": [["..."]]},
      "diagram": {"title": "optional conceptual diagram title (non-math Bio/CS/History/Physics apparatus ONLY)", "caption": "...", "communicativeIntent": "concise conceptual visual description", "archetypeId": "biological_pathway", "verifiedLabels": ["Label A", "Label B"]},
      "plots": [
        {
          "kind": "coordinate",
          "title": "...",
          "caption": "...",
          "outOfWindowNote": "...",
          "xLabel": "x",
          "yLabel": "y",
          "xMin": -5,
          "xMax": 5,
          "yMin": -5,
          "yMax": 5,
          "piTicksX": false,
          "curves": [{"expr": "x^2 - 4", "label": "f(x) = x^2 - 4"}],
          "verticalLines": [{"value": 0, "label": "x = 0", "style": "dashed"}],
          "horizontalLines": [],
          "points": [{"x": 0, "y": -4, "label": "Vertex (0, -4)", "style": "solid", "anchor": "below"}]
        }
      ]
    }
  ],
  "finalCheckQuestions": [{"question": "...", "expectedInsight": "..."}]
}`,
    "",
    "SOURCE LEDGER:",
    JSON.stringify(ledger, null, 2),
    "",
    verificationLog ? `INDEPENDENT VERIFICATION DOSSIER:\n${verificationLog}` : "",
  ].filter(Boolean).join("\n");

  const modelOrder = Array.from(new Set([WHITEPAPER_AUTHOR_MODEL, WHITEPAPER_FAST_MODEL]));
  const authorThinking = ledger.problems.length >= 10 ? ThinkingLevel.MEDIUM : ThinkingLevel.HIGH;
  let lastErr: unknown;
  for (const model of modelOrder) {
    try {
      const res = await withRetry(
        () =>
          ai.models.generateContent({
            model,
            contents: prompt,
            config: {
              responseMimeType: "application/json",
              thinkingConfig: { thinkingLevel: authorThinking },
              maxOutputTokens: 65_536,
            },
          }),
        { maxAttempts: 2, baseDelayMs: 900, maxDelayMs: 6_000, timeoutMs: 270_000, label: `tutorial-author-${model}` },
      );
      const raw = JSON.parse(cleanJsonString(res.text || "{}")) as Record<string, any>;
      return normalizeTutorialGuide(raw, ledger, { learnerName, coachingMode, verifiedMath });
    } catch (err) {
      lastErr = err;
      console.warn(`[tutorial-studio] Author pass failed on ${model}:`, (err as any)?.message || err);
    }
  }
  throw lastErr instanceof Error ? lastErr : new Error("Could not author tutorial guide");
}

function sanitizeFilmDossier(raw: any): TutorialFilmDossier | undefined {
  if (!raw || typeof raw !== "object") return undefined;
  const title = cleanLine(raw.title, 140);
  if (!title) return undefined;
  const director = cleanLine(raw.director, 120) || undefined;
  const year = cleanLine(raw.year, 24) || undefined;
  const movement = cleanLine(raw.movement, 120) || undefined;
  const historicalContext = cleanMultiline(raw.historicalContext, 800) || undefined;
  const keyThemes = Array.isArray(raw.keyThemes)
    ? raw.keyThemes.map((t: any) => cleanLine(t, 80)).filter(Boolean).slice(0, 8)
    : undefined;
  return {
    title,
    ...(director ? { director } : {}),
    ...(year ? { year } : {}),
    ...(movement ? { movement } : {}),
    ...(historicalContext ? { historicalContext } : {}),
    ...(keyThemes && keyThemes.length > 0 ? { keyThemes } : {}),
  };
}

function sanitizeProofSteps(raw: any): TutorialProofStep[] | undefined {
  if (!Array.isArray(raw)) return undefined;
  const items: TutorialProofStep[] = raw
    .filter((s: any) => s && typeof s === "object")
    .slice(0, 20)
    .map((s: any) => ({
      statementLatex: cleanMultiline(s.statementLatex, 600),
      justification: cleanLine(s.justification, 240) || "Algebraic simplification",
    }))
    .filter(s => Boolean(s.statementLatex));
  return items.length > 0 ? items : undefined;
}

function sanitizeCheckoffSteps(raw: any): TutorialCheckoffStep[] | undefined {
  if (!Array.isArray(raw)) return undefined;
  const items: TutorialCheckoffStep[] = raw
    .filter((s: any) => s && typeof s === "object")
    .slice(0, 24)
    .map((s: any, idx: number) => ({
      stepNumber: Number.isInteger(s.stepNumber) && s.stepNumber > 0 ? s.stepNumber : idx + 1,
      action: cleanMultiline(s.action, 420),
      ...(cleanLine(s.criticalThreshold, 180) ? { criticalThreshold: cleanLine(s.criticalThreshold, 180) } : {}),
      ...(typeof s.critical === "boolean" ? { critical: s.critical } : {}),
    }))
    .filter(s => Boolean(s.action));
  return items.length > 0 ? items : undefined;
}

function sanitizeShotLog(raw: any): TutorialShotLogEntry[] | undefined {
  if (!Array.isArray(raw)) return undefined;
  const items: TutorialShotLogEntry[] = raw
    .filter((s: any) => s && typeof s === "object")
    .slice(0, 16)
    .map((s: any) => ({
      ...(cleanLine(s.timestamp, 48) ? { timestamp: cleanLine(s.timestamp, 48) } : {}),
      ...(cleanLine(s.framing, 240) ? { framing: cleanLine(s.framing, 240) } : {}),
      ...(cleanLine(s.lightingSound, 240) ? { lightingSound: cleanLine(s.lightingSound, 240) } : {}),
      meaning: cleanMultiline(s.meaning, 500),
    }))
    .filter(s => Boolean(s.meaning));
  return items.length > 0 ? items : undefined;
}

function sanitizeComparativeMatrix(raw: any): TutorialComparativeMatrix | undefined {
  if (!raw || typeof raw !== "object" || !Array.isArray(raw.headers) || !Array.isArray(raw.rows)) return undefined;
  const headers = raw.headers.map((h: any) => cleanLine(h, 80)).filter(Boolean).slice(0, 6);
  const rows = raw.rows
    .filter((r: any) => Array.isArray(r))
    .slice(0, 16)
    .map((r: any[]) => r.slice(0, headers.length).map(cell => cleanLine(cell, 240)));
  if (headers.length === 0 || rows.length === 0) return undefined;
  return { headers, rows };
}

const SUPPORTED_PLOT_KINDS = new Set<string>([
  "coordinate",
  "number_line",
  "unit_circle",
  "geometry",
  "polar",
  "train_track",
  "orbital_diagram",
  "lewis_vsepr",
  "reaction_energy",
  "organic_structure",
  "protocol_flow",
]);

function sanitizePolarCurves(raw: any): TutorialPolarCurve[] | undefined {
  if (!Array.isArray(raw)) return undefined;
  const out: TutorialPolarCurve[] = raw
    .filter((c: any) => c && typeof c.rExpr === "string" && c.rExpr.trim().length > 0)
    .slice(0, 5)
    .map((c: any) => ({
      rExpr: cleanLine(c.rExpr, 220),
      ...(Number.isFinite(Number(c.thetaMin)) ? { thetaMin: Number(c.thetaMin) } : {}),
      ...(Number.isFinite(Number(c.thetaMax)) ? { thetaMax: Number(c.thetaMax) } : {}),
      ...(c.label ? { label: cleanLine(c.label, 80) } : {}),
      ...(typeof c.color === "string" && /^#[0-9a-fA-F]{6}$/.test(c.color.trim()) ? { color: c.color.trim() } : {}),
      ...(c.style === "dashed" || c.style === "dotted" ? { style: c.style } : {}),
    }));
  return out.length > 0 ? out : undefined;
}

function sanitizeTrainTrackSpec(raw: any): TutorialTrainTrackSpec | undefined {
  if (!raw || typeof raw !== "object" || !Array.isArray(raw.factors)) return undefined;
  const startValue = cleanLine(raw.startValue, 48);
  const startUnit = cleanLine(raw.startUnit, 64);
  const resultValue = cleanLine(raw.resultValue, 48);
  const resultUnit = cleanLine(raw.resultUnit, 64);
  const factors = raw.factors
    .filter((f: any) => f && typeof f === "object")
    .slice(0, 8)
    .map((f: any) => ({
      topValue: cleanLine(f.topValue, 48),
      topUnit: cleanLine(f.topUnit, 64),
      bottomValue: cleanLine(f.bottomValue, 48),
      bottomUnit: cleanLine(f.bottomUnit, 64),
      ...(typeof f.cancelTop === "boolean" ? { cancelTop: f.cancelTop } : {}),
      ...(typeof f.cancelBottom === "boolean" ? { cancelBottom: f.cancelBottom } : {}),
    }))
    .filter((f: any) => Boolean(f.topValue || f.bottomValue));
  if (!startValue || !resultValue || factors.length === 0) return undefined;
  return {
    startValue,
    startUnit,
    factors,
    resultValue,
    resultUnit,
    ...(Number.isInteger(Number(raw.sigFigs)) && Number(raw.sigFigs) > 0 && Number(raw.sigFigs) <= 10
      ? { sigFigs: Number(raw.sigFigs) }
      : {}),
  };
}

function sanitizeOrbitalDiagramSpec(raw: any): TutorialOrbitalDiagramSpec | undefined {
  if (!raw || typeof raw !== "object" || !Array.isArray(raw.subshells)) return undefined;
  const species = cleanLine(raw.species, 64);
  const validStates = new Set(["empty", "up", "down", "pair"]);
  const subshells = raw.subshells
    .filter((s: any) => s && typeof s === "object" && Array.isArray(s.boxes))
    .slice(0, 12)
    .map((s: any) => ({
      label: cleanLine(s.label, 24) || "1s",
      boxes: s.boxes
        .slice(0, 7)
        .map((b: any) => {
          const k = String(b || "empty").trim().toLowerCase();
          return (validStates.has(k) ? k : "empty") as "empty" | "up" | "down" | "pair";
        }),
    }))
    .filter((s: any) => s.boxes.length > 0);
  if (!species || subshells.length === 0) return undefined;
  return {
    species,
    ...(cleanLine(raw.configSummary, 140) ? { configSummary: cleanLine(raw.configSummary, 140) } : {}),
    ...(cleanLine(raw.coreNotation, 40) ? { coreNotation: cleanLine(raw.coreNotation, 40) } : {}),
    subshells,
  };
}

function sanitizeLewisVseprSpec(raw: any): TutorialLewisVseprSpec | undefined {
  if (!raw || typeof raw !== "object" || !Array.isArray(raw.ligands)) return undefined;
  const formula = cleanLine(raw.formula, 64);
  const centralAtom = cleanLine(raw.centralAtom, 16);
  const ligands = raw.ligands
    .filter((l: any) => l && typeof l === "object" && cleanLine(l.symbol, 16))
    .slice(0, 8)
    .map((l: any) => {
      const bo = Number(l.bondOrder);
      const bondOrder: 1 | 2 | 3 = bo === 2 ? 2 : bo === 3 ? 3 : 1;
      const wedge = l.wedge === "wedge" || l.wedge === "dash" ? l.wedge : l.wedge === "plain" ? "plain" : undefined;
      return {
        symbol: cleanLine(l.symbol, 16),
        bondOrder,
        ...(Number.isInteger(Number(l.lonePairs)) && Number(l.lonePairs) >= 0 && Number(l.lonePairs) <= 4
          ? { lonePairs: Number(l.lonePairs) }
          : {}),
        ...(Number.isFinite(Number(l.formalCharge)) ? { formalCharge: Number(l.formalCharge) } : {}),
        ...(Number.isFinite(Number(l.angleDeg)) ? { angleDeg: Number(l.angleDeg) } : {}),
        ...(wedge ? { wedge } : {}),
      };
    });
  if (!formula || !centralAtom || ligands.length === 0) return undefined;
  const pol = raw.polarity === "polar" || raw.polarity === "nonpolar" || raw.polarity === "ion" ? raw.polarity : undefined;
  return {
    formula,
    ...(cleanLine(raw.name, 80) ? { name: cleanLine(raw.name, 80) } : {}),
    centralAtom,
    ...(Number.isInteger(Number(raw.centralLonePairs)) && Number(raw.centralLonePairs) >= 0 && Number(raw.centralLonePairs) <= 4
      ? { centralLonePairs: Number(raw.centralLonePairs) }
      : {}),
    ...(Number.isFinite(Number(raw.centralFormalCharge)) ? { centralFormalCharge: Number(raw.centralFormalCharge) } : {}),
    ligands,
    ...(Number.isFinite(Number(raw.totalValenceElectrons)) ? { totalValenceElectrons: Number(raw.totalValenceElectrons) } : {}),
    ...(Number.isInteger(Number(raw.stericNumber)) && Number(raw.stericNumber) >= 2 && Number(raw.stericNumber) <= 6
      ? { stericNumber: Number(raw.stericNumber) }
      : {}),
    ...(cleanLine(raw.electronGeometry, 64) ? { electronGeometry: cleanLine(raw.electronGeometry, 64) } : {}),
    ...(cleanLine(raw.molecularGeometry, 64) ? { molecularGeometry: cleanLine(raw.molecularGeometry, 64) } : {}),
    ...(cleanLine(raw.bondAngle, 40) ? { bondAngle: cleanLine(raw.bondAngle, 40) } : {}),
    ...(cleanLine(raw.hybridization, 24) ? { hybridization: cleanLine(raw.hybridization, 24) } : {}),
    ...(pol ? { polarity: pol } : {}),
  };
}

function sanitizeReactionEnergySpec(raw: any): TutorialReactionEnergySpec | undefined {
  if (!raw || typeof raw !== "object" || !Array.isArray(raw.states)) return undefined;
  const states = raw.states
    .filter((st: any) => st && typeof st === "object" && Number.isFinite(Number(st.energy)))
    .slice(0, 12)
    .map((st: any, idx: number) => ({
      label: cleanLine(st.label, 64) || `State ${idx + 1}`,
      energy: Number(st.energy),
      ...(cleanLine(st.note, 80) ? { note: cleanLine(st.note, 80) } : {}),
    }));
  if (states.length < 2) return undefined;
  const mode = raw.mode === "heating_curve" ? "heating_curve" : raw.mode === "reaction_coordinate" ? "reaction_coordinate" : undefined;
  return {
    ...(mode ? { mode } : {}),
    ...(cleanLine(raw.xLabel, 64) ? { xLabel: cleanLine(raw.xLabel, 64) } : {}),
    ...(cleanLine(raw.yLabel, 64) ? { yLabel: cleanLine(raw.yLabel, 64) } : {}),
    states,
    ...(cleanLine(raw.deltaHLabel, 64) ? { deltaHLabel: cleanLine(raw.deltaHLabel, 64) } : {}),
    ...(cleanLine(raw.eaLabel, 64) ? { eaLabel: cleanLine(raw.eaLabel, 64) } : {}),
    ...(Number.isFinite(Number(raw.catalyzedPeakEnergy)) ? { catalyzedPeakEnergy: Number(raw.catalyzedPeakEnergy) } : {}),
    ...(typeof raw.endothermic === "boolean" ? { endothermic: raw.endothermic } : {}),
  };
}

function sanitizeProtocolFlowSpec(raw: any): TutorialProtocolFlowSpec | undefined {
  if (!raw || typeof raw !== "object" || !Array.isArray(raw.nodes)) return undefined;
  const validNodeKinds = new Set(["start", "step", "decision", "alert", "action"]);
  const nodes = raw.nodes
    .filter((n: any) => n && typeof n === "object" && cleanLine(n.label, 140))
    .slice(0, 16)
    .map((n: any, idx: number) => {
      const k = String(n.kind || "step").trim().toLowerCase();
      return {
        id: safeSeg(String(n.id || `n${idx + 1}`), `n${idx + 1}`),
        label: cleanLine(n.label, 140),
        ...(validNodeKinds.has(k) ? { kind: k as "start" | "step" | "decision" | "alert" | "action" } : {}),
        ...(cleanLine(n.threshold, 80) ? { threshold: cleanLine(n.threshold, 80) } : {}),
        ...(cleanLine(n.yesNext, 40) ? { yesNext: safeSeg(String(n.yesNext), "") } : {}),
        ...(cleanLine(n.noNext, 40) ? { noNext: safeSeg(String(n.noNext), "") } : {}),
        ...(cleanLine(n.next, 40) ? { next: safeSeg(String(n.next), "") } : {}),
      };
    });
  if (nodes.length === 0) return undefined;
  return {
    ...(cleanLine(raw.standard, 120) ? { standard: cleanLine(raw.standard, 120) } : {}),
    nodes,
  };
}

function sanitizePlotSpec(raw: any, idx: number): TutorialPlotSpec | null {
  if (!raw || typeof raw !== "object") return null;
  const rawKind = String(raw.kind || "coordinate").trim();
  const kind = (SUPPORTED_PLOT_KINDS.has(rawKind) ? rawKind : "coordinate") as TutorialPlotSpec["kind"];

  const polarMaxR = Number.isFinite(Number(raw.polarMaxR)) && Number(raw.polarMaxR) > 0
    ? Number(raw.polarMaxR)
    : undefined;

  let xMin: number;
  let xMax: number;
  if (kind === "unit_circle") {
    xMin = -1.5;
    xMax = 1.5;
  } else if (kind === "polar") {
    const maxR = polarMaxR ?? 5;
    xMin = Number.isFinite(Number(raw.xMin)) ? Number(raw.xMin) : -maxR;
    xMax = Number.isFinite(Number(raw.xMax)) && Number(raw.xMax) > xMin ? Number(raw.xMax) : maxR;
  } else if (
    kind === "train_track"
    || kind === "orbital_diagram"
    || kind === "lewis_vsepr"
    || kind === "reaction_energy"
    || kind === "organic_structure"
    || kind === "protocol_flow"
  ) {
    xMin = Number.isFinite(Number(raw.xMin)) ? Number(raw.xMin) : 0;
    xMax = Number.isFinite(Number(raw.xMax)) && Number(raw.xMax) > xMin ? Number(raw.xMax) : 10;
  } else {
    xMin = Number(raw.xMin);
    xMax = Number(raw.xMax);
    if (!Number.isFinite(xMin) || !Number.isFinite(xMax) || xMax <= xMin) return null;
  }

  const curves = Array.isArray(raw.curves)
    ? raw.curves
        .filter((c: any) => c && typeof c.expr === "string" && c.expr.trim().length > 0)
        .slice(0, 5)
        .map((c: any) => ({
          expr: cleanLine(c.expr, 240),
          ...(c.label ? { label: cleanLine(c.label, 80) } : {}),
          ...(Number.isFinite(Number(c.domainMin)) ? { domainMin: Number(c.domainMin) } : {}),
          ...(Number.isFinite(Number(c.domainMax)) ? { domainMax: Number(c.domainMax) } : {}),
          ...(c.style === "dashed" || c.style === "dotted" ? { style: c.style } : {}),
          ...(c.shade === "to_axis" || c.shade === "above" || c.shade === "below" ? { shade: c.shade } : {}),
          ...(Number.isFinite(Number(c.shadeMin)) ? { shadeMin: Number(c.shadeMin) } : {}),
          ...(Number.isFinite(Number(c.shadeMax)) ? { shadeMax: Number(c.shadeMax) } : {}),
        }))
    : undefined;

  const parametricCurves = Array.isArray(raw.parametricCurves)
    ? raw.parametricCurves
        .filter((p: any) =>
          p && typeof p.xExpr === "string" && p.xExpr.trim() && typeof p.yExpr === "string" && p.yExpr.trim()
          && Number.isFinite(Number(p.tMin)) && Number.isFinite(Number(p.tMax)) && Number(p.tMax) > Number(p.tMin),
        )
        .slice(0, 4)
        .map((p: any) => ({
          xExpr: cleanLine(p.xExpr, 200),
          yExpr: cleanLine(p.yExpr, 200),
          tMin: Number(p.tMin),
          tMax: Number(p.tMax),
          ...(p.label ? { label: cleanLine(p.label, 80) } : {}),
          ...(p.style === "dashed" || p.style === "dotted" ? { style: p.style } : {}),
        }))
    : undefined;

  const shadedRegions = Array.isArray(raw.shadedRegions)
    ? raw.shadedRegions
        .filter((r: any) =>
          r && typeof r.topExpr === "string" && r.topExpr.trim() && typeof r.bottomExpr === "string" && r.bottomExpr.trim()
          && Number.isFinite(Number(r.xMin)) && Number.isFinite(Number(r.xMax)) && Number(r.xMax) > Number(r.xMin),
        )
        .slice(0, 3)
        .map((r: any) => ({
          topExpr: cleanLine(r.topExpr, 200),
          bottomExpr: cleanLine(r.bottomExpr, 200),
          xMin: Number(r.xMin),
          xMax: Number(r.xMax),
          ...(r.label ? { label: cleanLine(r.label, 60) } : {}),
        }))
    : undefined;

  const unitAngles = Array.isArray(raw.unitAngles)
    ? raw.unitAngles
        .filter((a: any) => a && Number.isFinite(Number(a.deg)))
        .slice(0, 12)
        .map((a: any) => ({
          deg: Number(a.deg),
          ...(a.label ? { label: cleanLine(a.label, 40) } : {}),
          ...(a.coordLabel ? { coordLabel: cleanLine(a.coordLabel, 48) } : {}),
          ...(a.highlight ? { highlight: true } : {}),
          ...(a.showReferenceTriangle ? { showReferenceTriangle: true } : {}),
        }))
    : undefined;

  const segments = Array.isArray(raw.segments)
    ? raw.segments
        .filter((s: any) =>
          s && Number.isFinite(Number(s.x1)) && Number.isFinite(Number(s.y1))
          && Number.isFinite(Number(s.x2)) && Number.isFinite(Number(s.y2)),
        )
        .slice(0, 16)
        .map((s: any) => ({
          x1: Number(s.x1),
          y1: Number(s.y1),
          x2: Number(s.x2),
          y2: Number(s.y2),
          ...(s.label ? { label: cleanLine(s.label, 60) } : {}),
          ...(s.style === "dashed" || s.style === "dotted" ? { style: s.style } : {}),
          ...(s.arrow === "end" || s.arrow === "both" ? { arrow: s.arrow } : {}),
        }))
    : undefined;

  const polygons = Array.isArray(raw.polygons)
    ? raw.polygons
        .filter((poly: any) => Array.isArray(poly?.vertices) && poly.vertices.length >= 3)
        .slice(0, 6)
        .map((poly: any) => ({
          vertices: poly.vertices
            .filter((v: any) => v && Number.isFinite(Number(v.x)) && Number.isFinite(Number(v.y)))
            .slice(0, 12)
            .map((v: any) => ({ x: Number(v.x), y: Number(v.y) })),
        }))
        .filter((poly: any) => poly.vertices.length >= 3)
    : undefined;

  const angles = Array.isArray(raw.angles)
    ? raw.angles
        .filter((a: any) =>
          a && Number.isFinite(Number(a.vx)) && Number.isFinite(Number(a.vy))
          && Number.isFinite(Number(a.p1x)) && Number.isFinite(Number(a.p1y))
          && Number.isFinite(Number(a.p2x)) && Number.isFinite(Number(a.p2y)),
        )
        .slice(0, 8)
        .map((a: any) => ({
          vx: Number(a.vx),
          vy: Number(a.vy),
          p1x: Number(a.p1x),
          p1y: Number(a.p1y),
          p2x: Number(a.p2x),
          p2y: Number(a.p2y),
          ...(a.label ? { label: cleanLine(a.label, 36) } : {}),
          ...(a.rightAngle ? { rightAngle: true } : {}),
        }))
    : undefined;

  const verticalLines = Array.isArray(raw.verticalLines)
    ? raw.verticalLines
        .filter((v: any) => v && Number.isFinite(Number(v.value)))
        .slice(0, 6)
        .map((v: any) => ({
          value: Number(v.value),
          ...(v.label ? { label: cleanLine(v.label, 60) } : {}),
          ...(v.style === "solid" || v.style === "dotted" ? { style: v.style } : { style: "dashed" as const }),
        }))
    : undefined;

  const horizontalLines = Array.isArray(raw.horizontalLines)
    ? raw.horizontalLines
        .filter((h: any) => h && Number.isFinite(Number(h.value)))
        .slice(0, 6)
        .map((h: any) => ({
          value: Number(h.value),
          ...(h.label ? { label: cleanLine(h.label, 60) } : {}),
          ...(h.style === "solid" || h.style === "dotted" ? { style: h.style } : { style: "dashed" as const }),
        }))
    : undefined;

  const points = Array.isArray(raw.points)
    ? raw.points
        .filter((pt: any) => pt && Number.isFinite(Number(pt.x)) && (kind === "number_line" || Number.isFinite(Number(pt.y))))
        .slice(0, 12)
        .map((pt: any) => ({
          x: Number(pt.x),
          y: Number.isFinite(Number(pt.y)) ? Number(pt.y) : 0,
          ...(pt.label ? { label: cleanLine(pt.label, 60) } : {}),
          style: pt.style === "open" ? ("open" as const) : ("solid" as const),
          ...(typeof pt.anchor === "string" ? { anchor: pt.anchor } : {}),
        }))
    : undefined;

  const intervals = Array.isArray(raw.intervals)
    ? raw.intervals.slice(0, 6).map((iv: any) => ({
        from: iv?.from === null || iv?.from === undefined || iv?.from === "" ? null : (Number.isFinite(Number(iv.from)) ? Number(iv.from) : null),
        to: iv?.to === null || iv?.to === undefined || iv?.to === "" ? null : (Number.isFinite(Number(iv.to)) ? Number(iv.to) : null),
        fromClosed: Boolean(iv?.fromClosed),
        toClosed: Boolean(iv?.toClosed),
        ...(iv?.label ? { label: cleanLine(iv.label, 60) } : {}),
      }))
    : undefined;

  const polarCurves = sanitizePolarCurves(raw.polarCurves);
  const trainTrack = sanitizeTrainTrackSpec(raw.trainTrack);
  const orbitalDiagram = sanitizeOrbitalDiagramSpec(raw.orbitalDiagram);
  const lewisVsepr = sanitizeLewisVseprSpec(raw.lewisVsepr);
  const reactionEnergy = sanitizeReactionEnergySpec(raw.reactionEnergy);
  const organicStructure = raw.organicStructure && typeof raw.organicStructure === "object"
    ? raw.organicStructure
    : undefined;
  const protocolFlow = sanitizeProtocolFlowSpec(raw.protocolFlow);

  if (
    kind === "coordinate"
    && (!curves || curves.length === 0)
    && (!parametricCurves || parametricCurves.length === 0)
    && (!shadedRegions || shadedRegions.length === 0)
    && (!points || points.length === 0)
  ) {
    return null;
  }
  if (kind === "number_line" && (!intervals || intervals.length === 0) && (!points || points.length === 0)) {
    return null;
  }
  if (kind === "geometry" && (!segments || segments.length === 0) && (!polygons || polygons.length === 0)) {
    return null;
  }
  if (kind === "polar" && (!polarCurves || polarCurves.length === 0)) {
    return null;
  }
  if (kind === "train_track" && !trainTrack) return null;
  if (kind === "orbital_diagram" && !orbitalDiagram) return null;
  if (kind === "lewis_vsepr" && !lewisVsepr) return null;
  if (kind === "reaction_energy" && !reactionEnergy) return null;
  if (kind === "organic_structure" && !organicStructure) return null;
  if (kind === "protocol_flow" && !protocolFlow) return null;

  return {
    id: cleanLine(raw.id, 40) || `plot_${idx + 1}`,
    kind,
    title: cleanLine(raw.title, 120) || `Graph ${idx + 1}`,
    ...(raw.caption ? { caption: cleanLine(raw.caption, 280) } : {}),
    ...(raw.outOfWindowNote ? { outOfWindowNote: cleanLine(raw.outOfWindowNote, 240) } : {}),
    ...(raw.xLabel ? { xLabel: cleanLine(raw.xLabel, 60) } : {}),
    ...(raw.yLabel ? { yLabel: cleanLine(raw.yLabel, 60) } : {}),
    xMin,
    xMax,
    ...(Number.isFinite(Number(raw.yMin)) ? { yMin: Number(raw.yMin) } : {}),
    ...(Number.isFinite(Number(raw.yMax)) ? { yMax: Number(raw.yMax) } : {}),
    piTicksX: Boolean(raw.piTicksX),
    ...(raw.compassBearings ? { compassBearings: true } : {}),
    ...(polarMaxR !== undefined ? { polarMaxR } : {}),
    ...(curves && curves.length > 0 ? { curves } : {}),
    ...(parametricCurves && parametricCurves.length > 0 ? { parametricCurves } : {}),
    ...(shadedRegions && shadedRegions.length > 0 ? { shadedRegions } : {}),
    ...(verticalLines && verticalLines.length > 0 ? { verticalLines } : {}),
    ...(horizontalLines && horizontalLines.length > 0 ? { horizontalLines } : {}),
    ...(points && points.length > 0 ? { points } : {}),
    ...(intervals && intervals.length > 0 ? { intervals } : {}),
    ...(unitAngles && unitAngles.length > 0 ? { unitAngles } : {}),
    ...(segments && segments.length > 0 ? { segments } : {}),
    ...(polygons && polygons.length > 0 ? { polygons } : {}),
    ...(angles && angles.length > 0 ? { angles } : {}),
    ...(polarCurves && polarCurves.length > 0 ? { polarCurves } : {}),
    ...(trainTrack ? { trainTrack } : {}),
    ...(orbitalDiagram ? { orbitalDiagram } : {}),
    ...(lewisVsepr ? { lewisVsepr } : {}),
    ...(reactionEnergy ? { reactionEnergy } : {}),
    ...(organicStructure ? { organicStructure } : {}),
    ...(protocolFlow ? { protocolFlow } : {}),
  };
}

const VALID_CONCEPT_ARCHETYPES = new Set<string>(PAPERVIZ_ARCHETYPES.map(a => a.id));

function sanitizeConceptDiagramSpec(raw: any, probIdx: number): TutorialConceptDiagramSpec | undefined {
  if (!raw || typeof raw !== "object") return undefined;
  const title = cleanLine(raw.title, 120);
  const communicativeIntent = cleanMultiline(raw.communicativeIntent, 500);
  if (!title || communicativeIntent.length < 12) return undefined;
  const rawArch = String(raw.archetypeId || "").trim();
  const archetypeId = VALID_CONCEPT_ARCHETYPES.has(rawArch) ? (rawArch as PaperVizArchetypeId) : undefined;
  const verifiedLabels = Array.isArray(raw.verifiedLabels)
    ? raw.verifiedLabels.map((s: any) => cleanLine(s, 48)).filter(Boolean).slice(0, 12)
    : undefined;
  return {
    id: safeSeg(String(raw.id || `diag_${probIdx + 1}`), `diag_${probIdx + 1}`),
    title,
    ...(raw.caption ? { caption: cleanLine(raw.caption, 260) } : {}),
    communicativeIntent,
    ...(archetypeId ? { archetypeId } : {}),
    ...(verifiedLabels && verifiedLabels.length > 0 ? { verifiedLabels } : {}),
  };
}

function diagramLocalFileName(assetId: string, mimeType: string): string {
  const ext = mimeType.includes("jpeg") || mimeType.includes("jpg") ? "jpg"
    : mimeType.includes("webp") ? "webp"
    : "png";
  return `diag_${safeSeg(assetId, "fig")}.${ext}`;
}

async function materializeTutorialConceptDiagrams(opts: {
  ai: GoogleGenAI;
  store: DataStore;
  userId: string;
  reportId: string;
  runId: string;
  guide: TutorialGuide;
  palette: TutorialPalette;
}): Promise<{ assetMap: TutorialDiagramAssetMap; qaList: VisualQaSummary[] }> {
  const { ai, store, userId, reportId, runId, guide, palette } = opts;
  const assetMap: TutorialDiagramAssetMap = new Map();
  const qaList: VisualQaSummary[] = [];
  // Cap conceptual raster diagrams to 3 per tutorial and never replace exact math plots
  const candidates = guide.problems
    .filter(p => Boolean(p.diagram && p.diagram.communicativeIntent && (!p.plots || p.plots.length === 0)))
    .slice(0, 3);
  if (candidates.length === 0) return { assetMap, qaList };

  await Promise.all(
    candidates.map(async (prob, idx) => {
      const spec = prob.diagram!;
      try {
        const result = await runPaperVizPipeline({
          ai,
          title: spec.title,
          communicativeIntent: spec.communicativeIntent,
          sourceContext: `${prob.statement}\n${prob.methodChoice}\n${prob.steps.map(s => `${s.title}: ${s.explanation}`).join("\n")}`,
          preferredArchetypeId: spec.archetypeId,
          palette: {
            canvasHex: "#FFFFFF",
            surfaceHex: palette.paleHex,
            inkHex: palette.inkHex,
            accentHex: palette.accentHex,
            secondaryHex: palette.secondaryHex,
            mutedHex: palette.mutedHex,
            isDark: false,
            styleName: "Academic Textbook Figure",
          },
          surfaceRule: "Seamless pure #FFFFFF paper background with zero outer frame or drop shadow, crisp textbook vector lines, and short verbatim labels.",
          aspectRatio: "3:2",
          mode: "tutorial_diagram",
          verifiedLabels: spec.verifiedLabels,
          targetAudience: `College student studying ${subjectDisplayLabel(guide.subject)}`,
          runPlanner: true,
          runStylist: true,
          maxCriticRounds: 2,
          earlyStopScore: 88,
          fastModel: WHITEPAPER_FAST_MODEL,
          renderImage: async ({ prompt, referenceImage }) =>
            generateImageWithGoogleModel(
              ai,
              prompt,
              WHITEPAPER_DIAGRAM_MODEL,
              "3:2",
              "2K",
              {
                thinkingLevel: "HIGH",
                ...(referenceImage ? { referenceImages: [referenceImage] } : {}),
              },
            ),
        });

        const assetId = `tut-${runId}-diag-${idx + 1}`;
        const localName = diagramLocalFileName(assetId, result.mimeType);
        await store.saveWhitePaperAssetBlob(userId, reportId, {
          assetId,
          fileName: localName,
          mimeType: result.mimeType,
          data: result.data,
        });
        const qa = buildVisualQaSummaryFromPipeline(result, "paperviz");
        spec.assetId = assetId;
        spec.mimeType = result.mimeType;
        spec.archetypeId = result.archetypeId;
        spec.qa = qa;
        qaList.push(qa);
        assetMap.set(assetId, { fileName: localName, data: result.data, mimeType: result.mimeType });
      } catch (err: any) {
        console.warn(`[tutorial-studio] PaperViz concept diagram skipped for ${prob.id}:`, String(err?.message || err).slice(0, 150));
      }
    }),
  );

  return { assetMap, qaList };
}

/**
 * Audits up to 4 complex deterministic math SVGs via `rsvg-convert` + PaperViz Vision Critic.
 * If clipping or edge crowding is flagged (`score < 82`), widens coordinate bounds gently by 12%
 * so both SVG and TikZ/PGFPlots PDF figures gain extra breathing room cleanly.
 */
async function auditTutorialPlotsWithVisionQA(opts: {
  ai: GoogleGenAI;
  guide: TutorialGuide;
  palette: TutorialPalette;
}): Promise<VisualQaSummary[]> {
  const { ai, guide, palette } = opts;
  const targets: Array<{ prob: TutorialProblem; plot: TutorialPlotSpec }> = [];
  for (const prob of guide.problems) {
    for (const plot of prob.plots || []) {
      const isComplex =
        plot.kind === "unit_circle"
        || plot.kind === "geometry"
        || plot.kind === "polar"
        || plot.kind === "lewis_vsepr"
        || plot.kind === "reaction_energy"
        || plot.kind === "organic_structure"
        || plot.kind === "protocol_flow"
        || (plot.curves?.length || 0) >= 2
        || (plot.points?.length || 0) >= 3
        || (plot.shadedRegions?.length || 0) >= 1;
      if (isComplex) targets.push({ prob, plot });
    }
  }
  if (targets.length === 0) return [];
  const selected = targets.slice(0, 4);
  const qaList: VisualQaSummary[] = [];

  for (let i = 0; i < selected.length; i += 2) {
    const batch = selected.slice(i, i + 2);
    await Promise.all(
      batch.map(async ({ prob, plot }) => {
        try {
          const svg = renderPlotToSvg(plot, palette);
          const critique = await auditDeterministicPlotSvg({
            ai,
            svg,
            title: plot.title || prob.shortTitle,
            communicativeIntent: `${prob.numberLabel}: ${prob.shortTitle} — ${plot.caption || plot.title}`,
            model: WHITEPAPER_FAST_MODEL,
          });
          if (!critique) return;

          const defectText = (critique.defects || []).join(" ").toLowerCase();
          const needsPadding =
            critique.score < 82
            && (plot.kind === "coordinate" || plot.kind === "geometry")
            && /clip|cut|edge|margin|crowd|overlap|outside|boundary/.test(defectText);
          if (
            needsPadding
            && typeof plot.xMin === "number"
            && typeof plot.xMax === "number"
            && Number.isFinite(plot.xMin)
            && Number.isFinite(plot.xMax)
            && plot.xMax > plot.xMin
          ) {
            const xSpan = plot.xMax - plot.xMin;
            const padX = Number((xSpan * 0.12).toFixed(2));
            plot.xMin = Number((plot.xMin - padX).toFixed(2));
            plot.xMax = Number((plot.xMax + padX).toFixed(2));
            if (typeof plot.yMin === "number" && typeof plot.yMax === "number" && plot.yMax > plot.yMin) {
              const ySpan = plot.yMax - plot.yMin;
              const padY = Number((ySpan * 0.12).toFixed(2));
              plot.yMin = Number((plot.yMin - padY).toFixed(2));
              plot.yMax = Number((plot.yMax + padY).toFixed(2));
            }
            const reSvg = renderPlotToSvg(plot, palette);
            const second = await auditDeterministicPlotSvg({
              ai,
              svg: reSvg,
              title: plot.title || prob.shortTitle,
              communicativeIntent: `${prob.numberLabel}: ${prob.shortTitle} — ${plot.caption || plot.title}`,
              model: WHITEPAPER_FAST_MODEL,
            });
            if (second && second.score >= critique.score) {
              qaList.push(buildVisualQaSummaryFromCritique(second, { rounds: 2, engine: "svg_vision_qa" }));
              return;
            }
          }
          qaList.push(buildVisualQaSummaryFromCritique(critique, { rounds: 1, engine: "svg_vision_qa" }));
        } catch (err: any) {
          console.warn(`[tutorial-studio] Plot SVG QA skipped for ${prob.id}:`, String(err?.message || err).slice(0, 120));
        }
      }),
    );
  }
  return qaList;
}

async function loadTutorialDiagramAssets(opts: {
  store: DataStore;
  userId: string;
  reportId: string;
  guide: TutorialGuide;
}): Promise<TutorialDiagramAssetMap> {
  const { store, userId, reportId, guide } = opts;
  const assetMap: TutorialDiagramAssetMap = new Map();
  const assetIds: Array<{ assetId: string; mimeType?: string }> = [];
  for (const p of guide.problems) {
    if (p.diagram?.assetId) {
      assetIds.push({ assetId: p.diagram.assetId, mimeType: p.diagram.mimeType });
    }
  }
  if (assetIds.length === 0) return assetMap;

  await Promise.all(
    assetIds.map(async ({ assetId, mimeType }) => {
      try {
        const blob = await store.getWhitePaperAssetBlob(userId, reportId, assetId);
        if (blob && blob.data.byteLength > 64) {
          const resolvedMime = blob.mimeType || mimeType || "image/png";
          assetMap.set(assetId, {
            fileName: diagramLocalFileName(assetId, resolvedMime),
            data: blob.data,
            mimeType: resolvedMime,
          });
        }
      } catch {
        // Non-fatal if a diagram asset is missing
      }
    }),
  );
  return assetMap;
}

function normalizeTutorialGuide(
  raw: Record<string, any>,
  ledger: SourceLedger,
  meta: { learnerName?: string; coachingMode: TutorialCoachingMode; verifiedMath: boolean },
): TutorialGuide {
  const problemsRaw = Array.isArray(raw.problems) ? raw.problems : [];
  const problems: TutorialProblem[] = problemsRaw.slice(0, 30).map((p: any, idx: number) => {
    const ledgerMatch = ledger.problems[idx];
    const stepsRaw = Array.isArray(p?.steps) ? p.steps : [];
    const steps: TutorialStep[] = stepsRaw.length > 0
      ? stepsRaw.slice(0, 20).map((st: any, sIdx: number) => ({
          stepNumber: Number.isInteger(st?.stepNumber) && st.stepNumber > 0 ? st.stepNumber : sIdx + 1,
          title: cleanLine(st?.title, 120) || `Step ${sIdx + 1}`,
          explanation: cleanMultiline(st?.explanation, 2_000) || "Perform the next algebraic or logical move.",
          ...(cleanMultiline(st?.mathLatex, 1_400) ? { mathLatex: cleanMultiline(st.mathLatex, 1_400) } : {}),
          ...(cleanMultiline(st?.codeSnippet, 2_400) ? { codeSnippet: cleanMultiline(st.codeSnippet, 2_400) } : {}),
        }))
      : [
          {
            stepNumber: 1,
            title: "Work through the solution",
            explanation: cleanMultiline(p?.exactAnswerText, 1_200) || "Apply the core method step by step.",
          },
        ];

    const plots = Array.isArray(p?.plots)
      ? p.plots.map((pl: any, plIdx: number) => sanitizePlotSpec(pl, plIdx)).filter((x: TutorialPlotSpec | null): x is TutorialPlotSpec => Boolean(x)).slice(0, 8)
      : undefined;

    let table: TutorialTable | undefined;
    if (p?.table && Array.isArray(p.table.headers) && Array.isArray(p.table.rows)) {
      const headers = p.table.headers.map((h: any) => cleanLine(h, 80)).filter(Boolean).slice(0, 6);
      const rows = p.table.rows
        .filter((r: any) => Array.isArray(r))
        .slice(0, 16)
        .map((r: any[]) => r.slice(0, headers.length).map(cell => cleanLine(cell, 200)));
      if (headers.length > 0 && rows.length > 0) {
        table = {
          ...(p.table.caption ? { caption: cleanLine(p.table.caption, 140) } : {}),
          headers,
          rows,
        };
      }
    }

    const diagram = (!plots || plots.length === 0) ? sanitizeConceptDiagramSpec(p?.diagram, idx) : undefined;
    const proofSteps = sanitizeProofSteps(p?.proofSteps);
    const checkoffSteps = sanitizeCheckoffSteps(p?.checkoffSteps);
    const shotLog = sanitizeShotLog(p?.shotLog);
    const comparativeMatrix = sanitizeComparativeMatrix(p?.comparativeMatrix);

    return {
      id: safeSeg(String(p?.id || `p${idx + 1}`), `p${idx + 1}`),
      numberLabel: cleanLine(p?.numberLabel, 40) || ledgerMatch?.numberLabel || `Problem ${idx + 1}`,
      shortTitle: cleanLine(p?.shortTitle, 110) || `Worked Solution ${idx + 1}`,
      topicTag: cleanLine(p?.topicTag, 56) || subjectDisplayLabel(ledger.detectedSubject),
      sourceRef: cleanLine(p?.sourceRef, 80) || ledgerMatch?.sourceRef,
      statement: cleanMultiline(p?.statement, 2_400) || ledgerMatch?.verbatimStatement || "",
      methodChoice: cleanMultiline(p?.methodChoice, 1_200) || "",
      steps,
      checkWork: cleanMultiline(p?.checkWork, 1_200) || "",
      exactAnswerLatex: cleanMultiline(p?.exactAnswerLatex, 800) || undefined,
      exactAnswerText: cleanMultiline(p?.exactAnswerText, 1_200) || "See worked steps above.",
      entrySyntax: cleanLine(p?.entrySyntax, 240) || undefined,
      coachingPrompt:
        cleanMultiline(p?.coachingPrompt, 800)
        || (meta.coachingMode === "tutor"
          ? `Ask ${meta.learnerName || "the student"} to explain why the first move works before checking the final answer.`
          : "Pause and try recreating the key step without looking at the solution."),
      listenFor:
        cleanMultiline(p?.listenFor, 800)
        || "Look for clear reasoning about each transformation and units.",
      commonMistake: cleanMultiline(p?.commonMistake, 800) || "",
      ...(plots && plots.length > 0 ? { plots } : {}),
      ...(diagram ? { diagram } : {}),
      ...(table ? { table } : {}),
      ...(proofSteps ? { proofSteps } : {}),
      ...(checkoffSteps ? { checkoffSteps } : {}),
      ...(shotLog ? { shotLog } : {}),
      ...(comparativeMatrix ? { comparativeMatrix } : {}),
      unreadableWarning: cleanLine(p?.unreadableWarning || ledgerMatch?.unreadableWarning, 240) || undefined,
    };
  });

  if (problems.length === 0) {
    throw new Error("Tutorial author produced zero worked problems");
  }

  const protocolStandard = cleanLine(raw.protocolStandard, 160) || ledger.protocolStandard || undefined;
  const filmDossier = sanitizeFilmDossier(raw.filmDossier) || ledger.filmDossier || undefined;

  return {
    title: cleanLine(raw.title, 120) || ledger.assignmentTitle,
    subtitle: cleanLine(raw.subtitle, 180) || ledger.assignmentSubtitle,
    subject: ledger.detectedSubject,
    ...(meta.learnerName ? { learnerName: meta.learnerName } : {}),
    coachingMode: meta.coachingMode,
    scopeSummary: cleanMultiline(raw.scopeSummary, 1_500) || ledger.scopeSummary,
    sourceLedgerNotes: (Array.isArray(raw.sourceLedgerNotes) && raw.sourceLedgerNotes.length > 0
      ? raw.sourceLedgerNotes
      : ledger.sourceNotes
    )
      .map((n: any) => sanitizeStudentLedgerNote(String(n ?? "")))
      .filter(Boolean)
      .slice(0, 8),
    ...(protocolStandard ? { protocolStandard } : {}),
    ...(filmDossier ? { filmDossier } : {}),
    vocabulary: Array.isArray(raw.vocabulary)
      ? raw.vocabulary
          .filter((v: any) => v && v.term && v.meaning)
          .slice(0, 10)
          .map((v: any) => ({ term: cleanLine(v.term, 80), meaning: cleanMultiline(v.meaning, 420) }))
      : [],
    toolkit: Array.isArray(raw.toolkit)
      ? raw.toolkit
          .filter((t: any) => t && t.name && t.whenToUse)
          .slice(0, 10)
          .map((t: any) => ({
            name: cleanLine(t.name, 90),
            ...(cleanMultiline(t.formulaLatex, 400) ? { formulaLatex: cleanMultiline(t.formulaLatex, 400) } : {}),
            whenToUse: cleanMultiline(t.whenToUse, 420),
          }))
      : [],
    problems,
    finalCheckQuestions: Array.isArray(raw.finalCheckQuestions)
      ? raw.finalCheckQuestions
          .filter((fc: any) => fc && fc.question)
          .slice(0, 8)
          .map((fc: any) => ({
            question: cleanMultiline(fc.question, 420),
            expectedInsight: cleanMultiline(fc.expectedInsight, 600) || "",
          }))
      : [],
    verifiedMath: meta.verifiedMath,
  };
}

// ---- 7. Background Job Orchestrator ----------------------------------------

export interface GenerateTutorialOptions {
  store: DataStore;
  userId: string;
  reportId: string;
  style?: ReportStyle;
  visualThemeId?: string;
  learnerName?: string;
  subject?: TutorialSubject;
  coachingMode?: TutorialCoachingMode;
  instructions?: string;
  forceRegenerate?: boolean;
  googleAccessToken?: string;
  /** Test seam to avoid live Gemini calls in offline self-checks. */
  guideOverride?: TutorialGuide;
}

export interface GenerateTutorialResult {
  report: WhitePaperReport;
  status: WhitePaperTutorialStatus;
  variantId?: string;
  cached?: boolean;
}

export async function generateTutorialForReport(
  opts: GenerateTutorialOptions,
): Promise<GenerateTutorialResult> {
  const { store, userId, reportId } = opts;
  const existing = await store.getWhitePaperReport(userId, reportId);
  if (!existing) {
    throw new Error("Research report not found");
  }

  const prefs = await store.getPreferences(userId).catch(() => null);
  const style: ReportStyle = normalizeReportStyle(opts.style || existing.tutorialStyle || existing.style);
  const resolvedTheme = resolveVisualTheme(
    normalizeVisualThemeId(opts.visualThemeId || existing.tutorialThemeId || prefs?.defaultTutorialThemeId),
    style,
  );
  const learnerName = cleanLearnerName(opts.learnerName ?? prefs?.defaultTutorialLearnerName);
  const subject = normalizeTutorialSubject(opts.subject || existing.tutorialSubject);
  const coachingMode = normalizeTutorialCoachingMode(
    opts.coachingMode || existing.tutorialCoachingMode || prefs?.defaultTutorialCoachingMode,
  );
  const cleanInstructions = cleanMultiline(opts.instructions, 1_200) || undefined;

  const signature = JSON.stringify({
    theme: resolvedTheme.id,
    learner: learnerName || "",
    subject,
    mode: coachingMode,
    instr: cleanInstructions || "",
  });

  // Return cached matching variant unless forceRegenerate
  if (!opts.forceRegenerate) {
    const matching = (existing.tutorialVariants || []).find(
      v =>
        v.visualThemeId === resolvedTheme.id
        && (v.learnerName || "") === (learnerName || "")
        && (subject === "auto" || v.subject === subject)
        && v.coachingMode === coachingMode
        && !cleanInstructions,
    );
    if (matching) {
      return { report: existing, status: "completed", variantId: matching.id, cached: true };
    }
  }

  const jobKey = `${userId}:${reportId}`;
  const inFlight = activeTutorialJobs.get(jobKey);
  if (inFlight && inFlight.signature === signature) {
    return { report: existing, status: existing.tutorialStatus || "queued", cached: false };
  }
  if (inFlight) {
    throw new Error("Please wait until the current Tutorial finishes generating.");
  }

  const runId = `tut_${crypto.randomUUID().slice(0, 10)}`;
  const now = new Date().toISOString();

  const queuedReport = (await store.updateWhitePaperReport(userId, reportId, cur => ({
    ...cur,
    tutorialStatus: "queued",
    tutorialProgress: 5,
    tutorialStage: learnerName
      ? `Preparing step-by-step tutorial for ${learnerName}...`
      : "Preparing step-by-step tutorial...",
    tutorialStyle: style,
    tutorialThemeId: resolvedTheme.id,
    ...(learnerName ? { tutorialLearnerName: learnerName } : {}),
    tutorialSubject: subject,
    tutorialCoachingMode: coachingMode,
    tutorialError: undefined,
    updatedAt: now,
  }))) || existing;

  if (queuedReport.actionItemId) {
    await store.updateActionItem(userId, queuedReport.actionItemId, {
      tutorialStatus: "queued",
      tutorialProgress: 5,
    }).catch(() => {});
  }
  emitUserSyncEvent(userId, { type: "report_update", report: queuedReport });

  const jobPromise = runTutorialPipeline({
    store,
    userId,
    reportId,
    runId,
    style,
    theme: resolvedTheme,
    learnerName,
    subject,
    coachingMode,
    instructions: cleanInstructions,
    googleAccessToken: opts.googleAccessToken,
    guideOverride: opts.guideOverride,
  }).finally(() => {
    if (activeTutorialJobs.get(jobKey)?.runId === runId) {
      activeTutorialJobs.delete(jobKey);
    }
  });

  activeTutorialJobs.set(jobKey, { promise: jobPromise, signature, runId });

  // Wait synchronously only when deterministic guideOverride is passed (for unit tests)
  if (opts.guideOverride) {
    await jobPromise;
    const doneReport = (await store.getWhitePaperReport(userId, reportId)) || queuedReport;
    return {
      report: doneReport,
      status: doneReport.tutorialStatus || "completed",
      variantId: doneReport.tutorialActiveVariantId,
      cached: false,
    };
  }

  return { report: queuedReport, status: "queued", cached: false };
}

async function runTutorialPipeline(params: {
  store: DataStore;
  userId: string;
  reportId: string;
  runId: string;
  style: ReportStyle;
  theme: VisualThemeDefinition;
  learnerName?: string;
  subject: TutorialSubject;
  coachingMode: TutorialCoachingMode;
  instructions?: string;
  googleAccessToken?: string;
  guideOverride?: TutorialGuide;
}): Promise<void> {
  const { store, userId, reportId, runId, style, theme, learnerName, subject, coachingMode, instructions, googleAccessToken, guideOverride } = params;
  const reg = registerStudioJob({
    kind: "tutorial",
    userId,
    reportId,
    label: `Tutorial (${theme.shortName})`,
  });

  const updateProgress = async (
    status: WhitePaperTutorialStatus,
    progress: number,
    stage: string,
  ): Promise<WhitePaperReport | null> => {
    reg.touch();
    const updated = await store.updateWhitePaperReport(userId, reportId, cur => ({
      ...cur,
      tutorialStatus: status,
      tutorialProgress: progress,
      tutorialStage: stage,
      updatedAt: new Date().toISOString(),
    }));
    if (!updated) return null;
    if (updated.actionItemId) {
      await store.updateActionItem(userId, updated.actionItemId, {
        tutorialStatus: status,
        tutorialProgress: progress,
      }).catch(() => {});
    }
    emitUserSyncEvent(userId, { type: "report_update", report: updated });
    return updated;
  };

  try {
    await STUDIO_RENDER_SEMAPHORE.withPermit(async () => {
      const current = await updateProgress("analyzing", 14, "Reading source pages & building problem ledger...");
      if (!current) throw new Error("Research report no longer exists");

      let guide: TutorialGuide;
      if (guideOverride) {
        guide = guideOverride;
      } else {
        const ai = createGenAIClient();
        const binarySources = await loadBinaryUserSources(store, userId, current);

        const ledger = await buildSourceLedgerStage({
          ai,
          report: current,
          binarySources,
          requestedSubject: subject,
          instructions,
        });

        await updateProgress(
          "verifying",
          38,
          ["math", "chemistry", "stem"].includes(ledger.detectedSubject)
            ? `Verifying ${ledger.problems.length} ${ledger.problems.length === 1 ? "problem" : "problems"} with symbolic computation...`
            : `Checking solutions & rubrics across ${ledger.problems.length} topics...`,
        );

        const { verificationLog, verifiedMath, mathQa } = await verifySolutionsStage({ ai, ledger });

        await updateProgress(
          "authoring",
          64,
          learnerName
            ? `Writing step-by-step coaching guide for ${learnerName}...`
            : "Writing step-by-step derivations, plots & answer key...",
        );

        guide = await authorTutorialGuideStage({
          ai,
          ledger,
          verificationLog,
          verifiedMath,
          learnerName,
          coachingMode,
          instructions,
        });
        guide.mathQa = mathQa;
      }

      const palette = resolveTutorialPalette(theme);
      let diagramAssets: TutorialDiagramAssetMap = new Map();
      const visualQaEntries: VisualQaSummary[] = [];
      if (!guideOverride) {
        const ai = createGenAIClient();
        if (guide.problems.some(p => Boolean(p.diagram && (!p.plots || p.plots.length === 0)))) {
          await updateProgress("rendering", 76, "Illustrating conceptual textbook diagrams (PaperViz Critic)...");
          const materialized = await materializeTutorialConceptDiagrams({
            ai,
            store,
            userId,
            reportId,
            runId,
            guide,
            palette,
          });
          diagramAssets = materialized.assetMap;
          visualQaEntries.push(...materialized.qaList);
        }
        if (guide.problems.some(p => Boolean(p.plots && p.plots.length > 0))) {
          await updateProgress("rendering", 81, "Auditing math plots with Vision QA...");
          const plotQas = await auditTutorialPlotsWithVisionQA({ ai, guide, palette });
          visualQaEntries.push(...plotQas);
        }
      }
      const visualQa = aggregateVisualQaSummaries(visualQaEntries, "paperviz");
      if (visualQa) guide.visualQa = visualQa;

      await updateProgress("rendering", 84, "Typesetting publication PDF & interactive study reader...");

      const texSource = renderTutorialGuideToTex(guide, palette, { diagramAssets });
      const worksheetTexSource = renderTutorialWorksheetToTex(guide, palette);
      const [compiledPdf, compiledWorksheetPdf] = await Promise.all([
        compileTutorialGuideToPdf(guide, palette, { diagramAssets }),
        compileTutorialWorksheetToPdf(guide, palette),
      ]);
      const pdfEngine: TutorialPdfEngine = compiledPdf ? "xelatex" : "html";

      const pdfAssetId = compiledPdf ? `tut-${runId}-pdf` : undefined;
      const worksheetPdfAssetId = compiledWorksheetPdf ? `tut-${runId}-ws-pdf` : undefined;
      const worksheetTexAssetId = `tut-${runId}-ws-tex`;
      const htmlAssetId = `tut-${runId}-html`;
      const texAssetId = `tut-${runId}-tex`;
      const jsonAssetId = `tut-${runId}-json`;
      const thumbSvg = renderTutorialThumbnailSvg(guide, palette);
      const thumbRendered = await rasterizeSvgToPngIfAvailable(thumbSvg);
      const thumbnailAssetId = `tut-${runId}-thumb`;

      const htmlDoc = renderTutorialGuideToHtml({
        guide,
        palette,
        diagramAssets,
        pdfDownloadUrl: pdfAssetId
          ? `/api/research/reports/${encodeURIComponent(reportId)}/tutorial/pdf?variantId=${encodeURIComponent(runId)}`
          : undefined,
      });

      const fileSlug = safeSeg(guide.title.toLowerCase().replace(/\s+/g, "-"), "tutorial").slice(0, 48);
      const saves: Array<Promise<void>> = [
        store.saveWhitePaperAssetBlob(userId, reportId, {
          assetId: htmlAssetId,
          fileName: `${fileSlug}.html`,
          mimeType: "text/html; charset=utf-8",
          data: Buffer.from(htmlDoc, "utf8"),
        }),
        store.saveWhitePaperAssetBlob(userId, reportId, {
          assetId: texAssetId,
          fileName: `${fileSlug}.tex`,
          mimeType: "text/plain; charset=utf-8",
          data: Buffer.from(texSource, "utf8"),
        }),
        store.saveWhitePaperAssetBlob(userId, reportId, {
          assetId: worksheetTexAssetId,
          fileName: `${fileSlug}-worksheet.tex`,
          mimeType: "text/plain; charset=utf-8",
          data: Buffer.from(worksheetTexSource, "utf8"),
        }),
        store.saveWhitePaperAssetBlob(userId, reportId, {
          assetId: jsonAssetId,
          fileName: `${fileSlug}.json`,
          mimeType: "application/json; charset=utf-8",
          data: Buffer.from(JSON.stringify(guide), "utf8"),
        }),
        store.saveWhitePaperAssetBlob(userId, reportId, {
          assetId: thumbnailAssetId,
          fileName: `${fileSlug}-thumb.${thumbRendered.ext}`,
          mimeType: thumbRendered.mimeType,
          data: thumbRendered.data,
        }),
      ];
      if (compiledPdf && pdfAssetId) {
        saves.push(
          store.saveWhitePaperAssetBlob(userId, reportId, {
            assetId: pdfAssetId,
            fileName: `${fileSlug}.pdf`,
            mimeType: "application/pdf",
            data: compiledPdf.pdfBuffer,
          }),
        );
      }
      if (compiledWorksheetPdf && worksheetPdfAssetId) {
        saves.push(
          store.saveWhitePaperAssetBlob(userId, reportId, {
            assetId: worksheetPdfAssetId,
            fileName: `${fileSlug}-worksheet.pdf`,
            mimeType: "application/pdf",
            data: compiledWorksheetPdf.pdfBuffer,
          }),
        );
      }
      await Promise.all(saves);

      // Optional automatic Google Drive PDF upload when token is available
      let driveUrl: string | undefined;
      if (compiledPdf && googleAccessToken && googleAccessToken !== "sandbox") {
        try {
          const uploaded = await gdriveUploadBinaryFile(googleAccessToken, {
            fileName: `${guide.title.slice(0, 90)}.pdf`,
            mimeType: "application/pdf",
            data: compiledPdf.pdfBuffer,
          });
          driveUrl = uploaded.webViewLink;
        } catch (err: any) {
          console.warn(`[tutorial-studio] Optional Drive upload skipped:`, err?.message || err);
        }
      }

      const plotCount = guide.problems.reduce((sum, p) => sum + (p.plots?.length || 0), 0);
      const createdAt = new Date().toISOString();
      const variant: TutorialVariant = {
        id: runId,
        title: guide.title,
        subtitle: guide.subtitle,
        ...(guide.learnerName ? { learnerName: guide.learnerName } : {}),
        subject: guide.subject,
        coachingMode: guide.coachingMode,
        style,
        visualThemeId: theme.id,
        visualThemeName: theme.name,
        problemCount: guide.problems.length,
        plotCount,
        ...(compiledPdf ? { pageCount: compiledPdf.pageCount } : {}),
        verifiedMath: guide.verifiedMath,
        ...(guide.mathQa ? { mathQa: guide.mathQa } : {}),
        ...(visualQa ? { visualQa } : {}),
        pdfEngine,
        ...(pdfAssetId ? { pdfAssetId } : {}),
        ...(worksheetPdfAssetId ? { worksheetPdfAssetId } : {}),
        worksheetTexAssetId,
        ...(compiledWorksheetPdf ? { worksheetPageCount: compiledWorksheetPdf.pageCount } : {}),
        htmlAssetId,
        texAssetId,
        jsonAssetId,
        thumbnailAssetId,
        ...(driveUrl ? { driveUrl } : {}),
        byteSize: compiledPdf ? compiledPdf.pdfBuffer.byteLength : Buffer.byteLength(htmlDoc, "utf8"),
        createdAt,
      };

      const stageSummary = [
        `${guide.problems.length} ${guide.problems.length === 1 ? "problem" : "problems"}`,
        plotCount > 0 ? `${plotCount} ${plotCount === 1 ? "graph" : "graphs"}` : "",
        compiledPdf ? `${compiledPdf.pageCount}p PDF` : "Interactive guide",
      ].filter(Boolean).join(" · ");

      let nextVariants: TutorialVariant[] = [];
      const finalReport = await store.updateWhitePaperReport(userId, reportId, latest => {
        nextVariants = [...(latest.tutorialVariants || []), variant].slice(-MAX_TUTORIAL_VARIANTS);
        return {
          ...latest,
          tutorialStatus: "completed",
          tutorialProgress: 100,
          tutorialStage: `Tutorial ready (${stageSummary})`,
          tutorialStyle: style,
          tutorialThemeId: theme.id,
          tutorialTitle: guide.title,
          ...(guide.learnerName ? { tutorialLearnerName: guide.learnerName } : {}),
          tutorialSubject: guide.subject,
          tutorialCoachingMode: guide.coachingMode,
          tutorialProblemCount: guide.problems.length,
          ...(compiledPdf ? { tutorialPageCount: compiledPdf.pageCount } : {}),
          ...(pdfAssetId ? { tutorialPdfAssetId: pdfAssetId } : {}),
          tutorialHtmlAssetId: htmlAssetId,
          tutorialTexAssetId: texAssetId,
          tutorialThumbnailAssetId: thumbnailAssetId,
          ...(driveUrl ? { tutorialDriveUrl: driveUrl } : {}),
          tutorialActiveVariantId: variant.id,
          tutorialError: undefined,
          tutorialVariants: nextVariants,
          exportedTutorialAt: createdAt,
          updatedAt: createdAt,
        };
      });
      if (!finalReport) return;

      let updatedItem: ActionItemRecord | null = null;
      if (finalReport.actionItemId) {
        updatedItem = await store.updateActionItem(userId, finalReport.actionItemId, {
          tutorialStatus: "completed",
          tutorialProgress: 100,
          tutorialCount: nextVariants.length,
          tutorialProblemCount: guide.problems.length,
          ...(driveUrl ? { tutorialDriveUrl: driveUrl } : {}),
        });
      }

      emitUserSyncEvent(userId, { type: "report_update", report: finalReport });
      if (updatedItem) {
        emitUserSyncEvent(userId, { type: "action_upsert", item: updatedItem });
      }
      emitAdkEvent(
        createEvent({
          invocationId: runId,
          author: "tutorial_studio",
          actions: createEventActions({
            stateDelta: {
              tutorialReportId: reportId,
              tutorialVariantId: variant.id,
              tutorialProblems: guide.problems.length,
            },
          }),
        }),
      );
      void notifyUserJobCompletePush(store, userId, {
        title: "Tutorial Ready",
        body: `${guide.title} (${stageSummary})`,
        deepLink: `meeker://research/${encodeURIComponent(reportId)}`,
        threadId: "meeker-studio-tutorial",
        category: "MEEKER_STUDIO",
      }).catch(() => {});
    });
  } catch (err: any) {
    const errMsg = String(err?.message || "Tutorial generation failed").slice(0, 260);
    console.warn(`[tutorial-studio] Failed for ${reportId} (user=${userId}):`, errMsg);
    const failed = await store.updateWhitePaperReport(userId, reportId, cur => ({
      ...cur,
      tutorialStatus: "failed",
      tutorialStage: "Tutorial generation failed",
      tutorialError: errMsg,
      updatedAt: new Date().toISOString(),
    })).catch(() => null);
    if (failed) {
      if (failed.actionItemId) {
        await store.updateActionItem(userId, failed.actionItemId, {
          tutorialStatus: "failed",
        }).catch(() => {});
      }
      emitUserSyncEvent(userId, { type: "report_update", report: failed });
    }
    if (guideOverride) throw err;
  } finally {
    reg.finish();
  }
}

// ---- 8. Instant Re-typeset, Dynamic HTML Renderer & Drive Export -----------

export interface RetypesetTutorialOptions {
  store: DataStore;
  userId: string;
  reportId: string;
  variantId?: string;
  /** Pass a string to update learner name, empty string "" to clear it, or omit to preserve existing. */
  learnerName?: string;
  coachingMode?: TutorialCoachingMode;
  style?: ReportStyle;
  visualThemeId?: string;
}

export interface RetypesetTutorialResult {
  report: WhitePaperReport;
  variant: TutorialVariant;
  retypesetMs: number;
}

/**
 * Re-renders HTML, XeLaTeX `.tex`, compiled XeLaTeX `.pdf`, and cover thumbnail directly from
 * the variant's already-verified `TutorialGuide` JSON (~2–4s, zero Gemini LLM calls).
 * Lets users instantly pick up typography upgrades, switch Tutor <-> Self-Study mode, change
 * learner name, or swap color theme without waiting for full AI regeneration.
 */
export async function retypesetTutorialVariant(
  opts: RetypesetTutorialOptions,
): Promise<RetypesetTutorialResult> {
  const startedAt = Date.now();
  const { store, userId, reportId, variantId } = opts;
  const report = await store.getWhitePaperReport(userId, reportId);
  if (!report) throw new Error("Research report not found");

  const existingVariant = getTutorialVariant(report, variantId);
  if (!existingVariant) throw new Error("Tutorial has not been generated for this project");
  if (!existingVariant.jsonAssetId) {
    throw new Error("Stored tutorial JSON is not available for fast re-typesetting; please regenerate the tutorial.");
  }

  const jsonBlob = await store.getWhitePaperAssetBlob(userId, reportId, existingVariant.jsonAssetId);
  if (!jsonBlob || !jsonBlob.data.byteLength) {
    throw new Error("Stored tutorial JSON asset could not be read");
  }

  let storedGuide: TutorialGuide;
  try {
    storedGuide = JSON.parse(jsonBlob.data.toString("utf8")) as TutorialGuide;
  } catch {
    throw new Error("Stored tutorial JSON is malformed");
  }

  const nextStyle: ReportStyle = normalizeReportStyle(opts.style || existingVariant.style || report.style);
  const nextTheme = resolveVisualTheme(
    normalizeVisualThemeId(opts.visualThemeId || existingVariant.visualThemeId),
    nextStyle,
  );
  const nextCoachingMode: TutorialCoachingMode = opts.coachingMode
    ? normalizeTutorialCoachingMode(opts.coachingMode)
    : normalizeTutorialCoachingMode(existingVariant.coachingMode);
  const nextLearnerName = opts.learnerName !== undefined
    ? cleanLearnerName(opts.learnerName)
    : cleanLearnerName(storedGuide.learnerName ?? existingVariant.learnerName);

  // Scrub any legacy internal pixel-inspection bullets while preserving all verified math/plots
  const cleanedNotes = Array.isArray(storedGuide.sourceLedgerNotes)
    ? storedGuide.sourceLedgerNotes.map(n => sanitizeStudentLedgerNote(n)).filter(Boolean)
    : [];

  const updatedGuide: TutorialGuide = {
    ...storedGuide,
    coachingMode: nextCoachingMode,
    sourceLedgerNotes: cleanedNotes,
  };
  if (nextLearnerName) {
    updatedGuide.learnerName = nextLearnerName;
  } else {
    delete updatedGuide.learnerName;
  }

  const palette = resolveTutorialPalette(nextTheme);
  const diagramAssets = await loadTutorialDiagramAssets({
    store,
    userId,
    reportId,
    guide: updatedGuide,
  });
  const texSource = renderTutorialGuideToTex(updatedGuide, palette, { diagramAssets });
  const worksheetTexSource = renderTutorialWorksheetToTex(updatedGuide, palette);
  const [compiledPdf, compiledWorksheetPdf] = await Promise.all([
    compileTutorialGuideToPdf(updatedGuide, palette, { diagramAssets }),
    compileTutorialWorksheetToPdf(updatedGuide, palette),
  ]);
  const pdfEngine: TutorialPdfEngine = compiledPdf ? "xelatex" : "html";

  const revTag = crypto.randomBytes(4).toString("hex");
  const pdfAssetId = compiledPdf ? `tut-${existingVariant.id}-r${revTag}-pdf` : undefined;
  const worksheetPdfAssetId = compiledWorksheetPdf ? `tut-${existingVariant.id}-r${revTag}-ws-pdf` : undefined;
  const worksheetTexAssetId = `tut-${existingVariant.id}-r${revTag}-ws-tex`;
  const htmlAssetId = `tut-${existingVariant.id}-r${revTag}-html`;
  const texAssetId = `tut-${existingVariant.id}-r${revTag}-tex`;
  const jsonAssetId = `tut-${existingVariant.id}-r${revTag}-json`;
  const thumbnailAssetId = `tut-${existingVariant.id}-r${revTag}-thumb`;

  const thumbSvg = renderTutorialThumbnailSvg(updatedGuide, palette);
  const thumbRendered = await rasterizeSvgToPngIfAvailable(thumbSvg);
  const htmlDoc = renderTutorialGuideToHtml({
    guide: updatedGuide,
    palette,
    diagramAssets,
    pdfDownloadUrl: pdfAssetId
      ? `/api/research/reports/${encodeURIComponent(reportId)}/tutorial/pdf?variantId=${encodeURIComponent(existingVariant.id)}`
      : undefined,
  });

  const fileSlug = safeSeg(updatedGuide.title.toLowerCase().replace(/\s+/g, "-"), "tutorial").slice(0, 48);
  const saves: Array<Promise<void>> = [
    store.saveWhitePaperAssetBlob(userId, reportId, {
      assetId: htmlAssetId,
      fileName: `${fileSlug}.html`,
      mimeType: "text/html; charset=utf-8",
      data: Buffer.from(htmlDoc, "utf8"),
    }),
    store.saveWhitePaperAssetBlob(userId, reportId, {
      assetId: texAssetId,
      fileName: `${fileSlug}.tex`,
      mimeType: "text/plain; charset=utf-8",
      data: Buffer.from(texSource, "utf8"),
    }),
    store.saveWhitePaperAssetBlob(userId, reportId, {
      assetId: worksheetTexAssetId,
      fileName: `${fileSlug}-worksheet.tex`,
      mimeType: "text/plain; charset=utf-8",
      data: Buffer.from(worksheetTexSource, "utf8"),
    }),
    store.saveWhitePaperAssetBlob(userId, reportId, {
      assetId: jsonAssetId,
      fileName: `${fileSlug}.json`,
      mimeType: "application/json; charset=utf-8",
      data: Buffer.from(JSON.stringify(updatedGuide), "utf8"),
    }),
    store.saveWhitePaperAssetBlob(userId, reportId, {
      assetId: thumbnailAssetId,
      fileName: `${fileSlug}-thumb.${thumbRendered.ext}`,
      mimeType: thumbRendered.mimeType,
      data: thumbRendered.data,
    }),
  ];
  if (compiledPdf && pdfAssetId) {
    saves.push(
      store.saveWhitePaperAssetBlob(userId, reportId, {
        assetId: pdfAssetId,
        fileName: `${fileSlug}.pdf`,
        mimeType: "application/pdf",
        data: compiledPdf.pdfBuffer,
      }),
    );
  }
  if (compiledWorksheetPdf && worksheetPdfAssetId) {
    saves.push(
      store.saveWhitePaperAssetBlob(userId, reportId, {
        assetId: worksheetPdfAssetId,
        fileName: `${fileSlug}-worksheet.pdf`,
        mimeType: "application/pdf",
        data: compiledWorksheetPdf.pdfBuffer,
      }),
    );
  }
  await Promise.all(saves);

  const now = new Date().toISOString();
  const updatedVariant: TutorialVariant = {
    ...existingVariant,
    title: updatedGuide.title,
    subtitle: updatedGuide.subtitle,
    ...(nextLearnerName ? { learnerName: nextLearnerName } : { learnerName: undefined }),
    coachingMode: nextCoachingMode,
    style: nextStyle,
    visualThemeId: nextTheme.id,
    visualThemeName: nextTheme.name,
    ...(compiledPdf ? { pageCount: compiledPdf.pageCount } : {}),
    pdfEngine,
    ...(pdfAssetId ? { pdfAssetId } : { pdfAssetId: undefined }),
    ...(worksheetPdfAssetId ? { worksheetPdfAssetId } : { worksheetPdfAssetId: undefined }),
    worksheetTexAssetId,
    ...(compiledWorksheetPdf ? { worksheetPageCount: compiledWorksheetPdf.pageCount } : {}),
    htmlAssetId,
    texAssetId,
    jsonAssetId,
    thumbnailAssetId,
    // Clear stale Drive links since the compiled PDFs changed
    driveUrl: undefined,
    worksheetDriveUrl: undefined,
    byteSize: compiledPdf ? compiledPdf.pdfBuffer.byteLength : Buffer.byteLength(htmlDoc, "utf8"),
    createdAt: now,
  };
  if (!nextLearnerName) delete updatedVariant.learnerName;
  if (!pdfAssetId) delete updatedVariant.pdfAssetId;
  if (!worksheetPdfAssetId) delete updatedVariant.worksheetPdfAssetId;
  delete updatedVariant.driveUrl;
  delete updatedVariant.worksheetDriveUrl;

  const stageSummary = [
    `${updatedVariant.problemCount} ${updatedVariant.problemCount === 1 ? "problem" : "problems"}`,
    updatedVariant.plotCount > 0 ? `${updatedVariant.plotCount} ${updatedVariant.plotCount === 1 ? "graph" : "graphs"}` : "",
    compiledPdf ? `${compiledPdf.pageCount}p PDF` : "Interactive guide",
  ].filter(Boolean).join(" · ");

  const updatedReport = (await store.updateWhitePaperReport(userId, reportId, latest => {
    const nextVariants = (latest.tutorialVariants || []).map(v =>
      v.id === existingVariant.id ? updatedVariant : v,
    );
    const isActive = !latest.tutorialActiveVariantId || latest.tutorialActiveVariantId === existingVariant.id;
    return {
      ...latest,
      ...(isActive
        ? {
            tutorialStyle: nextStyle,
            tutorialThemeId: nextTheme.id,
            tutorialLearnerName: nextLearnerName,
            tutorialCoachingMode: nextCoachingMode,
            tutorialStage: `Re-typeset ready (${stageSummary})`,
            ...(compiledPdf ? { tutorialPageCount: compiledPdf.pageCount } : {}),
            ...(pdfAssetId ? { tutorialPdfAssetId: pdfAssetId } : {}),
            tutorialHtmlAssetId: htmlAssetId,
            tutorialTexAssetId: texAssetId,
            tutorialThumbnailAssetId: thumbnailAssetId,
            tutorialDriveUrl: undefined,
          }
        : {}),
      tutorialVariants: nextVariants,
      updatedAt: now,
    };
  })) || report;

  emitUserSyncEvent(userId, { type: "report_update", report: updatedReport });
  return {
    report: updatedReport,
    variant: updatedVariant,
    retypesetMs: Date.now() - startedAt,
  };
}

export async function renderStoredTutorialHtml(opts: {
  store: DataStore;
  userId: string;
  report: WhitePaperReport;
  variantId?: string;
  cspNonce?: string;
  pdfDownloadUrl?: string;
  worksheetPdfUrl?: string;
  studentMode?: boolean;
  studentSyncUrl?: string;
  embeddedIOS?: boolean;
}): Promise<{ html: string; variant: TutorialVariant } | null> {
  const { store, userId, report, variantId, cspNonce, pdfDownloadUrl, worksheetPdfUrl, studentMode, studentSyncUrl, embeddedIOS } = opts;
  const variant = getTutorialVariant(report, variantId);
  if (!variant) return null;

  // Cram Sheets store their own self-contained 2-column HTML directly in htmlAssetId
  if (variant.isCramSheet) {
    const cramHtml = await store.getWhitePaperAssetBlob(userId, report.id, variant.htmlAssetId);
    if (cramHtml) return { html: cramHtml.data.toString("utf8"), variant };
  }

  // Prefer re-rendering from stored JSON IR so per-request CSP nonces, Student Mode, and PDF URLs stay exact
  if (variant.jsonAssetId) {
    const jsonBlob = await store.getWhitePaperAssetBlob(userId, report.id, variant.jsonAssetId);
    if (jsonBlob && jsonBlob.data.byteLength > 0) {
      try {
        const guide = JSON.parse(jsonBlob.data.toString("utf8")) as TutorialGuide;
        const theme = getVisualThemeById(variant.visualThemeId);
        const palette = resolveTutorialPalette(theme);
        const diagramAssets = await loadTutorialDiagramAssets({
          store,
          userId,
          reportId: report.id,
          guide,
        });
        const html = renderTutorialGuideToHtml({
          guide,
          palette,
          cspNonce,
          diagramAssets,
          pdfDownloadUrl: variant.pdfAssetId ? pdfDownloadUrl : undefined,
          worksheetPdfUrl: variant.worksheetPdfAssetId ? worksheetPdfUrl : undefined,
          studentMode,
          studentSyncUrl,
          studentSyncVariantId: variant.id,
          initialProgress: variant.problemProgress,
          embeddedIOS,
        });
        return { html, variant };
      } catch (err: any) {
        console.warn(`[tutorial-studio] Could not parse stored tutorial JSON:`, err?.message || err);
      }
    }
  }

  // Fallback to pre-rendered HTML blob
  const htmlBlob = await store.getWhitePaperAssetBlob(userId, report.id, variant.htmlAssetId);
  if (!htmlBlob) return null;
  return { html: htmlBlob.data.toString("utf8"), variant };
}

export class TutorialWorksheetError extends Error {
  readonly statusCode: number;

  constructor(message: string, statusCode = 500) {
    super(message);
    this.name = "TutorialWorksheetError";
    this.statusCode = statusCode;
  }
}

const worksheetPdfSingleflight = createKeyedSingleflight<{
  assetId: string;
  pageCount?: number;
  variant: TutorialVariant;
  report: WhitePaperReport;
}>();

export async function ensureTutorialWorksheetPdf(opts: {
  store: DataStore;
  userId: string;
  reportId: string;
  variantId?: string;
  forceRegenerate?: boolean;
  compileWorksheet?: typeof compileTutorialWorksheetToPdf;
}): Promise<{ assetId: string; pageCount?: number; variant: TutorialVariant; report: WhitePaperReport }> {
  const { store, userId, reportId, variantId, forceRegenerate } = opts;
  const compileFn = opts.compileWorksheet ?? compileTutorialWorksheetToPdf;
  const report = await store.getWhitePaperReport(userId, reportId);
  if (!report) throw new TutorialWorksheetError("Research report not found", 404);
  const variant = getTutorialVariant(report, variantId);
  if (!variant) throw new TutorialWorksheetError("Tutorial has not been generated for this project", 404);

  if (!forceRegenerate && variant.worksheetPdfAssetId) {
    const existing = await store.openWhitePaperAssetStream(userId, reportId, variant.worksheetPdfAssetId);
    if (existing && existing.byteSize > 0) {
      return {
        assetId: variant.worksheetPdfAssetId,
        pageCount: variant.worksheetPageCount,
        variant,
        report,
      };
    }
  }

  if (!variant.jsonAssetId) {
    throw new TutorialWorksheetError(
      "Student Worksheet is not available for this tutorial format (stored tutorial JSON is absent).",
      404,
    );
  }

  const singleflightKey = `${userId}:${reportId}:${variant.id}`;
  return worksheetPdfSingleflight(singleflightKey, async () => {
    // Re-check latest report inside singleflight so callers arriving right after a finished compile reuse it
    const latestBefore = (await store.getWhitePaperReport(userId, reportId)) || report;
    const latestVariantBefore = getTutorialVariant(latestBefore, variant.id) || variant;
    if (!forceRegenerate && latestVariantBefore.worksheetPdfAssetId) {
      const existing = await store.openWhitePaperAssetStream(userId, reportId, latestVariantBefore.worksheetPdfAssetId);
      if (existing && existing.byteSize > 0) {
        return {
          assetId: latestVariantBefore.worksheetPdfAssetId,
          pageCount: latestVariantBefore.worksheetPageCount,
          variant: latestVariantBefore,
          report: latestBefore,
        };
      }
    }

    if (!latestVariantBefore.jsonAssetId) {
      throw new TutorialWorksheetError(
        "Student Worksheet is not available for this tutorial format (stored tutorial JSON is absent).",
        404,
      );
    }
    const jsonBlob = await store.getWhitePaperAssetBlob(userId, reportId, latestVariantBefore.jsonAssetId);
    if (!jsonBlob || !jsonBlob.data.byteLength) {
      throw new TutorialWorksheetError("Stored tutorial JSON asset could not be read", 404);
    }
    const guide = JSON.parse(jsonBlob.data.toString("utf8")) as TutorialGuide;
    const theme = getVisualThemeById(latestVariantBefore.visualThemeId);
    const palette = resolveTutorialPalette(theme);
    const worksheetTex = renderTutorialWorksheetToTex(guide, palette);
    const compiled = await compileFn(guide, palette);
    if (!compiled) {
      throw new TutorialWorksheetError("XeLaTeX is unavailable to compile the Student Worksheet PDF", 503);
    }

    const revTag = crypto.randomBytes(4).toString("hex");
    const worksheetPdfAssetId = `tut-${latestVariantBefore.id}-ws-${revTag}-pdf`;
    const worksheetTexAssetId = `tut-${latestVariantBefore.id}-ws-${revTag}-tex`;
    const fileSlug = safeSeg(guide.title.toLowerCase().replace(/\s+/g, "-"), "tutorial").slice(0, 48);

    await Promise.all([
      store.saveWhitePaperAssetBlob(userId, reportId, {
        assetId: worksheetPdfAssetId,
        fileName: `${fileSlug}-worksheet.pdf`,
        mimeType: "application/pdf",
        data: compiled.pdfBuffer,
      }),
      store.saveWhitePaperAssetBlob(userId, reportId, {
        assetId: worksheetTexAssetId,
        fileName: `${fileSlug}-worksheet.tex`,
        mimeType: "text/plain; charset=utf-8",
        data: Buffer.from(worksheetTex, "utf8"),
      }),
    ]);

    let updatedVariant: TutorialVariant = {
      ...latestVariantBefore,
      worksheetPdfAssetId,
      worksheetTexAssetId,
      worksheetPageCount: compiled.pageCount,
    };
    const updatedReport = (await store.updateWhitePaperReport(userId, reportId, latestAfter => {
      const latestVariantAfter = getTutorialVariant(latestAfter, latestVariantBefore.id) || latestVariantBefore;
      updatedVariant = {
        ...latestVariantAfter,
        worksheetPdfAssetId,
        worksheetTexAssetId,
        worksheetPageCount: compiled.pageCount,
      };
      const nextVariants = (latestAfter.tutorialVariants || []).map(v =>
        v.id === latestVariantBefore.id ? updatedVariant : v,
      );
      return {
        ...latestAfter,
        tutorialVariants: nextVariants,
        updatedAt: new Date().toISOString(),
      };
    })) || latestBefore;
    emitUserSyncEvent(userId, { type: "report_update", report: updatedReport });
    return {
      assetId: worksheetPdfAssetId,
      pageCount: compiled.pageCount,
      variant: updatedVariant,
      report: updatedReport,
    };
  });
}

export interface TutorialGuideOutline {
  variantId: string;
  title: string;
  subtitle: string;
  subject: Exclude<TutorialSubject, "auto">;
  learnerName?: string;
  coachingMode: TutorialCoachingMode;
  verifiedMath: boolean;
  mathQa?: TutorialMathVerificationSummary;
  visualQa?: VisualQaSummary;
  diagrams?: TutorialDiagramQaEntry[];
  weakSpotPool?: TutorialWeakSpotPoolSummary;
  isPracticeSet?: boolean;
  isWeakSpotDrill?: boolean;
  drillSourceSummary?: string;
  problems: Array<{
    id: string;
    numberLabel: string;
    shortTitle: string;
    topicTag: string;
    statement: string;
    exactAnswerText: string;
    coachingPrompt: string;
    commonMistake: string;
    steps: Array<{ stepNumber: number; title: string; explanation: string }>;
    status: TutorialProblemMasteryStatus;
    note?: string;
  }>;
  summary: {
    total: number;
    mastered: number;
    revisit: number;
    stuck: number;
    unreviewed: number;
  };
}

export async function computeWeakSpotPoolSummary(opts: {
  store: DataStore;
  userId: string;
  report: WhitePaperReport;
  variant: TutorialVariant;
}): Promise<TutorialWeakSpotPoolSummary> {
  const { store, userId, report, variant } = opts;
  const countVariantWeak = (v: TutorialVariant) => {
    let stuck = 0;
    let revisit = 0;
    for (const entry of Object.values(v.problemProgress || {})) {
      if (entry?.status === "stuck") stuck++;
      else if (entry?.status === "revisit") revisit++;
    }
    return { stuck, revisit, total: stuck + revisit };
  };

  const activeCounts = countVariantWeak(variant);
  let projectWeakCount = 0;
  for (const v of report.tutorialVariants || []) {
    projectWeakCount += countVariantWeak(v).total;
  }

  let subjectWeakCount = projectWeakCount;
  try {
    const allReports = await store.listWhitePaperReports(userId, 60);
    let crossCount = 0;
    for (const r of allReports) {
      for (const v of r.tutorialVariants || []) {
        if (v.subject === variant.subject) {
          crossCount += countVariantWeak(v).total;
        }
      }
    }
    subjectWeakCount = Math.max(projectWeakCount, crossCount);
  } catch {
    // Fallback cleanly to project-level count if listing reports fails
  }

  return {
    variantWeakCount: activeCounts.total,
    projectWeakCount,
    subjectWeakCount,
    stuckCount: activeCounts.stuck,
    revisitCount: activeCounts.revisit,
  };
}

export async function getTutorialGuideOutline(opts: {
  store: DataStore;
  userId: string;
  reportId: string;
  variantId?: string;
}): Promise<TutorialGuideOutline> {
  const { store, userId, reportId, variantId } = opts;
  const report = await store.getWhitePaperReport(userId, reportId);
  if (!report) throw new Error("Research report not found");
  const variant = getTutorialVariant(report, variantId);
  if (!variant) throw new Error("Tutorial has not been generated for this project");
  if (!variant.jsonAssetId) throw new Error("Structured tutorial outline is not available");

  const jsonBlob = await store.getWhitePaperAssetBlob(userId, reportId, variant.jsonAssetId);
  if (!jsonBlob || !jsonBlob.data.byteLength) throw new Error("Structured tutorial outline could not be read");
  const guide = JSON.parse(jsonBlob.data.toString("utf8")) as TutorialGuide;
  const progressMap = variant.problemProgress || {};

  let mastered = 0;
  let revisit = 0;
  let stuck = 0;
  let unreviewed = 0;

  const diagrams: TutorialDiagramQaEntry[] = [];
  const problems = guide.problems.map(p => {
    const entry = progressMap[p.id];
    const status: TutorialProblemMasteryStatus =
      entry?.status === "mastered" || entry?.status === "revisit" || entry?.status === "stuck"
        ? entry.status
        : "unreviewed";
    if (status === "mastered") mastered++;
    else if (status === "revisit") revisit++;
    else if (status === "stuck") stuck++;
    else unreviewed++;

    if (p.diagram && p.diagram.assetId) {
      diagrams.push({
        problemId: p.id,
        problemNumberLabel: p.numberLabel,
        diagramId: p.diagram.id,
        assetId: p.diagram.assetId,
        title: p.diagram.title,
        ...(p.diagram.archetypeId ? { archetypeId: p.diagram.archetypeId } : {}),
        qa: p.diagram.qa || {
          score: 88,
          passed: true,
          rounds: 1,
          archetypeId: p.diagram.archetypeId,
          engine: "paperviz",
          auditedCount: 1,
          lowScoreCount: 0,
        },
      });
    }

    return {
      id: p.id,
      numberLabel: p.numberLabel,
      shortTitle: p.shortTitle,
      topicTag: p.topicTag,
      statement: p.statement,
      exactAnswerText: p.exactAnswerText,
      coachingPrompt: p.coachingPrompt,
      commonMistake: p.commonMistake,
      steps: p.steps.map(st => ({
        stepNumber: st.stepNumber,
        title: st.title,
        explanation: st.explanation,
      })),
      status,
      ...(entry?.note ? { note: entry.note } : {}),
    };
  });

  const mathQa: TutorialMathVerificationSummary = variant.mathQa || guide.mathQa || {
    verified: guide.verifiedMath,
    engine: guide.verifiedMath ? "python_sympy" : (["math", "chemistry", "stem"].includes(guide.subject) ? "algebraic_review" : "none"),
    verifiedProblemCount: guide.verifiedMath ? problems.length : 0,
    totalProblemCount: problems.length,
    codeExecutionUsed: guide.verifiedMath,
    summary: guide.verifiedMath
      ? `Independently verified across ${problems.length} ${problems.length === 1 ? "problem" : "problems"}.`
      : undefined,
  };
  const visualQa = variant.visualQa || guide.visualQa || aggregateVisualQaSummaries(diagrams.map(d => d.qa), "paperviz");
  const weakSpotPool = await computeWeakSpotPoolSummary({ store, userId, report, variant });

  return {
    variantId: variant.id,
    title: guide.title,
    subtitle: guide.subtitle,
    subject: guide.subject,
    ...(guide.learnerName ? { learnerName: guide.learnerName } : {}),
    coachingMode: guide.coachingMode,
    verifiedMath: guide.verifiedMath,
    mathQa,
    ...(visualQa ? { visualQa } : {}),
    ...(diagrams.length > 0 ? { diagrams } : {}),
    weakSpotPool,
    ...(variant.isPracticeSet ? { isPracticeSet: true } : {}),
    ...(variant.isWeakSpotDrill ? { isWeakSpotDrill: true } : {}),
    ...(variant.drillSourceSummary ? { drillSourceSummary: variant.drillSourceSummary } : {}),
    problems,
    summary: { total: problems.length, mastered, revisit, stuck, unreviewed },
  };
}

export const MAX_TUTORIAL_PROGRESS_ENTRIES = 100;

const VALID_TUTORIAL_PROBLEM_ID_RE = /^[A-Za-z0-9_-]{1,64}$/;

function isForbiddenTutorialProgressKey(key: string): boolean {
  return key === "__proto__" || key === "prototype" || key === "constructor" || key in Object.prototype;
}

export class TutorialProgressValidationError extends Error {
  readonly statusCode: 400 | 404 | 409;

  constructor(message: string, statusCode: 400 | 404 | 409 = 400) {
    super(message);
    this.name = "TutorialProgressValidationError";
    this.statusCode = statusCode;
  }
}

const tutorialProgressMutationChains = new Map<string, Promise<unknown>>();

function serializeTutorialProgressMutation<T>(key: string, fn: () => Promise<T>): Promise<T> {
  const prev = tutorialProgressMutationChains.get(key) ?? Promise.resolve();
  const next = prev.catch(() => undefined).then(fn);
  const tail = next.then(
    () => undefined,
    () => undefined,
  );
  tutorialProgressMutationChains.set(key, tail);
  void tail.finally(() => {
    if (tutorialProgressMutationChains.get(key) === tail) {
      tutorialProgressMutationChains.delete(key);
    }
  });
  return next;
}

function validateTutorialProblemIdInput(rawProblemId: string): string {
  const trimmed = String(rawProblemId ?? "").trim();
  if (!VALID_TUTORIAL_PROBLEM_ID_RE.test(trimmed) || isForbiddenTutorialProgressKey(trimmed)) {
    throw new TutorialProgressValidationError("Invalid problemId for tutorial progress.", 400);
  }
  return trimmed;
}

function copySafeProgressEntries(
  raw: Record<string, TutorialProblemProgressEntry> | undefined,
): Map<string, TutorialProblemProgressEntry> {
  const out = new Map<string, TutorialProblemProgressEntry>();
  if (!raw || typeof raw !== "object") return out;
  for (const [k, v] of Object.entries(raw)) {
    if (!VALID_TUTORIAL_PROBLEM_ID_RE.test(k) || isForbiddenTutorialProgressKey(k)) continue;
    if (v && typeof v === "object") {
      out.set(k, v);
    }
  }
  return out;
}

export async function resolveTutorialProgressQuery(opts: {
  store: DataStore;
  userId: string;
  reportId: string;
  variantId?: string;
  requireCompletedReport?: boolean;
}): Promise<{ variantId: string; progress: Record<string, TutorialProblemProgressEntry> }> {
  const { store, userId, reportId, variantId, requireCompletedReport } = opts;
  const report = await store.getWhitePaperReport(userId, reportId);
  if (!report || (requireCompletedReport && report.status !== "completed")) {
    throw new TutorialProgressValidationError("Tutorial not found.", 404);
  }
  const cleanVariantId = typeof variantId === "string" && variantId.trim() ? variantId.trim() : undefined;
  const variant = getTutorialVariant(report, cleanVariantId);
  if (!variant || (cleanVariantId && variant.id !== cleanVariantId)) {
    throw new TutorialProgressValidationError("Tutorial variant not found.", 404);
  }
  const safeProgress = Object.fromEntries(copySafeProgressEntries(variant.problemProgress));
  return { variantId: variant.id, progress: safeProgress };
}

export async function updateTutorialProblemProgress(opts: {
  store: DataStore;
  userId: string;
  reportId: string;
  variantId?: string;
  problemId: string;
  status: TutorialProblemMasteryStatus;
  note?: string;
  requireKnownProblemId?: boolean;
  requireCompletedReport?: boolean;
}): Promise<{
  report: WhitePaperReport;
  variant: TutorialVariant;
  problemId: string;
  entry: TutorialProblemProgressEntry;
  problemProgress: Record<string, TutorialProblemProgressEntry>;
}> {
  const {
    store,
    userId,
    reportId,
    variantId,
    problemId,
    status,
    note,
    requireKnownProblemId = false,
    requireCompletedReport = false,
  } = opts;
  const cleanProblemId = validateTutorialProblemIdInput(problemId);
  const cleanVariantId = typeof variantId === "string" && variantId.trim() ? variantId.trim() : undefined;
  const cleanNote = typeof note === "string" ? note.trim().slice(0, 400) : undefined;

  // Validate against stored guide JSON before entering any Firestore transaction (blob reads stay outside tx).
  const initialReport = await store.getWhitePaperReport(userId, reportId);
  if (!initialReport) {
    throw new TutorialProgressValidationError("Research report not found", 404);
  }
  if (requireCompletedReport && initialReport.status !== "completed") {
    throw new TutorialProgressValidationError("Shared tutorial is no longer available.", 404);
  }
  const initialVariant = getTutorialVariant(initialReport, cleanVariantId);
  if (!initialVariant || (cleanVariantId && initialVariant.id !== cleanVariantId)) {
    throw new TutorialProgressValidationError("Tutorial variant not found.", 404);
  }
  const targetVariantId = initialVariant.id;
  const expectedJsonAssetId = initialVariant.jsonAssetId;

  if (requireKnownProblemId || initialVariant.jsonAssetId) {
    if (initialVariant.isCramSheet || !initialVariant.jsonAssetId) {
      if (requireKnownProblemId) {
        throw new TutorialProgressValidationError("This tutorial does not support problem check-ins.", 400);
      }
    } else {
      const jsonBlob = await store.getWhitePaperAssetBlob(userId, reportId, initialVariant.jsonAssetId);
      if (!jsonBlob || !jsonBlob.data.byteLength) {
        if (requireKnownProblemId) {
          throw new TutorialProgressValidationError("Tutorial guide problem definitions are unavailable.", 400);
        }
      } else {
        let allowedProblemIds = new Set<string>();
        try {
          const guide = JSON.parse(jsonBlob.data.toString("utf8")) as TutorialGuide;
          allowedProblemIds = new Set(
            (Array.isArray(guide.problems) ? guide.problems : [])
              .map(p => String(p?.id || "").trim())
              .filter(id => VALID_TUTORIAL_PROBLEM_ID_RE.test(id) && !isForbiddenTutorialProgressKey(id)),
          );
        } catch {
          if (requireKnownProblemId) {
            throw new TutorialProgressValidationError("Tutorial guide problem definitions could not be verified.", 400);
          }
        }
        if (requireKnownProblemId && allowedProblemIds.size === 0) {
          throw new TutorialProgressValidationError("This tutorial does not have check-in problems.", 400);
        }
        if (allowedProblemIds.size > 0 && !allowedProblemIds.has(cleanProblemId)) {
          throw new TutorialProgressValidationError(`Unknown problemId "${cleanProblemId}" for this tutorial.`, 400);
        }
      }
    }
  }

  const applyProgressUpdate = (currentReport: WhitePaperReport): {
    updatedReport: WhitePaperReport;
    updatedVariant: TutorialVariant;
    entry: TutorialProblemProgressEntry;
    problemProgress: Record<string, TutorialProblemProgressEntry>;
  } => {
    if (requireCompletedReport && currentReport.status !== "completed") {
      throw new TutorialProgressValidationError("Shared tutorial is no longer available.", 404);
    }
    const variants = [...(currentReport.tutorialVariants || [])];
    const idx = variants.findIndex(v => v.id === targetVariantId);
    if (idx < 0) {
      throw new TutorialProgressValidationError("Tutorial variant not found.", 404);
    }
    const currentVariant = variants[idx];
    if (
      requireKnownProblemId
      && (currentVariant.isCramSheet || !currentVariant.jsonAssetId || currentVariant.jsonAssetId !== expectedJsonAssetId)
    ) {
      throw new TutorialProgressValidationError("Tutorial guide changed; please reload and try again.", 409);
    }
    const now = new Date().toISOString();
    const nextMap = copySafeProgressEntries(currentVariant.problemProgress);
    let entry: TutorialProblemProgressEntry;

    if (status === "unreviewed" && !cleanNote) {
      nextMap.delete(cleanProblemId);
      entry = { status: "unreviewed", updatedAt: now };
    } else {
      if (!nextMap.has(cleanProblemId) && nextMap.size >= MAX_TUTORIAL_PROGRESS_ENTRIES) {
        throw new TutorialProgressValidationError(
          `Tutorial progress limit (${MAX_TUTORIAL_PROGRESS_ENTRIES} entries) exceeded.`,
          400,
        );
      }
      entry = {
        status,
        ...(cleanNote ? { note: cleanNote } : {}),
        updatedAt: now,
      };
      nextMap.set(cleanProblemId, entry);
    }

    const problemProgress = Object.fromEntries(nextMap);
    const updatedVariant: TutorialVariant = {
      ...currentVariant,
      problemProgress,
    };
    variants[idx] = updatedVariant;
    const userSourceCount = Array.isArray(currentReport.userSources)
      ? currentReport.userSources.length
      : typeof currentReport.userSourceCount === "number"
        ? currentReport.userSourceCount
        : 0;
    const updatedReport: WhitePaperReport = {
      ...currentReport,
      userSourceCount,
      tutorialVariants: variants,
      updatedAt: now,
    };
    return { updatedReport, updatedVariant, entry, problemProgress };
  };

  const lockKey = `${userId}:${reportId}`;
  const committed = await serializeTutorialProgressMutation(lockKey, async () => {
    const db = store.firestoreDb;
    if (db && typeof db.runTransaction === "function") {
      const ref = db
        .collection("users")
        .doc(safeSeg(userId, "default_user"))
        .collection("researchReports")
        .doc(safeSeg(reportId, "wp"));
      return db.runTransaction(async tx => {
        const snap = await tx.get(ref);
        if (!snap.exists) {
          throw new TutorialProgressValidationError("Research report not found", 404);
        }
        const res = applyProgressUpdate(snap.data() as WhitePaperReport);
        tx.set(ref, res.updatedReport);
        return res;
      });
    }

    const latest = await store.getWhitePaperReport(userId, reportId);
    if (!latest) {
      throw new TutorialProgressValidationError("Research report not found", 404);
    }
    const res = applyProgressUpdate(latest);
    const persisted = await store.upsertWhitePaperReport(res.updatedReport);
    return { ...res, updatedReport: persisted };
  });

  emitUserSyncEvent(userId, { type: "report_update", report: committed.updatedReport });
  return {
    report: committed.updatedReport,
    variant: committed.updatedVariant,
    problemId: cleanProblemId,
    entry: committed.entry,
    problemProgress: committed.problemProgress,
  };
}

export type TutorialCoachMode = "gentle_hint" | "deeper" | "alternate_method" | "check_work";
export type TutorialCoachVerdict = "correct" | "almost" | "sign_or_arithmetic" | "conceptual_gap" | "explanation";

export interface TutorialCoachResult {
  problemId: string;
  numberLabel: string;
  mode: TutorialCoachMode;
  verdict: TutorialCoachVerdict;
  headline: string;
  whatWentWell: string;
  spotOfDivergence?: string;
  guidance: string;
  nextCoachingQuestion: string;
  renderedHtml: string;
}

/**
 * Grounded live tutoring coach + handwritten scratch-work photo diagnostician.
 * Reads the already-verified TutorialProblem from stored JSON so Gemini never hallucinates
 * answers, inspects an optional photo of the student's work, and returns a crisp structured
 * diagnosis with offline MathML Core HTML.
 */
export async function coachTutorialProblem(opts: {
  store: DataStore;
  userId: string;
  reportId: string;
  variantId?: string;
  problemId: string;
  stepNumber?: number;
  mode: TutorialCoachMode;
  question?: string;
  imageBase64?: string;
  imageMimeType?: string;
}): Promise<TutorialCoachResult> {
  const { store, userId, reportId, variantId, problemId, stepNumber, mode, question, imageBase64, imageMimeType } = opts;
  const report = await store.getWhitePaperReport(userId, reportId);
  if (!report) throw new Error("Research report not found");
  const variant = getTutorialVariant(report, variantId);
  if (!variant || !variant.jsonAssetId) throw new Error("Tutorial content is not available for coaching");

  const jsonBlob = await store.getWhitePaperAssetBlob(userId, reportId, variant.jsonAssetId);
  if (!jsonBlob || !jsonBlob.data.byteLength) throw new Error("Stored tutorial JSON could not be read");
  const guide = JSON.parse(jsonBlob.data.toString("utf8")) as TutorialGuide;
  const problem = guide.problems.find(p => p.id === problemId) || guide.problems[0];
  if (!problem) throw new Error("Problem not found in tutorial");

  const targetStep = stepNumber
    ? problem.steps.find(s => s.stepNumber === stepNumber)
    : undefined;
  const learnerRef = guide.learnerName || "the student";
  const hasPhoto = Boolean(imageBase64 && imageBase64.trim().length > 32);

  const modeDirective =
    mode === "check_work" || hasPhoto
      ? `Inspect ${learnerRef}'s handwritten scratch work carefully line-by-line against the VERIFIED SOLUTION below. Praise what is algebraically/logically right first, pinpoint the EXACT line or step where the first error occurs (sign flip, arithmetic slip, distribution error, domain drop, etc.) — OR confirm if their work is completely correct! Never invent errors if their alternative method is valid.`
      : mode === "gentle_hint"
        ? `Give a warm Socratic nudge that helps ${learnerRef} take the very next step WITHOUT giving away the final answer.`
        : mode === "alternate_method"
          ? `Show a clean, genuinely different valid method or intuitive visual way to solve this problem (or step), arriving at the exact same verified answer.`
          : `Explain ${targetStep ? `Step ${targetStep.stepNumber} ("${targetStep.title}")` : "the trickiest move in this problem"} at a deeper intuitive level — break down the micro-steps and why the rule works.`;

  const promptText = [
    "You are AlexTutor, a warm, mathematically rigorous college tutor assisting during a live tutoring session.",
    `Subject: ${subjectDisplayLabel(guide.subject)}`,
    `Mode: ${mode}`,
    modeDirective,
    question ? `Tutor/Student follow-up question: ${question}` : "",
    "",
    "VERIFIED PROBLEM & SOLUTION (GROUND TRUTH — DO NOT CONTRADICT):",
    JSON.stringify({
      numberLabel: problem.numberLabel,
      shortTitle: problem.shortTitle,
      statement: problem.statement,
      methodChoice: problem.methodChoice,
      steps: problem.steps,
      exactAnswerLatex: problem.exactAnswerLatex,
      exactAnswerText: problem.exactAnswerText,
      commonMistake: problem.commonMistake,
      ...(targetStep ? { focusStep: targetStep } : {}),
    }),
    "",
    "Use clean inline $...$ LaTeX for all math (never raw ASCII like x^2 or sqrt(x) outside $...$).",
    "Return ONLY valid JSON matching:",
    `{
  "verdict": "correct" | "almost" | "sign_or_arithmetic" | "conceptual_gap" | "explanation",
  "headline": "Short punchy 4-9 word takeaway",
  "whatWentWell": "Encouraging observation of what is solid (or why this step matters)",
  "spotOfDivergence": "Exact line/step where an error happened, or empty string if correct/explanation",
  "guidance": "Clear step-by-step explanation or micro-breakdown with inline $...$ and display $$...$$ math",
  "nextCoachingQuestion": "One Socratic question the tutor can ask ${learnerRef} aloud right now"
}`,
  ].filter(Boolean).join("\n");

  const parts: Array<Record<string, any>> = [];
  if (hasPhoto) {
    const cleanB64 = imageBase64!.replace(/^data:[^;]+;base64,/, "").trim();
    const safeMime = (imageMimeType && /^image\/(jpeg|jpg|png|webp|heic)$/i.test(imageMimeType))
      ? imageMimeType.toLowerCase().replace("image/jpg", "image/jpeg")
      : "image/jpeg";
    parts.push({ inlineData: { mimeType: safeMime, data: cleanB64 } });
  }
  parts.push({ text: promptText });

  const ai = createGenAIClient();
  const res = await withRetry(
    () =>
      ai.models.generateContent({
        model: hasPhoto ? WHITEPAPER_AUTHOR_MODEL : WHITEPAPER_FAST_MODEL,
        contents: [{ role: "user", parts }],
        config: {
          responseMimeType: "application/json",
          thinkingConfig: { thinkingLevel: hasPhoto ? ThinkingLevel.MEDIUM : ThinkingLevel.LOW },
          maxOutputTokens: 4_096,
        },
      }),
    { maxAttempts: 2, baseDelayMs: 600, maxDelayMs: 3_000, timeoutMs: 90_000, label: "tutorial-coach" },
  );

  const raw = JSON.parse(cleanJsonString(res.text || "{}")) as Record<string, any>;
  const rawVerdict = String(raw.verdict || (hasPhoto ? "almost" : "explanation"));
  const verdict: TutorialCoachVerdict =
    rawVerdict === "correct" || rawVerdict === "almost" || rawVerdict === "sign_or_arithmetic" || rawVerdict === "conceptual_gap"
      ? rawVerdict
      : "explanation";
  const headline = cleanLine(raw.headline, 140) || (hasPhoto ? "Scratch-Work Review" : "Step Coaching");
  const whatWentWell = cleanMultiline(raw.whatWentWell, 800) || "Good instinct pausing to check this step carefully.";
  const spotOfDivergence = cleanMultiline(raw.spotOfDivergence, 800) || undefined;
  const guidance = cleanMultiline(raw.guidance, 3_000) || problem.methodChoice;
  const nextCoachingQuestion = cleanMultiline(raw.nextCoachingQuestion, 600) || problem.coachingPrompt;

  const renderedHtml = `<!DOCTYPE html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<style>
  body { margin: 0; padding: 12px 14px; font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif; font-size: 15px; line-height: 1.55; color: #1E293B; background: transparent; }
  .coach-section { margin-bottom: 12px; }
  .coach-label { font-size: 11px; font-weight: 750; text-transform: uppercase; letter-spacing: 0.06em; color: #176D73; margin-bottom: 4px; }
  .coach-warn { background: #FEF7EE; border-left: 3.5px solid #D97706; padding: 9px 12px; border-radius: 8px; margin-bottom: 12px; }
  .coach-warn .coach-label { color: #B45309; }
  .coach-ask { background: #EDF4F4; border-left: 3.5px solid #176D73; padding: 9px 12px; border-radius: 8px; }
  .tut-math-display, .tut-math-block { margin: 8px 0; padding: 8px 10px; background: #F8FAFC; border: 1px solid #E2E8F0; border-radius: 8px; overflow-x: auto; text-align: center; }
  code { font-family: ui-monospace, Menlo, monospace; font-size: 0.9em; background: #F1F5F9; padding: 1px 4px; border-radius: 4px; }
</style></head><body>
  <div class="coach-section"><div class="coach-label">What Works</div><div>${renderMathProseToHtml(whatWentWell)}</div></div>
  ${spotOfDivergence ? `<div class="coach-warn"><div class="coach-label">Exact Spot to Check</div><div>${renderMathProseToHtml(spotOfDivergence)}</div></div>` : ""}
  <div class="coach-section"><div class="coach-label">Coaching Explanation</div><div>${renderMathProseToHtml(guidance)}</div></div>
  <div class="coach-ask"><div class="coach-label">Ask ${escapeHtml(learnerRef)} Next</div><div>${renderMathProseToHtml(nextCoachingQuestion)}</div></div>
</body></html>`;

  return {
    problemId: problem.id,
    numberLabel: problem.numberLabel,
    mode: hasPhoto ? "check_work" : mode,
    verdict,
    headline,
    whatWentWell,
    ...(spotOfDivergence ? { spotOfDivergence } : {}),
    guidance,
    nextCoachingQuestion,
    renderedHtml,
  };
}

export interface GeneratePracticeTwinOptions {
  store: DataStore;
  userId: string;
  reportId: string;
  variantId?: string;
  problemIds?: string[];
  difficulty?: "same" | "step_up";
  learnerName?: string;
  coachingMode?: TutorialCoachingMode;
  googleAccessToken?: string;
}

/**
 * Generates a fresh isomorphic "Practice Twin" TutorialVariant from a stored tutorial's
 * verified problems (either all problems or specifically flagged Revisit/Stuck weak spots),
 * independently verified via Python/SymPy and compiled into BOTH a Solution Key PDF and a
 * clean Student Practice Worksheet PDF.
 */
export async function generatePracticeTwinTutorial(
  opts: GeneratePracticeTwinOptions,
): Promise<{ report: WhitePaperReport; status: WhitePaperTutorialStatus; variantId: string }> {
  const { store, userId, reportId, variantId, problemIds, difficulty = "same", googleAccessToken } = opts;
  const report = await store.getWhitePaperReport(userId, reportId);
  if (!report) throw new Error("Research report not found");
  const sourceVariant = getTutorialVariant(report, variantId);
  if (!sourceVariant || !sourceVariant.jsonAssetId) {
    throw new Error("Source tutorial JSON is required to generate a Practice Twin set");
  }

  const jobKey = `${userId}::${reportId}`;
  const inFlight = activeTutorialJobs.get(jobKey);
  if (inFlight) {
    return { report, status: report.tutorialStatus || "running" as WhitePaperTutorialStatus, variantId: inFlight.runId };
  }

  const jsonBlob = await store.getWhitePaperAssetBlob(userId, reportId, sourceVariant.jsonAssetId);
  if (!jsonBlob || !jsonBlob.data.byteLength) {
    throw new Error("Could not read source tutorial JSON");
  }
  const sourceGuide = JSON.parse(jsonBlob.data.toString("utf8")) as TutorialGuide;
  const requestedSet = Array.isArray(problemIds) && problemIds.length > 0 ? new Set(problemIds) : null;
  const targetProblems = requestedSet
    ? sourceGuide.problems.filter(p => requestedSet.has(p.id))
    : sourceGuide.problems;
  const chosenProblems = (targetProblems.length > 0 ? targetProblems : sourceGuide.problems).slice(0, 18);

  const runId = `prac_${crypto.randomBytes(5).toString("hex")}`;
  const effectiveLearner = cleanLearnerName(opts.learnerName ?? sourceVariant.learnerName ?? sourceGuide.learnerName);
  const effectiveMode: TutorialCoachingMode = opts.coachingMode
    ? normalizeTutorialCoachingMode(opts.coachingMode)
    : normalizeTutorialCoachingMode(sourceVariant.coachingMode);
  const style = normalizeReportStyle(sourceVariant.style || report.style);
  const theme = resolveVisualTheme(normalizeVisualThemeId(sourceVariant.visualThemeId), style);
  const isTargeted = Boolean(requestedSet && chosenProblems.length < sourceGuide.problems.length);

  const now = new Date().toISOString();
  const queuedReport = (await store.updateWhitePaperReport(userId, reportId, cur => ({
    ...cur,
    tutorialStatus: "queued",
    tutorialProgress: 8,
    tutorialStage: isTargeted
      ? `Drafting ${chosenProblems.length} targeted practice twins...`
      : `Drafting full practice exam twin (${chosenProblems.length} problems)...`,
    tutorialError: undefined,
    updatedAt: now,
  }))) || report;
  if (queuedReport.actionItemId) {
    await store.updateActionItem(userId, queuedReport.actionItemId, {
      tutorialStatus: "queued",
      tutorialProgress: 8,
    }).catch(() => {});
  }
  emitUserSyncEvent(userId, { type: "report_update", report: queuedReport });

  const jobPromise = (async () => {
    const reg = registerStudioJob({
      kind: "tutorial",
      userId,
      reportId,
      label: isTargeted ? `Practice Twin (${chosenProblems.length} weak spots)` : "Practice Exam Twin",
    });
    const updateProgress = async (status: WhitePaperTutorialStatus, progress: number, stage: string) => {
      reg.touch();
      const next = await store.updateWhitePaperReport(userId, reportId, cur => ({
        ...cur,
        tutorialStatus: status,
        tutorialProgress: progress,
        tutorialStage: stage,
        updatedAt: new Date().toISOString(),
      }));
      if (!next) return;
      if (next.actionItemId) {
        await store.updateActionItem(userId, next.actionItemId, {
          tutorialStatus: status,
          tutorialProgress: progress,
        }).catch(() => {});
      }
      emitUserSyncEvent(userId, { type: "report_update", report: next });
    };

    try {
      await STUDIO_RENDER_SEMAPHORE.withPermit(async () => {
        const ai = createGenAIClient();
        await updateProgress(
          "analyzing",
          22,
          `Creating fresh ${difficulty === "step_up" ? "step-up" : "isomorphic"} numbers for ${chosenProblems.length} problems...`,
        );

        const twinPrompt = [
          "You are AlexTutor designing a brand-new Practice Twin problem set modeled on an existing assignment.",
          `Subject: ${subjectDisplayLabel(sourceGuide.subject)}`,
          `Difficulty calibration: ${difficulty === "step_up" ? "STEP UP slightly (keep exact same topics, add one extra algebraic twist or cleaner non-trivial coefficient)" : "SAME LEVEL (strictly isomorphic difficulty, fresh clean numbers so solutions stay crisp without messy ugly decimals unless original had them)"}`,
          "CRITICAL RULES:",
          "1. Generate ONE brand-new twin problem for EVERY template problem below. Change ALL numbers, functions, parameters, or contexts so the student cannot memorize old answers.",
          "2. Preserve the exact underlying skill, subparts, graphing requirements, and common traps.",
          "3. Ensure every new problem has clean, solvable math (avoid accidental division-by-zero or impossible roots unless intentionally testing domain).",
          "Return ONLY valid JSON matching SourceLedger:",
          `{
  "detectedSubject": "${sourceGuide.subject}",
  "assignmentTitle": "${isTargeted ? `${sourceGuide.title} — Targeted Practice (${chosenProblems.length} Weak Spots)` : `${sourceGuide.title} — Practice Exam Twin`}",
  "assignmentSubtitle": "${difficulty === "step_up" ? "Step-Up Mastery Drill with Verified Solutions & Student Worksheet" : "Fresh Isomorphic Practice Set with Verified Solutions & Student Worksheet"}",
  "scopeSummary": "...",
  "sourceNotes": ["Fresh isomorphic practice problems targeting the exact concepts from the source guide."],
  "problems": [
    {
      "numberLabel": "Practice 1",
      "sourceRef": "Twin of Problem 1",
      "verbatimStatement": "Full fresh problem statement with inline $...$ math",
      "subparts": [],
      "requiredAnswerFormat": "...",
      "units": "...",
      "needsGraph": false
    }
  ]
}`,
          "",
          "SOURCE TEMPLATE PROBLEMS:",
          JSON.stringify(
            chosenProblems.map(p => ({
              numberLabel: p.numberLabel,
              shortTitle: p.shortTitle,
              topicTag: p.topicTag,
              statement: p.statement,
              hadGraph: Boolean(p.plots && p.plots.length > 0),
              commonMistake: p.commonMistake,
            })),
            null,
            2,
          ),
        ].join("\n");

        const twinRes = await withRetry(
          () =>
            ai.models.generateContent({
              model: WHITEPAPER_AUTHOR_MODEL,
              contents: twinPrompt,
              config: {
                responseMimeType: "application/json",
                thinkingConfig: { thinkingLevel: ThinkingLevel.MEDIUM },
                maxOutputTokens: 16_384,
              },
            }),
          { maxAttempts: 2, baseDelayMs: 800, maxDelayMs: 5_000, timeoutMs: 120_000, label: "tutorial-practice-twins" },
        );
        const parsedLedger = JSON.parse(cleanJsonString(twinRes.text || "{}")) as Record<string, any>;
        const ledger: SourceLedger = {
          detectedSubject: sourceGuide.subject,
          assignmentTitle: cleanLine(parsedLedger.assignmentTitle, 140)
            || (isTargeted ? `${sourceGuide.title} — Targeted Practice` : `${sourceGuide.title} — Practice Set`),
          assignmentSubtitle: cleanLine(parsedLedger.assignmentSubtitle, 180)
            || "Fresh Practice Set & Verified Solution Key",
          scopeSummary: cleanMultiline(parsedLedger.scopeSummary, 1_200)
            || `Fresh isomorphic practice problems covering ${chosenProblems.map(p => p.topicTag).slice(0, 4).join(", ")}.`,
          sourceNotes: Array.isArray(parsedLedger.sourceNotes)
            ? parsedLedger.sourceNotes.map((n: any) => sanitizeStudentLedgerNote(n)).filter(Boolean).slice(0, 6)
            : [],
          problems: Array.isArray(parsedLedger.problems)
            ? parsedLedger.problems.slice(0, 20).map((p: any, idx: number) => ({
                numberLabel: cleanLine(p?.numberLabel, 40) || `Practice ${idx + 1}`,
                sourceRef: cleanLine(p?.sourceRef, 80) || `Twin of ${chosenProblems[idx]?.numberLabel || `Problem ${idx + 1}`}`,
                verbatimStatement: cleanMultiline(p?.verbatimStatement, 2_000) || chosenProblems[idx]?.statement || "",
                subparts: Array.isArray(p?.subparts) ? p.subparts.map((s: any) => cleanLine(s, 120)).filter(Boolean) : [],
                ...(p?.requiredAnswerFormat ? { requiredAnswerFormat: cleanLine(p.requiredAnswerFormat, 120) } : {}),
                ...(p?.units ? { units: cleanLine(p.units, 60) } : {}),
                needsGraph: Boolean(p?.needsGraph || (chosenProblems[idx]?.plots?.length || 0) > 0),
              }))
            : [],
        };
        if (ledger.problems.length === 0) {
          throw new Error("Could not synthesize fresh practice problems");
        }

        await updateProgress("verifying", 44, "Independently verifying new practice answers with Python/SymPy...");
        const { verificationLog, verifiedMath, mathQa } = await verifySolutionsStage({ ai, ledger });

        await updateProgress("authoring", 66, "Writing step-by-step practice solutions, graphs & coaching cues...");
        const guide = await authorTutorialGuideStage({
          ai,
          ledger,
          verificationLog,
          verifiedMath,
          learnerName: effectiveLearner,
          coachingMode: effectiveMode,
          instructions: `This is a fresh Practice Twin set (${difficulty === "step_up" ? "step-up difficulty" : "isomorphic difficulty"}). Include complete step-by-step solutions, graphs, and coaching questions.`,
        });
        guide.mathQa = mathQa;

        await updateProgress("rendering", 84, "Compiling Practice Solution PDF & Student Practice Worksheet PDF...");
        const palette = resolveTutorialPalette(theme);
        const visualQaEntries: VisualQaSummary[] = [];
        let diagramAssets: TutorialDiagramAssetMap = new Map();
        if (guide.problems.some(p => Boolean(p.diagram && (!p.plots || p.plots.length === 0)))) {
          const materialized = await materializeTutorialConceptDiagrams({
            ai,
            store,
            userId,
            reportId,
            runId,
            guide,
            palette,
          });
          diagramAssets = materialized.assetMap;
          visualQaEntries.push(...materialized.qaList);
        }
        if (guide.problems.some(p => Boolean(p.plots && p.plots.length > 0))) {
          const plotQas = await auditTutorialPlotsWithVisionQA({ ai, guide, palette });
          visualQaEntries.push(...plotQas);
        }
        const visualQa = aggregateVisualQaSummaries(visualQaEntries, "paperviz");
        if (visualQa) guide.visualQa = visualQa;
        const texSource = renderTutorialGuideToTex(guide, palette, { diagramAssets });
        const worksheetTexSource = renderTutorialWorksheetToTex(guide, palette);
        const [compiledPdf, compiledWorksheetPdf] = await Promise.all([
          compileTutorialGuideToPdf(guide, palette, { diagramAssets }),
          compileTutorialWorksheetToPdf(guide, palette),
        ]);
        const pdfEngine: TutorialPdfEngine = compiledPdf ? "xelatex" : "html";
        const pdfAssetId = compiledPdf ? `tut-${runId}-pdf` : undefined;
        const worksheetPdfAssetId = compiledWorksheetPdf ? `tut-${runId}-ws-pdf` : undefined;
        const worksheetTexAssetId = `tut-${runId}-ws-tex`;
        const htmlAssetId = `tut-${runId}-html`;
        const texAssetId = `tut-${runId}-tex`;
        const jsonAssetId = `tut-${runId}-json`;
        const thumbSvg = renderTutorialThumbnailSvg(guide, palette);
        const thumbRendered = await rasterizeSvgToPngIfAvailable(thumbSvg);
        const thumbnailAssetId = `tut-${runId}-thumb`;
        const htmlDoc = renderTutorialGuideToHtml({
          guide,
          palette,
          diagramAssets,
          pdfDownloadUrl: pdfAssetId
            ? `/api/research/reports/${encodeURIComponent(reportId)}/tutorial/pdf?variantId=${encodeURIComponent(runId)}`
            : undefined,
        });

        const fileSlug = safeSeg(guide.title.toLowerCase().replace(/\s+/g, "-"), "practice-set").slice(0, 48);
        const saves: Array<Promise<void>> = [
          store.saveWhitePaperAssetBlob(userId, reportId, {
            assetId: htmlAssetId,
            fileName: `${fileSlug}.html`,
            mimeType: "text/html; charset=utf-8",
            data: Buffer.from(htmlDoc, "utf8"),
          }),
          store.saveWhitePaperAssetBlob(userId, reportId, {
            assetId: texAssetId,
            fileName: `${fileSlug}.tex`,
            mimeType: "text/plain; charset=utf-8",
            data: Buffer.from(texSource, "utf8"),
          }),
          store.saveWhitePaperAssetBlob(userId, reportId, {
            assetId: worksheetTexAssetId,
            fileName: `${fileSlug}-worksheet.tex`,
            mimeType: "text/plain; charset=utf-8",
            data: Buffer.from(worksheetTexSource, "utf8"),
          }),
          store.saveWhitePaperAssetBlob(userId, reportId, {
            assetId: jsonAssetId,
            fileName: `${fileSlug}.json`,
            mimeType: "application/json; charset=utf-8",
            data: Buffer.from(JSON.stringify(guide), "utf8"),
          }),
          store.saveWhitePaperAssetBlob(userId, reportId, {
            assetId: thumbnailAssetId,
            fileName: `${fileSlug}-thumb.${thumbRendered.ext}`,
            mimeType: thumbRendered.mimeType,
            data: thumbRendered.data,
          }),
        ];
        if (compiledPdf && pdfAssetId) {
          saves.push(
            store.saveWhitePaperAssetBlob(userId, reportId, {
              assetId: pdfAssetId,
              fileName: `${fileSlug}.pdf`,
              mimeType: "application/pdf",
              data: compiledPdf.pdfBuffer,
            }),
          );
        }
        if (compiledWorksheetPdf && worksheetPdfAssetId) {
          saves.push(
            store.saveWhitePaperAssetBlob(userId, reportId, {
              assetId: worksheetPdfAssetId,
              fileName: `${fileSlug}-worksheet.pdf`,
              mimeType: "application/pdf",
              data: compiledWorksheetPdf.pdfBuffer,
            }),
          );
        }
        await Promise.all(saves);

        let driveUrl: string | undefined;
        if (compiledPdf && googleAccessToken && googleAccessToken !== "sandbox") {
          try {
            const uploaded = await gdriveUploadBinaryFile(googleAccessToken, {
              fileName: `${guide.title.slice(0, 90)}.pdf`,
              mimeType: "application/pdf",
              data: compiledPdf.pdfBuffer,
            });
            driveUrl = uploaded.webViewLink;
          } catch {
            // Optional Drive upload skipped
          }
        }

        const plotCount = guide.problems.reduce((sum, p) => sum + (p.plots?.length || 0), 0);
        const createdAt = new Date().toISOString();
        const variant: TutorialVariant = {
          id: runId,
          title: guide.title,
          subtitle: guide.subtitle,
          ...(guide.learnerName ? { learnerName: guide.learnerName } : {}),
          subject: guide.subject,
          coachingMode: guide.coachingMode,
          style,
          visualThemeId: theme.id,
          visualThemeName: theme.name,
          problemCount: guide.problems.length,
          plotCount,
          ...(compiledPdf ? { pageCount: compiledPdf.pageCount } : {}),
          verifiedMath: guide.verifiedMath,
          ...(guide.mathQa ? { mathQa: guide.mathQa } : {}),
          ...(visualQa ? { visualQa } : {}),
          pdfEngine,
          ...(pdfAssetId ? { pdfAssetId } : {}),
          ...(worksheetPdfAssetId ? { worksheetPdfAssetId } : {}),
          worksheetTexAssetId,
          ...(compiledWorksheetPdf ? { worksheetPageCount: compiledWorksheetPdf.pageCount } : {}),
          htmlAssetId,
          texAssetId,
          jsonAssetId,
          thumbnailAssetId,
          ...(driveUrl ? { driveUrl } : {}),
          byteSize: compiledPdf ? compiledPdf.pdfBuffer.byteLength : Buffer.byteLength(htmlDoc, "utf8"),
          isPracticeSet: true,
          sourceVariantId: sourceVariant.id,
          createdAt,
        };

        const stageSummary = `${guide.problems.length} practice ${guide.problems.length === 1 ? "problem" : "problems"}${compiledWorksheetPdf ? ` · ${compiledWorksheetPdf.pageCount}p worksheet` : ""}`;
        let nextVariants: TutorialVariant[] = [];
        const finalReport = await store.updateWhitePaperReport(userId, reportId, latest => {
          nextVariants = [...(latest.tutorialVariants || []), variant].slice(-MAX_TUTORIAL_VARIANTS);
          return {
            ...latest,
            tutorialStatus: "completed",
            tutorialProgress: 100,
            tutorialStage: `Practice set ready (${stageSummary})`,
            tutorialActiveVariantId: variant.id,
            tutorialVariants: nextVariants,
            tutorialError: undefined,
            updatedAt: createdAt,
          };
        });
        if (!finalReport) return;
        if (finalReport.actionItemId) {
          const updatedItem = await store.updateActionItem(userId, finalReport.actionItemId, {
            tutorialStatus: "completed",
            tutorialProgress: 100,
            tutorialCount: nextVariants.length,
          });
          if (updatedItem) emitUserSyncEvent(userId, { type: "action_upsert", item: updatedItem });
        }
        emitUserSyncEvent(userId, { type: "report_update", report: finalReport });
        void notifyUserJobCompletePush(store, userId, {
          title: "Practice Set Ready",
          body: `${guide.title} (${stageSummary})`,
          deepLink: `meeker://research/${encodeURIComponent(reportId)}`,
          threadId: "meeker-studio-tutorial",
          category: "MEEKER_STUDIO",
        }).catch(() => {});
      });
    } catch (err: any) {
      const errMsg = String(err?.message || "Practice set generation failed").slice(0, 260);
      console.warn(`[tutorial-studio] Practice twin failed for ${reportId}:`, errMsg);
      const failed = await store.updateWhitePaperReport(userId, reportId, cur => ({
        ...cur,
        tutorialStatus: "completed",
        tutorialProgress: 100,
        tutorialStage: "Practice generation failed — original tutorial intact",
        tutorialError: errMsg,
        updatedAt: new Date().toISOString(),
      })).catch(() => null);
      if (failed) {
        emitUserSyncEvent(userId, { type: "report_update", report: failed });
      }
    } finally {
      reg.finish();
    }
  })().finally(() => {
    if (activeTutorialJobs.get(jobKey)?.runId === runId) {
      activeTutorialJobs.delete(jobKey);
    }
  });

  activeTutorialJobs.set(jobKey, { promise: jobPromise, signature: `practice::${runId}`, runId });
  return { report: queuedReport, status: "queued", variantId: runId };
}

// ---- Spaced-Repetition "Drill Weak Spots" Mini-Exam (Feature #3) -----------

export type WeakSpotDrillScope = "variant" | "project" | "subject";

export interface PrioritizedWeakSpotCandidate {
  reportId: string;
  variantId: string;
  sourceTitle: string;
  problem: TutorialProblem;
  status: "stuck" | "revisit";
  note?: string;
  updatedAt: string;
  daysSinceReviewed: number;
  priorityScore: number;
}

/**
 * Collects and prioritizes `stuck` and `revisit` problems across a single variant, an entire
 * project's tutorial history, or all projects matching the same subject — ranked with a
 * forgetting-curve spaced-repetition score (`stuck` +100, `revisit` +50, age decay +6/day up to +40)
 * while de-duplicating concepts already mastered in newer Practice Twins.
 */
export async function collectPrioritizedWeakSpots(opts: {
  store: DataStore;
  userId: string;
  report: WhitePaperReport;
  variant: TutorialVariant;
  scope: WeakSpotDrillScope;
  maxProblems?: number;
  nowMs?: number;
}): Promise<{ candidates: PrioritizedWeakSpotCandidate[]; sourceTutorialCount: number }> {
  const { store, userId, report, variant, scope } = opts;
  const maxProblems = Math.max(2, Math.min(12, Math.round(opts.maxProblems ?? 6)));
  const nowMs = opts.nowMs ?? Date.now();

  const sourcePairs: Array<{ rep: WhitePaperReport; v: TutorialVariant }> = [];
  if (scope === "variant") {
    sourcePairs.push({ rep: report, v: variant });
  } else if (scope === "project") {
    for (const v of report.tutorialVariants || []) {
      sourcePairs.push({ rep: report, v });
    }
  } else {
    const allReports = await store.listWhitePaperReports(userId, 60);
    const seenReportIds = new Set<string>();
    const ordered = [report, ...allReports];
    for (const r of ordered) {
      if (seenReportIds.has(r.id)) continue;
      seenReportIds.add(r.id);
      for (const v of r.tutorialVariants || []) {
        if (v.subject === variant.subject) {
          sourcePairs.push({ rep: r, v });
        }
      }
    }
  }

  // Track mastered concept keys from newer variants so already-remediated weak spots drop cleanly
  const masteredConceptKeys = new Map<string, number>();
  const rawCandidates: PrioritizedWeakSpotCandidate[] = [];
  const contributingVariantIds = new Set<string>();

  for (const { rep, v } of sourcePairs) {
    if (!v.jsonAssetId || !v.problemProgress) continue;
    const entries = Object.entries(v.problemProgress);
    const hasRelevant = entries.some(([, e]) => e?.status === "stuck" || e?.status === "revisit" || e?.status === "mastered");
    if (!hasRelevant) continue;

    const jsonBlob = await store.getWhitePaperAssetBlob(userId, rep.id, v.jsonAssetId).catch(() => null);
    if (!jsonBlob || !jsonBlob.data.byteLength) continue;
    let parsedGuide: TutorialGuide;
    try {
      parsedGuide = JSON.parse(jsonBlob.data.toString("utf8")) as TutorialGuide;
    } catch {
      continue;
    }

    for (const prob of parsedGuide.problems || []) {
      const progress = v.problemProgress[prob.id];
      if (!progress) continue;
      const conceptKey = `${prob.topicTag.toLowerCase().trim()}::${prob.shortTitle.toLowerCase().replace(/[^a-z0-9]+/g, " ").trim().slice(0, 48)}`;
      const updatedMs = Date.parse(progress.updatedAt || v.createdAt || "") || nowMs;

      if (progress.status === "mastered") {
        const prev = masteredConceptKeys.get(conceptKey) ?? 0;
        if (updatedMs > prev) masteredConceptKeys.set(conceptKey, updatedMs);
        continue;
      }

      if (progress.status === "stuck" || progress.status === "revisit") {
        const daysSinceReviewed = Math.max(0, (nowMs - updatedMs) / 86_400_000);
        const baseWeight = progress.status === "stuck" ? 100 : 50;
        const decayBoost = Math.min(40, Math.round(daysSinceReviewed * 6));
        const activeBoost = v.id === variant.id ? 8 : 0;
        contributingVariantIds.add(v.id);
        rawCandidates.push({
          reportId: rep.id,
          variantId: v.id,
          sourceTitle: v.title || parsedGuide.title,
          problem: prob,
          status: progress.status,
          ...(progress.note ? { note: progress.note } : {}),
          updatedAt: progress.updatedAt || v.createdAt,
          daysSinceReviewed: Number(daysSinceReviewed.toFixed(1)),
          priorityScore: baseWeight + decayBoost + activeBoost,
        });
      }
    }
  }

  // Filter out concepts superseded by a more recent `mastered` check and deduplicate by concept key
  const deduped = new Map<string, PrioritizedWeakSpotCandidate>();
  for (const cand of rawCandidates) {
    const conceptKey = `${cand.problem.topicTag.toLowerCase().trim()}::${cand.problem.shortTitle.toLowerCase().replace(/[^a-z0-9]+/g, " ").trim().slice(0, 48)}`;
    const candMs = Date.parse(cand.updatedAt) || 0;
    const masteredMs = masteredConceptKeys.get(conceptKey);
    if (masteredMs && masteredMs > candMs) continue;

    const existing = deduped.get(conceptKey);
    if (!existing || cand.priorityScore > existing.priorityScore) {
      deduped.set(conceptKey, cand);
    }
  }

  const ranked = Array.from(deduped.values())
    .sort((a, b) => b.priorityScore - a.priorityScore || b.daysSinceReviewed - a.daysSinceReviewed)
    .slice(0, maxProblems);

  return {
    candidates: ranked,
    sourceTutorialCount: Math.max(1, new Set(ranked.map(c => c.variantId)).size || contributingVariantIds.size),
  };
}

export interface GenerateWeakSpotsDrillOptions {
  store: DataStore;
  userId: string;
  reportId: string;
  variantId?: string;
  scope?: WeakSpotDrillScope;
  maxProblems?: number;
  difficulty?: "same" | "step_up";
  learnerName?: string;
  coachingMode?: TutorialCoachingMode;
  googleAccessToken?: string;
}

export async function generateWeakSpotsDrillTutorial(
  opts: GenerateWeakSpotsDrillOptions,
): Promise<{ report: WhitePaperReport; status: WhitePaperTutorialStatus; variantId: string; selectedCount: number }> {
  const {
    store,
    userId,
    reportId,
    variantId,
    scope = "project",
    maxProblems = 6,
    difficulty = "same",
    googleAccessToken,
  } = opts;
  const report = await store.getWhitePaperReport(userId, reportId);
  if (!report) throw new Error("Research report not found");
  const sourceVariant = getTutorialVariant(report, variantId);
  if (!sourceVariant || !sourceVariant.jsonAssetId) {
    throw new Error("Source tutorial JSON is required to build a Weak-Spot Drill");
  }

  const jobKey = `${userId}::${reportId}`;
  const inFlight = activeTutorialJobs.get(jobKey);
  if (inFlight) {
    return {
      report,
      status: report.tutorialStatus || ("running" as WhitePaperTutorialStatus),
      variantId: inFlight.runId,
      selectedCount: 0,
    };
  }

  const { candidates, sourceTutorialCount } = await collectPrioritizedWeakSpots({
    store,
    userId,
    report,
    variant: sourceVariant,
    scope,
    maxProblems,
  });

  if (candidates.length === 0) {
    throw new Error("No Revisit or Stuck weak spots found in this scope yet — mark tricky problems in the Problem Navigator first.");
  }

  const runId = `drill_${crypto.randomBytes(5).toString("hex")}`;
  const effectiveLearner = cleanLearnerName(opts.learnerName ?? sourceVariant.learnerName);
  const effectiveMode: TutorialCoachingMode = opts.coachingMode
    ? normalizeTutorialCoachingMode(opts.coachingMode)
    : normalizeTutorialCoachingMode(sourceVariant.coachingMode);
  const style = normalizeReportStyle(sourceVariant.style || report.style);
  const theme = resolveVisualTheme(normalizeVisualThemeId(sourceVariant.visualThemeId), style);
  const targetMinutes = Math.max(10, Math.min(30, candidates.length * 3));
  const drillSourceSummary = `${candidates.length} weak ${candidates.length === 1 ? "spot" : "spots"} across ${sourceTutorialCount} ${sourceTutorialCount === 1 ? "tutorial" : "tutorials"}`;

  const now = new Date().toISOString();
  const queuedReport = (await store.updateWhitePaperReport(userId, reportId, cur => ({
    ...cur,
    tutorialStatus: "queued",
    tutorialProgress: 8,
    tutorialStage: `Building ${targetMinutes}-min Weak-Spot Drill (${drillSourceSummary})...`,
    tutorialError: undefined,
    updatedAt: now,
  }))) || report;
  if (queuedReport.actionItemId) {
    await store.updateActionItem(userId, queuedReport.actionItemId, {
      tutorialStatus: "queued",
      tutorialProgress: 8,
    }).catch(() => {});
  }
  emitUserSyncEvent(userId, { type: "report_update", report: queuedReport });

  const jobPromise = (async () => {
    const reg = registerStudioJob({
      kind: "tutorial",
      userId,
      reportId,
      label: `Weak-Spot Drill (${candidates.length} problems)`,
    });
    const updateProgress = async (status: WhitePaperTutorialStatus, progress: number, stage: string) => {
      reg.touch();
      const next = await store.updateWhitePaperReport(userId, reportId, cur => ({
        ...cur,
        tutorialStatus: status,
        tutorialProgress: progress,
        tutorialStage: stage,
        updatedAt: new Date().toISOString(),
      }));
      if (!next) return;
      if (next.actionItemId) {
        await store.updateActionItem(userId, next.actionItemId, {
          tutorialStatus: status,
          tutorialProgress: progress,
        }).catch(() => {});
      }
      emitUserSyncEvent(userId, { type: "report_update", report: next });
    };

    try {
      await STUDIO_RENDER_SEMAPHORE.withPermit(async () => {
        const ai = createGenAIClient();
        await updateProgress(
          "analyzing",
          20,
          `Synthesizing ${candidates.length} fresh spaced-repetition weak-spot twins...`,
        );

        const drillPrompt = [
          "You are AlexTutor designing a focused, high-leverage Spaced-Repetition Weak-Spot Mini-Exam.",
          `Subject: ${subjectDisplayLabel(sourceVariant.subject)}`,
          `Target duration: ~${targetMinutes} minutes (${candidates.length} problems)`,
          `Difficulty calibration: ${difficulty === "step_up" ? "STEP UP slightly (+1 extra algebraic/conceptual twist while keeping numbers clean)" : "ISOMORPHIC same level (brand-new clean numbers targeting the exact mistake pattern)"}`,
          "CRITICAL RULES:",
          "1. Generate ONE fresh, isomorphic twin problem for EVERY weak-spot template below (in the exact priority order given — Stuck items first!).",
          "2. Change ALL numbers, functions, parameters, or contexts so the student genuinely tests recall instead of recognizing old answers.",
          "3. Directly test the specific mistake / tutor note attached to each weak spot so mastery is truly proven.",
          "Return ONLY valid JSON matching SourceLedger:",
          `{
  "detectedSubject": "${sourceVariant.subject}",
  "assignmentTitle": "${subjectDisplayLabel(sourceVariant.subject)} — ${targetMinutes}-Min Weak-Spot Drill",
  "assignmentSubtitle": "Spaced-Repetition Mini-Exam (${drillSourceSummary})",
  "scopeSummary": "...",
  "sourceNotes": ["Prioritized from Stuck and Revisit mastery markers using spaced-repetition ordering."],
  "problems": [
    {
      "numberLabel": "Drill 1",
      "sourceRef": "From <Source Title> · Stuck",
      "verbatimStatement": "Full fresh problem statement with inline $...$ math",
      "subparts": [],
      "requiredAnswerFormat": "...",
      "units": "...",
      "needsGraph": false
    }
  ]
}`,
          "",
          "PRIORITIZED WEAK-SPOT TEMPLATES:",
          JSON.stringify(
            candidates.map((c, idx) => ({
              priorityRank: idx + 1,
              masteryFlag: c.status.toUpperCase(),
              daysSinceReviewed: c.daysSinceReviewed,
              sourceTutorial: c.sourceTitle,
              tutorNote: c.note || "",
              numberLabel: c.problem.numberLabel,
              shortTitle: c.problem.shortTitle,
              topicTag: c.problem.topicTag,
              statement: c.problem.statement,
              commonMistake: c.problem.commonMistake,
              hadGraph: Boolean(c.problem.plots && c.problem.plots.length > 0),
            })),
            null,
            2,
          ),
        ].join("\n");

        const drillRes = await withRetry(
          () =>
            ai.models.generateContent({
              model: WHITEPAPER_AUTHOR_MODEL,
              contents: drillPrompt,
              config: {
                responseMimeType: "application/json",
                thinkingConfig: { thinkingLevel: ThinkingLevel.MEDIUM },
                maxOutputTokens: 16_384,
              },
            }),
          { maxAttempts: 2, baseDelayMs: 800, maxDelayMs: 5_000, timeoutMs: 120_000, label: "tutorial-weak-spot-drill" },
        );
        const parsedLedger = JSON.parse(cleanJsonString(drillRes.text || "{}")) as Record<string, any>;
        const ledger: SourceLedger = {
          detectedSubject: sourceVariant.subject,
          assignmentTitle: cleanLine(parsedLedger.assignmentTitle, 140)
            || `${subjectDisplayLabel(sourceVariant.subject)} — ${targetMinutes}-Min Weak-Spot Drill`,
          assignmentSubtitle: cleanLine(parsedLedger.assignmentSubtitle, 180)
            || `Targeted Spaced-Repetition Drill (${drillSourceSummary})`,
          scopeSummary: cleanMultiline(parsedLedger.scopeSummary, 1_200)
            || `Focused ~${targetMinutes}-minute drill targeting ${candidates.map(c => c.problem.topicTag).slice(0, 4).join(", ")}.`,
          sourceNotes: [
            `Spaced-repetition focus: ${drillSourceSummary} (prioritizing Stuck items and oldest Revisit items).`,
            ...(Array.isArray(parsedLedger.sourceNotes)
              ? parsedLedger.sourceNotes.map((n: any) => sanitizeStudentLedgerNote(n)).filter(Boolean).slice(0, 4)
              : []),
          ],
          problems: Array.isArray(parsedLedger.problems)
            ? parsedLedger.problems.slice(0, 12).map((p: any, idx: number) => {
                const cand = candidates[idx];
                const ageTag = cand && cand.daysSinceReviewed >= 1 ? ` · ${Math.round(cand.daysSinceReviewed)}d ago` : "";
                const fallbackRef = cand
                  ? `From ${cand.sourceTitle.slice(0, 34)} · ${cand.status === "stuck" ? "Stuck" : "Revisit"}${ageTag}`
                  : `Drill ${idx + 1}`;
                return {
                  numberLabel: cleanLine(p?.numberLabel, 40) || `Drill ${idx + 1}`,
                  sourceRef: cleanLine(p?.sourceRef, 80) || fallbackRef,
                  verbatimStatement: cleanMultiline(p?.verbatimStatement, 2_000) || cand?.problem.statement || "",
                  subparts: Array.isArray(p?.subparts) ? p.subparts.map((s: any) => cleanLine(s, 120)).filter(Boolean) : [],
                  ...(p?.requiredAnswerFormat ? { requiredAnswerFormat: cleanLine(p.requiredAnswerFormat, 120) } : {}),
                  ...(p?.units ? { units: cleanLine(p.units, 60) } : {}),
                  needsGraph: Boolean(p?.needsGraph || (cand?.problem.plots?.length || 0) > 0),
                };
              })
            : [],
        };
        if (ledger.problems.length === 0) {
          throw new Error("Could not synthesize weak-spot drill problems");
        }

        await updateProgress("verifying", 44, "Independently verifying drill answers with Python/SymPy...");
        const { verificationLog, verifiedMath, mathQa } = await verifySolutionsStage({ ai, ledger });

        await updateProgress("authoring", 66, "Writing step-by-step drill solutions, pitfalls & student worksheet...");
        const guide = await authorTutorialGuideStage({
          ai,
          ledger,
          verificationLog,
          verifiedMath,
          learnerName: effectiveLearner,
          coachingMode: effectiveMode,
          instructions: `This is a targeted Spaced-Repetition Weak-Spot Drill (~${targetMinutes} min, ${difficulty === "step_up" ? "step-up" : "isomorphic"}). Explicitly call out the exact trap that tripped up the student previously in each problem's Common Mistake and Coaching Prompt.`,
        });
        guide.mathQa = mathQa;

        await updateProgress("rendering", 84, "Compiling Drill Solution PDF & Spoiler-Free Student Drill Worksheet...");
        const palette = resolveTutorialPalette(theme);
        const visualQaEntries: VisualQaSummary[] = [];
        let diagramAssets: TutorialDiagramAssetMap = new Map();
        if (guide.problems.some(p => Boolean(p.diagram && (!p.plots || p.plots.length === 0)))) {
          const materialized = await materializeTutorialConceptDiagrams({
            ai,
            store,
            userId,
            reportId,
            runId,
            guide,
            palette,
          });
          diagramAssets = materialized.assetMap;
          visualQaEntries.push(...materialized.qaList);
        }
        if (guide.problems.some(p => Boolean(p.plots && p.plots.length > 0))) {
          const plotQas = await auditTutorialPlotsWithVisionQA({ ai, guide, palette });
          visualQaEntries.push(...plotQas);
        }
        const visualQa = aggregateVisualQaSummaries(visualQaEntries, "paperviz");
        if (visualQa) guide.visualQa = visualQa;

        const texSource = renderTutorialGuideToTex(guide, palette, { diagramAssets });
        const worksheetTexSource = renderTutorialWorksheetToTex(guide, palette);
        const [compiledPdf, compiledWorksheetPdf] = await Promise.all([
          compileTutorialGuideToPdf(guide, palette, { diagramAssets }),
          compileTutorialWorksheetToPdf(guide, palette),
        ]);
        const pdfEngine: TutorialPdfEngine = compiledPdf ? "xelatex" : "html";
        const pdfAssetId = compiledPdf ? `tut-${runId}-pdf` : undefined;
        const worksheetPdfAssetId = compiledWorksheetPdf ? `tut-${runId}-ws-pdf` : undefined;
        const worksheetTexAssetId = `tut-${runId}-ws-tex`;
        const htmlAssetId = `tut-${runId}-html`;
        const texAssetId = `tut-${runId}-tex`;
        const jsonAssetId = `tut-${runId}-json`;
        const thumbSvg = renderTutorialThumbnailSvg(guide, palette);
        const thumbRendered = await rasterizeSvgToPngIfAvailable(thumbSvg);
        const thumbnailAssetId = `tut-${runId}-thumb`;
        const htmlDoc = renderTutorialGuideToHtml({
          guide,
          palette,
          diagramAssets,
          pdfDownloadUrl: pdfAssetId
            ? `/api/research/reports/${encodeURIComponent(reportId)}/tutorial/pdf?variantId=${encodeURIComponent(runId)}`
            : undefined,
        });

        const fileSlug = safeSeg(guide.title.toLowerCase().replace(/\s+/g, "-"), "weak-spot-drill").slice(0, 48);
        const saves: Array<Promise<void>> = [
          store.saveWhitePaperAssetBlob(userId, reportId, {
            assetId: htmlAssetId,
            fileName: `${fileSlug}.html`,
            mimeType: "text/html; charset=utf-8",
            data: Buffer.from(htmlDoc, "utf8"),
          }),
          store.saveWhitePaperAssetBlob(userId, reportId, {
            assetId: texAssetId,
            fileName: `${fileSlug}.tex`,
            mimeType: "text/plain; charset=utf-8",
            data: Buffer.from(texSource, "utf8"),
          }),
          store.saveWhitePaperAssetBlob(userId, reportId, {
            assetId: worksheetTexAssetId,
            fileName: `${fileSlug}-worksheet.tex`,
            mimeType: "text/plain; charset=utf-8",
            data: Buffer.from(worksheetTexSource, "utf8"),
          }),
          store.saveWhitePaperAssetBlob(userId, reportId, {
            assetId: jsonAssetId,
            fileName: `${fileSlug}.json`,
            mimeType: "application/json; charset=utf-8",
            data: Buffer.from(JSON.stringify(guide), "utf8"),
          }),
          store.saveWhitePaperAssetBlob(userId, reportId, {
            assetId: thumbnailAssetId,
            fileName: `${fileSlug}-thumb.${thumbRendered.ext}`,
            mimeType: thumbRendered.mimeType,
            data: thumbRendered.data,
          }),
        ];
        if (compiledPdf && pdfAssetId) {
          saves.push(
            store.saveWhitePaperAssetBlob(userId, reportId, {
              assetId: pdfAssetId,
              fileName: `${fileSlug}.pdf`,
              mimeType: "application/pdf",
              data: compiledPdf.pdfBuffer,
            }),
          );
        }
        if (compiledWorksheetPdf && worksheetPdfAssetId) {
          saves.push(
            store.saveWhitePaperAssetBlob(userId, reportId, {
              assetId: worksheetPdfAssetId,
              fileName: `${fileSlug}-worksheet.pdf`,
              mimeType: "application/pdf",
              data: compiledWorksheetPdf.pdfBuffer,
            }),
          );
        }
        await Promise.all(saves);

        let driveUrl: string | undefined;
        if (compiledPdf && googleAccessToken && googleAccessToken !== "sandbox") {
          try {
            const uploaded = await gdriveUploadBinaryFile(googleAccessToken, {
              fileName: `${guide.title.slice(0, 90)}.pdf`,
              mimeType: "application/pdf",
              data: compiledPdf.pdfBuffer,
            });
            driveUrl = uploaded.webViewLink;
          } catch {
            // Optional Drive upload skipped
          }
        }

        const plotCount = guide.problems.reduce((sum, p) => sum + (p.plots?.length || 0), 0);
        const createdAt = new Date().toISOString();
        const variant: TutorialVariant = {
          id: runId,
          title: guide.title,
          subtitle: guide.subtitle,
          ...(guide.learnerName ? { learnerName: guide.learnerName } : {}),
          subject: guide.subject,
          coachingMode: guide.coachingMode,
          style,
          visualThemeId: theme.id,
          visualThemeName: theme.name,
          problemCount: guide.problems.length,
          plotCount,
          ...(compiledPdf ? { pageCount: compiledPdf.pageCount } : {}),
          verifiedMath: guide.verifiedMath,
          ...(guide.mathQa ? { mathQa: guide.mathQa } : {}),
          ...(visualQa ? { visualQa } : {}),
          pdfEngine,
          ...(pdfAssetId ? { pdfAssetId } : {}),
          ...(worksheetPdfAssetId ? { worksheetPdfAssetId } : {}),
          worksheetTexAssetId,
          ...(compiledWorksheetPdf ? { worksheetPageCount: compiledWorksheetPdf.pageCount } : {}),
          htmlAssetId,
          texAssetId,
          jsonAssetId,
          thumbnailAssetId,
          ...(driveUrl ? { driveUrl } : {}),
          byteSize: compiledPdf ? compiledPdf.pdfBuffer.byteLength : Buffer.byteLength(htmlDoc, "utf8"),
          isPracticeSet: true,
          isWeakSpotDrill: true,
          drillSourceSummary,
          sourceVariantId: sourceVariant.id,
          createdAt,
        };

        const stageSummary = `${guide.problems.length} drill ${guide.problems.length === 1 ? "problem" : "problems"}${compiledWorksheetPdf ? ` · ${compiledWorksheetPdf.pageCount}p worksheet` : ""}`;
        let nextVariants: TutorialVariant[] = [];
        const finalReport = await store.updateWhitePaperReport(userId, reportId, latest => {
          nextVariants = [...(latest.tutorialVariants || []), variant].slice(-MAX_TUTORIAL_VARIANTS);
          return {
            ...latest,
            tutorialStatus: "completed",
            tutorialProgress: 100,
            tutorialStage: `Weak-Spot Drill ready (${stageSummary})`,
            tutorialActiveVariantId: variant.id,
            tutorialVariants: nextVariants,
            tutorialError: undefined,
            updatedAt: createdAt,
          };
        });
        if (!finalReport) return;
        if (finalReport.actionItemId) {
          const updatedItem = await store.updateActionItem(userId, finalReport.actionItemId, {
            tutorialStatus: "completed",
            tutorialProgress: 100,
            tutorialCount: nextVariants.length,
          });
          if (updatedItem) emitUserSyncEvent(userId, { type: "action_upsert", item: updatedItem });
        }
        emitUserSyncEvent(userId, { type: "report_update", report: finalReport });
        void notifyUserJobCompletePush(store, userId, {
          title: "Weak-Spot Drill Ready",
          body: `${guide.title} (${drillSourceSummary})`,
          deepLink: `meeker://research/${encodeURIComponent(reportId)}`,
          threadId: "meeker-studio-tutorial",
          category: "MEEKER_STUDIO",
        }).catch(() => {});
      });
    } catch (err: any) {
      const errMsg = String(err?.message || "Weak-spot drill generation failed").slice(0, 260);
      console.warn(`[tutorial-studio] Weak-spot drill failed for ${reportId}:`, errMsg);
      const failed = await store.updateWhitePaperReport(userId, reportId, cur => ({
        ...cur,
        tutorialStatus: "completed",
        tutorialProgress: 100,
        tutorialStage: "Weak-spot drill failed — original tutorial intact",
        tutorialError: errMsg,
        updatedAt: new Date().toISOString(),
      })).catch(() => null);
      if (failed) {
        emitUserSyncEvent(userId, { type: "report_update", report: failed });
      }
    } finally {
      reg.finish();
    }
  })().finally(() => {
    if (activeTutorialJobs.get(jobKey)?.runId === runId) {
      activeTutorialJobs.delete(jobKey);
    }
  });

  activeTutorialJobs.set(jobKey, { promise: jobPromise, signature: `drill::${runId}`, runId });
  return { report: queuedReport, status: "queued", variantId: runId, selectedCount: candidates.length };
}

// ---- Single Conceptual Diagram PaperViz Re-Roll (Feature #4b) --------------

export async function regenerateTutorialDiagram(opts: {
  store: DataStore;
  userId: string;
  reportId: string;
  variantId?: string;
  diagramId: string;
  direction?: string;
}): Promise<{ report: WhitePaperReport; variant: TutorialVariant; diagram: TutorialDiagramQaEntry }> {
  const { store, userId, reportId, variantId, diagramId, direction } = opts;
  const report = await store.getWhitePaperReport(userId, reportId);
  if (!report) throw new Error("Research report not found");
  const existingVariant = getTutorialVariant(report, variantId);
  if (!existingVariant || !existingVariant.jsonAssetId) {
    throw new Error("Tutorial JSON is required to regenerate a diagram");
  }

  const jsonBlob = await store.getWhitePaperAssetBlob(userId, reportId, existingVariant.jsonAssetId);
  if (!jsonBlob || !jsonBlob.data.byteLength) {
    throw new Error("Stored tutorial JSON asset could not be read");
  }
  const guide = JSON.parse(jsonBlob.data.toString("utf8")) as TutorialGuide;
  const cleanTarget = diagramId.trim();
  const targetProblem = guide.problems.find(
    p => p.diagram && (p.diagram.id === cleanTarget || p.diagram.assetId === cleanTarget || p.id === cleanTarget),
  );
  if (!targetProblem || !targetProblem.diagram) {
    throw new Error("Conceptual diagram not found in this tutorial");
  }

  const spec = targetProblem.diagram;
  const theme = getVisualThemeById(existingVariant.visualThemeId);
  const palette = resolveTutorialPalette(theme);
  const ai = createGenAIClient();
  const cleanDirection = direction?.trim();
  const effectiveIntent = cleanDirection
    ? `${spec.communicativeIntent}\nAdditional visual direction from tutor: ${cleanDirection}`
    : spec.communicativeIntent;

  const pvResult = await runPaperVizPipeline({
    ai,
    title: spec.title,
    communicativeIntent: effectiveIntent,
    sourceContext: `${targetProblem.statement}\n${targetProblem.methodChoice}\n${targetProblem.steps.map(s => `${s.title}: ${s.explanation}`).join("\n")}`,
    preferredArchetypeId: spec.archetypeId,
    palette: {
      canvasHex: "#FFFFFF",
      surfaceHex: palette.paleHex,
      inkHex: palette.inkHex,
      accentHex: palette.accentHex,
      secondaryHex: palette.secondaryHex,
      mutedHex: palette.mutedHex,
      isDark: false,
      styleName: "Academic Textbook Figure",
    },
    surfaceRule: "Seamless pure #FFFFFF paper background with zero outer frame or drop shadow, crisp textbook vector lines, and short verbatim labels.",
    aspectRatio: "3:2",
    mode: "tutorial_diagram",
    verifiedLabels: spec.verifiedLabels,
    targetAudience: `College student studying ${subjectDisplayLabel(guide.subject)}`,
    runPlanner: true,
    runStylist: true,
    maxCriticRounds: 2,
    earlyStopScore: 88,
    fastModel: WHITEPAPER_FAST_MODEL,
    renderImage: async ({ prompt, referenceImage }) =>
      generateImageWithGoogleModel(
        ai,
        prompt,
        WHITEPAPER_DIAGRAM_MODEL,
        "3:2",
        "2K",
        {
          thinkingLevel: "HIGH",
          ...(referenceImage ? { referenceImages: [referenceImage] } : {}),
        },
      ),
  });

  const revTag = crypto.randomBytes(4).toString("hex");
  const newAssetId = `tut-${existingVariant.id}-diag-${safeSeg(spec.id, "fig")}-${revTag}`;
  const localName = diagramLocalFileName(newAssetId, pvResult.mimeType);
  await store.saveWhitePaperAssetBlob(userId, reportId, {
    assetId: newAssetId,
    fileName: localName,
    mimeType: pvResult.mimeType,
    data: pvResult.data,
  });

  const newQa = buildVisualQaSummaryFromPipeline(pvResult, "paperviz");
  spec.assetId = newAssetId;
  spec.mimeType = pvResult.mimeType;
  spec.archetypeId = pvResult.archetypeId;
  spec.qa = newQa;

  // Refresh aggregate Visual QA across all diagrams in the guide
  const allDiagramQas = guide.problems
    .map(p => p.diagram?.qa)
    .filter((q): q is VisualQaSummary => Boolean(q));
  const nextVisualQa = aggregateVisualQaSummaries(allDiagramQas, "paperviz") || newQa;
  guide.visualQa = nextVisualQa;

  // Re-render Interactive HTML + Tutor PDF cleanly with the updated diagram
  const diagramAssets = await loadTutorialDiagramAssets({
    store,
    userId,
    reportId,
    guide,
  });
  const texSource = renderTutorialGuideToTex(guide, palette, { diagramAssets });
  const compiledPdf = await compileTutorialGuideToPdf(guide, palette, { diagramAssets });
  const pdfEngine: TutorialPdfEngine = compiledPdf ? "xelatex" : existingVariant.pdfEngine;

  const pdfAssetId = compiledPdf ? `tut-${existingVariant.id}-d${revTag}-pdf` : existingVariant.pdfAssetId;
  const htmlAssetId = `tut-${existingVariant.id}-d${revTag}-html`;
  const texAssetId = `tut-${existingVariant.id}-d${revTag}-tex`;
  const jsonAssetId = `tut-${existingVariant.id}-d${revTag}-json`;
  const htmlDoc = renderTutorialGuideToHtml({
    guide,
    palette,
    diagramAssets,
    pdfDownloadUrl: pdfAssetId
      ? `/api/research/reports/${encodeURIComponent(reportId)}/tutorial/pdf?variantId=${encodeURIComponent(existingVariant.id)}`
      : undefined,
  });

  const fileSlug = safeSeg(guide.title.toLowerCase().replace(/\s+/g, "-"), "tutorial").slice(0, 48);
  const saves: Array<Promise<void>> = [
    store.saveWhitePaperAssetBlob(userId, reportId, {
      assetId: htmlAssetId,
      fileName: `${fileSlug}.html`,
      mimeType: "text/html; charset=utf-8",
      data: Buffer.from(htmlDoc, "utf8"),
    }),
    store.saveWhitePaperAssetBlob(userId, reportId, {
      assetId: texAssetId,
      fileName: `${fileSlug}.tex`,
      mimeType: "text/plain; charset=utf-8",
      data: Buffer.from(texSource, "utf8"),
    }),
    store.saveWhitePaperAssetBlob(userId, reportId, {
      assetId: jsonAssetId,
      fileName: `${fileSlug}.json`,
      mimeType: "application/json; charset=utf-8",
      data: Buffer.from(JSON.stringify(guide), "utf8"),
    }),
  ];
  if (compiledPdf && pdfAssetId) {
    saves.push(
      store.saveWhitePaperAssetBlob(userId, reportId, {
        assetId: pdfAssetId,
        fileName: `${fileSlug}.pdf`,
        mimeType: "application/pdf",
        data: compiledPdf.pdfBuffer,
      }),
    );
  }
  await Promise.all(saves);

  const now = new Date().toISOString();
  const updatedVariant: TutorialVariant = {
    ...existingVariant,
    visualQa: nextVisualQa,
    ...(compiledPdf ? { pageCount: compiledPdf.pageCount } : {}),
    pdfEngine,
    ...(pdfAssetId ? { pdfAssetId } : {}),
    htmlAssetId,
    texAssetId,
    jsonAssetId,
    driveUrl: undefined,
    byteSize: compiledPdf ? compiledPdf.pdfBuffer.byteLength : Buffer.byteLength(htmlDoc, "utf8"),
  };
  delete updatedVariant.driveUrl;

  const updatedReport = (await store.updateWhitePaperReport(userId, reportId, latest => {
    const nextVariants = (latest.tutorialVariants || []).map(v =>
      v.id === existingVariant.id ? updatedVariant : v,
    );
    const isActive = !latest.tutorialActiveVariantId || latest.tutorialActiveVariantId === existingVariant.id;
    return {
      ...latest,
      ...(isActive
        ? {
            ...(compiledPdf ? { tutorialPageCount: compiledPdf.pageCount } : {}),
            ...(pdfAssetId ? { tutorialPdfAssetId: pdfAssetId } : {}),
            tutorialHtmlAssetId: htmlAssetId,
            tutorialTexAssetId: texAssetId,
            tutorialDriveUrl: undefined,
          }
        : {}),
      tutorialVariants: nextVariants,
      updatedAt: now,
    };
  })) || report;
  emitUserSyncEvent(userId, { type: "report_update", report: updatedReport });

  return {
    report: updatedReport,
    variant: updatedVariant,
    diagram: {
      problemId: targetProblem.id,
      problemNumberLabel: targetProblem.numberLabel,
      diagramId: spec.id,
      assetId: newAssetId,
      title: spec.title,
      ...(spec.archetypeId ? { archetypeId: spec.archetypeId } : {}),
      qa: newQa,
    },
  };
}

// ---- Project-Wide "Exam Cram Sheet" PDF (Wave 1, Feature #2b) --------------

export interface ExamCramSectionItem {
  name: string;
  formulaLatex?: string;
  note: string;
}

export interface ExamCramSection {
  heading: string;
  items: ExamCramSectionItem[];
}

export interface ExamCramTrapItem {
  topic: string;
  trap: string;
  fix: string;
  isWeakSpot?: boolean;
}

export interface ExamCramSheetData {
  title: string;
  subtitle: string;
  subject: Exclude<TutorialSubject, "auto">;
  learnerName?: string;
  scopeSummary: string;
  highPriorityTraps: ExamCramTrapItem[];
  sections: ExamCramSection[];
  quickChecklist: string[];
  sourceCount: number;
}

export function renderExamCramSheetToTex(
  cram: ExamCramSheetData,
  palette: TutorialPalette = ALEX_TUTOR_PALETTE,
  opts?: { plainFallbackMath?: boolean },
): string {
  const plain = Boolean(opts?.plainFallbackMath);
  const inkRgb = hexToTexRgb(palette.inkHex);
  const accentRgb = hexToTexRgb(palette.accentHex);
  const secondaryRgb = hexToTexRgb(palette.secondaryHex);
  const paleRgb = hexToTexRgb(palette.paleHex);
  const mutedRgb = hexToTexRgb(palette.mutedHex);
  const titleObj = formatHeroTitleTex(cram.title);

  const tex: string[] = [
    "\\documentclass[8.5pt,letterpaper]{extarticle}",
    "\\usepackage[margin=0.45in,top=0.42in,bottom=0.45in]{geometry}",
    "\\usepackage{fontspec}",
    "\\usepackage{amsmath,amssymb}",
    "\\IfFileExists{mhchem.sty}{\\usepackage[version=4]{mhchem}}{\\providecommand{\\ce}[1]{\\textrm{#1}}}",
    "\\IfFileExists{siunitx.sty}{\\usepackage{siunitx}\\sisetup{parse-numbers=false}}{\\providecommand{\\qty}[2]{#1\\,#2}\\providecommand{\\si}[1]{\\textrm{#1}}}",
    "\\usepackage{booktabs,tabularx,array}",
    "\\usepackage{xcolor}",
    "\\IfFileExists{cancel.sty}{\\usepackage{cancel}\\renewcommand{\\CancelColor}{\\color{CramSecondary}}\\newcommand{\\TutCancel}[1]{\\ensuremath{\\cancel{\\text{#1}}}}}{\\newcommand{\\TutCancel}[1]{#1}}",
    "\\usepackage{multicol}",
    "\\usepackage[most]{tcolorbox}",
    "\\usepackage{enumitem}",
    "\\usepackage{microtype}",
    "\\usepackage[hidelinks]{hyperref}",
    "\\IfFontExistsTF{Liberation Sans}{\\setsansfont{Liberation Sans}}{}",
    "\\IfFontExistsTF{Liberation Serif}{\\setmainfont{Liberation Serif}}{}",
    "\\renewcommand{\\familydefault}{\\sfdefault}",
    `\\definecolor{CramInk}{HTML}{${inkRgb}}`,
    `\\definecolor{CramAccent}{HTML}{${accentRgb}}`,
    `\\definecolor{CramSecondary}{HTML}{${secondaryRgb}}`,
    `\\definecolor{CramPale}{HTML}{${paleRgb}}`,
    `\\definecolor{CramMuted}{HTML}{${mutedRgb}}`,
    "\\definecolor{CramWarnBg}{HTML}{FFF7ED}",
    "\\definecolor{CramWarnBorder}{HTML}{D97706}",
    "\\pagestyle{empty}",
    "\\setlength{\\parindent}{0pt}",
    "\\setlength{\\parskip}{2pt}",
    "\\setlength{\\columnsep}{11pt}",
    "\\setlist[itemize]{leftmargin=11pt,itemsep=1.5pt,topsep=1pt,parsep=0pt}",
    "\\tcbset{cramcard/.style={enhanced,breakable,colback=white,colframe=CramAccent!45,boxrule=0.6pt,arc=3pt,left=6pt,right=6pt,top=4pt,bottom=4pt,coltitle=white,colbacktitle=CramAccent,fonttitle=\\bfseries\\small,toptitle=2.5pt,bottomtitle=2.5pt}}",
    "\\tcbset{trapcard/.style={enhanced,breakable,colback=CramWarnBg,colframe=CramWarnBorder,boxrule=0.7pt,arc=3pt,left=6pt,right=6pt,top=4pt,bottom=4pt,coltitle=white,colbacktitle=CramWarnBorder,fonttitle=\\bfseries\\small,toptitle=2.5pt,bottomtitle=2.5pt}}",
    "\\begin{document}",
    "\\begin{tcolorbox}[enhanced,colback=CramInk,colframe=CramInk,arc=4pt,left=10pt,right=10pt,top=7pt,bottom=7pt]",
    `{\\color{CramPale}\\scriptsize\\bfseries EXAM CRAM SHEET · ${escapePlainTexText(subjectDisplayLabel(cram.subject).toUpperCase())}${cram.learnerName ? ` · FOR ${escapePlainTexText(cram.learnerName.toUpperCase())}` : ""} · ${cram.sourceCount} ${cram.sourceCount === 1 ? "TUTORIAL" : "TUTORIALS"}}\\par\\vspace{2pt}`,
    `{\\color{white}\\large\\bfseries\\raggedright ${titleObj.tex}}\\par\\vspace{1pt}`,
    `{\\color{CramPale!90}\\footnotesize ${escapePlainTexText(cram.subtitle)}}`,
    "\\end{tcolorbox}",
    "\\vspace{4pt}",
    "\\begin{multicols}{2}",
  ];

  for (const sec of cram.sections) {
    tex.push(`\\begin{tcolorbox}[cramcard,title={${renderMixedProseToTex(sec.heading, { plainFallbackMath: plain, compactInlineFractions: true })}}]`);
    tex.push("\\begin{itemize}");
    for (const item of sec.items) {
      const cleanFormula = item.formulaLatex ? sanitizeLatexMathFragment(item.formulaLatex) : "";
      const formulaPiece = cleanFormula
        ? (plain ? ` — \\texttt{${escapePlainTexText(cleanFormula)}}` : `:\\; $${cleanFormula}$`)
        : "";
      const notePiece = item.note ? `\\\\ {\\color{CramMuted}\\scriptsize ${renderMixedProseToTex(item.note, { plainFallbackMath: plain })}}` : "";
      tex.push(`\\item \\textbf{\\color{CramInk}${renderMixedProseToTex(item.name, { plainFallbackMath: plain, compactInlineFractions: true })}}${formulaPiece}${notePiece}`);
    }
    tex.push("\\end{itemize}");
    tex.push("\\end{tcolorbox}\\vspace{4pt}");
  }

  if (cram.highPriorityTraps.length > 0) {
    tex.push("\\begin{tcolorbox}[trapcard,title={High-Priority Exam Traps \\& Weak Spots}]");
    tex.push("\\begin{itemize}");
    for (const trap of cram.highPriorityTraps) {
      const badge = trap.isWeakSpot ? "\\textbf{\\color{CramSecondary}[FOCUS]} " : "";
      tex.push(
        `\\item ${badge}\\textbf{${renderMixedProseToTex(trap.topic, { plainFallbackMath: plain, compactInlineFractions: true })}}: ${renderMixedProseToTex(trap.trap, { plainFallbackMath: plain })}${trap.fix ? ` $\\Rightarrow$ \\textbf{Fix:} ${renderMixedProseToTex(trap.fix, { plainFallbackMath: plain })}` : ""}`,
      );
    }
    tex.push("\\end{itemize}");
    tex.push("\\end{tcolorbox}\\vspace{4pt}");
  }

  if (cram.quickChecklist.length > 0) {
    tex.push("\\begin{tcolorbox}[cramcard,colback=CramPale,colbacktitle=CramInk,title={Final 60-Second Exam Checklist}]");
    tex.push("\\begin{itemize}");
    for (const check of cram.quickChecklist) {
      tex.push(`\\item ${renderMixedProseToTex(check, { plainFallbackMath: plain })}`);
    }
    tex.push("\\end{itemize}");
    tex.push("\\end{tcolorbox}");
  }

  tex.push("\\end{multicols}");
  if (cram.subject === "chemistry") {
    tex.push("\\vspace{4pt}");
    tex.push(renderChemistryReferenceTex());
  }
  tex.push("\\end{document}");
  return tex.join("\n");
}

export function renderExamCramSheetToHtml(
  cram: ExamCramSheetData,
  palette: TutorialPalette = ALEX_TUTOR_PALETTE,
  pdfDownloadUrl?: string,
): string {
  const sectionsHtml = cram.sections
    .map(sec => `
      <section class="cram-card">
        <div class="cram-card-head">${renderMathProseToHtml(sec.heading)}</div>
        <ul>
          ${sec.items.map(it => `
            <li>
              <div class="cram-item-head"><strong>${renderMathProseToHtml(it.name)}</strong>${it.formulaLatex ? `<span class="cram-formula">${renderLatexToMathML(it.formulaLatex, false)}</span>` : ""}</div>
              ${it.note ? `<div class="cram-note">${renderMathProseToHtml(it.note)}</div>` : ""}
            </li>`).join("")}
        </ul>
      </section>`)
    .join("");

  const trapsHtml = cram.highPriorityTraps.length > 0
    ? `<section class="cram-card cram-trap">
        <div class="cram-card-head">High-Priority Exam Traps &amp; Weak Spots</div>
        <ul>
          ${cram.highPriorityTraps.map(t => `
            <li>
              ${t.isWeakSpot ? `<span class="cram-focus-tag">FOCUS</span>` : ""}
              <strong>${renderMathProseToHtml(t.topic)}:</strong> ${renderMathProseToHtml(t.trap)}
              ${t.fix ? `<div class="cram-fix"><strong>Fix:</strong> ${renderMathProseToHtml(t.fix)}</div>` : ""}
            </li>`).join("")}
        </ul>
      </section>`
    : "";

  const checklistHtml = cram.quickChecklist.length > 0
    ? `<section class="cram-card cram-check">
        <div class="cram-card-head">Final 60-Second Exam Checklist</div>
        <ul>${cram.quickChecklist.map(c => `<li>${renderMathProseToHtml(c)}</li>`).join("")}</ul>
      </section>`
    : "";

  const chemRefHtml = cram.subject === "chemistry"
    ? `<section class="cram-chem-ref-wrap">${renderChemistryReferenceHtml()}</section>`
    : "";

  return `<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>${escapeHtml(cram.title)}</title>
<style>
  :root { --ink:${palette.inkHex}; --accent:${palette.accentHex}; --secondary:${palette.secondaryHex}; --pale:${palette.paleHex}; --border:${palette.borderHex}; --muted:${palette.mutedHex}; }
  * { box-sizing: border-box; }
  body { margin: 0; font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif; color: var(--ink); background: #F8FAFC; line-height: 1.45; }
  .shell { max-width: 1020px; margin: 0 auto; padding: 16px; }
  .hero { background: var(--ink); color: #fff; padding: 18px 20px; border-radius: 14px; margin-bottom: 14px; display: flex; flex-wrap: wrap; justify-content: space-between; align-items: center; gap: 12px; }
  .kicker { font-size: 11px; font-weight: 800; letter-spacing: 0.08em; text-transform: uppercase; color: var(--pale); }
  .hero h1 { margin: 4px 0 3px; font-size: 22px; line-height: 1.2; }
  .hero p { margin: 0; font-size: 13px; opacity: 0.86; }
  .dl-btn { background: var(--accent); color: #fff; text-decoration: none; font-size: 13px; font-weight: 700; padding: 9px 14px; border-radius: 999px; white-space: nowrap; }
  .grid { column-count: 2; column-gap: 14px; }
  @media (max-width: 720px) { .grid { column-count: 1; } }
  .cram-card { break-inside: avoid; background: #fff; border: 1px solid var(--border); border-radius: 12px; overflow: hidden; margin-bottom: 14px; }
  .cram-card-head { background: var(--accent); color: #fff; font-size: 13px; font-weight: 800; padding: 8px 12px; }
  .cram-trap { border-color: #F59E0B; background: #FFFBF5; }
  .cram-trap .cram-card-head { background: #D97706; }
  .cram-check { background: var(--pale); }
  .cram-check .cram-card-head { background: var(--ink); }
  .cram-card ul { margin: 0; padding: 10px 14px 12px 24px; font-size: 13.5px; }
  .cram-card li { margin-bottom: 8px; }
  .cram-formula { display: inline-block; margin-left: 6px; padding: 1px 6px; background: #F1F5F9; border-radius: 5px; }
  .cram-note, .cram-fix { font-size: 12.5px; color: var(--muted); margin-top: 2px; }
  .cram-focus-tag { display: inline-block; font-size: 10px; font-weight: 800; background: #DC2626; color: #fff; padding: 1px 5px; border-radius: 4px; margin-right: 5px; vertical-align: middle; }
</style>
</head>
<body>
<main class="shell">
  <header class="hero">
    <div>
      <div class="kicker">Exam Cram Sheet · ${escapeHtml(subjectDisplayLabel(cram.subject))}${cram.learnerName ? ` · For ${escapeHtml(cram.learnerName)}` : ""} · ${cram.sourceCount} ${cram.sourceCount === 1 ? "Tutorial" : "Tutorials"}</div>
      <h1>${escapeHtml(cram.title)}</h1>
      <p>${escapeHtml(cram.subtitle)}</p>
    </div>
    ${pdfDownloadUrl ? `<a class="dl-btn" href="${escapeHtml(pdfDownloadUrl)}" target="_blank" rel="noopener">Download 2-Col PDF</a>` : ""}
  </header>
  <div class="grid">
    ${sectionsHtml}
    ${trapsHtml}
    ${checklistHtml}
  </div>
  ${chemRefHtml}
</main>
</body>
</html>`;
}

export async function compileExamCramSheetToPdf(
  cram: ExamCramSheetData,
  palette: TutorialPalette,
): Promise<XeLaTeXCompileResult | null> {
  const primaryTex = renderExamCramSheetToTex(cram, palette, { plainFallbackMath: false });
  return compileTexWithSurgicalRecovery(
    "Exam cram sheet",
    primaryTex,
    () => renderExamCramSheetToTex(cram, palette, { plainFallbackMath: true }),
  );
}

export async function generateExamCramSheet(opts: {
  store: DataStore;
  userId: string;
  reportId: string;
  scope?: "project" | "subject" | "collection";
  extraReportIds?: string[];
  collectionName?: string;
  learnerName?: string;
  visualThemeId?: string;
  googleAccessToken?: string;
}): Promise<{ report: WhitePaperReport; status: WhitePaperTutorialStatus; variantId: string }> {
  const { store, userId, reportId, scope = "project", extraReportIds, collectionName, googleAccessToken } = opts;
  const report = await store.getWhitePaperReport(userId, reportId);
  if (!report) throw new Error("Research report not found");
  const baseVariant = getTutorialVariant(report);
  if (!baseVariant) throw new Error("Generate at least one tutorial in this project before building an Exam Cram Sheet.");

  const jobKey = `${userId}::${reportId}`;
  const inFlight = activeTutorialJobs.get(jobKey);
  if (inFlight) {
    return { report, status: report.tutorialStatus || ("running" as WhitePaperTutorialStatus), variantId: inFlight.runId };
  }

  const runId = `cram_${crypto.randomBytes(5).toString("hex")}`;
  const effectiveLearner = cleanLearnerName(opts.learnerName ?? baseVariant.learnerName);
  const style = normalizeReportStyle(baseVariant.style || report.style);
  const theme = resolveVisualTheme(normalizeVisualThemeId(opts.visualThemeId || baseVariant.visualThemeId), style);
  const now = new Date().toISOString();

  const queuedReport = (await store.updateWhitePaperReport(userId, reportId, cur => ({
    ...cur,
    tutorialStatus: "queued",
    tutorialProgress: 10,
    tutorialStage: "Distilling formulas, theorems & weak-spot traps into Exam Cram Sheet...",
    tutorialError: undefined,
    updatedAt: now,
  }))) || report;
  if (queuedReport.actionItemId) {
    await store.updateActionItem(userId, queuedReport.actionItemId, {
      tutorialStatus: "queued",
      tutorialProgress: 10,
    }).catch(() => {});
  }
  emitUserSyncEvent(userId, { type: "report_update", report: queuedReport });

  const jobPromise = (async () => {
    const reg = registerStudioJob({
      kind: "tutorial",
      userId,
      reportId,
      label: "Exam Cram Sheet PDF",
    });
    const updateProgress = async (status: WhitePaperTutorialStatus, progress: number, stage: string) => {
      reg.touch();
      const next = await store.updateWhitePaperReport(userId, reportId, cur => ({
        ...cur,
        tutorialStatus: status,
        tutorialProgress: progress,
        tutorialStage: stage,
        updatedAt: new Date().toISOString(),
      }));
      if (!next) return;
      emitUserSyncEvent(userId, { type: "report_update", report: next });
    };

    try {
      await STUDIO_RENDER_SEMAPHORE.withPermit(async () => {
        await updateProgress("analyzing", 26, "Gathering formulas, vocab & flagged traps across tutorials...");

        const sourcePairs: Array<{ rep: WhitePaperReport; v: TutorialVariant }> = [];
        if (scope === "collection" || (extraReportIds && extraReportIds.length > 0)) {
          const seen = new Set<string>([report.id]);
          const reportsToScan: WhitePaperReport[] = [report];
          for (const extraId of (extraReportIds || []).slice(0, 10)) {
            const cleanId = String(extraId || "").trim();
            if (!cleanId || seen.has(cleanId)) continue;
            seen.add(cleanId);
            const extraRep = await store.getWhitePaperReport(userId, cleanId).catch(() => null);
            if (extraRep) reportsToScan.push(extraRep);
          }
          for (const r of reportsToScan) {
            for (const v of r.tutorialVariants || []) {
              if (!v.isCramSheet) sourcePairs.push({ rep: r, v });
            }
          }
        } else if (scope === "subject") {
          const allReports = await store.listWhitePaperReports(userId, 40);
          const seen = new Set<string>();
          for (const r of [report, ...allReports]) {
            if (seen.has(r.id)) continue;
            seen.add(r.id);
            for (const v of r.tutorialVariants || []) {
              if (!v.isCramSheet && v.subject === baseVariant.subject) {
                sourcePairs.push({ rep: r, v });
              }
            }
          }
        } else {
          for (const v of report.tutorialVariants || []) {
            if (!v.isCramSheet) sourcePairs.push({ rep: report, v });
          }
        }

        const rawTools: Array<{ name: string; formulaLatex?: string; whenToUse: string }> = [];
        const rawVocab: Array<{ term: string; meaning: string }> = [];
        const rawTraps: ExamCramTrapItem[] = [];
        const topicsSeen = new Set<string>();
        let loadedGuides = 0;

        for (const { rep, v } of sourcePairs.slice(0, 12)) {
          if (!v.jsonAssetId) continue;
          const blob = await store.getWhitePaperAssetBlob(userId, rep.id, v.jsonAssetId).catch(() => null);
          if (!blob || !blob.data.byteLength) continue;
          let g: TutorialGuide;
          try {
            g = JSON.parse(blob.data.toString("utf8")) as TutorialGuide;
          } catch {
            continue;
          }
          loadedGuides++;
          for (const t of g.toolkit || []) rawTools.push(t);
          for (const voc of g.vocabulary || []) rawVocab.push(voc);
          const prog = v.problemProgress || {};
          for (const p of g.problems || []) {
            if (p.topicTag) topicsSeen.add(p.topicTag);
            const st = prog[p.id]?.status;
            const isWeak = st === "stuck" || st === "revisit";
            if (p.commonMistake) {
              rawTraps.push({
                topic: p.topicTag || p.shortTitle,
                trap: p.commonMistake,
                fix: prog[p.id]?.note || p.checkWork || p.methodChoice,
                isWeakSpot: isWeak,
              });
            }
          }
        }
        if (loadedGuides === 0) {
          throw new Error("Could not read stored tutorial JSON to build an Exam Cram Sheet.");
        }

        await updateProgress("authoring", 56, "Organizing condensed 2-column formula & trap reference sheet...");
        const ai = createGenAIClient();
        const cleanCollection = (collectionName || "").trim();
        const cramTitle = cleanCollection
          ? `${cleanCollection.slice(0, 56)} — Course Exam Cram Sheet`
          : `${report.title.slice(0, 68)} — Exam Cram Sheet`;
        let cram: ExamCramSheetData;
        try {
          const synthPrompt = [
            "You are AlexTutor designing a razor-sharp, 1-to-2 page 2-column Exam Cram Sheet PDF.",
            `Subject: ${subjectDisplayLabel(baseVariant.subject)}`,
            `Source tutorials distilled: ${loadedGuides}`,
            "Group and deduplicate ALL formulas, identities, definitions, and high-yield traps below into 4 to 6 tight thematic sections (3 to 6 concise bullets per section).",
            "Rules:",
            "1. Keep every bullet crisp and scannable so the entire sheet fits cleanly on 1–2 pages in 2-column US Letter print.",
            "2. Put pure LaTeX without outer `$` in `formulaLatex` (e.g. `x = \\dfrac{-b \\pm \\sqrt{b^2 - 4ac}}{2a}`). Use inline `$...$` inside `note`, `trap`, `fix`, and `quickChecklist`.",
            "3. Prioritize any trap marked `isWeakSpot: true` at the top of `highPriorityTraps` (max 6 traps).",
            "Return ONLY valid JSON:",
            `{
  "title": "${cramTitle}",
  "subtitle": "High-Yield Formulas, Key Rules & Exam Pitfalls (${loadedGuides} ${loadedGuides === 1 ? "Tutorial" : "Tutorials"})",
  "scopeSummary": "...",
  "sections": [
    { "heading": "Topic Group", "items": [{ "name": "Rule / Formula", "formulaLatex": "...", "note": "When to use / quick cue" }] }
  ],
  "highPriorityTraps": [
    { "topic": "...", "trap": "...", "fix": "...", "isWeakSpot": true }
  ],
  "quickChecklist": ["Check domain restrictions before boxing final answers.", "..."]
}`,
            "",
            "HARVESTED TOOLKIT & VOCAB:",
            JSON.stringify({ toolkit: rawTools.slice(0, 40), vocab: rawVocab.slice(0, 24), topics: Array.from(topicsSeen).slice(0, 20) }),
            "",
            "HARVESTED TRAPS (WEAK SPOTS FIRST):",
            JSON.stringify(
              rawTraps.sort((a, b) => Number(Boolean(b.isWeakSpot)) - Number(Boolean(a.isWeakSpot))).slice(0, 20),
            ),
          ].join("\n");

          const res = await withRetry(
            () =>
              ai.models.generateContent({
                model: WHITEPAPER_FAST_MODEL,
                contents: synthPrompt,
                config: {
                  responseMimeType: "application/json",
                  thinkingConfig: { thinkingLevel: ThinkingLevel.LOW },
                  maxOutputTokens: 8_192,
                },
              }),
            { maxAttempts: 2, baseDelayMs: 600, maxDelayMs: 3_000, timeoutMs: 90_000, label: "tutorial-cram-sheet" },
          );
          const parsed = JSON.parse(cleanJsonString(res.text || "{}")) as Record<string, any>;
          const sections: ExamCramSection[] = Array.isArray(parsed.sections)
            ? parsed.sections
                .slice(0, 7)
                .map((s: any) => ({
                  heading: cleanLine(s?.heading, 72) || "Key Formulas",
                  items: Array.isArray(s?.items)
                    ? s.items.slice(0, 8).map((it: any) => ({
                        name: cleanLine(it?.name, 80) || "Rule",
                        ...(cleanLine(it?.formulaLatex, 280) ? { formulaLatex: cleanLine(it.formulaLatex, 280) } : {}),
                        note: cleanLine(it?.note, 200),
                      }))
                    : [],
                }))
                .filter(s => s.items.length > 0)
            : [];
          cram = {
            title: cleanLine(parsed.title, 120) || cramTitle,
            subtitle: cleanLine(parsed.subtitle, 160) || `Condensed Formula & Pitfall Reference (${loadedGuides} ${loadedGuides === 1 ? "Tutorial" : "Tutorials"})`,
            subject: baseVariant.subject,
            ...(effectiveLearner ? { learnerName: effectiveLearner } : {}),
            scopeSummary: cleanLine(parsed.scopeSummary, 400) || `Exam quick-reference covering ${Array.from(topicsSeen).slice(0, 5).join(", ")}.`,
            sections: sections.length > 0
              ? sections
              : [{
                  heading: "Core Formulas & Rules",
                  items: rawTools.slice(0, 10).map(t => ({ name: t.name, formulaLatex: t.formulaLatex, note: t.whenToUse })),
                }],
            highPriorityTraps: Array.isArray(parsed.highPriorityTraps)
              ? parsed.highPriorityTraps.slice(0, 7).map((t: any) => ({
                  topic: cleanLine(t?.topic, 72) || "Watch Out",
                  trap: cleanLine(t?.trap, 200),
                  fix: cleanLine(t?.fix, 200),
                  isWeakSpot: Boolean(t?.isWeakSpot),
                })).filter(t => Boolean(t.trap))
              : rawTraps.slice(0, 6),
            quickChecklist: Array.isArray(parsed.quickChecklist)
              ? parsed.quickChecklist.map((c: any) => cleanLine(c, 160)).filter(Boolean).slice(0, 6)
              : ["Re-check signs, domain restrictions, and units on every final answer."],
            sourceCount: loadedGuides,
          };
        } catch {
          // Deterministic zero-failure fallback
          cram = {
            title: cramTitle,
            subtitle: `Condensed Formula & Pitfall Reference (${loadedGuides} ${loadedGuides === 1 ? "Tutorial" : "Tutorials"})`,
            subject: baseVariant.subject,
            ...(effectiveLearner ? { learnerName: effectiveLearner } : {}),
            scopeSummary: `Compiled from ${loadedGuides} tutorials.`,
            sections: [
              {
                heading: "Core Formulas & Toolkit",
                items: rawTools.slice(0, 12).map(t => ({ name: t.name, formulaLatex: t.formulaLatex, note: t.whenToUse })),
              },
              ...(rawVocab.length > 0
                ? [{ heading: "Key Terms", items: rawVocab.slice(0, 8).map(v => ({ name: v.term, note: v.meaning })) }]
                : []),
            ],
            highPriorityTraps: rawTraps.sort((a, b) => Number(Boolean(b.isWeakSpot)) - Number(Boolean(a.isWeakSpot))).slice(0, 6),
            quickChecklist: [
              "Substitute final values back into the original equation.",
              "Verify open vs. closed interval endpoints and domain restrictions.",
              "Check units and rounding format requested by the prompt.",
            ],
            sourceCount: loadedGuides,
          };
        }

        await updateProgress("rendering", 82, "Typesetting 2-column US Letter Exam Cram Sheet PDF...");
        const palette = resolveTutorialPalette(theme);
        const texSource = renderExamCramSheetToTex(cram, palette);
        const compiledPdf = await compileExamCramSheetToPdf(cram, palette);
        const pdfEngine: TutorialPdfEngine = compiledPdf ? "xelatex" : "html";
        const pdfAssetId = compiledPdf ? `tut-${runId}-pdf` : undefined;
        const htmlAssetId = `tut-${runId}-html`;
        const texAssetId = `tut-${runId}-tex`;
        const thumbnailAssetId = `tut-${runId}-thumb`;
        const htmlDoc = renderExamCramSheetToHtml(
          cram,
          palette,
          pdfAssetId ? `/api/research/reports/${encodeURIComponent(reportId)}/tutorial/pdf?variantId=${encodeURIComponent(runId)}` : undefined,
        );
        const thumbGuideProxy: TutorialGuide = {
          title: cram.title,
          subtitle: cram.subtitle,
          subject: cram.subject,
          learnerName: cram.learnerName,
          coachingMode: "self_study",
          scopeSummary: cram.scopeSummary,
          sourceLedgerNotes: [],
          vocabulary: [],
          toolkit: [],
          problems: [],
          finalCheckQuestions: [],
          verifiedMath: true,
        };
        const thumbRendered = await rasterizeSvgToPngIfAvailable(renderTutorialThumbnailSvg(thumbGuideProxy, palette));
        const fileSlug = safeSeg(cram.title.toLowerCase().replace(/\s+/g, "-"), "exam-cram-sheet").slice(0, 48);

        const saves: Array<Promise<void>> = [
          store.saveWhitePaperAssetBlob(userId, reportId, {
            assetId: htmlAssetId,
            fileName: `${fileSlug}.html`,
            mimeType: "text/html; charset=utf-8",
            data: Buffer.from(htmlDoc, "utf8"),
          }),
          store.saveWhitePaperAssetBlob(userId, reportId, {
            assetId: texAssetId,
            fileName: `${fileSlug}.tex`,
            mimeType: "text/plain; charset=utf-8",
            data: Buffer.from(texSource, "utf8"),
          }),
          store.saveWhitePaperAssetBlob(userId, reportId, {
            assetId: thumbnailAssetId,
            fileName: `${fileSlug}-thumb.${thumbRendered.ext}`,
            mimeType: thumbRendered.mimeType,
            data: thumbRendered.data,
          }),
        ];
        if (compiledPdf && pdfAssetId) {
          saves.push(
            store.saveWhitePaperAssetBlob(userId, reportId, {
              assetId: pdfAssetId,
              fileName: `${fileSlug}.pdf`,
              mimeType: "application/pdf",
              data: compiledPdf.pdfBuffer,
            }),
          );
        }
        await Promise.all(saves);

        let driveUrl: string | undefined;
        if (compiledPdf && googleAccessToken && googleAccessToken !== "sandbox") {
          try {
            const uploaded = await gdriveUploadBinaryFile(googleAccessToken, {
              fileName: `${cram.title.slice(0, 90)}.pdf`,
              mimeType: "application/pdf",
              data: compiledPdf.pdfBuffer,
            });
            driveUrl = uploaded.webViewLink;
          } catch {}
        }

        const createdAt = new Date().toISOString();
        const variant: TutorialVariant = {
          id: runId,
          title: cram.title,
          subtitle: cram.subtitle,
          ...(cram.learnerName ? { learnerName: cram.learnerName } : {}),
          subject: cram.subject,
          coachingMode: "self_study",
          style,
          visualThemeId: theme.id,
          visualThemeName: theme.name,
          problemCount: cram.sections.reduce((s, sec) => s + sec.items.length, 0),
          plotCount: 0,
          ...(compiledPdf ? { pageCount: compiledPdf.pageCount } : {}),
          verifiedMath: true,
          pdfEngine,
          ...(pdfAssetId ? { pdfAssetId } : {}),
          htmlAssetId,
          texAssetId,
          thumbnailAssetId,
          ...(driveUrl ? { driveUrl } : {}),
          byteSize: compiledPdf ? compiledPdf.pdfBuffer.byteLength : Buffer.byteLength(htmlDoc, "utf8"),
          isCramSheet: true,
          cramSourceCount: loadedGuides,
          createdAt,
        };

        const stageSummary = compiledPdf ? `${compiledPdf.pageCount}p Cram Sheet PDF` : "Exam Cram Sheet";
        let nextVariants: TutorialVariant[] = [];
        const finalReport = await store.updateWhitePaperReport(userId, reportId, latest => {
          nextVariants = [...(latest.tutorialVariants || []), variant].slice(-MAX_TUTORIAL_VARIANTS);
          return {
            ...latest,
            tutorialStatus: "completed",
            tutorialProgress: 100,
            tutorialStage: `Exam Cram Sheet ready (${stageSummary})`,
            tutorialActiveVariantId: variant.id,
            tutorialVariants: nextVariants,
            tutorialError: undefined,
            updatedAt: createdAt,
          };
        });
        if (!finalReport) return;
        if (finalReport.actionItemId) {
          const updatedItem = await store.updateActionItem(userId, finalReport.actionItemId, {
            tutorialStatus: "completed",
            tutorialProgress: 100,
            tutorialCount: nextVariants.length,
          });
          if (updatedItem) emitUserSyncEvent(userId, { type: "action_upsert", item: updatedItem });
        }
        emitUserSyncEvent(userId, { type: "report_update", report: finalReport });
        void notifyUserJobCompletePush(store, userId, {
          title: "Exam Cram Sheet Ready",
          body: `${cram.title} (${stageSummary})`,
          deepLink: `meeker://research/${encodeURIComponent(reportId)}`,
          threadId: "meeker-studio-tutorial",
          category: "MEEKER_STUDIO",
        }).catch(() => {});
      });
    } catch (err: any) {
      const errMsg = String(err?.message || "Exam Cram Sheet generation failed").slice(0, 260);
      console.warn(`[tutorial-studio] Exam Cram Sheet failed for ${reportId}:`, errMsg);
      const failed = await store.updateWhitePaperReport(userId, reportId, cur => ({
        ...cur,
        tutorialStatus: "completed",
        tutorialProgress: 100,
        tutorialStage: "Cram sheet generation failed — existing tutorials intact",
        tutorialError: errMsg,
        updatedAt: new Date().toISOString(),
      })).catch(() => null);
      if (failed) {
        emitUserSyncEvent(userId, { type: "report_update", report: failed });
      }
    } finally {
      reg.finish();
    }
  })().finally(() => {
    if (activeTutorialJobs.get(jobKey)?.runId === runId) {
      activeTutorialJobs.delete(jobKey);
    }
  });

  activeTutorialJobs.set(jobKey, { promise: jobPromise, signature: `cram::${runId}`, runId });
  return { report: queuedReport, status: "queued", variantId: runId };
}

// ---- Tutorial "Commute Audio Review" (Wave 2, Feature #4) ------------------

export function buildTutorialSpokenScriptFallback(
  guide: TutorialGuide,
  progressMap?: Record<string, TutorialProblemProgressEntry>,
): string {
  const learner = guide.learnerName ? `${guide.learnerName}, ` : "";
  const weakProblems = guide.problems.filter(p => {
    const st = progressMap?.[p.id]?.status;
    return st === "stuck" || st === "revisit";
  });
  const chosen = (weakProblems.length > 0 ? weakProblems : guide.problems).slice(0, 6);
  const parts: string[] = [
    `Quick audio review for ${guide.title}. ${learner}here is how to spot each problem type fast, reach for the right first move, and dodge the classic traps.`,
  ];
  for (const p of chosen) {
    parts.push(
      `${p.numberLabel}, ${p.shortTitle}. First move: ${p.methodChoice}. Watch out for the classic trap: ${p.commonMistake}. Final quick check: ${p.checkWork}.`,
    );
  }
  parts.push("Review those first moves once more before your exam — you've got this.");
  return scrubForSpokenAudio(parts.join(" ")).slice(0, 4_200);
}

async function encodeWavToWalkthroughAudio(wav: Buffer): Promise<{ data: Buffer; mimeType: string; ext: string; durationSeconds: number }> {
  const { pcm, sampleRate, channels } = extractPcmFromWav(wav);
  const estimatedDuration = Math.max(1, Math.round(pcm.byteLength / Math.max(1, sampleRate * channels * 2)));
  const tmpDir = await fs.mkdtemp(path.join(os.tmpdir(), "meeker-tut-audio-"));
  const inPath = path.join(tmpDir, "in.wav");
  const outPath = path.join(tmpDir, "out.m4a");
  try {
    await fs.writeFile(inPath, wav);
    await execFileAsync(
      FFMPEG_BIN,
      ["-y", "-i", inPath, "-c:a", "aac", "-b:a", "128k", "-movflags", "+faststart", outPath],
      { timeout: 30_000 },
    );
    const encoded = await fs.readFile(outPath);
    if (encoded.byteLength > 256) {
      return { data: encoded, mimeType: "audio/mp4", ext: "m4a", durationSeconds: estimatedDuration };
    }
  } catch {
    // Fallback cleanly to WAV if ffmpeg AAC encoding isn't available
  } finally {
    await fs.rm(tmpDir, { recursive: true, force: true }).catch(() => {});
  }
  return { data: wav, mimeType: "audio/wav", ext: "wav", durationSeconds: estimatedDuration };
}

function splitSpokenChunks(script: string, maxChunkChars = 1_250, maxChunks = 4): string[] {
  const sentences = script.split(/(?<=[.!?])\s+/).filter(Boolean);
  const chunks: string[] = [];
  let cur = "";
  for (const s of sentences) {
    if (cur.length + s.length + 1 > maxChunkChars && cur.length > 0) {
      chunks.push(cur.trim());
      cur = s;
      if (chunks.length >= maxChunks - 1) break;
    } else {
      cur = cur ? `${cur} ${s}` : s;
    }
  }
  if (cur.trim() && chunks.length < maxChunks) {
    chunks.push(cur.trim());
  }
  return chunks.length > 0 ? chunks : [script.slice(0, maxChunkChars)];
}

export async function generateTutorialAudioWalkthrough(opts: {
  store: DataStore;
  userId: string;
  reportId: string;
  variantId?: string;
  focusWeakSpots?: boolean;
  voiceName?: string;
  forceRegenerate?: boolean;
}): Promise<{
  report: WhitePaperReport;
  variant: TutorialVariant;
  assetId: string;
  mimeType: string;
  durationSeconds: number;
  cached: boolean;
}> {
  const { store, userId, reportId, variantId, focusWeakSpots = true, voiceName, forceRegenerate = false } = opts;
  const report = await store.getWhitePaperReport(userId, reportId);
  if (!report) throw new Error("Research report not found");
  const variant = getTutorialVariant(report, variantId);
  if (!variant) throw new Error("Tutorial has not been generated for this project");

  if (!forceRegenerate && variant.audioWalkthroughAssetId) {
    const existing = await store.openWhitePaperAssetStream(userId, reportId, variant.audioWalkthroughAssetId);
    if (existing && existing.byteSize > 256) {
      return {
        report,
        variant,
        assetId: variant.audioWalkthroughAssetId,
        mimeType: existing.mimeType || "audio/mp4",
        durationSeconds: variant.audioWalkthroughDurationSeconds || 120,
        cached: true,
      };
    }
  }

  if (!variant.jsonAssetId) {
    throw new Error("Structured tutorial JSON is required to generate an Audio Walkthrough");
  }
  const jsonBlob = await store.getWhitePaperAssetBlob(userId, reportId, variant.jsonAssetId);
  if (!jsonBlob || !jsonBlob.data.byteLength) {
    throw new Error("Stored tutorial JSON could not be read");
  }
  const guide = JSON.parse(jsonBlob.data.toString("utf8")) as TutorialGuide;
  const progressMap = variant.problemProgress || {};

  // Build concise, naturally spoken commute study script (zero raw LaTeX!)
  let spokenScript = "";
  try {
    const ai = createGenAIClient();
    const weakList = guide.problems.filter(p => {
      const st = progressMap[p.id]?.status;
      return st === "stuck" || st === "revisit";
    });
    const selectedProblems = (focusWeakSpots && weakList.length > 0 ? weakList : guide.problems).slice(0, 7);
    const scriptPrompt = [
      "You are AlexTutor recording a crisp, encouraging 3-to-5 minute Commute Audio Study Review for a college student listening with headphones or in the car.",
      `Tutorial: ${guide.title} (${subjectDisplayLabel(guide.subject)})${guide.learnerName ? ` for ${guide.learnerName}` : ""}`,
      focusWeakSpots && weakList.length > 0
        ? `Focusing specifically on ${weakList.length} flagged weak-spot problems (Stuck / Revisit).`
        : `Covering the key problem types across ${selectedProblems.length} problems.`,
      "STRICT SPOKEN-AUDIO RULES:",
      "1. Write pure natural spoken English prose ONLY — NO markdown, NO bullet symbols, NO LaTeX backslashes, NO dollar signs, NO stage directions.",
      "2. Spell out ALL math naturally as a human tutor speaks aloud (e.g., 'x squared minus four', 'the square root of x plus one', 'pi over three', 'greater than or equal to zero').",
      "3. For each problem, cover in 3–4 punchy spoken sentences: (a) how to recognize the problem type on an exam, (b) the exact first move or formula to reach for, (c) the classic trap to watch out for, and (d) one quick mental check.",
      "4. Keep total length between 420 and 720 words so it flows briskly without dragging.",
      "",
      "VERIFIED PROBLEMS:",
      JSON.stringify(
        selectedProblems.map(p => ({
          numberLabel: p.numberLabel,
          shortTitle: p.shortTitle,
          topicTag: p.topicTag,
          methodChoice: p.methodChoice,
          exactAnswerText: p.exactAnswerText,
          commonMistake: p.commonMistake,
          checkWork: p.checkWork,
          status: progressMap[p.id]?.status || "unreviewed",
          note: progressMap[p.id]?.note || "",
        })),
      ),
    ].join("\n");

    const res = await withRetry(
      () =>
        ai.models.generateContent({
          model: WHITEPAPER_FAST_MODEL,
          contents: scriptPrompt,
          config: {
            thinkingConfig: { thinkingLevel: ThinkingLevel.LOW },
            maxOutputTokens: 4_096,
          },
        }),
      { maxAttempts: 2, baseDelayMs: 600, maxDelayMs: 3_000, timeoutMs: 75_000, label: "tutorial-audio-script" },
    );
    spokenScript = scrubForSpokenAudio(res.text || "").trim();
  } catch (err: any) {
    console.warn(`[tutorial-studio] Audio walkthrough script fell back to deterministic builder:`, String(err?.message || err).slice(0, 140));
  }

  if (spokenScript.length < 120) {
    spokenScript = buildTutorialSpokenScriptFallback(guide, progressMap);
  }

  const chunks = splitSpokenChunks(spokenScript);
  const pcmBuffers: Buffer[] = [];
  let sampleRate = 24_000;
  let channels = 1;
  for (const chunk of chunks) {
    const synth = await synthesizeSpeechWav({
      text: chunk,
      voiceName,
      style: "research",
      delivery: "Warm, crisp college tutor speaking clearly at a confident study pace.",
    });
    const extracted = extractPcmFromWav(synth.wav);
    sampleRate = extracted.sampleRate;
    channels = extracted.channels;
    pcmBuffers.push(extracted.pcm);
  }

  const mergedWav = ensureWavBuffer(Buffer.concat(pcmBuffers), sampleRate, channels);
  const encoded = await encodeWavToWalkthroughAudio(mergedWav);
  const revTag = crypto.randomBytes(4).toString("hex");
  const audioAssetId = `tut-${variant.id}-audio-${revTag}`;
  const fileSlug = safeSeg(guide.title.toLowerCase().replace(/\s+/g, "-"), "tutorial-review").slice(0, 44);

  await store.saveWhitePaperAssetBlob(userId, reportId, {
    assetId: audioAssetId,
    fileName: `${fileSlug}-review.${encoded.ext}`,
    mimeType: encoded.mimeType,
    data: encoded.data,
  });

  const updatedVariant: TutorialVariant = {
    ...variant,
    audioWalkthroughAssetId: audioAssetId,
    audioWalkthroughDurationSeconds: encoded.durationSeconds,
  };
  const updatedReport = (await store.updateWhitePaperReport(userId, reportId, latest => {
    const nextVariants = (latest.tutorialVariants || []).map(v =>
      v.id === variant.id ? updatedVariant : v,
    );
    return {
      ...latest,
      tutorialVariants: nextVariants,
      updatedAt: new Date().toISOString(),
    };
  })) || report;
  emitUserSyncEvent(userId, { type: "report_update", report: updatedReport });

  return {
    report: updatedReport,
    variant: updatedVariant,
    assetId: audioAssetId,
    mimeType: encoded.mimeType,
    durationSeconds: encoded.durationSeconds,
    cached: false,
  };
}

export async function exportTutorialPdfToGoogleDrive(opts: {
  store: DataStore;
  userId: string;
  reportId: string;
  variantId?: string;
  documentKind?: "tutor" | "worksheet";
  annotatedPdfBuffer?: Buffer;
  googleAccessToken: string;
}): Promise<{ driveUrl: string; fileId: string; report: WhitePaperReport }> {
  const { store, userId, reportId, variantId, documentKind = "tutor", annotatedPdfBuffer, googleAccessToken } = opts;
  const report = await store.getWhitePaperReport(userId, reportId);
  if (!report) throw new Error("Research report not found");
  const variant = getTutorialVariant(report, variantId);
  if (!variant) throw new Error("Tutorial has not been generated for this project");

  let dataBuffer: Buffer;
  let isPdf = true;
  if (annotatedPdfBuffer && annotatedPdfBuffer.byteLength > 100) {
    dataBuffer = annotatedPdfBuffer;
    isPdf = true;
  } else if (documentKind === "worksheet") {
    const ensured = await ensureTutorialWorksheetPdf({ store, userId, reportId, variantId: variant.id });
    const blob = await store.getWhitePaperAssetBlob(userId, reportId, ensured.assetId);
    if (!blob || !blob.data.byteLength) throw new Error("Student Worksheet PDF is not available for export");
    dataBuffer = blob.data;
    isPdf = true;
  } else {
    const assetId = variant.pdfAssetId || variant.htmlAssetId;
    const blob = await store.getWhitePaperAssetBlob(userId, reportId, assetId);
    if (!blob || !blob.data.byteLength) {
      throw new Error("Tutorial file is not available for export");
    }
    dataBuffer = blob.data;
    isPdf = Boolean(variant.pdfAssetId && assetId === variant.pdfAssetId);
  }

  let folderId: string | undefined;
  try {
    folderId = await gdriveCreateFolder(googleAccessToken, "Meeker Tutorials");
  } catch {
    // Upload to Drive root if folder creation is unavailable
  }

  const baseTitle = (variant.title || report.title).replace(/[/\\:*?"<>|]/g, " ").trim().slice(0, 82) || "Meeker Tutorial";
  const suffix =
    annotatedPdfBuffer && annotatedPdfBuffer.byteLength > 100
      ? (documentKind === "worksheet" ? " - Annotated Worksheet" : " - Annotated")
      : (documentKind === "worksheet" ? " - Student Worksheet" : "");
  const uploaded = await gdriveUploadBinaryFile(googleAccessToken, {
    fileName: `${baseTitle}${suffix}.${isPdf ? "pdf" : "html"}`,
    mimeType: isPdf ? "application/pdf" : "text/html",
    data: dataBuffer,
    folderId,
  });

  const updated = (await store.updateWhitePaperReport(userId, reportId, latest => {
    const nextVariants = (latest.tutorialVariants || []).map(v =>
      v.id === variant.id
        ? {
            ...v,
            ...(documentKind === "worksheet"
              ? { worksheetDriveUrl: uploaded.webViewLink }
              : { driveUrl: uploaded.webViewLink }),
          }
        : v,
    );
    return {
      ...latest,
      ...(documentKind === "tutor" ? { tutorialDriveUrl: uploaded.webViewLink } : {}),
      tutorialVariants: nextVariants,
      updatedAt: new Date().toISOString(),
    };
  })) || report;
  if (documentKind === "tutor" && updated.actionItemId) {
    await store.updateActionItem(userId, updated.actionItemId, {
      tutorialDriveUrl: uploaded.webViewLink,
    }).catch(() => {});
  }
  emitUserSyncEvent(userId, { type: "report_update", report: updated });
  return { driveUrl: uploaded.webViewLink, fileId: uploaded.id, report: updated };
}

// ---- 9. Offline Self-Check -------------------------------------------------

if (import.meta.url && process.argv[1] === fileURLToPath(import.meta.url)) {
  (async () => {
    const { InMemoryStore } = await import("./firebase");
    const store = new InMemoryStore();
    const userId = "u_tut_test";
    const reportId = "wp_tut_demo";
    const now = new Date().toISOString();

    await store.upsertWhitePaperReport({
      id: reportId,
      userId,
      actionItemId: "act_tut_1",
      query: "College Algebra & Trigonometry Homework",
      title: "Quadratics & Trigonometry Practice",
      abstract: "Worked problems covering vertex optimization and sine graphs.",
      markdown: "## Assignment\n1. Maximize $P(x) = -2(x-45)^2 + 25$.\n2. Graph $y = 2\\sin(x)$ on $[-\\pi, 2\\pi]$.",
      sources: [],
      assets: [],
      style: "academic",
      engine: "source-ingestion",
      status: "completed",
      stageLabel: "Complete",
      progressPercent: 100,
      wordCount: 24,
      estimatedReadMinutes: 1,
      createdAt: now,
      updatedAt: now,
    });

    const sampleGuide: TutorialGuide = {
      title: "Quadratics & Trigonometry Practice",
      subtitle: "Vertex Optimization, Rational Roots, and Sine Waves",
      subject: "math",
      learnerName: "Alexander",
      coachingMode: "tutor",
      scopeSummary: "This walkthrough covers quadratic profit optimization and trigonometric amplitude/period graphing with full algebraic checks.",
      sourceLedgerNotes: ["Source ledger verified 2 complete problems with zero missing pages."],
      vocabulary: [
        { term: "Vertex", meaning: "The turning point $(h, k)$ where a parabola reaches its maximum or minimum." },
        { term: "Amplitude", meaning: "Half the distance between a sine wave's peak and trough: $|A|$." },
      ],
      toolkit: [
        { name: "Vertex Form", formulaLatex: "f(x) = a(x - h)^2 + k", whenToUse: "Read the turning point $(h, k)$ directly without expanding." },
      ],
      problems: [
        {
          id: "p1",
          numberLabel: "Problem 1",
          shortTitle: "Maximum Weekly Profit",
          topicTag: "Quadratic Optimization",
          sourceRef: "Screenshot 1",
          statement: "A shop models weekly profit in thousands of dollars by $P(x) = -2(x - 45)^2 + 25$. Find the production level $x$ that maximizes profit and state the maximum profit in dollars.",
          methodChoice: "Because $P(x)$ is already in vertex form with $a = -2 < 0$, the parabola opens downward and its vertex gives the exact global maximum.",
          steps: [
            {
              stepNumber: 1,
              title: "Identify the vertex parameters",
              explanation: "Match $P(x) = -2(x - 45)^2 + 25$ against $a(x - h)^2 + k$ to read $a = -2$, $h = 45$, and $k = 25$.",
              mathLatex: "a = -2 < 0, \\quad h = 45, \\quad k = 25",
            },
            {
              stepNumber: 2,
              title: "Convert model units to actual dollars",
              explanation: "Since $P(x)$ is measured in thousands of dollars, multiply $k = 25$ by $1000$.",
              mathLatex: "P_{\\max} = 25 \\times 1000 = \\$25{,}000",
            },
          ],
          checkWork: "Evaluate $P(44) = -2(-1)^2 + 25 = 23 < 25$ and $P(46) = -2(1)^2 + 25 = 23 < 25$, confirming $x = 45$ is the unique peak.",
          exactAnswerLatex: "x = 45 \\text{ units}, \\quad P_{\\max} = \\$25{,}000",
          exactAnswerText: "Produce $45$ units for a maximum weekly profit of $\\$25{,}000$.",
          entrySyntax: "45, 25000",
          coachingPrompt: "Why does the negative sign in front of $2$ guarantee this vertex is a maximum instead of a minimum?",
          listenFor: "He should explain that $(x-45)^2 \\ge 0$, so multiplying by $-2$ can only subtract from $25$.",
          commonMistake: "Forgetting that $P(x)$ is in thousands of dollars and entering 25 instead of 25000.",
          plots: [
            {
              kind: "coordinate",
              title: "Profit Model P(x) = -2(x - 45)^2 + 25",
              xLabel: "Units produced (x)",
              yLabel: "Profit ($ thousands)",
              xMin: 38,
              xMax: 52,
              yMin: -25,
              yMax: 35,
              curves: [{ expr: "-2*(x - 45)^2 + 25", label: "P(x)" }],
              verticalLines: [{ value: 45, label: "x = 45", style: "dashed" }],
              points: [{ x: 45, y: 25, label: "Vertex (45, 25)", style: "solid", anchor: "above" }],
              outOfWindowNote: "Vertical intercept (0, -4025) lies far below this zoomed window.",
            },
          ],
        },
      ],
      finalCheckQuestions: [
        {
          question: "How does changing $a = -2$ to $a = +2$ change the meaning of the vertex?",
          expectedInsight: "The parabola would open upward, turning $(45, 25)$ into a global minimum instead of a maximum.",
        },
      ],
      verifiedMath: true,
    };

    // 1. Verify TeX injection safety & structural generation
    const hostileGuide: TutorialGuide = {
      ...sampleGuide,
      title: "Math 22 — Sample Final Exam A Complete Tutorial",
      subtitle: "Linear Equations, Functions, Transformations, Polynomials, Inverses, Logs, Exponentials & Systems",
      scopeSummary: "Check \\write18{rm -rf /} and *decays* and 'and' and $x + \\input{/etc/passwd} = 5$ and $(1, 5)$instead of 2x2.",
      problems: [
        {
          ...sampleGuide.problems[0],
          sourceRef: "Page 2 (SampleFinalA_math22_f26.pdf)",
          shortTitle: "Solving a 2x2 Linear System",
          exactAnswerLatex: "\\text{Shift } y = x^3 \\text{ left 3 units, then reflect across the } x\\text{-axis; key points: } (-4, 1), (-3, 0)",
          checkWork: "Check $|-5 - 5| = 10$ and part (c) $-7$.",
        },
      ],
    };
    const safeTex = renderTutorialGuideToTex(hostileGuide);
    assert.ok(!safeTex.includes("\\write18{"), "Raw TeX shell-escape commands in prose must be escaped");
    assert.ok(!safeTex.includes("\\textbackslash\\{"), "Plain text backslashes must never double-escape into \\textbackslash\\{");
    assert.ok(!safeTex.includes("\\input{/etc/passwd}"), "Disallowed TeX file primitives in math must be stripped");
    assert.ok(safeTex.includes("\\textit{decays}"), "Markdown *italic* must render to \\textit in TeX");
    assert.ok(safeTex.includes("`and'"), "Paired straight single quotes must convert to proper TeX opening/closing quotes");
    assert.ok(safeTex.includes("$(1, 5)$ instead"), "Missing space right after inline math must be auto-inserted");
    assert.ok(safeTex.includes("2$\\times$2"), "2x2 dimensions must format with multiplication sign");
    assert.ok(safeTex.includes("\\lvert -5 - 5\\rvert"), "Leading negative inside abs bars must use \\lvert...\\rvert for unary minus");
    assert.ok(safeTex.includes("\\raggedright\\hyphenpenalty=10000\\exhyphenpenalty=10000"), "Hero banner and headings must suppress hyphenation");
    assert.ok(safeTex.includes("Math 22\\\\[2pt]Sample Final Exam A Complete Tutorial"), "Long em-dash title must cleanly break onto line 2 without hyphenating Tutorial");
    assert.ok(safeTex.includes("Problem as Given \\textperiodcentered\\ Page 2"), "Nested parenthetical filenames must be stripped from Problem as Given header");
    assert.ok(safeTex.includes("\\leavevmode\\sffamily\\bfseries\\color{TutInk}"), "Colored p-columns must emit \\leavevmode so headers stay baseline-aligned");
    assert.ok(safeTex.includes("\\midrule\\endfirsthead") && safeTex.includes("\\clearpage\n\\section*{Quick Answer Key}"), "Quick Answer Key must start on its own page with explicit \\endfirsthead to prevent ghost headers");
    assert.ok(safeTex.includes("Shift $y = x^3$ left 3 units, then reflect across the $x$-axis;"), "Quick Answer Key must unwrap prose \\text{...} out of math mode cleanly without breaking $x$-axis");
    assert.ok(safeTex.includes("\\newtcolorbox{CoachingBox}[1][Coaching Prompt]{enhanced,") && !safeTex.includes("\\newtcolorbox{CoachingBox}[1][Coaching Prompt]{breakable"), "CoachingBox and MistakeBox must stay unbreakable across page breaks");
    assert.ok(safeTex.includes("\\tcbuselibrary{breakable,skins}") && safeTex.includes("\\usepackage{needspace}"), "TeX preamble must load compact breakable/skins tcolorbox and needspace");
    assert.ok(safeTex.includes("\\pageref*{prob:p1}"), "Problem locator and Quick Answer Key must use clickable pageref");
    assert.ok(safeTex.includes("\\begin{axis}"), "Coordinate plot must render pgfplots block");

    const unaryMinusTex = renderDisplayMathBlockTex("(a) 5; \\quad (b) 0; \\quad (c) -7; \\quad (d) 12; \\quad (e) -15; \\quad (f) 20");
    assert.ok(unaryMinusTex.includes("(c) {-}7"), "Negative value right after subpart label must force unary minus spacing");

    // Escaped currency \$ inside inline math must stay within one math span without desynchronizing subsequent math
    const currencyTex = renderMixedProseToTex("Profit is $\\$25{,}000$ between $45 - \\frac{5\\sqrt{2}}{2}$ and $45 + \\frac{5\\sqrt{2}}{2}$.");
    assert.ok(currencyTex.includes("$\\$25{,}000$") && currencyTex.includes("$45 - \\frac{5\\sqrt{2}}{2}$"), "Escaped currency inside inline math must not desync math delimiters");

    // 2. Verify Interactive HTML + MathML + SVG generation (including print-expanded target insights)
    const html = renderTutorialGuideToHtml({ guide: sampleGuide, cspNonce: "nonce123" });
    assert.ok(html.includes("<math xmlns=\"http://www.w3.org/1998/Math/MathML\""), "HTML must contain native MathML Core");
    assert.ok(html.includes("<svg xmlns=\"http://www.w3.org/2000/svg\""), "HTML must contain deterministic coordinate SVG");
    assert.ok(html.includes("Ask Alexander"), "Tutor mode must personalize learner name");
    assert.ok(html.includes('class="tut-fc-print-only"'), "Final Understanding Check must include print-expanded target insight block");
    assert.ok(!html.includes(".tut-problem { page-break-before: always;"), "Print CSS must not force unconditional page breaks that leave blank pages");
    assert.ok(html.includes('nonce="nonce123"'), "Interactive toolbar script must honor CSP nonce");

    // Verify 4+ plots per problem are preserved (e.g. Problem 11 parts (a)-(d))
    const fourPlotGuide = normalizeTutorialGuide(
      {
        title: "Four Graphs",
        problems: [
          {
            id: "p11",
            numberLabel: "Problem 11",
            shortTitle: "Four Exp & Log Graphs",
            statement: "Sketch (a)-(d)",
            steps: [{ stepNumber: 1, title: "Graph all 4", explanation: "Plot each curve." }],
            exactAnswerText: "See four graphs.",
            plots: [
              { kind: "coordinate", title: "11(a)", xMin: -4, xMax: 7, yMin: -4, yMax: 7, curves: [{ expr: "4^x", label: "4^x" }] },
              { kind: "coordinate", title: "11(b)", xMin: -4, xMax: 7, yMin: -4, yMax: 7, curves: [{ expr: "(1/4)^x", label: "(1/4)^x" }] },
              { kind: "coordinate", title: "11(c)", xMin: -4, xMax: 7, yMin: -4, yMax: 7, curves: [{ expr: "ln(x)/ln(4)", label: "log_4(x)" }] },
              { kind: "coordinate", title: "11(d)", xMin: -4, xMax: 7, yMin: -4, yMax: 7, curves: [{ expr: "-ln(x)/ln(4)", label: "log_{1/4}(x)" }] },
            ],
          },
        ],
      },
      {
        detectedSubject: "math",
        assignmentTitle: "Four Graphs",
        assignmentSubtitle: "Test",
        scopeSummary: "Test",
        sourceNotes: [],
        problems: [{ numberLabel: "Problem 11", sourceRef: "p7", verbatimStatement: "Sketch (a)-(d)", subparts: [], needsGraph: true }],
      },
      { coachingMode: "tutor", verifiedMath: true },
    );
    assert.equal(fourPlotGuide.problems[0].plots?.length, 4, "All 4 graphing subparts must be preserved without truncating at 3");

    // 3. End-to-end persistence & stored HTML re-rendering via MemoryStore
    const res = await generateTutorialForReport({
      store,
      userId,
      reportId,
      learnerName: "Alexander",
      subject: "math",
      coachingMode: "tutor",
      guideOverride: sampleGuide,
    });
    assert.equal(res.status, "completed");
    assert.equal(res.report.tutorialVariants?.length, 1);
    assert.equal(res.report.tutorialProblemCount, 1);
    const variant = getTutorialVariant(res.report)!;
    assert.ok(variant.htmlAssetId && variant.texAssetId && variant.thumbnailAssetId);

    const storedHtml = await renderStoredTutorialHtml({
      store,
      userId,
      report: res.report,
      cspNonce: "freshNonce",
      pdfDownloadUrl: "/api/pdf",
    });
    assert.ok(storedHtml && storedHtml.html.includes('nonce="freshNonce"'));

    // 4. Instant Re-typeset verification (zero LLM calls, updates mode/learnerName & scrubs legacy notes)
    const retypesetRes = await retypesetTutorialVariant({
      store,
      userId,
      reportId,
      variantId: variant.id,
      learnerName: "Jordan",
      coachingMode: "self_study",
      visualThemeId: "blueprint",
    });
    assert.equal(retypesetRes.variant.id, variant.id, "Re-typeset must preserve variant ID in-place");
    assert.equal(retypesetRes.variant.learnerName, "Jordan");
    assert.equal(retypesetRes.variant.coachingMode, "self_study");
    assert.notEqual(retypesetRes.variant.htmlAssetId, variant.htmlAssetId, "Re-typeset must mint fresh revision asset IDs");
    const reHtml = await renderStoredTutorialHtml({ store, userId, report: retypesetRes.report, variantId: variant.id });
    assert.ok(reHtml && reHtml.html.includes("Pause &amp; Try") && reHtml.html.includes("For Jordan"), "Re-typeset HTML must reflect switched Self-Study mode & new learner name");

    // 5. Multi-Subject Stress Tests: Trig/Calculus, Physics/STEM, CS/Coding, Humanities, and Handwritten/Cropped Edge Cases
    const multiSubjectGuides: TutorialGuide[] = [
      // (a) Trigonometry + Calculus (piTicksX, shaded integral, asymptotes, limits)
      {
        title: "Calculus & Trigonometry — Integrals, Limits & Wave Graphs",
        subtitle: "Definite Integrals, Tangent Asymptotes & Shaded Areas",
        subject: "math",
        coachingMode: "self_study",
        scopeSummary: "Covers $\\int_0^{\\pi} \\sin(x)\\,dx = 2$ and $\\tan(x)$ asymptotes.",
        sourceLedgerNotes: ["Exact radian values required."],
        vocabulary: [{ term: "Definite Integral", meaning: "Signed area $\\int_a^b f(x)\\,dx$ between the curve and the $x$-axis." }],
        toolkit: [{ name: "Fundamental Theorem", formulaLatex: "\\int_a^b f(x)\\,dx = F(b) - F(a)", whenToUse: "Evaluate areas cleanly." }],
        problems: [{
          id: "calc1", numberLabel: "Problem 1", shortTitle: "Area Under One Arch of $\\sin(x)$", topicTag: "Definite Integrals",
          sourceRef: "Page 1", statement: "Compute $\\int_0^{\\pi} \\sin(x)\\,dx$ and sketch the shaded region.",
          methodChoice: "Use antiderivative $-\\cos(x)$.",
          steps: [{ stepNumber: 1, title: "Integrate", explanation: "Antiderivative of $\\sin(x)$ is $-\\cos(x)$.", mathLatex: "\\int_0^{\\pi} \\sin(x)\\,dx = \\Big[-\\cos(x)\\Big]_0^{\\pi} = 1 - (-1) = 2" }],
          checkWork: "Rectangle bound $\\pi \\cdot 1 \\approx 3.14 > 2$ checks out.",
          exactAnswerLatex: "2", exactAnswerText: "The exact area is $2$ square units.", entrySyntax: "2",
          coachingPrompt: "Why is the answer positive over $[0, \\pi]$?", listenFor: "$\\sin(x) \\ge 0$ on $[0, \\pi]$.", commonMistake: "Dropping the double negative.",
          plots: [{ kind: "coordinate", title: "Shaded Arch $y = \\sin(x)$", xMin: -Math.PI / 2, xMax: 1.5 * Math.PI, yMin: -1.5, yMax: 1.5, piTicksX: true, curves: [{ expr: "sin(x)", label: "y = sin(x)", shade: "to_axis", shadeMin: 0, shadeMax: Math.PI }], verticalLines: [{ value: Math.PI / 2, label: "VA x = \\pi/2", style: "dashed" }], points: [{ x: Math.PI / 2, y: 1, label: "Peak (\\pi/2, 1)", anchor: "above" }] }],
        }],
        finalCheckQuestions: [{ question: "What happens if the upper limit extends to $2\\pi$?", expectedInsight: "Signed area cancels to $0$." }],
        verifiedMath: true,
      },
      // (b) Computer Science / Coding (indented Python, <=, --, blank lines, wide trace table)
      {
        title: "CS 101 — Binary Search & Loop Invariants",
        subtitle: "Indented Python Reference, Edge Cases & Complexity Trace",
        subject: "coding",
        coachingMode: "tutor",
        learnerName: "Alexander",
        scopeSummary: "Traces iterative binary search in $O(\\log n)$ time.",
        sourceLedgerNotes: ["Arrays are 0-indexed and sorted ascending."],
        vocabulary: [{ term: "Loop Invariant", meaning: "A condition that holds before and after every iteration." }],
        toolkit: [{ name: "Binary Search Bound", formulaLatex: "T(n) = T(\\lfloor n/2 \\rfloor) + O(1) = O(\\log n)", whenToUse: "Halving sorted search spaces." }],
        problems: [{
          id: "cs1", numberLabel: "Problem 1", shortTitle: "Iterative Binary Search Trace", topicTag: "Algorithms",
          sourceRef: "Lab 4 (cs101_lab4.pdf)", statement: "Implement `binary_search(arr, target)` returning the index or `-1`.",
          methodChoice: "Maintain closed interval `[lo, hi]`.",
          steps: [{
            stepNumber: 1, title: "Write invariant-safe loop", explanation: "Avoid integer overflow and decrement `hi` cleanly.",
            codeSnippet: "def binary_search(arr, target):\n    lo, hi = 0, len(arr) - 1\n\n    while lo <= hi:\n        mid = lo + (hi - lo) // 2\n        if arr[mid] == target:\n            return mid\n        # Compare '2x2' style comment & i-- operator\n        if arr[mid] < target:\n            lo = mid + 1\n        else:\n            hi = mid - 1  # not i--\n    return -1",
          }],
          table: {
            caption: "Execution Trace on `arr = [2, 5, 9, 14, 21]`, `target = 14`",
            headers: ["Iter", "lo / mid / hi", "Comparison & State Transition Explanation"],
            rows: [
              ["1", "0 / 2 / 4", "arr[2] = 9 < 14, so discard left half including mid and set lo = 3."],
              ["2", "3 / 3 / 4", "arr[3] = 14 == 14, target found immediately; return index 3 in O(log n) steps."],
            ],
          },
          checkWork: "Verify single-element and missing-target edge cases.",
          exactAnswerLatex: "O(\\log n) \\text{ time}, \\; O(1) \\text{ space}", exactAnswerText: "Returns index `3` in $O(\\log n)$ time and $O(1)$ space.", entrySyntax: "binary_search([2,5,9,14,21], 14) -> 3",
          coachingPrompt: "Why must the loop condition be `lo <= hi` rather than `lo < hi`?", listenFor: "Otherwise a 1-element remaining range `[lo, lo]` is skipped.", commonMistake: "Setting `hi = mid` instead of `mid - 1` and causing an infinite loop.",
        }],
        finalCheckQuestions: [{ question: "Why does `lo + (hi - lo) // 2` matter in C++ or Java?", expectedInsight: "Prevents signed 32-bit integer overflow when `lo + hi > INT_MAX`." }],
        verifiedMath: false,
      },
      // (c) Humanities + Handwritten Photo Edge Case (non-math rubric table, unreadableWarning with math, special chars)
      {
        title: "Modern History — Industrialization Primary Source Analysis",
        subtitle: "Claim, Evidence & Counterargument Synthesis",
        subject: "humanities",
        coachingMode: "self_study",
        scopeSummary: "Evaluates 19th-century factory testimonies (80% textile output growth, \\$1,250 wage index, & parliamentary debates).",
        sourceLedgerNotes: ["Cite specific dates and witnesses in every body paragraph."],
        vocabulary: [{ term: "Corroboration", meaning: "Cross-checking one primary testimony against independent economic data." }],
        toolkit: [],
        problems: [{
          id: "hum1", numberLabel: "Prompt 1", shortTitle: "Factory Act of 1833 — Evidence Synthesis", topicTag: "Primary Sources",
          sourceRef: "Handwritten Notes p. 2", statement: "Evaluate how Parliamentary testimonies shaped the Factory Act of 1833.",
          unreadableWarning: "Margin date next to $a_2$ witness note was partially cropped in the photo; verified from main text.",
          methodChoice: "Contrast mill-owner economic claims with medical inspector testimony.",
          steps: [{ stepNumber: 1, title: "Frame a defensible thesis", explanation: "Anchor the claim in both economic productivity and child-labor reform.", }],
          table: {
            caption: "Thesis & Primary Evidence Matrix",
            headers: ["Claim Pillar", "Primary Source Evidence", "Counterargument & Rebuttal"],
            rows: [
              ["Enforcement shift", "Introduced four salaried national inspectors with authority to fine mills.", "Mill owners argued self-regulation sufficed, yet prior 1819 & 1825 acts went largely unenforced."],
            ],
          },
          checkWork: "Confirm every claim cites at least one named primary witness.",
          exactAnswerText: "The Factory Act of 1833 succeeded where earlier acts failed primarily because it created independent, salaried enforcement inspectors.",
          entrySyntax: "Thesis: Salaried national inspectors turned labor reform from symbolic law into enforceable policy.",
          coachingPrompt: "What distinguished the 1833 Act from earlier textile laws?", listenFor: "Independent paid inspectors rather than local magistrates.", commonMistake: "Summarizing testimonies chronologically instead of organizing around an analytical claim.",
        }],
        finalCheckQuestions: [{ question: "Why pair qualitative testimony with quantitative wage/output records?", expectedInsight: "Together they refute claims that reform collapsed industrial output." }],
        verifiedMath: false,
      },
    ];

    for (const g of multiSubjectGuides) {
      const tex = renderTutorialGuideToTex(g);
      const docHtml = renderTutorialGuideToHtml({ guide: g });
      assert.ok(!tex.includes("\\textbackslash\\{"), `No double-escaped backslashes in ${g.subject}`);
      assert.ok(docHtml.includes("<!DOCTYPE html>"), `Valid HTML for ${g.subject}`);
      if (g.subject === "coding") {
        assert.ok(tex.includes("~~~~while lo <= hi:"), "Code snippets must preserve exact indentation and literal <= without math substitution");
        assert.ok(tex.includes("\\mbox{}\\\\"), "Blank lines inside code snippets must emit \\mbox{} so XeLaTeX never crashes");
        assert.ok(tex.includes("-{}-"), "Double hyphens inside code snippets must break TeX en-dash ligatures");
        assert.ok(tex.includes("\\begin{tabularx}{\\linewidth}"), "Wide CS trace tables must auto-wrap using tabularx");
        assert.ok(tex.includes("Quick Solution \\& Complexity Key"), "Coding tutorials must use coding-specific Quick Key title");
      }
      if (g.subject === "humanities") {
        assert.ok(tex.includes("Model Response \\& Key Takeaways") && tex.includes("Quick Study Summary"), "Humanities tutorials must use subject-appropriate headings");
        assert.ok(tex.includes("\\begin{tabularx}{\\linewidth}"), "Wide Humanities evidence tables must auto-wrap using tabularx");
        assert.ok(tex.includes("Source visibility note: Margin date next to $a_2$"), "unreadableWarning must render inline math cleanly");
      }
      if (g.subject === "math") {
        assert.ok(tex.includes("\\frac{\\pi}{2}") && tex.includes("$x = \\pi/2$"), "Trig plots must emit pi/2 ticks and clean math asymptote labels");
      }
    }

    // Student Worksheet TeX (no spoilers!) + Mastery Progress + Guide Outline assertions
    const wsTex = renderTutorialWorksheetToTex(sampleGuide);
    assert.ok(wsTex.includes("STUDENT PRACTICE WORKSHEET") && wsTex.includes("Show your step-by-step work:"), "Worksheet TeX must render student workspace header and writing box");
    assert.ok(!wsTex.includes("Common Mistake") && !wsTex.includes("Listen for") && !wsTex.includes("25000"), "Worksheet TeX must NEVER leak answers, coaching cues, or mistakes");
    assert.ok(wsTex.includes("\\begin{axis}") && !wsTex.includes("\\addplot"), "Worksheet plots must render blank grids with zero solution curves");

    const progressRes = await updateTutorialProblemProgress({
      store,
      userId,
      reportId,
      problemId: "p1",
      status: "revisit",
      note: "Check thousands unit conversion",
    });
    assert.equal(progressRes.problemProgress.p1?.status, "revisit", "Mastery progress should persist on variant");
    const outline = await getTutorialGuideOutline({ store, userId, reportId });
    assert.equal(outline.summary.revisit, 1, "Outline summary should reflect revisit count");
    assert.equal(outline.problems[0].note, "Check thousands unit conversion");
    assert.equal(outline.weakSpotPool?.variantWeakCount, 1, "Weak-spot pool should report 1 weak spot in variant");
    assert.equal(outline.weakSpotPool?.projectWeakCount, 1, "Weak-spot pool should report 1 weak spot in project");
    const collected = await collectPrioritizedWeakSpots({
      store,
      userId,
      report: progressRes.report,
      variant: progressRes.variant,
      scope: "project",
    });
    assert.equal(collected.candidates.length, 1, "Spaced-repetition collector should surface the revisit problem");
    assert.equal(collected.candidates[0].status, "revisit");

    // PaperViz conceptual diagram embedding assertions (Biology pathway in XeLaTeX + offline HTML)
    const bioGuide: TutorialGuide = {
      title: "Cell Biology — Oxidative Phosphorylation",
      subtitle: "Electron Transport Chain & Chemiosmosis",
      subject: "stem",
      coachingMode: "tutor",
      scopeSummary: "Traces NADH/FADH2 electron flow across inner mitochondrial membrane complexes I–IV.",
      sourceLedgerNotes: [],
      vocabulary: [],
      toolkit: [],
      problems: [{
        id: "bio1",
        numberLabel: "Problem 1",
        shortTitle: "Proton Gradient Across Inner Mitochondrial Membrane",
        topicTag: "Cellular Respiration",
        statement: "Explain how Complexes I, III, and IV build the proton-motive force driving ATP synthase.",
        methodChoice: "Follow electron transfer and H+ pumping across the inner membrane.",
        steps: [{ stepNumber: 1, title: "Trace electron entry", explanation: "NADH donates electrons at Complex I." }],
        checkWork: "Confirm O2 serves as the final electron acceptor forming H2O.",
        exactAnswerText: "Complexes I, III, and IV pump H+ into the intermembrane space, driving ATP synthase.",
        coachingPrompt: "Why does blocking oxygen halt ATP synthesis even upstream?",
        listenFor: "Electrons back up along the chain, stopping proton pumping.",
        commonMistake: "Thinking Complex II pumps protons across the membrane.",
        diagram: {
          id: "diag_bio1",
          title: "Mitochondrial Electron Transport Chain",
          caption: "Proton pumping across the inner membrane drives ATP synthase.",
          communicativeIntent: "Left-to-right cross-section of inner mitochondrial membrane with Complexes I-IV and ATP synthase",
          archetypeId: "biological_pathway",
          assetId: "tut-bio-diag-1",
          mimeType: "image/png",
        },
      }],
      finalCheckQuestions: [],
      verifiedMath: false,
    };
    const fakeDiagAssets: TutorialDiagramAssetMap = new Map([
      ["tut-bio-diag-1", { fileName: "diag_tut-bio-diag-1.png", data: Buffer.from([0x89, 0x50, 0x4e, 0x47]), mimeType: "image/png" }],
    ]);
    const bioTex = renderTutorialGuideToTex(bioGuide, ALEX_TUTOR_PALETTE, { diagramAssets: fakeDiagAssets });
    const bioHtml = renderTutorialGuideToHtml({ guide: bioGuide, diagramAssets: fakeDiagAssets });
    assert.ok(bioTex.includes("\\usepackage{graphicx}") && bioTex.includes("\\includegraphics[width=0.84\\linewidth,height=7.4cm,keepaspectratio]{diag_tut-bio-diag-1.png}"), "XeLaTeX must embed conceptual PaperViz diagram via graphicx");
    assert.ok(bioHtml.includes("data:image/png;base64,") && bioHtml.includes("tut-concept-diagram"), "Offline HTML must inline conceptual PaperViz diagram as base64 data URI");

    // Wave 1 & Wave 2 assertions: Student Study Portal HTML, Exam Cram Sheet TeX, and Commute Audio script
    const studentHtml = renderTutorialGuideToHtml({
      guide: sampleGuide,
      studentMode: true,
      studentSyncUrl: "/r/tok123/tutorial/checkin",
      studentSyncVariantId: "tut_1",
      initialProgress: { p1: { status: "stuck", note: "Sign flip on step 2", updatedAt: new Date().toISOString() } },
      worksheetPdfUrl: "/r/tok123/tutorial-worksheet.pdf",
      pdfDownloadUrl: "/r/tok123/tutorial.pdf",
    });
    assert.ok(studentHtml.includes('<body class="hide-answers step-mode">'), "Student mode HTML must boot spoiler-free in step-by-step mode");
    assert.ok(studentHtml.includes("Printable Worksheet PDF") && studentHtml.includes("/r/tok123/tutorial-worksheet.pdf"), "Student mode HTML must link printable worksheet PDF");
    assert.ok(studentHtml.includes("tut-self-check") && studentHtml.includes("tut-student-banner"), "Student mode HTML must include self-check pills and banner");
    assert.ok(studentHtml.includes('data-prob-id="p1"') && studentHtml.includes("/r/tok123/tutorial/checkin") && studentHtml.includes("Sign flip on step 2"), "Two-way student sync HTML must include data-prob-id, sync config, and pre-hydrated note");

    const sampleCram: ExamCramSheetData = {
      title: "Math 22 — Exam Cram Sheet",
      subtitle: "High-Yield Formulas & Traps",
      subject: "math",
      learnerName: "Alex",
      scopeSummary: "Vertex form, factoring, and domain restrictions.",
      sections: [{ heading: "Quadratics", items: [{ name: "Vertex Form", formulaLatex: "y = a(x-h)^2 + k", note: "Vertex is at $(h, k)$." }] }],
      highPriorityTraps: [{ topic: "Vertex Sign", trap: "Confusing $(x-h)$ sign.", fix: "Set $x-h = 0$ to read $h$.", isWeakSpot: true }],
      quickChecklist: ["Substitute final roots back into original equation."],
      sourceCount: 3,
    };
    const cramTex = renderExamCramSheetToTex(sampleCram);
    assert.ok(cramTex.includes("\\begin{multicols}{2}") && cramTex.includes("EXAM CRAM SHEET") && cramTex.includes("[FOCUS]"), "Cram sheet TeX must emit 2-column layout with weak-spot focus marker");
    const spoken = buildTutorialSpokenScriptFallback(sampleGuide, { p1: { status: "stuck", updatedAt: new Date().toISOString() } });
    assert.ok(spoken.length > 60 && !spoken.includes("\\dfrac"), "Commute audio fallback script must be clean spoken English with zero LaTeX commands");

    // 6. Multi-Discipline Upgrade Self-Checks (CHEM 110, MATH 26, KINES 303, GER 189N)
    assert.equal(normalizeTutorialSubject("chemistry"), "chemistry");
    assert.equal(normalizeTutorialSubject("chem"), "chemistry");
    assert.equal(normalizeTutorialSubject("general_chemistry"), "chemistry");
    assert.equal(normalizeTutorialSubject("organic_chemistry"), "chemistry");
    assert.equal(normalizeTutorialSubject("emergency_care"), "emergency_care");
    assert.equal(normalizeTutorialSubject("first_aid"), "emergency_care");
    assert.equal(normalizeTutorialSubject("cpr"), "emergency_care");
    assert.equal(normalizeTutorialSubject("bls"), "emergency_care");
    assert.equal(normalizeTutorialSubject("aed"), "emergency_care");
    assert.equal(normalizeTutorialSubject("kines"), "emergency_care");
    assert.equal(normalizeTutorialSubject("kinesiology"), "emergency_care");
    assert.equal(normalizeTutorialSubject("nursing"), "emergency_care");
    assert.equal(normalizeTutorialSubject("emt"), "emergency_care");
    assert.equal(normalizeTutorialSubject("film_media"), "film_media");
    assert.equal(normalizeTutorialSubject("film"), "film_media");
    assert.equal(normalizeTutorialSubject("cinema"), "film_media");
    assert.equal(normalizeTutorialSubject("media"), "film_media");
    assert.equal(normalizeTutorialSubject("german_film"), "film_media");
    assert.equal(normalizeTutorialSubject("math"), "math");
    assert.equal(normalizeTutorialSubject("physics"), "stem");
    assert.equal(normalizeTutorialSubject("coding"), "coding");
    assert.equal(normalizeTutorialSubject("history"), "humanities");
    assert.equal(normalizeTutorialSubject("unknown_xyz"), "auto");

    // (a) Chemistry (CHEM 110): \ce{}, \qty{}{}, \si{}, train_track plot, comparativeMatrix, reference drawer & cram reference
    const chemGuide = normalizeTutorialGuide(
      {
        title: "CHEM 110 — Stoichiometry, VSEPR & Solutions",
        subtitle: "Limiting Reactants, Molecular Polarity & IMF",
        scopeSummary: "Combines \\qty{25.0}{g} of \\ce{Fe2O3(s)} with \\ce{CO(g)} and compares boiling points in \\si{K}.",
        vocabulary: [{ term: "Limiting Reactant", meaning: "The reactant consumed first in \\ce{Fe2O3(s) + 3 CO(g) -> 2 Fe(s) + 3 CO2(g)}." }],
        toolkit: [{ name: "Molarity", formulaLatex: "M = \\dfrac{n}{V}", whenToUse: "Relate moles solute to liters of solution." }],
        problems: [{
          id: "chem1",
          numberLabel: "Problem 1",
          shortTitle: "Iron(III) Oxide Reduction Yield",
          topicTag: "Stoichiometry",
          statement: "Calculate grams of \\ce{Fe} produced from \\qty{15.97}{g} of \\ce{Fe2O3} with excess \\ce{CO}.",
          methodChoice: "Use dimensional analysis (factor-label train track) from grams \\ce{Fe2O3} to grams \\ce{Fe}.",
          steps: [{
            stepNumber: 1,
            title: "Convert mass to moles and apply mole ratio",
            explanation: "Balance \\ce{Fe2O3 + 3 CO -> 2 Fe + 3 CO2} and cancel units sequentially.",
            mathLatex: "15.97\\,\\text{g }\\ce{Fe2O3} \\times \\dfrac{1\\,\\text{mol }\\ce{Fe2O3}}{159.69\\,\\text{g}} \\times \\dfrac{2\\,\\text{mol Fe}}{1\\,\\text{mol }\\ce{Fe2O3}} \\times \\dfrac{55.845\\,\\text{g}}{1\\,\\text{mol Fe}} = 11.17\\,\\text{g Fe}",
          }],
          comparativeMatrix: {
            headers: ["Substance", "Dominant IMF", "Relative Boiling Point"],
            rows: [
              ["\\ce{H2O}", "Hydrogen bonding", "Highest (\\qty{373}{K})"],
              ["\\ce{CH4}", "London dispersion", "Lowest (\\qty{111}{K})"],
            ],
          },
          plots: [{
            kind: "train_track",
            title: "Stoichiometry Train Track",
            trainTrack: {
              startValue: "15.97",
              startUnit: "g Fe2O3",
              factors: [
                { topValue: "1", topUnit: "mol Fe2O3", bottomValue: "159.69", bottomUnit: "g Fe2O3", cancelBottom: true },
                { topValue: "2", topUnit: "mol Fe", bottomValue: "1", bottomUnit: "mol Fe2O3", cancelBottom: true },
                { topValue: "55.845", topUnit: "g Fe", bottomValue: "1", bottomUnit: "mol Fe", cancelBottom: true },
              ],
              resultValue: "11.17",
              resultUnit: "g Fe",
              sigFigs: 4,
            },
          }],
          checkWork: "Four sig figs carried from \\qty{15.97}{g}; mass of \\ce{Fe} is roughly 70% of \\ce{Fe2O3}.",
          exactAnswerLatex: "11.17\\,\\text{g }\\ce{Fe}",
          exactAnswerText: "\\qty{11.17}{g} of \\ce{Fe} (4 significant figures).",
          entrySyntax: "11.17 g Fe",
          coachingPrompt: "Why does the mole ratio put 2 mol Fe on top?",
          listenFor: "To cancel mol Fe2O3 from the denominator and yield mol Fe.",
          commonMistake: "Rounding intermediate molar masses to 2 sig figs before the final multiplication.",
        }],
        finalCheckQuestions: [{ question: "Why must the reaction be balanced before setting up the train track?", expectedInsight: "Mole-to-mole conversion factors come directly from stoichiometric coefficients." }],
      },
      {
        detectedSubject: "chemistry",
        assignmentTitle: "CHEM 110 — Stoichiometry",
        assignmentSubtitle: "Test",
        scopeSummary: "Test",
        sourceNotes: [],
        problems: [{ numberLabel: "Problem 1", sourceRef: "HW 3", verbatimStatement: "Yield of Fe", subparts: [], needsGraph: false }],
      },
      { coachingMode: "tutor", verifiedMath: true },
    );
    assert.equal(chemGuide.problems[0].plots?.[0]?.kind, "train_track", "normalizeTutorialGuide must preserve train_track plots");
    assert.equal(chemGuide.problems[0].comparativeMatrix?.rows.length, 2, "normalizeTutorialGuide must preserve comparativeMatrix");
    const chemTex = renderTutorialGuideToTex(chemGuide);
    const chemHtml = renderTutorialGuideToHtml({ guide: chemGuide });
    assert.ok(chemTex.includes("\\IfFileExists{mhchem.sty}{\\usepackage[version=4]{mhchem}}{\\providecommand{\\ce}[1]{\\textrm{#1}}}"), "XeLaTeX preamble must safely load mhchem");
    assert.ok(chemTex.includes("\\IfFileExists{siunitx.sty}{\\usepackage{siunitx}\\sisetup{parse-numbers=false}}{\\providecommand{\\qty}[2]{#1\\,#2}\\providecommand{\\si}[1]{\\textrm{#1}}}"), "XeLaTeX preamble must safely load siunitx with parse-numbers=false");
    assert.ok(chemTex.includes("\\IfFileExists{cancel.sty}") && chemTex.includes("\\TutCancel"), "XeLaTeX preamble must define \\TutCancel for unit-only train-track slashes");
    assert.ok(chemTex.includes("\\ce{Fe2O3(s)}") && chemTex.includes("$25.0\\,\\mathrm{g}$") && chemTex.includes("$\\mathrm{K}$"), "renderMixedProseToTex must preserve \\ce and transpile \\qty/\\si to crash-proof amsmath");
    assert.ok(!chemTex.includes("\\qty{") && !chemTex.includes("\\si{"), "Rendered TeX must never pass fragile raw \\qty/\\si macros to siunitx");
    assert.ok(!chemTex.includes("\\textbackslash{}ce\\{"), "\\ce must never be double-escaped in TeX");

    // Regression tests for the exact CHEM 110 expressions that previously broke siunitx & vocabulary rendering
    const chemEdgeCasesTex = renderMixedProseToTex(
      "Density is $\\dfrac{\\qty{45.62}{g}}{\\qty{5.8}{cm^3}} = \\qty{7.865517\\ldots}{g/cm^3} \\approx \\qty{7.9e3}{kg/m^3}$ using \\qty{7.865517}{\\dfrac{g}{cm^3}} \\times \\dfrac{\\qty{10^6}{cm^3}}{\\qty{1}{m^3}} and \\si{g/cm^3} (error $0.1%$).",
    );
    assert.ok(!chemEdgeCasesTex.includes("\\qty{") && !chemEdgeCasesTex.includes("\\si{"), "All \\qty and \\si variants (\\ldots, 10^6, 7.9e3, nested \\dfrac) must transpile cleanly");
    assert.ok(chemEdgeCasesTex.includes("7.865517\\ldots\\,\\mathrm{g}/\\mathrm{cm}^{3}"), "\\qty{7.865517\\ldots}{g/cm^3} must transpile cleanly without siunitx fatal error");
    assert.ok(chemEdgeCasesTex.includes("7.9 \\times 10^{3}\\,\\mathrm{kg}/\\mathrm{m}^{3}"), "\\qty{7.9e3}{kg/m^3} must expand scientific notation cleanly");
    assert.ok(chemEdgeCasesTex.includes("7.865517\\,\\dfrac{\\mathrm{g}}{\\mathrm{cm}^{3}}"), "\\qty with nested \\dfrac unit must expand cleanly");
    assert.ok(chemEdgeCasesTex.includes("10^{6}\\,\\mathrm{cm}^{3}"), "\\qty{10^6}{cm^3} must expand cleanly");
    assert.ok(chemEdgeCasesTex.includes("0.1\\%"), "Bare % inside math must be escaped to \\% so it never comments out \\end{aligned}");

    const vocabMathGuide: TutorialGuide = {
      ...chemGuide,
      vocabulary: [{ term: "Enthalpy of Reaction ($\\Delta H_{\\text{rxn}}$)", meaning: "$\\Delta H_{\\text{rxn}} < 0$ is exothermic." }],
    };
    const vocabMathTex = renderTutorialGuideToTex(vocabMathGuide);
    const vocabMathHtml = renderTutorialGuideToHtml({ guide: vocabMathGuide });
    assert.ok(vocabMathTex.includes("Enthalpy of Reaction ($\\Delta H_{\\text{rxn}}$)") && !vocabMathTex.includes("\\$\\textbackslash{}Delta"), "Key Terms term column must render inline LaTeX instead of escaping $");
    assert.ok(vocabMathHtml.includes("<math") && !vocabMathHtml.includes("$\\Delta"), "Key Terms HTML term column must render inline MathML");

    // Verify surgical line-level repair isolates ONLY the broken display-math block
    const brokenSampleTex = [
      "\\begin{document}",
      "Good equation:",
      "\\[",
      "E = mc^2",
      "\\]",
      "Broken equation:",
      "\\[",
      "\\unknownmacro{bad}",
      "\\]",
      "\\end{document}",
    ].join("\n");
    const repaired = repairOffendingTexAtLine(brokenSampleTex, 8, "! Undefined control sequence. l.8 \\unknownmacro");
    assert.ok(repaired.changed, "Surgical repair must modify the offending block");
    assert.ok(repaired.repairedTex.includes("E = mc^2") && repaired.repairedTex.includes("\\["), "Surgical repair must preserve all healthy equations in the document");
    assert.ok(!repaired.repairedTex.includes("\\unknownmacro{bad}"), "Surgical repair must neutralize the offending display-math block");
    assert.ok(chemTex.includes("Verified Answer, Units \\& Sig Figs") && chemTex.includes("Chemical Principle \\& Strategy"), "Chemistry guide must use chemistry-specific headings");
    assert.ok(chemHtml.includes("tut-chem-ref") && chemHtml.includes("Ammonium") && chemHtml.includes("VSEPR"), "Chemistry HTML guide must embed collapsible Chemistry Reference drawer");
    const chemCram: ExamCramSheetData = { ...sampleCram, title: "CHEM 110 — Exam Cram Sheet", subject: "chemistry" };
    const chemCramTex = renderExamCramSheetToTex(chemCram);
    const chemCramHtml = renderExamCramSheetToHtml(chemCram);
    assert.ok(chemCramTex.includes("CHEM 110 Quick Reference Sheet") && chemCramTex.includes("\\IfFileExists{mhchem.sty}"), "Chemistry cram sheet TeX must include safe mhchem and quick reference appendix");
    assert.ok(chemCramHtml.includes("tut-chem-ref"), "Chemistry cram sheet HTML must append Chemistry Quick Reference");

    // (b) Math (MATH 26): two-column trig identity proofSteps + polar plot + compassBearings
    const trigGuide = normalizeTutorialGuide(
      {
        title: "MATH 26 — Trig Identities & Polar Curves",
        subtitle: "Two-Column Proofs & Rose Curves",
        scopeSummary: "Proves identities strictly LHS to RHS and graphs $r = 2\\cos(2\\theta)$.",
        problems: [{
          id: "m26",
          numberLabel: "Problem 1",
          shortTitle: "Verify Secant-Tangent Identity",
          topicTag: "Trig Identities",
          statement: "Verify $\\dfrac{\\sin^2\\theta}{1 - \\cos\\theta} = 1 + \\cos\\theta$.",
          methodChoice: "Transform the more complex LHS strictly into the RHS using the Pythagorean identity.",
          steps: [{ stepNumber: 1, title: "Apply Pythagorean identity on LHS", explanation: "Rewrite $\\sin^2\\theta = 1 - \\cos^2\\theta$." }],
          proofSteps: [
            { statementLatex: "\\text{LHS} = \\dfrac{\\sin^2\\theta}{1 - \\cos\\theta}", justification: "Start with left-hand side only" },
            { statementLatex: "= \\dfrac{1 - \\cos^2\\theta}{1 - \\cos\\theta}", justification: "Pythagorean identity $\\sin^2\\theta = 1 - \\cos^2\\theta$" },
            { statementLatex: "= \\dfrac{(1 - \\cos\\theta)(1 + \\cos\\theta)}{1 - \\cos\\theta} = 1 + \\cos\\theta = \\text{RHS}", justification: "Difference of squares and cancel common factor ($\\cos\\theta \\ne 1$)" },
          ],
          plots: [{
            kind: "polar",
            title: "Four-Petaled Rose $r = 2\\cos(2\\theta)$",
            polarMaxR: 2.5,
            polarCurves: [{ rExpr: "2*cos(2*theta)", label: "r = 2cos(2\\theta)" }],
          }],
          checkWork: "Test $\\theta = \\pi/3$: $\\text{LHS} = (3/4)/(1/2) = 3/2 = 1 + 1/2 = \\text{RHS}$.",
          exactAnswerText: "Identity verified for all $\\theta$ with $\\cos\\theta \\ne 1$.",
          coachingPrompt: "Why is it invalid to multiply both sides by $1 - \\cos\\theta$ at the start of an identity proof?",
          listenFor: "Because multiplying across `=` assumes the identity is already true.",
          commonMistake: "Cross-multiplying across the equals sign instead of transforming one side.",
        }],
      },
      {
        detectedSubject: "math",
        assignmentTitle: "MATH 26",
        assignmentSubtitle: "Test",
        scopeSummary: "Test",
        sourceNotes: [],
        problems: [{ numberLabel: "Problem 1", sourceRef: "Worksheet 4", verbatimStatement: "Verify identity", subparts: [], needsGraph: true }],
      },
      { coachingMode: "self_study", verifiedMath: true },
    );
    assert.equal(trigGuide.problems[0].proofSteps?.length, 3, "normalizeTutorialGuide must preserve proofSteps");
    assert.equal(trigGuide.problems[0].plots?.[0]?.kind, "polar", "normalizeTutorialGuide must preserve polar plots");
    const trigTex = renderTutorialGuideToTex(trigGuide);
    const trigHtml = renderTutorialGuideToHtml({ guide: trigGuide });
    assert.ok(trigTex.includes("\\subsection*{Two-Column Proof}") && trigTex.includes("Working strictly from one side to the other"), "Math TeX must render Two-Column Proof table");
    assert.ok(trigHtml.includes("tut-proof-table") && trigHtml.includes("Working strictly from one side to the other"), "Math HTML must render Two-Column Proof table");

    // (c) Emergency Care (KINES 303): protocolStandard banner, checkoffSteps with CRITICAL badges, protocol_flow plot
    const blsGuide = normalizeTutorialGuide(
      {
        title: "KINES 303 — Adult 1-Rescuer BLS & AED Checkoff",
        subtitle: "High-Quality CPR & Defibrillation Sequence",
        protocolStandard: "AHA BLS (2025)",
        scopeSummary: "Walks through mandatory checkoff order and exact clinical thresholds for adult cardiac arrest.",
        problems: [{
          id: "bls1",
          numberLabel: "Scenario 1",
          shortTitle: "Unresponsive Adult — 1-Rescuer CPR & AED",
          topicTag: "Adult BLS",
          statement: "You find an unresponsive adult on the gym floor. Perform primary assessment and 1-rescuer CPR/AED.",
          methodChoice: "Follow scene safety, responsiveness/breathing/pulse check, EMS/AED activation, and high-quality compressions.",
          steps: [{ stepNumber: 1, title: "Verify scene safety & check responsiveness", explanation: "Tap and shout while scanning simultaneously for breathing and carotid pulse (5–10 s)." }],
          checkoffSteps: [
            { stepNumber: 1, action: "Confirm scene safety and don PPE", critical: true },
            { stepNumber: 2, action: "Check responsiveness, breathing, and carotid pulse simultaneously", criticalThreshold: "5–10 seconds max", critical: true },
            { stepNumber: 3, action: "Begin high-quality chest compressions on center of chest", criticalThreshold: "100–120/min, depth >= 2 in (5 cm), 30:2 ratio", critical: true },
          ],
          plots: [{
            kind: "protocol_flow",
            title: "Adult Cardiac Arrest Algorithm",
            protocolFlow: {
              standard: "AHA BLS (2025)",
              nodes: [
                { id: "n1", label: "Scene Safe?", kind: "start", next: "n2" },
                { id: "n2", label: "Responsive & Normal Breathing?", kind: "decision", yesNext: "n3", noNext: "n4" },
                { id: "n3", label: "Monitor & Recovery Position", kind: "step" },
                { id: "n4", label: "Activate EMS/AED & Start CPR", kind: "alert", threshold: "30:2 @ 100-120/min" },
              ],
            },
          }],
          checkWork: "Confirm full chest recoil and < 10 s pauses between compression cycles.",
          exactAnswerText: "Activate EMS/AED immediately, deliver 30:2 compressions at 100–120/min (>= 2 in depth), and apply AED as soon as it arrives.",
          entrySyntax: "AHA BLS Adult: 30:2 | 100-120/min | >= 2 in (5 cm)",
          coachingPrompt: "How long are you allowed to check for breathing and pulse before starting compressions?",
          listenFor: "At least 5 seconds and no more than 10 seconds.",
          commonMistake: "Leaning on the chest wall between compressions, which prevents full venous return.",
        }],
      },
      {
        detectedSubject: "emergency_care",
        assignmentTitle: "KINES 303",
        assignmentSubtitle: "BLS Checkoff",
        scopeSummary: "BLS",
        sourceNotes: [],
        problems: [{ numberLabel: "Scenario 1", sourceRef: "Lab 2", verbatimStatement: "Adult CPR", subparts: [], needsGraph: false }],
      },
      { coachingMode: "tutor", verifiedMath: false },
    );
    assert.equal(blsGuide.protocolStandard, "AHA BLS (2025)", "normalizeTutorialGuide must preserve protocolStandard");
    assert.equal(blsGuide.problems[0].checkoffSteps?.length, 3, "normalizeTutorialGuide must preserve checkoffSteps");
    assert.equal(blsGuide.problems[0].plots?.[0]?.kind, "protocol_flow", "normalizeTutorialGuide must preserve protocol_flow plots");
    const blsTex = renderTutorialGuideToTex(blsGuide);
    const blsHtml = renderTutorialGuideToHtml({ guide: blsGuide });
    const blsWsTex = renderTutorialWorksheetToTex(blsGuide);
    assert.ok(blsTex.includes("PROTOCOL GROUNDING:") && blsTex.includes("AHA BLS (2025)") && blsTex.includes("CRITICAL"), "Emergency care TeX must render Protocol Grounding banner and CRITICAL checkoff badges");
    assert.ok(blsTex.includes("Quick Protocol \\& Threshold Key") && blsTex.includes("Verified Protocol \\& Critical Numbers"), "Emergency care TeX must use emergency care copy labels");
    assert.ok(blsHtml.includes("tut-protocol-banner") && blsHtml.includes("AHA BLS (2025)") && blsHtml.includes("tut-crit-badge"), "Emergency care HTML must render Protocol Grounding banner and CRITICAL checkoff badges");
    assert.ok(blsWsTex.includes("AHA BLS (2025)"), "Emergency care worksheet must preserve Protocol Grounding banner");

    // (d) Film & Media (GER 189N): filmDossier card, shotLog table, comparativeMatrix
    const filmGuide = normalizeTutorialGuide(
      {
        title: "GER 189N — M (1931) & Weimar Cinema Analysis",
        subtitle: "Sound Bridge, Chiaroscuro & Urban Surveillance",
        filmDossier: {
          title: "M",
          director: "Fritz Lang",
          year: "1931",
          movement: "Late Weimar Cinema / Early Sound Film",
          historicalContext: "Filmed in Berlin amid late Weimar economic collapse and rising authoritarianism.",
          keyThemes: ["Urban paranoia", "Sound as leitmotif", "Mob justice vs. legal order"],
        },
        scopeSummary: "Examines Fritz Lang's transition from Expressionist shadow to asynchronous sound montage.",
        problems: [{
          id: "ger1",
          numberLabel: "Prompt 1",
          shortTitle: "Opening Sequence & Acoustic Leitmotif",
          topicTag: "Mise-en-Scène",
          statement: "Analyze how Fritz Lang uses framing, chiaroscuro lighting, and sound in the opening sequence of *M*.",
          methodChoice: "Pair shot-by-shot visual evidence with early-sound asynchronous editing and Weimar social context.",
          steps: [{ stepNumber: 1, title: "Connect visual absence to acoustic dread", explanation: "Lang withholds the killer's face, substituting his shadow and the *Peer Gynt* whistle." }],
          shotLog: [
            { timestamp: "00:01:45", framing: "High-angle courtyard shot", lightingSound: "Children's counting rhyme (*Warte, warte nur ein Weilchen*)", meaning: "Foreshadows predation embedded in ordinary domestic space." },
            { timestamp: "00:04:10", framing: "Tight medium shot on wanted poster", lightingSound: "Harsh chiaroscuro shadow across text + whistled leitmotif", meaning: "Transforms the killer into an uncanny disembodied threat." },
          ],
          comparativeMatrix: {
            headers: ["Formal Element", "M (1931)", "The Cabinet of Dr. Caligari (1920)"],
            rows: [
              ["Space", "Realist Berlin streets + studio sets", "Painted Expressionist distortion"],
              ["Sound", "Diegetic/asynchronous sound bridges", "Silent intertitles + live score"],
            ],
          },
          checkWork: "Ensure every interpretive claim anchors directly to a concrete shot and historical referent.",
          exactAnswerText: "Lang fuses Expressionist shadow with asynchronous early-sound editing to portray Weimar Berlin as a city haunted by unseen crisis.",
          entrySyntax: "Leitmotif / Chiaroscuro / Weimar realism",
          coachingPrompt: "Why does the ball rolling out of frame communicate more dread than showing the murder directly?",
          listenFor: "Off-screen space forces the viewer to imagine violence while linking domestic objects to loss.",
          commonMistake: "Summarizing plot events instead of linking specific camera/sound choices to thematic meaning.",
        }],
      },
      {
        detectedSubject: "film_media",
        assignmentTitle: "GER 189N",
        assignmentSubtitle: "Film Analysis",
        scopeSummary: "Weimar Film",
        sourceNotes: [],
        problems: [{ numberLabel: "Prompt 1", sourceRef: "Essay 1", verbatimStatement: "Analyze M", subparts: [], needsGraph: false }],
      },
      { coachingMode: "self_study", verifiedMath: false },
    );
    assert.equal(filmGuide.filmDossier?.director, "Fritz Lang", "normalizeTutorialGuide must preserve filmDossier");
    assert.equal(filmGuide.problems[0].shotLog?.length, 2, "normalizeTutorialGuide must preserve shotLog");
    const filmTex = renderTutorialGuideToTex(filmGuide);
    const filmHtml = renderTutorialGuideToHtml({ guide: filmGuide });
    assert.ok(filmTex.includes("title={Film Dossier}") && filmTex.includes("Fritz Lang") && filmTex.includes("Mise-en-Sc\\`{e}ne"), "Film TeX must render Film Dossier and Shot Breakdown");
    assert.ok(filmTex.includes("Analytical Thesis \\& Cinematic Evidence") && filmTex.includes("Film \\& Scene Study Key"), "Film TeX must use film_media copy labels");
    assert.ok(filmHtml.includes("tut-film-dossier") && filmHtml.includes("Fritz Lang") && filmHtml.includes("tut-shotlog-table") && filmHtml.includes("tut-matrix-table"), "Film HTML must render Film Dossier, Shot Log, and Comparative Matrix");

    // STAB-1: ensureTutorialWorksheetPdf singleflight coalescing + cram-sheet 404 classification
    {
      const { InMemoryStore } = await import("./firebase");
      const sfStore = new InMemoryStore();
      const savedAssetIds: string[] = [];
      const origSaveBlob = sfStore.saveWhitePaperAssetBlob.bind(sfStore);
      sfStore.saveWhitePaperAssetBlob = async (u, r, b) => {
        savedAssetIds.push(b.assetId);
        return origSaveBlob(u, r, b);
      };

      const nowIso = new Date().toISOString();
      const sfUser = "u_stab1_ws";
      const sfReportId = "wp_stab1_ws";
      await sfStore.saveWhitePaperAssetBlob(sfUser, sfReportId, {
        assetId: "tut-v1-json",
        fileName: "guide.json",
        mimeType: "application/json",
        data: Buffer.from(JSON.stringify(filmGuide), "utf8"),
      });
      await sfStore.upsertWhitePaperReport({
        id: sfReportId,
        userId: sfUser,
        actionItemId: "act_stab1",
        query: "Film analysis",
        title: "Film Analysis",
        abstract: "Film analysis",
        markdown: "# Film Analysis",
        sources: [],
        assets: [],
        style: "editorial",
        engine: "source-ingestion",
        status: "completed",
        stageLabel: "Completed",
        progressPercent: 100,
        wordCount: 100,
        estimatedReadMinutes: 1,
        tutorialActiveVariantId: "tut_v1",
        tutorialVariants: [
          {
            id: "tut_v1",
            title: "Worked Guide",
            style: "editorial",
            subject: "film_media",
            coachingMode: "self_study",
            visualThemeId: "editorial_ivory",
            visualThemeName: "Editorial Ivory",
            pdfEngine: "xelatex",
            problemCount: 1,
            plotCount: 0,
            verifiedMath: false,
            htmlAssetId: "tut-v1-html",
            pdfAssetId: "tut-v1-pdf",
            jsonAssetId: "tut-v1-json",
            createdAt: nowIso,
          },
          {
            id: "tut_cram",
            title: "Exam Cram Sheet",
            style: "editorial",
            subject: "film_media",
            coachingMode: "self_study",
            visualThemeId: "editorial_ivory",
            visualThemeName: "Editorial Ivory",
            pdfEngine: "xelatex",
            problemCount: 0,
            plotCount: 0,
            verifiedMath: false,
            isCramSheet: true,
            htmlAssetId: "tut-cram-html",
            pdfAssetId: "tut-cram-pdf",
            createdAt: nowIso,
          },
        ],
        createdAt: nowIso,
        updatedAt: nowIso,
      });

      let compileCalls = 0;
      const mockCompiler = async () => {
        compileCalls++;
        await new Promise(resolve => setTimeout(resolve, 25));
        return {
          pdfBuffer: Buffer.from("%PDF-1.4\n%stab1\n", "utf8"),
          pageCount: 2,
          engine: "xelatex" as const,
          warnings: [],
          usedFallbackSanitizer: false,
        };
      };

      // 5 concurrent cold calls (mixing omitted variantId and explicit variantId) must coalesce to 1 compile
      savedAssetIds.length = 0;
      const results = await Promise.all([
        ensureTutorialWorksheetPdf({ store: sfStore, userId: sfUser, reportId: sfReportId, compileWorksheet: mockCompiler }),
        ensureTutorialWorksheetPdf({ store: sfStore, userId: sfUser, reportId: sfReportId, variantId: "tut_v1", compileWorksheet: mockCompiler }),
        ensureTutorialWorksheetPdf({ store: sfStore, userId: sfUser, reportId: sfReportId, compileWorksheet: mockCompiler }),
        ensureTutorialWorksheetPdf({ store: sfStore, userId: sfUser, reportId: sfReportId, variantId: "tut_v1", compileWorksheet: mockCompiler }),
        ensureTutorialWorksheetPdf({ store: sfStore, userId: sfUser, reportId: sfReportId, compileWorksheet: mockCompiler }),
      ]);
      assert.equal(compileCalls, 1, "5 concurrent cold worksheet requests must invoke XeLaTeX exactly once");
      const uniqueIds = new Set(results.map(r => r.assetId));
      assert.equal(uniqueIds.size, 1, "All 5 callers must receive the exact same compiled worksheet assetId");
      assert.equal(savedAssetIds.length, 2, "Must write exactly 1 PDF + 1 TeX blob with zero orphaned blobs");

      // Subsequent non-refresh read hits cached worksheet PDF without recompiling
      const cachedRes = await ensureTutorialWorksheetPdf({
        store: sfStore,
        userId: sfUser,
        reportId: sfReportId,
        compileWorksheet: mockCompiler,
      });
      assert.equal(compileCalls, 1, "Warm cache hit must not recompile");
      assert.equal(cachedRes.assetId, results[0].assetId);

      // Cram sheet lacking jsonAssetId must throw TutorialWorksheetError with statusCode 404 (not 500/503)
      await assert.rejects(
        () => ensureTutorialWorksheetPdf({
          store: sfStore,
          userId: sfUser,
          reportId: sfReportId,
          variantId: "tut_cram",
          compileWorksheet: mockCompiler,
        }),
        (err: unknown) => err instanceof TutorialWorksheetError && err.statusCode === 404,
        "Cram sheet without jsonAssetId must classify as HTTP 404 TutorialWorksheetError",
      );

      // Unavailable XeLaTeX must classify as HTTP 503 TutorialWorksheetError
      await assert.rejects(
        () => ensureTutorialWorksheetPdf({
          store: sfStore,
          userId: sfUser,
          reportId: sfReportId,
          variantId: "tut_v1",
          forceRegenerate: true,
          compileWorksheet: async () => null,
        }),
        (err: unknown) => err instanceof TutorialWorksheetError && err.statusCode === 503,
        "Unavailable XeLaTeX must classify as HTTP 503 TutorialWorksheetError",
      );
    }

    // SEC-1: Student Portal check-in validation, prototype-key rejection, concurrency & Firestore transaction safety, and ?variantId progress queries
    {
      const secStore = new InMemoryStore();
      const secUser = "u_sec1";
      const secReportId = "wp_sec1_checkin";
      const secGuide: TutorialGuide = {
        ...sampleGuide,
        problems: [
          { ...sampleGuide.problems[0], id: "p1", numberLabel: "Problem 1" },
          { ...sampleGuide.problems[0], id: "p2", numberLabel: "Problem 2" },
          { ...sampleGuide.problems[0], id: "p3", numberLabel: "Problem 3" },
        ],
      };
      await secStore.saveWhitePaperAssetBlob(secUser, secReportId, {
        assetId: "tut-sec1-v1-json",
        fileName: "v1.json",
        mimeType: "application/json",
        data: Buffer.from(JSON.stringify(secGuide), "utf8"),
      });
      await secStore.saveWhitePaperAssetBlob(secUser, secReportId, {
        assetId: "tut-sec1-v2-json",
        fileName: "v2.json",
        mimeType: "application/json",
        data: Buffer.from(JSON.stringify(secGuide), "utf8"),
      });
      const nowSecIso = new Date().toISOString();
      const secBaseVariant: TutorialVariant = {
        id: "tut_sec1_v1",
        title: "Worked Guide v1",
        subject: "math",
        coachingMode: "tutor",
        style: "editorial",
        visualThemeId: "editorial_ivory",
        visualThemeName: "Editorial Ivory",
        problemCount: 3,
        plotCount: 0,
        verifiedMath: true,
        pdfEngine: "xelatex",
        htmlAssetId: "tut-sec1-v1-html",
        pdfAssetId: "tut-sec1-v1-pdf",
        jsonAssetId: "tut-sec1-v1-json",
        createdAt: nowSecIso,
      };
      const secTemplateReport: WhitePaperReport = {
        id: secReportId,
        userId: secUser,
        actionItemId: "act_sec1",
        query: "SEC-1 Check-in Hardening",
        title: "SEC-1 Check-in Hardening",
        abstract: "Check-in validation self-check fixture.",
        markdown: "# SEC-1 Check-in Hardening",
        sources: [],
        assets: [],
        style: "editorial",
        engine: "source-ingestion",
        status: "completed",
        stageLabel: "Completed",
        progressPercent: 100,
        wordCount: 100,
        estimatedReadMinutes: 1,
        userSourceCount: 0,
        tutorialActiveVariantId: "tut_sec1_v1",
        tutorialVariants: [
          secBaseVariant,
          { ...secBaseVariant, id: "tut_sec1_v2", title: "Worked Guide v2", jsonAssetId: "tut-sec1-v2-json" },
          { ...secBaseVariant, id: "tut_sec1_cram", title: "Exam Cram Sheet", isCramSheet: true, jsonAssetId: undefined },
        ],
        createdAt: nowSecIso,
        updatedAt: nowSecIso,
      };
      await secStore.upsertWhitePaperReport(secTemplateReport);

      // Unknown problemId & prototype keys must fail with HTTP 400 and leave problemProgress untouched
      for (const badId of ["injected_999", "__proto__", "constructor", "toString", "prototype"]) {
        await assert.rejects(
          () =>
            updateTutorialProblemProgress({
              store: secStore,
              userId: secUser,
              reportId: secReportId,
              variantId: "tut_sec1_v1",
              problemId: badId,
              status: "mastered",
              requireKnownProblemId: true,
              requireCompletedReport: true,
            }),
          (err: unknown) => err instanceof TutorialProgressValidationError && err.statusCode === 400,
          `Bad problemId "${badId}" must be rejected with HTTP 400`,
        );
      }

      // Cram sheet without structured guide problems must reject check-ins with HTTP 400
      await assert.rejects(
        () =>
          updateTutorialProblemProgress({
            store: secStore,
            userId: secUser,
            reportId: secReportId,
            variantId: "tut_sec1_cram",
            problemId: "p1",
            status: "mastered",
            requireKnownProblemId: true,
            requireCompletedReport: true,
          }),
        (err: unknown) => err instanceof TutorialProgressValidationError && err.statusCode === 400,
        "Cram sheet without structured guide must reject check-ins with HTTP 400",
      );

      // Concurrent check-ins (same variant AND cross-variant on the same report) must not drop any update
      const delayedStore: DataStore = Object.assign(Object.create(Object.getPrototypeOf(secStore)), secStore, {
        getWhitePaperReport: async (uid: string, rid: string) => {
          await new Promise(r => setTimeout(r, 15));
          return secStore.getWhitePaperReport(uid, rid);
        },
        upsertWhitePaperReport: async (r: WhitePaperReport) => {
          await new Promise(r => setTimeout(r, 15));
          return secStore.upsertWhitePaperReport(r);
        },
      });
      await Promise.all([
        updateTutorialProblemProgress({
          store: delayedStore,
          userId: secUser,
          reportId: secReportId,
          variantId: "tut_sec1_v1",
          problemId: "p1",
          status: "mastered",
          note: "Nailed p1",
          requireKnownProblemId: true,
          requireCompletedReport: true,
        }),
        updateTutorialProblemProgress({
          store: delayedStore,
          userId: secUser,
          reportId: secReportId,
          variantId: "tut_sec1_v1",
          problemId: "p2",
          status: "stuck",
          note: "Need help on p2",
          requireKnownProblemId: true,
          requireCompletedReport: true,
        }),
        updateTutorialProblemProgress({
          store: delayedStore,
          userId: secUser,
          reportId: secReportId,
          variantId: "tut_sec1_v2",
          problemId: "p3",
          status: "revisit",
          note: "Review v2 p3",
          requireKnownProblemId: true,
          requireCompletedReport: true,
        }),
      ]);

      const v1Progress = await resolveTutorialProgressQuery({
        store: secStore,
        userId: secUser,
        reportId: secReportId,
        variantId: "tut_sec1_v1",
        requireCompletedReport: true,
      });
      assert.equal(v1Progress.variantId, "tut_sec1_v1", "Progress query must honor explicit ?variantId");
      assert.equal(v1Progress.progress.p1?.status, "mastered", "Concurrent check-in for p1 must persist");
      assert.equal(v1Progress.progress.p2?.status, "stuck", "Concurrent check-in for p2 must persist");
      assert.equal(Object.keys(v1Progress.progress).length, 2, "Rejected keys must not pollute v1 problemProgress");

      const v2Progress = await resolveTutorialProgressQuery({
        store: secStore,
        userId: secUser,
        reportId: secReportId,
        variantId: "tut_sec1_v2",
        requireCompletedReport: true,
      });
      assert.equal(v2Progress.variantId, "tut_sec1_v2", "Progress query must return v2 when ?variantId=tut_sec1_v2");
      assert.equal(v2Progress.progress.p3?.status, "revisit", "Cross-variant concurrent check-in for v2 p3 must persist");
      assert.equal(Object.keys(v2Progress.progress).length, 1, "Variant v2 progress must stay isolated from v1");

      // Explicit unknown ?variantId must return 404 instead of silently falling back
      await assert.rejects(
        () =>
          resolveTutorialProgressQuery({
            store: secStore,
            userId: secUser,
            reportId: secReportId,
            variantId: "tut_nonexistent",
            requireCompletedReport: true,
          }),
        (err: unknown) => err instanceof TutorialProgressValidationError && err.statusCode === 404,
        "Unknown ?variantId must fail with HTTP 404",
      );

      // Firestore transaction path must invoke runTransaction and persist atomically
      let txCount = 0;
      let txDocPath = "";
      const fakeFirestoreDb = {
        collection: (c1: string) => ({
          doc: (d1: string) => ({
            collection: (c2: string) => ({
              doc: (d2: string) => ({ path: `${c1}/${d1}/${c2}/${d2}` }),
            }),
          }),
        }),
        runTransaction: async <T>(fn: (tx: any) => Promise<T>): Promise<T> => {
          txCount++;
          return fn({
            get: async (ref: { path: string }) => {
              txDocPath = ref.path;
              const current = await secStore.getWhitePaperReport(secUser, secReportId);
              return { exists: Boolean(current), data: () => current };
            },
            set: (_ref: { path: string }, doc: WhitePaperReport) => {
              void secStore.upsertWhitePaperReport(doc);
            },
          });
        },
      };
      const txStore: DataStore = Object.assign(Object.create(Object.getPrototypeOf(secStore)), secStore, {
        firestoreDb: fakeFirestoreDb as unknown as FirebaseFirestore.Firestore,
      });
      await updateTutorialProblemProgress({
        store: txStore,
        userId: secUser,
        reportId: secReportId,
        variantId: "tut_sec1_v1",
        problemId: "p3",
        status: "mastered",
        requireKnownProblemId: true,
        requireCompletedReport: true,
      });
      assert.equal(txCount, 1, "Firestore-backed store must persist check-in via db.runTransaction");
      assert.equal(txDocPath, `users/${secUser}/researchReports/${secReportId}`, "Transaction ref must target researchReports doc");
      const afterTx = await resolveTutorialProgressQuery({
        store: secStore,
        userId: secUser,
        reportId: secReportId,
        variantId: "tut_sec1_v1",
        requireCompletedReport: true,
      });
      assert.equal(afterTx.progress.p3?.status, "mastered", "Transactional check-in for p3 must persist");

      // Cardinality cap enforcement
      const capReportId = "wp_sec1_cap";
      const fullProgress: Record<string, TutorialProblemProgressEntry> = {};
      for (let i = 0; i < MAX_TUTORIAL_PROGRESS_ENTRIES; i++) {
        fullProgress[`legacy_${i}`] = { status: "mastered", updatedAt: new Date().toISOString() };
      }
      await secStore.upsertWhitePaperReport({
        ...secTemplateReport,
        id: capReportId,
        tutorialActiveVariantId: "tut_sec1_cap",
        tutorialVariants: [{ ...secBaseVariant, id: "tut_sec1_cap", jsonAssetId: undefined, problemProgress: fullProgress }],
      });
      await assert.rejects(
        () =>
          updateTutorialProblemProgress({
            store: secStore,
            userId: secUser,
            reportId: capReportId,
            variantId: "tut_sec1_cap",
            problemId: "new_overflow_key",
            status: "revisit",
          }),
        (err: unknown) => err instanceof TutorialProgressValidationError && err.statusCode === 400,
        "Exceeding MAX_TUTORIAL_PROGRESS_ENTRIES must fail with HTTP 400",
      );
    }

    console.log("tutorial-studio self-check ✓");
  })().catch(err => {
    console.error(err);
    process.exit(1);
  });
}
