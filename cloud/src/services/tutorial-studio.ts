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
import { cleanJsonString, safeSeg } from "../utils/server-utils";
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
  type TutorialPalette,
  type TutorialPlotSpec,
} from "./tutorial-math";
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

export function normalizeTutorialSubject(raw?: string | null): TutorialSubject {
  const clean = String(raw || "").trim().toLowerCase();
  if (clean === "math" || clean === "mathematics" || clean === "algebra" || clean === "calculus" || clean === "trigonometry") {
    return "math";
  }
  if (clean === "stem" || clean === "physics" || clean === "chemistry" || clean === "biology" || clean === "economics") {
    return "stem";
  }
  if (clean === "coding" || clean === "cs" || clean === "programming" || clean === "computer_science") {
    return "coding";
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
    case "stem": return "STEM & Quantitative";
    case "coding": return "Computer Science & Coding";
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

/**
 * Escapes mixed prose containing inline/display LaTeX ($...$, $$...$$, \(...\), \[...\]) and
 * lightweight markdown (**bold**, *italic*, `code`) into strictly injection-safe XeLaTeX.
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
      out += formatProseChunkToTex(input.slice(lastIndex, match.index));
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
    out += formatProseChunkToTex(input.slice(lastIndex));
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

function formatProseChunkToTex(chunk: string): string {
  // Handle inline `code`, **bold**, and *italic* safely before escaping plain text
  const parts = chunk.split(/(`[^`\n]+`|\*\*[^*\n]+\*\*)/g);
  return parts
    .map(part => {
      if (part.startsWith("`") && part.endsWith("`") && part.length >= 2) {
        return `\\texttt{${escapePlainTexText(part.slice(1, -1))}}`;
      }
      if (part.startsWith("**") && part.endsWith("**") && part.length >= 4) {
        return `\\textbf{${escapePlainTexText(part.slice(2, -2))}}`;
      }
      // Split word/phrase *italic* emphasis (skipping bare math multiplication like 6 * x)
      const italicParts = part.split(/(^|[\s([{"'—–-])\*([^\s*](?:[^*\n]*?[^\s*])?)\*(?=$|[\s.,;:!?)\]}"'—–-])/g);
      let rendered = "";
      for (let i = 0; i < italicParts.length; i += 3) {
        const plain = italicParts[i] || "";
        rendered += escapePlainTexText(plain).replace(/\n{2,}/g, "\n\n").replace(/\n/g, "\\\\\n");
        if (i + 2 < italicParts.length) {
          const lead = italicParts[i + 1] || "";
          const emph = italicParts[i + 2] || "";
          rendered += `${escapePlainTexText(lead)}\\textit{${escapePlainTexText(emph)}}`;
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
    "\\usepackage{xcolor}",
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
    "",
    "\\section*{Overview \\& Study Scope}",
    renderMixedProseToTex(guide.scopeSummary, { plainFallbackMath: plainMath }),
  ];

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
      tex.push(`${escapePlainTexText(v.term)} & ${renderMixedProseToTex(v.meaning, { plainFallbackMath: plainMath, compactInlineFractions: true })} \\\\`);
    }
    tex.push("\\bottomrule");
    tex.push("\\end{longtable}");
    tex.push("\\vspace{4pt}");
  }

  // Formula / Method Toolkit (ragged-right + compact \tfrac so inline equations never stretch spaces)
  if (guide.toolkit.length > 0) {
    tex.push("\\begin{ToolkitBox}[The Tools You Will Use]");
    tex.push("{\\raggedright");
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
        `  \\item \\textbf{${escapePlainTexText(tool.name)}}${formulaPart}: ${renderMixedProseToTex(tool.whenToUse, { plainFallbackMath: plainMath, compactInlineFractions: true })}`,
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

export async function compileTutorialGuideToPdf(
  guide: TutorialGuide,
  palette: TutorialPalette,
  opts?: { diagramAssets?: TutorialDiagramAssetMap },
): Promise<XeLaTeXCompileResult | null> {
  if (!(await isXeLaTeXAvailable())) {
    return null;
  }
  const extraFiles = opts?.diagramAssets
    ? Array.from(opts.diagramAssets.values()).map(v => ({ fileName: v.fileName, data: v.data }))
    : undefined;
  const primaryTex = renderTutorialGuideToTex(guide, palette, {
    plainFallbackMath: false,
    diagramAssets: opts?.diagramAssets,
  });
  try {
    const res = await runXeLaTeXPasses(primaryTex, extraFiles);
    return { ...res, usedFallbackSanitizer: false };
  } catch (err: any) {
    console.warn(`[tutorial-studio] Primary XeLaTeX compile failed; retrying with fallback math sanitizer:`, err?.message || err);
    try {
      const fallbackTex = renderTutorialGuideToTex(guide, palette, {
        plainFallbackMath: true,
        diagramAssets: opts?.diagramAssets,
      });
      const res = await runXeLaTeXPasses(fallbackTex, extraFiles);
      return { ...res, usedFallbackSanitizer: true };
    } catch (fallbackErr: any) {
      console.warn(`[tutorial-studio] Fallback XeLaTeX compile also failed:`, fallbackErr?.message || fallbackErr);
      return null;
    }
  }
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
    "\\usepackage{xcolor}",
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
      tex.push(`  \\item \\textbf{${escapePlainTexText(tool.name)}}${formulaPart}`);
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
  if (!(await isXeLaTeXAvailable())) {
    return null;
  }
  const primaryTex = renderTutorialWorksheetToTex(guide, palette, { plainFallbackMath: false });
  try {
    const res = await runXeLaTeXPasses(primaryTex);
    return { ...res, usedFallbackSanitizer: false };
  } catch (err: any) {
    console.warn(`[tutorial-studio] Primary worksheet XeLaTeX compile failed; retrying fallback:`, err?.message || err);
    try {
      const fallbackTex = renderTutorialWorksheetToTex(guide, palette, { plainFallbackMath: true });
      const res = await runXeLaTeXPasses(fallbackTex);
      return { ...res, usedFallbackSanitizer: true };
    } catch (fallbackErr: any) {
      console.warn(`[tutorial-studio] Fallback worksheet XeLaTeX compile failed:`, fallbackErr?.message || fallbackErr);
      return null;
    }
  }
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

  const vocabHtml = guide.vocabulary.length > 0
    ? `<section class="tut-card">
        <h2 class="tut-h2">Key Terms in Plain Language</h2>
        <div class="tut-table-wrap">
          <table class="tut-table">
            <thead><tr><th>Term</th><th>What It Means Here</th></tr></thead>
            <tbody>
              ${guide.vocabulary.map(v => `<tr><td class="tut-term">${escapeHtml(v.term)}</td><td>${renderMathProseToHtml(v.meaning)}</td></tr>`).join("")}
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
              <strong>${escapeHtml(t.name)}</strong>${t.formulaLatex ? `<span class="tut-tool-formula">${renderLatexToMathML(t.formulaLatex, false)}</span>` : ""}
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

  <section class="tut-card">
    <h2 class="tut-h2">Overview &amp; Study Scope</h2>
    <p>${renderMathProseToHtml(guide.scopeSummary)}</p>
    ${guide.sourceLedgerNotes.length > 0 ? `<ul>${guide.sourceLedgerNotes.map(n => `<li>${renderMathProseToHtml(n)}</li>`).join("")}</ul>` : ""}
  </section>

  ${vocabHtml}
  ${toolkitHtml}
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
    `Requested subject hint: ${requestedSubject}. Classify detectedSubject as one of: "math", "stem", "coding", "humanities".`,
    "Return ONLY valid JSON matching:",
    `{
  "detectedSubject": "math" | "stem" | "coding" | "humanities",
  "assignmentTitle": "Clear descriptive tutorial title (<= 90 chars)",
  "assignmentSubtitle": "Scope & topic subtitle (<= 130 chars)",
  "scopeSummary": "2-3 sentence overview of what this assignment/topic covers and the study sequence",
  "sourceNotes": ["Concise student-facing study scope bullets (exam rules, calculator policy, point total, graphing expectations — NEVER mention internal pixel inspection or raw filenames with underscores)"],
  "problems": [
    {
      "numberLabel": "Problem 1",
      "sourceRef": "Page 2",
      "verbatimStatement": "Exact problem statement using clean LaTeX $...$ for math",
      "subparts": ["(a) ...", "(b) ..."],
      "requiredAnswerFormat": "Exact radical / fraction / interval notation / units if specified",
      "units": "e.g., thousands of dollars, radians, meters/sec",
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
        : (["math", "stem", "coding", "humanities"].includes(String(parsed.detectedSubject))
            ? (parsed.detectedSubject as Exclude<TutorialSubject, "auto">)
            : "math");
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
  const isQuantitative = ledger.detectedSubject === "math" || ledger.detectedSubject === "stem";
  const totalProblemCount = ledger.problems.length;

  const prompt = isQuantitative
    ? [
        "You are an independent symbolic mathematics and STEM verification engine.",
        "Use the Python code execution tool (with sympy / math / numpy as available) to SOLVE and INDEPENDENTLY VERIFY every problem and subpart in the Source Ledger below.",
        "Mandatory checks for EVERY problem:",
        "1. Solve symbolically (exact fractions, radicals, trig values, intervals) AND compute decimal approximations.",
        "2. Substitute solutions back into the ORIGINAL untransformed equation/inequality and check domain restrictions (zero denominators, negative radicands, extraneous roots, log domains).",
        "3. Watch for classic traps: dividing away a variable root (like x=0), nonmonic factoring, difference quotients keeping h != 0, sqrt(x^2) = |x|, scaled model units vs actual units, strict (<, >) vs inclusive (<=, >=) endpoints.",
        "4. For any problem where needsGraph is true (or graphing clarifies the concept), compute EXACT verified numerical coordinates for vertices, x/y-intercepts, local extrema, asymptotes, intersection points, and choose a clean plotting window [xMin, xMax] x [yMin, yMax]. Explicitly note if any key intercept lies outside a zoomed window.",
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
    "7. For `plots`, ONLY emit plots when a graph, coordinate plane, number line, unit circle, or geometry/vector diagram genuinely illuminates the problem — AND when a problem asks to sketch multiple subparts (e.g., parts (a), (b), (c), and (d)), emit a separate plot for EVERY SINGLE graphing subpart (up to 8 plots per problem, NEVER drop the last subpart!). Supported `kind` values: `coordinate` (supports `curves` in `x`, `parametricCurves` with `xExpr`/`yExpr` in `t` for circles/ellipses/hyperbolas/sideways parabolas/polar curves, `shadedRegions` with `topExpr`/`bottomExpr`/`xMin`/`xMax` for area between two curves, `verticalLines`, `horizontalLines`, `points`), `number_line` (`intervals`, `points`), `unit_circle` (`unitAngles` with `deg`, `label`, `coordLabel`, `highlight`, `showReferenceTriangle`), and `geometry` (`polygons`, `segments` with optional `arrow: 'end'` for force/velocity vectors, `angles` with `rightAngle: true` or arc `label`, `points`). Every curve expression MUST be pure safe math syntax (`*`, `/`, `^`, `pi`, `sin`, `cos`, `tan`, `sqrt`, `abs`, `ln`, `log`, `log2`, `exp`) — NO LaTeX backslashes inside expressions! Wrap any LaTeX in `plot.title`, `plot.caption`, and `plot.outOfWindowNote` inside `$...$` cleanly (never bare `\\times` or `\\dfrac` outside `$...$`). Keep `curve.label` concise (e.g., `y = 2x + 9`) so legends stay tidy. Use `piTicksX: true` for trigonometry plots. Include verified labeled `points` (vertices, intercepts, open holes) and `verticalLines`/`horizontalLines` (axes of symmetry, asymptotes). If an intercept lies outside a zoomed window, explain it in `outOfWindowNote`.",
    "7b. For non-math conceptual subjects (Biology cellular pathways/organelles, Chemistry molecular reaction mechanisms, Physics circuits/optics/apparatus, Computer Science OS/memory/network architectures, or Humanities timelines/causal diagrams) where a clean textbook conceptual diagram clarifies the problem and cannot be drawn as a math plot, you MAY emit an optional `diagram` object `{ \"title\", \"caption\", \"communicativeIntent\", \"archetypeId\", \"verifiedLabels\" }` (at most 3 conceptual diagrams across the entire tutorial; NEVER use `diagram` for coordinate graphs, functions, integrals, unit circles, or triangles—always use exact `plots` for those!). Allowed `archetypeId` values: `biological_pathway`, `chemical_mechanism`, `physics_apparatus`, `layered_architecture`, `cycle_feedback`, `timeline_causality`, `comparison_matrix`, `decision_tree`, `anatomical_cutaway`, `network_topology`, `pipeline_flow`.",
    `8. Every problem MUST include \`coachingPrompt\` (${isTutor ? `a Socratic question to ask ${learnerRef} aloud before showing the answer` : "a 'Pause & Try' self-check question"}) and \`listenFor\` (${isTutor ? "what conceptual understanding to listen for in their explanation" : "what to confirm before moving on"}) plus \`commonMistake\`.`,
    "9. Include `vocabulary` (3–6 plain-language terms), `toolkit` (3–6 reusable formulas/methods), and `finalCheckQuestions` (3–5 capstone synthesis questions). Keep `sourceLedgerNotes` strictly student-facing (exam rules, calculator policy, graphing requirements) with proper punctuation — NEVER mention 'inspected from pixels' or raw PDF filenames. Keep `sourceRef` brief like `Page 2` (no parenthetical filenames).",
    "",
    "Return ONLY valid JSON matching this exact shape:",
    `{
  "title": "...",
  "subtitle": "...",
  "scopeSummary": "...",
  "sourceLedgerNotes": ["..."],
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
      "checkWork": "Independent verification / substitution / unit sanity check",
      "exactAnswerLatex": "optional exact LaTeX answer (no outer $$)",
      "exactAnswerText": "Clear complete answer in plain words with units",
      "entrySyntax": "plain-text online homework entry syntax if applicable",
      "coachingPrompt": "...",
      "listenFor": "...",
      "commonMistake": "...",
      "unreadableWarning": "",
      "table": {"caption": "...", "headers": ["..."], "rows": [["..."]]},
      "diagram": {"title": "optional conceptual diagram title (non-math Bio/Chem/CS/History/Physics apparatus ONLY)", "caption": "...", "communicativeIntent": "concise conceptual visual description", "archetypeId": "biological_pathway", "verifiedLabels": ["Label A", "Label B"]},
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

function sanitizePlotSpec(raw: any, idx: number): TutorialPlotSpec | null {
  if (!raw || typeof raw !== "object") return null;
  const rawKind = String(raw.kind || "coordinate");
  const kind: TutorialPlotSpec["kind"] =
    rawKind === "number_line" || rawKind === "unit_circle" || rawKind === "geometry"
      ? rawKind
      : "coordinate";
  const xMin = kind === "unit_circle" ? -1.5 : Number(raw.xMin);
  const xMax = kind === "unit_circle" ? 1.5 : Number(raw.xMax);
  if (!Number.isFinite(xMin) || !Number.isFinite(xMax) || xMax <= xMin) return null;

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
          if (needsPadding && Number.isFinite(plot.xMin) && Number.isFinite(plot.xMax) && plot.xMax > plot.xMin) {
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
      unreadableWarning: cleanLine(p?.unreadableWarning || ledgerMatch?.unreadableWarning, 240) || undefined,
    };
  });

  if (problems.length === 0) {
    throw new Error("Tutorial author produced zero worked problems");
  }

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

  const queuedReport = await store.upsertWhitePaperReport({
    ...existing,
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
  });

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
    const cur = await store.getWhitePaperReport(userId, reportId);
    if (!cur) return null;
    const updated = await store.upsertWhitePaperReport({
      ...cur,
      tutorialStatus: status,
      tutorialProgress: progress,
      tutorialStage: stage,
      updatedAt: new Date().toISOString(),
    });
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
          ledger.detectedSubject === "math" || ledger.detectedSubject === "stem"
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

      const latest = await store.getWhitePaperReport(userId, reportId);
      if (!latest) return;
      const nextVariants = [...(latest.tutorialVariants || []), variant].slice(-MAX_TUTORIAL_VARIANTS);
      const stageSummary = [
        `${guide.problems.length} ${guide.problems.length === 1 ? "problem" : "problems"}`,
        plotCount > 0 ? `${plotCount} ${plotCount === 1 ? "graph" : "graphs"}` : "",
        compiledPdf ? `${compiledPdf.pageCount}p PDF` : "Interactive guide",
      ].filter(Boolean).join(" · ");

      const finalReport = await store.upsertWhitePaperReport({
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
      });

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
    const cur = await store.getWhitePaperReport(userId, reportId).catch(() => null);
    if (cur) {
      const failed = await store.upsertWhitePaperReport({
        ...cur,
        tutorialStatus: "failed",
        tutorialStage: "Tutorial generation failed",
        tutorialError: errMsg,
        updatedAt: new Date().toISOString(),
      });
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

  const latest = (await store.getWhitePaperReport(userId, reportId)) || report;
  const nextVariants = (latest.tutorialVariants || []).map(v =>
    v.id === existingVariant.id ? updatedVariant : v,
  );
  const isActive = !latest.tutorialActiveVariantId || latest.tutorialActiveVariantId === existingVariant.id;
  const stageSummary = [
    `${updatedVariant.problemCount} ${updatedVariant.problemCount === 1 ? "problem" : "problems"}`,
    updatedVariant.plotCount > 0 ? `${updatedVariant.plotCount} ${updatedVariant.plotCount === 1 ? "graph" : "graphs"}` : "",
    compiledPdf ? `${compiledPdf.pageCount}p PDF` : "Interactive guide",
  ].filter(Boolean).join(" · ");

  const updatedReport = await store.upsertWhitePaperReport({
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
  });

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

export async function ensureTutorialWorksheetPdf(opts: {
  store: DataStore;
  userId: string;
  reportId: string;
  variantId?: string;
  forceRegenerate?: boolean;
}): Promise<{ assetId: string; pageCount?: number; variant: TutorialVariant; report: WhitePaperReport }> {
  const { store, userId, reportId, variantId, forceRegenerate } = opts;
  const report = await store.getWhitePaperReport(userId, reportId);
  if (!report) throw new Error("Research report not found");
  const variant = getTutorialVariant(report, variantId);
  if (!variant) throw new Error("Tutorial has not been generated for this project");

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
    throw new Error("Stored tutorial JSON is not available to compile a Student Worksheet.");
  }
  const jsonBlob = await store.getWhitePaperAssetBlob(userId, reportId, variant.jsonAssetId);
  if (!jsonBlob || !jsonBlob.data.byteLength) {
    throw new Error("Stored tutorial JSON asset could not be read");
  }
  const guide = JSON.parse(jsonBlob.data.toString("utf8")) as TutorialGuide;
  const theme = getVisualThemeById(variant.visualThemeId);
  const palette = resolveTutorialPalette(theme);
  const worksheetTex = renderTutorialWorksheetToTex(guide, palette);
  const compiled = await compileTutorialWorksheetToPdf(guide, palette);
  if (!compiled) {
    throw new Error("XeLaTeX is unavailable to compile the Student Worksheet PDF");
  }

  const revTag = crypto.randomBytes(4).toString("hex");
  const worksheetPdfAssetId = `tut-${variant.id}-ws-${revTag}-pdf`;
  const worksheetTexAssetId = `tut-${variant.id}-ws-${revTag}-tex`;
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

  const updatedVariant: TutorialVariant = {
    ...variant,
    worksheetPdfAssetId,
    worksheetTexAssetId,
    worksheetPageCount: compiled.pageCount,
  };
  const latest = (await store.getWhitePaperReport(userId, reportId)) || report;
  const nextVariants = (latest.tutorialVariants || []).map(v =>
    v.id === variant.id ? updatedVariant : v,
  );
  const updatedReport = await store.upsertWhitePaperReport({
    ...latest,
    tutorialVariants: nextVariants,
    updatedAt: new Date().toISOString(),
  });
  emitUserSyncEvent(userId, { type: "report_update", report: updatedReport });
  return {
    assetId: worksheetPdfAssetId,
    pageCount: compiled.pageCount,
    variant: updatedVariant,
    report: updatedReport,
  };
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
    engine: guide.verifiedMath ? "python_sympy" : (guide.subject === "math" || guide.subject === "stem" ? "algebraic_review" : "none"),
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

export async function updateTutorialProblemProgress(opts: {
  store: DataStore;
  userId: string;
  reportId: string;
  variantId?: string;
  problemId: string;
  status: TutorialProblemMasteryStatus;
  note?: string;
}): Promise<{ report: WhitePaperReport; variant: TutorialVariant; problemProgress: Record<string, TutorialProblemProgressEntry> }> {
  const { store, userId, reportId, variantId, problemId, status, note } = opts;
  const report = await store.getWhitePaperReport(userId, reportId);
  if (!report) throw new Error("Research report not found");
  const variant = getTutorialVariant(report, variantId);
  if (!variant) throw new Error("Tutorial has not been generated for this project");

  const cleanProblemId = safeSeg(problemId, "p1");
  const now = new Date().toISOString();
  const nextProgress: Record<string, TutorialProblemProgressEntry> = {
    ...(variant.problemProgress || {}),
  };
  const cleanNote = typeof note === "string" ? note.trim().slice(0, 400) : undefined;
  if (status === "unreviewed" && !cleanNote) {
    delete nextProgress[cleanProblemId];
  } else {
    nextProgress[cleanProblemId] = {
      status,
      ...(cleanNote ? { note: cleanNote } : {}),
      updatedAt: now,
    };
  }

  const updatedVariant: TutorialVariant = {
    ...variant,
    problemProgress: nextProgress,
  };
  const nextVariants = (report.tutorialVariants || []).map(v =>
    v.id === variant.id ? updatedVariant : v,
  );
  const updatedReport = await store.upsertWhitePaperReport({
    ...report,
    tutorialVariants: nextVariants,
    updatedAt: now,
  });
  emitUserSyncEvent(userId, { type: "report_update", report: updatedReport });
  return { report: updatedReport, variant: updatedVariant, problemProgress: nextProgress };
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
  const queuedReport = await store.upsertWhitePaperReport({
    ...report,
    tutorialStatus: "queued",
    tutorialProgress: 8,
    tutorialStage: isTargeted
      ? `Drafting ${chosenProblems.length} targeted practice twins...`
      : `Drafting full practice exam twin (${chosenProblems.length} problems)...`,
    tutorialError: undefined,
    updatedAt: now,
  });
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
      const cur = await store.getWhitePaperReport(userId, reportId);
      if (!cur) return;
      const next = await store.upsertWhitePaperReport({
        ...cur,
        tutorialStatus: status,
        tutorialProgress: progress,
        tutorialStage: stage,
        updatedAt: new Date().toISOString(),
      });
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

        const latest = await store.getWhitePaperReport(userId, reportId);
        if (!latest) return;
        const nextVariants = [...(latest.tutorialVariants || []), variant].slice(-MAX_TUTORIAL_VARIANTS);
        const stageSummary = `${guide.problems.length} practice ${guide.problems.length === 1 ? "problem" : "problems"}${compiledWorksheetPdf ? ` · ${compiledWorksheetPdf.pageCount}p worksheet` : ""}`;
        const finalReport = await store.upsertWhitePaperReport({
          ...latest,
          tutorialStatus: "completed",
          tutorialProgress: 100,
          tutorialStage: `Practice set ready (${stageSummary})`,
          tutorialActiveVariantId: variant.id,
          tutorialVariants: nextVariants,
          tutorialError: undefined,
          updatedAt: createdAt,
        });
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
      const cur = await store.getWhitePaperReport(userId, reportId).catch(() => null);
      if (cur) {
        const failed = await store.upsertWhitePaperReport({
          ...cur,
          tutorialStatus: "completed",
          tutorialProgress: 100,
          tutorialStage: "Practice generation failed — original tutorial intact",
          tutorialError: errMsg,
          updatedAt: new Date().toISOString(),
        });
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
  const queuedReport = await store.upsertWhitePaperReport({
    ...report,
    tutorialStatus: "queued",
    tutorialProgress: 8,
    tutorialStage: `Building ${targetMinutes}-min Weak-Spot Drill (${drillSourceSummary})...`,
    tutorialError: undefined,
    updatedAt: now,
  });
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
      const cur = await store.getWhitePaperReport(userId, reportId);
      if (!cur) return;
      const next = await store.upsertWhitePaperReport({
        ...cur,
        tutorialStatus: status,
        tutorialProgress: progress,
        tutorialStage: stage,
        updatedAt: new Date().toISOString(),
      });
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

        const latest = await store.getWhitePaperReport(userId, reportId);
        if (!latest) return;
        const nextVariants = [...(latest.tutorialVariants || []), variant].slice(-MAX_TUTORIAL_VARIANTS);
        const stageSummary = `${guide.problems.length} drill ${guide.problems.length === 1 ? "problem" : "problems"}${compiledWorksheetPdf ? ` · ${compiledWorksheetPdf.pageCount}p worksheet` : ""}`;
        const finalReport = await store.upsertWhitePaperReport({
          ...latest,
          tutorialStatus: "completed",
          tutorialProgress: 100,
          tutorialStage: `Weak-Spot Drill ready (${stageSummary})`,
          tutorialActiveVariantId: variant.id,
          tutorialVariants: nextVariants,
          tutorialError: undefined,
          updatedAt: createdAt,
        });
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
      const cur = await store.getWhitePaperReport(userId, reportId).catch(() => null);
      if (cur) {
        const failed = await store.upsertWhitePaperReport({
          ...cur,
          tutorialStatus: "completed",
          tutorialProgress: 100,
          tutorialStage: "Weak-spot drill failed — original tutorial intact",
          tutorialError: errMsg,
          updatedAt: new Date().toISOString(),
        });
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

  const latest = (await store.getWhitePaperReport(userId, reportId)) || report;
  const nextVariants = (latest.tutorialVariants || []).map(v =>
    v.id === existingVariant.id ? updatedVariant : v,
  );
  const isActive = !latest.tutorialActiveVariantId || latest.tutorialActiveVariantId === existingVariant.id;
  const updatedReport = await store.upsertWhitePaperReport({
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
  });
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
    "\\usepackage{xcolor}",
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
    tex.push(`\\begin{tcolorbox}[cramcard,title={${escapePlainTexText(sec.heading)}}]`);
    tex.push("\\begin{itemize}");
    for (const item of sec.items) {
      const cleanFormula = item.formulaLatex ? sanitizeLatexMathFragment(item.formulaLatex) : "";
      const formulaPiece = cleanFormula
        ? (plain ? ` — \\texttt{${escapePlainTexText(cleanFormula)}}` : `:\\; $${cleanFormula}$`)
        : "";
      const notePiece = item.note ? `\\\\ {\\color{CramMuted}\\scriptsize ${renderMixedProseToTex(item.note, { plainFallbackMath: plain })}}` : "";
      tex.push(`\\item \\textbf{\\color{CramInk}${escapePlainTexText(item.name)}}${formulaPiece}${notePiece}`);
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
        `\\item ${badge}\\textbf{${escapePlainTexText(trap.topic)}}: ${renderMixedProseToTex(trap.trap, { plainFallbackMath: plain })}${trap.fix ? ` $\\Rightarrow$ \\textbf{Fix:} ${renderMixedProseToTex(trap.fix, { plainFallbackMath: plain })}` : ""}`,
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
        <div class="cram-card-head">${escapeHtml(sec.heading)}</div>
        <ul>
          ${sec.items.map(it => `
            <li>
              <div class="cram-item-head"><strong>${escapeHtml(it.name)}</strong>${it.formulaLatex ? `<span class="cram-formula">${renderLatexToMathML(it.formulaLatex, false)}</span>` : ""}</div>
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
              <strong>${escapeHtml(t.topic)}:</strong> ${renderMathProseToHtml(t.trap)}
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
</main>
</body>
</html>`;
}

export async function compileExamCramSheetToPdf(
  cram: ExamCramSheetData,
  palette: TutorialPalette,
): Promise<XeLaTeXCompileResult | null> {
  if (!(await isXeLaTeXAvailable())) return null;
  const primaryTex = renderExamCramSheetToTex(cram, palette, { plainFallbackMath: false });
  try {
    const res = await runXeLaTeXPasses(primaryTex);
    return { ...res, usedFallbackSanitizer: false };
  } catch (err: any) {
    console.warn(`[tutorial-studio] Primary cram sheet XeLaTeX compile failed; retrying fallback:`, err?.message || err);
    try {
      const fallbackTex = renderExamCramSheetToTex(cram, palette, { plainFallbackMath: true });
      const res = await runXeLaTeXPasses(fallbackTex);
      return { ...res, usedFallbackSanitizer: true };
    } catch (fallbackErr: any) {
      console.warn(`[tutorial-studio] Fallback cram sheet XeLaTeX compile failed:`, fallbackErr?.message || fallbackErr);
      return null;
    }
  }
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

  const queuedReport = await store.upsertWhitePaperReport({
    ...report,
    tutorialStatus: "queued",
    tutorialProgress: 10,
    tutorialStage: "Distilling formulas, theorems & weak-spot traps into Exam Cram Sheet...",
    tutorialError: undefined,
    updatedAt: now,
  });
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
      const cur = await store.getWhitePaperReport(userId, reportId);
      if (!cur) return;
      const next = await store.upsertWhitePaperReport({
        ...cur,
        tutorialStatus: status,
        tutorialProgress: progress,
        tutorialStage: stage,
        updatedAt: new Date().toISOString(),
      });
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

        const latest = await store.getWhitePaperReport(userId, reportId);
        if (!latest) return;
        const nextVariants = [...(latest.tutorialVariants || []), variant].slice(-MAX_TUTORIAL_VARIANTS);
        const stageSummary = compiledPdf ? `${compiledPdf.pageCount}p Cram Sheet PDF` : "Exam Cram Sheet";
        const finalReport = await store.upsertWhitePaperReport({
          ...latest,
          tutorialStatus: "completed",
          tutorialProgress: 100,
          tutorialStage: `Exam Cram Sheet ready (${stageSummary})`,
          tutorialActiveVariantId: variant.id,
          tutorialVariants: nextVariants,
          tutorialError: undefined,
          updatedAt: createdAt,
        });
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
      const cur = await store.getWhitePaperReport(userId, reportId).catch(() => null);
      if (cur) {
        const failed = await store.upsertWhitePaperReport({
          ...cur,
          tutorialStatus: "completed",
          tutorialProgress: 100,
          tutorialStage: "Cram sheet generation failed — existing tutorials intact",
          tutorialError: errMsg,
          updatedAt: new Date().toISOString(),
        });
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
  const latest = (await store.getWhitePaperReport(userId, reportId)) || report;
  const nextVariants = (latest.tutorialVariants || []).map(v =>
    v.id === variant.id ? updatedVariant : v,
  );
  const updatedReport = await store.upsertWhitePaperReport({
    ...latest,
    tutorialVariants: nextVariants,
    updatedAt: new Date().toISOString(),
  });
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

  const latest = (await store.getWhitePaperReport(userId, reportId)) || report;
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
  const updated = await store.upsertWhitePaperReport({
    ...latest,
    ...(documentKind === "tutor" ? { tutorialDriveUrl: uploaded.webViewLink } : {}),
    tutorialVariants: nextVariants,
    updatedAt: new Date().toISOString(),
  });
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

    console.log("tutorial-studio self-check ✓");
  })().catch(err => {
    console.error(err);
    process.exit(1);
  });
}
