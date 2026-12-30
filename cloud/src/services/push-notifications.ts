// Proactive Morning Briefing & Smart Remote Push Engine (Native Apple APNs HTTP/2 + Firebase Admin FCM).
// Zero external dependencies beyond Node 22 built-ins (`node:http2`, `node:crypto`) and existing `firebase-admin`.
import assert from "node:assert/strict";
import crypto from "node:crypto";
import http2 from "node:http2";
import { fileURLToPath } from "node:url";
import admin from "firebase-admin";
import type { ActionItemRecord, DevicePushRegistration, WhitePaperReport } from "../types";
import type { DataStore } from "./firebase";
import { localGreetingForTimeZone, rankPriorityTasks } from "../utils/server-utils";

export interface PushNotificationPayload {
  title: string;
  subtitle?: string;
  body: string;
  deepLink: string;
  threadId?: string;
  category?: string;
  interruptionLevel?: "passive" | "active" | "time-sensitive";
  badge?: number;
}

export interface PushDeliveryResult {
  delivered: boolean;
  provider: "apns" | "fcm" | "none";
  statusCode?: number;
  error?: string;
}

// ---- 1. Native Apple APNs HTTP/2 ES256 Provider (Zero Dependencies) --------

let cachedApnsJwt: { token: string; issuedAtSec: number } | null = null;

function base64UrlEncode(input: Buffer | string): string {
  const buf = Buffer.isBuffer(input) ? input : Buffer.from(input, "utf8");
  return buf.toString("base64").replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/g, "");
}

function getApnsConfig(): { keyId: string; teamId: string; bundleId: string; privateKeyPem: string } | null {
  const keyId = (process.env.APNS_KEY_ID || "").trim();
  const teamId = (process.env.APNS_TEAM_ID || "").trim();
  const rawKey = (process.env.APNS_PRIVATE_KEY || "").trim();
  const bundleId = (process.env.APNS_BUNDLE_ID || "com.meeker.app").trim();
  if (!keyId || !teamId || !rawKey) return null;
  const privateKeyPem = rawKey.includes("-----BEGIN")
    ? rawKey.replace(/\\n/g, "\n")
    : Buffer.from(rawKey, "base64").toString("utf8");
  return { keyId, teamId, bundleId, privateKeyPem };
}

export function isApnsConfigured(): boolean {
  return getApnsConfig() !== null;
}

export function buildApnsJwt(keyId: string, teamId: string, privateKeyPem: string, nowSec = Math.floor(Date.now() / 1000)): string {
  const header = base64UrlEncode(JSON.stringify({ alg: "ES256", kid: keyId }));
  const claims = base64UrlEncode(JSON.stringify({ iss: teamId, iat: nowSec }));
  const signingInput = `${header}.${claims}`;
  const sig = crypto.sign("sha256", Buffer.from(signingInput), {
    key: privateKeyPem,
    dsaEncoding: "ieee-p1363",
  });
  return `${signingInput}.${base64UrlEncode(sig)}`;
}

// Pool persistent HTTP/2 sessions per APNs environment (Apple flags per-push connect/close as DoS).
const apnsSessions = new Map<"sandbox" | "production", http2.ClientHttp2Session>();

// Single session-level fault fan-out registry avoids per-request EventEmitter listener churn and
// prevents Node MaxListenersExceededWarning when >10 pushes multiplex on one HTTP/2 session.
type SessionFaultHandler = (err: Error) => void;
const apnsSessionFaultHandlers = new WeakMap<object, Set<SessionFaultHandler>>();

export function registerSessionFaultHandler(session: object, handler: SessionFaultHandler): () => void {
  let set = apnsSessionFaultHandlers.get(session);
  if (!set) {
    set = new Set();
    apnsSessionFaultHandlers.set(session, set);
  }
  set.add(handler);
  return () => {
    set?.delete(handler);
  };
}

export function dispatchSessionFault(session: object, err: Error): void {
  const set = apnsSessionFaultHandlers.get(session);
  if (!set || set.size === 0) return;
  const snapshot = [...set];
  set.clear();
  for (const fn of snapshot) {
    try { fn(err); } catch {}
  }
}

export function getSessionFaultHandlerCount(session: object): number {
  return apnsSessionFaultHandlers.get(session)?.size ?? 0;
}

function getOrCreateApnsSession(environment: "sandbox" | "production"): http2.ClientHttp2Session {
  const existing = apnsSessions.get(environment);
  if (existing && !existing.closed && !existing.destroyed) {
    return existing;
  }
  const host = environment === "sandbox"
    ? "https://api.sandbox.push.apple.com"
    : "https://api.push.apple.com";
  const client = http2.connect(host);
  const drop = () => {
    if (apnsSessions.get(environment) === client) {
      apnsSessions.delete(environment);
    }
  };
  client.on("close", () => {
    drop();
    dispatchSessionFault(client, new Error("APNs HTTP/2 session closed"));
  });
  client.on("goaway", () => {
    drop();
    dispatchSessionFault(client, new Error("APNs HTTP/2 session received GOAWAY"));
    try { client.close(); } catch {}
  });
  client.on("error", (err: Error) => {
    drop();
    dispatchSessionFault(client, err instanceof Error ? err : new Error(String(err)));
    try { client.destroy(); } catch {}
  });
  // Never prevent Node from exiting cleanly during shutdown or self-checks.
  client.unref();
  apnsSessions.set(environment, client);
  return client;
}

