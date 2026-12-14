// White Paper Studio Extras:
// 1. Export White Paper + ALL embedded visuals (rasterized SVG charts + optimized Nano Banana images)
//    directly into Google Drive as a native Google Doc, plus full-res visual assets in a Drive subfolder.
// 2. Full-Paper Studio Audio Narration: splits the entire white paper into natural spoken sections,
//    synthesizes in parallel via Gemini 3.8 Flash TTS (zero prompt leak), stitches PCM seamlessly with
//    clean section pauses, and encodes studio-quality M4A (AAC faststart) ready for offline download.
import assert from "node:assert/strict";
import { execFile } from "node:child_process";
import fs from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import { promisify } from "node:util";
import { fileURLToPath } from "node:url";
import type {
  ReportStyle,
  WhitePaperAssetBlob,
  WhitePaperAudioStatus,
  WhitePaperReport,
} from "../types";
import type { DataStore } from "./firebase";
import { normalizeReportStyle, renderWhitePaperGoogleDocsHTML } from "./report-html";
import { ensureWavBuffer, prepareSpokenScript, synthesizeSpeechWav } from "./tts";
import { DEFAULT_VOICE_NAME, normalizeVoiceName } from "./live-companion";
import { slugifyTitle } from "./whitepaper";
import { notifyUserJobCompletePush } from "./push-notifications";
import { emitUserSyncEvent } from "./sync-events";
import {
  gdriveEnsureFolder,
  gdriveImportHtmlAsGoogleDoc,
  gdriveUploadBinaryFile,
} from "./workspace-tools";

const execFileAsync = promisify(execFile);

export const FULL_AUDIO_ASSET_ID = "audio-full";

const activeAudioJobs = new Map<string, Promise<void>>();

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

