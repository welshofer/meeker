// White Paper Studio Extras:
// 1. Export White Paper + ALL embedded visuals (rasterized SVG charts + optimized Nano Banana images)
//    directly into Google Drive as a native Google Doc, plus full-res visual assets in a Drive subfolder.
// 2. Audio Studio for audiobooks and podcasts
//    - Immersive mode scores two or three speakers and offers a private 30-second sample.
//    - Audiobook mode: splits the entire white paper into strictly TTS-scrubbed spoken chapters
//    - Two-Host Podcast mode: scripts a grounded Host + Cohost dialogue (6 styles, zero generic filler)
//      and synthesizes contrasting Gemini 3.8 Flash TTS voices in bounded parallel batches,
//      stitching PCM with natural conversational turn pauses into faststart M4A ready for offline playback.
import assert from "node:assert/strict";
import crypto from "node:crypto";
import { execFile } from "node:child_process";
import fs from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import { isDeepStrictEqual, promisify } from "node:util";
import { fileURLToPath } from "node:url";
import { ThinkingLevel, type GoogleGenAI } from "@google/genai";
import type {
  AudioChapter,
  AudioProductionFormat,
  AudioTranscriptPayload,
  AudioTranscriptTurn,
  AudioVariant,
  GoogleDocVariant,
  ImmersivePodcastSettings,
  PodcastStyle,
  ReportStyle,
  WhitePaperAssetBlob,
  WhitePaperAudioStatus,
  WhitePaperReport,
} from "../types";
import { mixImmersiveAudio, type ImmersiveMix } from "./immersive-mix";
import {
  PODCAST_STYLE_DIRECTIVES,
  ImmersiveSettingsSchema,
  immersiveSourceHash,
  planImmersivePodcast,
  speakerDirection,
} from "./immersive-podcast";
import { cleanJsonString } from "../utils/server-utils";
import { registerStudioJob, STUDIO_RENDER_SEMAPHORE } from "../utils/resilience";
import type { DataStore } from "./firebase";
import { normalizeReportStyle, renderWhitePaperGoogleDocsHTML } from "./report-html";
import { scrubChemistryForSpeech } from "./chemistry-reference";
import { getVisualThemeById, normalizeVisualThemeId, resolveVisualTheme } from "./visual-themes";
import { ensureWavBuffer, extractPcmFromWav, prepareSpokenScript, synthesizeSpeechWav } from "./tts";
import { DEFAULT_VOICE_NAME, normalizeVoiceName } from "./live-companion";
import {
  WHITEPAPER_AUTHOR_MODEL,
  WHITEPAPER_FAST_MODEL,
  createGenAIClient,
  slugifyTitle,
} from "./whitepaper";
import { notifyUserJobCompletePush } from "./push-notifications";
import { emitUserSyncEvent } from "./sync-events";
import {
  gdriveEnsureFolder,
  gdriveImportHtmlAsGoogleDoc,
  gdriveUploadBinaryFile,
} from "./workspace-tools";

const execFileAsync = promisify(execFile);

export { extractPcmFromWav } from "./tts";
export const FULL_AUDIO_ASSET_ID = "audio-full";
export const MAX_AUDIO_VARIANTS = 6;

export interface AudioTimelineSegmentInput {
  speaker: string;
  voiceName?: string;
  text: string;
  label?: string;
  transition?: boolean;
  wav: Buffer;
  pauseAfterMs: number;
}

