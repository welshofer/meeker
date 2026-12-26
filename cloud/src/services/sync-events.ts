// Tenant-isolated real-time multi-device sync hub backing GET /api/events/stream (SSE).
// Keeps every open iPhone, iPad, and Duo in lockstep (< 200 ms) whenever actions, research,
// white papers, Google Slides, Google Sheets, audiobooks, or sessions change anywhere —
// including across multiple horizontally scaled Cloud Run instances via a Firestore signal bridge.
import assert from "node:assert/strict";
import crypto from "node:crypto";
import { fileURLToPath } from "node:url";
import admin from "firebase-admin";
import type { ActionItemRecord, SessionRecord, UserPreferences, WhitePaperReport } from "../types";
import type { DataStore } from "./firebase";
import { safeSeg } from "../utils/server-utils";

export type UserSyncEvent =
  | { type: "action_upsert"; seq: number; timestamp: string; item: ActionItemRecord }
  | { type: "action_delete"; seq: number; timestamp: string; itemId: string }
  | { type: "report_update"; seq: number; timestamp: string; report: WhitePaperReport }
  | { type: "session_upsert"; seq: number; timestamp: string; session: SessionRecord }
  | { type: "session_delete"; seq: number; timestamp: string; sessionId: string }
  | { type: "preferences_update"; seq: number; timestamp: string; preferences: UserPreferences };

export type UserSyncEventInput =
  | { type: "action_upsert"; item: ActionItemRecord }
  | { type: "action_delete"; itemId: string }
  | { type: "report_update"; report: WhitePaperReport }
  | { type: "session_upsert"; session: SessionRecord }
  | { type: "session_delete"; sessionId: string }
  | { type: "preferences_update"; preferences: UserPreferences };

export interface SyncEventBridgeDeps {
  db: FirebaseFirestore.Firestore;
  store: DataStore;
}

export const SYNC_RING_BUFFER_SIZE = 32;
export const SYNC_PUBLISH_COALESCE_MS = 15;
export const SYNC_RING_ENTRY_TTL_MS = 15_000;
export const MAX_STALE_RING_KEYS_PER_USER = 128;
const MAX_PUBLISHED_RING_USERS = 1_000;
const MAX_STALE_RING_USERS = MAX_PUBLISHED_RING_USERS;
const MAX_SEEN_SIGNAL_KEYS = 512;
const PUBLISH_ERROR_WARN_INTERVAL_MS = 60_000;
const UNSAFE_RING_KEYS = new Set(["__proto__", "constructor", "prototype"]);

function isSafeRingInstanceId(instId: string): boolean {
  return Boolean(instId) && !UNSAFE_RING_KEYS.has(instId);
}

interface SyncSignalEntry {
  instanceId: string;
  type: UserSyncEventInput["type"];
  targetId: string;
  ts: number;
  seq: number;
}

interface SyncSignalDoc extends SyncSignalEntry {
  recent?: SyncSignalEntry[];
  rings?: Record<string, SyncSignalEntry[] | null>;
}

interface SyncSignalWriteDoc extends SyncSignalEntry {
  rings: Record<string, SyncSignalEntry[] | FirebaseFirestore.FieldValue>;
}

function signalEntryKey(entry: Partial<SyncSignalEntry>): string {
  return `${entry.instanceId || ""}:${entry.seq ?? ""}:${entry.ts ?? ""}:${entry.type || ""}:${entry.targetId || ""}`;
}

function isEntryExpired(entry: Partial<SyncSignalEntry>, nowMs: number, ttlMs: number): boolean {
  return typeof entry.ts === "number" && Number.isFinite(entry.ts) && nowMs - entry.ts > ttlMs;
}

function extractSignalEntries(data: Partial<SyncSignalDoc> | undefined): Array<Partial<SyncSignalEntry>> {
  if (!data) return [];
  const collected: Array<Partial<SyncSignalEntry>> = [];
  if (data.rings && typeof data.rings === "object" && !Array.isArray(data.rings)) {
    for (const list of Object.values(data.rings)) {
      if (!Array.isArray(list)) continue;
      for (const entry of list as unknown[]) {
        if (entry && typeof entry === "object" && typeof (entry as Partial<SyncSignalEntry>).type === "string") {
          collected.push(entry as Partial<SyncSignalEntry>);
        }
      }
    }
    if (collected.length > 0) {
      collected.sort((a, b) => (a.ts ?? 0) - (b.ts ?? 0) || (a.seq ?? 0) - (b.seq ?? 0));
      return collected;
    }
  }
  if (Array.isArray(data.recent) && data.recent.length > 0) {
    return (data.recent as unknown[]).filter(
      (entry): entry is Partial<SyncSignalEntry> =>
        Boolean(entry && typeof entry === "object" && typeof (entry as Partial<SyncSignalEntry>).type === "string"),
    );
  }
  if (typeof data.type === "string") {
    return [data];
  }
  return [];
}

function recordSeenSignalKey(seen: Set<string>, key: string): boolean {
  if (seen.has(key)) {
    // True LRU: refresh recency so active entries in the ring are never evicted while still present.
    seen.delete(key);
    seen.add(key);
    return false;
  }
  seen.add(key);
  if (seen.size > MAX_SEEN_SIGNAL_KEYS) {
    const oldest = seen.values().next().value;
    if (oldest !== undefined) seen.delete(oldest);
  }
  return true;
}

export const SYNC_INSTANCE_ID: string = `meeker-${safeSeg(process.env.K_REVISION || "local", "local").slice(0, 24)}-${crypto.randomUUID().slice(0, 12)}`;

type Listener = (event: UserSyncEvent) => void;

