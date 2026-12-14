// Meeker Cloud Run Server — Express + Google ADK + Vertex AI Memory Bank + Firebase/Firestore + Widget APIs.
import crypto from "node:crypto";
import express from "express";
import cors from "cors";
import { z } from "zod";
import { setLogLevel, LogLevel } from "@google/adk";
import { MODEL, askAgent, groundedSearcher, audioTranscriber, memoryAnswerer, dailyBriefingSynthesizer } from "./agents/agents";
import { runOrchestrator, type Stage } from "./agents/orchestrator";
import {
  MAX_AUDIO_BASE64_CHARS,
  MAX_QUERY_CHARS,
  MAX_TRANSCRIPT_CHARS,
  type ResearchDepth,
  SlidingWindowRateLimiter,
  applySecurityHeaders,
  buildOpenApiSpec,
  buildResearchPrompt,
  cleanJsonString,
  computeCompaction,
  computeMemoryArchiveStats,
  deriveSessionTitle,
  formatQuickCaptureSpokenSummary,
  formatStructuredRequestLog,
  isAutoExecutable,
  isOriginAllowed,
  localGreetingForTimeZone,
  normalizeAudioMimeType,
  normalizeRequestId,
  parseAllowedOrigins,
  rankPriorityTasks,
  safeSeg,
  splitTiers,
  stripSpeakerLabels,
} from "./utils/server-utils";
import {
  briefSlidesReportIdForItem,
  getAuthContext,
  hydrateResearchArtifacts,
  initFirebaseAndStore,
  verifyAnonymousFirebaseToken,
  verifyFirebaseAuth,
} from "./services/firebase";
import {
  deleteSessionFromMemoryMirror,
  ingestTranscriptToMemoryBank,
  retrieveFromMemoryBank,
  emitMemoryEvent,
} from "./services/memory";
import {
  WORKSPACE_ACTIONS,
  detectCalendarConflicts,
  gcalCreateEvent,
  gcalDeleteEvent,
  gcalListEvents,
  gcalUpdateEvent,
  gtasksCreateTask,
  gtasksDeleteTask,
  gtasksSetCompleted,
  gtasksUpdateTask,
} from "./services/workspace-tools";
import { transcribeWithCloudStt, DEFAULT_MAX_SPEAKERS } from "./services/cloud-stt";
import {
  CURATED_MEEKER_VOICES,
  LIVE_MODEL,
  attachLiveCoPilotWebSocket,
} from "./services/live-copilot";
import {
  MAX_TTS_INPUT_CHARS,
  TTS_MODEL,
  synthesizeSpeechWav,
} from "./services/tts";
import {
  DEEP_RESEARCH_AGENT,
  WHITEPAPER_AUTHOR_MODEL,
  WHITEPAPER_DIAGRAM_MODEL,
  WHITEPAPER_IMAGE_MODEL,
  buildWhitePaperZipBundle,
  regenerateSingleWhitePaperAsset,
  resolveGroundingSources,
  startWhitePaperJob,
  whitePaperIdForItem,
} from "./services/whitepaper";
import { normalizeReportStyle, renderWhitePaperStandaloneHTML } from "./services/report-html";
import {
  FULL_AUDIO_ASSET_ID,
  exportWhitePaperToGoogleDocs,
  startFullWhitePaperAudioJob,
} from "./services/whitepaper-extras";
import { startGoogleSlidesJob } from "./services/slides-studio";
import {
  createEvent,
  createEventActions,
  emitAdkEvent,
  getAdkEvents,
  clearAdkEvents,
  subscribeToAdkEvents,
} from "./services/adk-events";
import type { ActionItemRecord, DailyBriefing, PlanPayload } from "./types";

setLogLevel(LogLevel.WARN);

const app = express();
app.disable("x-powered-by");
app.use((req, res, next) => {
  applySecurityHeaders((k, v) => res.setHeader(k, v), false);
  const requestId = normalizeRequestId(req.header("x-request-id"), crypto.randomUUID());
  res.setHeader("X-Request-Id", requestId);
  const startMs = Date.now();
  res.on("finish", () => {
    const cleanPath = (req.originalUrl || req.url || "/").split("?")[0];
    if (cleanPath === "/healthz" || cleanPath === "/api/health") return;
    const log = formatStructuredRequestLog({
      requestId,
      method: req.method,
      path: cleanPath,
      status: res.statusCode,
      latencyMs: Date.now() - startMs,
    });
    console.log(JSON.stringify(log));
  });
  next();
});
const allowedOrigins = parseAllowedOrigins(process.env.ALLOWED_ORIGINS);
app.use(cors({
  origin: (origin, callback) => {
    if (isOriginAllowed(origin, allowedOrigins)) {
      callback(null, true);
    } else {
      callback(null, false);
    }
  },
}));
app.use(express.json({ limit: "15mb" }));

const { store, firebaseReady } = initFirebaseAndStore();
const PORT = Number(process.env.PORT) || 8080;

function parseOr400<T>(schema: z.ZodType<T>, body: unknown, res: express.Response): T | null {
  const parsed = schema.safeParse(body);
  if (parsed.success) return parsed.data;
  const issue = parsed.error.issues[0];
  res.status(400).json({ error: `${issue?.path?.join(".") || "input"}: ${issue?.message || "Invalid payload"}` });
  return null;
}

const emitTool = (name: string, stateDelta: Record<string, unknown>, text?: string) =>
  emitAdkEvent(createEvent({
    author: name,
    invocationId: `${name}-${Date.now()}`,
    content: { role: "model", parts: [{ text: text || name }] },
    actions: createEventActions({ stateDelta }),
  }));

// ---- Public health & discovery endpoints -----------------------------------

const startedAtMs = Date.now();
const healthPayload = () => ({
  ok: true,
  service: "meeker-cloud",
  version: "1.5.0",
  store: store.backend,
  firebaseReady,
  model: MODEL,
  liveModel: LIVE_MODEL,
  ttsModel: TTS_MODEL,
  uptimeSeconds: Math.floor((Date.now() - startedAtMs) / 1000),
  memoryRssMb: Math.round((process.memoryUsage().rss / (1024 * 1024)) * 10) / 10,
  timestamp: new Date().toISOString(),
});

app.get("/healthz", (_req, res) => { res.json(healthPayload()); });
app.get("/api/health", (_req, res) => { res.json(healthPayload()); });
app.get("/api/openapi.json", (_req, res) => { res.json(buildOpenApiSpec(MODEL)); });

app.get("/api/config", (_req, res) => {
  res.json({
    service: "meeker-cloud",
    model: MODEL,
    liveModel: LIVE_MODEL,
    ttsModel: TTS_MODEL,
    whitePaperAuthorModel: WHITEPAPER_AUTHOR_MODEL,
    whitePaperImageModel: WHITEPAPER_IMAGE_MODEL,
    whitePaperDiagramModel: WHITEPAPER_DIAGRAM_MODEL,
    deepResearchAgent: DEEP_RESEARCH_AGENT,
    liveWebsocketPath: "/ws/live",
    voices: CURATED_MEEKER_VOICES,
    store: store.backend,
    firebaseReady,
    projectId: process.env.GOOGLE_CLOUD_PROJECT || process.env.FIREBASE_PROJECT_ID || null,
    location: process.env.GOOGLE_CLOUD_LOCATION || "global",
    agentEngineId: process.env.VERTEX_AI_AGENT_ENGINE_ID || null,
    googleIosClientId: process.env.GOOGLE_IOS_CLIENT_ID || null,
    sandboxAuthEnabled: process.env.ALLOW_SANDBOX_AUTH === "true" || process.env.NODE_ENV !== "production",
  });
});

app.get("/api/slides/media/:token", async (req, res) => {
  const token = String(req.params.token || "").trim();
  if (!/^[a-f0-9]{48}$/.test(token)) {
    res.status(404).end();
    return;
  }
  try {
    const entry = await store.getEphemeralSlideMediaToken(token);
    if (!entry) {
      res.status(404).end();
      return;
    }
    const blob = await store.getWhitePaperAssetBlob(entry.userId, entry.reportId, entry.assetId);
    if (!blob || !blob.data.length) {
      res.status(404).end();
      return;
    }
    res.setHeader("Content-Type", blob.mimeType || "image/jpeg");
    res.setHeader("Cache-Control", "private, max-age=300");
    res.status(200).send(blob.data);
  } catch (err: any) {
    console.warn("[slides-media] Fetch failed:", err?.message || err);
    res.status(500).end();
  }
});

// ---- Protected user routes -------------------------------------------------

const api = express.Router();
api.use((_req, res, next) => {
  applySecurityHeaders((k, v) => res.setHeader(k, v), true);
  next();
});
api.use(verifyFirebaseAuth);