export async function exportWhitePaperToGoogleDocs(opts: {
  store: DataStore;
  userId: string;
  reportId: string;
  googleAccessToken: string;
  style?: ReportStyle;
}): Promise<{
  report: WhitePaperReport;
  googleDocId: string;
  googleDocUrl: string;
  googleDriveFolderUrl: string;
  uploadedAssetsCount: number;
}> {
  const { store, userId, reportId, googleAccessToken } = opts;
  const report = await store.getWhitePaperReport(userId, reportId);
  if (!report) throw new Error("White paper report not found");

  const chosenStyle = normalizeReportStyle(opts.style || report.style);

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
    .slice(0, 120);

  const docsHtml = renderWhitePaperGoogleDocsHTML(report, docsBlobs, chosenStyle);

  // 1. Import the full illustrated white paper as a native Google Doc
  const importedDoc = await gdriveImportHtmlAsGoogleDoc(googleAccessToken, {
    title: safeTitle,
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

  const now = new Date().toISOString();
  const updatedReport = await store.upsertWhitePaperReport({
    ...report,
    googleDocId: importedDoc.id,
    googleDocUrl: importedDoc.webViewLink,
    googleDriveFolderUrl: assetsFolderUrl,
    exportedToDriveAt: now,
    updatedAt: now,
  });

  emitUserSyncEvent(userId, { type: "report_update", report: updatedReport });

  if (report.actionItemId) {
    const linked = await store.getActionItem(userId, report.actionItemId).catch(() => null);
    if (linked && linked.status !== "dismissed" && linked.status !== "undone") {
      const updated = await store.updateActionItem(userId, report.actionItemId, {
        googleDocUrl: importedDoc.webViewLink,
      }).catch(() => null);
      if (updated) emitUserSyncEvent(userId, { type: "action_upsert", item: updated });
    }
  }

  console.log(
    `[whitepaper-extras] Exported "${safeTitle}" to Google Docs (${importedDoc.id}, ${docsBlobs.length} inline visuals, ${uploadedAssetsCount} Drive asset files)`,
  );

  return {
    report: updatedReport,
    googleDocId: importedDoc.id,
    googleDocUrl: importedDoc.webViewLink,
    googleDriveFolderUrl: assetsFolderUrl,
    uploadedAssetsCount,
  };
}

// ---- 2. Full-Paper Studio Audio Narration & M4A Packaging ------------------

export interface NarrationChunk {
  index: number;
  label: string;
  text: string;
  pauseAfterMs: number;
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
  const introSpoken = prepareSpokenScript(introParts.join("\n\n"), 2_600);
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
    // Use generous maxChars so prepareSpokenScript never truncates a full section before chunking
    const cleaned = prepareSpokenScript(joined, 12_000);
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
 * Extracts raw PCM sample bytes + format metadata from a RIFF/WAV buffer safely
 * (properly scans subchunks instead of assuming a fixed 44-byte offset).
 */
export function extractPcmFromWav(wav: Buffer): { pcm: Buffer; sampleRate: number; channels: number } {
  if (
    wav.length < 44
    || wav.subarray(0, 4).toString("ascii") !== "RIFF"
    || wav.subarray(8, 12).toString("ascii") !== "WAVE"
  ) {
    return { pcm: wav, sampleRate: 24_000, channels: 1 };
  }
  let sampleRate = 24_000;
  let channels = 1;
  let offset = 12;
  while (offset + 8 <= wav.length) {
    const id = wav.subarray(offset, offset + 4).toString("ascii");
    const size = wav.readUInt32LE(offset + 4);
    const dataStart = offset + 8;
    const dataEnd = Math.min(wav.length, dataStart + size);
    if (id === "fmt " && size >= 16 && dataStart + 16 <= wav.length) {
      channels = wav.readUInt16LE(dataStart + 2) || 1;
      sampleRate = wav.readUInt32LE(dataStart + 4) || 24_000;
    } else if (id === "data") {
      return { pcm: wav.subarray(dataStart, dataEnd), sampleRate, channels };
    }
    offset = dataStart + size + (size % 2); // RIFF word-alignment padding
  }
  return { pcm: wav.subarray(44), sampleRate, channels };
}

/**
 * Stitches synthesized WAV chunks with clean silence pauses into a single continuous WAV,
 * then compresses to studio-grade faststart M4A (AAC-LC 64 kbps mono) via ffmpeg.
 */
export async function stitchAndEncodeAudio(
  wavChunks: Array<{ wav: Buffer; pauseAfterMs: number }>,
  titleSlug: string,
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
        fileName: `${titleSlug}-audiobook.m4a`,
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
    fileName: `${titleSlug}-audiobook.wav`,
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
}): Promise<WhitePaperReport | null> {
  const { store, userId, reportId, fallbackReport, purpose } = opts;
  const existing = await store.getWhitePaperReport(userId, reportId);
  if (existing || !fallbackReport || fallbackReport.markdown.trim().length < 40) {
    return existing;
  }
  const nowSeed = new Date().toISOString();
  const wc = fallbackReport.wordCount || fallbackReport.markdown.trim().split(/\s+/).length;
  const hydrated = await store.upsertWhitePaperReport({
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
  });
  console.log(`[whitepaper] Hydrated report ${reportId} under user ${userId} for ${purpose}`);
  return hydrated;
}

export async function startFullWhitePaperAudioJob(opts: {
  store: DataStore;
  userId: string;
  reportId: string;
  voiceName?: string;
  force?: boolean;
  fallbackReport?: FallbackWhitePaperSeed;
}): Promise<WhitePaperReport> {
  const { store, userId, reportId, force, fallbackReport } = opts;
  const report = await hydrateFallbackWhitePaperReport({
    store,
    userId,
    reportId,
    fallbackReport,
    purpose: "full audio rendering",
  });
  if (!report) throw new Error("White paper report not found");
  if (report.status !== "completed") {
    throw new Error("Wait until the white paper finishes generating before rendering full audio.");
  }

  const prefs = await store.getPreferences(userId);
  const voiceName = normalizeVoiceName(opts.voiceName || prefs.voiceName || DEFAULT_VOICE_NAME);

  // Return immediately if already completed for this voice (unless force=true)
  if (
    !force
    && report.fullAudioStatus === "completed"
    && report.fullAudioAssetId
    && report.fullAudioVoiceName === voiceName
  ) {
    const existingBlob = await store.getWhitePaperAssetBlob(userId, reportId, report.fullAudioAssetId);
    if (existingBlob) return report;
  }

  const jobKey = `${userId}::${reportId}::audio`;
  if (!force && activeAudioJobs.has(jobKey)) {
    return report;
  }

  const now = new Date().toISOString();
  const queued = await store.upsertWhitePaperReport({
    ...report,
    fullAudioStatus: "queued",
    fullAudioProgress: 4,
    fullAudioStage: `Preparing full-paper narration (${voiceName})...`,
    fullAudioVoiceName: voiceName,
    fullAudioError: undefined,
    updatedAt: now,
  });

  emitUserSyncEvent(userId, { type: "report_update", report: queued });

  if (queued.actionItemId) {
    const linked = await store.getActionItem(userId, queued.actionItemId).catch(() => null);
    if (linked && linked.status !== "dismissed" && linked.status !== "undone") {
      const updated = await store.updateActionItem(userId, queued.actionItemId, {
        fullAudioStatus: "queued",
        fullAudioProgress: 4,
      }).catch(() => null);
      if (updated) emitUserSyncEvent(userId, { type: "action_upsert", item: updated });
    }
  }

  const job = runFullAudioPipeline({ store, userId, report: queued, voiceName })
    .catch(err => console.error("[whitepaper-extras] Uncaught audio pipeline error:", err))
    .finally(() => activeAudioJobs.delete(jobKey));
  activeAudioJobs.set(jobKey, job);

  return queued;
}

async function synthesizeChunkWithRetry(text: string, voiceName: string): Promise<Buffer> {
  try {
    const res = await synthesizeSpeechWav({ text, voiceName, style: "research" });
    return res.wav;
  } catch (err) {
    await new Promise(r => setTimeout(r, 900));
    const retry = await synthesizeSpeechWav({ text, voiceName, style: "research" });
    return retry.wav;
  }
}

async function runFullAudioPipeline(opts: {
  store: DataStore;
  userId: string;
  report: WhitePaperReport;
  voiceName: string;
}): Promise<void> {
  const { store, userId, voiceName } = opts;
  let current = { ...opts.report };

  const checkpoint = async (
    status: WhitePaperAudioStatus,
    stage: string,
    progress: number,
    extra: Partial<WhitePaperReport> = {},
  ) => {
    const latest = await store.getWhitePaperReport(userId, current.id);
    if (!latest) return false;
    current = {
      ...latest,
      ...extra,
      fullAudioStatus: status,
      fullAudioStage: stage,
      fullAudioProgress: progress,
      fullAudioVoiceName: voiceName,
      updatedAt: new Date().toISOString(),
    };
    await store.upsertWhitePaperReport(current);
    emitUserSyncEvent(userId, { type: "report_update", report: current });
    if (current.actionItemId) {
      const linked = await store.getActionItem(userId, current.actionItemId).catch(() => null);
      if (linked && linked.status !== "dismissed" && linked.status !== "undone") {
        const updated = await store.updateActionItem(userId, current.actionItemId, {
          fullAudioStatus: status,
          fullAudioProgress: progress,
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
    const chunks = buildFullWhitePaperNarrationChunks(current);
    if (chunks.length === 0) {
      throw new Error("White paper contains no narratable text.");
    }

    if (!(await checkpoint("synthesizing", `Narrating ${chunks.length} chapters with ${voiceName}...`, 8))) return;

    const wavByIndex = new Array<{ wav: Buffer; pauseAfterMs: number }>(chunks.length);
    const concurrency = 4;
    let completed = 0;

    for (let start = 0; start < chunks.length; start += concurrency) {
      const batch = chunks.slice(start, start + concurrency);
      await Promise.all(
        batch.map(async chunk => {
          const wav = await synthesizeChunkWithRetry(chunk.text, voiceName);
          wavByIndex[chunk.index] = { wav, pauseAfterMs: chunk.pauseAfterMs };
          completed++;
        }),
      );
      const pct = 8 + Math.round((completed / chunks.length) * 76);
      const lastLabel = batch[batch.length - 1]?.label || `Part ${completed}`;
      if (!(await checkpoint("synthesizing", `Narrated ${completed}/${chunks.length}: ${lastLabel.slice(0, 42)}`, pct))) {
        return;
      }
    }

    if (!(await checkpoint("encoding", "Stitching seamless audio & encoding M4A...", 88))) return;

    const slug = slugifyTitle(current.title);
    const encoded = await stitchAndEncodeAudio(wavByIndex, slug);

    if (!(await checkpoint("encoding", "Saving audiobook to cloud library...", 95))) return;

    console.log(
      `[whitepaper-extras] Saving full audio for ${current.id}: ${(encoded.data.length / 1024 / 1024).toFixed(2)} MB (${encoded.mimeType}, ${encoded.durationSeconds}s)`,
    );
    await store.saveWhitePaperAssetBlob(userId, current.id, {
      assetId: FULL_AUDIO_ASSET_ID,
      fileName: encoded.fileName,
      mimeType: encoded.mimeType,
      data: encoded.data,
    });

    const mins = Math.floor(encoded.durationSeconds / 60);
    const secs = String(encoded.durationSeconds % 60).padStart(2, "0");
    await checkpoint("completed", `Full audio ready · ${mins}:${secs}`, 100, {
      fullAudioAssetId: FULL_AUDIO_ASSET_ID,
      fullAudioFileName: encoded.fileName,
      fullAudioMimeType: encoded.mimeType,
      fullAudioDurationSeconds: encoded.durationSeconds,
      fullAudioByteSize: encoded.data.length,
      fullAudioError: undefined,
    });

    console.log(
      `[whitepaper-extras] Completed full audio for ${current.id}: ${chunks.length} chunks, ${mins}:${secs}, ${(encoded.data.length / 1024 / 1024).toFixed(2)} MB (${encoded.mimeType})`,
    );
    notifyUserJobCompletePush(store, userId, {
      title: "White Paper Audiobook Ready",
      body: `${current.title} (${mins}:${secs}) is ready to listen or download.`,
      deepLink: `meeker://research?id=${encodeURIComponent(current.actionItemId || current.id)}`,
      threadId: "meeker-audio",
    }).catch(() => {});
  } catch (err: any) {
    const msg = String(err?.message || err).slice(0, 280);
    console.error(`[whitepaper-extras] Full audio failed for ${current.id}:`, msg);
    await checkpoint("failed", "Audio narration failed", 0, {
      fullAudioError: msg,
    });
  }
}

if (import.meta.url && process.argv[1] === fileURLToPath(import.meta.url)) {
  const chunks = buildFullWhitePaperNarrationChunks({
    title: "Autonomous SDLC 2026",
    subtitle: "Enterprise Agent Architecture",
    abstract: "AI agents now automate end-to-end software delivery across CI/CD pipelines.",
    keyMetrics: [{ label: "SWE-bench", value: "91%", note: "late-2026 frontier" }],
    markdown: [
      "## 1. Executive Context",
      "Organizations are shifting from chat assistants to autonomous loops [1][2].",
      "![Figure 1: Trend](assets/fig-1.svg)",
      "*Figure 1: Adoption curve.*",
      "## 2. Architecture",
      "Multi-agent workflows split planning, coding, and verification cleanly.",
    ].join("\n\n"),
  });
  assert.ok(chunks.length >= 4);
  assert.ok(chunks[0].text.includes("Autonomous SDLC 2026"));
  assert.ok(!chunks.some(c => c.text.includes("assets/fig-1.svg") || c.text.includes("[1]")));
  assert.equal(chunks[chunks.length - 1].label, "Closing");

  // Verify WAV PCM extraction + stitching round-trip cleanly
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
    );
    assert.ok(stitched.data.length > 500);
    assert.ok(stitched.durationSeconds >= 2 && stitched.durationSeconds <= 3);
    console.log(`whitepaper-extras self-check ✓ (${stitched.mimeType}, ${stitched.data.length} bytes)`);
  })().catch(err => {
    console.error(err);
    process.exit(1);
  });
}