async function sendApnsPush(
  apnsToken: string,
  environment: "sandbox" | "production",
  payload: PushNotificationPayload,
): Promise<PushDeliveryResult> {
  const cfg = getApnsConfig();
  if (!cfg) {
    return { delivered: false, provider: "none", error: "APNs provider credentials not configured on Cloud Run" };
  }
  const cleanToken = apnsToken.replace(/[^a-fA-F0-9]/g, "");
  if (cleanToken.length < 32) {
    return { delivered: false, provider: "apns", statusCode: 400, error: "Invalid APNs device token" };
  }

  const nowSec = Math.floor(Date.now() / 1000);
  if (!cachedApnsJwt || nowSec - cachedApnsJwt.issuedAtSec > 45 * 60) {
    cachedApnsJwt = {
      token: buildApnsJwt(cfg.keyId, cfg.teamId, cfg.privateKeyPem, nowSec),
      issuedAtSec: nowSec,
    };
  }

  const bodyJson = JSON.stringify({
    aps: {
      alert: {
        title: payload.title.slice(0, 120),
        ...(payload.subtitle ? { subtitle: payload.subtitle.slice(0, 120) } : {}),
        body: payload.body.slice(0, 260),
      },
      sound: "default",
      ...(payload.threadId ? { "thread-id": payload.threadId } : {}),
      ...(payload.category ? { category: payload.category } : {}),
      ...(payload.badge !== undefined ? { badge: payload.badge } : {}),
      "interruption-level": payload.interruptionLevel || "active",
    },
    deepLink: payload.deepLink,
  });

  return await new Promise<PushDeliveryResult>(resolve => {
    const client = getOrCreateApnsSession(environment);
    let settled = false;
    let req: http2.ClientHttp2Stream | null = null;
    let unregisterFault = () => {};
    const finish = (res: PushDeliveryResult) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      unregisterFault();
      resolve(res);
    };

    const timer = setTimeout(() => {
      try { req?.close(http2.constants.NGHTTP2_CANCEL); } catch {}
      finish({ delivered: false, provider: "apns", error: "APNs request timed out" });
    }, 10_000);
    timer.unref?.();

    unregisterFault = registerSessionFaultHandler(client, (err: Error) => {
      finish({ delivered: false, provider: "apns", error: err.message });
    });

    try {
      req = client.request({
        ":method": "POST",
        ":path": `/3/device/${cleanToken}`,
        authorization: `bearer ${cachedApnsJwt!.token}`,
        "apns-topic": cfg.bundleId,
        "apns-push-type": "alert",
        "apns-priority": "10",
        "content-type": "application/json",
      });
    } catch (err: any) {
      if (apnsSessions.get(environment) === client) apnsSessions.delete(environment);
      finish({ delivered: false, provider: "apns", error: String(err?.message || err) });
      return;
    }

    let statusCode = 0;
    const chunks: Buffer[] = [];
    req.on("response", headers => {
      statusCode = Number(headers[":status"] || 0);
    });
    req.on("data", c => chunks.push(Buffer.isBuffer(c) ? c : Buffer.from(c)));
    req.on("end", () => {
      if (statusCode >= 200 && statusCode < 300) {
        finish({ delivered: true, provider: "apns", statusCode });
      } else {
        const errBody = Buffer.concat(chunks).toString("utf8").slice(0, 200);
        finish({ delivered: false, provider: "apns", statusCode, error: errBody || `HTTP ${statusCode}` });
      }
    });
    req.on("error", err => {
      finish({ delivered: false, provider: "apns", error: err.message });
    });
    req.end(bodyJson);
  });
}

async function sendFcmPush(fcmToken: string, payload: PushNotificationPayload): Promise<PushDeliveryResult> {
  if (!admin.apps.length) {
    return { delivered: false, provider: "none", error: "Firebase Admin SDK not initialized" };
  }
  try {
    await admin.messaging().send({
      token: fcmToken,
      notification: {
        title: payload.title.slice(0, 120),
        body: payload.body.slice(0, 260),
      },
      data: {
        deepLink: payload.deepLink,
        threadId: payload.threadId || "meeker-briefing",
      },
      apns: {
        payload: {
          aps: {
            sound: "default",
            threadId: payload.threadId || "meeker-briefing",
            category: payload.category || "MEEKER_BRIEFING",
          },
        },
      },
    });
    return { delivered: true, provider: "fcm", statusCode: 200 };
  } catch (err: any) {
    return { delivered: false, provider: "fcm", error: String(err?.message || err).slice(0, 200) };
  }
}

export function shouldRetryOppositeApnsEnv(res: PushDeliveryResult): boolean {
  if (res.delivered || res.provider !== "apns" || res.statusCode !== 400) return false;
  return /BadDeviceToken|DeviceTokenNotForTopic/i.test(res.error || "");
}

export async function sendPushToDevice(
  device: DevicePushRegistration,
  payload: PushNotificationPayload,
): Promise<PushDeliveryResult & { resolvedEnvironment?: "sandbox" | "production" }> {
  if (device.fcmToken) {
    const fcmRes = await sendFcmPush(device.fcmToken, payload);
    if (fcmRes.delivered) return fcmRes;
  }
  if (device.apnsToken) {
    const primaryEnv: "sandbox" | "production" = device.environment === "sandbox" ? "sandbox" : "production";
    const first = await sendApnsPush(device.apnsToken, primaryEnv, payload);
    if (first.delivered || !shouldRetryOppositeApnsEnv(first)) {
      return first;
    }
    const altEnv: "sandbox" | "production" = primaryEnv === "sandbox" ? "production" : "sandbox";
    const retry = await sendApnsPush(device.apnsToken, altEnv, payload);
    if (retry.delivered) {
      return { ...retry, resolvedEnvironment: altEnv };
    }
    if (!shouldMarkBriefingDispatched(retry)) {
      return retry;
    }
    return first;
  }
  return { delivered: false, provider: "none", error: "No APNs or FCM device token registered" };
}

