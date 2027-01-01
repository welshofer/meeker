// 2.5D Parallax & Native Alpha Studio for Meeker v2.7.0.
// Generates curated 4-scene layered 2.5D interactive parallax stories grounded in any Meeker
// WhitePaperReport, using Vertex Nano Banana 3 native RGBA transparency (Background.OPAQUE for
// base plates, reference-conditioned Background.TRANSPARENT for z-mid & z-near depth planes)
// plus zero-dependency FFmpeg alpha-haze cleaning & crisp JPEG encoding.
// Self-check: tsx src/services/parallax-studio.ts
import assert from "node:assert/strict";
import { execFile } from "node:child_process";
import crypto from "node:crypto";
import fs from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import { ThinkingLevel, type GoogleGenAI } from "@google/genai";
import type {
  ActionItemRecord,
  ParallaxStorySceneMeta,
  ParallaxStoryVariant,
  ReportStyle,
  VisualQaSummary,
  WhitePaperParallaxStoryStatus,
  WhitePaperReport,
} from "../types";
import type { DataStore } from "./firebase";
import { cleanJsonString, safeSeg } from "../utils/server-utils";
import {
  registerStudioJob,
  STUDIO_RENDER_SEMAPHORE,
  withRetry,
  type StudioJobKind,
} from "../utils/resilience";
import {
  createGenAIClient,
  generateImageWithGoogleModel,
  WHITEPAPER_FAST_MODEL,
  WHITEPAPER_IMAGE_MODEL,
} from "./whitepaper";
import {
  aggregateVisualQaSummaries,
  buildVisualQaSummaryFromPipeline,
  runPaperVizPipeline,
} from "./paperviz-engine";
import {
  getVisualThemeById,
  normalizeVisualThemeId,
  resolveVisualTheme,
  type VisualThemeDefinition,
} from "./visual-themes";
import { normalizeReportStyle } from "./report-html";
import { createEvent, createEventActions, emitAdkEvent } from "./adk-events";
import { emitUserSyncEvent } from "./sync-events";
import { notifyUserJobCompletePush } from "./push-notifications";

const execFileAsync = promisify(execFile);

const FFMPEG_BIN = process.env.FFMPEG_PATH || "ffmpeg";
const FFPROBE_BIN = process.env.FFPROBE_PATH || "ffprobe";
const MAX_PARALLAX_STORY_VARIANTS = 6;
const MIN_LAYER_TRANSPARENT_PCT = 25;
const MIN_LAYER_SOLID_PCT = 2;

const activeStoryJobs = new Map<string, { promise: Promise<void>; signature: string; runId: string }>();

// ---- 1. Zero-Dependency FFmpeg RGBA Alpha & Image Utilities ----------------

export interface RgbaCleanResult {
  data: Buffer;
  width: number;
  height: number;
  transparentPct: number;
  solidPct: number;
  strippedHazePixels: number;
}

interface PngIhdrInfo {
  width: number;
  height: number;
  colorType: number;
}

function parsePngIhdr(buf: Buffer): PngIhdrInfo | null {
  if (!buf || buf.length < 26) return null;
  if (
    buf[0] !== 0x89
    || buf[1] !== 0x50
    || buf[2] !== 0x4e
    || buf[3] !== 0x47
    || buf[4] !== 0x0d
    || buf[5] !== 0x0a
    || buf[6] !== 0x1a
    || buf[7] !== 0x0a
  ) {
    return null;
  }
  if (buf.toString("ascii", 12, 16) !== "IHDR") return null;
  const width = buf.readUInt32BE(16);
  const height = buf.readUInt32BE(20);
  const colorType = buf[25];
  if (!width || !height) return null;
  return { width, height, colorType };
}

async function probeImageDimensions(filePath: string): Promise<{ width: number; height: number }> {
  const { stdout } = await execFileAsync(
    FFPROBE_BIN,
    [
      "-v", "error",
      "-select_streams", "v:0",
      "-show_entries", "stream=width,height",
      "-of", "csv=p=0:s=x",
      filePath,
    ],
    { timeout: 15_000, maxBuffer: 256 * 1024 },
  );
  const m = String(stdout || "").trim().match(/^(\d+)x(\d+)/);
  if (!m) {
    throw new Error(`Unable to probe image dimensions: ${String(stdout || "").trim()}`);
  }
  return { width: Number(m[1]), height: Number(m[2]) };
}

/**
 * Cleans an RGBA PNG buffer via FFmpeg (zero external image library dependencies):
 * - Scales cleanly with Lanczos (default 1920x1080, or aspect-preserving when only width/height is supplied)
 * - Strips faint alpha haze (a < alphaFloor, default 22) to pure (0,0,0,0)
 * - Smoothly remaps [alphaFloor..245] -> [0..245] to preserve crisp anti-aliased silhouettes
 * - Encodes lossless RGBA PNG (`-pred mixed`) using temp files cleaned in `finally`.
 */
export async function cleanRgbaPngBuffer(
  inputPng: Buffer,
  opts?: { width?: number; height?: number; alphaFloor?: number },
): Promise<RgbaCleanResult> {
  const alphaFloor = Math.max(1, Math.min(200, Math.round(opts?.alphaFloor ?? 22)));
  const tmpDir = await fs.mkdtemp(path.join(os.tmpdir(), "meeker-pstory-rgba-"));
  const inPath = path.join(tmpDir, "in.png");
  const rawPath = path.join(tmpDir, "decoded.rgba");
  const cleanRawPath = path.join(tmpDir, "cleaned.rgba");
  const outPath = path.join(tmpDir, "out.png");

  try {
    await fs.writeFile(inPath, inputPng);

    // Read source dimensions (fast PNG IHDR first, ffprobe fallback for non-PNG inputs)
    const ihdr = parsePngIhdr(inputPng);
    const srcDims = ihdr
      ? { width: ihdr.width, height: ihdr.height }
      : await probeImageDimensions(inPath);

    let targetW: number | undefined = opts?.width ? Math.max(2, Math.round(opts.width)) : undefined;
    let targetH: number | undefined = opts?.height ? Math.max(2, Math.round(opts.height)) : undefined;
    let vfScale: string;

    if (targetW && targetH) {
      vfScale = `scale=${targetW}:${targetH}:flags=lanczos`;
    } else if (targetW) {
      vfScale = `scale=${targetW}:-2:flags=lanczos`;
    } else if (targetH) {
      vfScale = `scale=-2:${targetH}:flags=lanczos`;
    } else {
      targetW = 1920;
      targetH = 1080;
      vfScale = `scale=${targetW}:${targetH}:flags=lanczos`;
    }

    await execFileAsync(
      FFMPEG_BIN,
      [
        "-y",
        "-v", "error",
        "-i", inPath,
        "-vf", vfScale,
        "-frames:v", "1",
        "-f", "rawvideo",
        "-pix_fmt", "rgba",
        rawPath,
      ],
      { timeout: 60_000, maxBuffer: 16 * 1024 * 1024 },
    );

    const raw = await fs.readFile(rawPath);
    let actualW: number;
    let actualH: number;
    if (targetW && targetH) {
      actualW = targetW;
      actualH = targetH;
    } else if (targetW) {
      actualW = targetW;
      actualH = Math.max(1, Math.round(raw.length / (actualW * 4)));
    } else if (targetH) {
      actualH = targetH;
      actualW = Math.max(1, Math.round(raw.length / (actualH * 4)));
    } else {
      actualW = srcDims.width;
      actualH = srcDims.height;
    }

    const totalPixels = actualW * actualH;
    if (totalPixels <= 0 || raw.length < totalPixels * 4) {
      throw new Error(`Unexpected RGBA buffer length ${raw.length} for ${actualW}x${actualH}`);
    }

    const remapRange = Math.max(1, 245 - alphaFloor);
    let strippedHazePixels = 0;
    let transparentPixels = 0;
    let solidPixels = 0;

    for (let i = 0; i < totalPixels; i++) {
      const off = i * 4;
      const a = raw[off + 3];
      if (a === 0) {
        raw[off] = 0;
        raw[off + 1] = 0;
        raw[off + 2] = 0;
        transparentPixels++;
      } else if (a < alphaFloor) {
        raw[off] = 0;
        raw[off + 1] = 0;
        raw[off + 2] = 0;
        raw[off + 3] = 0;
        strippedHazePixels++;
        transparentPixels++;
      } else if (a <= 245) {
        const remapped = Math.max(0, Math.min(245, Math.round(((a - alphaFloor) / remapRange) * 245)));
        raw[off + 3] = remapped;
        if (remapped === 0) {
          raw[off] = 0;
          raw[off + 1] = 0;
          raw[off + 2] = 0;
          transparentPixels++;
        } else if (remapped >= 240) {
          solidPixels++;
        }
      } else {
        solidPixels++;
      }
    }

    await fs.writeFile(cleanRawPath, raw.subarray(0, totalPixels * 4));

    await execFileAsync(
      FFMPEG_BIN,
      [
        "-y",
        "-v", "error",
        "-f", "rawvideo",
        "-pix_fmt", "rgba",
        "-s", `${actualW}x${actualH}`,
        "-i", cleanRawPath,
        "-frames:v", "1",
        "-c:v", "png",
        "-pix_fmt", "rgba",
        "-pred", "mixed",
        outPath,
      ],
      { timeout: 60_000, maxBuffer: 16 * 1024 * 1024 },
    );

    const data = await fs.readFile(outPath);
    const transparentPct = Number(((transparentPixels / totalPixels) * 100).toFixed(2));
    const solidPct = Number(((solidPixels / totalPixels) * 100).toFixed(2));

    return {
      data,
      width: actualW,
      height: actualH,
      transparentPct,
      solidPct,
      strippedHazePixels,
    };
  } finally {
    await fs.rm(tmpDir, { recursive: true, force: true }).catch(() => {});
  }
}

/**
 * Encodes an opaque 16:9 scene plate to crisp JPEG (default 1920x1080, -q:v 3) via FFmpeg temp files.
 */
export async function encodeOpaqueJpegBuffer(
  inputBuf: Buffer,
  opts?: { width?: number; height?: number; quality?: number },
): Promise<Buffer> {
  const width = Math.max(2, Math.round(opts?.width ?? 1920));
  const height = Math.max(2, Math.round(opts?.height ?? 1080));
  const quality = Math.max(2, Math.min(31, Math.round(opts?.quality ?? 3)));
  const tmpDir = await fs.mkdtemp(path.join(os.tmpdir(), "meeker-pstory-jpg-"));
  const inPath = path.join(tmpDir, "in.img");
  const outPath = path.join(tmpDir, "out.jpg");

  try {
    await fs.writeFile(inPath, inputBuf);
    await execFileAsync(
      FFMPEG_BIN,
      [
        "-y",
        "-v", "error",
        "-i", inPath,
        "-vf", `scale=${width}:${height}:flags=lanczos,format=yuvj420p`,
        "-frames:v", "1",
        "-q:v", String(quality),
        outPath,
      ],
      { timeout: 60_000, maxBuffer: 16 * 1024 * 1024 },
    );
    return await fs.readFile(outPath);
  } finally {
    await fs.rm(tmpDir, { recursive: true, force: true }).catch(() => {});
  }
}

/**
 * Inspects a PNG buffer's IHDR header and alpha channel statistics.
 * Returns immediately with `{ transparentPct: 0, solidPct: 100 }` if `colorType !== 6 && colorType !== 4`.
 */
export async function inspectPngAlpha(pngBuf: Buffer): Promise<{
  width: number;
  height: number;
  colorType: number;
  hasAlphaChannel: boolean;
  transparentPct: number;
  solidPct: number;
}> {
  const ihdr = parsePngIhdr(pngBuf);
  if (!ihdr) {
    return {
      width: 0,
      height: 0,
      colorType: -1,
      hasAlphaChannel: false,
      transparentPct: 0,
      solidPct: 100,
    };
  }

  const hasAlphaChannel = ihdr.colorType === 6 || ihdr.colorType === 4;
  if (!hasAlphaChannel) {
    return {
      width: ihdr.width,
      height: ihdr.height,
      colorType: ihdr.colorType,
      hasAlphaChannel: false,
      transparentPct: 0,
      solidPct: 100,
    };
  }

  const tmpDir = await fs.mkdtemp(path.join(os.tmpdir(), "meeker-pstory-inspect-"));
  const inPath = path.join(tmpDir, "in.png");
  const rawPath = path.join(tmpDir, "out.rgba");

  try {
    await fs.writeFile(inPath, pngBuf);
    await execFileAsync(
      FFMPEG_BIN,
      [
        "-y",
        "-v", "error",
        "-i", inPath,
        "-frames:v", "1",
        "-f", "rawvideo",
        "-pix_fmt", "rgba",
        rawPath,
      ],
      { timeout: 45_000, maxBuffer: 16 * 1024 * 1024 },
    );
    const raw = await fs.readFile(rawPath);
    const totalPixels = ihdr.width * ihdr.height;
    let transparentPixels = 0;
    let solidPixels = 0;
    const pixelCount = Math.min(totalPixels, Math.floor(raw.length / 4));
    for (let i = 0; i < pixelCount; i++) {
      const a = raw[i * 4 + 3];
      if (a === 0) transparentPixels++;
      else if (a >= 240) solidPixels++;
    }
    const denom = Math.max(1, pixelCount);
    return {
      width: ihdr.width,
      height: ihdr.height,
      colorType: ihdr.colorType,
      hasAlphaChannel: true,
      transparentPct: Number(((transparentPixels / denom) * 100).toFixed(2)),
      solidPct: Number(((solidPixels / denom) * 100).toFixed(2)),
    };
  } finally {
    await fs.rm(tmpDir, { recursive: true, force: true }).catch(() => {});
  }
}

