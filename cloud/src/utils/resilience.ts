// Backend resiliency primitives: transient retry with jitter & timeout, concurrency semaphore,
// centralized Studio job registry, graceful SIGTERM shutdown interruption, and stale-job reaper.
// Zero external dependencies (Node built-ins + local types + sync-events).
// Self-check: tsx src/utils/resilience.ts
import assert from "node:assert/strict";
import { fileURLToPath } from "node:url";
import type {
  ActionItemRecord,
  WhitePaperAudioStatus,
  WhitePaperDecisionMatrixStatus,
  WhitePaperExplainerStatus,
  WhitePaperInfographicStatus,
  WhitePaperJobStatus,
  WhitePaperKnowledgeMapStatus,
  WhitePaperParallaxStoryStatus,
  WhitePaperPracticeExamStatus,
  WhitePaperReport,
  WhitePaperSheetStatus,
  WhitePaperSlidesStatus,
  WhitePaperStudyDeckStatus,
  WhitePaperTutorialStatus,
  WhitePaperVariantStatus,
  WhitePaperVideoStatus,
} from "../types";
import type { DataStore } from "../services/firebase";
import { emitUserSyncEvent, subscribeToUserSyncEvents, type UserSyncEvent } from "../services/sync-events";

// ---- 1. Unified Transient Retry & Timeout ----------------------------------

export interface RetryOptions {
  maxAttempts?: number; // default 3
  baseDelayMs?: number; // default 600
  maxDelayMs?: number; // default 8_000
  timeoutMs?: number; // optional per-attempt timeout (e.g. 60_000)
  label?: string;
  shouldRetry?: (error: unknown, attempt: number) => boolean;
}

const RETRYABLE_HTTP_STATUSES = new Set([408, 429, 500, 502, 503, 504]);
const NON_RETRYABLE_HTTP_STATUSES = new Set([
  400, 401, 402, 403, 404, 405, 406, 407, 409, 410, 411, 412, 413, 414, 415, 416, 417, 421, 422, 426, 451,
]);

// Standard gRPC numeric status codes (@grpc/grpc-js / Google Cloud)
const RETRYABLE_GRPC_NUMERIC_CODES = new Set([4, 8, 10, 13, 14]);
const NON_RETRYABLE_GRPC_NUMERIC_CODES = new Set([3, 5, 6, 7, 9, 11, 12, 16]);

const RETRYABLE_GRPC_STATUS_NAMES = new Set([
  "RESOURCE_EXHAUSTED",
  "UNAVAILABLE",
  "DEADLINE_EXCEEDED",
  "ABORTED",
  "INTERNAL",
]);

const NON_RETRYABLE_STATUS_NAMES = new Set([
  "INVALID_ARGUMENT",
  "UNAUTHENTICATED",
  "PERMISSION_DENIED",
  "NOT_FOUND",
  "ALREADY_EXISTS",
  "FAILED_PRECONDITION",
  "OUT_OF_RANGE",
  "UNIMPLEMENTED",
  "BAD_REQUEST",
  "UNAUTHORIZED",
  "FORBIDDEN",
]);

const RETRYABLE_NETWORK_CODES = new Set([
  "ECONNRESET",
  "ETIMEDOUT",
  "EPIPE",
  "ENOTFOUND",
  "EAI_AGAIN",
  "ECONNREFUSED",
  "EHOSTUNREACH",
  "ENETUNREACH",
  "UND_ERR_SOCKET",
  "UND_ERR_CONNECT_TIMEOUT",
  "UND_ERR_HEADERS_TIMEOUT",
  "UND_ERR_BODY_TIMEOUT",
  "ERR_SOCKET_CLOSED",
]);

function extractNumericStatus(obj: Record<string, unknown>): number | null {
  const candidates = [
    obj.status,
    obj.statusCode,
    obj.httpStatus,
    (obj.response as Record<string, unknown> | undefined)?.status,
    (obj.response as Record<string, unknown> | undefined)?.statusCode,
    (obj.error as Record<string, unknown> | undefined)?.code,
    obj.code,
  ];
  for (const c of candidates) {
    if (typeof c === "number" && Number.isInteger(c)) return c;
    if (typeof c === "string" && /^\d{1,3}$/.test(c.trim())) {
      return Number(c.trim());
    }
  }
  return null;
}

function extractStringCodes(obj: Record<string, unknown>): string[] {
  const out: string[] = [];
  const raw = [
    obj.code,
    obj.errno,
    obj.status,
    (obj.error as Record<string, unknown> | undefined)?.status,
    (obj.response as Record<string, unknown> | undefined)?.statusText,
  ];
  for (const v of raw) {
    if (typeof v === "string" && v.trim()) {
      out.push(v.trim().toUpperCase());
    }
  }
  return out;
}

function classifyTransientInternal(error: unknown, visited: Set<unknown>, depth: number): boolean | null {
  if (!error || depth > 5) return null;
  if (typeof error === "object") {
    if (visited.has(error)) return null;
    visited.add(error);
  }

  if (typeof error === "string") {
    return classifyTransientMessage(error);
  }

  if (typeof error !== "object") return null;
  const obj = error as Record<string, unknown>;

  // 1. Explicit timeout markers
  if (obj.isTimeout === true || obj.name === "TimeoutError" || obj.name === "RetryTimeoutError") {
    return true;
  }

  // 2. Structured numeric HTTP / gRPC codes (non-retryable checked explicitly before anything else)
  const numCode = extractNumericStatus(obj);
  if (numCode !== null) {
    if (NON_RETRYABLE_HTTP_STATUSES.has(numCode) || NON_RETRYABLE_GRPC_NUMERIC_CODES.has(numCode)) {
      return false;
    }
    if (RETRYABLE_HTTP_STATUSES.has(numCode) || RETRYABLE_GRPC_NUMERIC_CODES.has(numCode)) {
      return true;
    }
    if (numCode >= 400 && numCode < 500) {
      return false;
    }
  }

  // 3. Structured string status / network error codes
  const strCodes = extractStringCodes(obj);
  for (const code of strCodes) {
    if (NON_RETRYABLE_STATUS_NAMES.has(code)) return false;
  }
  for (const code of strCodes) {
    if (RETRYABLE_GRPC_STATUS_NAMES.has(code) || RETRYABLE_NETWORK_CODES.has(code)) return true;
  }

  // 4. Error message inspection
  const messageParts: string[] = [];
  if (typeof obj.message === "string" && obj.message) messageParts.push(obj.message);
  if (typeof obj.details === "string" && obj.details) messageParts.push(obj.details);
  if (typeof (obj.error as Record<string, unknown> | undefined)?.message === "string") {
    messageParts.push(String((obj.error as Record<string, unknown>).message));
  }
  const combinedMessage = messageParts.join(" ");
  if (combinedMessage) {
    const msgVerdict = classifyTransientMessage(combinedMessage);
    if (msgVerdict !== null) return msgVerdict;
  }

  // 5. Inspect nested cause / error objects (e.g. Node fetch TypeError -> cause: { code: "ECONNRESET" })
  if (obj.cause) {
    const causeVerdict = classifyTransientInternal(obj.cause, visited, depth + 1);
    if (causeVerdict !== null) return causeVerdict;
  }
  if (obj.error && typeof obj.error === "object") {
    const nestedVerdict = classifyTransientInternal(obj.error, visited, depth + 1);
    if (nestedVerdict !== null) return nestedVerdict;
  }

  return null;
}