function extractSignalTargetId(payload: UserSyncEventInput): string {
  switch (payload.type) {
    case "action_upsert":
      return payload.item.id;
    case "action_delete":
      return payload.itemId;
    case "report_update":
      return payload.report.id;
    case "session_upsert":
      return payload.session.id;
    case "session_delete":
      return payload.sessionId;
    case "preferences_update":
      return "preferences";
  }
}

class UserSyncEventHub {
  private readonly channels = new Map<string, Set<Listener>>();
  private readonly remoteUnsubs = new Map<string, () => void>();
  private readonly remoteRetryTimers = new Map<string, NodeJS.Timeout>();
  private readonly remoteRetryAttempts = new Map<string, number>();
  private readonly remoteQueues = new Map<string, Promise<void>>();
  private readonly listenerEpochs = new Map<string, number>();
  private readonly publishedRings = new Map<string, SyncSignalEntry[]>();
  private readonly publishTimers = new Map<string, NodeJS.Timeout>();
  private readonly publishInFlight = new Set<string>();
  private readonly publishDirty = new Set<string>();
  private readonly staleInstanceKeysByUser = new Map<string, Set<string>>();
  private lastPublishErrorWarnAt = 0;
  private bridgeDeps: SyncEventBridgeDeps | null = null;
  private seq = 0;
  private nextEpoch = 0;

  constructor(
    private readonly instanceId: string = SYNC_INSTANCE_ID,
    private readonly publishCoalesceMs: number = SYNC_PUBLISH_COALESCE_MS,
    private readonly ringEntryTtlMs: number = SYNC_RING_ENTRY_TTL_MS,
  ) {}

  attachBridge(deps: SyncEventBridgeDeps): void {
    this.detachBridge();
    this.bridgeDeps = deps;
    for (const cleanUid of this.channels.keys()) {
      this.ensureRemoteListener(cleanUid);
    }
  }

  detachBridge(): void {
    for (const timer of this.publishTimers.values()) {
      clearTimeout(timer);
    }
    this.publishTimers.clear();
    this.publishInFlight.clear();
    this.publishDirty.clear();
    this.publishedRings.clear();
    this.staleInstanceKeysByUser.clear();
    for (const timer of this.remoteRetryTimers.values()) {
      clearTimeout(timer);
    }
    this.remoteRetryTimers.clear();
    this.remoteRetryAttempts.clear();
    this.listenerEpochs.clear();
    for (const unsub of this.remoteUnsubs.values()) {
      try {
        unsub();
      } catch {
        // Best-effort cleanup on detach
      }
    }
    this.remoteUnsubs.clear();
    this.bridgeDeps = null;
  }

  private signalDocRef(deps: SyncEventBridgeDeps, cleanUid: string) {
    const safeUid = safeSeg(cleanUid, "default_user");
    return deps.db.collection("users").doc(safeUid).collection("_meta").doc("sync_signal");
  }

  private emitLocal(cleanUid: string, payload: UserSyncEventInput): UserSyncEvent {
    const event = {
      ...payload,
      seq: ++this.seq,
      timestamp: new Date().toISOString(),
    } as UserSyncEvent;
    if (!cleanUid) return event;
    const listeners = this.channels.get(cleanUid);
    if (!listeners || listeners.size === 0) return event;
    for (const fn of listeners) {
      try {
        fn(event);
      } catch (err) {
        console.warn("[sync-events] Subscriber error:", err);
      }
    }
    return event;
  }

  private publishSignal(cleanUid: string, payload: UserSyncEventInput, seq: number): void {
    const deps = this.bridgeDeps;
    if (!deps || !cleanUid) return;
    const now = Date.now();
    const entry: SyncSignalEntry = {
      instanceId: this.instanceId,
      type: payload.type,
      targetId: extractSignalTargetId(payload),
      ts: now,
      seq,
    };

    // Append to a TTL-pruned, bounded per-user ring buffer so rapid bursts coalesce cleanly
    // and expired historical entries (like old deletes) can never be replayed later.
    const existingRing = this.publishedRings.get(cleanUid) ?? [];
    const ring = existingRing.filter(e => !isEntryExpired(e, now, this.ringEntryTtlMs));
    ring.push(entry);
    if (ring.length > SYNC_RING_BUFFER_SIZE) {
      ring.splice(0, ring.length - SYNC_RING_BUFFER_SIZE);
    }
    this.publishedRings.delete(cleanUid);
    this.publishedRings.set(cleanUid, ring);
    if (this.publishedRings.size > MAX_PUBLISHED_RING_USERS) {
      const oldestUid = this.publishedRings.keys().next().value;
      if (oldestUid !== undefined && oldestUid !== cleanUid) {
        this.publishedRings.delete(oldestUid);
      }
    }

    const runSerializedFlush = () => {
      this.publishTimers.delete(cleanUid);
      if (this.bridgeDeps !== deps) return;
      if (this.publishInFlight.has(cleanUid)) {
        this.publishDirty.add(cleanUid);
        return;
      }
      const flushNow = Date.now();
      const rawRing = this.publishedRings.get(cleanUid) ?? [];
      const currentRing = rawRing.filter(e => !isEntryExpired(e, flushNow, this.ringEntryTtlMs));
      if (currentRing.length === 0) {
        this.publishedRings.delete(cleanUid);
        return;
      }
      this.publishedRings.set(cleanUid, currentRing);
      const latest = currentRing[currentRing.length - 1];
      const ringsPatch: Record<string, SyncSignalEntry[] | FirebaseFirestore.FieldValue> = {
        [this.instanceId]: currentRing.map(e => ({ ...e })),
      };
      const staleKeys = this.staleInstanceKeysByUser.get(cleanUid);
      if (staleKeys && staleKeys.size > 0) {
        let pruned = 0;
        for (const staleId of Array.from(staleKeys)) {
          if (pruned >= MAX_STALE_RING_KEYS_PER_USER) break;
          staleKeys.delete(staleId);
          if (!isSafeRingInstanceId(staleId) || staleId === this.instanceId) continue;
          ringsPatch[staleId] = admin.firestore.FieldValue.delete();
          pruned++;
        }
        if (staleKeys.size === 0) {
          this.staleInstanceKeysByUser.delete(cleanUid);
        }
      }
      const doc: SyncSignalWriteDoc = {
        ...latest,
        rings: ringsPatch,
      };

      this.publishInFlight.add(cleanUid);
      let writePromise: Promise<unknown>;
      try {
        writePromise = Promise.resolve(this.signalDocRef(deps, cleanUid).set(doc, { merge: true }));
      } catch (err) {
        this.publishInFlight.delete(cleanUid);
        this.warnPublishError(err);
        return;
      }

      void writePromise
        .catch((err: unknown) => {
          this.warnPublishError(err);
        })
        .finally(() => {
          this.publishInFlight.delete(cleanUid);
          if (this.publishDirty.delete(cleanUid) && this.bridgeDeps === deps) {
            runSerializedFlush();
          }
        });
    };

    if (this.publishCoalesceMs <= 0) {
      runSerializedFlush();
      return;
    }
    if (this.publishInFlight.has(cleanUid)) {
      this.publishDirty.add(cleanUid);
      return;
    }
    if (this.publishTimers.has(cleanUid)) return;
    const timer = setTimeout(runSerializedFlush, this.publishCoalesceMs);
    timer.unref?.();
    this.publishTimers.set(cleanUid, timer);
  }

