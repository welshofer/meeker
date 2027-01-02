// Meeker Study Deck Studio — Spaced-Repetition Flashcard & Active-Recall Quiz Engine.
//
// Core Capabilities:
//   1. College-exam-tuned SM-2 spaced-repetition scheduler (Again/Hard/Good/Easy with 10m lapse
//      re-queue, 12h/1d/3d/4d initial steps, 180-day interval cap, and live due/mastery stats).
//   2. Grounded AI Deck Authoring via Gemini structured JSON (`ThinkingLevel.MEDIUM`), pulling
//      from attached course userSources, existing Tutorial Studio JSON guides (formulas, vocab,
//      common mistakes, worked problems), and white paper content — tailored for Chemistry (\ce{}),
//      Mathematics, Emergency Care (AHA/Red Cross protocols), Film & Media, and general courses.
//   3. Server-side MathML Core + mhchem (\ce{...}) pre-rendering into a responsive, mobile-first
//      interactive Student Study Portal HTML5 deck with strict XSS hygiene, CSP-nonce support,
//      interactive multiple-choice feedback, cloze blank reveals, and optional Tutor Sync.
//   4. Course-wide live due-card aggregation across all reports for study dashboards & briefings.
//
// Self-check: tsx src/services/study-deck-studio.ts
import assert from "node:assert/strict";
import crypto from "node:crypto";
import { fileURLToPath } from "node:url";
import { ThinkingLevel } from "@google/genai";
import type {
  ActionItemRecord,
  StudyCardItem,
  StudyCardKind,
  StudyCardProgress,
  StudyCardRating,
  StudyDeckVariant,
  StudyOcclusionMask,
  TutorialSubject,
  WhitePaperReport,
  WhitePaperStudyDeckStatus,
} from "../types";
import { InMemoryStore, type DataStore } from "./firebase";
import { createGenAIClient, WHITEPAPER_FAST_MODEL } from "./whitepaper";
import {
  normalizeVisualThemeId,
  resolveVisualTheme,
  type VisualThemeDefinition,
} from "./visual-themes";
import { normalizeReportStyle } from "./report-html";
import { renderLatexToMathML, renderMathProseToHtml } from "./tutorial-math";
import { getTutorialVariant, type TutorialGuide } from "./tutorial-studio";
import { emitUserSyncEvent, subscribeToUserSyncEvents, type UserSyncEvent } from "./sync-events";
import { cleanJsonString, safeSeg } from "../utils/server-utils";
import { withRetry } from "../utils/resilience";
import { buildZipArchive } from "./zip-builder";

export const STUDY_DECK_AUTHOR_MODEL =
  process.env.GEMINI_WHITEPAPER_AUTHOR_MODEL ||
  process.env.GEMINI_MODEL ||
  "gemini-4-hydrogen";

const MAX_STUDY_DECK_VARIANTS = 8;
const DEFAULT_CARD_COUNT = 18;
const MIN_CARD_COUNT = 6;
const MAX_CARD_COUNT = 40;
const MAX_INTERVAL_DAYS = 180;
const DAY_MS = 24 * 60 * 60 * 1000;
const TEN_MINUTES_MS = 10 * 60 * 1000;

const VALID_CARD_KINDS = new Set<StudyCardKind>([
  "qa",
  "cloze",
  "formula",
  "scenario",
  "multiple_choice",
  "occlusion",
]);

const VALID_CARD_RATINGS = new Set<StudyCardRating>(["again", "hard", "good", "easy"]);

const activeStudyDeckJobs = new Map<string, Promise<StudyDeckVariant>>();

// ---- 1. SM-2 Spaced Repetition Scheduler -----------------------------------

function round2(n: number): number {
  return Math.round(n * 100) / 100;
}

export function createInitialCardProgress(now: Date = new Date()): StudyCardProgress {
  const safeNow = Number.isFinite(now.getTime()) ? now : new Date();
  return {
    easeFactor: 2.5,
    intervalDays: 0,
    repetitions: 0,
    lapses: 0,
    dueAt: safeNow.toISOString(),
  };
}

export function computeSm2Schedule(
  prev: StudyCardProgress | undefined,
  rating: StudyCardRating,
  now: Date = new Date(),
  targetExamDate?: string,
): StudyCardProgress {
  const safeNow = Number.isFinite(now.getTime()) ? now : new Date();
  const nowMs = safeNow.getTime();
  const nowIso = safeNow.toISOString();
  const base = prev ?? createInitialCardProgress(safeNow);

  const prevEf = Number.isFinite(base.easeFactor)
    ? Math.max(1.3, Math.min(3.0, base.easeFactor))
    : 2.5;
  const prevReps = Number.isFinite(base.repetitions) ? Math.max(0, Math.floor(base.repetitions)) : 0;
  const prevLapses = Number.isFinite(base.lapses) ? Math.max(0, Math.floor(base.lapses)) : 0;
  const prevInterval = Number.isFinite(base.intervalDays) ? Math.max(0, base.intervalDays) : 0;

  let easeFactor = prevEf;
  let intervalDays = prevInterval;
  let repetitions = prevReps;
  let lapses = prevLapses;
  let dueAtMs = nowMs;

  switch (rating) {
    case "again": {
      repetitions = 0;
      lapses = prevLapses + 1;
      intervalDays = 0;
      easeFactor = round2(Math.max(1.3, prevEf - 0.2));
      dueAtMs = nowMs + TEN_MINUTES_MS;
      break;
    }
    case "hard": {
      if (prevReps === 0) {
        intervalDays = 0.5;
      } else {
        intervalDays = Math.max(1, Math.round(prevInterval * 1.2));
      }
      repetitions = prevReps + 1;
      easeFactor = round2(Math.max(1.3, prevEf - 0.15));
      intervalDays = Math.min(MAX_INTERVAL_DAYS, intervalDays);
      dueAtMs = nowMs + Math.round(intervalDays * DAY_MS);
      break;
    }
    case "good": {
      if (prevReps === 0) {
        intervalDays = 1;
      } else if (prevReps === 1) {
        intervalDays = 3;
      } else {
        intervalDays = Math.max(1, Math.round(Math.max(1, prevInterval) * prevEf));
      }
      repetitions = prevReps + 1;
      easeFactor = round2(prevEf);
      intervalDays = Math.min(MAX_INTERVAL_DAYS, intervalDays);
      dueAtMs = nowMs + Math.round(intervalDays * DAY_MS);
      break;
    }
    case "easy": {
      if (prevReps === 0) {
        intervalDays = 4;
      } else {
        intervalDays = Math.round(Math.max(4, Math.max(1, prevInterval) * prevEf * 1.3));
      }
      repetitions = prevReps + 1;
      easeFactor = round2(Math.min(3.0, prevEf + 0.15));
      intervalDays = Math.min(MAX_INTERVAL_DAYS, intervalDays);
      dueAtMs = nowMs + Math.round(intervalDays * DAY_MS);
      break;
    }
  }

  // Exam-date-aware SM-2 interval compression: ensure positive-rated cards return before the exam
  if (rating !== "again" && targetExamDate) {
    const examMs = Date.parse(targetExamDate);
    if (Number.isFinite(examMs) && examMs > nowMs) {
      const daysUntilExam = (examMs - nowMs) / DAY_MS;
      if (daysUntilExam <= 30) {
        const capDays = daysUntilExam <= 1.25
          ? 0.5
          : Math.max(0.5, Math.round(daysUntilExam * 0.65 * 2) / 2);
        if (intervalDays > capDays) {
          intervalDays = capDays;
          dueAtMs = nowMs + Math.round(intervalDays * DAY_MS);
        }
      }
    }
  }

  return {
    easeFactor,
    intervalDays,
    repetitions,
    lapses,
    dueAt: new Date(dueAtMs).toISOString(),
    lastReviewedAt: nowIso,
    lastRating: rating,
  };
}

export function formatSm2IntervalLabel(intervalDays: number, isAgain = false): string {
  if (isAgain || intervalDays <= 0) return "10m";
  if (intervalDays < 1) {
    const hours = Math.max(1, Math.round(intervalDays * 24));
    return `${hours}h`;
  }
  if (intervalDays < 14) {
    return `${Math.round(intervalDays)}d`;
  }
  if (intervalDays < 60) {
    const weeks = Math.round(intervalDays / 7);
    return `${weeks}w`;
  }
  const months = Math.round(intervalDays / 30);
  return `${months}mo`;
}

export function computeDeckStats(
  cards: StudyCardItem[],
  now: Date = new Date(),
): { cardCount: number; dueCount: number; masteredCount: number } {
  const safeNowMs = Number.isFinite(now.getTime()) ? now.getTime() : Date.now();
  let dueCount = 0;
  let masteredCount = 0;

  for (const card of cards) {
    const prog = card.progress;
    const dueMs = prog?.dueAt ? Date.parse(prog.dueAt) : NaN;
    if (!Number.isFinite(dueMs) || dueMs <= safeNowMs) {
      dueCount += 1;
    }
    if (prog && prog.repetitions >= 2 && prog.intervalDays >= 3) {
      masteredCount += 1;
    }
  }

  return {
    cardCount: cards.length,
    dueCount,
    masteredCount,
  };
}

// ---- 2. Subject Normalization, Escaping & Chemistry MathML Helpers ---------

export function normalizeStudySubject(raw?: string | null): TutorialSubject {
  const clean = String(raw || "").trim().toLowerCase();
  if (!clean || clean === "auto") return "auto";
  if (
    clean === "chemistry" ||
    clean === "chem" ||
    clean === "general_chemistry" ||
    clean === "organic_chemistry" ||
    clean === "biochemistry" ||
    clean.includes("chem")
  ) {
    return "chemistry";
  }
  if (
    clean === "emergency_care" ||
    clean === "emergency-care" ||
    clean === "emergency" ||
    clean === "first_aid" ||
    clean === "first-aid" ||
    clean === "cpr" ||
    clean === "bls" ||
    clean === "emt" ||
    clean.includes("cpr") ||
    clean.includes("first aid") ||
    clean.includes("emergency")
  ) {
    return "emergency_care";
  }
  if (
    clean === "film_media" ||
    clean === "film-media" ||
    clean === "film" ||
    clean === "cinema" ||
    clean === "media" ||
    clean === "media_studies" ||
    clean.includes("film") ||
    clean.includes("cinema")
  ) {
    return "film_media";
  }
  if (
    clean === "math" ||
    clean === "mathematics" ||
    clean === "precalculus" ||
    clean === "calculus" ||
    clean === "trigonometry" ||
    clean === "algebra" ||
    clean === "geometry"
  ) {
    return "math";
  }
  if (
    clean === "coding" ||
    clean === "cs" ||
    clean === "computer_science" ||
    clean === "programming" ||
    clean === "software"
  ) {
    return "coding";
  }
  if (
    clean === "stem" ||
    clean === "physics" ||
    clean === "biology" ||
    clean === "engineering" ||
    clean === "statistics" ||
    clean === "economics"
  ) {
    return "stem";
  }
  if (
    clean === "humanities" ||
    clean === "history" ||
    clean === "literature" ||
    clean === "philosophy" ||
    clean === "writing" ||
    clean === "english"
  ) {
    return "humanities";
  }
  return "auto";
}

export function studySubjectDisplayLabel(subject: Exclude<TutorialSubject, "auto">): string {
  switch (subject) {
    case "chemistry":
      return "Chemistry";
    case "math":
      return "Mathematics";
    case "emergency_care":
      return "Emergency Care";
    case "film_media":
      return "Film & Media";
    case "coding":
      return "Computer Science";
    case "stem":
      return "STEM";
    case "humanities":
      return "Humanities";
  }
}