const aiLimiter = new SlidingWindowRateLimiter(Number(process.env.AI_RATE_LIMIT_PER_MIN) || 60, 60_000);
const aiRateLimit: express.RequestHandler = (req, res, next) => {
  const { userId } = getAuthContext(req);
  const result = aiLimiter.consume(userId);
  res.setHeader("X-RateLimit-Limit", String(result.limit));
  res.setHeader("X-RateLimit-Remaining", String(result.remaining));
  res.setHeader("X-RateLimit-Reset", String(result.resetEpochSeconds));
  if (!result.allowed) {
    res.setHeader("Retry-After", String(result.retryAfterSeconds));
    res.status(429).json({
      error: `Rate limit exceeded. Retry in ${result.retryAfterSeconds}s.`,
      retryAfterSeconds: result.retryAfterSeconds,
    });
    return;
  }
  next();
};

const LiveSchema = z.object({
  text: z.string().min(1).max(MAX_TRANSCRIPT_CHARS),
  currentLocalTime: z.string().max(64).optional(),
  liveSummary: z.string().max(MAX_TRANSCRIPT_CHARS).optional(),
  withPlan: z.boolean().optional(),
  withProof: z.boolean().optional(),
  reconcileEdits: z.boolean().optional(),
  sessionId: z.string().max(64).optional(),
});

async function cleanupExternalWorkspaceItem(
  item: Pick<ActionItemRecord, "kind" | "externalId">,
  googleAccessToken?: string,
): Promise<string | undefined> {
  if (!googleAccessToken || googleAccessToken === "sandbox" || !item.externalId || item.externalId.startsWith("sandbox-")) {
    return undefined;
  }
  try {
    if (item.kind === "calendarEvent") await gcalDeleteEvent(googleAccessToken, item.externalId);
    else if (item.kind === "task") await gtasksDeleteTask(googleAccessToken, item.externalId);
    return undefined;
  } catch (err: any) {
    const msg = err?.message || "Remote Google Workspace item could not be deleted.";
    console.warn("[workspace] Delete warning:", msg);
    return msg;
  }
}

async function updateExternalWorkspaceItem(
  item: ActionItemRecord,
  googleAccessToken?: string,
): Promise<string | undefined> {
  if (!googleAccessToken || googleAccessToken === "sandbox" || !item.externalId || item.externalId.startsWith("sandbox-")) {
    return undefined;
  }
  try {
    if (item.kind === "calendarEvent" && item.status === "scheduled") {
      await gcalUpdateEvent(googleAccessToken, item.externalId, {
        title: item.title,
        description: item.notes,
        start: item.start || new Date().toISOString(),
        end: item.end,
        allDay: item.allDay,
        timeZone: item.timeZone,
      });
    } else if (item.kind === "task" && item.status === "created") {
      await gtasksUpdateTask(googleAccessToken, item.externalId, {
        title: item.title,
        notes: item.notes,
        dueDate: item.dueDate,
      });
    }
    return undefined;
  } catch (err: any) {
    const msg = err?.message || "Remote Google Workspace item could not be updated.";
    console.warn("[workspace] Update warning:", msg);
    return msg;
  }
}

// Streaming NDJSON pipeline (Scribant's core live voice-to-action loop) + Firestore & Memory sync
api.post("/live", aiRateLimit, async (req, res) => {
  const data = parseOr400(LiveSchema, req.body, res);
  if (!data) return;
  const { userId, googleAccessToken } = getAuthContext(req);
  const sessionId = safeSeg(data.sessionId, `sess_${Date.now()}`);

  res.setHeader("Content-Type", "application/x-ndjson");
  res.setHeader("Cache-Control", "no-cache");
  res.flushHeaders();
  let clientClosed = false;
  req.on("close", () => { clientClosed = true; });
  const send = (obj: unknown) => {
    if (!clientClosed && !res.writableEnded) {
      res.write(JSON.stringify(obj) + "\n");
    }
  };

  try {
    const stages = new Set<Stage>();
    if (data.withProof) stages.add("proof");
    stages.add("summary");
    if (data.withPlan !== false) stages.add("plan");

    let latestSummary = data.liveSummary || "";
    let latestPlan: PlanPayload | undefined;
    let latestCorrected: string | undefined;

    await runOrchestrator({
      stages,
      text: data.text,
      refISO: data.currentLocalTime || new Date().toISOString(),
      liveSummary: data.liveSummary,
      sessionId,
      userId,
      onStage: (stage, payload) => {
        if (stage === "proof" && payload?.corrected) latestCorrected = payload.corrected;
        if (stage === "summary" && typeof payload?.summary === "string") latestSummary = payload.summary;
        if (stage === "plan" && payload?.plan) latestPlan = payload.plan;
        send({ stage, sessionId, ...payload });
      },
    });

    // Persist session + synced action items to Firestore/Store and sync edited/pruned items back to Google Workspace.
    const effectiveTranscript = latestCorrected || data.text;
    let syncedItems: ActionItemRecord[] = [];
    const didRunPlan = data.withPlan !== false;
    if (didRunPlan) {
      const planToSync: PlanPayload = latestPlan ?? {
        ideasSummary: "",
        calendarEvents: [],
        tasks: [],
        searchQueries: [],
      };
      const syncRes = await store.syncPlanActionItemsDetailed(userId, sessionId, planToSync, {
        reconcileEdits: Boolean(data.reconcileEdits),
        transcriptText: effectiveTranscript,
      });
      syncedItems = syncRes.items;
      await Promise.all([
        ...syncRes.prunedExternal.map(item => cleanupExternalWorkspaceItem(item, googleAccessToken)),
        ...syncRes.refinedExternal.map(item => updateExternalWorkspaceItem(item, googleAccessToken)),
      ]);
    } else {
      syncedItems = await store.listActionItems(userId, { sessionId });
    }

    const compaction = computeCompaction(data.text, latestSummary);
    const existingSession = await store.getSession(userId, sessionId);
    await store.upsertSession({
      id: sessionId,
      userId,
      title: deriveSessionTitle(effectiveTranscript, latestPlan?.ideasSummary || existingSession?.ideasSummary),
      rawText: data.text,
      correctedText: latestCorrected,
      liveSummary: latestSummary,
      ideasSummary: latestPlan?.ideasSummary ?? existingSession?.ideasSummary ?? "",
      actionItemIds: syncedItems.filter(i => i.status !== "dismissed").map(i => i.id),
      compactionRatio: compaction.ratioPercent,
      wordCount: data.text.trim().split(/\s+/).length,
      createdAt: existingSession?.createdAt || new Date().toISOString(),
      updatedAt: new Date().toISOString(),
    });
    if (didRunPlan) {
      // ALWAYS emit synced (even when empty) so the client drops server-pruned pending/stale items.
      send({ stage: "synced", sessionId, actionItems: syncedItems, compaction });
    }
    ingestTranscriptToMemoryBank({ text: effectiveTranscript, sessionId, userId }).catch(() => {});
  } catch (error: any) {
    send({ stage: "fatal", error: error?.message || "Live pipeline failed." });
  } finally {
    if (!res.writableEnded) res.end();
  }
});

const AnalyzeSchema = z.object({
  text: z.string().min(1).max(MAX_TRANSCRIPT_CHARS),
  currentLocalTime: z.string().max(64).optional(),
  liveSummary: z.string().max(MAX_TRANSCRIPT_CHARS).optional(),
  sessionId: z.string().max(64).optional(),
  includeSummary: z.boolean().optional(),
  reconcileEdits: z.boolean().optional(),
});

api.post("/analyze", aiRateLimit, async (req, res) => {
  const data = parseOr400(AnalyzeSchema, req.body, res);
  if (!data) return;
  const { userId, googleAccessToken } = getAuthContext(req);
  const sessionId = safeSeg(data.sessionId, `sess_${Date.now()}`);

  try {
    const stages = new Set<Stage>(["plan"]);
    if (data.includeSummary) stages.add("summary");

    const { plan, summary, errors } = await runOrchestrator({
      stages,
      text: data.text,
      refISO: data.currentLocalTime || new Date().toISOString(),
      liveSummary: data.liveSummary,
      sessionId,
      userId,
    });
    if (errors.plan) {
      res.status(502).json({ error: errors.plan });
      return;
    }

    const parsed: PlanPayload = {
      ideasSummary: plan?.ideasSummary || "",
      calendarEvents: plan?.calendarEvents || [],
      tasks: plan?.tasks || [],
      searchQueries: plan?.searchQueries || [],
    };

    // Optional real-time Google Calendar conflict enrichment when user's Workspace token is supplied.
    if (googleAccessToken && parsed.calendarEvents.length > 0) {
      try {
        const now = new Date();
        const horizon = new Date(now.getTime() + 14 * 86_400_000);
        const remoteEvents = await gcalListEvents(googleAccessToken, now.toISOString(), horizon.toISOString());
        for (const evt of parsed.calendarEvents) {
          const hits = detectCalendarConflicts(evt, remoteEvents);
          if (hits.length > 0) {
            evt.conflictWarning = `Overlaps with "${hits[0].title}"`;
          }
        }
      } catch (e: any) {
        console.warn("[analyze] Conflict check skipped:", e?.message || e);
      }
    }

    const syncRes = await store.syncPlanActionItemsDetailed(userId, sessionId, parsed, {
      reconcileEdits: Boolean(data.reconcileEdits),
      transcriptText: data.text,
    });
    await Promise.all([
      ...syncRes.prunedExternal.map(item => cleanupExternalWorkspaceItem(item, googleAccessToken)),
      ...syncRes.refinedExternal.map(item => updateExternalWorkspaceItem(item, googleAccessToken)),
    ]);
    const actionItems = syncRes.items;
    const liveSum = summary || data.liveSummary || "";
    const compaction = computeCompaction(data.text, liveSum);
    const session = await store.upsertSession({
      id: sessionId,
      userId,
      title: deriveSessionTitle(data.text, parsed.ideasSummary),
      rawText: data.text,
      liveSummary: liveSum,
      ideasSummary: parsed.ideasSummary,
      actionItemIds: actionItems.filter(i => i.status !== "dismissed").map(i => i.id),
      compactionRatio: compaction.ratioPercent,
      wordCount: data.text.trim().split(/\s+/).length,
      createdAt: (await store.getSession(userId, sessionId))?.createdAt || new Date().toISOString(),
      updatedAt: new Date().toISOString(),
    });
    ingestTranscriptToMemoryBank({ text: data.text, sessionId, userId }).catch(() => {});

    res.json({ sessionId, session, plan: parsed, actionItems, compaction });
  } catch (error: any) {
    res.status(500).json({ error: error?.message || "Analysis failed" });
  }
});