  private warnPublishError(err: unknown): void {
    const now = Date.now();
    if (now - this.lastPublishErrorWarnAt >= PUBLISH_ERROR_WARN_INTERVAL_MS) {
      this.lastPublishErrorWarnAt = now;
      console.warn(
        "[sync-events] Failed to publish cross-instance sync signal:",
        err instanceof Error ? err.message : String(err),
      );
    }
  }

  private collectStaleRingKeys(
    cleanUid: string,
    rawDoc: Partial<SyncSignalDoc> | undefined,
    nowMs: number,
  ): void {
    if (!rawDoc?.rings || typeof rawDoc.rings !== "object" || Array.isArray(rawDoc.rings)) return;
    let staleSet = this.staleInstanceKeysByUser.get(cleanUid);
    for (const [instId, list] of Object.entries(rawDoc.rings)) {
      if (!isSafeRingInstanceId(instId) || instId === this.instanceId) continue;
      const isLegacyNullTombstone = list === null;
      const isExpiredArray =
        Array.isArray(list) &&
        (list.length === 0 || list.every(e => isEntryExpired(e, nowMs, this.ringEntryTtlMs * 2)));

      if (isLegacyNullTombstone || isExpiredArray) {
        if (!staleSet) {
          staleSet = new Set();
          this.staleInstanceKeysByUser.set(cleanUid, staleSet);
        }
        if (staleSet.size < MAX_STALE_RING_KEYS_PER_USER) {
          staleSet.add(instId);
        }
      } else if (Array.isArray(list) && staleSet) {
        // Peer published a fresh non-expired entry; never delete its revived ring.
        staleSet.delete(instId);
      }
    }
    if (staleSet && staleSet.size === 0) {
      this.staleInstanceKeysByUser.delete(cleanUid);
    } else if (staleSet) {
      // Refresh user LRU order and enforce global map cap.
      this.staleInstanceKeysByUser.delete(cleanUid);
      this.staleInstanceKeysByUser.set(cleanUid, staleSet);
      if (this.staleInstanceKeysByUser.size > MAX_STALE_RING_USERS) {
        const oldestUid = this.staleInstanceKeysByUser.keys().next().value;
        if (oldestUid !== undefined && oldestUid !== cleanUid) {
          this.staleInstanceKeysByUser.delete(oldestUid);
        }
      }
    }
  }