function summarizeChapterHeadingFromTurn(text: string, fallbackIndex: number): string {
  const cleaned = String(text || "")
    .replace(/\s+/g, " ")
    .trim();
  if (!cleaned) return `Chapter ${fallbackIndex + 1}`;
  const firstClause = cleaned.split(/(?<=[.!?])\s+/)[0] || cleaned;
  const words = firstClause.replace(/[^A-Za-z0-9\s'-]/g, " ").trim().split(/\s+/).filter(Boolean);
  if (words.length <= 6) return firstClause.slice(0, 56).replace(/[.!?]+$/, "");
  return `${words.slice(0, 6).join(" ")}…`;
}

/**
 * Computes sample-accurate millisecond timestamps for every spoken turn and groups
 * them into navigable chapters across Audiobook, Two-Host Podcast, and Immersive Podcast formats.
 */
export function buildAudioTimelineFromSegments(opts: {
  segments: AudioTimelineSegmentInput[];
  format: AudioProductionFormat;
  initialOffsetMs?: number;
  chapterPauseMinMs?: number;
}): { turns: AudioTranscriptTurn[]; chapters: AudioChapter[] } {
  const { segments, format } = opts;
  const initialOffsetMs = Math.max(0, Math.round(opts.initialOffsetMs || 0));
  const chapterPauseMinMs = Math.max(0, Math.round(opts.chapterPauseMinMs || 0));
  const turns: AudioTranscriptTurn[] = [];
  const chapters: AudioChapter[] = [];

  let cursorMs = initialOffsetMs;
  let currentChapterTitle = format === "audiobook" ? "Introduction & Abstract" : "Opening Brief";
  let currentChapterStartMs = cursorMs;
  let currentChapterTurnStart = 0;

  const commitChapter = (endTurnIdx: number, endMs: number) => {
    if (endTurnIdx < currentChapterTurnStart) return;
    const chIdx = chapters.length;
    chapters.push({
      index: chIdx,
      title: currentChapterTitle,
      startMs: currentChapterStartMs,
      endMs: Math.max(currentChapterStartMs, endMs),
      turnStartIndex: currentChapterTurnStart,
      turnEndIndex: endTurnIdx,
    });
    for (let i = currentChapterTurnStart; i <= endTurnIdx; i++) {
      if (turns[i]) {
        turns[i].chapterIndex = chIdx;
        turns[i].chapterTitle = currentChapterTitle;
      }
    }
  };

  for (let i = 0; i < segments.length; i++) {
    const seg = segments[i];
    const parsed = extractPcmFromWav(seg.wav);
    const bytesPerSecond = Math.max(1, parsed.sampleRate * parsed.channels * 2);
    const durationMs = Math.max(120, Math.round((parsed.pcm.length / bytesPerSecond) * 1000));
    const startMs = cursorMs;
    const endMs = startMs + durationMs;

    if (format === "audiobook") {
      const baseLabel = String(seg.label || `Part ${i + 1}`).replace(/\s*\(\d+\/\d+\)\s*$/, "").trim() || `Part ${i + 1}`;
      if (i === 0) {
        currentChapterTitle = baseLabel;
        currentChapterStartMs = startMs;
        currentChapterTurnStart = 0;
      } else if (baseLabel !== currentChapterTitle) {
        commitChapter(i - 1, startMs);
        currentChapterTitle = baseLabel;
        currentChapterStartMs = startMs;
        currentChapterTurnStart = i;
      }
    } else if (format === "immersive") {
      if (i === 0) {
        currentChapterTitle = "Opening";
        currentChapterStartMs = startMs;
        currentChapterTurnStart = 0;
      } else if (segments[i - 1]?.transition) {
        commitChapter(i - 1, startMs);
        currentChapterTitle = summarizeChapterHeadingFromTurn(seg.text, chapters.length);
        currentChapterStartMs = startMs;
        currentChapterTurnStart = i;
      }
    } else {
      // Two-host podcast: group by topic shift pauses (pauseAfterMs >= 380) with >= 3 turns per chapter
      if (i === 0) {
        currentChapterTitle = "Opening Brief";
        currentChapterStartMs = startMs;
        currentChapterTurnStart = 0;
      } else if (
        segments[i - 1]?.pauseAfterMs >= 380
        && (i - currentChapterTurnStart) >= 3
        && i < segments.length - 1
      ) {
        commitChapter(i - 1, startMs);
        currentChapterTitle = summarizeChapterHeadingFromTurn(seg.text, chapters.length);
        currentChapterStartMs = startMs;
        currentChapterTurnStart = i;
      }
    }

    turns.push({
      index: i,
      speaker: seg.speaker,
      ...(seg.voiceName ? { voiceName: seg.voiceName } : {}),
      text: seg.text,
      startMs,
      endMs,
    });

    const isChapterGap = chapterPauseMinMs > 0 && Boolean(seg.transition) && i < segments.length - 1;
    const pauseMs = Math.max(isChapterGap ? chapterPauseMinMs : 0, Math.max(0, Math.round(seg.pauseAfterMs || 0)));
    cursorMs = endMs + pauseMs;
  }

  if (turns.length > 0) {
    commitChapter(turns.length - 1, turns[turns.length - 1].endMs);
  }

  return { turns, chapters };
}

export function buildAudioVariantTitle(
  reportTitle: string,
  format: AudioProductionFormat,
  podcastStyle?: PodcastStyle,
): string {
  const base = String(reportTitle || "Audio Edition").trim() || "Audio Edition";
  if (format === "immersive") {
    const styleTag = podcastStyle ? ` · ${podcastStyle[0].toUpperCase()}${podcastStyle.slice(1)}` : "";
    return `${base} (Immersive${styleTag})`;
  }
  if (format === "podcast") {
    const styleTag = podcastStyle ? ` · ${podcastStyle[0].toUpperCase()}${podcastStyle.slice(1)}` : "";
    return `${base} (2-Host${styleTag})`;
  }
  return `${base} (Audiobook)`;
}

export function buildNextAudioVariants(
  report: Pick<
    WhitePaperReport,
    | "title"
    | "audioVariants"
    | "fullAudioStatus"
    | "fullAudioAssetId"
    | "fullAudioFileName"
    | "fullAudioMimeType"
    | "fullAudioDurationSeconds"
    | "fullAudioByteSize"
    | "fullAudioVoiceName"
    | "fullAudioFormat"
    | "fullAudioPodcastStyle"
    | "fullAudioCohostVoiceName"
    | "fullAudioImmersive"
    | "updatedAt"
  >,
  nextVariant: AudioVariant,
  maxVariants = MAX_AUDIO_VARIANTS,
): { variants: AudioVariant[]; evictedAssetIds: string[] } {
  const existing: AudioVariant[] = Array.isArray(report.audioVariants)
    ? [...report.audioVariants]
    : [];

  // Preserve a legacy single-slot audio recording when upgrading to multi-variant.
  if (
    existing.length === 0
    && report.fullAudioStatus === "completed"
    && report.fullAudioAssetId
    && report.fullAudioAssetId !== nextVariant.assetId
  ) {
    const legacyFormat = normalizeAudioProductionFormat(report.fullAudioFormat);
    existing.push({
      id: "audio_legacy",
      title: buildAudioVariantTitle(report.title, legacyFormat, report.fullAudioPodcastStyle),
      format: legacyFormat,
      podcastStyle: report.fullAudioPodcastStyle,
      voiceName: report.fullAudioVoiceName,
      cohostVoiceName: report.fullAudioCohostVoiceName,
      immersive: report.fullAudioImmersive,
      assetId: report.fullAudioAssetId,
      fileName: report.fullAudioFileName,
      mimeType: report.fullAudioMimeType,
      durationSeconds: report.fullAudioDurationSeconds || 1,
      byteSize: report.fullAudioByteSize,
      createdAt: report.updatedAt || nextVariant.createdAt,
      updatedAt: report.updatedAt || nextVariant.updatedAt,
    });
  }

  const deduped = existing.filter(v => v.id !== nextVariant.id && v.assetId !== nextVariant.assetId);
  deduped.push(nextVariant);

  const evictedAssetIds: string[] = [];
  while (deduped.length > maxVariants) {
    const removed = deduped.shift();
    if (removed) {
      if (removed.assetId) evictedAssetIds.push(removed.assetId);
      if (removed.transcriptAssetId) evictedAssetIds.push(removed.transcriptAssetId);
    }
  }
  return { variants: deduped, evictedAssetIds };
}

export function resolveAudioVariant(
  report: WhitePaperReport,
  requestedVariantId?: string,
): AudioVariant | null {
  const variants = Array.isArray(report.audioVariants) ? report.audioVariants : [];
  const cleanId = String(requestedVariantId || "").trim();
  if (cleanId && variants.length > 0) {
    const hit = variants.find(v => v.id === cleanId || v.assetId === cleanId);
    if (hit) return hit;
  }
  if (variants.length > 0) {
    const active = report.audioActiveVariantId
      ? variants.find(v => v.id === report.audioActiveVariantId)
      : undefined;
    return active || variants[variants.length - 1];
  }
  if (report.fullAudioStatus === "completed" && report.fullAudioAssetId) {
    const legacyFormat = normalizeAudioProductionFormat(report.fullAudioFormat);
    return {
      id: report.fullAudioAssetId,
      title: buildAudioVariantTitle(report.title, legacyFormat, report.fullAudioPodcastStyle),
      format: legacyFormat,
      podcastStyle: report.fullAudioPodcastStyle,
      voiceName: report.fullAudioVoiceName,
      cohostVoiceName: report.fullAudioCohostVoiceName,
      immersive: report.fullAudioImmersive,
      assetId: report.fullAudioAssetId,
      fileName: report.fullAudioFileName,
      mimeType: report.fullAudioMimeType,
      durationSeconds: report.fullAudioDurationSeconds || 0,
      byteSize: report.fullAudioByteSize,
      createdAt: report.updatedAt,
      updatedAt: report.updatedAt,
    };
  }
  return null;
}

interface ActiveAudioJob {
  promise: Promise<void>;
  signature: string;
  runId: string;
}

const activeAudioJobs = new Map<string, ActiveAudioJob>();

// ---- Binary Media Helpers (rsvg-convert + ffmpeg) --------------------------

async function runBinaryTool(
  bin: string,
  args: string[],
  input?: Buffer,
  timeoutMs = 30_000,
): Promise<Buffer> {
  return await new Promise<Buffer>((resolve, reject) => {
    const child = execFile(
      bin,
      args,
      { encoding: "buffer", maxBuffer: 64 * 1024 * 1024, timeout: timeoutMs },
      (err, stdout) => {
        if (err) return reject(err);
        resolve(Buffer.isBuffer(stdout) ? stdout : Buffer.from(stdout));
      },
    );
    if (input && child.stdin) {
      child.stdin.on("error", () => {});
      child.stdin.end(input);
    }
  });
}

export async function rasterizeSvgToPng(svgBuffer: Buffer, widthPx = 1800): Promise<Buffer | null> {
  try {
    const png = await runBinaryTool("rsvg-convert", ["-w", String(widthPx), "-f", "png"], svgBuffer, 20_000);
    if (png.length > 100) return png;
  } catch {
    // Fallback below if rsvg-convert is unavailable in local dev
  }
  return null;
}

async function optimizeImageForGoogleDocs(
  blob: WhitePaperAssetBlob,
): Promise<WhitePaperAssetBlob | null> {
  // 1. Google Docs cannot import raw SVG — rasterize to crisp 1600px PNG.
  if (blob.mimeType.toLowerCase().includes("svg")) {
    const png = await rasterizeSvgToPng(blob.data);
    if (!png) return null;
    const pngName = blob.fileName.replace(/\.svg$/i, ".png");
    return {
      assetId: blob.assetId,
      fileName: pngName,
      mimeType: "image/png",
      data: png,
    };
  }

  // 2. Keep already-compact PNG/JPEG untouched.
  if (blob.data.length <= 420_000) {
    return blob;
  }

  // 3. Compress multi-MB 2K Nano Banana PNGs into crisp 1400px JPEGs (~180-280 KB)
  //    so all 5 embedded figures comfortably stay under Google Drive's HTML import size cap.
  const tmpDir = await fs.mkdtemp(path.join(os.tmpdir(), "meeker-gdoc-img-"));
  try {
    const ext = blob.mimeType.includes("jpeg") || blob.mimeType.includes("jpg") ? "jpg"
      : blob.mimeType.includes("webp") ? "webp" : "png";
    const inPath = path.join(tmpDir, `in.${ext}`);
    const outPath = path.join(tmpDir, "out.jpg");
    await fs.writeFile(inPath, blob.data);
    await execFileAsync(
      "ffmpeg",
      ["-y", "-i", inPath, "-vf", "scale='min(1400,iw)':-2", "-q:v", "4", outPath],
      { timeout: 20_000 },
    );
    const jpeg = await fs.readFile(outPath);
    if (jpeg.length > 1_000 && jpeg.length < blob.data.length) {
      return {
        assetId: blob.assetId,
        fileName: blob.fileName.replace(/\.[^.]+$/, ".jpg"),
        mimeType: "image/jpeg",
        data: jpeg,
      };
    }
  } catch {
    // If ffmpeg is unavailable locally, return original buffer cleanly
  } finally {
    await fs.rm(tmpDir, { recursive: true, force: true }).catch(() => {});
  }
  return blob;
}

// ---- 1. Export White Paper + Images to Google Drive as Native Google Doc ---

function buildNextGoogleDocVariants(
  report: Pick<
    WhitePaperReport,
    | "title"
    | "style"
    | "googleDocId"
    | "googleDocUrl"
    | "googleDocThemeId"
    | "googleDocVariants"
    | "googleDriveFolderUrl"
    | "exportedToDriveAt"
    | "updatedAt"
  >,
  nextEntry: Omit<GoogleDocVariant, "id">,
  maxVariants = 12,
): GoogleDocVariant[] {
  const nextVariants: GoogleDocVariant[] = [...(report.googleDocVariants || [])];
  if (nextVariants.length === 0 && report.googleDocId && report.googleDocUrl) {
    nextVariants.push({
      id: "gdoc_legacy",
      docId: report.googleDocId,
      docUrl: report.googleDocUrl,
      folderUrl: report.googleDriveFolderUrl,
      title: report.title,
      style: report.style,
      visualThemeId: report.googleDocThemeId || resolveVisualTheme(undefined, report.style).id,
      visualThemeName: resolveVisualTheme(report.googleDocThemeId, report.style).name,
      createdAt: report.exportedToDriveAt || report.updatedAt,
    });
  }
  nextVariants.push({
    id: `gdoc_${crypto.randomUUID().replace(/-/g, "").slice(0, 8)}`,
    ...nextEntry,
  });
  return nextVariants.slice(-maxVariants);
}

export async function exportWhitePaperToGoogleDocs(opts: {
  store: DataStore;
  userId: string;
  reportId: string;
  googleAccessToken: string;
  style?: ReportStyle;
  visualTheme?: string;
}): Promise<{
  report: WhitePaperReport;
  googleDocId: string;
  googleDocUrl: string;
  googleDriveFolderUrl: string;
  uploadedAssetsCount: number;
  visualThemeId: string;
  visualThemeName: string;
}> {
  const { store, userId, reportId, googleAccessToken } = opts;
  const report = await store.getWhitePaperReport(userId, reportId);
  if (!report) throw new Error("White paper report not found");

  const chosenStyle = normalizeReportStyle(opts.style || report.style);
  const explicitThemeId = normalizeVisualThemeId(opts.visualTheme);
  const explicitTheme = getVisualThemeById(explicitThemeId);
  const prefs = explicitThemeId ? null : await store.getPreferences(userId).catch(() => null);
  const visualThemeId =
    chosenStyle === "tufte" && explicitTheme && explicitTheme.baseStyle !== "tufte"
      ? "tufte_evidence"
      : explicitThemeId
        || normalizeVisualThemeId(prefs?.defaultDocThemeId)
        || resolveVisualTheme(undefined, chosenStyle).id;
  const theme = resolveVisualTheme(visualThemeId, chosenStyle);

  // Load all visual blobs from storage
  const rawBlobs: WhitePaperAssetBlob[] = [];
  for (const asset of report.assets) {
    const blob = await store.getWhitePaperAssetBlob(userId, reportId, asset.id);
    if (blob) rawBlobs.push(blob);
  }

  // Rasterize SVG charts to PNG and optimize large images for Google Docs inline import
  const optimizedResults = await Promise.all(rawBlobs.map(b => optimizeImageForGoogleDocs(b)));
  const docsBlobs = optimizedResults.filter((b): b is WhitePaperAssetBlob => b !== null);

  // Ensure root "Meeker White Papers" folder + per-paper assets folder in user's Google Drive
  const rootFolder = await gdriveEnsureFolder(googleAccessToken, "Meeker White Papers");
  const safeTitle = (report.title || report.query || "Meeker White Paper")
    .replace(/[\\/:*?"<>|]/g, " ")
    .replace(/\s+/g, " ")
    .trim()
    .slice(0, 128);

  // Never append internal visual style/theme names (e.g. "(Crispy)", "(Collage)") onto Google Docs titles.
  const docTitle = safeTitle;

  const docsHtml = renderWhitePaperGoogleDocsHTML(report, docsBlobs, chosenStyle, theme.id);

  // 1. Import the full illustrated white paper as a native Google Doc
  const importedDoc = await gdriveImportHtmlAsGoogleDoc(googleAccessToken, {
    title: docTitle,
    html: docsHtml,
    folderId: rootFolder.id,
  });

  // 2. Also upload all visual assets (full-res images + rasterized chart PNGs) into a dedicated subfolder
  let assetsFolderUrl = rootFolder.webViewLink;
  let uploadedAssetsCount = 0;
  if (rawBlobs.length > 0) {
    try {
      const assetsFolder = await gdriveEnsureFolder(
        googleAccessToken,
        `${safeTitle} — Visual Assets`,
        rootFolder.id,
      );
      assetsFolderUrl = assetsFolder.webViewLink;

      const uploads = await Promise.all(
        rawBlobs.map(async (raw, idx) => {
          const raster = optimizedResults[idx];
          // For SVGs upload BOTH the crisp raster PNG (for easy viewing/Slides) and original SVG;
          // for PNG/JPEG upload the full-resolution original.
          const filesToPush: Array<{ fileName: string; mimeType: string; data: Buffer }> =
            raw.mimeType.includes("svg") && raster
              ? [
                  { fileName: raster.fileName, mimeType: raster.mimeType, data: raster.data },
                  { fileName: raw.fileName, mimeType: raw.mimeType, data: raw.data },
                ]
              : [{ fileName: raw.fileName, mimeType: raw.mimeType, data: raw.data }];

          let count = 0;
          for (const f of filesToPush) {
            await gdriveUploadBinaryFile(googleAccessToken, {
              fileName: f.fileName,
              mimeType: f.mimeType,
              data: f.data,
              folderId: assetsFolder.id,
            });
            count++;
          }
          return count;
        }),
      );
      uploadedAssetsCount = uploads.reduce((a, b) => a + b, 0);
    } catch (err: any) {
      // Never fail the primary Google Doc export if auxiliary asset upload hits a transient hiccup
      console.warn("[whitepaper-extras] Drive assets subfolder upload partial warning:", err?.message || err);
    }
  }

  // Transactional merge so we never clobber concurrent Studio jobs during Drive uploads
  const now = new Date().toISOString();
  let nextVariants: GoogleDocVariant[] = [];
  const updatedReport = (await store.updateWhitePaperReport(userId, reportId, latestReport => {
    nextVariants = buildNextGoogleDocVariants(latestReport, {
      docId: importedDoc.id,
      docUrl: importedDoc.webViewLink,
      folderUrl: assetsFolderUrl,
      title: docTitle,
      style: chosenStyle,
      visualThemeId: theme.id,
      visualThemeName: theme.name,
      createdAt: now,
    });
    return {
      ...latestReport,
      googleDocId: importedDoc.id,
      googleDocUrl: importedDoc.webViewLink,
      googleDocThemeId: theme.id,
      googleDocVariants: nextVariants,
      googleDriveFolderUrl: assetsFolderUrl,
      exportedToDriveAt: now,
      updatedAt: now,
    };
  })) || report;

  emitUserSyncEvent(userId, { type: "report_update", report: updatedReport });

  if (report.actionItemId) {
    const linked = await store.getActionItem(userId, report.actionItemId).catch(() => null);
    if (linked && linked.status !== "dismissed" && linked.status !== "undone") {
      const updated = await store.updateActionItem(userId, report.actionItemId, {
        googleDocUrl: importedDoc.webViewLink,
        googleDocVariantCount: nextVariants.length,
      }).catch(() => null);
      if (updated) emitUserSyncEvent(userId, { type: "action_upsert", item: updated });
    }
  }

  console.log(
    `[whitepaper-extras] Exported "${docTitle}" to Google Docs [${theme.name}] (${importedDoc.id}, variant #${nextVariants.length}, ${docsBlobs.length} inline visuals, ${uploadedAssetsCount} Drive asset files)`,
  );

  return {
    report: updatedReport,
    googleDocId: importedDoc.id,
    googleDocUrl: importedDoc.webViewLink,
    googleDriveFolderUrl: assetsFolderUrl,
    uploadedAssetsCount,
    visualThemeId: theme.id,
    visualThemeName: theme.name,
  };
}

// ---- 2. Strict TTS Scrubbing, Full-Paper Narration & Two-Host Podcast ------

export interface NarrationChunk {
  index: number;
  label: string;
  text: string;
  pauseAfterMs: number;
}

export interface PodcastDialogueTurn {
  speaker: "Host" | "Cohost";
  text: string;
}

const STAGE_DIRECTION_WORDS =
  "(?:laughs?|laughter|chuckles?|giggles?|snickers?|sighs?|pauses?|pause|short\\s+pause|long\\s+pause|beat|music|intro\\s+music|outro\\s+music|upbeat\\s+music|applause|clears\\s+throat|cough(?:s|ing)?|excited|smiles?|smiling|whispers?|whispering|crosstalk|gasps?|nods?|groans?|scoffs?|shrugs?|laughs?\\s+softly|chuckles?\\s+warmly|fade(?:s)?\\s+(?:in|out)|sfx[^\\])\\n]*|sound\\s+effect[^\\])\\n]*)";

const BRACKET_STAGE_RE = new RegExp(`\\[\\s*${STAGE_DIRECTION_WORDS}\\s*\\]`, "gi");
const PAREN_STAGE_RE = new RegExp(`\\(\\s*${STAGE_DIRECTION_WORDS}\\s*\\)`, "gi");
const ASTERISK_STAGE_RE = new RegExp(`\\*\\s*${STAGE_DIRECTION_WORDS}\\s*\\*`, "gi");

function convertLatexMathFragment(expr: string, preserveNewlines = false): string {
  let out = String(expr || "");
  // Convert nested \frac{a}{b} up to 2 passes
  for (let i = 0; i < 2; i++) {
    out = out.replace(/\\frac\s*\{([^{}]+)\}\s*\{([^{}]+)\}/g, "$1 over $2");
  }
  out = out
    .replace(/\\sqrt\s*\{([^{}]+)\}/g, "square root of $1")
    .replace(/\\(?:text|mathrm|mathbf|mathit|operatorname)\s*\{([^{}]+)\}/g, "$1")
    .replace(/\\times\b/g, " times ")
    .replace(/\\cdot\b/g, " times ")
    .replace(/\\div\b/g, " divided by ")
    .replace(/\\pm\b/g, " plus or minus ")
    .replace(/\\approx\b/g, " approximately ")
    .replace(/\\(?:neq|ne)\b/g, " not equal to ")
    .replace(/\\(?:leq|le)\b/g, " less than or equal to ")
    .replace(/\\(?:geq|ge)\b/g, " greater than or equal to ")
    .replace(/\\(?:rightarrow|to)\b/g, " to ")
    .replace(/\\infty\b/g, " infinity ")
    .replace(/\\percent\b|\\%/g, "%")
    .replace(/\\alpha\b/g, " alpha ")
    .replace(/\\beta\b/g, " beta ")
    .replace(/\\gamma\b/g, " gamma ")
    .replace(/\\delta\b/g, " delta ")
    .replace(/\\epsilon\b/g, " epsilon ")
    .replace(/\\theta\b/g, " theta ")
    .replace(/\\lambda\b/g, " lambda ")
    .replace(/\\mu\b/g, " mu ")
    .replace(/\\pi\b/g, " pi ")
    .replace(/\\sigma\b/g, " sigma ")
    .replace(/\\omega\b/g, " omega ")
    .replace(/\\([a-zA-Z]+)\b/g, " ")
    .replace(/\^2\b/g, " squared")
    .replace(/\^3\b/g, " cubed")
    .replace(/[{}^_]/g, " ");
  return preserveNewlines
    ? out.replace(/[ \t]+/g, " ")
    : out.replace(/\s+/g, " ").trim();
}

/**
 * Strict TTS-clean text scrubber ensuring neither Audiobook nor Two-Host Podcast
 * ever leaks Markdown tables/pipes, URLs, inline citations, LaTeX math delimiters,
 * figure anchors, or spoken stage directions into Gemini TTS.
 */
export function scrubForSpokenAudio(text: string): string {
  let out = String(text || "").replace(/\r\n/g, "\n");

  // 1. Strip fenced code blocks, figure anchors, images, and standalone figure caption lines
  out = out
    .replace(/```[\s\S]*?```/g, " ")
    .replace(/\{\{\s*FIGURE\s*:[^}]*\}\}/gi, " ")
    .replace(/\{\{[^{}\n]{1,80}\}\}/g, " ")
    .replace(/!\[[^\]]*\]\([^)]+\)/g, " ")
    .replace(/^\s*\*Figure\s+\d+:[^*\n]*\*\s*$/gim, " ");

  // 2. Strip stage directions BEFORE stripping punctuation/asterisks
  out = out
    .replace(BRACKET_STAGE_RE, " ")
    .replace(PAREN_STAGE_RE, " ")
    .replace(ASTERISK_STAGE_RE, " ")
    .replace(/<\s*(?:short\s+pause|pause|break\b[^>]*)>/gi, ". ");

  // 3. Strip Markdown tables completely (separator rows + pipe rows) & stray pipes
  out = out
    .replace(/^\s*\|?(?:\s*:?-{2,}:?\s*\|)+\s*:?-{2,}:?\s*\|?\s*$/gm, "")
    .replace(/^\s*\|.*\|\s*$/gm, "")
    .replace(/\|/g, ", ");

  // 4. Convert Markdown links [Label](url) -> Label, then strip raw URLs
  out = out
    .replace(/\[([^\]]+)\]\((?:https?:\/\/[^)]+|mailto:[^)]+)\)/g, "$1")
    .replace(/<https?:\/\/[^>]+>/gi, " ")
    .replace(/https?:\/\/[^\s)>\]]+/gi, " ")
    .replace(/\bwww\.[^\s)>\]]+/gi, " ");

  // 5. Expand chemistry (\ce{...}) and SI unit (\qty, \SI, \si) macros into spoken English BEFORE LaTeX math stripping
  out = scrubChemistryForSpeech(out);

  // 6. Strip inline citation brackets like [1], [2][4], [1, 3], [1-4], [source 2]
  out = out.replace(/\[\s*(?:(?:ref|source|citation)\s*)?\d+(?:\s*[,;\-–—]\s*\d+)*\s*\]/gi, "");

  // 7. Clean LaTeX / math expressions while preserving natural currency ($10 million to $25 million)
  out = out
    .replace(/\\\$/g, "$")
    .replace(/\$\$([\s\S]*?)\$\$/g, (_m, inner: string) => ` ${convertLatexMathFragment(inner)} `)
    .replace(/\\\[([\s\S]*?)\\\]/g, (_m, inner: string) => ` ${convertLatexMathFragment(inner)} `)
    .replace(/\\\(([\s\S]*?)\\\)/g, (_m, inner: string) => ` ${convertLatexMathFragment(inner)} `)
    .replace(/(?<!\\)\$([^\s$][^$\n]{0,160}?[^\s$]|[^\s$0-9])\$/g, (full, inner: string) => {
      const hasExplicitMathToken = /[\\^_=<>×÷{}]/.test(inner);
      const isSymbolicAlgebra = !/^\d/.test(inner) && /^[a-zA-Z](?:\s*[+\-*/]\s*[a-zA-Z0-9()]+)*$/.test(inner);
      if (hasExplicitMathToken || isSymbolicAlgebra) {
        return ` ${convertLatexMathFragment(inner)} `;
      }
      return full;
    });

  // Also convert any bare LaTeX commands outside math delimiters (preserving newlines for heading parsing)
  if (out.includes("\\")) {
    out = convertLatexMathFragment(out, true);
  }

  // 7. Clean remaining Markdown syntax (headings, rules, quotes, bullets, emphasis)
  out = out
    .replace(/^\s*[-*_]{3,}\s*$/gm, "")
    .replace(/^\s{0,3}#{1,6}\s+(.+?)\s*$/gm, (_m, heading: string) => {
      const cleanHeading = heading.replace(/[*_`~]/g, "").trim();
      if (!cleanHeading) return "";
      return /[.!?]$/.test(cleanHeading) ? `\n${cleanHeading}\n` : `\n${cleanHeading}.\n`;
    })
    .replace(/^\s*>\s?/gm, "")
    .replace(/^\s*[-*•]\s+/gm, "")
    .replace(/[*_`~]/g, "");

  // 8. Collapse punctuation artifacts and whitespace cleanly
  out = out
    .replace(/[ \t]+([.,!?;:])/g, "$1")
    .replace(/,\s*,+/g, ",")
    .replace(/([!?])\./g, "$1")
    .replace(/\.{2,}/g, ".")
    .replace(/[ \t]+/g, " ")
    .replace(/ *\n */g, "\n")
    .replace(/\n{3,}/g, "\n\n")
    .trim();

  return out;
}