export async function notifyUserJobCompletePush(
  store: DataStore,
  userId: string,
  payload: PushNotificationPayload,
): Promise<number> {
  try {
    const devices = await store.listDevicePushRegistrations(userId);
    if (!devices.length) return 0;
    const results = await Promise.all(
      devices.map(async d => {
        const res = await sendPushToDevice(d, payload).catch((): PushDeliveryResult & { resolvedEnvironment?: "sandbox" | "production" } => ({
          delivered: false,
          provider: "none",
        }));
        if (res.delivered && res.resolvedEnvironment && res.resolvedEnvironment !== d.environment) {
          await store.upsertDevicePushRegistration({
            ...d,
            environment: res.resolvedEnvironment,
            updatedAt: new Date().toISOString(),
          }).catch(() => {});
        }
        return res;
      }),
    );
    return results.filter(r => r.delivered).length;
  } catch {
    return 0;
  }
}

// ---- 2. Timezone-Aware Proactive Morning Briefing Scheduler ----------------

export function getLocalClockParts(date: Date, timeZone: string): { ymd: string; hour: number; minute: number } {
  const tz = timeZone || "UTC";
  try {
    const parts = new Intl.DateTimeFormat("en-US", {
      timeZone: tz,
      year: "numeric",
      month: "2-digit",
      day: "2-digit",
      hour: "2-digit",
      minute: "2-digit",
      hourCycle: "h23",
    }).formatToParts(date);
    const val = (type: string) => parts.find(p => p.type === type)?.value || "00";
    const rawHour = Number(val("hour"));
    return {
      ymd: `${val("year")}-${val("month")}-${val("day")}`,
      hour: rawHour === 24 ? 0 : rawHour,
      minute: Number(val("minute")),
    };
  } catch {
    return {
      ymd: date.toISOString().slice(0, 10),
      hour: date.getUTCHours(),
      minute: date.getUTCMinutes(),
    };
  }
}

export function isDeviceDueForMorningBriefing(
  device: DevicePushRegistration,
  now: Date,
  windowMinutes = 15,
): { due: boolean; localYmd: string } {
  const local = getLocalClockParts(now, device.timeZone);
  if (!device.morningBriefingEnabled) return { due: false, localYmd: local.ymd };
  if (device.lastBriefingDateYmd === local.ymd) return { due: false, localYmd: local.ymd };

  const targetMin = Math.max(0, Math.min(23, device.morningBriefingHour)) * 60 + Math.max(0, Math.min(59, device.morningBriefingMinute));
  const currentMin = local.hour * 60 + local.minute;
  const delta = currentMin - targetMin;
  return {
    due: delta >= 0 && delta < windowMinutes,
    localYmd: local.ymd,
  };
}

/**
 * Resolve the local calendar date (`YYYY-MM-DD`) of a stored date/timestamp string in `timeZone`.
 * - Explicit offset / UTC timestamps (e.g. `2026-12-15T01:30:00Z`) are converted into `timeZone`
 *   so evening or early-morning items are never misclassified across local midnight.
 * - Floating local timestamps (`2026-12-14T10:00:00`) and plain calendar dates (`2026-12-14`)
 *   preserve their literal calendar date.
 */
export function localYmdForDateValue(value: string | undefined, timeZone: string): string | null {
  const trimmed = String(value || "").trim();
  if (!trimmed) return null;
  const dateOnlyMatch = trimmed.match(/^(\d{4}-\d{2}-\d{2})$/);
  if (dateOnlyMatch) return dateOnlyMatch[1];
  if (/(?:Z|[+-]\d{2}:?\d{2})$/i.test(trimmed)) {
    const parsed = new Date(trimmed);
    if (Number.isNaN(parsed.getTime())) return null;
    return getLocalClockParts(parsed, timeZone).ymd;
  }
  const floatingMatch = trimmed.match(/^(\d{4}-\d{2}-\d{2})T\d{2}:\d{2}/);
  return floatingMatch ? floatingMatch[1] : null;
}

/**
 * Mark a device's briefing as evaluated for today when delivered, when no push provider/token is
 * configured, or when APNs/FCM returned a permanent 4xx rejection. Leave transient 5xx/network
 * faults unmarked so Cloud Scheduler can retry cleanly within the 15-minute window.
 */
export function shouldMarkBriefingDispatched(res: PushDeliveryResult): boolean {
  if (res.delivered) return true;
  if (res.provider === "none") return true;
  if (res.statusCode !== undefined && res.statusCode >= 400 && res.statusCode < 500 && res.statusCode !== 429) return true;
  return false;
}

export interface DueStudyDeckNudgeSummary {
  totalDueCount: number;
  deckCount: number;
  topLabel?: string;
  topDueCount?: number;
  estimatedMinutes?: number;
}

function cleanNudgeLabel(raw?: string | null): string | undefined {
  const cleaned = String(raw || "").replace(/\s+/g, " ").trim();
  if (!cleaned) return undefined;
  return cleaned.length > 36 ? `${cleaned.slice(0, 35).trimEnd()}…` : cleaned;
}

export function estimateStudyDrillMinutes(dueCount: number): number {
  const count = Math.max(0, Math.floor(dueCount));
  if (count === 0) return 0;
  return Math.max(1, Math.min(30, Math.ceil(count / 3)));
}

