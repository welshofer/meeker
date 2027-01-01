// Meeker Cloud Run Server — Express + Google ADK + Vertex AI Memory Bank + Firebase/Firestore + Widget APIs.
import crypto from "node:crypto";
import zlib from "node:zlib";
import express from "express";
import cors from "cors";
import { z } from "zod";
import { setLogLevel, LogLevel } from "@google/adk";
import { MODEL, askAgent, askResearchAgent, audioTranscriber, memoryAnswerer, dailyBriefingSynthesizer } from "./agents/agents";
import { detectDeliverableMetadata, runOrchestrator, type Stage } from "./agents/orchestrator";
import { runCaptureAssistant } from "./services/capture-assistant";
import {
  emitDecisionTelemetry,
  evaluateAutonomyGateWithDecisions,
  isDecisionsApiEnabled,
  routeReminderListWithDecisions,
} from "./services/decisions";
import {
  LARGE_JSON_BODY_LIMIT,
  MAX_AUDIO_BASE64_CHARS,
  MAX_QUERY_CHARS,
  MAX_TRANSCRIPT_CHARS,
  STANDARD_JSON_BODY_LIMIT,
  type ResearchDepth,
  SlidingWindowRateLimiter,
  applyReportHtmlSecurityHeaders,
  applySecurityHeaders,
  applyShareReaderSecurityHeaders,
  asyncHandler,
  buildOpenApiSpec,
  cleanJsonString,
  computeCompaction,
  computeMemoryArchiveStats,
  computeShareReaderETag,
  createKeyedSingleflight,
  deriveSessionTitle,
  evaluateGzipCompression,
  formatQuickCaptureSpokenSummary,
  formatStructuredRequestLog,
  hydrateReportAssetsBounded,
  isAllowedPatchOnAction,
  isAutoExecutable,
  isLargeJsonPath,
  isOriginAllowed,
  isTerminalActionStatus,
  isValidIanaTimeZone,
  localGreetingForTimeZone,
  matchesIfNoneMatch,
  normalizeAudioMimeType,
  normalizeRequestId,
  parseAllowedOrigins,
  parseByteRange,
  preservedSessionArtifacts,
  rankPriorityTasks,
  resolvePublicBaseUrl,
  resolveWorkspaceAction,
  safeSeg,
  shouldSkipDuplicateActionExecution,
  splitTiers,
  stripSpeakerLabels,
  verifyTimingSafeSecret,
} from "./utils/server-utils";
import {
  briefInfographicReportIdForItem,
  briefSheetReportIdForItem,
  briefSlidesReportIdForItem,
  briefVideoReportIdForItem,
  getAuthContext,
  hydrateResearchArtifacts,
  initFirebaseAndStore,
  isActionBackgroundJobActive,
  isOpenProposal,
  isSandboxAuthAllowed,
  verifyAnonymousFirebaseToken,
  verifyFirebaseAuth,
  type WhitePaperAssetStreamDescriptor,
} from "./services/firebase";
import {
  describeMemory,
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
  DISMISSED_ACTION_ARTIFACT_CLEAR_PATCH,
  LIVE_MODEL,
  attachLiveCompanionWebSocket,
  cleanupActionLinkedReports,
  cleanupSessionLinkedActions,
} from "./services/live-companion";
import {
  deleteReportArtifact,
  normalizeDeletableArtifactKind,
} from "./services/artifact-delete";
import {
  MAX_TTS_INPUT_CHARS,
  TTS_MODEL,
  synthesizeSpeechWav,
} from "./services/tts";
import {
  DEEP_RESEARCH_AGENT,
  WHITEPAPER_AUTHOR_MODEL,
  WHITEPAPER_CARBON_MODEL,
  WHITEPAPER_DIAGRAM_MODEL,
  WHITEPAPER_IMAGE_MODEL,
  buildWhitePaperZipBundle,
  enrichProjectWithWebResearch,
  extractUniqueGroundingSources,
  generateWhitePaperVariantForReport,
  getWhitePaperVariantContent,
  refineWhitePaperJob,
  regenerateSingleWhitePaperAsset,
  resolveGroundingSources,
  startWhitePaperJob,
  synthesizeLegacyWhitePaperVariants,
  whitePaperIdForItem,
} from "./services/whitepaper";
import { normalizeReportStyle, renderWhitePaperStandaloneHTML } from "./services/report-html";
import { ImmersiveSettingsSchema } from "./services/immersive-podcast";
import {
  FULL_AUDIO_ASSET_ID,
  exportWhitePaperToGoogleDocs,
  previewImmersivePodcast,
  resolveAudioVariant,
  startFullWhitePaperAudioJob,
} from "./services/whitepaper-extras";
import {
  critiqueWhitePaperSlides,
  injectSlidesCspNonce,
  refineGoogleSlidesJob,
  resolveSlidesVariant,
  startGoogleSlidesJob,
  syncSlidesVariantToGoogleSlides,
} from "./services/slides-studio";
import {
  getStoredWorkbookExport,
  getStoredWorkbookSpec,
  refineGoogleSheetJob,
  renderStoredWorkbookHtml,
  startGoogleSheetJob,
  syncWorkbookToGoogleSheets,
} from "./services/sheets-studio";
import {
  createNativeDocumentVariant,
  getStoredDocumentContent,
  getStoredDocumentExport,
  normalizeDocumentTemplateKind,
  syncDocumentVariantToGoogleDocs,
} from "./services/document-studio";
import {
  INFOGRAPHIC_ASSET_ID,
  INFOGRAPHIC_PLAN_ASSET_ID,
  deleteInfographicVariant,
  normalizeInfographicOrientation,
  patchInfographicVariantText,
  refineWhitePaperInfographic,
  renderPublicInfographicHtml,
  resolveInfographicVariant,
  startStandaloneInfographic,
  startWhitePaperInfographic,
} from "./services/infographic-studio";
import {
  VIDEO_ASSET_ID,
  OMNI_VIDEO_MODEL,
  VEO_PRIMARY_MODEL,
  deleteVideoVariant,
  normalizeVideoAspectRatio,
  normalizeVideoNarrationFormat,
  normalizeVideoProductionMode,
  refineWhitePaperVideo,
  startStandaloneVideo,
  startWhitePaperVideo,
} from "./services/video-studio";
import {
  briefParallaxStoryReportIdForItem,
  generateParallaxStoryForReport,
  getAllowedStoryLayerAssetIds,
  getParallaxStoryVariant,
  renderParallaxStoryHTML,
} from "./services/parallax-studio";
import {
  TutorialProgressValidationError,
  TutorialWorksheetError,
  briefTutorialReportIdForItem,
  cleanLearnerName,
  coachTutorialProblem,
  ensureTutorialWorksheetPdf,
  exportTutorialPdfToGoogleDrive,
  generateExamCramSheet,
  generatePracticeTwinTutorial,
  generateTutorialAudioWalkthrough,
  generateTutorialForReport,
  generateWeakSpotsDrillTutorial,
  getAllowedTutorialAssetIds,
  getTutorialGuideOutline,
  getTutorialVariant,
  regenerateTutorialDiagram,
  renderStoredTutorialHtml,
  resolveTutorialProgressQuery,
  retypesetTutorialVariant,
  updateTutorialProblemProgress,
} from "./services/tutorial-studio";
import {
  MAX_AUDIO_SOURCE_BYTES,
  MAX_INGEST_SOURCE_BASE64_CHARS,
  SourceIngestionError,
  attachUserSourceToReport,
  deleteUserSourceFromReport,
  ingestUserSourceToNewResearch,
} from "./services/source-ingestion";
import {
  collectCourseStudyQueue,
  collectDueStudyDecksSummary,
  exportStudyDeckApkg,
  exportStudyDeckCsv,
  findCachedStudyDeckVariant,
  generateStudyDeckForReport,
  getStudyDeckVariant,
  isStudyDeckJobInFlight,
  loadStudyDeckCards,
  recordStudyCardReview,
  renderStoredStudyDeckHtml,
  restoreCompletedStudyDeckStatus,
} from "./services/study-deck-studio";
import {
  generateInteractiveExplainerForReport,
  getExplainerVariant,
  isExplainerJobInFlight,
  renderStoredExplainerHtml,
} from "./services/explainer-studio";
import {
  getKnowledgeMapVariant,
  getStoredKnowledgeMapMastery,
  isKnowledgeMapJobInFlight,
  renderStoredKnowledgeMapHtml,
  renderStoredKnowledgeMapSvg,
  startKnowledgeMapJob,
} from "./services/knowledge-map-studio";
import {
  getPracticeExamVariant,
  isPracticeExamJobInFlight,
  loadPracticeExamPayload,
  remediatePracticeExamWeakSpots,
  renderStoredPracticeExamHtml,
  startPracticeExamJob,
  submitPracticeExamAttempt,
} from "./services/practice-exam-studio";
import {
  commitDecisionMatrixActions,
  getDecisionMatrixVariant,
  isDecisionMatrixJobInFlight,
  loadDecisionMatrixPayload,
  renderStoredDecisionMatrixHtml,
  startDecisionMatrixJob,
} from "./services/decision-matrix-studio";
import { importCourseSyllabus } from "./services/syllabus-importer";
import { listVisualThemeSummaries, normalizeVisualThemeId } from "./services/visual-themes";
import {
  SYNC_INSTANCE_ID,
  attachFirestoreSyncBridge,
  detachFirestoreSyncBridge,
  emitUserSyncEvent,
  subscribeToUserSyncEvents,
} from "./services/sync-events";
import {
  ALL_STUDIO_JOB_KINDS,
  activeStudioJobSummary,
  cancelActiveStudioJob,
  interruptActiveStudioJobsOnShutdown,
  reapStaleStudioJobsForItems,
  reapStaleStudioReport,
  type StudioJobKind,
} from "./utils/resilience";
import { sanitizeBrandKit } from "./services/brand-kit";
import {
  createOrRefreshShareLink,
  renderShareableReaderHTML,
  revokeReportShareLink,
} from "./services/share-reader";
import {
  composeMorningBriefingPush,
  dispatchProactiveMorningBriefings,
  isApnsConfigured,
  sendPushToDevice,
} from "./services/push-notifications";
import {
  MAX_MEETING_CHUNK_BASE64_CHARS,
  finalizeMeetingSession,
  ingestMeetingChunk,
  renameMeetingSpeakers,
  startMeetingSession,
} from "./services/meeting-studio";
import {
  createEvent,
  createEventActions,
  emitAdkEvent,
  getAdkEvents,
  clearAdkEvents,
  subscribeToAdkEvents,
} from "./services/adk-events";
import type { ActionItemRecord, DailyBriefing, PlanPayload, WhitePaperReport } from "./types";

setLogLevel(LogLevel.WARN);

const app = express();
app.disable("x-powered-by");
// Trust exactly 1 reverse-proxy hop (Cloud Run Google Front End) so req.ip reflects the true client IP
// instead of attacker-spoofable leftmost X-Forwarded-For values.
app.set("trust proxy", 1);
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
const largeJsonParser = express.json({ limit: LARGE_JSON_BODY_LIMIT });
const standardJsonParser = express.json({ limit: STANDARD_JSON_BODY_LIMIT });
app.use((req, res, next) => {
  if (isLargeJsonPath(req.path)) {
    largeJsonParser(req, res, next);
  } else {
    standardJsonParser(req, res, next);
  }
});

// Zero-dependency async native gzip response compression for JSON/HTML/text/SVG >= 1 KB (70–85% cellular bandwidth savings).
// Always emits Vary: Accept-Encoding on non-partial compressible responses and skips HTTP 206/304/Content-Range per RFC 9110 §14.4.
app.use((req, res, next) => {
  const origSend = res.send.bind(res);
  let sendInFlight = false;
  res.send = ((body?: any) => {
    if (sendInFlight || res.headersSent || res.writableEnded) {
      return res;
    }
    try {
      const buf =
        body !== undefined && body !== null
          ? Buffer.isBuffer(body)
            ? body
            : typeof body === "string"
              ? Buffer.from(body, "utf8")
              : null
          : null;
      const decision = evaluateGzipCompression({
        acceptEncoding: req.headers["accept-encoding"],
        contentType: String(res.getHeader("Content-Type") || ""),
        contentEncoding: res.getHeader("Content-Encoding") ? String(res.getHeader("Content-Encoding")) : undefined,
        contentRange: res.getHeader("Content-Range") ? String(res.getHeader("Content-Range")) : undefined,
        statusCode: res.statusCode,
        byteLength: buf ? buf.length : 0,
      });
      if (decision.varyAcceptEncoding) {
        res.vary("Accept-Encoding");
      }
      if (decision.shouldCompress && buf) {
        sendInFlight = true;
        zlib.gzip(buf, { level: 6 }, (err, gz) => {
          if (res.headersSent || res.writableEnded || res.destroyed) return;
          try {
            if (!err && gz && gz.length < buf.length) {
              res.setHeader("Content-Encoding", "gzip");
              res.setHeader("Content-Length", String(gz.length));
              origSend(gz);
              return;
            }
          } catch {
            // Fall back cleanly to uncompressed response
          }
          try {
            if (!res.headersSent && !res.writableEnded && !res.destroyed) {
              origSend(body);
            }
          } catch {}
        });
        return res;
      }
    } catch {
      // Fall back cleanly to uncompressed response
    }
    return origSend(body);
  }) as any;
  next();
});

const { store, firebaseReady } = initFirebaseAndStore();
if (store.firestoreDb) {
  attachFirestoreSyncBridge({ db: store.firestoreDb, store });
}
const PORT = Number(process.env.PORT) || 8080;

const CLOUD_RUN_SAFE_INLINE_BYTES = 20 * 1024 * 1024; // Stay safely under Cloud Run's 32 MiB HTTP/1.1 response cap

/**
 * Streams a `WhitePaperAssetStreamDescriptor` with full HTTP `206 Partial Content` Range support.
 * For large (>20 MiB) GCS-backed assets on non-range (or oversized range) requests, issues a 15-min
 * V4 GCS Signed URL `302 Found` redirect so downloads bypass Cloud Run's 32 MiB HTTP/1.1 proxy cap
 * at full GCS line speed without loading anything into Node heap RAM.
 */
async function streamAssetDescriptor(
  req: express.Request,
  res: express.Response,
  descriptor: WhitePaperAssetStreamDescriptor,
  opts: {
    defaultMimeType: string;
    cacheControl?: string;
    disposition?: "inline" | "attachment";
    extraHeaders?: Record<string, string>;
  },
): Promise<void> {
  const totalLen = descriptor.byteSize;
  const safeName = descriptor.fileName.replace(/[\r\n"\\]/g, "").trim() || "download";
  const dispositionHeader = opts.disposition ? `${opts.disposition}; filename="${safeName}"` : undefined;

  const parsedRange = parseByteRange(String(req.headers.range || ""), totalLen);
  if (parsedRange.kind === "unsatisfiable") {
    res.status(416).setHeader("Content-Range", `bytes */${totalLen}`).end();
    return;
  }
  const isRange = parsedRange.kind === "range";
  const start = isRange ? parsedRange.start : 0;
  const end = isRange ? parsedRange.end : Math.max(0, totalLen - 1);

  const contentLength = totalLen > 0 ? end - start + 1 : 0;

  // Bypass Cloud Run's 32 MiB HTTP/1.1 response limit via a direct 15-minute GCS V4 Signed URL redirect!
  if (
    descriptor.storageBackend === "gcs"
    && descriptor.getSignedUrl
    && contentLength > CLOUD_RUN_SAFE_INLINE_BYTES
  ) {
    try {
      const signedUrl = await descriptor.getSignedUrl({
        expiresSeconds: 900,
        responseDisposition: dispositionHeader,
      });
      res.setHeader("Cache-Control", "no-store");
      res.redirect(302, signedUrl);
      return;
    } catch (err: any) {
      console.warn(`[asset-stream] GCS signed URL failed for ${descriptor.assetId} (${contentLength} B):`, err?.message || err);
    }
  }

  res.setHeader("Content-Type", descriptor.mimeType || opts.defaultMimeType);
  res.setHeader("Accept-Ranges", "bytes");
  res.setHeader("Cache-Control", opts.cacheControl || "private, max-age=86400");
  if (dispositionHeader) {
    res.setHeader("Content-Disposition", dispositionHeader);
  }
  if (opts.extraHeaders) {
    for (const [k, v] of Object.entries(opts.extraHeaders)) {
      res.setHeader(k, v);
    }
  }

  if (isRange) {
    res.status(206);
    res.setHeader("Content-Range", `bytes ${start}-${end}/${totalLen}`);
    res.setHeader("Content-Length", String(contentLength));
  } else {
    res.status(200);
    res.setHeader("Content-Length", String(totalLen));
  }

  if (descriptor.storageBackend === "gcs" && descriptor.createReadStream) {
    const rs = descriptor.createReadStream(isRange ? { start, end } : undefined);
    const cleanup = () => {
      if (typeof (rs as any).destroy === "function" && !(rs as any).destroyed) {
        (rs as any).destroy();
      }
    };
    res.once("close", cleanup);
    rs.on("error", (err: any) => {
      console.warn(`[asset-stream] GCS read failed for ${descriptor.assetId}:`, err?.message || err);
      if (!res.headersSent) {
        res.status(502).end();
      } else {
        res.end();
      }
    });
    rs.pipe(res);
    return;
  }

  const buf = descriptor.data || Buffer.alloc(0);
  const payload = isRange ? buf.subarray(start, end + 1) : buf;
  res.send(payload);
}

function computeWeakETag(payload: string): string {
  const hash = crypto.createHash("sha256").update(payload).digest("base64url").slice(0, 20);
  return `W/"${hash}"`;
}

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
  version: "3.0.1",
  instanceId: SYNC_INSTANCE_ID,
  store: store.backend,
  assetStorageBackend: (process.env.RESEARCH_STORAGE_BUCKET || "").trim() ? "gcs" : "firestore_chunked",
  firebaseReady,
  decisionsApiEnabled: isDecisionsApiEnabled(),
  apnsConfigured: isApnsConfigured(),
  model: MODEL,
  liveModel: LIVE_MODEL,
  ttsModel: TTS_MODEL,
  activeJobs: activeStudioJobSummary(),
  uptimeSeconds: Math.floor((Date.now() - startedAtMs) / 1000),
  memoryRssMb: Math.round((process.memoryUsage().rss / (1024 * 1024)) * 10) / 10,
  timestamp: new Date().toISOString(),
});

app.get("/healthz", (_req, res) => { res.json(healthPayload()); });
app.get("/api/health", (_req, res) => { res.json(healthPayload()); });
app.get("/api/openapi.json", (_req, res) => { res.json(buildOpenApiSpec(MODEL)); });
app.get("/api/visual-themes", (_req, res) => {
  res.json({ ok: true, themes: listVisualThemeSummaries() });
});

app.get("/api/config", (_req, res) => {
  res.json({
    service: "meeker-cloud",
    version: "3.0.1",
    conversationV1: true,
    model: MODEL,
    liveModel: LIVE_MODEL,
    ttsModel: TTS_MODEL,
    whitePaperAuthorModel: WHITEPAPER_AUTHOR_MODEL,
    deepReasoningModel: WHITEPAPER_CARBON_MODEL,
    whitePaperImageModel: WHITEPAPER_IMAGE_MODEL,
    whitePaperDiagramModel: WHITEPAPER_DIAGRAM_MODEL,
    videoOmniModel: OMNI_VIDEO_MODEL,
    videoVeoModel: VEO_PRIMARY_MODEL,
    deepResearchAgent: DEEP_RESEARCH_AGENT,
    liveWebsocketPath: "/ws/live",
    voices: CURATED_MEEKER_VOICES,
    store: store.backend,
    firebaseReady,
    decisionsApiEnabled: isDecisionsApiEnabled(),
    apnsConfigured: isApnsConfigured(),
    projectId: process.env.GOOGLE_CLOUD_PROJECT || process.env.FIREBASE_PROJECT_ID || null,
    location: process.env.GOOGLE_CLOUD_LOCATION || "global",
    agentEngineId: process.env.VERTEX_AI_AGENT_ENGINE_ID || null,
    googleIosClientId: process.env.GOOGLE_IOS_CLIENT_ID || null,
    sandboxAuthEnabled: isSandboxAuthAllowed(),
  });
});

app.get("/api/slides/media/:token", asyncHandler(async (req, res) => {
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
}));

// ---- Public Shareable Web Reader (/r/:token & /r/:token/audio) -------------
const shareReaderLimiter = new SlidingWindowRateLimiter(90, 60_000);
const shareReaderRateLimit: express.RequestHandler = (req, res, next) => {
  const clientIp = (req.ip || req.socket?.remoteAddress || "anon").trim();
  const rl = shareReaderLimiter.consume(`share:${clientIp}`);
  if (!rl.allowed) {
    res.setHeader("Retry-After", String(rl.retryAfterSeconds));
    res.status(429).send("Too many requests — please try again shortly.");
    return;
  }
  next();
};

app.get("/r/:token", shareReaderRateLimit, asyncHandler(async (req, res) => {
  const token = String(req.params.token || "").trim();
  if (!/^[a-f0-9]{64}$/.test(token)) {
    res.status(404).send("Shared report not found or link expired.");
    return;
  }

  try {
    const shareLink = await store.getReportShareLink(token);
    if (!shareLink) {
      res.status(404).send("This shared Meeker report link has expired or been revoked.");
      return;
    }
    const [report, prefs] = await Promise.all([
      store.getWhitePaperReport(shareLink.userId, shareLink.reportId),
      store.getPreferences(shareLink.userId).catch(() => null),
    ]);
    if (!report || report.status !== "completed") {
      res.status(404).send("Shared report is no longer available.");
      return;
    }

    // Compute metadata-based ETag BEFORE downloading blobs or incrementing view counts so 304s do zero blob I/O.
    const etag = computeShareReaderETag({
      reportId: report.id,
      reportUpdatedAt: report.updatedAt,
      token: shareLink.token,
      expiresAt: shareLink.expiresAt,
      includeSlidesLink: shareLink.includeSlidesLink,
      includeAudio: shareLink.includeAudio,
      includeVideo: shareLink.includeVideo,
      includeParallaxStory: shareLink.includeParallaxStory,
      includeTutorial: shareLink.includeTutorial,
      includeStudyDeck: shareLink.includeStudyDeck,
      includeExplainer: shareLink.includeExplainer,
      includeInfographic: shareLink.includeInfographic,
      includeKnowledgeMap: shareLink.includeKnowledgeMap,
      includePracticeExam: shareLink.includePracticeExam,
      includeDecisionMatrix: shareLink.includeDecisionMatrix,
      includeSheet: shareLink.includeSheet,
      includeDoc: shareLink.includeDoc,
      allowStudentSync: shareLink.allowStudentSync,
      brandKit: prefs?.brandKit,
      assetVersions: report.assets.map(a => `${a.id}:${a.createdAt || ""}`),
    });

    applyShareReaderSecurityHeaders((k, v) => res.setHeader(k, v));
    res.setHeader("ETag", etag);
    res.setHeader("Content-Type", "text/html; charset=utf-8");

    if (matchesIfNoneMatch(req.headers["if-none-match"], etag)) {
      res.status(304).end();
      return;
    }

    const blobs = await hydrateReportAssetsBounded(
      report.assets,
      a => store.getWhitePaperAssetBlob(shareLink.userId, shareLink.reportId, a.id).catch(() => null),
    );

    let audioTranscript: import("./types").AudioTranscriptPayload | null = null;
    if (shareLink.includeAudio && report.fullAudioStatus === "completed") {
      const activeAudio = resolveAudioVariant(report);
      if (activeAudio?.transcriptAssetId) {
        const tBlob = await store
          .getWhitePaperAssetBlob(shareLink.userId, shareLink.reportId, activeAudio.transcriptAssetId)
          .catch(() => null);
        if (tBlob && tBlob.data.byteLength > 0) {
          try {
            audioTranscript = JSON.parse(tBlob.data.toString("utf8")) as import("./types").AudioTranscriptPayload;
          } catch {}
        }
      }
    }

    const html = renderShareableReaderHTML({
      report,
      blobs,
      shareLink,
      brandKit: prefs?.brandKit,
      audioTranscript,
    });

    store.incrementShareLinkViewCount(token).catch(() => {});
    res.status(200).send(html);
  } catch (err: any) {
    console.warn("[share-reader] Render failed:", err?.message || err);
    res.status(500).send("Could not render shared report.");
  }
}));

app.get("/r/:token/audio", shareReaderRateLimit, asyncHandler(async (req, res) => {
  const token = String(req.params.token || "").trim();
  if (!/^[a-f0-9]{64}$/.test(token)) {
    res.status(404).end();
    return;
  }
  try {
    const shareLink = await store.getReportShareLink(token);
    if (!shareLink || !shareLink.includeAudio) {
      res.status(404).end();
      return;
    }
    const report = await store.getWhitePaperReport(shareLink.userId, shareLink.reportId);
    if (!report || (report.fullAudioStatus !== "completed" && !(report.audioVariants && report.audioVariants.length > 0))) {
      res.status(404).end();
      return;
    }
    const requestedVariantId = typeof req.query.variantId === "string" ? req.query.variantId.trim() : undefined;
    const resolvedVariant = resolveAudioVariant(report, requestedVariantId);
    const descriptor = await store.openWhitePaperAssetStream(
      shareLink.userId,
      shareLink.reportId,
      resolvedVariant?.assetId || report.fullAudioAssetId || FULL_AUDIO_ASSET_ID,
    );
    if (!descriptor || !descriptor.byteSize) {
      res.status(404).end();
      return;
    }

    await streamAssetDescriptor(req, res, descriptor, {
      defaultMimeType: "audio/mp4",
      cacheControl: "private, no-store",
      extraHeaders: { "X-Robots-Tag": "noindex, nofollow" },
    });
  } catch (err: any) {
    console.warn("[share-reader] Audio stream failed:", err?.message || err);
    res.status(500).end();
  }
}));

app.get("/r/:token/video", shareReaderRateLimit, asyncHandler(async (req, res) => {
  const token = String(req.params.token || "").trim();
  if (!/^[a-f0-9]{64}$/.test(token)) {
    res.status(404).end();
    return;
  }
  try {
    const shareLink = await store.getReportShareLink(token);
    if (!shareLink || shareLink.includeVideo === false) {
      res.status(404).end();
      return;
    }
    const report = await store.getWhitePaperReport(shareLink.userId, shareLink.reportId);
    if (!report || report.videoStatus !== "completed") {
      res.status(404).end();
      return;
    }
    const assetId = report.videoAssetId || report.videoVariants?.[report.videoVariants.length - 1]?.assetId || VIDEO_ASSET_ID;
    const descriptor = await store.openWhitePaperAssetStream(shareLink.userId, shareLink.reportId, assetId);
    if (!descriptor || !descriptor.byteSize) {
      res.status(404).end();
      return;
    }
    await streamAssetDescriptor(req, res, descriptor, {
      defaultMimeType: "video/mp4",
      cacheControl: "private, max-age=300",
      disposition: "inline",
      extraHeaders: { "X-Robots-Tag": "noindex, nofollow" },
    });
  } catch (err: any) {
    console.warn("[share-reader] Video stream failed:", err?.message || err);
    res.status(500).end();
  }
}));

app.get("/r/:token/video/thumb", shareReaderRateLimit, asyncHandler(async (req, res) => {
  const token = String(req.params.token || "").trim();
  if (!/^[a-f0-9]{64}$/.test(token)) {
    res.status(404).end();
    return;
  }
  try {
    const shareLink = await store.getReportShareLink(token);
    if (!shareLink || shareLink.includeVideo === false) {
      res.status(404).end();
      return;
    }
    const report = await store.getWhitePaperReport(shareLink.userId, shareLink.reportId);
    if (!report || report.videoStatus !== "completed") {
      res.status(404).end();
      return;
    }
    const thumbAssetId =
      report.videoThumbnailAssetId
      || report.videoVariants?.[report.videoVariants.length - 1]?.thumbnailAssetId
      || `${VIDEO_ASSET_ID}-thumb`;
    const descriptor = await store.openWhitePaperAssetStream(shareLink.userId, shareLink.reportId, thumbAssetId);
    if (!descriptor || !descriptor.byteSize) {
      res.status(404).end();
      return;
    }
    await streamAssetDescriptor(req, res, descriptor, {
      defaultMimeType: "image/jpeg",
      cacheControl: "private, max-age=300",
      extraHeaders: { "X-Robots-Tag": "noindex, nofollow" },
    });
  } catch (err: any) {
    console.warn("[share-reader] Video thumb failed:", err?.message || err);
    res.status(500).end();
  }
}));

app.get("/r/:token/video/captions.vtt", shareReaderRateLimit, asyncHandler(async (req, res) => {
  const token = String(req.params.token || "").trim();
  if (!/^[a-f0-9]{64}$/.test(token)) {
    res.status(404).end();
    return;
  }
  try {
    const shareLink = await store.getReportShareLink(token);
    if (!shareLink || shareLink.includeVideo === false) {
      res.status(404).end();
      return;
    }
    const report = await store.getWhitePaperReport(shareLink.userId, shareLink.reportId);
    const vttAssetId = report?.videoVttAssetId || report?.videoVariants?.[report.videoVariants.length - 1]?.vttAssetId;
    if (!report || !vttAssetId) {
      res.status(404).end();
      return;
    }
    const blob = await store.getWhitePaperAssetBlob(shareLink.userId, shareLink.reportId, vttAssetId);
    if (!blob || !blob.data.length) {
      res.status(404).end();
      return;
    }
    res.setHeader("Content-Type", "text/vtt; charset=utf-8");
    res.setHeader("Cache-Control", "private, max-age=300");
    res.setHeader("X-Robots-Tag", "noindex, nofollow");
    res.status(200).send(blob.data);
  } catch (err: any) {
    console.warn("[share-reader] Video captions failed:", err?.message || err);
    res.status(500).end();
  }
}));

app.get("/r/:token/story", shareReaderRateLimit, asyncHandler(async (req, res) => {
  const token = String(req.params.token || "").trim();
  if (!/^[a-f0-9]{64}$/.test(token)) {
    res.status(404).send("Shared 2.5D story not found or link expired.");
    return;
  }

  try {
    const shareLink = await store.getReportShareLink(token);
    if (!shareLink || shareLink.includeParallaxStory === false) {
      res.status(404).send("This shared 2.5D story link has expired or been revoked.");
      return;
    }
    const report = await store.getWhitePaperReport(shareLink.userId, shareLink.reportId);
    if (!report || report.status !== "completed") {
      res.status(404).send("Shared 2.5D story is no longer available.");
      return;
    }
    const variant = getParallaxStoryVariant(report);
    if (!variant) {
      res.status(404).send("2.5D Parallax Story is not available for this report.");
      return;
    }

    const nonce = crypto.randomBytes(16).toString("base64");
    const html = renderParallaxStoryHTML({
      report,
      variant,
      layerUrlForAsset: (assetId) =>
        `/r/${encodeURIComponent(token)}/story/layer/${encodeURIComponent(assetId)}`,
      cspNonce: nonce,
      backUrl: `/r/${encodeURIComponent(token)}`,
    });

    res.setHeader("Content-Type", "text/html; charset=utf-8");
    res.setHeader("Cache-Control", "private, no-store");
    res.setHeader("X-Content-Type-Options", "nosniff");
    res.setHeader(
      "Content-Security-Policy",
      `default-src 'none'; img-src 'self' data:; style-src 'unsafe-inline'; script-src 'nonce-${nonce}'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'`,
    );
    res.setHeader("Referrer-Policy", "no-referrer");
    res.setHeader("X-Robots-Tag", "noindex, nofollow");
    res.status(200).send(html);
  } catch (err: any) {
    console.warn("[share-reader] 2.5D story render failed:", err?.message || err);
    res.status(500).send("Could not render shared 2.5D story.");
  }
}));

app.get("/r/:token/tutorial", shareReaderRateLimit, asyncHandler(async (req, res) => {
  const token = String(req.params.token || "").trim();
  if (!/^[a-f0-9]{64}$/.test(token)) {
    res.status(404).send("Shared tutorial not found or link expired.");
    return;
  }
  try {
    const shareLink = await store.getReportShareLink(token);
    if (!shareLink || shareLink.includeTutorial === false) {
      res.status(404).send("This shared tutorial link has expired or been revoked.");
      return;
    }
    const report = await store.getWhitePaperReport(shareLink.userId, shareLink.reportId);
    if (!report || report.status !== "completed") {
      res.status(404).send("Shared tutorial is no longer available.");
      return;
    }
    const nonce = crypto.randomBytes(16).toString("base64");
    const studentMode = String(req.query.mode || "").trim().toLowerCase() === "student";
    const enableStudentSync = Boolean(studentMode && shareLink.allowStudentSync === true);
    const rendered = await renderStoredTutorialHtml({
      store,
      userId: shareLink.userId,
      report,
      cspNonce: nonce,
      pdfDownloadUrl: `/r/${encodeURIComponent(token)}/tutorial.pdf`,
      worksheetPdfUrl: `/r/${encodeURIComponent(token)}/tutorial-worksheet.pdf`,
      studentMode,
      studentSyncUrl: enableStudentSync ? `/r/${encodeURIComponent(token)}/tutorial/checkin` : undefined,
    });
    if (!rendered) {
      res.status(404).send("Tutorial is not available for this report.");
      return;
    }
    res.setHeader("Content-Type", "text/html; charset=utf-8");
    res.setHeader("Cache-Control", "private, no-store");
    res.setHeader("X-Content-Type-Options", "nosniff");
    res.setHeader(
      "Content-Security-Policy",
      `default-src 'none'; ${enableStudentSync ? "connect-src 'self'; " : ""}img-src 'self' data:; style-src 'unsafe-inline'; script-src 'nonce-${nonce}'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'`,
    );
    res.setHeader("Referrer-Policy", "no-referrer");
    res.setHeader("X-Robots-Tag", "noindex, nofollow");
    res.status(200).send(rendered.html);
  } catch (err: any) {
    console.warn("[share-reader] Tutorial render failed:", err?.message || err);
    res.status(500).send("Could not render shared tutorial.");
  }
}));

const StudentPortalCheckinSchema = z.object({
  variantId: z.string().max(80).optional(),
  problemId: z.string().min(1).max(64),
  status: z.enum(["unreviewed", "mastered", "revisit", "stuck"]),
  note: z.string().max(400).optional(),
}).strict();

app.post("/r/:token/tutorial/checkin", shareReaderRateLimit, asyncHandler(async (req, res) => {
  const token = String(req.params.token || "").trim();
  if (!/^[a-f0-9]{64}$/.test(token)) {
    res.status(404).json({ error: "Shared tutorial not found or link expired." });
    return;
  }
  const data = parseOr400(StudentPortalCheckinSchema, req.body || {}, res);
  if (!data) return;
  try {
    const shareLink = await store.getReportShareLink(token);
    if (!shareLink || shareLink.includeTutorial === false) {
      res.status(404).json({ error: "This shared tutorial link has expired or been revoked." });
      return;
    }
    if (shareLink.allowStudentSync !== true) {
      res.status(403).json({ error: "Student check-in sync is not enabled for this link." });
      return;
    }
    const out = await updateTutorialProblemProgress({
      store,
      userId: shareLink.userId,
      reportId: shareLink.reportId,
      variantId: data.variantId,
      problemId: data.problemId,
      status: data.status,
      note: data.note,
      requireKnownProblemId: true,
      requireCompletedReport: true,
    });
    res.setHeader("Cache-Control", "private, no-store");
    res.status(200).json({
      ok: true,
      variantId: out.variant.id,
      problemId: out.problemId,
      entry: out.entry,
    });
  } catch (err: any) {
    if (err instanceof TutorialProgressValidationError) {
      res.status(err.statusCode).json({ error: err.message });
      return;
    }
    console.warn("[share-reader] Student check-in failed:", err?.message || err);
    res.status(500).json({ error: "Could not save check-in." });
  }
}));

