// Meeker Week-1 Syllabus Auto-Importer.
// Accepts any course syllabus source (PDF, image, .docx, .pptx, text, Markdown, or URL),
// extracts structured course metadata, weekly topics, and exam/practical milestones via Gemini
// (ThinkingLevel.MEDIUM) with deterministic normalization and offline heuristic fallback,
// and in commit mode provisions the master Course Syllabus project + Firestore Calendar Events
// + Pre-Exam Study Sprint Tasks + optional Study Deck launch with real-time SSE sync.
// Self-check: TZ=UTC npx tsx src/services/syllabus-importer.ts
import assert from "node:assert/strict";
import crypto from "node:crypto";
import { fileURLToPath } from "node:url";
import { GoogleGenAI, ThinkingLevel } from "@google/genai";
import type {
  ActionItemRecord,
  SyllabusExamMilestone,
  SyllabusImportResult,
  TutorialSubject,
  UserSourceAttachment,
  UserSourceKind,
} from "../types";
import type { DataStore } from "./firebase";
import {
  decodeBase64Payload,
  detectBinarySourceMime,
  extractDocxArchive,
  extractPptxArchive,
  fetchSafeExternalUrl,
  ingestUserSourceToNewResearch,
  MAX_USER_SOURCE_BYTES,
  SourceIngestionError,
  stripHtmlToReadableText,
  type IngestSourceInput,
  type StudyDeckAutoLaunchOptions,
} from "./source-ingestion";
import { emitUserSyncEvent, subscribeToUserSyncEvents, type UserSyncEvent } from "./sync-events";
import { withRetry } from "../utils/resilience";
import { cleanJsonString } from "../utils/server-utils";

export type ConcreteCourseSubject = Exclude<TutorialSubject, "auto">;
export type SyllabusMilestoneKind = SyllabusExamMilestone["kind"];

const VALID_COURSE_SUBJECTS: ReadonlySet<ConcreteCourseSubject> = new Set([
  "math",
  "chemistry",
  "stem",
  "coding",
  "emergency_care",
  "film_media",
  "humanities",
]);

const MAJOR_EXAM_MILESTONE_KINDS: ReadonlySet<SyllabusMilestoneKind> = new Set([
  "exam",
  "midterm",
  "final",
  "practical",
]);

const MILESTONE_SEVERITY_RANK: Readonly<Record<SyllabusMilestoneKind, number>> = Object.freeze({
  final: 0,
  midterm: 1,
  exam: 2,
  practical: 3,
  project: 4,
  quiz: 5,
  deadline: 6,
});

const MAX_CALENDAR_EXAM_EVENTS = 15;
const MAX_SYLLABUS_TOPICS = 24;
const MAX_SYLLABUS_PROMPT_CHARS = 64_000;
const DEFAULT_STUDY_SPRINT_LEAD_DAYS = 3;

const PPTX_MIME = "application/vnd.openxmlformats-officedocument.presentationml.presentation";
const DOCX_MIME = "application/vnd.openxmlformats-officedocument.wordprocessingml.document";
const SYLLABUS_MODEL = process.env.GEMINI_MODEL || "gemini-4-hydrogen";

export interface ExtractedSyllabusInput {
  sourceKind: UserSourceKind;
  text: string;
  fileName?: string;
  url?: string;
  titleHint?: string;
  mimeType?: string;
  byteSize?: number;
  inlineBinary?: {
    mimeType: string;
    base64: string;
    byteSize: number;
  };
}

export interface RawParsedSyllabus {
  courseCode?: string;
  courseTitle?: string;
  courseName?: string;
  instructor?: string;
  meetingSchedule?: string;
  gradeRule?: string;
  protocolStandard?: string;
  detectedSubject?: string;
  examMilestones?: Array<{
    title?: string;
    date?: string;
    kind?: string;
    weightPercent?: number | string;
    notes?: string;
  }>;
  topics?: string[];
  summary?: string;
  syllabusMarkdown?: string;
}

export interface ImportCourseSyllabusParams {
  store: DataStore;
  userId: string;
  input: IngestSourceInput;
  courseNameOverride?: string;
  timeZone?: string;
  createStudyDeck?: boolean;
  previewOnly?: boolean;
  /** Optional clock override for deterministic date resolution in tests. */
  now?: Date;
  /** Optional extraction override for offline/unit testing. */
  extractSyllabusOverride?: (extracted: ExtractedSyllabusInput) => Promise<RawParsedSyllabus>;
  /** Optional Study Deck launcher override for offline/unit testing. */
  launchStudyDeckOverride?: (opts: StudyDeckAutoLaunchOptions) => Promise<unknown>;
}

// ---- 1. Pure Normalization, Date Math & Subject Inference Helpers ----------

function cleanLine(raw: unknown, maxLen: number): string {
  if (typeof raw !== "string") return "";
  return raw
    .replace(/[\u0000-\u001F\u007F]/g, " ")
    .replace(/\s+/g, " ")
    .trim()
    .slice(0, maxLen);
}

function createGenAIClient(): GoogleGenAI {
  const useVertex = process.env.GOOGLE_GENAI_USE_VERTEXAI !== "false";
  if (useVertex) {
    const project = process.env.GOOGLE_CLOUD_PROJECT || process.env.FIREBASE_PROJECT_ID || "";
    const location = process.env.GOOGLE_CLOUD_LOCATION || "global";
    return new GoogleGenAI({ vertexai: true, project, location, httpOptions: { timeout: 90_000 } });
  }
  return new GoogleGenAI({ apiKey: process.env.GEMINI_API_KEY, httpOptions: { timeout: 90_000 } });
}

function pad2(n: number): string {
  return String(n).padStart(2, "0");
}

export function isValidYmd(ymd: string): boolean {
  const m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(ymd);
  if (!m) return false;
  const year = Number(m[1]);
  const month = Number(m[2]);
  const day = Number(m[3]);
  if (year < 1970 || year > 2100 || month < 1 || month > 12 || day < 1 || day > 31) return false;
  const dt = new Date(Date.UTC(year, month - 1, day));
  return (
    dt.getUTCFullYear() === year
    && dt.getUTCMonth() === month - 1
    && dt.getUTCDate() === day
  );
}

function formatUtcYmd(year: number, month: number, day: number): string | null {
  const ymd = `${String(year).padStart(4, "0")}-${pad2(month)}-${pad2(day)}`;
  return isValidYmd(ymd) ? ymd : null;
}

export function localYmdForTimeZone(date: Date, timeZone?: string): string {
  const tz = (timeZone || "").trim() || "UTC";
  try {
    const parts = new Intl.DateTimeFormat("en-US", {
      timeZone: tz,
      year: "numeric",
      month: "2-digit",
      day: "2-digit",
    }).formatToParts(date);
    const y = parts.find(p => p.type === "year")?.value;
    const m = parts.find(p => p.type === "month")?.value;
    const d = parts.find(p => p.type === "day")?.value;
    if (y && m && d) {
      const candidate = `${y}-${m}-${d}`;
      if (isValidYmd(candidate)) return candidate;
    }
  } catch {
    // Fall back cleanly to UTC if timeZone string is invalid
  }
  return date.toISOString().slice(0, 10);
}

export function addCalendarDaysYmd(ymd: string, deltaDays: number): string | null {
  if (!isValidYmd(ymd) || !Number.isInteger(deltaDays)) return null;
  const [y, m, d] = ymd.split("-").map(Number);
  const shifted = new Date(Date.UTC(y, m - 1, d + deltaDays));
  return `${shifted.getUTCFullYear()}-${pad2(shifted.getUTCMonth() + 1)}-${pad2(shifted.getUTCDate())}`;
}

const MONTH_NAME_MAP: Readonly<Record<string, number>> = Object.freeze({
  jan: 1,
  january: 1,
  feb: 2,
  february: 2,
  mar: 3,
  march: 3,
  apr: 4,
  april: 4,
  may: 5,
  jun: 6,
  june: 6,
  jul: 7,
  july: 7,
  aug: 8,
  august: 8,
  sep: 9,
  sept: 9,
  september: 9,
  oct: 10,
  october: 10,
  nov: 11,
  november: 11,
  dec: 12,
  december: 12,
});

function inferYearForMonthDay(month: number, day: number, referenceYmd: string): string | null {
  const refYear = Number(referenceYmd.slice(0, 4));
  const refMs = Date.parse(`${referenceYmd}T00:00:00Z`);
  // Try current reference year first; if date is >45 days in the past (e.g. importing Spring syllabus in Dec), roll to next year.
  const sameYear = formatUtcYmd(refYear, month, day);
  if (sameYear) {
    const sameMs = Date.parse(`${sameYear}T00:00:00Z`);
    const diffDays = (sameMs - refMs) / 86_400_000;
    if (diffDays >= -45) return sameYear;
  }
  const nextYear = formatUtcYmd(refYear + 1, month, day);
  return nextYear || sameYear;
}

function expandTwoDigitYear(rawYear: number): number {
  if (rawYear >= 100) return rawYear;
  return rawYear >= 70 ? 1900 + rawYear : 2000 + rawYear;
}

/**
 * Normalizes syllabus date strings ("2026-10-14", "Oct 14, 2026", "10/14/26", "Wed, Sept 24",
 * "Dec 14–18, 2026", "14 Oct 2026") to strict YYYY-MM-DD, returning null for vague/invalid dates.
 */
