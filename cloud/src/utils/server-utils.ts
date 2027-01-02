// Deterministic server helpers — no LLM, no network. Self-check: tsx src/utils/server-utils.ts
import assert from "node:assert/strict";
import crypto from "node:crypto";
import path from "node:path";
import { fileURLToPath } from "node:url";
import * as chrono from "chrono-node";
import type { RequestHandler } from "express";
import type { ActionItemRecord, AutonomyMode, BrandKit, Correction, SessionRecord, WhitePaperReport, Word } from "../types";

export const CONFIDENCE_THRESHOLD = 0.7;

// Studio operations, including edits, must preserve the user's chosen source scope.
// Legacy imports predate originKind. An explicit hybrid origin takes precedence.
export function usesOnlyProjectSources(
  report?: Partial<Pick<WhitePaperReport, "originKind" | "engine">> | null,
): boolean {
  if (report?.originKind) return report.originKind === "user_sources";
  return report?.engine === "source-ingestion" || report?.engine === "byos-source-ingest";
}

// Coerce a model's raw text into parseable JSON: keep the outermost {...} (dropping code fences
// and surrounding prose), escape raw control chars inside JSON string literals (which LLMs can emit
// in long Markdown fields), and drop trailing commas. "{}" for empty input.
export function cleanJsonString(rawText: string): string {
  if (!rawText) return "{}";
  let text = rawText.trim();
  const objStart = text.indexOf("{"), objEnd = text.lastIndexOf("}");
  if (objStart !== -1 && objEnd > objStart) text = text.slice(objStart, objEnd + 1);

  let out = "";
  let inString = false;
  let escaped = false;
  for (let i = 0; i < text.length; i++) {
    const ch = text[i];
    if (inString) {
      if (escaped) {
        out += ch;
        escaped = false;
        continue;
      }
      if (ch === "\\") {
        out += ch;
        escaped = true;
        continue;
      }
      if (ch === "\"") {
        out += ch;
        inString = false;
        continue;
      }
      const code = ch.charCodeAt(0);
      if (code < 0x20) {
        if (ch === "\n") out += "\\n";
        else if (ch === "\r") out += "\\r";
        else if (ch === "\t") out += "\\t";
        else out += `\\u${code.toString(16).padStart(4, "0")}`;
        continue;
      }
      out += ch;
    } else {
      if (ch === "\"") inString = true;
      out += ch;
    }
  }
  return out.replace(/,\s*([}\]])/g, "$1");
}

export type ResearchDepth = "brief" | "deep" | "compare";

// Build the structured executive research prompt shared by /api/search and action approvals.
export function buildResearchPrompt(query: string, depth: ResearchDepth = "brief"): string {
  const depthGuidance: Record<ResearchDepth, string> = {
    brief: [
      "Write a rich, beautifully structured GitHub-Flavored Markdown research brief (250-550 words) using:",
      "- ## Overview (concise context & direct synthesis)",
      "- ## Key Findings (bulleted list with **bold lead-ins**, concrete numbers, dates, locations, or specs)",
      "- ## Comparison / Breakdown (include a clean Markdown table | Column | ... | whenever comparing options, places, products, prices, or timelines; otherwise use ### sub-sections)",
      "- A standout callout blockquote (`> **Pro Tip:** ...` or `> **Bottom Line:** ...`)",
      "- ## Recommendations & Next Steps (2-4 actionable bullets)",
    ].join("\n"),
    deep: [
      "Write an exhaustive, authoritative, primary-source-verified GitHub-Flavored Markdown deep-dive report (1,400-2,400 words) using:",
      "- ## Executive Thesis & Current Landscape (direct synthesis, stakes, exact dates, and current state of the art vs. legacy baselines)",
      "- ## Deep Technical / Analytical Breakdown (organized into 3-4 substantive ### subsections with hard numbers, unit economics, architecture/mechanics, and named primary sources)",
      "- ## Quantitative Evidence & Comparison Table (comprehensive GFM Markdown table summarizing verified metrics, pricing, benchmarks, or timeline milestones)",
      "- ## Real-World Adoption & Counter-Evidence (named deployments, conflicting benchmarks, methodological caveats, and blockquote `> **Critical Caveat:** ...`)",
      "- ## Actionable Playbook & Next Steps (concrete, prioritized, numbered recommendations with clear trade-offs and triggers)",
    ].join("\n"),
    compare: [
      "Write a decision-ready GitHub-Flavored Markdown comparison report (350-700 words) using:",
      "- ## Quick Verdict (callout blockquote `> **Best Overall:** ...`)",
      "- ## Side-by-Side Comparison (REQUIRED clean GFM Markdown table comparing top options across Price/Cost, Strengths, Trade-offs, and Best For)",
      "- ## Option Breakdown (concise ### subsection per top contender with **Pros** and **Cons**)",
      "- ## How to Choose (2-4 concrete decision rules)",
    ].join("\n"),
  };

  const today = new Date().toISOString().slice(0, 10);
  const year = today.slice(0, 4);

  return [
    `TODAY'S DATE: ${today}.`,
    `Research and answer the following query thoroughly using live Google Search: "${query}"`,
    `Prioritize current ${year} releases, official documentation, and verified primary sources over outdated articles.`,
    "",
    "Respond in EXACTLY this two-part format:",
    "CONDENSED: <1-2 crisp, high-signal sentences summarizing the direct answer with key specifics>",
    "DETAILED:",
    `<${depthGuidance[depth]}`,
    "Do NOT wrap the Markdown report in triple backtick code fences.>",
  ].join("\n");
}