app.get("/r/:token/tutorial/progress", shareReaderRateLimit, asyncHandler(async (req, res) => {
  const token = String(req.params.token || "").trim();
  if (!/^[a-f0-9]{64}$/.test(token)) {
    res.status(404).json({ error: "Shared tutorial not found." });
    return;
  }
  if (req.query.variantId !== undefined && typeof req.query.variantId !== "string") {
    res.status(400).json({ error: "Invalid variantId." });
    return;
  }
  try {
    const shareLink = await store.getReportShareLink(token);
    if (!shareLink || shareLink.includeTutorial === false || shareLink.allowStudentSync !== true) {
      res.status(404).json({ error: "Progress sync is not enabled for this link." });
      return;
    }
    const variantId = typeof req.query.variantId === "string" && req.query.variantId.trim()
      ? req.query.variantId.trim()
      : undefined;
    const resolved = await resolveTutorialProgressQuery({
      store,
      userId: shareLink.userId,
      reportId: shareLink.reportId,
      variantId,
      requireCompletedReport: true,
    });
    res.setHeader("Cache-Control", "private, no-store");
    res.json({
      ok: true,
      variantId: resolved.variantId,
      allowStudentSync: true,
      progress: resolved.progress,
    });
  } catch (err: any) {
    if (err instanceof TutorialProgressValidationError) {
      res.status(err.statusCode).json({ error: err.message });
      return;
    }
    res.status(500).json({ error: "Could not load progress." });
  }
}));

app.get("/r/:token/explainer", shareReaderRateLimit, asyncHandler(async (req, res) => {
  const token = String(req.params.token || "").trim();
  if (!/^[a-f0-9]{64}$/.test(token)) {
    res.status(404).send("Shared interactive explainer not found or link expired.");
    return;
  }
  try {
    const shareLink = await store.getReportShareLink(token);
    if (!shareLink || shareLink.includeExplainer === false) {
      res.status(404).send("This shared interactive explainer link has expired or been revoked.");
      return;
    }
    const report = await store.getWhitePaperReport(shareLink.userId, shareLink.reportId);
    if (!report || report.status !== "completed") {
      res.status(404).send("Shared interactive explainer is no longer available.");
      return;
    }
    const variantId = typeof req.query.variantId === "string" && req.query.variantId.trim()
      ? req.query.variantId.trim()
      : undefined;
    const nonce = crypto.randomBytes(16).toString("base64");
    const rendered = await renderStoredExplainerHtml({
      store,
      userId: shareLink.userId,
      report,
      variantId,
      cspNonce: nonce,
    });
    if (!rendered) {
      res.status(404).send("Interactive explainer is not available for this report.");
      return;
    }
    res.setHeader("Content-Type", "text/html; charset=utf-8");
    res.setHeader("Cache-Control", "private, no-store");
    res.setHeader("X-Content-Type-Options", "nosniff");
    res.setHeader(
      "Content-Security-Policy",
      `default-src 'none'; img-src 'self' data:; style-src 'unsafe-inline'; script-src 'nonce-${nonce}'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'`,
    );
    res.setHeader("Referrer-Policy", "no-referrer");
    res.setHeader("X-Robots-Tag", "noindex, nofollow");
    res.status(200).send(rendered.html);
  } catch (err: any) {
    console.warn("[share-reader] Interactive explainer render failed:", err?.message || err);
    res.status(500).send("Could not render shared interactive explainer.");
  }
}));

app.get("/r/:token/map", shareReaderRateLimit, asyncHandler(async (req, res) => {
  const token = String(req.params.token || "").trim();
  if (!/^[a-f0-9]{64}$/.test(token)) {
    res.status(404).send("Shared knowledge map not found or link expired.");
    return;
  }
  try {
    const shareLink = await store.getReportShareLink(token);
    if (!shareLink || shareLink.includeKnowledgeMap === false) {
      res.status(404).send("This shared knowledge map link has expired or been revoked.");
      return;
    }
    const report = await store.getWhitePaperReport(shareLink.userId, shareLink.reportId);
    if (!report || report.status !== "completed") {
      res.status(404).send("Shared knowledge map is no longer available.");
      return;
    }
    const variantId = typeof req.query.variantId === "string" && req.query.variantId.trim()
      ? req.query.variantId.trim()
      : undefined;
    const nonce = crypto.randomBytes(16).toString("base64");
    const rendered = await renderStoredKnowledgeMapHtml({
      store,
      userId: shareLink.userId,
      report,
      variantId,
      cspNonce: nonce,
    });
    if (!rendered) {
      res.status(404).send("Knowledge map is not available for this report.");
      return;
    }
    res.setHeader("Content-Type", "text/html; charset=utf-8");
    res.setHeader("Cache-Control", "private, no-store");
    res.setHeader("X-Content-Type-Options", "nosniff");
    res.setHeader(
      "Content-Security-Policy",
      `default-src 'none'; img-src 'self' data:; style-src 'unsafe-inline'; script-src 'nonce-${nonce}'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'`,
    );
    res.setHeader("Referrer-Policy", "no-referrer");
    res.setHeader("X-Robots-Tag", "noindex, nofollow");
    res.status(200).send(rendered.html);
  } catch (err: any) {
    console.warn("[share-reader] Knowledge map render failed:", err?.message || err);
    res.status(500).send("Could not render shared knowledge map.");
  }
}));

app.get("/r/:token/exam", shareReaderRateLimit, asyncHandler(async (req, res) => {
  const token = String(req.params.token || "").trim();
  if (!/^[a-f0-9]{64}$/.test(token)) {
    res.status(404).send("Shared practice exam not found or link expired.");
    return;
  }
  try {
    const shareLink = await store.getReportShareLink(token);
    if (!shareLink || shareLink.includePracticeExam === false) {
      res.status(404).send("This shared practice exam link has expired or been revoked.");
      return;
    }
    const report = await store.getWhitePaperReport(shareLink.userId, shareLink.reportId);
    if (!report || report.status !== "completed") {
      res.status(404).send("Shared practice exam is no longer available.");
      return;
    }
    const variantId = typeof req.query.variantId === "string" && req.query.variantId.trim()
      ? req.query.variantId.trim()
      : undefined;
    const nonce = crypto.randomBytes(16).toString("base64");
    const rendered = await renderStoredPracticeExamHtml({
      store,
      userId: shareLink.userId,
      report,
      variantId,
      kind: "interactive",
      cspNonce: nonce,
    });
    if (!rendered) {
      res.status(404).send("Practice exam is not available for this report.");
      return;
    }
    res.setHeader("Content-Type", "text/html; charset=utf-8");
    res.setHeader("Cache-Control", "private, no-store");
    res.setHeader("X-Content-Type-Options", "nosniff");
    res.setHeader(
      "Content-Security-Policy",
      `default-src 'none'; img-src 'self' data:; style-src 'unsafe-inline'; script-src 'nonce-${nonce}'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'`,
    );
    res.setHeader("Referrer-Policy", "no-referrer");
    res.setHeader("X-Robots-Tag", "noindex, nofollow");
    res.status(200).send(rendered.html);
  } catch (err: any) {
    console.warn("[share-reader] Practice exam render failed:", err?.message || err);
    res.status(500).send("Could not render shared practice exam.");
  }
}));

app.get("/r/:token/decision", shareReaderRateLimit, asyncHandler(async (req, res) => {
  const token = String(req.params.token || "").trim();
  if (!/^[a-f0-9]{64}$/.test(token)) {
    res.status(404).send("Shared decision matrix not found or link expired.");
    return;
  }
  try {
    const shareLink = await store.getReportShareLink(token);
    if (!shareLink || shareLink.includeDecisionMatrix === false) {
      res.status(404).send("This shared decision matrix link has expired or been revoked.");
      return;
    }
    const report = await store.getWhitePaperReport(shareLink.userId, shareLink.reportId);
    if (!report || report.status !== "completed") {
      res.status(404).send("Shared decision matrix is no longer available.");
      return;
    }
    const variantId = typeof req.query.variantId === "string" && req.query.variantId.trim()
      ? req.query.variantId.trim()
      : undefined;
    const nonce = crypto.randomBytes(16).toString("base64");
    const rendered = await renderStoredDecisionMatrixHtml({
      store,
      userId: shareLink.userId,
      report,
      variantId,
      kind: "interactive",
      cspNonce: nonce,
    });
    if (!rendered) {
      res.status(404).send("Decision matrix is not available for this report.");
      return;
    }
    res.setHeader("Content-Type", "text/html; charset=utf-8");
    res.setHeader("Cache-Control", "private, no-store");
    res.setHeader("X-Content-Type-Options", "nosniff");
    res.setHeader(
      "Content-Security-Policy",
      `default-src 'none'; img-src 'self' data:; style-src 'unsafe-inline'; script-src 'nonce-${nonce}'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'`,
    );
    res.setHeader("Referrer-Policy", "no-referrer");
    res.setHeader("X-Robots-Tag", "noindex, nofollow");
    res.status(200).send(rendered.html);
  } catch (err: any) {
    console.warn("[share-reader] Decision matrix render failed:", err?.message || err);
    res.status(500).send("Could not render shared decision matrix.");
  }
}));

app.get("/r/:token/sheet", shareReaderRateLimit, asyncHandler(async (req, res) => {
  const token = String(req.params.token || "").trim();
  if (!/^[a-f0-9]{64}$/.test(token)) {
    res.status(404).send("Shared data workbook not found or link expired.");
    return;
  }
  try {
    const shareLink = await store.getReportShareLink(token);
    if (!shareLink || shareLink.includeSheet === false) {
      res.status(404).send("This shared data workbook link has expired or been revoked.");
      return;
    }
    const report = await store.getWhitePaperReport(shareLink.userId, shareLink.reportId);
    if (!report || report.status !== "completed") {
      res.status(404).send("Shared data workbook is no longer available.");
      return;
    }
    const variantId = typeof req.query.variantId === "string" && req.query.variantId.trim()
      ? req.query.variantId.trim()
      : undefined;
    const prefs = await store.getPreferences(shareLink.userId).catch(() => null);
    const nonce = crypto.randomBytes(16).toString("base64");
    const rendered = await renderStoredWorkbookHtml({
      store,
      userId: shareLink.userId,
      report,
      variantId,
      cspNonce: nonce,
      brandKit: prefs?.brandKit,
    });
    if (!rendered) {
      res.status(404).send("Interactive data workbook is not available for this report.");
      return;
    }
    res.setHeader("Content-Type", "text/html; charset=utf-8");
    res.setHeader("Cache-Control", "private, no-store");
    res.setHeader("X-Content-Type-Options", "nosniff");
    res.setHeader(
      "Content-Security-Policy",
      `default-src 'none'; img-src 'self' data:; style-src 'unsafe-inline'; script-src 'nonce-${nonce}'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'`,
    );
    res.setHeader("Referrer-Policy", "no-referrer");
    res.setHeader("X-Robots-Tag", "noindex, nofollow");
    res.status(200).send(rendered.html);
  } catch (err: any) {
    console.warn("[share-reader] Data workbook render failed:", err?.message || err);
    res.status(500).send("Could not render shared data workbook.");
  }
}));

app.get("/r/:token/doc", shareReaderRateLimit, asyncHandler(async (req, res) => {
  const token = String(req.params.token || "").trim();
  if (!/^[a-f0-9]{64}$/.test(token)) {
    res.status(404).send("Shared document not found or link expired.");
    return;
  }
  try {
    const shareLink = await store.getReportShareLink(token);
    if (!shareLink || shareLink.includeDoc === false) {
      res.status(404).send("This shared document link has expired or been revoked.");
      return;
    }
    const report = await store.getWhitePaperReport(shareLink.userId, shareLink.reportId);
    if (!report || report.status !== "completed") {
      res.status(404).send("Shared document is no longer available.");
      return;
    }
    const variantId = typeof req.query.variantId === "string" && req.query.variantId.trim()
      ? req.query.variantId.trim()
      : undefined;
    const prefs = await store.getPreferences(shareLink.userId).catch(() => null);
    const loaded = await getStoredDocumentContent({
      store,
      userId: shareLink.userId,
      report,
      variantId,
      brandKit: prefs?.brandKit,
    });
    if (!loaded) {
      res.status(404).send("Document is not available for this report.");
      return;
    }
    applyShareReaderSecurityHeaders((k, v) => res.setHeader(k, v));
    res.setHeader("Content-Type", "text/html; charset=utf-8");
    res.status(200).send(loaded.html);
  } catch (err: any) {
    console.warn("[share-reader] Document render failed:", err?.message || err);
    res.status(500).send("Could not render shared document.");
  }
}));

app.get("/r/:token/slides", shareReaderRateLimit, asyncHandler(async (req, res) => {
  const token = String(req.params.token || "").trim();
  if (!/^[a-f0-9]{64}$/.test(token)) {
    res.status(404).send("Shared slide deck not found or link expired.");
    return;
  }
  try {
    const shareLink = await store.getReportShareLink(token);
    if (!shareLink || !shareLink.includeSlidesLink) {
      res.status(404).send("This shared slide deck link has expired or been revoked.");
      return;
    }
    const report = await store.getWhitePaperReport(shareLink.userId, shareLink.reportId);
    if (!report || report.status !== "completed") {
      res.status(404).send("Shared slide deck is no longer available.");
      return;
    }
    const variantId = typeof req.query.variantId === "string" && req.query.variantId.trim()
      ? req.query.variantId.trim()
      : undefined;
    const variant = resolveSlidesVariant(report, variantId);
    if (!variant?.htmlAssetId) {
      res.status(404).send("Interactive native slide deck is not available for this report.");
      return;
    }
    const blob = await store.getWhitePaperAssetBlob(shareLink.userId, shareLink.reportId, variant.htmlAssetId);
    if (!blob || !blob.data.byteLength) {
      res.status(404).send("Slide deck file not found.");
      return;
    }
    const nonce = crypto.randomBytes(16).toString("base64");
    const html = injectSlidesCspNonce(blob.data.toString("utf8"), nonce);
    res.setHeader("Content-Type", "text/html; charset=utf-8");
    res.setHeader("Cache-Control", "private, no-store");
    res.setHeader("X-Content-Type-Options", "nosniff");
    res.setHeader(
      "Content-Security-Policy",
      `default-src 'none'; img-src 'self' data:; style-src 'unsafe-inline'; script-src 'nonce-${nonce}'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'`,
    );
    res.setHeader("Referrer-Policy", "no-referrer");
    res.setHeader("X-Robots-Tag", "noindex, nofollow");
    res.status(200).send(html);
  } catch (err: any) {
    console.warn("[share-reader] Native slides render failed:", err?.message || err);
    res.status(500).send("Could not render shared slide deck.");
  }
}));

app.get("/r/:token/infographic", shareReaderRateLimit, asyncHandler(async (req, res) => {
  const token = String(req.params.token || "").trim();
  if (!/^[a-f0-9]{64}$/.test(token)) {
    res.status(404).send("Shared infographic not found or link expired.");
    return;
  }
  try {
    const shareLink = await store.getReportShareLink(token);
    if (!shareLink || shareLink.includeInfographic === false) {
      res.status(404).send("This shared infographic link has expired or been revoked.");
      return;
    }
    const report = await store.getWhitePaperReport(shareLink.userId, shareLink.reportId);
    if (!report || report.infographicStatus !== "completed") {
      res.status(404).send("Shared infographic is no longer available.");
      return;
    }
    const variantId = typeof req.query.variantId === "string" && req.query.variantId.trim()
      ? req.query.variantId.trim()
      : undefined;
    const variant = resolveInfographicVariant(report, variantId);
    if (!variant) {
      res.status(404).send("Infographic not found.");
      return;
    }
    let primarySvg: string | undefined;
    let primaryImageDataUri: string | undefined;
    let carouselSvgs: string[] | undefined;

    if (variant.format === "carousel" && variant.carouselAssetIds && variant.carouselAssetIds.length > 0) {
      const blobs = await Promise.all(
        variant.carouselAssetIds.map(cid => store.getWhitePaperAssetBlob(shareLink.userId, shareLink.reportId, cid).catch(() => null)),
      );
      const renderedCards: string[] = [];
      for (const b of blobs) {
        if (!b || !b.data.byteLength) continue;
        if (b.mimeType.includes("svg")) {
          renderedCards.push(b.data.toString("utf8"));
        } else {
          const safeMime = /^image\/(png|jpeg|jpg|webp)$/i.test(b.mimeType) ? b.mimeType : "image/png";
          renderedCards.push(`<img src="data:${safeMime};base64,${b.data.toString("base64")}" alt="Carousel card" style="width:100%;height:auto;border-radius:10px;display:block;" />`);
        }
      }
      if (renderedCards.length > 0) carouselSvgs = renderedCards;
    }
    if (!carouselSvgs && variant.svgAssetId) {
      const svgBlob = await store.getWhitePaperAssetBlob(shareLink.userId, shareLink.reportId, variant.svgAssetId).catch(() => null);
      if (svgBlob && svgBlob.data.byteLength > 0) {
        primarySvg = svgBlob.data.toString("utf8");
      }
    }
    if (!carouselSvgs && !primarySvg) {
      const imgBlob = await store.getWhitePaperAssetBlob(shareLink.userId, shareLink.reportId, variant.assetId).catch(() => null);
      if (imgBlob && imgBlob.data.byteLength > 0) {
        if (imgBlob.mimeType.includes("svg")) {
          primarySvg = imgBlob.data.toString("utf8");
        } else {
          const safeMime = /^image\/(png|jpeg|jpg|webp)$/i.test(imgBlob.mimeType) ? imgBlob.mimeType : "image/png";
          primaryImageDataUri = `data:${safeMime};base64,${imgBlob.data.toString("base64")}`;
        }
      }
    }
    const html = renderPublicInfographicHtml({
      title: variant.title || report.title,
      subtitle: variant.caption,
      primarySvg,
      primaryImageDataUri,
      carouselSvgs,
      format: variant.format || (variant.orientation === "landscape" ? "landscape" : "portrait"),
      themeName: variant.visualThemeName,
    });
    res.setHeader("Content-Type", "text/html; charset=utf-8");
    res.setHeader("Cache-Control", "private, no-store");
    res.setHeader("X-Content-Type-Options", "nosniff");
    res.setHeader("Content-Security-Policy", "default-src 'none'; img-src 'self' data:; style-src 'unsafe-inline'; script-src 'none'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'");
    res.setHeader("Referrer-Policy", "no-referrer");
    res.setHeader("X-Robots-Tag", "noindex, nofollow");
    res.status(200).send(html);
  } catch (err: any) {
    console.warn("[share-reader] Infographic render failed:", err?.message || err);
    res.status(500).send("Could not render shared infographic.");
  }
}));

app.get("/r/:token/deck", shareReaderRateLimit, asyncHandler(async (req, res) => {
  const token = String(req.params.token || "").trim();
  if (!/^[a-f0-9]{64}$/.test(token)) {
    res.status(404).send("Shared study deck not found or link expired.");
    return;
  }
  try {
    const shareLink = await store.getReportShareLink(token);
    if (!shareLink || shareLink.includeStudyDeck === false) {
      res.status(404).send("This shared study deck link has expired or been revoked.");
      return;
    }
    const report = await store.getWhitePaperReport(shareLink.userId, shareLink.reportId);
    if (!report || report.status !== "completed") {
      res.status(404).send("Shared study deck is no longer available.");
      return;
    }
    const variantId = typeof req.query.variantId === "string" && req.query.variantId.trim()
      ? req.query.variantId.trim()
      : undefined;
    const nonce = crypto.randomBytes(16).toString("base64");
    const allowSync = shareLink.allowStudentSync === true;
    const rendered = await renderStoredStudyDeckHtml({
      store,
      userId: shareLink.userId,
      report,
      variantId,
      shareToken: token,
      allowStudentSync: allowSync,
      reviewEndpoint: allowSync ? `/r/${encodeURIComponent(token)}/deck/review` : undefined,
      cspNonce: nonce,
    });
    if (!rendered) {
      res.status(404).send("Study deck is not available for this report.");
      return;
    }
    res.setHeader("Content-Type", "text/html; charset=utf-8");
    res.setHeader("Cache-Control", "private, no-store");
    res.setHeader("X-Content-Type-Options", "nosniff");
    res.setHeader(
      "Content-Security-Policy",
      `default-src 'none'; ${allowSync ? "connect-src 'self'; " : ""}img-src 'self' data:; style-src 'unsafe-inline'; script-src 'nonce-${nonce}'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'`,
    );
    res.setHeader("Referrer-Policy", "no-referrer");
    res.setHeader("X-Robots-Tag", "noindex, nofollow");
    res.status(200).send(rendered.html);
  } catch (err: any) {
    console.warn("[share-reader] Study deck render failed:", err?.message || err);
    res.status(500).send("Could not render shared study deck.");
  }
}));

const StudentPortalDeckReviewSchema = z.object({
  variantId: z.string().max(80).optional(),
  cardId: z.string().min(1).max(80),
  rating: z.enum(["again", "hard", "good", "easy"]),
}).strict();

app.post("/r/:token/deck/review", shareReaderRateLimit, asyncHandler(async (req, res) => {
  const token = String(req.params.token || "").trim();
  if (!/^[a-f0-9]{64}$/.test(token)) {
    res.status(404).json({ error: "Shared study deck not found or link expired." });
    return;
  }
  const data = parseOr400(StudentPortalDeckReviewSchema, req.body || {}, res);
  if (!data) return;
  try {
    const shareLink = await store.getReportShareLink(token);
    if (!shareLink || shareLink.includeStudyDeck === false) {
      res.status(404).json({ error: "This shared study deck link has expired or been revoked." });
      return;
    }
    if (shareLink.allowStudentSync !== true) {
      res.status(403).json({ error: "Student study sync is not enabled for this link." });
      return;
    }
    const out = await recordStudyCardReview({
      store,
      userId: shareLink.userId,
      reportId: shareLink.reportId,
      variantId: data.variantId,
      cardId: data.cardId,
      rating: data.rating,
    });
    res.setHeader("Cache-Control", "private, no-store");
    res.status(200).json({ ok: true, variant: out.variant, card: out.card });
  } catch (err: any) {
    console.warn("[share-reader] Student deck review failed:", err?.message || err);
    const msg = String(err?.message || "Could not save flashcard review.");
    res.status(/not found/i.test(msg) ? 404 : 500).json({ error: msg });
  }
}));

app.get("/r/:token/tutorial.pdf", shareReaderRateLimit, asyncHandler(async (req, res) => {
  const token = String(req.params.token || "").trim();
  if (!/^[a-f0-9]{64}$/.test(token)) {
    res.status(404).end();
    return;
  }
  try {
    const shareLink = await store.getReportShareLink(token);
    if (!shareLink || shareLink.includeTutorial === false) {
      res.status(404).end();
      return;
    }
    const report = await store.getWhitePaperReport(shareLink.userId, shareLink.reportId);
    if (!report || report.status !== "completed") {
      res.status(404).end();
      return;
    }
    const variant = getTutorialVariant(report);
    if (!variant?.pdfAssetId) {
      res.status(404).send("Compiled PDF is not available for this tutorial.");
      return;
    }
    const descriptor = await store.openWhitePaperAssetStream(shareLink.userId, shareLink.reportId, variant.pdfAssetId);
    if (!descriptor || !descriptor.byteSize) {
      res.status(404).end();
      return;
    }
    await streamAssetDescriptor(req, res, descriptor, {
      defaultMimeType: "application/pdf",
      cacheControl: "private, no-store",
      disposition: "inline",
      extraHeaders: {
        "X-Content-Type-Options": "nosniff",
        "Referrer-Policy": "no-referrer",
        "X-Robots-Tag": "noindex, nofollow",
      },
    });
  } catch (err: any) {
    console.warn("[share-reader] Tutorial PDF stream failed:", err?.message || err);
    res.status(500).end();
  }
}));

app.get("/r/:token/tutorial-worksheet.pdf", shareReaderRateLimit, asyncHandler(async (req, res) => {
  const token = String(req.params.token || "").trim();
  if (!/^[a-f0-9]{64}$/.test(token)) {
    res.status(404).end();
    return;
  }
  try {
    const shareLink = await store.getReportShareLink(token);
    if (!shareLink || shareLink.includeTutorial === false) {
      res.status(404).end();
      return;
    }
    const report = await store.getWhitePaperReport(shareLink.userId, shareLink.reportId);
    if (!report || report.status !== "completed") {
      res.status(404).end();
      return;
    }
    const ensured = await ensureTutorialWorksheetPdf({
      store,
      userId: shareLink.userId,
      reportId: shareLink.reportId,
    });
    const descriptor = await store.openWhitePaperAssetStream(shareLink.userId, shareLink.reportId, ensured.assetId);
    if (!descriptor || !descriptor.byteSize) {
      res.status(404).end();
      return;
    }
    await streamAssetDescriptor(req, res, descriptor, {
      defaultMimeType: "application/pdf",
      cacheControl: "private, no-store",
      disposition: "inline",
      extraHeaders: {
        "X-Content-Type-Options": "nosniff",
        "Referrer-Policy": "no-referrer",
        "X-Robots-Tag": "noindex, nofollow",
      },
    });
  } catch (err: any) {
    if (err instanceof TutorialWorksheetError && err.statusCode === 404) {
      res.status(404).end();
      return;
    }
    if (err instanceof TutorialWorksheetError && err.statusCode === 503) {
      res.status(503).end();
      return;
    }
    console.warn("[share-reader] Tutorial worksheet PDF stream failed:", err?.message || err);
    res.status(500).end();
  }
}));

app.get("/r/:token/story/layer/:assetId", shareReaderRateLimit, asyncHandler(async (req, res) => {
  const token = String(req.params.token || "").trim();
  if (!/^[a-f0-9]{64}$/.test(token)) {
    res.status(404).end();
    return;
  }

  try {
    const shareLink = await store.getReportShareLink(token);
    if (!shareLink || shareLink.includeParallaxStory === false) {
      res.status(404).end();
      return;
    }
    const report = await store.getWhitePaperReport(shareLink.userId, shareLink.reportId);
    if (!report || report.status !== "completed") {
      res.status(404).end();
      return;
    }
    const variant = getParallaxStoryVariant(report);
    if (!variant) {
      res.status(404).end();
      return;
    }

    const rawAssetId = String(req.params.assetId || "").trim();
    const assetId = safeSeg(rawAssetId, "");
    if (!assetId || assetId !== rawAssetId || !getAllowedStoryLayerAssetIds(variant).has(assetId)) {
      res.status(404).end();
      return;
    }

    const descriptor = await store.openWhitePaperAssetStream(shareLink.userId, shareLink.reportId, assetId);
    if (!descriptor || !descriptor.byteSize) {
      res.status(404).end();
      return;
    }

    const isJpeg = assetId.endsWith("-scene");
    await streamAssetDescriptor(req, res, descriptor, {
      defaultMimeType: isJpeg ? "image/jpeg" : "image/png",
      cacheControl: "private, no-store",
      disposition: "inline",
      extraHeaders: {
        "X-Content-Type-Options": "nosniff",
        "Referrer-Policy": "no-referrer",
        "X-Robots-Tag": "noindex, nofollow",
      },
    });
  } catch (err: any) {
    console.warn("[share-reader] 2.5D story layer stream failed:", err?.message || err);
    res.status(500).end();
  }
}));

// ---- Cloud Scheduler Proactive Morning Briefing Trigger (Timing-Safe Auth) -
app.post("/api/cron/proactive-briefings", asyncHandler(async (req, res) => {
  const configuredSecret = (process.env.MEEKER_CRON_SECRET || "").trim();
  const headerSecret =
    String(req.header("x-meeker-cron-secret") || "").trim()
    || String(req.header("authorization") || "").replace(/^Bearer\s+/i, "").trim();

  if (!configuredSecret || !verifyTimingSafeSecret(headerSecret, configuredSecret)) {
    res.status(401).json({ error: "Unauthorized cron trigger" });
    return;
  }

  try {
    const summary = await dispatchProactiveMorningBriefings(store, new Date());
    console.log("[cron] Proactive morning briefings evaluated:", summary);
    res.json({ ok: true, ...summary });
  } catch (err: any) {
    console.error("[cron] Proactive morning briefings failed:", err?.message || err);
    res.status(500).json({ error: err?.message || "Briefing dispatch failed" });
  }
}));

// ---- Protected user routes -------------------------------------------------

const api = express.Router();
api.use((_req, res, next) => {
  applySecurityHeaders((k, v) => res.setHeader(k, v), true);
  next();
});
api.use(asyncHandler(verifyFirebaseAuth));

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

const ReminderListDescriptorSchema = z.object({
  id: z.string().min(1).max(160),
  title: z.string().min(1).max(120),
});

const LiveSchema = z.object({
  text: z.string().min(1).max(MAX_TRANSCRIPT_CHARS),
  currentLocalTime: z.string().max(64).optional(),
  liveSummary: z.string().max(MAX_TRANSCRIPT_CHARS).optional(),
  withPlan: z.boolean().optional(),
  withProof: z.boolean().optional(),
  conversation: z.boolean().optional(),
  reconcileEdits: z.boolean().optional(),
  sessionId: z.string().max(64).optional(),
  reminderLists: z.array(ReminderListDescriptorSchema).max(50).optional(),
});

async function annotateSuggestedReminderLists(
  userId: string,
  items: ActionItemRecord[],
  transcript: string,
  reminderLists?: Array<{ id: string; title: string }>,
  preservedIds?: ReadonlySet<string>,
): Promise<ActionItemRecord[]> {
  if (!isDecisionsApiEnabled() || !reminderLists || reminderLists.length < 2) return items;
  const availableTitles = reminderLists.map(l => l.title.trim()).filter(Boolean);
  if (availableTitles.length < 2) return items;
  const titleToList = new Map(reminderLists.map(l => [l.title.trim().toLowerCase(), l]));
  const targets = items
    .filter(i => i.kind === "task" && i.status === "pending" && !i.suggestedReminderListId && !preservedIds?.has(i.id))
    .slice(0, 6);
  if (targets.length === 0) return items;

  const routed = new Map<string, ActionItemRecord>();
  await Promise.all(
    targets.map(async task => {
      try {
        const decision = await routeReminderListWithDecisions({
          itemTitle: task.title,
          transcript,
          availableLists: availableTitles,
        });
        if (!decision || !decision.matchedListName || decision.confidence < 0.65) return;
        const matched = titleToList.get(decision.matchedListName.trim().toLowerCase());
        if (!matched) return;
        const updated = await store.updateActionItem(userId, task.id, {
          suggestedReminderListId: matched.id,
          suggestedReminderListName: matched.title,
        }).catch(() => null);
        if (updated) {
          routed.set(updated.id, updated);
          emitDecisionTelemetry(
            "reminder_list_routing",
            `Routed "${task.title.slice(0, 48)}" -> ${matched.title} (${Math.round(decision.confidence * 100)}% conf, ${decision.latencyMs}ms)`,
            {
              itemId: task.id,
              listTitle: matched.title,
              confidence: Number(decision.confidence.toFixed(2)),
              latencyMs: decision.latencyMs,
            },
            userId,
          );
        }
      } catch {
        // Non-fatal: keep default Reminders list
      }
    }),
  );

  if (routed.size === 0) return items;
  return items.map(i => routed.get(i.id) ?? i);
}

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
api.post("/live", aiRateLimit, asyncHandler(async (req, res) => {
  const data = parseOr400(LiveSchema, req.body, res);
  if (!data) return;
  const { userId, googleAccessToken } = getAuthContext(req);
  const sessionId = safeSeg(data.sessionId, `sess_${Date.now()}`);

  res.setHeader("Content-Type", "application/x-ndjson");
  res.setHeader("Cache-Control", "no-cache");
  res.flushHeaders();
  let clientClosed = false;
  // On Node 22 after express.json() consumes the request body, `req` is already closed;
  // listen on `res.once("close")` to reliably detect premature client disconnects.
  res.once("close", () => {
    if (!res.writableEnded) clientClosed = true;
  });
  const send = (obj: unknown) => {
    if (!clientClosed && !res.writableEnded && !res.destroyed) {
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

    const { errors } = await runOrchestrator({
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
        conversation: data.conversation === true,
        // A failed planning stage is not an instruction to clear all open proposals.
        reconcileEdits: Boolean(data.reconcileEdits && (!data.conversation || (latestPlan && !errors.plan))),
        transcriptText: effectiveTranscript,
      });
      syncedItems = await annotateSuggestedReminderLists(
        userId,
        syncRes.items,
        effectiveTranscript,
        data.reminderLists,
        syncRes.preservedIds,
      );
      if (!data.conversation) {
        await Promise.all([
          ...syncRes.prunedExternal.map(item => cleanupExternalWorkspaceItem(item, googleAccessToken)),
          ...syncRes.refinedExternal.map(item => updateExternalWorkspaceItem(item, googleAccessToken)),
        ]);
      }
    } else {
      syncedItems = await store.listActionItems(userId, { sessionId });
    }

    const compaction = computeCompaction(data.text, latestSummary);
    const existingSession = await store.getSession(userId, sessionId);
    const savedSession = await store.upsertSession({
      id: sessionId,
      userId,
      title: deriveSessionTitle(effectiveTranscript, latestPlan?.ideasSummary || existingSession?.ideasSummary),
      memoryEditedAt: existingSession?.memoryEditedAt,
      rawText: data.text,
      ...preservedSessionArtifacts(existingSession, {
        preserveCorrectedIfRawTextMatches: latestCorrected ? undefined : data.text,
      }),
      ...(latestCorrected ? { correctedText: latestCorrected } : {}),
      liveSummary: latestSummary,
      ideasSummary: latestPlan?.ideasSummary ?? existingSession?.ideasSummary ?? "",
      actionItemIds: syncedItems.filter(i => i.status !== "dismissed").map(i => i.id),
      compactionRatio: compaction.ratioPercent,
      wordCount: data.text.trim().split(/\s+/).length,
      createdAt: existingSession?.createdAt || new Date().toISOString(),
      updatedAt: new Date().toISOString(),
    });
    emitUserSyncEvent(userId, { type: "session_upsert", session: savedSession });
    if (didRunPlan) {
      for (const syncedItem of syncedItems) {
        emitUserSyncEvent(userId, { type: "action_upsert", item: syncedItem });
      }
      // ALWAYS emit synced (even when empty) so the client drops server-pruned pending/stale items.
      send({ stage: "synced", sessionId, actionItems: syncedItems, compaction });
    }
    ingestTranscriptToMemoryBank({ mirror: false, text: effectiveTranscript, sessionId, userId }).catch(() => {});
  } catch (error: any) {
    send({ stage: "fatal", error: error?.message || "Live pipeline failed." });
  } finally {
    if (!res.writableEnded) res.end();
  }
}));