  private ensureRemoteListener(cleanUid: string): void {
    const deps = this.bridgeDeps;
    if (!deps || !cleanUid || this.remoteUnsubs.has(cleanUid)) return;
    if (!this.channels.get(cleanUid)?.size) return;

    const pendingTimer = this.remoteRetryTimers.get(cleanUid);
    if (pendingTimer) {
      clearTimeout(pendingTimer);
      this.remoteRetryTimers.delete(cleanUid);
    }

    const epoch = ++this.nextEpoch;
    this.listenerEpochs.set(cleanUid, epoch);

    let initialized = false;
    const seenKeys = new Set<string>();
    try {
      const unsub = this.signalDocRef(deps, cleanUid).onSnapshot(
        snap => {
          if (this.listenerEpochs.get(cleanUid) !== epoch) return;
          this.remoteRetryAttempts.delete(cleanUid);
          if (!initialized) {
            initialized = true;
            // Seed seenKeys from initial snapshot so older entries inside a ring buffer
            // are never replayed when the first post-subscribe signal appends to it,
            // and queue any pre-existing expired or legacy-null keys for FieldValue.delete().
            if (snap.exists) {
              const initialDoc = snap.data() as Partial<SyncSignalDoc> | undefined;
              this.collectStaleRingKeys(cleanUid, initialDoc, Date.now());
              const initialEntries = extractSignalEntries(initialDoc);
              for (const entry of initialEntries) {
                recordSeenSignalKey(seenKeys, signalEntryKey(entry));
              }
            }
            return;
          }
          if (!snap.exists) return;
          const rawDoc = snap.data() as Partial<SyncSignalDoc> | undefined;
          const nowMs = Date.now();
          this.collectStaleRingKeys(cleanUid, rawDoc, nowMs);
          const entries = extractSignalEntries(rawDoc);
          const freshEntries: Array<Partial<SyncSignalEntry>> = [];
          for (const entry of entries) {
            if (entry.instanceId === this.instanceId) continue;
            if (isEntryExpired(entry, nowMs, this.ringEntryTtlMs)) continue;
            if (!recordSeenSignalKey(seenKeys, signalEntryKey(entry))) continue;
            freshEntries.push(entry);
          }
          if (freshEntries.length === 0) return;

          // Serialize per-user remote hydrations so delete signals never overtake in-flight upserts,
          // and gate delivery on listenerEpoch so stale pre-disconnect hydrations drop cleanly.
          for (const entry of freshEntries) {
            const prev = this.remoteQueues.get(cleanUid) ?? Promise.resolve();
            const next: Promise<void> = prev
              .then(() => this.hydrateAndDeliverRemote(cleanUid, deps, entry, epoch))
              .catch(err => {
                console.warn("[sync-events] Remote hydration error:", err);
              })
              .finally(() => {
                if (this.remoteQueues.get(cleanUid) === next) {
                  this.remoteQueues.delete(cleanUid);
                }
              });
            this.remoteQueues.set(cleanUid, next);
          }
        },
        err => {
          if (this.listenerEpochs.get(cleanUid) !== epoch) return;
          console.warn("[sync-events] Firestore bridge listener error (will resubscribe):", err?.message || err);
          // In @google-cloud/firestore, onSnapshot error permanently ends the stream.
          // Tear down the dead entry and schedule an exponential-backoff resubscribe if subscribers remain.
          if (this.remoteUnsubs.get(cleanUid) === unsub) {
            this.remoteUnsubs.delete(cleanUid);
          }
          try { unsub(); } catch {}
          if (this.bridgeDeps === deps && this.channels.get(cleanUid)?.size) {
            const attempt = this.remoteRetryAttempts.get(cleanUid) ?? 0;
            this.remoteRetryAttempts.set(cleanUid, attempt + 1);
            const delayMs = Math.min(30_000, Math.round(1_000 * Math.pow(2, Math.min(attempt, 5)) * (0.8 + Math.random() * 0.4)));
            const timer = setTimeout(() => {
              this.remoteRetryTimers.delete(cleanUid);
              if (this.bridgeDeps === deps && this.listenerEpochs.get(cleanUid) === epoch && this.channels.get(cleanUid)?.size) {
                this.ensureRemoteListener(cleanUid);
              }
            }, delayMs);
            timer.unref?.();
            this.remoteRetryTimers.set(cleanUid, timer);
          }
        },
      );
      this.remoteUnsubs.set(cleanUid, unsub);
    } catch (err) {
      console.warn("[sync-events] Failed to open Firestore bridge listener:", err);
    }
  }

  private releaseRemoteListener(cleanUid: string): void {
    // Delete listener epoch (monotonic nextEpoch guarantees future reconnects receive a strictly higher ID).
    this.listenerEpochs.delete(cleanUid);
    this.staleInstanceKeysByUser.delete(cleanUid);
    const timer = this.remoteRetryTimers.get(cleanUid);
    if (timer) {
      clearTimeout(timer);
      this.remoteRetryTimers.delete(cleanUid);
    }
    this.remoteRetryAttempts.delete(cleanUid);
    const unsub = this.remoteUnsubs.get(cleanUid);
    if (!unsub) return;
    this.remoteUnsubs.delete(cleanUid);
    try {
      unsub();
    } catch {
      // Ignore cleanup errors
    }
  }

  private isEpochActive(cleanUid: string, deps: SyncEventBridgeDeps, epoch: number): boolean {
    return this.bridgeDeps === deps && this.listenerEpochs.get(cleanUid) === epoch && Boolean(this.channels.get(cleanUid)?.size);
  }

  private async hydrateAndDeliverRemote(
    cleanUid: string,
    deps: SyncEventBridgeDeps,
    signal: Partial<SyncSignalEntry>,
    epoch: number,
  ): Promise<void> {
    if (!this.isEpochActive(cleanUid, deps, epoch)) return;

    const targetId = typeof signal.targetId === "string" ? signal.targetId.trim() : "";
    switch (signal.type) {
      case "action_upsert": {
        if (!targetId) return;
        const item = await deps.store.getActionItem(cleanUid, targetId);
        if (item && this.isEpochActive(cleanUid, deps, epoch)) {
          this.emitLocal(cleanUid, { type: "action_upsert", item });
        }
        return;
      }
      case "action_delete": {
        if (!targetId) return;
        this.emitLocal(cleanUid, { type: "action_delete", itemId: targetId });
        return;
      }
      case "report_update": {
        if (!targetId) return;
        const report = await deps.store.getWhitePaperReport(cleanUid, targetId);
        if (report && this.isEpochActive(cleanUid, deps, epoch)) {
          this.emitLocal(cleanUid, { type: "report_update", report });
        }
        return;
      }
      case "session_upsert": {
        if (!targetId) return;
        const session = await deps.store.getSession(cleanUid, targetId);
        if (session && this.isEpochActive(cleanUid, deps, epoch)) {
          this.emitLocal(cleanUid, { type: "session_upsert", session });
        }
        return;
      }
      case "session_delete": {
        if (!targetId) return;
        this.emitLocal(cleanUid, { type: "session_delete", sessionId: targetId });
        return;
      }
      case "preferences_update": {
        const preferences = await deps.store.getPreferences(cleanUid);
        if (preferences && this.isEpochActive(cleanUid, deps, epoch)) {
          this.emitLocal(cleanUid, { type: "preferences_update", preferences });
        }
        return;
      }
      default:
        return;
    }
  }