export function normalizeMilestoneDate(
  raw: string | undefined | null,
  opts?: { referenceDate?: Date; timeZone?: string },
): string | null {
  const cleaned = cleanLine(raw, 120);
  if (!cleaned) return null;
  if (/^(?:tba|tbd|to be announced|to be determined|n\/a|none|varies|ongoing|finals week)$/i.test(cleaned)) {
    return null;
  }

  const refDate = opts?.referenceDate ?? new Date();
  const referenceYmd = localYmdForTimeZone(refDate, opts?.timeZone);

  // 1. ISO date prefix: YYYY-MM-DD (optionally followed by T time or range)
  const isoMatch = cleaned.match(/(?:^|\D)(\d{4})-(\d{1,2})-(\d{1,2})(?=\D|$)/);
  if (isoMatch) {
    return formatUtcYmd(Number(isoMatch[1]), Number(isoMatch[2]), Number(isoMatch[3]));
  }

  // 2. Named month first: "Oct 14, 2026", "October 14th", "Dec 14–18, 2026", "Wed, Sept. 24"
  const monthFirstRe = /\b(jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|jun(?:e)?|jul(?:y)?|aug(?:ust)?|sep(?:t(?:ember)?)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)\.?\s+(\d{1,2})(?:st|nd|rd|th)?(?:\s*[-–—]\s*(?:(?:[a-z]+\.?\s+)?\d{1,2}(?:st|nd|rd|th)?))?(?:\s*,?\s*(\d{4}))?\b/i;
  const mf = cleaned.match(monthFirstRe);
  if (mf) {
    const month = MONTH_NAME_MAP[mf[1].toLowerCase()];
    const day = Number(mf[2]);
    if (month && day >= 1 && day <= 31) {
      if (mf[3]) return formatUtcYmd(Number(mf[3]), month, day);
      return inferYearForMonthDay(month, day, referenceYmd);
    }
  }

  // 3. Day first with named month: "14 Oct 2026", "14th October"
  const dayFirstRe = /\b(\d{1,2})(?:st|nd|rd|th)?\s+(jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|jun(?:e)?|jul(?:y)?|aug(?:ust)?|sep(?:t(?:ember)?)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)\.?(?:\s*,?\s*(\d{4}))?\b/i;
  const df = cleaned.match(dayFirstRe);
  if (df) {
    const day = Number(df[1]);
    const month = MONTH_NAME_MAP[df[2].toLowerCase()];
    if (month && day >= 1 && day <= 31) {
      if (df[3]) return formatUtcYmd(Number(df[3]), month, day);
      return inferYearForMonthDay(month, day, referenceYmd);
    }
  }

  // 4. US slash/dash numeric date: "10/14/2026", "10/14/26", "10-14-2026", "10/14"
  const slashFullRe = /\b(\d{1,2})[/-](\d{1,2})[/-](\d{2,4})\b/;
  const sf = cleaned.match(slashFullRe);
  if (sf) {
    const month = Number(sf[1]);
    const day = Number(sf[2]);
    const year = expandTwoDigitYear(Number(sf[3]));
    return formatUtcYmd(year, month, day);
  }

  const slashShortRe = /(?:^|[\s,(])(\d{1,2})\/(\d{1,2})(?=$|[\s,.)–—-])/;
  const ss = cleaned.match(slashShortRe);
  if (ss) {
    const month = Number(ss[1]);
    const day = Number(ss[2]);
    if (month >= 1 && month <= 12 && day >= 1 && day <= 31) {
      return inferYearForMonthDay(month, day, referenceYmd);
    }
  }

  return null;
}

/**
 * Computes the due date for a Pre-Exam Study Sprint task (default 3 days before the exam).
 * When referenceYmd is supplied and the exam is upcoming within < leadDays, clamps to referenceYmd
 * so the study sprint is scheduled for today instead of in the past.
 */
export function computePreExamSprintDate(
  examDateYmd: string,
  opts?: { leadDays?: number; referenceYmd?: string },
): string | null {
  if (!isValidYmd(examDateYmd)) return null;
  const leadDays = Math.max(0, Math.min(30, Math.floor(opts?.leadDays ?? DEFAULT_STUDY_SPRINT_LEAD_DAYS)));
  const computed = addCalendarDaysYmd(examDateYmd, -leadDays);
  if (!computed) return null;
  if (opts?.referenceYmd && isValidYmd(opts.referenceYmd)) {
    if (examDateYmd >= opts.referenceYmd && computed < opts.referenceYmd) {
      return opts.referenceYmd;
    }
  }
  return computed;
}

export function normalizeMilestoneKind(rawKind?: string, title?: string): SyllabusMilestoneKind {
  const combined = `${rawKind || ""} ${title || ""}`.toLowerCase();
  const direct = (rawKind || "").trim().toLowerCase();
  if (
    direct === "exam"
    || direct === "midterm"
    || direct === "final"
    || direct === "practical"
    || direct === "quiz"
    || direct === "project"
    || direct === "deadline"
  ) {
    return direct;
  }
  if (/\b(?:practical|checkoff|check-off|skills\s+exam|skills\s+test|lab\s+practical|osce|cpr\s+test|skills\s+assessment)\b/.test(combined)) {
    return "practical";
  }
  if (/\b(?:final\s+exam|final\s+assessment|comprehensive\s+final|cumulative\s+final|\bfinal\b)\b/.test(combined)) {
    if (/\b(?:paper|essay|project|presentation|portfolio|film\s+analysis)\b/.test(combined)) {
      return "project";
    }
    return "final";
  }
  if (/\b(?:midterm|mid-term)\b/.test(combined)) {
    return "midterm";
  }
  if (/\b(?:exam|test|unit\s+exam|hourly\s+exam|evening\s+exam)\b/.test(combined)) {
    return "exam";
  }
  if (/\b(?:quiz|quizzes)\b/.test(combined)) {
    return "quiz";
  }
  if (/\b(?:project|paper|essay|presentation|thesis|capstone|film\s+analysis|report|poster)\b/.test(combined)) {
    return "project";
  }
  return "deadline";
}

export function normalizeCourseCode(raw?: string): string | undefined {
  const cleaned = cleanLine(raw, 28).toUpperCase();
  if (!cleaned) return undefined;
  const match = cleaned.match(/^([A-Z]{2,6})\s*[-]?\s*(\d{1,4}[A-Z]?)$/);
  if (match) return `${match[1]} ${match[2]}`;
  return cleaned;
}

export function formatCourseDisplayName(params: {
  courseNameOverride?: string;
  courseCode?: string;
  courseTitle?: string;
  courseName?: string;
  fallbackTitle?: string;
}): string {
  const override = cleanLine(params.courseNameOverride, 64);
  if (override) return override;

  const code = normalizeCourseCode(params.courseCode);
  const title = cleanLine(params.courseTitle, 80);
  const explicitName = cleanLine(params.courseName, 64);

  if (code && title) {
    const titleStartsWithCode = title.toUpperCase().startsWith(code.toUpperCase());
    const combined = titleStartsWithCode ? title : `${code} — ${title}`;
    return cleanLine(combined, 64);
  }
  if (explicitName) return explicitName;
  if (code) return cleanLine(code, 64);
  if (title) return cleanLine(title, 64);
  return cleanLine(params.fallbackTitle, 64) || "Imported Course";
}

/**
 * Infers the canonical TutorialSubject from course code, title, protocol standard, text cues,
 * and optional AI classification (handles CHEM 110, MATH 26, KINES 303, GER 189N, etc.).
 */