const AnalyzeSchema = z.object({
  text: z.string().min(1).max(MAX_TRANSCRIPT_CHARS),
  currentLocalTime: z.string().max(64).optional(),
  liveSummary: z.string().max(MAX_TRANSCRIPT_CHARS).optional(),
  sessionId: z.string().max(64).optional(),
  includeSummary: z.boolean().optional(),
  conversation: z.boolean().optional(),
  reconcileEdits: z.boolean().optional(),
  reminderLists: z.array(ReminderListDescriptorSchema).max(50).optional(),
});

api.post("/analyze", aiRateLimit, asyncHandler(async (req, res) => {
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
      conversation: data.conversation === true,
      reconcileEdits: Boolean(data.reconcileEdits && (!data.conversation || plan)),
      transcriptText: data.text,
    });
    if (!data.conversation) {
      await Promise.all([
        ...syncRes.prunedExternal.map(item => cleanupExternalWorkspaceItem(item, googleAccessToken)),
        ...syncRes.refinedExternal.map(item => updateExternalWorkspaceItem(item, googleAccessToken)),
      ]);
    }
    const actionItems = await annotateSuggestedReminderLists(
      userId,
      syncRes.items,
      data.text,
      data.reminderLists,
      syncRes.preservedIds,
    );
    const liveSum = summary || data.liveSummary || "";
    const compaction = computeCompaction(data.text, liveSum);
    const previousSession = await store.getSession(userId, sessionId);
    const session = await store.upsertSession({
      id: sessionId,
      userId,
      memoryEditedAt: previousSession?.memoryEditedAt,
      title: deriveSessionTitle(data.text, parsed.ideasSummary),
      rawText: data.text,
      ...preservedSessionArtifacts(previousSession, { preserveCorrectedIfRawTextMatches: data.text }),
      liveSummary: liveSum,
      ideasSummary: parsed.ideasSummary,
      actionItemIds: actionItems.filter(i => i.status !== "dismissed").map(i => i.id),
      compactionRatio: compaction.ratioPercent,
      wordCount: data.text.trim().split(/\s+/).length,
      createdAt: previousSession?.createdAt || new Date().toISOString(),
      updatedAt: new Date().toISOString(),
    });
    emitUserSyncEvent(userId, { type: "session_upsert", session });
    for (const item of actionItems) {
      emitUserSyncEvent(userId, { type: "action_upsert", item });
    }
    ingestTranscriptToMemoryBank({ mirror: false, text: data.text, sessionId, userId }).catch(() => {});

    res.json({ sessionId, session, plan: parsed, actionItems, compaction });
  } catch (error: any) {
    res.status(500).json({ error: error?.message || "Analysis failed" });
  }
}));

const ProofSchema = z.object({ text: z.string().min(1).max(MAX_TRANSCRIPT_CHARS) });

api.post("/transcribe-correct", aiRateLimit, asyncHandler(async (req, res) => {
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
}));

const AudioSchema = z.object({
  audio: z.string().min(1).max(MAX_AUDIO_BASE64_CHARS),
  mimeType: z.string().max(100).optional(),
  enableDiarization: z.boolean().optional(),
  maxSpeakers: z.number().min(1).max(8).optional(),
});

api.post("/transcribe-audio", aiRateLimit, asyncHandler(async (req, res) => {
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
}));

const SearchSchema = z.object({
  query: z.string().min(1).max(MAX_QUERY_CHARS),
  depth: z.enum(["brief", "deep", "compare"]).optional(),
});

api.post("/search", aiRateLimit, asyncHandler(async (req, res) => {
  const data = parseOr400(SearchSchema, req.body, res);
  if (!data) return;
  const { userId } = getAuthContext(req);
  const depth = data.depth ?? "brief";
  try {
    const response = await askResearchAgent(data.query, depth, { userId });
    const rawSources = extractUniqueGroundingSources(response.grounding);
    const sources = rawSources.length ? await resolveGroundingSources(rawSources, 12) : [];
    const { condensed, inDepth } = splitTiers(response.text || "");
    res.json({ query: data.query, depth, condensed, inDepth, sources });
  } catch (error: any) {
    console.warn("[search] Grounded search failed:", { userId, query: data.query.slice(0, 120), error: error?.message || String(error) });
    res.status(500).json({ error: error?.message || "Grounded search failed" });
  }
}));

// ---- Publication White Paper Studio (Deep Research + Nano Banana Visuals + Exact SVG Charts) ----

const StartWhitePaperSchema = z.object({
  style: z.enum(["editorial", "consulting", "academic", "technical", "minimalist", "tufte"]).optional(),
  editorialVoice: z.enum(["briefer", "operator", "analyst", "scholar", "narrator"]).optional(),
  query: z.string().min(1).max(MAX_QUERY_CHARS).optional(),
  instructions: z.string().max(10_000).optional(),
});

api.post("/research/:itemId/whitepaper", aiRateLimit, asyncHandler(async (req, res) => {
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
      notes: data.instructions?.trim() || "",
      deliverableInstructions: data.instructions?.trim() || undefined,
      requestedArtifact: "whitepaper",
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
  if (isTerminalActionStatus(item.status)) {
    res.status(409).json({ error: `Cannot start white paper generation on a ${item.status} action item.` });
    return;
  }

  try {
    const started = await startWhitePaperJob({
      store,
      userId,
      item,
      style: data.style,
      editorialVoice: data.editorialVoice,
      instructions: data.instructions,
    });
    res.status(202).json({
      ok: true,
      report: started.report,
      item: started.item,
    });
  } catch (error: any) {
    res.status(500).json({ error: error?.message || "Could not start white paper generation" });
  }
}));

function withSynthesizedWhitePaperVariants(report: WhitePaperReport): WhitePaperReport {
  if (report.whitePaperVariants && report.whitePaperVariants.length > 0) return report;
  const synthesized = synthesizeLegacyWhitePaperVariants(report);
  if (synthesized.length === 0) return report;
  return {
    ...report,
    whitePaperVariants: synthesized,
    whitePaperActiveVariantId: report.whitePaperActiveVariantId || synthesized[0].id,
  };
}

api.get("/research/reports", asyncHandler(async (req, res) => {
  const { userId } = getAuthContext(req);
  const limit = Math.min(100, Math.max(1, Number(req.query.limit) || 20));
  const reports = (await store.listWhitePaperReports(userId, limit)).map(withSynthesizedWhitePaperVariants);
  const payload = JSON.stringify({ reports });
  const etag = computeWeakETag(payload);
  res.setHeader("ETag", etag);
  res.setHeader("Cache-Control", "private, no-cache");
  if (matchesIfNoneMatch(req.headers["if-none-match"], etag)) {
    res.status(304).end();
    return;
  }
  res.type("application/json").status(200).send(payload);
}));

const CancelStudioJobSchema = z.object({
  kind: z.enum(ALL_STUDIO_JOB_KINDS as [StudioJobKind, ...StudioJobKind[]]),
  actionItemId: z.string().max(120).optional(),
});

api.post("/research/reports/:reportId/cancel", asyncHandler(async (req, res) => {
  const data = parseOr400(CancelStudioJobSchema, req.body || {}, res);
  if (!data) return;
  const { userId } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "wp");
  const result = await cancelActiveStudioJob({
    store,
    userId,
    reportId,
    kind: data.kind,
    actionItemId: data.actionItemId,
  });
  res.json({
    ok: true,
    cancelled: result.cancelled,
    report: result.report ? withSynthesizedWhitePaperVariants(result.report) : null,
  });
}));

api.get("/research/reports/:reportId", asyncHandler(async (req, res) => {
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
  const healed = await reapStaleStudioReport({ store, userId, report });
  const payload = JSON.stringify({ report: withSynthesizedWhitePaperVariants(healed) });
  const etag = computeWeakETag(payload);
  res.setHeader("ETag", etag);
  res.setHeader("Cache-Control", "private, no-cache");
  if (matchesIfNoneMatch(req.headers["if-none-match"], etag)) {
    res.status(304).end();
    return;
  }
  res.type("application/json").status(200).send(payload);
}));

api.get("/research/reports/:reportId/assets/:assetId", asyncHandler(async (req, res) => {
  const { userId } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "wp");
  const assetId = safeSeg(req.params.assetId, "asset");
  const descriptor = await store.openWhitePaperAssetStream(userId, reportId, assetId);
  if (!descriptor) {
    res.status(404).json({ error: "White paper asset not found" });
    return;
  }
  await streamAssetDescriptor(req, res, descriptor, {
    defaultMimeType: "application/octet-stream",
    disposition: "inline",
  });
}));

const RegenerateAssetSchema = z.object({
  direction: z.string().max(500).optional(),
});

api.post("/research/reports/:reportId/assets/:assetId/regenerate", aiRateLimit, asyncHandler(async (req, res) => {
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
}));

api.get("/research/reports/:reportId/html", asyncHandler(async (req, res) => {
  const { userId } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "wp");
  const report = await store.getWhitePaperReport(userId, reportId);
  if (!report) {
    res.status(404).json({ error: "White paper report not found" });
    return;
  }
  const style = normalizeReportStyle(typeof req.query.style === "string" ? req.query.style : report.style);
  const visualTheme = normalizeVisualThemeId(
    typeof req.query.visualTheme === "string" ? req.query.visualTheme : report.googleDocThemeId,
  );
  const [blobs, prefs] = await Promise.all([
    hydrateReportAssetsBounded(
      report.assets,
      a => store.getWhitePaperAssetBlob(userId, reportId, a.id).catch(() => null),
    ),
    store.getPreferences(userId).catch(() => null),
  ]);
  const html = renderWhitePaperStandaloneHTML(report, blobs, style, prefs?.brandKit, visualTheme);
  applyReportHtmlSecurityHeaders((k, v) => res.setHeader(k, v));
  res.setHeader("Content-Type", "text/html; charset=utf-8");
  res.status(200).send(html);
}));

// ---- Opt-In Shareable Web Reader Links (Create / Revoke) -------------------

const CreateShareLinkSchema = z.object({
  ttlDays: z.number().int().min(1).max(90).optional(),
  includeSlidesLink: z.boolean().optional(),
  includeAudio: z.boolean().optional(),
  includeVideo: z.boolean().optional(),
  includeParallaxStory: z.boolean().optional(),
  includeTutorial: z.boolean().optional(),
  includeStudyDeck: z.boolean().optional(),
  includeExplainer: z.boolean().optional(),
  includeInfographic: z.boolean().optional(),
  includeKnowledgeMap: z.boolean().optional(),
  includePracticeExam: z.boolean().optional(),
  includeDecisionMatrix: z.boolean().optional(),
  includeSheet: z.boolean().optional(),
  includeDoc: z.boolean().optional(),
  allowStudentSync: z.boolean().optional(),
  regenerate: z.boolean().optional(),
});

api.post("/research/reports/:reportId/share", aiRateLimit, asyncHandler(async (req, res) => {
  const data = parseOr400(CreateShareLinkSchema, req.body || {}, res);
  if (!data) return;
  const { userId } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "wp");
  const publicBaseUrl = resolvePublicBaseUrl(req.headers, { protocol: req.protocol });
  try {
    const link = await createOrRefreshShareLink({
      store,
      userId,
      reportId,
      publicBaseUrl,
      ttlDays: data.ttlDays,
      includeSlidesLink: data.includeSlidesLink,
      includeAudio: data.includeAudio,
      includeVideo: data.includeVideo,
      includeParallaxStory: data.includeParallaxStory,
      includeTutorial: data.includeTutorial,
      includeStudyDeck: data.includeStudyDeck,
      includeExplainer: data.includeExplainer,
      includeInfographic: data.includeInfographic,
      includeKnowledgeMap: data.includeKnowledgeMap,
      includePracticeExam: data.includePracticeExam,
      includeDecisionMatrix: data.includeDecisionMatrix,
      includeSheet: data.includeSheet,
      includeDoc: data.includeDoc,
      allowStudentSync: data.allowStudentSync,
      regenerate: data.regenerate,
    });
    res.status(200).json({ ok: true, shareLink: link });
  } catch (err: any) {
    const msg = String(err?.message || "Could not create share link");
    const status = /not found/i.test(msg) ? 404 : /wait until/i.test(msg) ? 409 : 500;
    res.status(status).json({ error: msg });
  }
}));

api.delete("/research/reports/:reportId/share", asyncHandler(async (req, res) => {
  const { userId } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "wp");
  try {
    const result = await revokeReportShareLink({ store, userId, reportId });
    res.json({ ok: true, ...result });
  } catch (err: any) {
    res.status(500).json({ error: err?.message || "Could not revoke share link" });
  }
}));

// ---- Device Push Registration & Proactive Morning Briefing Test ------------

const deviceRegisterLimiter = new SlidingWindowRateLimiter(30, 60_000);
const deviceRegisterRateLimit: express.RequestHandler = (req, res, next) => {
  const { userId } = getAuthContext(req);
  const result = deviceRegisterLimiter.consume(userId);
  res.setHeader("X-RateLimit-Limit", String(result.limit));
  res.setHeader("X-RateLimit-Remaining", String(result.remaining));
  res.setHeader("X-RateLimit-Reset", String(result.resetEpochSeconds));
  if (!result.allowed) {
    res.setHeader("Retry-After", String(result.retryAfterSeconds));
    res.status(429).json({
      error: "Too many device registration requests. Please retry shortly.",
      retryAfterSeconds: result.retryAfterSeconds,
    });
    return;
  }
  next();
};

const RegisterDeviceSchema = z.object({
  deviceId: z.string().min(4).max(128),
  apnsToken: z.string().min(32).max(256).optional(),
  fcmToken: z.string().min(20).max(512).optional(),
  environment: z.enum(["sandbox", "production"]).optional(),
  timeZone: z.string().min(1).max(100).refine(isValidIanaTimeZone, "Invalid IANA timeZone").optional(),
  morningBriefingEnabled: z.boolean().optional(),
  morningBriefingHour: z.number().int().min(0).max(23).optional(),
  morningBriefingMinute: z.number().int().min(0).max(59).optional(),
});

api.post("/devices/register", deviceRegisterRateLimit, asyncHandler(async (req, res) => {
  const data = parseOr400(RegisterDeviceSchema, req.body || {}, res);
  if (!data) return;
  const { userId } = getAuthContext(req);
  const prefs = await store.getPreferences(userId);
  const saved = await store.upsertDevicePushRegistration({
    deviceId: safeSeg(data.deviceId, "ios"),
    userId,
    apnsToken: data.apnsToken,
    fcmToken: data.fcmToken,
    platform: "ios",
    environment: data.environment || "production",
    timeZone: data.timeZone || prefs.timeZone || "America/Los_Angeles",
    morningBriefingEnabled: data.morningBriefingEnabled ?? prefs.morningBriefingEnabled ?? false,
    morningBriefingHour: data.morningBriefingHour ?? prefs.morningBriefingHour ?? 7,
    morningBriefingMinute: data.morningBriefingMinute ?? prefs.morningBriefingMinute ?? 30,
    updatedAt: new Date().toISOString(),
  });
  res.json({ ok: true, device: saved });
}));

api.delete("/devices/:deviceId", asyncHandler(async (req, res) => {
  const { userId } = getAuthContext(req);
  const deviceId = safeSeg(req.params.deviceId, "ios");
  await store.deleteDevicePushRegistration(userId, deviceId);
  res.json({ ok: true });
}));

api.post("/briefing/test-push", aiRateLimit, asyncHandler(async (req, res) => {
  const { userId } = getAuthContext(req);
  const [prefs, items, devices] = await Promise.all([
    store.getPreferences(userId),
    store.listActionItems(userId),
    store.listDevicePushRegistrations(userId),
  ]);
  const payload = composeMorningBriefingPush({ items, timeZone: prefs.timeZone || "America/Los_Angeles" });
  const results = await Promise.all(devices.map(d => sendPushToDevice(d, payload)));
  const deliveredCount = results.filter(r => r.delivered).length;
  res.json({
    ok: true,
    preview: payload,
    registeredDevices: devices.length,
    deliveredCount,
    results,
  });
}));

// ---- Real-Time Live Meeting Mode (Diarized Chunked Meeting Studio) ---------

const StartMeetingSchema = z.object({
  title: z.string().max(120).optional(),
});

const MeetingChunkSchema = z.object({
  chunkIndex: z.number().int().min(0).max(1000),
  startSeconds: z.number().min(0).max(36_000),
  durationSeconds: z.number().min(1).max(300),
  audioBase64: z.string().max(MAX_MEETING_CHUNK_BASE64_CHARS).optional(),
  mimeType: z.string().max(80).optional(),
  transcriptText: z.string().max(20_000).optional(),
  maxSpeakers: z.number().int().min(2).max(8).optional(),
});

const RenameSpeakersSchema = z.object({
  speakerNames: z.record(z.string().max(40), z.string().max(60)),
});

const FinalizeMeetingSchema = z.object({
  title: z.string().max(120).optional(),
});

api.post("/meetings", aiRateLimit, asyncHandler(async (req, res) => {
  const data = parseOr400(StartMeetingSchema, req.body || {}, res);
  if (!data) return;
  const { userId } = getAuthContext(req);
  const meeting = await startMeetingSession({ store, userId, title: data.title });
  res.status(201).json({ ok: true, meeting });
}));

api.get("/meetings", asyncHandler(async (req, res) => {
  const { userId } = getAuthContext(req);
  const limit = Math.min(50, Math.max(1, Number(req.query.limit) || 20));
  const meetings = await store.listMeetingSessions(userId, limit);
  res.json({ ok: true, meetings });
}));

api.get("/meetings/:meetingId", asyncHandler(async (req, res) => {
  const { userId } = getAuthContext(req);
  const meetingId = safeSeg(req.params.meetingId, "mtg");
  const meeting = await store.getMeetingSession(userId, meetingId);
  if (!meeting) {
    res.status(404).json({ error: "Meeting session not found" });
    return;
  }
  const actionItems = await store.listActionItems(userId, { sessionId: meeting.id });
  res.json({ ok: true, meeting, actionItems });
}));

api.post("/meetings/:meetingId/chunk", aiRateLimit, asyncHandler(async (req, res) => {
  const data = parseOr400(MeetingChunkSchema, req.body || {}, res);
  if (!data) return;
  if (!data.audioBase64 && !data.transcriptText) {
    res.status(400).json({ error: "Provide either audioBase64 or transcriptText for meeting chunk." });
    return;
  }
  let safeMime: string | undefined;
  if (data.audioBase64) {
    const normalized = normalizeAudioMimeType(data.mimeType);
    if (!normalized) {
      res.status(400).json({ error: "Unsupported audio MIME type." });
      return;
    }
    safeMime = normalized;
  }
  const { userId } = getAuthContext(req);
  const meetingId = safeSeg(req.params.meetingId, "mtg");
  try {
    const result = await ingestMeetingChunk({
      store,
      userId,
      meetingId,
      chunkIndex: data.chunkIndex,
      startSeconds: data.startSeconds,
      durationSeconds: data.durationSeconds,
      audioBase64: data.audioBase64,
      mimeType: safeMime,
      transcriptText: data.transcriptText,
      maxSpeakers: data.maxSpeakers,
    });
    res.json({ ok: true, ...result });
  } catch (err: any) {
    const msg = String(err?.message || "Meeting chunk failed");
    res.status(/not found/i.test(msg) ? 404 : 500).json({ error: msg });
  }
}));

api.patch("/meetings/:meetingId/speakers", asyncHandler(async (req, res) => {
  const data = parseOr400(RenameSpeakersSchema, req.body || {}, res);
  if (!data) return;
  const { userId } = getAuthContext(req);
  const meetingId = safeSeg(req.params.meetingId, "mtg");
  try {
    const meeting = await renameMeetingSpeakers({
      store,
      userId,
      meetingId,
      speakerNames: data.speakerNames,
    });
    res.json({ ok: true, meeting });
  } catch (err: any) {
    const msg = String(err?.message || "Could not rename speakers");
    res.status(/not found/i.test(msg) ? 404 : 500).json({ error: msg });
  }
}));

api.post("/meetings/:meetingId/finalize", aiRateLimit, asyncHandler(async (req, res) => {
  const data = parseOr400(FinalizeMeetingSchema, req.body || {}, res);
  if (!data) return;
  const { userId } = getAuthContext(req);
  const meetingId = safeSeg(req.params.meetingId, "mtg");
  try {
    const result = await finalizeMeetingSession({
      store,
      userId,
      meetingId,
      title: data.title,
    });
    res.json({ ok: true, ...result });
  } catch (err: any) {
    const msg = String(err?.message || "Could not finalize meeting");
    res.status(/not found/i.test(msg) ? 404 : 500).json({ error: msg });
  }
}));

api.get("/research/reports/:reportId/bundle.zip", asyncHandler(async (req, res) => {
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
}));

const ExportGoogleDocSchema = z.object({
  style: z.enum(["editorial", "consulting", "academic", "technical", "minimalist", "tufte"]).optional(),
  visualTheme: z.string().max(64).optional(),
  visualThemeId: z.string().max(64).optional(),
  templateKind: z.enum([
    "executive_memo",
    "prd_rfc",
    "meeting_brief",
    "lab_report",
    "literature_review",
    "whitepaper_export",
  ]).optional(),
  instructions: z.string().max(1200).optional(),
  accessToken: z.string().min(10).optional(),
});

const SyncGoogleDocSchema = z.object({
  variantId: z.string().max(80).optional(),
  accessToken: z.string().min(10).optional(),
});

api.post("/research/reports/:reportId/google-doc", aiRateLimit, asyncHandler(async (req, res) => {
  const data = parseOr400(ExportGoogleDocSchema, req.body || {}, res);
  if (!data) return;
  const { userId, googleAccessToken } = getAuthContext(req);
  const rawToken = data.accessToken || googleAccessToken;
  const token = rawToken && rawToken !== "sandbox" ? rawToken : undefined;
  const reportId = safeSeg(req.params.reportId, "wp");
  const visualTheme = data.visualTheme || data.visualThemeId;
  try {
    // When a purpose-built template or custom instructions are provided OR no Google token is connected,
    // use the zero-OAuth native Purpose-Built Document Studio (.docx + Markdown + HTML + optional Drive sync).
    const useNativeStudio = Boolean(data.templateKind || data.instructions?.trim() || !token);
    if (useNativeStudio) {
      const result = await createNativeDocumentVariant({
        store,
        userId,
        reportId,
        templateKind: data.templateKind ? normalizeDocumentTemplateKind(data.templateKind) : "executive_memo",
        style: data.style,
        visualTheme,
        instructions: data.instructions,
        googleAccessToken: token,
      });
      res.status(200).json({ ok: true, ...result });
      return;
    }

    const result = await exportWhitePaperToGoogleDocs({
      store,
      userId,
      reportId,
      googleAccessToken: token!,
      style: data.style,
      visualTheme,
    });
    res.status(200).json({ ok: true, ...result });
  } catch (error: any) {
    const msg = String(error?.message || "Document creation failed");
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
}));

api.get("/research/reports/:reportId/google-doc/content", asyncHandler(async (req, res) => {
  const { userId } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "wp");
  const variantId = typeof req.query.variantId === "string" && req.query.variantId.trim()
    ? req.query.variantId.trim()
    : undefined;
  const report = await store.getWhitePaperReport(userId, reportId);
  if (!report) {
    res.status(404).json({ error: "Research report not found" });
    return;
  }
  const prefs = await store.getPreferences(userId).catch(() => null);
  const loaded = await getStoredDocumentContent({
    store,
    userId,
    report,
    variantId,
    brandKit: prefs?.brandKit,
  });
  if (!loaded) {
    res.status(404).json({ error: "Document variant not found" });
    return;
  }
  res.status(200).json({
    ok: true,
    variant: loaded.variant,
    markdown: loaded.markdown,
    html: loaded.html,
    variants: report.googleDocVariants || [loaded.variant],
  });
}));

api.get("/research/reports/:reportId/google-doc/export", asyncHandler(async (req, res) => {
  const { userId } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "wp");
  const rawFmt = String(req.query.format || "docx").toLowerCase();
  const format: "docx" | "md" | "html" = rawFmt === "md" || rawFmt === "markdown"
    ? "md"
    : rawFmt === "html"
      ? "html"
      : "docx";
  const variantId = typeof req.query.variantId === "string" && req.query.variantId.trim()
    ? req.query.variantId.trim()
    : undefined;
  const report = await store.getWhitePaperReport(userId, reportId);
  if (!report) {
    res.status(404).json({ error: "Research report not found" });
    return;
  }
  const prefs = await store.getPreferences(userId).catch(() => null);
  const exported = await getStoredDocumentExport({
    store,
    userId,
    report,
    format,
    variantId,
    brandKit: prefs?.brandKit,
  });
  if (!exported) {
    res.status(404).json({ error: "Document variant not found for export" });
    return;
  }
  res.setHeader("Content-Type", exported.mimeType);
  res.setHeader("Content-Disposition", `attachment; filename="${exported.fileName}"`);
  res.setHeader("Cache-Control", "private, no-store");
  res.status(200).send(exported.data);
}));

api.post("/research/reports/:reportId/google-doc/sync", aiRateLimit, asyncHandler(async (req, res) => {
  const data = parseOr400(SyncGoogleDocSchema, req.body || {}, res);
  if (!data) return;
  const { userId, googleAccessToken } = getAuthContext(req);
  const token = data.accessToken || googleAccessToken;
  if (!token || token === "sandbox") {
    res.status(401).json({
      error: "Connect your Google account in Meeker Settings to sync this document to Google Docs.",
      code: "GOOGLE_AUTH_REQUIRED",
    });
    return;
  }
  const reportId = safeSeg(req.params.reportId, "wp");
  try {
    const synced = await syncDocumentVariantToGoogleDocs({
      store,
      userId,
      reportId,
      googleAccessToken: token,
      variantId: data.variantId,
    });
    res.status(200).json({ ok: true, ...synced });
  } catch (error: any) {
    const msg = String(error?.message || "Could not sync document to Google Docs");
    const status = /not found/i.test(msg) ? 404 : /401|unauthenticated/i.test(msg) ? 401 : /403|forbidden|permission/i.test(msg) ? 403 : 500;
    res.status(status).json({ error: msg });
  }
}));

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
  style: z.enum(["editorial", "consulting", "academic", "technical", "minimalist", "tufte"]).optional(),
  wordCount: z.number().int().min(1).max(200_000).optional(),
  estimatedReadMinutes: z.number().int().min(1).max(600).optional(),
});

const FullAudioSchema = z.object({
  voiceName: z.string().max(40).optional(),
  format: z.enum(["audiobook", "podcast", "immersive"]).optional(),
  immersive: ImmersiveSettingsSchema.optional(),
  podcastStyle: z.enum(["educational", "conversational", "interview", "storytelling", "debate", "newscast"]).optional(),
  cohostVoiceName: z.string().max(40).optional(),
  force: z.boolean().optional(),
  // Oversized fallback metadata (e.g. a long source catalog) shouldn't
  // prevent rendering a valid stored report. Only accept a validated seed.
  fallbackReport: FallbackWhitePaperSchema.extend({
    markdown: z.string().trim().min(1).max(200_000),
  }).optional().catch(undefined),
}).refine(data => (data.format === "immersive") === Boolean(data.immersive), {
  path: ["immersive"],
  message: "Provide cast and sound settings only for the immersive format.",
});

const GoogleSlidesSchema = z.object({
  style: z.enum(["editorial", "consulting", "academic", "technical", "minimalist", "tufte"]).optional(),
  visualTheme: z.string().max(64).optional(),
  createNewVariant: z.boolean().optional(),
  deckMode: z.enum(["executive", "strategy", "keynote", "technical"]).optional(),
  targetSlideCount: z.number().int().min(5).max(30).optional(),
  audience: z.string().max(120).optional(),
  instructions: z.string().max(1200).optional(),
  freshTopicQuery: z.string().max(MAX_QUERY_CHARS).optional(),
  accessToken: z.string().min(10).optional(),
  force: z.boolean().optional(),
  fallbackReport: FallbackWhitePaperSchema.optional(),
});

api.post("/research/reports/:reportId/google-slides", aiRateLimit, asyncHandler(async (req, res) => {
  const data = parseOr400(GoogleSlidesSchema, req.body || {}, res);
  if (!data) return;
  const { userId, googleAccessToken } = getAuthContext(req);
  const rawToken = data.accessToken || googleAccessToken;
  const token = rawToken && rawToken !== "sandbox" ? rawToken : undefined;
  const reportId = safeSeg(req.params.reportId, "wp");
  const publicBaseUrl = resolvePublicBaseUrl(req.headers, { protocol: req.protocol });

  try {
    const report = await startGoogleSlidesJob({
      store,
      userId,
      reportId,
      googleAccessToken: token,
      publicBaseUrl,
      style: data.style,
      visualTheme: data.visualTheme,
      createNewVariant: data.createNewVariant,
      deckMode: data.deckMode,
      targetSlideCount: data.targetSlideCount,
      audience: data.audience,
      instructions: data.instructions,
      freshTopicQuery: data.freshTopicQuery,
      force: data.force,
      fallbackReport: data.fallbackReport,
    });
    res.status(202).json({ ok: true, report });
  } catch (error: any) {
    const msg = String(error?.message || "Could not start Slides Studio");
    console.warn(`[google-slides] Failed for ${reportId} (user=${userId}):`, msg);
    const status = /not found/i.test(msg) ? 404 : /wait until/i.test(msg) ? 409 : 500;
    res.status(status).json({ error: msg });
  }
}));

const RefineSlidesSchema = z.object({
  instructions: z.string().min(3).max(1500),
  style: z.enum(["editorial", "consulting", "academic", "technical", "minimalist", "tufte"]).optional(),
  visualTheme: z.string().max(64).optional(),
  createNewVariant: z.boolean().optional(),
  deckMode: z.enum(["executive", "strategy", "keynote", "technical"]).optional(),
  targetSlideCount: z.number().int().min(5).max(30).optional(),
  accessToken: z.string().min(10).optional(),
});

api.post("/research/reports/:reportId/google-slides/refine", aiRateLimit, asyncHandler(async (req, res) => {
  const data = parseOr400(RefineSlidesSchema, req.body || {}, res);
  if (!data) return;
  const { userId, googleAccessToken } = getAuthContext(req);
  const rawToken = data.accessToken || googleAccessToken;
  const token = rawToken && rawToken !== "sandbox" ? rawToken : undefined;
  const reportId = safeSeg(req.params.reportId, "wp");
  const publicBaseUrl = resolvePublicBaseUrl(req.headers, { protocol: req.protocol });
  try {
    const report = await refineGoogleSlidesJob({
      store,
      userId,
      reportId,
      googleAccessToken: token,
      publicBaseUrl,
      instructions: data.instructions,
      style: data.style,
      visualTheme: data.visualTheme,
      createNewVariant: data.createNewVariant,
      deckMode: data.deckMode,
      targetSlideCount: data.targetSlideCount,
    });
    res.status(202).json({ ok: true, report });
  } catch (error: any) {
    const msg = String(error?.message || "Could not refine slides");
    const status = /not found/i.test(msg) ? 404 : /wait until/i.test(msg) ? 409 : 500;
    res.status(status).json({ error: msg });
  }
}));

api.get("/research/reports/:reportId/google-slides/html", asyncHandler(async (req, res) => {
  const { userId } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "wp");
  const report = await store.getWhitePaperReport(userId, reportId);
  if (!report) {
    res.status(404).json({ error: "Research report not found" });
    return;
  }
  const variantId = typeof req.query.variantId === "string" ? req.query.variantId.trim() : undefined;
  const variant = resolveSlidesVariant(report, variantId);
  if (!variant?.htmlAssetId) {
    res.status(404).json({ error: "Native HTML slide deck has not been generated for this variant." });
    return;
  }
  const blob = await store.getWhitePaperAssetBlob(userId, reportId, variant.htmlAssetId);
  if (!blob || !blob.data.byteLength) {
    res.status(404).json({ error: "Native HTML slide deck blob not found." });
    return;
  }
  const nonce = crypto.randomBytes(16).toString("base64");
  const html = injectSlidesCspNonce(blob.data.toString("utf8"), nonce);
  res.setHeader("Content-Type", "text/html; charset=utf-8");
  res.setHeader("Cache-Control", "private, no-store");
  res.setHeader("X-Content-Type-Options", "nosniff");
  res.setHeader(
    "Content-Security-Policy",
    `default-src 'none'; img-src 'self' data:; style-src 'unsafe-inline'; script-src 'nonce-${nonce}'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'`,
  );
  res.status(200).send(html);
}));

api.get("/research/reports/:reportId/google-slides/handout", asyncHandler(async (req, res) => {
  const { userId } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "wp");
  const report = await store.getWhitePaperReport(userId, reportId);
  if (!report) {
    res.status(404).json({ error: "Research report not found" });
    return;
  }
  const variantId = typeof req.query.variantId === "string" ? req.query.variantId.trim() : undefined;
  const variant = resolveSlidesVariant(report, variantId);
  if (!variant?.handoutAssetId) {
    res.status(404).json({ error: "Speaker-notes handout has not been generated for this variant." });
    return;
  }
  const blob = await store.getWhitePaperAssetBlob(userId, reportId, variant.handoutAssetId);
  if (!blob || !blob.data.byteLength) {
    res.status(404).json({ error: "Speaker-notes handout blob not found." });
    return;
  }
  res.setHeader("Content-Type", "text/html; charset=utf-8");
  res.setHeader("Cache-Control", "private, no-store");
  res.setHeader("X-Content-Type-Options", "nosniff");
  res.setHeader("Content-Security-Policy", "default-src 'none'; img-src 'self' data:; style-src 'unsafe-inline'; script-src 'none'; frame-ancestors 'none'");
  res.status(200).send(blob.data.toString("utf8"));
}));

api.get("/research/reports/:reportId/google-slides/export.pptx", asyncHandler(async (req, res) => {
  const { userId } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "wp");
  const report = await store.getWhitePaperReport(userId, reportId);
  if (!report) {
    res.status(404).json({ error: "Research report not found" });
    return;
  }
  const variantId = typeof req.query.variantId === "string" ? req.query.variantId.trim() : undefined;
  const variant = resolveSlidesVariant(report, variantId);
  if (!variant?.pptxAssetId) {
    res.status(404).json({ error: "PowerPoint (.pptx) export is not available for this slide variant." });
    return;
  }
  const descriptor = await store.openWhitePaperAssetStream(userId, reportId, variant.pptxAssetId);
  if (!descriptor || !descriptor.byteSize) {
    res.status(404).json({ error: "PowerPoint file not found." });
    return;
  }
  await streamAssetDescriptor(req, res, descriptor, {
    defaultMimeType: "application/vnd.openxmlformats-officedocument.presentationml.presentation",
    cacheControl: "private, no-store",
    disposition: "attachment",
  });
}));

api.get("/research/reports/:reportId/google-slides/storyboard", asyncHandler(async (req, res) => {
  const { userId } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "wp");
  const report = await store.getWhitePaperReport(userId, reportId);
  if (!report) {
    res.status(404).json({ error: "Research report not found" });
    return;
  }
  const variantId = typeof req.query.variantId === "string" ? req.query.variantId.trim() : undefined;
  const variant = resolveSlidesVariant(report, variantId);
  if (!variant?.storyboardAssetId) {
    res.status(404).json({ error: "Slide storyboard is not available for this variant." });
    return;
  }
  const blob = await store.getWhitePaperAssetBlob(userId, reportId, variant.storyboardAssetId);
  if (!blob || !blob.data.byteLength) {
    res.status(404).json({ error: "Slide storyboard blob not found." });
    return;
  }
  res.setHeader("Content-Type", "application/json; charset=utf-8");
  res.setHeader("Cache-Control", "private, no-store");
  res.status(200).send(blob.data.toString("utf8"));
}));