const ProofSchema = z.object({ text: z.string().min(1).max(MAX_TRANSCRIPT_CHARS) });

api.post("/transcribe-correct", aiRateLimit, async (req, res) => {
  const data = parseOr400(ProofSchema, req.body, res);
  if (!data) return;
  const { userId } = getAuthContext(req);
  try {
    const { proof, errors } = await runOrchestrator({
      stages: new Set<Stage>(["proof"]),
      text: data.text,
      refISO: new Date().toISOString(),
      userId,
    });
    if (errors.proof) {
      res.status(502).json({ error: errors.proof });
      return;
    }
    res.json({
      corrected: proof?.corrected ?? data.text,
      corrections: proof?.corrections ?? [],
      words: proof?.words ?? [],
    });
  } catch (error: any) {
    res.status(500).json({ error: error?.message || "Proofread failed" });
  }
});

const AudioSchema = z.object({
  audio: z.string().min(1).max(MAX_AUDIO_BASE64_CHARS),
  mimeType: z.string().max(100).optional(),
  enableDiarization: z.boolean().optional(),
  maxSpeakers: z.number().min(1).max(8).optional(),
});

api.post("/transcribe-audio", aiRateLimit, async (req, res) => {
  const data = parseOr400(AudioSchema, req.body, res);
  if (!data) return;
  const cleanMime = normalizeAudioMimeType(data.mimeType);
  if (!cleanMime) {
    res.status(400).json({ error: "mimeType: Unsupported audio MIME type" });
    return;
  }
  const { userId } = getAuthContext(req);
  try {
    const cleanAudio = data.audio.replace(/^data:audio\/[^;]+;base64,/, "").trim();
    if (cleanAudio.length < 50) {
      res.json({ text: "", provider: "none", speakerCount: 0, turns: [] });
      return;
    }

    if (data.enableDiarization) {
      try {
        const cloudResult = await transcribeWithCloudStt(cleanAudio, {
          mimeType: cleanMime,
          enableDiarization: true,
          minSpeakers: 1,
          maxSpeakers: data.maxSpeakers ?? DEFAULT_MAX_SPEAKERS,
        });
        res.json({
          text: cloudResult.text,
          provider: "google_cloud_stt",
          speakerCount: cloudResult.speakerCount,
          turns: cloudResult.speakerTurns.map(({ speaker, text, startMs, endMs }) => ({ speaker, text, startMs, endMs })),
        });
        return;
      } catch (err: any) {
        console.warn("[transcribe-audio] Cloud STT fallback to Gemini:", err?.message || err);
      }
    }

    const { text } = await askAgent(audioTranscriber, [{ inlineData: { mimeType: cleanMime, data: cleanAudio } }], { userId });
    res.json({
      text: data.enableDiarization ? stripSpeakerLabels(text) : text.trim(),
      provider: "gemini",
      ...(data.enableDiarization ? { degraded: true } : {}),
    });
  } catch (error: any) {
    res.status(500).json({ error: error?.message || "Audio transcription failed" });
  }
});

const SearchSchema = z.object({
  query: z.string().min(1).max(MAX_QUERY_CHARS),
  depth: z.enum(["brief", "deep", "compare"]).optional(),
});

function extractUniqueGroundingSources(grounding: any): Array<{ uri: string; title: string }> {
  const seen = new Set<string>();
  const out: Array<{ uri: string; title: string }> = [];
  for (const chunk of grounding?.groundingChunks ?? []) {
    const uri = chunk?.web?.uri;
    if (!uri || seen.has(uri)) continue;
    seen.add(uri);
    out.push({ uri, title: chunk.web.title || uri });
  }
  return out;
}

api.post("/search", aiRateLimit, async (req, res) => {
  const data = parseOr400(SearchSchema, req.body, res);
  if (!data) return;
  const { userId } = getAuthContext(req);
  const depth = data.depth ?? "brief";
  try {
    const response = await askAgent(
      groundedSearcher,
      buildResearchPrompt(data.query, depth),
      { userId },
    );
    const rawSources = extractUniqueGroundingSources(response.grounding);
    const sources = await resolveGroundingSources(rawSources, 12);
    const { condensed, inDepth } = splitTiers(response.text || "");
    res.json({ query: data.query, depth, condensed, inDepth, sources });
  } catch (error: any) {
    res.status(500).json({ error: error?.message || "Grounded search failed" });
  }
});

// ---- Publication White Paper Studio (Deep Research + Nano Banana Visuals + Exact SVG Charts) ----

const StartWhitePaperSchema = z.object({
  style: z.enum(["editorial", "consulting", "academic", "technical", "minimalist"]).optional(),
  query: z.string().min(1).max(MAX_QUERY_CHARS).optional(),
});

api.post("/research/:itemId/whitepaper", aiRateLimit, async (req, res) => {
  const data = parseOr400(StartWhitePaperSchema, req.body || {}, res);
  if (!data) return;
  const { userId } = getAuthContext(req);
  const itemId = safeSeg(req.params.itemId, "item");

  let item = await store.getActionItem(userId, itemId);
  if (!item && data.query) {
    const now = new Date().toISOString();
    item = await store.upsertActionItem({
      id: itemId,
      userId,
      sessionId: "whitepaper",
      kind: "searchQuery",
      title: data.query.trim(),
      notes: "",
      status: "pending",
      uncertain: false,
      explicitCommand: true,
      createdAt: now,
      updatedAt: now,
    });
  }
  if (!item) {
    res.status(404).json({ error: "Research action item not found" });
    return;
  }
  if (item.kind !== "searchQuery") {
    res.status(400).json({ error: "White paper generation requires a research item" });
    return;
  }

  try {
    const started = await startWhitePaperJob({
      store,
      userId,
      item,
      style: data.style,
    });
    res.status(202).json({
      ok: true,
      report: started.report,
      item: started.item,
    });
  } catch (error: any) {
    res.status(500).json({ error: error?.message || "Could not start white paper generation" });
  }
});

api.get("/research/reports", async (req, res) => {
  const { userId } = getAuthContext(req);
  const limit = Math.min(100, Math.max(1, Number(req.query.limit) || 20));
  const reports = await store.listWhitePaperReports(userId, limit);
  res.json({ reports });
});

api.get("/research/reports/:reportId", async (req, res) => {
  const { userId } = getAuthContext(req);
  const rawId = safeSeg(req.params.reportId, "wp");
  let report = await store.getWhitePaperReport(userId, rawId);
  if (!report && !rawId.startsWith("wp_")) {
    report = await store.getWhitePaperReport(userId, whitePaperIdForItem(rawId));
  }
  if (!report) {
    res.status(404).json({ error: "White paper report not found" });
    return;
  }
  res.json({ report });
});

api.get("/research/reports/:reportId/assets/:assetId", async (req, res) => {
  const { userId } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "wp");
  const assetId = safeSeg(req.params.assetId, "asset");
  const blob = await store.getWhitePaperAssetBlob(userId, reportId, assetId);
  if (!blob) {
    res.status(404).json({ error: "White paper asset not found" });
    return;
  }
  res.setHeader("Content-Type", blob.mimeType);
  res.setHeader("Cache-Control", "private, max-age=86400");
  res.setHeader("Content-Disposition", `inline; filename="${blob.fileName.replace(/"/g, "")}"`);
  res.status(200).send(blob.data);
});

const RegenerateAssetSchema = z.object({
  direction: z.string().max(500).optional(),
});

api.post("/research/reports/:reportId/assets/:assetId/regenerate", aiRateLimit, async (req, res) => {
  const data = parseOr400(RegenerateAssetSchema, req.body || {}, res);
  if (!data) return;
  const { userId } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "wp");
  const assetId = safeSeg(req.params.assetId, "asset");
  try {
    const result = await regenerateSingleWhitePaperAsset({
      store,
      userId,
      reportId,
      assetId,
      direction: data.direction,
    });
    res.json({ ok: true, report: result.report, asset: result.asset });
  } catch (error: any) {
    const status = /not found/i.test(String(error?.message)) ? 404 : 500;
    res.status(status).json({ error: error?.message || "Asset regeneration failed" });
  }
});