export function normalizeAudioProductionFormat(raw?: string | null): AudioProductionFormat {
  const clean = String(raw || "").trim().toLowerCase();
  if (clean === "immersive") return "immersive";
  if (
    clean === "podcast"
    || clean === "two-host"
    || clean === "two_host"
    || clean === "dialogue"
    || clean === "dialog"
    || clean === "conversation"
    || clean === "conversational"
    || clean === "show"
    || clean === "hosts"
  ) {
    return "podcast";
  }
  return "audiobook";
}

export function normalizePodcastStyle(raw?: string | null): PodcastStyle {
  const clean = String(raw || "").trim().toLowerCase();
  switch (clean) {
    case "educational":
    case "edu":
    case "explainer":
    case "deep-dive":
    case "deep_dive":
      return "educational";
    case "interview":
    case "qa":
    case "q&a":
      return "interview";
    case "storytelling":
    case "story":
    case "narrative":
      return "storytelling";
    case "debate":
    case "panel":
    case "versus":
      return "debate";
    case "newscast":
    case "news":
    case "briefing":
      return "newscast";
    case "conversational":
    default:
      return "conversational";
  }
}

const CONTRASTING_VOICE_PAIRS: Readonly<Record<string, string>> = Object.freeze({
  aoede: "Puck",
  kore: "Charon",
  zephyr: "Fenrir",
  puck: "Aoede",
  charon: "Aoede",
  fenrir: "Kore",
});

const MALE_PRESET_VOICES = new Set([
  "puck",
  "charon",
  "fenrir",
  "orus",
  "enceladus",
  "iapetus",
  "umbriel",
  "algieba",
  "algenib",
  "rasalgethi",
  "alnilam",
  "schedar",
  "gacrux",
  "achird",
  "zubenelgenubi",
  "sadaltager",
  "sadachbia",
  "achernar",
]);

/**
 * Picks a genuinely contrasting Gemini TTS co-host voice so Host and Cohost sound clearly distinct.
 */
export function pickContrastingCohostVoice(hostVoice: string, requestedCohost?: string): string {
  const normalizedHost = normalizeVoiceName(hostVoice || DEFAULT_VOICE_NAME);
  const hostLower = normalizedHost.toLowerCase();

  if (requestedCohost && requestedCohost.trim()) {
    const candidate = normalizeVoiceName(requestedCohost);
    if (candidate.toLowerCase() !== hostLower) {
      return candidate;
    }
  }

  const direct = CONTRASTING_VOICE_PAIRS[hostLower];
  if (direct && direct.toLowerCase() !== hostLower) {
    return direct;
  }

  if (MALE_PRESET_VOICES.has(hostLower)) {
    return hostLower === "aoede" ? "Kore" : "Aoede";
  }
  return hostLower === "charon" ? "Puck" : "Charon";
}

const LEADING_SPEAKER_LABEL_RE =
  /^(?:host|co-?host|guest|speaker\s*[123]|anchor|analyst|correspondent)\s*[:—–-]\s*/i;