function detectStudySubject(params: {
  explicit?: TutorialSubject;
  report: WhitePaperReport;
  tutorialGuide?: TutorialGuide | null;
  collectionName?: string;
  protocolStandard?: string;
}): Exclude<TutorialSubject, "auto"> {
  const { explicit, report, tutorialGuide, collectionName, protocolStandard } = params;
  if (explicit && explicit !== "auto") return explicit;
  if (protocolStandard && /\b(aha|red cross|bls|acls|emt|cpr|nremt|pals)\b/i.test(protocolStandard)) {
    return "emergency_care";
  }

  const corpus = [
    collectionName || "",
    report.title || "",
    report.subtitle || "",
    report.query || "",
    report.abstract || "",
    (report.userSources || []).map(s => `${s.title} ${s.summary}`).join(" "),
    tutorialGuide ? `${tutorialGuide.title} ${tutorialGuide.scopeSummary}` : "",
    (report.markdown || "").slice(0, 2_500),
  ]
    .join(" ")
    .toLowerCase();

  const scores: Record<Exclude<TutorialSubject, "auto">, number> = {
    emergency_care: 0,
    chemistry: 0,
    film_media: 0,
    math: 0,
    coding: 0,
    stem: 0,
    humanities: 0,
  };

  const bump = (subj: Exclude<TutorialSubject, "auto">, re: RegExp, weight = 1) => {
    const matches = corpus.match(re);
    if (matches) scores[subj] += matches.length * weight;
  };

  bump(
    "emergency_care",
    /\b(cpr|aed|aha|red cross|bls|emt|tourniquet|choking|heimlich|anaphylaxis|epinephrine|epipen|naloxone|narcan|hemorrhage|pulse check|rescue breath|cardiac arrest|first aid|chest compression|stroke|fast exam|airway|shock)\b/g,
    3,
  );
  bump(
    "chemistry",
    /\\ce\{|\b(chemistry|stoichiometry|molarity|molar mass|polyatomic|solubility|vsepr|hybridization|lewis structure|enthalpy|entropy|titration|acid-base|strong acid|strong base|periodic trend|electronegativity|ionization energy|quantum number|electron configuration|ideal gas|avogadro|oxidation|redox|precipitate|alkali|halogen|ion|cation|anion|aqueous|moles?)\b/g,
    3,
  );
  bump(
    "film_media",
    /\b(cinema|cinematography|film|director|mise-en-sc[eè]ne|montage|auteur|tr[uü]mmerfilm|kammerspielfilm|autorenkino|new german cinema|weimar|expressionis[mt]|chiaroscuro|fassbinder|herzog|wenders|fritz lang|murnau|screenplay|shot-reverse-shot|film movement|german film|documentary)\b/g,
    3,
  );
  bump(
    "math",
    /\b(trigonometry|unit circle|law of sines|law of cosines|polar coordinates|vector|polynomial|derivative|integral|logarithm|asymptote|quadratic|precalculus|calculus|matrix|eigenvalue|radian|sin\(|cos\(|tan\(|conic|parabola|hyperbola)\b/g,
    2,
  );
  bump(
    "coding",
    /\b(algorithm|big-o|data structure|recursion|binary tree|sql|typescript|javascript|python|compiler|operating system|mutex|concurrency|http|rest api|hash table|linked list)\b/g,
    2,
  );
  bump(
    "stem",
    /\b(physics|biology|kinematics|thermodynamics|circuit|voltage|mitosis|dna|protein|genetics|statistics|probability|regression|microeconomics|macroeconomics)\b/g,
    1.5,
  );
  bump(
    "humanities",
    /\b(history|literature|philosophy|rhetoric|essay|treaty|revolution|renaissance|poem|novel|ethics|historiography)\b/g,
    1,
  );

  let best: Exclude<TutorialSubject, "auto"> | null = null;
  let bestScore = 0;
  for (const [subj, score] of Object.entries(scores) as Array<[Exclude<TutorialSubject, "auto">, number]>) {
    if (score > bestScore) {
      bestScore = score;
      best = subj;
    }
  }

  if (best && bestScore >= 2) return best;
  if (tutorialGuide?.subject) return tutorialGuide.subject;
  if (report.tutorialSubject && report.tutorialSubject !== "auto") return report.tutorialSubject;
  return best || "humanities";
}

function escapeHtml(raw: string): string {
  return String(raw ?? "")
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&#39;");
}

function safeJsonForHtmlScript(value: unknown): string {
  return JSON.stringify(value)
    .replace(/</g, "\\u003c")
    .replace(/>/g, "\\u003e")
    .replace(/&/g, "\\u0026")
    .replace(/\u2028/g, "\\u2028")
    .replace(/\u2029/g, "\\u2029");
}

function sanitizeEndpointUrl(raw?: string): string | undefined {
  if (!raw) return undefined;
  const trimmed = raw.trim();
  if (!trimmed) return undefined;
  if (trimmed.startsWith("/") && !trimmed.startsWith("//")) return trimmed;
  try {
    const u = new URL(trimmed);
    if (u.protocol === "https:" || u.protocol === "http:") return u.toString();
  } catch {
    return undefined;
  }
  return undefined;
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

/**
 * Converts a single mhchem `\ce{...}` inner expression (e.g. `2 H2(g) + O2(g) -> 2 H2O(l)`,
 * `SO4^{2-}`, `NH4+`, `Ca(OH)2(aq)`, `H2CO3 <=> H+ + HCO3-`) into pure standard LaTeX
 * that compiles cleanly to crisp MathML Core via `renderLatexToMathML`.
 */
export function convertMhchemBodyToLatex(body: string): string {
  const s = String(body || "").trim();
  if (!s) return "";

  let out = "";
  let i = 0;
  let expectCoefficient = true;
  let afterSpeciesAtom = false;

  const readBraced = (start: number): { content: string; next: number } => {
    if (s[start] !== "{") return { content: "", next: start };
    let depth = 0;
    let j = start;
    while (j < s.length) {
      if (s[j] === "{") depth++;
      else if (s[j] === "}") {
        depth--;
        if (depth === 0) {
          return { content: s.slice(start + 1, j), next: j + 1 };
        }
      }
      j++;
    }
    return { content: s.slice(start + 1), next: s.length };
  };

  while (i < s.length) {
    // Whitespace
    if (/\s/.test(s[i])) {
      while (i < s.length && /\s/.test(s[i])) i++;
      out += " ";
      afterSpeciesAtom = false;
      continue;
    }

    // Reaction arrows
    if (s.startsWith("<=>", i)) {
      out += " \\rightleftharpoons ";
      i += 3;
      expectCoefficient = true;
      afterSpeciesAtom = false;
      continue;
    }
    if (s.startsWith("<->", i)) {
      out += " \\leftrightarrow ";
      i += 3;
      expectCoefficient = true;
      afterSpeciesAtom = false;
      continue;
    }
    if (s.startsWith("->", i)) {
      out += " \\rightarrow ";
      i += 2;
      expectCoefficient = true;
      afterSpeciesAtom = false;
      continue;
    }
    if (s.startsWith("<-", i)) {
      out += " \\leftarrow ";
      i += 2;
      expectCoefficient = true;
      afterSpeciesAtom = false;
      continue;
    }

    // Hydrate dot (e.g. CuSO4 . 5H2O or CuSO4*5H2O)
    if (s[i] === "*" || (s[i] === "." && (i === 0 || !/\d/.test(s[i - 1])))) {
      out += " \\cdot ";
      i++;
      expectCoefficient = true;
      afterSpeciesAtom = false;
      continue;
    }

    // Phase states (aq), (s), (l), (g)
    const stateMatch = s.slice(i).match(/^\((aq|s|l|g)\)/);
    if (stateMatch) {
      out += `\\text{(${stateMatch[1]})}`;
      i += stateMatch[0].length;
      expectCoefficient = false;
      afterSpeciesAtom = false;
      continue;
    }

    // Explicit superscript charge or exponent: ^{2-}, ^2-, ^+, ^-
    if (s[i] === "^") {
      if (s[i + 1] === "{") {
        const br = readBraced(i + 1);
        out += `^{${br.content}}`;
        i = br.next;
      } else {
        const m = s.slice(i + 1).match(/^([0-9]*[+-]|[0-9]+)/);
        if (m) {
          out += `^{${m[1]}}`;
          i += 1 + m[1].length;
        } else {
          out += "^";
          i++;
        }
      }
      expectCoefficient = false;
      afterSpeciesAtom = false;
      continue;
    }

    // Explicit subscript _{...} or _2
    if (s[i] === "_") {
      if (s[i + 1] === "{") {
        const br = readBraced(i + 1);
        out += `_{${br.content}}`;
        i = br.next;
      } else if (i + 1 < s.length) {
        out += `_{${s[i + 1]}}`;
        i += 2;
      } else {
        i++;
      }
      expectCoefficient = false;
      afterSpeciesAtom = true;
      continue;
    }

    // Trailing charge +/- directly attached to a species (e.g., NH4+, OH-, H+, Cl-)
    if ((s[i] === "+" || s[i] === "-") && afterSpeciesAtom) {
      const nextCh = s[i + 1] || "";
      if (!nextCh || /[\s,;)(\]]/.test(nextCh)) {
        out += `^{${s[i]}}`;
        i++;
        afterSpeciesAtom = false;
        continue;
      }
    }

    // Standalone reaction operator +
    if (s[i] === "+") {
      out += " + ";
      i++;
      expectCoefficient = true;
      afterSpeciesAtom = false;
      continue;
    }

    // Leading stoichiometric coefficient (e.g., 2 H2O or 2H2O)
    if (expectCoefficient && /[0-9]/.test(s[i])) {
      let j = i;
      while (j < s.length && /[0-9./]/.test(s[j])) j++;
      const coeff = s.slice(i, j);
      i = j;
      while (i < s.length && s[i] === " ") i++;
      out += `${coeff}\\,`;
      expectCoefficient = false;
      afterSpeciesAtom = false;
      continue;
    }

    // Element symbols (upright roman)
    if (/[A-Z]/.test(s[i])) {
      let j = i;
      while (j < s.length && /[A-Za-z]/.test(s[j])) {
        // Group consecutive letters cleanly inside \mathrm{...}
        j++;
      }
      const elemRun = s.slice(i, j);
      out += `\\mathrm{${elemRun}}`;
      i = j;
      expectCoefficient = false;
      afterSpeciesAtom = true;
      continue;
    }

    // Stoichiometric subscript number right after an element or closing delimiter
    if (afterSpeciesAtom && /[0-9]/.test(s[i])) {
      let j = i;
      while (j < s.length && /[0-9]/.test(s[j])) j++;
      const digits = s.slice(i, j);
      out += `_{${digits}}`;
      i = j;
      expectCoefficient = false;
      afterSpeciesAtom = true;
      continue;
    }

    // Parentheses / brackets inside formula, e.g. Ca(OH)2, [Fe(CN)6]^{4-}
    if (s[i] === "(" || s[i] === "[") {
      out += s[i];
      i++;
      expectCoefficient = false;
      afterSpeciesAtom = false;
      continue;
    }
    if (s[i] === ")" || s[i] === "]") {
      out += s[i];
      i++;
      expectCoefficient = false;
      afterSpeciesAtom = true;
      continue;
    }

    // Fallback character
    out += s[i];
    i++;
    expectCoefficient = false;
  }

  return out.replace(/\s+/g, " ").trim();
}

/**
 * Expands every balanced `\ce{...}` occurrence in a LaTeX math string into pure standard LaTeX.
 */
export function expandChemistryInMathLatex(latex: string): string {
  const s = String(latex || "");
  if (!s.includes("\\ce{")) return s;

  let out = "";
  let i = 0;
  while (i < s.length) {
    if (s.startsWith("\\ce{", i)) {
      let depth = 0;
      let j = i + 3;
      while (j < s.length) {
        if (s[j] === "{") depth++;
        else if (s[j] === "}") {
          depth--;
          if (depth === 0) break;
        }
        j++;
      }
      const body = s.slice(i + 4, j);
      out += convertMhchemBodyToLatex(body);
      i = j < s.length ? j + 1 : s.length;
    } else {
      out += s[i];
      i++;
    }
  }
  return out;
}

/**
 * Expands `\ce{...}` both inside math delimiters (`$...$`, `$$...$$`, `\(...\)`, `\[...\]`)
 * and bare in prose (wrapping bare `\ce{...}` in `$...$` so MathML renders upright chemistry).
 */
function preprocessProseWithChemistry(raw: string): string {
  const s = String(raw || "");
  if (!s.includes("\\ce{")) return s;

  const mathTokenRe =
    /\$\$[\s\S]+?\$\$|\\\[[\s\S]+?\\\]|\\\([\s\S]+?\\\)|(?<!\\)\$(?:\\\$|[^$\n])+?(?<!\\)\$/g;

  const wrapBareCe = (segment: string): string => {
    if (!segment.includes("\\ce{")) return segment;
    let out = "";
    let i = 0;
    while (i < segment.length) {
      if (segment.startsWith("\\ce{", i)) {
        let depth = 0;
        let j = i + 3;
        while (j < segment.length) {
          if (segment[j] === "{") depth++;
          else if (segment[j] === "}") {
            depth--;
            if (depth === 0) break;
          }
          j++;
        }
        const body = segment.slice(i + 4, j);
        out += `$${convertMhchemBodyToLatex(body)}$`;
        i = j < segment.length ? j + 1 : segment.length;
      } else {
        out += segment[i];
        i++;
      }
    }
    return out;
  };

  let out = "";
  let lastIndex = 0;
  let m: RegExpExecArray | null;
  while ((m = mathTokenRe.exec(s)) !== null) {
    if (m.index > lastIndex) {
      out += wrapBareCe(s.slice(lastIndex, m.index));
    }
    out += expandChemistryInMathLatex(m[0]);
    lastIndex = mathTokenRe.lastIndex;
  }
  if (lastIndex < s.length) {
    out += wrapBareCe(s.slice(lastIndex));
  }
  return out;
}

export function renderStudyMathProseToHtml(raw: string): string {
  const prepared = preprocessProseWithChemistry(raw);
  return renderMathProseToHtml(prepared);
}

export function renderStudyLatexToMathML(latex: string, display = false): string {
  const expanded = expandChemistryInMathLatex(latex);
  return renderLatexToMathML(expanded, display);
}

/**
 * Renders cloze front/back HTML safely with server-side MathML inside both prose and deletions.
 * Supports `{{answer}}`, `{{c1::answer}}`, and literal `_____` blanks.
 */
function renderClozeHtml(front: string, back: string): {
  frontHtml: string;
  revealedSentenceHtml?: string;
} {
  const clozeRe = /\{\{(?:c\d+::)?([\s\S]+?)\}\}/g;
  const deletions: string[] = [];
  const tokenPrefix = "MEEKERCLOZEBLANKTOKEN";

  let maskedFront = String(front || "").replace(clozeRe, (_full, inner: string) => {
    const idx = deletions.length;
    deletions.push(inner.trim());
    return `${tokenPrefix}${idx}END`;
  });

  // Also capture explicit _____ blanks (3+ underscores) when no {{...}} syntax was used
  const bareBlankRe = /_{3,}/g;
  const blankPlaceholder = "MEEKERBAREBLANKTOKEN";
  maskedFront = maskedFront.replace(bareBlankRe, blankPlaceholder);

  let frontHtml = renderStudyMathProseToHtml(maskedFront);
  frontHtml = frontHtml.replace(
    new RegExp(`${tokenPrefix}\\d+END`, "g"),
    '<span class="cloze-blank" aria-label="blank">_____</span>',
  );
  frontHtml = frontHtml.replace(
    new RegExp(blankPlaceholder, "g"),
    '<span class="cloze-blank" aria-label="blank">_____</span>',
  );

  if (deletions.length === 0) {
    return { frontHtml };
  }

  // Build revealed sentence showing each deleted span highlighted with MathML preserved
  let revealedTemplate = String(front || "").replace(clozeRe, (_full, _inner: string) => {
    return "";
  });
  // Re-run with index matching deletions cleanly
  let delIdx = 0;
  const revealTokens = String(front || "").replace(clozeRe, () => `${tokenPrefix}${delIdx++}END`);
  let revealedHtml = renderStudyMathProseToHtml(revealTokens);
  for (let i = 0; i < deletions.length; i++) {
    const ansHtml = renderStudyMathProseToHtml(deletions[i]);
    revealedHtml = revealedHtml.replace(
      `${tokenPrefix}${i}END`,
      `<mark class="cloze-reveal">${ansHtml}</mark>`,
    );
  }
  void revealedTemplate;
  void back;
  return { frontHtml, revealedSentenceHtml: revealedHtml };
}

// ---- 3. Variant Lookup & Persistence Helpers -------------------------------

export function getStudyDeckVariant(
  report: WhitePaperReport,
  variantId?: string,
): StudyDeckVariant | undefined {
  const variants = Array.isArray(report.studyDeckVariants) ? report.studyDeckVariants : [];
  if (variants.length === 0) return undefined;
  const trimmed = variantId?.trim();
  if (trimmed) {
    const exact = variants.find(v => v.id === trimmed);
    if (exact) return exact;
  }
  if (report.studyDeckActiveVariantId) {
    const active = variants.find(v => v.id === report.studyDeckActiveVariantId);
    if (active) return active;
  }
  return variants[variants.length - 1];
}

export function getAllowedStudyDeckAssetIds(variant: StudyDeckVariant): string[] {
  return [variant.cardsAssetId, variant.htmlAssetId, variant.thumbnailAssetId].filter(
    (id): id is string => Boolean(id && id.trim()),
  );
}

function normalizeLoadedCard(raw: unknown, idx: number, fallbackNow: Date): StudyCardItem | null {
  if (!raw || typeof raw !== "object") return null;
  const obj = raw as Record<string, unknown>;
  const front = cleanMultiline(obj.front, 1_500);
  const back = cleanMultiline(obj.back, 2_000);
  if (!front || !back) return null;

  const rawKind = String(obj.kind || "qa").trim().toLowerCase() as StudyCardKind;
  let kind: StudyCardKind = VALID_CARD_KINDS.has(rawKind) ? rawKind : "qa";

  let choices: string[] | undefined;
  let correctChoiceIndex: number | undefined;
  if (Array.isArray(obj.choices)) {
    const cleaned = obj.choices
      .map(c => cleanLine(c, 320))
      .filter(Boolean)
      .slice(0, 6);
    if (cleaned.length >= 2) {
      choices = cleaned;
      const rawIdx = Number(obj.correctChoiceIndex);
      correctChoiceIndex =
        Number.isInteger(rawIdx) && rawIdx >= 0 && rawIdx < cleaned.length ? rawIdx : 0;
    }
  }
  if (kind === "multiple_choice" && (!choices || choices.length < 2)) {
    kind = "qa";
    choices = undefined;
    correctChoiceIndex = undefined;
  }

  const rawProg = obj.progress && typeof obj.progress === "object"
    ? (obj.progress as Partial<StudyCardProgress>)
    : undefined;
  const initial = createInitialCardProgress(fallbackNow);
  const rawRating = String(rawProg?.lastRating || "").trim().toLowerCase() as StudyCardRating;
  const progress: StudyCardProgress = {
    easeFactor: Number.isFinite(Number(rawProg?.easeFactor))
      ? round2(Math.max(1.3, Math.min(3.0, Number(rawProg!.easeFactor))))
      : initial.easeFactor,
    intervalDays: Number.isFinite(Number(rawProg?.intervalDays))
      ? Math.max(0, Math.min(MAX_INTERVAL_DAYS, Number(rawProg!.intervalDays)))
      : initial.intervalDays,
    repetitions: Number.isFinite(Number(rawProg?.repetitions))
      ? Math.max(0, Math.floor(Number(rawProg!.repetitions)))
      : initial.repetitions,
    lapses: Number.isFinite(Number(rawProg?.lapses))
      ? Math.max(0, Math.floor(Number(rawProg!.lapses)))
      : initial.lapses,
    dueAt:
      typeof rawProg?.dueAt === "string" && Number.isFinite(Date.parse(rawProg.dueAt))
        ? rawProg.dueAt
        : initial.dueAt,
    ...(typeof rawProg?.lastReviewedAt === "string" &&
    Number.isFinite(Date.parse(rawProg.lastReviewedAt))
      ? { lastReviewedAt: rawProg.lastReviewedAt }
      : {}),
    ...(VALID_CARD_RATINGS.has(rawRating) ? { lastRating: rawRating } : {}),
  };

  const frontLatex = cleanMultiline(obj.frontLatex, 800) || undefined;
  const backLatex = cleanMultiline(obj.backLatex, 1_000) || undefined;
  const hint = cleanLine(obj.hint, 400) || undefined;
  const explanation = cleanMultiline(obj.explanation, 1_500) || undefined;
  const tag = cleanLine(obj.tag, 64) || undefined;
  const protocolStandard = cleanLine(obj.protocolStandard, 80) || undefined;
  const imageAssetId = cleanLine(obj.imageAssetId, 120) || undefined;
  let occlusionMasks: StudyOcclusionMask[] | undefined;
  if (Array.isArray(obj.occlusionMasks)) {
    const cleanedMasks: StudyOcclusionMask[] = [];
    for (let m = 0; m < obj.occlusionMasks.length && cleanedMasks.length < 12; m++) {
      const rawMask = obj.occlusionMasks[m] as Record<string, unknown>;
      if (!rawMask || typeof rawMask !== "object") continue;
      const label = cleanLine(rawMask.label, 120);
      if (!label) continue;
      const x = Math.max(0, Math.min(0.95, Number(rawMask.x) || 0));
      const y = Math.max(0, Math.min(0.95, Number(rawMask.y) || 0));
      const w = Math.max(0.04, Math.min(1 - x, Number(rawMask.w) || 0.2));
      const h = Math.max(0.04, Math.min(1 - y, Number(rawMask.h) || 0.12));
      cleanedMasks.push({
        id: safeSeg(String(rawMask.id || `mask_${m + 1}`), `mask_${m + 1}`).slice(0, 32),
        x: Math.round(x * 1000) / 1000,
        y: Math.round(y * 1000) / 1000,
        w: Math.round(w * 1000) / 1000,
        h: Math.round(h * 1000) / 1000,
        label,
      });
    }
    if (cleanedMasks.length > 0) occlusionMasks = cleanedMasks;
  }
  const id = safeSeg(String(obj.id || `card_${idx + 1}`), `card_${idx + 1}`).slice(0, 64);

  return {
    id,
    kind,
    front,
    ...(frontLatex ? { frontLatex } : {}),
    back,
    ...(backLatex ? { backLatex } : {}),
    ...(hint ? { hint } : {}),
    ...(choices ? { choices, correctChoiceIndex } : {}),
    ...(explanation ? { explanation } : {}),
    ...(tag ? { tag } : {}),
    ...(protocolStandard ? { protocolStandard } : {}),
    ...(imageAssetId ? { imageAssetId } : {}),
    ...(occlusionMasks ? { occlusionMasks } : {}),
    progress,
  };
}

function parseCardsBlobBuffer(buf: Buffer, now: Date = new Date()): StudyCardItem[] {
  const parsed = JSON.parse(buf.toString("utf8")) as unknown;
  const rawList = Array.isArray(parsed)
    ? parsed
    : parsed && typeof parsed === "object" && Array.isArray((parsed as { cards?: unknown }).cards)
      ? (parsed as { cards: unknown[] }).cards
      : [];
  const cards: StudyCardItem[] = [];
  const seenIds = new Set<string>();
  for (let i = 0; i < rawList.length; i++) {
    const norm = normalizeLoadedCard(rawList[i], i, now);
    if (!norm) continue;
    let id = norm.id;
    let suffix = 2;
    while (seenIds.has(id)) {
      id = `${norm.id}_${suffix++}`;
    }
    seenIds.add(id);
    cards.push({ ...norm, id });
  }
  return cards;
}

export async function loadStudyDeckCards(params: {
  store: DataStore;
  userId: string;
  reportId: string;
  variantId?: string;
}): Promise<{ variant: StudyDeckVariant; cards: StudyCardItem[] } | null> {
  const { store, userId, reportId, variantId } = params;
  const report = await store.getWhitePaperReport(userId, reportId);
  if (!report) return null;

  const variant = getStudyDeckVariant(report, variantId);
  if (!variant || !variant.cardsAssetId) return null;

  const blob = await store.getWhitePaperAssetBlob(userId, reportId, variant.cardsAssetId);
  if (!blob || blob.data.byteLength === 0) return null;

  try {
    const cards = parseCardsBlobBuffer(blob.data);
    return { variant, cards };
  } catch (err: any) {
    console.warn(`[study-deck-studio] Could not parse cards blob ${variant.cardsAssetId}:`, err?.message || err);
    return null;
  }
}

const studyDeckReviewQueues = new Map<string, Promise<void>>();

async function withStudyDeckReviewLock<T>(key: string, fn: () => Promise<T>): Promise<T> {
  const prev = studyDeckReviewQueues.get(key) ?? Promise.resolve();
  let release!: () => void;
  const gate = new Promise<void>(resolve => {
    release = resolve;
  });
  const next = prev.catch(() => {}).then(() => gate);
  studyDeckReviewQueues.set(key, next);
  await prev.catch(() => {});
  try {
    return await fn();
  } finally {
    release();
    if (studyDeckReviewQueues.get(key) === next) {
      studyDeckReviewQueues.delete(key);
    }
  }
}

export function aggregateStudyDeckVariantTotals(
  variants: ReadonlyArray<Pick<StudyDeckVariant, "cardCount" | "dueCount">>,
): { cardCount: number; dueCount: number } {
  let cardCount = 0;
  let dueCount = 0;
  for (const v of variants) {
    cardCount += v.cardCount || 0;
    dueCount += v.dueCount || 0;
  }
  return { cardCount, dueCount };
}

export async function recordStudyCardReview(params: {
  store: DataStore;
  userId: string;
  reportId: string;
  variantId?: string;
  cardId: string;
  rating: StudyCardRating;
}): Promise<{ variant: StudyDeckVariant; card: StudyCardItem }> {
  const { store, userId, reportId, variantId, cardId, rating } = params;
  if (!VALID_CARD_RATINGS.has(rating)) {
    throw new Error(`Invalid study card rating: ${String(rating)}`);
  }

  // Serialize per userId:reportId so concurrent taps (including omitted vs explicit variantId
  // and sibling variants on the same report) never clobber cards.json or parent report counters.
  return withStudyDeckReviewLock(`${userId}:${reportId}`, async () => {
    const report = await store.getWhitePaperReport(userId, reportId);
    if (!report) {
      throw new Error("Research report not found");
    }

    const variant = getStudyDeckVariant(report, variantId);
    if (!variant) {
      throw new Error("Study deck not found for this report");
    }

    const blob = await store.getWhitePaperAssetBlob(userId, reportId, variant.cardsAssetId);
    if (!blob || blob.data.byteLength === 0) {
      throw new Error("Study deck cards data not found");
    }

    const now = new Date();
    const nowIso = now.toISOString();
    const cards = parseCardsBlobBuffer(blob.data, now);
    const cardIndex = cards.findIndex(c => c.id === cardId);
    if (cardIndex < 0) {
      throw new Error(`Study card "${cardId}" not found in deck`);
    }

    const linkedAction = report.actionItemId
      ? await store.getActionItem(userId, report.actionItemId).catch(() => null)
      : null;
    const updatedCard: StudyCardItem = {
      ...cards[cardIndex],
      progress: computeSm2Schedule(cards[cardIndex].progress, rating, now, linkedAction?.targetDate),
    };
    const updatedCards = [...cards];
    updatedCards[cardIndex] = updatedCard;

    const stats = computeDeckStats(updatedCards, now);
    const updatedVariant: StudyDeckVariant = {
      ...variant,
      cardCount: stats.cardCount,
      dueCount: stats.dueCount,
      masteredCount: stats.masteredCount,
      updatedAt: nowIso,
    };

    const fileSlug = safeSeg(updatedVariant.title.toLowerCase().replace(/\s+/g, "-"), "study-deck").slice(0, 48);

    // Persist only cards.json — renderStoredStudyDeckHtml always renders interactive HTML live from cards.json.
    await store.saveWhitePaperAssetBlob(userId, reportId, {
      assetId: updatedVariant.cardsAssetId,
      fileName: `${fileSlug}-cards.json`,
      mimeType: "application/json; charset=utf-8",
      data: Buffer.from(
        JSON.stringify({
          deckId: updatedVariant.id,
          title: updatedVariant.title,
          subject: updatedVariant.subject,
          updatedAt: nowIso,
          cards: updatedCards,
        }),
        "utf8",
      ),
    });

    let variants: StudyDeckVariant[] = [];
    let totals = { cardCount: 0, dueCount: 0 };
    const finalReport = (await store.updateWhitePaperReport(userId, reportId, latestReport => {
      variants = [...(latestReport.studyDeckVariants || [])];
      const vIdx = variants.findIndex(v => v.id === updatedVariant.id);
      if (vIdx >= 0) {
        variants[vIdx] = updatedVariant;
      } else {
        variants.push(updatedVariant);
      }
      totals = aggregateStudyDeckVariantTotals(variants);
      return {
        ...latestReport,
        studyDeckVariants: variants,
        studyDeckCardCount: totals.cardCount,
        studyDeckDueCount: totals.dueCount,
        updatedAt: nowIso,
      };
    })) || report;

    let updatedItem: ActionItemRecord | null = null;
    if (finalReport.actionItemId) {
      updatedItem = await store
        .updateActionItem(userId, finalReport.actionItemId, {
          studyDeckCount: variants.length,
          studyDeckCardCount: totals.cardCount,
          studyDeckDueCount: totals.dueCount,
        })
        .catch(() => null);
    }

    emitUserSyncEvent(userId, { type: "report_update", report: finalReport });
    if (updatedItem) {
      emitUserSyncEvent(userId, { type: "action_upsert", item: updatedItem });
    }

    return { variant: updatedVariant, card: updatedCard };
  });
}

// ---- 4. Crisp SVG Cover Thumbnail Generator --------------------------------

function wrapSvgLines(raw: string, maxChars: number, maxLines: number): string[] {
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
  if (lines.length === 0) lines.push("Study Deck");
  return lines;
}

export function renderStudyDeckThumbnailSvg(
  deck: StudyDeckVariant,
  theme?: VisualThemeDefinition,
): string {
  const resolved = theme || resolveVisualTheme(deck.visualThemeId, "editorial");
  const bgStart = resolved.darkBgHex || "#172636";
  const bgEnd = resolved.accentHex || "#0F766E";
  const highlight = resolved.secondaryHex || "#38BDF8";
  const titleLines = wrapSvgLines(deck.title, 25, 3);
  const subtitleText = cleanLine(
    deck.subtitle || deck.protocolStandard || "Active-Recall Flashcards & Quiz",
    58,
  );
  const badge = `${studySubjectDisplayLabel(deck.subject).toUpperCase()} · ${deck.cardCount} ${deck.cardCount === 1 ? "CARD" : "CARDS"}`;
  const bottomLeft = deck.protocolStandard
    ? `${deck.protocolStandard} · SM-2 Spaced Repetition`
    : "SM-2 Spaced Repetition · Active Recall";
  const bottomRight =
    deck.dueCount > 0
      ? `${deck.dueCount} due · ${deck.masteredCount} mastered`
      : `All caught up · ${deck.masteredCount} mastered`;

  return `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 800 500" width="800" height="500">
  <defs>
    <linearGradient id="sd-bg" x1="0" y1="0" x2="1" y2="1">
      <stop offset="0%" stop-color="${escapeHtml(bgStart)}"/>
      <stop offset="100%" stop-color="${escapeHtml(bgEnd)}"/>
    </linearGradient>
    <linearGradient id="sd-card" x1="0" y1="0" x2="1" y2="1">
      <stop offset="0%" stop-color="rgba(255,255,255,0.22)"/>
      <stop offset="100%" stop-color="rgba(255,255,255,0.08)"/>
    </linearGradient>
  </defs>
  <rect width="800" height="500" fill="url(#sd-bg)"/>

  <!-- Layered flashcard stack motif -->
  <g transform="translate(505, 84)">
    <rect x="34" y="28" width="212" height="270" rx="22" fill="rgba(255,255,255,0.08)" transform="rotate(8 140 163)"/>
    <rect x="16" y="14" width="212" height="270" rx="22" fill="rgba(255,255,255,0.13)" transform="rotate(3 122 149)"/>
    <rect x="0" y="0" width="212" height="270" rx="22" fill="url(#sd-card)" stroke="rgba(255,255,255,0.34)" stroke-width="1.5"/>
    <rect x="24" y="26" width="82" height="18" rx="9" fill="${escapeHtml(highlight)}" opacity="0.88"/>
    <rect x="24" y="66" width="164" height="12" rx="6" fill="rgba(255,255,255,0.78)"/>
    <rect x="24" y="92" width="136" height="12" rx="6" fill="rgba(255,255,255,0.52)"/>
    <rect x="24" y="118" width="150" height="12" rx="6" fill="rgba(255,255,255,0.36)"/>
    <line x1="24" y1="186" x2="188" y2="186" stroke="rgba(255,255,255,0.22)" stroke-width="1"/>
    <rect x="24" y="206" width="36" height="24" rx="8" fill="rgba(248,113,113,0.72)"/>
    <rect x="66" y="206" width="36" height="24" rx="8" fill="rgba(251,191,36,0.72)"/>
    <rect x="108" y="206" width="36" height="24" rx="8" fill="rgba(52,211,153,0.82)"/>
    <rect x="150" y="206" width="38" height="24" rx="8" fill="rgba(96,165,250,0.82)"/>
  </g>

  <rect x="44" y="42" width="356" height="32" rx="16" fill="rgba(255,255,255,0.16)"/>
  <text x="62" y="63" font-family="-apple-system,BlinkMacSystemFont,'DejaVu Sans',sans-serif" font-size="13" font-weight="700" fill="#F8FAFC" letter-spacing="1">${escapeHtml(badge.slice(0, 42))}</text>

  ${titleLines
    .map(
      (line, idx) =>
        `<text x="44" y="${138 + idx * 48}" font-family="-apple-system,BlinkMacSystemFont,'DejaVu Sans',sans-serif" font-size="38" font-weight="800" fill="#FFFFFF">${escapeHtml(line)}</text>`,
    )
    .join("\n  ")}

  <text x="44" y="${162 + titleLines.length * 48}" font-family="-apple-system,BlinkMacSystemFont,'DejaVu Sans',sans-serif" font-size="18" fill="rgba(241,245,249,0.88)">${escapeHtml(subtitleText)}</text>

  <rect x="44" y="418" width="712" height="1" fill="rgba(255,255,255,0.22)"/>
  <text x="44" y="454" font-family="-apple-system,BlinkMacSystemFont,'DejaVu Sans',sans-serif" font-size="15" font-weight="600" fill="#F1F5F9">${escapeHtml(bottomLeft.slice(0, 52))}</text>
  <text x="756" y="454" text-anchor="end" font-family="-apple-system,BlinkMacSystemFont,'DejaVu Sans',sans-serif" font-size="15" font-weight="700" fill="#E2E8F0">${escapeHtml(bottomRight)}</text>
</svg>`;
}

// ---- 5. AI Study Deck Generator (Gemini Structured JSON) -------------------

function buildSubjectAuthoringRules(
  subject: Exclude<TutorialSubject, "auto">,
  protocolStandard?: string,
): string {
  switch (subject) {
    case "chemistry":
      return [
        "SUBJECT AUTHORING RULES — GENERAL / ORGANIC CHEMISTRY:",
        "- Build a high-yield mix of:",
        "  1. `formula` cards (~35%): polyatomic ions (name ↔ formula ↔ charge), strong acids & strong bases, solubility rules, molarity ($M = n/V$), dilution ($M_1V_1 = M_2V_2$), ideal gas law ($PV = nRT$), and balanced net-ionic reactions. Always format chemical species with `\\ce{...}` (e.g., `\\ce{SO4^{2-}}`, `\\ce{NH4+}`, `\\ce{Ca(OH)2}`, `\\ce{2 H2(g) + O2(g) -> 2 H2O(l)}`).",
        "  2. `cloze` cards (~25%): periodic trends (atomic radius, ionization energy, electronegativity), VSEPR electron/molecular geometries & ideal bond angles, hybridization, and quantum number rules ($n, l, m_l, m_s$). Use `{{answer}}` syntax for blanks.",
        "  3. `multiple_choice` cards (~25%): stoichiometry calculations, limiting-reactant reasoning, significant-figure & unit-conversion traps, and net ionic spectator-ion traps. Every distractor must reflect a realistic student error.",
        "  4. `qa` cards (~15%): conceptual explanations (why boiling point rises with hydrogen bonding, exothermic vs endothermic signs, Le Chatelier shifts).",
      ].join("\n");

    case "math":
      return [
        "SUBJECT AUTHORING RULES — COLLEGE MATHEMATICS / PRECALCULUS / TRIG / CALCULUS:",
        "- Build a high-yield mix of:",
        "  1. `formula` cards (~30%): unit-circle exact values ($\\sin(\\frac{5\\pi}{6})$, $\\cos(\\frac{7\\pi}{4})$, $\\tan(\\frac{2\\pi}{3})$), Pythagorean/double-angle/half-angle trig identities, polar ↔ rectangular conversions ($x = r\\cos\\theta, y = r\\sin\\theta, r^2 = x^2 + y^2$), and vector magnitude/dot product.",
        "  2. `cloze` cards (~25%): domain/range restrictions (inverse trig principal ranges, asymptote rules, log domain $> 0$) and identity completions using `{{...}}` blanks.",
        "  3. `multiple_choice` cards (~30%): Law of Sines vs Law of Cosines selection, SSA ambiguous-case triangle counts (0, 1, or 2 triangles), sign/quadrant traps, and phase-shift/period errors.",
        "  4. `qa` cards (~15%): geometric intuition & quick verification checks. Use clean LaTeX (`$...$` inline, raw LaTeX without outer `$$` in `frontLatex`/`backLatex`).",
      ].join("\n");

    case "emergency_care": {
      const std = protocolStandard || "AHA 2025 BLS / Red Cross First Aid & CPR";
      return [
        `SUBJECT AUTHORING RULES — EMERGENCY CARE / CPR / FIRST AID (Standard: ${std}):`,
        `- Stamp \`"protocolStandard": "${std}"\` on every card.`,
        "- Build a high-yield mix of:",
        "  1. `cloze` cards (~35%): exact protocol numbers tested on certification exams — adult vs child vs infant CPR compression-to-ventilation ratios (1-rescuer vs 2-rescuer: 30:2 vs 15:2), exact compression depths (adult 2–2.4 in / 5–6 cm, child ~2 in / 5 cm, infant ~1.5 in / 4 cm), compression rate (100–120/min), pulse/breathing check limit (no more than 10 seconds), AED pad placement, epinephrine dosing intervals, and tourniquet placement (2–3 inches above wound, not over joint).",
        "  2. `scenario` cards (~30%): timed realistic clinical vignettes testing exact step sequence (scene safety → responsiveness → shout/call 911 & get AED → check breathing/pulse ≤10s → start compressions; choking responsive vs unresponsive; life-threatening arterial bleed; stroke FAST/BE-FAST; anaphylaxis; opioid overdose).",
        "  3. `multiple_choice` cards (~25%): high-stakes clinical triage distractors catching common checkoff failures (checking pulse >10s, failing to clear patient before AED shock, removing an impaled object, placing tourniquet on a joint, giving oral fluids to an unresponsive patient).",
        "  4. `qa` cards (~10%): contraindications & red-flag recognition.",
      ].join("\n");
    }

    case "film_media":
      return [
        "SUBJECT AUTHORING RULES — FILM STUDIES & MEDIA HISTORY:",
        "- Build a high-yield mix of:",
        "  1. `qa` cards (~30%): Director ↔ Film ↔ Movement ↔ Year recall (plus key aesthetic signature and historical significance).",
        "  2. `cloze` cards (~30%): essential film theory & German/world cinema terminology using `{{...}}` blanks (e.g., *Trümmerfilm*, *Kammerspielfilm*, *Autorenkino*, *Chiaroscuro*, *Neue Sachlichkeit*, *Oberhausen Manifesto*, *mise-en-scène*, *diegetic vs non-diegetic sound*, *montage*, *jump cut*).",
        "  3. `multiple_choice` cards (~25%): identifying visual motifs, lighting/camera grammar, editing techniques, and historical/political context (Weimar Republic, Postwar Reconstruction, New German Cinema, Cold War division).",
        "  4. `scenario` cards (~15%): short scene-analysis prompts asking the student to diagnose the cinematography/sound/editing choice and its thematic effect.",
      ].join("\n");

    default:
      return [
        `SUBJECT AUTHORING RULES — ${studySubjectDisplayLabel(subject).toUpperCase()}:`,
        "- Build a balanced, exam-ready mix across `qa` (~25%), `cloze` (~25% using `{{...}}` blanks), `formula` (~20% for core equations, theorems, syntax, or key frameworks), `multiple_choice` (~20% with realistic distractors and crisp explanations), and `scenario` (~10% applied case/problem recognition).",
        "- Test active recall of high-yield definitions, relationships, edge cases, and common exam traps directly grounded in the attached sources.",
      ].join("\n");
  }
}

async function buildGroundingContextForDeck(params: {
  store: DataStore;
  userId: string;
  report: WhitePaperReport;
}): Promise<{
  contextText: string;
  tutorialGuide: TutorialGuide | null;
  collectionName?: string;
  sourceSummary: string;
}> {
  const { store, userId, report } = params;
  const sections: string[] = [];
  const sourceLabels: string[] = [];

  // Linked ActionItem metadata (e.g., course collection name, exam label)
  let collectionName: string | undefined;
  if (report.actionItemId) {
    const item = await store.getActionItem(userId, report.actionItemId).catch(() => null);
    if (item) {
      collectionName = item.collectionName?.trim() || undefined;
      if (collectionName || item.targetDateLabel) {
        sections.push(
          `COURSE CONTEXT: ${[collectionName ? `Course: ${collectionName}` : "", item.targetDateLabel ? `Target: ${item.targetDateLabel}` : ""].filter(Boolean).join(" | ")}`,
        );
      }
    }
  }

  // 1. Existing Tutorial Guide JSON (richest source of verified formulas, vocab, mistakes & problems)
  let tutorialGuide: TutorialGuide | null = null;
  const activeTutorial = getTutorialVariant(report);
  if (activeTutorial?.jsonAssetId) {
    const jsonBlob = await store
      .getWhitePaperAssetBlob(userId, report.id, activeTutorial.jsonAssetId)
      .catch(() => null);
    if (jsonBlob && jsonBlob.data.byteLength > 0) {
      try {
        const parsed = JSON.parse(jsonBlob.data.toString("utf8")) as TutorialGuide;
        if (parsed && Array.isArray(parsed.problems)) {
          tutorialGuide = parsed;
          sourceLabels.push(`Tutorial Guide (${parsed.problems.length} problems)`);
          const tutLines: string[] = [
            `=== EXISTING TUTORIAL GUIDE: ${parsed.title} ===`,
            parsed.scopeSummary ? `Scope: ${parsed.scopeSummary}` : "",
          ];
          if (Array.isArray(parsed.vocabulary) && parsed.vocabulary.length > 0) {
            tutLines.push(
              "Vocabulary:\n" +
                parsed.vocabulary
                  .slice(0, 14)
                  .map(v => `- ${v.term}: ${v.meaning}`)
                  .join("\n"),
            );
          }
          if (Array.isArray(parsed.toolkit) && parsed.toolkit.length > 0) {
            tutLines.push(
              "Key Formulas / Toolkit:\n" +
                parsed.toolkit
                  .slice(0, 14)
                  .map(t => `- ${t.name}${t.formulaLatex ? ` ($${t.formulaLatex}$)` : ""}: ${t.whenToUse}`)
                  .join("\n"),
            );
          }
          if (parsed.problems.length > 0) {
            tutLines.push(
              "Worked Problems & Common Mistakes:\n" +
                parsed.problems
                  .slice(0, 16)
                  .map(
                    p =>
                      `- [${p.topicTag || p.numberLabel}] ${p.shortTitle}: ${p.statement.slice(0, 260)} | Answer: ${p.exactAnswerLatex ? `$${p.exactAnswerLatex}$ (${p.exactAnswerText})` : p.exactAnswerText} | Common mistake: ${p.commonMistake || ""}`,
                  )
                  .join("\n"),
            );
          }
          if (Array.isArray(parsed.finalCheckQuestions) && parsed.finalCheckQuestions.length > 0) {
            tutLines.push(
              "Final Check Questions:\n" +
                parsed.finalCheckQuestions
                  .slice(0, 8)
                  .map(q => `- Q: ${q.question} | Key insight: ${q.expectedInsight}`)
                  .join("\n"),
            );
          }
          sections.push(tutLines.filter(Boolean).join("\n").slice(0, 12_000));
        }
      } catch {
        // Ignore corrupt tutorial json gracefully
      }
    }
  }

  // 2. Attached User Sources (summaries + excerpts)
  const userSources = Array.isArray(report.userSources) ? report.userSources : [];
  if (userSources.length > 0) {
    sourceLabels.push(`${userSources.length} course ${userSources.length === 1 ? "source" : "sources"}`);
    let budget = 14_000;
    const srcLines: string[] = ["=== ATTACHED COURSE SOURCES ==="];
    for (const src of userSources.slice(0, 15)) {
      if (budget <= 300) break;
      const chunk = [
        `[${src.kind.toUpperCase()}] ${src.title}`,
        src.summary ? `Summary: ${src.summary}` : "",
        Array.isArray(src.keyPoints) && src.keyPoints.length > 0
          ? `Key points: ${src.keyPoints.slice(0, 8).join("; ")}`
          : "",
        src.extractedExcerpt ? `Excerpt: ${src.extractedExcerpt.slice(0, 1_400)}` : "",
      ]
        .filter(Boolean)
        .join("\n");
      const trimmed = chunk.slice(0, Math.min(2_200, budget));
      srcLines.push(trimmed);
      budget -= trimmed.length;
    }
    sections.push(srcLines.join("\n\n"));
  }

  // 3. Report Query, Abstract & Markdown
  const reportBlock = [
    `=== PROJECT OVERVIEW ===`,
    `Title: ${report.title}`,
    report.subtitle ? `Subtitle: ${report.subtitle}` : "",
    report.query ? `Query / Topic: ${report.query}` : "",
    report.abstract ? `Abstract: ${report.abstract}` : "",
    report.markdown ? `Notes / Report Content:\n${report.markdown.slice(0, 9_000)}` : "",
  ]
    .filter(Boolean)
    .join("\n");
  sections.push(reportBlock);
  if (sourceLabels.length === 0) {
    sourceLabels.push("Project research notes");
  }

  return {
    contextText: sections.join("\n\n").slice(0, 32_000),
    tutorialGuide,
    collectionName,
    sourceSummary: sourceLabels.join(" + "),
  };
}

export interface GenerateStudyDeckOptions {
  store: DataStore;
  userId: string;
  reportId: string;
  subject?: TutorialSubject;
  cardCount?: number;
  visualThemeId?: string;
  instructions?: string;
  protocolStandard?: string;
  force?: boolean;
  /** Optional deterministic test seam to bypass live Gemini API calls in offline self-checks. */
  cardsOverride?: Array<Omit<StudyCardItem, "progress"> & { progress?: Partial<StudyCardProgress> }>;
}

interface RawAuthorDeckResponse {
  title?: string;
  subtitle?: string;
  protocolStandard?: string;
  cards?: Array<Record<string, unknown>>;
}

async function authorStudyDeckWithGemini(params: {
  subject: Exclude<TutorialSubject, "auto">;
  targetCardCount: number;
  reportTitle: string;
  contextText: string;
  instructions?: string;
  protocolStandard?: string;
}): Promise<RawAuthorDeckResponse> {
  const { subject, targetCardCount, reportTitle, contextText, instructions, protocolStandard } = params;
  const ai = createGenAIClient(180_000);
  const subjectRules = buildSubjectAuthoringRules(subject, protocolStandard);

  const prompt = [
    "You are an elite university exam coach and spaced-repetition flashcard designer.",
    `Author a high-yield, exam-focused Active-Recall Study Deck of EXACTLY ${targetCardCount} cards grounded strictly in the provided course materials.`,
    `Project / Course Title: ${reportTitle}`,
    `Subject: ${studySubjectDisplayLabel(subject)}`,
    protocolStandard ? `Protocol Standard: ${protocolStandard}` : "",
    instructions ? `Custom Study Instructions: ${instructions}` : "",
    "",
    subjectRules,
    "",
    "STRICT CARD QUALITY & FORMATTING RULES:",
    "1. Every card MUST test ONE atomic, verifiable recall target (never vague multi-essay prompts).",
    "2. Supported `kind` values: `qa`, `cloze`, `formula`, `scenario`, `multiple_choice`.",
    "3. For `cloze` cards: wrap each deleted recall phrase in double braces like `{{answer}}` inside `front`, and give the complete concise answer in `back`.",
    "4. For `multiple_choice` cards: provide 4 concise, plausible `choices` and the exact 0-based `correctChoiceIndex`, plus a crisp `explanation` explaining why the right option wins and why the top trap fails.",
    "5. For math & chemistry: use inline `$...$` inside prose (`front`, `back`, `hint`, `explanation`, `choices`) and pure raw LaTeX (NO outer `$` or `$$`) inside `frontLatex` / `backLatex`. For chemistry formulas/reactions, always use `\\ce{...}` (e.g., `\\ce{SO4^{2-}}`, `\\ce{2 H2(g) + O2(g) -> 2 H2O(l)}`).",
    "6. Keep `front` crisp (1–3 sentences), `back` direct & unambiguous, `hint` subtle (never giving away the answer), and `tag` a short 1–3 word exam topic label (e.g., `Polyatomic Ions`, `Unit Circle`, `Adult CPR`, `Weimar Cinema`).",
    "7. Never duplicate questions. Cover the full breadth of the material from fundamentals through high-frequency exam traps.",
    "",
    "Return ONLY valid JSON matching this exact structure:",
    `{
  "title": "Concise deck title (max 70 chars)",
  "subtitle": "Short subtitle describing scope & exam focus (max 110 chars)",
  "protocolStandard": "${protocolStandard || ""}",
  "cards": [
    {
      "id": "card_1",
      "kind": "formula",
      "front": "What is the formula and charge of the sulfate ion?",
      "frontLatex": "",
      "back": "Sulfate ion: $\\\\ce{SO4^{2-}}$ (charge $-2$)",
      "backLatex": "\\\\ce{SO4^{2-}}",
      "hint": "Four oxygens bonded to sulfur; compare with sulfite (3 oxygens).",
      "explanation": "Sulfate (-ate) has one more oxygen than sulfite ($\\\\ce{SO3^{2-}}$); both carry a $-2$ charge.",
      "tag": "Polyatomic Ions",
      "protocolStandard": ""
    },
    {
      "id": "card_2",
      "kind": "multiple_choice",
      "front": "Which condition produces TWO valid triangles in the SSA ambiguous case when angle $A$ is acute?",
      "back": "$h < a < b$, where $h = b \\\\sin A$",
      "choices": [
        "$a < b \\\\sin A$",
        "$a = b \\\\sin A$",
        "$b \\\\sin A < a < b$",
        "$a \\\\ge b$"
      ],
      "correctChoiceIndex": 2,
      "hint": "The opposite side $a$ must reach past the altitude $h$ yet stay shorter than adjacent side $b$.",
      "explanation": "When $b\\\\sin A < a < b$, side $a$ swings to intersect the base in two distinct spots: one acute and one obtuse angle $B$.",
      "tag": "Law of Sines"
    }
  ]
}`,
    "",
    "GROUNDING COURSE MATERIALS:",
    contextText,
  ]
    .filter(Boolean)
    .join("\n");

  const models = Array.from(new Set([STUDY_DECK_AUTHOR_MODEL, "gemini-4-hydrogen", WHITEPAPER_FAST_MODEL]));
  let lastErr: unknown;
  for (const model of models) {
    try {
      const res = await withRetry(
        () =>
          ai.models.generateContent({
            model,
            contents: prompt,
            config: {
              responseMimeType: "application/json",
              thinkingConfig: { thinkingLevel: ThinkingLevel.MEDIUM },
              temperature: 0.35,
              maxOutputTokens: 32_768,
            },
          }),
        {
          maxAttempts: 2,
          baseDelayMs: 900,
          maxDelayMs: 6_000,
          timeoutMs: 180_000,
          label: `study-deck-author-${model}`,
        },
      );
      const parsed = JSON.parse(cleanJsonString(res.text || "{}")) as RawAuthorDeckResponse;
      if (parsed && Array.isArray(parsed.cards) && parsed.cards.length > 0) {
        return parsed;
      }
      throw new Error(`Model ${model} returned zero study cards`);
    } catch (err) {
      lastErr = err;
      console.warn(`[study-deck-studio] Authoring failed on ${model}:`, (err as any)?.message || err);
    }
  }
  throw lastErr instanceof Error ? lastErr : new Error("Failed to author study deck");
}

function sanitizeAuthoredCards(
  rawCards: Array<Record<string, unknown>>,
  opts: {
    now: Date;
    maxCount: number;
    defaultProtocolStandard?: string;
  },
): StudyCardItem[] {
  const { now, maxCount, defaultProtocolStandard } = opts;
  const dedupFronts = new Set<string>();
  const cards: StudyCardItem[] = [];

  for (let i = 0; i < rawCards.length && cards.length < maxCount; i++) {
    const normalized = normalizeLoadedCard(rawCards[i], i, now);
    if (!normalized) continue;

    const frontKey = normalized.front.toLowerCase().replace(/\s+/g, " ").trim();
    if (dedupFronts.has(frontKey)) continue;
    dedupFronts.add(frontKey);

    const protocolStandard = normalized.protocolStandard || defaultProtocolStandard || undefined;
    cards.push({
      ...normalized,
      id: `card_${cards.length + 1}`,
      ...(protocolStandard ? { protocolStandard } : {}),
    });
  }

  return cards;
}

export function isStudyDeckJobInFlight(userId: string, reportId: string): boolean {
  return activeStudyDeckJobs.has(`${userId}:${reportId}`);
}

export async function findCachedStudyDeckVariant(params: {
  store: DataStore;
  userId: string;
  report: WhitePaperReport;
  subject?: string;
  cardCount?: number;
  visualThemeId?: string;
  instructions?: string;
  protocolStandard?: string;
  force?: boolean;
}): Promise<StudyDeckVariant | null> {
  const { store, userId, report } = params;
  const cleanInstructions = cleanMultiline(params.instructions, 1_200) || undefined;
  if (params.force || cleanInstructions) return null;

  const existingVariants = report.studyDeckVariants || [];
  if (existingVariants.length === 0) return null;

  const prefs = await store.getPreferences(userId).catch(() => null);
  const style = normalizeReportStyle(report.tutorialStyle || report.style);
  const theme = resolveVisualTheme(
    normalizeVisualThemeId(params.visualThemeId || report.tutorialThemeId || prefs?.defaultTutorialThemeId),
    style,
  );
  const requestedSubject = normalizeStudySubject(params.subject);
  const targetCardCount = Math.max(
    MIN_CARD_COUNT,
    Math.min(MAX_CARD_COUNT, Math.round(Number(params.cardCount) || DEFAULT_CARD_COUNT)),
  );
  const cleanProtocolStandard = cleanLine(params.protocolStandard, 80) || undefined;

  const matching = existingVariants.find(v => {
    const subjectMatch = requestedSubject === "auto" || v.subject === requestedSubject;
    const themeMatch = !params.visualThemeId || v.visualThemeId === theme.id;
    const protoMatch = !cleanProtocolStandard || v.protocolStandard === cleanProtocolStandard;
    const countMatch = !params.cardCount || v.cardCount === targetCardCount;
    return subjectMatch && themeMatch && protoMatch && countMatch;
  });
  if (!matching) return null;

  const existingBlob = await store
    .getWhitePaperAssetBlob(userId, report.id, matching.cardsAssetId)
    .catch(() => null);
  return existingBlob && existingBlob.data.byteLength > 0 ? matching : null;
}

export async function restoreCompletedStudyDeckStatus(params: {
  store: DataStore;
  userId: string;
  reportId: string;
  variant: StudyDeckVariant;
}): Promise<WhitePaperReport | null> {
  const { store, userId, reportId, variant } = params;
  const stageSummary = `${variant.cardCount} ${variant.cardCount === 1 ? "card" : "cards"} · ${variant.dueCount} due`;
  const nowIso = new Date().toISOString();
  let nextVariants: StudyDeckVariant[] = [];
  let totals = { cardCount: variant.cardCount, dueCount: variant.dueCount };

  const finalReport = await store.updateWhitePaperReport(userId, reportId, latest => {
    const existingVariants = latest.studyDeckVariants || [];
    const hasVariant = existingVariants.some(v => v.id === variant.id);
    nextVariants = hasVariant
      ? existingVariants
      : [...existingVariants, variant].slice(-MAX_STUDY_DECK_VARIANTS);
    totals = aggregateStudyDeckVariantTotals(nextVariants);
    return {
      ...latest,
      studyDeckStatus: "completed",
      studyDeckProgress: 100,
      studyDeckStage: `Study deck ready (${stageSummary})`,
      studyDeckTitle: variant.title,
      studyDeckCardCount: totals.cardCount,
      studyDeckDueCount: totals.dueCount,
      studyDeckActiveVariantId: variant.id,
      studyDeckError: undefined,
      studyDeckVariants: nextVariants,
      updatedAt: nowIso,
    };
  });
  if (!finalReport) return null;

  let updatedItem: ActionItemRecord | null = null;
  if (finalReport.actionItemId) {
    updatedItem = await store
      .updateActionItem(userId, finalReport.actionItemId, {
        studyDeckStatus: "completed",
        studyDeckProgress: 100,
        studyDeckCount: nextVariants.length,
        studyDeckCardCount: totals.cardCount,
        studyDeckDueCount: totals.dueCount,
      })
      .catch(() => null);
  }

  emitUserSyncEvent(userId, { type: "report_update", report: finalReport });
  if (updatedItem) {
    emitUserSyncEvent(userId, { type: "action_upsert", item: updatedItem });
  }
  return finalReport;
}

export async function generateStudyDeckForReport(
  params: GenerateStudyDeckOptions,
): Promise<StudyDeckVariant> {
  const { store, userId, reportId } = params;
  const existing = await store.getWhitePaperReport(userId, reportId);
  if (!existing) {
    throw new Error("Research report not found");
  }

  const jobKey = `${userId}:${reportId}`;
  const inFlight = activeStudyDeckJobs.get(jobKey);
  if (inFlight && !params.cardsOverride) {
    const joined = await inFlight;
    const afterJoin = await store.getWhitePaperReport(userId, reportId);
    if (afterJoin && (afterJoin.studyDeckStatus !== "completed" || afterJoin.studyDeckProgress !== 100)) {
      await restoreCompletedStudyDeckStatus({ store, userId, reportId, variant: joined });
    }
    return joined;
  }

  const runPromise = (async (): Promise<StudyDeckVariant> => {
    const prefs = await store.getPreferences(userId).catch(() => null);
    const style = normalizeReportStyle(existing.tutorialStyle || existing.style);
    const theme = resolveVisualTheme(
      normalizeVisualThemeId(params.visualThemeId || existing.tutorialThemeId || prefs?.defaultTutorialThemeId),
      style,
    );
    const requestedSubject = normalizeStudySubject(params.subject);
    const targetCardCount = Math.max(
      MIN_CARD_COUNT,
      Math.min(MAX_CARD_COUNT, Math.round(Number(params.cardCount) || DEFAULT_CARD_COUNT)),
    );
    const cleanInstructions = cleanMultiline(params.instructions, 1_200) || undefined;
    const cleanProtocolStandard = cleanLine(params.protocolStandard, 80) || undefined;

    // Fast-path cache when matching deck exists and force is not set; always restore
    // completed status + emit report_update so callers that pre-wrote "queued" never strand it.
    if (!params.cardsOverride) {
      const matching = await findCachedStudyDeckVariant({
        store,
        userId,
        report: existing,
        subject: params.subject,
        cardCount: params.cardCount,
        visualThemeId: params.visualThemeId,
        instructions: params.instructions,
        protocolStandard: params.protocolStandard,
        force: params.force,
      });
      if (matching) {
        await restoreCompletedStudyDeckStatus({ store, userId, reportId, variant: matching });
        return matching;
      }
    }

    const updateProgress = async (
      status: WhitePaperStudyDeckStatus,
      progress: number,
      stage: string,
    ): Promise<void> => {
      const updated = await store.updateWhitePaperReport(userId, reportId, cur => ({
        ...cur,
        studyDeckStatus: status,
        studyDeckProgress: progress,
        studyDeckStage: stage,
        studyDeckError: undefined,
        updatedAt: new Date().toISOString(),
      }));
      if (!updated) return;
      if (updated.actionItemId) {
        await store
          .updateActionItem(userId, updated.actionItemId, {
            studyDeckStatus: status,
            studyDeckProgress: progress,
          })
          .catch(() => {});
      }
      emitUserSyncEvent(userId, { type: "report_update", report: updated });
    };

    try {
      await updateProgress("queued", 5, "Preparing spaced-repetition study deck...");
      await updateProgress("analyzing", 25, "Analyzing attached sources, formulas, and exam traps...");

      const grounding = await buildGroundingContextForDeck({ store, userId, report: existing });
      const resolvedSubject = detectStudySubject({
        explicit: requestedSubject,
        report: existing,
        tutorialGuide: grounding.tutorialGuide,
        collectionName: grounding.collectionName,
        protocolStandard: cleanProtocolStandard,
      });

      const effectiveProtocol =
        cleanProtocolStandard ||
        (resolvedSubject === "emergency_care" ? "AHA 2025 BLS / Red Cross" : undefined);

      await updateProgress(
        "generating",
        55,
        `Authoring ${targetCardCount} ${studySubjectDisplayLabel(resolvedSubject)} active-recall cards...`,
      );

      const now = new Date();
      const nowIso = now.toISOString();
      let deckTitle = `${existing.title} — Study Deck`.slice(0, 76);
      let deckSubtitle = `${studySubjectDisplayLabel(resolvedSubject)} active-recall flashcards & exam prep`;
      let finalProtocol = effectiveProtocol;
      let cards: StudyCardItem[];

      if (params.cardsOverride && params.cardsOverride.length > 0) {
        cards = sanitizeAuthoredCards(params.cardsOverride as Array<Record<string, unknown>>, {
          now,
          maxCount: MAX_CARD_COUNT,
          defaultProtocolStandard: effectiveProtocol,
        });
      } else {
        const authored = await authorStudyDeckWithGemini({
          subject: resolvedSubject,
          targetCardCount,
          reportTitle: existing.title,
          contextText: grounding.contextText,
          instructions: cleanInstructions,
          protocolStandard: effectiveProtocol,
        });
        if (authored.title) deckTitle = cleanLine(authored.title, 80);
        if (authored.subtitle) deckSubtitle = cleanLine(authored.subtitle, 140);
        if (authored.protocolStandard) {
          finalProtocol = cleanLine(authored.protocolStandard, 80) || finalProtocol;
        }
        cards = sanitizeAuthoredCards(authored.cards || [], {
          now,
          maxCount: MAX_CARD_COUNT,
          defaultProtocolStandard: finalProtocol,
        });
      }

      if (cards.length === 0) {
        throw new Error("Could not generate valid flashcards from the project content.");
      }

      const variantId = `deck_${crypto.randomUUID().slice(0, 10)}`;
      const cardsAssetId = `sdeck-${variantId}-cards`;
      const htmlAssetId = `sdeck-${variantId}-html`;
      const thumbnailAssetId = `sdeck-${variantId}-thumb`;
      const stats = computeDeckStats(cards, now);

      const variant: StudyDeckVariant = {
        id: variantId,
        title: deckTitle,
        subtitle: deckSubtitle,
        subject: resolvedSubject,
        visualThemeId: theme.id,
        visualThemeName: theme.name,
        cardCount: stats.cardCount,
        dueCount: stats.dueCount,
        masteredCount: stats.masteredCount,
        cardsAssetId,
        htmlAssetId,
        thumbnailAssetId,
        ...(finalProtocol ? { protocolStandard: finalProtocol } : {}),
        sourceSummary: grounding.sourceSummary,
        createdAt: nowIso,
        updatedAt: nowIso,
      };

      const thumbSvg = renderStudyDeckThumbnailSvg(variant, theme);
      const interactiveHtml = renderStudyDeckInteractiveHtml({
        deck: variant,
        cards,
        reportTitle: existing.title,
      });

      const fileSlug = safeSeg(variant.title.toLowerCase().replace(/\s+/g, "-"), "study-deck").slice(0, 48);
      await Promise.all([
        store.saveWhitePaperAssetBlob(userId, reportId, {
          assetId: cardsAssetId,
          fileName: `${fileSlug}-cards.json`,
          mimeType: "application/json; charset=utf-8",
          data: Buffer.from(
            JSON.stringify({
              deckId: variant.id,
              title: variant.title,
              subject: variant.subject,
              createdAt: nowIso,
              updatedAt: nowIso,
              cards,
            }),
            "utf8",
          ),
        }),
        store.saveWhitePaperAssetBlob(userId, reportId, {
          assetId: htmlAssetId,
          fileName: `${fileSlug}.html`,
          mimeType: "text/html; charset=utf-8",
          data: Buffer.from(interactiveHtml, "utf8"),
        }),
        store.saveWhitePaperAssetBlob(userId, reportId, {
          assetId: thumbnailAssetId,
          fileName: `${fileSlug}-thumb.svg`,
          mimeType: "image/svg+xml; charset=utf-8",
          data: Buffer.from(thumbSvg, "utf8"),
        }),
      ]);

      const stageSummary = `${stats.cardCount} ${stats.cardCount === 1 ? "card" : "cards"} · ${stats.dueCount} due`;
      let nextVariants: StudyDeckVariant[] = [];
      let totals = { cardCount: stats.cardCount, dueCount: stats.dueCount };

      const finalReport = (await store.updateWhitePaperReport(userId, reportId, latest => {
        nextVariants = [...(latest.studyDeckVariants || []), variant].slice(-MAX_STUDY_DECK_VARIANTS);
        totals = aggregateStudyDeckVariantTotals(nextVariants);
        return {
          ...latest,
          studyDeckStatus: "completed",
          studyDeckProgress: 100,
          studyDeckStage: `Study deck ready (${stageSummary})`,
          studyDeckTitle: variant.title,
          studyDeckCardCount: totals.cardCount,
          studyDeckDueCount: totals.dueCount,
          studyDeckActiveVariantId: variant.id,
          studyDeckError: undefined,
          studyDeckVariants: nextVariants,
          updatedAt: nowIso,
        };
      })) || existing;

      let updatedItem: ActionItemRecord | null = null;
      if (finalReport.actionItemId) {
        updatedItem = await store
          .updateActionItem(userId, finalReport.actionItemId, {
            studyDeckStatus: "completed",
            studyDeckProgress: 100,
            studyDeckCount: nextVariants.length,
            studyDeckCardCount: totals.cardCount,
            studyDeckDueCount: totals.dueCount,
          })
          .catch(() => null);
      }

      emitUserSyncEvent(userId, { type: "report_update", report: finalReport });
      if (updatedItem) {
        emitUserSyncEvent(userId, { type: "action_upsert", item: updatedItem });
      }

      return variant;
    } catch (err: any) {
      const errMsg = String(err?.message || "Study deck generation failed").slice(0, 260);
      console.warn(`[study-deck-studio] Failed for ${reportId} (user=${userId}):`, errMsg);
      const failed = await store.updateWhitePaperReport(userId, reportId, cur => ({
        ...cur,
        studyDeckStatus: "failed",
        studyDeckStage: "Study deck generation failed",
        studyDeckError: errMsg,
        updatedAt: new Date().toISOString(),
      })).catch(() => null);
      if (failed) {
        if (failed.actionItemId) {
          await store
            .updateActionItem(userId, failed.actionItemId, {
              studyDeckStatus: "failed",
            })
            .catch(() => {});
        }
        emitUserSyncEvent(userId, { type: "report_update", report: failed });
      }
      throw err;
    }
  })().finally(() => {
    if (activeStudyDeckJobs.get(jobKey) === runPromise) {
      activeStudyDeckJobs.delete(jobKey);
    }
  });

  if (!params.cardsOverride) {
    activeStudyDeckJobs.set(jobKey, runPromise);
  }
  return runPromise;
}

// ---- 6. Interactive Student Study Portal HTML5 Deck ------------------------

interface PreRenderedStudyCard {
  id: string;
  kind: StudyCardKind;
  frontHtml: string;
  frontLatexHtml?: string;
  backHtml: string;
  backLatexHtml?: string;
  clozeRevealedHtml?: string;
  hintHtml?: string;
  explanationHtml?: string;
  choicesHtml?: string[];
  correctChoiceIndex?: number;
  tag?: string;
  protocolStandard?: string;
  progress: StudyCardProgress;
}

function preRenderCard(card: StudyCardItem): PreRenderedStudyCard {
  const isCloze = card.kind === "cloze";
  const clozeRendered = isCloze ? renderClozeHtml(card.front, card.back) : null;
  const frontHtml = clozeRendered
    ? clozeRendered.frontHtml
    : renderStudyMathProseToHtml(card.front);
  const frontLatexHtml = card.frontLatex
    ? `<div class="card-math-block">${renderStudyLatexToMathML(card.frontLatex, true)}</div>`
    : undefined;
  const backHtml = renderStudyMathProseToHtml(card.back);
  const backLatexHtml = card.backLatex
    ? `<div class="card-math-block">${renderStudyLatexToMathML(card.backLatex, true)}</div>`
    : undefined;
  const hintHtml = card.hint ? renderStudyMathProseToHtml(card.hint) : undefined;
  const explanationHtml = card.explanation
    ? renderStudyMathProseToHtml(card.explanation)
    : undefined;
  const choicesHtml =
    Array.isArray(card.choices) && card.choices.length >= 2
      ? card.choices.map(c => renderStudyMathProseToHtml(c))
      : undefined;

  return {
    id: card.id,
    kind: card.kind,
    frontHtml,
    ...(frontLatexHtml ? { frontLatexHtml } : {}),
    backHtml,
    ...(backLatexHtml ? { backLatexHtml } : {}),
    ...(clozeRendered?.revealedSentenceHtml
      ? { clozeRevealedHtml: clozeRendered.revealedSentenceHtml }
      : {}),
    ...(hintHtml ? { hintHtml } : {}),
    ...(explanationHtml ? { explanationHtml } : {}),
    ...(choicesHtml ? { choicesHtml, correctChoiceIndex: card.correctChoiceIndex ?? 0 } : {}),
    ...(card.tag ? { tag: card.tag } : {}),
    ...(card.protocolStandard ? { protocolStandard: card.protocolStandard } : {}),
    progress: card.progress,
  };
}

function cardKindBadgeLabel(kind: StudyCardKind): string {
  switch (kind) {
    case "formula":
      return "Formula";
    case "cloze":
      return "Cloze Recall";
    case "multiple_choice":
      return "Multiple Choice";
    case "scenario":
      return "Clinical / Case Scenario";
    case "occlusion":
      return "Image Occlusion";
    case "qa":
      return "Active Recall";
  }
}

export function renderStudyDeckInteractiveHtml(opts: {
  deck: StudyDeckVariant;
  cards: StudyCardItem[];
  reportTitle: string;
  shareToken?: string;
  allowStudentSync?: boolean;
  reviewEndpoint?: string;
  cspNonce?: string;
}): string {
  const { deck, cards, reportTitle, shareToken, cspNonce } = opts;
  const theme = resolveVisualTheme(deck.visualThemeId, "editorial");
  const accentHex = /^#[0-9a-fA-F]{6}$/.test(theme.accentHex) ? theme.accentHex : "#0F766E";
  const secondaryHex = /^#[0-9a-fA-F]{6}$/.test(theme.secondaryHex) ? theme.secondaryHex : "#0284C7";

  const safeEndpoint = opts.allowStudentSync ? sanitizeEndpointUrl(opts.reviewEndpoint) : undefined;
  const syncEnabled = Boolean(opts.allowStudentSync && safeEndpoint);
  const nonceAttr = cspNonce ? ` nonce="${escapeHtml(cspNonce)}"` : "";

  const now = new Date();
  const stats = computeDeckStats(cards, now);
  const preRendered = cards.map(preRenderCard);
  const subjectLabel = studySubjectDisplayLabel(deck.subject);
  const backReaderHref = shareToken ? `/r/${encodeURIComponent(shareToken)}` : undefined;

  // Initial card SSR preview (guarantees immediate MathML in HTML + zero flash before hydration)
  const firstCard = preRendered[0];
  const initialCardPreviewHtml = firstCard
    ? `<div class="ssr-card-front">${firstCard.frontHtml}${firstCard.frontLatexHtml || ""}</div>`
    : `<div class="ssr-card-front">This study deck has no cards yet.</div>`;

  // Pre-compute initial interval previews for the SSR SM-2 button labels
  const initProg = firstCard?.progress;
  const previewHard = formatSm2IntervalLabel(computeSm2Schedule(initProg, "hard", now).intervalDays);
  const previewGood = formatSm2IntervalLabel(computeSm2Schedule(initProg, "good", now).intervalDays);
  const previewEasy = formatSm2IntervalLabel(computeSm2Schedule(initProg, "easy", now).intervalDays);

  const clientPayload = {
    deckId: deck.id,
    title: deck.title,
    subject: deck.subject,
    allowStudentSync: syncEnabled,
    reviewEndpoint: safeEndpoint || null,
    renderedAtMs: now.getTime(),
    cards: preRendered,
  };

  return `<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover" />
  <title>${escapeHtml(deck.title)} · Study Deck</title>
  <style>
    :root {
      --accent: ${escapeHtml(accentHex)};
      --secondary: ${escapeHtml(secondaryHex)};
      --bg: #F6F7F9;
      --surface: #FFFFFF;
      --surface-subtle: #F1F5F9;
      --border: #E2E8F0;
      --ink: #0F172A;
      --muted: #475569;
      --again: #DC2626;
      --again-bg: #FEF2F2;
      --hard: #D97706;
      --hard-bg: #FFFBEB;
      --good: #059669;
      --good-bg: #ECFDF5;
      --easy: #2563EB;
      --easy-bg: #EFF6FF;
      --shadow: 0 12px 32px rgba(15, 23, 42, 0.08), 0 2px 8px rgba(15, 23, 42, 0.04);
    }
    @media (prefers-color-scheme: dark) {
      :root {
        --bg: #0B0F17;
        --surface: #141A26;
        --surface-subtle: #1D2636;
        --border: #273245;
        --ink: #F1F5F9;
        --muted: #94A3B8;
        --again: #F87171;
        --again-bg: rgba(220, 38, 38, 0.16);
        --hard: #FBBF24;
        --hard-bg: rgba(217, 119, 6, 0.16);
        --good: #34D399;
        --good-bg: rgba(5, 150, 105, 0.16);
        --easy: #60A5FA;
        --easy-bg: rgba(37, 99, 235, 0.18);
        --shadow: 0 16px 40px rgba(0, 0, 0, 0.45);
      }
    }
    * { box-sizing: border-box; }
    html, body {
      margin: 0;
      padding: 0;
      background: var(--bg);
      color: var(--ink);
      font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "Inter", "Segoe UI", Roboto, sans-serif;
      -webkit-font-smoothing: antialiased;
      line-height: 1.55;
    }
    .deck-shell {
      max-width: 740px;
      margin: 0 auto;
      padding: 18px 16px calc(32px + env(safe-area-inset-bottom));
      min-height: 100dvh;
      display: flex;
      flex-direction: column;
      gap: 14px;
    }
    .deck-topbar {
      display: flex;
      flex-wrap: wrap;
      align-items: center;
      justify-content: space-between;
      gap: 8px;
      font-size: 12.5px;
      color: var(--muted);
    }
    .deck-back-link {
      color: var(--accent);
      text-decoration: none;
      font-weight: 600;
      display: inline-flex;
      align-items: center;
      gap: 4px;
    }
    .deck-back-link:hover { text-decoration: underline; }
    .sync-pill {
      display: inline-flex;
      align-items: center;
      gap: 6px;
      padding: 4px 10px;
      border-radius: 999px;
      font-size: 11.5px;
      font-weight: 600;
      background: var(--surface);
      border: 1px solid var(--border);
      color: var(--muted);
    }
    .sync-dot {
      width: 7px;
      height: 7px;
      border-radius: 50%;
      background: #94A3B8;
    }
    .sync-pill[data-sync="on"] .sync-dot { background: var(--good); }
    .sync-pill[data-state="saving"] .sync-dot { background: var(--hard); }
    .sync-pill[data-state="error"] .sync-dot { background: var(--again); }

    .deck-header {
      background: var(--surface);
      border: 1px solid var(--border);
      border-radius: 18px;
      padding: 18px 20px;
      box-shadow: 0 2px 10px rgba(15, 23, 42, 0.04);
    }
    .badge-row {
      display: flex;
      flex-wrap: wrap;
      align-items: center;
      gap: 8px;
      margin-bottom: 8px;
    }
    .subject-badge {
      display: inline-block;
      font-size: 11px;
      font-weight: 700;
      letter-spacing: 0.08em;
      text-transform: uppercase;
      padding: 3px 10px;
      border-radius: 999px;
      background: color-mix(in srgb, var(--accent) 14%, transparent);
      color: var(--accent);
    }
    .protocol-badge {
      display: inline-block;
      font-size: 11px;
      font-weight: 600;
      padding: 3px 10px;
      border-radius: 999px;
      background: var(--surface-subtle);
      color: var(--muted);
      border: 1px solid var(--border);
    }
    .deck-title {
      margin: 0;
      font-size: 22px;
      line-height: 1.25;
      font-weight: 800;
      letter-spacing: -0.02em;
    }
    .deck-subtitle {
      margin: 4px 0 0;
      font-size: 13.5px;
      color: var(--muted);
    }

    .controls-row {
      display: flex;
      flex-wrap: wrap;
      align-items: center;
      justify-content: space-between;
      gap: 10px;
    }
    .filter-pills {
      display: inline-flex;
      flex-wrap: wrap;
      gap: 6px;
    }
    .filter-pill {
      appearance: none;
      border: 1px solid var(--border);
      background: var(--surface);
      color: var(--muted);
      border-radius: 999px;
      padding: 7px 13px;
      font-size: 13px;
      font-weight: 600;
      cursor: pointer;
      transition: all 0.15s ease;
      min-height: 36px;
    }
    .filter-pill:hover { border-color: var(--accent); color: var(--ink); }
    .filter-pill.is-active {
      background: var(--accent);
      border-color: var(--accent);
      color: #FFFFFF;
    }
    .stats-inline {
      font-size: 12.5px;
      font-weight: 600;
      color: var(--muted);
      font-variant-numeric: tabular-nums;
    }

    .progress-wrap {
      display: flex;
      flex-direction: column;
      gap: 6px;
    }
    .progress-track {
      height: 7px;
      border-radius: 999px;
      background: var(--border);
      overflow: hidden;
    }
    .progress-fill {
      height: 100%;
      width: 0%;
      border-radius: 999px;
      background: linear-gradient(90deg, var(--accent), var(--secondary));
      transition: width 0.25s ease;
    }

    .card-stage {
      perspective: 1200px;
      flex: 1;
      display: flex;
      flex-direction: column;
    }
    .flashcard {
      background: var(--surface);
      border: 1px solid var(--border);
      border-radius: 22px;
      box-shadow: var(--shadow);
      padding: 22px 22px 24px;
      display: flex;
      flex-direction: column;
      gap: 16px;
      transition: transform 0.22s ease, opacity 0.18s ease;
    }
    .flashcard.is-flipping {
      transform: scale(0.985);
    }
    .card-meta-bar {
      display: flex;
      flex-wrap: wrap;
      align-items: center;
      justify-content: space-between;
      gap: 8px;
      font-size: 12px;
      color: var(--muted);
    }
    .card-meta-left {
      display: inline-flex;
      flex-wrap: wrap;
      align-items: center;
      gap: 6px;
    }
    .kind-chip {
      font-weight: 700;
      font-size: 11px;
      text-transform: uppercase;
      letter-spacing: 0.06em;
      padding: 3px 9px;
      border-radius: 8px;
      background: var(--surface-subtle);
      color: var(--ink);
    }
    .tag-chip {
      font-size: 11.5px;
      font-weight: 600;
      padding: 3px 9px;
      border-radius: 8px;
      border: 1px solid var(--border);
      color: var(--muted);
    }
    .card-counter {
      font-variant-numeric: tabular-nums;
      font-weight: 700;
    }

    .card-prompt {
      font-size: 18.5px;
      line-height: 1.5;
      font-weight: 600;
      color: var(--ink);
    }
    .card-math-block {
      margin: 12px 0;
      padding: 12px 14px;
      border-radius: 12px;
      background: var(--surface-subtle);
      overflow-x: auto;
      text-align: center;
      font-size: 19px;
    }
    .tut-math-block {
      margin: 10px 0;
      overflow-x: auto;
      text-align: center;
    }
    .tut-code {
      font-family: ui-monospace, SFMono-Regular, Menlo, Monaco, Consolas, monospace;
      font-size: 0.9em;
      background: var(--surface-subtle);
      padding: 2px 6px;
      border-radius: 6px;
    }
    .cloze-blank {
      display: inline-block;
      min-width: 72px;
      text-align: center;
      border-bottom: 2.5px solid var(--accent);
      color: var(--accent);
      font-weight: 700;
      padding: 0 6px;
      margin: 0 2px;
      letter-spacing: 0.06em;
    }
    .cloze-reveal {
      background: color-mix(in srgb, var(--good) 20%, transparent);
      color: var(--ink);
      padding: 1px 6px;
      border-radius: 6px;
      font-weight: 700;
    }

    .hint-box {
      border-radius: 12px;
      padding: 11px 14px;
      background: var(--hard-bg);
      border: 1px solid color-mix(in srgb, var(--hard) 30%, transparent);
      font-size: 14px;
      color: var(--ink);
    }
    .hint-label {
      font-size: 11px;
      font-weight: 800;
      letter-spacing: 0.07em;
      text-transform: uppercase;
      color: var(--hard);
      margin-bottom: 3px;
    }

    .choices-list {
      display: grid;
      gap: 10px;
    }
    .choice-btn {
      appearance: none;
      width: 100%;
      text-align: left;
      display: flex;
      align-items: flex-start;
      gap: 12px;
      padding: 13px 15px;
      border-radius: 14px;
      border: 1.5px solid var(--border);
      background: var(--surface);
      color: var(--ink);
      font-size: 15.5px;
      line-height: 1.45;
      cursor: pointer;
      transition: all 0.14s ease;
      min-height: 48px;
    }
    .choice-btn:hover:not(:disabled) {
      border-color: var(--accent);
      background: var(--surface-subtle);
    }
    .choice-letter {
      flex: 0 0 26px;
      height: 26px;
      border-radius: 8px;
      display: inline-flex;
      align-items: center;
      justify-content: center;
      font-size: 12.5px;
      font-weight: 800;
      background: var(--surface-subtle);
      color: var(--muted);
    }
    .choice-btn.is-correct {
      border-color: var(--good);
      background: var(--good-bg);
    }
    .choice-btn.is-correct .choice-letter {
      background: var(--good);
      color: #FFFFFF;
    }
    .choice-btn.is-wrong {
      border-color: var(--again);
      background: var(--again-bg);
    }
    .choice-btn.is-wrong .choice-letter {
      background: var(--again);
      color: #FFFFFF;
    }
    .choice-btn:disabled { cursor: default; }

    .answer-panel {
      border-top: 1px dashed var(--border);
      padding-top: 16px;
      display: flex;
      flex-direction: column;
      gap: 12px;
      animation: fadeSlide 0.2s ease;
    }
    @keyframes fadeSlide {
      from { opacity: 0; transform: translateY(6px); }
      to { opacity: 1; transform: translateY(0); }
    }
    @media (prefers-reduced-motion: reduce) {
      .answer-panel { animation: none; }
      .flashcard, .progress-fill { transition: none; }
    }
    .answer-heading {
      font-size: 11px;
      font-weight: 800;
      letter-spacing: 0.08em;
      text-transform: uppercase;
      color: var(--good);
    }
    .answer-body {
      font-size: 17px;
      line-height: 1.55;
      color: var(--ink);
    }
    .explanation-box {
      border-radius: 12px;
      padding: 12px 14px;
      background: var(--surface-subtle);
      font-size: 14px;
      color: var(--muted);
    }
    .explanation-box strong { color: var(--ink); }

    .action-bar {
      display: flex;
      flex-wrap: wrap;
      gap: 10px;
      margin-top: 4px;
    }
    .btn-primary {
      appearance: none;
      flex: 1;
      min-width: 160px;
      min-height: 48px;
      border: none;
      border-radius: 14px;
      background: var(--accent);
      color: #FFFFFF;
      font-size: 15.5px;
      font-weight: 700;
      cursor: pointer;
      padding: 12px 18px;
    }
    .btn-primary:hover { filter: brightness(1.06); }
    .btn-secondary {
      appearance: none;
      min-height: 48px;
      border: 1.5px solid var(--border);
      border-radius: 14px;
      background: var(--surface);
      color: var(--ink);
      font-size: 14px;
      font-weight: 600;
      cursor: pointer;
      padding: 10px 16px;
    }
    .btn-secondary:hover { border-color: var(--accent); }

    .rating-bar {
      display: grid;
      grid-template-columns: repeat(4, minmax(0, 1fr));
      gap: 8px;
      margin-top: 4px;
    }
    .rate-btn {
      appearance: none;
      border-radius: 14px;
      padding: 11px 6px;
      border: 1.5px solid var(--border);
      background: var(--surface);
      cursor: pointer;
      display: flex;
      flex-direction: column;
      align-items: center;
      gap: 2px;
      min-height: 58px;
      transition: transform 0.1s ease, border-color 0.14s ease;
    }
    .rate-btn:active { transform: scale(0.97); }
    .rate-name { font-size: 14px; font-weight: 800; }
    .rate-interval { font-size: 11.5px; font-weight: 600; opacity: 0.85; font-variant-numeric: tabular-nums; }
    .rate-btn[data-rating="again"] { color: var(--again); background: var(--again-bg); border-color: color-mix(in srgb, var(--again) 35%, transparent); }
    .rate-btn[data-rating="hard"] { color: var(--hard); background: var(--hard-bg); border-color: color-mix(in srgb, var(--hard) 35%, transparent); }
    .rate-btn[data-rating="good"] { color: var(--good); background: var(--good-bg); border-color: color-mix(in srgb, var(--good) 35%, transparent); }
    .rate-btn[data-rating="easy"] { color: var(--easy); background: var(--easy-bg); border-color: color-mix(in srgb, var(--easy) 35%, transparent); }
    .rate-btn.is-recommended { box-shadow: 0 0 0 2.5px currentColor; }

    .celebration-card {
      background: var(--surface);
      border: 1px solid var(--border);
      border-radius: 22px;
      box-shadow: var(--shadow);
      padding: 32px 24px;
      text-align: center;
      display: flex;
      flex-direction: column;
      align-items: center;
      gap: 14px;
    }
    .celebration-badge {
      width: 58px;
      height: 58px;
      border-radius: 18px;
      background: var(--good-bg);
      color: var(--good);
      font-size: 28px;
      display: flex;
      align-items: center;
      justify-content: center;
      font-weight: 800;
    }
    .summary-grid {
      display: grid;
      grid-template-columns: repeat(4, minmax(0, 1fr));
      gap: 8px;
      width: 100%;
      max-width: 440px;
      margin: 6px 0;
    }
    .summary-tile {
      background: var(--surface-subtle);
      border-radius: 12px;
      padding: 10px 6px;
    }
    .summary-num { font-size: 20px; font-weight: 800; font-variant-numeric: tabular-nums; }
    .summary-lbl { font-size: 11px; color: var(--muted); font-weight: 600; }

    .kbd-hint {
      text-align: center;
      font-size: 12px;
      color: var(--muted);
    }
    .is-hidden { display: none !important; }
    @media (max-width: 520px) {
      .deck-title { font-size: 19px; }
      .card-prompt { font-size: 17px; }
      .rating-bar { gap: 6px; }
      .rate-btn { padding: 10px 4px; }
      .kbd-hint { display: none; }
    }
  </style>
</head>
<body>
  <div class="deck-shell">
    <div class="deck-topbar">
      <div>
        ${
          backReaderHref
            ? `<a class="deck-back-link" href="${escapeHtml(backReaderHref)}">← Back to Reader</a>`
            : `<span><strong>Meeker Study Deck</strong> · ${escapeHtml(reportTitle)}</span>`
        }
      </div>
      <div id="sync-status" class="sync-pill" data-sync="${syncEnabled ? "on" : "off"}">
        <span class="sync-dot" aria-hidden="true"></span>
        <span id="sync-status-text">${syncEnabled ? "Live Tutor Sync On" : "Local Study Session"}</span>
      </div>
    </div>

    <header class="deck-header">
      <div class="badge-row">
        <span class="subject-badge">${escapeHtml(subjectLabel)}</span>
        ${deck.protocolStandard ? `<span class="protocol-badge">${escapeHtml(deck.protocolStandard)}</span>` : ""}
      </div>
      <h1 class="deck-title">${escapeHtml(deck.title)}</h1>
      <p class="deck-subtitle">${escapeHtml(deck.subtitle || reportTitle)}</p>
    </header>

    <div class="controls-row">
      <div class="filter-pills" role="tablist" aria-label="Study queue filters">
        <button type="button" class="filter-pill is-active" data-filter="due" id="filter-due">Due Now (${stats.dueCount})</button>
        <button type="button" class="filter-pill" data-filter="all" id="filter-all">All Cards (${stats.cardCount})</button>
        <button type="button" class="filter-pill" data-filter="missed" id="filter-missed">Missed (0)</button>
      </div>
      <div class="stats-inline" id="deck-stats-line">${stats.masteredCount} mastered · ${stats.dueCount} due</div>
    </div>

    <div class="progress-wrap">
      <div class="progress-track" role="progressbar" aria-valuemin="0" aria-valuemax="100" aria-valuenow="0" id="progress-bar">
        <div class="progress-fill" id="progress-fill"></div>
      </div>
    </div>

    <main class="card-stage">
      <article class="flashcard" id="flashcard">
        <div class="card-meta-bar">
          <div class="card-meta-left">
            <span class="kind-chip" id="card-kind">${escapeHtml(firstCard ? cardKindBadgeLabel(firstCard.kind) : "Study Card")}</span>
            <span class="tag-chip${firstCard?.tag ? "" : " is-hidden"}" id="card-tag">${escapeHtml(firstCard?.tag || "")}</span>
            <span class="tag-chip${firstCard?.protocolStandard ? "" : " is-hidden"}" id="card-protocol">${escapeHtml(firstCard?.protocolStandard || "")}</span>
          </div>
          <span class="card-counter" id="card-counter">${cards.length > 0 ? `1 / ${cards.length}` : "0 / 0"}</span>
        </div>

        <div class="card-prompt" id="card-front">${initialCardPreviewHtml}</div>

        <div class="hint-box is-hidden" id="hint-box">
          <div class="hint-label">Hint</div>
          <div id="hint-body"></div>
        </div>

        <div class="choices-list is-hidden" id="choices-list"></div>

        <div class="answer-panel is-hidden" id="answer-panel">
          <div class="answer-heading" id="answer-heading">Answer</div>
          <div class="answer-body" id="card-back"></div>
          <div class="explanation-box is-hidden" id="explanation-box">
            <strong>Why it matters: </strong><span id="explanation-body"></span>
          </div>
        </div>

        <div class="action-bar" id="pre-reveal-actions">
          <button type="button" class="btn-secondary is-hidden" id="hint-toggle-btn">Show Hint</button>
          <button type="button" class="btn-primary" id="reveal-btn">Reveal Answer</button>
        </div>

        <div class="rating-bar is-hidden" id="rating-bar" role="group" aria-label="Rate your recall">
          <button type="button" class="rate-btn" data-rating="again">
            <span class="rate-name">Again</span>
            <span class="rate-interval" id="int-again">10m</span>
          </button>
          <button type="button" class="rate-btn" data-rating="hard">
            <span class="rate-name">Hard</span>
            <span class="rate-interval" id="int-hard">${escapeHtml(previewHard)}</span>
          </button>
          <button type="button" class="rate-btn" data-rating="good">
            <span class="rate-name">Good</span>
            <span class="rate-interval" id="int-good">${escapeHtml(previewGood)}</span>
          </button>
          <button type="button" class="rate-btn" data-rating="easy">
            <span class="rate-name">Easy</span>
            <span class="rate-interval" id="int-easy">${escapeHtml(previewEasy)}</span>
          </button>
        </div>
      </article>

      <section class="celebration-card is-hidden" id="celebration-card" aria-live="polite">
        <div class="celebration-badge" aria-hidden="true">✓</div>
        <h2 style="margin:0;font-size:22px;font-weight:800;" id="celebration-title">Session Complete!</h2>
        <p style="margin:0;font-size:14.5px;color:var(--muted);max-width:440px;" id="celebration-sub">
          Strong active recall work. Spaced repetition schedules each card right before you would forget it.
        </p>
        <div class="summary-grid">
          <div class="summary-tile"><div class="summary-num" id="sum-again">0</div><div class="summary-lbl">Again</div></div>
          <div class="summary-tile"><div class="summary-num" id="sum-hard">0</div><div class="summary-lbl">Hard</div></div>
          <div class="summary-tile"><div class="summary-num" id="sum-good">0</div><div class="summary-lbl">Good</div></div>
          <div class="summary-tile"><div class="summary-num" id="sum-easy">0</div><div class="summary-lbl">Easy</div></div>
        </div>
        <div class="action-bar" style="width:100%;max-width:440px;">
          <button type="button" class="btn-secondary is-hidden" id="study-missed-btn">Practice Missed</button>
          <button type="button" class="btn-primary" id="study-all-btn">Review All Cards</button>
        </div>
      </section>
    </main>

    <div class="kbd-hint">Shortcuts: Space to flip · H for hint · 1 Again · 2 Hard · 3 Good · 4 Easy</div>
  </div>

  <script id="study-deck-data" type="application/json">${safeJsonForHtmlScript(clientPayload)}</script>
  <script${nonceAttr}>
    (function () {
      var dataEl = document.getElementById("study-deck-data");
      if (!dataEl) return;
      var payload = JSON.parse(dataEl.textContent || "{}");
      var cards = Array.isArray(payload.cards) ? payload.cards : [];
      var allowSync = Boolean(payload.allowStudentSync && payload.reviewEndpoint);
      var reviewEndpoint = payload.reviewEndpoint || "";

      var DAY_MS = 86400000;
      var TEN_MIN_MS = 600000;
      var KIND_LABELS = {
        formula: "Formula",
        cloze: "Cloze Recall",
        multiple_choice: "Multiple Choice",
        scenario: "Clinical / Case Scenario",
        qa: "Active Recall"
      };

      var activeFilter = "due";
      var queue = [];
      var cursor = 0;
      var revealed = false;
      var hintVisible = false;
      var selectedChoice = null;
      var missedIds = new Set();
      var sessionCounts = { again: 0, hard: 0, good: 0, easy: 0 };

      cards.forEach(function (c) {
        if (c.progress && c.progress.lapses > 0) missedIds.add(c.id);
      });

      var elFlashcard = document.getElementById("flashcard");
      var elCelebration = document.getElementById("celebration-card");
      var elKind = document.getElementById("card-kind");
      var elTag = document.getElementById("card-tag");
      var elProto = document.getElementById("card-protocol");
      var elCounter = document.getElementById("card-counter");
      var elFront = document.getElementById("card-front");
      var elHintBox = document.getElementById("hint-box");
      var elHintBody = document.getElementById("hint-body");
      var elHintBtn = document.getElementById("hint-toggle-btn");
      var elChoices = document.getElementById("choices-list");
      var elAnswerPanel = document.getElementById("answer-panel");
      var elAnswerHeading = document.getElementById("answer-heading");
      var elBack = document.getElementById("card-back");
      var elExpBox = document.getElementById("explanation-box");
      var elExpBody = document.getElementById("explanation-body");
      var elPreReveal = document.getElementById("pre-reveal-actions");
      var elRevealBtn = document.getElementById("reveal-btn");
      var elRatingBar = document.getElementById("rating-bar");
      var elProgressBar = document.getElementById("progress-bar");
      var elProgressFill = document.getElementById("progress-fill");
      var elStatsLine = document.getElementById("deck-stats-line");
      var elSyncPill = document.getElementById("sync-status");
      var elSyncText = document.getElementById("sync-status-text");

      function computeSm2Client(prev, rating, nowMs) {
        var ef = prev && Number.isFinite(prev.easeFactor) ? Math.max(1.3, Math.min(3.0, prev.easeFactor)) : 2.5;
        var reps = prev && Number.isFinite(prev.repetitions) ? Math.max(0, Math.floor(prev.repetitions)) : 0;
        var lapses = prev && Number.isFinite(prev.lapses) ? Math.max(0, Math.floor(prev.lapses)) : 0;
        var interval = prev && Number.isFinite(prev.intervalDays) ? Math.max(0, prev.intervalDays) : 0;
        var dueMs = nowMs;

        if (rating === "again") {
          reps = 0;
          lapses += 1;
          interval = 0;
          ef = Math.round(Math.max(1.3, ef - 0.2) * 100) / 100;
          dueMs = nowMs + TEN_MIN_MS;
        } else if (rating === "hard") {
          interval = reps === 0 ? 0.5 : Math.max(1, Math.round(interval * 1.2));
          reps += 1;
          ef = Math.round(Math.max(1.3, ef - 0.15) * 100) / 100;
          interval = Math.min(180, interval);
          dueMs = nowMs + Math.round(interval * DAY_MS);
        } else if (rating === "good") {
          if (reps === 0) interval = 1;
          else if (reps === 1) interval = 3;
          else interval = Math.max(1, Math.round(Math.max(1, interval) * ef));
          reps += 1;
          ef = Math.round(ef * 100) / 100;
          interval = Math.min(180, interval);
          dueMs = nowMs + Math.round(interval * DAY_MS);
        } else {
          interval = reps === 0 ? 4 : Math.round(Math.max(4, Math.max(1, interval) * ef * 1.3));
          reps += 1;
          ef = Math.round(Math.min(3.0, ef + 0.15) * 100) / 100;
          interval = Math.min(180, interval);
          dueMs = nowMs + Math.round(interval * DAY_MS);
        }
        return {
          easeFactor: ef,
          intervalDays: interval,
          repetitions: reps,
          lapses: lapses,
          dueAt: new Date(dueMs).toISOString(),
          lastReviewedAt: new Date(nowMs).toISOString(),
          lastRating: rating
        };
      }

      function formatInterval(days, isAgain) {
        if (isAgain || days <= 0) return "10m";
        if (days < 1) return Math.max(1, Math.round(days * 24)) + "h";
        if (days < 14) return Math.round(days) + "d";
        if (days < 60) return Math.round(days / 7) + "w";
        return Math.round(days / 30) + "mo";
      }

      function isCardDue(card, nowMs) {
        var dueMs = card.progress && card.progress.dueAt ? Date.parse(card.progress.dueAt) : NaN;
        return !Number.isFinite(dueMs) || dueMs <= nowMs;
      }

      function updateFilterBadges() {
        var nowMs = Date.now();
        var due = 0;
        var mastered = 0;
        cards.forEach(function (c) {
          if (isCardDue(c, nowMs)) due++;
          if (c.progress && c.progress.repetitions >= 2 && c.progress.intervalDays >= 3) mastered++;
        });
        document.getElementById("filter-due").textContent = "Due Now (" + due + ")";
        document.getElementById("filter-all").textContent = "All Cards (" + cards.length + ")";
        document.getElementById("filter-missed").textContent = "Missed (" + missedIds.size + ")";
        elStatsLine.textContent = mastered + " mastered · " + due + " due";
        document.querySelectorAll(".filter-pill").forEach(function (btn) {
          btn.classList.toggle("is-active", btn.getAttribute("data-filter") === activeFilter);
        });
      }

      function rebuildQueue(filterName) {
        activeFilter = filterName;
        var nowMs = Date.now();
        if (filterName === "due") {
          queue = cards.filter(function (c) { return isCardDue(c, nowMs); });
          if (queue.length === 0 && cards.length > 0 && sessionCounts.again + sessionCounts.hard + sessionCounts.good + sessionCounts.easy === 0) {
            // If every card is already scheduled in the future on initial open, fall back cleanly to All Cards
            activeFilter = "all";
            queue = cards.slice();
          }
        } else if (filterName === "missed") {
          queue = cards.filter(function (c) { return missedIds.has(c.id); });
        } else {
          queue = cards.slice();
        }
        cursor = 0;
        updateFilterBadges();
        renderCurrentCard();
      }

      function updateProgressBar() {
        var total = queue.length;
        var pct = total > 0 ? Math.min(100, Math.round((cursor / total) * 100)) : 100;
        elProgressFill.style.width = pct + "%";
        elProgressBar.setAttribute("aria-valuenow", String(pct));
      }

      function showCelebration() {
        elFlashcard.classList.add("is-hidden");
        elCelebration.classList.remove("is-hidden");
        document.getElementById("sum-again").textContent = String(sessionCounts.again);
        document.getElementById("sum-hard").textContent = String(sessionCounts.hard);
        document.getElementById("sum-good").textContent = String(sessionCounts.good);
        document.getElementById("sum-easy").textContent = String(sessionCounts.easy);
        var missedBtn = document.getElementById("study-missed-btn");
        if (missedIds.size > 0) {
          missedBtn.classList.remove("is-hidden");
          missedBtn.textContent = "Practice Missed (" + missedIds.size + ")";
        } else {
          missedBtn.classList.add("is-hidden");
        }
        var titleEl = document.getElementById("celebration-title");
        titleEl.textContent = activeFilter === "missed" && queue.length === 0
          ? "Zero Missed Cards!"
          : "Session Complete!";
        updateProgressBar();
      }

      function renderCurrentCard() {
        updateProgressBar();
        if (cursor >= queue.length) {
          showCelebration();
          return;
        }
        var card = queue[cursor];
        revealed = false;
        hintVisible = false;
        selectedChoice = null;

        elCelebration.classList.add("is-hidden");
        elFlashcard.classList.remove("is-hidden");

        elKind.textContent = KIND_LABELS[card.kind] || "Active Recall";
        if (card.tag) {
          elTag.textContent = card.tag;
          elTag.classList.remove("is-hidden");
        } else {
          elTag.classList.add("is-hidden");
        }
        if (card.protocolStandard) {
          elProto.textContent = card.protocolStandard;
          elProto.classList.remove("is-hidden");
        } else {
          elProto.classList.add("is-hidden");
        }
        elCounter.textContent = (cursor + 1) + " / " + queue.length;

        elFront.innerHTML = card.frontHtml + (card.frontLatexHtml || "");

        // Hint setup
        elHintBox.classList.add("is-hidden");
        if (card.hintHtml) {
          elHintBody.innerHTML = card.hintHtml;
          elHintBtn.classList.remove("is-hidden");
          elHintBtn.textContent = "Show Hint";
        } else {
          elHintBtn.classList.add("is-hidden");
        }

        // Answer panel setup
        elAnswerPanel.classList.add("is-hidden");
        elAnswerHeading.textContent = "Answer";
        var backPieces = [];
        if (card.clozeRevealedHtml) {
          backPieces.push('<div style="margin-bottom:8px;">' + card.clozeRevealedHtml + "</div>");
        }
        backPieces.push("<div>" + card.backHtml + "</div>");
        if (card.backLatexHtml) backPieces.push(card.backLatexHtml);
        elBack.innerHTML = backPieces.join("");

        if (card.explanationHtml) {
          elExpBody.innerHTML = card.explanationHtml;
          elExpBox.classList.remove("is-hidden");
        } else {
          elExpBox.classList.add("is-hidden");
        }

        // Choices setup for multiple-choice cards
        elChoices.innerHTML = "";
        var isMc = card.kind === "multiple_choice" && Array.isArray(card.choicesHtml) && card.choicesHtml.length >= 2;
        if (isMc) {
          elChoices.classList.remove("is-hidden");
          elRevealBtn.textContent = "Skip & Reveal Answer";
          var letters = ["A", "B", "C", "D", "E", "F"];
          card.choicesHtml.forEach(function (choiceHtml, idx) {
            var btn = document.createElement("button");
            btn.type = "button";
            btn.className = "choice-btn";
            btn.setAttribute("data-choice-idx", String(idx));
            var badge = document.createElement("span");
            badge.className = "choice-letter";
            badge.textContent = letters[idx] || String(idx + 1);
            var textSpan = document.createElement("span");
            textSpan.innerHTML = choiceHtml;
            btn.appendChild(badge);
            btn.appendChild(textSpan);
            btn.addEventListener("click", function () { handleChoiceSelect(idx); });
            elChoices.appendChild(btn);
          });
        } else {
          elChoices.classList.add("is-hidden");
          elRevealBtn.textContent = card.kind === "cloze" ? "Reveal Blank" : "Reveal Answer";
        }

        // Interval previews
        var nowMs = Date.now();
        document.getElementById("int-again").textContent = "10m";
        document.getElementById("int-hard").textContent = formatInterval(computeSm2Client(card.progress, "hard", nowMs).intervalDays, false);
        document.getElementById("int-good").textContent = formatInterval(computeSm2Client(card.progress, "good", nowMs).intervalDays, false);
        document.getElementById("int-easy").textContent = formatInterval(computeSm2Client(card.progress, "easy", nowMs).intervalDays, false);
        document.querySelectorAll(".rate-btn").forEach(function (b) { b.classList.remove("is-recommended"); });

        elPreReveal.classList.remove("is-hidden");
        elRatingBar.classList.add("is-hidden");
      }

      function revealAnswer(recommendedRating) {
        if (revealed) return;
        revealed = true;
        elFlashcard.classList.add("is-flipping");
        setTimeout(function () { elFlashcard.classList.remove("is-flipping"); }, 140);
        elAnswerPanel.classList.remove("is-hidden");
        elPreReveal.classList.add("is-hidden");
        elRatingBar.classList.remove("is-hidden");
        if (recommendedRating) {
          var recBtn = elRatingBar.querySelector('[data-rating="' + recommendedRating + '"]');
          if (recBtn) recBtn.classList.add("is-recommended");
        }
      }

      function handleChoiceSelect(idx) {
        if (selectedChoice !== null) return;
        var card = queue[cursor];
        if (!card) return;
        selectedChoice = idx;
        var correctIdx = typeof card.correctChoiceIndex === "number" ? card.correctChoiceIndex : 0;
        var isRight = idx === correctIdx;

        elChoices.querySelectorAll(".choice-btn").forEach(function (btn, bIdx) {
          btn.disabled = true;
          if (bIdx === correctIdx) btn.classList.add("is-correct");
          else if (bIdx === idx && !isRight) btn.classList.add("is-wrong");
        });

        if (isRight) {
          elAnswerHeading.textContent = "Correct!";
          revealAnswer("good");
        } else {
          missedIds.add(card.id);
          elAnswerHeading.textContent = "Not quite — review the key point";
          revealAnswer("again");
        }
        updateFilterBadges();
      }

      function setSyncUi(state, message) {
        if (!allowSync) return;
        elSyncPill.setAttribute("data-state", state);
        elSyncText.textContent = message;
      }

      function syncReviewToServer(cardId, rating) {
        if (!allowSync || !reviewEndpoint) return;
        setSyncUi("saving", "Syncing progress...");
        fetch(reviewEndpoint, {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({ cardId: cardId, rating: rating })
        })
          .then(function (res) {
            if (!res.ok) throw new Error("HTTP " + res.status);
            setSyncUi("ok", "Synced to Tutor ✓");
          })
          .catch(function () {
            setSyncUi("error", "Saved locally (offline)");
          });
      }

      function rateCurrentCard(rating) {
        if (!revealed || cursor >= queue.length) return;
        var card = queue[cursor];
        var nowMs = Date.now();
        card.progress = computeSm2Client(card.progress, rating, nowMs);
        sessionCounts[rating] = (sessionCounts[rating] || 0) + 1;

        if (rating === "again") {
          missedIds.add(card.id);
          // Re-queue card at end of current session so the student actually masters it before finishing
          if (queue.length - cursor > 1) {
            queue.push(card);
          }
        } else {
          missedIds.delete(card.id);
        }

        syncReviewToServer(card.id, rating);
        cursor += 1;
        updateFilterBadges();
        renderCurrentCard();
      }

      elRevealBtn.addEventListener("click", function () { revealAnswer(); });
      elHintBtn.addEventListener("click", function () {
        hintVisible = !hintVisible;
        elHintBox.classList.toggle("is-hidden", !hintVisible);
        elHintBtn.textContent = hintVisible ? "Hide Hint" : "Show Hint";
      });
      elRatingBar.querySelectorAll(".rate-btn").forEach(function (btn) {
        btn.addEventListener("click", function () {
          var rating = btn.getAttribute("data-rating");
          if (rating) rateCurrentCard(rating);
        });
      });
      document.querySelectorAll(".filter-pill").forEach(function (pill) {
        pill.addEventListener("click", function () {
          var f = pill.getAttribute("data-filter") || "all";
          rebuildQueue(f);
        });
      });
      document.getElementById("study-missed-btn").addEventListener("click", function () {
        rebuildQueue("missed");
      });
      document.getElementById("study-all-btn").addEventListener("click", function () {
        rebuildQueue("all");
      });

      document.addEventListener("keydown", function (ev) {
        if (ev.metaKey || ev.ctrlKey || ev.altKey) return;
        if (ev.key === " " || ev.key === "Enter") {
          if (!revealed && cursor < queue.length) {
            ev.preventDefault();
            revealAnswer();
          }
        } else if (ev.key === "h" || ev.key === "H") {
          if (!elHintBtn.classList.contains("is-hidden")) {
            elHintBtn.click();
          }
        } else if (revealed) {
          if (ev.key === "1") rateCurrentCard("again");
          else if (ev.key === "2") rateCurrentCard("hard");
          else if (ev.key === "3") rateCurrentCard("good");
          else if (ev.key === "4") rateCurrentCard("easy");
        }
      });

      rebuildQueue("due");
    })();
  </script>
</body>
</html>`;
}

/**
 * Convenience loader + renderer for serving live Student Study Portal HTML (with dynamic CSP nonce
 * and Student Sync review endpoint) directly from stored cards.
 */
export async function renderStoredStudyDeckHtml(opts: {
  store: DataStore;
  userId: string;
  report: WhitePaperReport;
  variantId?: string;
  shareToken?: string;
  allowStudentSync?: boolean;
  reviewEndpoint?: string;
  cspNonce?: string;
}): Promise<{ variant: StudyDeckVariant; cards: StudyCardItem[]; html: string } | null> {
  const loaded = await loadStudyDeckCards({
    store: opts.store,
    userId: opts.userId,
    reportId: opts.report.id,
    variantId: opts.variantId,
  });
  if (!loaded) return null;
  const html = renderStudyDeckInteractiveHtml({
    deck: loaded.variant,
    cards: loaded.cards,
    reportTitle: opts.report.title,
    shareToken: opts.shareToken,
    allowStudentSync: opts.allowStudentSync,
    reviewEndpoint: opts.reviewEndpoint,
    cspNonce: opts.cspNonce,
  });
  return { variant: loaded.variant, cards: loaded.cards, html };
}

// ---- 7. Course-Wide Due Summary --------------------------------------------

export const STUDY_DECK_BLOB_READ_CONCURRENCY = 8;

async function mapWithBoundedConcurrency<T, R>(
  items: readonly T[],
  concurrency: number,
  worker: (item: T) => Promise<R>,
): Promise<R[]> {
  if (items.length === 0) return [];
  const safeConcurrency = Number.isFinite(concurrency) ? Math.max(1, Math.floor(concurrency)) : 1;
  const workerCount = Math.min(safeConcurrency, items.length);
  const results = new Array<R>(items.length);
  let nextIndex = 0;

  async function runWorker(): Promise<void> {
    while (true) {
      const index = nextIndex++;
      if (index >= items.length) return;
      results[index] = await worker(items[index]);
    }
  }

  await Promise.all(Array.from({ length: workerCount }, () => runWorker()));
  return results;
}

export async function collectDueStudyDecksSummary(params: {
  store: DataStore;
  userId: string;
}): Promise<{
  totalDueCards: number;
  totalDecks: number;
  topDecks: Array<{
    reportId: string;
    variantId: string;
    title: string;
    collectionName?: string;
    dueCount: number;
    cardCount: number;
    subject: string;
  }>;
}> {
  const { store, userId } = params;
  const [reports, actionItems] = await Promise.all([
    store.listWhitePaperReports(userId, 200),
    store.listActionItems(userId).catch(() => [] as ActionItemRecord[]),
  ]);

  const collectionByItemId = new Map<string, string>();
  const collectionByReportId = new Map<string, string>();
  for (const item of actionItems) {
    const col = item.collectionName?.trim();
    if (!col) continue;
    collectionByItemId.set(item.id, col);
    if (item.whitePaperId) {
      collectionByReportId.set(item.whitePaperId, col);
    }
  }

  const now = new Date();
  const deckEntries: Array<{ report: WhitePaperReport; variant: StudyDeckVariant }> = [];
  for (const report of reports) {
    const variant = getStudyDeckVariant(report);
    if (variant) deckEntries.push({ report, variant });
  }

  const summaries = await mapWithBoundedConcurrency(
    deckEntries,
    STUDY_DECK_BLOB_READ_CONCURRENCY,
    async ({ report, variant }) => {
      let dueCount = Math.max(0, Number(variant.dueCount) || 0);
      let cardCount = Math.max(0, Number(variant.cardCount) || 0);

      // Recompute live dueCount against current time when cards blob is available
      if (variant.cardsAssetId) {
        let blob = null;
        try {
          blob = await store.getWhitePaperAssetBlob(userId, report.id, variant.cardsAssetId);
        } catch {
          blob = null;
        }
        if (blob && blob.data.byteLength > 0) {
          try {
            const cards = parseCardsBlobBuffer(blob.data, now);
            const stats = computeDeckStats(cards, now);
            dueCount = stats.dueCount;
            cardCount = stats.cardCount;
          } catch {
            // Keep persisted variant counters if blob cannot be parsed
          }
        }
      }

      const collectionName =
        collectionByItemId.get(report.actionItemId) ||
        collectionByReportId.get(report.id) ||
        undefined;

      return {
        reportId: report.id,
        variantId: variant.id,
        title: variant.title || report.title,
        ...(collectionName ? { collectionName } : {}),
        dueCount,
        cardCount,
        subject: variant.subject,
      };
    },
  );

  const totalDecks = summaries.length;
  let totalDueCards = 0;
  for (const summary of summaries) {
    totalDueCards += summary.dueCount;
  }

  summaries.sort((a, b) => {
    if (b.dueCount !== a.dueCount) return b.dueCount - a.dueCount;
    if (b.cardCount !== a.cardCount) return b.cardCount - a.cardCount;
    return a.title.localeCompare(b.title);
  });

  return {
    totalDueCards,
    totalDecks,
    topDecks: summaries.slice(0, 12),
  };
}

// ---- 7b. Course-Wide Master Study Queue & Anki (.apkg) / CSV Exports -------

export interface CourseStudyQueueItem {
  reportId: string;
  variantId: string;
  deckTitle: string;
  collectionName: string;
  card: StudyCardItem;
  isDue: boolean;
}

export async function collectCourseStudyQueue(params: {
  store: DataStore;
  userId: string;
  collectionName: string;
  limit?: number;
}): Promise<{
  collectionName: string;
  totalCards: number;
  totalDue: number;
  deckCount: number;
  items: CourseStudyQueueItem[];
}> {
  const targetCol = params.collectionName.trim();
  const targetLower = targetCol.toLowerCase();
  const limit = Math.max(1, Math.min(200, Math.round(params.limit || 60)));
  const [reports, actionItems] = await Promise.all([
    params.store.listWhitePaperReports(params.userId, 200),
    params.store.listActionItems(params.userId).catch(() => [] as ActionItemRecord[]),
  ]);

  const matchingItemIds = new Set<string>();
  const matchingReportIds = new Set<string>();
  for (const item of actionItems) {
    if (item.status === "dismissed" || item.status === "undone") continue;
    if ((item.collectionName || "").trim().toLowerCase() === targetLower) {
      matchingItemIds.add(item.id);
      if (item.whitePaperId) matchingReportIds.add(item.whitePaperId);
    }
  }

  const now = new Date();
  const nowMs = now.getTime();
  const matchingDecks: Array<{
    report: WhitePaperReport;
    variant: StudyDeckVariant;
    cardsAssetId: string;
  }> = [];
  for (const report of reports) {
    if (!matchingItemIds.has(report.actionItemId) && !matchingReportIds.has(report.id)) continue;
    const variant = getStudyDeckVariant(report);
    if (!variant || !variant.cardsAssetId) continue;
    matchingDecks.push({ report, variant, cardsAssetId: variant.cardsAssetId });
  }

  const perDeckItems = await mapWithBoundedConcurrency(
    matchingDecks,
    STUDY_DECK_BLOB_READ_CONCURRENCY,
    async ({ report, variant, cardsAssetId }): Promise<CourseStudyQueueItem[]> => {
      let blob = null;
      try {
        blob = await params.store.getWhitePaperAssetBlob(params.userId, report.id, cardsAssetId);
      } catch {
        return [];
      }
      if (!blob || !blob.data.byteLength) return [];
      try {
        const cards = parseCardsBlobBuffer(blob.data, now);
        const deckTitle = variant.title || report.title;
        return cards.map(card => {
          const dueMs = Date.parse(card.progress?.dueAt || "");
          const isDue = !Number.isFinite(dueMs) || dueMs <= nowMs;
          return {
            reportId: report.id,
            variantId: variant.id,
            deckTitle,
            collectionName: targetCol,
            card,
            isDue,
          };
        });
      } catch {
        return [];
      }
    },
  );

  const queue: CourseStudyQueueItem[] = [];
  let deckCount = 0;
  for (const items of perDeckItems) {
    if (items.length > 0) {
      deckCount += 1;
      for (const item of items) {
        queue.push(item);
      }
    }
  }

  queue.sort((a, b) => {
    if (a.isDue !== b.isDue) return a.isDue ? -1 : 1;
    const lapseDiff = (b.card.progress?.lapses || 0) - (a.card.progress?.lapses || 0);
    if (lapseDiff !== 0) return lapseDiff;
    return (a.card.progress?.dueAt || "").localeCompare(b.card.progress?.dueAt || "");
  });

  const totalDue = queue.filter(i => i.isDue).length;
  return {
    collectionName: targetCol,
    totalCards: queue.length,
    totalDue,
    deckCount,
    items: queue.slice(0, limit),
  };
}

function escapeCsvField(raw: unknown): string {
  const s = String(raw ?? "").replace(/\r\n/g, "\n");
  if (/[",\n]/.test(s)) return `"${s.replace(/"/g, '""')}"`;
  return s;
}

export function exportStudyDeckCsv(cards: StudyCardItem[]): Buffer {
  const header = ["Front", "Back", "Kind", "Tag", "Hint", "Explanation"].join(",");
  const rows = cards.map(c =>
    [
      escapeCsvField(c.front),
      escapeCsvField(c.back),
      escapeCsvField(c.kind),
      escapeCsvField(c.tag || ""),
      escapeCsvField(c.hint || ""),
      escapeCsvField(c.explanation || ""),
    ].join(","),
  );
  return Buffer.from([header, ...rows].join("\r\n") + "\r\n", "utf8");
}

export function exportStudyDeckApkg(deck: StudyDeckVariant, cards: StudyCardItem[]): Buffer {
  const tsv = cards
    .map(c => {
      const f = `${c.front}${c.frontLatex ? ` (${c.frontLatex})` : ""}`.replace(/[\t\r\n]+/g, " ");
      const b = `${c.back}${c.explanation ? ` — ${c.explanation}` : ""}`.replace(/[\t\r\n]+/g, " ");
      const t = (c.tag || deck.subject || "meeker").replace(/[\t\r\n\s]+/g, "_");
      return `${f}\t${b}\t${t}`;
    })
    .join("\n");

  const meta = {
    deckId: deck.id,
    title: deck.title,
    subject: deck.subject,
    exportedAt: new Date().toISOString(),
    cardCount: cards.length,
    cards: cards.map(c => ({
      id: c.id,
      kind: c.kind,
      front: c.front,
      back: c.back,
      tag: c.tag,
      occlusionMasks: c.occlusionMasks,
      progress: c.progress,
    })),
  };

  return buildZipArchive([
    { name: "collection.json", data: JSON.stringify(meta, null, 2) },
    { name: "cards.tsv", data: tsv },
    { name: "media", data: "{}" },
    {
      name: "README.txt",
      data: `Meeker Study Deck Export: ${deck.title}\nCards: ${cards.length}\nImport cards.tsv into Anki (Tab-separated, 3 fields: Front, Back, Tags) or inspect collection.json.\n`,
    },
  ]);
}

// ---- 8. Offline Self-Checks ------------------------------------------------

if (import.meta.url && process.argv[1] === fileURLToPath(import.meta.url)) {
  (async () => {
    const t0 = new Date("2026-12-29T12:00:00.000Z");

    // 1. SM-2 Initial progress & transitions
    const init = createInitialCardProgress(t0);
    assert.equal(init.easeFactor, 2.5);
    assert.equal(init.intervalDays, 0);
    assert.equal(init.repetitions, 0);
    assert.equal(init.lapses, 0);
    assert.equal(init.dueAt, t0.toISOString());

    // First "good" -> 1 day, rep 1
    const g1 = computeSm2Schedule(init, "good", t0);
    assert.equal(g1.repetitions, 1);
    assert.equal(g1.intervalDays, 1);
    assert.equal(g1.easeFactor, 2.5);
    assert.equal(g1.lastRating, "good");
    assert.equal(Date.parse(g1.dueAt) - t0.getTime(), DAY_MS);

    // Second "good" -> 3 days, rep 2
    const t1 = new Date(t0.getTime() + DAY_MS);
    const g2 = computeSm2Schedule(g1, "good", t1);
    assert.equal(g2.repetitions, 2);
    assert.equal(g2.intervalDays, 3);
    assert.equal(Date.parse(g2.dueAt) - t1.getTime(), 3 * DAY_MS);

    // Third "good" -> round(3 * 2.5) = 8 days, rep 3
    const t2 = new Date(t1.getTime() + 3 * DAY_MS);
    const g3 = computeSm2Schedule(g2, "good", t2);
    assert.equal(g3.repetitions, 3);
    assert.equal(g3.intervalDays, 8);

    // "hard" from new -> 0.5 days (12h), ef = 2.35
    const h0 = computeSm2Schedule(init, "hard", t0);
    assert.equal(h0.intervalDays, 0.5);
    assert.equal(h0.repetitions, 1);
    assert.equal(h0.easeFactor, 2.35);
    assert.equal(Date.parse(h0.dueAt) - t0.getTime(), 12 * 3_600_000);

    // "hard" from rep >= 1 -> max(1, round(8 * 1.2)) = 10 days
    const h3 = computeSm2Schedule(g3, "hard", t2);
    assert.equal(h3.intervalDays, 10);
    assert.equal(h3.repetitions, 4);
    assert.equal(h3.easeFactor, 2.35);

    // "easy" from new -> 4 days, ef = 2.65
    const e0 = computeSm2Schedule(init, "easy", t0);
    assert.equal(e0.intervalDays, 4);
    assert.equal(e0.repetitions, 1);
    assert.equal(e0.easeFactor, 2.65);

    // "easy" from rep >= 1 -> round(max(4, 8 * 2.5 * 1.3)) = 26 days, capped at 180
    const e3 = computeSm2Schedule(g3, "easy", t2);
    assert.equal(e3.intervalDays, 26);
    assert.equal(e3.easeFactor, 2.65);
    const capped = computeSm2Schedule({ ...e3, intervalDays: 150, easeFactor: 2.95 }, "easy", t2);
    assert.equal(capped.intervalDays, 180, "SM-2 interval must cap at 180 days");
    assert.equal(capped.easeFactor, 3.0, "SM-2 easeFactor must cap at 3.0");

    // "again" -> reset reps = 0, lapses += 1, interval = 0, due in 10 minutes, ef min 1.3
    const a1 = computeSm2Schedule(g3, "again", t2);
    assert.equal(a1.repetitions, 0);
    assert.equal(a1.lapses, 1);
    assert.equal(a1.intervalDays, 0);
    assert.equal(a1.easeFactor, 2.3);
    assert.equal(Date.parse(a1.dueAt) - t2.getTime(), TEN_MINUTES_MS);
    const floored = computeSm2Schedule({ ...a1, easeFactor: 1.35 }, "again", t2);
    assert.equal(floored.easeFactor, 1.3, "SM-2 easeFactor must floor at 1.3");

    // 2. computeDeckStats
    const sampleCards: StudyCardItem[] = [
      {
        id: "card_1",
        kind: "formula",
        front: "Write the formula and charge for sulfate: $\\ce{SO4^{2-}}$ vs <script>alert(1)</script>",
        frontLatex: "\\ce{2 H2(g) + O2(g) -> 2 H2O(l)}",
        back: "Sulfate is $\\ce{SO4^{2-}}$ and ammonium is \\ce{NH4+}.",
        backLatex: "\\ce{SO4^{2-}}",
        hint: "Four oxygens, $-2$ charge",
        explanation: "Polyatomic oxyanions ending in -ate have one more O than -ite.",
        tag: "Polyatomic Ions",
        progress: init, // due now
      },
      {
        id: "card_2",
        kind: "cloze",
        front: "Adult CPR chest compression depth is {{2 to 2.4 inches}} at {{100–120/min}}.",
        back: "2–2.4 inches (5–6 cm) at 100–120 compressions/min",
        protocolStandard: "AHA 2025 BLS",
        tag: "Adult CPR",
        progress: g2, // due in 3 days from t1 (mastered: reps=2, interval=3)
      },
      {
        id: "card_3",
        kind: "multiple_choice",
        front: "What is $\\sin(\\frac{5\\pi}{6})$? </script><img src=x onerror=alert(2)>",
        back: "$\\dfrac{1}{2}$",
        choices: ["$-\\dfrac{1}{2}$", "$\\dfrac{1}{2}$", "$\\dfrac{\\sqrt{3}}{2}$", "$-\\dfrac{\\sqrt{3}}{2}$"],
        correctChoiceIndex: 1,
        explanation: "In Quadrant II, sine is positive and the reference angle is $\\frac{\\pi}{6}$.",
        tag: "Unit Circle",
        progress: { ...init, dueAt: "not-a-valid-date" }, // invalid dueAt counts as due
      },
    ];

    const stats = computeDeckStats(sampleCards, t0);
    assert.equal(stats.cardCount, 3);
    assert.equal(stats.dueCount, 2, "card_1 (due now) and card_3 (invalid dueAt) must count as due");
    assert.equal(stats.masteredCount, 1, "card_2 (reps=2, interval=3) must count as mastered");

    // 3. Chemistry MathML verification
    const chemHtml = renderStudyMathProseToHtml("Balance $\\ce{2 H2(g) + O2(g) -> 2 H2O(l)}$ and \\ce{SO4^{2-}}");
    assert.ok(chemHtml.includes("<math xmlns=\"http://www.w3.org/1998/Math/MathML\""), "Chemistry prose must render MathML");
    assert.ok(!chemHtml.includes("<mtext>ce</mtext>"), "mhchem \\ce must never leak literal 'ce' into MathML");
    assert.ok(chemHtml.includes("→"), "Chemistry reaction arrow must render cleanly");

    // 4. Interactive HTML rendering (XSS escaping, MathML, SM-2 buttons, review endpoint, CSP nonce)
    const demoDeck: StudyDeckVariant = {
      id: "deck_demo_1",
      title: "Gen Chem Exam 2 <script>alert('title')</script>",
      subtitle: "Ions, stoichiometry & unit circle",
      subject: "chemistry",
      visualThemeId: "editorial_magazine",
      visualThemeName: "Editorial Magazine",
      cardCount: 3,
      dueCount: 2,
      masteredCount: 1,
      cardsAssetId: "sdeck-deck_demo_1-cards",
      htmlAssetId: "sdeck-deck_demo_1-html",
      thumbnailAssetId: "sdeck-deck_demo_1-thumb",
      protocolStandard: "CHEM 101",
      createdAt: t0.toISOString(),
      updatedAt: t0.toISOString(),
    };

    const html = renderStudyDeckInteractiveHtml({
      deck: demoDeck,
      cards: sampleCards,
      reportTitle: "Chemistry Study Pack",
      shareToken: "ab".repeat(32),
      allowStudentSync: true,
      reviewEndpoint: "/r/testtoken/deck/review",
      cspNonce: "nonce12345",
    });

    assert.ok(!html.includes("<script>alert("), "Raw <script> XSS payload must be escaped");
    assert.ok(!html.includes("</script><img"), "Embedded JSON must escape closing </script> tags");
    assert.ok(html.includes("&lt;script&gt;alert("), "Escaped HTML entities should appear safely");
    assert.ok(html.includes("<math xmlns=\"http://www.w3.org/1998/Math/MathML\""), "MathML must be pre-rendered into deck HTML");
    assert.ok(html.includes('data-rating="again"') && html.includes('data-rating="hard"') && html.includes('data-rating="good"') && html.includes('data-rating="easy"'), "All 4 SM-2 rating buttons must render");
    assert.ok(html.includes("/r/testtoken/deck/review"), "Review sync endpoint must be wired when allowStudentSync is true");
    assert.ok(html.includes('nonce="nonce12345"'), "CSP nonce attribute must attach to inline script");
    assert.ok(html.includes("Live Tutor Sync On"), "Sync indicator should show active sync");

    // 5. Thumbnail SVG check
    const svg = renderStudyDeckThumbnailSvg(demoDeck);
    assert.ok(svg.startsWith("<svg ") && svg.endsWith("</svg>"), "Thumbnail must be valid SVG");
    assert.ok(!svg.includes("<script>alert("), "Thumbnail SVG must escape title XSS");
    assert.ok(svg.includes("CHEMISTRY · 3 CARDS"), "Thumbnail must show subject and card count");

    // 6. Store persistence, review recording & course-wide due summary via InMemoryStore
    const memStore = new InMemoryStore();
    const uid = "user_study_test";
    const item = await memStore.upsertActionItem({
      id: "act_chem_1",
      userId: uid,
      sessionId: "sess_1",
      kind: "searchQuery",
      title: "CHEM 101 Midterm Prep",
      notes: "Polyatomic ions and stoichiometry",
      status: "completed",
      uncertain: false,
      explicitCommand: true,
      collectionName: "CHEM 101",
      whitePaperId: "wp_chem_1",
      createdAt: t0.toISOString(),
      updatedAt: t0.toISOString(),
    });
    await memStore.upsertWhitePaperReport({
      id: "wp_chem_1",
      userId: uid,
      actionItemId: item.id,
      query: "CHEM 101 Polyatomic Ions",
      title: "CHEM 101 Polyatomic Ions & Stoichiometry",
      abstract: "Essential exam review",
      markdown: "## Ions\nSulfate is SO4^2-.",
      sources: [],
      assets: [],
      style: "editorial",
      engine: "adk",
      status: "completed",
      stageLabel: "Complete",
      progressPercent: 100,
      wordCount: 120,
      estimatedReadMinutes: 1,
      createdAt: t0.toISOString(),
      updatedAt: t0.toISOString(),
    });

    const syncEvents: UserSyncEvent[] = [];
    const unsub = subscribeToUserSyncEvents(uid, ev => syncEvents.push(ev));
    try {
      const createdVariant = await generateStudyDeckForReport({
        store: memStore,
        userId: uid,
        reportId: "wp_chem_1",
        subject: "chemistry",
        cardsOverride: sampleCards.map(({ progress: _p, ...rest }) => rest),
      });

      assert.equal(createdVariant.subject, "chemistry");
      assert.equal(createdVariant.cardCount, 3);
      assert.equal(createdVariant.dueCount, 3);
      assert.equal(getAllowedStudyDeckAssetIds(createdVariant).length, 3);

      const loaded = await loadStudyDeckCards({
        store: memStore,
        userId: uid,
        reportId: "wp_chem_1",
      });
      assert.ok(loaded && loaded.cards.length === 3, "loadStudyDeckCards must load persisted JSON cards");

      const reviewed = await recordStudyCardReview({
        store: memStore,
        userId: uid,
        reportId: "wp_chem_1",
        cardId: "card_1",
        rating: "good",
      });
      assert.equal(reviewed.card.progress.repetitions, 1);
      assert.equal(reviewed.card.progress.intervalDays, 1);
      assert.equal(reviewed.variant.dueCount, 2, "Reviewing card_1 as good should reduce dueCount from 3 to 2");

      const updatedItem = await memStore.getActionItem(uid, item.id);
      assert.equal(updatedItem?.studyDeckDueCount, 2, "ActionItemRecord.studyDeckDueCount must stay in sync");
      assert.ok(syncEvents.some(e => e.type === "report_update"), "report_update sync event must fire");
      assert.ok(syncEvents.some(e => e.type === "action_upsert"), "action_upsert sync event must fire");

      const summary = await collectDueStudyDecksSummary({ store: memStore, userId: uid });
      assert.equal(summary.totalDecks, 1);
      assert.equal(summary.totalDueCards, 2);
      assert.equal(summary.topDecks[0].collectionName, "CHEM 101");
      assert.equal(summary.topDecks[0].dueCount, 2);

      // PERF-1: Concurrent reviews serialize without clobbering cards.json, skip redundant HTML writes,
      // recover cleanly after rejected reviews, and aggregate multi-variant totals consistently.
      const savedAssetIds: string[] = [];
      const origSaveBlob = memStore.saveWhitePaperAssetBlob.bind(memStore);
      const origGetBlob = memStore.getWhitePaperAssetBlob.bind(memStore);
      memStore.saveWhitePaperAssetBlob = async (u, r, b) => {
        savedAssetIds.push(b.assetId);
        return origSaveBlob(u, r, b);
      };
      memStore.getWhitePaperAssetBlob = async (u, r, a) => {
        await new Promise(resolve => setTimeout(resolve, 12));
        return origGetBlob(u, r, a);
      };
      try {
        const [r2, r3] = await Promise.all([
          recordStudyCardReview({ store: memStore, userId: uid, reportId: "wp_chem_1", cardId: "card_2", rating: "good" }),
          recordStudyCardReview({ store: memStore, userId: uid, reportId: "wp_chem_1", cardId: "card_3", rating: "easy" }),
        ]);
        assert.equal(r2.card.progress.repetitions, 1);
        assert.equal(r3.card.progress.repetitions, 1);
        assert.equal(savedAssetIds.length, 2, "Must write exactly 1 blob (cards.json) per review without htmlAssetId");
        assert.ok(
          savedAssetIds.every(id => id === createdVariant.cardsAssetId),
          "Review writes must target only cardsAssetId (skipping unused htmlAssetId rebuilds)",
        );
        const afterConcurrent = await loadStudyDeckCards({ store: memStore, userId: uid, reportId: "wp_chem_1" });
        const c2 = afterConcurrent?.cards.find(c => c.id === "card_2");
        const c3 = afterConcurrent?.cards.find(c => c.id === "card_3");
        assert.equal(c2?.progress.repetitions, 1, "Concurrent review for card_2 must not be overwritten by card_3");
        assert.equal(c3?.progress.repetitions, 1, "Concurrent review for card_3 must persist");
        assert.equal(afterConcurrent?.variant.dueCount, 0);

        // Rejected review must not poison the per-deck lock for subsequent reviews
        await assert.rejects(
          () => recordStudyCardReview({ store: memStore, userId: uid, reportId: "wp_chem_1", cardId: "missing_card", rating: "good" }),
          /not found/,
        );
        const afterRecovery = await recordStudyCardReview({
          store: memStore,
          userId: uid,
          reportId: "wp_chem_1",
          cardId: "card_2",
          rating: "again",
        });
        assert.equal(afterRecovery.card.progress.repetitions, 0, "Queue must recover cleanly after a rejected review");
        assert.equal(afterRecovery.card.progress.lapses, 1, "Rating again must record a lapse after queue recovery");
      } finally {
        memStore.saveWhitePaperAssetBlob = origSaveBlob;
        memStore.getWhitePaperAssetBlob = origGetBlob;
      }

      // Multi-variant aggregation: adding a 2nd & 3rd deck sums cardCount & dueCount across all variants
      const secondVariant = await generateStudyDeckForReport({
        store: memStore,
        userId: uid,
        reportId: "wp_chem_1",
        subject: "chemistry",
        force: true,
        cardsOverride: sampleCards.slice(0, 2).map(({ progress: _p, ...rest }) => rest),
      });
      const thirdVariant = await generateStudyDeckForReport({
        store: memStore,
        userId: uid,
        reportId: "wp_chem_1",
        subject: "chemistry",
        force: true,
        cardsOverride: sampleCards.slice(0, 2).map(({ progress: _p, ...rest }) => rest),
      });
      const multiReport = await memStore.getWhitePaperReport(uid, "wp_chem_1");
      const multiItem = await memStore.getActionItem(uid, item.id);
      assert.equal(multiReport?.studyDeckVariants?.length, 3);
      assert.equal(multiReport?.studyDeckCardCount, 7, "studyDeckCardCount must aggregate across all variants (3 + 2 + 2)");
      assert.equal(multiReport?.studyDeckDueCount, 4, "studyDeckDueCount must aggregate across all variants (0 + 2 + 2)");
      assert.equal(multiItem?.studyDeckCardCount, 7);
      assert.equal(multiItem?.studyDeckDueCount, 4);

      await recordStudyCardReview({
        store: memStore,
        userId: uid,
        reportId: "wp_chem_1",
        variantId: secondVariant.id,
        cardId: "card_1",
        rating: "good",
      });
      const afterMultiReview = await memStore.getWhitePaperReport(uid, "wp_chem_1");
      const afterMultiItem = await memStore.getActionItem(uid, item.id);
      assert.equal(afterMultiReview?.studyDeckCardCount, 7);
      assert.equal(afterMultiReview?.studyDeckDueCount, 3, "Reviewing non-active variant 2 must update aggregated dueCount across all variants");
      assert.equal(afterMultiItem?.studyDeckDueCount, 3);
      assert.equal(afterMultiReview?.studyDeckActiveVariantId, thirdVariant.id);

      // REL-2: Cache hit after queued status write must restore completed (100%) and emit report_update
      const beforeCacheHit = await memStore.getWhitePaperReport(uid, "wp_chem_1");
      assert.ok(beforeCacheHit);
      await memStore.upsertWhitePaperReport({
        ...beforeCacheHit!,
        studyDeckStatus: "queued",
        studyDeckProgress: 8,
        studyDeckStage: "Preparing spaced-repetition flashcards...",
        studyDeckError: "stale error",
      });
      const eventsBeforeCacheHit = syncEvents.length;
      const matchedBefore = await findCachedStudyDeckVariant({
        store: memStore,
        userId: uid,
        report: (await memStore.getWhitePaperReport(uid, "wp_chem_1"))!,
        subject: "chemistry",
        force: false,
      });
      assert.ok(matchedBefore, "findCachedStudyDeckVariant must match existing completed deck with intact cardsAssetId");
      assert.equal(
        await findCachedStudyDeckVariant({
          store: memStore,
          userId: uid,
          report: (await memStore.getWhitePaperReport(uid, "wp_chem_1"))!,
          subject: "chemistry",
          force: true,
        }),
        null,
        "findCachedStudyDeckVariant must return null when force=true",
      );
      assert.equal(
        await findCachedStudyDeckVariant({
          store: memStore,
          userId: uid,
          report: (await memStore.getWhitePaperReport(uid, "wp_chem_1"))!,
          subject: "chemistry",
          instructions: "Focus only on acids",
        }),
        null,
        "findCachedStudyDeckVariant must return null when custom instructions are provided",
      );

      const cachedHitVariant = await generateStudyDeckForReport({
        store: memStore,
        userId: uid,
        reportId: "wp_chem_1",
        subject: "chemistry",
        force: false,
      });
      assert.equal(cachedHitVariant.id, matchedBefore!.id);
      const afterCacheHitReport = await memStore.getWhitePaperReport(uid, "wp_chem_1");
      const afterCacheHitItem = await memStore.getActionItem(uid, item.id);
      assert.equal(afterCacheHitReport?.studyDeckStatus, "completed", "Cache hit must restore studyDeckStatus='completed'");
      assert.equal(afterCacheHitReport?.studyDeckProgress, 100, "Cache hit must restore studyDeckProgress=100");
      assert.equal(afterCacheHitReport?.studyDeckError, undefined, "Cache hit must clear studyDeckError");
      assert.equal(afterCacheHitItem?.studyDeckStatus, "completed");
      assert.equal(afterCacheHitItem?.studyDeckProgress, 100);
      const newReportEvents = syncEvents.slice(eventsBeforeCacheHit).filter(e => e.type === "report_update");
      assert.ok(
        newReportEvents.some(e => e.type === "report_update" && e.report?.studyDeckStatus === "completed" && e.report?.studyDeckProgress === 100),
        "Cache hit must emit report_update SSE event with completed status and progress 100",
      );
    } finally {
      unsub();
    }

    // Study Deck v2 checks: exam-date SM-2 compression, occlusion normalization, CSV & .apkg export
    const examIn4Days = new Date(t2.getTime() + 4 * DAY_MS).toISOString();
    const compressedEasy = computeSm2Schedule(g3, "easy", t2, examIn4Days);
    assert.ok(compressedEasy.intervalDays <= 3, `Expected exam-compressed interval <= 3d, got ${compressedEasy.intervalDays}`);
    const occCard = normalizeLoadedCard(
      {
        id: "occ_1",
        kind: "occlusion",
        front: "Identify the masked chambers of the heart",
        back: "Left Ventricle & Right Atrium",
        occlusionMasks: [{ id: "m1", x: 0.2, y: 0.3, w: 0.25, h: 0.15, label: "Left Ventricle" }],
      },
      0,
      t0,
    );
    assert.equal(occCard?.kind, "occlusion");
    assert.equal(occCard?.occlusionMasks?.length, 1);
    const csvBuf = exportStudyDeckCsv([occCard!]);
    assert.ok(csvBuf.toString("utf8").includes("Left Ventricle"));
    const apkgBuf = exportStudyDeckApkg(
      {
        id: "dk_v2",
        title: "Anatomy Master",
        subject: "emergency_care",
        visualThemeId: "editorial_magazine",
        visualThemeName: "Editorial",
        cardCount: 1,
        dueCount: 1,
        masteredCount: 0,
        cardsAssetId: "c",
        createdAt: t0.toISOString(),
        updatedAt: t0.toISOString(),
      },
      [occCard!],
    );
    assert.equal(apkgBuf[0], 0x50);
    assert.equal(apkgBuf[1], 0x4b);

    // 7. Iter 101 PERF-1: Bounded parallel Study Deck blob reads in collectDueStudyDecksSummary
    //    and collectCourseStudyQueue (concurrency bound, fallback parity, filtering & deterministic sorting)
    assert.equal(STUDY_DECK_BLOB_READ_CONCURRENCY, 8);
    const liveNowMs = Date.now();
    const makeTimedCard = (
      id: string,
      dueAtMs: number,
      lapses = 0,
    ): StudyCardItem => ({
      id,
      kind: "qa",
      front: `Prompt for ${id}`,
      back: `Answer for ${id}`,
      progress: {
        easeFactor: 2.5,
        intervalDays: dueAtMs > liveNowMs ? 7 : 0,
        repetitions: dueAtMs > liveNowMs ? 2 : 0,
        lapses,
        dueAt: new Date(dueAtMs).toISOString(),
      },
    });
    const seedDeckFixture = async (opts: {
      store: InMemoryStore;
      userId: string;
      reportId: string;
      actionItemId: string;
      title: string;
      collectionName: string;
      actionStatus?: ActionItemRecord["status"];
      persistedDueCount: number;
      persistedCardCount: number;
      cardsAssetId?: string;
      blobData?: Buffer | null;
      updatedAtIso: string;
    }): Promise<void> => {
      const variantId = `deck_${opts.reportId}`;
      const cardsAssetId = opts.cardsAssetId ?? `sdeck-${variantId}-cards`;
      await opts.store.upsertActionItem({
        id: opts.actionItemId,
        userId: opts.userId,
        sessionId: "sess_bounded",
        kind: "searchQuery",
        title: opts.title,
        notes: "Bounded blob read check",
        status: opts.actionStatus ?? "completed",
        uncertain: false,
        explicitCommand: true,
        collectionName: opts.collectionName,
        whitePaperId: opts.reportId,
        createdAt: opts.updatedAtIso,
        updatedAt: opts.updatedAtIso,
      });
      await opts.store.upsertWhitePaperReport({
        id: opts.reportId,
        userId: opts.userId,
        actionItemId: opts.actionItemId,
        query: opts.title,
        title: opts.title,
        abstract: "Study deck fixture",
        markdown: "# Fixture",
        sources: [],
        assets: [],
        style: "editorial",
        engine: "adk",
        status: "completed",
        stageLabel: "Complete",
        progressPercent: 100,
        wordCount: 20,
        estimatedReadMinutes: 1,
        studyDeckStatus: "completed",
        studyDeckActiveVariantId: variantId,
        studyDeckCardCount: opts.persistedCardCount,
        studyDeckDueCount: opts.persistedDueCount,
        studyDeckVariants: [
          {
            id: variantId,
            title: opts.title,
            subtitle: "Bounded concurrency fixture",
            subject: "stem",
            visualThemeId: "editorial_magazine",
            visualThemeName: "Editorial Magazine",
            cardCount: opts.persistedCardCount,
            dueCount: opts.persistedDueCount,
            masteredCount: 0,
            cardsAssetId,
            htmlAssetId: `sdeck-${variantId}-html`,
            thumbnailAssetId: `sdeck-${variantId}-thumb`,
            createdAt: opts.updatedAtIso,
            updatedAt: opts.updatedAtIso,
          },
        ],
        createdAt: opts.updatedAtIso,
        updatedAt: opts.updatedAtIso,
      });
      if (cardsAssetId && opts.blobData !== null && opts.blobData !== undefined) {
        await opts.store.saveWhitePaperAssetBlob(opts.userId, opts.reportId, {
          assetId: cardsAssetId,
          fileName: "cards.json",
          mimeType: "application/json",
          data: opts.blobData,
        });
      }
    };

    // 7a. Acceptance 1: 12 seeded decks behind 25ms delayed blob spy -> bounded parallelism + exact live counts & sort order
    {
      const summaryStore = new InMemoryStore();
      const summaryUid = "user_bounded_summary";
      const deckSpecs = [
        { id: "wp_b01", title: "Delta Metabolism", due: 1, future: 2 },
        { id: "wp_b02", title: "Beta Enzymes", due: 4, future: 1 },
        { id: "wp_b03", title: "Kappa Ecology", due: 0, future: 3 },
        { id: "wp_b04", title: "Gamma Mitosis", due: 3, future: 1 },
        { id: "wp_b05", title: "Alpha Cell Cycle", due: 4, future: 1 },
        { id: "wp_b06", title: "Zeta Genetics", due: 3, future: 3 },
        { id: "wp_b07", title: "Theta Osmosis", due: 2, future: 0 },
        { id: "wp_b08", title: "Eta Meiosis", due: 2, future: 2 },
        { id: "wp_b09", title: "Iota Transcription", due: 1, future: 4 },
        { id: "wp_b10", title: "Lambda Evolution", due: 0, future: 1 },
        { id: "wp_b11", title: "Epsilon Replication", due: 1, future: 2 },
        { id: "wp_b12", title: "Mu Homeostasis", due: 0, future: 2 },
      ];
      for (let i = 0; i < deckSpecs.length; i++) {
        const spec = deckSpecs[i];
        const cards: StudyCardItem[] = [];
        for (let d = 0; d < spec.due; d++) {
          cards.push(makeTimedCard(`${spec.id}_due_${d}`, liveNowMs - (d + 1) * 3_600_000));
        }
        for (let f = 0; f < spec.future; f++) {
          cards.push(makeTimedCard(`${spec.id}_fut_${f}`, liveNowMs + (f + 2) * DAY_MS));
        }
        await seedDeckFixture({
          store: summaryStore,
          userId: summaryUid,
          reportId: spec.id,
          actionItemId: `act_${spec.id}`,
          title: spec.title,
          collectionName: "BIO 101",
          persistedDueCount: 99,
          persistedCardCount: 99,
          blobData: Buffer.from(JSON.stringify({ cards }), "utf8"),
          updatedAtIso: new Date(liveNowMs - i * 60_000).toISOString(),
        });
      }

      let activeInFlight = 0;
      let peakInFlight = 0;
      let totalBlobReads = 0;
      const origGetBlob = summaryStore.getWhitePaperAssetBlob.bind(summaryStore);
      summaryStore.getWhitePaperAssetBlob = async (u, r, a) => {
        totalBlobReads += 1;
        activeInFlight += 1;
        if (activeInFlight > peakInFlight) peakInFlight = activeInFlight;
        try {
          await new Promise(resolve => setTimeout(resolve, 25));
          return await origGetBlob(u, r, a);
        } finally {
          activeInFlight -= 1;
        }
      };

      const expectedTotalDue = deckSpecs.reduce((sum, s) => sum + s.due, 0);
      const expectedSortedIds = [...deckSpecs]
        .sort((a, b) => {
          if (b.due !== a.due) return b.due - a.due;
          const aCount = a.due + a.future;
          const bCount = b.due + b.future;
          if (bCount !== aCount) return bCount - aCount;
          return a.title.localeCompare(b.title);
        })
        .map(s => s.id);

      const boundedSummary = await collectDueStudyDecksSummary({
        store: summaryStore,
        userId: summaryUid,
      });
      assert.equal(boundedSummary.totalDecks, 12);
      assert.equal(boundedSummary.totalDueCards, expectedTotalDue);
      assert.equal(boundedSummary.topDecks.length, 12);
      assert.equal(totalBlobReads, 12);
      assert.equal(activeInFlight, 0);
      assert.ok(
        peakInFlight > 1,
        `Expected collectDueStudyDecksSummary to parallelize blob reads (peakInFlight > 1), got ${peakInFlight}`,
      );
      assert.ok(
        peakInFlight <= STUDY_DECK_BLOB_READ_CONCURRENCY,
        `Expected collectDueStudyDecksSummary peakInFlight <= ${STUDY_DECK_BLOB_READ_CONCURRENCY}, got ${peakInFlight}`,
      );
      assert.deepEqual(
        boundedSummary.topDecks.map(d => d.reportId),
        expectedSortedIds,
        "topDecks must preserve deterministic sort order (dueCount desc, cardCount desc, title asc)",
      );

      // Verify topDecks cap stays at 12 when a 13th deck is present
      await seedDeckFixture({
        store: summaryStore,
        userId: summaryUid,
        reportId: "wp_b13",
        actionItemId: "act_wp_b13",
        title: "Nu Extra Deck",
        collectionName: "BIO 101",
        persistedDueCount: 0,
        persistedCardCount: 1,
        blobData: Buffer.from(JSON.stringify({ cards: [makeTimedCard("wp_b13_fut_0", liveNowMs + 5 * DAY_MS)] }), "utf8"),
        updatedAtIso: new Date(liveNowMs - 13 * 60_000).toISOString(),
      });
      const cappedSummary = await collectDueStudyDecksSummary({
        store: summaryStore,
        userId: summaryUid,
      });
      assert.equal(cappedSummary.totalDecks, 13);
      assert.equal(cappedSummary.topDecks.length, 12, "topDecks must remain capped at 12");
    }

    // 7b. Acceptance 2: Rejecting, corrupt-JSON, null, and missing-cardsAssetId blobs preserve persisted counters
    {
      const fallbackStore = new InMemoryStore();
      const fallbackUid = "user_bounded_fallback";
      await seedDeckFixture({
        store: fallbackStore,
        userId: fallbackUid,
        reportId: "wp_fb_valid_a",
        actionItemId: "act_fb_valid_a",
        title: "Valid Deck A",
        collectionName: "CHEM 201",
        persistedDueCount: 0,
        persistedCardCount: 0,
        blobData: Buffer.from(
          JSON.stringify({
            cards: [
              makeTimedCard("fb_a_1", liveNowMs - 2 * 3_600_000),
              makeTimedCard("fb_a_2", liveNowMs - 3_600_000),
              makeTimedCard("fb_a_3", liveNowMs + 4 * DAY_MS),
            ],
          }),
          "utf8",
        ),
        updatedAtIso: new Date(liveNowMs - 10_000).toISOString(),
      });
      await seedDeckFixture({
        store: fallbackStore,
        userId: fallbackUid,
        reportId: "wp_fb_valid_b",
        actionItemId: "act_fb_valid_b",
        title: "Valid Deck B",
        collectionName: "CHEM 201",
        persistedDueCount: 9,
        persistedCardCount: 9,
        blobData: Buffer.from(
          JSON.stringify({
            cards: [
              makeTimedCard("fb_b_1", liveNowMs - 3_600_000),
              makeTimedCard("fb_b_2", liveNowMs + 3 * DAY_MS),
            ],
          }),
          "utf8",
        ),
        updatedAtIso: new Date(liveNowMs - 20_000).toISOString(),
      });
      await seedDeckFixture({
        store: fallbackStore,
        userId: fallbackUid,
        reportId: "wp_fb_reject",
        actionItemId: "act_fb_reject",
        title: "Rejecting Blob Deck",
        collectionName: "CHEM 201",
        persistedDueCount: 5,
        persistedCardCount: 7,
        blobData: null,
        updatedAtIso: new Date(liveNowMs - 30_000).toISOString(),
      });
      await seedDeckFixture({
        store: fallbackStore,
        userId: fallbackUid,
        reportId: "wp_fb_corrupt",
        actionItemId: "act_fb_corrupt",
        title: "Corrupt JSON Deck",
        collectionName: "CHEM 201",
        persistedDueCount: 4,
        persistedCardCount: 6,
        blobData: Buffer.from("{not-valid-json", "utf8"),
        updatedAtIso: new Date(liveNowMs - 40_000).toISOString(),
      });
      await seedDeckFixture({
        store: fallbackStore,
        userId: fallbackUid,
        reportId: "wp_fb_no_asset",
        actionItemId: "act_fb_no_asset",
        title: "Missing AssetId Deck",
        collectionName: "CHEM 201",
        persistedDueCount: 3,
        persistedCardCount: 5,
        cardsAssetId: "",
        blobData: null,
        updatedAtIso: new Date(liveNowMs - 50_000).toISOString(),
      });
      await seedDeckFixture({
        store: fallbackStore,
        userId: fallbackUid,
        reportId: "wp_fb_null",
        actionItemId: "act_fb_null",
        title: "Null Blob Deck",
        collectionName: "CHEM 201",
        persistedDueCount: 2,
        persistedCardCount: 8,
        blobData: null,
        updatedAtIso: new Date(liveNowMs - 60_000).toISOString(),
      });

      const origGetBlob = fallbackStore.getWhitePaperAssetBlob.bind(fallbackStore);
      fallbackStore.getWhitePaperAssetBlob = async (u, r, a) => {
        if (r === "wp_fb_reject") {
          throw new Error("Simulated transient blob read error");
        }
        return origGetBlob(u, r, a);
      };

      const fbSummary = await collectDueStudyDecksSummary({
        store: fallbackStore,
        userId: fallbackUid,
      });
      assert.equal(fbSummary.totalDecks, 6);
      assert.equal(fbSummary.totalDueCards, 5 + 4 + 3 + 2 + 2 + 1);
      assert.deepEqual(
        fbSummary.topDecks.map(d => ({
          reportId: d.reportId,
          dueCount: d.dueCount,
          cardCount: d.cardCount,
        })),
        [
          { reportId: "wp_fb_reject", dueCount: 5, cardCount: 7 },
          { reportId: "wp_fb_corrupt", dueCount: 4, cardCount: 6 },
          { reportId: "wp_fb_no_asset", dueCount: 3, cardCount: 5 },
          { reportId: "wp_fb_null", dueCount: 2, cardCount: 8 },
          { reportId: "wp_fb_valid_a", dueCount: 2, cardCount: 3 },
          { reportId: "wp_fb_valid_b", dueCount: 1, cardCount: 2 },
        ],
        "Fallback and live decks must resolve without throwing and preserve exact counters and sort order",
      );
    }

    // 7c. Acceptance 3: collectCourseStudyQueue bounded concurrency, dismissed/undone exclusion,
    //     rejecting/corrupt blob skipping, limit cap, and deterministic (isDue desc, lapses desc, dueAt asc) sort
    {
      const queueStore = new InMemoryStore();
      const queueUid = "user_bounded_queue";
      const expectedQueueCards: Array<{ cardId: string; isDue: boolean; lapses: number; dueAt: string }> = [];

      for (let i = 0; i < 12; i++) {
        const reportId = `wp_phys_${String(i + 1).padStart(2, "0")}`;
        const dueLapses = i % 4;
        const dueAtMs = liveNowMs - (12 - i) * 3_600_000;
        const futureLapses = (11 - i) % 3;
        const futureAtMs = liveNowMs + (i + 2) * DAY_MS;
        const dueCard = makeTimedCard(`${reportId}_due`, dueAtMs, dueLapses);
        const futureCard = makeTimedCard(`${reportId}_fut`, futureAtMs, futureLapses);
        expectedQueueCards.push(
          { cardId: dueCard.id, isDue: true, lapses: dueLapses, dueAt: dueCard.progress.dueAt },
          { cardId: futureCard.id, isDue: false, lapses: futureLapses, dueAt: futureCard.progress.dueAt },
        );
        await seedDeckFixture({
          store: queueStore,
          userId: queueUid,
          reportId,
          actionItemId: `act_${reportId}`,
          title: `Physics Deck ${i + 1}`,
          collectionName: "PHYS 201",
          persistedDueCount: 1,
          persistedCardCount: 2,
          blobData: Buffer.from(JSON.stringify({ cards: [dueCard, futureCard] }), "utf8"),
          updatedAtIso: new Date(liveNowMs - i * 60_000).toISOString(),
        });
      }

      // Dismissed and undone action items must be excluded completely
      await seedDeckFixture({
        store: queueStore,
        userId: queueUid,
        reportId: "wp_phys_dismissed",
        actionItemId: "act_wp_phys_dismissed",
        title: "Dismissed Physics Deck",
        collectionName: "PHYS 201",
        actionStatus: "dismissed",
        persistedDueCount: 2,
        persistedCardCount: 2,
        blobData: Buffer.from(
          JSON.stringify({
            cards: [
              makeTimedCard("dismissed_card_1", liveNowMs - 24 * 3_600_000, 99),
              makeTimedCard("dismissed_card_2", liveNowMs - 23 * 3_600_000, 98),
            ],
          }),
          "utf8",
        ),
        updatedAtIso: new Date(liveNowMs - 13 * 60_000).toISOString(),
      });
      await seedDeckFixture({
        store: queueStore,
        userId: queueUid,
        reportId: "wp_phys_undone",
        actionItemId: "act_wp_phys_undone",
        title: "Undone Physics Deck",
        collectionName: "PHYS 201",
        actionStatus: "undone",
        persistedDueCount: 1,
        persistedCardCount: 1,
        blobData: Buffer.from(
          JSON.stringify({ cards: [makeTimedCard("undone_card_1", liveNowMs - 24 * 3_600_000, 97)] }),
          "utf8",
        ),
        updatedAtIso: new Date(liveNowMs - 14 * 60_000).toISOString(),
      });

      // Active deck whose blob read rejects must be silently skipped without aborting siblings
      await seedDeckFixture({
        store: queueStore,
        userId: queueUid,
        reportId: "wp_phys_reject",
        actionItemId: "act_wp_phys_reject",
        title: "Rejecting Physics Deck",
        collectionName: "PHYS 201",
        persistedDueCount: 3,
        persistedCardCount: 3,
        blobData: null,
        updatedAtIso: new Date(liveNowMs - 15 * 60_000).toISOString(),
      });

      // Active deck with corrupt JSON blob must be silently skipped
      await seedDeckFixture({
        store: queueStore,
        userId: queueUid,
        reportId: "wp_phys_corrupt",
        actionItemId: "act_wp_phys_corrupt",
        title: "Corrupt Physics Deck",
        collectionName: "PHYS 201",
        persistedDueCount: 2,
        persistedCardCount: 2,
        blobData: Buffer.from("<<<corrupt-json>>>", "utf8"),
        updatedAtIso: new Date(liveNowMs - 16 * 60_000).toISOString(),
      });

      let activeInFlight = 0;
      let peakInFlight = 0;
      const requestedReportIds = new Set<string>();
      const origGetBlob = queueStore.getWhitePaperAssetBlob.bind(queueStore);
      queueStore.getWhitePaperAssetBlob = async (u, r, a) => {
        requestedReportIds.add(r);
        activeInFlight += 1;
        if (activeInFlight > peakInFlight) peakInFlight = activeInFlight;
        try {
          await new Promise(resolve => setTimeout(resolve, 25));
          if (r === "wp_phys_reject") {
            throw new Error("Simulated course queue blob rejection");
          }
          return await origGetBlob(u, r, a);
        } finally {
          activeInFlight -= 1;
        }
      };

      const queueLimit = 15;
      const courseQueue = await collectCourseStudyQueue({
        store: queueStore,
        userId: queueUid,
        collectionName: "  PHYS 201  ",
        limit: queueLimit,
      });

      assert.equal(courseQueue.collectionName, "PHYS 201");
      assert.equal(courseQueue.deckCount, 12, "deckCount must include only readable active decks");
      assert.equal(courseQueue.totalCards, 24);
      assert.equal(courseQueue.totalDue, 12);
      assert.equal(courseQueue.items.length, queueLimit, "items must be capped to requested limit");
      assert.equal(activeInFlight, 0);
      assert.ok(
        peakInFlight > 1,
        `Expected collectCourseStudyQueue to parallelize blob reads (peakInFlight > 1), got ${peakInFlight}`,
      );
      assert.ok(
        peakInFlight <= STUDY_DECK_BLOB_READ_CONCURRENCY,
        `Expected collectCourseStudyQueue peakInFlight <= ${STUDY_DECK_BLOB_READ_CONCURRENCY}, got ${peakInFlight}`,
      );
      assert.ok(!requestedReportIds.has("wp_phys_dismissed"), "Dismissed deck must be excluded before blob fetch");
      assert.ok(!requestedReportIds.has("wp_phys_undone"), "Undone deck must be excluded before blob fetch");
      assert.ok(requestedReportIds.has("wp_phys_reject"), "Rejecting active deck must be attempted and skipped");
      assert.ok(requestedReportIds.has("wp_phys_corrupt"), "Corrupt active deck must be attempted and skipped");

      const expectedSortedCardIds = [...expectedQueueCards]
        .sort((a, b) => {
          if (a.isDue !== b.isDue) return a.isDue ? -1 : 1;
          if (b.lapses !== a.lapses) return b.lapses - a.lapses;
          return a.dueAt.localeCompare(b.dueAt);
        })
        .slice(0, queueLimit)
        .map(c => c.cardId);

      assert.deepEqual(
        courseQueue.items.map(i => i.card.id),
        expectedSortedCardIds,
        "Queue items must be sorted by (isDue desc, lapses desc, dueAt asc) and capped to limit",
      );
      assert.ok(
        courseQueue.items.slice(0, 12).every(i => i.isDue),
        "All 12 due cards must precede non-due cards",
      );
      assert.ok(
        courseQueue.items.slice(12).every(i => !i.isDue),
        "Trailing items past due cards must be non-due cards",
      );
    }

    console.log(
      "study-deck-studio self-check ✓ (SM-2 transitions, exam-date compression, occlusion masks, CSV/.apkg exports, chemistry MathML, XSS-safe interactive HTML, SVG thumbnail, persistence, due summary & bounded parallel blob reads verified)",
    );
  })().catch(err => {
    console.error("study-deck-studio self-check FAILED:", err);
    process.exit(1);
  });
}