// Split a grounded search answer into a 1-2 sentence condensed tier and a rich Markdown in-depth tier.
export function splitTiers(raw: string): { condensed: string; inDepth: string } {
  const text = (raw || "").trim();
  if (!text) return { condensed: "", inDepth: "" };

  const cond = text.match(/(?:^|\n)\s*(?:#{1,3}\s*)?(?:\*\*)?CONDENSED(?:\*\*)?:(?:\*\*)?\s*([\s\S]*?)(?=\n\s*(?:#{1,3}\s*)?(?:\*\*)?DETAILED(?:\*\*)?:|$)/i);
  const det = text.match(/(?:^|\n)\s*(?:#{1,3}\s*)?(?:\*\*)?DETAILED(?:\*\*)?:(?:\*\*)?\s*([\s\S]*)$/i);

  const stripMdFence = (s: string) =>
    s.trim().replace(/^```(?:markdown|md)?\s*\n/i, "").replace(/\n```\s*$/i, "").trim();

  const condensed = (cond?.[1] || "")
    .replace(/\s+/g, " ")
    .trim() || text.split(/(?<=[.!?])\s+/)[0] || text;
  const inDepth = stripMdFence(det?.[1] || text);
  return { condensed, inDepth };
}

// Sanitize request-supplied identifiers so they are safe as Firestore doc IDs or path segments.
export const safeSeg = (s: unknown, fallback: string): string =>
  (typeof s === "string" ? s : "").replace(/[^A-Za-z0-9_-]/g, "").slice(0, 64) || fallback;

export function isTerminalActionStatus(status: unknown): boolean {
  return status === "dismissed" || status === "undone";
}

// Enforce monotonic terminal tombstones ("dismissed" / "undone") while allowing idempotent
// status-only offline retries (e.g. re-sending { status: "dismissed" } on a dismissed action).
export function isAllowedPatchOnAction(
  currentStatus: string | undefined,
  patch: Record<string, unknown>,
): boolean {
  if (!isTerminalActionStatus(currentStatus)) return true;
  const hasNonStatusField = Object.entries(patch).some(([k, v]) => k !== "status" && v !== undefined);
  if (hasNonStatusField) return false;
  if (currentStatus === "dismissed") return patch.status === "dismissed";
  if (currentStatus === "undone") return patch.status === "undone" || patch.status === "dismissed";
  return false;
}

// Guard dynamic workspace action lookups against Object.prototype properties (__proto__, toString, constructor).
export function resolveWorkspaceAction<T>(
  registry: Record<string, T>,
  kind: string,
): T | undefined {
  return Object.hasOwn(registry, kind) ? registry[kind] : undefined;
}

const pad = (n: number) => String(n).padStart(2, "0");

export function hourBucket(d: Date): string {
  return path.join(String(d.getUTCFullYear()), pad(d.getUTCMonth() + 1), pad(d.getUTCDate()), pad(d.getUTCHours()));
}

const ymd = (d: Date) => `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}`;

// Resolve the date/time in a natural-language phrase against a reference ISO time using chrono-node.
export function resolveDate(phrase: string, referenceISO: string) {
  if (!phrase) return null;
  const ref = new Date(referenceISO);
  const now = isNaN(ref.getTime()) ? new Date() : ref;

  const end = phrase.match(/\bend of (?:the |this |next )?(week|month)\b/i);
  if (end) {
    const next = /\bnext\b/i.test(end[0]);
    const d = new Date(now);
    if (end[1].toLowerCase() === "month") d.setMonth(d.getMonth() + (next ? 2 : 1), 0);
    else d.setDate(d.getDate() + ((5 - d.getDay() + 7) % 7) + (next ? 7 : 0)); // Friday
    return { date: ymd(d), hour: null, minute: null, endDate: null, endHour: null, endMinute: null, meridiemKnown: false };
  }

  const parsed = chrono.parse(phrase, now, { forwardDate: true })[0];
  const c = parsed?.start;
  if (!c) return null;
  if (!c.isCertain("day") && !c.isCertain("weekday")) return null;
  const y = c.get("year"), mo = c.get("month"), d = c.get("day");
  if (y == null || mo == null || d == null) return null;
  const timed = c.isCertain("hour");

  const e = parsed.end;
  const endTimed = !!e?.isCertain("hour");
  return {
    date: `${y}-${pad(mo)}-${pad(d)}`,
    hour: timed ? c.get("hour") : null,
    minute: timed ? (c.get("minute") ?? 0) : null,
    endDate: e ? `${e.get("year") ?? y}-${pad(e.get("month") ?? mo)}-${pad(e.get("day") ?? d)}` : null,
    endHour: endTimed ? e!.get("hour") : null,
    endMinute: endTimed ? (e!.get("minute") ?? 0) : null,
    meridiemKnown: c.isCertain("meridiem"),
  };
}

function pickHour(hour: number, meridiemKnown: boolean | undefined, modelTime: string | undefined): number {
  if (meridiemKnown || hour === 0 || hour > 12) return hour;
  const modelHour = modelTime ? Number(modelTime.slice(0, 2)) : NaN;
  if (!isNaN(modelHour) && modelHour % 12 === hour % 12) return modelHour;
  return hour <= 6 ? hour + 12 : hour;
}

// Deterministic date pass over a raw classifier plan.
export function resolvePlanDates(plan: any, refISO: string): any {
  if (!plan || typeof plan !== "object") return plan;
  for (const evt of plan.calendarEvents || []) {
    const r = resolveDate(evt.sourceText || "", refISO);
    if (!r) continue;
    const modelStart = String(evt.start || "").match(/T(\d{2}:\d{2}:\d{2})/)?.[1];
    const startHour = r.hour != null ? pickHour(r.hour, r.meridiemKnown, modelStart) : null;
    const timeOfDay = evt.allDay
      ? "00:00:00"
      : startHour != null
        ? `${pad(startHour)}:${pad(r.minute ?? 0)}:00`
        : (modelStart ?? "09:00:00");
    evt.start = `${r.date}T${timeOfDay}`;
    if (evt.allDay) {
      evt.end = `${r.endDate || r.date}T00:00:00`;
    } else if (r.endHour != null) {
      const endDate = r.endDate || r.date;
      let endHour = r.endHour;
      if (!r.meridiemKnown && startHour != null && startHour >= 12 && endHour < 12) endHour += 12;
      evt.end = `${endDate}T${pad(endHour)}:${pad(r.endMinute ?? 0)}:00`;
    } else {
      const modelEnd = String(evt.end || "").match(/T(\d{2}:\d{2}:\d{2})/)?.[1];
      const e = new Date(evt.start);
      e.setMinutes(e.getMinutes() + 30);
      evt.end = modelEnd && modelEnd !== timeOfDay
        ? `${r.date}T${modelEnd}`
        : `${ymd(e)}T${pad(e.getHours())}:${pad(e.getMinutes())}:00`;
    }
  }
  for (const task of plan.tasks || []) {
    if (!task.dueDate) continue;
    const r = resolveDate(task.sourceText || "", refISO);
    if (r) task.dueDate = r.date;
  }
  if (plan.calendarEvents) {
    plan.calendarEvents = (Array.isArray(plan.calendarEvents) ? plan.calendarEvents : []).filter(
      (e: any) => e?.start && String(e.start).trim() && !String(e.start).includes("undefined"),
    );
  }
  return plan;
}

// Apply proofreader token corrections left-to-right preserving glued punctuation.
export function applyCorrections(
  base: string,
  words: Pick<Word, "text" | "start" | "end">[],
  corrections: Correction[],
): { text: string } {
  const looseEq = (a: string, b: string) => a.replace(/\W/g, "").toLowerCase() === b.replace(/\W/g, "").toLowerCase();
  const edits = corrections
    .map(c => ({ c, w: words[c.index] }))
    .filter(e => e.w && looseEq(e.w.text, e.c.from))
    .sort((a, b) => a.w.start - b.w.start);

  let text = base;
  let shift = 0;
  for (const { c, w } of edits) {
    const lead = /^[^0-9A-Za-z]/.test(c.to) ? "" : w.text.match(/^[^0-9A-Za-z]+/)?.[0] ?? "";
    const trail = /[^0-9A-Za-z]$/.test(c.to) ? "" : w.text.match(/[^0-9A-Za-z]+$/)?.[0] ?? "";
    let from = w.start, to = w.end, replacement = lead + c.to + trail;
    if (c.to === "") {
      if (lead || trail) continue;
      if (base[from - 1] === " ") from -= 1;
      else if (base[to] === " ") to += 1;
      replacement = "";
    }
    text = text.slice(0, from + shift) + replacement + text.slice(to + shift);
    shift += replacement.length - (to - from);
  }
  return { text };
}

// Consent gate: decides whether an extracted action item may execute automatically without a tap.
export function isAutoExecutable(
  item: { status: string; uncertain?: boolean; explicitCommand?: boolean },
  mode: AutonomyMode,
  allowUncertain: boolean,
): boolean {
  if (mode === "manual") return false;
  if (item.status !== "pending") return false;
  if (mode === "auto") return allowUncertain || !item.uncertain;
  return !!item.explicitCommand && !item.uncertain;
}

// ---- Plan-merge (identity-based merging across live ticks) -----------------

export type PlanList = "calendarEvents" | "tasks" | "searchQueries";

const normalizeText = (s?: string) =>
  (s || "").toLowerCase().replace(/[^a-z0-9\s]/g, " ").replace(/\s+/g, " ").trim();

const FILLER = new Set("a an the my our your this that some it to of for and on at in with about".split(" "));

const contentWords = (s: string): string[] => {
  const all = s.split(" ").filter(Boolean);
  const kept = all.filter(w => !FILLER.has(w));
  return kept.length ? kept : all;
};

export function isSameishText(a?: string, b?: string): boolean {
  const n1 = normalizeText(a), n2 = normalizeText(b);
  if (!n1 || !n2) return false;
  if (n1 === n2) return true;
  if (n1.length > 15 && n2.length > 15 && (n1.includes(n2) || n2.includes(n1))) return true;
  const w1 = new Set(contentWords(n1)), w2 = new Set(contentWords(n2));
  const shared = [...w1].filter(w => w2.has(w)).length;
  const union = new Set([...w1, ...w2]).size;
  return union > 0 && shared / union >= 0.65;
}

export function isSameItem(list: PlanList, a: any, b: any): boolean {
  if (!a || !b) return false;
  if (a.sourceText && b.sourceText && isSameishText(a.sourceText, b.sourceText)) return true;
  if (list === "searchQueries") {
    return isSameishText(a.query ?? a.title, b.query ?? b.title);
  }
  return isSameishText(a.title, b.title);
}

const isSettled = (item: any) => !!item?.status && item.status !== "pending";
const REFINABLE = new Set(["scheduled", "created"]);

export function mergeList<T>(list: PlanList, incoming: T[], prev: T[]): T[] {
  const carried = new Set<T>();
  const merged: any[] = [];

  for (const raw of incoming) {
    const item = Object.fromEntries(Object.entries(raw as any).filter(([, v]) => v !== undefined));
    const match: any = prev.find(p => !carried.has(p) && isSettled(p) && isSameItem(list, p, item));
    if (match) carried.add(match);
    const row = !match
      ? { ...item, status: "pending" }
      : REFINABLE.has(match.status)
        ? { ...match, ...item, status: match.status }
        : { ...item, ...match };
    if (!merged.some(m => isSameItem(list, m, row))) merged.push(row);
  }

  for (const p of prev) {
    if (isSettled(p) && !carried.has(p) && !merged.some(m => isSameItem(list, m, p))) merged.push(p);
  }

  return merged as T[];
}

// Token estimation & context compaction metrics
export function estimateTokens(text: string): number {
  const trimmed = text?.trim();
  if (!trimmed) return 0;
  const byChars = Math.ceil(trimmed.length / 3.8);
  const byWords = Math.ceil(trimmed.split(/\s+/).length * 1.3);
  return Math.max(1, Math.round((byChars + byWords) / 2));
}

export function computeCompaction(rawText: string, summaryText: string) {
  const rawTokens = estimateTokens(rawText);
  const compactedTokens = estimateTokens(summaryText);
  const savedTokens = Math.max(0, rawTokens - compactedTokens);
  const ratioPercent = rawTokens > 0 ? Math.min(99.9, Number(((savedTokens / rawTokens) * 100).toFixed(1))) : 0;
  return { rawTokens, compactedTokens, savedTokens, ratioPercent };
}

export function stripSpeakerLabels(text: string): string {
  return text.replace(/^[ \t]*Speaker\s*\d+\s*:[ \t]*/gim, "").trim();
}

export const SECURITY_HEADERS: Readonly<Record<string, string>> = Object.freeze({
  "X-Content-Type-Options": "nosniff",
  "X-Frame-Options": "DENY",
  "Referrer-Policy": "no-referrer",
  "Cross-Origin-Resource-Policy": "same-origin",
  "Permissions-Policy": "camera=(), geolocation=()",
  "Strict-Transport-Security": "max-age=31536000; includeSubDomains",
});

export const PRIVATE_CACHE_CONTROL = "no-store, no-cache, must-revalidate, private";

export const SHARE_READER_CSP =
  "default-src 'none'; style-src 'unsafe-inline'; img-src 'self' data: https:; media-src 'self' https://storage.googleapis.com; font-src 'self' data:; frame-ancestors 'none'; base-uri 'none'; form-action 'none'";

export const REPORT_HTML_CSP =
  "default-src 'none'; style-src 'unsafe-inline'; img-src 'self' data:; font-src 'self' data:; frame-ancestors 'none'; base-uri 'none'; form-action 'none'";

export const COMPRESSIBLE_CONTENT_TYPE_RE =
  /application\/json|text\/html|text\/plain|image\/svg\+xml|application\/xml/i;

function acceptsGzipEncoding(header: string | string[] | undefined): boolean {
  const raw = Array.isArray(header) ? header.join(",") : String(header || "");
  if (!raw.trim()) return false;
  for (const part of raw.split(",")) {
    const [codingRaw, ...params] = part.split(";").map(s => s.trim().toLowerCase());
    if (codingRaw !== "gzip") continue;
    let q = 1;
    for (const param of params) {
      const m = param.match(/^q\s*=\s*([0-9.]+)$/);
      if (m) {
        const parsed = Number(m[1]);
        if (Number.isFinite(parsed)) q = parsed;
      }
    }
    if (q > 0) return true;
  }
  return false;
}

/**
 * Determines whether a response should emit `Vary: Accept-Encoding` and be gzip-compressed.
 * Skips compression on HTTP 206 Partial Content, 304 Not Modified, and any `Content-Range`
 * response to comply with RFC 9110 §14.4, while emitting `Vary: Accept-Encoding` for all
 * non-partial compressible responses regardless of whether the request asked for gzip.
 */
export function evaluateGzipCompression(opts: {
  acceptEncoding: string | string[] | undefined;
  contentType: string | undefined;
  contentEncoding: string | undefined;
  contentRange: string | undefined;
  statusCode: number;
  byteLength: number;
}): { varyAcceptEncoding: boolean; shouldCompress: boolean } {
  const compressible = COMPRESSIBLE_CONTENT_TYPE_RE.test(String(opts.contentType || ""));
  const isPartialOrNotModified =
    opts.statusCode === 206 ||
    opts.statusCode === 304 ||
    Boolean(opts.contentRange);
  if (!compressible || isPartialOrNotModified) {
    return { varyAcceptEncoding: false, shouldCompress: false };
  }
  const alreadyEncoded = Boolean(opts.contentEncoding);
  const shouldCompress =
    !alreadyEncoded &&
    opts.byteLength >= 1024 &&
    acceptsGzipEncoding(opts.acceptEncoding);
  return { varyAcceptEncoding: true, shouldCompress };
}

export function isValidIanaTimeZone(tz: string): boolean {
  if (typeof tz !== "string" || tz.length === 0 || tz.length > 64) return false;
  if (!/^[A-Za-z0-9_+\-/]+$/.test(tz)) return false;
  try {
    new Intl.DateTimeFormat("en-US", { timeZone: tz });
    return true;
  } catch {
    return false;
  }
}

export const SHARE_READER_TEMPLATE_VERSION = "v1";

/**
 * Wraps an async Express 4 RequestHandler so any synchronous throw or rejected promise
 * is forwarded to `next(err)` instead of becoming an unhandledRejection.
 */
export function asyncHandler(
  fn: (...args: Parameters<RequestHandler>) => unknown,
): RequestHandler {
  return (req, res, next) => {
    try {
      Promise.resolve(fn(req, res, next)).catch(next);
    } catch (err) {
      next(err);
    }
  };
}

export type ByteRangeResult =
  | { kind: "none"; unsatisfiable?: false }
  | { kind: "range"; start: number; end: number; unsatisfiable?: false }
  | { kind: "unsatisfiable"; unsatisfiable: true };

/**
 * Parses a single HTTP RFC 9110 `Range: bytes=...` header against a known `totalLen`.
 * Supports `bytes=start-end`, `bytes=start-`, and suffix ranges `bytes=-suffix`.
 * Returns `{ kind: "unsatisfiable", unsatisfiable: true }` for out-of-bounds, inverted,
 * or zero-suffix ranges (HTTP 416), and `{ kind: "none" }` when no valid single range applies.
 */
export function parseByteRange(rangeHeader: string | undefined, totalLen: number): ByteRangeResult {
  const trimmed = String(rangeHeader || "").trim();
  if (!trimmed) return { kind: "none" };
  const match = trimmed.match(/^bytes=(\d*)-(\d*)$/i);
  if (!match) return { kind: "none" };
  const [, rawStart, rawEnd] = match;
  // `bytes=-` has neither start nor suffix — syntactically invalid per RFC 9110 §14.1.2.
  if (!rawStart && !rawEnd) return { kind: "none" };

  if (!Number.isFinite(totalLen) || totalLen <= 0) {
    return { kind: "unsatisfiable", unsatisfiable: true };
  }

  // Suffix byte-range-spec: `bytes=-suffix`
  if (!rawStart && rawEnd) {
    const suffix = Number(rawEnd);
    if (!Number.isSafeInteger(suffix) || suffix <= 0) {
      return { kind: "unsatisfiable", unsatisfiable: true };
    }
    const start = Math.max(0, totalLen - suffix);
    return { kind: "range", start, end: totalLen - 1 };
  }

  // Standard `bytes=start-end` or open-ended `bytes=start-`
  const start = Number(rawStart);
  if (!Number.isSafeInteger(start) || start < 0 || start >= totalLen) {
    return { kind: "unsatisfiable", unsatisfiable: true };
  }
  if (!rawEnd) {
    return { kind: "range", start, end: totalLen - 1 };
  }
  const parsedEnd = Number(rawEnd);
  if (!Number.isSafeInteger(parsedEnd) || parsedEnd < start) {
    return { kind: "unsatisfiable", unsatisfiable: true };
  }
  return { kind: "range", start, end: Math.min(totalLen - 1, parsedEnd) };
}

/**
 * Computes a deterministic quoted ETag for `/r/:token` purely from lightweight metadata
 * so conditional 304 requests can short-circuit before fetching GCS/Firestore asset blobs
 * or incrementing view counts.
 */
export function computeShareReaderETag(input: {
  reportId: string;
  reportUpdatedAt: string;
  token: string;
  expiresAt?: string;
  includeSlidesLink?: boolean;
  includeAudio?: boolean;
  includeVideo?: boolean;
  includeParallaxStory?: boolean;
  includeTutorial?: boolean;
  includeStudyDeck?: boolean;
  includeExplainer?: boolean;
  includeInfographic?: boolean;
  includeKnowledgeMap?: boolean;
  includePracticeExam?: boolean;
  includeDecisionMatrix?: boolean;
  includeSheet?: boolean;
  includeDoc?: boolean;
  allowStudentSync?: boolean;
  brandKit?: BrandKit | null;
  assetVersions?: string[];
  templateVersion?: string;
}): string {
  const bk = input.brandKit?.enabled
    ? {
        enabled: true,
        brandName: input.brandKit.brandName || "",
        primaryHex: input.brandKit.primaryHex || "",
        secondaryHex: input.brandKit.secondaryHex || "",
        canvasHex: input.brandKit.canvasHex || "",
        logoDataUrl: input.brandKit.logoDataUrl || "",
        defaultDeckMode: input.brandKit.defaultDeckMode || "",
        fontPreset: input.brandKit.fontPreset || "",
      }
    : null;
  const fingerprint = JSON.stringify({
    v: input.templateVersion || SHARE_READER_TEMPLATE_VERSION,
    reportId: input.reportId,
    reportUpdatedAt: input.reportUpdatedAt,
    token: input.token,
    expiresAt: input.expiresAt || "",
    includeSlidesLink: input.includeSlidesLink !== false,
    includeAudio: Boolean(input.includeAudio),
    includeVideo: input.includeVideo !== false,
    includeParallaxStory: input.includeParallaxStory !== false,
    includeTutorial: input.includeTutorial !== false,
    includeStudyDeck: input.includeStudyDeck !== false,
    includeExplainer: input.includeExplainer !== false,
    includeInfographic: input.includeInfographic !== false,
    includeKnowledgeMap: input.includeKnowledgeMap !== false,
    includePracticeExam: input.includePracticeExam !== false,
    includeDecisionMatrix: input.includeDecisionMatrix !== false,
    includeSheet: input.includeSheet !== false,
    includeDoc: input.includeDoc !== false,
    allowStudentSync: Boolean(input.allowStudentSync),
    brandKit: bk,
    assets: input.assetVersions || [],
  });
  return `"${crypto.createHash("sha256").update(fingerprint).digest("hex").slice(0, 20)}"`;
}

export function matchesIfNoneMatch(
  headerValue: string | string[] | undefined,
  etag: string,
): boolean {
  const raw = Array.isArray(headerValue) ? headerValue.join(",") : String(headerValue || "");
  if (!raw.trim()) return false;
  const stripWeak = (tag: string) => tag.trim().replace(/^W\//i, "");
  const target = stripWeak(etag);
  return raw
    .split(",")
    .map(part => part.trim())
    .some(part => part === "*" || stripWeak(part) === target);
}

export function applySecurityHeaders(
  setHeader: (name: string, value: string) => void,
  isPrivateApi = false,
): void {
  for (const [k, v] of Object.entries(SECURITY_HEADERS)) {
    setHeader(k, v);
  }
  if (isPrivateApi) {
    setHeader("Cache-Control", PRIVATE_CACHE_CONTROL);
  }
}

export function applyShareReaderSecurityHeaders(
  setHeader: (name: string, value: string) => void,
): void {
  applySecurityHeaders(setHeader, false);
  setHeader("Content-Security-Policy", SHARE_READER_CSP);
  setHeader("X-Robots-Tag", "noindex, nofollow, noarchive");
  setHeader("Cache-Control", "private, max-age=120");
}

export function applyReportHtmlSecurityHeaders(
  setHeader: (name: string, value: string) => void,
): void {
  applySecurityHeaders(setHeader, true);
  setHeader("Content-Security-Policy", REPORT_HTML_CSP);
  setHeader("X-Robots-Tag", "noindex, nofollow, noarchive");
}

/**
 * Constant-time secret verifier using `crypto.timingSafeEqual` over SHA-256 digests so
 * length differences never leak timing side-channels on cron/webhook endpoints.
 */
export function verifyTimingSafeSecret(provided: string | undefined, expected: string | undefined): boolean {
  const a = String(provided || "").trim();
  const b = String(expected || "").trim();
  if (!a || !b) return false;
  const hashA = crypto.createHash("sha256").update(a).digest();
  const hashB = crypto.createHash("sha256").update(b).digest();
  return crypto.timingSafeEqual(hashA, hashB);
}

export interface MemoryArchiveStats {
  sessionCount: number;
  totalWords: number;
  rawTokensEstimate: number;
  compactedTokensEstimate: number;
  savedTokensEstimate: number;
  avgCompactionPercent: number;
  openActionsCount: number;
  memoryBankConfigured: boolean;
}

export function computeMemoryArchiveStats(
  sessions: Array<{ rawText?: string; liveSummary?: string; wordCount?: number }>,
  actionItems: Array<{ status?: string }>,
  memoryBankConfigured: boolean,
): MemoryArchiveStats {
  let totalWords = 0;
  let rawTokensEstimate = 0;
  let compactedTokensEstimate = 0;

  for (const s of sessions) {
    const raw = (s.rawText || "").trim();
    const summary = (s.liveSummary || "").trim();
    const words = typeof s.wordCount === "number" && s.wordCount > 0
      ? s.wordCount
      : (raw ? raw.split(/\s+/).length : 0);
    totalWords += words;
    const rawTok = estimateTokens(raw);
    const compTok = summary ? estimateTokens(summary) : rawTok;
    rawTokensEstimate += rawTok;
    compactedTokensEstimate += Math.min(rawTok, compTok);
  }

  const savedTokensEstimate = Math.max(0, rawTokensEstimate - compactedTokensEstimate);
  const avgCompactionPercent = rawTokensEstimate > 0
    ? Math.min(99.9, Number(((savedTokensEstimate / rawTokensEstimate) * 100).toFixed(1)))
    : 0;
  const openActionsCount = actionItems.filter(
    i => i.status !== "completed" && i.status !== "dismissed" && i.status !== "undone",
  ).length;

  return {
    sessionCount: sessions.length,
    totalWords,
    rawTokensEstimate,
    compactedTokensEstimate,
    savedTokensEstimate,
    avgCompactionPercent,
    openActionsCount,
    memoryBankConfigured,
  };
}

export const MAX_TRANSCRIPT_CHARS = 50_000;
export const MAX_QUERY_CHARS = 2_000;
export const MAX_AUDIO_BASE64_CHARS = 14_000_000;

// Cloud Run HTTP/1.1 hard request size ceiling is 32 MiB (33,554,432 bytes).
export const CLOUD_RUN_HTTP1_MAX_REQUEST_BYTES = 32 * 1024 * 1024;
export const STANDARD_JSON_BODY_LIMIT = "2mb";
export const STANDARD_JSON_BODY_LIMIT_BYTES = 2 * 1024 * 1024;
export const LARGE_JSON_BODY_LIMIT = "30mb";
export const LARGE_JSON_BODY_LIMIT_BYTES = 30 * 1024 * 1024;

export function base64EncodedLength(byteLength: number): number {
  if (!Number.isFinite(byteLength) || byteLength <= 0) return 0;
  return Math.ceil(byteLength / 3) * 4;
}

export const LARGE_JSON_PATH_RE =
  /^\/api\/(?:sources\/ingest|research\/reports\/[^/]+\/(?:sources|tutorial\/(?:drive|coach)|practice-exam\/[^/]+\/submit)|courses\/import-syllabus|transcribe-audio|meetings\/[^/]+\/chunk)\/?$/;

export function isLargeJsonPath(pathOrUrl: string): boolean {
  const cleanPath = String(pathOrUrl || "").split("?")[0];
  return LARGE_JSON_PATH_RE.test(cleanPath);
}

export const ALLOWED_AUDIO_MIME_TYPES: ReadonlySet<string> = new Set([
  "audio/wav",
  "audio/x-wav",
  "audio/wave",
  "audio/mpeg",
  "audio/mp3",
  "audio/mp4",
  "audio/m4a",
  "audio/x-m4a",
  "audio/aac",
  "audio/ogg",
  "audio/webm",
  "audio/flac",
  "audio/l16",
]);

export function normalizeAudioMimeType(raw?: string): string | null {
  const cleaned = (raw || "").split(";")[0].trim().toLowerCase();
  if (!cleaned) return "audio/wav";
  return ALLOWED_AUDIO_MIME_TYPES.has(cleaned) ? cleaned : null;
}

export function parseAllowedOrigins(raw?: string): string[] {
  return (raw || "")
    .split(",")
    .map(s => s.trim())
    .filter(Boolean);
}

export function isOriginAllowed(origin: string | undefined, allowedOrigins: string[]): boolean {
  // Native iOS / Siri / server-to-server clients send no Origin header.
  if (!origin) return true;
  if (!allowedOrigins.length || allowedOrigins.includes("*")) return true;
  return allowedOrigins.includes(origin);
}

const VALID_HOST_HEADER_RE = /^[A-Za-z0-9.-]+(?::\d{1,5})?$/;

function isValidHostHeader(rawHost: string): boolean {
  if (!rawHost || rawHost.length > 255) return false;
  // Reject whitespace, path/userinfo/backslash separators, and control characters explicitly
  if (/[\s/@\\\x00-\x1f\x7f]/.test(rawHost)) return false;
  if (!VALID_HOST_HEADER_RE.test(rawHost)) return false;
  const [hostname, portStr] = rawHost.split(":");
  if (!hostname || hostname.startsWith(".") || hostname.endsWith(".") || hostname.includes("..")) {
    return false;
  }
  if (portStr !== undefined) {
    const port = Number(portStr);
    if (!Number.isInteger(port) || port < 1 || port > 65535) return false;
  }
  return true;
}

export function resolvePublicBaseUrl(
  headers: Record<string, string | string[] | undefined>,
  opts?: { protocol?: string; envOverride?: string },
): string {
  const envUrl = (opts?.envOverride ?? process.env.PUBLIC_BASE_URL ?? "").trim();
  if (envUrl) return envUrl.replace(/\/+$/, "");

  const firstHeader = (key: string): string => {
    const lower = key.toLowerCase();
    let raw = headers[key] ?? headers[lower];
    if (raw === undefined) {
      for (const [k, v] of Object.entries(headers)) {
        if (k.toLowerCase() === lower) {
          raw = v;
          break;
        }
      }
    }
    const str = Array.isArray(raw) ? raw[0] : raw;
    return String(str || "").split(",")[0].trim();
  };

  // Never trust client-spoofable X-Forwarded-Host; only accept PUBLIC_BASE_URL or a strictly validated Host header.
  const host = firstHeader("host");
  if (!isValidHostHeader(host)) return "http://127.0.0.1:8080";
  const rawProto = (firstHeader("x-forwarded-proto") || opts?.protocol || "https").toLowerCase();
  const safeProto = rawProto === "http" || rawProto === "https" ? rawProto : "https";
  const hostNoPort = host.split(":")[0].toLowerCase();
  const effectiveProto = hostNoPort.endsWith(".run.app") ? "https" : safeProto;
  return `${effectiveProto}://${host}`;
}

export function normalizeRequestId(raw: unknown, fallback: string): string {
  const cleaned = (typeof raw === "string" ? raw : "").replace(/[^A-Za-z0-9._-]/g, "").slice(0, 64);
  return cleaned || fallback;
}

const SHARE_READER_LOG_PATH_RE = /^\/+r\/+[^/]+(\/.*)?$/is;
const SLIDES_MEDIA_LOG_PATH_RE = /^\/+api\/+slides\/+media\/+[^/]+(\/.*)?$/is;

/**
 * Redact bearer capability tokens and strip query/fragment suffixes and ASCII control characters
 * before writing request paths to structured logs.
 */
export function redactRequestLogPath(rawPath: string): string {
  const withoutQueryOrFragment = (typeof rawPath === "string" ? rawPath : "").split(/[?#]/, 1)[0];
  const sanitized = withoutQueryOrFragment.replace(/[\x00-\x1f\x7f]/g, "");
  if (!sanitized) return "/";

  const shareMatch = sanitized.match(SHARE_READER_LOG_PATH_RE);
  if (shareMatch) {
    return `/r/[REDACTED]${shareMatch[1] ?? ""}`;
  }

  const slidesMediaMatch = sanitized.match(SLIDES_MEDIA_LOG_PATH_RE);
  if (slidesMediaMatch) {
    return `/api/slides/media/[REDACTED]${slidesMediaMatch[1] ?? ""}`;
  }

  return sanitized;
}

export function formatStructuredRequestLog(entry: {
  requestId: string;
  method: string;
  path: string;
  status: number;
  latencyMs: number;
  userId?: string;
}) {
  const severity = entry.status >= 500 ? "ERROR" : entry.status >= 400 ? "WARNING" : "INFO";
  const safePath = redactRequestLogPath(entry.path);
  return {
    severity,
    message: `${entry.method} ${safePath} ${entry.status} (${entry.latencyMs}ms)`,
    service: "meeker-cloud",
    requestId: entry.requestId,
    httpRequest: {
      requestMethod: entry.method,
      requestUrl: safePath,
      status: entry.status,
      latency: `${(Math.max(0, entry.latencyMs) / 1000).toFixed(3)}s`,
    },
    ...(entry.userId ? { userId: entry.userId } : {}),
  };
}

export function buildOpenApiSpec(model: string) {
  return {
    openapi: "3.1.0",
    info: {
      title: "Meeker Cloud Run API",
      version: "2.1.1",
      description: `Voice-to-action AI assistant, Publication White Paper Studio, Shareable Web Reader (/r/:token), M4A Audiobook Narrator, Executive Google Slides Studio v2 (15 layouts, 4 Deck Modes, Vision QA), Executive Google Sheets Studio (grounded data research + multi-tab formulas), Real-Time Multi-Device SSE Sync (/api/events/stream), Gemini Decisions API calibrated routing & QA, Custom Brand Kit, Proactive Morning Briefings (APNs/FCM + Cloud Scheduler), and Diarized Live Meeting Mode backed by Google ADK, ${model}, Nano Banana 3/Pro, Firestore, and Vertex AI Memory Bank.`,
    },
    paths: {
      "/healthz": { get: { summary: "Lightweight Cloud Run health probe" } },
      "/api/health": { get: { summary: "Service health probe with version, uptimeSeconds, and memoryRssMb (unreserved on Cloud Run)" } },
      "/api/config": { get: { summary: "Public client discovery configuration (models, voices, White Paper & Live WebSocket settings)" } },
      "/api/openapi.json": { get: { summary: "OpenAPI 3.1 service specification (v2.1.1)" } },
      "/r/{token}": { get: { summary: "Public zero-JS CSP-locked interactive web reader for opt-in shared White Papers (with ETag, dark mode, TOC, inline charts, audio player & Slides CTA)" } },
      "/r/{token}/audio": { get: { summary: "Stream a shared audiobook or podcast with HTTP range support" } },
      "/api/cron/proactive-briefings": { post: { summary: "Cloud Scheduler timing-safe secret-gated endpoint dispatching timezone-aware Proactive Morning Briefing push alerts" } },
      "/api/slides/media/{token}": { get: { summary: "Short-lived 256-bit ephemeral token image endpoint used by Google Slides API v1 during deck build (auto-purged after embed)" } },
      "/api/live": { post: { summary: "Streaming NDJSON voice-to-action pipeline (proof, summary, plan, synced) with timeout, JSON recovery & client-abort guards" } },
      "/api/analyze": { post: { summary: "Single-shot voice analysis with optional Google Calendar conflict check" } },
      "/api/transcribe-audio": { post: { summary: "Cloud STT / Gemini audio transcription with MIME allowlist, 14M-char base64 cap, and optional diarization" } },
      "/api/transcribe-correct": { post: { summary: "Transcript proofreading and low-confidence token flagging" } },
      "/api/search": {
        post: {
          summary: "Gemini Google Search grounded Q&A supporting depth modes (brief | deep | compare) with condensed + GFM detailed tiers",
        },
      },
      "/api/research/{itemId}/whitepaper": {
        post: {
          summary: "Start async 6-track Publication White Paper Studio job (Deep Research + Nano Banana visuals + exact SVG charts)",
        },
      },
      "/api/research/reports": { get: { summary: "List user white papers and Google Slides / Audiobook studio reports" } },
      "/api/research/reports/{reportId}": { get: { summary: "Fetch white paper report status, markdown, key metrics, visual assets, Google Doc, Google Slides, and audio metadata" } },
      "/api/research/reports/{reportId}/assets/{assetId}": { get: { summary: "Fetch a white paper vector SVG chart or Nano Banana visual asset" } },
      "/api/research/reports/{reportId}/assets/{assetId}/regenerate": { post: { summary: "Regenerate a single white paper figure with optional custom art direction" } },
      "/api/research/reports/{reportId}/html": { get: { summary: "Render standalone print-ready HTML white paper with inlined visuals and selected publication style" } },
      "/api/research/reports/{reportId}/bundle.zip": { get: { summary: "Download portable ZIP archive containing Markdown, standalone HTML, and all visual assets" } },
      "/api/research/reports/{reportId}/google-doc": { post: { summary: "Export white paper with inline rasterized charts and Nano Banana visuals directly into Google Docs + Google Drive" } },
      "/api/research/reports/{reportId}/google-slides": { post: { summary: "Start async Executive Google Slides Studio v2 job (15 native widescreen layouts, 4 Deck Modes, 2-pass SCQA critic, Visual Art Bible, on-demand 2400px charts incl. waterfall, Multimodal Vision QA, speaker notes, auto-filed in Meeker Presentations)" } },
      "/api/research/reports/{reportId}/google-sheet": { post: { summary: "Start async Executive Google Sheets Studio job turning a White Paper or Research Brief into a styled multi-tab Google Sheet with live formulas" } },
      "/api/research/google-sheet": { post: { summary: "Start async standalone Google Sheets data-research job (Google Search grounding + Decisions API source grading + multi-tab Google Sheet in Meeker Sheets)" } },
      "/api/research/reports/{reportId}/share": {
        post: { summary: "Generate or refresh an opt-in 256-bit revocable expiring share link (/r/:token) for a completed research report" },
        delete: { summary: "Immediately revoke all active shareable web reader links for a report" },
      },
      "/api/devices/register": { post: { summary: "Register iOS APNs/FCM push token and local-timezone Morning Briefing schedule" } },
      "/api/devices/{deviceId}": { delete: { summary: "Unregister an iOS push device token" } },
      "/api/briefing/test-push": { post: { summary: "Preview and dispatch a live test Morning Briefing push notification" } },
      "/api/meetings": {
        get: { summary: "List recorded and finalized Live Meeting Mode sessions" },
        post: { summary: "Start a new long-form diarized Live Meeting Mode session" },
      },
      "/api/meetings/{meetingId}": { get: { summary: "Fetch a Live Meeting Mode session, diarized segments, decisions, and extracted actions" } },
      "/api/meetings/{meetingId}/chunk": { post: { summary: "Ingest a bounded 30s meeting audio chunk or transcript segment for live speaker diarization and action extraction" } },
      "/api/meetings/{meetingId}/speakers": { patch: { summary: "Map speaker IDs (e.g. Speaker 1 -> Maya) across transcript segments and task assignees" } },
      "/api/meetings/{meetingId}/finalize": { post: { summary: "Synthesize structured executive Meeting Minutes, index into Memory Bank, and create a report ready for Google Docs & Slides Studio v2" } },
      "/api/research/reports/{reportId}/audio": { post: { summary: "Render an audiobook, two-host podcast or immersive podcast" } },
      "/api/research/reports/{reportId}/audio/preview": { post: { summary: "Listen to a private 30-second immersive preview without replacing saved audio" } },
      "/api/research/reports/{reportId}/audio/download": { get: { summary: "Download the current audiobook or podcast for offline playback" } },
      "/api/account/merge-anonymous": { post: { summary: "Migrate anonymous Firebase sessions, action items, white papers, and memories into a signed-in Google account" } },
      "/api/memory/ingest": { post: { summary: "Rate-limited transcript ingest into Vertex AI Memory Bank" } },
      "/api/memory/retrieve": {
        get: { summary: "Rate-limited memory recall and synthesis from Vertex AI Memory Bank" },
        post: { summary: "Rate-limited memory recall and synthesis from Vertex AI Memory Bank" },
      },
      "/api/memory/stats": { get: { summary: "Archive compaction and second-brain efficiency statistics" } },
      "/api/widget/snapshot": { get: { summary: "Compact WidgetKit timeline snapshot with priority-aware task ranking and timezone-aware overdue/upcoming windows" } },
      "/api/widget/quick-capture": { post: { summary: "One-shot Siri / Widget capture with autonomy consent gate and search-aware spokenSummary" } },
      "/api/actions": {
        get: { summary: "List user action items (hydrated with White Paper, Google Docs, Google Slides, and Audiobook statuses)" },
        post: { summary: "Create a manual action item supporting priority (low|normal|high|urgent) and #tags" },
      },
      "/api/actions/{id}": {
        patch: { summary: "Update allowlisted action item fields including priority, tags, pinned, dueDate, and status (strict schema validation)" },
        delete: { summary: "Delete a user action item and clean up linked Google Workspace / white paper artifacts" },
      },
      "/api/actions/{id}/approve": {
        post: { summary: "Approve and execute an action item; supports optional research depth (brief | deep | compare) for searchQuery items" },
      },
      "/api/actions/{id}/complete": {
        post: { summary: "Toggle completion state for a task and sync completion with Google Tasks" },
      },
      "/api/actions/{id}/undo": {
        post: { summary: "Undo a scheduled/created action item cleanly in Firestore with resilient workspaceWarning on expired OAuth tokens" },
      },
      "/api/execute": { post: { summary: "Direct Google Workspace action executor for Calendar, Tasks, Drive, Docs, and Sheets" } },
      "/api/sessions": { get: { summary: "List archived voice capture sessions" } },
      "/api/sessions/{id}": {
        get: { summary: "Fetch a single voice capture session and its linked actions" },
        patch: { summary: "Rename or update allowlisted session fields (title, ideasSummary, liveSummary, rawText, correctedText) with strict Zod validation" },
        delete: { summary: "Delete an archived voice capture session with optional cascadeActions cleanup" },
      },
      "/api/daily-briefing": { get: { summary: "Rate-limited, timezone-aware AI daily focus briefing with pin/priority task ranking and conflict summary" } },
      "/api/tts/speak": { post: { summary: "Synthesize studio-grade WAV audio via Gemini 3.8 Flash TTS for Daily Briefings and Research Reports" } },
      "/ws/live": { get: { summary: "Full-duplex WebSocket bridge to Gemini Live (16kHz PCM in / 24kHz PCM out, 1 FPS camera frames, 15 NON_BLOCKING workspace, Apple Reminders RPC, Google Slides & Google Sheets tools)" } },
      "/api/events/stream": { get: { summary: "Authenticated per-user real-time multi-device Server-Sent Events sync stream (action_upsert, action_delete, report_update, session_upsert, session_delete, preferences_update)" } },
      "/api/preferences": { get: { summary: "Read user preferences" }, put: { summary: "Update autonomy, diarization, Apple Calendar/Reminders sync, voiceName, liveThinkingLevel, reportStyle, notifications, timeZone, and enableHaptics preferences" } },
      "/api/adk/events": { get: { summary: "Inspect recent tenant-isolated ADK observability events" } },
      "/api/adk/events/clear": { post: { summary: "Clear ADK observability events scoped to authenticated user" } },
      "/api/adk/events/stream": { get: { summary: "Tenant-isolated Server-Sent Events stream of live ADK pipeline activity" } },
    },
  };
}

export interface RateLimitResult {
  allowed: boolean;
  limit: number;
  remaining: number;
  retryAfterSeconds: number;
  resetEpochSeconds: number;
}

export const DEFAULT_HTML_ASSET_HYDRATION_CONCURRENCY = 4;
export const DEFAULT_HTML_ASSET_HYDRATION_MAX_BYTES = 32 * 1024 * 1024; // 32 MiB ceiling per HTML render

/**
 * Hydrate report asset blobs with bounded concurrency and a hard total-byte cap so public
 * share links (`/r/:token`) and standalone HTML exports cannot trigger OOM or storage bursts.
 */
export async function hydrateReportAssetsBounded<TAsset, TBlob extends { data: Buffer }>(
  assets: readonly TAsset[],
  loadBlob: (asset: TAsset) => Promise<TBlob | null>,
  opts?: { concurrency?: number; maxTotalBytes?: number },
): Promise<TBlob[]> {
  if (assets.length === 0) return [];
  const concurrency = Math.max(1, Math.min(8, Math.floor(opts?.concurrency ?? DEFAULT_HTML_ASSET_HYDRATION_CONCURRENCY)));
  const maxTotalBytes = Math.max(0, Math.floor(opts?.maxTotalBytes ?? DEFAULT_HTML_ASSET_HYDRATION_MAX_BYTES));
  const kept: TBlob[] = [];
  let totalBytes = 0;

  for (let start = 0; start < assets.length && totalBytes < maxTotalBytes; start += concurrency) {
    const batch = assets.slice(start, start + concurrency);
    const batchBlobs = await Promise.all(batch.map(asset => loadBlob(asset).catch(() => null)));
    for (const blob of batchBlobs) {
      if (!blob) continue;
      // Skip an individual blob that exceeds remaining budget without blocking smaller trailing figures.
      if (totalBytes + blob.data.length > maxTotalBytes) continue;
      totalBytes += blob.data.length;
      kept.push(blob);
    }
  }
  return kept;
}

export function createKeyedSingleflight<T>(): (key: string, fn: () => Promise<T>) => Promise<T> {
  const inFlight = new Map<string, Promise<T>>();
  return (key: string, fn: () => Promise<T>): Promise<T> => {
    const existing = inFlight.get(key);
    if (existing) return existing;
    const run = Promise.resolve().then(fn);
    inFlight.set(key, run);
    return run.finally(() => {
      if (inFlight.get(key) === run) {
        inFlight.delete(key);
      }
    });
  };
}

export function shouldSkipDuplicateActionExecution(
  latest: Pick<ActionItemRecord, "kind" | "status" | "externalId"> | null | undefined,
): boolean {
  if (!latest) return true;
  if (isTerminalActionStatus(latest.status)) return true;
  if (latest.kind === "calendarEvent" && latest.status === "scheduled" && Boolean(latest.externalId)) return true;
  if (latest.kind === "task" && (latest.status === "created" || latest.status === "completed") && Boolean(latest.externalId)) return true;
  return false;
}

/** Bounded sliding-window per-user rate limiter for expensive LLM / STT routes. */
export class SlidingWindowRateLimiter {
  private readonly buckets = new Map<string, number[]>();

  constructor(
    private readonly maxRequests: number,
    private readonly windowMs: number,
    private readonly maxTrackedKeys = 1000,
  ) {}

  consume(key: string, nowMs = Date.now()): RateLimitResult {
    const cutoff = nowMs - this.windowMs;
    const prev = (this.buckets.get(key) ?? []).filter(t => t > cutoff);

    if (prev.length >= this.maxRequests) {
      // Refresh LRU recency so actively rate-limited keys cannot be evicted by spoofed keys.
      this.buckets.delete(key);
      this.buckets.set(key, prev);
      const oldest = prev[0] ?? nowMs;
      const retryMs = Math.max(1000, oldest + this.windowMs - nowMs);
      return {
        allowed: false,
        limit: this.maxRequests,
        remaining: 0,
        retryAfterSeconds: Math.ceil(retryMs / 1000),
        resetEpochSeconds: Math.ceil((oldest + this.windowMs) / 1000),
      };
    }

    prev.push(nowMs);
    // Refresh LRU recency before enforcing the bounded-key cap.
    this.buckets.delete(key);
    this.buckets.set(key, prev);
    if (this.buckets.size > this.maxTrackedKeys) {
      const firstKey = this.buckets.keys().next().value;
      if (firstKey !== undefined) this.buckets.delete(firstKey);
    }

    const oldest = prev[0] ?? nowMs;
    return {
      allowed: true,
      limit: this.maxRequests,
      remaining: Math.max(0, this.maxRequests - prev.length),
      retryAfterSeconds: 0,
      resetEpochSeconds: Math.ceil((oldest + this.windowMs) / 1000),
    };
  }
}

export function deriveSessionTitle(rawText: string, ideasSummary?: string): string {
  const firstBullet = (ideasSummary || "")
    .split("\n")
    .map(l => l.replace(/^[-*\d.\s]+/, "").replace(/\*\*/g, "").trim())
    .find(Boolean);
  const candidate = firstBullet || rawText.trim().split(/[.!?\n]/)[0]?.trim() || "Voice Capture";
  return candidate.length > 64 ? candidate.slice(0, 61).trimEnd() + "..." : candidate;
}

export function formatQuickCaptureSpokenSummary(params: {
  eventCount: number;
  taskCount: number;
  searchCount: number;
  autoExecutedCount: number;
  firstSearchAnswer?: string;
}): string {
  const { eventCount, taskCount, searchCount, autoExecutedCount, firstSearchAnswer } = params;
  const total = eventCount + taskCount + searchCount;
  if (total === 0) return "Captured your note to Meeker memory.";

  const cleanAnswer = (firstSearchAnswer || "").trim();
  if (searchCount === 1 && eventCount === 0 && taskCount === 0 && cleanAnswer) {
    return cleanAnswer.length > 220 ? cleanAnswer.slice(0, 217).trimEnd() + "..." : cleanAnswer;
  }

  const parts: string[] = [];
  if (eventCount > 0) parts.push(`${eventCount} event${eventCount === 1 ? "" : "s"}`);
  if (taskCount > 0) parts.push(`${taskCount} task${taskCount === 1 ? "" : "s"}`);
  if (searchCount > 0) parts.push(`${searchCount} research item${searchCount === 1 ? "" : "s"}`);

  const joined = parts.length === 1
    ? parts[0]
    : parts.length === 2
      ? `${parts[0]} and ${parts[1]}`
      : `${parts.slice(0, -1).join(", ")}, and ${parts[parts.length - 1]}`;
  const suffix = autoExecutedCount > 0 ? `, auto-approved ${autoExecutedCount}` : "";
  return `Captured ${joined}${suffix}.`;
}

export function localGreetingForTimeZone(date: Date, timeZone?: string): string {
  let hour = date.getUTCHours();
  if (timeZone && timeZone.trim()) {
    try {
      const formatted = new Intl.DateTimeFormat("en-US", {
        timeZone: timeZone.trim(),
        hour: "numeric",
        hour12: false,
      }).format(date);
      const parsed = Number.parseInt(formatted, 10);
      if (!Number.isNaN(parsed)) hour = parsed % 24;
    } catch {
      // Invalid IANA timezone string: fall back safely to UTC hour.
    }
  }
  return hour < 12 ? "Good morning" : hour < 17 ? "Good afternoon" : "Good evening";
}

const PRIORITY_RANK: Record<string, number> = {
  urgent: 3,
  high: 2,
  normal: 1,
  low: 0,
};

export function rankPriorityTasks<T extends { pinned?: boolean; priority?: string; dueDate?: string; updatedAt?: string }>(
  tasks: T[],
): T[] {
  return [...tasks].sort((a, b) => {
    if (Boolean(a.pinned) !== Boolean(b.pinned)) return a.pinned ? -1 : 1;
    const pa = PRIORITY_RANK[a.priority ?? "normal"] ?? 1;
    const pb = PRIORITY_RANK[b.priority ?? "normal"] ?? 1;
    if (pa !== pb) return pb - pa;
    const da = a.dueDate || "9999-12-31";
    const db = b.dueDate || "9999-12-31";
    if (da !== db) return da.localeCompare(db);
    return (b.updatedAt || "").localeCompare(a.updatedAt || "");
  });
}

/**
 * Extracts durable session artifacts (`mathExpressions`, `visuals`, and optionally `correctedText`
 * when `rawText` is unchanged) from an existing `SessionRecord` before a full-overwrite `upsertSession`.
 */
export function preservedSessionArtifacts(
  existing: Pick<SessionRecord, "mathExpressions" | "visuals" | "rawText" | "correctedText"> | null | undefined,
  opts?: { preserveCorrectedIfRawTextMatches?: string },
): Partial<Pick<SessionRecord, "mathExpressions" | "visuals" | "correctedText">> {
  if (!existing) return {};
  const out: Partial<Pick<SessionRecord, "mathExpressions" | "visuals" | "correctedText">> = {};
  if (existing.mathExpressions && existing.mathExpressions.length > 0) {
    out.mathExpressions = existing.mathExpressions;
  }
  if (existing.visuals && existing.visuals.length > 0) {
    out.visuals = existing.visuals;
  }
  if (
    opts?.preserveCorrectedIfRawTextMatches !== undefined
    && existing.correctedText
    && existing.rawText === opts.preserveCorrectedIfRawTextMatches
  ) {
    out.correctedText = existing.correctedText;
  }
  return out;
}

export const MAX_SSE_PER_USER = 6;
export const MAX_SSE_BUFFER_BYTES = 512 * 1024;

export interface SseRequestLike {
  aborted?: boolean;
  setTimeout(msecs: number): unknown;
  once(event: "aborted", listener: () => void): unknown;
}

export interface SseResponseLike {
  writableEnded: boolean;
  destroyed: boolean;
  writableLength: number;
  socket?: { destroyed?: boolean } | null;
  setTimeout(msecs: number): unknown;
  status(code: number): { json(body: unknown): unknown };
  write(chunk: string): unknown;
  end(): unknown;
  destroy(): unknown;
  once(event: "close" | "error", listener: () => void): unknown;
}

export interface SseTimerHandle {
  unref?: () => unknown;
}

export interface SseStreamHandle {
  send: (payload: unknown) => void;
  close: () => void;
  isClosed: () => boolean;
  attachCleanup: (fn: () => void) => void;
}

export interface SseStreamRegistryOptions {
  maxPerUser?: number;
  maxBufferBytes?: number;
  onStalledWarn?: (userId: string, writableLength: number) => void;
  setIntervalFn?: (fn: () => void, ms: number) => SseTimerHandle;
  clearIntervalFn?: (handle: SseTimerHandle) => void;
}

export interface SseStreamRegistry {
  register: (
    userId: string,
    req: SseRequestLike,
    res: SseResponseLike,
    pingMs: number,
    onCleanup?: () => void,
  ) => SseStreamHandle | null;
  closeAll: () => void;
  activeCount: () => number;
  activeCountForUser: (userId: string) => number;
  activeUserCount: () => number;
}

// Never check req.destroyed: on Node 16+/22+, healthy GET SSE requests finish body intake
// immediately and mark IncomingMessage.destroyed === true while res remains open and writable.
export function isSseStreamDisconnected(req: SseRequestLike, res: SseResponseLike): boolean {
  return res.writableEnded || res.destroyed || Boolean(res.socket?.destroyed) || Boolean(req.aborted);
}

/**
 * Tracks active SSE streams with per-user concurrency caps, early-disconnect rejection,
 * stalled-client backpressure protection, idempotent cleanup attachment, and synchronous closeAll().
 */
export function createSseStreamRegistry(opts?: SseStreamRegistryOptions): SseStreamRegistry {
  const maxPerUser = opts?.maxPerUser ?? MAX_SSE_PER_USER;
  const maxBufferBytes = opts?.maxBufferBytes ?? MAX_SSE_BUFFER_BYTES;
  const warnStalled =
    opts?.onStalledWarn ??
    ((userId: string, writableLength: number) => {
      console.warn(`[sse] Closing stalled SSE client for ${userId} (writableLength=${writableLength} B)`);
    });
  const setIntervalFn = opts?.setIntervalFn ?? ((fn: () => void, ms: number) => setInterval(fn, ms));
  const clearIntervalFn =
    opts?.clearIntervalFn ?? ((handle: SseTimerHandle) => clearInterval(handle as ReturnType<typeof setInterval>));

  const activeClosers = new Map<SseResponseLike, () => void>();
  const activeByUser = new Map<string, Set<SseResponseLike>>();

  const register = (
    userId: string,
    req: SseRequestLike,
    res: SseResponseLike,
    pingMs: number,
    onCleanup?: () => void,
  ): SseStreamHandle | null => {
    if (isSseStreamDisconnected(req, res)) {
      return null;
    }

    let userSet = activeByUser.get(userId);
    if (userSet && userSet.size >= maxPerUser) {
      res.status(429).json({ error: "Too many concurrent event streams for this account." });
      return null;
    }

    let closed = false;
    const cleanups = new Set<() => void>();
    const ranCleanups = new WeakSet<() => void>();
    if (onCleanup) cleanups.add(onCleanup);

    const runCleanupOnce = (fn: () => void) => {
      if (ranCleanups.has(fn)) return;
      ranCleanups.add(fn);
      try {
        fn();
      } catch {}
    };

    let ping: SseTimerHandle | null = null;

    const close = () => {
      if (closed) return;
      closed = true;
      if (ping !== null) {
        clearIntervalFn(ping);
        ping = null;
      }
      activeClosers.delete(res);
      const set = activeByUser.get(userId);
      if (set) {
        set.delete(res);
        if (set.size === 0) activeByUser.delete(userId);
      }
      const pending = Array.from(cleanups);
      cleanups.clear();
      for (const fn of pending) {
        runCleanupOnce(fn);
      }
      if (!res.writableEnded && !res.destroyed) {
        try {
          res.end();
        } catch {}
      }
    };

    const attachCleanup = (fn: () => void) => {
      if (closed) {
        runCleanupOnce(fn);
        return;
      }
      cleanups.add(fn);
    };

    const safeWrite = (chunk: string) => {
      if (closed || isSseStreamDisconnected(req, res)) {
        close();
        return;
      }
      if (res.writableLength > maxBufferBytes) {
        warnStalled(userId, res.writableLength);
        close();
        try {
          res.destroy();
        } catch {}
        return;
      }
      try {
        res.write(chunk);
      } catch {
        close();
      }
    };

    req.setTimeout(0);
    res.setTimeout(0);
    if (!userSet) {
      userSet = new Set();
      activeByUser.set(userId, userSet);
    }
    userSet.add(res);
    activeClosers.set(res, close);

    ping = setIntervalFn(() => safeWrite(": ping\n\n"), pingMs);
    ping.unref?.();
    res.once("close", close);
    res.once("error", close);
    req.once("aborted", close);

    return {
      send: (payload: unknown) => {
        if (closed || isSseStreamDisconnected(req, res)) {
          close();
          return;
        }
        safeWrite(`data: ${JSON.stringify(payload)}\n\n`);
      },
      close,
      isClosed: () => closed,
      attachCleanup,
    };
  };

  const closeAll = () => {
    for (const close of Array.from(activeClosers.values())) {
      try {
        close();
      } catch {}
    }
    activeClosers.clear();
    activeByUser.clear();
  };

  return {
    register,
    closeAll,
    activeCount: () => activeClosers.size,
    activeCountForUser: (userId: string) => activeByUser.get(userId)?.size ?? 0,
    activeUserCount: () => activeByUser.size,
  };
}

// Self-check
if (import.meta.url && process.argv[1] === fileURLToPath(import.meta.url)) {
  (async () => {
  assert.equal(cleanJsonString('```json\n{"a":1,}\n```'), '{"a":1}');
  const ctrlParsed = JSON.parse(cleanJsonString('{"md":"line 1\nline 2\tindented\r\nline 3",}'));
  assert.equal(ctrlParsed.md, "line 1\nline 2\tindented\r\nline 3");
  assert.equal(splitTiers("CONDENSED: Short.\nDETAILED: Long explanation.").condensed, "Short.");
  const richSplit = splitTiers(
    "**CONDENSED:** Top picks in Tokyo are Glitch and Koffee Mameya.\n**DETAILED:**\n```markdown\n## Overview\nGreat coffee.\n\n| Shop | Neighborhood |\n| --- | --- |\n| Glitch | Jimbocho |\n```",
  );
  assert.equal(richSplit.condensed, "Top picks in Tokyo are Glitch and Koffee Mameya.");
  assert.ok(richSplit.inDepth.startsWith("## Overview"));
  assert.ok(richSplit.inDepth.includes("| Glitch | Jimbocho |"));
  assert.ok(!richSplit.inDepth.includes("```markdown"));
  assert.ok(buildResearchPrompt("Tokyo coffee").includes("GitHub-Flavored Markdown"));
  assert.ok(buildResearchPrompt("iPhone vs Pixel", "compare").includes("Side-by-Side Comparison"));
  assert.ok(buildResearchPrompt("Quantum error correction", "deep").includes("Actionable Playbook"));

  const R = "2026-06-27T09:00:00";
  const plan = resolvePlanDates({
    calendarEvents: [
      { title: "Dentist", sourceText: "dentist tomorrow at 3pm", start: "2026-01-01T09:00:00", allDay: false },
      { title: "Recording", sourceText: "recording from 8:00 AM to 5:00 PM on Friday", start: "2026-01-01T08:00:00", allDay: false },
    ],
    tasks: [{ title: "Passport", sourceText: "renew passport by Friday", dueDate: "2026-01-01" }],
  }, R);
  assert.equal(plan.calendarEvents[0].start, "2026-06-28T15:00:00");
  assert.equal(plan.calendarEvents[0].end, "2026-06-28T15:30:00");
  assert.equal(plan.calendarEvents[1].end, "2026-07-03T17:00:00");
  assert.equal(plan.tasks[0].dueDate, "2026-07-03");

  // Autonomy consent gate
  assert.equal(isAutoExecutable({ status: "pending", explicitCommand: true, uncertain: false }, "manual", true), false);
  assert.equal(isAutoExecutable({ status: "pending", explicitCommand: true, uncertain: false }, "consent", false), true);
  assert.equal(isAutoExecutable({ status: "pending", explicitCommand: false, uncertain: false }, "consent", true), false);
  assert.equal(isAutoExecutable({ status: "pending", explicitCommand: false, uncertain: false }, "auto", false), true);
  assert.equal(isAutoExecutable({ status: "undone", explicitCommand: true, uncertain: false }, "auto", true), false);

  // Plan merge
  const merged = mergeList("tasks", [{ title: "Call the plumber", notes: "leak" }], [
    { title: "Call plumber", notes: "", dueDate: "2026-08-21", status: "created", taskId: "t1" },
  ] as any);
  assert.equal(merged.length, 1);
  assert.equal((merged[0] as any).taskId, "t1");
  assert.equal((merged[0] as any).dueDate, "2026-08-21");

  // Correction applier
  const base = "I went to the stork store.";
  const tokens = [...base.matchAll(/\S+/g)].map(m => ({ text: m[0], start: m.index!, end: m.index! + m[0].length }));
  assert.equal(applyCorrections(base, tokens, [{ index: 4, from: "stork", to: "" }]).text, "I went to the store.");

  // Security headers helper
  const pubHeaders: Record<string, string> = {};
  applySecurityHeaders((k, v) => { pubHeaders[k] = v; }, false);
  assert.equal(pubHeaders["X-Content-Type-Options"], "nosniff");
  assert.equal(pubHeaders["X-Frame-Options"], "DENY");
  assert.equal(pubHeaders["Referrer-Policy"], "no-referrer");
  assert.equal(pubHeaders["Cache-Control"], undefined);

  const privHeaders: Record<string, string> = {};
  applySecurityHeaders((k, v) => { privHeaders[k] = v; }, true);
  assert.equal(privHeaders["Cache-Control"], PRIVATE_CACHE_CONTROL);

  // Memory archive stats
  const emptyStats = computeMemoryArchiveStats([], [], false);
  assert.equal(emptyStats.avgCompactionPercent, 0);
  assert.equal(emptyStats.sessionCount, 0);
  const nonEmptyStats = computeMemoryArchiveStats(
    [{ rawText: "One two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen sixteen", liveSummary: "- Key point" }],
    [{ status: "pending" }, { status: "completed" }, { status: "created" }],
    true,
  );
  assert.equal(nonEmptyStats.sessionCount, 1);
  assert.equal(nonEmptyStats.totalWords, 16);
  assert.equal(nonEmptyStats.openActionsCount, 2);
  assert.ok(nonEmptyStats.savedTokensEstimate > 0);
  assert.ok(nonEmptyStats.avgCompactionPercent > 0);

  // Request ID sanitization, public base URL resolution, structured logging & OpenAPI spec
  assert.equal(normalizeRequestId("req_123-abc\r\nX-Evil: 1", "fb"), "req_123-abcX-Evil1");
  assert.equal(normalizeRequestId("   ", "fallback-id"), "fallback-id");
  // Spoofed X-Forwarded-Host MUST be ignored in favor of validated Host or fallback
  assert.equal(
    resolvePublicBaseUrl(
      { "x-forwarded-host": "evil.example", host: "meeker.example.run.app", "x-forwarded-proto": "http" },
      { envOverride: "" },
    ),
    "https://meeker.example.run.app",
  );
  assert.equal(
    resolvePublicBaseUrl({ "x-forwarded-host": "evil.example", "x-forwarded-proto": "https" }, { envOverride: "" }),
    "http://127.0.0.1:8080",
  );
  assert.equal(
    resolvePublicBaseUrl({ host: "evil.example/injected" }, { envOverride: "" }),
    "http://127.0.0.1:8080",
  );
  assert.equal(
    resolvePublicBaseUrl({ host: "user@evil.example" }, { envOverride: "" }),
    "http://127.0.0.1:8080",
  );
  assert.equal(
    resolvePublicBaseUrl({ host: "evil.example\\path" }, { envOverride: "" }),
    "http://127.0.0.1:8080",
  );
  assert.equal(
    resolvePublicBaseUrl({ host: "evil.example\r\nX-Test: 1" }, { envOverride: "" }),
    "http://127.0.0.1:8080",
  );
  assert.equal(
    resolvePublicBaseUrl({ host: "localhost:8080" }, { protocol: "http", envOverride: "" }),
    "http://localhost:8080",
  );
  assert.equal(
    resolvePublicBaseUrl({ "x-forwarded-host": "evil.example", host: "localhost:8080" }, { envOverride: "https://custom.meeker.dev/" }),
    "https://custom.meeker.dev",
  );
  assert.equal(
    formatStructuredRequestLog({ requestId: "r1", method: "GET", path: "/api/health", status: 200, latencyMs: 12 }).severity,
    "INFO",
  );
  assert.equal(
    formatStructuredRequestLog({ requestId: "r2", method: "POST", path: "/api/live", status: 400, latencyMs: 5 }).severity,
    "WARNING",
  );
  assert.equal(
    formatStructuredRequestLog({ requestId: "r3", method: "POST", path: "/api/live", status: 502, latencyMs: 88 }).severity,
    "ERROR",
  );
  const spec = buildOpenApiSpec("gemini-4-hydrogen");
  assert.equal(spec.openapi, "3.1.0");
  assert.equal(spec.info.version, "2.1.1");
  assert.ok(
    spec.paths["/api/health"]
      && spec.paths["/api/memory/stats"]
      && spec.paths["/api/actions/{id}"]
      && spec.paths["/api/actions/{id}/approve"]
      && spec.paths["/api/actions/{id}/undo"]
      && spec.paths["/api/sessions/{id}"]?.patch
      && spec.paths["/api/events/stream"]
      && spec.paths["/api/adk/events/stream"]
      && spec.paths["/api/research/{itemId}/whitepaper"]
      && spec.paths["/api/research/reports/{reportId}/google-doc"]
      && spec.paths["/api/research/reports/{reportId}/google-slides"]
      && spec.paths["/api/research/reports/{reportId}/google-sheet"]
      && spec.paths["/api/research/google-sheet"]
      && spec.paths["/api/research/reports/{reportId}/share"]
      && spec.paths["/api/research/reports/{reportId}/audio"]
      && spec.paths["/api/research/reports/{reportId}/audio/preview"]
      && spec.paths["/api/research/reports/{reportId}/audio/download"]
      && spec.paths["/api/slides/media/{token}"]
      && spec.paths["/r/{token}"]
      && spec.paths["/r/{token}/audio"]
      && spec.paths["/api/devices/register"]
      && spec.paths["/api/cron/proactive-briefings"]
      && spec.paths["/api/meetings"]
      && spec.paths["/api/meetings/{meetingId}/finalize"]
      && spec.paths["/api/account/merge-anonymous"],
  );

  // Sliding-window rate limiter & LRU bounded key eviction
  const rl = new SlidingWindowRateLimiter(2, 60_000, 2);
  const t0 = 1_700_000_000_000;
  assert.equal(rl.consume("u1", t0).allowed, true);
  assert.equal(rl.consume("u1", t0 + 1000).remaining, 0);
  const blocked = rl.consume("u1", t0 + 2000);
  assert.equal(blocked.allowed, false);
  assert.ok(blocked.retryAfterSeconds >= 58);
  assert.equal(rl.consume("u2", t0 + 2000).allowed, true);
  // Adding a 3rd key evicts the least-recently-used key (u1) so map size never grows unboundedly
  assert.equal(rl.consume("u3", t0 + 3000).allowed, true);
  assert.equal(rl.consume("u1", t0 + 4000).allowed, true);
  assert.equal(rl.consume("u1", t0 + 65_000).allowed, true);

  // Active rate-limited entry refreshes LRU recency so a spoofed key evicts idle u2 instead of blocked u1
  const rlLru = new SlidingWindowRateLimiter(2, 60_000, 2);
  assert.equal(rlLru.consume("hot", t0).allowed, true);
  assert.equal(rlLru.consume("hot", t0 + 500).allowed, true);
  assert.equal(rlLru.consume("idle", t0 + 1000).allowed, true);
  // Blocked hit refreshes "hot" recency ahead of "idle"
  assert.equal(rlLru.consume("hot", t0 + 1500).allowed, false);
  // Spoofed key evicts "idle", keeping "hot" rate-limited
  assert.equal(rlLru.consume("spoof", t0 + 2000).allowed, true);
  assert.equal(rlLru.consume("hot", t0 + 2500).allowed, false);

  // splitTiers & deriveSessionTitle edge cases
  const plainFallback = splitTiers("Just a single direct answer without explicit markers.");
  assert.equal(plainFallback.condensed, "Just a single direct answer without explicit markers.");
  assert.equal(splitTiers("").condensed, "");
  assert.equal(deriveSessionTitle("   "), "Voice Capture");
  assert.ok(deriveSessionTitle("A".repeat(120)).endsWith("..."));
  assert.ok(deriveSessionTitle("A".repeat(120)).length <= 64);

  // CORS origin allowlist helper
  const origins = parseAllowedOrigins("https://meeker.app, https://admin.meeker.app");
  assert.equal(isOriginAllowed(undefined, origins), true); // native iOS client
  assert.equal(isOriginAllowed("https://meeker.app", origins), true);
  assert.equal(isOriginAllowed("https://evil.example", origins), false);
  assert.equal(isOriginAllowed("https://any.example", []), true);

  // Audio MIME normalization & allowlist
  assert.equal(normalizeAudioMimeType(undefined), "audio/wav");
  assert.equal(normalizeAudioMimeType("  "), "audio/wav");
  assert.equal(normalizeAudioMimeType("audio/webm; codecs=opus"), "audio/webm");
  assert.equal(normalizeAudioMimeType("AUDIO/M4A"), "audio/m4a");
  assert.equal(normalizeAudioMimeType("application/javascript"), null);
  assert.equal(normalizeAudioMimeType("text/html"), null);

  // Quick-capture spoken summary formatting
  assert.equal(
    formatQuickCaptureSpokenSummary({ eventCount: 0, taskCount: 0, searchCount: 0, autoExecutedCount: 0 }),
    "Captured your note to Meeker memory.",
  );
  assert.equal(
    formatQuickCaptureSpokenSummary({ eventCount: 0, taskCount: 0, searchCount: 1, autoExecutedCount: 0 }),
    "Captured 1 research item.",
  );
  assert.equal(
    formatQuickCaptureSpokenSummary({
      eventCount: 0, taskCount: 0, searchCount: 1, autoExecutedCount: 1,
      firstSearchAnswer: "Glitch Coffee and Koffee Mameya are top picks in Tokyo.",
    }),
    "Glitch Coffee and Koffee Mameya are top picks in Tokyo.",
  );
  assert.equal(
    formatQuickCaptureSpokenSummary({ eventCount: 1, taskCount: 2, searchCount: 1, autoExecutedCount: 2 }),
    "Captured 1 event, 2 tasks, and 1 research item, auto-approved 2.",
  );

  // Timezone-aware daily briefing greeting & priority task ranking
  const refInstant = new Date("2026-06-27T15:00:00Z"); // 08:00 PDT, 16:00 BST, 00:00 JST, 15:00 UTC
  assert.equal(localGreetingForTimeZone(refInstant, "America/Los_Angeles"), "Good morning");
  assert.equal(localGreetingForTimeZone(refInstant, "Europe/London"), "Good afternoon");
  assert.equal(localGreetingForTimeZone(refInstant, "Asia/Tokyo"), "Good morning");
  assert.equal(localGreetingForTimeZone(new Date("2026-06-27T02:00:00Z"), "America/Los_Angeles"), "Good evening");
  assert.equal(localGreetingForTimeZone(refInstant, "Mars/Olympus"), "Good afternoon"); // safe fallback to UTC

  const ranked = rankPriorityTasks([
    { id: "normal-soon", priority: "normal", dueDate: "2026-06-28" },
    { id: "urgent-later", priority: "urgent", dueDate: "2026-07-05" },
    { id: "pinned-low", pinned: true, priority: "low", dueDate: "2026-08-01" },
  ]);
  assert.deepEqual(ranked.map(t => t.id), ["pinned-low", "urgent-later", "normal-soon"]);

  // Share reader CSP & timing-safe secret verification
  const readerHeaders: Record<string, string> = {};
  applyShareReaderSecurityHeaders((k, v) => { readerHeaders[k] = v; });
  assert.ok(readerHeaders["Content-Security-Policy"]?.includes("default-src 'none'"));
  assert.ok(readerHeaders["Content-Security-Policy"]?.includes("media-src 'self' https://storage.googleapis.com"));
  assert.ok(!readerHeaders["Content-Security-Policy"]?.includes("script-src"));
  assert.ok(readerHeaders["Content-Security-Policy"]?.includes("frame-ancestors 'none'"));
  assert.ok(readerHeaders["X-Robots-Tag"]?.includes("noindex"));
  assert.equal(readerHeaders["Strict-Transport-Security"], "max-age=31536000; includeSubDomains");
  assert.equal(verifyTimingSafeSecret("super-secret-token", "super-secret-token"), true);
  assert.equal(verifyTimingSafeSecret("super-secret-toke", "super-secret-token"), false);
  assert.equal(verifyTimingSafeSecret("", "super-secret-token"), false);

  // RFC 9110 parseByteRange (standard, open-ended, suffix, out-of-bounds 416, malformed bytes=-)
  assert.deepEqual(parseByteRange(undefined, 1000), { kind: "none" });
  assert.deepEqual(parseByteRange("bytes=0-499", 1000), { kind: "range", start: 0, end: 499 });
  assert.deepEqual(parseByteRange("bytes=500-2000", 1000), { kind: "range", start: 500, end: 999 });
  assert.deepEqual(parseByteRange("bytes=500-", 1000), { kind: "range", start: 500, end: 999 });
  assert.deepEqual(parseByteRange("bytes=-200", 1000), { kind: "range", start: 800, end: 999 });
  assert.deepEqual(parseByteRange("bytes=-5000", 1000), { kind: "range", start: 0, end: 999 });
  assert.deepEqual(parseByteRange("bytes=-", 1000), { kind: "none" });
  assert.deepEqual(parseByteRange("bytes=2000-", 1000), { kind: "unsatisfiable", unsatisfiable: true });
  assert.deepEqual(parseByteRange("bytes=1000-1000", 1000), { kind: "unsatisfiable", unsatisfiable: true });
  assert.deepEqual(parseByteRange("bytes=600-500", 1000), { kind: "unsatisfiable", unsatisfiable: true });
  assert.deepEqual(parseByteRange("bytes=-0", 1000), { kind: "unsatisfiable", unsatisfiable: true });
  assert.deepEqual(parseByteRange("bytes=0-0", 0), { kind: "unsatisfiable", unsatisfiable: true });

  // Metadata-based share reader ETag stability & invalidation
  const etagBase = computeShareReaderETag({
    reportId: "wp_1",
    reportUpdatedAt: "2026-12-18T10:00:00.000Z",
    token: "a".repeat(64),
    includeSlidesLink: true,
    includeAudio: true,
    includeVideo: true,
    includeParallaxStory: true,
    brandKit: { enabled: true, brandName: "Acme", primaryHex: "#112233", secondaryHex: "#445566" },
  });
  const etagSame = computeShareReaderETag({
    reportId: "wp_1",
    reportUpdatedAt: "2026-12-18T10:00:00.000Z",
    token: "a".repeat(64),
    includeSlidesLink: true,
    includeAudio: true,
    includeVideo: true,
    includeParallaxStory: true,
    brandKit: { enabled: true, brandName: "Acme", primaryHex: "#112233", secondaryHex: "#445566" },
  });
  assert.equal(etagBase, etagSame);
  assert.equal(matchesIfNoneMatch(etagBase, etagBase), true);
  assert.equal(matchesIfNoneMatch(`W/${etagBase}`, etagBase), true);
  assert.equal(matchesIfNoneMatch('"other"', etagBase), false);
  assert.notEqual(
    etagBase,
    computeShareReaderETag({
      reportId: "wp_1",
      reportUpdatedAt: "2026-12-18T10:05:00.000Z",
      token: "a".repeat(64),
      includeSlidesLink: true,
      includeAudio: true,
      includeVideo: true,
      includeParallaxStory: true,
      brandKit: { enabled: true, brandName: "Acme", primaryHex: "#112233", secondaryHex: "#445566" },
    }),
  );
  assert.notEqual(
    etagBase,
    computeShareReaderETag({
      reportId: "wp_1",
      reportUpdatedAt: "2026-12-18T10:00:00.000Z",
      token: "a".repeat(64),
      includeSlidesLink: false,
      includeAudio: true,
      includeVideo: true,
      includeParallaxStory: true,
      brandKit: { enabled: true, brandName: "Acme", primaryHex: "#112233", secondaryHex: "#445566" },
    }),
  );
  assert.notEqual(
    etagBase,
    computeShareReaderETag({
      reportId: "wp_1",
      reportUpdatedAt: "2026-12-18T10:00:00.000Z",
      token: "a".repeat(64),
      includeSlidesLink: true,
      includeAudio: true,
      includeVideo: true,
      includeParallaxStory: true,
      brandKit: { enabled: true, brandName: "Acme", primaryHex: "#990000", secondaryHex: "#445566" },
    }),
  );
  // FUNC-2: ETag must also invalidate when includeTutorial, includeStudyDeck, or allowStudentSync flips
  assert.notEqual(
    etagBase,
    computeShareReaderETag({
      reportId: "wp_1",
      reportUpdatedAt: "2026-12-18T10:00:00.000Z",
      token: "a".repeat(64),
      includeSlidesLink: true,
      includeAudio: true,
      includeVideo: true,
      includeParallaxStory: true,
      includeTutorial: false,
      brandKit: { enabled: true, brandName: "Acme", primaryHex: "#112233", secondaryHex: "#445566" },
    }),
  );
  assert.notEqual(
    etagBase,
    computeShareReaderETag({
      reportId: "wp_1",
      reportUpdatedAt: "2026-12-18T10:00:00.000Z",
      token: "a".repeat(64),
      includeSlidesLink: true,
      includeAudio: true,
      includeVideo: true,
      includeParallaxStory: true,
      includeStudyDeck: false,
      brandKit: { enabled: true, brandName: "Acme", primaryHex: "#112233", secondaryHex: "#445566" },
    }),
  );
  assert.notEqual(
    etagBase,
    computeShareReaderETag({
      reportId: "wp_1",
      reportUpdatedAt: "2026-12-18T10:00:00.000Z",
      token: "a".repeat(64),
      includeSlidesLink: true,
      includeAudio: true,
      includeVideo: true,
      includeParallaxStory: true,
      allowStudentSync: true,
      brandKit: { enabled: true, brandName: "Acme", primaryHex: "#112233", secondaryHex: "#445566" },
    }),
  );

  // asyncHandler forwards rejected promises and sync throws to next(err)
  const forwardedErrors: unknown[] = [];
  const wrappedAsync = asyncHandler(async () => {
    throw new Error("async-boom");
  });
  wrappedAsync({} as any, {} as any, (err?: unknown) => forwardedErrors.push(err));
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(forwardedErrors.length, 1);
  assert.equal((forwardedErrors[0] as Error).message, "async-boom");

  const wrappedSync = asyncHandler(() => {
    throw new Error("sync-boom");
  });
  wrappedSync({} as any, {} as any, (err?: unknown) => forwardedErrors.push(err));
  assert.equal(forwardedErrors.length, 2);
  assert.equal((forwardedErrors[1] as Error).message, "sync-boom");

  // SEC-9: Monotonic terminal action status guards & Object.hasOwn workspace action lookup
  assert.equal(isTerminalActionStatus("dismissed"), true);
  assert.equal(isTerminalActionStatus("undone"), true);
  assert.equal(isTerminalActionStatus("pending"), false);
  assert.equal(isTerminalActionStatus("completed"), false);
  assert.equal(isTerminalActionStatus(undefined), false);

  assert.equal(isAllowedPatchOnAction("dismissed", { status: "pending" }), false);
  assert.equal(isAllowedPatchOnAction("dismissed", { status: "completed" }), false);
  assert.equal(isAllowedPatchOnAction("dismissed", { status: "undone" }), false);
  assert.equal(isAllowedPatchOnAction("dismissed", { title: "Revived" }), false);
  assert.equal(isAllowedPatchOnAction("dismissed", { status: "dismissed", title: "Mutated" }), false);
  assert.equal(isAllowedPatchOnAction("dismissed", { status: "dismissed" }), true);
  assert.equal(isAllowedPatchOnAction("undone", { status: "pending" }), false);
  assert.equal(isAllowedPatchOnAction("undone", { notes: "Edited" }), false);
  assert.equal(isAllowedPatchOnAction("undone", { status: "undone" }), true);
  assert.equal(isAllowedPatchOnAction("undone", { status: "dismissed" }), true);
  // Negative controls: active statuses allow normal edits and status transitions
  assert.equal(isAllowedPatchOnAction("pending", { title: "Updated", status: "completed" }), true);
  assert.equal(isAllowedPatchOnAction("created", { status: "pending" }), true);
  assert.equal(isAllowedPatchOnAction("completed", { status: "pending" }), true);

  const sampleActions = { create_task: { id: "task" } };
  assert.equal(resolveWorkspaceAction(sampleActions, "__proto__"), undefined);
  assert.equal(resolveWorkspaceAction(sampleActions, "constructor"), undefined);
  assert.equal(resolveWorkspaceAction(sampleActions, "toString"), undefined);
  assert.equal(resolveWorkspaceAction(sampleActions, "valueOf"), undefined);
  assert.equal(resolveWorkspaceAction(sampleActions, "hasOwnProperty"), undefined);
  assert.deepEqual(resolveWorkspaceAction(sampleActions, "create_task"), { id: "task" });

  // REL-1: HTTP 206/304/Content-Range gzip skip, unconditional Vary, Report HTML CSP, and IANA timeZone validation
  assert.deepEqual(
    evaluateGzipCompression({
      acceptEncoding: "gzip, br",
      contentType: "image/svg+xml",
      contentEncoding: undefined,
      contentRange: "bytes 0-2047/4096",
      statusCode: 206,
      byteLength: 2048,
    }),
    { varyAcceptEncoding: false, shouldCompress: false },
  );
  assert.deepEqual(
    evaluateGzipCompression({
      acceptEncoding: "gzip",
      contentType: "application/json",
      contentEncoding: undefined,
      contentRange: undefined,
      statusCode: 304,
      byteLength: 2048,
    }),
    { varyAcceptEncoding: false, shouldCompress: false },
  );
  assert.deepEqual(
    evaluateGzipCompression({
      acceptEncoding: "gzip",
      contentType: "text/plain",
      contentEncoding: undefined,
      contentRange: "bytes 0-1023/2048",
      statusCode: 200,
      byteLength: 1024,
    }),
    { varyAcceptEncoding: false, shouldCompress: false },
  );
  assert.deepEqual(
    evaluateGzipCompression({
      acceptEncoding: "gzip;q=0",
      contentType: "application/json",
      contentEncoding: undefined,
      contentRange: undefined,
      statusCode: 200,
      byteLength: 4096,
    }),
    { varyAcceptEncoding: true, shouldCompress: false },
  );
  assert.deepEqual(
    evaluateGzipCompression({
      acceptEncoding: undefined,
      contentType: "application/json; charset=utf-8",
      contentEncoding: undefined,
      contentRange: undefined,
      statusCode: 200,
      byteLength: 4096,
    }),
    { varyAcceptEncoding: true, shouldCompress: false },
  );
  assert.deepEqual(
    evaluateGzipCompression({
      acceptEncoding: "gzip",
      contentType: "text/html; charset=utf-8",
      contentEncoding: undefined,
      contentRange: undefined,
      statusCode: 200,
      byteLength: 512,
    }),
    { varyAcceptEncoding: true, shouldCompress: false },
  );
  // Negative controls for gzip evaluation
  assert.deepEqual(
    evaluateGzipCompression({
      acceptEncoding: "deflate, gzip;q=0.8",
      contentType: "application/json; charset=utf-8",
      contentEncoding: undefined,
      contentRange: undefined,
      statusCode: 200,
      byteLength: 2048,
    }),
    { varyAcceptEncoding: true, shouldCompress: true },
  );
  assert.deepEqual(
    evaluateGzipCompression({
      acceptEncoding: "gzip",
      contentType: "video/mp4",
      contentEncoding: undefined,
      contentRange: undefined,
      statusCode: 200,
      byteLength: 4096,
    }),
    { varyAcceptEncoding: false, shouldCompress: false },
  );

  const reportHtmlHeaders: Record<string, string> = {};
  applyReportHtmlSecurityHeaders((k, v) => { reportHtmlHeaders[k] = v; });
  assert.equal(reportHtmlHeaders["Content-Security-Policy"], REPORT_HTML_CSP);
  assert.ok(reportHtmlHeaders["Content-Security-Policy"].includes("default-src 'none'"));
  assert.ok(!reportHtmlHeaders["Content-Security-Policy"].includes("script-src"));
  assert.equal(reportHtmlHeaders["X-Robots-Tag"], "noindex, nofollow, noarchive");
  assert.equal(reportHtmlHeaders["Cache-Control"], PRIVATE_CACHE_CONTROL);

  assert.equal(isValidIanaTimeZone("America/Los_Angeles"), true);
  assert.equal(isValidIanaTimeZone("UTC"), true);
  assert.equal(isValidIanaTimeZone("Etc/GMT+5"), true);
  assert.equal(isValidIanaTimeZone("Asia/Tokyo"), true);
  assert.equal(isValidIanaTimeZone("Mars/Olympus"), false);
  assert.equal(isValidIanaTimeZone(""), false);
  assert.equal(isValidIanaTimeZone(" UTC "), false);
  assert.equal(isValidIanaTimeZone("America/Los_Angeles\nX-Bad: 1"), false);
  assert.equal(isValidIanaTimeZone("A".repeat(65)), false);

  // SEC-13: keyed singleflight coalescing, error recovery, and duplicate action-execution guard
  const sf = createKeyedSingleflight<number>();
  let sfRuns = 0;
  const [sfA, sfB] = await Promise.all([
    sf("u1:act_1", async () => {
      sfRuns++;
      await new Promise(r => setTimeout(r, 15));
      return 42;
    }),
    sf("u1:act_1", async () => {
      sfRuns++;
      return 99;
    }),
  ]);
  assert.equal(sfRuns, 1, "concurrent calls on same key must coalesce");
  assert.equal(sfA, 42);
  assert.equal(sfB, 42);
  await assert.rejects(() => sf("u1:act_err", async () => { throw new Error("boom"); }), /boom/);
  assert.equal(await sf("u1:act_err", async () => 7), 7, "rejected singleflight must clean up key for retry");

  assert.equal(shouldSkipDuplicateActionExecution(null), true);
  assert.equal(shouldSkipDuplicateActionExecution({ kind: "task", status: "dismissed", externalId: undefined }), true);
  assert.equal(shouldSkipDuplicateActionExecution({ kind: "calendarEvent", status: "undone", externalId: undefined }), true);
  assert.equal(shouldSkipDuplicateActionExecution({ kind: "calendarEvent", status: "scheduled", externalId: "gcal_1" }), true);
  assert.equal(shouldSkipDuplicateActionExecution({ kind: "task", status: "created", externalId: "gtask_1" }), true);
  assert.equal(shouldSkipDuplicateActionExecution({ kind: "task", status: "completed", externalId: "gtask_1" }), true);
  // Negative controls: pending, failed, searchQuery, and unlinked items remain executable/retryable
  assert.equal(shouldSkipDuplicateActionExecution({ kind: "task", status: "pending", externalId: undefined }), false);
  assert.equal(shouldSkipDuplicateActionExecution({ kind: "task", status: "failed", externalId: undefined }), false);
  assert.equal(shouldSkipDuplicateActionExecution({ kind: "calendarEvent", status: "failed", externalId: undefined }), false);
  assert.equal(shouldSkipDuplicateActionExecution({ kind: "searchQuery", status: "completed", externalId: undefined }), false);

  // REL-4: bounded-concurrency + byte-capped report asset hydration (deterministic index order + oversize skip)
  let activeLoads = 0;
  let maxObservedConcurrency = 0;
  const hydrated = await hydrateReportAssetsBounded(
    [
      { id: "a0", size: 400, delayMs: 20 }, // slower than a1 — must still land first!
      { id: "a1", size: 400, delayMs: 4 },
      { id: "a_huge", size: 900, delayMs: 4 }, // exceeds remaining 200B budget -> skipped
      { id: "a3", size: 150, delayMs: 4 }, // fits inside remaining 200B budget -> kept!
      { id: "a4", size: 400, delayMs: 4 },
    ],
    async asset => {
      activeLoads++;
      maxObservedConcurrency = Math.max(maxObservedConcurrency, activeLoads);
      await new Promise(r => setTimeout(r, asset.delayMs));
      activeLoads--;
      return { id: asset.id, data: Buffer.alloc(asset.size) };
    },
    { concurrency: 2, maxTotalBytes: 1000 },
  );
  assert.ok(maxObservedConcurrency <= 2, `Expected concurrency <= 2, got ${maxObservedConcurrency}`);
  const hydratedTotalBytes = hydrated.reduce((sum, b) => sum + b.data.length, 0);
  assert.ok(hydratedTotalBytes <= 1000, `Expected hydrated bytes <= 1000, got ${hydratedTotalBytes}`);
  assert.deepEqual(hydrated.map(b => b.id), ["a0", "a1", "a3"], "Must preserve deterministic index order and keep small trailing asset after skipping oversized blob");

  // REL-4: preservedSessionArtifacts keeps mathExpressions & visuals across full-overwrite session saves
  // and preserves correctedText only when rawText matches.
  const preservedSameRaw = preservedSessionArtifacts(
    {
      rawText: "Solve x^2 = 9",
      correctedText: "Solve x^2 = 9.",
      mathExpressions: [{ id: "m1", title: "Quadratic", resultLatex: "x = \\pm 3", steps: [] }],
      visuals: [{ id: "v1", assetId: "vis_1", title: "Parabola", mode: "graph", mimeType: "image/png" }],
    },
    { preserveCorrectedIfRawTextMatches: "Solve x^2 = 9" },
  );
  assert.equal(preservedSameRaw.mathExpressions?.length, 1);
  assert.equal(preservedSameRaw.visuals?.length, 1);
  assert.equal(preservedSameRaw.correctedText, "Solve x^2 = 9.");

  const preservedChangedRaw = preservedSessionArtifacts(
    {
      rawText: "Old text",
      correctedText: "Old corrected.",
      mathExpressions: [{ id: "m1", title: "Quadratic", resultLatex: "x = \\pm 3", steps: [] }],
      visuals: [],
    },
    { preserveCorrectedIfRawTextMatches: "New text" },
  );
  assert.equal(preservedChangedRaw.mathExpressions?.length, 1);
  assert.equal("visuals" in preservedChangedRaw, false, "empty visuals array must not be injected");
  assert.equal("correctedText" in preservedChangedRaw, false, "stale correctedText must drop when rawText changes");
  assert.deepEqual(preservedSessionArtifacts(null), {});

  // FUNC-1: Large JSON route matcher and Cloud Run body-cap alignment
  assert.equal(isLargeJsonPath("/api/research/reports/wp_1/tutorial/drive"), true);
  assert.equal(isLargeJsonPath("/api/research/reports/wp_1/tutorial/drive/"), true);
  assert.equal(isLargeJsonPath("/api/research/reports/wp_1/tutorial/coach"), true);
  assert.equal(isLargeJsonPath("/api/research/reports/wp_1/practice-exam/ex_1/submit"), true);
  assert.equal(isLargeJsonPath("/api/research/reports/wp_1/practice-exam/ex_1/submit/"), true);
  assert.equal(isLargeJsonPath("/api/research/reports/wp_1/practice-exam/ex_1/submit?foo=1"), true);
  assert.equal(isLargeJsonPath("/api/research/reports/wp_1/sources"), true);
  assert.equal(isLargeJsonPath("/api/sources/ingest"), true);
  assert.equal(isLargeJsonPath("/api/sources/ingest?foo=1"), true);
  assert.equal(isLargeJsonPath("/api/courses/import-syllabus"), true);
  assert.equal(isLargeJsonPath("/api/transcribe-audio"), true);
  assert.equal(isLargeJsonPath("/api/meetings/mtg_1/chunk"), true);
  // Negative controls: standard routes stay capped at 2 MB
  assert.equal(isLargeJsonPath("/api/actions"), false);
  assert.equal(isLargeJsonPath("/api/research/reports/wp_1/tutorial"), false);
  assert.equal(isLargeJsonPath("/api/research/reports/wp_1/tutorial/progress"), false);
  assert.equal(isLargeJsonPath("/api/research/reports/wp_1/tutorial/drive/extra"), false);
  assert.equal(isLargeJsonPath("/api/research/reports//tutorial/drive"), false);
  assert.equal(isLargeJsonPath("/api/research/reports/wp_1/practice-exam"), false);
  assert.equal(isLargeJsonPath("/api/research/reports/wp_1/practice-exam/spec"), false);
  assert.equal(isLargeJsonPath("/api/research/reports/wp_1/practice-exam/ex_1/remediate"), false);
  assert.equal(isLargeJsonPath("/api/research/reports/wp_1/practice-exam/packet"), false);
  assert.equal(isLargeJsonPath("/api/research/reports/wp_1/practice-exam/answer-key"), false);
  assert.equal(isLargeJsonPath("/api/research/reports/wp_1/practice-exam/thumbnail"), false);
  assert.equal(isLargeJsonPath("/api/research/reports/wp_1/practice-exam//submit"), false);
  assert.equal(isLargeJsonPath("/api/research/reports//practice-exam/ex_1/submit"), false);
  assert.equal(isLargeJsonPath("/api/research/reports/wp_1/practice-exam/ex_1/submit/extra"), false);
  assert.equal(base64EncodedLength(0), 0);
  assert.equal(base64EncodedLength(3), 4);
  assert.equal(base64EncodedLength(4), 8);
  assert.ok(
    LARGE_JSON_BODY_LIMIT_BYTES < CLOUD_RUN_HTTP1_MAX_REQUEST_BYTES,
    "largeJsonParser limit must remain below Cloud Run's 32 MiB HTTP/1.1 ceiling",
  );

  // STAB-1: SSE stream registry lifecycle, early disconnect, sync close, closeAll, and Node 22 GET semantics
  interface MockTimer extends SseTimerHandle {
    id: number;
    fn: () => void;
    ms: number;
    unreffed: boolean;
    cleared: boolean;
  }
  const createMockTimers = () => {
    let nextId = 1;
    const all: MockTimer[] = [];
    const active = new Set<MockTimer>();
    return {
      all,
      active,
      setIntervalFn: (fn: () => void, ms: number): SseTimerHandle => {
        const timer: MockTimer = {
          id: nextId++,
          fn,
          ms,
          unreffed: false,
          cleared: false,
          unref() {
            this.unreffed = true;
            return this;
          },
        };
        all.push(timer);
        active.add(timer);
        return timer;
      },
      clearIntervalFn: (handle: SseTimerHandle) => {
        const timer = handle as MockTimer;
        timer.cleared = true;
        active.delete(timer);
      },
    };
  };

  const createMockSsePair = (init?: {
    reqDestroyed?: boolean;
    reqAborted?: boolean;
    resDestroyed?: boolean;
    resWritableEnded?: boolean;
    socketDestroyed?: boolean;
    writableLength?: number;
    throwOnWrite?: boolean;
    throwOnEnd?: boolean;
  }) => {
    const reqListeners: Array<{ event: string; fn: () => void }> = [];
    const resListeners: Array<{ event: string; fn: () => void }> = [];
    const reqTimeouts: number[] = [];
    const resTimeouts: number[] = [];
    const statusCalls: Array<{ code: number; body: unknown }> = [];
    const chunks: string[] = [];
    let endCalls = 0;
    let destroyCalls = 0;

    const req = {
      destroyed: init?.reqDestroyed ?? true, // Healthy Node 16+/22 GET default after intake ends
      aborted: init?.reqAborted ?? false,
      setTimeout(ms: number) {
        reqTimeouts.push(ms);
        return this;
      },
      once(event: "aborted", listener: () => void) {
        reqListeners.push({ event, fn: listener });
        return this;
      },
    };

    const res = {
      writableEnded: init?.resWritableEnded ?? false,
      destroyed: init?.resDestroyed ?? false,
      writableLength: init?.writableLength ?? 0,
      socket: { destroyed: init?.socketDestroyed ?? false },
      setTimeout(ms: number) {
        resTimeouts.push(ms);
        return this;
      },
      status(code: number) {
        return {
          json(body: unknown) {
            statusCalls.push({ code, body });
            return res;
          },
        };
      },
      write(chunk: string) {
        if (init?.throwOnWrite) throw new Error("EPIPE: write after end");
        chunks.push(chunk);
        return true;
      },
      end() {
        endCalls++;
        if (init?.throwOnEnd) throw new Error("ERR_STREAM_DESTROYED");
        this.writableEnded = true;
        return this;
      },
      destroy() {
        destroyCalls++;
        this.destroyed = true;
        this.socket.destroyed = true;
        return this;
      },
      once(event: "close" | "error", listener: () => void) {
        resListeners.push({ event, fn: listener });
        return this;
      },
    };

    const emitRes = (event: "close" | "error") => {
      const matching = resListeners.filter(l => l.event === event);
      for (const item of matching) {
        const idx = resListeners.indexOf(item);
        if (idx !== -1) resListeners.splice(idx, 1);
        item.fn();
      }
    };
    const emitReq = (event: "aborted") => {
      const matching = reqListeners.filter(l => l.event === event);
      for (const item of matching) {
        const idx = reqListeners.indexOf(item);
        if (idx !== -1) reqListeners.splice(idx, 1);
        item.fn();
      }
    };

    return {
      req,
      res,
      reqListeners,
      resListeners,
      reqTimeouts,
      resTimeouts,
      statusCalls,
      chunks,
      getEndCalls: () => endCalls,
      getDestroyCalls: () => destroyCalls,
      emitRes,
      emitReq,
    };
  };

  // Acceptance 1: Early disconnect before registration returns null without tracking, 429, timers, or listeners
  {
    const timers = createMockTimers();
    const stalledWarnings: Array<{ userId: string; bytes: number }> = [];
    const registry = createSseStreamRegistry({
      setIntervalFn: timers.setIntervalFn,
      clearIntervalFn: timers.clearIntervalFn,
      onStalledWarn: (userId, bytes) => stalledWarnings.push({ userId, bytes }),
    });

    const disconnectedCases = [
      { label: "res.destroyed", init: { resDestroyed: true } },
      { label: "res.writableEnded", init: { resWritableEnded: true } },
      { label: "res.socket.destroyed", init: { socketDestroyed: true } },
      { label: "req.aborted", init: { reqAborted: true } },
    ];
    let subscribeCalls = 0;
    for (const tc of disconnectedCases) {
      const pair = createMockSsePair(tc.init);
      let cleanupCalls = 0;
      const stream = registry.register("u-early", pair.req, pair.res, 20_000, () => {
        cleanupCalls++;
      });
      assert.equal(stream, null, `${tc.label}: must return null`);
      if (stream) subscribeCalls++;
      assert.equal(registry.activeCount(), 0, `${tc.label}: activeCount must stay 0`);
      assert.equal(registry.activeUserCount(), 0, `${tc.label}: activeUserCount must stay 0`);
      assert.equal(pair.statusCalls.length, 0, `${tc.label}: must not write HTTP 429`);
      assert.equal(pair.chunks.length, 0, `${tc.label}: must not write chunks`);
      assert.equal(pair.reqTimeouts.length, 0, `${tc.label}: must not set req timeout`);
      assert.equal(pair.resTimeouts.length, 0, `${tc.label}: must not set res timeout`);
      assert.equal(pair.reqListeners.length, 0, `${tc.label}: must not attach req listeners`);
      assert.equal(pair.resListeners.length, 0, `${tc.label}: must not attach res listeners`);
      assert.equal(timers.all.length, 0, `${tc.label}: must not create ping timer`);
      assert.equal(cleanupCalls, 0, `${tc.label}: must not invoke onCleanup on rejected registration`);
    }
    assert.equal(subscribeCalls, 0);
    assert.equal(stalledWarnings.length, 0);
  }

  // Acceptance 2: Synchronous close during flushHeaders() or initial send() skips subscribe & enforces post-close attachCleanup idempotency
  {
    const timers = createMockTimers();
    const stalledWarnings: Array<{ userId: string; bytes: number }> = [];
    const registry = createSseStreamRegistry({
      setIntervalFn: timers.setIntervalFn,
      clearIntervalFn: timers.clearIntervalFn,
      onStalledWarn: (userId, bytes) => stalledWarnings.push({ userId, bytes }),
    });
    let activeSubscribers = 0;
    const mockSubscribe = () => {
      activeSubscribers++;
      let unsubscribed = false;
      return () => {
        if (!unsubscribed) {
          unsubscribed = true;
          activeSubscribers--;
        }
      };
    };

    // 2a: Close fires synchronously during flushHeaders() before initial send()
    {
      const pair = createMockSsePair();
      const stream = registry.register("u-sync-close", pair.req, pair.res, 20_000);
      assert.ok(stream);
      pair.emitRes("close");
      stream.send({ type: "connected" });
      assert.equal(stream.isClosed(), true);
      assert.equal(pair.chunks.length, 0);
      if (!stream.isClosed()) {
        stream.attachCleanup(mockSubscribe());
      }
      assert.equal(activeSubscribers, 0);
      assert.equal(timers.active.size, 0);
      assert.equal(registry.activeCount(), 0);
      assert.equal(registry.activeUserCount(), 0);
    }

    // 2b: res.write throws during initial send() + post-close attachCleanup idempotency
    {
      const pair = createMockSsePair({ throwOnWrite: true });
      const stream = registry.register("u-write-throw", pair.req, pair.res, 20_000);
      assert.ok(stream);
      stream.send({ type: "connected" });
      assert.equal(stream.isClosed(), true);
      assert.equal(timers.active.size, 0);
      assert.equal(registry.activeCount(), 0);
      assert.equal(registry.activeUserCount(), 0);
      if (!stream.isClosed()) {
        stream.attachCleanup(mockSubscribe());
      }
      assert.equal(activeSubscribers, 0);

      // Even if a caller attaches an unsubscribe after close(), it runs immediately exactly once
      let lateUnsubCalls = 0;
      const lateUnsub = () => {
        lateUnsubCalls++;
      };
      stream.attachCleanup(lateUnsub);
      assert.equal(lateUnsubCalls, 1, "post-close attachCleanup must invoke fn immediately");
      stream.attachCleanup(lateUnsub);
      stream.close();
      assert.equal(lateUnsubCalls, 1, "post-close attachCleanup and repeat close() must be idempotent");
    }

    // 2c: Backpressure guard (writableLength > MAX_SSE_BUFFER_BYTES) during initial send()
    {
      const pair = createMockSsePair({ writableLength: MAX_SSE_BUFFER_BYTES + 1 });
      const stream = registry.register("u-stalled", pair.req, pair.res, 15_000);
      assert.ok(stream);
      stream.send({ type: "init", events: [] });
      assert.equal(stream.isClosed(), true);
      assert.equal(pair.getDestroyCalls(), 1, "stalled client must call res.destroy()");
      assert.equal(stalledWarnings.length, 1);
      assert.equal(stalledWarnings[0].userId, "u-stalled");
      assert.equal(stalledWarnings[0].bytes, MAX_SSE_BUFFER_BYTES + 1);
      assert.equal(timers.active.size, 0);
      assert.equal(registry.activeCount(), 0);
      assert.equal(registry.activeUserCount(), 0);
      if (!stream.isClosed()) {
        stream.attachCleanup(mockSubscribe());
      }
      assert.equal(activeSubscribers, 0);
    }

    // 2d: res.destroyed flips true before initial send() without emitting 'close'
    {
      const pair = createMockSsePair();
      const stream = registry.register("u-destroyed-mid", pair.req, pair.res, 20_000);
      assert.ok(stream);
      pair.res.destroyed = true;
      stream.send({ type: "connected" });
      assert.equal(stream.isClosed(), true);
      assert.equal(pair.chunks.length, 0);
      assert.equal(timers.active.size, 0);
      assert.equal(registry.activeCount(), 0);
      assert.equal(registry.activeUserCount(), 0);
      if (!stream.isClosed()) {
        stream.attachCleanup(mockSubscribe());
      }
      assert.equal(activeSubscribers, 0);
    }
  }

  // Acceptance 3: registry.closeAll() during gracefulShutdown closes all streams synchronously
  {
    const timers = createMockTimers();
    const registry = createSseStreamRegistry({
      setIntervalFn: timers.setIntervalFn,
      clearIntervalFn: timers.clearIntervalFn,
    });
    let activeSubscribers = 0;
    const cleanupCounts = [0, 0, 0, 0];
    const pairs = [
      createMockSsePair(),
      createMockSsePair({ throwOnEnd: true }), // res.end() throws on one stream; others must still close
      createMockSsePair(),
      createMockSsePair(),
    ];
    const users = ["acct-a", "acct-a", "acct-b", "acct-b"];
    const streams = pairs.map((pair, idx) => {
      const stream = registry.register(users[idx], pair.req, pair.res, idx % 2 === 0 ? 20_000 : 15_000);
      assert.ok(stream);
      activeSubscribers++;
      stream.attachCleanup(() => {
        cleanupCounts[idx]++;
        activeSubscribers--;
        if (idx === 2) throw new Error("cleanup fault should not stop remaining streams");
      });
      return stream;
    });

    assert.equal(registry.activeCount(), 4);
    assert.equal(registry.activeUserCount(), 2);
    assert.equal(registry.activeCountForUser("acct-a"), 2);
    assert.equal(registry.activeCountForUser("acct-b"), 2);
    assert.equal(timers.active.size, 4);
    assert.equal(activeSubscribers, 4);

    assert.doesNotThrow(() => registry.closeAll());

    assert.equal(registry.activeCount(), 0);
    assert.equal(registry.activeUserCount(), 0);
    assert.equal(registry.activeCountForUser("acct-a"), 0);
    assert.equal(registry.activeCountForUser("acct-b"), 0);
    assert.equal(timers.active.size, 0, "all ping intervals must be cleared synchronously by closeAll()");
    assert.equal(activeSubscribers, 0, "all subscribers must be unsubscribed synchronously by closeAll()");
    assert.deepEqual(cleanupCounts, [1, 1, 1, 1]);
    for (let i = 0; i < streams.length; i++) {
      assert.equal(streams[i].isClosed(), true);
      assert.equal(pairs[i].getEndCalls(), 1);
      // Late socket 'close' events after closeAll() must be no-ops
      pairs[i].emitRes("close");
    }
    assert.deepEqual(cleanupCounts, [1, 1, 1, 1]);
  }

  // Acceptance 4: Healthy Node 16+/22 GET requests (req.destroyed === true) up to MAX_SSE_PER_USER, 429 on 7th, slot release on close
  {
    const timers = createMockTimers();
    const registry = createSseStreamRegistry({
      setIntervalFn: timers.setIntervalFn,
      clearIntervalFn: timers.clearIntervalFn,
    });
    const listeners = new Set<(payload: unknown) => void>();
    const livePairs: Array<ReturnType<typeof createMockSsePair>> = [];
    const liveStreams: SseStreamHandle[] = [];

    for (let i = 0; i < MAX_SSE_PER_USER; i++) {
      const pair = createMockSsePair({
        reqDestroyed: true,
        reqAborted: false,
        resDestroyed: false,
        resWritableEnded: false,
        socketDestroyed: false,
      });
      const stream = registry.register("user-healthy", pair.req, pair.res, 20_000);
      assert.ok(stream, `healthy GET stream ${i + 1} with req.destroyed=true must register`);
      assert.equal(stream.isClosed(), false);
      assert.deepEqual(pair.reqTimeouts, [0]);
      assert.deepEqual(pair.resTimeouts, [0]);
      stream.send({ type: "connected", index: i });
      assert.equal(stream.isClosed(), false);
      const listener = (payload: unknown) => stream.send(payload);
      listeners.add(listener);
      stream.attachCleanup(() => {
        listeners.delete(listener);
      });
      livePairs.push(pair);
      liveStreams.push(stream);
    }

    assert.equal(registry.activeCountForUser("user-healthy"), MAX_SSE_PER_USER);
    assert.equal(listeners.size, MAX_SSE_PER_USER);
    assert.equal(timers.active.size, MAX_SSE_PER_USER);
    assert.ok(timers.all.every(t => t.ms === 20_000 && t.unreffed));

    // A disconnected 7th arrival must return null WITHOUT writing HTTP 429
    const disconnectedSeventh = createMockSsePair({ resDestroyed: true });
    assert.equal(registry.register("user-healthy", disconnectedSeventh.req, disconnectedSeventh.res, 20_000), null);
    assert.equal(disconnectedSeventh.statusCalls.length, 0);

    // A live 7th connection receives HTTP 429 JSON and creates no timer/listeners
    const liveSeventh = createMockSsePair({ reqDestroyed: true });
    assert.equal(registry.register("user-healthy", liveSeventh.req, liveSeventh.res, 20_000), null);
    assert.deepEqual(liveSeventh.statusCalls, [
      { code: 429, body: { error: "Too many concurrent event streams for this account." } },
    ]);
    assert.equal(liveSeventh.resListeners.length, 0);
    assert.equal(timers.active.size, MAX_SSE_PER_USER);

    // Emit a live event and a keep-alive ping to active streams
    for (const fn of listeners) fn({ type: "action_upsert", seq: 1 });
    timers.all[0].fn();
    assert.equal(livePairs[0].chunks.length, 3);
    assert.equal(livePairs[0].chunks[0], 'data: {"type":"connected","index":0}\n\n');
    assert.equal(livePairs[0].chunks[1], 'data: {"type":"action_upsert","seq":1}\n\n');
    assert.equal(livePairs[0].chunks[2], ": ping\n\n");
    for (let i = 1; i < MAX_SSE_PER_USER; i++) {
      assert.equal(livePairs[i].chunks.length, 2);
      assert.equal(livePairs[i].chunks[1], 'data: {"type":"action_upsert","seq":1}\n\n');
    }

    // Closing one stream releases its subscriber and frees the per-user slot
    livePairs[0].emitRes("close");
    assert.equal(liveStreams[0].isClosed(), true);
    assert.equal(listeners.size, MAX_SSE_PER_USER - 1);
    assert.equal(registry.activeCountForUser("user-healthy"), MAX_SSE_PER_USER - 1);
    assert.equal(timers.active.size, MAX_SSE_PER_USER - 1);

    const replacement = createMockSsePair({ reqDestroyed: true });
    const replacementStream = registry.register("user-healthy", replacement.req, replacement.res, 15_000);
    assert.ok(replacementStream, "slot freed by 'close' must accept a new live stream");
    assert.equal(registry.activeCountForUser("user-healthy"), MAX_SSE_PER_USER);

    registry.closeAll();
    assert.equal(registry.activeCount(), 0);
    assert.equal(registry.activeUserCount(), 0);
    assert.equal(timers.active.size, 0);
    assert.equal(listeners.size, 0);
  }

  // Real Node timer smoke check with default createSseStreamRegistry()
  {
    const realRegistry = createSseStreamRegistry();
    const pair = createMockSsePair({ reqDestroyed: true });
    const stream = realRegistry.register("user-real-timer", pair.req, pair.res, 20_000);
    assert.ok(stream);
    let cleaned = 0;
    stream.attachCleanup(() => {
      cleaned++;
    });
    realRegistry.closeAll();
    assert.equal(cleaned, 1);
    assert.equal(realRegistry.activeCount(), 0);
  }

  // SEC-1: Redact bearer capability tokens and strip query/fragment/control chars in structured request logs
  {
    const shareToken = "a1b2c3d4".repeat(8); // 64-hex 256-bit share-reader token
    const slidesMediaToken = "f0e1d2c3".repeat(6); // 48-hex 192-bit ephemeral slides media token

    // Acceptance 1: Share-reader routes redact token while preserving trailing subpaths and trailing slash
    const shareCases: Array<{ method: string; path: string; expected: string }> = [
      { method: "GET", path: `/r/${shareToken}`, expected: "/r/[REDACTED]" },
      { method: "GET", path: `/r/${shareToken}/audio`, expected: "/r/[REDACTED]/audio" },
      { method: "POST", path: `/r/${shareToken}/tutorial/checkin`, expected: "/r/[REDACTED]/tutorial/checkin" },
      { method: "POST", path: `/r/${shareToken}/deck/review`, expected: "/r/[REDACTED]/deck/review" },
      { method: "GET", path: `/r/${shareToken}/`, expected: "/r/[REDACTED]/" },
      { method: "GET", path: `/r/${shareToken}/story/layer/layer-0`, expected: "/r/[REDACTED]/story/layer/layer-0" },
    ];
    for (const tc of shareCases) {
      const log = formatStructuredRequestLog({
        requestId: "req-sec1-share",
        method: tc.method,
        path: tc.path,
        status: 200,
        latencyMs: 14,
      });
      assert.equal(log.httpRequest.requestUrl, tc.expected);
      assert.equal(log.message, `${tc.method} ${tc.expected} 200 (14ms)`);
      assert.equal(log.httpRequest.requestUrl.includes(shareToken), false);
      assert.equal(log.message.includes(shareToken), false);
      assert.equal(JSON.stringify(log).includes(shareToken), false);
    }

    // Acceptance 2: Ephemeral Google Slides media route redacts token in both message and requestUrl
    const slidesMediaLog = formatStructuredRequestLog({
      requestId: "req-sec1-slides",
      method: "GET",
      path: `/api/slides/media/${slidesMediaToken}`,
      status: 200,
      latencyMs: 9,
    });
    assert.equal(slidesMediaLog.httpRequest.requestUrl, "/api/slides/media/[REDACTED]");
    assert.equal(slidesMediaLog.message, "GET /api/slides/media/[REDACTED] 200 (9ms)");
    assert.equal(slidesMediaLog.httpRequest.requestUrl.includes(slidesMediaToken), false);
    assert.equal(slidesMediaLog.message.includes(slidesMediaToken), false);
    assert.equal(redactRequestLogPath(`/api/slides/media/${slidesMediaToken}/thumb`), "/api/slides/media/[REDACTED]/thumb");

    // Acceptance 3: Case-insensitive, duplicate-slash, query/fragment, control-char, and empty path inputs
    const trickyCases: Array<{ path: string; expected: string; secret?: string }> = [
      { path: `/R/${shareToken}/video?dl=1#t=5`, expected: "/r/[REDACTED]/video", secret: shareToken },
      { path: `//r//${shareToken}/audio`, expected: "/r/[REDACTED]/audio", secret: shareToken },
      { path: `/API/SLIDES/MEDIA/${slidesMediaToken}?x=1`, expected: "/api/slides/media/[REDACTED]", secret: slidesMediaToken },
      { path: "/api/actions\r\nX-Fake: 1#frag", expected: "/api/actionsX-Fake: 1" },
      { path: `/r/${shareToken}/audio\r\nX-Injected: 1#frag`, expected: "/r/[REDACTED]/audioX-Injected: 1", secret: shareToken },
      { path: "", expected: "/" },
      { path: "?only=query#frag", expected: "/" },
      { path: "#only-fragment", expected: "/" },
      { path: "\x00\r\n\x1f\x7f", expected: "/" },
    ];
    for (const tc of trickyCases) {
      const log = formatStructuredRequestLog({
        requestId: "req-sec1-tricky",
        method: "GET",
        path: tc.path,
        status: 200,
        latencyMs: 7,
      });
      assert.equal(log.httpRequest.requestUrl, tc.expected);
      assert.equal(log.message, `GET ${tc.expected} 200 (7ms)`);
      assert.equal(/[\x00-\x1f\x7f]/.test(log.httpRequest.requestUrl), false);
      assert.equal(/[\x00-\x1f\x7f]/.test(log.message), false);
      assert.equal(log.httpRequest.requestUrl.includes("?"), false);
      assert.equal(log.httpRequest.requestUrl.includes("#"), false);
      if (tc.secret) {
        assert.equal(log.httpRequest.requestUrl.includes(tc.secret), false);
        assert.equal(log.message.includes(tc.secret), false);
      }
    }

    // Acceptance 4: Non-token paths preserved across 200/400/502 with requestId, latency, and optional userId
    const okLog = formatStructuredRequestLog({
      requestId: "req-sec1-200",
      method: "GET",
      path: "/api/research/reports/wp_123/share",
      status: 200,
      latencyMs: 25,
      userId: "u_123",
    });
    assert.deepEqual(okLog, {
      severity: "INFO",
      message: "GET /api/research/reports/wp_123/share 200 (25ms)",
      service: "meeker-cloud",
      requestId: "req-sec1-200",
      httpRequest: {
        requestMethod: "GET",
        requestUrl: "/api/research/reports/wp_123/share",
        status: 200,
        latency: "0.025s",
      },
      userId: "u_123",
    });

    const warnLog = formatStructuredRequestLog({
      requestId: "req-sec1-400",
      method: "POST",
      path: "/api/live",
      status: 400,
      latencyMs: 5,
    });
    assert.deepEqual(warnLog, {
      severity: "WARNING",
      message: "POST /api/live 400 (5ms)",
      service: "meeker-cloud",
      requestId: "req-sec1-400",
      httpRequest: {
        requestMethod: "POST",
        requestUrl: "/api/live",
        status: 400,
        latency: "0.005s",
      },
    });
    assert.equal("userId" in warnLog, false);

    const errLog = formatStructuredRequestLog({
      requestId: "req-sec1-502",
      method: "GET",
      path: "/api/health",
      status: 502,
      latencyMs: 88,
    });
    assert.equal(errLog.severity, "ERROR");
    assert.equal(errLog.httpRequest.requestUrl, "/api/health");
    assert.equal(errLog.httpRequest.latency, "0.088s");

    for (const nonTokenPath of [
      "/api/health",
      "/api/live",
      "/api/actions",
      "/api/research/reports/wp_123/share",
      "/r",
      "/r/",
      "/research/report",
      "/api/slides/media",
      "/api/slides/media/",
    ]) {
      assert.equal(redactRequestLogPath(nonTokenPath), nonTokenPath);
    }
  }

  console.log("server-utils self-check ✓");
  })().catch(err => {
    console.error(err);
    process.exit(1);
  });
}