// ---- 2. Report ID, Variant Selection & Security Allowlist Helpers ----------

export function briefParallaxStoryReportIdForItem(actionItemId: string): string {
  return `wp_pstory_${safeSeg(actionItemId, "item")}`.slice(0, 64);
}

export function getParallaxStoryVariant(
  report: WhitePaperReport,
  variantId?: string,
): ParallaxStoryVariant | undefined {
  const variants = report.parallaxStoryVariants || [];
  if (variants.length === 0) return undefined;
  const cleanId = variantId?.trim();
  if (cleanId) {
    return variants.find(v => v.id === cleanId);
  }
  if (report.parallaxStoryActiveVariantId) {
    const active = variants.find(v => v.id === report.parallaxStoryActiveVariantId);
    if (active) return active;
  }
  return variants[variants.length - 1];
}

/**
 * Returns the exact allowlist of declared scene, mid, and near layer asset IDs
 * belonging to a specific ParallaxStoryVariant. Used to lock down both authenticated
 * and public `/r/:token/story/layer/:assetId` routes against path traversal or asset leakage.
 */
export function getAllowedStoryLayerAssetIds(variant: ParallaxStoryVariant): Set<string> {
  const allowed = new Set<string>();
  for (const scene of variant.scenes || []) {
    if (scene.sceneAssetId?.trim()) allowed.add(scene.sceneAssetId.trim());
    if (scene.midAssetId?.trim()) allowed.add(scene.midAssetId.trim());
    if (scene.nearAssetId?.trim()) allowed.add(scene.nearAssetId.trim());
  }
  return allowed;
}

// ---- 3. Scene Storyboard Planning (LLM + Deterministic Fallback) -----------

type CopyPosition = ParallaxStorySceneMeta["copyPosition"];

interface PlannedParallaxScene {
  index: number;
  kicker: string;
  title: string;
  subtitle?: string;
  body: string;
  copyPosition: CopyPosition;
  inkTone: "light" | "dark";
  accentHex: string;
  stats?: Array<{ value: string; label: string }>;
  scenePrompt: string;
  midPrompt: string;
  nearPrompt: string;
}

interface PlannedParallaxStory {
  storyTitle: string;
  storySubtitle?: string;
  worldContinuity: string;
  scenes: PlannedParallaxScene[];
}

function sanitizeHexColor(raw: unknown, fallback: string): string {
  const s = String(raw || "").trim();
  return /^#[0-9a-fA-F]{6}$/.test(s) ? s : fallback;
}

function copyPositionForIndex(index: number, sceneCount: number): CopyPosition {
  if (index === 0) return "cover-sandwiched";
  if (index === sceneCount - 1) return "top-center";
  if (index % 2 === 1) return "left";
  return "right";
}