const SyncSlidesSchema = z.object({
  variantId: z.string().max(120).optional(),
  accessToken: z.string().min(10).optional(),
});

api.post("/research/reports/:reportId/google-slides/sync", aiRateLimit, asyncHandler(async (req, res) => {
  const data = parseOr400(SyncSlidesSchema, req.body || {}, res);
  if (!data) return;
  const { userId, googleAccessToken } = getAuthContext(req);
  const token = data.accessToken || googleAccessToken;
  if (!token || token === "sandbox") {
    res.status(401).json({
      error: "Connect your Google account in Meeker Settings to sync this deck to Google Slides.",
      code: "GOOGLE_AUTH_REQUIRED",
    });
    return;
  }
  const reportId = safeSeg(req.params.reportId, "wp");
  const publicBaseUrl = resolvePublicBaseUrl(req.headers, { protocol: req.protocol });
  try {
    const synced = await syncSlidesVariantToGoogleSlides({
      store,
      userId,
      reportId,
      variantId: data.variantId,
      googleAccessToken: token,
      publicBaseUrl,
    });
    res.status(200).json({ ok: true, report: synced.report, slidesUrl: synced.slidesUrl, slidesId: synced.slidesId });
  } catch (error: any) {
    const msg = String(error?.message || "Could not sync slide deck to Google Slides");
    const status = /not found/i.test(msg) ? 404 : /connect your google/i.test(msg) ? 401 : 500;
    res.status(status).json({ error: msg });
  }
}));

const SlideCritiqueSchema = z.object({
  preset: z.enum(["counter_narrative", "throughline", "belief_shift", "cold_open", "timing"]),
  fallbackReport: FallbackWhitePaperSchema.optional(),
});

api.post("/research/reports/:reportId/google-slides/critique", aiRateLimit, asyncHandler(async (req, res) => {
  const data = parseOr400(SlideCritiqueSchema, req.body || {}, res);
  if (!data) return;
  const { userId } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "wp");
  try {
    const critique = await critiqueWhitePaperSlides({
      store,
      userId,
      reportId,
      preset: data.preset,
      fallbackReport: data.fallbackReport,
    });
    res.status(200).json({ ok: true, critique });
  } catch (error: any) {
    const msg = String(error?.message || "Could not critique presentation");
    const status = /not found/i.test(msg) ? 404 : 500;
    res.status(status).json({ error: msg });
  }
}));

// ---- Infographic Studio (Portrait 3:4 & Landscape 16:9) --------------------

const InfographicJobSchema = z.object({
  orientation: z.enum(["portrait", "landscape"]).optional(),
  style: z.enum(["editorial", "consulting", "academic", "technical", "minimalist", "tufte"]).optional(),
  format: z.enum(["portrait", "landscape", "carousel", "print_sheet"]).optional(),
  renderMode: z.enum(["hybrid_vector", "illustrated"]).optional(),
  visualTheme: z.string().max(64).optional(),
  createNewVariant: z.boolean().optional(),
  instructions: z.string().max(1500).optional(),
  force: z.boolean().optional(),
  accessToken: z.string().min(10).optional(),
  fallbackReport: FallbackWhitePaperSchema.optional(),
});

const StandaloneInfographicSchema = z.object({
  query: z.string().min(2).max(MAX_QUERY_CHARS),
  orientation: z.enum(["portrait", "landscape"]).optional(),
  format: z.enum(["portrait", "landscape", "carousel", "print_sheet"]).optional(),
  renderMode: z.enum(["hybrid_vector", "illustrated"]).optional(),
  style: z.enum(["editorial", "consulting", "academic", "technical", "minimalist", "tufte"]).optional(),
  visualTheme: z.string().max(64).optional(),
  actionItemId: z.string().max(120).optional(),
  instructions: z.string().max(1500).optional(),
  accessToken: z.string().min(10).optional(),
});

const RefineInfographicSchema = z.object({
  instructions: z.string().min(3).max(1500),
  orientation: z.enum(["portrait", "landscape"]).optional(),
  format: z.enum(["portrait", "landscape", "carousel", "print_sheet"]).optional(),
  renderMode: z.enum(["hybrid_vector", "illustrated"]).optional(),
  style: z.enum(["editorial", "consulting", "academic", "technical", "minimalist", "tufte"]).optional(),
  visualTheme: z.string().max(64).optional(),
  sourceVariantId: z.string().max(64).optional(),
  createNewVariant: z.boolean().optional(),
  accessToken: z.string().min(10).optional(),
});

const PatchInfographicTextSchema = z.object({
  title: z.string().trim().min(1).max(120).optional(),
  subtitle: z.string().trim().max(220).optional(),
  footerSourceLine: z.string().trim().max(160).optional(),
  sections: z.array(z.object({
    heading: z.string().trim().min(1).max(80),
    stat: z.string().trim().max(28).optional(),
    statLabel: z.string().trim().max(56).optional(),
    bullets: z.array(z.string().trim().max(160)).max(5),
  })).min(1).max(6).optional(),
});

api.post("/research/reports/:reportId/infographic", aiRateLimit, asyncHandler(async (req, res) => {
  const data = parseOr400(InfographicJobSchema, req.body || {}, res);
  if (!data) return;
  const { userId, googleAccessToken } = getAuthContext(req);
  const rawToken = data.accessToken || googleAccessToken;
  const token = rawToken && rawToken !== "sandbox" ? rawToken : undefined;
  const reportId = safeSeg(req.params.reportId, "wp");
  try {
    const prefs = await store.getPreferences(userId).catch(() => null);
    const report = await startWhitePaperInfographic({
      store,
      userId,
      reportId,
      orientation: data.orientation ?? prefs?.defaultInfographicOrientation,
      format: data.format,
      renderMode: data.renderMode,
      style: data.style ?? prefs?.reportStyle,
      visualTheme: data.visualTheme ?? prefs?.defaultInfographicThemeId,
      createNewVariant: data.createNewVariant,
      instructions: data.instructions,
      force: data.force,
      googleAccessToken: token,
      brandKit: prefs?.brandKit,
      fallbackReport: data.fallbackReport,
    });
    res.status(report.infographicStatus === "completed" ? 200 : 202).json({ ok: true, report });
  } catch (error: any) {
    const msg = String(error?.message || "Could not start Infographic Studio");
    console.warn(`[infographic] Failed for ${reportId} (user=${userId}):`, msg);
    const status = /not found/i.test(msg) ? 404 : /wait until/i.test(msg) ? 409 : 500;
    res.status(status).json({ error: msg });
  }
}));

api.post("/research/infographic", aiRateLimit, asyncHandler(async (req, res) => {
  const data = parseOr400(StandaloneInfographicSchema, req.body || {}, res);
  if (!data) return;
  const { userId, googleAccessToken } = getAuthContext(req);
  const rawToken = data.accessToken || googleAccessToken;
  const token = rawToken && rawToken !== "sandbox" ? rawToken : undefined;
  try {
    const prefs = await store.getPreferences(userId).catch(() => null);
    const orientation = normalizeInfographicOrientation(data.orientation ?? prefs?.defaultInfographicOrientation);
    const orientLabel = orientation === "landscape" ? "Landscape 16:9" : "Portrait 3:4";
    const now = new Date().toISOString();
    const actionItemId = data.actionItemId
      ? safeSeg(data.actionItemId, `info_${crypto.randomUUID().slice(0, 12)}`)
      : `info_${crypto.randomUUID().slice(0, 12)}`;
    const existingItem = await store.getActionItem(userId, actionItemId).catch(() => null);
    if (existingItem && existingItem.kind !== "searchQuery") {
      res.status(400).json({ error: "Infographic generation requires a research item" });
      return;
    }
    if (existingItem && isTerminalActionStatus(existingItem.status)) {
      res.status(409).json({ error: `Cannot start infographic generation on a ${existingItem.status} action item.` });
      return;
    }
    const actionItem = existingItem
      ? (await store.updateActionItem(userId, actionItemId, {
          infographicStatus: "researching",
          infographicProgress: 6,
          infographicOrientation: orientation,
          ...(data.instructions ? { deliverableInstructions: data.instructions } : {}),
          error: undefined,
        })) ?? existingItem
      : await store.upsertActionItem({
          id: actionItemId,
          userId,
          sessionId: "infographic-studio",
          kind: "searchQuery",
          title: data.query.trim(),
          notes: `${orientLabel} Infographic`,
          status: "pending",
          requestedArtifact: "infographic",
          requestedInfographicOrientation: orientation,
          deliverableInstructions: data.instructions,
          infographicStatus: "researching",
          infographicProgress: 6,
          infographicOrientation: orientation,
          uncertain: false,
          explicitCommand: true,
          createdAt: now,
          updatedAt: now,
        });
    emitUserSyncEvent(userId, { type: "action_upsert", item: actionItem });
    const report = await startStandaloneInfographic({
      store,
      userId,
      query: data.query.trim(),
      orientation,
      format: data.format,
      renderMode: data.renderMode,
      style: data.style ?? prefs?.reportStyle,
      visualTheme: data.visualTheme ?? prefs?.defaultInfographicThemeId,
      actionItemId,
      instructions: data.instructions,
      googleAccessToken: token,
      brandKit: prefs?.brandKit,
    });
    res.status(202).json({ ok: true, item: actionItem, report });
  } catch (error: any) {
    const msg = String(error?.message || "Could not start standalone infographic");
    console.warn(`[infographic] Standalone start failed (user=${userId}):`, msg);
    res.status(500).json({ error: msg });
  }
}));

api.post("/research/reports/:reportId/infographic/refine", aiRateLimit, asyncHandler(async (req, res) => {
  const data = parseOr400(RefineInfographicSchema, req.body || {}, res);
  if (!data) return;
  const { userId, googleAccessToken } = getAuthContext(req);
  const rawToken = data.accessToken || googleAccessToken;
  const token = rawToken && rawToken !== "sandbox" ? rawToken : undefined;
  const reportId = safeSeg(req.params.reportId, "wp");
  try {
    const prefs = await store.getPreferences(userId).catch(() => null);
    const report = await refineWhitePaperInfographic({
      store,
      userId,
      reportId,
      instructions: data.instructions,
      orientation: data.orientation,
      format: data.format,
      renderMode: data.renderMode,
      style: data.style,
      visualTheme: data.visualTheme,
      sourceVariantId: data.sourceVariantId,
      createNewVariant: data.createNewVariant,
      googleAccessToken: token,
      brandKit: prefs?.brandKit,
    });
    res.status(202).json({ ok: true, report });
  } catch (error: any) {
    const msg = String(error?.message || "Could not refine infographic");
    const status = /not found/i.test(msg) ? 404 : /wait until/i.test(msg) ? 409 : 500;
    res.status(status).json({ error: msg });
  }
}));

api.delete("/research/reports/:reportId/infographic/variants/:variantId", asyncHandler(async (req, res) => {
  const { userId } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "wp");
  const variantId = safeSeg(req.params.variantId, "");
  if (!variantId) {
    res.status(400).json({ error: "Invalid variantId" });
    return;
  }
  try {
    const report = await deleteInfographicVariant({ store, userId, reportId, variantId });
    res.status(200).json({ ok: true, report });
  } catch (error: any) {
    const msg = String(error?.message || "Could not delete infographic variant");
    const status = /not found/i.test(msg) ? 404 : 500;
    res.status(status).json({ error: msg });
  }
}));

api.get("/research/reports/:reportId/infographic/image", asyncHandler(async (req, res) => {
  const { userId } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "wp");
  const report = await store.getWhitePaperReport(userId, reportId);
  if (!report) {
    res.status(404).json({ error: "Infographic report not found" });
    return;
  }
  const requestedAssetId = typeof req.query.assetId === "string" && req.query.assetId.trim()
    ? safeSeg(req.query.assetId.trim(), "")
    : "";
  let assetId = report.infographicAssetId || INFOGRAPHIC_ASSET_ID;
  if (requestedAssetId) {
    const allowedAssets = new Set<string>([
      INFOGRAPHIC_ASSET_ID,
      ...(report.infographicAssetId ? [report.infographicAssetId] : []),
      ...((report.infographicVariants || []).flatMap(v => [
        v.assetId,
        ...(v.svgAssetId ? [v.svgAssetId] : []),
        ...(v.carouselAssetIds || []),
      ])),
    ]);
    if (!allowedAssets.has(requestedAssetId)) {
      res.status(404).json({ error: "Requested infographic variant asset not found" });
      return;
    }
    assetId = requestedAssetId;
  }
  const descriptor = await store.openWhitePaperAssetStream(userId, reportId, assetId);
  if (!descriptor) {
    res.status(404).json({ error: "Infographic image has not been generated yet" });
    return;
  }
  await streamAssetDescriptor(req, res, descriptor, {
    defaultMimeType: "image/png",
    disposition: "inline",
  });
}));

api.get("/research/reports/:reportId/infographic/svg", asyncHandler(async (req, res) => {
  const { userId } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "wp");
  const report = await store.getWhitePaperReport(userId, reportId);
  if (!report) {
    res.status(404).json({ error: "Infographic report not found" });
    return;
  }
  const variantId = typeof req.query.variantId === "string" ? req.query.variantId.trim() : undefined;
  const variant = resolveInfographicVariant(report, variantId);
  if (!variant?.svgAssetId) {
    res.status(404).json({ error: "Vector SVG is not available for this infographic variant." });
    return;
  }
  const blob = await store.getWhitePaperAssetBlob(userId, reportId, variant.svgAssetId);
  if (!blob || !blob.data.byteLength) {
    res.status(404).json({ error: "Vector SVG file not found." });
    return;
  }
  res.setHeader("Content-Type", "image/svg+xml; charset=utf-8");
  res.setHeader("Cache-Control", "private, no-store");
  res.setHeader("X-Content-Type-Options", "nosniff");
  res.status(200).send(blob.data.toString("utf8"));
}));

api.get("/research/reports/:reportId/infographic/plan", asyncHandler(async (req, res) => {
  const { userId } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "wp");
  const report = await store.getWhitePaperReport(userId, reportId);
  if (!report) {
    res.status(404).json({ error: "Infographic report not found" });
    return;
  }
  const variantId = typeof req.query.variantId === "string" ? req.query.variantId.trim() : undefined;
  const variant = resolveInfographicVariant(report, variantId);
  const planId = variant?.planAssetId || (variant ? `infographic-plan-${variant.id}` : INFOGRAPHIC_PLAN_ASSET_ID);
  const blob = (await store.getWhitePaperAssetBlob(userId, reportId, planId).catch(() => null))
    || (await store.getWhitePaperAssetBlob(userId, reportId, INFOGRAPHIC_PLAN_ASSET_ID).catch(() => null));
  if (!blob || !blob.data.byteLength) {
    res.status(404).json({ error: "Infographic plan not found." });
    return;
  }
  res.status(200).json({ ok: true, plan: JSON.parse(blob.data.toString("utf8")) });
}));

api.patch("/research/reports/:reportId/infographic/variants/:variantId", aiRateLimit, asyncHandler(async (req, res) => {
  const data = parseOr400(PatchInfographicTextSchema, req.body || {}, res);
  if (!data) return;
  const { userId } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "wp");
  const variantId = safeSeg(req.params.variantId, "");
  if (!variantId) {
    res.status(400).json({ error: "Invalid variantId" });
    return;
  }
  try {
    const result = await patchInfographicVariantText({
      store,
      userId,
      reportId,
      variantId,
      title: data.title,
      subtitle: data.subtitle,
      footerSourceLine: data.footerSourceLine,
      sections: data.sections,
    });
    res.status(200).json({ ok: true, report: result.report, plan: result.plan });
  } catch (error: any) {
    const msg = String(error?.message || "Could not update infographic text");
    const status = /not found/i.test(msg) ? 404 : 500;
    res.status(status).json({ error: msg });
  }
}));

// ---- Video Studio (Explainer & Cinematic Veo 3.1 Hybrid MP4) ---------------

const VideoJobSchema = z.object({
  mode: z.enum(["explainer", "parallax", "cinematic"]).optional(),
  aspectRatio: z.enum(["landscape", "portrait"]).optional(),
  narrationFormat: z.enum(["two_host", "narrator"]).optional(),
  burnCaptions: z.boolean().optional(),
  style: z.enum(["editorial", "consulting", "academic", "technical", "minimalist", "tufte"]).optional(),
  visualTheme: z.string().max(64).optional(),
  createNewVariant: z.boolean().optional(),
  instructions: z.string().max(1500).optional(),
  force: z.boolean().optional(),
  accessToken: z.string().min(10).optional(),
  fallbackReport: FallbackWhitePaperSchema.optional(),
});

const StandaloneVideoSchema = z.object({
  query: z.string().min(2).max(MAX_QUERY_CHARS),
  mode: z.enum(["explainer", "parallax", "cinematic"]).optional(),
  aspectRatio: z.enum(["landscape", "portrait"]).optional(),
  narrationFormat: z.enum(["two_host", "narrator"]).optional(),
  burnCaptions: z.boolean().optional(),
  style: z.enum(["editorial", "consulting", "academic", "technical", "minimalist", "tufte"]).optional(),
  visualTheme: z.string().max(64).optional(),
  actionItemId: z.string().max(120).optional(),
  instructions: z.string().max(1500).optional(),
  accessToken: z.string().min(10).optional(),
});

api.post("/research/reports/:reportId/video", aiRateLimit, asyncHandler(async (req, res) => {
  const data = parseOr400(VideoJobSchema, req.body || {}, res);
  if (!data) return;
  const { userId, googleAccessToken } = getAuthContext(req);
  const rawToken = data.accessToken || googleAccessToken;
  const token = rawToken && rawToken !== "sandbox" ? rawToken : undefined;
  const reportId = safeSeg(req.params.reportId, "wp");
  try {
    const prefs = await store.getPreferences(userId).catch(() => null);
    const report = await startWhitePaperVideo({
      store,
      userId,
      reportId,
      mode: data.mode ?? prefs?.defaultVideoMode,
      aspectRatio: data.aspectRatio ?? prefs?.defaultVideoAspectRatio,
      narrationFormat: data.narrationFormat,
      burnCaptions: data.burnCaptions ?? prefs?.defaultVideoBurnCaptions,
      style: data.style ?? prefs?.reportStyle,
      visualTheme: data.visualTheme ?? prefs?.defaultVideoThemeId,
      voiceName: prefs?.voiceName,
      createNewVariant: data.createNewVariant,
      instructions: data.instructions,
      force: data.force,
      googleAccessToken: token,
      brandKit: prefs?.brandKit,
      fallbackReport: data.fallbackReport,
    });
    res.status(report.videoStatus === "completed" ? 200 : 202).json({ ok: true, report });
  } catch (error: any) {
    const msg = String(error?.message || "Could not start Video Studio");
    console.warn(`[video-studio] Failed for ${reportId} (user=${userId}):`, msg);
    const status = /not found/i.test(msg) ? 404 : /wait until/i.test(msg) ? 409 : 500;
    res.status(status).json({ error: msg });
  }
}));

api.post("/research/video", aiRateLimit, asyncHandler(async (req, res) => {
  const data = parseOr400(StandaloneVideoSchema, req.body || {}, res);
  if (!data) return;
  const { userId, googleAccessToken } = getAuthContext(req);
  const rawToken = data.accessToken || googleAccessToken;
  const token = rawToken && rawToken !== "sandbox" ? rawToken : undefined;
  try {
    const prefs = await store.getPreferences(userId).catch(() => null);
    const rawStandaloneMode = data.mode ?? prefs?.defaultVideoMode;
    const mode = rawStandaloneMode === "parallax"
      ? "parallax"
      : normalizeVideoProductionMode(rawStandaloneMode);
    const aspectRatio = normalizeVideoAspectRatio(data.aspectRatio ?? prefs?.defaultVideoAspectRatio);
    const narrationFormat = normalizeVideoNarrationFormat(data.narrationFormat, mode);
    const modeLabel = mode === "cinematic"
      ? "Cinematic Video (Veo 3.1)"
      : mode === "parallax"
        ? "2.5D Parallax Video"
        : "Explainer Video";
    const now = new Date().toISOString();
    const actionItemId = data.actionItemId
      ? safeSeg(data.actionItemId, `vid_${crypto.randomUUID().slice(0, 12)}`)
      : `vid_${crypto.randomUUID().slice(0, 12)}`;
    const existingItem = await store.getActionItem(userId, actionItemId).catch(() => null);
    if (existingItem && existingItem.kind !== "searchQuery") {
      res.status(400).json({ error: "Video generation requires a research item" });
      return;
    }
    if (existingItem && isTerminalActionStatus(existingItem.status)) {
      res.status(409).json({ error: `Cannot start video generation on a ${existingItem.status} action item.` });
      return;
    }
    const actionItem = existingItem
      ? (await store.updateActionItem(userId, actionItemId, {
          videoStatus: "researching",
          videoProgress: 5,
          videoMode: mode,
          ...(data.instructions ? { deliverableInstructions: data.instructions } : {}),
          error: undefined,
        })) ?? existingItem
      : await store.upsertActionItem({
          id: actionItemId,
          userId,
          sessionId: "video-studio",
          kind: "searchQuery",
          title: data.query.trim(),
          notes: `${modeLabel} (${aspectRatio === "portrait" ? "9:16" : "16:9"})`,
          status: "pending",
          requestedArtifact: "video",
          deliverableInstructions: data.instructions,
          videoStatus: "researching",
          videoProgress: 5,
          videoMode: mode,
          uncertain: false,
          explicitCommand: true,
          createdAt: now,
          updatedAt: now,
        });
    emitUserSyncEvent(userId, { type: "action_upsert", item: actionItem });
    const report = await startStandaloneVideo({
      store,
      userId,
      query: data.query.trim(),
      mode,
      aspectRatio,
      narrationFormat,
      burnCaptions: data.burnCaptions ?? prefs?.defaultVideoBurnCaptions,
      style: data.style ?? prefs?.reportStyle,
      visualTheme: data.visualTheme ?? prefs?.defaultVideoThemeId,
      voiceName: prefs?.voiceName,
      actionItemId,
      instructions: data.instructions,
      googleAccessToken: token,
      brandKit: prefs?.brandKit,
    });
    res.status(202).json({ ok: true, item: actionItem, report });
  } catch (error: any) {
    const msg = String(error?.message || "Could not start standalone video");
    console.warn(`[video-studio] Standalone start failed (user=${userId}):`, msg);
    res.status(500).json({ error: msg });
  }
}));

api.delete("/research/reports/:reportId/video/variants/:variantId", asyncHandler(async (req, res) => {
  const { userId } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "wp");
  const variantId = safeSeg(req.params.variantId, "");
  if (!variantId) {
    res.status(400).json({ error: "Invalid variantId" });
    return;
  }
  try {
    const report = await deleteVideoVariant({ store, userId, reportId, variantId });
    res.status(200).json({ ok: true, report });
  } catch (error: any) {
    const msg = String(error?.message || "Could not delete video variant");
    const status = /not found/i.test(msg) ? 404 : 500;
    res.status(status).json({ error: msg });
  }
}));

api.delete("/research/reports/:reportId/artifacts/:kind/:variantId", asyncHandler(async (req, res) => {
  const { userId } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "wp");
  const kind = normalizeDeletableArtifactKind(req.params.kind);
  const variantId = safeSeg(req.params.variantId, "");
  if (!kind) {
    res.status(400).json({ error: `Unsupported artifact kind: ${String(req.params.kind || "")}` });
    return;
  }
  try {
    const report = await deleteReportArtifact({
      store,
      userId,
      reportId,
      kind,
      variantId: variantId || undefined,
    });
    res.status(200).json({ ok: true, report });
  } catch (error: any) {
    const msg = String(error?.message || "Could not delete artifact");
    const status = /not found/i.test(msg) ? 404 : /required|invalid/i.test(msg) ? 400 : 500;
    res.status(status).json({ error: msg });
  }
}));

api.get("/research/reports/:reportId/video/media", asyncHandler(async (req, res) => {
  const { userId } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "wp");
  const report = await store.getWhitePaperReport(userId, reportId);
  if (!report) {
    res.status(404).json({ error: "Video report not found" });
    return;
  }
  const requestedAssetId = typeof req.query.assetId === "string" && req.query.assetId.trim()
    ? safeSeg(req.query.assetId.trim(), "")
    : "";
  let assetId = report.videoAssetId || VIDEO_ASSET_ID;
  if (requestedAssetId) {
    const allowedAssets = new Set<string>([
      VIDEO_ASSET_ID,
      ...(report.videoAssetId ? [report.videoAssetId] : []),
      ...((report.videoVariants || []).map(v => v.assetId)),
    ]);
    if (!allowedAssets.has(requestedAssetId)) {
      res.status(404).json({ error: "Requested video variant asset not found" });
      return;
    }
    assetId = requestedAssetId;
  }
  const descriptor = await store.openWhitePaperAssetStream(userId, reportId, assetId);
  if (!descriptor || !descriptor.byteSize) {
    res.status(404).json({ error: "Video media has not been rendered yet" });
    return;
  }
  await streamAssetDescriptor(req, res, descriptor, {
    defaultMimeType: "video/mp4",
    disposition: "inline",
  });
}));

api.get("/research/reports/:reportId/video/thumbnail", asyncHandler(async (req, res) => {
  const { userId } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "wp");
  const report = await store.getWhitePaperReport(userId, reportId);
  if (!report) {
    res.status(404).json({ error: "Video report not found" });
    return;
  }
  const requestedAssetId = typeof req.query.assetId === "string" && req.query.assetId.trim()
    ? safeSeg(req.query.assetId.trim(), "")
    : "";
  let thumbAssetId = report.videoThumbnailAssetId || `${VIDEO_ASSET_ID}-thumb`;
  if (requestedAssetId) {
    const allowedThumbs = new Set<string>([
      `${VIDEO_ASSET_ID}-thumb`,
      ...(report.videoThumbnailAssetId ? [report.videoThumbnailAssetId] : []),
      ...((report.videoVariants || []).map(v => v.thumbnailAssetId).filter((id): id is string => Boolean(id))),
    ]);
    if (!allowedThumbs.has(requestedAssetId)) {
      res.status(404).json({ error: "Requested video thumbnail asset not found" });
      return;
    }
    thumbAssetId = requestedAssetId;
  }
  const descriptor = await store.openWhitePaperAssetStream(userId, reportId, thumbAssetId);
  if (!descriptor || !descriptor.byteSize) {
    res.status(404).json({ error: "Video thumbnail has not been generated yet" });
    return;
  }
  await streamAssetDescriptor(req, res, descriptor, {
    defaultMimeType: "image/jpeg",
    disposition: "inline",
  });
}));

const RefineVideoSchema = z.object({
  instructions: z.string().min(3).max(1500),
  mode: z.enum(["explainer", "parallax", "cinematic"]).optional(),
  aspectRatio: z.enum(["landscape", "portrait"]).optional(),
  narrationFormat: z.enum(["two_host", "narrator"]).optional(),
  burnCaptions: z.boolean().optional(),
  style: z.enum(["editorial", "consulting", "academic", "technical", "minimalist", "tufte"]).optional(),
  visualTheme: z.string().max(64).optional(),
  sourceVariantId: z.string().max(64).optional(),
  createNewVariant: z.boolean().optional(),
  accessToken: z.string().min(10).optional(),
});

api.post("/research/reports/:reportId/video/refine", aiRateLimit, asyncHandler(async (req, res) => {
  const data = parseOr400(RefineVideoSchema, req.body || {}, res);
  if (!data) return;
  const { userId, googleAccessToken } = getAuthContext(req);
  const rawToken = data.accessToken || googleAccessToken;
  const token = rawToken && rawToken !== "sandbox" ? rawToken : undefined;
  const reportId = safeSeg(req.params.reportId, "wp");
  try {
    const prefs = await store.getPreferences(userId).catch(() => null);
    const report = await refineWhitePaperVideo({
      store,
      userId,
      reportId,
      instructions: data.instructions,
      mode: data.mode,
      aspectRatio: data.aspectRatio,
      narrationFormat: data.narrationFormat,
      burnCaptions: data.burnCaptions,
      style: data.style,
      visualTheme: data.visualTheme,
      voiceName: prefs?.voiceName,
      sourceVariantId: data.sourceVariantId,
      createNewVariant: data.createNewVariant,
      googleAccessToken: token,
      brandKit: prefs?.brandKit,
    });
    res.status(202).json({ ok: true, report });
  } catch (error: any) {
    const msg = String(error?.message || "Could not refine video");
    const status = /not found/i.test(msg) ? 404 : /wait until/i.test(msg) ? 409 : 500;
    res.status(status).json({ error: msg });
  }
}));

// ---- 2.5D Parallax & Native Alpha Studio -----------------------------------

const ParallaxStoryJobSchema = z.object({
  style: z.enum(["editorial", "consulting", "academic", "technical", "minimalist", "tufte"]).optional(),
  visualThemeId: z.string().max(64).optional(),
  visualTheme: z.string().max(64).optional(),
  forceRegenerate: z.boolean().optional(),
  force: z.boolean().optional(),
  sceneCount: z.number().int().min(3).max(5).optional(),
  fallbackReport: FallbackWhitePaperSchema.optional(),
});

api.post("/research/reports/:reportId/story", aiRateLimit, asyncHandler(async (req, res) => {
  const data = parseOr400(ParallaxStoryJobSchema, req.body || {}, res);
  if (!data) return;
  const { userId } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "wp");
  try {
    const existing = await store.getWhitePaperReport(userId, reportId);
    if (!existing && data.fallbackReport) {
      const now = new Date().toISOString();
      const fb = data.fallbackReport;
      const words = fb.wordCount || Math.max(1, fb.markdown.trim().split(/\s+/).filter(Boolean).length);
      await store.upsertWhitePaperReport({
        id: reportId,
        userId,
        actionItemId: fb.actionItemId || "",
        query: fb.query || fb.title,
        title: fb.title,
        subtitle: fb.subtitle,
        abstract: fb.abstract || fb.title,
        keyMetrics: fb.keyMetrics,
        markdown: fb.markdown,
        sources: fb.sources || [],
        assets: [],
        style: fb.style || data.style || "editorial",
        engine: "parallax-story-fallback",
        status: "completed",
        stageLabel: "Complete",
        progressPercent: 100,
        wordCount: words,
        estimatedReadMinutes: fb.estimatedReadMinutes || Math.max(1, Math.round(words / 220)),
        createdAt: now,
        updatedAt: now,
      });
    }

    const result = await generateParallaxStoryForReport({
      store,
      userId,
      reportId,
      style: data.style,
      visualThemeId: data.visualThemeId || data.visualTheme,
      forceRegenerate: data.forceRegenerate ?? data.force,
      sceneCount: data.sceneCount,
    });
    const httpStatus = result.cached || result.status === "completed" ? 200 : 202;
    res.status(httpStatus).json({
      ok: true,
      report: result.report,
      status: result.status,
      variantId: result.variantId,
      cached: Boolean(result.cached),
    });
  } catch (error: any) {
    const msg = String(error?.message || "Could not start 2.5D Parallax Story Studio");
    console.warn(`[parallax-studio] Failed for ${reportId} (user=${userId}):`, msg);
    const status = /not found/i.test(msg) ? 404 : /wait until/i.test(msg) ? 409 : 500;
    res.status(status).json({ error: msg });
  }
}));

api.get("/research/reports/:reportId/story/html", asyncHandler(async (req, res) => {
  const { userId } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "wp");
  const variantId = typeof req.query.variantId === "string" && req.query.variantId.trim()
    ? req.query.variantId.trim()
    : undefined;
  const localAssets = req.query.localAssets === "1" || req.query.localAssets === "true";

  const report = await store.getWhitePaperReport(userId, reportId);
  if (!report) {
    res.status(404).json({ error: "White paper report not found" });
    return;
  }
  const variant = getParallaxStoryVariant(report, variantId);
  if (!variant) {
    res.status(404).json({ error: "2.5D Parallax Story has not been generated for this report" });
    return;
  }

  const nonce = crypto.randomBytes(16).toString("base64");
  const layerUrlForAsset = (assetId: string, isOpaqueScene: boolean): string => {
    if (localAssets) {
      const safeAssetId = safeSeg(assetId, "layer");
      return `layers/${safeAssetId}.${isOpaqueScene ? "jpg" : "png"}`;
    }
    return `/api/research/reports/${encodeURIComponent(reportId)}/story/layer/${encodeURIComponent(assetId)}`;
  };

  const html = renderParallaxStoryHTML({
    report,
    variant,
    layerUrlForAsset,
    cspNonce: nonce,
    embeddedIOS: localAssets,
  });

  res.setHeader("Content-Type", "text/html; charset=utf-8");
  res.setHeader("Cache-Control", "private, no-store");
  res.setHeader("X-Content-Type-Options", "nosniff");
  res.setHeader(
    "Content-Security-Policy",
    `default-src 'none'; img-src 'self' data: blob:; style-src 'unsafe-inline'; script-src 'nonce-${nonce}'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'`,
  );
  res.status(200).send(html);
}));

api.get("/research/reports/:reportId/story/layer/:assetId", asyncHandler(async (req, res) => {
  const { userId } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "wp");
  const rawAssetId = String(req.params.assetId || "").trim();
  const assetId = safeSeg(rawAssetId, "");
  if (!assetId || assetId !== rawAssetId) {
    res.status(404).json({ error: "Story layer asset not found" });
    return;
  }

  const report = await store.getWhitePaperReport(userId, reportId);
  if (!report) {
    res.status(404).json({ error: "White paper report not found" });
    return;
  }

  const allowedAssets = new Set<string>();
  for (const variant of report.parallaxStoryVariants || []) {
    for (const allowedId of getAllowedStoryLayerAssetIds(variant)) {
      allowedAssets.add(allowedId);
    }
  }
  if (!allowedAssets.has(assetId)) {
    res.status(404).json({ error: "Story layer asset not found" });
    return;
  }

  const descriptor = await store.openWhitePaperAssetStream(userId, reportId, assetId);
  if (!descriptor || !descriptor.byteSize) {
    res.status(404).json({ error: "Story layer asset has not been generated yet" });
    return;
  }

  const isJpeg = assetId.endsWith("-scene");
  await streamAssetDescriptor(req, res, descriptor, {
    defaultMimeType: isJpeg ? "image/jpeg" : "image/png",
    cacheControl: "private, max-age=604800, immutable",
    disposition: "inline",
    extraHeaders: { "X-Content-Type-Options": "nosniff" },
  });
}));

// ---- Tutorial Studio (AlexTutor-Grade Multimodal Step-by-Step Guides) ------

const TutorialJobSchema = z.object({
  style: z.enum(["editorial", "consulting", "academic", "technical", "minimalist", "tufte"]).optional(),
  visualThemeId: z.string().max(64).optional(),
  visualTheme: z.string().max(64).optional(),
  learnerName: z.string().max(64).optional(),
  subject: z.enum(["auto", "math", "chemistry", "stem", "coding", "emergency_care", "film_media", "humanities"]).optional(),
  coachingMode: z.enum(["tutor", "self_study"]).optional(),
  instructions: z.string().max(1_500).optional(),
  forceRegenerate: z.boolean().optional(),
  force: z.boolean().optional(),
  fallbackReport: FallbackWhitePaperSchema.optional(),
});