api.get("/research/reports/:reportId/html", async (req, res) => {
  const { userId } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "wp");
  const report = await store.getWhitePaperReport(userId, reportId);
  if (!report) {
    res.status(404).json({ error: "White paper report not found" });
    return;
  }
  const style = normalizeReportStyle(typeof req.query.style === "string" ? req.query.style : report.style);
  const blobs = [];
  for (const a of report.assets) {
    const b = await store.getWhitePaperAssetBlob(userId, reportId, a.id);
    if (b) blobs.push(b);
  }
  const html = renderWhitePaperStandaloneHTML(report, blobs, style);
  res.setHeader("Content-Type", "text/html; charset=utf-8");
  res.status(200).send(html);
});

api.get("/research/reports/:reportId/bundle.zip", async (req, res) => {
  const { userId } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "wp");
  const style = typeof req.query.style === "string" ? normalizeReportStyle(req.query.style) : undefined;
  try {
    const bundle = await buildWhitePaperZipBundle({ store, userId, reportId, style });
    res.setHeader("Content-Type", "application/zip");
    res.setHeader("Content-Disposition", `attachment; filename="${bundle.fileName.replace(/"/g, "")}"`);
    res.status(200).send(bundle.buffer);
  } catch (error: any) {
    const status = /not found/i.test(String(error?.message)) ? 404 : 500;
    res.status(status).json({ error: error?.message || "Could not build white paper archive" });
  }
});

const ExportGoogleDocSchema = z.object({
  style: z.enum(["editorial", "consulting", "academic", "technical", "minimalist"]).optional(),
  accessToken: z.string().min(10).optional(),
});

api.post("/research/reports/:reportId/google-doc", aiRateLimit, async (req, res) => {
  const data = parseOr400(ExportGoogleDocSchema, req.body || {}, res);
  if (!data) return;
  const { userId, googleAccessToken } = getAuthContext(req);
  const token = data.accessToken || googleAccessToken;
  if (!token || token === "sandbox") {
    res.status(401).json({
      error: "Connect your Google account in Meeker Settings to save white papers directly to Google Drive.",
      code: "GOOGLE_AUTH_REQUIRED",
    });
    return;
  }
  const reportId = safeSeg(req.params.reportId, "wp");
  try {
    const result = await exportWhitePaperToGoogleDocs({
      store,
      userId,
      reportId,
      googleAccessToken: token,
      style: data.style,
    });
    res.status(200).json({ ok: true, ...result });
  } catch (error: any) {
    const msg = String(error?.message || "Google Docs export failed");
    console.warn(`[google-doc] Failed for ${reportId} (user=${userId}):`, msg);
    if (/not found/i.test(msg)) {
      res.status(404).json({ error: msg });
      return;
    }
    if (/403|forbidden|insufficient.*scope|permission/i.test(msg)) {
      res.status(403).json({ error: msg, code: "GOOGLE_DRIVE_PERMISSION" });
      return;
    }
    if (/401|invalid credentials|unauthenticated/i.test(msg)) {
      res.status(401).json({ error: msg, code: "GOOGLE_AUTH_REQUIRED" });
      return;
    }
    res.status(500).json({ error: msg });
  }
});

const FallbackWhitePaperSchema = z.object({
  actionItemId: z.string().max(120).optional(),
  query: z.string().max(600).optional(),
  title: z.string().min(1).max(400),
  subtitle: z.string().max(600).optional(),
  abstract: z.string().max(8_000).optional(),
  keyMetrics: z.array(z.object({
    label: z.string().max(160),
    value: z.string().max(160),
    note: z.string().max(300).optional(),
  })).max(8).optional(),
  markdown: z.string().min(40).max(200_000),
  sources: z.array(z.object({
    uri: z.string().max(1_000),
    title: z.string().max(400),
  })).max(60).optional(),
  style: z.enum(["editorial", "consulting", "academic", "technical", "minimalist"]).optional(),
  wordCount: z.number().int().min(1).max(200_000).optional(),
  estimatedReadMinutes: z.number().int().min(1).max(600).optional(),
});

const FullAudioSchema = z.object({
  voiceName: z.string().max(40).optional(),
  force: z.boolean().optional(),
  fallbackReport: FallbackWhitePaperSchema.optional(),
});

const GoogleSlidesSchema = z.object({
  style: z.enum(["editorial", "consulting", "academic", "technical", "minimalist"]).optional(),
  accessToken: z.string().min(10).optional(),
  force: z.boolean().optional(),
  fallbackReport: FallbackWhitePaperSchema.optional(),
});

api.post("/research/reports/:reportId/google-slides", aiRateLimit, async (req, res) => {
  const data = parseOr400(GoogleSlidesSchema, req.body || {}, res);
  if (!data) return;
  const { userId, googleAccessToken } = getAuthContext(req);
  const token = data.accessToken || googleAccessToken;
  if (!token || token === "sandbox") {
    res.status(401).json({
      error: "Connect your Google account in Meeker Settings to create and save Google Slides.",
      code: "GOOGLE_AUTH_REQUIRED",
    });
    return;
  }
  const reportId = safeSeg(req.params.reportId, "wp");
  const rawHost = String(req.get("x-forwarded-host") || req.get("host") || "").split(",")[0].trim();
  const rawProto = String(req.get("x-forwarded-proto") || req.protocol || "https").split(",")[0].trim();
  const effectiveProto = rawHost.endsWith(".run.app") ? "https" : rawProto;
  const publicBaseUrl = process.env.PUBLIC_BASE_URL
    || (rawHost ? `${effectiveProto}://${rawHost}` : "http://127.0.0.1:8080");

  try {
    const report = await startGoogleSlidesJob({
      store,
      userId,
      reportId,
      googleAccessToken: token,
      publicBaseUrl,
      style: data.style,
      force: data.force,
      fallbackReport: data.fallbackReport,
    });
    res.status(202).json({ ok: true, report });
  } catch (error: any) {
    const msg = String(error?.message || "Could not start Google Slides studio");
    console.warn(`[google-slides] Failed for ${reportId} (user=${userId}):`, msg);
    const status = /not found/i.test(msg) ? 404 : /wait until/i.test(msg) ? 409 : 500;
    res.status(status).json({ error: msg });
  }
});

api.post("/research/reports/:reportId/audio", aiRateLimit, async (req, res) => {
  const data = parseOr400(FullAudioSchema, req.body || {}, res);
  if (!data) return;
  const { userId } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "wp");
  try {
    const report = await startFullWhitePaperAudioJob({
      store,
      userId,
      reportId,
      voiceName: data.voiceName,
      force: data.force,
      fallbackReport: data.fallbackReport,
    });
    res.status(report.fullAudioStatus === "completed" ? 200 : 202).json({
      ok: true,
      report,
    });
  } catch (error: any) {
    const msg = String(error?.message || "Could not start full white paper narration");
    console.warn(`[full-audio] Failed for ${reportId} (user=${userId}):`, msg);
    const status = /not found/i.test(msg) ? 404 : /wait until/i.test(msg) ? 409 : 500;
    res.status(status).json({ error: msg });
  }
});

// ---- Account Migration (Anonymous -> Google Sign-In) -----------------------

const MergeAnonymousSchema = z.object({
  previousFirebaseIdToken: z.string().min(10).max(8_000),
});

api.post("/account/merge-anonymous", async (req, res) => {
  const data = parseOr400(MergeAnonymousSchema, req.body || {}, res);
  if (!data) return;
  const { userId } = getAuthContext(req);
  const prev = await verifyAnonymousFirebaseToken(data.previousFirebaseIdToken);
  if (!prev.ok) {
    res.status(prev.status).json({ error: prev.error });
    return;
  }
  if (prev.userId === userId) {
    res.json({
      ok: true,
      merged: { sessionsMerged: 0, actionsMerged: 0, reportsMerged: 0, assetsMerged: 0, memoriesMerged: 0 },
    });
    return;
  }
  try {
    const merged = await store.mergeAccountData(prev.userId, userId);
    console.log(`[account] Merged anonymous ${prev.userId} -> ${userId}:`, merged);
    res.json({ ok: true, merged });
  } catch (error: any) {
    console.error(`[account] Merge failed ${prev.userId} -> ${userId}:`, error?.message || error);
    res.status(500).json({ error: error?.message || "Account merge failed" });
  }
});

api.get("/research/reports/:reportId/audio/download", async (req, res) => {
  const { userId } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "wp");
  const report = await store.getWhitePaperReport(userId, reportId);
  if (!report) {
    res.status(404).json({ error: "White paper report not found" });
    return;
  }
  const assetId = report.fullAudioAssetId || FULL_AUDIO_ASSET_ID;
  const blob = await store.getWhitePaperAssetBlob(userId, reportId, assetId);
  if (!blob) {
    res.status(404).json({ error: "Full white paper audio has not been generated yet" });
    return;
  }
  res.setHeader("Content-Type", blob.mimeType);
  res.setHeader("Cache-Control", "private, max-age=86400");
  res.setHeader("Content-Length", String(blob.data.length));
  res.setHeader("Content-Disposition", `attachment; filename="${blob.fileName.replace(/"/g, "")}"`);
  if (report.fullAudioDurationSeconds) {
    res.setHeader("X-Meeker-Audio-Duration", String(report.fullAudioDurationSeconds));
  }
  res.status(200).send(blob.data);
});