function clampText(raw: unknown, maxLen: number, fallback = ""): string {
  const cleaned = String(raw ?? "")
    .replace(/\s+/g, " ")
    .trim();
  if (!cleaned) return fallback;
  if (cleaned.length <= maxLen) return cleaned;
  const budget = Math.max(1, maxLen - 1);
  let cutIdx = budget;
  if (cleaned[budget] && !/\s/.test(cleaned[budget])) {
    const lastSpace = cleaned.lastIndexOf(" ", budget);
    if (lastSpace > 0) cutIdx = lastSpace;
  }
  const head = cleaned.slice(0, cutIdx).replace(/[\s,;:(\[/\-–—&]+$/, "").trim();
  return `${head || cleaned.slice(0, budget).trimEnd()}…`;
}

function extractReportBulletsAndHeadings(report: WhitePaperReport): {
  headings: string[];
  sentences: string[];
  metrics: Array<{ value: string; label: string }>;
} {
  const headings: string[] = [];
  const sentences: string[] = [];
  const md = String(report.markdown || "");
  for (const line of md.split(/\r?\n/)) {
    const trimmed = line.trim();
    const h = trimmed.match(/^#{2,3}\s+(?:\d+\.\s*)?(.+)$/);
    if (h?.[1]) {
      const clean = h[1].replace(/[*_`[\]()]/g, "").trim();
      if (clean && !/^visual exhibits|references|sources$/i.test(clean)) {
        headings.push(clean);
      }
      continue;
    }
    if (
      trimmed.length >= 45
      && !trimmed.startsWith("|")
      && !trimmed.startsWith("```")
      && !trimmed.startsWith("![")
      && !trimmed.startsWith("{{")
    ) {
      const plain = trimmed
        .replace(/^[-*>\d.]+\s+/, "")
        .replace(/\*\*([^*]+)\*\*/g, "$1")
        .replace(/\[([^\]]+)\]\([^)]+\)/g, "$1")
        .replace(/\[\d+(?:,\s*\d+)*\]/g, "")
        .replace(/\s+/g, " ")
        .trim();
      if (plain.length >= 40) sentences.push(plain);
    }
  }
  const metrics = (report.keyMetrics || [])
    .filter(m => m?.value && m?.label)
    .map(m => ({
      value: clampText(m.value, 14),
      label: clampText(m.label, 22),
    }));
  return { headings, sentences, metrics };
}

function buildLayerPromptGuidance(
  pos: CopyPosition,
  inkTone: "light" | "dark",
  theme: VisualThemeDefinition,
): { pocketCue: string; midAnchorCue: string; nearAnchorCue: string; atmosphereCue: string } {
  const atmosphereCue = inkTone === "light"
    ? `rich deep atmospheric mood (${theme.darkBgHex} twilight/shadow tones) so crisp light typography reads effortlessly`
    : `luminous airy high-key editorial paper/sky tones (${theme.canvasBgHex} and ${theme.surfaceBgHex}) so crisp dark typography reads effortlessly`;

  switch (pos) {
    case "cover-sandwiched":
      return {
        pocketCue: "calm, uncluttered open atmospheric sky/backdrop pocket across the upper-center 48% of the 16:9 frame so a monumental display title sits cleanly behind midground forms",
        midAnchorCue: "lower-right and bottom-center rising gracefully upward into the middle third so it can partially overlap the bottom baseline of the monumental cover title, leaving the upper-left and upper-center 55% completely transparent",
        nearAnchorCue: "close-to-camera framing silhouette anchored strictly to the far left edge and lower-left corner, leaving >=75% of the frame completely empty and transparent",
        atmosphereCue,
      };
    case "left":
      return {
        pocketCue: "calm, uncluttered negative-space copy pocket covering the entire left 50% of the frame, with all primary visual architecture and focal mass composed on the right half",
        midAnchorCue: "grounded hero midground subject anchored strictly on the right 42% of the frame, leaving the entire left 58% completely empty and transparent",
        nearAnchorCue: "subtle out-of-focus foreground framing element tucked strictly along the far right and bottom-right corner edge, leaving >=75% of the frame completely empty and transparent",
        atmosphereCue,
      };
    case "right":
      return {
        pocketCue: "calm, uncluttered negative-space copy pocket covering the entire right 50% of the frame, with all primary visual architecture and focal mass composed on the left half",
        midAnchorCue: "grounded hero midground subject anchored strictly on the left 42% of the frame, leaving the entire right 58% completely empty and transparent",
        nearAnchorCue: "subtle out-of-focus foreground framing element tucked strictly along the far left and bottom-left corner edge, leaving >=75% of the frame completely empty and transparent",
        atmosphereCue,
      };
    case "top-center":
    default:
      return {
        pocketCue: "expansive calm atmospheric sky/twilight negative-space pocket covering the upper 55% of the frame, with a grounded architectural/landscape horizon resting smoothly along the lower third",
        midAnchorCue: "grounded foreground terrace, architectural parapet, or panoramic horizon silhouette resting along the lower 36% of the frame, leaving the entire upper 64% completely empty and transparent",
        nearAnchorCue: "delicate close-to-camera edge framing tucked strictly into the bottom-left and bottom-right corners, leaving >=78% of the frame completely empty and transparent",
        atmosphereCue,
      };
  }
}

function buildDeterministicFallbackPlan(
  report: WhitePaperReport,
  theme: VisualThemeDefinition,
  sceneCount: number,
): PlannedParallaxStory {
  const { headings, sentences, metrics } = extractReportBulletsAndHeadings(report);
  const defaultInk: "light" | "dark" = theme.isDark ? "light" : "dark";
  const accent = sanitizeHexColor(theme.accentHex, "#0F2942");
  const secondary = sanitizeHexColor(theme.secondaryHex, accent);

  const actDefs = [
    {
      kicker: "COVER · VISUAL FEATURE",
      title: clampText(report.title, 54, "Executive Research Story"),
      subtitle: clampText(report.subtitle || report.abstract, 110),
      body: clampText(report.abstract || sentences[0] || report.query, 210),
      inkTone: theme.isDark ? ("light" as const) : ("light" as const),
      subject: "monumental architectural centerpiece symbolizing the core thesis",
      midSubject: "sculptural architectural centerpiece or iconic emblem",
      nearSubject: "soft foreground architectural frame or foliage silhouette",
    },
    {
      kicker: "01 · CORE FINDING",
      title: clampText(headings[0] || "The Structural Shift", 52),
      body: clampText(sentences[0] || report.abstract, 210),
      inkTone: defaultInk,
      subject: "primary technological or market mechanism in motion",
      midSubject: "crisp isolated physical artifact representing the core mechanism",
      nearSubject: "close foreground optical prism or structural beam edge",
    },
    {
      kicker: "02 · EVIDENCE & TENSION",
      title: clampText(headings[1] || headings[2] || "Where Reality Diverges", 52),
      body: clampText(sentences[1] || sentences[0] || report.abstract, 210),
      inkTone: defaultInk,
      subject: "contrasting forces, scale economics, and engineering trade-offs",
      midSubject: "precision geometric counterweight or engineered focal assembly",
      nearSubject: "subtle close foreground drafting edge or framing silhouette",
    },
    {
      kicker: "03 · HORIZON & OUTLOOK",
      title: clampText(headings[headings.length - 1] || "Strategic Horizon Ahead", 52),
      body: clampText(sentences[sentences.length - 1] || report.abstract, 210),
      inkTone: "light" as const,
      subject: "wide twilight architectural horizon looking toward the next cycle",
      midSubject: "grounded stone/architectural terrace and horizon railing",
      nearSubject: "soft twilight corner framing silhouette",
    },
    {
      kicker: "04 · PLAYBOOK",
      title: clampText(headings[3] || "Execution Priorities", 52),
      body: clampText(sentences[2] || report.abstract, 210),
      inkTone: defaultInk,
      subject: "disciplined execution pathway and modern infrastructure",
      midSubject: "crisp sculptural landmark anchoring the pathway",
      nearSubject: "subtle corner framing element",
    },
  ];

  const scenes: PlannedParallaxScene[] = [];
  for (let i = 0; i < sceneCount; i++) {
    const pos = copyPositionForIndex(i, sceneCount);
    const def = i === sceneCount - 1 ? actDefs[3] : actDefs[i] || actDefs[1];
    const inkTone: "light" | "dark" = pos === "top-center" || pos === "cover-sandwiched"
      ? (theme.isDark ? "light" : (pos === "top-center" ? "light" : defaultInk))
      : defaultInk;
    const cues = buildLayerPromptGuidance(pos, inkTone, theme);
    const pairStart = Math.max(0, (i - 1) * 2);
    const sceneStats = i > 0
      ? metrics.slice(pairStart, pairStart + 2)
      : undefined;

    scenes.push({
      index: i,
      kicker: def.kicker,
      title: def.title,
      ...(i === 0 && def.subtitle ? { subtitle: def.subtitle } : {}),
      body: def.body,
      copyPosition: pos,
      inkTone,
      accentHex: i % 2 === 0 ? accent : secondary,
      ...(sceneStats && sceneStats.length > 0 ? { stats: sceneStats } : {}),
      scenePrompt: [
        `Widescreen 16:9 editorial environmental illustration depicting ${def.subject} for "${report.title}".`,
        `Art direction (${theme.name}): ${theme.slidesArtDirection}`,
        `Palette: canvas ${theme.canvasBgHex}, accent ${accent}, secondary ${secondary}, deep tone ${theme.darkBgHex}.`,
        `Composition: ${cues.pocketCue}; ${cues.atmosphereCue}.`,
        "CRITICAL: Zero embedded text, zero words, zero letters, zero numbers, zero logos, zero watermarks, zero UI chrome.",
      ].join(" "),
      midPrompt: [
        `Using the attached 16:9 scene plate as exact reference for lighting, color palette, lens perspective, and artistic medium, render ONLY an isolated midground foreground element: ${def.midSubject}.`,
        `Placement: ${cues.midAnchorCue}.`,
        "Background MUST be 100% pure alpha transparent everywhere outside the subject. Crisp clean edges, zero rectangular frames, zero drop-shadow boxes, zero text.",
      ].join(" "),
      nearPrompt: [
        `Using the attached 16:9 scene plate as exact reference for lighting, color temperature, and artistic medium, render ONLY a subtle close-to-camera foreground depth framing element: ${def.nearSubject}.`,
        `Placement: ${cues.nearAnchorCue}.`,
        "Background MUST be 100% pure alpha transparent everywhere outside this edge framing element. Never block the center or copy pocket. Zero text, zero borders.",
      ].join(" "),
    });
  }

  return {
    storyTitle: clampText(report.title, 72, "Interactive Visual Story"),
    storySubtitle: report.subtitle ? clampText(report.subtitle, 120) : undefined,
    worldContinuity: `${theme.name} cohesive editorial world in ${theme.canvasBgHex}/${accent}/${secondary}`,
    scenes,
  };
}

async function planParallaxStoryScenes(
  ai: GoogleGenAI,
  report: WhitePaperReport,
  theme: VisualThemeDefinition,
  sceneCount: number,
): Promise<PlannedParallaxStory> {
  const fallback = buildDeterministicFallbackPlan(report, theme, sceneCount);
  const metricsSummary = (report.keyMetrics || [])
    .slice(0, 8)
    .map(m => `- ${m.value}: ${m.label}${m.note ? ` (${m.note})` : ""}`)
    .join("\n");
  const excerpt = String(report.markdown || "").slice(0, 6800);

  const slotSpec = Array.from({ length: sceneCount }, (_, idx) => {
    const pos = copyPositionForIndex(idx, sceneCount);
    const desc = pos === "cover-sandwiched"
      ? `Scene ${idx} (copyPosition="cover-sandwiched"): Monumental Z-sandwiched opening cover. Calm open backdrop pocket in upper-center 48%; grounded z-mid element rising in lower-right to softly overlap the bottom of the cover title; subtle z-near framing on left edge. Include crisp subtitle.`
      : pos === "left"
        ? `Scene ${idx} (copyPosition="left"): Core finding. Calm uncluttered negative space across the LEFT 50%; focal architecture/subject on the RIGHT; grounded z-mid hero element on right side; subtle z-near edge framing on far right corner; include 2 concise grounded stats.`
        : pos === "right"
          ? `Scene ${idx} (copyPosition="right"): Evidence, mechanism, or tension. Calm uncluttered negative space across the RIGHT 50%; focal mass on the LEFT; grounded z-mid element on left side; subtle z-near framing on far left corner; include 2 concise grounded stats.`
          : `Scene ${idx} (copyPosition="top-center"): Synthesis & horizon finale. Expansive calm upper 55% sky/twilight pocket for centered closing synthesis & 2 closing stats; grounded bottom terrace/foreground z-mid along lower third; delicate z-near low-corner framing.`;
    return desc;
  }).join("\n");

  const prompt = [
    "You are an Editorial Art Director & 2.5D Interactive Story Architect (NYT Interactive / Apple Keynote / Stripe Press caliber).",
    `Design a cohesive ${sceneCount}-scene interactive 2.5D Parallax Story grounded STRICTLY in this Meeker research report.`,
    "",
    `VISUAL THEME: ${theme.name} (${theme.isDark ? "dark" : "light"} theme)`,
    `Theme Palette: canvas=${theme.canvasBgHex}, surface=${theme.surfaceBgHex}, dark=${theme.darkBgHex}, accent=${theme.accentHex}, secondary=${theme.secondaryHex}`,
    `Art Direction Medium: ${theme.slidesArtDirection}`,
    "",
    `REPORT TITLE: ${report.title}`,
    report.subtitle ? `REPORT SUBTITLE: ${report.subtitle}` : "",
    `ABSTRACT: ${report.abstract}`,
    metricsSummary ? `VERIFIED KEY METRICS:\n${metricsSummary}` : "",
    `REPORT EXCERPT:\n${excerpt}`,
    "",
    "SCENE ARCHITECTURE (follow exact copyPosition per scene index):",
    slotSpec,
    "",
    "STRICT VISUAL & COPY RULES:",
    "1. Ground every title, body, and stat strictly in facts and numbers from the report above. Never invent statistics.",
    "2. Keep stats ultra-crisp: value <= 14 characters (e.g., '$0.45/M', '58% lower', '450 Wh/kg'), label <= 22 characters.",
    "3. EVERY scenePrompt MUST explicitly forbid embedded text, letters, numbers, watermarks, logos, or UI chrome, and MUST reserve calm uncluttered negative space matching its copyPosition.",
    "4. EVERY midPrompt and nearPrompt will be generated with the scene plate passed as an image reference and native RGBA transparency: describe ONLY the isolated midground/foreground element, its exact edge/anchor placement, and explicitly instruct 100% transparent background with zero frames or text.",
    "5. Choose inkTone ('light' or 'dark') to guarantee effortless high contrast against that scene's copy pocket.",
    "",
    "Return ONLY valid JSON matching:",
    `{
  "storyTitle": "Compelling 4-9 word story title",
  "storySubtitle": "Concise 8-16 word deck subtitle",
  "worldContinuity": "One sentence describing consistent lighting, material palette, and world feel across all scenes",
  "scenes": [
    {
      "index": 0,
      "kicker": "SHORT KICKER",
      "title": "Punchy headline <= 52 chars",
      "subtitle": "Optional cover deck <= 96 chars",
      "body": "Crisp 1-2 sentence insight grounded in the report <= 210 chars",
      "copyPosition": "cover-sandwiched",
      "inkTone": "light",
      "accentHex": "${theme.accentHex}",
      "stats": [{ "value": "58%", "label": "Cost reduction" }],
      "scenePrompt": "Detailed 16:9 opaque background scene plate prompt...",
      "midPrompt": "Detailed isolated transparent z-mid element prompt...",
      "nearPrompt": "Detailed subtle transparent z-near foreground edge framing prompt..."
    }
  ]
}`,
  ].filter(Boolean).join("\n");

  try {
    const res = await withRetry(
      () => ai.models.generateContent({
        model: WHITEPAPER_FAST_MODEL,
        contents: prompt,
        config: {
          responseMimeType: "application/json",
          thinkingConfig: { thinkingLevel: ThinkingLevel.LOW },
          maxOutputTokens: 32_768,
        },
      }),
      { maxAttempts: 2, baseDelayMs: 900, label: "parallax-plan" },
    );

    const parsed = JSON.parse(cleanJsonString(res.text || "{}"));
    if (!parsed || !Array.isArray(parsed.scenes) || parsed.scenes.length < sceneCount) {
      return fallback;
    }

    const accentFallback = sanitizeHexColor(theme.accentHex, "#0F2942");
    const scenes: PlannedParallaxScene[] = [];
    for (let i = 0; i < sceneCount; i++) {
      const raw = parsed.scenes[i] || {};
      const fb = fallback.scenes[i];
      const pos = copyPositionForIndex(i, sceneCount);
      const inkTone: "light" | "dark" =
        raw.inkTone === "light" || raw.inkTone === "dark" ? raw.inkTone : fb.inkTone;
      const cues = buildLayerPromptGuidance(pos, inkTone, theme);

      const rawStats = Array.isArray(raw.stats)
        ? raw.stats
            .filter((s: any) => s && typeof s.value === "string" && typeof s.label === "string" && s.value.trim() && s.label.trim())
            .slice(0, 2)
            .map((s: any) => ({
              value: clampText(s.value, 14),
              label: clampText(s.label, 22),
            }))
        : [];
      const finalStats = i === 0
        ? undefined
        : (rawStats.length > 0 ? rawStats : fb.stats);

      const baseScenePrompt = String(raw.scenePrompt || "").trim();
      const baseMidPrompt = String(raw.midPrompt || "").trim();
      const baseNearPrompt = String(raw.nearPrompt || "").trim();

      const scenePrompt = baseScenePrompt.length >= 40
        ? `${baseScenePrompt} Visual theme (${theme.name}): ${theme.slidesArtDirection}. ${cues.pocketCue}; ${cues.atmosphereCue}. CRITICAL: zero embedded text, letters, numbers, logos, or watermarks.`
        : fb.scenePrompt;

      const midPrompt = baseMidPrompt.length >= 30
        ? `Using the attached 16:9 scene plate as exact lighting, palette, and artistic style reference: ${baseMidPrompt} Placement: ${cues.midAnchorCue}. Render on a 100% pure transparent alpha background with crisp clean edges, zero rectangular frames, zero text.`
        : fb.midPrompt;

      const nearPrompt = baseNearPrompt.length >= 25
        ? `Using the attached 16:9 scene plate as exact lighting, color temperature, and artistic style reference: ${baseNearPrompt} Placement: ${cues.nearAnchorCue}. Render on a 100% pure transparent alpha background, leaving at least 72% completely transparent. Never obscure the center or text zone. Zero text, zero borders.`
        : fb.nearPrompt;

      scenes.push({
        index: i,
        kicker: clampText(raw.kicker, 34, fb.kicker).toUpperCase(),
        title: clampText(raw.title, 60, fb.title),
        ...(i === 0 && (raw.subtitle || fb.subtitle)
          ? { subtitle: clampText(raw.subtitle || fb.subtitle, 120) }
          : {}),
        body: clampText(raw.body, 230, fb.body),
        copyPosition: pos,
        inkTone,
        accentHex: sanitizeHexColor(raw.accentHex, accentFallback),
        ...(finalStats && finalStats.length > 0 ? { stats: finalStats } : {}),
        scenePrompt,
        midPrompt,
        nearPrompt,
      });
    }

    return {
      storyTitle: clampText(parsed.storyTitle, 76, fallback.storyTitle),
      storySubtitle: parsed.storySubtitle ? clampText(parsed.storySubtitle, 130) : fallback.storySubtitle,
      worldContinuity: clampText(parsed.worldContinuity, 220, fallback.worldContinuity),
      scenes,
    };
  } catch (err: any) {
    console.warn("[parallax-studio] Scene planner fallback triggered:", String(err?.message || err).slice(0, 160));
    return fallback;
  }
}

// ---- 4. Bounded Concurrency & Variant Persistence Helpers ------------------

async function runWithConcurrency<T, R>(
  items: T[],
  limit: number,
  worker: (item: T, index: number) => Promise<R>,
): Promise<R[]> {
  const results = new Array<R>(items.length);
  let cursor = 0;
  const maxWorkers = Math.max(1, Math.min(limit, items.length));
  await Promise.all(
    Array.from({ length: maxWorkers }, async () => {
      while (cursor < items.length) {
        const idx = cursor++;
        results[idx] = await worker(items[idx], idx);
      }
    }),
  );
  return results;
}

function appendParallaxStoryVariant(
  report: WhitePaperReport,
  newVariant: ParallaxStoryVariant,
  maxVariants = MAX_PARALLAX_STORY_VARIANTS,
): { nextVariants: ParallaxStoryVariant[]; droppedVariants: ParallaxStoryVariant[] } {
  const existing = [...(report.parallaxStoryVariants || [])];
  const deduped = existing.filter(v => v.id !== newVariant.id);
  const combined = [...deduped, newVariant];
  if (combined.length <= maxVariants) {
    return { nextVariants: combined, droppedVariants: [] };
  }
  const dropCount = combined.length - maxVariants;
  return {
    nextVariants: combined.slice(dropCount),
    droppedVariants: combined.slice(0, dropCount),
  };
}

function findMatchingParallaxStoryVariant(
  report: WhitePaperReport,
  visualThemeId: string,
): ParallaxStoryVariant | undefined {
  const target = normalizeVisualThemeId(visualThemeId) || visualThemeId;
  const variants = report.parallaxStoryVariants || [];
  for (let i = variants.length - 1; i >= 0; i--) {
    const v = variants[i];
    const vTheme = normalizeVisualThemeId(v.visualThemeId) || v.visualThemeId;
    if (vTheme === target && v.scenes.length > 0) {
      return v;
    }
  }
  return undefined;
}

async function mirrorParallaxStoryStateToActionItem(
  store: DataStore,
  userId: string,
  actionItemId: string | undefined,
  patch: Partial<ActionItemRecord>,
): Promise<void> {
  if (!actionItemId || typeof store.updateActionItem !== "function") return;
  try {
    const updated = await store.updateActionItem(userId, actionItemId, patch);
    if (updated) {
      emitUserSyncEvent(userId, { type: "action_upsert", item: updated });
    }
  } catch (err: any) {
    console.warn("[parallax-studio] Action item mirror failed:", String(err?.message || err).slice(0, 120));
  }
}

// ---- 5. Main Studio Generator ----------------------------------------------

async function runParallaxStoryPipeline(opts: {
  store: DataStore;
  userId: string;
  report: WhitePaperReport;
  style: ReportStyle;
  theme: VisualThemeDefinition;
  sceneCount: number;
  jobKey: string;
  runId: string;
}): Promise<void> {
  const { store, userId, style, theme, sceneCount, jobKey, runId } = opts;
  let current = { ...opts.report };
  const variantId = `ps_${crypto.randomUUID().replace(/-/g, "").slice(0, 10)}`;

  const reg = registerStudioJob({
    kind: "parallax_story" as unknown as StudioJobKind,
    userId,
    reportId: current.id,
    actionItemId: current.actionItemId || undefined,
    label: `${theme.shortName} 2.5D parallax story`,
  });

  const isSuperseded = () => {
    const active = activeStoryJobs.get(jobKey);
    return Boolean(active && active.runId !== runId);
  };

  const checkpoint = async (
    status: WhitePaperParallaxStoryStatus,
    stage: string,
    progress: number,
    extra: Partial<WhitePaperReport> = {},
  ): Promise<boolean> => {
    if (isSuperseded()) return false;
    reg.touch();
    const saved = await store.updateWhitePaperReport(userId, current.id, latest => ({
      ...latest,
      ...extra,
      parallaxStoryStatus: status,
      parallaxStoryStage: stage,
      parallaxStoryProgress: progress,
      parallaxStoryStyle: style,
      parallaxStoryThemeId: theme.id,
      updatedAt: new Date().toISOString(),
    }));
    if (!saved) return false;
    current = saved;
    emitUserSyncEvent(userId, { type: "report_update", report: current });
    await mirrorParallaxStoryStateToActionItem(store, userId, current.actionItemId, {
      parallaxStoryStatus: status,
      ...(extra.parallaxStoryVariants !== undefined
        ? { parallaxStoryCount: extra.parallaxStoryVariants.length }
        : {}),
    });
    return true;
  };

  try {
    const ai = createGenAIClient();

    // Stage 1: Curated scene planning via Gemini 3.8 Flash
    if (!(await checkpoint("planning", `Choreographing ${sceneCount} 2.5D parallax scenes (${theme.shortName})...`, 12))) {
      return;
    }
    const plan = await planParallaxStoryScenes(ai, current, theme, sceneCount);
    if (isSuperseded()) return;

    // Stage 2 & 3: Render z-scene base plates & reference-conditioned transparent layers under semaphore
    const renderStats = STUDIO_RENDER_SEMAPHORE.stats();
    if (renderStats.active >= renderStats.maxConcurrent) {
      if (!(await checkpoint("rendering", "Waiting for Studio render slot...", 18))) {
        return;
      }
    }

    const builtScenes = await STUDIO_RENDER_SEMAPHORE.withPermit(async () => {
      reg.touch();
      if (!(await checkpoint(
        "rendering",
        `Painting ${plan.scenes.length} high-res ${theme.shortName} base plates...`,
        24,
        { parallaxStoryTitle: plan.storyTitle },
      ))) {
        return null;
      }

      // 2a. Generate opaque z-scene plates with 2-way bounded concurrency + PaperViz Vision Critic
      let platesDone = 0;
      const storyQaEntries: VisualQaSummary[] = [];
      const renderedPlates = await runWithConcurrency(plan.scenes, 2, async (scene) => {
        if (isSuperseded()) return null;
        reg.touch();
        const pvPlate = await runPaperVizPipeline({
          ai,
          title: scene.title,
          communicativeIntent: `${scene.kicker}: ${scene.title} — ${scene.body.slice(0, 180)}`,
          draftPrompt: scene.scenePrompt,
          palette: {
            canvasHex: theme.canvasBgHex,
            surfaceHex: theme.surfaceBgHex,
            inkHex: theme.inkHex,
            accentHex: scene.accentHex || theme.accentHex,
            secondaryHex: theme.secondaryHex,
            isDark: scene.inkTone === "light",
            styleName: theme.name,
          },
          surfaceRule: "Full-bleed 16:9 cinematic backdrop plate with clean atmospheric negative space for foreground overlay and ZERO baked-in text, letters, numbers, borders, or watermarks.",
          aspectRatio: "16:9",
          mode: "cover",
          runPlanner: false,
          runStylist: false,
          maxCriticRounds: 2,
          earlyStopScore: 85,
          fastModel: WHITEPAPER_FAST_MODEL,
          renderImage: async ({ prompt, referenceImage }) =>
            withRetry(
              () => generateImageWithGoogleModel(
                ai,
                prompt,
                WHITEPAPER_IMAGE_MODEL,
                "16:9",
                "2K",
                {
                  background: "OPAQUE",
                  outputMimeType: "image/png",
                  ...(referenceImage ? { referenceImages: [referenceImage] } : {}),
                },
              ),
              { maxAttempts: 2, baseDelayMs: 1200, label: `parallax-scene-${scene.index}` },
            ),
        });
        storyQaEntries.push(buildVisualQaSummaryFromPipeline(pvPlate, "paperviz"));

        const sceneAssetId = `pstory-${variantId}-s${scene.index}-scene`;
        const jpegBuf = await encodeOpaqueJpegBuffer(pvPlate.data, {
          width: 1920,
          height: 1080,
          quality: 3,
        });
        await store.saveWhitePaperAssetBlob(userId, current.id, {
          assetId: sceneAssetId,
          fileName: `${sceneAssetId}.jpg`,
          mimeType: "image/jpeg",
          data: jpegBuf,
        });

        platesDone++;
        const pct = 24 + Math.round((platesDone / plan.scenes.length) * 28);
        await checkpoint(
          "rendering",
          `Rendered & QA-checked scene plate ${platesDone}/${plan.scenes.length}...`,
          pct,
        );

        return {
          scene,
          sceneAssetId,
          refData: pvPlate.data,
          refMimeType: pvPlate.mimeType || "image/png",
        };
      });

      if (isSuperseded()) return null;

      // 2b. For each scene, generate reference-conditioned z-mid & z-near in parallel (2-way bounded)
      const finalScenes: ParallaxStorySceneMeta[] = [];
      for (let i = 0; i < renderedPlates.length; i++) {
        const plate = renderedPlates[i];
        if (!plate || isSuperseded()) return null;
        reg.touch();

        const renderTransparentPlane = async (
          layerRole: "mid" | "near",
          layerPrompt: string,
        ): Promise<string | undefined> => {
          try {
            const generated = layerRole === "near"
              ? await (async () => {
                  const pvCutout = await runPaperVizPipeline({
                    ai,
                    title: `${plate.scene.title} (${layerRole} cutout)`,
                    communicativeIntent: `Isolated foreground subject cutout for "${plate.scene.title}" floating over a 2.5D parallax backdrop`,
                    draftPrompt: layerPrompt,
                    palette: {
                      canvasHex: theme.canvasBgHex,
                      inkHex: theme.inkHex,
                      accentHex: plate.scene.accentHex || theme.accentHex,
                      secondaryHex: theme.secondaryHex,
                      isDark: plate.scene.inkTone === "light",
                      styleName: theme.name,
                    },
                    surfaceRule: "Isolated crisp silhouette on a pure transparent alpha background with zero rectangular border, zero floor shadow, and ZERO text, letters, numbers, or watermarks.",
                    aspectRatio: "16:9",
                    mode: "cover",
                    runPlanner: false,
                    runStylist: false,
                    maxCriticRounds: 2,
                    earlyStopScore: 84,
                    fastModel: WHITEPAPER_FAST_MODEL,
                    renderImage: async ({ prompt, referenceImage }) =>
                      withRetry(
                        () => generateImageWithGoogleModel(
                          ai,
                          prompt,
                          WHITEPAPER_IMAGE_MODEL,
                          "16:9",
                          "2K",
                          {
                            background: "TRANSPARENT",
                            outputMimeType: "image/png",
                            referenceImages: referenceImage
                              ? [{ data: plate.refData, mimeType: plate.refMimeType }, referenceImage]
                              : [{ data: plate.refData, mimeType: plate.refMimeType }],
                          },
                        ),
                        { maxAttempts: 2, baseDelayMs: 1200, label: `parallax-${layerRole}-${plate.scene.index}` },
                      ),
                  });
                  storyQaEntries.push(buildVisualQaSummaryFromPipeline(pvCutout, "paperviz"));
                  return { data: pvCutout.data, mimeType: pvCutout.mimeType };
                })()
              : await withRetry(
                  () => generateImageWithGoogleModel(
                    ai,
                    layerPrompt,
                    WHITEPAPER_IMAGE_MODEL,
                    "16:9",
                    "2K",
                    {
                      background: "TRANSPARENT",
                      outputMimeType: "image/png",
                      referenceImages: [{ data: plate.refData, mimeType: plate.refMimeType }],
                    },
                  ),
                  { maxAttempts: 2, baseDelayMs: 1200, label: `parallax-${layerRole}-${plate.scene.index}` },
                );

            const cleaned = await cleanRgbaPngBuffer(generated.data, {
              width: 1920,
              height: 1080,
              alphaFloor: 20,
            });

            if (cleaned.transparentPct < MIN_LAYER_TRANSPARENT_PCT || cleaned.solidPct < MIN_LAYER_SOLID_PCT) {
              console.warn(
                `[parallax-studio] Skipping scene ${plate.scene.index} z-${layerRole}: failed alpha gate (transparent=${cleaned.transparentPct}%, solid=${cleaned.solidPct}%)`,
              );
              return undefined;
            }

            const layerAssetId = `pstory-${variantId}-s${plate.scene.index}-${layerRole}`;
            await store.saveWhitePaperAssetBlob(userId, current.id, {
              assetId: layerAssetId,
              fileName: `${layerAssetId}.png`,
              mimeType: "image/png",
              data: cleaned.data,
            });
            return layerAssetId;
          } catch (layerErr: any) {
            console.warn(
              `[parallax-studio] Skipping scene ${plate.scene.index} z-${layerRole} after error:`,
              String(layerErr?.message || layerErr).slice(0, 140),
            );
            return undefined;
          }
        };

        const [midAssetId, nearAssetId] = await Promise.all([
          renderTransparentPlane("mid", plate.scene.midPrompt),
          renderTransparentPlane("near", plate.scene.nearPrompt),
        ]);

        // Release raw 2K PNG buffer reference promptly to keep memory bounded
        (renderedPlates as any)[i] = null;

        const planeCount = 1 + (midAssetId ? 1 : 0) + (nearAssetId ? 1 : 0);
        finalScenes.push({
          id: `scene_${plate.scene.index}`,
          index: plate.scene.index,
          kicker: plate.scene.kicker,
          title: plate.scene.title,
          ...(plate.scene.subtitle ? { subtitle: plate.scene.subtitle } : {}),
          body: plate.scene.body,
          copyPosition: plate.scene.copyPosition,
          inkTone: plate.scene.inkTone,
          accentHex: plate.scene.accentHex,
          ...(plate.scene.stats && plate.scene.stats.length > 0 ? { stats: plate.scene.stats } : {}),
          sceneAssetId: plate.sceneAssetId,
          ...(midAssetId ? { midAssetId } : {}),
          ...(nearAssetId ? { nearAssetId } : {}),
          planeCount,
        });

        const pct = 54 + Math.round(((i + 1) / plan.scenes.length) * 38);
        await checkpoint(
          "rendering",
          `Composited depth layers for scene ${i + 1}/${plan.scenes.length} (${planeCount} planes)...`,
          pct,
        );
      }

      return { scenes: finalScenes, qa: aggregateVisualQaSummaries(storyQaEntries, "paperviz") };
    });

    if (!builtScenes || builtScenes.scenes.length === 0 || isSuperseded()) return;
    const { scenes: renderedStoryScenes, qa: storyQa } = builtScenes;

    // Stage 4: Persist variant, evict oldest variants beyond cap (6), notify user
    const latestBeforeComplete = (await store.getWhitePaperReport(userId, current.id)) || current;
    const completedAt = new Date().toISOString();
    const layerCount = renderedStoryScenes.reduce((sum, s) => sum + s.planeCount, 0);
    const thumbnailAssetId = renderedStoryScenes[0]?.sceneAssetId;

    const newVariant: ParallaxStoryVariant = {
      id: variantId,
      title: plan.storyTitle,
      ...(plan.storySubtitle ? { subtitle: plan.storySubtitle } : {}),
      style,
      visualThemeId: theme.id,
      visualThemeName: theme.name,
      sceneCount: renderedStoryScenes.length,
      layerCount,
      scenes: renderedStoryScenes,
      ...(thumbnailAssetId ? { thumbnailAssetId } : {}),
      ...(storyQa ? { qa: storyQa } : {}),
      createdAt: completedAt,
    };

    const { nextVariants, droppedVariants } = appendParallaxStoryVariant(latestBeforeComplete, newVariant);
    if (droppedVariants.length > 0 && typeof store.deleteWhitePaperAssetBlob === "function") {
      const assetsToDelete = droppedVariants.flatMap(v => Array.from(getAllowedStoryLayerAssetIds(v)));
      await Promise.all(
        assetsToDelete.map(assetId =>
          store.deleteWhitePaperAssetBlob(userId, current.id, assetId).catch(() => {}),
        ),
      );
    }

    const readyStage = `${theme.shortName} 2.5D story ready (${renderedStoryScenes.length} scenes · ${layerCount} depth planes)`;
    await checkpoint("completed", readyStage, 100, {
      parallaxStoryTitle: newVariant.title,
      parallaxStorySceneCount: newVariant.sceneCount,
      parallaxStoryLayerCount: newVariant.layerCount,
      parallaxStoryThumbnailAssetId: newVariant.thumbnailAssetId,
      parallaxStoryActiveVariantId: newVariant.id,
      parallaxStoryVariants: nextVariants,
      parallaxStoryError: undefined,
    });

    console.log(
      `[parallax-studio] Completed 2.5D story for ${current.id}: variant=${variantId}, theme=${theme.id}, scenes=${renderedStoryScenes.length}, planes=${layerCount}`,
    );

    emitAdkEvent(
      createEvent({
        author: "parallax_studio",
        invocationId: `parallax-${current.id}`,
        content: {
          role: "model",
          parts: [{
            text: `Created ${theme.name} 2.5D Parallax Story "${newVariant.title}" (${renderedStoryScenes.length} scenes, ${layerCount} depth planes)`,
          }],
        },
        actions: createEventActions({
          stateDelta: {
            reportId: current.id,
            variantId,
            visualThemeId: theme.id,
            visualThemeName: theme.name,
            sceneCount: renderedStoryScenes.length,
            layerCount,
            variantCount: nextVariants.length,
          },
        }),
      }),
      userId,
    );

    void notifyUserJobCompletePush(store, userId, {
      title: "2.5D Parallax Story Ready",
      subtitle: newVariant.title.slice(0, 100),
      body: `${theme.name} · ${renderedStoryScenes.length} scenes across ${layerCount} interactive depth planes.`,
      deepLink: `meeker://research?id=${encodeURIComponent(current.actionItemId || current.id)}`,
      threadId: "meeker-parallax-story",
      category: "MEEKER_PARALLAX_STORY",
    });
  } catch (err: any) {
    const msg = String(err?.message || "2.5D parallax story generation failed").slice(0, 280);
    console.warn(`[parallax-studio] Failed for ${current.id}:`, msg);
    await checkpoint("failed", "2.5D parallax story failed", 0, {
      parallaxStoryError: msg,
    });
  } finally {
    reg.finish();
  }
}

export async function generateParallaxStoryForReport(opts: {
  store: DataStore;
  userId: string;
  reportId: string;
  style?: ReportStyle;
  visualThemeId?: string;
  forceRegenerate?: boolean;
  sceneCount?: number;
}): Promise<{ report: WhitePaperReport; status: string; variantId?: string; cached?: boolean }> {
  const { store, userId, reportId, forceRegenerate } = opts;

  const report = await store.getWhitePaperReport(userId, reportId);
  if (!report) {
    throw new Error("White paper report not found");
  }
  if (report.status !== "completed" && (report.markdown || "").trim().length < 40) {
    throw new Error("Wait until the research report finishes generating before creating a 2.5D parallax story.");
  }

  const prefs = await store.getPreferences(userId).catch(() => null);
  const explicitTheme = getVisualThemeById(opts.visualThemeId);
  const style = normalizeReportStyle(
    opts.style || explicitTheme?.baseStyle || report.parallaxStoryStyle || report.style || prefs?.reportStyle,
  );
  const resolvedThemeId =
    normalizeVisualThemeId(opts.visualThemeId)
    || normalizeVisualThemeId(report.parallaxStoryThemeId)
    || normalizeVisualThemeId(prefs?.defaultInfographicThemeId)
    || resolveVisualTheme(undefined, style).id;
  const theme = resolveVisualTheme(resolvedThemeId, style);
  const sceneCount = Math.max(3, Math.min(5, Math.round(opts.sceneCount ?? 4)));

  // 1. Check existing cached variant matching visualThemeId when !forceRegenerate
  if (!forceRegenerate) {
    const matched = findMatchingParallaxStoryVariant(report, theme.id);
    if (matched) {
      const probeAssetId = matched.thumbnailAssetId || matched.scenes[0]?.sceneAssetId;
      const existingAsset = probeAssetId
        ? await store.openWhitePaperAssetStream(userId, reportId, probeAssetId).catch(() => null)
        : null;
      if (existingAsset && existingAsset.byteSize > 0) {
        if (
          report.parallaxStoryStatus === "completed"
          && report.parallaxStoryActiveVariantId === matched.id
          && (normalizeVisualThemeId(report.parallaxStoryThemeId) || report.parallaxStoryThemeId) === matched.visualThemeId
        ) {
          return { report, status: "completed", variantId: matched.id, cached: true };
        }
        const matchedTheme = resolveVisualTheme(matched.visualThemeId, matched.style);
        const switched = (await store.updateWhitePaperReport(userId, reportId, cur => ({
          ...cur,
          parallaxStoryStatus: "completed",
          parallaxStoryProgress: 100,
          parallaxStoryStage: `${matchedTheme.shortName} 2.5D story ready (${matched.sceneCount} scenes · ${matched.layerCount} depth planes)`,
          parallaxStoryStyle: matched.style,
          parallaxStoryThemeId: matched.visualThemeId,
          parallaxStoryTitle: matched.title,
          parallaxStorySceneCount: matched.sceneCount,
          parallaxStoryLayerCount: matched.layerCount,
          parallaxStoryThumbnailAssetId: matched.thumbnailAssetId,
          parallaxStoryActiveVariantId: matched.id,
          parallaxStoryError: undefined,
          updatedAt: new Date().toISOString(),
        }))) || report;
        emitUserSyncEvent(userId, { type: "report_update", report: switched });
        await mirrorParallaxStoryStateToActionItem(store, userId, switched.actionItemId, {
          parallaxStoryStatus: "completed",
          parallaxStoryCount: (switched.parallaxStoryVariants || []).length,
        });
        return { report: switched, status: "completed", variantId: matched.id, cached: true };
      }
    }
  }

  // 2. Deduplicate in-flight jobs per (userId, reportId)
  const jobKey = `${userId}::${reportId}::parallax_story`;
  const signature = `${theme.id}|${style}|${sceneCount}`;
  const active = activeStoryJobs.get(jobKey);
  if (!forceRegenerate && active && active.signature === signature) {
    return { report, status: report.parallaxStoryStatus || "queued" };
  }

  // 3. Persist initial queued state immediately and launch background work
  const now = new Date().toISOString();
  const queued = (await store.updateWhitePaperReport(userId, reportId, cur => ({
    ...cur,
    parallaxStoryStatus: "queued",
    parallaxStoryProgress: 5,
    parallaxStoryStage: `Queued ${theme.shortName} 2.5D parallax story (${sceneCount} scenes)...`,
    parallaxStoryStyle: style,
    parallaxStoryThemeId: theme.id,
    parallaxStoryError: undefined,
    updatedAt: now,
  }))) || report;

  emitUserSyncEvent(userId, { type: "report_update", report: queued });
  await mirrorParallaxStoryStateToActionItem(store, userId, queued.actionItemId, {
    parallaxStoryStatus: "queued",
    parallaxStoryCount: (queued.parallaxStoryVariants || []).length,
  });

  const runId = crypto.randomBytes(6).toString("hex");
  const promise = runParallaxStoryPipeline({
    store,
    userId,
    report: queued,
    style,
    theme,
    sceneCount,
    jobKey,
    runId,
  })
    .catch(err => console.error("[parallax-studio] Uncaught job failure:", err))
    .finally(() => {
      const cur = activeStoryJobs.get(jobKey);
      if (cur?.runId === runId) activeStoryJobs.delete(jobKey);
    });

  activeStoryJobs.set(jobKey, { promise, signature, runId });
  return { report: queued, status: "queued" };
}

// ---- 6. Self-Contained Interactive 2.5D Parallax HTML Renderer -------------

function escapeHtml(s: string): string {
  return String(s ?? "")
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&#39;");
}

function safeHrefUrl(raw?: string): string | null {
  if (!raw) return null;
  const trimmed = raw.trim();
  if (!trimmed) return null;
  if (trimmed.startsWith("/") && !trimmed.startsWith("//")) {
    return trimmed;
  }
  try {
    const u = new URL(trimmed);
    if (u.protocol === "https:" || u.protocol === "http:") {
      return u.toString();
    }
  } catch {
    return null;
  }
  return null;
}

export function renderParallaxStoryHTML(opts: {
  report: WhitePaperReport;
  variant: ParallaxStoryVariant;
  layerUrlForAsset: (assetId: string, isOpaqueScene: boolean) => string;
  cspNonce: string;
  embeddedIOS?: boolean;
  backUrl?: string;
}): string {
  const { report, variant, layerUrlForAsset, cspNonce, embeddedIOS = false } = opts;
  const theme = resolveVisualTheme(variant.visualThemeId, variant.style || report.style);
  const safeNonce = escapeHtml(cspNonce);
  const safeBackUrl = safeHrefUrl(opts.backUrl);
  const storyTitle = escapeHtml(variant.title || report.title || "Meeker 2.5D Story");
  const scenes = variant.scenes || [];
  const totalScenes = Math.max(1, scenes.length);
  const pageBg = sanitizeHexColor(theme.darkBgHex, "#0B1020");
  const defaultAccent = sanitizeHexColor(theme.accentHex, "#0284C7");

  const renderCopyBlock = (scene: ParallaxStorySceneMeta, isCover: boolean): string => {
    const kicker = escapeHtml(scene.kicker || "");
    const title = escapeHtml(scene.title || "");
    const subtitle = scene.subtitle ? escapeHtml(scene.subtitle) : "";
    const body = escapeHtml(scene.body || "");
    const statsHtml = (scene.stats || [])
      .slice(0, 2)
      .map(st =>
        `<div class="stat-card"><div class="stat-val">${escapeHtml(st.value)}</div><div class="stat-lbl">${escapeHtml(st.label)}</div></div>`,
      )
      .join("");

    if (isCover) {
      return [
        `<div class="copy-layer copy-cover-sandwiched" data-role="title-sandwich">`,
        kicker ? `<div class="kicker">${kicker}</div>` : "",
        `<h1 class="cover-headline">${title}</h1>`,
        subtitle ? `<p class="cover-subtitle">${subtitle}</p>` : "",
        `</div>`,
      ].join("");
    }

    return [
      `<div class="copy-layer copy-${escapeHtml(scene.copyPosition)}" data-role="copy">`,
      kicker ? `<div class="kicker">${kicker}</div>` : "",
      `<h2 class="scene-headline">${title}</h2>`,
      body ? `<p class="scene-body">${body}</p>` : "",
      statsHtml ? `<div class="stats-row">${statsHtml}</div>` : "",
      `</div>`,
    ].join("");
  };

  const sceneSectionsHtml = scenes
    .map((scene, idx) => {
      const accent = sanitizeHexColor(scene.accentHex, defaultAccent);
      const inkClass = scene.inkTone === "dark" ? "ink-dark" : "ink-light";
      const posClass = `pos-${scene.copyPosition}`;
      const isCover = idx === 0 && scene.copyPosition === "cover-sandwiched";
      const sceneUrl = escapeHtml(layerUrlForAsset(scene.sceneAssetId, true));
      const midUrl = scene.midAssetId ? escapeHtml(layerUrlForAsset(scene.midAssetId, false)) : "";
      const nearUrl = scene.nearAssetId ? escapeHtml(layerUrlForAsset(scene.nearAssetId, false)) : "";

      return [
        `<section class="scene ${inkClass} ${posClass}${idx === 0 ? " is-active" : ""}" data-scene-index="${idx}" style="--accent:${accent}" aria-label="${escapeHtml(scene.title || `Scene ${idx + 1}`)}">`,
        `<div class="plane layer-scene" data-plane="scene"><img src="${sceneUrl}" alt="" decoding="async"${idx === 0 ? ` fetchpriority="high"` : ` loading="eager"`}></div>`,
        `<div class="layer-scrim scrim-${escapeHtml(scene.copyPosition)}"></div>`,
        isCover ? renderCopyBlock(scene, true) : "",
        midUrl
          ? `<div class="plane layer-mid" data-plane="mid"><img src="${midUrl}" alt="" decoding="async"></div>`
          : "",
        nearUrl
          ? `<div class="plane layer-near" data-plane="near"><img src="${nearUrl}" alt="" decoding="async"></div>`
          : "",
        !isCover ? renderCopyBlock(scene, false) : "",
        `</section>`,
      ].join("");
    })
    .join("\n");

  const railDotsHtml = scenes
    .map((scene, idx) =>
      `<button type="button" class="rail-dot${idx === 0 ? " is-current" : ""}" data-goto="${idx}" aria-label="Go to scene ${idx + 1}: ${escapeHtml(scene.title)}"${idx === 0 ? ` aria-current="step"` : ""}></button>`,
    )
    .join("");

  const backPillHtml = safeBackUrl
    ? `<a class="ctrl-pill back-pill" href="${escapeHtml(safeBackUrl)}">← Full Report</a>`
    : "";

  const iosClass = embeddedIOS ? " embedded-ios" : "";

  return `<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
<meta name="color-scheme" content="dark light">
<title>${storyTitle} — 2.5D Parallax Story</title>
<style>
:root{
  --bg:${pageBg};
  --accent:${defaultAccent};
  --safe-t:env(safe-area-inset-top,0px);
  --safe-b:env(safe-area-inset-bottom,0px);
  --safe-l:env(safe-area-inset-left,0px);
  --safe-r:env(safe-area-inset-right,0px);
  --font-display:'New York','Iowan Old Style','Palatino Linotype',Georgia,serif;
  --font-sans:-apple-system,BlinkMacSystemFont,'SF Pro Display','Inter','Segoe UI',system-ui,sans-serif;
  --font-mono:'SF Mono',ui-monospace,Menlo,Consolas,monospace;
}
*,*::before,*::after{box-sizing:border-box}
html,body{
  margin:0;padding:0;width:100%;height:100%;overflow:hidden;
  background:var(--bg);color:#f8fafc;
  font-family:var(--font-sans);
  -webkit-font-smoothing:antialiased;
  touch-action:none;
  user-select:none;
  -webkit-user-select:none;
}
.stage{
  position:fixed;inset:0;width:100vw;height:100dvh;overflow:hidden;
  background:var(--bg);
}
.scene{
  position:absolute;inset:0;width:100%;height:100%;
  opacity:0;pointer-events:none;will-change:opacity;
  overflow:hidden;
}
.scene[data-scene-index="0"]{opacity:1}
.scene.is-active{pointer-events:auto}
.plane{
  position:absolute;inset:-6%;width:112%;height:112%;
  will-change:transform,opacity;
  pointer-events:none;
}
.plane img{
  display:block;width:100%;height:100%;
  object-fit:cover;object-position:center center;
  pointer-events:none;-webkit-user-drag:none;
}
.layer-scene{z-index:1}
.layer-scrim{position:absolute;inset:0;z-index:2;pointer-events:none}
.copy-cover-sandwiched{z-index:3}
.layer-mid{z-index:4;transition:opacity 320ms ease}
.layer-near{z-index:5;transition:opacity 320ms ease}
.copy-layer:not(.copy-cover-sandwiched){z-index:6}

.stage.flat-mode .layer-mid,
.stage.flat-mode .layer-near{
  opacity:0 !important;
}

/* Contrast-safe translucent legibility cushions per copy pocket & ink tone */
.ink-light .scrim-cover-sandwiched{
  background:radial-gradient(ellipse 84% 58% at 50% 34%,rgba(8,12,24,0.62) 0%,rgba(8,12,24,0.28) 54%,rgba(8,12,24,0) 88%);
}
.ink-dark .scrim-cover-sandwiched{
  background:radial-gradient(ellipse 84% 58% at 50% 34%,rgba(252,250,245,0.78) 0%,rgba(252,250,245,0.34) 56%,rgba(252,250,245,0) 88%);
}
.ink-light .scrim-left{
  background:linear-gradient(90deg,rgba(8,12,24,0.78) 0%,rgba(8,12,24,0.52) 44%,rgba(8,12,24,0.08) 72%,rgba(8,12,24,0) 100%);
}
.ink-dark .scrim-left{
  background:linear-gradient(90deg,rgba(252,250,245,0.88) 0%,rgba(252,250,245,0.64) 44%,rgba(252,250,245,0.12) 72%,rgba(252,250,245,0) 100%);
}
.ink-light .scrim-right{
  background:linear-gradient(270deg,rgba(8,12,24,0.78) 0%,rgba(8,12,24,0.52) 44%,rgba(8,12,24,0.08) 72%,rgba(8,12,24,0) 100%);
}
.ink-dark .scrim-right{
  background:linear-gradient(270deg,rgba(252,250,245,0.88) 0%,rgba(252,250,245,0.64) 44%,rgba(252,250,245,0.12) 72%,rgba(252,250,245,0) 100%);
}
.ink-light .scrim-top-center{
  background:linear-gradient(180deg,rgba(8,12,24,0.76) 0%,rgba(8,12,24,0.48) 46%,rgba(8,12,24,0.06) 76%,rgba(8,12,24,0) 100%);
}
.ink-dark .scrim-top-center{
  background:linear-gradient(180deg,rgba(252,250,245,0.86) 0%,rgba(252,250,245,0.58) 46%,rgba(252,250,245,0.08) 76%,rgba(252,250,245,0) 100%);
}

/* Typography & ink tokens */
.ink-light{
  --ink:#f8fafc;
  --ink-muted:rgba(241,245,249,0.86);
  --chip-bg:rgba(15,23,42,0.52);
  --chip-border:rgba(255,255,255,0.18);
  --text-shadow:0 4px 28px rgba(0,0,0,0.42);
}
.ink-dark{
  --ink:#0f172a;
  --ink-muted:rgba(15,23,42,0.82);
  --chip-bg:rgba(255,255,255,0.74);
  --chip-border:rgba(15,23,42,0.14);
  --text-shadow:0 2px 18px rgba(255,255,255,0.48);
}

.copy-layer{
  position:absolute;color:var(--ink);
  will-change:transform,opacity;
  pointer-events:auto;
}
.copy-cover-sandwiched{
  top:calc(var(--safe-t) + 12vh);
  left:50%;transform:translate3d(-50%,0,0);
  width:min(88vw,980px);
  text-align:center;
  padding:0 16px;
}
.copy-left{
  top:50%;left:max(5.5vw,calc(var(--safe-l) + 28px));
  transform:translate3d(0,-50%,0);
  width:min(42vw,520px);
}
.copy-right{
  top:50%;right:max(6.5vw,calc(var(--safe-r) + 48px));
  transform:translate3d(0,-50%,0);
  width:min(42vw,520px);
}
.copy-top-center{
  top:calc(var(--safe-t) + 11vh);
  left:50%;transform:translate3d(-50%,0,0);
  width:min(80vw,780px);
  text-align:center;
}

.kicker{
  display:inline-flex;align-items:center;gap:8px;
  font-family:var(--font-mono);font-size:11px;font-weight:700;
  letter-spacing:0.16em;text-transform:uppercase;
  color:var(--ink);opacity:0.9;margin-bottom:14px;
  padding:5px 11px;border-radius:999px;
  background:var(--chip-bg);border:1px solid var(--chip-border);
  backdrop-filter:blur(14px);-webkit-backdrop-filter:blur(14px);
}
.kicker::before{
  content:"";width:7px;height:7px;border-radius:50%;
  background:var(--accent);flex:none;
}
.cover-headline{
  margin:0;
  font-family:var(--font-display);
  font-size:clamp(2.35rem,6.4vw,5.4rem);
  font-weight:700;line-height:1.02;letter-spacing:-0.03em;
  color:var(--ink);text-shadow:var(--text-shadow);
  text-wrap:balance;
}
.cover-subtitle{
  margin:18px auto 0;max-width:640px;
  font-size:clamp(1rem,1.6vw,1.25rem);line-height:1.48;font-weight:450;
  color:var(--ink-muted);text-shadow:var(--text-shadow);
  text-wrap:pretty;
}
.scene-headline{
  margin:0 0 14px;
  font-family:var(--font-display);
  font-size:clamp(1.75rem,3.4vw,3.1rem);
  font-weight:700;line-height:1.08;letter-spacing:-0.025em;
  color:var(--ink);text-shadow:var(--text-shadow);
  text-wrap:balance;
}
.scene-body{
  margin:0;
  font-size:clamp(0.98rem,1.35vw,1.14rem);line-height:1.58;font-weight:450;
  color:var(--ink-muted);text-shadow:var(--text-shadow);
  text-wrap:pretty;
}
.stats-row{
  display:flex;flex-wrap:wrap;gap:12px;margin-top:22px;
}
.copy-top-center .stats-row{justify-content:center}
.stat-card{
  min-width:138px;padding:12px 16px;border-radius:14px;
  background:var(--chip-bg);border:1px solid var(--chip-border);
  backdrop-filter:blur(16px);-webkit-backdrop-filter:blur(16px);
  text-align:left;
}
.stat-val{
  font-family:var(--font-sans);font-size:clamp(1.25rem,2.1vw,1.7rem);
  font-weight:750;line-height:1.1;letter-spacing:-0.02em;
  font-variant-numeric:tabular-nums;color:var(--ink);
}
.stat-lbl{
  margin-top:4px;font-size:12px;font-weight:500;
  color:var(--ink-muted);letter-spacing:0.01em;
}

/* Top Chrome: strictly hidden at p = 0, revealed smoothly on scroll/tap */
.top-chrome{
  position:fixed;top:0;left:0;right:0;z-index:20;
  display:flex;align-items:center;justify-content:space-between;gap:10px;
  padding:calc(var(--safe-t) + 14px) calc(var(--safe-r) + 18px) 12px calc(var(--safe-l) + 18px);
  opacity:0;transform:translate3d(0,-12px,0);pointer-events:none;
  transition:opacity 280ms ease,transform 280ms ease;
}
.top-chrome[data-chrome="visible"]{
  opacity:1;transform:translate3d(0,0,0);pointer-events:auto;
}
.chrome-group{display:flex;align-items:center;gap:8px;min-width:0}
.ctrl-pill{
  appearance:none;border:1px solid rgba(255,255,255,0.2);
  background:rgba(12,17,30,0.62);color:#f8fafc;
  backdrop-filter:blur(18px);-webkit-backdrop-filter:blur(18px);
  border-radius:999px;padding:8px 14px;
  font-family:var(--font-sans);font-size:12.5px;font-weight:600;
  line-height:1;letter-spacing:0.01em;cursor:pointer;
  text-decoration:none;white-space:nowrap;
  transition:background 180ms ease,border-color 180ms ease,transform 150ms ease;
}
.ctrl-pill:hover{background:rgba(20,29,48,0.82);border-color:rgba(255,255,255,0.34)}
.ctrl-pill:active{transform:scale(0.97)}
.ctrl-pill[aria-pressed="true"]{
  background:rgba(255,255,255,0.92);color:#0f172a;border-color:transparent;
}
.story-badge{
  max-width:34vw;overflow:hidden;text-overflow:ellipsis;
  pointer-events:none;opacity:0.9;
}

/* Chapter Rail */
.chapter-rail{
  position:fixed;right:calc(var(--safe-r) + 18px);top:50%;
  transform:translate3d(0,-50%,0);z-index:18;
  display:flex;flex-direction:column;align-items:center;gap:12px;
  padding:10px 7px;border-radius:999px;
  background:rgba(12,17,30,0.42);border:1px solid rgba(255,255,255,0.14);
  backdrop-filter:blur(14px);-webkit-backdrop-filter:blur(14px);
}
.rail-dot{
  appearance:none;border:0;padding:0;cursor:pointer;
  width:9px;height:9px;border-radius:999px;
  background:rgba(255,255,255,0.42);
  transition:transform 220ms ease,height 220ms ease,background 220ms ease;
}
.rail-dot:hover{background:rgba(255,255,255,0.85)}
.rail-dot.is-current{
  height:24px;background:#ffffff;
}

/* Bottom Progress & Cover Scroll Cue */
.scroll-cue{
  position:fixed;left:50%;bottom:calc(var(--safe-b) + 22px);
  transform:translate3d(-50%,0,0);z-index:16;
  display:flex;align-items:center;gap:8px;
  padding:8px 16px;border-radius:999px;
  background:rgba(12,17,30,0.52);border:1px solid rgba(255,255,255,0.18);
  backdrop-filter:blur(14px);-webkit-backdrop-filter:blur(14px);
  color:#f8fafc;font-size:12px;font-weight:600;letter-spacing:0.04em;
  transition:opacity 320ms ease,transform 320ms ease;
  pointer-events:none;
}
.scroll-cue.is-hidden{opacity:0;transform:translate3d(-50%,10px,0)}
.progress-track{
  position:fixed;left:0;right:0;bottom:0;height:3px;z-index:22;
  background:rgba(255,255,255,0.12);pointer-events:none;
}
.progress-fill{
  height:100%;width:0%;background:linear-gradient(90deg,#ffffff,var(--accent));
  transition:width 90ms linear;
}

/* iPhone Portrait & Compact Viewport Responsive Polish (390x844+) */
@media (max-width:720px){
  .story-badge{display:none}
  .copy-cover-sandwiched{
    top:calc(var(--safe-t) + 13vh);
    width:92vw;
  }
  .cover-headline{font-size:clamp(2.05rem,9.2vw,3.2rem)}
  .copy-left,.copy-right{
    top:auto;
    bottom:calc(var(--safe-b) + 64px);
    left:calc(var(--safe-l) + 18px);
    right:calc(var(--safe-r) + 18px);
    width:auto;
    transform:none;
  }
  .copy-top-center{
    top:calc(var(--safe-t) + 66px);
    width:90vw;
  }
  .ink-light .scrim-left,.ink-light .scrim-right{
    background:linear-gradient(0deg,rgba(8,12,24,0.86) 0%,rgba(8,12,24,0.58) 46%,rgba(8,12,24,0.08) 76%,rgba(8,12,24,0) 100%);
  }
  .ink-dark .scrim-left,.ink-dark .scrim-right{
    background:linear-gradient(0deg,rgba(252,250,245,0.92) 0%,rgba(252,250,245,0.68) 46%,rgba(252,250,245,0.1) 76%,rgba(252,250,245,0) 100%);
  }
  .stats-row{display:grid;grid-template-columns:repeat(2,minmax(0,1fr));gap:10px;margin-top:16px}
  .stat-card{min-width:0;padding:10px 12px}
  .chapter-rail{
    top:auto;right:auto;left:50%;bottom:calc(var(--safe-b) + 14px);
    transform:translate3d(-50%,0,0);
    flex-direction:row;padding:7px 12px;gap:10px;
  }
  .rail-dot.is-current{width:22px;height:8px}
  .scroll-cue{bottom:calc(var(--safe-b) + 52px)}
  .embedded-ios .top-chrome{
    padding-top:calc(var(--safe-t) + 10px);
  }
}

@media (prefers-reduced-motion:reduce){
  .top-chrome,.scroll-cue,.rail-dot,.layer-mid,.layer-near{transition:none !important}
}
</style>
</head>
<body class="${iosClass.trim()}">
<div class="stage" id="stage" data-scene-count="${totalScenes}">
  ${sceneSectionsHtml}

  <header class="top-chrome" id="topChrome" data-chrome="hidden">
    <div class="chrome-group">
      ${backPillHtml}
      <span class="ctrl-pill story-badge">${storyTitle}</span>
    </div>
    <div class="chrome-group">
      <button type="button" class="ctrl-pill" id="depthBtn" aria-pressed="false" title="Compare 3-plane 2.5D depth vs flat 2D">Depth: 3-Plane</button>
      <button type="button" class="ctrl-pill" id="tourBtn" aria-pressed="false" title="Toggle guided Auto-Play Tour">Auto-Play Tour</button>
    </div>
  </header>

  <nav class="chapter-rail" id="chapterRail" aria-label="Story chapters">
    ${railDotsHtml}
  </nav>

  <div class="scroll-cue" id="scrollCue">Scroll or swipe to explore ↓</div>
  <div class="progress-track" aria-hidden="true"><div class="progress-fill" id="progressFill"></div></div>
</div>

<script nonce="${safeNonce}">
(function(){
  "use strict";
  var stage = document.getElementById("stage");
  var topChrome = document.getElementById("topChrome");
  var scrollCue = document.getElementById("scrollCue");
  var progressFill = document.getElementById("progressFill");
  var depthBtn = document.getElementById("depthBtn");
  var tourBtn = document.getElementById("tourBtn");
  var sceneEls = Array.prototype.slice.call(document.querySelectorAll(".scene"));
  var dotEls = Array.prototype.slice.call(document.querySelectorAll(".rail-dot"));
  var count = Math.max(1, sceneEls.length);
  var maxP = Math.max(0, count - 1);

  var reducedMotionQuery = window.matchMedia ? window.matchMedia("(prefers-reduced-motion: reduce)") : null;
  var reducedMotion = Boolean(reducedMotionQuery && reducedMotionQuery.matches);
  if (reducedMotionQuery && reducedMotionQuery.addEventListener) {
    reducedMotionQuery.addEventListener("change", function(e){
      reducedMotion = Boolean(e.matches);
      scheduleRender();
    });
  }

  var currentP = 0;
  var targetP = 0;
  var tiltX = 0;
  var tiltY = 0;
  var tiltTargetX = 0;
  var tiltTargetY = 0;
  var hasExternalTilt = false;
  var flatMode = false;
  var tourActive = false;
  var chromeTapped = false;
  var pointerTopHover = false;
  var lastFrameTs = performance.now();
  var tourDwellMs = 0;
  var rafId = 0;
  var wasIdle = true;

  function scheduleRender() {
    if (rafId !== 0) return;
    rafId = window.requestAnimationFrame(renderFrame);
  }

  var sceneCache = sceneEls.map(function(el, idx){
    return {
      index: idx,
      el: el,
      scenePlane: el.querySelector('[data-plane="scene"]'),
      midPlane: el.querySelector('[data-plane="mid"]'),
      nearPlane: el.querySelector('[data-plane="near"]'),
      titleSandwich: el.querySelector('[data-role="title-sandwich"]'),
      copyEl: el.querySelector('[data-role="copy"]')
    };
  });

  function clamp(v, lo, hi) {
    return v < lo ? lo : (v > hi ? hi : v);
  }

  function setTour(on) {
    tourActive = Boolean(on) && maxP > 0;
    tourDwellMs = 0;
    if (tourBtn) {
      tourBtn.setAttribute("aria-pressed", tourActive ? "true" : "false");
      tourBtn.textContent = tourActive ? "Pause Tour" : "Auto-Play Tour";
    }
    scheduleRender();
  }

  function setFlatMode(on) {
    flatMode = Boolean(on);
    if (stage) stage.classList.toggle("flat-mode", flatMode);
    if (depthBtn) {
      depthBtn.setAttribute("aria-pressed", flatMode ? "true" : "false");
      depthBtn.textContent = flatMode ? "Depth: Flat 2D" : "Depth: 3-Plane";
    }
    scheduleRender();
  }

  function goToScene(idx) {
    setTour(false);
    targetP = clamp(idx, 0, maxP);
    scheduleRender();
  }

  // Native iOS WKWebView CoreMotion Gyroscope Hook (60 Hz clamped -1..1)
  window.__MEEKER_SET_TILT__ = function(x, y) {
    if (reducedMotion) return;
    var nx = Number(x);
    var ny = Number(y);
    if (!Number.isFinite(nx) || !Number.isFinite(ny)) return;
    tiltTargetX = clamp(nx, -1, 1);
    tiltTargetY = clamp(ny, -1, 1);
    hasExternalTilt = true;
    scheduleRender();
  };

  // Desktop pointer parallax (yields automatically if native iOS gyro is feeding tilt)
  window.addEventListener("pointermove", function(e) {
    if (reducedMotion || hasExternalTilt) return;
    if (e.pointerType === "touch") return;
    var w = window.innerWidth || 1;
    var h = window.innerHeight || 1;
    tiltTargetX = clamp((e.clientX / w - 0.5) * 2, -1, 1);
    tiltTargetY = clamp((e.clientY / h - 0.5) * 2, -1, 1);
    pointerTopHover = e.clientY < 72 && currentP > 0.01;
    scheduleRender();
  }, { passive: true });

  // Mobile browser DeviceOrientation fallback (passive, no unprompted permission modal)
  if (typeof window.DeviceOrientationEvent !== "undefined" && typeof window.DeviceOrientationEvent.requestPermission !== "function") {
    window.addEventListener("deviceorientation", function(e) {
      if (reducedMotion || hasExternalTilt) return;
      if (typeof e.gamma === "number" && typeof e.beta === "number") {
        tiltTargetX = clamp(e.gamma / 32, -1, 1);
        tiltTargetY = clamp((e.beta - 45) / 30, -1, 1);
        scheduleRender();
      }
    }, { passive: true });
  }

  // Smooth wheel scrubbing
  window.addEventListener("wheel", function(e) {
    e.preventDefault();
    setTour(false);
    var delta = Math.abs(e.deltaY) >= Math.abs(e.deltaX) ? e.deltaY : e.deltaX;
    var step = clamp(delta / 560, -0.45, 0.45);
    targetP = clamp(targetP + step, 0, maxP);
    scheduleRender();
  }, { passive: false });

  window.addEventListener("scroll", scheduleRender, { passive: true });
  window.addEventListener("resize", scheduleRender, { passive: true });

  // Touch drag & tap-to-reveal chrome on mobile / embedded iOS
  var touchStartY = 0;
  var touchStartX = 0;
  var touchLastY = 0;
  var touchMoved = false;
  window.addEventListener("touchstart", function(e) {
    if (!e.touches || e.touches.length === 0) return;
    setTour(false);
    touchStartY = e.touches[0].clientY;
    touchStartX = e.touches[0].clientX;
    touchLastY = touchStartY;
    touchMoved = false;
  }, { passive: true });

  window.addEventListener("touchmove", function(e) {
    if (!e.touches || e.touches.length === 0) return;
    var y = e.touches[0].clientY;
    var x = e.touches[0].clientX;
    if (Math.abs(y - touchStartY) > 6 || Math.abs(x - touchStartX) > 6) {
      touchMoved = true;
    }
    var dy = touchLastY - y;
    touchLastY = y;
    var vh = Math.max(360, window.innerHeight || 720);
    targetP = clamp(targetP + (dy / (vh * 0.72)), 0, maxP);
    scheduleRender();
  }, { passive: true });

  window.addEventListener("touchend", function(e) {
    if (!touchMoved) {
      var target = e.target;
      if (!target || !target.closest || !target.closest(".top-chrome, .chapter-rail")) {
        chromeTapped = !chromeTapped;
        scheduleRender();
      }
    }
  }, { passive: true });

  // Keyboard navigation
  window.addEventListener("keydown", function(e) {
    if (e.key === "ArrowDown" || e.key === "ArrowRight" || e.key === "PageDown") {
      e.preventDefault();
      goToScene(Math.round(targetP) + 1);
    } else if (e.key === "ArrowUp" || e.key === "ArrowLeft" || e.key === "PageUp") {
      e.preventDefault();
      goToScene(Math.round(targetP) - 1);
    } else if (e.key === "Home") {
      e.preventDefault();
      goToScene(0);
    } else if (e.key === "End") {
      e.preventDefault();
      goToScene(maxP);
    } else if (e.key === " ") {
      e.preventDefault();
      setTour(!tourActive);
    }
  });

  if (depthBtn) {
    depthBtn.addEventListener("click", function() {
      setFlatMode(!flatMode);
    });
  }

  if (tourBtn) {
    tourBtn.addEventListener("click", function() {
      if (!tourActive && targetP >= maxP - 0.04) {
        targetP = 0;
      }
      setTour(!tourActive);
    });
  }

  dotEls.forEach(function(btn) {
    btn.addEventListener("click", function() {
      var idx = Number(btn.getAttribute("data-goto") || "0");
      if (Number.isFinite(idx)) goToScene(idx);
    });
  });

  var lastActiveIdx = -1;
  function renderFrame(ts) {
    rafId = 0;
    var dt = wasIdle ? 16 : Math.min(64, Math.max(4, ts - lastFrameTs));
    wasIdle = false;
    lastFrameTs = ts;

    if (tourActive && maxP > 0) {
      var nearest = Math.round(targetP);
      if (Math.abs(targetP - nearest) < 0.015 && tourDwellMs < 2400) {
        tourDwellMs += dt;
      } else {
        tourDwellMs = 0;
        targetP = targetP + (dt / 4600);
        if (targetP >= maxP) {
          targetP = maxP;
          setTour(false);
        }
      }
    }

    var ease = reducedMotion ? 0.35 : 0.12;
    currentP += (targetP - currentP) * ease;
    if (Math.abs(targetP - currentP) < 0.0004) currentP = targetP;

    if (reducedMotion) {
      tiltX = 0;
      tiltY = 0;
      tiltTargetX = 0;
      tiltTargetY = 0;
    } else {
      tiltX += (tiltTargetX - tiltX) * 0.11;
      tiltY += (tiltTargetY - tiltY) * 0.11;
      if (Math.abs(tiltTargetX - tiltX) < 0.0005) tiltX = tiltTargetX;
      if (Math.abs(tiltTargetY - tiltY) < 0.0005) tiltY = tiltTargetY;
    }

    var depthScale = (flatMode || reducedMotion) ? 0 : 1;
    var activeIdx = Math.round(currentP);

    // Strictly hide top chrome at p = 0 unless explicitly tapped
    var showChrome = currentP > 0.06 || chromeTapped || tourActive || (pointerTopHover && currentP > 0.01);
    if (topChrome) {
      topChrome.setAttribute("data-chrome", showChrome ? "visible" : "hidden");
    }
    if (scrollCue) {
      scrollCue.classList.toggle("is-hidden", currentP > 0.08 || maxP === 0);
    }
    if (progressFill) {
      var pct = maxP > 0 ? (currentP / maxP) * 100 : 100;
      progressFill.style.width = pct.toFixed(2) + "%";
    }

    if (activeIdx !== lastActiveIdx) {
      lastActiveIdx = activeIdx;
      for (var d = 0; d < dotEls.length; d++) {
        var isCur = d === activeIdx;
        dotEls[d].classList.toggle("is-current", isCur);
        if (isCur) dotEls[d].setAttribute("aria-current", "step");
        else dotEls[d].removeAttribute("aria-current");
      }
    }

    var isCompact = (window.innerWidth || 1024) <= 720;

    for (var i = 0; i < sceneCache.length; i++) {
      var sc = sceneCache[i];
      var rel = currentP - sc.index;
      var dist = Math.abs(rel);
      var opacity = clamp(1 - dist * 1.15, 0, 1);

      sc.el.style.opacity = opacity.toFixed(4);
      sc.el.classList.toggle("is-active", opacity > 0.25);

      if (opacity <= 0.004) continue;

      // 3-plane differential parallax + 60Hz tilt
      var tx = tiltX * depthScale;
      var ty = tiltY * depthScale;
      var scrollShift = reducedMotion ? 0 : rel;

      if (sc.scenePlane) {
        var sx = (tx * -10).toFixed(2);
        var sy = (ty * -7 + scrollShift * -24 * depthScale).toFixed(2);
        var sScale = (1.06 + (flatMode ? 0 : 0.02)).toFixed(3);
        sc.scenePlane.style.transform = "translate3d(" + sx + "px," + sy + "px,0) scale(" + sScale + ")";
      }

      if (sc.titleSandwich) {
        var tsx = (tx * 5).toFixed(2);
        var tsy = (ty * 4 + scrollShift * -52).toFixed(2);
        sc.titleSandwich.style.transform = "translate3d(calc(-50% + " + tsx + "px)," + tsy + "px,0)";
      }

      if (sc.midPlane) {
        var mx = (tx * 22).toFixed(2);
        var my = (ty * 15 + scrollShift * -88 * depthScale).toFixed(2);
        sc.midPlane.style.transform = "translate3d(" + mx + "px," + my + "px,0) scale(1.04)";
      }

      if (sc.nearPlane) {
        var nx = (tx * 42).toFixed(2);
        var ny = (ty * 28 + scrollShift * -156 * depthScale).toFixed(2);
        sc.nearPlane.style.transform = "translate3d(" + nx + "px," + ny + "px,0) scale(1.08)";
      }

      if (sc.copyEl) {
        var cy = (scrollShift * -44).toFixed(2);
        if (sc.copyEl.classList.contains("copy-top-center")) {
          sc.copyEl.style.transform = "translate3d(-50%," + cy + "px,0)";
        } else if (isCompact) {
          sc.copyEl.style.transform = "translate3d(0," + cy + "px,0)";
        } else {
          sc.copyEl.style.transform = "translate3d(0,calc(-50% + " + cy + "px),0)";
        }
      }
    }

    var stillMoving = tourActive
      || Math.abs(targetP - currentP) >= 0.0004
      || (!reducedMotion && (Math.abs(tiltTargetX - tiltX) >= 0.0005 || Math.abs(tiltTargetY - tiltY) >= 0.0005));
    if (stillMoving) {
      scheduleRender();
    } else {
      wasIdle = true;
    }
  }

  scheduleRender();
})();
</script>
</body>
</html>`;
}

// ---- 7. Offline Self-Check -------------------------------------------------

if (import.meta.url && process.argv[1] === fileURLToPath(import.meta.url)) {
  (async () => {
    // 1. Synthesize a 32x32 RGBA PNG with transparent (a=0), faint haze (a=8), and solid (a=255) bands via FFmpeg
    const tmpDir = await fs.mkdtemp(path.join(os.tmpdir(), "meeker-pstory-test-"));
    try {
      const w = 32;
      const h = 32;
      const rawRgba = Buffer.alloc(w * h * 4);
      for (let y = 0; y < h; y++) {
        for (let x = 0; x < w; x++) {
          const off = (y * w + x) * 4;
          if (y < 14) {
            // Pure transparent (43.75% of pixels)
            rawRgba[off] = 0;
            rawRgba[off + 1] = 0;
            rawRgba[off + 2] = 0;
            rawRgba[off + 3] = 0;
          } else if (y < 22) {
            // Faint alpha haze (25% of pixels, alpha = 8)
            rawRgba[off] = 200;
            rawRgba[off + 1] = 210;
            rawRgba[off + 2] = 220;
            rawRgba[off + 3] = 8;
          } else {
            // Solid subject band (31.25% of pixels, alpha = 255)
            rawRgba[off] = 24;
            rawRgba[off + 1] = 96;
            rawRgba[off + 2] = 180;
            rawRgba[off + 3] = 255;
          }
        }
      }

      const synthRaw = path.join(tmpDir, "synth.rgba");
      const synthPng = path.join(tmpDir, "synth.png");
      const opaquePng = path.join(tmpDir, "opaque.png");
      await fs.writeFile(synthRaw, rawRgba);
      await execFileAsync(
        FFMPEG_BIN,
        [
          "-y", "-v", "error",
          "-f", "rawvideo", "-pix_fmt", "rgba", "-s", `${w}x${h}`,
          "-i", synthRaw,
          "-frames:v", "1", "-c:v", "png", "-pix_fmt", "rgba",
          synthPng,
        ],
        { timeout: 30_000 },
      );
      await execFileAsync(
        FFMPEG_BIN,
        [
          "-y", "-v", "error",
          "-f", "rawvideo", "-pix_fmt", "rgba", "-s", `${w}x${h}`,
          "-i", synthRaw,
          "-frames:v", "1", "-c:v", "png", "-pix_fmt", "rgb24",
          opaquePng,
        ],
        { timeout: 30_000 },
      );

      const synthPngBuf = await fs.readFile(synthPng);
      const opaquePngBuf = await fs.readFile(opaquePng);

      // Verify inspectPngAlpha before clean & opaque fast-path
      const rawInspect = await inspectPngAlpha(synthPngBuf);
      assert.equal(rawInspect.width, 32);
      assert.equal(rawInspect.height, 32);
      assert.equal(rawInspect.colorType, 6);
      assert.equal(rawInspect.hasAlphaChannel, true);
      assert.ok(rawInspect.transparentPct > 40 && rawInspect.transparentPct < 50);
      assert.ok(rawInspect.solidPct > 25);

      const opaqueInspect = await inspectPngAlpha(opaquePngBuf);
      assert.equal(opaqueInspect.colorType, 2);
      assert.equal(opaqueInspect.hasAlphaChannel, false);
      assert.equal(opaqueInspect.transparentPct, 0);
      assert.equal(opaqueInspect.solidPct, 100);

      // Verify cleanRgbaPngBuffer strips faint alpha=8 haze cleanly
      const cleaned = await cleanRgbaPngBuffer(synthPngBuf, { width: 32, height: 32, alphaFloor: 22 });
      assert.equal(cleaned.width, 32);
      assert.equal(cleaned.height, 32);
      assert.ok(cleaned.strippedHazePixels > 0, `Expected strippedHazePixels > 0, got ${cleaned.strippedHazePixels}`);
      assert.ok(cleaned.transparentPct > 60, `Expected transparentPct > 60 after stripping haze, got ${cleaned.transparentPct}`);
      assert.ok(cleaned.solidPct > 10, `Expected solidPct > 10, got ${cleaned.solidPct}`);

      const postInspect = await inspectPngAlpha(cleaned.data);
      assert.equal(postInspect.hasAlphaChannel, true);
      assert.ok(postInspect.transparentPct > 60);

      // Verify aspect-preserving width-only scale
      const scaled = await cleanRgbaPngBuffer(synthPngBuf, { width: 64, alphaFloor: 22 });
      assert.equal(scaled.width, 64);
      assert.equal(scaled.height, 64);

      // 2. Verify encodeOpaqueJpegBuffer produces a valid JPEG (0xff 0xd8)
      const jpg = await encodeOpaqueJpegBuffer(synthPngBuf, { width: 64, height: 36, quality: 3 });
      assert.ok(jpg.length > 100);
      assert.equal(jpg[0], 0xff);
      assert.equal(jpg[1], 0xd8);
    } finally {
      await fs.rm(tmpDir, { recursive: true, force: true }).catch(() => {});
    }

    // 3. Verify renderParallaxStoryHTML security, XSS escaping, CSP nonce, gyro hook & asset routing
    const xssTitle = `Quantum Grid <script>alert(1)</script> & "Futures"`;
    const xssBody = `Costs fell <img src=x onerror=alert(2)> by 58% across 2026 clusters.`;
    const sampleVariant: ParallaxStoryVariant = {
      id: "ps_test001",
      title: xssTitle,
      subtitle: "Depth-layered brief",
      style: "editorial",
      visualThemeId: "editorial_magazine",
      visualThemeName: "Editorial Magazine",
      sceneCount: 2,
      layerCount: 5,
      thumbnailAssetId: "pstory-ps_test001-s0-scene",
      createdAt: "2026-12-15T00:00:00.000Z",
      scenes: [
        {
          id: "scene_0",
          index: 0,
          kicker: "COVER <script>x</script>",
          title: xssTitle,
          subtitle: "Z-sandwiched cover subtitle",
          body: xssBody,
          copyPosition: "cover-sandwiched",
          inkTone: "light",
          accentHex: "#B45309",
          sceneAssetId: "pstory-ps_test001-s0-scene",
          midAssetId: "pstory-ps_test001-s0-mid",
          nearAssetId: "pstory-ps_test001-s0-near",
          planeCount: 3,
        },
        {
          id: "scene_1",
          index: 1,
          kicker: "01 · EVIDENCE",
          title: "Verified Economics",
          body: xssBody,
          copyPosition: "left",
          inkTone: "dark",
          accentHex: "#0F766E",
          stats: [{ value: "58%", label: "Lower Cost" }],
          sceneAssetId: "pstory-ps_test001-s1-scene",
          midAssetId: "pstory-ps_test001-s1-mid",
          planeCount: 2,
        },
      ],
    };

    const dummyReport: WhitePaperReport = {
      id: "wp_test_story",
      userId: "user_test",
      actionItemId: "act_123",
      query: "Quantum Grid Economics",
      title: xssTitle,
      abstract: "Abstract",
      markdown: "## Finding\nCosts fell 58%.",
      sources: [],
      assets: [],
      style: "editorial",
      engine: "test",
      status: "completed",
      stageLabel: "Completed",
      progressPercent: 100,
      wordCount: 40,
      estimatedReadMinutes: 1,
      parallaxStoryActiveVariantId: sampleVariant.id,
      parallaxStoryVariants: [sampleVariant],
      createdAt: "2026-12-15T00:00:00.000Z",
      updatedAt: "2026-12-15T00:00:00.000Z",
    };

    const html = renderParallaxStoryHTML({
      report: dummyReport,
      variant: sampleVariant,
      layerUrlForAsset: (assetId, isOpaque) => `/r/tok123/story/layer/${assetId}${isOpaque ? ".jpg" : ".png"}`,
      cspNonce: "nonce_abc123XYZ",
      backUrl: "/r/tok123",
    });

    assert.ok(!html.includes("<script>alert(1)</script>"), "Raw <script> XSS payload must be escaped");
    assert.ok(html.includes("&lt;script&gt;alert(1)&lt;/script&gt;"), "Escaped title must be present");
    assert.ok(!html.includes("<img src=x onerror=alert(2)>"), "Raw <img> XSS payload must be escaped");
    assert.ok(html.includes('<script nonce="nonce_abc123XYZ">'), "CSP nonce must be applied to inline script");
    assert.ok(html.includes("window.__MEEKER_SET_TILT__"), "Native iOS gyro hook must be exposed");
    assert.ok(html.includes("/r/tok123/story/layer/pstory-ps_test001-s0-scene.jpg"), "Scene URL must use layerUrlForAsset");
    assert.ok(html.includes("/r/tok123/story/layer/pstory-ps_test001-s0-mid.png"), "Mid URL must use layerUrlForAsset");
    assert.ok(html.includes('href="/r/tok123"'), "Safe backUrl pill must be rendered");
    assert.ok(!html.includes("innerHTML"), "Rendered HTML must never reference innerHTML");
    assert.ok(!html.includes("eval"), "Rendered HTML must never reference eval");

    // ATTR-2: Verify demand-driven scheduleRender() instead of unconditional 60fps rAF burn
    assert.ok(html.includes("function scheduleRender()"), "scheduleRender helper must be present");
    assert.ok(html.includes("var stillMoving = tourActive"), "renderFrame must check settled state before re-scheduling");
    assert.equal(
      (html.match(/requestAnimationFrame\s*\(/g) || []).length,
      1,
      "requestAnimationFrame must only be called inside guarded scheduleRender()",
    );
    assert.ok(html.includes('addEventListener("resize", scheduleRender'), "resize listener must wake scheduleRender");
    assert.ok(html.includes('addEventListener("scroll", scheduleRender'), "scroll listener must wake scheduleRender");

    // PERF-1: Verify cached parallax story probe uses openWhitePaperAssetStream without full blob read
    {
      const { InMemoryStore } = await import("./firebase");
      const psStore = new InMemoryStore();
      await psStore.upsertWhitePaperReport({
        ...dummyReport,
        parallaxStoryStatus: "completed",
        parallaxStoryThemeId: "editorial_magazine",
        parallaxStoryActiveVariantId: sampleVariant.id,
      });
      await psStore.saveWhitePaperAssetBlob(dummyReport.userId, dummyReport.id, {
        assetId: sampleVariant.thumbnailAssetId!,
        fileName: "scene0.jpg",
        mimeType: "image/jpeg",
        data: Buffer.from("fake-jpg-bytes"),
      });
      let psBlobReads = 0;
      let psStreamProbes = 0;
      const spiedPsStore: DataStore = Object.assign(Object.create(Object.getPrototypeOf(psStore)), psStore, {
        getWhitePaperAssetBlob: async (uid: string, rid: string, aid: string) => {
          psBlobReads++;
          return psStore.getWhitePaperAssetBlob(uid, rid, aid);
        },
        openWhitePaperAssetStream: async (uid: string, rid: string, aid: string) => {
          psStreamProbes++;
          return psStore.openWhitePaperAssetStream(uid, rid, aid);
        },
      });
      const cachedStory = await generateParallaxStoryForReport({
        store: spiedPsStore,
        userId: dummyReport.userId,
        reportId: dummyReport.id,
        visualThemeId: "editorial_magazine",
      });
      assert.equal(cachedStory.cached, true);
      assert.equal(cachedStory.status, "completed");
      assert.equal(psStreamProbes, 1, "Parallax cache-hit probe must use openWhitePaperAssetStream");
      assert.equal(psBlobReads, 0, "Parallax cache-hit probe must NOT call getWhitePaperAssetBlob");
    }

    // Verify javascript: backUrl is stripped cleanly
    const badBackHtml = renderParallaxStoryHTML({
      report: dummyReport,
      variant: sampleVariant,
      layerUrlForAsset: (assetId) => `/layer/${assetId}`,
      cspNonce: "nonce_test",
      backUrl: "javascript:alert(1)",
    });
    assert.ok(!badBackHtml.includes("javascript:alert"), "javascript: backUrl must be rejected");

    // 4. Verify getAllowedStoryLayerAssetIds returns ONLY the declared scene/mid/near asset IDs
    const allowed = getAllowedStoryLayerAssetIds(sampleVariant);
    assert.deepEqual(
      Array.from(allowed).sort(),
      [
        "pstory-ps_test001-s0-mid",
        "pstory-ps_test001-s0-near",
        "pstory-ps_test001-s0-scene",
        "pstory-ps_test001-s1-mid",
        "pstory-ps_test001-s1-scene",
      ],
    );
    assert.equal(allowed.has("cover"), false);
    assert.equal(allowed.has("../secret"), false);

    // 5. Verify briefParallaxStoryReportIdForItem, getParallaxStoryVariant, fallback planner & 6-variant cap
    assert.equal(briefParallaxStoryReportIdForItem("act-42/test"), "wp_pstory_act-42test");
    assert.equal(getParallaxStoryVariant(dummyReport)?.id, "ps_test001");
    assert.equal(getParallaxStoryVariant(dummyReport, "missing"), undefined);

    const fbPlan = buildDeterministicFallbackPlan(dummyReport, resolveVisualTheme("editorial_magazine", "editorial"), 4);
    assert.equal(fbPlan.scenes.length, 4);
    assert.deepEqual(
      fbPlan.scenes.map(s => s.copyPosition),
      ["cover-sandwiched", "left", "right", "top-center"],
    );

    let rollingReport: WhitePaperReport = { ...dummyReport, parallaxStoryVariants: [] };
    for (let i = 1; i <= 7; i++) {
      const v: ParallaxStoryVariant = { ...sampleVariant, id: `ps_cap_${i}` };
      const res = appendParallaxStoryVariant(rollingReport, v);
      rollingReport = { ...rollingReport, parallaxStoryVariants: res.nextVariants };
      if (i === 7) {
        assert.equal(res.nextVariants.length, 6);
        assert.equal(res.droppedVariants.length, 1);
        assert.equal(res.droppedVariants[0].id, "ps_cap_1");
      }
    }

    console.log("parallax-studio self-check ✓");
  })().catch(err => {
    console.error("[parallax-studio] self-check FAILED:", err);
    process.exit(1);
  });
}