  emit(userId: string, payload: UserSyncEventInput): UserSyncEvent {
    const cleanUid = String(userId || "").trim();
    const event = this.emitLocal(cleanUid, payload);
    this.publishSignal(cleanUid, payload, event.seq);
    return event;
  }

  subscribe(userId: string, listener: Listener): () => void {
    const cleanUid = String(userId || "").trim();
    if (!cleanUid) return () => {};
    let set = this.channels.get(cleanUid);
    const isFirstForUser = !set || set.size === 0;
    if (!set) {
      set = new Set();
      this.channels.set(cleanUid, set);
    }
    set.add(listener);
    if (isFirstForUser && this.bridgeDeps) {
      this.ensureRemoteListener(cleanUid);
    }

    let released = false;
    return () => {
      if (released) return;
      released = true;
      const current = this.channels.get(cleanUid);
      if (!current) return;
      current.delete(listener);
      if (current.size === 0) {
        this.channels.delete(cleanUid);
        this.releaseRemoteListener(cleanUid);
      }
    };
  }

  subscriberCount(userId?: string): number {
    if (userId) return this.channels.get(userId.trim())?.size ?? 0;
    let total = 0;
    for (const set of this.channels.values()) total += set.size;
    return total;
  }

  activeRemoteListenerCount(): number {
    return this.remoteUnsubs.size;
  }
}

const hub = new UserSyncEventHub();

export function emitUserSyncEvent(userId: string, payload: UserSyncEventInput): UserSyncEvent {
  return hub.emit(userId, payload);
}

export function subscribeToUserSyncEvents(userId: string, listener: Listener): () => void {
  return hub.subscribe(userId, listener);
}

export function activeSyncSubscriberCount(userId?: string): number {
  return hub.subscriberCount(userId);
}

export function attachFirestoreSyncBridge(deps: SyncEventBridgeDeps): void {
  hub.attachBridge(deps);
}

export function detachFirestoreSyncBridge(): void {
  hub.detachBridge();
}

