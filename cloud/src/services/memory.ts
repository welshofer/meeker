// Memory layer: Vertex AI Memory Bank when VERTEX_AI_AGENT_ENGINE_ID is configured,
// with graceful InMemoryMemoryService + Firestore mirror fallback for seamless onboarding.
import assert from "node:assert/strict";
import { fileURLToPath } from "node:url";
import {
  VertexAiMemoryBankService,
  InMemoryMemoryService,
  type BaseMemoryService,
  type MemoryEntry,
  type SearchMemoryResponse,
  type SingleBeforeModelCallback,
  type LlmRequest,
} from "@google/adk";
import { safeSeg } from "../utils/server-utils";
import { createEvent, createEventActions, emitAdkEvent } from "./adk-events";
import { getStore } from "./firebase";

const envProject = () => process.env.GOOGLE_CLOUD_PROJECT ?? process.env.PROJECT_ID;
const envLocation = () => process.env.VERTEX_AI_LOCATION ?? process.env.GOOGLE_CLOUD_LOCATION ?? "us-central1";

export function createMemoryBankService(config?: {
  agentEngineId?: string;
  projectId?: string;
  location?: string;
  client?: any;
}): BaseMemoryService {
  const agentEngineId = config?.agentEngineId ?? process.env.VERTEX_AI_AGENT_ENGINE_ID ?? process.env.AGENT_ENGINE_ID;
  const projectId = config?.projectId ?? envProject();
  if (!agentEngineId || !projectId) {
    return new InMemoryMemoryService();
  }
  const location = config?.location ?? envLocation();
  return new VertexAiMemoryBankService({
    agentEngineId,
    projectId,
    location,
    ...(config?.client && { client: config.client }),
  });
}

async function reasoningEngines(options: { projectId?: string; location?: string } | undefined, verb: string) {
  const { GoogleAuth } = await import("google-auth-library");
  const auth = new GoogleAuth({ scopes: ["https://www.googleapis.com/auth/cloud-platform"] });
  const token = (await (await auth.getClient()).getAccessToken()).token;
  const projectId = options?.projectId ?? envProject() ?? (await auth.getProjectId().catch(() => null)) ?? undefined;
  if (!projectId) throw new Error(`GOOGLE_CLOUD_PROJECT is required to ${verb} a Vertex AI Memory Bank.`);
  const location = options?.location ?? envLocation();
  const url = `https://${location}-aiplatform.googleapis.com/v1beta1/projects/${projectId}/locations/${location}/reasoningEngines`;
  return { token, projectId, location, url };
}

export async function createCloudMemoryBank(options?: {
  projectId?: string;
  location?: string;
  displayName?: string;
  description?: string;
}) {
  const { token, projectId, location, url } = await reasoningEngines(options, "create");
  const displayName = options?.displayName || "meeker-memory-bank";
  const res = await fetch(url, {
    method: "POST",
    headers: { Authorization: `Bearer ${token}`, "Content-Type": "application/json" },
    body: JSON.stringify({
      displayName,
      description: options?.description || "Memory Bank for Meeker iOS Voice Assistant",
      contextSpec: { memoryBankConfig: {} },
    }),
  });
  if (!res.ok) throw new Error(`Failed to create Vertex AI Memory Bank (${res.status}): ${await res.text()}`);
  const bodyJson: any = await res.json();
  const operationName = String(bodyJson.name || "");
  const agentEngineId = operationName.match(/reasoningEngines\/([^/]+)/)?.[1] ?? operationName.split("/").pop()!;
  return {
    resourceName: `projects/${projectId}/locations/${location}/reasoningEngines/${agentEngineId}`,
    agentEngineId,
    displayName,
    location,
    projectId,
  };
}

export async function listCloudMemoryBanks(options?: { projectId?: string; location?: string }) {
  const { token, url } = await reasoningEngines(options, "list");
  const res = await fetch(url, { headers: { Authorization: `Bearer ${token}` } });
  if (!res.ok) throw new Error(`Failed to list Vertex AI Memory Banks (${res.status}): ${await res.text()}`);
  const bodyJson: any = await res.json();
  return bodyJson.reasoningEngines || [];
}

let memoryServiceInstance: BaseMemoryService | null = null;
export function getMemoryService(override?: BaseMemoryService): BaseMemoryService {
  if (override) return override;
  return (memoryServiceInstance ??= createMemoryBankService());
}