export function computeDueStudyDeckSummary(opts: {
  items?: ActionItemRecord[];
  reports?: WhitePaperReport[];
  summary?: DueStudyDeckNudgeSummary | null;
}): DueStudyDeckNudgeSummary | null {
  if (opts.summary && Number.isFinite(opts.summary.totalDueCount) && opts.summary.totalDueCount > 0) {
    const totalDueCount = Math.floor(opts.summary.totalDueCount);
    const deckCount = Math.max(1, Math.floor(opts.summary.deckCount || 1));
    const topLabel = cleanNudgeLabel(opts.summary.topLabel);
    const topDueCount = opts.summary.topDueCount && opts.summary.topDueCount > 0
      ? Math.floor(opts.summary.topDueCount)
      : totalDueCount;
    const estimatedMinutes = opts.summary.estimatedMinutes && opts.summary.estimatedMinutes > 0
      ? Math.max(1, Math.min(30, Math.round(opts.summary.estimatedMinutes)))
      : estimateStudyDrillMinutes(totalDueCount);
    return { totalDueCount, deckCount, ...(topLabel ? { topLabel } : {}), topDueCount, estimatedMinutes };
  }

  const activeItems = (opts.items || []).filter(i => i.status !== "dismissed" && i.status !== "undone");
  const itemById = new Map<string, ActionItemRecord>();
  const itemByReportId = new Map<string, ActionItemRecord>();
  for (const item of activeItems) {
    itemById.set(item.id, item);
    if (item.whitePaperId) itemByReportId.set(item.whitePaperId, item);
  }

  const entries: Array<{ label?: string; dueCount: number }> = [];
  const countedActionIds = new Set<string>();
  const countedReportIds = new Set<string>();

  for (const report of opts.reports || []) {
    if (!report || !report.id || countedReportIds.has(report.id)) continue;
    let dueCount = 0;
    if (typeof report.studyDeckDueCount === "number" && Number.isFinite(report.studyDeckDueCount) && report.studyDeckDueCount > 0) {
      dueCount = Math.floor(report.studyDeckDueCount);
    } else if (Array.isArray(report.studyDeckVariants) && report.studyDeckVariants.length > 0) {
      dueCount = report.studyDeckVariants.reduce((sum, v) => sum + Math.max(0, Math.floor(Number(v?.dueCount) || 0)), 0);
    }
    if (dueCount <= 0) continue;

    countedReportIds.add(report.id);
    const linkedItem = (report.actionItemId ? itemById.get(report.actionItemId) : undefined) || itemByReportId.get(report.id);
    if (linkedItem) countedActionIds.add(linkedItem.id);
    if (report.actionItemId) countedActionIds.add(report.actionItemId);

    const label = cleanNudgeLabel(
      linkedItem?.collectionName
      || report.studyDeckTitle
      || linkedItem?.title
      || report.title,
    );
    entries.push({ label, dueCount });
  }

  for (const item of activeItems) {
    if (item.kind !== "searchQuery") continue;
    if (countedActionIds.has(item.id)) continue;
    if (item.whitePaperId && countedReportIds.has(item.whitePaperId)) continue;
    const dueCount = typeof item.studyDeckDueCount === "number" && Number.isFinite(item.studyDeckDueCount)
      ? Math.floor(item.studyDeckDueCount)
      : 0;
    if (dueCount <= 0) continue;
    countedActionIds.add(item.id);
    if (item.whitePaperId) countedReportIds.add(item.whitePaperId);
    entries.push({
      label: cleanNudgeLabel(item.collectionName || item.title),
      dueCount,
    });
  }

  if (entries.length === 0) return null;
  entries.sort((a, b) => b.dueCount - a.dueCount);
  const totalDueCount = entries.reduce((sum, e) => sum + e.dueCount, 0);
  const top = entries[0];
  return {
    totalDueCount,
    deckCount: entries.length,
    ...(top.label ? { topLabel: top.label } : {}),
    topDueCount: top.dueCount,
    estimatedMinutes: estimateStudyDrillMinutes(totalDueCount),
  };
}

export function formatDueStudyDeckNudge(summary: DueStudyDeckNudgeSummary): string {
  const total = Math.max(1, Math.floor(summary.totalDueCount));
  const mins = summary.estimatedMinutes && summary.estimatedMinutes > 0
    ? Math.max(1, Math.min(30, Math.round(summary.estimatedMinutes)))
    : estimateStudyDrillMinutes(total);
  const cardWord = total === 1 ? "flashcard" : "flashcards";
  const label = cleanNudgeLabel(summary.topLabel);
  if (label && summary.deckCount <= 1) {
    return `${total} ${label} ${cardWord} due (${mins}-min drill)`;
  }
  if (label && summary.deckCount > 1) {
    return `${total} ${cardWord} due (${label} + ${summary.deckCount - 1} more · ${mins}-min drill)`;
  }
  return `${total} ${cardWord} due (${mins}-min drill)`;
}

function normalizeLazyDueSummary(raw: unknown): DueStudyDeckNudgeSummary | null {
  if (!raw || typeof raw !== "object") return null;
  const obj = raw as Record<string, any>;
  const decks = Array.isArray(obj.topDecks)
    ? obj.topDecks
    : Array.isArray(obj.decks)
      ? obj.decks
      : [];
  const dueDecks = decks
    .filter((d: any) => (Number(d?.dueCount) || 0) > 0)
    .sort((a: any, b: any) => (Number(b?.dueCount) || 0) - (Number(a?.dueCount) || 0));
  const rawTotal = Number(obj.totalDueCards ?? obj.totalDueCount ?? obj.totalDue ?? obj.dueCount ?? 0);
  const totalDueCount = Number.isFinite(rawTotal) && rawTotal > 0
    ? Math.floor(rawTotal)
    : dueDecks.reduce((sum: number, d: any) => sum + Math.max(0, Math.floor(Number(d?.dueCount) || 0)), 0);
  if (totalDueCount <= 0) return null;

  const topDeck = (obj.topDeck && typeof obj.topDeck === "object" ? obj.topDeck : dueDecks[0] || decks[0]) as Record<string, any> | undefined;
  const topLabel = cleanNudgeLabel(
    obj.topLabel
    ?? obj.topCourse
    ?? topDeck?.collectionName
    ?? topDeck?.courseName
    ?? topDeck?.label
    ?? topDeck?.title,
  );
  const topDueCount = Number(obj.topDueCount ?? topDeck?.dueCount ?? totalDueCount);
  const deckCount = Math.max(
    1,
    Math.floor(Number(dueDecks.length > 0 ? dueDecks.length : (obj.dueDeckCount ?? obj.deckCount ?? obj.totalDecks ?? 1)) || 1),
  );
  const rawMins = Number(obj.estimatedMinutes ?? obj.estimatedDrillMinutes ?? 0);
  return {
    totalDueCount,
    deckCount,
    ...(topLabel ? { topLabel } : {}),
    topDueCount: Number.isFinite(topDueCount) && topDueCount > 0 ? Math.floor(topDueCount) : totalDueCount,
    estimatedMinutes: Number.isFinite(rawMins) && rawMins > 0 ? Math.max(1, Math.min(30, Math.round(rawMins))) : estimateStudyDrillMinutes(totalDueCount),
  };
}