// ---- Memory Bank Endpoints -------------------------------------------------

const MemoryIngestSchema = z.object({
  text: z.string().min(1).max(MAX_TRANSCRIPT_CHARS),
  sessionId: z.string().max(64).optional(),
  timestamp: z.string().max(64).optional(),
});

api.post("/memory/ingest", aiRateLimit, async (req, res) => {
  const data = parseOr400(MemoryIngestSchema, req.body, res);
  if (!data) return;
  const { userId } = getAuthContext(req);
  try {
    const result = await ingestTranscriptToMemoryBank({
      text: data.text,
      sessionId: safeSeg(data.sessionId, `mem_${Date.now()}`),
      userId,
      timestamp: data.timestamp,
    });
    res.json(result);
  } catch (error: any) {
    res.status(500).json({ error: error?.message || "Memory ingest failed" });
  }
});

const handleMemoryRetrieve = async (req: express.Request, res: express.Response) => {
  const rawQuery = String((req.method === "POST" ? req.body?.query : req.query?.query) || "").trim();
  if (!rawQuery) {
    res.status(400).json({ error: "query is required" });
    return;
  }
  if (rawQuery.length > MAX_QUERY_CHARS) {
    res.status(400).json({ error: `query must be <= ${MAX_QUERY_CHARS} characters` });
    return;
  }
  const { userId } = getAuthContext(req);
  try {
    const result = await retrieveFromMemoryBank(rawQuery, { userId });
    let answer: string | null = null;
    if (result.memories.length > 0) {
      try {
        const ctx = result.memories.map((m, i) => `[Memory ${i + 1} (${m.timestamp})]: ${m.text}`).join("\n\n");
        const ans = await askAgent(
          memoryAnswerer,
          `User Question: "${rawQuery}"\n\nPast Recorded Memories:\n${ctx}\n\nAnswer directly in 1-2 clear sentences.`,
          { userId },
        );
        answer = ans.text.trim() || null;
        if (answer) {
          emitMemoryEvent(`answer-${Date.now()}`, `[Memory Answer]: ${answer}`, {
            eventType: "memory:retrieve", userId, query: rawQuery, answer, status: "success",
          });
        }
      } catch (e: any) {
        console.warn("[memory] Synthesis skipped:", e?.message || e);
      }
    }
    res.json({ ok: true, answer, ...result });
  } catch (error: any) {
    res.status(500).json({ error: error?.message || "Memory retrieval failed" });
  }
};
api.get("/memory/retrieve", aiRateLimit, handleMemoryRetrieve);
api.post("/memory/retrieve", aiRateLimit, handleMemoryRetrieve);

api.get("/memory/stats", async (req, res) => {
  const { userId } = getAuthContext(req);
  try {
    const [sessions, actionItems] = await Promise.all([
      store.listSessions(userId, 200),
      store.listActionItems(userId),
    ]);
    const stats = computeMemoryArchiveStats(
      sessions,
      actionItems,
      Boolean(process.env.VERTEX_AI_AGENT_ENGINE_ID),
    );
    res.json(stats);
  } catch (error: any) {
    res.status(500).json({ error: error?.message || "Failed to compute memory stats" });
  }
});

// ---- Widget, Siri & Interactive Action Endpoints ---------------------------

// Ultra-fast payload tailored for iOS WidgetKit timelines & Lock Screen widgets.
api.get("/widget/snapshot", async (req, res) => {
  const { userId } = getAuthContext(req);
  try {
    const snapshot = await store.buildWidgetSnapshot(userId);
    res.json(snapshot);
  } catch (error: any) {
    res.status(500).json({ error: error?.message || "Failed to build widget snapshot" });
  }
});

const QuickCaptureSchema = z.object({
  text: z.string().min(1).max(MAX_TRANSCRIPT_CHARS),
  currentLocalTime: z.string().max(64).optional(),
  source: z.enum(["widget", "siri", "shortcut", "app"]).optional(),
});

// One-shot capture from Siri / Widget / Shortcuts: extracts plan, runs consent gate, returns spoken summary.
api.post("/widget/quick-capture", aiRateLimit, async (req, res) => {
  const data = parseOr400(QuickCaptureSchema, req.body, res);
  if (!data) return;
  const { userId, googleAccessToken } = getAuthContext(req);
  const sessionId = `quick_${Date.now()}`;

  try {
    const prefs = await store.getPreferences(userId);
    const { plan, summary, errors } = await runOrchestrator({
      stages: new Set<Stage>(["summary", "plan"]),
      text: data.text,
      refISO: data.currentLocalTime || new Date().toISOString(),
      sessionId,
      userId,
    });
    if (errors.plan) {
      res.status(502).json({ error: errors.plan });
      return;
    }

    const parsed: PlanPayload = {
      ideasSummary: plan?.ideasSummary || "",
      calendarEvents: plan?.calendarEvents || [],
      tasks: plan?.tasks || [],
      searchQueries: plan?.searchQueries || [],
    };
    const items = await store.syncPlanActionItems(userId, sessionId, parsed);

    // Apply user's autonomy consent gate for eligible items.
    const autoExecuted: ActionItemRecord[] = [];
    for (const item of items) {
      if (!isAutoExecutable(item, prefs.autonomyMode, prefs.allowUncertain)) continue;
      const updated = await executeActionItemRecord(item, googleAccessToken);
      if (updated) autoExecuted.push(updated);
    }

    await store.upsertSession({
      id: sessionId,
      userId,
      title: deriveSessionTitle(data.text, parsed.ideasSummary),
      rawText: data.text,
      liveSummary: summary || "",
      ideasSummary: parsed.ideasSummary,
      actionItemIds: items.map(i => i.id),
      wordCount: data.text.trim().split(/\s+/).length,
      createdAt: new Date().toISOString(),
      updatedAt: new Date().toISOString(),
    });
    ingestTranscriptToMemoryBank({ text: data.text, sessionId, userId }).catch(() => {});

    const refreshedItems = await store.listActionItems(userId, { sessionId });
    const snapshot = await store.buildWidgetSnapshot(userId);

    const taskCount = refreshedItems.filter(i => i.kind === "task").length;
    const eventCount = refreshedItems.filter(i => i.kind === "calendarEvent").length;
    const searchCount = refreshedItems.filter(i => i.kind === "searchQuery").length;
    const firstSearchAnswer = autoExecuted.find(i => i.kind === "searchQuery" && i.condensedAnswer)?.condensedAnswer;
    const spokenSummary = formatQuickCaptureSpokenSummary({
      eventCount,
      taskCount,
      searchCount,
      autoExecutedCount: autoExecuted.length,
      firstSearchAnswer,
    });

    res.json({ ok: true, sessionId, spokenSummary, actionItems: refreshedItems, autoExecutedCount: autoExecuted.length, snapshot });
  } catch (error: any) {
    res.status(500).json({ error: error?.message || "Quick capture failed" });
  }
});

async function executeActionItemRecord(
  item: ActionItemRecord,
  googleAccessToken?: string,
  researchDepth: ResearchDepth = "brief",
): Promise<ActionItemRecord | null> {
  const isSandbox = !googleAccessToken || googleAccessToken === "sandbox";
  const isDeletedOrUndone = async () => {
    const latest = await store.getActionItem(item.userId, item.id);
    if (!latest || latest.status === "dismissed" || latest.status === "undone") {
      return { aborted: true as const, latest };
    }
    return { aborted: false as const, latest };
  };

  try {
    if (item.kind === "calendarEvent") {
      const externalId = isSandbox
        ? `sandbox-evt-${Date.now()}`
        : await gcalCreateEvent(googleAccessToken!, {
            title: item.title,
            description: item.notes,
            start: item.start || new Date().toISOString(),
            end: item.end,
            allDay: item.allDay,
            timeZone: item.timeZone,
          });
      // Guard against concurrent delete/dismiss while Google Calendar API was in flight.
      const check = await isDeletedOrUndone();
      if (check.aborted) {
        await cleanupExternalWorkspaceItem({ kind: "calendarEvent", externalId }, googleAccessToken);
        return check.latest;
      }
      emitTool("workspace_tools", { eventType: "tool_result", userId: item.userId, toolName: "create_calendar_event", status: "success", itemId: item.id });
      return await store.updateActionItem(item.userId, item.id, { status: "scheduled", externalId, error: undefined });
    }
    if (item.kind === "task") {
      const externalId = isSandbox
        ? `sandbox-task-${Date.now()}`
        : await gtasksCreateTask(googleAccessToken!, {
            title: item.title,
            notes: item.notes,
            dueDate: item.dueDate,
          });
      const check = await isDeletedOrUndone();
      if (check.aborted) {
        await cleanupExternalWorkspaceItem({ kind: "task", externalId }, googleAccessToken);
        return check.latest;
      }
      emitTool("workspace_tools", { eventType: "tool_result", userId: item.userId, toolName: "create_task", status: "success", itemId: item.id });
      return await store.updateActionItem(item.userId, item.id, { status: "created", externalId, error: undefined });
    }
    if (item.kind === "searchQuery") {
      const response = await askAgent(
        groundedSearcher,
        buildResearchPrompt(item.title, researchDepth),
        { userId: item.userId },
      );
      // Guard against concurrent delete/dismiss while Gemini grounded search was running (5-15s).
      const check = await isDeletedOrUndone();
      if (check.aborted) {
        return check.latest;
      }
      const rawSources = extractUniqueGroundingSources(response.grounding);
      const sources = await resolveGroundingSources(rawSources, 12);
      const { condensed, inDepth } = splitTiers(response.text || "");
      return await store.updateActionItem(item.userId, item.id, {
        status: "completed",
        condensedAnswer: condensed,
        detailedAnswer: inDepth,
        sources,
        error: undefined,
      });
    }
    return item;
  } catch (err: any) {
    const check = await isDeletedOrUndone();
    if (check.aborted) return check.latest;
    return await store.updateActionItem(item.userId, item.id, { status: "failed", error: err?.message || String(err) });
  }
}