export function parseSpeakerTurns(text: string): { speaker: string; text: string }[] {
  if (!text || !text.trim()) return [];
  const turns: { speaker: string; text: string }[] = [];
  let speaker = "user";
  let buffer: string[] = [];
  const flush = () => { if (buffer.length) turns.push({ speaker, text: buffer.join(" ") }); buffer = []; };
  for (const line of text.split(/\n+/).map(l => l.trim()).filter(Boolean)) {
    const m = line.match(/^(?:\[(?:Meeting:\s*)?([^\]]+)\]|([A-Za-z0-9_\s]{2,25}):)\s*(.*)$/);
    if (!m) { buffer.push(line); continue; }
    flush();
    speaker = (m[1] || m[2] || "user").trim();
    if (m[3]?.trim()) buffer.push(m[3].trim());
  }
  flush();
  return turns.length > 0 ? turns : [{ speaker: "user", text }];
}

type ServiceName = "vertex_ai" | "in_memory" | "custom";
const serviceName = (svc: BaseMemoryService): ServiceName =>
  svc instanceof VertexAiMemoryBankService ? "vertex_ai" : svc instanceof InMemoryMemoryService ? "in_memory" : "custom";

export function emitMemoryEvent(invocationId: string, summary: string, stateDelta: Record<string, unknown>) {
  emitAdkEvent(createEvent({
    author: "memory",
    invocationId,
    content: { role: "model", parts: [{ text: summary }] },
    actions: createEventActions({ stateDelta }),
  }));
}

export async function ingestTranscriptToMemoryBank(params: {
  text: string;
  sessionId?: string;
  userId?: string;
  appName?: string;
  timestamp?: string;
  memoryService?: BaseMemoryService;
}) {
  const startTime = Date.now();
  const text = (params.text || "").trim();
  const appName = params.appName || process.env.APP_NAME || "meeker";
  const userId = safeSeg(params.userId, "default_user");
  const sessionId = safeSeg(params.sessionId, "session");
  const timestamp = params.timestamp || new Date().toISOString();
  const service = params.memoryService ?? getMemoryService();
  const svc = serviceName(service);

  if (!text) throw new Error("Transcript text is required for memory ingestion.");

  const turns = parseSpeakerTurns(text);
  const events: any[] = turns.map(t => ({
    author: t.speaker || "user",
    content: { role: "user", parts: [{ text: t.text }] },
    timestamp,
  }));

  // Always mirror into Firestore/Store first so edited/new transcripts survive container cold starts
  // AND stay fresh even if Vertex AI Memory Bank experiences transient IAM or network errors.
  await getStore()
    .saveMemoryMirror({ id: `${sessionId}`, userId, sessionId, text, author: turns[0]?.speaker || "user", timestamp })
    .catch((err: any) => {
      console.warn("[memory] Firestore mirror write failed:", err?.message || err);
    });

  let vertexError: string | undefined;
  try {
    if (typeof (service as any).addEventsToMemory === "function") {
      await (service as any).addEventsToMemory({ appName, userId, sessionId, events, customMetadata: { sessionId, timestamp } });
    } else {
      await service.addSessionToMemory({ id: sessionId, appName, userId, events, state: {}, lastUpdateTime: Date.now() } as any);
    }
  } catch (err: any) {
    vertexError = err?.message || String(err);
    console.warn(`[memory] ${svc} ingest warning (Firestore mirror updated):`, vertexError);
  }

  emitMemoryEvent(sessionId, `[Memory Ingest]: ${text.slice(0, 120)}`, {
    eventType: "memory:insert",
    sessionId,
    userId,
    appName,
    status: vertexError ? "mirrored_only" : "success",
    ...(vertexError ? { warning: vertexError } : {}),
    durationMs: Date.now() - startTime,
    service: svc,
    eventCount: events.length,
  });

  return { ok: true, sessionId, userId, appName, eventCount: events.length, service: svc, ...(vertexError ? { warning: vertexError } : {}) };
}

export async function deleteSessionFromMemoryMirror(userId: string, sessionId: string): Promise<void> {
  const safeUser = safeSeg(userId, "default_user");
  const safeSession = safeSeg(sessionId, "session");
  await getStore().deleteMemoryMirror(safeUser, safeSession).catch(() => {});
  emitMemoryEvent(safeSession, `[Memory Delete]: removed mirror for ${safeSession}`, {
    eventType: "memory:delete",
    sessionId: safeSession,
    userId: safeUser,
    status: "success",
  });
}