api.post("/research/reports/:reportId/tutorial", aiRateLimit, asyncHandler(async (req, res) => {
  const data = parseOr400(TutorialJobSchema, req.body || {}, res);
  if (!data) return;
  const { userId, googleAccessToken } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "wp");
  try {
    const existing = await store.getWhitePaperReport(userId, reportId);
    if (!existing && data.fallbackReport) {
      const now = new Date().toISOString();
      const fb = data.fallbackReport;
      const words = fb.wordCount || Math.max(1, fb.markdown.trim().split(/\s+/).filter(Boolean).length);
      await store.upsertWhitePaperReport({
        id: reportId,
        userId,
        actionItemId: fb.actionItemId || "",
        query: fb.query || fb.title,
        title: fb.title,
        subtitle: fb.subtitle,
        abstract: fb.abstract || fb.title,
        keyMetrics: fb.keyMetrics,
        markdown: fb.markdown,
        sources: fb.sources || [],
        assets: [],
        style: fb.style || data.style || "academic",
        engine: "tutorial-fallback",
        status: "completed",
        stageLabel: "Complete",
        progressPercent: 100,
        wordCount: words,
        estimatedReadMinutes: fb.estimatedReadMinutes || Math.max(1, Math.round(words / 220)),
        createdAt: now,
        updatedAt: now,
      });
    }

    const result = await generateTutorialForReport({
      store,
      userId,
      reportId,
      style: data.style,
      visualThemeId: data.visualThemeId || data.visualTheme,
      learnerName: data.learnerName,
      subject: data.subject,
      coachingMode: data.coachingMode,
      instructions: data.instructions,
      forceRegenerate: data.forceRegenerate ?? data.force,
      googleAccessToken: googleAccessToken && googleAccessToken !== "sandbox" ? googleAccessToken : undefined,
    });
    const httpStatus = result.cached || result.status === "completed" ? 200 : 202;
    res.status(httpStatus).json({
      ok: true,
      report: result.report,
      status: result.status,
      variantId: result.variantId,
      cached: Boolean(result.cached),
    });
  } catch (error: any) {
    const msg = String(error?.message || "Could not start Tutorial Studio");
    console.warn(`[tutorial-studio] Failed for ${reportId} (user=${userId}):`, msg);
    const status = /not found/i.test(msg) ? 404 : /wait until/i.test(msg) ? 409 : 500;
    res.status(status).json({ error: msg });
  }
}));

api.get("/research/reports/:reportId/tutorial/html", asyncHandler(async (req, res) => {
  const { userId } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "wp");
  const variantId = typeof req.query.variantId === "string" && req.query.variantId.trim()
    ? req.query.variantId.trim()
    : undefined;
  const embeddedIOS = req.query.embedded === "1" || req.query.embedded === "true";

  const report = await store.getWhitePaperReport(userId, reportId);
  if (!report) {
    res.status(404).json({ error: "White paper report not found" });
    return;
  }
  const nonce = crypto.randomBytes(16).toString("base64");
  const rendered = await renderStoredTutorialHtml({
    store,
    userId,
    report,
    variantId,
    cspNonce: nonce,
    embeddedIOS,
    pdfDownloadUrl: `/api/research/reports/${encodeURIComponent(reportId)}/tutorial/pdf${variantId ? `?variantId=${encodeURIComponent(variantId)}` : ""}`,
  });
  if (!rendered) {
    res.status(404).json({ error: "Tutorial has not been generated for this report" });
    return;
  }
  res.setHeader("Content-Type", "text/html; charset=utf-8");
  res.setHeader("Cache-Control", "private, no-store");
  res.setHeader("X-Content-Type-Options", "nosniff");
  res.setHeader(
    "Content-Security-Policy",
    `default-src 'none'; img-src 'self' data: blob:; style-src 'unsafe-inline'; script-src 'nonce-${nonce}'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'`,
  );
  res.status(200).send(rendered.html);
}));

api.get("/research/reports/:reportId/tutorial/pdf", asyncHandler(async (req, res) => {
  const { userId } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "wp");
  const variantId = typeof req.query.variantId === "string" && req.query.variantId.trim()
    ? req.query.variantId.trim()
    : undefined;
  const report = await store.getWhitePaperReport(userId, reportId);
  if (!report) {
    res.status(404).json({ error: "Research report not found" });
    return;
  }
  const variant = getTutorialVariant(report, variantId);
  if (!variant?.pdfAssetId) {
    res.status(404).json({ error: "Compiled PDF is not available for this tutorial" });
    return;
  }
  const descriptor = await store.openWhitePaperAssetStream(userId, reportId, variant.pdfAssetId);
  if (!descriptor || !descriptor.byteSize) {
    res.status(404).json({ error: "Tutorial PDF asset not found" });
    return;
  }
  const wantDownload = req.query.download === "1" || req.query.download === "true";
  await streamAssetDescriptor(req, res, descriptor, {
    defaultMimeType: "application/pdf",
    cacheControl: "private, no-cache",
    disposition: wantDownload ? "attachment" : "inline",
    extraHeaders: { "X-Content-Type-Options": "nosniff" },
  });
}));

const RetypesetTutorialSchema = z.object({
  variantId: z.string().max(64).optional(),
  learnerName: z.string().max(64).optional(),
  coachingMode: z.enum(["tutor", "self_study"]).optional(),
  style: z.enum(["editorial", "consulting", "academic", "technical", "minimalist", "tufte"]).optional(),
  visualThemeId: z.string().max(64).optional(),
  visualTheme: z.string().max(64).optional(),
});

api.post("/research/reports/:reportId/tutorial/retypeset", aiRateLimit, asyncHandler(async (req, res) => {
  const data = parseOr400(RetypesetTutorialSchema, req.body || {}, res);
  if (!data) return;
  const { userId } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "wp");
  try {
    const out = await retypesetTutorialVariant({
      store,
      userId,
      reportId,
      variantId: data.variantId,
      ...(data.learnerName !== undefined ? { learnerName: data.learnerName } : {}),
      ...(data.coachingMode ? { coachingMode: data.coachingMode } : {}),
      ...(data.style ? { style: data.style } : {}),
      ...(data.visualThemeId || data.visualTheme ? { visualThemeId: data.visualThemeId || data.visualTheme } : {}),
    });
    res.status(200).json({
      ok: true,
      report: out.report,
      variant: out.variant,
      retypesetMs: out.retypesetMs,
    });
  } catch (error: any) {
    const msg = String(error?.message || "Could not re-typeset tutorial");
    console.warn(`[tutorial-studio] Re-typeset failed for ${reportId} (user=${userId}):`, msg);
    const status = /not found|not been generated/i.test(msg) ? 404 : /not available|malformed/i.test(msg) ? 400 : 500;
    res.status(status).json({ error: msg });
  }
}));

api.get("/research/reports/:reportId/tutorial/tex", asyncHandler(async (req, res) => {
  const { userId } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "wp");
  const variantId = typeof req.query.variantId === "string" && req.query.variantId.trim()
    ? req.query.variantId.trim()
    : undefined;
  const report = await store.getWhitePaperReport(userId, reportId);
  if (!report) {
    res.status(404).json({ error: "Research report not found" });
    return;
  }
  const variant = getTutorialVariant(report, variantId);
  if (!variant?.texAssetId) {
    res.status(404).json({ error: "LaTeX source is not available for this tutorial" });
    return;
  }
  const descriptor = await store.openWhitePaperAssetStream(userId, reportId, variant.texAssetId);
  if (!descriptor || !descriptor.byteSize) {
    res.status(404).json({ error: "Tutorial LaTeX asset not found" });
    return;
  }
  await streamAssetDescriptor(req, res, descriptor, {
    defaultMimeType: "text/plain; charset=utf-8",
    cacheControl: "private, no-cache",
    disposition: "attachment",
    extraHeaders: { "X-Content-Type-Options": "nosniff" },
  });
}));

api.get("/research/reports/:reportId/tutorial/thumb/:assetId", asyncHandler(async (req, res) => {
  const { userId } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "wp");
  const rawAssetId = String(req.params.assetId || "").trim();
  const assetId = safeSeg(rawAssetId, "");
  if (!assetId || assetId !== rawAssetId) {
    res.status(404).json({ error: "Tutorial asset not found" });
    return;
  }
  const report = await store.getWhitePaperReport(userId, reportId);
  if (!report) {
    res.status(404).json({ error: "Research report not found" });
    return;
  }
  const allowed = new Set<string>();
  for (const v of report.tutorialVariants || []) {
    for (const id of getAllowedTutorialAssetIds(v)) allowed.add(id);
  }
  if (!allowed.has(assetId)) {
    res.status(404).json({ error: "Tutorial asset not found" });
    return;
  }
  const descriptor = await store.openWhitePaperAssetStream(userId, reportId, assetId);
  if (!descriptor || !descriptor.byteSize) {
    res.status(404).json({ error: "Tutorial asset not ready" });
    return;
  }
  await streamAssetDescriptor(req, res, descriptor, {
    defaultMimeType: "image/png",
    cacheControl: "private, max-age=604800, immutable",
    disposition: "inline",
    extraHeaders: { "X-Content-Type-Options": "nosniff" },
  });
}));

const MAX_TUTORIAL_DRIVE_PDF_BYTES = MAX_AUDIO_SOURCE_BYTES;

const ExportTutorialDriveSchema = z.object({
  variantId: z.string().max(64).optional(),
  documentKind: z.enum(["tutor", "worksheet"]).optional(),
  annotatedPdfBase64: z.string().max(MAX_INGEST_SOURCE_BASE64_CHARS).optional(),
  accessToken: z.string().min(10).optional(),
});

function isTruthyRefreshQuery(raw: unknown): boolean {
  if (Array.isArray(raw)) return raw.some(isTruthyRefreshQuery);
  return raw === "1" || raw === "true";
}

const worksheetRefreshRateLimit: express.RequestHandler = (req, res, next) => {
  if (isTruthyRefreshQuery(req.query.refresh)) {
    aiRateLimit(req, res, next);
    return;
  }
  next();
};

api.get("/research/reports/:reportId/tutorial/worksheet/pdf", worksheetRefreshRateLimit, asyncHandler(async (req, res) => {
  const { userId } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "wp");
  const variantId = typeof req.query.variantId === "string" && req.query.variantId.trim()
    ? req.query.variantId.trim()
    : undefined;
  const forceRegenerate = isTruthyRefreshQuery(req.query.refresh);
  try {
    const ensured = await ensureTutorialWorksheetPdf({
      store,
      userId,
      reportId,
      variantId,
      forceRegenerate,
    });
    const descriptor = await store.openWhitePaperAssetStream(userId, reportId, ensured.assetId);
    if (!descriptor || !descriptor.byteSize) {
      res.status(404).json({ error: "Student Worksheet PDF asset not found" });
      return;
    }
    const wantDownload = req.query.download === "1" || req.query.download === "true";
    await streamAssetDescriptor(req, res, descriptor, {
      defaultMimeType: "application/pdf",
      cacheControl: "private, no-cache",
      disposition: wantDownload ? "attachment" : "inline",
      extraHeaders: { "X-Content-Type-Options": "nosniff" },
    });
  } catch (error: any) {
    const msg = String(error?.message || "Could not compile Student Worksheet PDF");
    const status = error instanceof TutorialWorksheetError
      ? error.statusCode
      : /not found|not been generated/i.test(msg)
        ? 404
        : /unavailable/i.test(msg)
          ? 503
          : 500;
    res.status(status).json({ error: msg });
  }
}));

api.get("/research/reports/:reportId/tutorial/guide", asyncHandler(async (req, res) => {
  const { userId } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "wp");
  const variantId = typeof req.query.variantId === "string" && req.query.variantId.trim()
    ? req.query.variantId.trim()
    : undefined;
  try {
    const outline = await getTutorialGuideOutline({ store, userId, reportId, variantId });
    res.status(200).json({ ok: true, outline });
  } catch (error: any) {
    const msg = String(error?.message || "Could not load tutorial outline");
    const status = /not found|not been generated/i.test(msg) ? 404 : 500;
    res.status(status).json({ error: msg });
  }
}));

const TutorialProgressSchema = z.object({
  variantId: z.string().max(64).optional(),
  problemId: z.string().min(1).max(64),
  status: z.enum(["unreviewed", "mastered", "revisit", "stuck"]),
  note: z.string().max(400).optional(),
});

api.patch("/research/reports/:reportId/tutorial/progress", asyncHandler(async (req, res) => {
  const data = parseOr400(TutorialProgressSchema, req.body || {}, res);
  if (!data) return;
  const { userId } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "wp");
  try {
    const out = await updateTutorialProblemProgress({
      store,
      userId,
      reportId,
      variantId: data.variantId,
      problemId: data.problemId,
      status: data.status,
      note: data.note,
    });
    res.status(200).json({
      ok: true,
      report: out.report,
      variant: out.variant,
      problemProgress: out.problemProgress,
    });
  } catch (error: any) {
    if (error instanceof TutorialProgressValidationError) {
      res.status(error.statusCode).json({ error: error.message });
      return;
    }
    const msg = String(error?.message || "Could not update problem progress");
    const status = /not found|not been generated/i.test(msg) ? 404 : 500;
    res.status(status).json({ error: msg });
  }
}));

const PracticeTwinSchema = z.object({
  variantId: z.string().max(64).optional(),
  problemIds: z.array(z.string().max(64)).max(20).optional(),
  difficulty: z.enum(["same", "step_up"]).optional(),
  learnerName: z.string().max(64).optional(),
  coachingMode: z.enum(["tutor", "self_study"]).optional(),
});

api.post("/research/reports/:reportId/tutorial/practice", aiRateLimit, asyncHandler(async (req, res) => {
  const data = parseOr400(PracticeTwinSchema, req.body || {}, res);
  if (!data) return;
  const { userId, googleAccessToken } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "wp");
  try {
    const out = await generatePracticeTwinTutorial({
      store,
      userId,
      reportId,
      variantId: data.variantId,
      problemIds: data.problemIds,
      difficulty: data.difficulty,
      learnerName: data.learnerName,
      coachingMode: data.coachingMode,
      googleAccessToken: googleAccessToken && googleAccessToken !== "sandbox" ? googleAccessToken : undefined,
    });
    res.status(202).json({
      ok: true,
      report: out.report,
      status: out.status,
      variantId: out.variantId,
    });
  } catch (error: any) {
    const msg = String(error?.message || "Could not start Practice Twin generation");
    const status = /not found|not been generated/i.test(msg) ? 404 : 500;
    res.status(status).json({ error: msg });
  }
}));

const WeakSpotDrillSchema = z.object({
  variantId: z.string().max(64).optional(),
  scope: z.enum(["variant", "project", "subject"]).optional(),
  maxProblems: z.number().int().min(2).max(12).optional(),
  difficulty: z.enum(["same", "step_up"]).optional(),
  learnerName: z.string().max(64).optional(),
  coachingMode: z.enum(["tutor", "self_study"]).optional(),
});

api.post("/research/reports/:reportId/tutorial/drill-weak-spots", aiRateLimit, asyncHandler(async (req, res) => {
  const data = parseOr400(WeakSpotDrillSchema, req.body || {}, res);
  if (!data) return;
  const { userId, googleAccessToken } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "wp");
  try {
    const out = await generateWeakSpotsDrillTutorial({
      store,
      userId,
      reportId,
      variantId: data.variantId,
      scope: data.scope,
      maxProblems: data.maxProblems,
      difficulty: data.difficulty,
      learnerName: data.learnerName,
      coachingMode: data.coachingMode,
      googleAccessToken: googleAccessToken && googleAccessToken !== "sandbox" ? googleAccessToken : undefined,
    });
    res.status(202).json({
      ok: true,
      report: out.report,
      status: out.status,
      variantId: out.variantId,
      selectedCount: out.selectedCount,
    });
  } catch (error: any) {
    const msg = String(error?.message || "Could not start Weak-Spot Drill generation");
    const status = /not found|not been generated/i.test(msg)
      ? 404
      : /no revisit or stuck/i.test(msg)
        ? 400
        : 500;
    res.status(status).json({ error: msg });
  }
}));

const RegenerateTutorialDiagramSchema = z.object({
  variantId: z.string().max(64).optional(),
  direction: z.string().max(600).optional(),
});

api.post("/research/reports/:reportId/tutorial/diagrams/:diagramId/regenerate", aiRateLimit, asyncHandler(async (req, res) => {
  const data = parseOr400(RegenerateTutorialDiagramSchema, req.body || {}, res);
  if (!data) return;
  const { userId } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "wp");
  const diagramId = safeSeg(req.params.diagramId, "diag");
  try {
    const out = await regenerateTutorialDiagram({
      store,
      userId,
      reportId,
      variantId: data.variantId,
      diagramId,
      direction: data.direction,
    });
    res.status(200).json({
      ok: true,
      report: out.report,
      variant: out.variant,
      diagram: out.diagram,
    });
  } catch (error: any) {
    const msg = String(error?.message || "Could not regenerate tutorial diagram");
    const status = /not found|not been generated/i.test(msg) ? 404 : 500;
    res.status(status).json({ error: msg });
  }
}));

const ExamCramSheetSchema = z.object({
  scope: z.enum(["project", "subject", "collection"]).optional(),
  extraReportIds: z.array(z.string().min(1).max(120)).max(10).optional(),
  collectionName: z.string().max(80).optional(),
  learnerName: z.string().max(64).optional(),
  visualThemeId: z.string().max(64).optional(),
});

api.post("/research/reports/:reportId/tutorial/cram-sheet", aiRateLimit, asyncHandler(async (req, res) => {
  const data = parseOr400(ExamCramSheetSchema, req.body || {}, res);
  if (!data) return;
  const { userId, googleAccessToken } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "wp");
  try {
    const out = await generateExamCramSheet({
      store,
      userId,
      reportId,
      scope: data.scope,
      extraReportIds: data.extraReportIds,
      collectionName: data.collectionName,
      learnerName: data.learnerName,
      visualThemeId: data.visualThemeId,
      googleAccessToken: googleAccessToken && googleAccessToken !== "sandbox" ? googleAccessToken : undefined,
    });
    res.status(202).json({
      ok: true,
      report: out.report,
      status: out.status,
      variantId: out.variantId,
    });
  } catch (error: any) {
    const msg = String(error?.message || "Could not start Exam Cram Sheet generation");
    const status = /not found|generate at least one/i.test(msg) ? 404 : 500;
    res.status(status).json({ error: msg });
  }
}));

const TutorialAudioWalkthroughSchema = z.object({
  variantId: z.string().max(64).optional(),
  focusWeakSpots: z.boolean().optional(),
  voiceName: z.string().max(48).optional(),
  forceRegenerate: z.boolean().optional(),
});

api.post("/research/reports/:reportId/tutorial/audio", aiRateLimit, asyncHandler(async (req, res) => {
  const data = parseOr400(TutorialAudioWalkthroughSchema, req.body || {}, res);
  if (!data) return;
  const { userId } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "wp");
  try {
    const out = await generateTutorialAudioWalkthrough({
      store,
      userId,
      reportId,
      variantId: data.variantId,
      focusWeakSpots: data.focusWeakSpots,
      voiceName: data.voiceName,
      forceRegenerate: data.forceRegenerate,
    });
    res.status(200).json({
      ok: true,
      report: out.report,
      variant: out.variant,
      assetId: out.assetId,
      mimeType: out.mimeType,
      durationSeconds: out.durationSeconds,
      cached: out.cached,
    });
  } catch (error: any) {
    const msg = String(error?.message || "Could not generate Tutorial Commute Audio Review");
    const status = /not found|not been generated/i.test(msg) ? 404 : 500;
    res.status(status).json({ error: msg });
  }
}));

api.get("/research/reports/:reportId/tutorial/audio", asyncHandler(async (req, res) => {
  const { userId } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "wp");
  const variantId = typeof req.query.variantId === "string" && req.query.variantId.trim()
    ? req.query.variantId.trim()
    : undefined;
  const report = await store.getWhitePaperReport(userId, reportId);
  if (!report) {
    res.status(404).json({ error: "Research report not found" });
    return;
  }
  const variant = getTutorialVariant(report, variantId);
  if (!variant || !variant.audioWalkthroughAssetId) {
    res.status(404).json({ error: "Commute Audio Review has not been generated for this tutorial yet" });
    return;
  }
  const blob = await store.getWhitePaperAssetBlob(userId, reportId, variant.audioWalkthroughAssetId);
  if (!blob || !blob.data.byteLength) {
    res.status(404).json({ error: "Audio walkthrough file not found" });
    return;
  }
  const total = blob.data.byteLength;
  const mime = blob.mimeType || "audio/mp4";
  res.setHeader("Accept-Ranges", "bytes");
  res.setHeader("Content-Type", mime);
  res.setHeader("Cache-Control", "private, max-age=3600");
  const rangeHeader = typeof req.headers.range === "string" ? req.headers.range : "";
  const match = rangeHeader.match(/bytes=(\d*)-(\d*)/);
  if (match) {
    const start = match[1] ? Math.min(total - 1, Math.max(0, Number(match[1]))) : 0;
    const end = match[2] ? Math.min(total - 1, Math.max(start, Number(match[2]))) : total - 1;
    res.status(206);
    res.setHeader("Content-Range", `bytes ${start}-${end}/${total}`);
    res.setHeader("Content-Length", String(end - start + 1));
    res.send(blob.data.subarray(start, end + 1));
    return;
  }
  res.setHeader("Content-Length", String(total));
  res.status(200).send(blob.data);
}));

const TutorialCoachSchema = z.object({
  variantId: z.string().max(64).optional(),
  problemId: z.string().min(1).max(64),
  stepNumber: z.number().int().min(1).max(30).optional(),
  mode: z.enum(["gentle_hint", "deeper", "alternate_method", "check_work"]).default("deeper"),
  question: z.string().max(1_000).optional(),
  imageBase64: z.string().max(14_000_000).optional(),
  imageMimeType: z.string().max(64).optional(),
});

api.post("/research/reports/:reportId/tutorial/coach", aiRateLimit, asyncHandler(async (req, res) => {
  const data = parseOr400(TutorialCoachSchema, req.body || {}, res);
  if (!data) return;
  const { userId } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "wp");
  try {
    const result = await coachTutorialProblem({
      store,
      userId,
      reportId,
      variantId: data.variantId,
      problemId: data.problemId,
      stepNumber: data.stepNumber,
      mode: data.mode,
      question: data.question,
      imageBase64: data.imageBase64,
      imageMimeType: data.imageMimeType,
    });
    res.status(200).json({ ok: true, result });
  } catch (error: any) {
    const msg = String(error?.message || "Could not run live tutorial coach");
    const status = /not found|not available/i.test(msg) ? 404 : 500;
    res.status(status).json({ error: msg });
  }
}));

api.post("/research/reports/:reportId/tutorial/drive", aiRateLimit, asyncHandler(async (req, res) => {
  const data = parseOr400(ExportTutorialDriveSchema, req.body || {}, res);
  if (!data) return;
  const { userId, googleAccessToken } = getAuthContext(req);
  const token = data.accessToken || googleAccessToken;
  if (!token || token === "sandbox") {
    res.status(401).json({
      error: "Connect your Google account in Meeker Settings to save Tutorials to Google Drive.",
      code: "GOOGLE_AUTH_REQUIRED",
    });
    return;
  }
  let annotatedPdfBuffer: Buffer | undefined;
  if (data.annotatedPdfBase64) {
    const cleanB64 = data.annotatedPdfBase64.replace(/^data:[^;]+;base64,/, "").trim();
    const buf = Buffer.from(cleanB64, "base64");
    if (buf.byteLength > MAX_TUTORIAL_DRIVE_PDF_BYTES) {
      res.status(413).json({ error: `Annotated PDF exceeds the ${Math.round(MAX_TUTORIAL_DRIVE_PDF_BYTES / (1024 * 1024))} MB Drive upload limit.` });
      return;
    }
    if (buf.byteLength < 100 || buf.subarray(0, 5).toString("ascii") !== "%PDF-") {
      res.status(400).json({ error: "Uploaded annotated file is not a valid PDF document." });
      return;
    }
    annotatedPdfBuffer = buf;
  }
  const reportId = safeSeg(req.params.reportId, "wp");
  try {
    const out = await exportTutorialPdfToGoogleDrive({
      store,
      userId,
      reportId,
      variantId: data.variantId,
      documentKind: data.documentKind,
      annotatedPdfBuffer,
      googleAccessToken: token,
    });
    res.status(200).json({ ok: true, ...out });
  } catch (error: any) {
    const msg = String(error?.message || "Could not save tutorial to Google Drive");
    const status = /not found|not been generated/i.test(msg) ? 404 : 500;
    res.status(status).json({ error: msg });
  }
}));

// ---- Spaced-Repetition Study Deck Studio ----------------------------------

const StudyDeckJobSchema = z.object({
  subject: z.enum(["auto", "math", "chemistry", "stem", "coding", "emergency_care", "film_media", "humanities"]).optional(),
  cardCount: z.number().int().min(6).max(40).optional(),
  visualThemeId: z.string().max(64).optional(),
  visualTheme: z.string().max(64).optional(),
  instructions: z.string().max(1_500).optional(),
  protocolStandard: z.string().max(80).optional(),
  force: z.boolean().optional(),
  forceRegenerate: z.boolean().optional(),
});

api.post("/research/reports/:reportId/study-deck", aiRateLimit, asyncHandler(async (req, res) => {
  const data = parseOr400(StudyDeckJobSchema, req.body || {}, res);
  if (!data) return;
  const { userId } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "wp");
  try {
    const existing = await store.getWhitePaperReport(userId, reportId);
    if (!existing) {
      res.status(404).json({ error: "Research report not found" });
      return;
    }
    const force = Boolean(data.force ?? data.forceRegenerate);
    const requestedThemeId = data.visualThemeId || data.visualTheme;

    if (isStudyDeckJobInFlight(userId, reportId)) {
      res.status(202).json({
        ok: true,
        report: existing,
        status: existing.studyDeckStatus || "queued",
      });
      return;
    }

    if (!force) {
      const cachedVariant = await findCachedStudyDeckVariant({
        store,
        userId,
        report: existing,
        subject: data.subject,
        cardCount: data.cardCount,
        visualThemeId: requestedThemeId,
        instructions: data.instructions,
        protocolStandard: data.protocolStandard,
        force: false,
      });
      if (cachedVariant) {
        const restoredReport = (await restoreCompletedStudyDeckStatus({
          store,
          userId,
          reportId,
          variant: cachedVariant,
        })) || existing;
        res.status(200).json({
          ok: true,
          report: restoredReport,
          variant: cachedVariant,
          status: "completed",
          cached: true,
        });
        return;
      }
    }

    const now = new Date().toISOString();
    const queuedReport = (await store.updateWhitePaperReport(userId, reportId, cur => ({
      ...cur,
      studyDeckStatus: "queued",
      studyDeckProgress: 8,
      studyDeckStage: "Preparing spaced-repetition flashcards...",
      studyDeckError: undefined,
      updatedAt: now,
    }))) || existing;
    emitUserSyncEvent(userId, { type: "report_update", report: queuedReport });

    void generateStudyDeckForReport({
      store,
      userId,
      reportId,
      subject: data.subject,
      cardCount: data.cardCount,
      visualThemeId: requestedThemeId,
      instructions: data.instructions,
      protocolStandard: data.protocolStandard,
      force,
    }).catch(err => {
      console.warn(`[study-deck-studio] Failed for ${reportId} (user=${userId}):`, err?.message || err);
    });

    res.status(202).json({
      ok: true,
      report: queuedReport,
      status: "queued",
    });
  } catch (error: any) {
    const msg = String(error?.message || "Could not start Study Deck generation");
    const status = /not found/i.test(msg) ? 404 : 500;
    res.status(status).json({ error: msg });
  }
}));

api.get("/research/reports/:reportId/study-deck/cards", asyncHandler(async (req, res) => {
  const { userId } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "wp");
  const variantId = typeof req.query.variantId === "string" && req.query.variantId.trim()
    ? req.query.variantId.trim()
    : undefined;
  try {
    const loaded = await loadStudyDeckCards({ store, userId, reportId, variantId });
    if (!loaded) {
      res.status(404).json({ error: "Study deck not found for this report" });
      return;
    }
    res.setHeader("Cache-Control", "private, no-store");
    res.status(200).json(loaded);
  } catch (error: any) {
    res.status(500).json({ error: String(error?.message || "Could not load study deck cards") });
  }
}));

const StudyCardReviewSchema = z.object({
  variantId: z.string().max(80).optional(),
  cardId: z.string().min(1).max(80),
  rating: z.enum(["again", "hard", "good", "easy"]),
}).strict();

api.post("/research/reports/:reportId/study-deck/review", asyncHandler(async (req, res) => {
  const data = parseOr400(StudyCardReviewSchema, req.body || {}, res);
  if (!data) return;
  const { userId } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "wp");
  try {
    const out = await recordStudyCardReview({
      store,
      userId,
      reportId,
      variantId: data.variantId,
      cardId: data.cardId,
      rating: data.rating,
    });
    res.status(200).json(out);
  } catch (error: any) {
    const msg = String(error?.message || "Could not record card review");
    const status = /not found/i.test(msg) ? 404 : 500;
    res.status(status).json({ error: msg });
  }
}));

api.get("/research/reports/:reportId/study-deck/thumbnail", asyncHandler(async (req, res) => {
  const { userId } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "wp");
  const variantId = typeof req.query.variantId === "string" && req.query.variantId.trim()
    ? req.query.variantId.trim()
    : undefined;
  const report = await store.getWhitePaperReport(userId, reportId);
  if (!report) {
    res.status(404).json({ error: "Research report not found" });
    return;
  }
  const variant = getStudyDeckVariant(report, variantId);
  if (!variant?.thumbnailAssetId) {
    res.status(404).json({ error: "Study deck thumbnail not available" });
    return;
  }
  const descriptor = await store.openWhitePaperAssetStream(userId, reportId, variant.thumbnailAssetId);
  if (!descriptor || !descriptor.byteSize) {
    res.status(404).json({ error: "Study deck thumbnail not ready" });
    return;
  }
  await streamAssetDescriptor(req, res, descriptor, {
    defaultMimeType: "image/svg+xml",
    cacheControl: "private, max-age=604800, immutable",
    disposition: "inline",
    extraHeaders: { "X-Content-Type-Options": "nosniff" },
  });
}));

const InteractiveExplainerJobSchema = z.object({
  domain: z.enum(["auto", "climate", "compensation", "population", "pricing", "math", "physics", "chemistry", "finance", "systems"]).optional(),
  visualThemeId: z.string().max(64).optional(),
  visualTheme: z.string().max(64).optional(),
  style: z.string().max(40).optional(),
  instructions: z.string().max(2000).optional(),
  sourceVariantId: z.string().max(80).optional(),
  force: z.boolean().optional(),
  forceRegenerate: z.boolean().optional(),
});

api.post("/research/reports/:reportId/explainer", aiRateLimit, asyncHandler(async (req, res) => {
  const data = parseOr400(InteractiveExplainerJobSchema, req.body || {}, res);
  if (!data) return;
  const { userId } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "wp");
  try {
    const existing = await store.getWhitePaperReport(userId, reportId);
    if (!existing) {
      res.status(404).json({ error: "Research report not found" });
      return;
    }
    const force = Boolean(data.force ?? data.forceRegenerate);
    if (isExplainerJobInFlight(userId, reportId) && !force) {
      res.status(202).json({ ok: true, report: existing, status: existing.explainerStatus || "queued" });
      return;
    }
    const now = new Date().toISOString();
    const queuedReport = (await store.updateWhitePaperReport(userId, reportId, cur => ({
      ...cur,
      explainerStatus: "queued",
      explainerProgress: 8,
      explainerStage: "Designing interactive levers, formulas & live visuals...",
      explainerError: undefined,
      updatedAt: now,
    }))) || existing;
    emitUserSyncEvent(userId, { type: "report_update", report: queuedReport });

    void generateInteractiveExplainerForReport({
      store,
      userId,
      reportId,
      domain: data.domain,
      visualThemeId: data.visualThemeId || data.visualTheme,
      style: data.style ? normalizeReportStyle(data.style) : undefined,
      instructions: data.instructions,
      sourceVariantId: data.sourceVariantId,
      force,
    }).catch(err => {
      console.warn(`[explainer-studio] Failed for ${reportId} (user=${userId}):`, err?.message || err);
    });

    res.status(202).json({ ok: true, report: queuedReport, status: "queued" });
  } catch (error: any) {
    const msg = String(error?.message || "Could not start Interactive Explainer");
    res.status(/not found/i.test(msg) ? 404 : 500).json({ error: msg });
  }
}));

api.get("/research/reports/:reportId/explainer/html", asyncHandler(async (req, res) => {
  const { userId } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "wp");
  const variantId = typeof req.query.variantId === "string" && req.query.variantId.trim()
    ? req.query.variantId.trim()
    : undefined;
  const report = await store.getWhitePaperReport(userId, reportId);
  if (!report) {
    res.status(404).json({ error: "Research report not found" });
    return;
  }
  const nonce = crypto.randomBytes(16).toString("base64");
  const rendered = await renderStoredExplainerHtml({
    store,
    userId,
    report,
    variantId,
    cspNonce: nonce,
  });
  if (!rendered) {
    res.status(404).json({ error: "Interactive explainer not found for this report" });
    return;
  }
  res.setHeader("Content-Type", "text/html; charset=utf-8");
  res.setHeader("Cache-Control", "private, no-store");
  res.setHeader("X-Content-Type-Options", "nosniff");
  res.setHeader(
    "Content-Security-Policy",
    `default-src 'none'; img-src 'self' data:; style-src 'unsafe-inline'; script-src 'nonce-${nonce}'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'`,
  );
  res.status(200).send(rendered.html);
}));

api.get("/research/reports/:reportId/explainer/thumbnail", asyncHandler(async (req, res) => {
  const { userId } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "wp");
  const variantId = typeof req.query.variantId === "string" && req.query.variantId.trim()
    ? req.query.variantId.trim()
    : undefined;
  const report = await store.getWhitePaperReport(userId, reportId);
  if (!report) {
    res.status(404).json({ error: "Research report not found" });
    return;
  }
  const variant = getExplainerVariant(report, variantId);
  if (!variant?.thumbnailAssetId) {
    res.status(404).json({ error: "Interactive explainer thumbnail not available" });
    return;
  }
  const descriptor = await store.openWhitePaperAssetStream(userId, reportId, variant.thumbnailAssetId);
  if (!descriptor || !descriptor.byteSize) {
    res.status(404).json({ error: "Interactive explainer thumbnail not ready" });
    return;
  }
  await streamAssetDescriptor(req, res, descriptor, {
    defaultMimeType: "image/svg+xml",
    cacheControl: "private, max-age=604800, immutable",
    disposition: "inline",
  });
}));

// ---- Interactive Knowledge Map & Prerequisite Graph Studio ----------------

const KnowledgeMapJobSchema = z.object({
  mode: z.enum(["concept_prerequisite", "causal_argument"]).optional(),
  visualThemeId: z.string().max(64).optional(),
  visualTheme: z.string().max(64).optional(),
  style: z.string().max(40).optional(),
  instructions: z.string().max(1_500).optional(),
  force: z.boolean().optional(),
  forceRegenerate: z.boolean().optional(),
});