// Sessions & Action Items CRUD (drives iOS Inbox, Today, Memory History, and Widgets)
api.get("/sessions", async (req, res) => {
  const { userId } = getAuthContext(req);
  const limit = Math.min(100, Number(req.query.limit) || 30);
  res.json({ sessions: await store.listSessions(userId, limit) });
});

api.get("/sessions/:id", async (req, res) => {
  const { userId } = getAuthContext(req);
  const session = await store.getSession(userId, req.params.id);
  if (!session) { res.status(404).json({ error: "Session not found" }); return; }
  const actionItems = await store.listActionItems(userId, { sessionId: session.id });
  res.json({ session, actionItems });
});

const PatchSessionSchema = z.object({
  title: z.string().trim().min(1).max(120).optional(),
  ideasSummary: z.string().max(10_000).optional(),
  liveSummary: z.string().max(MAX_TRANSCRIPT_CHARS).optional(),
  rawText: z.string().min(1).max(MAX_TRANSCRIPT_CHARS).optional(),
  correctedText: z.string().max(MAX_TRANSCRIPT_CHARS).optional(),
}).strict();

api.patch("/sessions/:id", async (req, res) => {
  const data = parseOr400(PatchSessionSchema, req.body || {}, res);
  if (!data) return;
  const { userId } = getAuthContext(req);
  const patch: Record<string, any> = { ...data };
  if (typeof data.rawText === "string") {
    patch.wordCount = data.rawText.trim().split(/\s+/).filter(Boolean).length;
    if (data.correctedText === undefined) {
      patch.correctedText = undefined;
    }
  }
  const updated = await store.updateSession(userId, req.params.id, patch);
  if (!updated) { res.status(404).json({ error: "Session not found" }); return; }
  const updatedText = (data.correctedText || data.rawText || "").trim();
  if (updatedText) {
    ingestTranscriptToMemoryBank({ text: updatedText, sessionId: updated.id, userId }).catch(() => {});
  }
  res.json({ session: updated });
});

api.delete("/sessions/:id", async (req, res) => {
  const { userId, googleAccessToken } = getAuthContext(req);
  const sessionId = req.params.id;
  await store.deleteSession(userId, sessionId);
  await deleteSessionFromMemoryMirror(userId, sessionId);

  const cascade = req.query.cascadeActions === "true" || req.query.cascadeActions === "1";
  const linked = await store.listActionItems(userId, { sessionId });
  const toRemove = cascade
    ? linked.filter(i => i.status !== "completed")
    : linked.filter(i => i.status === "pending");

  for (const item of toRemove) {
    await cleanupExternalWorkspaceItem(item, googleAccessToken);
    if (item.status === "pending") {
      await store.deleteActionItem(userId, item.id);
    } else {
      await store.updateActionItem(userId, item.id, { status: "dismissed", externalId: undefined });
    }
  }

  res.json({
    ok: true,
    removedActionsCount: toRemove.length,
    snapshot: await store.buildWidgetSnapshot(userId),
  });
});

api.get("/actions", async (req, res) => {
  const { userId } = getAuthContext(req);
  const items = await store.listActionItems(userId, {
    status: typeof req.query.status === "string" ? req.query.status : undefined,
    kind: typeof req.query.kind === "string" ? req.query.kind : undefined,
    sessionId: typeof req.query.sessionId === "string" ? req.query.sessionId : undefined,
  });
  const hasActiveResearch = items.some(
    i => i.kind === "searchQuery" && i.status !== "dismissed" && i.status !== "undone",
  );
  if (hasActiveResearch) {
    const reports = await store.listWhitePaperReports(userId, 100).catch(() => []);
    res.json({ actionItems: hydrateResearchArtifacts(items, reports) });
    return;
  }
  res.json({ actionItems: items });
});

const CreateActionSchema = z.object({
  id: z.string().min(1).max(64).optional(),
  kind: z.enum(["calendarEvent", "task", "searchQuery"]),
  title: z.string().min(1).max(300),
  notes: z.string().max(10_000).optional(),
  start: z.string().max(64).optional(),
  end: z.string().max(64).optional(),
  allDay: z.boolean().optional(),
  timeZone: z.string().max(64).optional(),
  dueDate: z.string().max(32).optional(),
  sessionId: z.string().max(64).optional(),
  priority: z.enum(["low", "normal", "high", "urgent"]).optional(),
  tags: z.array(z.string().min(1).max(32)).max(12).optional(),
  status: z.enum(["pending", "scheduled", "created", "completed"]).optional(),
});

api.post("/actions", async (req, res) => {
  const data = parseOr400(CreateActionSchema, req.body, res);
  if (!data) return;
  const { userId } = getAuthContext(req);
  const now = new Date().toISOString();
  const item: ActionItemRecord = {
    id: safeSeg(data.id, `act_${crypto.randomUUID().slice(0, 12)}`),
    userId,
    sessionId: data.sessionId || "manual",
    kind: data.kind,
    title: data.title,
    notes: data.notes || "",
    status: data.status || "pending",
    start: data.start,
    end: data.end,
    allDay: data.allDay,
    timeZone: data.timeZone,
    dueDate: data.dueDate,
    priority: data.priority,
    tags: data.tags,
    uncertain: false,
    explicitCommand: true,
    createdAt: now,
    updatedAt: now,
  };
  res.status(201).json({ item: await store.upsertActionItem(item) });
});

const PatchActionSchema = z.object({
  title: z.string().min(1).max(300).optional(),
  notes: z.string().max(10_000).optional(),
  start: z.string().max(64).optional(),
  end: z.string().max(64).optional(),
  allDay: z.boolean().optional(),
  timeZone: z.string().max(64).optional(),
  dueDate: z.string().max(32).optional(),
  pinned: z.boolean().optional(),
  priority: z.enum(["low", "normal", "high", "urgent"]).optional(),
  tags: z.array(z.string().min(1).max(32)).max(12).optional(),
  status: z.enum(["pending", "scheduled", "created", "completed", "undone", "dismissed"]).optional(),
  conflictWarning: z.string().max(500).optional(),
}).strict();