export async function retrieveFromMemoryBank(
  query: string,
  options?: { userId?: string; appName?: string; memoryService?: BaseMemoryService },
) {
  const startTime = Date.now();
  const trimmedQuery = (query || "").trim();
  if (!trimmedQuery) throw new Error("Search query is required for memory retrieval.");

  const appName = options?.appName || process.env.APP_NAME || "meeker";
  const userId = safeSeg(options?.userId, "default_user");
  const service = options?.memoryService ?? getMemoryService();
  const svc = serviceName(service);

  const response: SearchMemoryResponse = await service.searchMemory({ appName, userId, query: trimmedQuery });
  let memories = (response.memories || []).map((m: MemoryEntry) => ({
    text: (m.content?.parts?.map((p: any) => p.text).filter(Boolean) ?? []).join("\n"),
    author: m.author || "user",
    timestamp: m.timestamp || new Date().toISOString(),
  }));

  // If Vertex Memory Bank / in-memory came back empty (e.g. cold Cloud Run instance without Memory Bank), query Firestore mirror.
  if (memories.length === 0) {
    const mirror = await getStore().searchMemoryMirror(userId, trimmedQuery, 6).catch(() => []);
    memories = mirror.map(m => ({ text: m.text, author: m.author, timestamp: m.timestamp }));
  }

  emitMemoryEvent(`retrieve-${Date.now()}`, `[Memory Retrieve]: "${trimmedQuery}" (${memories.length} matches)`, {
    eventType: "memory:retrieve",
    query: trimmedQuery,
    userId,
    appName,
    status: "success",
    durationMs: Date.now() - startTime,
    service: svc,
    count: memories.length,
  });

  return { query: trimmedQuery, memories, count: memories.length, service: svc };
}

function injectMemoryIntoUserMessage(request: LlmRequest, memories: string[]): void {
  if (!memories.length) return;
  const block = { text: `[Relevant Context from Memory Bank]:\n${memories.map(m => `- ${m}`).join("\n")}` };
  const user = request.contents?.find(c => c.role === "user") ?? request.contents?.[0];
  if (user) user.parts = [block, ...(user.parts || [])];
  else request.contents = [{ role: "user", parts: [block] }];
}