const GENERIC_PODCAST_OPENING_RE =
  /^(?:hey\s+everyone|hello\s+everyone|welcome\s+(?:back\s+)?to\s+(?:the\s+|our\s+)?(?:show|podcast|episode)|today\s+we(?:'re|\s+are)\s+(?:diving|talking|looking)\s+(?:in)?to|in\s+this\s+episode)[^.!?]*[.!?]\s*/i;

function sanitizePodcastTurnText(raw: string, isFirstTurn = false): string {
  let cleaned = scrubForSpokenAudio(String(raw || "").replace(LEADING_SPEAKER_LABEL_RE, ""));
  if (isFirstTurn) {
    cleaned = cleaned.replace(GENERIC_PODCAST_OPENING_RE, "").trim();
  }
  if (cleaned.length > 1_350) {
    cleaned = prepareSpokenScript(cleaned, 1_350);
  }
  return cleaned;
}

/**
 * Deterministic fallback two-host podcast script builder — guarantees synthesis never crashes
 * even if structured LLM scripting fails, while opening directly on verified findings.
 */
export function buildFallbackPodcastTurns(
  report: Pick<WhitePaperReport, "title" | "subtitle" | "abstract" | "keyMetrics" | "markdown">,
  style: PodcastStyle = "conversational",
  maxTurns = 22,
): PodcastDialogueTurn[] {
  const cap = Math.max(4, Math.min(28, Math.floor(maxTurns || 22)));
  const title = scrubForSpokenAudio(report.title || "this research briefing").replace(/\.$/, "");
  const abstract = scrubForSpokenAudio(report.abstract || report.subtitle || "");
  const metrics = (report.keyMetrics || []).filter(m => m?.label && m?.value).slice(0, 4);

  const turns: PodcastDialogueTurn[] = [];
  const pushTurn = (speaker: "Host" | "Cohost", rawText: string) => {
    if (turns.length >= cap) return;
    const text = sanitizePodcastTurnText(rawText, turns.length === 0);
    if (text.length >= 12) {
      turns.push({ speaker, text });
    }
  };

  // Cold open: immediately lead with the paper's sharpest verified metric or executive thesis
  const leadMetric = metrics[0];
  const firstSentence = abstract.split(/(?<=[.!?])\s+/)[0] || `${title} is reshaping how teams operate right now.`;
  if (leadMetric) {
    const note = leadMetric.note ? `, ${scrubForSpokenAudio(leadMetric.note).replace(/\.$/, "")}` : "";
    pushTurn(
      "Host",
      `${scrubForSpokenAudio(leadMetric.value)} for ${scrubForSpokenAudio(leadMetric.label)}${note}. That is the headline number standing out in ${title}.`,
    );
  } else {
    pushTurn("Host", `${firstSentence} That is the core finding from ${title}.`);
  }

  const cohostOpener = style === "debate"
    ? `Hold on, let's stress-test what is actually driving that result. ${abstract || firstSentence}`
    : style === "interview"
      ? `Break down why that matters right now. ${abstract || firstSentence}`
      : `And the context behind that number makes it even sharper. ${abstract || firstSentence}`;
  pushTurn("Cohost", cohostOpener);

  if (metrics.length > 1) {
    const extraStats = metrics
      .slice(1, 4)
      .map(m => `${scrubForSpokenAudio(m.label)} sits at ${scrubForSpokenAudio(m.value)}${m.note ? `, ${scrubForSpokenAudio(m.note).replace(/\.$/, "")}` : ""}`)
      .join(". ");
    pushTurn("Host", `Look at the companion benchmarks alongside it. ${extraStats}.`);
    pushTurn(
      "Cohost",
      "Put those side by side and the trajectory becomes clear. Let's walk through what is actually working in practice.",
    );
  }

  // Extract ## markdown sections for alternating grounded turns
  const sections = (report.markdown || "")
    .replace(/\r\n/g, "\n")
    .split(/^##\s+/m)
    .slice(1);

  let nextSpeaker: "Host" | "Cohost" = turns.length % 2 === 0 ? "Host" : "Cohost";
  for (const rawSection of sections) {
    if (turns.length >= cap - 2) break;
    const lines = rawSection.split("\n");
    const heading = scrubForSpokenAudio(lines[0] || "").replace(/^\d+\.\s*/, "").replace(/\.$/, "");
    if (!heading || /^(?:references?|sources?)$/i.test(heading)) continue;

    const body = scrubForSpokenAudio(lines.slice(1).join("\n"));
    if (body.length < 30) continue;

    const sentences = body.split(/(?<=[.!?])\s+/).filter(s => s.length >= 15);
    if (sentences.length === 0) continue;

    const firstHalf = sentences.slice(0, 2).join(" ");
    const secondHalf = sentences.slice(2, 4).join(" ");

    pushTurn(nextSpeaker, `${heading}. ${firstHalf}`);
    nextSpeaker = nextSpeaker === "Host" ? "Cohost" : "Host";

    if (secondHalf && turns.length < cap - 2) {
      const bridge = style === "debate"
        ? "That also raises the trade-off worth watching."
        : style === "educational"
          ? "To put that in practical terms:"
          : "What stands out next is how that plays out operationally.";
      pushTurn(nextSpeaker, `${bridge} ${secondHalf}`);
      nextSpeaker = nextSpeaker === "Host" ? "Cohost" : "Host";
    }
  }

  // Crisp closing exchange
  if (turns.length < cap) {
    pushTurn(
      nextSpeaker,
      `So the bottom line on ${title}: the verified numbers point to real momentum, provided execution keeps pace with the fundamentals.`,
    );
    nextSpeaker = nextSpeaker === "Host" ? "Cohost" : "Host";
  }
  if (turns.length < cap) {
    pushTurn(
      nextSpeaker,
      "That gives leaders a clear benchmark to act on immediately. Thanks for listening.",
    );
  }

  return turns.slice(0, cap);
}

/**
 * Generates a lively, strictly grounded two-host podcast script (Host + Cohost) from a WhitePaperReport.
 * Opens directly on the sharpest verified finding (zero generic "Welcome to the podcast!" filler),
 * scrubs every turn for clean TTS output, and falls back deterministically if LLM JSON fails.
 */
export async function generateTwoHostPodcastTurns(
  ai: GoogleGenAI,
  report: Pick<WhitePaperReport, "title" | "subtitle" | "abstract" | "keyMetrics" | "markdown" | "sources">,
  style: PodcastStyle = "conversational",
  maxTurns = 22,
): Promise<PodcastDialogueTurn[]> {
  const normalizedStyle = normalizePodcastStyle(style);
  const cap = Math.max(6, Math.min(28, Math.floor(maxTurns || 22)));
  const minTurns = Math.min(10, Math.max(6, Math.floor(cap * 0.6)));

  const metricsBlock = (report.keyMetrics || [])
    .slice(0, 6)
    .map(m => `- ${m.label}: ${m.value}${m.note ? ` (${m.note})` : ""}`)
    .join("\n");

  const prompt = [
    `You are an award-winning audio producer scripting a sharp, natural two-host podcast episode ("Host" and "Cohost") from a verified research white paper.`,
    "",
    `PODCAST STYLE: ${normalizedStyle.toUpperCase()} — ${PODCAST_STYLE_DIRECTIVES[normalizedStyle]}`,
    "",
    `TITLE: ${report.title}`,
    report.subtitle ? `SUBTITLE: ${report.subtitle}` : "",
    report.abstract ? `ABSTRACT:\n${report.abstract}` : "",
    metricsBlock ? `VERIFIED KEY FIGURES:\n${metricsBlock}` : "",
    "",
    "WHITE PAPER CONTENT:",
    (report.markdown || "").slice(0, 22_000),
    "",
    `Return ONLY valid JSON with this exact schema:`,
    `{
  "turns": [
    { "speaker": "Host", "text": "Spoken dialogue turn..." },
    { "speaker": "Cohost", "text": "Spoken response turn..." }
  ]
}`,
    "",
    "STRICT AUDIO PRODUCTION RULES:",
    `1. Produce between ${minTurns} and ${cap} alternating turns between "Host" and "Cohost".`,
    `2. COLD OPEN REQUIRED: Turn 1 MUST open immediately with the single sharpest verified statistic, surprising finding, or high-stakes tension from the paper. NEVER start with "Welcome to the podcast", "Hey everyone", "Today we're diving into", or generic filler!`,
    "3. STRICT FACTUAL GROUNDING: Every number, percentage, date, dollar amount, and benchmark MUST come directly from the white paper above. Never fabricate figures.",
    "4. PURE SPOKEN ENGLISH ONLY: Write crisp natural speech (2–4 concise sentences per turn, roughly 35–90 words). NEVER include markdown, URLs, bracket citations like [1], LaTeX formulas, tables, stage directions like [laughs] or (chuckles) or *pauses*, or speaker prefixes like 'Host:' inside `text`.",
    "5. End with a sharp, actionable takeaway exchange (no robotic sign-offs).",
  ].filter(Boolean).join("\n");

  for (const model of [WHITEPAPER_AUTHOR_MODEL, WHITEPAPER_FAST_MODEL]) {
    try {
      const res = await ai.models.generateContent({
        model,
        contents: prompt,
        config: {
          responseMimeType: "application/json",
          thinkingConfig: {
            thinkingLevel: model === WHITEPAPER_FAST_MODEL ? ThinkingLevel.LOW : ThinkingLevel.MEDIUM,
          },
          maxOutputTokens: 32_768,
        },
      });
      const rawText = (res.text || "").trim();
      if (!rawText) continue;
      const parsed = JSON.parse(cleanJsonString(rawText));
      const rawTurns: unknown[] = Array.isArray(parsed?.turns)
        ? parsed.turns
        : Array.isArray(parsed)
          ? parsed
          : [];

      const out: PodcastDialogueTurn[] = [];
      for (const item of rawTurns) {
        if (out.length >= cap) break;
        if (!item || typeof item !== "object") continue;
        const rec = item as Record<string, unknown>;
        const rawSpeaker = String(rec.speaker || "").trim().toLowerCase();
        const speaker: "Host" | "Cohost" =
          rawSpeaker.includes("cohost") || rawSpeaker.includes("co-host") || rawSpeaker === "b" || rawSpeaker === "2"
            ? "Cohost"
            : rawSpeaker.includes("host") || rawSpeaker === "a" || rawSpeaker === "1"
              ? "Host"
              : (out.length % 2 === 0 ? "Host" : "Cohost");
        const cleanText = sanitizePodcastTurnText(String(rec.text || ""), out.length === 0);
        if (cleanText.length >= 12) {
          out.push({ speaker, text: cleanText });
        }
      }

      if (out.length >= 4) {
        return out;
      }
    } catch (err: any) {
      console.warn(`[whitepaper-extras] Podcast script model ${model} failed:`, String(err?.message || err).slice(0, 180));
    }
  }

  return buildFallbackPodcastTurns(report, normalizedStyle, cap);
}

function computePodcastTurnPauseMs(turns: PodcastDialogueTurn[], idx: number): number {
  if (idx >= turns.length - 1) return 0;
  const current = turns[idx];
  const next = turns[idx + 1];
  if (!next) return 0;
  const isTopicShiftCue = /^(?:now\b|speaking of\b|shifting\b|moving on\b|turning to\b|another\b|let(?:'s| us) look at\b|before we wrap\b|on the other hand\b|on the flip side\b|so what does\b|that brings us\b)/i.test(
    next.text,
  );
  if (current.speaker === next.speaker || isTopicShiftCue || (idx + 1) % 4 === 0) {
    return 380; // Natural topic beat pause
  }
  return 160; // Crisp conversational speaker handoff
}

function splitLongSpokenBlock(text: string, maxChars = 1_350): string[] {
  const clean = text.trim();
  if (!clean) return [];
  if (clean.length <= maxChars) return [clean];

  const chunks: string[] = [];
  const paragraphs = clean.split(/\n{2,}/).map(p => p.trim()).filter(Boolean);
  let current = "";

  const pushSentenceSplit = (para: string) => {
    const sentences = para.split(/(?<=[.!?])\s+/).filter(Boolean);
    for (const s of sentences) {
      if (current && current.length + 1 + s.length > maxChars) {
        chunks.push(current.trim());
        current = s;
      } else if (!current && s.length > maxChars) {
        // Rare mega-sentence fallback
        for (let i = 0; i < s.length; i += maxChars) {
          chunks.push(s.slice(i, i + maxChars).trim());
        }
      } else {
        current = current ? `${current} ${s}` : s;
      }
    }
  };

  for (const para of paragraphs) {
    if (current && current.length + 2 + para.length > maxChars) {
      chunks.push(current.trim());
      current = "";
    }
    if (para.length > maxChars) {
      pushSentenceSplit(para);
    } else {
      current = current ? `${current}\n\n${para}` : para;
    }
  }
  if (current.trim()) chunks.push(current.trim());
  return chunks;
}

/**
 * Splits an entire WhitePaperReport into cleanly paced, zero-prompt-leak spoken chunks
 * covering Title, Subtitle, Executive Abstract, Key Figures, and EVERY section of the paper.
 */
export function buildFullWhitePaperNarrationChunks(
  report: Pick<WhitePaperReport, "title" | "subtitle" | "abstract" | "keyMetrics" | "markdown">,
  maxChunks = 24,
): NarrationChunk[] {
  const rawSections: Array<{ label: string; text: string; isMajorBoundary: boolean }> = [];

  // Intro & Executive Abstract
  const introParts: string[] = [];
  if (report.title?.trim()) introParts.push(`${report.title.trim()}.`);
  if (report.subtitle?.trim() && report.subtitle.trim().toLowerCase() !== report.title?.trim().toLowerCase()) {
    introParts.push(`${report.subtitle.trim()}.`);
  }
  if (report.abstract?.trim()) {
    introParts.push(`Executive Abstract.\n\n${report.abstract.trim()}`);
  }
  if (report.keyMetrics && report.keyMetrics.length > 0) {
    const kpiLines = report.keyMetrics.slice(0, 4).map(m =>
      `${m.label}: ${m.value}${m.note ? `, ${m.note}` : ""}.`,
    );
    introParts.push(`Key figures at a glance. ${kpiLines.join(" ")}`);
  }
  const introSpoken = prepareSpokenScript(scrubForSpokenAudio(introParts.join("\n\n")), 2_600);
  if (introSpoken) {
    rawSections.push({ label: "Introduction & Abstract", text: introSpoken, isMajorBoundary: true });
  }

  // Split Markdown body on top-level ## headings (ignoring fenced code blocks)
  const lines = (report.markdown || "").replace(/\r\n/g, "\n").split("\n");
  let currentHeading = "Main Report";
  let buf: string[] = [];
  let inFence = false;

  const flushSection = () => {
    const joined = buf.join("\n").trim();
    buf = [];
    if (!joined) return;
    // Apply strict TTS scrubbing before chunking so zero tables, URLs, LaTeX, citations, or anchors leak
    const cleaned = prepareSpokenScript(scrubForSpokenAudio(joined), 12_000);
    if (cleaned.length >= 16) {
      rawSections.push({ label: currentHeading, text: cleaned, isMajorBoundary: true });
    }
  };

  for (const line of lines) {
    const trim = line.trim();
    if (trim.startsWith("```")) {
      inFence = !inFence;
      continue;
    }
    if (!inFence && trim.startsWith("## ")) {
      flushSection();
      currentHeading = trim.replace(/^##\s+/, "").trim();
      buf.push(line);
    } else if (!inFence) {
      buf.push(line);
    }
  }
  flushSection();

  const out: NarrationChunk[] = [];
  for (const sec of rawSections) {
    const pieces = splitLongSpokenBlock(sec.text, 1_350);
    pieces.forEach((piece, idx) => {
      if (out.length >= maxChunks - 1) return;
      const isLastPiece = idx === pieces.length - 1;
      out.push({
        index: out.length,
        label: pieces.length > 1 ? `${sec.label} (${idx + 1}/${pieces.length})` : sec.label,
        text: piece,
        pauseAfterMs: isLastPiece && sec.isMajorBoundary ? 550 : 220,
      });
    });
  }

  if (out.length > 0) {
    out.push({
      index: out.length,
      label: "Closing",
      text: "End of white paper. Produced by Meeker Research.",
      pauseAfterMs: 0,
    });
  }
  return out;
}

/**
 * Stitches synthesized WAV chunks with clean silence pauses into a single continuous WAV,
 * then compresses to studio-grade faststart M4A (AAC-LC 64 kbps mono) via ffmpeg.
 */
export async function stitchAndEncodeAudio(
  wavChunks: Array<{ wav: Buffer; pauseAfterMs: number }>,
  titleSlug: string,
  format: AudioProductionFormat = "audiobook",
): Promise<{
  data: Buffer;
  mimeType: string;
  fileName: string;
  durationSeconds: number;
}> {
  let sampleRate = 24_000;
  let channels = 1;
  const pcmParts: Buffer[] = [];
  let totalPcmBytes = 0;

  for (const item of wavChunks) {
    const parsed = extractPcmFromWav(item.wav);
    sampleRate = parsed.sampleRate;
    channels = parsed.channels;
    pcmParts.push(parsed.pcm);
    totalPcmBytes += parsed.pcm.length;

    if (item.pauseAfterMs > 0) {
      const bytesPerSample = channels * 2; // 16-bit PCM
      const silentFrames = Math.round((sampleRate * item.pauseAfterMs) / 1000);
      const silence = Buffer.alloc(silentFrames * bytesPerSample, 0);
      pcmParts.push(silence);
      totalPcmBytes += silence.length;
    }
  }

  const masterPcm = Buffer.concat(pcmParts, totalPcmBytes);
  const masterWav = ensureWavBuffer(masterPcm, sampleRate, channels);
  const durationSeconds = Math.max(1, Math.round(masterPcm.length / (sampleRate * channels * 2)));

  return encodeAudioMaster(masterWav, `${titleSlug}-${format}`, sampleRate, durationSeconds);
}

async function encodeAudioMaster(masterWav: Buffer, stem: string, sampleRate: number, durationSeconds: number) {
  // Compress to portable M4A (AAC-LC 64kbps mono, +faststart) — ~6x smaller than WAV and plays everywhere on iOS!
  const tmpDir = await fs.mkdtemp(path.join(os.tmpdir(), "meeker-audio-"));
  try {
    const wavPath = path.join(tmpDir, "master.wav");
    const m4aPath = path.join(tmpDir, "master.m4a");
    await fs.writeFile(wavPath, masterWav);
    await execFileAsync(
      "ffmpeg",
      [
        "-y",
        "-threads", "2",
        "-i", wavPath,
        "-c:a", "aac",
        "-b:a", "64k",
        "-ac", "1",
        "-ar", String(sampleRate),
        "-movflags", "+faststart",
        m4aPath,
      ],
      { timeout: 120_000 },
    );
    const m4a = await fs.readFile(m4aPath);
    if (m4a.length > 512) {
      return {
        data: m4a,
        mimeType: "audio/mp4",
        fileName: `${stem}.m4a`,
        durationSeconds,
      };
    }
  } catch (err: any) {
    console.warn("[whitepaper-extras] ffmpeg M4A encode fallback to WAV:", err?.message || err);
  } finally {
    await fs.rm(tmpDir, { recursive: true, force: true }).catch(() => {});
  }

  return {
    data: masterWav,
    mimeType: "audio/wav",
    fileName: `${stem}.wav`,
    durationSeconds,
  };
}

export interface FallbackWhitePaperSeed {
  actionItemId?: string;
  query?: string;
  title: string;
  subtitle?: string;
  abstract?: string;
  keyMetrics?: Array<{ label: string; value: string; note?: string }>;
  markdown: string;
  sources?: Array<{ uri: string; title: string }>;
  style?: ReportStyle;
  wordCount?: number;
  estimatedReadMinutes?: number;
}

export async function hydrateFallbackWhitePaperReport(opts: {
  store: DataStore;
  userId: string;
  reportId: string;
  fallbackReport?: FallbackWhitePaperSeed;
  purpose: string;
  minMarkdownLength?: number;
}): Promise<WhitePaperReport | null> {
  const { store, userId, reportId, fallbackReport, purpose } = opts;
  const existing = await store.getWhitePaperReport(userId, reportId);
  if (existing || !fallbackReport || fallbackReport.markdown.trim().length < (opts.minMarkdownLength ?? 40)) {
    return existing;
  }
  const hydrated = await store.upsertWhitePaperReport(fallbackAudioReport(userId, reportId, fallbackReport));
  console.log(`[whitepaper] Hydrated report ${reportId} under user ${userId} for ${purpose}`);
  return hydrated;
}

function fallbackAudioReport(userId: string, reportId: string, fallbackReport: FallbackWhitePaperSeed): WhitePaperReport {
  const nowSeed = new Date().toISOString();
  const wc = fallbackReport.wordCount || fallbackReport.markdown.trim().split(/\s+/).length;
  return {
    id: reportId,
    userId,
    actionItemId: fallbackReport.actionItemId || reportId.replace(/^wp_/, ""),
    query: fallbackReport.query || fallbackReport.title,
    title: fallbackReport.title,
    subtitle: fallbackReport.subtitle,
    abstract: fallbackReport.abstract || "",
    keyMetrics: fallbackReport.keyMetrics,
    markdown: fallbackReport.markdown,
    sources: fallbackReport.sources || [],
    assets: [],
    style: normalizeReportStyle(fallbackReport.style),
    engine: "vertex-adk-multi-agent",
    status: "completed",
    stageLabel: "Complete",
    progressPercent: 100,
    wordCount: wc,
    estimatedReadMinutes: fallbackReport.estimatedReadMinutes || Math.max(1, Math.round(wc / 220)),
    createdAt: nowSeed,
    updatedAt: nowSeed,
  };
}

export async function startFullWhitePaperAudioJob(opts: {
  store: DataStore;
  userId: string;
  reportId: string;
  voiceName?: string;
  format?: AudioProductionFormat;
  podcastStyle?: PodcastStyle;
  cohostVoiceName?: string;
  immersive?: ImmersivePodcastSettings;
  force?: boolean;
  fallbackReport?: FallbackWhitePaperSeed;
}): Promise<WhitePaperReport> {
  const { store, userId, reportId, force, fallbackReport } = opts;
  const format = normalizeAudioProductionFormat(opts.format);
  const immersive = format === "immersive" ? ImmersiveSettingsSchema.parse(opts.immersive) : undefined;
  const report = await hydrateFallbackWhitePaperReport({
    store,
    userId,
    reportId,
    fallbackReport,
    purpose: "full audio rendering",
    minMarkdownLength: 1,
  });
  if (!report) throw new Error("White paper report not found");
  if (report.status !== "completed") {
    throw new Error("Wait until the white paper finishes generating before rendering full audio.");
  }

  const prefs = await store.getPreferences(userId);
  const podcastStyle = format === "audiobook" ? undefined : normalizePodcastStyle(opts.podcastStyle);
  const voiceName = immersive?.cast[0].voiceName ?? normalizeVoiceName(opts.voiceName || prefs.voiceName || DEFAULT_VOICE_NAME);
  const cohostVoiceName = immersive?.cast[1].voiceName ?? (format === "podcast"
    ? pickContrastingCohostVoice(voiceName, opts.cohostVoiceName)
    : undefined);
  const sourceHash = immersive ? immersiveSourceHash(report) : undefined;
  const existingFormat = normalizeAudioProductionFormat(report.fullAudioFormat);
  const samePodcastConfig = format === "audiobook"
    || (report.fullAudioPodcastStyle === podcastStyle && report.fullAudioCohostVoiceName === cohostVoiceName
      && (!immersive || (isDeepStrictEqual(report.fullAudioImmersive, immersive) && report.fullAudioSourceHash === sourceHash)));

  // Reuse a completed recording only when the production settings still match.
  if (
    !force
    && report.fullAudioStatus === "completed"
    && report.fullAudioAssetId
    && existingFormat === format
    && report.fullAudioVoiceName === voiceName
    && samePodcastConfig
  ) {
    const existingAsset = await store.openWhitePaperAssetStream(userId, reportId, report.fullAudioAssetId).catch(() => null);
    if (existingAsset && existingAsset.byteSize > 0) return report;
  }

  const jobKey = `${userId}::${reportId}::audio`;
  const signature = JSON.stringify([format, podcastStyle, voiceName, cohostVoiceName, immersive, sourceHash]);
  const active = activeAudioJobs.get(jobKey);
  if (!force && active && active.signature === signature) {
    return report;
  }

  const now = new Date().toISOString();
  const runId = crypto.randomBytes(6).toString("hex");
  const initialStage = immersive ? "Planning immersive podcast and score..." : format === "podcast"
    ? `Scripting two-host ${podcastStyle} podcast (${voiceName} & ${cohostVoiceName})...`
    : `Preparing full-paper narration (${voiceName})...`;
  const queued = (await store.updateWhitePaperReport(userId, reportId, cur => ({
    ...cur,
    fullAudioStatus: "queued",
    fullAudioProgress: 4,
    fullAudioStage: initialStage,
    fullAudioRunId: runId,
    fullAudioImmersive: immersive,
    fullAudioSourceHash: sourceHash,
    fullAudioVoiceName: voiceName,
    fullAudioFormat: format,
    fullAudioPodcastStyle: podcastStyle,
    fullAudioCohostVoiceName: cohostVoiceName,
    fullAudioError: undefined,
    updatedAt: now,
  }))) || report;

  emitUserSyncEvent(userId, { type: "report_update", report: queued });

  if (queued.actionItemId) {
    const linked = await store.getActionItem(userId, queued.actionItemId).catch(() => null);
    if (linked && linked.status !== "dismissed" && linked.status !== "undone") {
      const updated = await store.updateActionItem(userId, queued.actionItemId, {
        fullAudioStatus: "queued",
        fullAudioProgress: 4,
        fullAudioFormat: format,
      }).catch(() => null);
      if (updated) emitUserSyncEvent(userId, { type: "action_upsert", item: updated });
    }
  }

  // Register the replacement before its first checkpoint checks for a newer run.
  const promise = Promise.resolve().then(() => runFullAudioPipeline({
    store,
    userId,
    report: queued,
    voiceName,
    format,
    podcastStyle,
    cohostVoiceName,
    jobKey,
    runId,
  }))
    .catch(err => console.error("[whitepaper-extras] Uncaught audio pipeline error:", err))
    .finally(() => {
      const cur = activeAudioJobs.get(jobKey);
      if (cur?.runId === runId) activeAudioJobs.delete(jobKey);
    });
  activeAudioJobs.set(jobKey, { promise, signature, runId });

  return queued;
}

export const startFullWhitePaperAudio = startFullWhitePaperAudioJob;

async function synthesizeChunkWithRetry(text: string, voiceName: string, delivery?: string): Promise<Buffer> {
  try {
    const res = await synthesizeSpeechWav({ text, voiceName, style: "research", delivery });
    return res.wav;
  } catch (err) {
    await new Promise(r => setTimeout(r, 900));
    const retry = await synthesizeSpeechWav({ text, voiceName, style: "research", delivery });
    return retry.wav;
  }
}

async function recordImmersivePodcast(
  report: WhitePaperReport,
  style: PodcastStyle,
  settings: ImmersivePodcastSettings,
  preview: boolean,
  progress: (sent: number, total: number) => Promise<boolean>,
): Promise<{ mix: ImmersiveMix; segmentMeta: AudioTimelineSegmentInput[] } | undefined> {
  const { turns, mood } = await planImmersivePodcast(report, style, settings, preview);
  const segments: ImmersiveMix["segments"] = [];
  const segmentMeta: AudioTimelineSegmentInput[] = [];
  const pause = { relaxed: 270, natural: 170, brisk: 110 }[settings.pace];
  let elapsed = 0;
  // Only record the opening exchange for a sample. If it runs short, record
  // at most two additional replies. Full shows use the identical opening.
  const total = preview ? Math.min(6, turns.length) : turns.length;
  for (let start = 0; start < total; start += 4) {
    if (!(await progress(start, total))) return;
    const batch = turns.slice(start, Math.min(start + 4, total));
    const recorded = await Promise.all(batch.map(async (turn, offset) => {
      const index = turn.speaker === "Host" ? 0 : turn.speaker === "Cohost" ? 1 : 2;
      const text = sanitizePodcastTurnText(turn.text, start + offset === 0)
        .replace(/\[[^\]\n]*\]|<[^>\n]*>/g, " ").trim();
      if (!text) throw new Error("The podcast contained an empty turn. Please try again.");
      const speakerVoiceName = settings.cast[index].voiceName;
      const wav = await synthesizeChunkWithRetry(text, speakerVoiceName, speakerDirection(settings, index));
      const last = start + offset === turns.length - 1;
      const transition = !last && turn.transition;
      const pauseAfterMs = last ? 0 : transition ? 520 : pause;
      return {
        segment: { wav, transition, pauseAfterMs },
        meta: {
          speaker: turn.speaker,
          voiceName: speakerVoiceName,
          text,
          transition,
          wav,
          pauseAfterMs,
        } satisfies AudioTimelineSegmentInput,
      };
    }));
    for (const r of recorded) {
      segments.push(r.segment);
      segmentMeta.push(r.meta);
    }
    if (preview) {
      for (const { segment: { wav, pauseAfterMs } } of recorded) {
        const { pcm, sampleRate, channels } = extractPcmFromWav(wav);
        elapsed += pcm.length / (2 * channels * sampleRate) + pauseAfterMs / 1000;
      }
      if (elapsed >= 27) break;
    }
  }
  const { music, effects } = settings;
  return {
    mix: { segments, options: { music, effects, preview, mood, seed: report.id } },
    segmentMeta,
  };
}

async function encodeImmersive(mix: ImmersiveMix, stem: string) {
  const wav = mixImmersiveAudio(mix.segments, mix.options);
  const { pcm, sampleRate, channels } = extractPcmFromWav(wav);
  return encodeAudioMaster(wav, stem, sampleRate, Math.round(pcm.length / (sampleRate * channels * 2)));
}

export async function previewImmersivePodcast(opts: {
  store: DataStore;
  userId: string;
  reportId: string;
  fallbackReport?: FallbackWhitePaperSeed;
  immersive: ImmersivePodcastSettings;
  podcastStyle?: PodcastStyle;
  signal: AbortSignal;
}) {
  const { store, userId, reportId, fallbackReport, signal } = opts;
  // A preview must not hydrate the store or mutate an existing render.
  const report = await store.getWhitePaperReport(userId, reportId)
    ?? (fallbackReport && fallbackReport.markdown.trim().length > 0
      ? fallbackAudioReport(userId, reportId, fallbackReport) : null);
  if (!report) throw new Error("Project not found.");
  if (report.status !== "completed") throw new Error("Wait until the project is ready to preview.");
  signal.throwIfAborted();
  const recorded = await recordImmersivePodcast(report, normalizePodcastStyle(opts.podcastStyle), opts.immersive, true,
    async () => !signal.aborted);
  if (!recorded) throw new Error("Preview cancelled.");
  return STUDIO_RENDER_SEMAPHORE.withPermit(async () => {
    signal.throwIfAborted();
    return encodeImmersive(recorded.mix, "immersive-preview");
  });
}

export async function commitCompletedAudioVariant(opts: {
  store: DataStore;
  userId: string;
  reportId: string;
  runId: string;
  newVariant: AudioVariant;
  readyLabel: string;
  voiceName: string;
  format: AudioProductionFormat;
  podcastStyle?: PodcastStyle;
  cohostVoiceName?: string;
  isSuperseded?: () => boolean;
  onBeforeCommit?: () => void;
  maxVariants?: number;
}): Promise<WhitePaperReport | null> {
  const {
    store,
    userId,
    reportId,
    runId,
    newVariant,
    readyLabel,
    voiceName,
    format,
    podcastStyle,
    cohostVoiceName,
    onBeforeCommit,
    maxVariants = MAX_AUDIO_VARIANTS,
  } = opts;
  const isSuperseded = opts.isSuperseded ?? (() => false);

  if (isSuperseded()) return null;
  onBeforeCommit?.();

  let nextVariants: AudioVariant[] = [];
  let evictedAssetIds: string[] = [];

  const saved = await store.updateWhitePaperReport(userId, reportId, latest => {
    nextVariants = [];
    evictedAssetIds = [];
    if (latest.fullAudioRunId !== runId || isSuperseded()) return null;
    const built = buildNextAudioVariants(latest, newVariant, maxVariants);
    nextVariants = built.variants;
    evictedAssetIds = built.evictedAssetIds;
    return {
      ...latest,
      fullAudioAssetId: newVariant.assetId,
      fullAudioFileName: newVariant.fileName,
      fullAudioMimeType: newVariant.mimeType,
      fullAudioDurationSeconds: newVariant.durationSeconds,
      fullAudioByteSize: newVariant.byteSize,
      fullAudioStatus: "completed",
      fullAudioStage: readyLabel,
      fullAudioProgress: 100,
      fullAudioVoiceName: voiceName,
      fullAudioFormat: format,
      fullAudioPodcastStyle: podcastStyle,
      fullAudioCohostVoiceName: cohostVoiceName,
      fullAudioError: undefined,
      audioVariants: nextVariants,
      audioActiveVariantId: newVariant.id,
      updatedAt: new Date().toISOString(),
    };
  });
  if (!saved) return null;

  const retainedAssetIds = new Set<string>();
  if (saved.fullAudioAssetId) retainedAssetIds.add(saved.fullAudioAssetId);
  for (const variant of saved.audioVariants || []) {
    if (variant.assetId) retainedAssetIds.add(variant.assetId);
    if (variant.transcriptAssetId) retainedAssetIds.add(variant.transcriptAssetId);
  }
  const safeEvictedAssetIds = [...new Set(evictedAssetIds)].filter(
    aid => Boolean(aid) && !retainedAssetIds.has(aid),
  );
  if (safeEvictedAssetIds.length > 0) {
    await Promise.all(
      safeEvictedAssetIds.map(aid =>
        store.deleteWhitePaperAssetBlob(userId, saved.id, aid).catch(() => {}),
      ),
    );
  }

  emitUserSyncEvent(userId, { type: "report_update", report: saved });

  const committedVariantCount = Array.isArray(saved.audioVariants)
    ? saved.audioVariants.length
    : nextVariants.length;
  if (saved.actionItemId) {
    const linked = await store.getActionItem(userId, saved.actionItemId).catch(() => null);
    if (linked && linked.status !== "dismissed" && linked.status !== "undone") {
      const updated = await store.updateActionItem(userId, saved.actionItemId, {
        fullAudioStatus: "completed",
        fullAudioProgress: 100,
        fullAudioFormat: format,
        fullAudioDurationSeconds: newVariant.durationSeconds,
        audioVariantCount: committedVariantCount,
      }).catch(() => null);
      if (updated) emitUserSyncEvent(userId, { type: "action_upsert", item: updated });
    }
  }

  return saved;
}

async function runFullAudioPipeline(opts: {
  store: DataStore;
  userId: string;
  report: WhitePaperReport;
  voiceName: string;
  format: AudioProductionFormat;
  podcastStyle?: PodcastStyle;
  cohostVoiceName?: string;
  jobKey: string;
  runId: string;
}): Promise<void> {
  const { store, userId, voiceName, format, podcastStyle, cohostVoiceName, jobKey, runId } = opts;
  const immersive = opts.report.fullAudioImmersive;
  let current = { ...opts.report };
  const reg = registerStudioJob({
    kind: "audio",
    userId,
    reportId: current.id,
    actionItemId: current.actionItemId || undefined,
    label: immersive ? "Immersive Podcast" : format === "podcast"
      ? `Two-host ${podcastStyle || "conversational"} podcast`
      : `Full-paper audiobook (${voiceName})`,
  });

  const isSuperseded = () => {
    const active = activeAudioJobs.get(jobKey);
    return active?.runId !== runId;
  };

  const checkpoint = async (
    status: WhitePaperAudioStatus,
    stage: string,
    progress: number,
    extra: Partial<WhitePaperReport> = {},
  ) => {
    if (isSuperseded()) return false;
    reg.touch();
    const saved = await store.updateWhitePaperReport(userId, current.id, latest => {
      if (latest.fullAudioRunId !== runId || isSuperseded()) return null;
      return {
        ...latest,
        ...extra,
        fullAudioStatus: status,
        fullAudioStage: stage,
        fullAudioProgress: progress,
        fullAudioVoiceName: voiceName,
        fullAudioFormat: format,
        fullAudioPodcastStyle: podcastStyle,
        fullAudioCohostVoiceName: cohostVoiceName,
        updatedAt: new Date().toISOString(),
      };
    });
    if (!saved) return false;
    current = saved;
    emitUserSyncEvent(userId, { type: "report_update", report: current });
    if (current.actionItemId) {
      const linked = await store.getActionItem(userId, current.actionItemId).catch(() => null);
      if (linked && linked.status !== "dismissed" && linked.status !== "undone") {
        const updated = await store.updateActionItem(userId, current.actionItemId, {
          fullAudioStatus: status,
          fullAudioProgress: progress,
          fullAudioFormat: format,
          ...(extra.fullAudioDurationSeconds !== undefined
            ? { fullAudioDurationSeconds: extra.fullAudioDurationSeconds }
            : {}),
        }).catch(() => null);
        if (updated) emitUserSyncEvent(userId, { type: "action_upsert", item: updated });
      }
    }
    return true;
  };

  try {
    let wavByIndex: Array<{ wav: Buffer; pauseAfterMs: number }> = [];
    let timelineSegments: AudioTimelineSegmentInput[] = [];
    let segmentCount = 0;
    let immersiveMix: ImmersiveMix | undefined;

    if (immersive) {
      if (!(await checkpoint("synthesizing", "Writing dialogue and planning the score...", 8))) return;
      const rec = await recordImmersivePodcast(current, normalizePodcastStyle(podcastStyle), immersive, false,
        (sent, total) => checkpoint("synthesizing", `Recording cast · ${sent} of ${total} turns complete`, 16 + Math.round(68 * sent / total)));
      if (!rec) return;
      immersiveMix = rec.mix;
      timelineSegments = rec.segmentMeta;
      segmentCount = immersiveMix.segments.length;
    } else if (format === "podcast") {
      const style = podcastStyle || "conversational";
      const cohost = cohostVoiceName || pickContrastingCohostVoice(voiceName);

      if (!(await checkpoint("synthesizing", `Writing two-host ${style} podcast script...`, 8))) return;
      const ai = createGenAIClient();
      const turns = await generateTwoHostPodcastTurns(ai, current, style, 22);
      if (turns.length === 0) {
        throw new Error("White paper contains no dialogue-ready text for podcast synthesis.");
      }
      segmentCount = turns.length;

      if (!(await checkpoint("synthesizing", `Recording ${turns.length} dialogue turns (${voiceName} & ${cohost})...`, 16))) {
        return;
      }

      wavByIndex = new Array<{ wav: Buffer; pauseAfterMs: number }>(turns.length);
      timelineSegments = new Array<AudioTimelineSegmentInput>(turns.length);
      const concurrency = 4;
      let completed = 0;

      for (let start = 0; start < turns.length; start += concurrency) {
        const batch = turns.slice(start, start + concurrency);
        await Promise.all(
          batch.map(async (turn, offset) => {
            const idx = start + offset;
            const speakerVoice = turn.speaker === "Cohost" ? cohost : voiceName;
            const wav = await synthesizeChunkWithRetry(turn.text, speakerVoice);
            const pauseAfterMs = computePodcastTurnPauseMs(turns, idx);
            wavByIndex[idx] = { wav, pauseAfterMs };
            timelineSegments[idx] = {
              speaker: turn.speaker,
              voiceName: speakerVoice,
              text: turn.text,
              wav,
              pauseAfterMs,
            };
            completed++;
          }),
        );
        const pct = 16 + Math.round((completed / turns.length) * 68);
        const lastSpeaker = batch[batch.length - 1]?.speaker || "Host";
        if (!(await checkpoint("synthesizing", `Recorded ${completed}/${turns.length} turns (${lastSpeaker})`, pct))) {
          return;
        }
      }
    } else {
      const chunks = buildFullWhitePaperNarrationChunks(current);
      if (chunks.length === 0) {
        throw new Error("White paper contains no narratable text.");
      }
      segmentCount = chunks.length;

      if (!(await checkpoint("synthesizing", `Narrating ${chunks.length} chapters with ${voiceName}...`, 8))) return;

      wavByIndex = new Array<{ wav: Buffer; pauseAfterMs: number }>(chunks.length);
      timelineSegments = new Array<AudioTimelineSegmentInput>(chunks.length);
      const concurrency = 4;
      let completed = 0;

      for (let start = 0; start < chunks.length; start += concurrency) {
        const batch = chunks.slice(start, start + concurrency);
        await Promise.all(
          batch.map(async chunk => {
            const wav = await synthesizeChunkWithRetry(chunk.text, voiceName);
            wavByIndex[chunk.index] = { wav, pauseAfterMs: chunk.pauseAfterMs };
            timelineSegments[chunk.index] = {
              speaker: "Narrator",
              voiceName,
              text: chunk.text,
              label: chunk.label,
              wav,
              pauseAfterMs: chunk.pauseAfterMs,
            };
            completed++;
          }),
        );
        const pct = 8 + Math.round((completed / chunks.length) * 76);
        const lastLabel = batch[batch.length - 1]?.label || `Part ${completed}`;
        if (!(await checkpoint("synthesizing", `Narrated ${completed}/${chunks.length}: ${lastLabel.slice(0, 42)}`, pct))) {
          return;
        }
      }
    }

    const scoredImmersive = Boolean(immersiveMix && (immersiveMix.options.music !== "off" || immersiveMix.options.effects));
    const { turns: transcriptTurns, chapters: audioChapters } = buildAudioTimelineFromSegments({
      segments: timelineSegments,
      format,
      initialOffsetMs: scoredImmersive ? 900 : 0,
      chapterPauseMinMs: immersiveMix?.options.effects ? 720 : 0,
    });

    const renderStats = STUDIO_RENDER_SEMAPHORE.stats();
    if (renderStats.active >= renderStats.maxConcurrent) {
      if (!(await checkpoint("encoding", "Waiting for render slot...", 86))) return;
    }

    const encoded = await STUDIO_RENDER_SEMAPHORE.withPermit(async () => {
      reg.touch();
      const encodingMsg = immersive ? "Mixing cast and soundtrack..." : format === "podcast"
        ? "Mixing two-host podcast & encoding M4A..."
        : "Stitching seamless audio & encoding M4A...";
      if (!(await checkpoint("encoding", encodingMsg, 88))) return null;

      const slug = slugifyTitle(current.title);
      if (immersiveMix) {
        return encodeImmersive(immersiveMix, `${slug}-immersive-${runId}`);
      }
      return stitchAndEncodeAudio(wavByIndex, slug, format);
    });
    if (!encoded || isSuperseded()) return;

    const savingMsg = format !== "audiobook"
      ? "Saving podcast episode to cloud library..."
      : "Saving audiobook to cloud library...";
    if (!(await checkpoint("encoding", savingMsg, 95))) return;

    const variantId = `aud_${crypto.randomBytes(4).toString("hex")}`;
    const audioAssetId = `audio-${variantId}`;
    const transcriptAssetId = `audio-meta-${variantId}`;
    const completedAt = new Date().toISOString();
    const variantTitle = buildAudioVariantTitle(current.title, format, podcastStyle);

    const transcriptPayload: AudioTranscriptPayload = {
      variantId,
      format,
      title: variantTitle,
      durationSeconds: encoded.durationSeconds,
      chapters: audioChapters,
      turns: transcriptTurns,
      createdAt: completedAt,
    };

    console.log(
      `[whitepaper-extras] Saving full ${format} (${variantId}) for ${current.id}: ${(encoded.data.length / 1024 / 1024).toFixed(2)} MB (${encoded.mimeType}, ${encoded.durationSeconds}s, ${audioChapters.length} ch, ${transcriptTurns.length} turns)`,
    );
    await Promise.all([
      store.saveWhitePaperAssetBlob(userId, current.id, {
        assetId: audioAssetId,
        fileName: encoded.fileName,
        mimeType: encoded.mimeType,
        data: encoded.data,
      }),
      store.saveWhitePaperAssetBlob(userId, current.id, {
        assetId: transcriptAssetId,
        fileName: `${variantId}-transcript.json`,
        mimeType: "application/json",
        data: Buffer.from(JSON.stringify(transcriptPayload), "utf8"),
      }),
    ]);

    const newVariant: AudioVariant = {
      id: variantId,
      title: variantTitle,
      format,
      ...(podcastStyle ? { podcastStyle } : {}),
      voiceName,
      ...(cohostVoiceName ? { cohostVoiceName } : {}),
      ...(immersive ? { immersive } : {}),
      assetId: audioAssetId,
      transcriptAssetId,
      fileName: encoded.fileName,
      mimeType: encoded.mimeType,
      durationSeconds: encoded.durationSeconds,
      byteSize: encoded.data.length,
      chapterCount: audioChapters.length,
      turnCount: transcriptTurns.length,
      chapters: audioChapters,
      createdAt: completedAt,
      updatedAt: completedAt,
    };

    const mins = Math.floor(encoded.durationSeconds / 60);
    const secs = String(encoded.durationSeconds % 60).padStart(2, "0");
    const readyLabel = immersive ? `Immersive Podcast ready · ${mins}:${secs}` : format === "podcast"
      ? `Two-host podcast ready · ${mins}:${secs}`
      : `Full audio ready · ${mins}:${secs}`;

    const saved = await commitCompletedAudioVariant({
      store,
      userId,
      reportId: current.id,
      runId,
      newVariant,
      readyLabel,
      voiceName,
      format,
      podcastStyle,
      cohostVoiceName,
      isSuperseded,
      onBeforeCommit: () => reg.touch(),
    });
    if (!saved) return;
    current = saved;

    console.log(
      `[whitepaper-extras] Completed full ${format} for ${current.id}: ${segmentCount} segments, ${mins}:${secs}, ${(encoded.data.length / 1024 / 1024).toFixed(2)} MB (${encoded.mimeType})`,
    );
    notifyUserJobCompletePush(store, userId, {
      title: immersive ? "Immersive Podcast Ready" : format === "podcast" ? "Two-Host Podcast Ready" : "White Paper Audiobook Ready",
      body: format === "podcast"
        ? `${current.title} (${mins}:${secs}, ${voiceName} & ${cohostVoiceName}) is ready to listen or download.`
        : `${current.title} (${mins}:${secs}) is ready to listen or download.`,
      deepLink: `meeker://research?id=${encodeURIComponent(current.actionItemId || current.id)}`,
      threadId: "meeker-audio",
    }).catch(() => {});
  } catch (err: any) {
    const msg = String(err?.message || err).slice(0, 280);
    console.error(`[whitepaper-extras] Full ${format} failed for ${current.id}:`, msg);
    await checkpoint("failed", format !== "audiobook" ? "Podcast production failed" : "Audio narration failed", 0, {
      fullAudioError: msg,
    });
  } finally {
    reg.finish();
  }
}

if (import.meta.url && process.argv[1] && process.argv[1] === fileURLToPath(import.meta.url)) {
  // 1. Strict TTS scrubbing verification
  const dirtySpoken = [
    "## Performance Benchmarks",
    "Read the [full report](https://example.com/report) or visit https://docs.example.org/spec [1][2, 3].",
    "{{FIGURE:fig-1}}",
    "Throughput scaled by $\\frac{8}{2} \\times 100$ and $2 \\times 10^3$ while cost fell from $10 million to $25 million capex [4].",
    "Formula: $$E = m \\times c^2$$ and bare \\times check.",
    "Combustion: $\\ce{2 H2(g) + O2(g) -> 2 H2O(l)}$ at \\SI{298}{K} releases \\qty{25.0}{g/mol} and \\si{kJ/mol} with \\ce{^{14}_{6}C} and \\ce{CuSO4*5H2O}.",
    "[laughs] That surprised analysts (chuckles) *pauses* across the industry.",
    "| Model | Score | Latency |",
    "| --- | ---: | ---: |",
    "| Alpha | 91% | 120ms |",
    "Inline pipe A | B stays clean.",
  ].join("\n");

  const scrubbed = scrubForSpokenAudio(dirtySpoken);
  assert.ok(!scrubbed.includes("https://"), "must strip raw URLs");
  assert.ok(!scrubbed.includes("[1]"), "must strip inline numeric citations");
  assert.ok(!scrubbed.includes("[2, 3]"), "must strip multi-number citations");
  assert.ok(!scrubbed.includes("{{FIGURE:fig-1}}"), "must strip figure anchors");
  assert.ok(!scrubbed.includes("\\frac"), "must convert LaTeX frac");
  assert.ok(!scrubbed.includes("\\times"), "must convert LaTeX times");
  assert.ok(!scrubbed.includes("\\ce{"), "must expand mhchem \\ce{} before math stripping");
  assert.ok(!scrubbed.includes("\\qty{"), "must expand siunitx \\qty{} before math stripping");
  assert.ok(!scrubbed.includes("\\SI{"), "must expand siunitx \\SI{} before math stripping");
  assert.ok(!scrubbed.includes("\\si{"), "must expand siunitx \\si{} before math stripping");
  assert.ok(!scrubbed.includes("$$"), "must strip display math delimiters");
  assert.ok(!scrubbed.includes("|"), "must strip markdown tables and pipes");
  assert.ok(!scrubbed.toLowerCase().includes("[laughs]"), "must strip bracket stage directions");
  assert.ok(!scrubbed.toLowerCase().includes("(chuckles)"), "must strip paren stage directions");
  assert.ok(!scrubbed.toLowerCase().includes("*pauses*"), "must strip asterisk stage directions");
  assert.ok(scrubbed.includes("8 over 2 times 100"), "expected spoken LaTeX conversion");
  assert.ok(scrubbed.includes("2 times 10 cubed"), "expected digit-prefixed LaTeX math conversion");
  assert.ok(scrubbed.includes("2 H 2 gas plus O 2 gas yields 2 H 2 O liquid"), "expected spoken chemistry reaction");
  assert.ok(scrubbed.includes("298 kelvin"), "expected spoken SI kelvin");
  assert.ok(scrubbed.includes("25.0 grams per mole"), "expected spoken qty unit");
  assert.ok(scrubbed.includes("kilojoules per mole"), "expected spoken si unit");
  assert.ok(scrubbed.includes("carbon 14"), "expected spoken nuclear isotope");
  assert.ok(scrubbed.includes("C u S O 4 dot 5 H 2 O"), "expected spoken hydrate");
  assert.ok(scrubbed.includes("$10 million to $25 million"), "must preserve natural currency");
  assert.ok(scrubbed.includes("Performance Benchmarks."), "must preserve markdown headings across newlines with bare LaTeX");
  assert.ok(scrubbed.includes("full report"), "must preserve markdown link labels");

  // 2. Audio format, podcast style & contrasting cohost voice helpers
  assert.equal(normalizeAudioProductionFormat(undefined), "audiobook");
  assert.equal(normalizeAudioProductionFormat("audiobook"), "audiobook");
  assert.equal(normalizeAudioProductionFormat("podcast"), "podcast");
  assert.equal(normalizeAudioProductionFormat("TWO-HOST"), "podcast");
  assert.equal(normalizeAudioProductionFormat("dialogue"), "podcast");

  assert.equal(normalizePodcastStyle(undefined), "conversational");
  assert.equal(normalizePodcastStyle("educational"), "educational");
  assert.equal(normalizePodcastStyle("interview"), "interview");
  assert.equal(normalizePodcastStyle("storytelling"), "storytelling");
  assert.equal(normalizePodcastStyle("debate"), "debate");
  assert.equal(normalizePodcastStyle("newscast"), "newscast");
  assert.equal(normalizePodcastStyle("unknown-mode"), "conversational");

  const cohostForAoede = pickContrastingCohostVoice("Aoede");
  assert.notEqual(cohostForAoede.toLowerCase(), "aoede");
  assert.equal(cohostForAoede, "Puck");
  const cohostForCharon = pickContrastingCohostVoice("Charon");
  assert.equal(cohostForCharon, "Aoede");
  const cohostForFenrir = pickContrastingCohostVoice("Fenrir");
  assert.equal(cohostForFenrir, "Kore");
  // Explicit distinct cohost respected; duplicate cohost overridden
  assert.equal(pickContrastingCohostVoice("Aoede", "Charon"), "Charon");
  assert.notEqual(pickContrastingCohostVoice("Aoede", "Aoede").toLowerCase(), "aoede");

  // 3. Fallback two-host podcast turn builder
  const sampleReport = {
    title: "Autonomous SDLC 2026",
    subtitle: "Enterprise Agent Architecture",
    abstract: "AI agents now automate end-to-end software delivery across CI/CD pipelines.",
    keyMetrics: [{ label: "SWE-bench", value: "91%", note: "late-2026 frontier" }],
    markdown: [
      "## 1. Executive Context",
      "Organizations are shifting from chat assistants to autonomous loops [1][2]. Verification gates cut regression rates by 42%.",
      "![Figure 1: Trend](assets/fig-1.svg)",
      "*Figure 1: Adoption curve.*",
      "## 2. Architecture",
      "Multi-agent workflows split planning, coding, and verification cleanly. Teams deploy isolated sandboxes for deterministic builds.",
    ].join("\n\n"),
  };

  const fallbackTurns = buildFallbackPodcastTurns(sampleReport, "debate", 12);
  assert.ok(fallbackTurns.length >= 4 && fallbackTurns.length <= 12);
  assert.equal(fallbackTurns[0].speaker, "Host");
  assert.equal(fallbackTurns[1].speaker, "Cohost");
  assert.ok(fallbackTurns[0].text.includes("91%"), "cold open should lead with sharpest verified stat");
  assert.ok(!fallbackTurns[0].text.toLowerCase().includes("welcome to the podcast"));
  assert.ok(!fallbackTurns.some(t => t.text.includes("[1]") || t.text.includes("assets/fig-1.svg")));
  assert.equal(computePodcastTurnPauseMs(fallbackTurns, fallbackTurns.length - 1), 0);
  assert.ok([160, 380].includes(computePodcastTurnPauseMs(fallbackTurns, 0)));

  // 4. Full-paper audiobook chunking
  const chunks = buildFullWhitePaperNarrationChunks(sampleReport);
  assert.ok(chunks.length >= 4);
  assert.ok(chunks[0].text.includes("Autonomous SDLC 2026"));
  assert.ok(!chunks.some(c => c.text.includes("assets/fig-1.svg") || c.text.includes("[1]")));
  assert.equal(chunks[chunks.length - 1].label, "Closing");

  // 5. Multi-variant Google Docs legacy migration & 12-variant cap
  const migrated = buildNextGoogleDocVariants(
    {
      title: "Autonomous SDLC 2026",
      style: "consulting",
      googleDocId: "doc_orig_1",
      googleDocUrl: "https://docs.google.com/document/d/doc_orig_1/edit",
      googleDriveFolderUrl: "https://drive.google.com/drive/folders/folder_1",
      exportedToDriveAt: "2026-12-10T00:00:00Z",
      updatedAt: "2026-12-10T00:00:00Z",
    },
    {
      docId: "doc_vesper_2",
      docUrl: "https://docs.google.com/document/d/doc_vesper_2/edit",
      folderUrl: "https://drive.google.com/drive/folders/folder_1",
      title: "Autonomous SDLC 2026 (Vesper)",
      style: "editorial",
      visualThemeId: "vesper_luxe",
      visualThemeName: "Vesper Plum & Gold",
      createdAt: "2026-12-15T00:00:00Z",
    },
  );
  assert.equal(migrated.length, 2);
  assert.equal(migrated[0].id, "gdoc_legacy");
  assert.equal(migrated[0].docId, "doc_orig_1");
  assert.equal(migrated[0].visualThemeId, "executive_summary");
  assert.equal(migrated[0].visualThemeName, "Executive Summary");
  assert.ok(migrated[1].id.startsWith("gdoc_") && migrated[1].id.length === 13);
  assert.equal(migrated[1].visualThemeId, "vesper_luxe");

  // Cap at 12 newest variants
  let rolling: GoogleDocVariant[] = migrated;
  for (let idx = 3; idx <= 15; idx++) {
    rolling = buildNextGoogleDocVariants(
      {
        title: "Autonomous SDLC 2026",
        style: "consulting",
        googleDocId: `doc_${idx - 1}`,
        googleDocUrl: `https://docs.google.com/document/d/doc_${idx - 1}/edit`,
        googleDocVariants: rolling,
        updatedAt: "2026-12-15T00:00:00Z",
      },
      {
        docId: `doc_${idx}`,
        docUrl: `https://docs.google.com/document/d/doc_${idx}/edit`,
        title: `Autonomous SDLC 2026 (Variant ${idx})`,
        style: "technical",
        visualThemeId: "vintage_blueprint",
        visualThemeName: "Vintage Blueprint",
        createdAt: `2026-12-15T00:${String(idx).padStart(2, "0")}:00Z`,
      },
    );
  }
  assert.equal(rolling.length, 12, "googleDocVariants must be capped at 12 newest");
  assert.equal(rolling[0].docId, "doc_4");
  assert.equal(rolling[11].docId, "doc_15");

  // 6. Verify WAV PCM extraction + stitching round-trip cleanly (audiobook & podcast filenames)
  const sampleWav1 = ensureWavBuffer(Buffer.alloc(24_000 * 2, 1), 24_000, 1); // 1 second
  const sampleWav2 = ensureWavBuffer(Buffer.alloc(24_000 * 2, 2), 24_000, 1); // 1 second
  const extracted = extractPcmFromWav(sampleWav1);
  assert.equal(extracted.pcm.length, 48_000);
  assert.equal(extracted.sampleRate, 24_000);

  (async () => {
    const stitched = await stitchAndEncodeAudio(
      [
        { wav: sampleWav1, pauseAfterMs: 500 },
        { wav: sampleWav2, pauseAfterMs: 0 },
      ],
      "test-paper",
      "podcast",
    );
    assert.ok(stitched.data.length > 500);
    assert.ok(stitched.fileName.includes("-podcast."));
    assert.ok(stitched.durationSeconds >= 2 && stitched.durationSeconds <= 3);

    // 7. PERF-1: Audio cache-hit probe must use openWhitePaperAssetStream without reading blob bytes
    const { InMemoryStore } = await import("./firebase");
    const audioStore = new InMemoryStore();
    const audioUid = "u_audio_probe";
    const audioRid = "wp_audio_probe";
    await audioStore.upsertWhitePaperReport({
      id: audioRid,
      userId: audioUid,
      actionItemId: "act_audio_probe",
      query: "Audio cache test",
      title: "Audio Cache Test",
      abstract: "Abstract",
      markdown: "## Section\nBody text.",
      sources: [],
      assets: [],
      style: "editorial",
      engine: "test",
      status: "completed",
      stageLabel: "Complete",
      progressPercent: 100,
      wordCount: 20,
      estimatedReadMinutes: 1,
      fullAudioStatus: "completed",
      fullAudioAssetId: "audio-full",
      fullAudioFormat: "audiobook",
      fullAudioVoiceName: "Aoede",
      createdAt: "2026-12-15T00:00:00Z",
      updatedAt: "2026-12-15T00:00:00Z",
    });
    await audioStore.saveWhitePaperAssetBlob(audioUid, audioRid, {
      assetId: "audio-full",
      fileName: "audio.m4a",
      mimeType: "audio/mp4",
      data: Buffer.from("fake-m4a-bytes"),
    });
    let audioBlobReads = 0;
    let audioStreamProbes = 0;
    const spiedAudioStore: DataStore = Object.assign(Object.create(Object.getPrototypeOf(audioStore)), audioStore, {
      getWhitePaperAssetBlob: async (uid: string, rid: string, aid: string) => {
        audioBlobReads++;
        return audioStore.getWhitePaperAssetBlob(uid, rid, aid);
      },
      openWhitePaperAssetStream: async (uid: string, rid: string, aid: string) => {
        audioStreamProbes++;
        return audioStore.openWhitePaperAssetStream(uid, rid, aid);
      },
    });
    const cachedAudio = await startFullWhitePaperAudio({
      store: spiedAudioStore,
      userId: audioUid,
      reportId: audioRid,
      format: "audiobook",
      voiceName: "Aoede",
    });
    assert.equal(cachedAudio.fullAudioAssetId, "audio-full");
    assert.equal(audioStreamProbes, 1, "Audio cache-hit probe must use openWhitePaperAssetStream");
    assert.equal(audioBlobReads, 0, "Audio cache-hit probe must NOT call getWhitePaperAssetBlob");

    // 8. Audio Studio v2: millisecond-aligned timeline, chapters & 6-variant rolling cap
    const timelineRes = buildAudioTimelineFromSegments({
      format: "immersive",
      initialOffsetMs: 900,
      chapterPauseMinMs: 720,
      segments: [
        { speaker: "Host", voiceName: "Aoede", text: "First headline finding.", wav: sampleWav1, pauseAfterMs: 170, transition: true },
        { speaker: "Cohost", voiceName: "Puck", text: "Second chapter insight on scaling.", wav: sampleWav2, pauseAfterMs: 0, transition: false },
      ],
    });
    assert.equal(timelineRes.turns.length, 2);
    assert.equal(timelineRes.turns[0].startMs, 900);
    assert.equal(timelineRes.turns[0].endMs, 1900);
    assert.equal(timelineRes.turns[1].startMs, 2620); // 1900 + max(720, 170)
    assert.equal(timelineRes.chapters.length, 2);
    assert.equal(timelineRes.chapters[0].title, "Opening");
    assert.equal(timelineRes.chapters[1].startMs, 2620);

    let rollingAudio: AudioVariant[] = [];
    const evictedTotal: string[] = [];
    for (let i = 1; i <= 8; i++) {
      const next = buildNextAudioVariants(
        {
          title: "Rolling Test",
          audioVariants: rollingAudio,
          updatedAt: "2026-12-31T00:00:00Z",
        },
        {
          id: `aud_${i}`,
          title: `Edition ${i}`,
          format: i % 2 === 0 ? "podcast" : "audiobook",
          assetId: `audio-aud_${i}`,
          transcriptAssetId: `audio-meta-aud_${i}`,
          durationSeconds: 60 * i,
          createdAt: "2026-12-31T00:00:00Z",
          updatedAt: "2026-12-31T00:00:00Z",
        },
      );
      rollingAudio = next.variants;
      evictedTotal.push(...next.evictedAssetIds);
    }
    assert.equal(rollingAudio.length, MAX_AUDIO_VARIANTS);
    assert.equal(rollingAudio[0].id, "aud_3");
    assert.equal(rollingAudio[5].id, "aud_8");
    assert.ok(evictedTotal.includes("audio-aud_1") && evictedTotal.includes("audio-meta-aud_2"));

    // 9. REL-1: Transactional audio variant commit before post-commit blob eviction
    {
      const { subscribeToUserSyncEvents } = await import("./sync-events");
      const makeVariant = (idx: number, overrides: Partial<AudioVariant> = {}): AudioVariant => ({
        id: `aud_${idx}`,
        title: `Edition ${idx}`,
        format: "audiobook",
        voiceName: "Aoede",
        assetId: `audio-aud_${idx}`,
        transcriptAssetId: `audio-meta-aud_${idx}`,
        fileName: `edition-${idx}.m4a`,
        mimeType: "audio/mp4",
        durationSeconds: 60 * idx,
        byteSize: 1024 * idx,
        createdAt: `2026-12-31T00:0${idx}:00Z`,
        updatedAt: `2026-12-31T00:0${idx}:00Z`,
        ...overrides,
      });

      const seedSixVariantReport = async (
        targetStore: InstanceType<typeof InMemoryStore>,
        uid: string,
        rid: string,
        aid: string,
        runIdValue: string,
        variants: AudioVariant[] = [1, 2, 3, 4, 5, 6].map(n => makeVariant(n)),
      ) => {
        const report: WhitePaperReport = {
          id: rid,
          userId: uid,
          actionItemId: aid,
          query: "REL-1 test",
          title: "REL-1 Audio Commit Test",
          abstract: "Abstract",
          markdown: "## Section\nBody.",
          sources: [],
          assets: [],
          style: "editorial",
          engine: "test",
          status: "completed",
          stageLabel: "Complete",
          progressPercent: 100,
          wordCount: 20,
          estimatedReadMinutes: 1,
          fullAudioStatus: "encoding",
          fullAudioProgress: 95,
          fullAudioRunId: runIdValue,
          fullAudioAssetId: variants[variants.length - 1]?.assetId,
          fullAudioFormat: "audiobook",
          fullAudioVoiceName: "Aoede",
          audioVariants: variants,
          audioActiveVariantId: variants[variants.length - 1]?.id,
          createdAt: "2026-12-31T00:00:00Z",
          updatedAt: "2026-12-31T00:00:00Z",
        };
        await targetStore.upsertWhitePaperReport(report);
        await targetStore.upsertActionItem({
          id: aid,
          userId: uid,
          sessionId: "sess_rel1",
          kind: "searchQuery",
          title: "REL-1 Action",
          notes: "",
          status: "completed",
          uncertain: false,
          explicitCommand: true,
          whitePaperId: rid,
          fullAudioStatus: "encoding",
          fullAudioProgress: 95,
          audioVariantCount: variants.length,
          createdAt: "2026-12-31T00:00:00Z",
          updatedAt: "2026-12-31T00:00:00Z",
        });
        for (const v of variants) {
          await targetStore.saveWhitePaperAssetBlob(uid, rid, {
            assetId: v.assetId,
            fileName: v.fileName || `${v.id}.m4a`,
            mimeType: v.mimeType || "audio/mp4",
            data: Buffer.from(`audio-bytes-${v.id}`),
          });
          if (v.transcriptAssetId) {
            await targetStore.saveWhitePaperAssetBlob(uid, rid, {
              assetId: v.transcriptAssetId,
              fileName: `${v.id}-transcript.json`,
              mimeType: "application/json",
              data: Buffer.from(`{"variantId":"${v.id}"}`),
            });
          }
        }
        return report;
      };

      const spyStore = (
        base: InstanceType<typeof InMemoryStore>,
        overrides: Partial<DataStore>,
      ): DataStore => Object.assign(Object.create(Object.getPrototypeOf(base)), base, overrides);

      // 9a. Superseded job (fullAudioRunId replaced by run_2, AND isSuperseded() true both pre-entry and in-tx)
      {
        const s = new InMemoryStore();
        const uid = "u_rel1_superseded";
        const rid = "wp_rel1_superseded";
        const aid = "act_rel1_superseded";
        await seedSixVariantReport(s, uid, rid, aid, "run_2");
        let deleteCalls = 0;
        let updateReturns: Array<WhitePaperReport | null> = [];
        const wrapped = spyStore(s, {
          updateWhitePaperReport: async (u, r, mutator) => {
            const res = await s.updateWhitePaperReport(u, r, mutator);
            updateReturns.push(res);
            return res;
          },
          deleteWhitePaperAssetBlob: async (u, r, assetId) => {
            deleteCalls++;
            return s.deleteWhitePaperAssetBlob(u, r, assetId);
          },
        });
        const syncEvents: string[] = [];
        const unsub = subscribeToUserSyncEvents(uid, ev => syncEvents.push(ev.type));
        try {
          // Case i: fullAudioRunId was replaced by run_2
          const resMismatch = await commitCompletedAudioVariant({
            store: wrapped,
            userId: uid,
            reportId: rid,
            runId: "run_1",
            newVariant: makeVariant(7),
            readyLabel: "Full audio ready · 7:00",
            voiceName: "Aoede",
            format: "audiobook",
            isSuperseded: () => false,
          });
          assert.equal(resMismatch, null, "superseded runId mismatch must return null");
          assert.equal(updateReturns.length, 1);
          assert.equal(updateReturns[0], null, "updateWhitePaperReport must return null when fullAudioRunId mismatches");
          assert.equal(deleteCalls, 0, "superseded run_1 must never delete evicted blobs");
          assert.equal(syncEvents.length, 0, "superseded commit must not emit sync events");

          // Case ii: isSuperseded() returns true before commit even when runId matches
          await s.updateWhitePaperReport(uid, rid, cur => ({ ...cur, fullAudioRunId: "run_1" }));
          const resPreSuperseded = await commitCompletedAudioVariant({
            store: wrapped,
            userId: uid,
            reportId: rid,
            runId: "run_1",
            newVariant: makeVariant(7),
            readyLabel: "Full audio ready · 7:00",
            voiceName: "Aoede",
            format: "audiobook",
            isSuperseded: () => true,
          });
          assert.equal(resPreSuperseded, null, "pre-entry isSuperseded() must return null");
          assert.equal(deleteCalls, 0, "pre-entry isSuperseded() must not delete blobs");

          // Case iii: isSuperseded() flips true inside the transaction mutator
          let checkCount = 0;
          const resInTxSuperseded = await commitCompletedAudioVariant({
            store: wrapped,
            userId: uid,
            reportId: rid,
            runId: "run_1",
            newVariant: makeVariant(7),
            readyLabel: "Full audio ready · 7:00",
            voiceName: "Aoede",
            format: "audiobook",
            isSuperseded: () => ++checkCount >= 2,
          });
          assert.equal(resInTxSuperseded, null, "in-transaction isSuperseded() must abort commit");
          assert.equal(updateReturns[updateReturns.length - 1], null);
          assert.equal(deleteCalls, 0, "in-transaction isSuperseded() must not delete blobs");
          assert.equal(syncEvents.length, 0);

          const aud1Blob = await s.getWhitePaperAssetBlob(uid, rid, "audio-aud_1");
          const aud1Meta = await s.getWhitePaperAssetBlob(uid, rid, "audio-meta-aud_1");
          assert.ok(aud1Blob && aud1Blob.data.toString() === "audio-bytes-aud_1", "aud_1 audio blob must remain intact");
          assert.ok(aud1Meta && aud1Meta.data.toString().includes("aud_1"), "aud_1 transcript blob must remain intact");
          const stored = await s.getWhitePaperReport(uid, rid);
          assert.deepEqual(stored?.audioVariants?.map(v => v.id), ["aud_1", "aud_2", "aud_3", "aud_4", "aud_5", "aud_6"]);
        } finally {
          unsub();
        }
      }

      // 9b. updateWhitePaperReport throws transient error OR returns null
      {
        const s = new InMemoryStore();
        const uid = "u_rel1_fail";
        const rid = "wp_rel1_fail";
        const aid = "act_rel1_fail";
        await seedSixVariantReport(s, uid, rid, aid, "run_1");
        let deleteCalls = 0;
        const throwingStore = spyStore(s, {
          updateWhitePaperReport: async () => {
            throw new Error("Simulated Firestore ABORTED");
          },
          deleteWhitePaperAssetBlob: async (u, r, assetId) => {
            deleteCalls++;
            return s.deleteWhitePaperAssetBlob(u, r, assetId);
          },
        });
        await assert.rejects(
          commitCompletedAudioVariant({
            store: throwingStore,
            userId: uid,
            reportId: rid,
            runId: "run_1",
            newVariant: makeVariant(7),
            readyLabel: "Full audio ready · 7:00",
            voiceName: "Aoede",
            format: "audiobook",
          }),
          /Simulated Firestore ABORTED/,
        );
        assert.equal(deleteCalls, 0, "throwing commit must call deleteWhitePaperAssetBlob 0 times");

        const nullStore = spyStore(s, {
          updateWhitePaperReport: async () => null,
          deleteWhitePaperAssetBlob: async (u, r, assetId) => {
            deleteCalls++;
            return s.deleteWhitePaperAssetBlob(u, r, assetId);
          },
        });
        const nullRes = await commitCompletedAudioVariant({
          store: nullStore,
          userId: uid,
          reportId: rid,
          runId: "run_1",
          newVariant: makeVariant(7),
          readyLabel: "Full audio ready · 7:00",
          voiceName: "Aoede",
          format: "audiobook",
        });
        assert.equal(nullRes, null, "null-returning updateWhitePaperReport must return null");
        assert.equal(deleteCalls, 0, "null-returning commit must call deleteWhitePaperAssetBlob 0 times");
        assert.ok(await s.getWhitePaperAssetBlob(uid, rid, "audio-aud_1"), "aud_1 audio blob must remain intact on failure");
        assert.ok(await s.getWhitePaperAssetBlob(uid, rid, "audio-meta-aud_1"), "aud_1 transcript blob must remain intact on failure");
      }

      // 9c. Concurrent user deletion of aud_3 before aud_7 commits
      {
        const s = new InMemoryStore();
        const uid = "u_rel1_concurrent_del";
        const rid = "wp_rel1_concurrent_del";
        const aid = "act_rel1_concurrent_del";
        // Outer stale snapshot captured when synthesis started with 6 variants
        const staleCurrent = await seedSixVariantReport(s, uid, rid, aid, "run_1");
        assert.equal(staleCurrent.audioVariants?.length, 6);

        // Concurrent deletion removes aud_3 from stored report (leaving 5 variants)
        await s.updateWhitePaperReport(uid, rid, latest => ({
          ...latest,
          audioVariants: (latest.audioVariants || []).filter(v => v.id !== "aud_3"),
        }));
        await s.deleteWhitePaperAssetBlob(uid, rid, "audio-aud_3");
        await s.deleteWhitePaperAssetBlob(uid, rid, "audio-meta-aud_3");

        let deleteCalls = 0;
        const wrapped = spyStore(s, {
          deleteWhitePaperAssetBlob: async (u, r, assetId) => {
            deleteCalls++;
            return s.deleteWhitePaperAssetBlob(u, r, assetId);
          },
        });
        const committed = await commitCompletedAudioVariant({
          store: wrapped,
          userId: uid,
          reportId: staleCurrent.id,
          runId: "run_1",
          newVariant: makeVariant(7),
          readyLabel: "Full audio ready · 7:00",
          voiceName: "Aoede",
          format: "audiobook",
        });
        assert.ok(committed, "commit must succeed against latest 5-variant state");
        assert.deepEqual(
          committed.audioVariants?.map(v => v.id),
          ["aud_1", "aud_2", "aud_4", "aud_5", "aud_6", "aud_7"],
          "deleted aud_3 must NOT be resurrected and aud_1 must NOT be evicted",
        );
        assert.equal(committed.audioActiveVariantId, "aud_7");
        assert.equal(deleteCalls, 0, "no eviction should occur when latest only had 5 variants");
        assert.ok(await s.getWhitePaperAssetBlob(uid, rid, "audio-aud_1"), "aud_1 audio blob must remain intact");
        assert.ok(await s.getWhitePaperAssetBlob(uid, rid, "audio-meta-aud_1"), "aud_1 transcript blob must remain intact");
        const updatedAction = await s.getActionItem(uid, aid);
        assert.equal(updatedAction?.audioVariantCount, 6, "actionItem.audioVariantCount must match saved.audioVariants.length");
        assert.equal(updatedAction?.fullAudioStatus, "completed");
      }

      // 9d. Healthy normal commit ordering (commit strictly before deletes) + sync events
      {
        const s = new InMemoryStore();
        const uid = "u_rel1_normal";
        const rid = "wp_rel1_normal";
        const aid = "act_rel1_normal";
        await seedSixVariantReport(s, uid, rid, aid, "run_1");
        const eventLog: string[] = [];
        const wrapped = spyStore(s, {
          updateWhitePaperReport: async (u, r, mutator) => {
            const res = await s.updateWhitePaperReport(u, r, mutator);
            eventLog.push("commit");
            return res;
          },
          deleteWhitePaperAssetBlob: async (u, r, assetId) => {
            eventLog.push(`delete:${assetId}`);
            return s.deleteWhitePaperAssetBlob(u, r, assetId);
          },
        });
        const syncEvents: string[] = [];
        const unsub = subscribeToUserSyncEvents(uid, ev => syncEvents.push(ev.type));
        try {
          const committed = await commitCompletedAudioVariant({
            store: wrapped,
            userId: uid,
            reportId: rid,
            runId: "run_1",
            newVariant: makeVariant(7),
            readyLabel: "Full audio ready · 7:00",
            voiceName: "Aoede",
            format: "audiobook",
          });
          assert.ok(committed);
          assert.equal(eventLog[0], "commit", "updateWhitePaperReport must complete strictly before first blob delete");
          const deletedIds = eventLog.slice(1).sort();
          assert.deepEqual(deletedIds, ["delete:audio-aud_1", "delete:audio-meta-aud_1"]);
          assert.deepEqual(committed.audioVariants?.map(v => v.id), ["aud_2", "aud_3", "aud_4", "aud_5", "aud_6", "aud_7"]);
          assert.equal(committed.audioVariants?.length, 6);
          assert.equal(await s.getWhitePaperAssetBlob(uid, rid, "audio-aud_1"), null, "evicted aud_1 audio blob must be deleted");
          assert.equal(await s.getWhitePaperAssetBlob(uid, rid, "audio-meta-aud_1"), null, "evicted aud_1 transcript blob must be deleted");
          assert.ok(await s.getWhitePaperAssetBlob(uid, rid, "audio-aud_2"), "retained aud_2 audio blob must stay intact");
          const updatedAction = await s.getActionItem(uid, aid);
          assert.equal(updatedAction?.audioVariantCount, 6);
          assert.ok(syncEvents.includes("report_update") && syncEvents.includes("action_upsert"), "sync events must remain intact");
        } finally {
          unsub();
        }
      }

      // 9e. Simulated Firestore 2-attempt transaction retry idempotency (concurrent delete between attempt 1 and 2)
      {
        const s = new InMemoryStore();
        const uid = "u_rel1_retry_del";
        const rid = "wp_rel1_retry_del";
        const aid = "act_rel1_retry_del";
        await seedSixVariantReport(s, uid, rid, aid, "run_1");
        const eventLog: string[] = [];
        let mutatorAttempts = 0;
        const retryStore = spyStore(s, {
          updateWhitePaperReport: async (u, r, mutator) => {
            const firstSnapshot = await s.getWhitePaperReport(u, r);
            assert.ok(firstSnapshot);
            // Attempt 1 sees older 6-variant list [aud_1..aud_6] (would evict aud_1), then conflicts
            mutatorAttempts++;
            mutator(firstSnapshot);
            // Concurrent delete removes aud_3 before Attempt 2
            await s.updateWhitePaperReport(u, r, cur => ({
              ...cur,
              audioVariants: (cur.audioVariants || []).filter(v => v.id !== "aud_3"),
            }));
            // Attempt 2 runs against the fresh 5-variant snapshot and commits
            mutatorAttempts++;
            const committed = await s.updateWhitePaperReport(u, r, mutator);
            eventLog.push("commit");
            return committed;
          },
          deleteWhitePaperAssetBlob: async (u, r, assetId) => {
            eventLog.push(`delete:${assetId}`);
            return s.deleteWhitePaperAssetBlob(u, r, assetId);
          },
        });
        const committed = await commitCompletedAudioVariant({
          store: retryStore,
          userId: uid,
          reportId: rid,
          runId: "run_1",
          newVariant: makeVariant(7),
          readyLabel: "Full audio ready · 7:00",
          voiceName: "Aoede",
          format: "audiobook",
        });
        assert.ok(committed);
        assert.equal(mutatorAttempts, 2);
        assert.deepEqual(eventLog, ["commit"], "retry must reset evictedAssetIds so attempt-1 evictions are NOT deleted");
        assert.deepEqual(committed.audioVariants?.map(v => v.id), ["aud_1", "aud_2", "aud_4", "aud_5", "aud_6", "aud_7"]);
        assert.ok(await s.getWhitePaperAssetBlob(uid, rid, "audio-aud_1"), "aud_1 must remain intact after retry");
      }

      // 9f. Simulated 2-attempt retry where attempt 1 evicts aud_0 and attempt 2 evicts aud_1 (only final eviction deleted)
      {
        const s = new InMemoryStore();
        const uid = "u_rel1_retry_swap";
        const rid = "wp_rel1_retry_swap";
        const aid = "act_rel1_retry_swap";
        await seedSixVariantReport(
          s,
          uid,
          rid,
          aid,
          "run_1",
          [0, 1, 2, 3, 4, 5].map(n => makeVariant(n)),
        );
        await s.saveWhitePaperAssetBlob(uid, rid, {
          assetId: "audio-aud_6",
          fileName: "edition-6.m4a",
          mimeType: "audio/mp4",
          data: Buffer.from("audio-bytes-aud_6"),
        });
        const eventLog: string[] = [];
        const retryStore = spyStore(s, {
          updateWhitePaperReport: async (u, r, mutator) => {
            const snap1 = await s.getWhitePaperReport(u, r);
            assert.ok(snap1);
            // Attempt 1 sees [aud_0..aud_5] -> would evict aud_0
            mutator(snap1);
            // Before Attempt 2, stored list advances to [aud_1..aud_6] -> should evict only aud_1
            await s.updateWhitePaperReport(u, r, cur => ({
              ...cur,
              audioVariants: [1, 2, 3, 4, 5, 6].map(n => makeVariant(n)),
            }));
            const committed = await s.updateWhitePaperReport(u, r, mutator);
            eventLog.push("commit");
            return committed;
          },
          deleteWhitePaperAssetBlob: async (u, r, assetId) => {
            eventLog.push(`delete:${assetId}`);
            return s.deleteWhitePaperAssetBlob(u, r, assetId);
          },
        });
        const committed = await commitCompletedAudioVariant({
          store: retryStore,
          userId: uid,
          reportId: rid,
          runId: "run_1",
          newVariant: makeVariant(7),
          readyLabel: "Full audio ready · 7:00",
          voiceName: "Aoede",
          format: "audiobook",
        });
        assert.ok(committed);
        assert.equal(eventLog[0], "commit");
        assert.deepEqual(
          eventLog.slice(1).sort(),
          ["delete:audio-aud_1", "delete:audio-meta-aud_1"],
          "only assets evicted on the final successful mutator attempt may be deleted",
        );
        assert.ok(await s.getWhitePaperAssetBlob(uid, rid, "audio-aud_0"), "attempt-1 evicted aud_0 must NOT be deleted");
      }

      // 9g. Retained-asset exclusion guard + best-effort delete error swallowing
      {
        const s = new InMemoryStore();
        const uid = "u_rel1_retained";
        const rid = "wp_rel1_retained";
        const aid = "act_rel1_retained";
        const variants = [
          makeVariant(1, { transcriptAssetId: "shared-meta" }),
          makeVariant(2, { transcriptAssetId: "shared-meta" }),
          makeVariant(3),
          makeVariant(4),
          makeVariant(5),
          makeVariant(6),
        ];
        await seedSixVariantReport(s, uid, rid, aid, "run_1", variants);
        const attemptedDeletes: string[] = [];
        const flakyDeleteStore = spyStore(s, {
          deleteWhitePaperAssetBlob: async (_u, _r, assetId) => {
            attemptedDeletes.push(assetId);
            throw new Error("Transient GCS 503");
          },
        });
        const committed = await commitCompletedAudioVariant({
          store: flakyDeleteStore,
          userId: uid,
          reportId: rid,
          runId: "run_1",
          newVariant: makeVariant(7),
          readyLabel: "Full audio ready · 7:00",
          voiceName: "Aoede",
          format: "audiobook",
        });
        assert.ok(committed, "transient post-commit blob delete errors must never fail a committed recording");
        assert.deepEqual(attemptedDeletes, ["audio-aud_1"], "asset still referenced by a retained variant must never be deleted");
        assert.ok(await s.getWhitePaperAssetBlob(uid, rid, "shared-meta"), "shared retained asset must remain intact");
        assert.equal((await s.getActionItem(uid, aid))?.audioVariantCount, 6);
      }
    }

    console.log(
      `whitepaper-extras self-check ✓ (${stitched.mimeType}, ${stitched.data.length} bytes, audio v2 timeline + 6-variant cap + transactional commit/eviction + podcast + strict TTS scrubbing + zero-copy audio cache probe verified)`,
    );
  })().catch(err => {
    console.error(err);
    process.exit(1);
  });
}