api.patch("/actions/:id", async (req, res) => {
  const data = parseOr400(PatchActionSchema, req.body || {}, res);
  if (!data) return;
  const { userId, googleAccessToken } = getAuthContext(req);
  const existing = await store.getActionItem(userId, req.params.id);
  if (!existing) { res.status(404).json({ error: "Action item not found" }); return; }

  let workspaceWarning: string | undefined;
  const isRemoving = data.status === "dismissed" || data.status === "undone";
  if (isRemoving) {
    workspaceWarning = await cleanupExternalWorkspaceItem(existing, googleAccessToken);
  }

  const patchToApply: Partial<ActionItemRecord> = isRemoving
    ? {
        ...data,
        externalId: undefined,
        ...(data.status === "dismissed"
          ? {
              condensedAnswer: undefined,
              detailedAnswer: undefined,
              sources: undefined,
              whitePaperId: undefined,
              whitePaperStatus: undefined,
              whitePaperStage: undefined,
              whitePaperProgress: undefined,
              whitePaperFigureCount: undefined,
              whitePaperWordCount: undefined,
              googleDocUrl: undefined,
              googleSlidesUrl: undefined,
              googleSlidesStatus: undefined,
              googleSlidesProgress: undefined,
              googleSlidesCount: undefined,
              fullAudioStatus: undefined,
              fullAudioProgress: undefined,
              fullAudioDurationSeconds: undefined,
              error: undefined,
            }
          : {}),
      }
    : data;

  if (data.status === "dismissed") {
    if (existing.whitePaperId) {
      await store.deleteWhitePaperReport(userId, existing.whitePaperId).catch(() => {});
    }
    if (existing.kind === "searchQuery") {
      await store.deleteWhitePaperReport(userId, briefSlidesReportIdForItem(existing.id)).catch(() => {});
    }
  }

  const updated = await store.updateActionItem(userId, req.params.id, patchToApply);
  if (!updated) { res.status(404).json({ error: "Action item not found" }); return; }

  if (data.status === "dismissed") {
    // Also clean up any active same-session duplicates with matching kind + title and prune session.actionItemIds
    // so split-brain duplicates can never linger in Firestore or Memory sessions.
    const removedIds = new Set<string>([updated.id]);
    if (existing.sessionId) {
      const siblings = await store.listActionItems(userId, { sessionId: existing.sessionId }).catch(() => []);
      const normTitle = existing.title.trim().toLowerCase();
      for (const sib of siblings) {
        if (
          sib.id !== updated.id &&
          sib.kind === existing.kind &&
          sib.status !== "dismissed" &&
          sib.title.trim().toLowerCase() === normTitle
        ) {
          await cleanupExternalWorkspaceItem(sib, googleAccessToken);
          await store.updateActionItem(userId, sib.id, { status: "dismissed", externalId: undefined });
          removedIds.add(sib.id);
        }
      }
      const sess = await store.getSession(userId, existing.sessionId).catch(() => null);
      if (sess && sess.actionItemIds.some(id => removedIds.has(id))) {
        await store.updateSession(userId, existing.sessionId, {
          actionItemIds: sess.actionItemIds.filter(id => !removedIds.has(id)),
        }).catch(() => {});
      }
    }
  }

  console.log(`[actions] PATCH ${updated.id} user=${userId} status=${updated.status} title=${JSON.stringify(updated.title)}`);

  const fieldsChanged =
    data.title !== undefined ||
    data.notes !== undefined ||
    data.start !== undefined ||
    data.end !== undefined ||
    data.allDay !== undefined ||
    data.timeZone !== undefined ||
    data.dueDate !== undefined;
  if (!isRemoving && fieldsChanged && (updated.status === "scheduled" || updated.status === "created")) {
    workspaceWarning = await updateExternalWorkspaceItem(updated, googleAccessToken);
  }

  res.json({
    item: updated,
    ...(workspaceWarning ? { workspaceWarning } : {}),
    snapshot: await store.buildWidgetSnapshot(userId),
  });
});

const ApproveActionSchema = z.object({
  accessToken: z.string().max(4096).optional(),
  depth: z.enum(["brief", "deep", "compare"]).optional(),
});

api.post("/actions/:id/approve", async (req, res) => {
  const data = parseOr400(ApproveActionSchema, req.body || {}, res);
  if (!data) return;
  const { userId, googleAccessToken } = getAuthContext(req);
  const item = await store.getActionItem(userId, req.params.id);
  if (!item) { res.status(404).json({ error: "Action item not found" }); return; }
  const token = data.accessToken || googleAccessToken;
  const updated = await executeActionItemRecord(item, token, data.depth ?? "brief");
  res.json({ ok: true, item: updated, snapshot: await store.buildWidgetSnapshot(userId) });
});

api.post("/actions/:id/complete", async (req, res) => {
  const { userId, googleAccessToken } = getAuthContext(req);
  const item = await store.getActionItem(userId, req.params.id);
  if (!item) { res.status(404).json({ error: "Action item not found" }); return; }
  const completed = req.body?.completed !== false;
  const token = (req.body?.accessToken as string | undefined) || googleAccessToken;
  if (token && token !== "sandbox" && item.kind === "task" && item.externalId && !item.externalId.startsWith("sandbox-")) {
    await gtasksSetCompleted(token, item.externalId, completed).catch(e => console.warn("[complete] Google sync failed:", e?.message));
  }
  const nextStatus = completed ? "completed" : item.externalId ? "created" : "pending";
  const updated = await store.updateActionItem(userId, item.id, { status: nextStatus });
  console.log(`[actions] COMPLETE ${item.id} user=${userId} status=${nextStatus} title=${JSON.stringify(item.title)}`);
  res.json({ ok: true, item: updated, snapshot: await store.buildWidgetSnapshot(userId) });
});

api.post("/actions/:id/undo", async (req, res) => {
  const { userId, googleAccessToken } = getAuthContext(req);
  const item = await store.getActionItem(userId, req.params.id);
  if (!item) { res.status(404).json({ error: "Action item not found" }); return; }
  const token = (req.body?.accessToken as string | undefined) || googleAccessToken;
  let workspaceWarning: string | undefined;
  if (token && token !== "sandbox" && item.externalId && !item.externalId.startsWith("sandbox-")) {
    try {
      if (item.kind === "calendarEvent") await gcalDeleteEvent(token, item.externalId);
      else if (item.kind === "task") await gtasksDeleteTask(token, item.externalId);
    } catch (err: any) {
      workspaceWarning = err?.message || "Remote Google Workspace item could not be deleted.";
      console.warn("[undo] Google Workspace delete warning:", workspaceWarning);
    }
  }
  const updated = await store.updateActionItem(userId, item.id, { status: "undone", externalId: undefined });
  console.log(`[actions] UNDO ${item.id} user=${userId} title=${JSON.stringify(item.title)}`);
  res.json({
    ok: true,
    item: updated,
    ...(workspaceWarning ? { workspaceWarning } : {}),
    snapshot: await store.buildWidgetSnapshot(userId),
  });
});

api.delete("/actions/:id", async (req, res) => {
  const { userId, googleAccessToken } = getAuthContext(req);
  const existing = await store.getActionItem(userId, req.params.id);
  let workspaceWarning: string | undefined;
  if (existing) {
    workspaceWarning = await cleanupExternalWorkspaceItem(existing, googleAccessToken);
    if (existing.whitePaperId) {
      await store.deleteWhitePaperReport(userId, existing.whitePaperId).catch(() => {});
    }
    if (existing.kind === "searchQuery") {
      await store.deleteWhitePaperReport(userId, briefSlidesReportIdForItem(existing.id)).catch(() => {});
    }
  }
  await store.deleteActionItem(userId, req.params.id);
  if (existing?.sessionId) {
    const sess = await store.getSession(userId, existing.sessionId).catch(() => null);
    if (sess && sess.actionItemIds.includes(req.params.id)) {
      await store.updateSession(userId, existing.sessionId, {
        actionItemIds: sess.actionItemIds.filter(id => id !== req.params.id),
      }).catch(() => {});
    }
  }
  console.log(`[actions] DELETE ${req.params.id} user=${userId}`);
  res.json({
    ok: true,
    ...(workspaceWarning ? { workspaceWarning } : {}),
    snapshot: await store.buildWidgetSnapshot(userId),
  });
});

// Direct Workspace action executor (compatible with Scribant's /api/execute contract, including Drive/Docs/Sheets)
const ExecuteSchema = z.object({
  kind: z.string(),
  item: z.record(z.string(), z.unknown()).optional(),
  accessToken: z.string().optional(),
  action: z.enum(["execute", "delete"]).optional(),
  id: z.string().optional(),
});

api.post("/execute", async (req, res) => {
  const data = parseOr400(ExecuteSchema, req.body, res);
  if (!data) return;
  const { googleAccessToken } = getAuthContext(req);
  const token = data.accessToken || googleAccessToken;
  const isSandbox = !token || token === "sandbox";

  try {
    if (data.action === "delete") {
      if (!isSandbox && data.id) {
        if (data.kind === "create_calendar_event") await gcalDeleteEvent(token!, data.id);
        else if (data.kind === "create_task") await gtasksDeleteTask(token!, data.id);
      }
      res.json({ ok: true });
      return;
    }

    const action = WORKSPACE_ACTIONS[data.kind];
    if (!action) { res.status(400).json({ error: `Unknown workspace action "${data.kind}".` }); return; }
    const parsed = action.parameters.safeParse(data.item || {});
    if (!parsed.success) { res.status(400).json({ error: parsed.error.issues[0]?.message || "Invalid action item" }); return; }

    if (isSandbox) {
      res.json({ id: `sandbox-${data.kind}-${Date.now()}`, mode: "sandbox" });
      return;
    }
    const result = await action.run(token!, parsed.data);
    const id = String(result.eventId ?? result.taskId ?? result.folderId ?? result.fileId ?? `id-${Date.now()}`);
    res.json({ id, mode: "google_api" });
  } catch (error: any) {
    res.status(500).json({ error: error?.message || "Workspace execution failed" });
  }
});