async function loadDueStudyDecksForUser(
  store: DataStore,
  userId: string,
  items: ActionItemRecord[],
): Promise<{ reports: WhitePaperReport[]; summary: DueStudyDeckNudgeSummary | null }> {
  let lazySummary: DueStudyDeckNudgeSummary | null = null;
  if (typeof (store as any).listWhitePaperReports === "function") {
    try {
      const modPath = "./study-deck-studio";
      const mod = (await import(modPath)) as {
        collectDueStudyDecksSummary?: (params: { store: DataStore; userId: string }) => Promise<unknown>;
      };
      if (typeof mod.collectDueStudyDecksSummary === "function") {
        const raw = await mod.collectDueStudyDecksSummary({ store, userId });
        lazySummary = normalizeLazyDueSummary(raw);
      }
    } catch {
      // Study Deck Studio may not be mounted in lightweight test harnesses; fall back cleanly to report/item counts.
    }
  }

  if (lazySummary) {
    return { reports: [], summary: lazySummary };
  }

  const reports = typeof (store as any).listWhitePaperReportArtifactSummaries === "function"
    ? await store.listWhitePaperReportArtifactSummaries(userId, 50).catch(() => [])
    : [];
  const summary = computeDueStudyDeckSummary({ items, reports });
  return { reports, summary };
}

export function composeMorningBriefingPush(opts: {
  items: ActionItemRecord[];
  reports?: WhitePaperReport[];
  dueStudyDecks?: DueStudyDeckNudgeSummary | null;
  timeZone: string;
  now?: Date;
}): PushNotificationPayload {
  const now = opts.now || new Date();
  const local = getLocalClockParts(now, opts.timeZone);
  const todayYmd = local.ymd;
  const greeting = localGreetingForTimeZone(now, opts.timeZone);

  const active = opts.items.filter(i => i.status !== "dismissed" && i.status !== "undone");
  const openTasks = rankPriorityTasks(active.filter(i => i.kind === "task" && i.status !== "completed"));
  const overdue = openTasks.filter(t => {
    const dueYmd = localYmdForDateValue(t.dueDate, opts.timeZone);
    return Boolean(dueYmd && dueYmd < todayYmd);
  });
  const dueToday = openTasks.filter(t => {
    const dueYmd = localYmdForDateValue(t.dueDate, opts.timeZone);
    return dueYmd === todayYmd;
  });
  const todayEvents = active
    .filter(i => i.kind === "calendarEvent" && localYmdForDateValue(i.start, opts.timeZone) === todayYmd)
    .sort((a, b) => (a.start || "").localeCompare(b.start || ""));
  const conflicts = todayEvents.filter(e => Boolean(e.conflictWarning));

  // Pillar 4: Upcoming exam / milestone countdowns from Projects & Courses
  const upcomingStudyMilestones = active
    .filter(i => i.kind === "searchQuery" && Boolean(i.targetDate))
    .map(i => {
      const targetYmd = localYmdForDateValue(i.targetDate, opts.timeZone);
      if (!targetYmd) return null;
      const startMs = Date.parse(`${todayYmd}T00:00:00Z`);
      const targetMs = Date.parse(`${targetYmd}T00:00:00Z`);
      if (!Number.isFinite(startMs) || !Number.isFinite(targetMs)) return null;
      const daysUntil = Math.round((targetMs - startMs) / 86_400_000);
      if (daysUntil < 0 || daysUntil > 14) return null;
      return {
        label: i.collectionName?.trim() || i.title.slice(0, 40),
        milestone: i.targetDateLabel?.trim() || "Target",
        daysUntil,
      };
    })
    .filter((m): m is { label: string; milestone: string; daysUntil: number } => Boolean(m))
    .sort((a, b) => a.daysUntil - b.daysUntil);

  const bits: string[] = [];
  if (conflicts.length > 0) {
    bits.push(`${conflicts.length} schedule conflict${conflicts.length === 1 ? "" : "s"}`);
  }
  if (overdue.length > 0) {
    bits.push(`${overdue.length} overdue`);
  }
  if (todayEvents.length > 0) {
    bits.push(`${todayEvents.length} event${todayEvents.length === 1 ? "" : "s"} today`);
  }
  if (dueToday.length > 0) {
    bits.push(`${dueToday.length} due today`);
  }
  if (upcomingStudyMilestones.length > 0) {
    const next = upcomingStudyMilestones[0];
    const when = next.daysUntil === 0 ? "today" : next.daysUntil === 1 ? "tomorrow" : `in ${next.daysUntil}d`;
    bits.push(`${next.label} ${next.milestone} ${when}`);
  }
  const dueDeckSummary = computeDueStudyDeckSummary({
    items: active,
    reports: opts.reports,
    summary: opts.dueStudyDecks,
  });
  if (dueDeckSummary && dueDeckSummary.totalDueCount > 0) {
    bits.push(formatDueStudyDeckNudge(dueDeckSummary));
  }

  const topTitle = openTasks[0]?.title || todayEvents[0]?.title;
  const summaryLine = bits.length > 0 ? bits.join(" · ") : "Clear schedule ahead";
  const body = topTitle
    ? `${summaryLine}. Top priority: ${topTitle.slice(0, 88)}.`
    : dueDeckSummary && dueDeckSummary.totalDueCount > 0
      ? `${summaryLine}. Tap to start your study sprint.`
      : `${summaryLine}. Tap to capture your focus for today.`;

  return {
    title: `${greeting} — Meeker Briefing`,
    subtitle: overdue.length > 0 || conflicts.length > 0 ? "Needs attention today" : undefined,
    body,
    deepLink: "meeker://today",
    threadId: "meeker-morning-briefing",
    category: "MEEKER_BRIEFING",
    interruptionLevel: conflicts.length > 0 ? "time-sensitive" : "active",
    badge: overdue.length + active.filter(i => i.status === "pending").length,
  };
}

