// Tenant-isolated real-time multi-device sync hub backing GET /api/events/stream (SSE).
// Keeps every open iPhone, iPad, and Duo in lockstep (< 200 ms) whenever actions, research,
// white papers, Google Slides, Google Sheets, audiobooks, or sessions change anywhere.
import assert from "node:assert/strict";
import { fileURLToPath } from "node:url";
import type { ActionItemRecord, SessionRecord, UserPreferences, WhitePaperReport } from "../types";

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

type Listener = (event: UserSyncEvent) => void;

class UserSyncEventHub {
  private readonly channels = new Map<string, Set<Listener>>();
  private seq = 0;

  emit(userId: string, payload: UserSyncEventInput): UserSyncEvent {
    const cleanUid = String(userId || "").trim();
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

  subscribe(userId: string, listener: Listener): () => void {
    const cleanUid = String(userId || "").trim();
    if (!cleanUid) return () => {};
    let set = this.channels.get(cleanUid);
    if (!set) {
      set = new Set();
      this.channels.set(cleanUid, set);
    }
    set.add(listener);
    return () => {
      const current = this.channels.get(cleanUid);
      if (!current) return;
      current.delete(listener);
      if (current.size === 0) {
        this.channels.delete(cleanUid);
      }
    };
  }

  subscriberCount(userId?: string): number {
    if (userId) return this.channels.get(userId.trim())?.size ?? 0;
    let total = 0;
    for (const set of this.channels.values()) total += set.size;
    return total;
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

if (import.meta.url && process.argv[1] === fileURLToPath(import.meta.url)) {
  const localHub = new UserSyncEventHub();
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
  console.log("sync-events self-check ✓");
}