// Daily Briefing (synthesizes schedule, tasks, conflicts, and pending approvals)
api.get("/daily-briefing", aiRateLimit, async (req, res) => {
  const { userId, googleAccessToken } = getAuthContext(req);
  try {
    const [items, prefs] = await Promise.all([
      store.listActionItems(userId),
      store.getPreferences(userId),
    ]);
    const now = new Date();
    const greeting = localGreetingForTimeZone(now, prefs.timeZone);

    const active = items.filter(i => i.status !== "dismissed" && i.status !== "undone");
    const pendingApprovals = active.filter(i => i.status === "pending");
    const upcomingEvents = active
      .filter(i => i.kind === "calendarEvent")
      .sort((a, b) => (a.start || "").localeCompare(b.start || ""))
      .slice(0, 6);
    const priorityTasks = rankPriorityTasks(
      active.filter(i => i.kind === "task" && i.status !== "completed"),
    ).slice(0, 6);

    const conflicts: DailyBriefing["conflicts"] = [];
    if (googleAccessToken && googleAccessToken !== "sandbox" && upcomingEvents.length > 0) {
      try {
        const remote = await gcalListEvents(googleAccessToken, now.toISOString(), new Date(now.getTime() + 7 * 86_400_000).toISOString());
        for (const evt of upcomingEvents) {
          if (!evt.start) continue;
          for (const hit of detectCalendarConflicts({ start: evt.start, end: evt.end, allDay: evt.allDay }, remote)) {
            if (hit.id !== evt.externalId) {
              conflicts.push({ proposedTitle: evt.title, conflictingTitle: hit.title, window: evt.start });
            }
          }
        }
      } catch {}
    }

    let headline = pendingApprovals.length > 0
      ? `${pendingApprovals.length} captured item${pendingApprovals.length === 1 ? "" : "s"} ready to review`
      : upcomingEvents[0]
        ? `Up next: ${upcomingEvents[0].title}`
        : priorityTasks.length > 0
          ? `${priorityTasks.length} focus task${priorityTasks.length === 1 ? "" : "s"} on deck`
          : "Clear schedule — ready when inspiration strikes";
    let focusBullets = [
      ...upcomingEvents.slice(0, 2).map(e => `Event: ${e.title}${e.start ? ` (${e.start.slice(11, 16)})` : ""}`),
      ...priorityTasks.slice(0, 2).map(t => `Task: ${t.title}${t.dueDate ? ` (due ${t.dueDate})` : ""}`),
    ];

    if (active.length > 0 && req.query.ai !== "false") {
      try {
        const prompt = JSON.stringify({
          now: now.toISOString(),
          upcomingEvents: upcomingEvents.map(e => ({ title: e.title, start: e.start, status: e.status })),
          priorityTasks: priorityTasks.map(t => ({ title: t.title, dueDate: t.dueDate, status: t.status })),
          pendingCount: pendingApprovals.length,
          conflicts,
        });
        const ai = await askAgent(dailyBriefingSynthesizer, prompt, { userId });
        const parsed = JSON.parse(cleanJsonString(ai.text));
        if (typeof parsed.headline === "string" && parsed.headline.trim()) headline = parsed.headline.trim();
        if (Array.isArray(parsed.focusBullets) && parsed.focusBullets.length) {
          focusBullets = parsed.focusBullets.map((b: unknown) => String(b));
        }
      } catch {
        // Deterministic fallback above stays intact if LLM is unavailable.
      }
    }

    const briefing: DailyBriefing = {
      generatedAt: now.toISOString(),
      greeting,
      headline,
      focusBullets,
      conflicts,
      upcomingEvents,
      priorityTasks,
      pendingApprovalsCount: pendingApprovals.length,
    };
    res.json(briefing);
  } catch (error: any) {
    res.status(500).json({ error: error?.message || "Failed to generate daily briefing" });
  }
});

// Gemini 3.8 Flash TTS — studio-grade spoken Daily Briefing & Research Report playback
const TtsSpeakSchema = z.object({
  text: z.string().min(1).max(MAX_TTS_INPUT_CHARS),
  voiceName: z.string().min(2).max(64).optional(),
  style: z.enum(["briefing", "research", "neutral"]).optional(),
});

api.post("/tts/speak", aiRateLimit, async (req, res) => {
  const data = parseOr400(TtsSpeakSchema, req.body, res);
  if (!data) return;
  const { userId } = getAuthContext(req);
  try {
    const prefs = await store.getPreferences(userId);
    const result = await synthesizeSpeechWav({
      text: data.text,
      voiceName: data.voiceName || prefs.voiceName,
      style: data.style || "briefing",
    });
    res.setHeader("Content-Type", "audio/wav");
    res.setHeader("Cache-Control", "private, max-age=1800");
    res.setHeader("X-Meeker-TTS-Model", result.model);
    res.setHeader("X-Meeker-TTS-Voice", result.voiceName);
    res.setHeader("X-Meeker-TTS-Cached", result.cached ? "1" : "0");
    res.status(200).send(result.wav);
  } catch (error: any) {
    res.status(500).json({ error: error?.message || "Speech synthesis failed" });
  }
});

// User Preferences (Autonomy Mode, Diarization, Apple Sync)
api.get("/preferences", async (req, res) => {
  const { userId } = getAuthContext(req);
  res.json(await store.getPreferences(userId));
});

const PreferencesPatchSchema = z.object({
  autonomyMode: z.enum(["manual", "consent", "auto"]).optional(),
  allowUncertain: z.boolean().optional(),
  enableDiarization: z.boolean().optional(),
  maxSpeakers: z.number().min(1).max(8).optional(),
  syncAppleCalendar: z.boolean().optional(),
  syncAppleReminders: z.boolean().optional(),
  appleRemindersDefaultListId: z.string().max(128).nullable().optional(),
  showAppleRemindersInToday: z.boolean().optional(),
  enableHaptics: z.boolean().optional(),
  enableCompletionNotifications: z.boolean().optional(),
  voiceName: z.string().min(2).max(64).optional(),
  liveThinkingLevel: z.enum(["MINIMAL", "LOW", "MEDIUM", "HIGH"]).optional(),
  reportStyle: z.enum(["editorial", "consulting", "academic", "technical", "minimalist"]).optional(),
  timeZone: z.string().optional(),
});

api.put("/preferences", async (req, res) => {
  const data = parseOr400(PreferencesPatchSchema, req.body, res);
  if (!data) return;
  const { userId } = getAuthContext(req);
  const updated = await store.updatePreferences(userId, data);
  res.json({ preferences: updated, snapshot: await store.buildWidgetSnapshot(userId) });
});

// ADK Observability Events (strictly scoped to the authenticated userId)
api.get("/adk/events", (req, res) => {
  const { userId } = getAuthContext(req);
  const events = getAdkEvents({
    userId,
    type: typeof req.query.type === "string" ? req.query.type : undefined,
    author: typeof req.query.author === "string" ? req.query.author : undefined,
    limit: Math.min(200, Math.max(1, Number(req.query.limit) || 100)),
  });
  res.json({ ok: true, count: events.length, events });
});

api.post("/adk/events/clear", (req, res) => {
  const { userId } = getAuthContext(req);
  clearAdkEvents(userId);
  res.json({ ok: true });
});

api.get("/adk/events/stream", (req, res) => {
  const { userId } = getAuthContext(req);
  res.setHeader("Content-Type", "text/event-stream");
  res.setHeader("Cache-Control", "no-cache");
  res.setHeader("Connection", "keep-alive");
  res.flushHeaders();
  const send = (d: unknown) => { if (!res.writableEnded) res.write(`data: ${JSON.stringify(d)}\n\n`); };
  send({ type: "init", events: getAdkEvents({ userId, limit: 50 }) });
  const unsub = subscribeToAdkEvents(event => send({ type: "event", event }), { userId });
  const ping = setInterval(() => { if (!res.writableEnded) res.write(": ping\n\n"); }, 15_000);
  req.on("close", () => { clearInterval(ping); unsub(); });
});

app.use("/api", api);

// Structured JSON error handler for malformed JSON bodies, payload limits, and unexpected errors.
app.use((err: any, _req: express.Request, res: express.Response, _next: express.NextFunction) => {
  if (res.headersSent) return;
  if (err?.type === "entity.too.large" || err?.status === 413) {
    res.status(413).json({ error: "Request payload exceeds maximum allowed size." });
    return;
  }
  if (err instanceof SyntaxError && ((err as any).status === 400 || "body" in err)) {
    res.status(400).json({ error: "Malformed JSON request body." });
    return;
  }
  const status = typeof err?.status === "number" && err.status >= 400 && err.status < 600 ? err.status : 500;
  res.status(status).json({ error: status >= 500 ? "Internal server error." : String(err?.message || "Request error") });
});

const server = app.listen(PORT, "0.0.0.0", () => {
  console.log(
    JSON.stringify({
      severity: "INFO",
      service: "meeker-cloud",
      message: `Listening on http://0.0.0.0:${PORT}`,
      store: store.backend,
      model: MODEL,
      liveModel: LIVE_MODEL,
      liveWebsocketPath: "/ws/live",
      project: process.env.GOOGLE_CLOUD_PROJECT || "(local)",
    }),
  );
});

const liveWss = attachLiveCoPilotWebSocket(server, store);

let shuttingDown = false;
const gracefulShutdown = (signal: string) => {
  if (shuttingDown) return;
  shuttingDown = true;
  console.log(JSON.stringify({ severity: "INFO", service: "meeker-cloud", message: `Received ${signal}, draining connections...` }));
  try {
    for (const client of liveWss.clients) {
      client.close(1001, "Server shutting down");
    }
    liveWss.close();
  } catch {}
  server.close(() => {
    console.log(JSON.stringify({ severity: "INFO", service: "meeker-cloud", message: "HTTP server closed cleanly." }));
    process.exit(0);
  });
  setTimeout(() => process.exit(0), 8_000).unref();
};
process.on("SIGTERM", () => gracefulShutdown("SIGTERM"));
process.on("SIGINT", () => gracefulShutdown("SIGINT"));