export async function dispatchProactiveMorningBriefings(
  store: DataStore,
  now = new Date(),
  sendPush: typeof sendPushToDevice = sendPushToDevice,
): Promise<{ checked: number; due: number; delivered: number; skippedNoToken: number }> {
  const devices = await store.listEnabledBriefingDevices();
  let dueCount = 0;
  let deliveredCount = 0;
  let skippedNoToken = 0;

  // Group due devices by userId so we only fetch each user's action items once
  const dueByUser = new Map<string, Array<{ device: DevicePushRegistration; localYmd: string }>>();
  for (const device of devices) {
    const check = isDeviceDueForMorningBriefing(device, now, 15);
    if (!check.due) continue;
    dueCount++;
    const list = dueByUser.get(device.userId) || [];
    list.push({ device, localYmd: check.localYmd });
    dueByUser.set(device.userId, list);
  }

  for (const [userId, entries] of dueByUser.entries()) {
    const items = await store.listActionItems(userId).catch(() => []);
    const { reports, summary: dueStudyDecks } = await loadDueStudyDecksForUser(store, userId, items);
    for (const { device, localYmd } of entries) {
      const payload = composeMorningBriefingPush({
        items,
        reports,
        dueStudyDecks,
        timeZone: device.timeZone,
        now,
      });
      const res = await sendPush(device, payload);
      if (res.delivered && res.resolvedEnvironment && res.resolvedEnvironment !== device.environment) {
        await store.upsertDevicePushRegistration({
          ...device,
          environment: res.resolvedEnvironment,
          updatedAt: new Date().toISOString(),
        }).catch(() => {});
      }
      // Mark sent once delivered, unconfigured, or permanently rejected (4xx) so transient 5xx/timeouts can retry.
      if (shouldMarkBriefingDispatched(res)) {
        await store.markDeviceBriefingSent(userId, device.deviceId, localYmd);
      }
      if (res.delivered) {
        deliveredCount++;
      } else if (res.provider === "none") {
        skippedNoToken++;
      }
    }
  }

  return {
    checked: devices.length,
    due: dueCount,
    delivered: deliveredCount,
    skippedNoToken,
  };
}