api.post("/research/reports/:reportId/knowledge-map", aiRateLimit, asyncHandler(async (req, res) => {
  const data = parseOr400(KnowledgeMapJobSchema, req.body || {}, res);
  if (!data) return;
  const { userId } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "wp");
  try {
    const existing = await store.getWhitePaperReport(userId, reportId);
    if (!existing) {
      res.status(404).json({ error: "Research report not found" });
      return;
    }
    const force = Boolean(data.force ?? data.forceRegenerate);
    if (isKnowledgeMapJobInFlight(userId, reportId) && !force) {
      res.status(202).json({ ok: true, report: existing, status: existing.knowledgeMapStatus || "queued" });
      return;
    }
    const queuedReport = await startKnowledgeMapJob({
      store,
      userId,
      reportId,
      mode: data.mode,
      style: data.style ? normalizeReportStyle(data.style) : undefined,
      visualTheme: data.visualThemeId || data.visualTheme,
      instructions: data.instructions,
    });
    res.status(202).json({ ok: true, report: queuedReport, status: "queued" });
  } catch (error: any) {
    const msg = String(error?.message || "Could not start Knowledge Map");
    res.status(/not found/i.test(msg) ? 404 : 500).json({ error: msg });
  }
}));

api.get("/research/reports/:reportId/knowledge-map/html", asyncHandler(async (req, res) => {
  const { userId } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "wp");
  const variantId = typeof req.query.variantId === "string" && req.query.variantId.trim()
    ? req.query.variantId.trim()
    : undefined;
  const report = await store.getWhitePaperReport(userId, reportId);
  if (!report) {
    res.status(404).json({ error: "Research report not found" });
    return;
  }
  const nonce = crypto.randomBytes(16).toString("base64");
  const rendered = await renderStoredKnowledgeMapHtml({
    store,
    userId,
    report,
    variantId,
    cspNonce: nonce,
  });
  if (!rendered) {
    res.status(404).json({ error: "Knowledge map not found for this report" });
    return;
  }
  res.setHeader("Content-Type", "text/html; charset=utf-8");
  res.setHeader("Cache-Control", "private, no-store");
  res.setHeader("X-Content-Type-Options", "nosniff");
  res.setHeader(
    "Content-Security-Policy",
    `default-src 'none'; img-src 'self' data:; style-src 'unsafe-inline'; script-src 'nonce-${nonce}'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'`,
  );
  res.status(200).send(rendered.html);
}));

api.get("/research/reports/:reportId/knowledge-map/svg", asyncHandler(async (req, res) => {
  const { userId } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "wp");
  const variantId = typeof req.query.variantId === "string" && req.query.variantId.trim()
    ? req.query.variantId.trim()
    : undefined;
  const includeMastery = req.query.mastery === "1" || req.query.mastery === "true";
  const report = await store.getWhitePaperReport(userId, reportId);
  if (!report) {
    res.status(404).json({ error: "Research report not found" });
    return;
  }
  const rendered = await renderStoredKnowledgeMapSvg({
    store,
    userId,
    report,
    variantId,
    includeMastery,
  });
  if (!rendered) {
    res.status(404).json({ error: "Knowledge map SVG not found for this report" });
    return;
  }
  res.setHeader("Content-Type", "image/svg+xml; charset=utf-8");
  res.setHeader("Cache-Control", "private, no-store");
  res.setHeader("X-Content-Type-Options", "nosniff");
  res.status(200).send(rendered.svg);
}));

api.get("/research/reports/:reportId/knowledge-map/mastery", asyncHandler(async (req, res) => {
  const { userId } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "wp");
  const variantId = typeof req.query.variantId === "string" && req.query.variantId.trim()
    ? req.query.variantId.trim()
    : undefined;
  const report = await store.getWhitePaperReport(userId, reportId);
  if (!report) {
    res.status(404).json({ error: "Research report not found" });
    return;
  }
  const result = await getStoredKnowledgeMapMastery({
    store,
    userId,
    report,
    variantId,
  });
  if (!result) {
    res.status(404).json({ error: "Knowledge map not found for this report" });
    return;
  }
  res.setHeader("Cache-Control", "private, no-store");
  res.status(200).json(result);
}));

api.get("/research/reports/:reportId/knowledge-map/thumbnail", asyncHandler(async (req, res) => {
  const { userId } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "wp");
  const variantId = typeof req.query.variantId === "string" && req.query.variantId.trim()
    ? req.query.variantId.trim()
    : undefined;
  const report = await store.getWhitePaperReport(userId, reportId);
  if (!report) {
    res.status(404).json({ error: "Research report not found" });
    return;
  }
  const variant = getKnowledgeMapVariant(report, variantId);
  if (!variant?.thumbnailAssetId) {
    res.status(404).json({ error: "Knowledge map thumbnail not available" });
    return;
  }
  const descriptor = await store.openWhitePaperAssetStream(userId, reportId, variant.thumbnailAssetId);
  if (!descriptor || !descriptor.byteSize) {
    res.status(404).json({ error: "Knowledge map thumbnail not ready" });
    return;
  }
  await streamAssetDescriptor(req, res, descriptor, {
    defaultMimeType: "image/svg+xml",
    cacheControl: "private, max-age=604800, immutable",
    disposition: "inline",
  });
}));

// ---- Timed Practice Exam & Auto-Graded Diagnostics Studio -----------------

const PracticeExamJobSchema = z.object({
  mode: z.enum(["quiz", "midterm", "final", "clinical_practical"]).optional(),
  subject: z.enum(["auto", "math", "chemistry", "stem", "coding", "emergency_care", "film_media", "humanities"]).optional(),
  questionCount: z.number().int().min(4).max(25).optional(),
  timeLimitMinutes: z.number().int().min(5).max(180).optional(),
  visualThemeId: z.string().max(64).optional(),
  visualTheme: z.string().max(64).optional(),
  style: z.string().max(40).optional(),
  instructions: z.string().max(1_500).optional(),
  force: z.boolean().optional(),
  forceRegenerate: z.boolean().optional(),
});

const PracticeExamSubmitSchema = z.object({
  elapsedSeconds: z.number().min(0).max(86_400),
  answers: z.array(
    z.object({
      questionId: z.string().min(1).max(40),
      selectedChoiceIndex: z.number().int().min(0).max(10).optional(),
      textAnswer: z.string().max(8_000).optional(),
      inkImageBase64: z.string().max(4_000_000).optional(),
      flagged: z.boolean().optional(),
      secondsSpent: z.number().min(0).max(86_400).optional(),
    }),
  ).max(50),
});

const PracticeExamRemediateSchema = z.object({
  target: z.enum(["study_deck", "tutorial"]).default("study_deck"),
});

api.post("/research/reports/:reportId/practice-exam", aiRateLimit, asyncHandler(async (req, res) => {
  const data = parseOr400(PracticeExamJobSchema, req.body || {}, res);
  if (!data) return;
  const { userId } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "wp");
  try {
    const existing = await store.getWhitePaperReport(userId, reportId);
    if (!existing) {
      res.status(404).json({ error: "Research report not found" });
      return;
    }
    const force = Boolean(data.force ?? data.forceRegenerate);
    if (isPracticeExamJobInFlight(userId, reportId) && !force) {
      res.status(202).json({ ok: true, report: existing, status: existing.practiceExamStatus || "queued" });
      return;
    }
    const queuedReport = await startPracticeExamJob({
      store,
      userId,
      reportId,
      mode: data.mode,
      subject: data.subject,
      questionCount: data.questionCount,
      timeLimitMinutes: data.timeLimitMinutes,
      style: data.style ? normalizeReportStyle(data.style) : undefined,
      visualTheme: data.visualThemeId || data.visualTheme,
      instructions: data.instructions,
    });
    res.status(202).json({ ok: true, report: queuedReport, status: "queued" });
  } catch (error: any) {
    const msg = String(error?.message || "Could not start Practice Exam");
    res.status(/not found/i.test(msg) ? 404 : 500).json({ error: msg });
  }
}));

api.get("/research/reports/:reportId/practice-exam/spec", asyncHandler(async (req, res) => {
  const { userId } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "wp");
  const variantId = typeof req.query.variantId === "string" && req.query.variantId.trim()
    ? req.query.variantId.trim()
    : undefined;
  const payload = await loadPracticeExamPayload({ store, userId, reportId, variantId });
  if (!payload) {
    res.status(404).json({ error: "Practice exam not found for this report" });
    return;
  }
  res.setHeader("Cache-Control", "private, no-store");
  res.status(200).json(payload);
}));

api.post("/research/reports/:reportId/practice-exam/:variantId/submit", aiRateLimit, asyncHandler(async (req, res) => {
  const data = parseOr400(PracticeExamSubmitSchema, req.body || {}, res);
  if (!data) return;
  const { userId } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "wp");
  const variantId = safeSeg(req.params.variantId, "ex");
  try {
    const graded = await submitPracticeExamAttempt({
      store,
      userId,
      reportId,
      variantId,
      answers: data.answers,
      elapsedSeconds: data.elapsedSeconds,
    });
    res.status(200).json({ ok: true, ...graded });
  } catch (error: any) {
    const msg = String(error?.message || "Could not grade Practice Exam");
    res.status(/not found/i.test(msg) ? 404 : 500).json({ error: msg });
  }
}));

api.post("/research/reports/:reportId/practice-exam/:variantId/remediate", aiRateLimit, asyncHandler(async (req, res) => {
  const data = parseOr400(PracticeExamRemediateSchema, req.body || {}, res);
  if (!data) return;
  const { userId } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "wp");
  const variantId = safeSeg(req.params.variantId, "ex");
  try {
    const outcome = await remediatePracticeExamWeakSpots({
      store,
      userId,
      reportId,
      variantId,
      target: data.target,
    });
    res.status(202).json(outcome);
  } catch (error: any) {
    const msg = String(error?.message || "Could not start remediation");
    res.status(/not found/i.test(msg) ? 404 : 500).json({ error: msg });
  }
}));

api.get("/research/reports/:reportId/practice-exam/packet", asyncHandler(async (req, res) => {
  const { userId } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "wp");
  const variantId = typeof req.query.variantId === "string" && req.query.variantId.trim()
    ? req.query.variantId.trim()
    : undefined;
  const report = await store.getWhitePaperReport(userId, reportId);
  if (!report) { res.status(404).json({ error: "Research report not found" }); return; }
  const rendered = await renderStoredPracticeExamHtml({ store, userId, report, variantId, kind: "packet" });
  if (!rendered) { res.status(404).json({ error: "Exam packet not available" }); return; }
  res.setHeader("Content-Type", "text/html; charset=utf-8");
  res.setHeader("Cache-Control", "private, no-store");
  res.status(200).send(rendered.html);
}));

api.get("/research/reports/:reportId/practice-exam/answer-key", asyncHandler(async (req, res) => {
  const { userId } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "wp");
  const variantId = typeof req.query.variantId === "string" && req.query.variantId.trim()
    ? req.query.variantId.trim()
    : undefined;
  const report = await store.getWhitePaperReport(userId, reportId);
  if (!report) { res.status(404).json({ error: "Research report not found" }); return; }
  const rendered = await renderStoredPracticeExamHtml({ store, userId, report, variantId, kind: "answer_key" });
  if (!rendered) { res.status(404).json({ error: "Exam answer key not available" }); return; }
  res.setHeader("Content-Type", "text/html; charset=utf-8");
  res.setHeader("Cache-Control", "private, no-store");
  res.status(200).send(rendered.html);
}));

api.get("/research/reports/:reportId/practice-exam/thumbnail", asyncHandler(async (req, res) => {
  const { userId } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "wp");
  const variantId = typeof req.query.variantId === "string" && req.query.variantId.trim()
    ? req.query.variantId.trim()
    : undefined;
  const report = await store.getWhitePaperReport(userId, reportId);
  if (!report) { res.status(404).json({ error: "Research report not found" }); return; }
  const variant = getPracticeExamVariant(report, variantId);
  if (!variant?.thumbnailAssetId) { res.status(404).json({ error: "Practice exam thumbnail not available" }); return; }
  const descriptor = await store.openWhitePaperAssetStream(userId, reportId, variant.thumbnailAssetId);
  if (!descriptor || !descriptor.byteSize) { res.status(404).json({ error: "Practice exam thumbnail not ready" }); return; }
  await streamAssetDescriptor(req, res, descriptor, {
    defaultMimeType: "image/svg+xml",
    cacheControl: "private, max-age=604800, immutable",
    disposition: "inline",
  });
}));

// ---- Weighted Decision Matrix & Trade-Off Workbench Studio ----------------

const DecisionMatrixJobSchema = z.object({
  visualThemeId: z.string().max(64).optional(),
  visualTheme: z.string().max(64).optional(),
  style: z.string().max(40).optional(),
  instructions: z.string().max(1_500).optional(),
  force: z.boolean().optional(),
  forceRegenerate: z.boolean().optional(),
});

const DecisionMatrixCommitSchema = z.object({
  selectedActions: z.array(z.string().min(1).max(200)).max(12).optional(),
});

api.post("/research/reports/:reportId/decision-matrix", aiRateLimit, asyncHandler(async (req, res) => {
  const data = parseOr400(DecisionMatrixJobSchema, req.body || {}, res);
  if (!data) return;
  const { userId } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "wp");
  try {
    const existing = await store.getWhitePaperReport(userId, reportId);
    if (!existing) { res.status(404).json({ error: "Research report not found" }); return; }
    const force = Boolean(data.force ?? data.forceRegenerate);
    if (isDecisionMatrixJobInFlight(userId, reportId) && !force) {
      res.status(202).json({ ok: true, report: existing, status: existing.decisionMatrixStatus || "queued" });
      return;
    }
    const queuedReport = await startDecisionMatrixJob({
      store,
      userId,
      reportId,
      style: data.style ? normalizeReportStyle(data.style) : undefined,
      visualTheme: data.visualThemeId || data.visualTheme,
      instructions: data.instructions,
    });
    res.status(202).json({ ok: true, report: queuedReport, status: "queued" });
  } catch (error: any) {
    const msg = String(error?.message || "Could not start Decision Matrix");
    res.status(/not found/i.test(msg) ? 404 : 500).json({ error: msg });
  }
}));

api.get("/research/reports/:reportId/decision-matrix/spec", asyncHandler(async (req, res) => {
  const { userId } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "wp");
  const variantId = typeof req.query.variantId === "string" && req.query.variantId.trim()
    ? req.query.variantId.trim()
    : undefined;
  const payload = await loadDecisionMatrixPayload({ store, userId, reportId, variantId });
  if (!payload) { res.status(404).json({ error: "Decision matrix not found for this report" }); return; }
  res.setHeader("Cache-Control", "private, no-store");
  res.status(200).json(payload);
}));

api.get("/research/reports/:reportId/decision-matrix/memo", asyncHandler(async (req, res) => {
  const { userId } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "wp");
  const variantId = typeof req.query.variantId === "string" && req.query.variantId.trim()
    ? req.query.variantId.trim()
    : undefined;
  const report = await store.getWhitePaperReport(userId, reportId);
  if (!report) { res.status(404).json({ error: "Research report not found" }); return; }
  const rendered = await renderStoredDecisionMatrixHtml({ store, userId, report, variantId, kind: "memo" });
  if (!rendered) { res.status(404).json({ error: "Decision memo not available" }); return; }
  res.setHeader("Content-Type", "text/html; charset=utf-8");
  res.setHeader("Cache-Control", "private, no-store");
  res.status(200).send(rendered.html);
}));

api.post("/research/reports/:reportId/decision-matrix/:variantId/commit-actions", aiRateLimit, asyncHandler(async (req, res) => {
  const data = parseOr400(DecisionMatrixCommitSchema, req.body || {}, res);
  if (!data) return;
  const { userId } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "wp");
  const variantId = safeSeg(req.params.variantId, "dm");
  try {
    const out = await commitDecisionMatrixActions({
      store,
      userId,
      reportId,
      variantId,
      selectedActions: data.selectedActions,
    });
    res.status(201).json(out);
  } catch (error: any) {
    const msg = String(error?.message || "Could not commit decision actions");
    res.status(/not found/i.test(msg) ? 404 : 500).json({ error: msg });
  }
}));

api.get("/research/reports/:reportId/decision-matrix/thumbnail", asyncHandler(async (req, res) => {
  const { userId } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "wp");
  const variantId = typeof req.query.variantId === "string" && req.query.variantId.trim()
    ? req.query.variantId.trim()
    : undefined;
  const report = await store.getWhitePaperReport(userId, reportId);
  if (!report) { res.status(404).json({ error: "Research report not found" }); return; }
  const variant = getDecisionMatrixVariant(report, variantId);
  if (!variant?.thumbnailAssetId) { res.status(404).json({ error: "Decision matrix thumbnail not available" }); return; }
  const descriptor = await store.openWhitePaperAssetStream(userId, reportId, variant.thumbnailAssetId);
  if (!descriptor || !descriptor.byteSize) { res.status(404).json({ error: "Decision matrix thumbnail not ready" }); return; }
  await streamAssetDescriptor(req, res, descriptor, {
    defaultMimeType: "image/svg+xml",
    cacheControl: "private, max-age=604800, immutable",
    disposition: "inline",
  });
}));

api.get("/study-decks/due-summary", asyncHandler(async (req, res) => {
  const { userId } = getAuthContext(req);
  try {
    const summary = await collectDueStudyDecksSummary({ store, userId });
    res.setHeader("Cache-Control", "private, no-store");
    res.status(200).json(summary);
  } catch (error: any) {
    res.status(500).json({ error: String(error?.message || "Could not compute due study decks") });
  }
}));

api.get("/courses/:collectionName/study-deck/queue", asyncHandler(async (req, res) => {
  const { userId } = getAuthContext(req);
  const collectionName = decodeURIComponent(String(req.params.collectionName || "")).trim().slice(0, 120);
  if (!collectionName) {
    res.status(400).json({ error: "Course collectionName is required" });
    return;
  }
  const limitRaw = Number(req.query.limit);
  const limit = Number.isFinite(limitRaw) ? limitRaw : 60;
  try {
    const queue = await collectCourseStudyQueue({ store, userId, collectionName, limit });
    res.setHeader("Cache-Control", "private, no-store");
    res.status(200).json(queue);
  } catch (error: any) {
    res.status(500).json({ error: String(error?.message || "Could not build course study queue") });
  }
}));

api.get("/research/reports/:reportId/study-deck/export", asyncHandler(async (req, res) => {
  const { userId } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "wp");
  const variantId = typeof req.query.variantId === "string" && req.query.variantId.trim()
    ? req.query.variantId.trim()
    : undefined;
  const format = String(req.query.format || "csv").trim().toLowerCase();
  const loaded = await loadStudyDeckCards({ store, userId, reportId, variantId });
  if (!loaded) {
    res.status(404).json({ error: "Study deck not found for this report" });
    return;
  }
  const slug = safeSeg(loaded.variant.title.toLowerCase().replace(/\s+/g, "-"), "study-deck").slice(0, 48);
  res.setHeader("Cache-Control", "private, no-store");
  if (format === "apkg") {
    const zip = exportStudyDeckApkg(loaded.variant, loaded.cards);
    res.setHeader("Content-Type", "application/octet-stream");
    res.setHeader("Content-Disposition", `attachment; filename="${slug}.apkg"`);
    res.status(200).send(zip);
    return;
  }
  const csv = exportStudyDeckCsv(loaded.cards);
  res.setHeader("Content-Type", "text/csv; charset=utf-8");
  res.setHeader("Content-Disposition", `attachment; filename="${slug}.csv"`);
  res.status(200).send(csv);
}));

// ---- Week-1 Course Syllabus Auto-Importer ---------------------------------

const ImportSyllabusSchema = z.object({
  kind: z.enum(["url", "youtube", "pdf", "image", "text", "markdown", "pptx", "docx", "audio"]).optional(),
  url: z.string().max(2_048).optional(),
  fileName: z.string().max(260).optional(),
  mimeType: z.string().max(120).optional(),
  dataBase64: z.string().max(MAX_INGEST_SOURCE_BASE64_CHARS).optional(),
  text: z.string().max(120_000).optional(),
  title: z.string().max(300).optional(),
  courseNameOverride: z.string().max(120).optional(),
  timeZone: z.string().max(80).optional(),
  createStudyDeck: z.boolean().optional(),
  previewOnly: z.boolean().optional(),
});

api.post("/courses/import-syllabus", aiRateLimit, asyncHandler(async (req, res) => {
  const data = parseOr400(ImportSyllabusSchema, req.body || {}, res);
  if (!data) return;
  const { userId } = getAuthContext(req);
  try {
    const result = await importCourseSyllabus({
      store,
      userId,
      input: {
        kind: data.kind,
        url: data.url,
        fileName: data.fileName,
        mimeType: data.mimeType,
        dataBase64: data.dataBase64,
        text: data.text,
        title: data.title,
      },
      courseNameOverride: data.courseNameOverride,
      timeZone: data.timeZone,
      createStudyDeck: data.createStudyDeck,
      previewOnly: data.previewOnly,
    });
    res.status(data.previewOnly ? 200 : 201).json(result);
  } catch (error: any) {
    const status = error instanceof SourceIngestionError ? error.statusCode : 500;
    const msg = String(error?.message || "Could not import course syllabus");
    console.warn(`[syllabus-importer] Failed (user=${userId}, status=${status}):`, msg);
    res.status(status).json({ error: msg });
  }
}));

// ---- Bring Your Own Sources (BYOS: URL, YouTube, PDF, Image, PPTX, DOCX, Audio, Text) ---------

const IngestSourceSchema = z.object({
  kind: z.enum(["url", "youtube", "pdf", "image", "text", "markdown", "pptx", "docx", "audio"]).optional(),
  url: z.string().max(2_048).optional(),
  fileName: z.string().max(260).optional(),
  mimeType: z.string().max(120).optional(),
  dataBase64: z.string().max(MAX_INGEST_SOURCE_BASE64_CHARS).optional(),
  text: z.string().max(120_000).optional(),
  title: z.string().max(300).optional(),
  instructions: z.string().max(1_500).optional(),
  autoLaunchArtifact: z.enum(["research", "whitepaper", "slides", "sheet", "infographic", "video", "parallax_story", "tutorial", "study_deck", "interactive_explainer", "knowledge_map", "practice_exam", "decision_matrix", "audio"]).optional(),
  visualThemeId: z.string().max(64).optional(),
  tutorialLearnerName: z.string().max(64).optional(),
  tutorialSubject: z.enum(["auto", "math", "chemistry", "stem", "coding", "emergency_care", "film_media", "humanities"]).optional(),
  tutorialCoachingMode: z.enum(["tutor", "self_study"]).optional(),
});

api.post("/sources/ingest", aiRateLimit, asyncHandler(async (req, res) => {
  const data = parseOr400(IngestSourceSchema, req.body || {}, res);
  if (!data) return;
  const { userId, googleAccessToken } = getAuthContext(req);
  const publicBaseUrl = resolvePublicBaseUrl(req.headers, { protocol: req.protocol });
  try {
    const result = await ingestUserSourceToNewResearch({
      store,
      userId,
      input: data,
      autoLaunchArtifact: data.autoLaunchArtifact,
      visualThemeId: data.visualThemeId,
      googleAccessToken,
      publicBaseUrl,
    });
    res.status(201).json({ ok: true, ...result });
  } catch (error: any) {
    const status = error instanceof SourceIngestionError ? error.statusCode : 500;
    const msg = String(error?.message || "Could not ingest source");
    console.warn(`[sources] Ingest failed (user=${userId}, status=${status}):`, msg);
    res.status(status).json({ error: msg });
  }
}));

api.post("/research/reports/:reportId/sources", aiRateLimit, asyncHandler(async (req, res) => {
  const data = parseOr400(IngestSourceSchema, req.body || {}, res);
  if (!data) return;
  const { userId } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "wp");
  try {
    const result = await attachUserSourceToReport({
      store,
      userId,
      reportId,
      input: data,
    });
    res.status(201).json({ ok: true, ...result });
  } catch (error: any) {
    const status = error instanceof SourceIngestionError
      ? error.statusCode
      : /not found/i.test(String(error?.message))
        ? 404
        : 500;
    const msg = String(error?.message || "Could not attach source");
    console.warn(`[sources] Attach failed for ${reportId} (user=${userId}, status=${status}):`, msg);
    res.status(status).json({ error: msg });
  }
}));

api.delete("/research/reports/:reportId/sources/:sourceId", asyncHandler(async (req, res) => {
  const { userId } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "wp");
  const sourceId = safeSeg(req.params.sourceId, "");
  if (!sourceId) {
    res.status(400).json({ error: "Invalid sourceId" });
    return;
  }
  try {
    const report = await deleteUserSourceFromReport({ store, userId, reportId, sourceId });
    res.status(200).json({ ok: true, report });
  } catch (error: any) {
    const status = error instanceof SourceIngestionError
      ? error.statusCode
      : /not found/i.test(String(error?.message))
        ? 404
        : 500;
    res.status(status).json({ error: String(error?.message || "Could not delete source") });
  }
}));

const RefineSheetSchema = z.object({
  instructions: z.string().min(3).max(1500),
  style: z.enum(["editorial", "consulting", "academic", "technical", "minimalist", "tufte"]).optional(),
  visualTheme: z.string().max(64).optional(),
  visualThemeId: z.string().max(64).optional(),
  accessToken: z.string().min(10).optional(),
});

api.post("/research/reports/:reportId/google-sheet/refine", aiRateLimit, asyncHandler(async (req, res) => {
  const data = parseOr400(RefineSheetSchema, req.body || {}, res);
  if (!data) return;
  const { userId, googleAccessToken } = getAuthContext(req);
  const rawToken = data.accessToken || googleAccessToken;
  const token = rawToken && rawToken !== "sandbox" ? rawToken : undefined;
  const reportId = safeSeg(req.params.reportId, "sheet");
  try {
    const report = await refineGoogleSheetJob({
      store,
      userId,
      reportId,
      googleAccessToken: token,
      instructions: data.instructions,
      style: data.style,
      visualTheme: data.visualTheme || data.visualThemeId,
    });
    res.status(202).json({ ok: true, report });
  } catch (error: any) {
    const msg = String(error?.message || "Could not refine Data Workbook");
    const status = /not found/i.test(msg) ? 404 : /wait until/i.test(msg) ? 409 : 500;
    res.status(status).json({ error: msg });
  }
}));

const RefineWhitePaperSchema = z.object({
  instructions: z.string().min(3).max(1500),
  style: z.enum(["editorial", "consulting", "academic", "technical", "minimalist", "tufte"]).optional(),
});

api.post("/research/reports/:reportId/refine", aiRateLimit, asyncHandler(async (req, res) => {
  const data = parseOr400(RefineWhitePaperSchema, req.body || {}, res);
  if (!data) return;
  const { userId } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "wp");
  try {
    const report = await refineWhitePaperJob({
      store,
      userId,
      reportId,
      instructions: data.instructions,
      style: data.style,
    });
    res.status(202).json({ ok: true, report });
  } catch (error: any) {
    const msg = String(error?.message || "Could not refine white paper");
    const status = /not found/i.test(msg) ? 404 : /wait until/i.test(msg) ? 409 : 500;
    res.status(status).json({ error: msg });
  }
}));

// ---- Multi-Variant White Paper Studio & Web Research Enrichment (v2.8.0) ---

const WhitePaperVariantSchema = z.object({
  style: z.enum(["editorial", "consulting", "academic", "technical", "minimalist", "tufte"]).optional(),
  editorialVoice: z.enum(["briefer", "operator", "analyst", "scholar", "narrator"]).optional(),
  visualThemeId: z.string().max(64).optional(),
  visualTheme: z.string().max(64).optional(),
  lengthPreset: z.enum(["brief", "comprehensive"]).optional(),
  instructions: z.string().max(1500).optional(),
  forceRegenerate: z.boolean().optional(),
  force: z.boolean().optional(),
});

api.post("/research/reports/:reportId/whitepaper-variant", aiRateLimit, asyncHandler(async (req, res) => {
  const data = parseOr400(WhitePaperVariantSchema, req.body || {}, res);
  if (!data) return;
  const { userId } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "wp");
  try {
    const result = await generateWhitePaperVariantForReport({
      store,
      userId,
      reportId,
      style: data.style,
      editorialVoice: data.editorialVoice,
      visualThemeId: data.visualThemeId || data.visualTheme,
      lengthPreset: data.lengthPreset,
      instructions: data.instructions,
      forceRegenerate: data.forceRegenerate ?? data.force,
    });
    const httpStatus = result.cached || result.status === "completed" ? 200 : 202;
    res.status(httpStatus).json({
      ok: true,
      report: result.report,
      status: result.status,
      variantId: result.variantId,
      cached: Boolean(result.cached),
    });
  } catch (error: any) {
    const msg = String(error?.message || "Could not generate White Paper variant");
    console.warn(`[whitepaper-variant] Failed for ${reportId} (user=${userId}):`, msg);
    const status = /not found/i.test(msg) ? 404 : /wait until/i.test(msg) ? 409 : 500;
    res.status(status).json({ error: msg });
  }
}));

api.get("/research/reports/:reportId/whitepaper-variant/:variantId", asyncHandler(async (req, res) => {
  const { userId } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "wp");
  const variantId = safeSeg(req.params.variantId, "");
  if (!variantId) {
    res.status(400).json({ error: "Invalid variantId" });
    return;
  }
  try {
    const content = await getWhitePaperVariantContent({
      store,
      userId,
      reportId,
      variantId,
    });
    if (!content) {
      res.status(404).json({ error: "White paper variant not found" });
      return;
    }
    res.status(200).json({
      ok: true,
      variant: content.variant,
      markdown: content.markdown,
      html: content.html,
    });
  } catch (error: any) {
    const msg = String(error?.message || "Could not load White Paper variant");
    res.status(500).json({ error: msg });
  }
}));

const EnrichResearchSchema = z.object({
  instructions: z.string().max(1500).optional(),
});

api.post("/research/reports/:reportId/enrich-research", aiRateLimit, asyncHandler(async (req, res) => {
  const data = parseOr400(EnrichResearchSchema, req.body || {}, res);
  if (!data) return;
  const { userId } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "wp");
  try {
    const result = await enrichProjectWithWebResearch({
      store,
      userId,
      reportId,
      instructions: data.instructions,
    });
    res.status(202).json({
      ok: true,
      report: result.report,
      status: result.status,
    });
  } catch (error: any) {
    const msg = String(error?.message || "Could not enrich project with web research");
    console.warn(`[enrich-research] Failed for ${reportId} (user=${userId}):`, msg);
    const status = /not found/i.test(msg) ? 404 : /wait until/i.test(msg) ? 409 : 500;
    res.status(status).json({ error: msg });
  }
}));

const OptionalMarkdownFallbackSchema = FallbackWhitePaperSchema.extend({
  markdown: z.string().max(200_000).optional(),
  wordCount: z.number().int().min(0).max(200_000).optional(),
});

const GoogleSheetSchema = z.object({
  style: z.enum(["editorial", "consulting", "academic", "technical", "minimalist", "tufte"]).optional(),
  visualTheme: z.string().max(64).optional(),
  visualThemeId: z.string().max(64).optional(),
  freshDataQuery: z.string().max(MAX_QUERY_CHARS).optional(),
  accessToken: z.string().min(10).optional(),
  force: z.boolean().optional(),
  fallbackReport: OptionalMarkdownFallbackSchema.optional(),
});

const StandaloneGoogleSheetSchema = z.object({
  query: z.string().min(2).max(MAX_QUERY_CHARS),
  style: z.enum(["editorial", "consulting", "academic", "technical", "minimalist", "tufte"]).optional(),
  visualTheme: z.string().max(64).optional(),
  visualThemeId: z.string().max(64).optional(),
  actionItemId: z.string().max(120).optional(),
  accessToken: z.string().min(10).optional(),
});

const SyncGoogleSheetSchema = z.object({
  variantId: z.string().max(80).optional(),
  accessToken: z.string().min(10).optional(),
});

api.post("/research/reports/:reportId/google-sheet", aiRateLimit, asyncHandler(async (req, res) => {
  const data = parseOr400(GoogleSheetSchema, req.body || {}, res);
  if (!data) return;
  const { userId, googleAccessToken } = getAuthContext(req);
  const rawToken = data.accessToken || googleAccessToken;
  const token = rawToken && rawToken !== "sandbox" ? rawToken : undefined;
  const reportId = safeSeg(req.params.reportId, "sheet");
  const trimmedFreshDataQuery = data.freshDataQuery?.trim() || undefined;
  try {
    const report = await startGoogleSheetJob({
      store,
      userId,
      reportId,
      googleAccessToken: token,
      style: data.style,
      visualTheme: data.visualTheme || data.visualThemeId,
      freshDataQuery: trimmedFreshDataQuery,
      force: data.force,
      fallbackReport: data.fallbackReport
        ? {
            actionItemId: data.fallbackReport.actionItemId || "",
            query: data.fallbackReport.query || data.fallbackReport.title,
            title: data.fallbackReport.title,
            abstract: data.fallbackReport.abstract || "",
            markdown: data.fallbackReport.markdown || "",
            sources: data.fallbackReport.sources || [],
          }
        : undefined,
    });
    res.status(202).json({ ok: true, report });
  } catch (error: any) {
    const msg = String(error?.message || "Could not start Data Workbook Studio");
    console.warn(`[google-sheet] Failed for ${reportId} (user=${userId}):`, msg);
    const status = /not found/i.test(msg) ? 404 : /wait until/i.test(msg) ? 409 : 500;
    res.status(status).json({ error: msg });
  }
}));

api.get("/research/reports/:reportId/google-sheet/spec", asyncHandler(async (req, res) => {
  const { userId } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "sheet");
  const variantId = typeof req.query.variantId === "string" && req.query.variantId.trim()
    ? req.query.variantId.trim()
    : undefined;
  const report = await store.getWhitePaperReport(userId, reportId);
  if (!report) {
    res.status(404).json({ error: "Research report not found" });
    return;
  }
  const loaded = await getStoredWorkbookSpec({ store, userId, report, variantId });
  if (!loaded) {
    res.status(404).json({ error: "Native data workbook not found for this report" });
    return;
  }
  res.status(200).json({
    ok: true,
    variant: loaded.variant,
    spec: loaded.spec,
    variants: report.sheetVariants || [loaded.variant],
  });
}));

api.get("/research/reports/:reportId/google-sheet/export", asyncHandler(async (req, res) => {
  const { userId } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "sheet");
  const format = String(req.query.format || "xlsx").toLowerCase() === "csv" ? "csv" : "xlsx";
  const variantId = typeof req.query.variantId === "string" && req.query.variantId.trim()
    ? req.query.variantId.trim()
    : undefined;
  const tabIndex = typeof req.query.tab === "string" ? Number.parseInt(req.query.tab, 10) || 0 : 0;
  const report = await store.getWhitePaperReport(userId, reportId);
  if (!report) {
    res.status(404).json({ error: "Research report not found" });
    return;
  }
  const prefs = await store.getPreferences(userId).catch(() => null);
  const exported = await getStoredWorkbookExport({
    store,
    userId,
    report,
    format,
    variantId,
    tabIndex,
    brandKit: prefs?.brandKit,
  });
  if (!exported) {
    res.status(404).json({ error: "Native data workbook not found for export" });
    return;
  }
  res.setHeader("Content-Type", exported.mimeType);
  res.setHeader("Content-Disposition", `attachment; filename="${exported.fileName}"`);
  res.setHeader("Cache-Control", "private, no-store");
  res.status(200).send(exported.data);
}));

