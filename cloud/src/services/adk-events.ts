// Immutable append-only ADK event hub (in-memory ring buffer + SSE subscribers + optional Firestore sync).
import assert from "node:assert/strict";
import { fileURLToPath } from "node:url";
import { createEvent, createEventActions, toStructuredEvents, EventType, type Event as AdkEvent } from "@google/adk";

export { createEvent, createEventActions, type AdkEvent };

type AdkEventListener = (event: AdkEvent) => void;
type PersistHook = (event: AdkEvent) => Promise<void>;

const STRUCTURED_TYPES: [string, EventType[]][] = [
  ["tool_call", [EventType.TOOL_CALL]],
  ["tool_result", [EventType.TOOL_RESULT]],
  ["thought", [EventType.THOUGHT]],
  ["code_exec", [EventType.CALL_CODE, EventType.CODE_RESULT]],
  ["error", [EventType.ERROR]],
  ["content", [EventType.CONTENT]],
  ["finished", [EventType.FINISHED]],
];

export function classifyAdkEventType(event: AdkEvent): string {
  const delta = (event.actions?.stateDelta || {}) as Record<string, unknown>;
  if (typeof delta.eventType === "string" && delta.eventType) return delta.eventType;
  if (event.author === "memory") {
    const retrieve = Boolean(delta.query) || event.content?.parts?.some(p => p.text?.includes("[Memory Retrieve]"));
    return retrieve ? "memory:retrieve" : "memory:insert";
  }
  const kinds = new Set(toStructuredEvents(event).map(s => s.type));
  if (event.errorCode) kinds.add(EventType.ERROR);
  for (const [name, types] of STRUCTURED_TYPES) {
    if (types.some(t => kinds.has(t))) return name;
  }
  return event.author || "agent";
}

export function extractAdkEventUserId(event: AdkEvent): string | undefined {
  const uid = (event.actions?.stateDelta as Record<string, unknown> | undefined)?.userId;
  return typeof uid === "string" && uid.trim().length > 0 ? uid : undefined;
}

export interface AdkEventFilterOptions {
  type?: string;
  author?: string;
  status?: string;
  search?: string;
  sessionId?: string;
  userId?: string;
  limit?: number;
}

const MAX_HISTORY = 400;

export class AdkEventStream {
  private listeners = new Set<AdkEventListener>();
  private history: AdkEvent[] = [];
  private persistHook: PersistHook | null = null;

  setPersistHook(hook: PersistHook | null): void {
    this.persistHook = hook;
  }

  emit(event: AdkEvent, userId?: string): AdkEvent {
    let tagged = event;
    if (userId && !extractAdkEventUserId(event)) {
      const existingDelta = (event.actions?.stateDelta || {}) as Record<string, unknown>;
      tagged = {
        ...event,
        actions: {
          ...(event.actions || createEventActions()),
          stateDelta: { ...existingDelta, userId },
        },
      };
    }
    this.history.unshift(tagged);
    if (this.history.length > MAX_HISTORY) this.history.length = MAX_HISTORY;
    if (this.persistHook) {
      this.persistHook(tagged).catch(err => console.warn("[adk-events] Persist hook failed:", err?.message || err));
    }
    for (const listener of this.listeners) {
      try { listener(tagged); } catch (err) { console.warn("[adk-events] Listener error:", err); }
    }
    return tagged;
  }

  subscribe(listener: AdkEventListener, options?: { userId?: string }): () => void {
    const scoped: AdkEventListener = options?.userId
      ? (event) => {
          if (extractAdkEventUserId(event) === options.userId) listener(event);
        }
      : listener;
    this.listeners.add(scoped);
    return () => { this.listeners.delete(scoped); };
  }

  getEvents(o: AdkEventFilterOptions = {}): AdkEvent[] {
    const isError = (e: AdkEvent) => Boolean(e.errorCode) || (e.actions?.stateDelta as any)?.status === "error";
    const q = o.search?.trim().toLowerCase();
    const out = this.history.filter(e =>
      (!o.userId || extractAdkEventUserId(e) === o.userId) &&
      (!o.type || o.type === "all" || classifyAdkEventType(e) === o.type) &&
      (!o.author || o.author === "all" || e.author === o.author) &&
      (o.status !== "error" || isError(e)) &&
      (o.status !== "success" || !isError(e)) &&
      (!o.sessionId || e.invocationId === o.sessionId || (e.actions?.stateDelta as any)?.sessionId === o.sessionId) &&
      (!q || JSON.stringify(e).toLowerCase().includes(q)),
    );
    return o.limit && o.limit > 0 ? out.slice(0, o.limit) : out;
  }

  clear(userId?: string): void {
    if (userId) {
      this.history = this.history.filter(e => extractAdkEventUserId(e) !== userId);
    } else {
      this.history = [];
    }
  }
}

const stream = new AdkEventStream();

export const setAdkEventPersistHook = (hook: PersistHook | null) => stream.setPersistHook(hook);
export const emitAdkEvent = (event: AdkEvent, userId?: string) => stream.emit(event, userId);
export const subscribeToAdkEvents = (listener: AdkEventListener, options?: { userId?: string }) =>
  stream.subscribe(listener, options);
export const getAdkEvents = (options?: AdkEventFilterOptions) => stream.getEvents(options);
export const clearAdkEvents = (userId?: string) => stream.clear(userId);

if (import.meta.url && process.argv[1] === fileURLToPath(import.meta.url)) {
  const s = new AdkEventStream();
  const aliceLive: AdkEvent[] = [];
  const unsubAlice = s.subscribe(e => aliceLive.push(e), { userId: "alice" });

  s.emit(createEvent({
    id: "evt-alice",
    author: "memory",
    invocationId: "sess-1",
    timestamp: Date.now(),
    content: { role: "model", parts: [{ text: "[Memory Insert]" }] },
    actions: createEventActions({ stateDelta: { eventType: "memory:insert", status: "success", sessionId: "sess-1" } }),
  }), "alice");

  s.emit(createEvent({
    id: "evt-bob",
    author: "intent_classifier",
    invocationId: "sess-2",
    timestamp: Date.now(),
    content: { role: "model", parts: [{ text: "Bob private secret" }] },
    actions: createEventActions({ stateDelta: { status: "success" } }),
  }), "bob");

  s.emit(createEvent({
    id: "evt-unscoped",
    author: "system",
    invocationId: "sys-1",
    timestamp: Date.now(),
    content: { role: "model", parts: [{ text: "Unscoped internal event" }] },
  }));

  unsubAlice();

  assert.equal(s.getEvents({ userId: "alice" }).length, 1);
  assert.equal(s.getEvents({ userId: "alice" })[0].id, "evt-alice");
  assert.equal(s.getEvents({ userId: "bob" }).length, 1);
  assert.equal(s.getEvents({ userId: "bob" })[0].id, "evt-bob");
  assert.equal(aliceLive.length, 1);
  assert.equal(aliceLive[0].id, "evt-alice");
  assert.equal(classifyAdkEventType(s.getEvents({ userId: "alice" })[0]), "memory:insert");

  // Tenant-scoped clear removes only alice's events and leaves bob's intact.
  s.clear("alice");
  assert.equal(s.getEvents({ userId: "alice" }).length, 0);
  assert.equal(s.getEvents({ userId: "bob" }).length, 1);

  console.log("adk-events self-check ✓");
}