if (import.meta.url && process.argv[1] === fileURLToPath(import.meta.url)) {
  // 1. Verify ES256 APNs JWT signing with an ephemeral P-256 key
  const { privateKey, publicKey } = crypto.generateKeyPairSync("ec", { namedCurve: "prime256v1" });
  const pem = privateKey.export({ type: "pkcs8", format: "pem" }).toString();
  const jwt = buildApnsJwt("KEY1234567", "TEAM123456", pem, 1_797_200_000);
  const parts = jwt.split(".");
  assert.equal(parts.length, 3);
  const hdr = JSON.parse(Buffer.from(parts[0], "base64url").toString("utf8"));
  assert.equal(hdr.alg, "ES256");
  assert.equal(hdr.kid, "KEY1234567");
  const verified = crypto.verify(
    "sha256",
    Buffer.from(`${parts[0]}.${parts[1]}`),
    { key: publicKey, dsaEncoding: "ieee-p1363" },
    Buffer.from(parts[2], "base64url"),
  );
  assert.equal(verified, true);

  // 2. Verify timezone-aware due-window calculation & idempotency guard
  const refDate = new Date("2026-12-14T15:35:00Z"); // 07:35 PST (America/Los_Angeles)
  const dev: DevicePushRegistration = {
    deviceId: "d1",
    userId: "u1",
    platform: "ios",
    environment: "production",
    timeZone: "America/Los_Angeles",
    morningBriefingEnabled: true,
    morningBriefingHour: 7,
    morningBriefingMinute: 30,
    updatedAt: refDate.toISOString(),
  };
  assert.deepEqual(isDeviceDueForMorningBriefing(dev, refDate, 15), { due: true, localYmd: "2026-12-14" });
  assert.deepEqual(
    isDeviceDueForMorningBriefing({ ...dev, lastBriefingDateYmd: "2026-12-14" }, refDate, 15),
    { due: false, localYmd: "2026-12-14" },
  );
  assert.deepEqual(
    isDeviceDueForMorningBriefing({ ...dev, morningBriefingHour: 9 }, refDate, 15),
    { due: false, localYmd: "2026-12-14" },
  );

  // 3. Verify Morning Briefing payload composition
  const payload = composeMorningBriefingPush({
    timeZone: "America/Los_Angeles",
    now: refDate,
    items: [
      {
        id: "t1",
        userId: "u1",
        sessionId: "s1",
        kind: "task",
        title: "Ship v2.0.0 TestFlight build",
        notes: "",
        status: "created",
        dueDate: "2026-12-12",
        priority: "urgent",
        uncertain: false,
        explicitCommand: true,
        createdAt: refDate.toISOString(),
        updatedAt: refDate.toISOString(),
      },
      {
        id: "e1",
        userId: "u1",
        sessionId: "s1",
        kind: "calendarEvent",
        title: "Architecture Review",
        notes: "",
        status: "scheduled",
        start: "2026-12-14T10:00:00",
        conflictWarning: "Overlaps with Standup",
        uncertain: false,
        explicitCommand: true,
        createdAt: refDate.toISOString(),
        updatedAt: refDate.toISOString(),
      },
    ],
  });
  assert.ok(payload.title.includes("Good morning"));
  assert.ok(payload.body.includes("1 schedule conflict"));
  assert.ok(payload.body.includes("1 overdue"));
  assert.ok(payload.body.includes("Ship v2.0.0 TestFlight build"));
  assert.equal(payload.interruptionLevel, "time-sensitive");

  // 3b. Verify upcoming exam / study countdown in Morning Briefing push
  const examPayload = composeMorningBriefingPush({
    timeZone: "America/Los_Angeles",
    now: refDate, // 2026-12-14
    items: [
      {
        id: "proj_calc",
        userId: "u1",
        sessionId: "s1",
        kind: "searchQuery",
        title: "Calculus II Sample Final",
        notes: "",
        status: "completed",
        collectionName: "Math 22",
        targetDate: "2026-12-18",
        targetDateLabel: "Final Exam",
        uncertain: false,
        explicitCommand: true,
        createdAt: refDate.toISOString(),
        updatedAt: refDate.toISOString(),
      },
    ],
  });
  assert.ok(examPayload.body.includes("Math 22 Final Exam in 4d"), `Expected exam countdown in briefing, got: ${examPayload.body}`);

  // 3c. Verify due spaced-repetition flashcard deck nudges (from reports, items, deduped, and multi-deck rollup)
  const chemDeckItem: ActionItemRecord = {
    id: "proj_chem110",
    userId: "u1",
    sessionId: "s1",
    kind: "searchQuery",
    title: "Polyatomic Ions & Nomenclature",
    notes: "",
    status: "completed",
    collectionName: "CHEM 110",
    whitePaperId: "wp_chem110",
    studyDeckStatus: "completed",
    studyDeckDueCount: 14,
    uncertain: false,
    explicitCommand: true,
    createdAt: refDate.toISOString(),
    updatedAt: refDate.toISOString(),
  };
  const chemDeckReport: WhitePaperReport = {
    id: "wp_chem110",
    userId: "u1",
    actionItemId: "proj_chem110",
    query: "CHEM 110 Polyatomic Ions",
    title: "Polyatomic Ions & Nomenclature",
    abstract: "Chemistry study deck",
    markdown: "# CHEM 110",
    sources: [],
    assets: [],
    style: "academic",
    engine: "study-deck-standalone",
    status: "completed",
    stageLabel: "Complete",
    progressPercent: 100,
    wordCount: 40,
    estimatedReadMinutes: 1,
    studyDeckStatus: "completed",
    studyDeckTitle: "CHEM 110 Polyatomic Ions",
    studyDeckCardCount: 20,
    studyDeckDueCount: 14,
    createdAt: refDate.toISOString(),
    updatedAt: refDate.toISOString(),
  };
  const singleDeckPayload = composeMorningBriefingPush({
    timeZone: "America/Los_Angeles",
    now: refDate,
    items: [chemDeckItem],
    reports: [chemDeckReport],
  });
  assert.ok(
    singleDeckPayload.body.includes("14 CHEM 110 flashcards due (5-min drill)"),
    `Expected exact single-deck flashcard nudge (and no double-count), got: ${singleDeckPayload.body}`,
  );

  const multiDeckPayload = composeMorningBriefingPush({
    timeZone: "America/Los_Angeles",
    now: refDate,
    items: [
      chemDeckItem,
      {
        id: "proj_kines303",
        userId: "u1",
        sessionId: "s1",
        kind: "searchQuery",
        title: "AHA BLS CPR Ratios",
        notes: "",
        status: "completed",
        collectionName: "KINES 303",
        studyDeckStatus: "completed",
        studyDeckDueCount: 6,
        uncertain: false,
        explicitCommand: true,
        createdAt: refDate.toISOString(),
        updatedAt: refDate.toISOString(),
      },
    ],
    reports: [chemDeckReport],
  });
  assert.ok(
    multiDeckPayload.body.includes("20 flashcards due (CHEM 110 + 1 more · 7-min drill)"),
    `Expected multi-deck rollup flashcard nudge, got: ${multiDeckPayload.body}`,
  );
  assert.equal(
    shouldRetryOppositeApnsEnv({ delivered: false, provider: "apns", statusCode: 400, error: "{\"reason\":\"BadDeviceToken\"}" }),
    true,
  );
  assert.equal(
    shouldRetryOppositeApnsEnv({ delivered: false, provider: "apns", statusCode: 410, error: "{\"reason\":\"Unregistered\"}" }),
    false,
  );

  // 4. Verify local-TZ day boundary classification (UTC/offset converted, floating/date-only preserved, invalid rejected)
  assert.equal(localYmdForDateValue("2026-12-15T01:30:00Z", "America/Los_Angeles"), "2026-12-14");
  assert.equal(localYmdForDateValue("2026-12-15T01:30:00Z", "UTC"), "2026-12-15");
  assert.equal(localYmdForDateValue("2026-12-13T21:00:00Z", "Asia/Tokyo"), "2026-12-14");
  assert.equal(localYmdForDateValue("2026-12-14T10:00:00", "America/Los_Angeles"), "2026-12-14");
  assert.equal(localYmdForDateValue("2026-12-14", "America/Los_Angeles"), "2026-12-14");
  assert.equal(localYmdForDateValue("not-a-date", "America/Los_Angeles"), null);
  assert.equal(localYmdForDateValue(undefined, "America/Los_Angeles"), null);

  const tzPayload = composeMorningBriefingPush({
    timeZone: "America/Los_Angeles",
    now: refDate, // 2026-12-14 07:35 PST
    items: [
      {
        id: "e_utc_evening",
        userId: "u1",
        sessionId: "s1",
        kind: "calendarEvent",
        title: "Board Dinner",
        notes: "",
        status: "scheduled",
        start: "2026-12-15T02:00:00Z", // 2026-12-14 18:00 PST — must count as today!
        uncertain: false,
        explicitCommand: true,
        createdAt: refDate.toISOString(),
        updatedAt: refDate.toISOString(),
      },
    ],
  });
  assert.ok(tzPayload.body.includes("1 event today"), "UTC evening event must match local PST today");
  assert.ok(tzPayload.body.includes("Board Dinner"));

  // 5. Verify briefing dispatch retry semantics (transient 429/5xx/timeout retries, delivered/none/permanent 4xx marks sent)
  assert.equal(shouldMarkBriefingDispatched({ delivered: true, provider: "apns", statusCode: 200 }), true);
  assert.equal(shouldMarkBriefingDispatched({ delivered: false, provider: "none", error: "No token" }), true);
  assert.equal(shouldMarkBriefingDispatched({ delivered: false, provider: "apns", statusCode: 400, error: "Invalid APNs device token" }), true);
  assert.equal(shouldMarkBriefingDispatched({ delivered: false, provider: "apns", statusCode: 410, error: "Unregistered" }), true);
  assert.equal(shouldMarkBriefingDispatched({ delivered: false, provider: "apns", statusCode: 429, error: "TooManyRequests" }), false);
  assert.equal(shouldMarkBriefingDispatched({ delivered: false, provider: "apns", statusCode: 503, error: "ServiceUnavailable" }), false);
  assert.equal(shouldMarkBriefingDispatched({ delivered: false, provider: "apns", error: "APNs request timed out" }), false);

  // 6. Verify pooled HTTP/2 session fault fan-out supports >10 concurrent pushes without listener leaks
  const fakeSession = {};
  const seenErrors: string[] = [];
  const unsubs: Array<() => void> = [];
  for (let i = 0; i < 25; i++) {
    unsubs.push(registerSessionFaultHandler(fakeSession, err => seenErrors.push(`${i}:${err.message}`)));
  }
  assert.equal(getSessionFaultHandlerCount(fakeSession), 25);
  unsubs[0]();
  assert.equal(getSessionFaultHandlerCount(fakeSession), 24);
  dispatchSessionFault(fakeSession, new Error("goaway"));
  assert.equal(seenErrors.length, 24);
  assert.equal(getSessionFaultHandlerCount(fakeSession), 0);

  // 7. Verify dispatchProactiveMorningBriefings end-to-end: skips markSent on 503/429, marks on none/410, persists resolvedEnvironment
  (async () => {
    const marked: string[] = [];
    const envUpdates: Array<{ deviceId: string; environment: string }> = [];
    const dueDevices: DevicePushRegistration[] = [
      { ...dev, deviceId: "d_transient_503" },
      { ...dev, deviceId: "d_transient_429" },
      { ...dev, deviceId: "d_no_token" },
      { ...dev, deviceId: "d_perm_410" },
      { ...dev, deviceId: "d_env_flip", environment: "production" },
    ];
    const mockStore = {
      listEnabledBriefingDevices: async () => dueDevices,
      listActionItems: async () => [],
      markDeviceBriefingSent: async (_uid: string, deviceId: string, ymd: string) => {
        marked.push(`${deviceId}:${ymd}`);
      },
      upsertDevicePushRegistration: async (reg: DevicePushRegistration) => {
        envUpdates.push({ deviceId: reg.deviceId, environment: reg.environment });
        return reg;
      },
    } as unknown as DataStore;
    const summary = await dispatchProactiveMorningBriefings(mockStore, refDate, async device => {
      if (device.deviceId === "d_transient_503") return { delivered: false, provider: "apns", statusCode: 503, error: "ServiceUnavailable" };
      if (device.deviceId === "d_transient_429") return { delivered: false, provider: "apns", statusCode: 429, error: "TooManyRequests" };
      if (device.deviceId === "d_no_token") return { delivered: false, provider: "none", error: "No token" };
      if (device.deviceId === "d_perm_410") return { delivered: false, provider: "apns", statusCode: 410, error: "Unregistered" };
      return { delivered: true, provider: "apns", statusCode: 200, resolvedEnvironment: "sandbox" };
    });
    assert.equal(summary.checked, 5);
    assert.equal(summary.due, 5);
    assert.equal(summary.delivered, 1);
    assert.equal(summary.skippedNoToken, 1);
    assert.deepEqual(marked, [
      "d_no_token:2026-12-14",
      "d_perm_410:2026-12-14",
      "d_env_flip:2026-12-14",
    ]);
    assert.deepEqual(envUpdates, [{ deviceId: "d_env_flip", environment: "sandbox" }]);
    const capturedPayloads: PushNotificationPayload[] = [];
    const chemDeckReportWithVariant: WhitePaperReport = {
      ...chemDeckReport,
      studyDeckActiveVariantId: "deck_v1",
      studyDeckVariants: [
        {
          id: "deck_v1",
          title: "Polyatomic Ions & Nomenclature",
          subject: "chemistry",
          visualThemeId: "editorial_magazine",
          visualThemeName: "Editorial Magazine",
          cardCount: 20,
          dueCount: 14,
          masteredCount: 6,
          cardsAssetId: "deck_cards_v1",
          createdAt: refDate.toISOString(),
          updatedAt: refDate.toISOString(),
        },
      ],
    };
    const mockStoreWithDecks = {
      ...mockStore,
      listActionItems: async () => [chemDeckItem],
      listWhitePaperReports: async () => [chemDeckReportWithVariant],
      listWhitePaperReportArtifactSummaries: async () => [chemDeckReportWithVariant],
      getWhitePaperAssetBlob: async () => null,
    } as unknown as DataStore;
    await dispatchProactiveMorningBriefings(mockStoreWithDecks, refDate, async (_device, payload) => {
      capturedPayloads.push(payload);
      return { delivered: true, provider: "apns", statusCode: 200 };
    });
    assert.ok(
      capturedPayloads.length === 5 && capturedPayloads[0].body.includes("14 CHEM 110 flashcards due (5-min drill)"),
      `Expected dispatched morning briefing (via collectDueStudyDecksSummary) to include due study deck nudge, got: ${capturedPayloads[0]?.body}`,
    );
    console.log("push-notifications self-check ✓");
  })().catch(err => {
    console.error(err);
    process.exit(1);
  });
}