api.get("/research/reports/:reportId/google-sheet/html", asyncHandler(async (req, res) => {
  const { userId } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "sheet");
  const variantId = typeof req.query.variantId === "string" && req.query.variantId.trim()
    ? req.query.variantId.trim()
    : undefined;
  const report = await store.getWhitePaperReport(userId, reportId);
  if (!report) {
    res.status(404).json({ error: "Research report not found" });
    return;
  }
  const prefs = await store.getPreferences(userId).catch(() => null);
  const nonce = crypto.randomBytes(16).toString("base64");
  const rendered = await renderStoredWorkbookHtml({
    store,
    userId,
    report,
    variantId,
    cspNonce: nonce,
    brandKit: prefs?.brandKit,
  });
  if (!rendered) {
    res.status(404).json({ error: "Native data workbook HTML not found" });
    return;
  }
  res.setHeader("Content-Type", "text/html; charset=utf-8");
  res.setHeader("Cache-Control", "private, no-store");
  res.setHeader(
    "Content-Security-Policy",
    `default-src 'none'; img-src 'self' data:; style-src 'unsafe-inline'; script-src 'nonce-${nonce}'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'`,
  );
  res.status(200).send(rendered.html);
}));

api.post("/research/reports/:reportId/google-sheet/sync", aiRateLimit, asyncHandler(async (req, res) => {
  const data = parseOr400(SyncGoogleSheetSchema, req.body || {}, res);
  if (!data) return;
  const { userId, googleAccessToken } = getAuthContext(req);
  const token = data.accessToken || googleAccessToken;
  if (!token || token === "sandbox") {
    res.status(401).json({
      error: "Connect your Google account in Meeker Settings to sync this workbook to Google Sheets.",
      code: "GOOGLE_AUTH_REQUIRED",
    });
    return;
  }
  const reportId = safeSeg(req.params.reportId, "sheet");
  try {
    const synced = await syncWorkbookToGoogleSheets({
      store,
      userId,
      reportId,
      googleAccessToken: token,
      variantId: data.variantId,
    });
    res.status(200).json({ ok: true, ...synced });
  } catch (error: any) {
    const msg = String(error?.message || "Could not sync workbook to Google Sheets");
    const status = /not found/i.test(msg) ? 404 : /401|unauthenticated/i.test(msg) ? 401 : /403|forbidden|permission/i.test(msg) ? 403 : 500;
    res.status(status).json({ error: msg });
  }
}));

api.post("/research/google-sheet", aiRateLimit, asyncHandler(async (req, res) => {
  const data = parseOr400(StandaloneGoogleSheetSchema, req.body || {}, res);
  if (!data) return;
  const { userId, googleAccessToken } = getAuthContext(req);
  const rawToken = data.accessToken || googleAccessToken;
  const token = rawToken && rawToken !== "sandbox" ? rawToken : undefined;
  try {
    const now = new Date().toISOString();
    const trimmedQuery = data.query.trim();
    const requestedItemId = data.actionItemId?.trim();
    const actionItemId = requestedItemId
      ? safeSeg(requestedItemId, `sheet_${crypto.randomUUID().slice(0, 12)}`)
      : `sheet_${crypto.randomUUID().slice(0, 12)}`;
    const reportId = briefSheetReportIdForItem(actionItemId);
    const existingItem = requestedItemId
      ? await store.getActionItem(userId, actionItemId).catch(() => null)
      : null;
    if (existingItem && existingItem.kind !== "searchQuery") {
      res.status(400).json({ error: "Data Workbook generation requires a research item" });
      return;
    }
    if (existingItem && isTerminalActionStatus(existingItem.status)) {
      res.status(409).json({ error: `Cannot start Data Workbook generation on a ${existingItem.status} action item.` });
      return;
    }
    const targetItem = existingItem
      ? (await store.updateActionItem(userId, actionItemId, {
          googleSheetStatus: "researching",
          googleSheetProgress: 6,
          error: undefined,
        })) ?? existingItem
      : await store.upsertActionItem({
          id: actionItemId,
          userId,
          sessionId: "sheets-studio",
          kind: "searchQuery",
          title: trimmedQuery,
          notes: "Data research & Native Workbook queued via Sheets Studio",
          status: "pending",
          requestedArtifact: "sheet",
          googleSheetStatus: "researching",
          googleSheetProgress: 6,
          uncertain: false,
          explicitCommand: true,
          createdAt: now,
          updatedAt: now,
        });
    emitUserSyncEvent(userId, { type: "action_upsert", item: targetItem });
    const existingDetail = (targetItem.detailedAnswer || "").trim();
    const report = await startGoogleSheetJob({
      store,
      userId,
      reportId,
      googleAccessToken: token,
      style: data.style,
      visualTheme: data.visualTheme || data.visualThemeId,
      freshDataQuery: trimmedQuery,
      fallbackReport: {
        actionItemId: targetItem.id,
        query: trimmedQuery,
        title: targetItem.title || trimmedQuery,
        abstract: targetItem.condensedAnswer || "",
        markdown: existingDetail.length >= 40 ? existingDetail : "",
        sources: targetItem.sources || [],
      },
    });
    res.status(202).json({ ok: true, item: targetItem, report });
  } catch (error: any) {
    const msg = String(error?.message || "Could not start standalone Data Workbook research");
    console.warn(`[google-sheet] Standalone start failed (user=${userId}):`, msg);
    res.status(500).json({ error: msg });
  }
}));

api.post("/research/reports/:reportId/audio/preview", aiRateLimit, asyncHandler(async (req, res) => {
  const data = parseOr400(FullAudioSchema, req.body || {}, res);
  if (!data) return;
  if (!data.immersive) {
    res.status(400).json({ error: "Choose Immersive Podcast to generate a preview." });
    return;
  }
  const { userId } = getAuthContext(req);
  const controller = new AbortController();
  res.once("close", () => controller.abort());
  try {
    const clip = await previewImmersivePodcast({
      store,
      userId,
      reportId: safeSeg(req.params.reportId, "wp"),
      fallbackReport: data.fallbackReport,
      immersive: data.immersive,
      podcastStyle: data.podcastStyle,
      signal: controller.signal,
    });
    if (controller.signal.aborted) return;
    res.set({
      "Cache-Control": "private, no-store",
      "Content-Type": clip.mimeType,
      "X-Meeker-Audio-Duration": String(clip.durationSeconds),
    }).send(clip.data);
  } catch (error) {
    if (controller.signal.aborted) return;
    const msg = error instanceof Error ? error.message : "";
    const status = msg === "Project not found." ? 404 : msg.startsWith("Wait until") ? 409 : 502;
    res.status(status).json({ error: status === 502 ? "Could not produce the audio preview. Please try again." : msg });
  }
}));

api.post("/research/reports/:reportId/audio", aiRateLimit, asyncHandler(async (req, res) => {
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
      format: data.format,
      immersive: data.immersive,
      podcastStyle: data.podcastStyle,
      cohostVoiceName: data.cohostVoiceName,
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
}));

// ---- Account Migration (Anonymous -> Google Sign-In) -----------------------

const MergeAnonymousSchema = z.object({
  previousFirebaseIdToken: z.string().min(10).max(8_000),
});

api.post("/account/merge-anonymous", asyncHandler(async (req, res) => {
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
}));

api.get("/research/reports/:reportId/audio/download", asyncHandler(async (req, res) => {
  const { userId } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "wp");
  const report = await store.getWhitePaperReport(userId, reportId);
  if (!report) {
    res.status(404).json({ error: "White paper report not found" });
    return;
  }
  const requestedVariantId = typeof req.query.variantId === "string" ? req.query.variantId.trim() : undefined;
  const resolvedVariant = resolveAudioVariant(report, requestedVariantId);
  const assetId = resolvedVariant?.assetId || report.fullAudioAssetId || FULL_AUDIO_ASSET_ID;
  const descriptor = await store.openWhitePaperAssetStream(userId, reportId, assetId);
  if (!descriptor || !descriptor.byteSize) {
    res.status(404).json({ error: "Full white paper audio has not been generated yet" });
    return;
  }
  const durationSec = resolvedVariant?.durationSeconds || report.fullAudioDurationSeconds;
  await streamAssetDescriptor(req, res, descriptor, {
    defaultMimeType: "audio/mp4",
    cacheControl: "private, no-store",
    disposition: "attachment",
    extraHeaders: durationSec
      ? { "X-Meeker-Audio-Duration": String(durationSec) }
      : undefined,
  });
}));

api.get("/research/reports/:reportId/audio/transcript", asyncHandler(async (req, res) => {
  const { userId } = getAuthContext(req);
  const reportId = safeSeg(req.params.reportId, "wp");
  const report = await store.getWhitePaperReport(userId, reportId);
  if (!report) {
    res.status(404).json({ error: "White paper report not found" });
    return;
  }
  const requestedVariantId = typeof req.query.variantId === "string" ? req.query.variantId.trim() : undefined;
  const resolvedVariant = resolveAudioVariant(report, requestedVariantId);
  if (!resolvedVariant) {
    res.status(404).json({ error: "Audio edition has not been generated yet" });
    return;
  }
  if (resolvedVariant.transcriptAssetId) {
    const blob = await store.getWhitePaperAssetBlob(userId, reportId, resolvedVariant.transcriptAssetId).catch(() => null);
    if (blob && blob.data.byteLength > 0) {
      try {
        const transcript = JSON.parse(blob.data.toString("utf8"));
        res.json({ ok: true, transcript });
        return;
      } catch {}
    }
  }
  res.json({
    ok: true,
    transcript: {
      variantId: resolvedVariant.id,
      format: resolvedVariant.format,
      title: resolvedVariant.title,
      durationSeconds: resolvedVariant.durationSeconds,
      chapters: resolvedVariant.chapters || [],
      turns: [],
      createdAt: resolvedVariant.createdAt,
    },
  });
}));

// ---- Memory Bank Endpoints -------------------------------------------------

const MemoryIngestSchema = z.object({
  text: z.string().trim().min(1).max(120_000),
  title: z.string().trim().min(1).max(120).optional(),
  sessionId: z.string().max(64).optional(),
  timestamp: z.string().max(64).optional(),
  offlineCapture: z.boolean().optional(),
  edited: z.boolean().optional(),
  ideasSummary: z.string().max(50_000).optional(),
  liveSummary: z.string().max(50_000).optional(),
});

api.post("/memory/ingest", aiRateLimit, asyncHandler(async (req, res) => {
  const data = parseOr400(MemoryIngestSchema, req.body, res);
  if (!data) return;
  const { userId } = getAuthContext(req);
  try {
    const sessionId = safeSeg(data.sessionId, `mem_${crypto.randomUUID()}`);
    const existing = await store.getSession(userId, sessionId);
    // Offline replays never roll back a more recent edit, or rerun the planner.
    const previous = existing?.correctedText || existing?.rawText;
    if (data.offlineCapture && existing && previous) {
      if (previous === data.text) {
        res.json({ ok: true, sessionId, session: existing });
        return;
      }
      if (!data.text.startsWith(previous + "\n\n")) {
        res.status(409).json({ error: "The saved conversation changed on another device." });
        return;
      }
    }
    const now = new Date().toISOString();
    const fields = {
      title: data.title || existing?.title || deriveSessionTitle(data.text, ""),
      rawText: data.text, correctedText: undefined, wordCount: data.text.split(/\s+/).length,
      ...(data.edited && { memoryEditedAt: now, ideasSummary: data.ideasSummary ?? "", liveSummary: data.liveSummary ?? "" }),
    };
    const session = existing
      ? await store.updateSession(userId, sessionId, fields, existing.updatedAt)
      : await store.upsertSession({
          id: sessionId, userId, liveSummary: "", ideasSummary: "", actionItemIds: [], ...fields,
          createdAt: data.timestamp || now, updatedAt: now,
        });
    if (!session) {
      res.status(409).json({ error: "The saved conversation changed on another device." });
      return;
    }
    emitUserSyncEvent(userId, { type: "session_upsert", session });
    const ingest = ingestTranscriptToMemoryBank({ text: data.text, sessionId, userId, timestamp: data.timestamp, mirror: false });
    if (data.offlineCapture) {
      void ingest.catch(() => {});
      res.json({ ok: true, sessionId, session });
    } else {
      res.json({ ...await ingest, session });
    }
  } catch (error: any) {
    res.status(500).json({ error: error?.message || "Memory ingest failed" });
  }
}));

const handleMemoryRetrieve = asyncHandler(async (req: express.Request, res: express.Response) => {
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
        const ctx = result.memories.map(describeMemory).join("\n");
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
});
api.get("/memory/retrieve", aiRateLimit, handleMemoryRetrieve);
api.post("/memory/retrieve", aiRateLimit, handleMemoryRetrieve);

api.get("/memory/stats", asyncHandler(async (req, res) => {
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
}));

// ---- Widget, Siri & Interactive Action Endpoints ---------------------------

// Ultra-fast payload tailored for iOS WidgetKit timelines & Lock Screen widgets.
api.get("/widget/snapshot", asyncHandler(async (req, res) => {
  const { userId } = getAuthContext(req);
  try {
    const snapshot = await store.buildWidgetSnapshot(userId);
    res.json(snapshot);
  } catch (error: any) {
    res.status(500).json({ error: error?.message || "Failed to build widget snapshot" });
  }
}));

const QuickCaptureSchema = z.object({
  text: z.string().min(1).max(MAX_TRANSCRIPT_CHARS),
  currentLocalTime: z.string().max(64).optional(),
  source: z.enum(["widget", "siri", "shortcut", "app"]).optional(),
});

// One-shot capture from Siri / Widget / Shortcuts: extracts plan, runs consent gate, returns spoken summary.
api.post("/widget/quick-capture", aiRateLimit, asyncHandler(async (req, res) => {
  const data = parseOr400(QuickCaptureSchema, req.body, res);
  if (!data) return;
  const { userId, googleAccessToken } = getAuthContext(req);
  const sessionId = `quick_${crypto.randomUUID().slice(0, 12)}`;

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

    // Apply user's autonomy consent gate for eligible items (enhanced with calibrated Decisions API safety gate when enabled).
    const autoExecuted: ActionItemRecord[] = [];
    for (const item of items) {
      if (!isAutoExecutable(item, prefs.autonomyMode, prefs.allowUncertain)) continue;
      if (isDecisionsApiEnabled()) {
        try {
          const gate = await evaluateAutonomyGateWithDecisions({
            transcript: data.text,
            item,
            autonomyMode: prefs.autonomyMode,
          });
          if (gate) {
            emitDecisionTelemetry(
              "autonomy_gate",
              `${gate.allowAutoExecute ? "Approved" : "Held"} "${item.title.slice(0, 48)}" (${gate.reason}, ${gate.latencyMs}ms)`,
              {
                itemId: item.id,
                allowAutoExecute: gate.allowAutoExecute,
                explicitCommandProb: Number(gate.explicitCommandProb.toFixed(2)),
                artifactProb: Number(gate.transcriptionArtifactProb.toFixed(2)),
                needsConfirmProb: Number(gate.needsConfirmationProb.toFixed(2)),
                recommendedPriority: gate.recommendedPriority,
                latencyMs: gate.latencyMs,
              },
              userId,
            );
          }
          if (gate && !gate.allowAutoExecute) {
            console.log(`[autonomy] Decisions API held "${item.title}" for review: ${gate.reason}`);
            continue;
          }
        } catch (gateErr: any) {
          console.warn("[autonomy] Decisions API gate skipped (non-fatal):", gateErr?.message || gateErr);
        }
      }
      const publicBaseUrl = resolvePublicBaseUrl(req.headers, { protocol: req.protocol });
      const updated = await executeActionItemRecord(item, googleAccessToken, "brief", publicBaseUrl);
      if (updated) autoExecuted.push(updated);
    }

    const quickSession = await store.upsertSession({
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
    emitUserSyncEvent(userId, { type: "session_upsert", session: quickSession });
    ingestTranscriptToMemoryBank({ mirror: false, text: data.text, sessionId, userId }).catch(() => {});

    const refreshedItems = await store.listActionItems(userId, { sessionId });
    for (const ri of refreshedItems) {
      emitUserSyncEvent(userId, { type: "action_upsert", item: ri });
    }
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
}));

const actionExecutionSingleflight = createKeyedSingleflight<ActionItemRecord | null>();

async function executeActionItemRecord(
  initialItem: ActionItemRecord,
  googleAccessToken?: string,
  researchDepth: ResearchDepth = "brief",
  publicBaseUrl?: string,
): Promise<ActionItemRecord | null> {
  return actionExecutionSingleflight(`${initialItem.userId}:${initialItem.id}`, async () => {
    const latest = await store.getActionItem(initialItem.userId, initialItem.id);
    if (shouldSkipDuplicateActionExecution(latest)) {
      return latest;
    }
    return executeActionItemRecordImpl(latest!, googleAccessToken, researchDepth, publicBaseUrl);
  });
}

async function executeActionItemRecordImpl(
  item: ActionItemRecord,
  googleAccessToken?: string,
  researchDepth: ResearchDepth = "brief",
  publicBaseUrl?: string,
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
      // Honor explicit AI Studio deliverables (Google Slides deck, Google Sheet, or White Paper)
      // when approving or retrying a failed Capture-extracted deliverable item, and also infer
      // explicit "deep research" / "white paper" intent from manual research project titles/notes.
      const isRetry = item.status === "failed";
      const inferredArtifact = !item.requestedArtifact
        ? detectDeliverableMetadata(`${item.title}\n${item.notes || ""}`)?.artifact
        : undefined;
      const effectiveArtifact = item.requestedArtifact
        || (item.notes?.startsWith("Full illustrated White Paper") ? "whitepaper" : undefined)
        || inferredArtifact;

      if (effectiveArtifact === "slides" && ((!item.googleSlidesUrl && !(item.slidesVariantCount && item.slidesVariantCount > 0)) || isRetry)) {
        const prefs = await store.getPreferences(item.userId).catch(() => null);
        const reportId = briefSlidesReportIdForItem(item.id);
        await startGoogleSlidesJob({
          store,
          userId: item.userId,
          reportId,
          googleAccessToken: isSandbox ? undefined : googleAccessToken,
          publicBaseUrl: publicBaseUrl || process.env.PUBLIC_BASE_URL || "http://127.0.0.1:8080",
          style: prefs?.reportStyle,
          targetSlideCount: item.requestedSlideCount,
          audience: item.deliverableAudience,
          instructions: item.deliverableInstructions || item.notes || undefined,
          freshTopicQuery: item.title,
          force: isRetry || Boolean(item.googleSlidesUrl),
          fallbackReport: {
            actionItemId: item.id,
            query: item.title,
            title: item.title,
            abstract: item.condensedAnswer || "",
            markdown: item.detailedAnswer || "",
            sources: item.sources || [],
            style: prefs?.reportStyle,
          },
        });
        return await store.getActionItem(item.userId, item.id);
      }

      if (effectiveArtifact === "sheet" && (!item.googleSheetStatus || item.googleSheetStatus === "failed" || isRetry)) {
        const prefs = await store.getPreferences(item.userId).catch(() => null);
        await startGoogleSheetJob({
          store,
          userId: item.userId,
          reportId: briefSheetReportIdForItem(item.id),
          googleAccessToken: isSandbox ? undefined : googleAccessToken,
          style: prefs?.reportStyle,
          freshDataQuery: item.title,
          force: isRetry || Boolean(item.googleSheetUrl) || item.googleSheetStatus === "completed",
          fallbackReport: {
            actionItemId: item.id,
            query: item.title,
            title: item.title,
            abstract: item.condensedAnswer || "",
            markdown: item.detailedAnswer || "",
            sources: item.sources || [],
          },
        });
        return await store.getActionItem(item.userId, item.id);
      }

      if (effectiveArtifact === "infographic" && (!item.infographicStatus || item.infographicStatus === "failed" || isRetry)) {
        const prefs = await store.getPreferences(item.userId).catch(() => null);
        const orientation = normalizeInfographicOrientation(
          item.requestedInfographicOrientation ?? prefs?.defaultInfographicOrientation,
        );
        const driveToken = !isSandbox ? googleAccessToken : undefined;
        const hasSubstantiveBody = (item.detailedAnswer || "").trim().length >= 80;
        if (hasSubstantiveBody) {
          await startWhitePaperInfographic({
            store,
            userId: item.userId,
            reportId: item.whitePaperId || briefInfographicReportIdForItem(item.id),
            orientation,
            style: prefs?.reportStyle,
            googleAccessToken: driveToken,
            brandKit: prefs?.brandKit,
            instructions: item.deliverableInstructions || item.notes || undefined,
            force: isRetry || Boolean(item.infographicStatus === "completed"),
            fallbackReport: {
              actionItemId: item.id,
              query: item.title,
              title: item.title,
              abstract: item.condensedAnswer || "",
              markdown: item.detailedAnswer || "",
              sources: item.sources || [],
              style: prefs?.reportStyle,
            },
          });
        } else {
          await startStandaloneInfographic({
            store,
            userId: item.userId,
            query: item.title,
            orientation,
            style: prefs?.reportStyle,
            actionItemId: item.id,
            googleAccessToken: driveToken,
            brandKit: prefs?.brandKit,
            instructions: item.deliverableInstructions || item.notes || undefined,
          });
        }
        return await store.getActionItem(item.userId, item.id);
      }

      if (effectiveArtifact === "video" && (!item.videoStatus || item.videoStatus === "failed" || isRetry)) {
        const prefs = await store.getPreferences(item.userId).catch(() => null);
        const mode = normalizeVideoProductionMode(item.videoMode ?? prefs?.defaultVideoMode);
        const aspectRatio = normalizeVideoAspectRatio(prefs?.defaultVideoAspectRatio);
        const driveToken = !isSandbox ? googleAccessToken : undefined;
        const hasSubstantiveBody = (item.detailedAnswer || "").trim().length >= 80;
        if (hasSubstantiveBody) {
          await startWhitePaperVideo({
            store,
            userId: item.userId,
            reportId: item.whitePaperId || briefVideoReportIdForItem(item.id),
            mode,
            aspectRatio,
            burnCaptions: prefs?.defaultVideoBurnCaptions,
            style: prefs?.reportStyle,
            visualTheme: prefs?.defaultVideoThemeId,
            voiceName: prefs?.voiceName,
            googleAccessToken: driveToken,
            brandKit: prefs?.brandKit,
            instructions: item.deliverableInstructions || item.notes || undefined,
            force: isRetry || Boolean(item.videoStatus === "completed"),
            fallbackReport: {
              actionItemId: item.id,
              query: item.title,
              title: item.title,
              abstract: item.condensedAnswer || "",
              markdown: item.detailedAnswer || "",
              sources: item.sources || [],
              style: prefs?.reportStyle,
            },
          });
        } else {
          await startStandaloneVideo({
            store,
            userId: item.userId,
            query: item.title,
            mode,
            aspectRatio,
            burnCaptions: prefs?.defaultVideoBurnCaptions,
            style: prefs?.reportStyle,
            visualTheme: prefs?.defaultVideoThemeId,
            voiceName: prefs?.voiceName,
            actionItemId: item.id,
            googleAccessToken: driveToken,
            brandKit: prefs?.brandKit,
            instructions: item.deliverableInstructions || item.notes || undefined,
          });
        }
        return await store.getActionItem(item.userId, item.id);
      }

      if (effectiveArtifact === "parallax_story" && (!item.parallaxStoryStatus || item.parallaxStoryStatus === "failed" || isRetry)) {
        const prefs = await store.getPreferences(item.userId).catch(() => null);
        const reportId = item.whitePaperId || briefParallaxStoryReportIdForItem(item.id);
        let targetReport = await store.getWhitePaperReport(item.userId, reportId).catch(() => null);
        if (!targetReport) {
          let condensed = item.condensedAnswer || "";
          let detailed = item.detailedAnswer || "";
          let sources = item.sources || [];
          if ((detailed || condensed).trim().length < 80) {
            const response = await askResearchAgent(item.title, researchDepth, { userId: item.userId });
            const check = await isDeletedOrUndone();
            if (check.aborted) return check.latest;
            const rawSources = extractUniqueGroundingSources(response.grounding);
            sources = rawSources.length ? await resolveGroundingSources(rawSources, 12) : [];
            const split = splitTiers(response.text || "");
            condensed = split.condensed;
            detailed = split.inDepth;
          }
          const markdown = [
            `# ${item.title}`,
            condensed ? `## Executive Summary\n${condensed}` : "",
            detailed,
          ].filter(Boolean).join("\n\n").padEnd(48, " ");
          const words = Math.max(1, markdown.trim().split(/\s+/).filter(Boolean).length);
          const nowIso = new Date().toISOString();
          targetReport = await store.upsertWhitePaperReport({
            id: reportId,
            userId: item.userId,
            actionItemId: item.id,
            query: item.title,
            title: item.title,
            abstract: condensed || item.title,
            markdown,
            sources,
            assets: [],
            style: prefs?.reportStyle || "editorial",
            engine: "parallax-story-grounded",
            status: "completed",
            stageLabel: "Complete",
            progressPercent: 100,
            wordCount: words,
            estimatedReadMinutes: Math.max(1, Math.round(words / 220)),
            createdAt: nowIso,
            updatedAt: nowIso,
          });
          await store.updateActionItem(item.userId, item.id, {
            status: "completed",
            whitePaperId: reportId,
            condensedAnswer: condensed || undefined,
            detailedAnswer: detailed || undefined,
            sources,
            error: undefined,
          });
        }
        await generateParallaxStoryForReport({
          store,
          userId: item.userId,
          reportId: targetReport.id,
          style: prefs?.reportStyle,
          forceRegenerate: isRetry || item.parallaxStoryStatus === "failed",
        });
        return await store.getActionItem(item.userId, item.id);
      }

      if (effectiveArtifact === "tutorial" && (!item.tutorialStatus || item.tutorialStatus === "failed" || isRetry)) {
        const prefs = await store.getPreferences(item.userId).catch(() => null);
        const reportId = item.whitePaperId || briefTutorialReportIdForItem(item.id);
        let targetReport = await store.getWhitePaperReport(item.userId, reportId).catch(() => null);
        if (!targetReport) {
          const markdown = [
            `# ${item.title}`,
            item.notes ? `## Notes\n${item.notes}` : "",
            item.detailedAnswer || item.condensedAnswer || "",
          ].filter(Boolean).join("\n\n").padEnd(32, " ");
          const words = Math.max(1, markdown.trim().split(/\s+/).filter(Boolean).length);
          const nowIso = new Date().toISOString();
          targetReport = await store.upsertWhitePaperReport({
            id: reportId,
            userId: item.userId,
            actionItemId: item.id,
            query: item.title,
            title: item.title,
            abstract: item.condensedAnswer || item.notes || item.title,
            markdown,
            sources: item.sources || [],
            assets: [],
            style: prefs?.reportStyle || "academic",
            engine: "tutorial-grounded",
            status: "completed",
            stageLabel: "Complete",
            progressPercent: 100,
            wordCount: words,
            estimatedReadMinutes: Math.max(1, Math.round(words / 220)),
            createdAt: nowIso,
            updatedAt: nowIso,
          });
          await store.updateActionItem(item.userId, item.id, {
            status: "completed",
            whitePaperId: reportId,
            error: undefined,
          });
        }
        await generateTutorialForReport({
          store,
          userId: item.userId,
          reportId: targetReport.id,
          style: prefs?.reportStyle,
          visualThemeId: prefs?.defaultTutorialThemeId,
          learnerName: prefs?.defaultTutorialLearnerName,
          coachingMode: prefs?.defaultTutorialCoachingMode,
          instructions: item.deliverableInstructions || item.notes || undefined,
          forceRegenerate: isRetry || item.tutorialStatus === "failed",
          googleAccessToken: !isSandbox ? googleAccessToken : undefined,
        });
        return await store.getActionItem(item.userId, item.id);
      }

      if (effectiveArtifact === "whitepaper" && (!item.whitePaperId || isRetry)) {
        const prefs = await store.getPreferences(item.userId).catch(() => null);
        const started = await startWhitePaperJob({
          store,
          userId: item.userId,
          item,
          style: prefs?.reportStyle,
          editorialVoice: prefs?.editorialVoice,
          instructions: item.deliverableInstructions || item.notes || undefined,
        });
        return started.item;
      }

      const response = await askResearchAgent(item.title, researchDepth, { userId: item.userId });
      // Guard against concurrent delete/dismiss while Gemini research was running.
      const check = await isDeletedOrUndone();
      if (check.aborted) {
        return check.latest;
      }
      const rawSources = extractUniqueGroundingSources(response.grounding);
      const sources = rawSources.length ? await resolveGroundingSources(rawSources, 12) : [];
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
    console.warn("[approve] Action execution failed:", {
      itemId: item.id,
      kind: item.kind,
      title: item.title?.slice(0, 120),
      error: err?.message || String(err),
    });
    const check = await isDeletedOrUndone();
    if (check.aborted) return check.latest;
    return await store.updateActionItem(item.userId, item.id, { status: "failed", error: err?.message || String(err) });
  }
}

const CaptureMathStepSchema = z.object({
  id: z.string().max(80).optional(),
  explanation: z.string().max(600).default(""),
  latex: z.string().max(1200).default(""),
  mathML: z.string().max(6000).optional(),
});

const CaptureMathExpressionSchema = z.object({
  id: z.string().max(80),
  title: z.string().max(160),
  problemLatex: z.string().max(1200).optional(),
  problemMathML: z.string().max(6000).optional(),
  resultLatex: z.string().max(1200),
  resultMathML: z.string().max(6000).optional(),
  steps: z.array(CaptureMathStepSchema).max(20).default([]),
  note: z.string().max(800).optional(),
  createdAt: z.string().max(64).optional(),
});

const CaptureRespondSchema = z.object({
  sessionId: z.string().trim().min(1).max(120).optional(),
  message: z.string().trim().min(1).max(MAX_TRANSCRIPT_CHARS),
  history: z.array(z.object({
    role: z.enum(["user", "assistant"]),
    text: z.string().max(4000),
  })).max(24).optional(),
  lastMath: CaptureMathExpressionSchema.nullable().optional(),
  projectContext: z.string().max(4000).optional(),
  preferredMode: z.enum(["auto", "math", "visual", "math_and_visual", "chat"]).optional(),
  timeZone: z.string().max(64).optional(),
}).strict();

api.post("/capture/respond", aiRateLimit, asyncHandler(async (req, res) => {
  const data = parseOr400(CaptureRespondSchema, req.body || {}, res);
  if (!data) return;
  const { userId } = getAuthContext(req);
  const result = await runCaptureAssistant(
    {
      userId,
      sessionId: data.sessionId,
      message: data.message,
      history: data.history,
      lastMath: data.lastMath ?? null,
      projectContext: data.projectContext,
      preferredMode: data.preferredMode,
      timeZone: data.timeZone,
    },
    { store },
  );

  // Persist Capture math/visual/chat turns directly into Memory (sessions collection)
  // so Memory immediately contains the full conversation, Notes, Transcript, equations, and visuals.
  let savedSession = null;
  if (result.kind !== "action_plan" && data.sessionId && !data.projectContext) {
    try {
      const existing = await store.getSession(userId, data.sessionId);
      const now = new Date().toISOString();
      const stripDelim = (s: string) => s.trim().replace(/^\$\$|\$\$$/g, "").replace(/^\$|\$$/g, "").trim();
      const assistantLines: string[] = [];
      if (result.mathExpression) {
        const expr = result.mathExpression;
        assistantLines.push(`**${expr.title}**`);
        if (expr.problemLatex?.trim()) assistantLines.push(`Problem: $${stripDelim(expr.problemLatex)}$`);
        expr.steps.forEach((step, idx) => {
          const exp = step.explanation.trim();
          const eq = step.latex.trim() ? `$${stripDelim(step.latex)}$` : "";
          if (exp && eq) assistantLines.push(`${idx + 1}. ${exp}: ${eq}`);
          else if (eq) assistantLines.push(`${idx + 1}. ${eq}`);
          else if (exp) assistantLines.push(`${idx + 1}. ${exp}`);
        });
        if (expr.resultLatex?.trim()) assistantLines.push(`Result: $$${stripDelim(expr.resultLatex)}$$`);
        if (expr.note?.trim()) assistantLines.push(expr.note.trim());
      }
      if (result.visual) {
        const label = result.visual.mode === "graph" ? "Graph" : result.visual.mode === "camera_remix" ? "Camera Remix" : "Generated Image";
        assistantLines.push(result.visual.caption ? `[${label}: ${result.visual.title}] ${result.visual.caption}` : `[${label}: ${result.visual.title}]`);
      }
      if (assistantLines.length === 0 && result.reply) {
        assistantLines.push(result.reply);
      }

      const turnBlock = `You: ${data.message}\nMeeker: ${assistantLines.join("\n")}`;
      const prevRaw = (existing?.correctedText || existing?.rawText || "").trim();
      const nextRaw = prevRaw ? `${prevRaw}\n${turnBlock}` : turnBlock;

      const mathList = [...(existing?.mathExpressions ?? [])];
      if (result.mathExpression) {
        const sig = `${(result.mathExpression.problemLatex || "").replace(/\s+/g, "")}|${result.mathExpression.resultLatex.replace(/\s+/g, "")}`;
        const idx = mathList.findIndex(m => `${(m.problemLatex || "").replace(/\s+/g, "")}|${m.resultLatex.replace(/\s+/g, "")}` === sig);
        if (idx >= 0) mathList[idx] = result.mathExpression;
        else if (mathList.length < 24) mathList.push(result.mathExpression);
      }
      const visualList = [...(existing?.visuals ?? [])];
      if (result.visual && !visualList.some(v => v.assetId === result.visual!.assetId) && visualList.length < 16) {
        visualList.push(result.visual);
      }

      const takeawayLines: string[] = [];
      for (const expr of mathList) {
        const p = expr.problemLatex?.trim() ? `$${stripDelim(expr.problemLatex)}$` : "";
        const r = expr.resultLatex?.trim() ? `$${stripDelim(expr.resultLatex)}$` : "";
        takeawayLines.push(p && r ? `- **${expr.title}:** ${p} → ${r}` : `- **${expr.title}:** ${r || p}`);
      }
      for (const v of visualList) {
        const label = v.mode === "graph" ? "Graph" : v.mode === "camera_remix" ? "Camera Remix" : "Visual";
        takeawayLines.push(v.caption ? `- **${label}:** ${v.title} — ${v.caption}` : `- **${label}:** ${v.title}`);
      }
      if (!takeawayLines.length && result.reply) {
        takeawayLines.push(`- ${result.reply.split("\n")[0].slice(0, 220)}`);
      }
      const ideasSummary = takeawayLines.join("\n") || existing?.ideasSummary || "";

      const noteSections: string[] = [];
      for (const expr of mathList) {
        const block = [`### ${expr.title}`];
        if (expr.problemLatex?.trim()) block.push(`- **Problem:** $${stripDelim(expr.problemLatex)}$`);
        expr.steps.forEach((step, idx) => {
          const exp = step.explanation.trim();
          const eq = step.latex.trim() ? `$${stripDelim(step.latex)}$` : "";
          if (exp && eq) block.push(`${idx + 1}. ${exp}: ${eq}`);
          else if (eq) block.push(`${idx + 1}. ${eq}`);
          else if (exp) block.push(`${idx + 1}. ${exp}`);
        });
        if (expr.resultLatex?.trim()) block.push(`- **Result:** $${stripDelim(expr.resultLatex)}$`);
        if (expr.note?.trim()) block.push(`- ${expr.note.trim()}`);
        noteSections.push(block.join("\n"));
      }
      if (visualList.length) {
        noteSections.push([
          "### Visuals & Graphs",
          ...visualList.map(v => {
            const label = v.mode === "graph" ? "Graph" : v.mode === "camera_remix" ? "Camera Remix" : "Visual";
            return v.caption ? `- **${label} — ${v.title}:** ${v.caption}` : `- **${label}:** ${v.title}`;
          }),
        ].join("\n"));
      }
      const liveSummary = noteSections.join("\n\n") || existing?.liveSummary || ideasSummary;
      const derivedTitle = mathList[0]?.title || visualList[0]?.title || existing?.title || deriveSessionTitle(data.message, ideasSummary);

      savedSession = await store.upsertSession({
        id: data.sessionId,
        userId,
        title: derivedTitle,
        rawText: nextRaw,
        correctedText: nextRaw,
        liveSummary,
        ideasSummary,
        actionItemIds: existing?.actionItemIds ?? [],
        ...(mathList.length > 0 ? { mathExpressions: mathList } : {}),
        ...(visualList.length > 0 ? { visuals: visualList } : {}),
        wordCount: nextRaw.split(/\s+/).filter(Boolean).length,
        createdAt: existing?.createdAt || now,
        updatedAt: now,
      });
      emitUserSyncEvent(userId, { type: "session_upsert", session: savedSession });
    } catch (err) {
      console.warn("[capture/respond] Session persistence warning:", err instanceof Error ? err.message : String(err));
    }
  }

  res.json({ ...result, ...(savedSession ? { session: savedSession } : {}) });
}));

// Sessions & Action Items CRUD (drives iOS Inbox, Today, Memory History, and Widgets)
api.get("/sessions", asyncHandler(async (req, res) => {
  const { userId } = getAuthContext(req);
  const limit = Math.min(100, Number(req.query.limit) || 30);
  const sessions = await store.listSessions(userId, limit);
  const payload = JSON.stringify({ sessions });
  const etag = computeWeakETag(payload);
  res.setHeader("ETag", etag);
  res.setHeader("Cache-Control", "private, no-cache");
  if (matchesIfNoneMatch(req.headers["if-none-match"], etag)) {
    res.status(304).end();
    return;
  }
  res.type("application/json").status(200).send(payload);
}));

api.get("/sessions/:id", asyncHandler(async (req, res) => {
  const { userId } = getAuthContext(req);
  const session = await store.getSession(userId, req.params.id);
  if (!session) { res.status(404).json({ error: "Session not found" }); return; }
  const actionItems = await store.listActionItems(userId, { sessionId: session.id });
  res.json({ session, actionItems });
}));

api.get("/sessions/:id/assets/:assetId", asyncHandler(async (req, res) => {
  const { userId } = getAuthContext(req);
  const session = await store.getSession(userId, req.params.id);
  if (!session) { res.status(404).json({ error: "Session not found" }); return; }
  const blob = await store.getWhitePaperAssetBlob(userId, session.id, req.params.assetId);
  if (!blob) { res.status(404).json({ error: "Session visual not found" }); return; }
  res.setHeader("Content-Type", blob.mimeType || "image/jpeg");
  res.setHeader("Cache-Control", "private, max-age=86400");
  res.setHeader("X-Content-Type-Options", "nosniff");
  res.send(blob.data);
}));

const PatchSessionSchema = z.object({
  title: z.string().trim().min(1).max(120).optional(),
  ideasSummary: z.string().max(50_000).optional(),
  liveSummary: z.string().max(50_000).optional(),
  rawText: z.string().trim().min(1).max(120_000).optional(),
  correctedText: z.string().trim().max(120_000).optional(),
  expectedTranscript: z.string().max(120_000).optional(),
}).strict();

api.patch("/sessions/:id", asyncHandler(async (req, res) => {
  const data = parseOr400(PatchSessionSchema, req.body || {}, res);
  if (!data) return;
  const { userId } = getAuthContext(req);
  const { expectedTranscript, ...changes } = data;
  const current = await store.getSession(userId, req.params.id);
  if (!current) { res.status(404).json({ error: "Session not found" }); return; }
  if (expectedTranscript !== undefined && expectedTranscript !== (current.correctedText || current.rawText)) {
    res.status(409).json({ error: "The transcript has changed. Reopen the conversation to edit the latest version." });
    return;
  }
  const updatedText = changes.correctedText || changes.rawText;
  const patch = {
    ...changes,
    ...(changes.rawText && { correctedText: changes.correctedText || undefined }),
    ...(updatedText && { wordCount: updatedText.split(/\s+/).length, memoryEditedAt: new Date().toISOString() }),
  };
  const updated = await store.updateSession(userId, req.params.id, patch, current.updatedAt);
  if (!updated) { res.status(409).json({ error: "The conversation changed while saving. Reopen it to retry." }); return; }
  if (updatedText) {
    void ingestTranscriptToMemoryBank({ mirror: false, text: updatedText, sessionId: updated.id, userId }).catch(() => {});
  }
  emitUserSyncEvent(userId, { type: "session_upsert", session: updated });
  res.json({ session: updated });
}));

api.delete("/sessions/:id", asyncHandler(async (req, res) => {
  const { userId, googleAccessToken } = getAuthContext(req);
  const sessionId = req.params.id;
  await store.deleteSession(userId, sessionId);
  emitMemoryEvent(sessionId, "Removed memory", { eventType: "memory:delete", sessionId, userId, status: "success" });
  emitUserSyncEvent(userId, { type: "session_delete", sessionId });

  const cascade = req.query.cascadeActions === "true" || req.query.cascadeActions === "1";
  const removedActionsCount = await cleanupSessionLinkedActions({
    store,
    userId,
    sessionId,
    cascade,
    cleanupExternalItem: async item => {
      await cleanupExternalWorkspaceItem(item, googleAccessToken);
    },
    emitSyncEvent: event => emitUserSyncEvent(userId, event),
  });

  res.json({
    ok: true,
    removedActionsCount,
    snapshot: await store.buildWidgetSnapshot(userId),
  });
}));

api.get("/actions", asyncHandler(async (req, res) => {
  const { userId } = getAuthContext(req);
  const items = await store.listActionItems(userId, {
    status: typeof req.query.status === "string" ? req.query.status : undefined,
    kind: typeof req.query.kind === "string" ? req.query.kind : undefined,
    sessionId: typeof req.query.sessionId === "string" ? req.query.sessionId : undefined,
  });
  const hasActiveResearch = items.some(
    i => i.kind === "searchQuery" && i.status !== "dismissed" && i.status !== "undone",
  );
  let resolvedItems = items;
  if (hasActiveResearch) {
    // Field-projected Firestore .select(...) query skips multi-KB markdown/sources/assets (~90% smaller payload)
    const summaries = await store.listWhitePaperReportArtifactSummaries(userId, 100).catch(() => []);
    const hydrated = hydrateResearchArtifacts(items, summaries);
    const reaped = await reapStaleStudioJobsForItems({
      store,
      userId,
      items: hydrated,
      reports: summaries,
    }).catch(() => ({ items: hydrated, reapedCount: 0 }));
    resolvedItems = reaped.items;
  }
  const payload = JSON.stringify({ actionItems: resolvedItems });
  const etag = computeWeakETag(payload);
  res.setHeader("ETag", etag);
  res.setHeader("Cache-Control", "private, no-cache");
  if (matchesIfNoneMatch(req.headers["if-none-match"], etag)) {
    res.status(304).end();
    return;
  }
  res.type("application/json").status(200).send(payload);
}));

api.get("/actions/:id", asyncHandler(async (req, res) => {
  const { userId } = getAuthContext(req);
  const item = await store.getActionItem(userId, req.params.id);
  if (!item) {
    res.status(404).json({ error: "Action item not found." });
    return;
  }
  if (item.kind === "searchQuery" && item.status !== "dismissed" && item.status !== "undone") {
    const summaries = await store.listWhitePaperReportArtifactSummaries(userId, 50).catch(() => []);
    const [hydrated] = hydrateResearchArtifacts([item], summaries);
    const reaped = await reapStaleStudioJobsForItems({
      store,
      userId,
      items: [hydrated],
      reports: summaries,
    }).catch(() => ({ items: [hydrated], reapedCount: 0 }));
    res.json({ item: reaped.items[0] });
    return;
  }
  res.json({ item });
}));

const RequestedArtifactSchema = z.enum([
  "research", "whitepaper", "slides", "sheet", "infographic", "video", "parallax_story", "tutorial",
]);

// Manual entries and Siri Quick Add bypass the Capture pipeline. Give them a
// separate memory so correcting its wording cannot mutate a task or calendar.
async function syncManualMemory(item: ActionItemRecord, operation: "create" | "update" | "remove") {
  if (
    item.sessionId !== "manual"
    && item.sessionId !== "siri_quick_task"
    && !item.sessionId.startsWith("sess_manual_")
    && !item.sessionId.startsWith("sess_proj_")
  ) return;
  const id = `manual_${crypto.createHash("sha256").update(item.id).digest("hex").slice(0, 32)}`;
  const userId = item.userId;
  if (operation === "remove") {
    await store.deleteSession(userId, id);
    emitUserSyncEvent(userId, { type: "session_delete", sessionId: id });
    return;
  }
  const current = await store.getSession(userId, id);
  if (current?.memoryEditedAt || (operation === "update" && !current)) return;
  const rawText = [item.title, item.notes, item.start || item.dueDate].filter(Boolean).join("\n");
  if (current?.rawText === rawText) return;
  const fields = { title: item.title.slice(0, 120), rawText, wordCount: rawText.split(/\s+/).length };
  const session = current
    ? await store.updateSession(userId, id, fields, current.updatedAt)
    : await store.upsertSession({
        ...fields, id, userId, createdAt: item.createdAt, updatedAt: item.updatedAt,
        actionItemIds: [], liveSummary: "", ideasSummary: "",
      });
  if (session) emitUserSyncEvent(userId, { type: "session_upsert", session });
}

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
  conflictWarning: z.string().max(500).optional(),
  requestedArtifact: RequestedArtifactSchema.optional(),
  sessionId: z.string().max(64).optional(),
  priority: z.enum(["low", "normal", "high", "urgent"]).optional(),
  tags: z.array(z.string().min(1).max(32)).max(12).optional(),
  collectionName: z.string().max(64).optional(),
  targetDate: z.string().max(32).optional(),
  targetDateLabel: z.string().max(48).optional(),
  status: z.enum(["pending", "scheduled", "created", "completed"]).optional(),
});