export function extractMemoryRecallQuery(text: string): string | null {
  const trimmed = typeof text === "string" ? text.trim() : "";
  if (!trimmed) return null;
  const stripFiller = (q: string, filler: string) =>
    q.trim()
      .replace(new RegExp(`^[\\s,:-]*(\\b(${filler})\\b[\\s,:-]*)+`, "i"), "")
      .replace(/^[\s,:-]+/, "")
      .replace(/[.!?]+$/, "")
      .trim();

  if (
    trimmed.length < 90 &&
    (trimmed.endsWith("?") || /^(what|who|where|when|why|how|which|remember|recall|search|find|show me|tell me|did we|do we|have we)/i.test(trimmed))
  ) {
    return stripFiller(trimmed, "by the way|hey|also|please|can you|could you");
  }

  const recallPatterns: RegExp[] = [
    /(?:(?:what|who|where|when|how|which|why)\s+(?:did|was|were|happened|is|are|we|have we|had we|do we)\b[^.!?\n]+(?:\?|$))/i,
    /(?:(?:do you\s+)?(?:remember|recall|remind me|look up|check memory|search memory)\s+(?:about|regarding|if|what|who|when|where|how|whether)?\s*[:,-]?\s*[^.!?\n]+(?:\?|$))/i,
    /(?:(?:in (?:the|our) (?:last|previous|earlier|past)\s+(?:meeting|call|session|sync|notes|discussion)|last time we (?:talked|discussed|met|spoke)|earlier we (?:decided|agreed|said))\s*[,:-]?\s*[^.!?\n]+(?:\?|$)?)/i,
    /(?:(?:what(?:'s|\s+is|\s+was)\s+(?:the\s+)?(?:status|update|decision|plan|agreement|to-do|action item)\s+(?:of|on|for|regarding)\b[^.!?\n]+(?:\?|$)?))/i,
    /(?:[^.!?\n]*\b(?:last week|last time|yesterday|earlier|previously|before|already decided|agreed upon)\b[^.!?\n]*\?)/i,
  ];
  for (const sentence of trimmed.split(/(?<=[.!?\n])\s+/)) {
    for (const pattern of recallPatterns) {
      const match = sentence.trim().match(pattern);
      const q = match && stripFiller(match[0], "hey|by the way|also|so|well|uh|um|please|can you|could you|tell me|let me know");
      if (q && q.length >= 4) return q;
    }
  }
  return null;
}

export const MEMORY_CALLBACK_RECALL_TIMEOUT_MS = Number(process.env.MEMORY_CALLBACK_RECALL_TIMEOUT_MS) || 2_500;

async function withOptionalTimeout<T>(promise: Promise<T>, timeoutMs: number): Promise<T | null> {
  if (!Number.isFinite(timeoutMs) || timeoutMs <= 0) return promise;
  let timer: ReturnType<typeof setTimeout> | undefined;
  try {
    return await Promise.race([
      promise,
      new Promise<null>((resolve) => {
        timer = setTimeout(() => resolve(null), timeoutMs);
      }),
    ]);
  } finally {
    if (timer) clearTimeout(timer);
  }
}

export const memoryBankBeforeModelCallback: SingleBeforeModelCallback = async ({ context, request }) => {
  try {
    const memoryService = context.invocationContext?.memoryService ?? getMemoryService();
    const session = context.invocationContext?.session;
    const ids = {
      sessionId: session?.id || "session",
      userId: session?.userId || "default_user",
      appName: session?.appName || "meeker",
    };
    const text = (
      context.state.get<string>("corrected") ||
      context.state.get<string>("rawText") ||
      request.contents?.[0]?.parts?.map((p: any) => p.text).filter(Boolean).join(" ") ||
      ""
    ).trim();
    if (!text) return undefined;

    // Never block intent_classifier on Vertex AI Memory Bank ingest latency; /api/live also persists
    // asynchronously after the pipeline finishes.
    void ingestTranscriptToMemoryBank({ text, ...ids, memoryService }).catch((err: any) => {
      console.warn("[memoryBankBeforeModelCallback] Async ingest warning:", err?.message || err);
    });

    const recallQuery = extractMemoryRecallQuery(text);
    if (recallQuery) {
      const found = await withOptionalTimeout(
        retrieveFromMemoryBank(recallQuery, { userId: ids.userId, appName: ids.appName, memoryService }),
        MEMORY_CALLBACK_RECALL_TIMEOUT_MS,
      );
      if (found) injectMemoryIntoUserMessage(request, found.memories.map(m => m.text));
    }
  } catch (e: any) {
    console.warn("[memoryBankBeforeModelCallback] Callback error:", e?.message || e);
  }
  return undefined;
};

if (import.meta.url && process.argv[1] === fileURLToPath(import.meta.url)) {
  (async () => {
    const svc = new InMemoryMemoryService();
    const ing = await ingestTranscriptToMemoryBank({
      text: "Alice: We chose Cloud Run for Meeker.\nYou: Awesome, with Firestore and widgets.",
      sessionId: "mem-check-1",
      userId: "u-test",
      memoryService: svc,
    });
    assert.equal(ing.ok, true);
    assert.equal(ing.eventCount, 2);

    const ret = await retrieveFromMemoryBank("Cloud Run", { userId: "u-test", memoryService: svc });
    assert.ok(ret.count >= 1);

    // Ensure Firestore/Store mirror still updates even when Vertex/custom memory service throws
    const failingSvc = {
      addEventsToMemory: async () => { throw new Error("Simulated Vertex 403"); },
      addSessionToMemory: async () => { throw new Error("Simulated Vertex 403"); },
      searchMemory: async () => ({ memories: [] }),
    } as any;
    const ingFallback = await ingestTranscriptToMemoryBank({
      text: "Updated transcript: switched Dentist to Thursday 4pm.",
      sessionId: "mem-fallback-1",
      userId: "u-fallback",
      memoryService: failingSvc,
    });
    assert.equal(ingFallback.ok, true);
    assert.ok(ingFallback.warning?.includes("Simulated Vertex 403"));
    const mirrorHit = await retrieveFromMemoryBank("Thursday", { userId: "u-fallback", memoryService: failingSvc });
    assert.equal(mirrorHit.count, 1);
    assert.ok(mirrorHit.memories[0].text.includes("Thursday 4pm"));

    // Deleting session memory mirror removes stale text from recall
    await deleteSessionFromMemoryMirror("u-fallback", "mem-fallback-1");
    const afterDelete = await retrieveFromMemoryBank("Thursday", { userId: "u-fallback", memoryService: failingSvc });
    assert.equal(afterDelete.count, 0);

    assert.equal(extractMemoryRecallQuery("What did we decide about Cloud Run last week?"), "What did we decide about Cloud Run last week");
    assert.equal(extractMemoryRecallQuery("Buy milk tomorrow"), null);

    // Before-model callback must NOT block on a slow/hung Vertex AI Memory Bank ingest
    const slowIngestSvc = {
      addEventsToMemory: () => new Promise(() => {}),
      addSessionToMemory: () => new Promise(() => {}),
      searchMemory: async () => ({ memories: [] }),
    } as any;
    const cbStart = Date.now();
    await memoryBankBeforeModelCallback({
      context: {
        invocationContext: {
          memoryService: slowIngestSvc,
          session: { id: "cb-sess", userId: "u-cb", appName: "meeker" },
        },
        state: { get: (k: string) => (k === "corrected" ? "Create a list of Meeker capabilities" : undefined) },
      } as any,
      request: { contents: [{ role: "user", parts: [{ text: "Create a list of Meeker capabilities" }] }] } as any,
    });
    assert.ok(Date.now() - cbStart < 500, "memoryBankBeforeModelCallback should not stall on slow ingest");
    console.log("memory self-check ✓");
  })();
}