export function inferCourseSubject(params: {
  courseCode?: string;
  courseTitle?: string;
  courseName?: string;
  protocolStandard?: string;
  text?: string;
  aiSubject?: string;
}): ConcreteCourseSubject {
  const headerBlob = [params.courseCode, params.courseTitle, params.courseName, params.protocolStandard]
    .filter(Boolean)
    .join(" ");
  const fullBlob = `${headerBlob}\n${(params.text || "").slice(0, 4_000)}`;
  const codeUpper = (params.courseCode || params.courseName || "").toUpperCase();

  // 1. High-specificity domain checks first (e.g. KINES 303 Emergency Care before generic KINES STEM)
  if (
    /\b(?:KINES\s*303|EMT\b|EMS\b|NURS\b|PARAMEDIC|AHA\s*BLS|ACLS|PALS|AMERICAN\s+HEART|AMERICAN\s+RED\s+CROSS|RED\s+CROSS|FIRST\s+AID|CPR\b|AED\b|EMERGENCY\s+(?:MEDICAL\s+)?CARE|TRAUMA\s+ASSESSMENT|BASIC\s+LIFE\s+SUPPORT|SKILLS\s+CHECKOFF)\b/i.test(
      headerBlob,
    )
    || /\b(?:AHA\s*BLS|AMERICAN\s+RED\s+CROSS|CHEST\s+COMPRESSIONS|RESCUE\s+BREATHS|TOURNIQUET|SPLINTING|SCENE\s+SIZE-?UP|PRIMARY\s+ASSESSMENT|EMERGENCY\s+MEDICAL\s+CARE)\b/i.test(
      fullBlob,
    )
  ) {
    return "emergency_care";
  }

  // 2. Chemistry
  if (
    /\b(?:CHEM|CHM|ORGO|BIOCHEM)\s*\d*/i.test(codeUpper)
    || /\b(?:CHEMICAL\s+PRINCIPLES|GENERAL\s+CHEMISTRY|ORGANIC\s+CHEMISTRY|PHYSICAL\s+CHEMISTRY|ANALYTICAL\s+CHEMISTRY|STOICHIOMETRY|THERMOCHEMISTRY|ELECTRON\s+CONFIGURATION|ACID-BASE\s+EQUILIBRIA|MOLARITY|TITRATION)\b/i.test(
      headerBlob,
    )
  ) {
    return "chemistry";
  }

  // 3. Mathematics & Statistics
  if (
    /\b(?:MATH|MTH|STAT|CALC|TRIG)\s*\d*/i.test(codeUpper)
    || /\b(?:TRIGONOMETRY|CALCULUS|LINEAR\s+ALGEBRA|DIFFERENTIAL\s+EQUATIONS|REAL\s+ANALYSIS|DISCRETE\s+MATH|COLLEGE\s+ALGEBRA|PRECALCULUS|PROBABILITY\s+AND\s+STATISTICS)\b/i.test(
      headerBlob,
    )
  ) {
    return "math";
  }

  // 4. Computer Science / Coding
  if (
    /\b(?:CMPSC|CPSC|CS|CSE|CIS|COMP|SWE|IST|DS)\s*\d+/i.test(codeUpper)
    || /\b(?:COMPUTER\s+SCIENCE|DATA\s+STRUCTURES|ALGORITHMS|SOFTWARE\s+ENGINEERING|PROGRAMMING|OPERATING\s+SYSTEMS|COMPILERS|PYTHON|JAVA|C\+\+|TYPESCRIPT|OBJECT-ORIENTED)\b/i.test(
      headerBlob,
    )
  ) {
    return "coding";
  }

  // 5. Film & Media Studies (including Interdomain courses like GER 189N German Film!)
  if (
    /\b(?:FILM|CINE|COMM|MEDIA|TV|SCREENWRITING)\s*\d*/i.test(codeUpper)
    || /\b(?:FILM|CINEMA|CINEMATOGRAPHY|SCREENPLAY|MISE-EN-SC[EÈ]NE|MONTAGE|DOCUMENTARY|TELEVISION|MEDIA\s+STUDIES|AUDIOVISUAL|BROADCAST|FILMMAKING|DIRECTOR|SCREENINGS)\b/i.test(
      headerBlob,
    )
    || (/\bGER\s*189N\b/i.test(codeUpper) && /\b(?:film|cinema|movie|screenings?|montage|director|weimar|media)\b/i.test(fullBlob))
  ) {
    return "film_media";
  }

  // 6. Respect valid AI subject classification when strong course-prefix rules above didn't force another domain
  const aiClean = (params.aiSubject || "").trim().toLowerCase() as ConcreteCourseSubject;
  if (VALID_COURSE_SUBJECTS.has(aiClean)) {
    return aiClean;
  }

  // 7. General STEM (Physics, Biology, Engineering, Kinesiology/Anatomy, Economics, Earth Sciences)
  if (
    /\b(?:PHYS|BIOL|BIO|BMB|MICRB|NEURO|ENGR|MECH|EE|BME|AERSP|ASTRO|GEOSC|EARTH|ECOL|KINES|ANAT|EXSC|ECON)\s*\d*/i.test(
      codeUpper,
    )
    || /\b(?:PHYSICS|BIOLOGY|ENGINEERING|THERMODYNAMICS|MECHANICS|CIRCUITS|GENETICS|ANATOMY|PHYSIOLOGY|BIOMECHANICS|MICROBIOLOGY|NEUROSCIENCE)\b/i.test(
      fullBlob,
    )
  ) {
    return "stem";
  }

  // 8. Secondary content signals when no header course code matched
  if (/\b(?:STOICHIOMETRY|MOLAR\s+MASS|VSEPR|IDEAL\s+GAS\s+LAW|HESS'?S\s+LAW)\b/i.test(fullBlob)) {
    return "chemistry";
  }
  if (/\b(?:DERIVATIVE|INTEGRAL|TRIGONOMETRIC\s+IDENTIT|UNIT\s+CIRCLE|EIGENVALUE|MATRIX)\b/i.test(fullBlob)) {
    return "math";
  }
  if (/\b(?:FILM\s+ANALYSIS|SCREENING\s+SCHEDULE|CINEMA|MISE-EN-SC[EÈ]NE|MONTAGE)\b/i.test(fullBlob)) {
    return "film_media";
  }
  if (/\b(?:BIG-O|RECURSION|GIT\s+REPOSITORY|UNIT\s+TESTS|COMPILER|RUNTIME\s+COMPLEXITY)\b/i.test(fullBlob)) {
    return "coding";
  }

  // 9. Humanities default (GER, HIST, ENGL, PHIL, SOC, POLI, ART, MUS, etc.)
  return "humanities";
}

function parseWeightPercent(raw: unknown): number | undefined {
  if (typeof raw === "number" && Number.isFinite(raw) && raw > 0 && raw <= 100) {
    return Math.round(raw * 10) / 10;
  }
  if (typeof raw === "string") {
    const m = raw.match(/(\d+(?:\.\d+)?)\s*%?/);
    if (m) {
      const n = Number(m[1]);
      if (Number.isFinite(n) && n > 0 && n <= 100) {
        return Math.round(n * 10) / 10;
      }
    }
  }
  return undefined;
}

// ---- 2. Input Extraction (PDF, Image, DOCX, PPTX, Text, Markdown, URL) -----

function hasZipHeader(buf: Buffer): boolean {
  if (!Buffer.isBuffer(buf) || buf.length < 4) return false;
  const sig = buf.readUInt32LE(0);
  return sig === 0x04034b50 || sig === 0x06054b50;
}

function sanitizeFileNameSimple(raw?: string): string | undefined {
  if (!raw || typeof raw !== "string") return undefined;
  const base = raw.split(/[\\/]/).pop() || "";
  const cleaned = base.replace(/[\u0000-\u001F\u007F<>:"|?*]/g, "").trim().slice(0, 160);
  return cleaned || undefined;
}

async function extractSyllabusInput(input: IngestSourceInput): Promise<ExtractedSyllabusInput> {
  if (!input || typeof input !== "object") {
    throw new SourceIngestionError("Syllabus source input is required", 400);
  }

  const rawUrl = typeof input.url === "string" ? input.url.trim() : "";
  if (rawUrl) {
    const fetched = await fetchSafeExternalUrl(rawUrl);
    const urlPath = new URL(fetched.finalUrl).pathname;
    const urlPathLower = urlPath.toLowerCase();
    const urlFileName = sanitizeFileNameSimple(input.fileName || urlPath.split("/").pop());

    const binary = detectBinarySourceMime(fetched.body, fetched.contentType);
    if (binary) {
      return {
        sourceKind: binary.kind,
        text: "",
        url: fetched.finalUrl,
        fileName: urlFileName,
        titleHint: cleanLine(input.title, 150) || undefined,
        mimeType: binary.mimeType,
        byteSize: fetched.body.byteLength,
        inlineBinary: {
          mimeType: binary.mimeType,
          base64: fetched.body.toString("base64"),
          byteSize: fetched.body.byteLength,
        },
      };
    }

    if (
      hasZipHeader(fetched.body)
      && (
        fetched.contentType === DOCX_MIME
        || fetched.contentType === PPTX_MIME
        || urlPathLower.endsWith(".docx")
        || urlPathLower.endsWith(".pptx")
      )
    ) {
      const isPptx = fetched.contentType === PPTX_MIME || urlPathLower.endsWith(".pptx");
      const text = isPptx
        ? extractPptxArchive(fetched.body).fullText
        : extractDocxArchive(fetched.body).fullText;
      return {
        sourceKind: isPptx ? "pptx" : "docx",
        text,
        url: fetched.finalUrl,
        fileName: urlFileName,
        titleHint: cleanLine(input.title, 150) || undefined,
        mimeType: isPptx ? PPTX_MIME : DOCX_MIME,
        byteSize: fetched.body.byteLength,
      };
    }

    const rawBody = fetched.body.toString("utf8");
    const isPlain = fetched.contentType === "text/plain" || fetched.contentType === "text/markdown";
    if (isPlain) {
      return {
        sourceKind: "url",
        text: rawBody.replace(/\r\n?/g, "\n").trim(),
        url: fetched.finalUrl,
        fileName: urlFileName,
        titleHint: cleanLine(input.title, 150) || undefined,
        mimeType: fetched.contentType,
        byteSize: fetched.body.byteLength,
      };
    }

    const stripped = stripHtmlToReadableText(rawBody);
    const text = stripped.text || stripped.description;
    if (!text) {
      throw new SourceIngestionError("Could not extract readable syllabus text from the provided URL", 422);
    }
    return {
      sourceKind: "url",
      text,
      url: fetched.finalUrl,
      titleHint: cleanLine(input.title, 150) || stripped.title || undefined,
      mimeType: fetched.contentType || "text/html",
      byteSize: fetched.body.byteLength,
    };
  }

  if (typeof input.dataBase64 === "string" && input.dataBase64.trim()) {
    const dataUrlMimeMatch = input.dataBase64.trim().match(/^data:([^;,]+)(?:;[^;,]*)*;base64,/i);
    const lowerMime = (input.mimeType || dataUrlMimeMatch?.[1] || "").split(";")[0].trim().toLowerCase();
    const lowerName = (input.fileName || "").toLowerCase();
    const fileName = sanitizeFileNameSimple(input.fileName);
    const decoded = decodeBase64Payload(input.dataBase64, MAX_USER_SOURCE_BYTES);

    if (
      input.kind === "text"
      || input.kind === "markdown"
      || lowerMime === "text/plain"
      || lowerMime === "text/markdown"
      || lowerName.endsWith(".md")
      || lowerName.endsWith(".markdown")
      || lowerName.endsWith(".txt")
    ) {
      const kind: "text" | "markdown" =
        input.kind === "markdown" || lowerMime === "text/markdown" || lowerName.endsWith(".md") || lowerName.endsWith(".markdown")
          ? "markdown"
          : "text";
      const text = decoded.buffer.toString("utf8").replace(/\r\n?/g, "\n").trim();
      if (!text) throw new SourceIngestionError("Syllabus text payload is empty", 400);
      return {
        sourceKind: kind,
        text,
        fileName,
        titleHint: cleanLine(input.title, 150) || undefined,
        mimeType: kind === "markdown" ? "text/markdown" : "text/plain",
        byteSize: decoded.buffer.byteLength,
      };
    }

    if (input.kind === "docx" || lowerMime === DOCX_MIME || lowerName.endsWith(".docx")) {
      const parsed = extractDocxArchive(decoded.buffer);
      return {
        sourceKind: "docx",
        text: parsed.fullText,
        fileName,
        titleHint: cleanLine(input.title, 150) || undefined,
        mimeType: DOCX_MIME,
        byteSize: decoded.buffer.byteLength,
      };
    }

    if (input.kind === "pptx" || lowerMime === PPTX_MIME || lowerName.endsWith(".pptx")) {
      const parsed = extractPptxArchive(decoded.buffer);
      return {
        sourceKind: "pptx",
        text: parsed.fullText,
        fileName,
        titleHint: cleanLine(input.title, 150) || undefined,
        mimeType: PPTX_MIME,
        byteSize: decoded.buffer.byteLength,
      };
    }

    const binary = detectBinarySourceMime(decoded.buffer, lowerMime || decoded.dataUrlMime);
    if (binary) {
      return {
        sourceKind: binary.kind,
        text: "",
        fileName,
        titleHint: cleanLine(input.title, 150) || undefined,
        mimeType: binary.mimeType,
        byteSize: decoded.buffer.byteLength,
        inlineBinary: {
          mimeType: binary.mimeType,
          base64: decoded.cleanBase64,
          byteSize: decoded.buffer.byteLength,
        },
      };
    }

    // Fallback ZIP sniff when MIME/extension was generic (e.g. application/octet-stream)
    if (hasZipHeader(decoded.buffer)) {
      try {
        const parsed = extractDocxArchive(decoded.buffer);
        return {
          sourceKind: "docx",
          text: parsed.fullText,
          fileName,
          titleHint: cleanLine(input.title, 150) || undefined,
          mimeType: DOCX_MIME,
          byteSize: decoded.buffer.byteLength,
        };
      } catch {
        const parsed = extractPptxArchive(decoded.buffer);
        return {
          sourceKind: "pptx",
          text: parsed.fullText,
          fileName,
          titleHint: cleanLine(input.title, 150) || undefined,
          mimeType: PPTX_MIME,
          byteSize: decoded.buffer.byteLength,
        };
      }
    }

    throw new SourceIngestionError(
      "Unsupported syllabus binary format. Supported formats: PDF, PNG/JPEG/WebP/HEIC image, .docx, .pptx, text, Markdown, or URL.",
      400,
    );
  }

  if (typeof input.text === "string" && input.text.trim()) {
    const lowerMime = (input.mimeType || "").split(";")[0].trim().toLowerCase();
    const lowerName = (input.fileName || "").toLowerCase();
    const kind: "text" | "markdown" =
      input.kind === "markdown"
      || lowerMime === "text/markdown"
      || lowerName.endsWith(".md")
      || lowerName.endsWith(".markdown")
        ? "markdown"
        : "text";
    return {
      sourceKind: kind,
      text: input.text.replace(/\r\n?/g, "\n").trim(),
      fileName: sanitizeFileNameSimple(input.fileName),
      titleHint: cleanLine(input.title, 150) || undefined,
      mimeType: kind === "markdown" ? "text/markdown" : "text/plain",
      byteSize: Buffer.byteLength(input.text, "utf8"),
    };
  }

  throw new SourceIngestionError("Syllabus input must include url, dataBase64, or text", 400);
}

// ---- 3. Deterministic Offline Heuristic Parser & Gemini Structured Extractor

export function parseSyllabusTextDeterministically(
  text: string,
  opts?: { titleHint?: string; referenceDate?: Date; timeZone?: string },
): RawParsedSyllabus {
  const normalizedText = (text || "").replace(/\r\n?/g, "\n").trim();
  const lines = normalizedText.split("\n").map(l => l.trim()).filter(Boolean);

  // Extract course code (e.g. CHEM 110, MATH 26, KINES 303, GER 189N)
  const headerSample = `${opts?.titleHint || ""}\n${lines.slice(0, 12).join("\n")}`;
  const codeMatch = headerSample.match(/\b([A-Z]{2,6})\s*[-]?\s*(\d{1,4}[A-Z]?)\b/);
  const courseCode = codeMatch ? `${codeMatch[1]} ${codeMatch[2]}` : undefined;

  // Derive course title from first heading or course code line
  let courseTitle = "";
  const headingLine = lines.find(l => /^#{1,3}\s+/.test(l)) || lines[0] || opts?.titleHint || "";
  if (headingLine) {
    const cleanHeading = headingLine.replace(/^#{1,3}\s+/, "").replace(/\bsyllabus\b/i, "").trim();
    if (courseCode && cleanHeading.toUpperCase().includes(courseCode)) {
      const afterCode = cleanHeading
        .replace(new RegExp(`${courseCode.replace(/\s+/, "\\s*[-]?\\s*")}\\s*[:—–-]*\\s*`, "i"), "")
        .trim();
      courseTitle = afterCode || cleanHeading;
    } else {
      courseTitle = cleanHeading;
    }
  }

  const instructorMatch = normalizedText.match(
    /(?:^|\n)\s*(?:\*\*)?(?:Instructor|Professor|Lecturer|Faculty)(?:\*\*)?\s*[:\t-]+\s*([^\n|]+)/i,
  );
  const instructor = instructorMatch ? cleanLine(instructorMatch[1].replace(/\*\*/g, ""), 120) : undefined;

  const scheduleMatch = normalizedText.match(
    /(?:^|\n)\s*(?:\*\*)?(?:Meeting\s*(?:Schedule|Times?)?|Class\s*(?:Schedule|Times?)|Lecture\s*(?:Schedule|Times?)?|Schedule)(?:\*\*)?\s*[:\t-]+\s*([^\n]+)/i,
  );
  const meetingSchedule = scheduleMatch ? cleanLine(scheduleMatch[1].replace(/\*\*/g, ""), 220) : undefined;

  const gradeRuleMatch = normalizedText.match(
    /(?:^|\n)\s*(?:\*\*)?(?:Entrance\s+to\s+Major|Grade\s*Rule|Grading\s*(?:Policy|Breakdown|Rule)?|Minimum\s+Grade)(?:\*\*)?\s*[:\t-]+\s*([^\n]+)/i,
  );
  const gradeRule = gradeRuleMatch ? cleanLine(gradeRuleMatch[1].replace(/\*\*/g, ""), 260) : undefined;

  let protocolStandard: string | undefined;
  const protoMatch = normalizedText.match(
    /\b(AHA\s+BLS(?:\s+Provider)?|American\s+Heart\s+Association(?:\s+BLS)?|American\s+Red\s+Cross(?:\s+(?:BLS|First\s+Aid\/CPR\/AED))?|NREMT|NAEMT\s+PHTLS|ARC\s+First\s+Aid)\b/i,
  );
  if (protoMatch) protocolStandard = cleanLine(protoMatch[1], 100);

  // Extract dated exam/assessment milestones from Markdown tables or bullet/text lines
  const examMilestones: NonNullable<RawParsedSyllabus["examMilestones"]> = [];
  const assessmentKeywordRe = /\b(final\s+exam|midterm(?:\s+exam)?(?:\s*\d+)?|exam\s*\d+|unit\s+exam|practical(?:\s+skills)?(?:\s+checkoff)?|skills\s+checkoff|lab\s+practical|quiz\s*\d+|final\s+paper|term\s+paper|research\s+paper|capstone|project|presentation)\b/i;

  for (const line of lines) {
    if (/^\|?\s*-{2,}/.test(line)) continue;
    if (!assessmentKeywordRe.test(line)) continue;

    // Handle Markdown pipe table rows cleanly: | Assessment | Date | Weight | Notes |
    if (line.startsWith("|") && line.includes("|")) {
      const cells = line.split("|").map(c => c.trim()).filter(Boolean);
      if (cells.length >= 2) {
        let foundDate: string | null = null;
        let dateCellIdx = -1;
        for (let i = 0; i < cells.length; i++) {
          const parsedDate = normalizeMilestoneDate(cells[i], {
            referenceDate: opts?.referenceDate,
            timeZone: opts?.timeZone,
          });
          if (parsedDate) {
            foundDate = parsedDate;
            dateCellIdx = i;
            break;
          }
        }
        if (foundDate) {
          const titleCell = cells.find((c, idx) => idx !== dateCellIdx && assessmentKeywordRe.test(c))
            || cells.find((_, idx) => idx !== dateCellIdx)
            || "Exam";
          const weightCell = cells.find(c => /\d+(?:\.\d+)?\s*%/.test(c));
          const notesCells = cells.filter(
            (c, idx) => idx !== dateCellIdx && c !== titleCell && c !== weightCell,
          );
          examMilestones.push({
            title: cleanLine(titleCell.replace(/\*\*/g, ""), 120),
            date: foundDate,
            kind: normalizeMilestoneKind(undefined, titleCell),
            weightPercent: parseWeightPercent(weightCell),
            notes: notesCells.length > 0 ? cleanLine(notesCells.join(" · "), 240) : undefined,
          });
          continue;
        }
      }
    }

    const parsedDate = normalizeMilestoneDate(line, {
      referenceDate: opts?.referenceDate,
      timeZone: opts?.timeZone,
    });
    if (parsedDate) {
      const kwMatch = line.match(assessmentKeywordRe);
      const titleCandidate = line
        .replace(/^[-*•\d.)\s]+/, "")
        .split(/[:—–|(]/)[0]
        ?.replace(/\*\*/g, "")
        .trim();
      const title = cleanLine(
        titleCandidate && titleCandidate.length >= 4 && titleCandidate.length <= 90
          ? titleCandidate
          : kwMatch?.[1] || "Exam",
        120,
      );
      const weightMatch = line.match(/(\d+(?:\.\d+)?)\s*%/);
      examMilestones.push({
        title,
        date: parsedDate,
        kind: normalizeMilestoneKind(undefined, `${title} ${line}`),
        weightPercent: weightMatch ? parseWeightPercent(weightMatch[1]) : undefined,
        notes: cleanLine(line.replace(/^[-*•\s]+/, ""), 240),
      });
    }
  }

  // Extract weekly/module topics
  const topics: string[] = [];
  for (const line of lines) {
    const topicMatch = line.match(/^(?:[-*•]\s*)?(?:\*\*)?((?:Week|Module|Unit|Topic)\s*\d+[^|\n]*)/i);
    if (topicMatch) {
      const cleaned = cleanLine(topicMatch[1].replace(/\*\*/g, ""), 140);
      if (cleaned && !topics.includes(cleaned)) {
        topics.push(cleaned);
        if (topics.length >= MAX_SYLLABUS_TOPICS) break;
      }
    }
  }

  const detectedSubject = inferCourseSubject({
    courseCode,
    courseTitle,
    protocolStandard,
    text: normalizedText,
  });

  return {
    courseCode,
    courseTitle: courseTitle || undefined,
    courseName: formatCourseDisplayName({ courseCode, courseTitle, fallbackTitle: opts?.titleHint }),
    instructor,
    meetingSchedule,
    gradeRule,
    protocolStandard,
    detectedSubject,
    examMilestones,
    topics,
    summary: `Course syllabus for ${formatCourseDisplayName({ courseCode, courseTitle, fallbackTitle: opts?.titleHint })}${instructor ? ` taught by ${instructor}` : ""}.`,
  };
}

async function extractSyllabusWithGemini(
  extracted: ExtractedSyllabusInput,
  opts: { referenceYmd: string; timeZone: string; courseNameOverride?: string; instructions?: string },
): Promise<RawParsedSyllabus> {
  const prompt = [
    "You are Meeker's precision academic Week-1 Syllabus Auto-Importer.",
    `Reference Today's Date: ${opts.referenceYmd} (Time Zone: ${opts.timeZone}).`,
    extracted.fileName ? `Original File Name: ${extracted.fileName}` : "",
    extracted.url ? `Source URL: ${extracted.url}` : "",
    extracted.titleHint ? `Title Hint: ${extracted.titleHint}` : "",
    opts.courseNameOverride ? `Preferred Course Name Override: ${cleanLine(opts.courseNameOverride, 64)}` : "",
    opts.instructions ? `Student Instructions: ${cleanLine(opts.instructions, 400)}` : "",
    "",
    "Carefully read the entire course syllabus and extract EVERY course detail, policy, exam/midterm/final/practical/checkoff/major project date, and weekly module topic.",
    "RULES:",
    "- Normalize ALL milestone dates to strict ISO `YYYY-MM-DD`. If a syllabus omits the year (e.g. 'Oct 14'), infer the upcoming academic term year relative to Reference Today's Date.",
    "- Include ALL exams, midterms, finals, practical skills checkoffs, quizzes with firm dates, and major papers/projects.",
    "- Classify `kind` strictly as one of: `\"exam\"`, `\"midterm\"`, `\"final\"`, `\"practical\"`, `\"quiz\"`, `\"project\"`, `\"deadline\"`.",
    "- Classify `detectedSubject` strictly as one of: `\"math\"`, `\"chemistry\"`, `\"stem\"`, `\"coding\"`, `\"emergency_care\"`, `\"film_media\"`, `\"humanities\"`.",
    "- For emergency care, EMT, nursing, first aid, CPR/AED courses (e.g., KINES 303), set `detectedSubject` to `\"emergency_care\"` and extract `protocolStandard` (e.g., `\"AHA BLS\"`, `\"American Red Cross\"`, `\"NREMT\"`).",
    "- Preserve exact grading policies / entrance-to-major grade requirements in `gradeRule` (e.g., \"Entrance to major: needs C or better; 3 Midterms 45%, Final 25%, Recitation 30%\").",
    "- Extract up to 24 ordered weekly modules/topics in `topics`.",
    "- Do NOT invent dates or policies that are not in the syllabus.",
    "",
    "Return ONLY valid JSON matching this exact schema:",
    `{
  "courseCode": "CHEM 110",
  "courseTitle": "Chemical Principles I",
  "courseName": "CHEM 110 — Chemical Principles I",
  "instructor": "Christopher Rumble",
  "meetingSchedule": "MWF 12:20–1:10 Science 117; Recitation F 2:30–3:20 Science 103",
  "gradeRule": "Entrance to major: needs C or better",
  "protocolStandard": "AHA BLS (omit or null if not applicable)",
  "detectedSubject": "chemistry",
  "examMilestones": [
    {
      "title": "Midterm Exam 1",
      "date": "2026-09-24",
      "kind": "midterm",
      "weightPercent": 15,
      "notes": "Chapters 1–3, 6:30 PM evening exam"
    }
  ],
  "topics": ["Week 1: Matter, Measurement & Atomic Theory", "Week 2: Stoichiometry"],
  "summary": "2-3 sentence student-ready overview of course focus, grading structure, and major exam milestones",
  "syllabusMarkdown": "Clean structured GFM Markdown syllabus brief preserving policies, office hours, schedule, and course details"
}`,
    extracted.text
      ? `\nSYLLABUS CONTENT:\n${extracted.text.slice(0, MAX_SYLLABUS_PROMPT_CHARS)}`
      : "\nAnalyze the attached syllabus document/image thoroughly.",
  ].filter(Boolean).join("\n");

  const ai = createGenAIClient();
  const contents = extracted.inlineBinary
    ? [
        {
          role: "user" as const,
          parts: [
            {
              inlineData: {
                data: extracted.inlineBinary.base64,
                mimeType: extracted.inlineBinary.mimeType,
              },
            },
            { text: prompt },
          ],
        },
      ]
    : prompt;

  const res = await withRetry(
    () =>
      ai.models.generateContent({
        model: SYLLABUS_MODEL,
        contents,
        config: {
          responseMimeType: "application/json",
          thinkingConfig: { thinkingLevel: ThinkingLevel.MEDIUM },
          maxOutputTokens: 32_768,
        },
      }),
    {
      maxAttempts: 2,
      baseDelayMs: 600,
      maxDelayMs: 5_000,
      timeoutMs: 75_000,
      label: "syllabus-import",
    },
  );

  const rawText = (res.text || "").trim();
  if (!rawText) {
    throw new SourceIngestionError("AI syllabus parser returned an empty response", 502);
  }
  return JSON.parse(cleanJsonString(rawText)) as RawParsedSyllabus;
}

// ---- 4. Normalization & Master Syllabus Markdown Builder -------------------

interface NormalizedSyllabusPlan {
  courseCode?: string;
  courseTitle?: string;
  courseName: string;
  instructor?: string;
  meetingSchedule?: string;
  gradeRule?: string;
  protocolStandard?: string;
  detectedSubject: ConcreteCourseSubject;
  examMilestones: SyllabusExamMilestone[];
  topics: string[];
  nextExamDate?: string;
  nextExamLabel?: string;
  summary: string;
  syllabusMarkdown?: string;
}

function normalizeParsedSyllabus(
  raw: RawParsedSyllabus,
  opts: {
    courseNameOverride?: string;
    fallbackTitle?: string;
    sourceText?: string;
    referenceDate: Date;
    timeZone: string;
  },
): NormalizedSyllabusPlan {
  const courseCode = normalizeCourseCode(raw.courseCode);
  const courseTitle = cleanLine(raw.courseTitle, 110) || undefined;
  const courseName = formatCourseDisplayName({
    courseNameOverride: opts.courseNameOverride,
    courseCode,
    courseTitle,
    courseName: raw.courseName,
    fallbackTitle: opts.fallbackTitle,
  });
  const instructor = cleanLine(raw.instructor, 120) || undefined;
  const meetingSchedule = cleanLine(raw.meetingSchedule, 240) || undefined;
  const gradeRule = cleanLine(raw.gradeRule, 300) || undefined;
  const protocolStandard = cleanLine(raw.protocolStandard, 100) || undefined;
  const detectedSubject = inferCourseSubject({
    courseCode,
    courseTitle,
    courseName,
    protocolStandard,
    text: opts.sourceText,
    aiSubject: raw.detectedSubject,
  });

  // Normalize, deduplicate, and chronologically sort dated exam milestones
  const seenMilestoneKeys = new Set<string>();
  const examMilestones: SyllabusExamMilestone[] = [];
  for (const item of Array.isArray(raw.examMilestones) ? raw.examMilestones : []) {
    if (!item || typeof item !== "object") continue;
    const normalizedDate = normalizeMilestoneDate(item.date, {
      referenceDate: opts.referenceDate,
      timeZone: opts.timeZone,
    });
    if (!normalizedDate) continue;

    const title = cleanLine(item.title, 120) || "Course Exam";
    const kind = normalizeMilestoneKind(item.kind, title);
    const weightPercent = parseWeightPercent(item.weightPercent);
    const notes = cleanLine(item.notes, 280) || undefined;

    const dedupeKey = `${normalizedDate}::${title.toLowerCase().replace(/[^a-z0-9]+/g, "")}`;
    if (seenMilestoneKeys.has(dedupeKey)) continue;
    seenMilestoneKeys.add(dedupeKey);

    examMilestones.push({
      title,
      date: normalizedDate,
      kind,
      ...(weightPercent !== undefined ? { weightPercent } : {}),
      ...(notes ? { notes } : {}),
    });
  }

  examMilestones.sort(
    (a, b) =>
      a.date.localeCompare(b.date)
      || MILESTONE_SEVERITY_RANK[a.kind] - MILESTONE_SEVERITY_RANK[b.kind]
      || a.title.localeCompare(b.title),
  );

  // Deduplicate ordered weekly topics (up to 24)
  const topics: string[] = [];
  const seenTopics = new Set<string>();
  for (const t of Array.isArray(raw.topics) ? raw.topics : []) {
    const cleanTopic = cleanLine(t, 160);
    if (!cleanTopic) continue;
    const key = cleanTopic.toLowerCase();
    if (seenTopics.has(key)) continue;
    seenTopics.add(key);
    topics.push(cleanTopic);
    if (topics.length >= MAX_SYLLABUS_TOPICS) break;
  }

  // Pick earliest upcoming major exam (final/midterm/exam/practical), falling back cleanly
  const todayYmd = localYmdForTimeZone(opts.referenceDate, opts.timeZone);
  const upcomingMajor = examMilestones.find(
    m => m.date >= todayYmd && MAJOR_EXAM_MILESTONE_KINDS.has(m.kind),
  );
  const upcomingAny = examMilestones.find(m => m.date >= todayYmd);
  const earliestMajor = examMilestones.find(m => MAJOR_EXAM_MILESTONE_KINDS.has(m.kind));
  const nextMilestone = upcomingMajor || upcomingAny || earliestMajor || examMilestones[0];

  const nextExamDate = nextMilestone?.date;
  const nextExamLabel = nextMilestone ? cleanLine(nextMilestone.title, 48) : undefined;

  const summary =
    cleanLine(raw.summary, 520)
    || [
      `Master syllabus for ${courseName}`,
      instructor ? `Instructor: ${instructor}` : "",
      meetingSchedule ? `Schedule: ${meetingSchedule}` : "",
      gradeRule ? `Grading: ${gradeRule}` : "",
      nextExamDate && nextExamLabel ? `Next milestone: ${nextExamLabel} (${nextExamDate})` : "",
    ]
      .filter(Boolean)
      .join(". ");

  return {
    courseCode,
    courseTitle,
    courseName,
    instructor,
    meetingSchedule,
    gradeRule,
    protocolStandard,
    detectedSubject,
    examMilestones,
    topics,
    nextExamDate,
    nextExamLabel,
    summary,
    syllabusMarkdown: typeof raw.syllabusMarkdown === "string" ? raw.syllabusMarkdown.trim() : undefined,
  };
}

function buildMasterSyllabusExcerpt(
  plan: NormalizedSyllabusPlan,
  rawSourceText: string,
): string {
  const lines: string[] = [];

  lines.push("### Course Snapshot", "");
  lines.push(`- **Course:** ${plan.courseName}`);
  if (plan.instructor) lines.push(`- **Instructor:** ${plan.instructor}`);
  if (plan.meetingSchedule) lines.push(`- **Schedule:** ${plan.meetingSchedule}`);
  if (plan.gradeRule) lines.push(`- **Grading / Requirement:** ${plan.gradeRule}`);
  if (plan.protocolStandard) lines.push(`- **Protocol Standard:** ${plan.protocolStandard}`);
  lines.push(`- **Subject Focus:** ${plan.detectedSubject.replace(/_/g, " ")}`);
  if (plan.nextExamDate && plan.nextExamLabel) {
    lines.push(`- **Next Exam Milestone:** ${plan.nextExamLabel} (${plan.nextExamDate})`);
  }
  lines.push("");

  if (plan.examMilestones.length > 0) {
    lines.push("### Exam & Assessment Schedule", "");
    lines.push("| Milestone | Date | Type | Weight | Notes |");
    lines.push("| --- | --- | --- | --- | --- |");
    for (const m of plan.examMilestones) {
      const esc = (v: string) => v.replace(/\|/g, "\\|").replace(/\s+/g, " ").trim();
      lines.push(
        `| ${esc(m.title)} | ${m.date} | ${m.kind} | ${m.weightPercent !== undefined ? `${m.weightPercent}%` : "—"} | ${esc(m.notes || "—")} |`,
      );
    }
    lines.push("");
  }

  if (plan.topics.length > 0) {
    lines.push("### Weekly Course Roadmap", "");
    plan.topics.forEach((topic, idx) => {
      lines.push(`${idx + 1}. ${topic}`);
    });
    lines.push("");
  }

  if (plan.syllabusMarkdown) {
    lines.push("### Detailed Syllabus Notes", "", plan.syllabusMarkdown, "");
  }

  if (rawSourceText.trim()) {
    lines.push("### Original Syllabus Excerpt", "", rawSourceText.trim().slice(0, 10_000));
  }

  return lines.join("\n").trim();
}

function formatMilestoneTitleWithCourse(
  coursePrefix: string,
  milestoneTitle: string,
): string {
  const cleanPrefix = cleanLine(coursePrefix, 40);
  const cleanTitle = cleanLine(milestoneTitle, 110);
  if (!cleanPrefix) return cleanTitle;
  if (cleanTitle.toLowerCase().includes(cleanPrefix.toLowerCase())) {
    return cleanLine(cleanTitle, 150);
  }
  return cleanLine(`${cleanPrefix} ${cleanTitle}`, 150);
}

function buildSprintTaskTitle(coursePrefix: string, milestone: SyllabusExamMilestone): string {
  const core = formatMilestoneTitleWithCourse(coursePrefix, milestone.title);
  const actionSuffix = milestone.kind === "practical"
    ? "Run skills checkoff & review critical steps"
    : "Review weak spots & Cram Sheet";
  return cleanLine(`Study Sprint: ${core} — ${actionSuffix}`, 160);
}

function buildSprintTaskNotes(plan: NormalizedSyllabusPlan, milestone: SyllabusExamMilestone): string {
  const parts: string[] = [
    `3-day pre-exam study sprint for ${plan.courseName} (${milestone.title} on ${milestone.date}).`,
  ];
  if (milestone.weightPercent !== undefined) {
    parts.push(`Exam weight: ${milestone.weightPercent}% of course grade.`);
  }
  if (plan.protocolStandard) {
    parts.push(`Protocol standard: ${plan.protocolStandard} — verify step order and critical fail criteria.`);
  }
  if (milestone.notes) {
    parts.push(`Coverage / Details: ${milestone.notes}`);
  }
  if (plan.gradeRule) {
    parts.push(`Course policy reminder: ${plan.gradeRule}`);
  }
  parts.push("Checklist: 1) Drill weak-spot problems, 2) Generate Exam Cram Sheet, 3) Run due Study Deck flashcards.");
  return parts.join("\n");
}

function buildExamCalendarNotes(plan: NormalizedSyllabusPlan, milestone: SyllabusExamMilestone): string {
  const lines: string[] = [
    `Course: ${plan.courseName}`,
    `Assessment Type: ${milestone.kind}`,
  ];
  if (milestone.weightPercent !== undefined) {
    lines.push(`Weight: ${milestone.weightPercent}%`);
  }
  if (plan.instructor) lines.push(`Instructor: ${plan.instructor}`);
  if (plan.meetingSchedule) lines.push(`Schedule / Location: ${plan.meetingSchedule}`);
  if (plan.protocolStandard) lines.push(`Protocol Standard: ${plan.protocolStandard}`);
  if (milestone.notes) lines.push(`Notes: ${milestone.notes}`);
  return lines.join("\n");
}

// ---- 5. Main Syllabus Auto-Importer Entry Point ----------------------------

export async function importCourseSyllabus(
  params: ImportCourseSyllabusParams,
): Promise<SyllabusImportResult> {
  const { store, userId, input, courseNameOverride, createStudyDeck, previewOnly } = params;
  if (!userId || !userId.trim()) {
    throw new SourceIngestionError("userId is required to import a course syllabus", 400);
  }

  const prefs = await store.getPreferences(userId).catch(() => null);
  const resolvedTimeZone = cleanLine(params.timeZone || prefs?.timeZone || "America/New_York", 64) || "UTC";
  const referenceDate = params.now ?? new Date();
  const todayYmd = localYmdForTimeZone(referenceDate, resolvedTimeZone);

  // 1. Extract syllabus content from any supported source (PDF, image, .docx, .pptx, text, markdown, URL)
  const extracted = await extractSyllabusInput(input);

  // 2. Parse structured syllabus JSON via Gemini (ThinkingLevel.MEDIUM), with safe fallback for text-based formats
  let rawParsed: RawParsedSyllabus;
  if (params.extractSyllabusOverride) {
    rawParsed = await params.extractSyllabusOverride(extracted);
  } else {
    const hasAiCreds = process.env.GOOGLE_GENAI_USE_VERTEXAI === "false"
      ? Boolean(process.env.GEMINI_API_KEY)
      : Boolean(process.env.GOOGLE_CLOUD_PROJECT || process.env.FIREBASE_PROJECT_ID);

    if (hasAiCreds) {
      try {
        rawParsed = await extractSyllabusWithGemini(extracted, {
          referenceYmd: todayYmd,
          timeZone: resolvedTimeZone,
          courseNameOverride,
          instructions: input.instructions,
        });
      } catch (err: any) {
        if (extracted.text.trim()) {
          console.warn("[syllabus-importer] Gemini structured extraction failed, falling back to deterministic text parser:", err?.message || err);
          rawParsed = parseSyllabusTextDeterministically(extracted.text, {
            titleHint: extracted.titleHint || extracted.fileName,
            referenceDate,
            timeZone: resolvedTimeZone,
          });
        } else {
          throw new SourceIngestionError(
            `Failed to parse syllabus document with Gemini: ${err?.message || String(err)}`,
            502,
          );
        }
      }
    } else if (extracted.text.trim()) {
      rawParsed = parseSyllabusTextDeterministically(extracted.text, {
        titleHint: extracted.titleHint || extracted.fileName,
        referenceDate,
        timeZone: resolvedTimeZone,
      });
    } else {
      throw new SourceIngestionError(
        "AI credentials are required to analyze PDF/image syllabus uploads",
        503,
      );
    }
  }

  // 3. Normalize metadata, dates, subject, and milestone ordering
  const plan = normalizeParsedSyllabus(rawParsed, {
    courseNameOverride,
    fallbackTitle: extracted.titleHint || extracted.fileName?.replace(/\.[a-z0-9]{1,6}$/i, ""),
    sourceText: extracted.text,
    referenceDate,
    timeZone: resolvedTimeZone,
  });

  // 4. Preview mode: return parsed SyllabusImportResult without mutating Firestore
  if (previewOnly) {
    return {
      reportId: "",
      courseName: plan.courseName,
      ...(plan.courseCode ? { courseCode: plan.courseCode } : {}),
      ...(plan.instructor ? { instructor: plan.instructor } : {}),
      ...(plan.meetingSchedule ? { meetingSchedule: plan.meetingSchedule } : {}),
      ...(plan.gradeRule ? { gradeRule: plan.gradeRule } : {}),
      ...(plan.protocolStandard ? { protocolStandard: plan.protocolStandard } : {}),
      detectedSubject: plan.detectedSubject,
      examMilestones: plan.examMilestones,
      topics: plan.topics,
      createdActionItemIds: [],
      ...(plan.nextExamDate ? { nextExamDate: plan.nextExamDate } : {}),
      ...(plan.nextExamLabel ? { nextExamLabel: plan.nextExamLabel } : {}),
    };
  }

  // 5. Commit mode: create Master Course Syllabus project via ingestUserSourceToNewResearch
  const nowIso = referenceDate.toISOString();
  const syllabusExcerpt = buildMasterSyllabusExcerpt(plan, extracted.text);
  const keyPoints: string[] = [
    ...(plan.instructor ? [`Instructor: ${plan.instructor}`] : []),
    ...(plan.meetingSchedule ? [`Schedule: ${plan.meetingSchedule}`] : []),
    ...(plan.gradeRule ? [`Grading Rule: ${plan.gradeRule}`] : []),
    ...(plan.protocolStandard ? [`Protocol Standard: ${plan.protocolStandard}`] : []),
    ...(plan.nextExamDate && plan.nextExamLabel
      ? [`Next Exam: ${plan.nextExamLabel} on ${plan.nextExamDate}`]
      : []),
    ...(plan.examMilestones.length > 0
      ? [`${plan.examMilestones.length} dated syllabus milestone${plan.examMilestones.length === 1 ? "" : "s"} imported`]
      : []),
    ...(plan.topics.length > 0
      ? [`${plan.topics.length} weekly course module${plan.topics.length === 1 ? "" : "s"} mapped`]
      : []),
  ].slice(0, 8);

  const prebuiltAttachment: UserSourceAttachment = {
    id: `src_${crypto.randomUUID().slice(0, 12)}`,
    kind: extracted.sourceKind,
    title: cleanLine(`${plan.courseName} — Syllabus`, 150),
    ...(extracted.url ? { url: extracted.url } : {}),
    ...(extracted.fileName ? { fileName: extracted.fileName } : {}),
    ...(extracted.mimeType ? { mimeType: extracted.mimeType } : {}),
    summary: plan.summary,
    keyPoints,
    extractedExcerpt: syllabusExcerpt,
    wordCount: Math.max(1, syllabusExcerpt.split(/\s+/).filter(Boolean).length),
    ...(extracted.byteSize ? { byteSize: extracted.byteSize } : {}),
    addedAt: nowIso,
  };

  const extraTags = [
    "syllabus",
    ...(plan.courseCode ? [plan.courseCode] : []),
    plan.detectedSubject,
  ];

  const { item: masterItem, report } = await ingestUserSourceToNewResearch({
    store,
    userId,
    input: {
      ...input,
      title: prebuiltAttachment.title,
      tutorialSubject: plan.detectedSubject,
    },
    collectionName: plan.courseName,
    targetDate: plan.nextExamDate,
    targetDateLabel: plan.nextExamLabel,
    extraTags,
    extractOverride: async () => prebuiltAttachment,
  });

  // 6. Create Firestore Calendar Events + 3-Day Pre-Exam Study Sprint Tasks for major exams (up to 15)
  const majorExamMilestones = plan.examMilestones
    .filter(m => MAJOR_EXAM_MILESTONE_KINDS.has(m.kind))
    .slice(0, MAX_CALENDAR_EXAM_EVENTS);

  const createdActionItemIds: string[] = [];
  const coursePrefix = plan.courseCode || plan.courseName;

  for (const milestone of majorExamMilestones) {
    const endDateYmd = addCalendarDaysYmd(milestone.date, 1) || milestone.date;
    const isUrgent = milestone.kind === "final" || milestone.kind === "practical";

    const examTags = Array.from(
      new Set([
        "exam",
        ...(plan.courseCode ? [plan.courseCode] : []),
        milestone.kind,
        "syllabus",
      ]),
    );

    const calendarEventDraft: ActionItemRecord = {
      id: `act_syl_ev_${crypto.randomUUID().slice(0, 10)}`,
      userId,
      sessionId: masterItem.sessionId,
      kind: "calendarEvent",
      title: formatMilestoneTitleWithCourse(coursePrefix, milestone.title),
      notes: buildExamCalendarNotes(plan, milestone),
      status: "scheduled",
      start: `${milestone.date}T00:00:00`,
      end: `${endDateYmd}T00:00:00`,
      allDay: true,
      timeZone: resolvedTimeZone,
      uncertain: false,
      explicitCommand: true,
      priority: isUrgent ? "urgent" : "high",
      collectionName: plan.courseName,
      tags: examTags,
      whitePaperId: report.id,
      createdAt: nowIso,
      updatedAt: nowIso,
    };

    const savedEvent = await store.upsertActionItem(calendarEventDraft);
    createdActionItemIds.push(savedEvent.id);
    emitUserSyncEvent(userId, { type: "action_upsert", item: savedEvent });

    const sprintDueYmd = computePreExamSprintDate(milestone.date, {
      leadDays: DEFAULT_STUDY_SPRINT_LEAD_DAYS,
      referenceYmd: todayYmd,
    });
    if (sprintDueYmd) {
      const sprintTags = Array.from(
        new Set([
          "study-sprint",
          "exam",
          ...(plan.courseCode ? [plan.courseCode] : []),
          "syllabus",
        ]),
      );

      const sprintTaskDraft: ActionItemRecord = {
        id: `act_syl_sp_${crypto.randomUUID().slice(0, 10)}`,
        userId,
        sessionId: masterItem.sessionId,
        kind: "task",
        title: buildSprintTaskTitle(coursePrefix, milestone),
        notes: buildSprintTaskNotes(plan, milestone),
        status: "created",
        dueDate: sprintDueYmd,
        uncertain: false,
        explicitCommand: true,
        priority: isUrgent ? "urgent" : "high",
        collectionName: plan.courseName,
        tags: sprintTags,
        whitePaperId: report.id,
        createdAt: nowIso,
        updatedAt: nowIso,
      };

      const savedTask = await store.upsertActionItem(sprintTaskDraft);
      createdActionItemIds.push(savedTask.id);
      emitUserSyncEvent(userId, { type: "action_upsert", item: savedTask });
    }
  }

  // 7. Optional non-blocking Study Deck launch for course terms, policies, & foundational concepts
  if (createStudyDeck) {
    const deckInstructions = [
      `Create a Week-1 foundational Study Deck for ${plan.courseName}.`,
      "Cover key syllabus policies, grading thresholds, exam cadence, core course terminology, and foundational concepts from the weekly module roadmap.",
      plan.protocolStandard ? `Include high-yield cards aligned with ${plan.protocolStandard} protocols.` : "",
      plan.gradeRule ? `Reinforce critical grade requirement: ${plan.gradeRule}.` : "",
    ]
      .filter(Boolean)
      .join(" ");

    void (async () => {
      try {
        const launchStudyDeck = params.launchStudyDeckOverride
          || (await import("./study-deck-studio")).generateStudyDeckForReport;
        await launchStudyDeck({
          store,
          userId,
          reportId: report.id,
          visualThemeId: prefs?.defaultTutorialThemeId,
          subject: plan.detectedSubject,
          instructions: deckInstructions,
          ...(plan.protocolStandard ? { protocolStandard: plan.protocolStandard } : {}),
        });
      } catch (err: any) {
        console.warn(
          `[syllabus-importer] Background Study Deck generation failed for ${report.id}:`,
          err?.message || err,
        );
      }
    })();
  }

  return {
    reportId: report.id,
    actionItemId: masterItem.id,
    courseName: plan.courseName,
    ...(plan.courseCode ? { courseCode: plan.courseCode } : {}),
    ...(plan.instructor ? { instructor: plan.instructor } : {}),
    ...(plan.meetingSchedule ? { meetingSchedule: plan.meetingSchedule } : {}),
    ...(plan.gradeRule ? { gradeRule: plan.gradeRule } : {}),
    ...(plan.protocolStandard ? { protocolStandard: plan.protocolStandard } : {}),
    detectedSubject: plan.detectedSubject,
    examMilestones: plan.examMilestones,
    topics: plan.topics,
    createdActionItemIds,
    ...(plan.nextExamDate ? { nextExamDate: plan.nextExamDate } : {}),
    ...(plan.nextExamLabel ? { nextExamLabel: plan.nextExamLabel } : {}),
  };
}

// ---- 6. Offline Self-Check -------------------------------------------------

if (import.meta.url && process.argv[1] === fileURLToPath(import.meta.url)) {
  (async () => {
    const refFall = new Date("2026-08-25T14:00:00Z");
    const refWinter = new Date("2026-12-10T14:00:00Z");

    // 1. Milestone date normalization
    assert.equal(normalizeMilestoneDate("2026-10-14", { referenceDate: refFall }), "2026-10-14");
    assert.equal(normalizeMilestoneDate("2026-10-14T18:30:00Z", { referenceDate: refFall }), "2026-10-14");
    assert.equal(normalizeMilestoneDate("October 14, 2026", { referenceDate: refFall }), "2026-10-14");
    assert.equal(normalizeMilestoneDate("Wed, Sept. 24th", { referenceDate: refFall }), "2026-09-24");
    assert.equal(normalizeMilestoneDate("14 Oct 2026", { referenceDate: refFall }), "2026-10-14");
    assert.equal(normalizeMilestoneDate("10/14/2026", { referenceDate: refFall }), "2026-10-14");
    assert.equal(normalizeMilestoneDate("10/14/26", { referenceDate: refFall }), "2026-10-14");
    assert.equal(normalizeMilestoneDate("9/24", { referenceDate: refFall }), "2026-09-24");
    assert.equal(normalizeMilestoneDate("Dec 14–18, 2026", { referenceDate: refFall }), "2026-12-14");
    // Importing Spring syllabus in Dec rolls "Feb 18" forward to next year (2027)
    assert.equal(normalizeMilestoneDate("Feb 18", { referenceDate: refWinter }), "2027-02-18");
    // Invalid / vague dates must return null
    assert.equal(normalizeMilestoneDate("2026-02-30", { referenceDate: refFall }), null);
    assert.equal(normalizeMilestoneDate("TBA", { referenceDate: refFall }), null);
    assert.equal(normalizeMilestoneDate("Finals Week", { referenceDate: refFall }), null);

    // 2. Pre-exam Study Sprint date math (3 days prior, month/year/leap boundaries, clamping)
    assert.equal(computePreExamSprintDate("2026-10-14"), "2026-10-11");
    assert.equal(computePreExamSprintDate("2026-03-02"), "2026-02-27");
    assert.equal(computePreExamSprintDate("2028-03-02"), "2028-02-28"); // leap year!
    assert.equal(computePreExamSprintDate("2027-01-02"), "2026-12-30"); // year boundary!
    assert.equal(
      computePreExamSprintDate("2026-10-14", { leadDays: 3, referenceYmd: "2026-10-13" }),
      "2026-10-13", // clamps to today when exam is tomorrow!
    );
    assert.equal(computePreExamSprintDate("2026-02-30"), null);

    // 3. Subject inference for CHEM 110 / MATH 26 / KINES 303 / GER 189N (+ coding / stem / humanities)
    assert.equal(
      inferCourseSubject({ courseCode: "CHEM 110", courseTitle: "Chemical Principles I" }),
      "chemistry",
    );
    assert.equal(
      inferCourseSubject({ courseCode: "MATH 26", courseTitle: "Plane Trigonometry" }),
      "math",
    );
    assert.equal(
      inferCourseSubject({
        courseCode: "KINES 303",
        courseTitle: "Emergency Medical Care",
        protocolStandard: "AHA BLS",
      }),
      "emergency_care",
    );
    assert.equal(
      inferCourseSubject({
        courseCode: "GER 189N",
        courseTitle: "Monsters, Robots, and Cyborgs in German Film",
      }),
      "film_media",
    );
    assert.equal(
      inferCourseSubject({
        courseCode: "GER 100",
        courseTitle: "Intermediate German Culture & Literature",
      }),
      "humanities",
    );
    assert.equal(
      inferCourseSubject({
        courseCode: "CMPSC 131",
        courseTitle: "Programming and Computation I: Python",
      }),
      "coding",
    );
    assert.equal(
      inferCourseSubject({
        courseCode: "PHYS 211",
        courseTitle: "General Physics: Mechanics",
      }),
      "stem",
    );

    // 4. Preview vs Commit end-to-end against InMemoryStore (including .docx syllabus & studyDeck launch)
    const { InMemoryStore } = await import("./firebase");
    const { buildZipArchive } = await import("./zip-builder");
    const store = new InMemoryStore();
    const userId = "user_syllabus_test";
    const syncEvents: UserSyncEvent[] = [];
    const unsub = subscribeToUserSyncEvents(userId, ev => syncEvents.push(ev));

    try {
      const chemSyllabusDocx = buildZipArchive([
        { name: "[Content_Types].xml", data: `<?xml version="1.0" encoding="UTF-8"?><Types/>` },
        {
          name: "word/document.xml",
          data: [
            `<?xml version="1.0" encoding="UTF-8"?>`,
            `<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body>`,
            `<w:p><w:pPr><w:pStyle w:val="Heading1"/></w:pPr><w:r><w:t>CHEM 110 — Chemical Principles I Syllabus</w:t></w:r></w:p>`,
            `<w:p><w:r><w:t>Instructor: Dr. Christopher Rumble</w:t></w:r></w:p>`,
            `<w:p><w:r><w:t>Meeting Schedule: MWF 12:20–1:10 Science 117; Recitation F 2:30–3:20 Science 103</w:t></w:r></w:p>`,
            `<w:p><w:r><w:t>Entrance to Major: Needs C or better; 3 Midterms 45%, Final 25%, Recitation 30%</w:t></w:r></w:p>`,
            `<w:tbl>`,
            `<w:tr><w:tc><w:p><w:r><w:t>Assessment</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>Date</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>Weight</w:t></w:r></w:p></w:tc></w:tr>`,
            `<w:tr><w:tc><w:p><w:r><w:t>Midterm Exam 1</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>Sep 24, 2026</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>15%</w:t></w:r></w:p></w:tc></w:tr>`,
            `<w:tr><w:tc><w:p><w:r><w:t>Midterm Exam 2</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>Oct 22, 2026</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>15%</w:t></w:r></w:p></w:tc></w:tr>`,
            `<w:tr><w:tc><w:p><w:r><w:t>Final Exam</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>Dec 15, 2026</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>25%</w:t></w:r></w:p></w:tc></w:tr>`,
            `</w:tbl>`,
            `<w:p><w:r><w:t>Week 1: Atomic Structure &amp; Stoichiometry</w:t></w:r></w:p>`,
            `<w:p><w:r><w:t>Week 2: Quantum Mechanics &amp; Orbitals</w:t></w:r></w:p>`,
            `</w:body></w:document>`,
          ].join(""),
        },
      ]);

      const mockChemExtraction = async (extracted: ExtractedSyllabusInput): Promise<RawParsedSyllabus> => {
        assert.equal(extracted.sourceKind, "docx");
        assert.ok(extracted.text.includes("| Midterm Exam 1 | Sep 24, 2026 | 15% |"));
        return parseSyllabusTextDeterministically(extracted.text, {
          titleHint: extracted.fileName,
          referenceDate: refFall,
          timeZone: "America/New_York",
        });
      };

      // 4a. Preview mode must NOT mutate Firestore or emit sync events
      const preview = await importCourseSyllabus({
        store,
        userId,
        input: {
          fileName: "CHEM110_Syllabus.docx",
          dataBase64: chemSyllabusDocx.toString("base64"),
        },
        timeZone: "America/New_York",
        previewOnly: true,
        now: refFall,
        extractSyllabusOverride: mockChemExtraction,
      });

      assert.equal(preview.reportId, "");
      assert.equal(preview.actionItemId, undefined);
      assert.equal(preview.courseCode, "CHEM 110");
      assert.equal(preview.courseName, "CHEM 110 — Chemical Principles I");
      assert.equal(preview.instructor, "Dr. Christopher Rumble");
      assert.equal(preview.detectedSubject, "chemistry");
      assert.equal(preview.examMilestones.length, 3);
      assert.equal(preview.nextExamDate, "2026-09-24");
      assert.equal(preview.nextExamLabel, "Midterm Exam 1");
      assert.equal(preview.topics.length, 2);
      assert.deepEqual(preview.createdActionItemIds, []);
      assert.equal((await store.listActionItems(userId)).length, 0, "previewOnly must not write ActionItems");
      assert.equal((await store.listWhitePaperReports(userId)).length, 0, "previewOnly must not write Reports");
      assert.equal(syncEvents.length, 0, "previewOnly must not emit sync events");

      // 4b. Commit mode creates Master Syllabus project + 3 Calendar Events + 3 Study Sprint Tasks + triggers Study Deck
      const deckCalls: Array<{ reportId: string; subject?: string; instructions?: string }> = [];
      const committed = await importCourseSyllabus({
        store,
        userId,
        input: {
          fileName: "CHEM110_Syllabus.docx",
          dataBase64: chemSyllabusDocx.toString("base64"),
        },
        timeZone: "America/New_York",
        createStudyDeck: true,
        previewOnly: false,
        now: refFall,
        extractSyllabusOverride: mockChemExtraction,
        launchStudyDeckOverride: async opts => {
          deckCalls.push({
            reportId: opts.reportId,
            subject: opts.subject,
            instructions: opts.instructions,
          });
        },
      });
      await new Promise(resolve => setTimeout(resolve, 15));

      assert.ok(committed.reportId.startsWith("wp_src_"));
      assert.ok(committed.actionItemId?.startsWith("act_src_"));
      assert.equal(committed.courseName, "CHEM 110 — Chemical Principles I");
      assert.equal(committed.createdActionItemIds.length, 6, "3 exam calendar events + 3 study sprint tasks");
      assert.equal(committed.nextExamDate, "2026-09-24");
      assert.equal(committed.nextExamLabel, "Midterm Exam 1");

      const masterReport = await store.getWhitePaperReport(userId, committed.reportId);
      assert.ok(masterReport);
      assert.ok(masterReport.markdown.includes("Dr. Christopher Rumble"));
      assert.ok(masterReport.markdown.includes("| Midterm Exam 1 | 2026-09-24 | midterm | 15% |"));

      const masterAction = await store.getActionItem(userId, committed.actionItemId!);
      assert.ok(masterAction);
      assert.equal(masterAction.collectionName, "CHEM 110 — Chemical Principles I");
      assert.equal(masterAction.targetDate, "2026-09-24");
      assert.equal(masterAction.targetDateLabel, "Midterm Exam 1");
      assert.ok(masterAction.tags?.includes("syllabus"));
      assert.ok(masterAction.tags?.includes("CHEM 110"));

      const allItems = await store.listActionItems(userId);
      const calEvents = allItems.filter(i => i.kind === "calendarEvent");
      const sprintTasks = allItems.filter(i => i.kind === "task");
      assert.equal(calEvents.length, 3);
      assert.equal(sprintTasks.length, 3);

      const midterm1Event = calEvents.find(e => e.title.includes("Midterm Exam 1"))!;
      assert.ok(midterm1Event);
      assert.equal(midterm1Event.status, "scheduled");
      assert.equal(midterm1Event.allDay, true);
      assert.equal(midterm1Event.start, "2026-09-24T00:00:00");
      assert.equal(midterm1Event.end, "2026-09-25T00:00:00");
      assert.equal(midterm1Event.collectionName, "CHEM 110 — Chemical Principles I");
      assert.ok(midterm1Event.tags?.includes("exam"));
      assert.ok(midterm1Event.tags?.includes("CHEM 110"));

      const midterm1Sprint = sprintTasks.find(t => t.title.includes("Midterm Exam 1"))!;
      assert.ok(midterm1Sprint);
      assert.equal(midterm1Sprint.status, "created");
      assert.equal(midterm1Sprint.dueDate, "2026-09-21", "Study Sprint due 3 days before Sep 24 exam");
      assert.ok(midterm1Sprint.title.startsWith("Study Sprint: CHEM 110 Midterm Exam 1"));
      assert.equal(midterm1Sprint.collectionName, "CHEM 110 — Chemical Principles I");

      const finalSprint = sprintTasks.find(t => t.title.includes("Final Exam"))!;
      assert.equal(finalSprint.dueDate, "2026-12-12");
      assert.equal(finalSprint.priority, "urgent");

      // Sync events emitted for master report + master action + memory session + 6 created items
      assert.ok(syncEvents.filter(e => e.type === "action_upsert").length >= 7);
      assert.equal(deckCalls.length, 1);
      assert.equal(deckCalls[0].reportId, committed.reportId);
      assert.equal(deckCalls[0].subject, "chemistry");

      // 4c. KINES 303 Emergency Care practical skills checkoff test + courseNameOverride
      const kinesCommit = await importCourseSyllabus({
        store,
        userId,
        input: {
          kind: "text",
          text: [
            "# KINES 303 — Emergency Medical Care",
            "Instructor: Prof. Maya Lin",
            "Protocol: AHA BLS & American Red Cross First Aid/CPR/AED",
            "- Practical Skills Checkoff 1: Oct 15, 2026 (20%)",
            "- Quiz 1: Sep 10, 2026 (5%)",
            "- Final Exam: Dec 11, 2026 (30%)",
          ].join("\n"),
        },
        courseNameOverride: "KINES 303 (AHA BLS)",
        now: refFall,
        extractSyllabusOverride: async ext =>
          parseSyllabusTextDeterministically(ext.text, { referenceDate: refFall }),
      });
      assert.equal(kinesCommit.courseName, "KINES 303 (AHA BLS)");
      assert.equal(kinesCommit.detectedSubject, "emergency_care");
      assert.equal(kinesCommit.protocolStandard, "AHA BLS");
      assert.equal(kinesCommit.examMilestones.length, 3);
      // Only practical + final (2 major exams) spawn calendar events + sprint tasks = 4 action items; quiz stays in syllabus schedule!
      assert.equal(kinesCommit.createdActionItemIds.length, 4);
      const kinesPracticalSprint = (await store.listActionItems(userId)).find(
        i => i.kind === "task" && i.collectionName === "KINES 303 (AHA BLS)" && i.title.includes("Checkoff"),
      )!;
      assert.ok(kinesPracticalSprint);
      assert.equal(kinesPracticalSprint.dueDate, "2026-10-12");
      assert.ok(kinesPracticalSprint.title.includes("skills checkoff"));
      assert.ok(kinesPracticalSprint.notes.includes("AHA BLS"));
    } finally {
      unsub();
    }

    console.log("syllabus-importer self-check ✓");
  })().catch(err => {
    console.error(err);
    process.exit(1);
  });
}