function classifyTransientMessage(msg: string): boolean | null {
  // Never retry explicit 4xx / client-side semantic errors
  if (
    /\b(INVALID_ARGUMENT|UNAUTHENTICATED|PERMISSION_DENIED|NOT_FOUND|ALREADY_EXISTS|FAILED_PRECONDITION|BAD_REQUEST)\b/.test(
      msg,
    )
  ) {
    return false;
  }
  if (
    /\b(?:http|status|code|error)\s*[:=]?\s*(?:400|401|403|404)\b/i.test(msg)
    || /"code"\s*:\s*(?:400|401|403|404)\b/.test(msg)
    || /\[(?:400|401|403|404)\b/.test(msg)
    || /\b(?:400\s+bad\s+request|401\s+unauthorized|403\s+forbidden|404\s+not\s+found)\b/i.test(msg)
  ) {
    return false;
  }

  // Retryable gRPC status tokens
  if (/\b(RESOURCE_EXHAUSTED|UNAVAILABLE|DEADLINE_EXCEEDED|ABORTED)\b/.test(msg)) {
    return true;
  }
  if (/\b(?:status|code)\s*[:=]?\s*["']?INTERNAL["']?\b/i.test(msg) || /\b500\s+Internal\b/i.test(msg)) {
    return true;
  }

  // Retryable network & undici errors
  if (
    /\b(ECONNRESET|ETIMEDOUT|EPIPE|ENOTFOUND|EAI_AGAIN|ECONNREFUSED|UND_ERR_SOCKET|UND_ERR_CONNECT_TIMEOUT|UND_ERR_HEADERS_TIMEOUT|UND_ERR_BODY_TIMEOUT)\b/i.test(
      msg,
    )
  ) {
    return true;
  }
  if (/\bfetch failed\b/i.test(msg)) {
    return true;
  }

  // Retryable HTTP statuses & timeout phrasing
  if (
    /\b(?:http|status|code|error)\s*[:=]?\s*(?:408|429|500|502|503|504)\b/i.test(msg)
    || /"code"\s*:\s*(?:408|429|500|502|503|504)\b/.test(msg)
    || /\[(?:408|429|500|502|503|504)\b/.test(msg)
    || /\b(?:408\s+request\s+timeout|429\s+too\s+many\s+requests|500\s+internal\s+server\s+error|502\s+bad\s+gateway|503\s+service\s+unavailable|504\s+gateway\s+timeout)\b/i.test(
      msg,
    )
    || /\b(?:timed?\s*out|timeout|socket hang up|connection reset|temporarily unavailable|too many requests|rate limit(?:ed)?|overloaded|service unavailable|bad gateway|gateway timeout)\b/i.test(
      msg,
    )
  ) {
    return true;
  }

  return null;
}

export function isTransientError(error: unknown): boolean {
  return classifyTransientInternal(error, new Set(), 0) === true;
}

function parseRetryAfterHeaderValue(raw: unknown): number | null {
  if (typeof raw === "number") {
    return Number.isFinite(raw) && raw >= 0 ? Math.ceil(raw * 1000) : null;
  }
  if (Array.isArray(raw)) {
    return raw.length > 0 ? parseRetryAfterHeaderValue(raw[0]) : null;
  }
  if (typeof raw !== "string") return null;
  const trimmed = raw.trim();
  if (!trimmed) return null;

  if (/^\d+(?:\.\d+)?$/.test(trimmed)) {
    const secs = Number(trimmed);
    return Number.isFinite(secs) && secs >= 0 ? Math.ceil(secs * 1000) : null;
  }

  const parsedDateMs = Date.parse(trimmed);
  if (Number.isFinite(parsedDateMs)) {
    return Math.max(0, Math.ceil(parsedDateMs - Date.now()));
  }
  return null;
}

function readHeaderCaseInsensitive(headers: unknown, targetName: string): unknown {
  if (!headers || typeof headers !== "object") return undefined;
  const maybeHeaders = headers as { get?: (name: string) => string | null };
  if (typeof maybeHeaders.get === "function") {
    return maybeHeaders.get(targetName) ?? undefined;
  }
  const lowerTarget = targetName.toLowerCase();
  for (const [k, v] of Object.entries(headers as Record<string, unknown>)) {
    if (k.toLowerCase() === lowerTarget) return v;
  }
  return undefined;
}

function parseRetryAfterInternal(error: unknown, visited: Set<unknown>, depth: number): number | null {
  if (!error || typeof error !== "object" || depth > 4 || visited.has(error)) return null;
  visited.add(error);
  const obj = error as Record<string, unknown>;

  if (typeof obj.retryAfterMs === "number" && Number.isFinite(obj.retryAfterMs) && obj.retryAfterMs >= 0) {
    return Math.ceil(obj.retryAfterMs);
  }
  if (obj.retryAfter !== undefined) {
    const parsed = parseRetryAfterHeaderValue(obj.retryAfter);
    if (parsed !== null) return parsed;
  }

  const headerSources = [
    obj.headers,
    (obj.response as Record<string, unknown> | undefined)?.headers,
  ];
  for (const h of headerSources) {
    const val = readHeaderCaseInsensitive(h, "retry-after");
    if (val !== undefined) {
      const parsed = parseRetryAfterHeaderValue(val);
      if (parsed !== null) return parsed;
    }
  }

  if (typeof obj.message === "string" && obj.message) {
    const headerMatch = obj.message.match(/retry-after\s*[:=]\s*([^\s,;)]+)/i);
    if (headerMatch?.[1]) {
      const parsed = parseRetryAfterHeaderValue(headerMatch[1]);
      if (parsed !== null) return parsed;
    }
    const googleDelayMatch = obj.message.match(/"retryDelay"\s*:\s*"(\d+(?:\.\d+)?)s"/i)
      || obj.message.match(/\bretry\s+(?:again\s+)?in\s+(\d+(?:\.\d+)?)\s*s(?:ec(?:ond)?s?)?\b/i);
    if (googleDelayMatch?.[1]) {
      const parsed = parseRetryAfterHeaderValue(googleDelayMatch[1]);
      if (parsed !== null) return parsed;
    }
  }

  if (obj.cause) {
    return parseRetryAfterInternal(obj.cause, visited, depth + 1);
  }
  return null;
}

export function parseRetryAfterMs(error: unknown): number | null {
  return parseRetryAfterInternal(error, new Set(), 0);
}

export async function withRetry<T>(
  fn: (attempt: number, signal?: AbortSignal) => Promise<T>,
  opts: RetryOptions = {},
): Promise<T> {
  const maxAttempts = Math.max(1, Math.floor(opts.maxAttempts ?? 3));
  const baseDelayMs = Math.max(1, opts.baseDelayMs ?? 600);
  const maxDelayMs = Math.max(1, opts.maxDelayMs ?? 8_000);
  const timeoutMs = opts.timeoutMs && opts.timeoutMs > 0 ? opts.timeoutMs : undefined;
  const shouldRetry = opts.shouldRetry ?? ((error: unknown) => isTransientError(error));

  let lastError: unknown;

  for (let attempt = 1; attempt <= maxAttempts; attempt++) {
    try {
      if (!timeoutMs) {
        return await fn(attempt, undefined);
      }

      const controller = new AbortController();
      let timer: ReturnType<typeof setTimeout> | undefined;
      try {
        const attemptPromise = Promise.resolve().then(() => fn(attempt, controller.signal));
        // Prevent unhandled rejection if timeout rejects first and fn later rejects after abort
        attemptPromise.catch(() => {});

        const timeoutPromise = new Promise<never>((_resolve, reject) => {
          timer = setTimeout(() => {
            const timeoutErr = Object.assign(
              new Error(`${opts.label ? `${opts.label}: ` : ""}attempt ${attempt} timed out after ${timeoutMs}ms`),
              { name: "TimeoutError", code: "ETIMEDOUT", isTimeout: true },
            );
            controller.abort(timeoutErr);
            reject(timeoutErr);
          }, timeoutMs);
        });

        return await Promise.race([attemptPromise, timeoutPromise]);
      } finally {
        if (timer !== undefined) clearTimeout(timer);
      }
    } catch (error) {
      lastError = error;
      if (attempt >= maxAttempts || !shouldRetry(error, attempt)) {
        throw error;
      }

      const retryAfterMs = parseRetryAfterMs(error);
      const expCap = Math.min(maxDelayMs, baseDelayMs * Math.pow(2, attempt - 1));
      const delayMs = retryAfterMs !== null
        ? Math.min(maxDelayMs, Math.max(0, retryAfterMs))
        : Math.max(0, Math.round(Math.random() * expCap));

      if (opts.label) {
        const msg = error instanceof Error ? error.message : String(error);
        console.warn(
          `[resilience] ${opts.label} attempt ${attempt}/${maxAttempts} failed (${msg.slice(0, 140)}); retrying in ${delayMs}ms`,
        );
      }

      if (delayMs > 0) {
        await new Promise<void>(resolve => setTimeout(resolve, delayMs));
      }
    }
  }

  throw lastError;
}

// ---- 2. Concurrency Semaphore ----------------------------------------------

export class AsyncSemaphore {
  private readonly maxConcurrent: number;
  private readonly name: string;
  private active = 0;
  private readonly queue: Array<() => void> = [];

  constructor(maxConcurrent: number, name = "semaphore") {
    this.maxConcurrent = Math.max(1, Math.floor(maxConcurrent || 1));
    this.name = name.trim() || "semaphore";
  }

  private createRelease(): () => void {
    let released = false;
    return () => {
      if (released) return;
      released = true;
      const next = this.queue.shift();
      if (next) {
        // Transfer active permit directly to next FIFO waiter so newcomers cannot jump ahead
        next();
      } else {
        this.active = Math.max(0, this.active - 1);
      }
    };
  }

  acquire(): Promise<() => void> {
    if (this.active < this.maxConcurrent) {
      this.active++;
      return Promise.resolve(this.createRelease());
    }
    return new Promise<() => void>(resolve => {
      this.queue.push(() => {
        resolve(this.createRelease());
      });
    });
  }

  async withPermit<T>(fn: () => Promise<T>): Promise<T> {
    const release = await this.acquire();
    try {
      return await fn();
    } finally {
      release();
    }
  }

  stats(): { name: string; maxConcurrent: number; active: number; queued: number } {
    return {
      name: this.name,
      maxConcurrent: this.maxConcurrent,
      active: this.active,
      queued: this.queue.length,
    };
  }
}

export const STUDIO_RENDER_SEMAPHORE = new AsyncSemaphore(
  Math.max(1, Math.min(6, Number(process.env.STUDIO_RENDER_CONCURRENCY) || 2)),
  "studio-render",
);

// ---- 3. Studio Job Registry, SIGTERM Shutdown & Stale-Job Reaper -----------

export type StudioJobKind =
  | "whitepaper"
  | "whitepaper_variant"
  | "enrich"
  | "slides"
  | "sheet"
  | "infographic"
  | "video"
  | "audio"
  | "parallax_story"
  | "tutorial"
  | "study_deck"
  | "interactive_explainer"
  | "knowledge_map"
  | "practice_exam"
  | "decision_matrix";

export interface RegisteredStudioJob {
  kind: StudioJobKind;
  userId: string;
  reportId: string;
  actionItemId?: string;
  label?: string;
  startedAtMs: number;
  lastHeartbeatMs: number;
  abortController: AbortController;
}

export const SHUTDOWN_INTERRUPT_MESSAGE = "Interrupted by server update — tap Retry to resume";
export const STALE_JOB_REAP_MESSAGE = "Interrupted by server restart — tap Retry";
export const USER_CANCEL_MESSAGE = "Cancelled by user";
export const DEFAULT_STALE_JOB_MS = 12 * 60_000;
export const DEFAULT_CINEMATIC_STALE_JOB_MS = 20 * 60_000;

export const ALL_STUDIO_JOB_KINDS: readonly StudioJobKind[] = [
  "whitepaper",
  "whitepaper_variant",
  "enrich",
  "slides",
  "sheet",
  "infographic",
  "video",
  "audio",
  "parallax_story",
  "tutorial",
  "study_deck",
  "interactive_explainer",
  "knowledge_map",
  "practice_exam",
  "decision_matrix",
];

const activeStudioJobs = new Map<string, RegisteredStudioJob>();

function studioJobKey(kind: StudioJobKind, userId: string, reportId: string): string {
  return `${kind}:${userId.trim()}:${reportId.trim()}`;
}

export function registerStudioJob(opts: {
  kind: StudioJobKind;
  userId: string;
  reportId: string;
  actionItemId?: string;
  label?: string;
}): { jobKey: string; signal: AbortSignal; touch: () => void; finish: () => void } {
  const cleanUserId = opts.userId.trim();
  const cleanReportId = opts.reportId.trim();
  const jobKey = studioJobKey(opts.kind, cleanUserId, cleanReportId);
  const now = Date.now();
  const abortController = new AbortController();
  const entry: RegisteredStudioJob = {
    kind: opts.kind,
    userId: cleanUserId,
    reportId: cleanReportId,
    actionItemId: opts.actionItemId?.trim() || undefined,
    label: opts.label?.trim() || undefined,
    startedAtMs: now,
    lastHeartbeatMs: now,
    abortController,
  };
  activeStudioJobs.set(jobKey, entry);

  let finished = false;
  return {
    jobKey,
    signal: abortController.signal,
    touch: () => {
      if (finished) return;
      entry.lastHeartbeatMs = Date.now();
    },
    finish: () => {
      if (finished) return;
      finished = true;
      if (activeStudioJobs.get(jobKey) === entry) {
        activeStudioJobs.delete(jobKey);
      }
    },
  };
}

export function isStudioJobActiveLocally(kind: StudioJobKind, userId: string, reportId: string): boolean {
  return activeStudioJobs.has(studioJobKey(kind, userId, reportId));
}

export function activeStudioJobSummary(): {
  total: number;
  byKind: Record<StudioJobKind, number>;
  renderSemaphore: { name: string; maxConcurrent: number; active: number; queued: number };
} {
  const byKind: Record<StudioJobKind, number> = {
    whitepaper: 0,
    whitepaper_variant: 0,
    enrich: 0,
    slides: 0,
    sheet: 0,
    infographic: 0,
    video: 0,
    audio: 0,
    parallax_story: 0,
    tutorial: 0,
    study_deck: 0,
    interactive_explainer: 0,
    knowledge_map: 0,
    practice_exam: 0,
    decision_matrix: 0,
  };
  for (const job of activeStudioJobs.values()) {
    byKind[job.kind]++;
  }
  return {
    total: activeStudioJobs.size,
    byKind,
    renderSemaphore: STUDIO_RENDER_SEMAPHORE.stats(),
  };
}

function isActiveWhitePaperStatus(s?: WhitePaperJobStatus): boolean {
  return (
    s === "queued"
    || s === "planning"
    || s === "researching"
    || s === "writing"
    || s === "illustrating"
    || s === "packaging"
  );
}

function isActiveWhitePaperVariantStatus(s?: WhitePaperVariantStatus): boolean {
  return s === "queued" || s === "writing";
}

function isActiveEnrichStatus(s?: WhitePaperReport["enrichStatus"]): boolean {
  return s === "queued" || s === "running";
}

function isActiveSlidesStatus(s?: WhitePaperSlidesStatus): boolean {
  return s === "queued" || s === "planning" || s === "illustrating" || s === "building";
}

function isActiveSheetStatus(s?: WhitePaperSheetStatus): boolean {
  return s === "queued" || s === "researching" || s === "structuring" || s === "building";
}

function isActiveInfographicStatus(s?: WhitePaperInfographicStatus): boolean {
  return s === "queued" || s === "researching" || s === "planning" || s === "rendering";
}

function isActiveVideoStatus(s?: WhitePaperVideoStatus): boolean {
  return (
    s === "queued"
    || s === "researching"
    || s === "scripting"
    || s === "illustrating"
    || s === "narrating"
    || s === "rendering"
  );
}

function isActiveAudioStatus(s?: WhitePaperAudioStatus): boolean {
  return s === "queued" || s === "synthesizing" || s === "encoding";
}

function isActiveParallaxStoryStatus(s?: WhitePaperParallaxStoryStatus): boolean {
  return s === "queued" || s === "planning" || s === "rendering";
}

function isActiveTutorialStatus(s?: WhitePaperTutorialStatus): boolean {
  return s === "queued" || s === "analyzing" || s === "verifying" || s === "authoring" || s === "rendering";
}

function isActiveExplainerStatus(s?: WhitePaperExplainerStatus): boolean {
  return s === "queued" || s === "planning" || s === "verifying" || s === "rendering";
}

function isActiveKnowledgeMapStatus(s?: WhitePaperKnowledgeMapStatus): boolean {
  return s === "queued" || s === "extracting" || s === "layout" || s === "rendering";
}

function isActivePracticeExamStatus(s?: WhitePaperPracticeExamStatus): boolean {
  return s === "queued" || s === "authoring" || s === "rendering";
}

function isActiveStudyDeckStatus(s?: WhitePaperStudyDeckStatus): boolean {
  return s === "queued" || s === "analyzing" || s === "generating";
}

function isActiveDecisionMatrixStatus(s?: WhitePaperDecisionMatrixStatus): boolean {
  return s === "queued" || s === "analyzing" || s === "rendering";
}

function isReportKindActive(report: WhitePaperReport, kind: StudioJobKind): boolean {
  switch (kind) {
    case "whitepaper":
      return isActiveWhitePaperStatus(report.status);
    case "whitepaper_variant":
      return isActiveWhitePaperVariantStatus(report.whitePaperVariantStatus);
    case "enrich":
      return isActiveEnrichStatus(report.enrichStatus);
    case "slides":
      return isActiveSlidesStatus(report.googleSlidesStatus);
    case "sheet":
      return isActiveSheetStatus(report.googleSheetStatus);
    case "infographic":
      return isActiveInfographicStatus(report.infographicStatus);
    case "video":
      return isActiveVideoStatus(report.videoStatus);
    case "audio":
      return isActiveAudioStatus(report.fullAudioStatus);
    case "parallax_story":
      return isActiveParallaxStoryStatus(report.parallaxStoryStatus);
    case "tutorial":
      return isActiveTutorialStatus(report.tutorialStatus);
    case "study_deck":
      return isActiveStudyDeckStatus(report.studyDeckStatus);
    case "interactive_explainer":
      return isActiveExplainerStatus(report.explainerStatus);
    case "knowledge_map":
      return isActiveKnowledgeMapStatus(report.knowledgeMapStatus);
    case "practice_exam":
      return isActivePracticeExamStatus(report.practiceExamStatus);
    case "decision_matrix":
      return isActiveDecisionMatrixStatus(report.decisionMatrixStatus);
  }
}

function isReportKindCompleted(report: WhitePaperReport, kind: StudioJobKind): boolean {
  switch (kind) {
    case "whitepaper":
      return report.status === "completed";
    case "whitepaper_variant":
      return report.whitePaperVariantStatus === "completed";
    case "enrich":
      return report.enrichStatus === "completed";
    case "slides":
      return report.googleSlidesStatus === "completed";
    case "sheet":
      return report.googleSheetStatus === "completed";
    case "infographic":
      return report.infographicStatus === "completed";
    case "video":
      return report.videoStatus === "completed";
    case "audio":
      return report.fullAudioStatus === "completed";
    case "parallax_story":
      return report.parallaxStoryStatus === "completed";
    case "tutorial":
      return report.tutorialStatus === "completed";
    case "study_deck":
      return report.studyDeckStatus === "completed";
    case "interactive_explainer":
      return report.explainerStatus === "completed";
    case "knowledge_map":
      return report.knowledgeMapStatus === "completed";
    case "practice_exam":
      return report.practiceExamStatus === "completed";
    case "decision_matrix":
      return report.decisionMatrixStatus === "completed";
  }
}

function isItemKindActive(item: ActionItemRecord, kind: StudioJobKind): boolean {
  switch (kind) {
    case "whitepaper":
      return isActiveWhitePaperStatus(item.whitePaperStatus);
    case "whitepaper_variant":
    case "enrich":
      return false;
    case "slides":
      return isActiveSlidesStatus(item.googleSlidesStatus);
    case "sheet":
      return isActiveSheetStatus(item.googleSheetStatus);
    case "infographic":
      return isActiveInfographicStatus(item.infographicStatus);
    case "video":
      return isActiveVideoStatus(item.videoStatus);
    case "audio":
      return isActiveAudioStatus(item.fullAudioStatus);
    case "parallax_story":
      return isActiveParallaxStoryStatus(item.parallaxStoryStatus);
    case "tutorial":
      return isActiveTutorialStatus(item.tutorialStatus);
    case "study_deck":
      return isActiveStudyDeckStatus(item.studyDeckStatus);
    case "interactive_explainer":
      return isActiveExplainerStatus(item.explainerStatus);
    case "knowledge_map":
      return isActiveKnowledgeMapStatus(item.knowledgeMapStatus);
    case "practice_exam":
      return isActivePracticeExamStatus(item.practiceExamStatus);
    case "decision_matrix":
      return isActiveDecisionMatrixStatus(item.decisionMatrixStatus);
  }
}

function applyFailureToReport(
  report: WhitePaperReport,
  kind: StudioJobKind,
  errorMessage: string,
  nowIso: string,
  stageLabel = "Interrupted",
): WhitePaperReport {
  switch (kind) {
    case "whitepaper":
      return {
        ...report,
        status: "failed",
        stageLabel,
        error: errorMessage,
        updatedAt: nowIso,
      };
    case "whitepaper_variant":
      return {
        ...report,
        whitePaperVariantStatus: "failed",
        whitePaperVariantStage: stageLabel,
        whitePaperVariantError: errorMessage,
        updatedAt: nowIso,
      };
    case "enrich":
      return {
        ...report,
        enrichStatus: "failed",
        enrichStage: stageLabel,
        enrichError: errorMessage,
        updatedAt: nowIso,
      };
    case "slides":
      return {
        ...report,
        googleSlidesStatus: "failed",
        googleSlidesStage: stageLabel,
        googleSlidesError: errorMessage,
        updatedAt: nowIso,
      };
    case "sheet":
      return {
        ...report,
        googleSheetStatus: "failed",
        googleSheetStage: stageLabel,
        googleSheetError: errorMessage,
        updatedAt: nowIso,
      };
    case "infographic":
      return {
        ...report,
        infographicStatus: "failed",
        infographicStage: stageLabel,
        infographicError: errorMessage,
        updatedAt: nowIso,
      };
    case "video":
      return {
        ...report,
        videoStatus: "failed",
        videoStage: stageLabel,
        videoError: errorMessage,
        updatedAt: nowIso,
      };
    case "audio":
      return {
        ...report,
        fullAudioStatus: "failed",
        fullAudioStage: stageLabel,
        fullAudioError: errorMessage,
        updatedAt: nowIso,
      };
    case "parallax_story":
      return {
        ...report,
        parallaxStoryStatus: "failed",
        parallaxStoryStage: stageLabel,
        parallaxStoryError: errorMessage,
        updatedAt: nowIso,
      };
    case "tutorial":
      return {
        ...report,
        tutorialStatus: "failed",
        tutorialStage: stageLabel,
        tutorialError: errorMessage,
        updatedAt: nowIso,
      };
    case "study_deck":
      return {
        ...report,
        studyDeckStatus: "failed",
        studyDeckStage: stageLabel,
        studyDeckError: errorMessage,
        updatedAt: nowIso,
      };
    case "interactive_explainer":
      return {
        ...report,
        explainerStatus: "failed",
        explainerStage: stageLabel,
        explainerError: errorMessage,
        updatedAt: nowIso,
      };
    case "knowledge_map":
      return {
        ...report,
        knowledgeMapStatus: "failed",
        knowledgeMapStage: stageLabel,
        knowledgeMapError: errorMessage,
        updatedAt: nowIso,
      };
    case "practice_exam":
      return {
        ...report,
        practiceExamStatus: "failed",
        practiceExamStage: stageLabel,
        practiceExamError: errorMessage,
        updatedAt: nowIso,
      };
    case "decision_matrix":
      return {
        ...report,
        decisionMatrixStatus: "failed",
        decisionMatrixStage: stageLabel,
        decisionMatrixError: errorMessage,
        updatedAt: nowIso,
      };
  }
}

function buildActionItemFailurePatch(kind: StudioJobKind, errorMessage: string): Partial<ActionItemRecord> {
  switch (kind) {
    case "whitepaper":
      return {
        whitePaperStatus: "failed",
        whitePaperStage: "Interrupted",
        error: errorMessage,
      };
    case "whitepaper_variant":
    case "enrich":
      return {};
    case "slides":
      return { googleSlidesStatus: "failed" };
    case "sheet":
      return { googleSheetStatus: "failed" };
    case "infographic":
      return { infographicStatus: "failed" };
    case "video":
      return { videoStatus: "failed" };
    case "audio":
      return { fullAudioStatus: "failed" };
    case "parallax_story":
      return { parallaxStoryStatus: "failed" };
    case "tutorial":
      return { tutorialStatus: "failed" };
    case "study_deck":
      return { studyDeckStatus: "failed" };
    case "interactive_explainer":
      return { explainerStatus: "failed" };
    case "knowledge_map":
      return { knowledgeMapStatus: "failed" };
    case "practice_exam":
      return { practiceExamStatus: "failed" };
    case "decision_matrix":
      return { decisionMatrixStatus: "failed" };
  }
}

function safeIdSegment(raw: string, fallback: string): string {
  return String(raw || "").replace(/[^A-Za-z0-9_-]/g, "").slice(0, 64) || fallback;
}

function candidateReportIdsForItemKind(item: ActionItemRecord, kind: StudioJobKind): string[] {
  const ids: string[] = [];
  if (item.whitePaperId) ids.push(item.whitePaperId);
  const seg = safeIdSegment(item.id, "item");
  switch (kind) {
    case "whitepaper":
      ids.push(`wp_${seg}`.slice(0, 64));
      break;
    case "whitepaper_variant":
    case "enrich":
      ids.push(`wp_${seg}`.slice(0, 64));
      ids.push(`wp_src_${seg}`.slice(0, 64));
      break;
    case "slides": {
      const safeUnderscore = String(item.id || "item").replace(/[^A-Za-z0-9_-]/g, "_");
      ids.push(`slides_${safeUnderscore}`.slice(0, 64));
      ids.push(`wp_${seg}`.slice(0, 64));
      break;
    }
    case "sheet":
      ids.push(`sheet_${seg}`);
      ids.push(`wp_${seg}`.slice(0, 64));
      break;
    case "infographic":
      ids.push(`wp_info_${seg}`.slice(0, 64));
      ids.push(`wp_${seg}`.slice(0, 64));
      break;
    case "video":
      ids.push(`wp_vid_${seg}`.slice(0, 64));
      ids.push(`wp_${seg}`.slice(0, 64));
      break;
    case "audio":
      ids.push(`wp_${seg}`.slice(0, 64));
      break;
    case "parallax_story":
      ids.push(`wp_pstory_${seg}`.slice(0, 64));
      ids.push(`wp_${seg}`.slice(0, 64));
      break;
    case "tutorial":
      ids.push(`wp_tut_${seg}`.slice(0, 64));
      ids.push(`wp_src_${seg}`.slice(0, 64));
      ids.push(`wp_${seg}`.slice(0, 64));
      break;
    case "study_deck":
      ids.push(`wp_deck_${seg}`.slice(0, 64));
      ids.push(`wp_src_${seg}`.slice(0, 64));
      ids.push(`wp_${seg}`.slice(0, 64));
      break;
    case "interactive_explainer":
      ids.push(`wp_exp_${seg}`.slice(0, 64));
      ids.push(`wp_src_${seg}`.slice(0, 64));
      ids.push(`wp_${seg}`.slice(0, 64));
      break;
    case "knowledge_map":
      ids.push(`wp_kmap_${seg}`.slice(0, 64));
      ids.push(`wp_src_${seg}`.slice(0, 64));
      ids.push(`wp_${seg}`.slice(0, 64));
      break;
    case "practice_exam":
      ids.push(`wp_exam_${seg}`.slice(0, 64));
      ids.push(`wp_src_${seg}`.slice(0, 64));
      ids.push(`wp_${seg}`.slice(0, 64));
      break;
    case "decision_matrix":
      ids.push(`wp_dec_${seg}`.slice(0, 64));
      ids.push(`wp_src_${seg}`.slice(0, 64));
      ids.push(`wp_${seg}`.slice(0, 64));
      break;
  }
  return Array.from(new Set(ids));
}

function isJobActiveLocallyForItem(
  kind: StudioJobKind,
  userId: string,
  item: ActionItemRecord,
  matchingReports: WhitePaperReport[],
): boolean {
  const cleanUid = userId.trim();
  const candidates = new Set(candidateReportIdsForItemKind(item, kind));
  for (const r of matchingReports) {
    candidates.add(r.id);
  }
  for (const reportId of candidates) {
    if (isStudioJobActiveLocally(kind, cleanUid, reportId)) {
      return true;
    }
  }
  for (const job of activeStudioJobs.values()) {
    if (job.kind === kind && job.userId === cleanUid && job.actionItemId === item.id) {
      return true;
    }
  }
  return false;
}

const PROJECTED_REPORT_SUMMARY_MARKER = Symbol.for("meeker.projectedReportSummary");

/**
 * Atomically heals specified studio job kinds on a persisted WhitePaperReport using
 * transactional `store.updateWhitePaperReport` when available (preventing lost sibling
 * studio completions during concurrent writes), with a safe fallback for minimal test stores.
 */
async function persistHealedReportKinds(opts: {
  store: DataStore;
  userId: string;
  reportId: string;
  kinds: Iterable<StudioJobKind>;
  message: string;
  nowIso: string;
  onlyIfActiveAndNotLocal: boolean;
  skipCompleted?: boolean;
  fallbackHealedReport?: WhitePaperReport;
}): Promise<WhitePaperReport | null> {
  const {
    store,
    userId,
    reportId,
    message,
    nowIso,
    onlyIfActiveAndNotLocal,
    skipCompleted,
    fallbackHealedReport,
  } = opts;
  const kindList = Array.from(opts.kinds);
  if (kindList.length === 0) return null;

  const applyToSnapshot = (current: WhitePaperReport): { next: WhitePaperReport; changed: boolean } => {
    let next = current;
    let changed = false;
    for (const kind of kindList) {
      if (onlyIfActiveAndNotLocal) {
        if (!isReportKindActive(next, kind) || isStudioJobActiveLocally(kind, userId, next.id)) {
          continue;
        }
      } else if (skipCompleted && isReportKindCompleted(next, kind)) {
        continue;
      }
      next = applyFailureToReport(next, kind, message, nowIso);
      changed = true;
    }
    return { next, changed };
  };

  if (typeof store.updateWhitePaperReport === "function") {
    let didChange = false;
    const updated = await store.updateWhitePaperReport(userId, reportId, cur => {
      const { next, changed } = applyToSnapshot(cur);
      didChange = changed;
      return changed ? next : cur;
    });
    return didChange ? updated : null;
  }

  if (typeof store.getWhitePaperReport === "function") {
    const found = await store.getWhitePaperReport(userId, reportId);
    if (found) {
      const { next, changed } = applyToSnapshot(found);
      if (!changed) return null;
      return store.upsertWhitePaperReport(next);
    }
  }
  if (fallbackHealedReport) {
    return store.upsertWhitePaperReport(fallbackHealedReport);
  }
  return null;
}

/**
 * User-initiated cancellation for an in-flight Studio job.
 * Aborts any local AbortController on this instance and atomically marks the active studio
 * status as cancelled via transactional `updateWhitePaperReport`, never overwriting a
 * completed studio or sibling studio fields.
 */
export async function cancelActiveStudioJob(opts: {
  store: DataStore;
  userId: string;
  reportId: string;
  kind: StudioJobKind;
  actionItemId?: string;
}): Promise<{ cancelled: boolean; abortedLocally: boolean; report: WhitePaperReport | null }> {
  const { store, kind } = opts;
  const userId = opts.userId.trim();
  const reportId = opts.reportId.trim();
  const nowIso = new Date().toISOString();

  // 1. Abort and unregister any local in-flight instance job immediately.
  const key = studioJobKey(kind, userId, reportId);
  const localJob = activeStudioJobs.get(key);
  let abortedLocally = false;
  if (localJob) {
    activeStudioJobs.delete(key);
    try {
      localJob.abortController.abort(new Error(USER_CANCEL_MESSAGE));
    } catch {
      // Ignore abort listener errors
    }
    abortedLocally = true;
  }

  // 2. Atomically transition the report studio field from active -> failed("Cancelled by user").
  let cancelledInStore = false;
  let updatedReport: WhitePaperReport | null = null;
  if (typeof store.updateWhitePaperReport === "function") {
    updatedReport = await store.updateWhitePaperReport(userId, reportId, cur => {
      if (isReportKindCompleted(cur, kind) || !isReportKindActive(cur, kind)) {
        return cur;
      }
      cancelledInStore = true;
      return applyFailureToReport(cur, kind, USER_CANCEL_MESSAGE, nowIso, "Cancelled");
    });
  } else if (typeof store.getWhitePaperReport === "function") {
    const existing = await store.getWhitePaperReport(userId, reportId);
    if (existing) {
      if (!isReportKindCompleted(existing, kind) && isReportKindActive(existing, kind)) {
        cancelledInStore = true;
        updatedReport = await store.upsertWhitePaperReport(
          applyFailureToReport(existing, kind, USER_CANCEL_MESSAGE, nowIso, "Cancelled"),
        );
      } else {
        updatedReport = existing;
      }
    }
  }

  const cancelled = abortedLocally || cancelledInStore;

  if (cancelled && updatedReport) {
    emitUserSyncEvent(userId, { type: "report_update", report: updatedReport });
  }

  const linkedItemId = opts.actionItemId?.trim() || localJob?.actionItemId || updatedReport?.actionItemId;
  if (cancelled && linkedItemId && typeof store.updateActionItem === "function") {
    const patch = buildActionItemFailurePatch(kind, USER_CANCEL_MESSAGE);
    if (Object.keys(patch).length > 0) {
      const updatedItem = await store.updateActionItem(userId, linkedItemId, patch).catch(() => null);
      if (updatedItem) {
        emitUserSyncEvent(userId, { type: "action_upsert", item: updatedItem });
      }
    }
  }

  return { cancelled, abortedLocally, report: updatedReport };
}

export async function interruptActiveStudioJobsOnShutdown(
  store: DataStore,
  timeoutMs = 5_000,
): Promise<number> {
  const snapshot = Array.from(activeStudioJobs.entries());
  if (snapshot.length === 0) return 0;

  let interruptedCount = 0;
  const nowIso = new Date().toISOString();

  // Group jobs by (userId, reportId) so multiple active artifacts on the same report merge cleanly
  const byReport = new Map<string, { userId: string; reportId: string; entries: Array<[string, RegisteredStudioJob]> }>();
  for (const pair of snapshot) {
    const [, job] = pair;
    const key = `${job.userId}\0${job.reportId}`;
    let group = byReport.get(key);
    if (!group) {
      group = { userId: job.userId, reportId: job.reportId, entries: [] };
      byReport.set(key, group);
    }
    group.entries.push(pair);
  }

  const workPromise = (async () => {
    const actionItemPatches = new Map<string, { userId: string; actionItemId: string; patch: Partial<ActionItemRecord> }>();

    await Promise.all(
      Array.from(byReport.values()).map(async group => {
        try {
          const jobsToInterrupt: RegisteredStudioJob[] = [];
          for (const [jobKey, job] of group.entries) {
            if (activeStudioJobs.get(jobKey) === job) {
              activeStudioJobs.delete(jobKey);
            }
            jobsToInterrupt.push(job);
          }

          let savedReport: WhitePaperReport | null = null;
          const interruptedKinds = new Set<StudioJobKind>();

          if (typeof store.updateWhitePaperReport === "function") {
            let changed = false;
            const updated = await store
              .updateWhitePaperReport(group.userId, group.reportId, cur => {
                let next = cur;
                changed = false;
                interruptedKinds.clear();
                for (const job of jobsToInterrupt) {
                  if (isReportKindCompleted(next, job.kind)) continue;
                  next = applyFailureToReport(next, job.kind, SHUTDOWN_INTERRUPT_MESSAGE, nowIso);
                  interruptedKinds.add(job.kind);
                  changed = true;
                }
                return changed ? next : cur;
              })
              .catch(() => null);
            if (updated && changed) {
              savedReport = updated;
            } else if (!updated) {
              // Report wasn't stored yet; still interrupt linked action items below.
              for (const job of jobsToInterrupt) interruptedKinds.add(job.kind);
            }
          } else {
            const existingReport = await store.getWhitePaperReport(group.userId, group.reportId).catch(() => null);
            let nextReport = existingReport;
            let reportChanged = false;
            for (const job of jobsToInterrupt) {
              if (nextReport && isReportKindCompleted(nextReport, job.kind)) {
                continue;
              }
              if (nextReport) {
                nextReport = applyFailureToReport(nextReport, job.kind, SHUTDOWN_INTERRUPT_MESSAGE, nowIso);
                reportChanged = true;
              }
              interruptedKinds.add(job.kind);
            }
            if (nextReport && reportChanged) {
              savedReport = await store.upsertWhitePaperReport(nextReport).catch(() => nextReport);
            }
          }

          for (const job of jobsToInterrupt) {
            if (!interruptedKinds.has(job.kind)) continue;
            interruptedCount++;
            const linkedActionItemId = job.actionItemId || savedReport?.actionItemId;
            if (linkedActionItemId) {
              const failurePatch = buildActionItemFailurePatch(job.kind, SHUTDOWN_INTERRUPT_MESSAGE);
              if (Object.keys(failurePatch).length > 0) {
                const itemKey = `${group.userId}\0${linkedActionItemId}`;
                let agg = actionItemPatches.get(itemKey);
                if (!agg) {
                  agg = { userId: group.userId, actionItemId: linkedActionItemId, patch: {} };
                  actionItemPatches.set(itemKey, agg);
                }
                Object.assign(agg.patch, failurePatch);
              }
            }
          }

          if (savedReport) {
            emitUserSyncEvent(group.userId, { type: "report_update", report: savedReport });
          }
        } catch (err) {
          console.warn(`[resilience] Shutdown interrupt failed for report ${group.reportId}:`, err);
        }
      }),
    );

    await Promise.all(
      Array.from(actionItemPatches.values()).map(async ({ userId, actionItemId, patch }) => {
        try {
          const updatedItem = await store.updateActionItem(userId, actionItemId, patch);
          if (updatedItem) {
            emitUserSyncEvent(userId, { type: "action_upsert", item: updatedItem });
          }
        } catch (err) {
          console.warn(`[resilience] Shutdown interrupt failed for action item ${actionItemId}:`, err);
        }
      }),
    );
  })();

  const safeTimeoutMs = Math.max(50, timeoutMs);
  let timer: ReturnType<typeof setTimeout> | undefined;
  try {
    await Promise.race([
      workPromise,
      new Promise<void>(resolve => {
        timer = setTimeout(resolve, safeTimeoutMs);
      }),
    ]);
  } finally {
    if (timer !== undefined) clearTimeout(timer);
  }

  return interruptedCount;
}

export async function reapStaleStudioReport(opts: {
  store: DataStore;
  userId: string;
  report: WhitePaperReport;
  staleAfterMs?: number;
  cinematicStaleAfterMs?: number;
  nowMs?: number;
}): Promise<WhitePaperReport> {
  const { store, userId, report } = opts;
  const staleAfterMs = opts.staleAfterMs ?? DEFAULT_STALE_JOB_MS;
  const cinematicStaleAfterMs = opts.cinematicStaleAfterMs ?? DEFAULT_CINEMATIC_STALE_JOB_MS;
  const nowMs = opts.nowMs ?? Date.now();
  const nowIso = new Date(nowMs).toISOString();

  const updatedAtMs = Date.parse(report.updatedAt || report.createdAt || "");
  if (!Number.isFinite(updatedAtMs)) return report;

  const ageMs = nowMs - updatedAtMs;
  let healed = report;
  const healedKinds: StudioJobKind[] = [];

  for (const kind of ALL_STUDIO_JOB_KINDS) {
    if (!isReportKindActive(healed, kind)) continue;
    const thresholdMs =
      kind === "video" && healed.videoMode === "cinematic" ? cinematicStaleAfterMs : staleAfterMs;
    if (ageMs <= thresholdMs) continue;
    if (isStudioJobActiveLocally(kind, userId, healed.id)) continue;

    healed = applyFailureToReport(healed, kind, STALE_JOB_REAP_MESSAGE, nowIso);
    healedKinds.push(kind);
  }

  if (healedKinds.length === 0) return report;

  // Persist healed state asynchronously via transactional updateWhitePaperReport so concurrent
  // sibling studio completions are never clobbered and projected summary stubs can never overwrite content.
  const isProjectedStub =
    (report as unknown as Record<symbol, unknown>)[PROJECTED_REPORT_SUMMARY_MARKER] === true;
  void persistHealedReportKinds({
    store,
    userId,
    reportId: report.id,
    kinds: healedKinds,
    message: STALE_JOB_REAP_MESSAGE,
    nowIso,
    onlyIfActiveAndNotLocal: true,
    fallbackHealedReport: isProjectedStub ? undefined : healed,
  }).catch(() => {});
  if (healed.actionItemId && typeof store.updateActionItem === "function") {
    const itemPatch: Partial<ActionItemRecord> = {};
    for (const kind of healedKinds) {
      Object.assign(itemPatch, buildActionItemFailurePatch(kind, STALE_JOB_REAP_MESSAGE));
    }
    if (Object.keys(itemPatch).length > 0) {
      void store.updateActionItem(userId, healed.actionItemId, itemPatch).catch(() => {});
    }
  }

  return healed;
}

export async function reapStaleStudioJobsForItems(opts: {
  store: DataStore;
  userId: string;
  items: ActionItemRecord[];
  reports?: WhitePaperReport[];
  staleAfterMs?: number;
  cinematicStaleAfterMs?: number;
  nowMs?: number;
}): Promise<{ items: ActionItemRecord[]; reapedCount: number }> {
  const { store, userId, items } = opts;
  const staleAfterMs = opts.staleAfterMs ?? DEFAULT_STALE_JOB_MS;
  const cinematicStaleAfterMs = opts.cinematicStaleAfterMs ?? DEFAULT_CINEMATIC_STALE_JOB_MS;
  const nowMs = opts.nowMs ?? Date.now();
  const nowIso = new Date(nowMs).toISOString();

  const reports = opts.reports ?? [];
  const reportsById = new Map<string, WhitePaperReport>();
  const reportsByActionId = new Map<string, WhitePaperReport[]>();
  for (const r of reports) {
    reportsById.set(r.id, r);
    if (r.actionItemId) {
      const list = reportsByActionId.get(r.actionItemId) ?? [];
      list.push(r);
      reportsByActionId.set(r.actionItemId, list);
    }
  }

  const reapedKindsByReportId = new Map<string, Set<StudioJobKind>>();
  const reapedReportKinds = new Set<string>();
  const markReportKindReaped = (reportId: string, kind: StudioJobKind) => {
    reapedReportKinds.add(`${reportId}:${kind}`);
    let kinds = reapedKindsByReportId.get(reportId);
    if (!kinds) {
      kinds = new Set<StudioJobKind>();
      reapedKindsByReportId.set(reportId, kinds);
    }
    kinds.add(kind);
  };
  let reapedCount = 0;

  const healedItems = items.map(item => {
    const linkedReports: WhitePaperReport[] = [];
    const seenReportIds = new Set<string>();
    const addLinked = (r?: WhitePaperReport) => {
      if (r && !seenReportIds.has(r.id)) {
        seenReportIds.add(r.id);
        linkedReports.push(r);
      }
    };
    if (item.whitePaperId) addLinked(reportsById.get(item.whitePaperId));
    for (const r of reportsByActionId.get(item.id) ?? []) addLinked(r);
    for (const kind of ALL_STUDIO_JOB_KINDS) {
      for (const cid of candidateReportIdsForItemKind(item, kind)) {
        addLinked(reportsById.get(cid));
      }
    }

    const itemUpdatedMs = Date.parse(item.updatedAt || item.createdAt || "");
    const itemPatch: Partial<ActionItemRecord> = {};
    const itemReapedKinds: StudioJobKind[] = [];

    for (const kind of ALL_STUDIO_JOB_KINDS) {
      const activeReportsForKind = linkedReports.filter(r => isReportKindActive(r, kind));
      const itemActive = isItemKindActive(item, kind);
      if (!itemActive && activeReportsForKind.length === 0) continue;

      // Determine the freshest timestamp between the item and its active report(s)
      let latestUpdatedMs = Number.isFinite(itemUpdatedMs) ? itemUpdatedMs : NaN;
      let isCinematic = kind === "video" && item.videoMode === "cinematic";
      for (const r of activeReportsForKind) {
        const rMs = Date.parse(r.updatedAt || r.createdAt || "");
        if (Number.isFinite(rMs)) {
          latestUpdatedMs = Number.isFinite(latestUpdatedMs) ? Math.max(latestUpdatedMs, rMs) : rMs;
        }
        if (kind === "video" && r.videoMode === "cinematic") {
          isCinematic = true;
        }
      }
      if (!Number.isFinite(latestUpdatedMs)) continue;

      const thresholdMs = isCinematic ? cinematicStaleAfterMs : staleAfterMs;
      if (nowMs - latestUpdatedMs <= thresholdMs) continue;
      if (isJobActiveLocallyForItem(kind, userId, item, activeReportsForKind)) continue;

      reapedCount++;
      itemReapedKinds.push(kind);
      if (itemActive) {
        Object.assign(itemPatch, buildActionItemFailurePatch(kind, STALE_JOB_REAP_MESSAGE));
      }

      for (const r of activeReportsForKind) {
        markReportKindReaped(r.id, kind);
      }
    }

    if (Object.keys(itemPatch).length > 0) {
      void store.updateActionItem(userId, item.id, itemPatch).catch(() => {});

      // If reports weren't supplied by caller, best-effort heal any matching report transactionally in background
      if (reports.length === 0) {
        const bgCandidateIds = new Set<string>();
        for (const kind of itemReapedKinds) {
          for (const cid of candidateReportIdsForItemKind(item, kind)) {
            bgCandidateIds.add(cid);
          }
        }
        for (const rid of bgCandidateIds) {
          void persistHealedReportKinds({
            store,
            userId,
            reportId: rid,
            kinds: itemReapedKinds,
            message: STALE_JOB_REAP_MESSAGE,
            nowIso,
            onlyIfActiveAndNotLocal: true,
          }).catch(() => {});
        }
      }

      return {
        ...item,
        ...itemPatch,
        updatedAt: nowIso,
      };
    }

    return item;
  });

  // Also check any reports in `opts.reports` that had stale active statuses not matched by `items`
  for (const report of reports) {
    const updatedAtMs = Date.parse(report.updatedAt || report.createdAt || "");
    if (!Number.isFinite(updatedAtMs)) continue;
    const ageMs = nowMs - updatedAtMs;
    for (const kind of ALL_STUDIO_JOB_KINDS) {
      if (reapedReportKinds.has(`${report.id}:${kind}`)) continue;
      if (!isReportKindActive(report, kind)) continue;
      const thresholdMs =
        kind === "video" && report.videoMode === "cinematic" ? cinematicStaleAfterMs : staleAfterMs;
      if (ageMs <= thresholdMs) continue;
      if (isStudioJobActiveLocally(kind, userId, report.id)) continue;

      markReportKindReaped(report.id, kind);
      reapedCount++;
    }
  }

  // Persist all healed reports asynchronously via transactional updateWhitePaperReport so concurrent
  // sibling studio writes are preserved and field-projected summary stubs never overwrite report content.
  for (const [rid, kinds] of reapedKindsByReportId.entries()) {
    void persistHealedReportKinds({
      store,
      userId,
      reportId: rid,
      kinds,
      message: STALE_JOB_REAP_MESSAGE,
      nowIso,
      onlyIfActiveAndNotLocal: true,
    }).catch(() => {});
  }

  return { items: healedItems, reapedCount };
}

// ---- 4. Standalone Self-Check ----------------------------------------------

if (import.meta.url && process.argv[1] === fileURLToPath(import.meta.url)) {
  (async () => {
    // A. isTransientError & parseRetryAfterMs classification
    assert.equal(isTransientError({ status: 503, message: "Service Unavailable" }), true);
    assert.equal(isTransientError({ status: 429, message: "Rate limit" }), true);
    assert.equal(isTransientError({ status: 408, message: "Request Timeout" }), true);
    assert.equal(isTransientError({ status: 502 }), true);
    assert.equal(isTransientError({ status: 504 }), true);
    assert.equal(isTransientError({ code: "RESOURCE_EXHAUSTED" }), true);
    assert.equal(isTransientError({ code: "UNAVAILABLE" }), true);
    assert.equal(isTransientError({ code: "DEADLINE_EXCEEDED" }), true);
    assert.equal(isTransientError({ code: "ABORTED" }), true);
    assert.equal(isTransientError({ code: "INTERNAL" }), true);
    assert.equal(isTransientError({ code: "ECONNRESET" }), true);
    assert.equal(isTransientError({ code: "ETIMEDOUT" }), true);
    assert.equal(isTransientError({ code: "EPIPE" }), true);
    assert.equal(isTransientError({ code: "ENOTFOUND" }), true);
    assert.equal(isTransientError({ code: "UND_ERR_SOCKET" }), true);
    assert.equal(isTransientError(new TypeError("fetch failed")), true);
    assert.equal(
      isTransientError(Object.assign(new Error("wrap"), { cause: { code: "ECONNRESET" } })),
      true,
    );

    // Non-retryable client errors MUST NEVER retry
    assert.equal(isTransientError({ status: 400, message: "Bad Request" }), false);
    assert.equal(isTransientError({ status: 401, message: "Unauthorized" }), false);
    assert.equal(isTransientError({ status: 403, message: "Forbidden" }), false);
    assert.equal(isTransientError({ status: 404, message: "Not Found" }), false);
    assert.equal(isTransientError({ code: "INVALID_ARGUMENT" }), false);
    assert.equal(isTransientError({ code: 3, message: "INVALID_ARGUMENT" }), false);
    assert.equal(isTransientError(new Error("HTTP 401 Unauthorized")), false);

    assert.equal(parseRetryAfterMs({ headers: { "Retry-After": "2" } }), 2000);
    assert.equal(parseRetryAfterMs({ headers: new Headers({ "retry-after": "0.5" }) }), 500);
    assert.equal(parseRetryAfterMs(new Error("429 RESOURCE_EXHAUSTED retry in 1.2s")), 1200);
    assert.equal(parseRetryAfterMs(new Error("plain error")), null);

    // B. withRetry retries transient 503/429, stops immediately on 400/401, and enforces timeoutMs
    let transientCalls = 0;
    const retryOk = await withRetry(
      async attempt => {
        transientCalls++;
        if (attempt === 1) throw Object.assign(new Error("HTTP 503"), { status: 503 });
        if (attempt === 2) {
          throw Object.assign(new Error("HTTP 429"), { status: 429, headers: { "Retry-After": "0.01" } });
        }
        return "recovered";
      },
      { maxAttempts: 3, baseDelayMs: 5, maxDelayMs: 25 },
    );
    assert.equal(retryOk, "recovered");
    assert.equal(transientCalls, 3);

    let fatal400Calls = 0;
    await assert.rejects(
      withRetry(
        async () => {
          fatal400Calls++;
          throw Object.assign(new Error("Invalid payload"), { status: 400 });
        },
        { maxAttempts: 4, baseDelayMs: 5 },
      ),
      /Invalid payload/,
    );
    assert.equal(fatal400Calls, 1);

    let fatal401Calls = 0;
    await assert.rejects(
      withRetry(
        async () => {
          fatal401Calls++;
          throw Object.assign(new Error("Auth expired"), { status: 401 });
        },
        { maxAttempts: 4, baseDelayMs: 5 },
      ),
      /Auth expired/,
    );
    assert.equal(fatal401Calls, 1);

    // Non-abortable hanging promise MUST still hit timeoutMs and retry cleanly
    let timeoutAttempts = 0;
    let sawAbortSignal = false;
    await assert.rejects(
      withRetry(
        async (_attempt, signal) => {
          timeoutAttempts++;
          signal?.addEventListener("abort", () => {
            sawAbortSignal = true;
          });
          return new Promise<string>(() => {}); // intentionally hangs forever
        },
        { maxAttempts: 2, baseDelayMs: 5, maxDelayMs: 10, timeoutMs: 25 },
      ),
      /timed out after 25ms/,
    );
    assert.equal(timeoutAttempts, 2);
    assert.equal(sawAbortSignal, true);

    // C. AsyncSemaphore bounds concurrency to 2, preserves FIFO ordering, and is double-release safe
    const sem = new AsyncSemaphore(2, "test-sem");
    let currentConcurrent = 0;
    let maxObservedConcurrent = 0;
    const acquisitionOrder: number[] = [];

    const tasks = [1, 2, 3, 4, 5].map(id =>
      sem.withPermit(async () => {
        acquisitionOrder.push(id);
        currentConcurrent++;
        maxObservedConcurrent = Math.max(maxObservedConcurrent, currentConcurrent);
        await new Promise(resolve => setTimeout(resolve, 15));
        currentConcurrent--;
        return id * 10;
      }),
    );
    const semResults = await Promise.all(tasks);
    assert.deepEqual(semResults, [10, 20, 30, 40, 50]);
    assert.equal(maxObservedConcurrent, 2);
    assert.deepEqual(acquisitionOrder, [1, 2, 3, 4, 5]);
    assert.deepEqual(sem.stats(), { name: "test-sem", maxConcurrent: 2, active: 0, queued: 0 });

    // Double-release safety
    const r1 = await sem.acquire();
    const r2 = await sem.acquire();
    r1();
    r1(); // second release must be a no-op
    assert.equal(sem.stats().active, 1);
    r2();
    assert.equal(sem.stats().active, 0);

    // D. Studio Job Registry + interruptActiveStudioJobsOnShutdown
    const nowMs = Date.now();
    const nowIso = new Date(nowMs).toISOString();
    const reportMap = new Map<string, WhitePaperReport>();
    const itemMap = new Map<string, ActionItemRecord>();

    const makeReport = (id: string, overrides: Partial<WhitePaperReport> = {}): WhitePaperReport => ({
      id,
      userId: "u_res",
      actionItemId: "act_1",
      query: "Resilience architecture",
      title: "Resilience Report",
      abstract: "Abstract",
      markdown: "# Report",
      sources: [],
      assets: [],
      style: "editorial",
      engine: "test",
      status: "completed",
      stageLabel: "Completed",
      progressPercent: 100,
      wordCount: 500,
      estimatedReadMinutes: 3,
      createdAt: nowIso,
      updatedAt: nowIso,
      ...overrides,
    });

    const makeItem = (id: string, overrides: Partial<ActionItemRecord> = {}): ActionItemRecord => ({
      id,
      userId: "u_res",
      sessionId: "sess_1",
      kind: "searchQuery",
      title: "Research item",
      notes: "",
      status: "completed",
      uncertain: false,
      explicitCommand: false,
      createdAt: nowIso,
      updatedAt: nowIso,
      ...overrides,
    });

    reportMap.set("wp_shut_1", makeReport("wp_shut_1", { actionItemId: "act_shut_1", status: "writing", whitePaperVariantStatus: "writing", googleSlidesStatus: "building", parallaxStoryStatus: "rendering" }));
    itemMap.set("act_shut_1", makeItem("act_shut_1", { whitePaperId: "wp_shut_1", whitePaperStatus: "writing", googleSlidesStatus: "building", parallaxStoryStatus: "rendering" }));

    const mockStore = {
      getWhitePaperReport: async (_uid: string, rid: string) => reportMap.get(rid) ?? null,
      upsertWhitePaperReport: async (r: WhitePaperReport) => {
        reportMap.set(r.id, r);
        return r;
      },
      updateActionItem: async (_uid: string, id: string, patch: Partial<ActionItemRecord>) => {
        const cur = itemMap.get(id);
        if (!cur) return null;
        const next = { ...cur, ...patch, updatedAt: new Date().toISOString() };
        itemMap.set(id, next);
        return next;
      },
    } as unknown as DataStore;

    const syncedEvents: UserSyncEvent[] = [];
    const unsubSync = subscribeToUserSyncEvents("u_res", e => syncedEvents.push(e));

    const regWp = registerStudioJob({
      kind: "whitepaper",
      userId: "u_res",
      reportId: "wp_shut_1",
      actionItemId: "act_shut_1",
    });
    const regWpVariant = registerStudioJob({
      kind: "whitepaper_variant",
      userId: "u_res",
      reportId: "wp_shut_1",
      actionItemId: "act_shut_1",
    });
    const regSlides = registerStudioJob({
      kind: "slides",
      userId: "u_res",
      reportId: "wp_shut_1",
      actionItemId: "act_shut_1",
    });
    const regParallax = registerStudioJob({
      kind: "parallax_story",
      userId: "u_res",
      reportId: "wp_shut_1",
      actionItemId: "act_shut_1",
    });
    regWp.touch();
    assert.equal(isStudioJobActiveLocally("whitepaper", "u_res", "wp_shut_1"), true);
    assert.equal(isStudioJobActiveLocally("whitepaper_variant", "u_res", "wp_shut_1"), true);
    assert.equal(isStudioJobActiveLocally("parallax_story", "u_res", "wp_shut_1"), true);
    assert.equal(activeStudioJobSummary().total, 4);
    assert.equal(activeStudioJobSummary().byKind.whitepaper_variant, 1);
    assert.equal(activeStudioJobSummary().byKind.slides, 1);
    assert.equal(activeStudioJobSummary().byKind.parallax_story, 1);

    const interrupted = await interruptActiveStudioJobsOnShutdown(mockStore, 2_000);
    unsubSync();
    regWp.finish();
    regWpVariant.finish();
    regSlides.finish();
    regParallax.finish();

    assert.equal(interrupted, 4);
    assert.equal(activeStudioJobSummary().total, 0);
    assert.equal(reportMap.get("wp_shut_1")?.status, "failed");
    assert.equal(reportMap.get("wp_shut_1")?.error, SHUTDOWN_INTERRUPT_MESSAGE);
    assert.equal(reportMap.get("wp_shut_1")?.whitePaperVariantStatus, "failed");
    assert.equal(reportMap.get("wp_shut_1")?.whitePaperVariantStage, "Interrupted");
    assert.equal(reportMap.get("wp_shut_1")?.whitePaperVariantError, SHUTDOWN_INTERRUPT_MESSAGE);
    assert.equal(reportMap.get("wp_shut_1")?.googleSlidesStatus, "failed");
    assert.equal(reportMap.get("wp_shut_1")?.googleSlidesError, SHUTDOWN_INTERRUPT_MESSAGE);
    assert.equal(reportMap.get("wp_shut_1")?.parallaxStoryStatus, "failed");
    assert.equal(reportMap.get("wp_shut_1")?.parallaxStoryStage, "Interrupted");
    assert.equal(reportMap.get("wp_shut_1")?.parallaxStoryError, SHUTDOWN_INTERRUPT_MESSAGE);
    assert.equal(itemMap.get("act_shut_1")?.whitePaperStatus, "failed");
    assert.equal(itemMap.get("act_shut_1")?.googleSlidesStatus, "failed");
    assert.equal(itemMap.get("act_shut_1")?.parallaxStoryStatus, "failed");
    assert.ok(syncedEvents.some(e => e.type === "report_update"));
    assert.ok(syncedEvents.some(e => e.type === "action_upsert"));

    // E. reapStaleStudioJobsForItems & reapStaleStudioReport
    const stale15mIso = new Date(nowMs - 15 * 60_000).toISOString();
    const stale22mIso = new Date(nowMs - 22 * 60_000).toISOString();
    const fresh4mIso = new Date(nowMs - 4 * 60_000).toISOString();

    // 1. Orphaned >12m white paper job -> MUST be healed
    const staleItem = makeItem("act_stale", {
      whitePaperId: "wp_stale",
      whitePaperStatus: "researching",
      updatedAt: stale15mIso,
    });
    const staleReport = makeReport("wp_stale", {
      actionItemId: "act_stale",
      status: "researching",
      updatedAt: stale15mIso,
    });

    // 2. Locally active >12m job -> MUST stay untouched
    const localActiveItem = makeItem("act_local", {
      whitePaperId: "wp_local",
      infographicStatus: "rendering",
      updatedAt: stale15mIso,
    });
    const localActiveReport = makeReport("wp_local", {
      actionItemId: "act_local",
      infographicStatus: "rendering",
      updatedAt: stale15mIso,
    });

    // 3. Fresh <12m job -> MUST stay untouched
    const freshItem = makeItem("act_fresh", {
      whitePaperId: "wp_fresh",
      googleSheetStatus: "building",
      updatedAt: fresh4mIso,
    });
    const freshReport = makeReport("wp_fresh", {
      actionItemId: "act_fresh",
      googleSheetStatus: "building",
      updatedAt: fresh4mIso,
    });

    // 4. Cinematic video at 15m (<20m) -> untouched; cinematic video at 22m (>20m) -> healed
    const cineFreshItem = makeItem("act_cine_ok", {
      whitePaperId: "wp_cine_ok",
      videoStatus: "rendering",
      videoMode: "cinematic",
      updatedAt: stale15mIso,
    });
    const cineStaleItem = makeItem("act_cine_stale", {
      whitePaperId: "wp_cine_stale",
      videoStatus: "rendering",
      videoMode: "cinematic",
      updatedAt: stale22mIso,
    });
    const cineStaleReport = makeReport("wp_cine_stale", {
      actionItemId: "act_cine_stale",
      videoStatus: "rendering",
      videoMode: "cinematic",
      updatedAt: stale22mIso,
    });

    for (const it of [staleItem, localActiveItem, freshItem, cineFreshItem, cineStaleItem]) {
      itemMap.set(it.id, it);
    }
    for (const rp of [staleReport, localActiveReport, freshReport, cineStaleReport]) {
      reportMap.set(rp.id, rp);
    }

    const activeLocalReg = registerStudioJob({
      kind: "infographic",
      userId: "u_res",
      reportId: "wp_local",
      actionItemId: "act_local",
    });

    const reapRes = await reapStaleStudioJobsForItems({
      store: mockStore,
      userId: "u_res",
      items: [staleItem, localActiveItem, freshItem, cineFreshItem, cineStaleItem],
      reports: [staleReport, localActiveReport, freshReport, cineStaleReport],
      nowMs,
    });

    assert.equal(reapRes.reapedCount, 2);
    const byId = new Map(reapRes.items.map(i => [i.id, i]));
    assert.equal(byId.get("act_stale")?.whitePaperStatus, "failed");
    assert.equal(byId.get("act_stale")?.error, STALE_JOB_REAP_MESSAGE);
    assert.equal(byId.get("act_local")?.infographicStatus, "rendering");
    assert.equal(byId.get("act_fresh")?.googleSheetStatus, "building");
    assert.equal(byId.get("act_cine_ok")?.videoStatus, "rendering");
    assert.equal(byId.get("act_cine_stale")?.videoStatus, "failed");

    // Verify single-report reaper heals orphaned >12m audio job and preserves fresh/local ones
    const singleStaleReport = makeReport("wp_single_audio", {
      actionItemId: "act_single_audio",
      fullAudioStatus: "synthesizing",
      updatedAt: stale15mIso,
    });
    itemMap.set("act_single_audio", makeItem("act_single_audio", { fullAudioStatus: "synthesizing", updatedAt: stale15mIso }));
    const healedSingle = await reapStaleStudioReport({
      store: mockStore,
      userId: "u_res",
      report: singleStaleReport,
      nowMs,
    });
    assert.equal(healedSingle.fullAudioStatus, "failed");
    assert.equal(healedSingle.fullAudioError, STALE_JOB_REAP_MESSAGE);

    // Verify single-report reaper heals orphaned >12m parallax_story job cleanly
    const staleParallaxReport = makeReport("wp_single_pstory", {
      actionItemId: "act_single_pstory",
      parallaxStoryStatus: "planning",
      updatedAt: stale15mIso,
    });
    itemMap.set("act_single_pstory", makeItem("act_single_pstory", { parallaxStoryStatus: "planning", updatedAt: stale15mIso }));
    const healedParallax = await reapStaleStudioReport({
      store: mockStore,
      userId: "u_res",
      report: staleParallaxReport,
      nowMs,
    });
    assert.equal(healedParallax.parallaxStoryStatus, "failed");
    assert.equal(healedParallax.parallaxStoryStage, "Interrupted");
    assert.equal(healedParallax.parallaxStoryError, STALE_JOB_REAP_MESSAGE);

    // Verify single-report reaper heals orphaned >12m whitepaper_variant job cleanly
    const staleWpVariantReport = makeReport("wp_single_wpv", {
      actionItemId: "act_single_wpv",
      whitePaperVariantStatus: "writing",
      updatedAt: stale15mIso,
    });
    const healedWpVariant = await reapStaleStudioReport({
      store: mockStore,
      userId: "u_res",
      report: staleWpVariantReport,
      nowMs,
    });
    assert.equal(healedWpVariant.whitePaperVariantStatus, "failed");
    assert.equal(healedWpVariant.whitePaperVariantStage, "Interrupted");
    assert.equal(healedWpVariant.whitePaperVariantError, STALE_JOB_REAP_MESSAGE);

    // Local active report MUST NOT be reaped by single-report reaper
    const untouchedLocalReport = await reapStaleStudioReport({
      store: mockStore,
      userId: "u_res",
      report: localActiveReport,
      nowMs,
    });
    assert.equal(untouchedLocalReport.infographicStatus, "rendering");

    // Wait briefly so fire-and-forget persistence settles and verify persisted updates
    await new Promise(resolve => setTimeout(resolve, 15));
    assert.equal(reportMap.get("wp_stale")?.status, "failed");
    assert.equal(reportMap.get("wp_cine_stale")?.videoStatus, "failed");
    assert.equal(reportMap.get("wp_single_audio")?.fullAudioStatus, "failed");
    assert.equal(itemMap.get("act_single_audio")?.fullAudioStatus, "failed");
    assert.equal(reportMap.get("wp_single_pstory")?.parallaxStoryStatus, "failed");
    assert.equal(itemMap.get("act_single_pstory")?.parallaxStoryStatus, "failed");

    // F. STAB-1 Regression: reapStaleStudioJobsForItems with field-projected summary stubs MUST NOT overwrite completed report content
    const fullBackedReport = makeReport("wp_projected_loss_guard", {
      actionItemId: "act_proj_guard",
      status: "completed",
      abstract: "Detailed executive abstract that must never be wiped.",
      markdown: "## 1. Executive Synthesis\n\nFull 4,000-word white paper markdown body.",
      keyMetrics: [{ label: "Throughput", value: "12.4x" }],
      sources: [{ uri: "https://example.org/primary-study", title: "Primary Study" }],
      assets: [{
        id: "fig-1",
        kind: "chart",
        figureNumber: 1,
        title: "Growth Curve",
        caption: "Observed trajectory.",
        fileName: "fig-1.svg",
        mimeType: "image/svg+xml",
        createdAt: stale15mIso,
      }],
      shareToken: "f".repeat(64),
      shareUrl: "https://meeker.example.run.app/r/" + "f".repeat(64),
      shareExpiresAt: new Date(nowMs + 86_400_000).toISOString(),
      videoStatus: "rendering",
      videoMode: "explainer",
      whitePaperVariantStatus: "writing",
      updatedAt: stale15mIso,
    });
    const projectedStub: WhitePaperReport = {
      ...fullBackedReport,
      abstract: "",
      markdown: "",
      sources: [],
      assets: [],
      keyMetrics: undefined,
      shareToken: undefined,
      shareUrl: undefined,
      shareExpiresAt: undefined,
    };
    const projectedGuardItem = makeItem("act_proj_guard", {
      whitePaperId: fullBackedReport.id,
      whitePaperStatus: "completed",
      videoStatus: "rendering",
      videoMode: "explainer",
      updatedAt: stale15mIso,
    });
    const spyPersistedReports: WhitePaperReport[] = [];
    const spyStore = {
      getWhitePaperReport: async (_uid: string, rid: string) =>
        rid === fullBackedReport.id ? fullBackedReport : null,
      upsertWhitePaperReport: async (r: WhitePaperReport) => {
        spyPersistedReports.push(r);
        return r;
      },
      updateActionItem: async (_uid: string, _id: string, patch: Partial<ActionItemRecord>) => ({
        ...projectedGuardItem,
        ...patch,
      }),
    } as unknown as DataStore;

    const projReap = await reapStaleStudioJobsForItems({
      store: spyStore,
      userId: "u_res",
      items: [projectedGuardItem],
      reports: [projectedStub],
      nowMs,
    });
    assert.equal(projReap.reapedCount, 2); // stale video (item+report) + stale whitepaper_variant (report-only loop)
    assert.equal(projReap.items[0].videoStatus, "failed");
    await new Promise(resolve => setTimeout(resolve, 20));
    assert.equal(spyPersistedReports.length, 1);
    const savedFull = spyPersistedReports[0];
    assert.equal(savedFull.status, "completed");
    assert.equal(savedFull.videoStatus, "failed");
    assert.equal(savedFull.videoError, STALE_JOB_REAP_MESSAGE);
    assert.equal(savedFull.whitePaperVariantStatus, "failed");
    assert.equal(savedFull.whitePaperVariantError, STALE_JOB_REAP_MESSAGE);
    assert.equal(savedFull.markdown, fullBackedReport.markdown);
    assert.equal(savedFull.abstract, fullBackedReport.abstract);
    assert.deepEqual(savedFull.sources, fullBackedReport.sources);
    assert.deepEqual(savedFull.assets, fullBackedReport.assets);
    assert.deepEqual(savedFull.keyMetrics, fullBackedReport.keyMetrics);
    assert.equal(savedFull.shareUrl, fullBackedReport.shareUrl);
    assert.equal(savedFull.shareToken, fullBackedReport.shareToken);

    // Verify transactional updateWhitePaperReport preserves concurrent sibling studio completion during stale reap
    let txCalls = 0;
    let txBlindUpserts = 0;
    let latestPersisted: WhitePaperReport = makeReport("wp_tx_reap", {
      status: "completed",
      videoStatus: "rendering",
      googleSlidesStatus: "completed",
      googleSlidesUrl: "https://docs.google.com/presentation/d/fresh-sibling",
      updatedAt: stale15mIso,
    });
    const staleCallerSnapshot = makeReport("wp_tx_reap", {
      status: "completed",
      videoStatus: "rendering",
      googleSlidesStatus: "building", // stale caller view before sibling finished!
      updatedAt: stale15mIso,
    });
    const txStore = {
      getWhitePaperReport: async (_uid: string, rid: string) =>
        rid === "wp_tx_reap" ? latestPersisted : null,
      upsertWhitePaperReport: async (r: WhitePaperReport) => {
        txBlindUpserts++;
        latestPersisted = r;
        return r;
      },
      updateWhitePaperReport: async (
        _uid: string,
        rid: string,
        updater: (cur: WhitePaperReport) => WhitePaperReport,
      ) => {
        txCalls++;
        if (rid !== "wp_tx_reap") return null;
        latestPersisted = updater(latestPersisted);
        return latestPersisted;
      },
      updateActionItem: async () => null,
    } as unknown as DataStore;

    await reapStaleStudioReport({
      store: txStore,
      userId: "u_res",
      report: staleCallerSnapshot,
      nowMs,
    });
    await new Promise(resolve => setTimeout(resolve, 20));
    assert.equal(txCalls, 1, "reapStaleStudioReport must prefer transactional updateWhitePaperReport");
    assert.equal(txBlindUpserts, 0, "reapStaleStudioReport must not blind-upsert when updateWhitePaperReport exists");
    assert.equal(latestPersisted.videoStatus, "failed");
    assert.equal(latestPersisted.googleSlidesStatus, "completed");
    assert.equal(latestPersisted.googleSlidesUrl, "https://docs.google.com/presentation/d/fresh-sibling");

    // Verify user-initiated cancelActiveStudioJob aborts signal, persists transactional cancellation,
    // preserves completed sibling studio, and refuses to cancel an already-completed studio.
    let cancelReport: WhitePaperReport = makeReport("wp_cancel_1", {
      status: "completed",
      videoStatus: "rendering",
      studyDeckStatus: "completed",
      updatedAt: nowIso,
    });
    const cancelJob = registerStudioJob({
      kind: "video",
      userId: "u_cancel",
      reportId: "wp_cancel_1",
      actionItemId: "act_cancel_1",
    });
    assert.equal(cancelJob.signal.aborted, false);
    const cancelStore = {
      getWhitePaperReport: async (_uid: string, rid: string) => (rid === "wp_cancel_1" ? cancelReport : null),
      updateWhitePaperReport: async (
        _uid: string,
        rid: string,
        updater: (cur: WhitePaperReport) => WhitePaperReport,
      ) => {
        if (rid !== "wp_cancel_1") return null;
        cancelReport = updater(cancelReport);
        return cancelReport;
      },
      updateActionItem: async () => null,
    } as unknown as DataStore;
    const cancelRes = await cancelActiveStudioJob({
      store: cancelStore,
      userId: "u_cancel",
      reportId: "wp_cancel_1",
      kind: "video",
    });
    assert.equal(cancelRes.cancelled, true);
    assert.equal(cancelRes.abortedLocally, true);
    assert.equal(cancelJob.signal.aborted, true);
    assert.equal(cancelReport.videoStatus, "failed");
    assert.equal(cancelReport.videoStage, "Cancelled");
    assert.equal(cancelReport.videoError, USER_CANCEL_MESSAGE);
    assert.equal(cancelReport.studyDeckStatus, "completed");

    // Refuses to cancel already-completed study_deck
    const noOpCancel = await cancelActiveStudioJob({
      store: cancelStore,
      userId: "u_cancel",
      reportId: "wp_cancel_1",
      kind: "study_deck",
    });
    assert.equal(noOpCancel.cancelled, false);
    assert.equal(cancelReport.studyDeckStatus, "completed");

    activeLocalReg.finish();
    assert.equal(activeStudioJobSummary().total, 0);
    console.log("resilience self-check ✓");
  })().catch(err => {
    console.error(err);
    process.exit(1);
  });
}
