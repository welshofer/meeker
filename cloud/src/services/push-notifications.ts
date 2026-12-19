// Proactive Morning Briefing & Smart Remote Push Engine (Native Apple APNs HTTP/2 + Firebase Admin FCM).
// Zero external dependencies beyond Node 22 built-ins (`node:http2`, `node:crypto`) and existing `firebase-admin`.
import assert from "node:assert/strict";
import crypto from "node:crypto";
import http2 from "node:http2";
import { fileURLToPath } from "node:url";
import admin from "firebase-admin";
import type { ActionItemRecord, DevicePushRegistration } from "../types";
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
  client.on("close", drop);
  client.on("goaway", () => {
    drop();
    try { client.close(); } catch {}
  });
  client.on("error", () => {
    drop();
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
    return { delivered: false, provider: "apns", error: "Invalid APNs device token" };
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
    const finish = (res: PushDeliveryResult) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      client.off("error", onSessionError);
      resolve(res);
    };

    const onSessionError = (err: Error) => {
      finish({ delivered: false, provider: "apns", error: err.message });
    };

    const timer = setTimeout(() => {
      try { req?.close(http2.constants.NGHTTP2_CANCEL); } catch {}
      finish({ delivered: false, provider: "apns", error: "APNs request timed out" });
    }, 10_000);

    client.once("error", onSessionError);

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

export function composeMorningBriefingPush(opts: {
  items: ActionItemRecord[];
  timeZone: string;
  now?: Date;
}): PushNotificationPayload {
  const now = opts.now || new Date();
  const local = getLocalClockParts(now, opts.timeZone);
  const todayYmd = local.ymd;
  const greeting = localGreetingForTimeZone(now, opts.timeZone);

  const active = opts.items.filter(i => i.status !== "dismissed" && i.status !== "undone");
  const openTasks = rankPriorityTasks(active.filter(i => i.kind === "task" && i.status !== "completed"));
  const overdue = openTasks.filter(t => Boolean(t.dueDate && t.dueDate.slice(0, 10) < todayYmd));
  const dueToday = openTasks.filter(t => Boolean(t.dueDate && t.dueDate.slice(0, 10) === todayYmd));
  const todayEvents = active
    .filter(i => i.kind === "calendarEvent" && Boolean(i.start && i.start.slice(0, 10) === todayYmd))
    .sort((a, b) => (a.start || "").localeCompare(b.start || ""));
  const conflicts = todayEvents.filter(e => Boolean(e.conflictWarning));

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

  const topTitle = openTasks[0]?.title || todayEvents[0]?.title;
  const summaryLine = bits.length > 0 ? bits.join(" · ") : "Clear schedule ahead";
  const body = topTitle
    ? `${summaryLine}. Top priority: ${topTitle.slice(0, 88)}.`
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
): Promise<{ checked: number; due: number; delivered: number; skippedNoToken: number }> {
  const devices = await store.listEnabledBriefingDevices(500);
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
    for (const { device, localYmd } of entries) {
      const payload = composeMorningBriefingPush({ items, timeZone: device.timeZone, now });
      const res = await sendPushToDevice(device, payload);
      // Mark sent once evaluated for today so Cloud Scheduler never loops endlessly if APNs key isn't attached yet
      await store.markDeviceBriefingSent(userId, device.deviceId, localYmd);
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
  assert.equal(
    shouldRetryOppositeApnsEnv({ delivered: false, provider: "apns", statusCode: 400, error: "{\"reason\":\"BadDeviceToken\"}" }),
    true,
  );
  assert.equal(
    shouldRetryOppositeApnsEnv({ delivered: false, provider: "apns", statusCode: 410, error: "{\"reason\":\"Unregistered\"}" }),
    false,
  );
  console.log("push-notifications self-check ✓");
}
