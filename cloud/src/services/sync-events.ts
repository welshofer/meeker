// Tenant-isolated real-time multi-device sync hub backing GET /api/events/stream (SSE).
// Keeps every open iPhone, iPad, and Duo in lockstep (< 200 ms) whenever actions, research,
// white papers, Google Slides, Google Sheets, audiobooks, or sessions change anywhere —
// including across multiple horizontally scaled Cloud Run instances via a Firestore signal bridge.
import assert from "node:assert/strict";
import crypto from "node:crypto";
import { fileURLToPath } from "node:url";
import type {} from "firebase-admin";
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

interface SyncSignalDoc {
  instanceId: string;
  type: UserSyncEventInput["type"];
  targetId: string;
  ts: number;
  seq: number;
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
  private bridgeDeps: SyncEventBridgeDeps | null = null;
  private seq = 0;

  constructor(private readonly instanceId: string = SYNC_INSTANCE_ID) {}

  attachBridge(deps: SyncEventBridgeDeps): void {
    this.detachBridge();
    this.bridgeDeps = deps;
    for (const cleanUid of this.channels.keys()) {
      this.ensureRemoteListener(cleanUid);
    }
  }

  detachBridge(): void {
    for (const timer of this.remoteRetryTimers.values()) {
      clearTimeout(timer);
    }
    this.remoteRetryTimers.clear();
    this.remoteRetryAttempts.clear();
    for (const unsub of this.remoteUnsubs.values()) {
      try {
        unsub();
      } catch {
        // Best-effort cleanup on detach
      }
    }
    this.remoteUnsubs.clear();
    this.remoteQueues.clear();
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
    const signal: SyncSignalDoc = {
      instanceId: this.instanceId,
      type: payload.type,
      targetId: extractSignalTargetId(payload),
      ts: Date.now(),
      seq,
    };
    try {
      void this.signalDocRef(deps, cleanUid)
        .set(signal, { merge: false })
        .catch(() => {});
    } catch {
      // Never fail a user request if cross-instance signal write throws synchronously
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

    let initialized = false;
    let lastSignalKey = "";
    try {
      const unsub = this.signalDocRef(deps, cleanUid).onSnapshot(
        snap => {
          this.remoteRetryAttempts.delete(cleanUid);
          if (!initialized) {
            initialized = true;
            return;
          }
          if (!snap.exists) return;
          const data = snap.data() as Partial<SyncSignalDoc> | undefined;
          if (!data || typeof data.type !== "string") return;
          if (data.instanceId === this.instanceId) return;

          const signalKey = `${data.instanceId || ""}:${data.seq ?? ""}:${data.ts ?? ""}:${data.type}:${data.targetId || ""}`;
          if (signalKey === lastSignalKey) return;
          lastSignalKey = signalKey;

          // Serialize per-user remote hydrations so delete signals never overtake in-flight upserts
          const prev = this.remoteQueues.get(cleanUid) ?? Promise.resolve();
          const next: Promise<void> = prev
            .then(() => this.hydrateAndDeliverRemote(cleanUid, deps, data))
            .catch(err => {
              console.warn("[sync-events] Remote hydration error:", err);
            })
            .finally(() => {
              if (this.remoteQueues.get(cleanUid) === next) {
                this.remoteQueues.delete(cleanUid);
              }
            });
          this.remoteQueues.set(cleanUid, next);
        },
        err => {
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
              if (this.bridgeDeps === deps && this.channels.get(cleanUid)?.size) {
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
    const timer = this.remoteRetryTimers.get(cleanUid);
    if (timer) {
      clearTimeout(timer);
      this.remoteRetryTimers.delete(cleanUid);
    }
    this.remoteRetryAttempts.delete(cleanUid);
    const unsub = this.remoteUnsubs.get(cleanUid);
    this.remoteQueues.delete(cleanUid);
    if (!unsub) return;
    this.remoteUnsubs.delete(cleanUid);
    try {
      unsub();
    } catch {
      // Ignore cleanup errors
    }
  }

  private async hydrateAndDeliverRemote(
    cleanUid: string,
    deps: SyncEventBridgeDeps,
    signal: Partial<SyncSignalDoc>,
  ): Promise<void> {
    if (this.bridgeDeps !== deps) return;
    if (!this.channels.get(cleanUid)?.size) return;

    const targetId = typeof signal.targetId === "string" ? signal.targetId.trim() : "";
    switch (signal.type) {
      case "action_upsert": {
        if (!targetId) return;
        const item = await deps.store.getActionItem(cleanUid, targetId);
        if (item && this.bridgeDeps === deps && this.channels.get(cleanUid)?.size) {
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
        if (report && this.bridgeDeps === deps && this.channels.get(cleanUid)?.size) {
          this.emitLocal(cleanUid, { type: "report_update", report });
        }
        return;
      }
      case "session_upsert": {
        if (!targetId) return;
        const session = await deps.store.getSession(cleanUid, targetId);
        if (session && this.bridgeDeps === deps && this.channels.get(cleanUid)?.size) {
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
        if (preferences && this.bridgeDeps === deps && this.channels.get(cleanUid)?.size) {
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

    const makeDocRef = (path: string) => ({
      collection: (sub: string) => ({
        doc: (id: string) => makeDocRef(`${path}/${sub}/${id}`),
      }),
      set: async (data: Record<string, unknown>) => {
        setWriteCount++;
        docs.set(path, data);
        const listeners = snapListeners.get(path);
        if (listeners) {
          for (const cb of listeners) cb({ exists: true, data: () => data });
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

    // Let async Firestore hydration microtasks flush
    await new Promise(resolve => setTimeout(resolve, 25));

    assert.equal(setWriteCount, 6);
    assert.equal(aReceived.length, 6); // zero self-echo!
    assert.equal(bReceived1.length, 6);
    assert.equal(bReceived2.length, 6);
    assert.deepEqual(
      bReceived1.map(e => e.type),
      ["action_upsert", "report_update", "session_upsert", "preferences_update", "action_delete", "session_delete"],
    );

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