if (import.meta.url && process.argv[1] === fileURLToPath(import.meta.url)) {
  (async () => {
    // 1. Local in-memory tenant isolation
    const localHub = new UserSyncEventHub("test-instance-a");
    const aliceEvents: UserSyncEvent[] = [];
    const bobEvents: UserSyncEvent[] = [];

    const unsubAlice = localHub.subscribe("alice", e => aliceEvents.push(e));
    const unsubBob = localHub.subscribe("bob", e => bobEvents.push(e));
    assert.equal(localHub.subscriberCount(), 2);

    localHub.emit("alice", { type: "action_delete", itemId: "act_1" });
    localHub.emit("bob", { type: "session_delete", sessionId: "sess_2" });

    assert.equal(aliceEvents.length, 1);
    assert.equal(aliceEvents[0].type, "action_delete");
    assert.equal(bobEvents.length, 1);
    assert.equal(bobEvents[0].type, "session_delete");
    assert.ok(bobEvents[0].seq > aliceEvents[0].seq);

    unsubAlice();
    unsubBob();
    assert.equal(localHub.subscriberCount(), 0);

    // 2. Multi-instance Firestore bridge fanout & listener lifecycle
    type SnapCb = (snap: { exists: boolean; data: () => Record<string, unknown> | undefined }) => void;
    const docs = new Map<string, Record<string, unknown>>();
    const snapListeners = new Map<string, Set<SnapCb>>();
    let setWriteCount = 0;

    const deleteFieldSentinel = admin.firestore.FieldValue.delete();
    const isDeleteFieldValue = (val: unknown): boolean =>
      Boolean(
        val &&
          typeof val === "object" &&
          typeof (val as { isEqual?: unknown }).isEqual === "function" &&
          (val as FirebaseFirestore.FieldValue).isEqual(deleteFieldSentinel),
      );
    const recordedSetPayloads: Array<{ path: string; data: Record<string, unknown> }> = [];

    const makeDocRef = (path: string) => ({
      collection: (sub: string) => ({
        doc: (id: string) => makeDocRef(`${path}/${sub}/${id}`),
      }),
      set: async (data: Record<string, unknown>, opts?: { merge?: boolean }) => {
        setWriteCount++;
        recordedSetPayloads.push({ path, data });
        const prev = docs.get(path) || {};
        let merged: Record<string, unknown>;
        if (opts?.merge) {
          const prevRings = (prev.rings && typeof prev.rings === "object") ? (prev.rings as Record<string, unknown>) : {};
          const nextRings = (data.rings && typeof data.rings === "object") ? (data.rings as Record<string, unknown>) : undefined;
          let mergedRings: Record<string, unknown> | undefined;
          if (nextRings) {
            mergedRings = { ...prevRings };
            for (const [k, v] of Object.entries(nextRings)) {
              if (isDeleteFieldValue(v)) {
                delete mergedRings[k];
              } else {
                mergedRings[k] = v;
              }
            }
          }
          merged = {
            ...prev,
            ...data,
            ...(mergedRings ? { rings: mergedRings } : {}),
          };
        } else {
          merged = data;
        }
        docs.set(path, merged);
        const listeners = snapListeners.get(path);
        if (listeners) {
          for (const cb of listeners) cb({ exists: true, data: () => merged });
        }
      },
      onSnapshot: (onNext: SnapCb) => {
        let set = snapListeners.get(path);
        if (!set) {
          set = new Set();
          snapListeners.set(path, set);
        }
        set.add(onNext);
        // Simulate Firestore initial snapshot delivery (must be ignored by bridge)
        const existing = docs.get(path);
        onNext({ exists: Boolean(existing), data: () => existing });
        return () => {
          set?.delete(onNext);
          if (set && set.size === 0) snapListeners.delete(path);
        };
      },
    });

    const mockDb = {
      collection: (col: string) => ({
        doc: (id: string) => makeDocRef(`${col}/${id}`),
      }),
    } as unknown as FirebaseFirestore.Firestore;

    const nowIso = new Date().toISOString();
    const fakeItem: ActionItemRecord = {
      id: "act_remote_1",
      userId: "alice",
      sessionId: "sess_1",
      kind: "task",
      title: "Review cross-instance sync",
      notes: "",
      status: "pending",
      uncertain: false,
      explicitCommand: false,
      createdAt: nowIso,
      updatedAt: nowIso,
    };
    const fakeReport: WhitePaperReport = {
      id: "wp_remote_1",
      userId: "alice",
      actionItemId: "act_remote_1",
      query: "Cloud Run SSE",
      title: "Cloud Run SSE Report",
      abstract: "Summary",
      markdown: "# Report",
      sources: [],
      assets: [],
      style: "editorial",
      engine: "test",
      status: "completed",
      stageLabel: "Completed",
      progressPercent: 100,
      wordCount: 100,
      estimatedReadMinutes: 1,
      createdAt: nowIso,
      updatedAt: nowIso,
    };
    const fakeSession: SessionRecord = {
      id: "sess_remote_1",
      userId: "alice",
      title: "Remote Session",
      rawText: "hello",
      liveSummary: "hello",
      ideasSummary: "hello",
      actionItemIds: [],
      wordCount: 1,
      createdAt: nowIso,
      updatedAt: nowIso,
    };
    const fakePrefs: UserPreferences = {
      autonomyMode: "auto",
      allowUncertain: false,
      enableDiarization: false,
      maxSpeakers: 2,
      syncAppleCalendar: true,
      syncAppleReminders: true,
      timeZone: "UTC",
      updatedAt: nowIso,
    };

    const mockStore = {
      getActionItem: async (_uid: string, id: string) => (id === fakeItem.id ? fakeItem : null),
      getWhitePaperReport: async (_uid: string, id: string) => (id === fakeReport.id ? fakeReport : null),
      getSession: async (_uid: string, id: string) => (id === fakeSession.id ? fakeSession : null),
      getPreferences: async () => fakePrefs,
    } as unknown as DataStore;

    // Seed a pre-existing stale signal doc before subscribing to verify initial snapshot is ignored
    docs.set("users/alice/_meta/sync_signal", {
      instanceId: "old-instance",
      type: "action_delete",
      targetId: "stale_act",
      ts: Date.now() - 60_000,
      seq: 1,
    });

    const instanceA = new UserSyncEventHub("instance-A");
    const instanceB = new UserSyncEventHub("instance-B");
    instanceA.attachBridge({ db: mockDb, store: mockStore });
    instanceB.attachBridge({ db: mockDb, store: mockStore });

    const aReceived: UserSyncEvent[] = [];
    const bReceived1: UserSyncEvent[] = [];
    const bReceived2: UserSyncEvent[] = [];

    const unsubA = instanceA.subscribe("alice", e => aReceived.push(e));
    const unsubB1 = instanceB.subscribe("alice", e => bReceived1.push(e));
    const unsubB2 = instanceB.subscribe("alice", e => bReceived2.push(e));

    // Only ONE Firestore onSnapshot listener per user per instance
    assert.equal(instanceA.activeRemoteListenerCount(), 1);
    assert.equal(instanceB.activeRemoteListenerCount(), 1);
    // Initial stale snapshot was ignored
    assert.equal(aReceived.length, 0);
    assert.equal(bReceived1.length, 0);

    // Emit from A -> A gets local event ONCE (self-signal ignored), B hydrates and delivers to BOTH subscribers
    instanceA.emit("alice", { type: "action_upsert", item: fakeItem });
    instanceA.emit("alice", { type: "report_update", report: fakeReport });
    instanceA.emit("alice", { type: "session_upsert", session: fakeSession });
    instanceA.emit("alice", { type: "preferences_update", preferences: fakePrefs });
    instanceA.emit("alice", { type: "action_delete", itemId: "act_del_1" });
    instanceA.emit("alice", { type: "session_delete", sessionId: "sess_del_1" });

    // Let coalesced write (15ms) and async Firestore hydration microtasks flush
    await new Promise(resolve => setTimeout(resolve, 50));

    assert.equal(setWriteCount, 1, "6-event synchronous burst must coalesce into a single Firestore ring-buffer write");
    const lastDoc = docs.get("users/alice/_meta/sync_signal") as SyncSignalDoc | undefined;
    assert.equal(lastDoc?.rings?.["instance-A"]?.length, 6, "per-instance ring buffer must preserve all 6 burst events");
    assert.equal(aReceived.length, 6); // zero self-echo!
    assert.equal(bReceived1.length, 6);
    assert.equal(bReceived2.length, 6);
    assert.deepEqual(
      bReceived1.map(e => e.type),
      ["action_upsert", "report_update", "session_upsert", "preferences_update", "action_delete", "session_delete"],
    );

    // 3. Verify ring buffer caps at SYNC_RING_BUFFER_SIZE (32) across 40 burst events
    for (let i = 0; i < 40; i++) {
      instanceA.emit("alice", { type: "action_delete", itemId: `act_burst_${i}` });
    }
    await new Promise(resolve => setTimeout(resolve, 40));
    const cappedDoc = docs.get("users/alice/_meta/sync_signal") as SyncSignalDoc | undefined;
    assert.equal(cappedDoc?.rings?.["instance-A"]?.length, SYNC_RING_BUFFER_SIZE, "ring buffer must cap at 32 entries");
    assert.equal(cappedDoc?.rings?.["instance-A"]?.[0]?.targetId, "act_burst_8");
    assert.equal(cappedDoc?.rings?.["instance-A"]?.[SYNC_RING_BUFFER_SIZE - 1]?.targetId, "act_burst_39");

    // 4. Verify multi-instance concurrent writers (A + D) merge per-instance rings without clobbering
    //    AND expired entries (TTL) are never phantom-replayed on later writes.
    const instanceC = new UserSyncEventHub("instance-C", 10, 40);
    const instanceD = new UserSyncEventHub("instance-D", 10, 40);
    instanceC.attachBridge({ db: mockDb, store: mockStore });
    instanceD.attachBridge({ db: mockDb, store: mockStore });
    const cReceived: UserSyncEvent[] = [];
    const unsubC = instanceC.subscribe("carol", e => cReceived.push(e));
    // Both A and D emit for carol in the same coalescing window
    instanceA.emit("carol", { type: "action_delete", itemId: "from_A" });
    instanceD.emit("carol", { type: "action_delete", itemId: "from_D" });
    await new Promise(resolve => setTimeout(resolve, 30));
    const carolIds = cReceived.filter(e => e.type === "action_delete").map(e => (e as { itemId: string }).itemId).sort();
    assert.deepEqual(carolIds, ["from_A", "from_D"], "Multi-instance rings must merge without clobbering");

    // Let instanceD's 40ms TTL expire, reconnect a fresh observer C2, and emit a new event on D -> old delete must NOT replay
    await new Promise(resolve => setTimeout(resolve, 55));
    const c2Received: UserSyncEvent[] = [];
    const instanceC2 = new UserSyncEventHub("instance-C2", 10, 40);
    instanceC2.attachBridge({ db: mockDb, store: mockStore });
    const unsubC2 = instanceC2.subscribe("carol", e => c2Received.push(e));
    instanceD.emit("carol", { type: "preferences_update", preferences: fakePrefs });
    await new Promise(resolve => setTimeout(resolve, 30));
    assert.deepEqual(c2Received.map(e => e.type), ["preferences_update"], "Expired ring entries must never phantom-replay");
    unsubC();
    unsubC2();
    instanceC.detachBridge();
    instanceC2.detachBridge();
    instanceD.detachBridge();

    // 5. Verify listenerEpoch cancels stale pre-disconnect hydrations after disconnect/reconnect
    let releaseSlowHydration!: () => void;
    const slowHydrationGate = new Promise<void>(resolve => { releaseSlowHydration = resolve; });
    const slowStore = {
      ...mockStore,
      getActionItem: async (_uid: string, id: string) => {
        if (id === "act_stale_epoch") {
          await slowHydrationGate;
          return { ...fakeItem, id: "act_stale_epoch" };
        }
        return mockStore.getActionItem(_uid, id);
      },
    } as unknown as DataStore;
    const epochHub = new UserSyncEventHub("instance-epoch", 0);
    epochHub.attachBridge({ db: mockDb, store: slowStore });
    const epochReceived1: UserSyncEvent[] = [];
    const epochReceived2: UserSyncEvent[] = [];
    const unsubEpoch1 = epochHub.subscribe("bob", e => epochReceived1.push(e));
    // Trigger remote signal for bob from instanceA while epoch 1 is active
    instanceA.emit("bob", { type: "action_upsert", item: { ...fakeItem, id: "act_stale_epoch", userId: "bob" } });
    await new Promise(resolve => setTimeout(resolve, 30));
    // Disconnect and reconnect bob BEFORE slow hydration resolves
    unsubEpoch1();
    const unsubEpoch2 = epochHub.subscribe("bob", e => epochReceived2.push(e));
    releaseSlowHydration();
    await new Promise(resolve => setTimeout(resolve, 25));
    assert.equal(epochReceived1.length, 0, "disconnected subscriber must receive zero events");
    assert.equal(epochReceived2.length, 0, "stale pre-disconnect hydration must be dropped by listenerEpoch after reconnect");
    unsubEpoch2();
    epochHub.detachBridge();

    // 6. Verify stale & legacy-null rings keys are deleted via FieldValue.delete(),
    //    revived peers and active peers are preserved, and per-flush stale deletion is bounded.
    const pruneNow = Date.now();
    docs.set("users/dave/_meta/sync_signal", {
      instanceId: "active-peer",
      type: "action_delete",
      targetId: "act_active",
      ts: pruneNow,
      seq: 1,
      rings: {
        "legacy-null-inst": null,
        "expired-dead-inst": [
          { instanceId: "expired-dead-inst", type: "action_delete", targetId: "old_1", ts: pruneNow - 5_000, seq: 1 },
        ],
        "reviving-peer": [
          { instanceId: "reviving-peer", type: "action_delete", targetId: "stale_revive", ts: pruneNow - 5_000, seq: 1 },
        ],
        "active-peer": [
          { instanceId: "active-peer", type: "action_delete", targetId: "act_active", ts: pruneNow, seq: 1 },
        ],
      },
    });
    const cleanerHub = new UserSyncEventHub("instance-cleaner", 0, 500);
    const revivingHub = new UserSyncEventHub("reviving-peer", 0, 500);
    cleanerHub.attachBridge({ db: mockDb, store: mockStore });
    revivingHub.attachBridge({ db: mockDb, store: mockStore });
    const daveEvents: UserSyncEvent[] = [];
    const unsubDave = cleanerHub.subscribe("dave", e => daveEvents.push(e));

    // reviving-peer wakes up and publishes a fresh entry BEFORE cleanerHub flushes
    revivingHub.emit("dave", { type: "action_delete", itemId: "revived_fresh" });
    await new Promise(resolve => setTimeout(resolve, 15));

    const payloadsBeforeCleaner = recordedSetPayloads.length;
    cleanerHub.emit("dave", { type: "action_delete", itemId: "cleaner_emit" });
    await new Promise(resolve => setTimeout(resolve, 15));

    const cleanerPayload = recordedSetPayloads[payloadsBeforeCleaner];
    assert.ok(cleanerPayload, "cleanerHub must have flushed a set(..., { merge: true }) write");
    const cleanerPatchRings = cleanerPayload.data.rings as Record<string, unknown>;
    assert.ok(
      isDeleteFieldValue(cleanerPatchRings["legacy-null-inst"]),
      "legacy null tombstones must be deleted with FieldValue.delete(), not literal null",
    );
    assert.ok(
      isDeleteFieldValue(cleanerPatchRings["expired-dead-inst"]),
      "expired peer rings must be deleted with FieldValue.delete()",
    );
    assert.equal("active-peer" in cleanerPatchRings, false, "active peer ring must not be patched for deletion");
    assert.equal("reviving-peer" in cleanerPatchRings, false, "revived peer ring must be un-marked and preserved");

    const daveDoc = docs.get("users/dave/_meta/sync_signal") as { rings?: Record<string, unknown> } | undefined;
    assert.ok(daveDoc?.rings);
    assert.equal("legacy-null-inst" in daveDoc.rings, false, "legacy null key must be removed from doc.rings");
    assert.equal("expired-dead-inst" in daveDoc.rings, false, "expired peer key must be removed from doc.rings");
    assert.ok(Array.isArray(daveDoc.rings["active-peer"]), "active peer ring must remain intact");
    assert.ok(Array.isArray(daveDoc.rings["reviving-peer"]), "revived peer ring must remain intact");
    assert.ok(Array.isArray(daveDoc.rings["instance-cleaner"]), "publisher own ring must remain intact");

    // 7. Verify MAX_STALE_RING_KEYS_PER_USER bounds single-flush deletes and overflow keys self-heal on next flush
    const overflowRings: Record<string, unknown> = {
      "active-cap-peer": [
        { instanceId: "active-cap-peer", type: "action_delete", targetId: "keep", ts: Date.now(), seq: 1 },
      ],
    };
    const totalOverflowStale = MAX_STALE_RING_KEYS_PER_USER + 25;
    for (let i = 0; i < totalOverflowStale; i++) {
      overflowRings[`stale-null-${i}`] = null;
    }
    docs.set("users/eve/_meta/sync_signal", {
      instanceId: "active-cap-peer",
      type: "action_delete",
      targetId: "keep",
      ts: Date.now(),
      seq: 1,
      rings: overflowRings,
    });
    const unsubEve = cleanerHub.subscribe("eve", () => {});
    const payloadsBeforeCap1 = recordedSetPayloads.length;
    cleanerHub.emit("eve", { type: "action_delete", itemId: "eve_1" });
    await new Promise(resolve => setTimeout(resolve, 15));

    const capPatch1 = recordedSetPayloads[payloadsBeforeCap1]?.data.rings as Record<string, unknown>;
    const deletedInFlush1 = Object.values(capPatch1).filter(isDeleteFieldValue).length;
    assert.equal(deletedInFlush1, MAX_STALE_RING_KEYS_PER_USER, "first flush must cap deletions at MAX_STALE_RING_KEYS_PER_USER");
    const eveDoc1 = docs.get("users/eve/_meta/sync_signal") as { rings?: Record<string, unknown> };
    const remainingStale1 = Object.keys(eveDoc1.rings || {}).filter(k => k.startsWith("stale-null-")).length;
    assert.equal(remainingStale1, 25, "remaining overflow tombstones stay queued for subsequent flush");

    cleanerHub.emit("eve", { type: "action_delete", itemId: "eve_2" });
    await new Promise(resolve => setTimeout(resolve, 15));
    const eveDoc2 = docs.get("users/eve/_meta/sync_signal") as { rings?: Record<string, unknown> };
    const remainingStale2 = Object.keys(eveDoc2.rings || {}).filter(k => k.startsWith("stale-null-")).length;
    assert.equal(remainingStale2, 0, "overflow tombstones must fully self-heal on subsequent flush");
    assert.ok(Array.isArray(eveDoc2.rings?.["active-cap-peer"]), "active peer must survive bounded cleanup");

    unsubEve();
    unsubDave();
    cleanerHub.detachBridge();
    revivingHub.detachBridge();

    // Disconnecting first subscriber on B keeps remote listener alive; last subscriber cleans it up
    unsubB1();
    assert.equal(instanceB.activeRemoteListenerCount(), 1);
    unsubB2();
    assert.equal(instanceB.activeRemoteListenerCount(), 0);
    // Double unsubscribe is idempotent
    unsubB2();
    assert.equal(instanceB.activeRemoteListenerCount(), 0);

    // Detaching bridge cleans up remaining listener on A
    instanceA.detachBridge();
    assert.equal(instanceA.activeRemoteListenerCount(), 0);
    assert.equal(snapListeners.size, 0);
    unsubA();

    assert.ok(SYNC_INSTANCE_ID.startsWith("meeker-"));
    console.log("sync-events self-check ✓");
  })().catch(err => {
    console.error(err);
    process.exit(1);
  });
}