api.post("/actions", asyncHandler(async (req, res) => {
  const data = parseOr400(CreateActionSchema, req.body, res);
  if (!data) return;
  const { userId } = getAuthContext(req);
  const itemId = safeSeg(data.id, `act_${crypto.randomUUID().slice(0, 12)}`);
  if (data.id) {
    const existing = await store.getActionItem(userId, itemId);
    if (existing && isTerminalActionStatus(existing.status)) {
      res.status(409).json({ error: `Cannot overwrite a ${existing.status} action item.` });
      return;
    }
  }
  const now = new Date().toISOString();
  const item: ActionItemRecord = {
    id: itemId,
    userId,
    sessionId: data.sessionId ? safeSeg(data.sessionId, "manual") : "manual",
    kind: data.kind,
    title: data.title,
    notes: data.notes || "",
    status: data.status || "pending",
    start: data.start,
    end: data.end,
    allDay: data.allDay,
    timeZone: data.timeZone,
    dueDate: data.dueDate || undefined,
    conflictWarning: data.conflictWarning || undefined,
    requestedArtifact: data.kind === "searchQuery" ? data.requestedArtifact : undefined,
    priority: data.priority,
    tags: data.tags,
    collectionName: data.collectionName?.trim() || undefined,
    targetDate: data.targetDate?.trim() || undefined,
    targetDateLabel: data.targetDateLabel?.trim() || undefined,
    uncertain: false,
    explicitCommand: true,
    createdAt: now,
    updatedAt: now,
  };
  const created = await store.upsertActionItem(item);
  await syncManualMemory(created, "create");
  emitUserSyncEvent(userId, { type: "action_upsert", item: created });
  res.status(201).json({ item: created });
}));

const PatchActionSchema = z.object({
  title: z.string().min(1).max(300).optional(),
  notes: z.string().max(10_000).optional(),
  start: z.string().max(64).optional(),
  end: z.string().max(64).optional(),
  allDay: z.boolean().optional(),
  timeZone: z.string().max(64).optional(),
  dueDate: z.string().max(32).optional(),
  requestedArtifact: RequestedArtifactSchema.optional(),
  pinned: z.boolean().optional(),
  priority: z.enum(["low", "normal", "high", "urgent"]).optional(),
  tags: z.array(z.string().min(1).max(32)).max(12).optional(),
  collectionName: z.string().max(64).optional(),
  targetDate: z.string().max(32).optional(),
  targetDateLabel: z.string().max(48).optional(),
  status: z.enum(["pending", "scheduled", "created", "completed", "undone", "dismissed"]).optional(),
  conflictWarning: z.string().max(500).optional(),
}).strict();

api.patch("/actions/:id", asyncHandler(async (req, res) => {
  const data = parseOr400(PatchActionSchema, req.body || {}, res);
  if (!data) return;
  const { userId, googleAccessToken } = getAuthContext(req);
  const existing = await store.getActionItem(userId, req.params.id);
  if (!existing) { res.status(404).json({ error: "Action item not found" }); return; }
  if (!isAllowedPatchOnAction(existing.status, data)) {
    res.status(409).json({ error: `Cannot modify a ${existing.status} action item.` });
    return;
  }
  if (data.requestedArtifact !== undefined && existing.kind !== "searchQuery") {
    res.status(400).json({ error: "Only research actions can request an output format." });
    return;
  }

  let workspaceWarning: string | undefined;
  const isRemoving = data.status === "dismissed" || data.status === "undone";
  if (isRemoving) {
    workspaceWarning = await cleanupExternalWorkspaceItem(existing, googleAccessToken);
  }

  const patchToApply: Partial<ActionItemRecord> = isRemoving
    ? {
        ...data,
        externalId: undefined,
        ...(data.status === "dismissed" ? DISMISSED_ACTION_ARTIFACT_CLEAR_PATCH : {}),
      }
    : { ...data };

  // Empty strings explicitly clear optional values. Omitted keys leave them alone.
  if (data.dueDate === "") patchToApply.dueDate = undefined;
  if (data.conflictWarning === "") patchToApply.conflictWarning = undefined;
  if (data.collectionName === "") patchToApply.collectionName = undefined;
  if (data.targetDate === "") patchToApply.targetDate = undefined;
  if (data.targetDateLabel === "") patchToApply.targetDateLabel = undefined;

  if (data.status === "dismissed") {
    await cleanupActionLinkedReports(store, userId, existing);
  }

  const updated = await store.updateActionItem(userId, req.params.id, patchToApply);
  if (!updated) { res.status(404).json({ error: "Action item not found" }); return; }

  await syncManualMemory(updated, isRemoving ? "remove" : "update");
  if (data.status === "dismissed") {
    // Dismissing a duplicate suggestion must not cancel an independently saved action or running job,
    // and dismissing one research project must NEVER dismiss another project with the same prompt text.
    const removedIds = new Set<string>([updated.id]);
    if (existing.sessionId && existing.kind !== "searchQuery") {
      const siblings = await store.listActionItems(userId, { sessionId: existing.sessionId }).catch(() => []);
      const normTitle = existing.title.trim().toLowerCase();
      for (const sib of siblings) {
        if (
          sib.id !== updated.id &&
          sib.kind === existing.kind &&
          isOpenProposal(sib) &&
          sib.title.trim().toLowerCase() === normTitle
        ) {
          await cleanupActionLinkedReports(store, userId, sib);
          await store.updateActionItem(userId, sib.id, {
            status: "dismissed",
            externalId: undefined,
            ...DISMISSED_ACTION_ARTIFACT_CLEAR_PATCH,
          });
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
    // Keep the explicit clear signal for the Google Tasks PATCH only.
    const remote = data.dueDate === "" ? { ...updated, dueDate: "" } : updated;
    workspaceWarning = await updateExternalWorkspaceItem(remote, googleAccessToken);
  }

  emitUserSyncEvent(userId, { type: "action_upsert", item: updated });
  res.json({
    item: updated,
    ...(workspaceWarning ? { workspaceWarning } : {}),
    snapshot: await store.buildWidgetSnapshot(userId),
  });
}));

const ApproveActionSchema = z.object({
  accessToken: z.string().max(4096).optional(),
  depth: z.enum(["brief", "deep", "compare"]).optional(),
});

api.post("/actions/:id/approve", aiRateLimit, asyncHandler(async (req, res) => {
  const data = parseOr400(ApproveActionSchema, req.body || {}, res);
  if (!data) return;
  const { userId, googleAccessToken } = getAuthContext(req);
  const item = await store.getActionItem(userId, req.params.id);
  if (!item) { res.status(404).json({ error: "Action item not found" }); return; }
  if (isTerminalActionStatus(item.status)) {
    res.status(409).json({ error: `Cannot approve a ${item.status} action item.` });
    return;
  }
  const token = data.accessToken || googleAccessToken;
  const publicBaseUrl = resolvePublicBaseUrl(req.headers, { protocol: req.protocol });
  const updated = await executeActionItemRecord(item, token, data.depth ?? "brief", publicBaseUrl);
  if (updated) emitUserSyncEvent(userId, { type: "action_upsert", item: updated });
  res.json({ ok: true, item: updated, snapshot: await store.buildWidgetSnapshot(userId) });
}));

const CompleteActionSchema = z.object({
  completed: z.boolean().optional(),
  accessToken: z.string().max(4096).optional(),
}).strict();

api.post("/actions/:id/complete", asyncHandler(async (req, res) => {
  const data = parseOr400(CompleteActionSchema, req.body || {}, res);
  if (!data) return;
  const { userId, googleAccessToken } = getAuthContext(req);
  const item = await store.getActionItem(userId, req.params.id);
  if (!item) { res.status(404).json({ error: "Action item not found" }); return; }
  if (isTerminalActionStatus(item.status)) {
    res.status(409).json({ error: `Cannot complete a ${item.status} action item.` });
    return;
  }
  const completed = data.completed !== false;
  const token = data.accessToken || googleAccessToken;
  if (token && token !== "sandbox" && item.kind === "task" && item.externalId && !item.externalId.startsWith("sandbox-")) {
    await gtasksSetCompleted(token, item.externalId, completed).catch(e => console.warn("[complete] Google sync failed:", e?.message));
  }
  const nextStatus = completed ? "completed" : item.externalId ? "created" : "pending";
  const updated = await store.updateActionItem(userId, item.id, { status: nextStatus });
  if (updated) emitUserSyncEvent(userId, { type: "action_upsert", item: updated });
  console.log(`[actions] COMPLETE ${item.id} user=${userId} status=${nextStatus} title=${JSON.stringify(item.title)}`);
  res.json({ ok: true, item: updated, snapshot: await store.buildWidgetSnapshot(userId) });
}));

api.post("/actions/:id/undo", asyncHandler(async (req, res) => {
  const { userId, googleAccessToken } = getAuthContext(req);
  const item = await store.getActionItem(userId, req.params.id);
  if (!item) { res.status(404).json({ error: "Action item not found" }); return; }
  if (item.status === "dismissed") {
    res.status(409).json({ error: "Cannot undo a dismissed action item." });
    return;
  }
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
  if (updated) await syncManualMemory(updated, "remove");
  if (updated) emitUserSyncEvent(userId, { type: "action_upsert", item: updated });
  console.log(`[actions] UNDO ${item.id} user=${userId} title=${JSON.stringify(item.title)}`);
  res.json({
    ok: true,
    item: updated,
    ...(workspaceWarning ? { workspaceWarning } : {}),
    snapshot: await store.buildWidgetSnapshot(userId),
  });
}));

api.delete("/actions/:id", asyncHandler(async (req, res) => {
  const { userId, googleAccessToken } = getAuthContext(req);
  const existing = await store.getActionItem(userId, req.params.id);
  let workspaceWarning: string | undefined;
  if (existing) {
    await syncManualMemory(existing, "remove");
    workspaceWarning = await cleanupExternalWorkspaceItem(existing, googleAccessToken);
    await cleanupActionLinkedReports(store, userId, existing);
  }
  await store.deleteActionItem(userId, req.params.id);
  emitUserSyncEvent(userId, { type: "action_delete", itemId: req.params.id });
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
}));

// Direct Workspace action executor (compatible with Scribant's /api/execute contract, including Drive/Docs/Sheets)
const ExecuteSchema = z.object({
  kind: z.string(),
  item: z.record(z.string(), z.unknown()).optional(),
  accessToken: z.string().optional(),
  action: z.enum(["execute", "delete"]).optional(),
  id: z.string().optional(),
});

api.post("/execute", aiRateLimit, asyncHandler(async (req, res) => {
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

    const action = resolveWorkspaceAction(WORKSPACE_ACTIONS, data.kind);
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
}));

// Daily Briefing (synthesizes schedule, tasks, conflicts, and pending approvals)
api.get("/daily-briefing", aiRateLimit, asyncHandler(async (req, res) => {
  const { userId, googleAccessToken } = getAuthContext(req);
  try {
    const [items, prefs] = await Promise.all([
      store.listActionItems(userId),
      store.getPreferences(userId),
    ]);
    const now = new Date();
    const greeting = localGreetingForTimeZone(now, prefs.timeZone);

    const active = items.filter(i => i.status !== "dismissed" && i.status !== "undone");
    const pendingApprovals = active.filter(i => i.status === "pending" && !isActionBackgroundJobActive(i));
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
}));

// Gemini 3.8 Flash TTS — studio-grade spoken Daily Briefing & Research Report playback
const TtsSpeakSchema = z.object({
  text: z.string().min(1).max(MAX_TTS_INPUT_CHARS),
  voiceName: z.string().min(2).max(64).optional(),
  style: z.enum(["briefing", "research", "neutral"]).optional(),
});

api.post("/tts/speak", aiRateLimit, asyncHandler(async (req, res) => {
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
}));

// User Preferences (Autonomy Mode, Diarization, Apple Sync)
api.get("/preferences", asyncHandler(async (req, res) => {
  const { userId } = getAuthContext(req);
  const prefs = await store.getPreferences(userId);
  const payload = JSON.stringify(prefs);
  const etag = computeWeakETag(payload);
  res.setHeader("ETag", etag);
  res.setHeader("Cache-Control", "private, no-cache");
  if (matchesIfNoneMatch(req.headers["if-none-match"], etag)) {
    res.status(304).end();
    return;
  }
  res.type("application/json").status(200).send(payload);
}));

const BrandKitSchema = z.object({
  enabled: z.boolean(),
  brandName: z.string().max(80),
  primaryHex: z.string().regex(/^#[0-9A-Fa-f]{6}$/),
  secondaryHex: z.string().regex(/^#[0-9A-Fa-f]{6}$/),
  canvasHex: z.string().regex(/^#[0-9A-Fa-f]{6}$/).nullable().optional(),
  logoDataUrl: z.string().max(260_000).nullable().optional(),
  defaultDeckMode: z.enum(["executive", "strategy", "keynote", "technical"]).nullable().optional(),
  fontPreset: z.string().max(40).nullable().optional(),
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
  morningBriefingEnabled: z.boolean().optional(),
  morningBriefingHour: z.number().int().min(0).max(23).optional(),
  morningBriefingMinute: z.number().int().min(0).max(59).optional(),
  brandKit: BrandKitSchema.nullable().optional(),
  voiceName: z.string().min(2).max(64).optional(),
  liveThinkingLevel: z.enum(["MINIMAL", "LOW", "MEDIUM", "HIGH"]).optional(),
  reportStyle: z.enum(["editorial", "consulting", "academic", "technical", "minimalist", "tufte"]).optional(),
  editorialVoice: z.enum(["briefer", "operator", "analyst", "scholar", "narrator"]).optional(),
  defaultInfographicOrientation: z.enum(["portrait", "landscape"]).optional(),
  defaultInfographicThemeId: z.string().max(64).nullable().optional(),
  defaultSlidesThemeId: z.string().max(64).nullable().optional(),
  defaultDocThemeId: z.string().max(64).nullable().optional(),
  defaultVideoThemeId: z.string().max(64).nullable().optional(),
  defaultVideoMode: z.enum(["explainer", "parallax", "cinematic"]).optional(),
  defaultVideoAspectRatio: z.enum(["landscape", "portrait"]).optional(),
  defaultVideoBurnCaptions: z.boolean().optional(),
  defaultTutorialLearnerName: z.string().max(64).nullable().optional(),
  defaultTutorialCoachingMode: z.enum(["tutor", "self_study"]).optional(),
  defaultTutorialThemeId: z.string().max(64).nullable().optional(),
  timeZone: z
    .string()
    .min(1)
    .max(64)
    .refine(isValidIanaTimeZone, { message: "Invalid IANA timeZone" })
    .optional(),
});

api.put("/preferences", asyncHandler(async (req, res) => {
  const data = parseOr400(PreferencesPatchSchema, req.body, res);
  if (!data) return;
  const { userId } = getAuthContext(req);
  const {
    brandKit: rawBrandKit,
    defaultInfographicThemeId: rawInfoTheme,
    defaultSlidesThemeId: rawSlidesTheme,
    defaultDocThemeId: rawDocTheme,
    defaultVideoThemeId: rawVideoTheme,
    defaultTutorialThemeId: rawTutorialTheme,
    defaultTutorialLearnerName: rawTutorialLearner,
    ...rest
  } = data;
  const sanitizedPatch = {
    ...rest,
    ...(rawBrandKit !== undefined ? { brandKit: rawBrandKit ? sanitizeBrandKit(rawBrandKit) : undefined } : {}),
    ...(rawInfoTheme !== undefined ? { defaultInfographicThemeId: rawInfoTheme ? normalizeVisualThemeId(rawInfoTheme) : undefined } : {}),
    ...(rawSlidesTheme !== undefined ? { defaultSlidesThemeId: rawSlidesTheme ? normalizeVisualThemeId(rawSlidesTheme) : undefined } : {}),
    ...(rawDocTheme !== undefined ? { defaultDocThemeId: rawDocTheme ? normalizeVisualThemeId(rawDocTheme) : undefined } : {}),
    ...(rawVideoTheme !== undefined ? { defaultVideoThemeId: rawVideoTheme ? normalizeVisualThemeId(rawVideoTheme) : undefined } : {}),
    ...(rawTutorialTheme !== undefined ? { defaultTutorialThemeId: rawTutorialTheme ? normalizeVisualThemeId(rawTutorialTheme) : undefined } : {}),
    ...(rawTutorialLearner !== undefined ? { defaultTutorialLearnerName: rawTutorialLearner ? cleanLearnerName(rawTutorialLearner) : undefined } : {}),
  };
  const updated = await store.updatePreferences(userId, sanitizedPatch);
  // Propagate morning briefing schedule updates to all registered user push devices
  if (
    data.morningBriefingEnabled !== undefined
    || data.morningBriefingHour !== undefined
    || data.morningBriefingMinute !== undefined
    || data.timeZone !== undefined
  ) {
    const devs = await store.listDevicePushRegistrations(userId).catch(() => []);
    await Promise.all(
      devs.map(d =>
        store.upsertDevicePushRegistration({
          ...d,
          timeZone: updated.timeZone || d.timeZone,
          morningBriefingEnabled: updated.morningBriefingEnabled ?? d.morningBriefingEnabled,
          morningBriefingHour: updated.morningBriefingHour ?? d.morningBriefingHour,
          morningBriefingMinute: updated.morningBriefingMinute ?? d.morningBriefingMinute,
        }).catch(() => {}),
      ),
    );
  }
  emitUserSyncEvent(userId, { type: "preferences_update", preferences: updated });
  res.json({ preferences: updated, snapshot: await store.buildWidgetSnapshot(userId) });
}));

// Track active SSE streams with per-user concurrency caps, backpressure guards, and clean shutdown closing.
const MAX_SSE_PER_USER = 6;
const MAX_SSE_BUFFER_BYTES = 512 * 1024;
const activeSseResponses = new Set<express.Response>();
const activeSseByUser = new Map<string, Set<express.Response>>();

function registerSseStream(
  userId: string,
  req: express.Request,
  res: express.Response,
  pingMs: number,
  onCleanup: () => void,
): { send: (payload: unknown) => void; close: () => void } | null {
  let userSet = activeSseByUser.get(userId);
  if (userSet && userSet.size >= MAX_SSE_PER_USER) {
    res.status(429).json({ error: "Too many concurrent event streams for this account." });
    return null;
  }
  if (!userSet) {
    userSet = new Set();
    activeSseByUser.set(userId, userSet);
  }
  userSet.add(res);
  activeSseResponses.add(res);
  req.setTimeout(0);
  res.setTimeout(0);

  let closed = false;
  const close = () => {
    if (closed) return;
    closed = true;
    clearInterval(ping);
    activeSseResponses.delete(res);
    const set = activeSseByUser.get(userId);
    if (set) {
      set.delete(res);
      if (set.size === 0) activeSseByUser.delete(userId);
    }
    try { onCleanup(); } catch {}
    if (!res.writableEnded && !res.destroyed) {
      try { res.end(); } catch {}
    }
  };

  const safeWrite = (chunk: string) => {
    if (closed || res.writableEnded || res.destroyed) {
      close();
      return;
    }
    if (res.writableLength > MAX_SSE_BUFFER_BYTES) {
      console.warn(`[sse] Closing stalled SSE client for ${userId} (writableLength=${res.writableLength} B)`);
      close();
      try { res.destroy(); } catch {}
      return;
    }
    try {
      res.write(chunk);
    } catch {
      close();
    }
  };

  const ping = setInterval(() => safeWrite(": ping\n\n"), pingMs);
  ping.unref?.();
  res.once("close", close);
  res.once("error", close);
  req.once("aborted", close);

  return {
    send: (payload: unknown) => safeWrite(`data: ${JSON.stringify(payload)}\n\n`),
    close,
  };
}

// Real-Time Multi-Device Sync Stream (per-user authenticated SSE)
api.get("/events/stream", (req, res) => {
  const { userId } = getAuthContext(req);
  let unsub: (() => void) | null = null;
  const stream = registerSseStream(userId, req, res, 20_000, () => { unsub?.(); });
  if (!stream) return;
  res.setHeader("Content-Type", "text/event-stream");
  res.setHeader("Cache-Control", "no-cache, no-transform");
  res.setHeader("Connection", "keep-alive");
  res.setHeader("X-Accel-Buffering", "no");
  res.flushHeaders();
  stream.send({ type: "connected", userId, timestamp: new Date().toISOString() });
  unsub = subscribeToUserSyncEvents(userId, event => stream.send(event));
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
  let unsub: (() => void) | null = null;
  const stream = registerSseStream(userId, req, res, 15_000, () => { unsub?.(); });
  if (!stream) return;
  res.setHeader("Content-Type", "text/event-stream");
  res.setHeader("Cache-Control", "no-cache");
  res.setHeader("Connection", "keep-alive");
  res.setHeader("X-Accel-Buffering", "no");
  res.flushHeaders();
  stream.send({ type: "init", events: getAdkEvents({ userId, limit: 50 }) });
  unsub = subscribeToAdkEvents(event => stream.send({ type: "event", event }), { userId });
});

app.use("/api", api);

// Structured JSON error handler for malformed JSON bodies, payload limits, and unexpected errors.
app.use((err: any, _req: express.Request, res: express.Response, _next: express.NextFunction) => {
  if (res.headersSent) {
    if (!res.writableEnded) res.end();
    return;
  }
  if (err?.type === "entity.too.large" || err?.status === 413) {
    res.status(413).json({ error: "Request payload exceeds maximum allowed size." });
    return;
  }
  if (err instanceof SyntaxError && ((err as any).status === 400 || "body" in err)) {
    res.status(400).json({ error: "Malformed JSON request body." });
    return;
  }
  const status = typeof err?.status === "number" && err.status >= 400 && err.status < 600 ? err.status : 500;
  if (status >= 500) {
    console.error(
      JSON.stringify({
        severity: "ERROR",
        service: "meeker-cloud",
        message: `Express unhandled route error: ${err instanceof Error ? err.message : String(err)}`,
        ...(err instanceof Error && err.stack ? { stack: err.stack } : {}),
      }),
    );
  }
  res.status(status).json({ error: status >= 500 ? "Internal server error." : String(err?.message || "Request error") });
});

process.on("unhandledRejection", (reason: unknown) => {
  const err = reason instanceof Error ? reason : null;
  console.error(
    JSON.stringify({
      severity: "ERROR",
      service: "meeker-cloud",
      message: `Unhandled promise rejection: ${err ? err.message : String(reason)}`,
      ...(err?.stack ? { stack: err.stack } : {}),
    }),
  );
});

process.on("uncaughtException", (err: Error) => {
  console.error(
    JSON.stringify({
      severity: "CRITICAL",
      service: "meeker-cloud",
      message: `Uncaught exception: ${err.message}`,
      ...(err.stack ? { stack: err.stack } : {}),
    }),
  );
  gracefulShutdown("uncaughtException", 1);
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
// Match Google Frontend keep-alive (>60s) to prevent 502 races and bound HTTP request ingestion
// at 120s to mitigate Slowloris attacks (GET SSE routes finish request intake immediately and
// disable socket timeouts via registerSseStream; WebSocket upgrades detach from HTTP timers).
server.keepAliveTimeout = 65_000;
server.headersTimeout = 66_000;
server.requestTimeout = 120_000;

const liveWss = attachLiveCompanionWebSocket(server, store);

let shuttingDown = false;
const gracefulShutdown = (signal: string, exitCode = 0) => {
  if (shuttingDown) return;
  shuttingDown = true;
  console.log(JSON.stringify({ severity: "INFO", service: "meeker-cloud", message: `Received ${signal}, draining connections & interrupting active studio jobs...` }));
  const forceExit = setTimeout(() => process.exit(exitCode), 8_500);
  forceExit.unref();
  void (async () => {
    try {
      const interrupted = await interruptActiveStudioJobsOnShutdown(store, 4_500);
      if (interrupted > 0) {
        console.log(JSON.stringify({ severity: "WARNING", service: "meeker-cloud", message: `Marked ${interrupted} in-flight studio job(s) interrupted for clean retry.` }));
      }
    } catch {}
    try {
      detachFirestoreSyncBridge();
    } catch {}
    try {
      for (const sseRes of Array.from(activeSseResponses)) {
        try { sseRes.end(); } catch {}
      }
      activeSseResponses.clear();
      activeSseByUser.clear();
    } catch {}
    try {
      for (const client of liveWss.clients) {
        client.close(1001, "Server shutting down");
      }
      liveWss.close();
    } catch {}
    server.close(() => {
      console.log(JSON.stringify({ severity: "INFO", service: "meeker-cloud", message: "HTTP server closed cleanly." }));
      process.exit(exitCode);
    });
  })();
};
process.on("SIGTERM", () => gracefulShutdown("SIGTERM", 0));
process.on("SIGINT", () => gracefulShutdown("SIGINT", 0));
