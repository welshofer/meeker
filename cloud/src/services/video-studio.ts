// Production Video Studio Engine — transforms any White Paper, Research Brief, or standalone
// query into a publication-grade narrated MP4 video in three production modes:
//   - "explainer": NotebookLM-style 6-scene visual storyboard with locked safe margins,
//     deterministic vector data charts (chart-svg.ts), artwork-only Ken Burns inside rounded
//     cutout windows (Nano Banana 3), and Two-Host or Narrator Gemini 3.8 Flash TTS audio.
//   - "parallax": 2.5D Multi-Plane Depth mode reusing the Explainer storyboard, narration,
//     captions, chapters, and vector charts, upgrading the Cover to a full-bleed Z-sandwiched
//     cinema title card (z-scene -> title -> z-mid -> z-near) and up to 4 visual scenes to
//     independent 1.0x / 2.2x / 3.8x parallax planes strictly behind the locked slide overlay.
//   - "cinematic": 5-segment hybrid documentary/keynote production pairing 3 Vertex AI Veo 3.1 Fast
//     living-motion scenes (animated from Nano Banana 3 keyframes with seamless boomerang timing
//     and translucent lower-thirds) with 2 razor-sharp themed Scorecard & Frontier SVG data plates.
// Every render embeds a native soft closed-caption track (mov_text SRT) with clause-aware splitting,
// generates a sidecar WebVTT (.vtt) caption asset + exact crossfade-adjusted chapter markers,
// supports optional burned-in frosted-glass caption pills (burnCaptions: true), masters audio to
// broadcast loudness (-15 LUFS, amix normalize=0 + subtle ambient pad), stores MP4 + JPEG poster
// thumbnail + WebVTT sidecar as a multi-variant history (max 6), and optionally backs up into
// "Meeker Videos" on Drive.
import assert from "node:assert/strict";
import { execFile } from "node:child_process";
import crypto from "node:crypto";
import fs from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import { GoogleGenAI, ThinkingLevel } from "@google/genai";
import { askAgent, groundedSearcher } from "../agents/agents";
import type {
  ActionItemRecord,
  BrandKit,
  GroundingSource,
  ReportStyle,
  VideoAspectRatio,
  VideoChapter,
  VideoNarrationFormat,
  VideoProductionMode,
  VideoVariant,
  VisualQaSummary,
  WhitePaperMetric,
  WhitePaperReport,
  WhitePaperVideoStatus,
} from "../types";
import { buildResearchPrompt, cleanJsonString, safeSeg, splitTiers, usesOnlyProjectSources } from "../utils/server-utils";
import { isTransientError, registerStudioJob, STUDIO_RENDER_SEMAPHORE, withRetry } from "../utils/resilience";
import { createEvent, createEventActions, emitAdkEvent } from "./adk-events";
import {
  BRAND_FONT_PRESETS,
  darkenHex,
  ensureAccessibleColorOnBg,
  isValidHexColor,
  mixWithWhiteHex,
  pickContrastingInkHex,
  sanitizeBrandKit,
} from "./brand-kit";
import {
  renderPublicationChartSVG,
  type ChartDataPoint,
  type PublicationChartSpec,
} from "./chart-svg";
import {
  emitDecisionTelemetry,
  gradeResearchSourcesWithDecisions,
  isDecisionsApiEnabled,
} from "./decisions";
import type { DataStore } from "./firebase";
import { DEFAULT_VOICE_NAME, normalizeVoiceName } from "./live-companion";
import { notifyUserJobCompletePush } from "./push-notifications";
import { normalizeReportStyle } from "./report-html";
import { emitUserSyncEvent, subscribeToUserSyncEvents } from "./sync-events";
import { ensureWavBuffer, synthesizeSpeechWav } from "./tts";
import {
  getVisualThemeById,
  normalizeVisualThemeId,
  resolveVisualTheme,
  type VisualThemeDefinition,
} from "./visual-themes";
import {
  WHITEPAPER_AUTHOR_MODEL,
  WHITEPAPER_DIAGRAM_MODEL,
  WHITEPAPER_FAST_MODEL,
  WHITEPAPER_IMAGE_FALLBACK_MODEL,
  WHITEPAPER_IMAGE_MODEL,
  createGenAIClient,
  extractUniqueGroundingSources,
  generateImageWithGoogleModel,
  getCurrentDateContext,
  resolveGroundingSources,
  slugifyTitle,
  type GoogleImageGenOptions,
} from "./whitepaper";
import { cleanRgbaPngBuffer, encodeOpaqueJpegBuffer } from "./parallax-studio";
import {
  aggregateVisualQaSummaries,
  buildVisualQaSummaryFromPipeline,
  runPaperVizPipeline,
} from "./paperviz-engine";
import {
  extractPcmFromWav,
  hydrateFallbackWhitePaperReport,
  pickContrastingCohostVoice,
  scrubForSpokenAudio,
  type FallbackWhitePaperSeed,
} from "./whitepaper-extras";
import { gdriveEnsureFolder, gdriveUploadBinaryFile } from "./workspace-tools";

const execFileAsync = promisify(execFile);

const UNIFORM_COLOR_FLAGS = [
  "-color_range", "tv",
  "-colorspace", "bt709",
  "-color_primaries", "bt709",
  "-color_trc", "bt709",
] as const;

export function formatFfmpegFailure(label: string, err: any): string {
  const stderr = typeof err?.stderr === "string"
    ? err.stderr
    : Buffer.isBuffer(err?.stderr)
      ? err.stderr.toString("utf8")
      : "";
  const tailLines = stderr
    .split(/\r?\n/)
    .map((l: string) => l.trim())
    .filter((l: string) => l.length > 0 && !l.startsWith("ffmpeg version") && !l.startsWith("built with") && !l.startsWith("configuration:"))
    .slice(-4);
  const sigPart = err?.signal ? ` signal=${err.signal}` : "";
  const killedPart = err?.killed && !err?.signal ? " killed=timeout" : "";
  const codePart = typeof err?.code === "number" ? ` exit=${err.code}` : "";
  const detail = tailLines.join(" | ") || String(err?.shortMessage || err?.message || "unknown ffmpeg error").replace(/^Command failed:.*?\n/, "").slice(0, 220);
  return `FFmpeg ${label} failed${codePart}${sigPart}${killedPart}: ${detail}`.slice(0, 320);
}

let ffmpegArgvObserver: ((label: string, args: string[]) => void) | null = null;

async function runFfmpeg(label: string, args: string[], timeoutMs = 180_000): Promise<void> {
  ffmpegArgvObserver?.(label, args);
  const fullArgs = args.includes("-loglevel")
    ? args
    : ["-hide_banner", "-loglevel", "error", ...args];
  try {
    await execFileAsync("ffmpeg", fullArgs, {
      timeout: timeoutMs,
      maxBuffer: 16 * 1024 * 1024,
    });
  } catch (err: any) {
    const formatted = formatFfmpegFailure(label, err);
    console.warn(`[video-studio] ${formatted}`);
    throw new Error(formatted);
  }
}

export const VIDEO_ASSET_ID = "video-main";
export const MAX_VIDEO_VARIANTS = 6;
export const OMNI_VIDEO_MODEL = process.env.GEMINI_OMNI_VIDEO_MODEL || "gemini-omni-1.2-flash";
export const VEO_PRIMARY_MODEL = process.env.GEMINI_VEO_MODEL || "veo-3.1-fast-generate-001";
export const VEO_FALLBACK_MODEL = process.env.GEMINI_VEO_FALLBACK_MODEL || "veo-3.0-fast-generate-001";

const SAFE_MARGIN_X = 88;
const SAFE_MARGIN_TOP = 56;
const SAFE_MARGIN_BOTTOM = 150;
const XFADE_DURATION_SEC = 0.45;
const VIDEO_FPS = 30;
const VIDEO_TIMESCALE = 30_000;

export interface VideoDialogueTurn {
  speaker: "Host" | "Cohost";
  text: string;
}

export interface VideoStatBlock {
  value: string;
  label: string;
  note?: string;
}

export interface VideoBulletItem {
  label: string;
  text: string;
}

export type ExplainerSceneLayout = "hero" | "chart" | "stat" | "bullets";

export interface VideoExplainerScene {
  id: string;
  index: number;
  kicker: string;
  headline: string;
  subtitle: string;
  layout: ExplainerSceneLayout;
  stat?: VideoStatBlock;
  bullets?: VideoBulletItem[];
  chartSpec?: PublicationChartSpec;
  imagePrompt?: string;
  hasArtworkWindow: boolean;
  turns: VideoDialogueTurn[];
  narration: string;
}

export interface ExplainerStoryboard {
  mode: "explainer";
  title: string;
  subtitle: string;
  footerSourceLine: string;
  scenes: VideoExplainerScene[];
}

export interface VideoCinematicScorecardRow {
  entity: string;
  metricA: string;
  metricB: string;
  verdict: string;
  highlight?: boolean;
}

export interface VideoCinematicSegment {
  id: string;
  index: number;
  kind: "veo_motion" | "data_plate";
  kicker: string;
  headline: string;
  subtitle: string;
  keyframePrompt?: string;
  motionPrompt?: string;
  lowerThirdBadge?: string;
  kpis?: VideoStatBlock[];
  tableColumns?: [string, string, string, string];
  tableRows?: VideoCinematicScorecardRow[];
  bullets?: VideoBulletItem[];
  chartSpec?: PublicationChartSpec;
  turns: VideoDialogueTurn[];
  narration: string;
}

export interface CinematicStoryboard {
  mode: "cinematic";
  title: string;
  subtitle: string;
  footerSourceLine: string;
  segments: VideoCinematicSegment[];
}

export interface VideoPalette {
  visualThemeId: string;
  themeName: string;
  shortName: string;
  isDark: boolean;
  canvasBgHex: string;
  surfaceBgHex: string;
  darkBgHex: string;
  accentHex: string;
  secondaryHex: string;
  accessibleAccentHex: string;
  accessibleSecondaryHex: string;
  accentInkHex: string;
  inkHex: string;
  mutedInkHex: string;
  borderHex: string;
  gridHex: string;
  displayFontCss: string;
  bodyFontCss: string;
  monoFontCss: string;
  artDirection: string;
  brandName?: string;
}

export interface VideoArtworkRect {
  x: number;
  y: number;
  w: number;
  h: number;
  r: number;
}

export interface CaptionChunk {
  text: string;
  startOffset: number;
  endOffset: number;
  durationSec: number;
}

export interface SubtitleCue {
  start: number;
  end: number;
  text: string;
  speaker?: string;
}

interface ActiveVideoJob {
  promise: Promise<void>;
  signature: string;
  runId: string;
}

const activeVideoJobs = new Map<string, ActiveVideoJob>();

// ---- 1. Normalization & Deterministic ID Helpers ---------------------------

export function briefVideoReportIdForItem(actionItemId: string): string {
  return `wp_vid_${safeSeg(actionItemId, "item")}`.slice(0, 64);
}

export function normalizeVideoProductionMode(raw?: string | null): VideoProductionMode {
  const clean = String(raw || "").trim().toLowerCase();
  if (
    clean === "parallax"
    || clean === "2.5d"
    || clean === "25d"
    || clean === "depth"
    || clean === "multiplane"
    || clean === "multi-plane"
    || clean === "layered"
  ) {
    return "parallax";
  }
  if (
    clean === "cinematic"
    || clean === "veo"
    || clean === "film"
    || clean === "movie"
    || clean === "trailer"
    || clean === "documentary"
    || clean === "living"
    || clean === "hybrid"
    || clean === "motion"
  ) {
    return "cinematic";
  }
  return "explainer";
}

export function normalizeVideoAspectRatio(raw?: string | null): VideoAspectRatio {
  const clean = String(raw || "").trim().toLowerCase();
  if (
    clean === "portrait"
    || clean === "vertical"
    || clean === "9:16"
    || clean === "9x16"
    || clean === "reels"
    || clean === "shorts"
    || clean === "tiktok"
    || clean === "mobile"
    || clean === "phone"
    || clean === "tall"
  ) {
    return "portrait";
  }
  return "landscape";
}

export function normalizeVideoNarrationFormat(
  raw?: string | null,
  mode?: VideoProductionMode,
): VideoNarrationFormat {
  const clean = String(raw || "").trim().toLowerCase();
  if (
    clean === "narrator"
    || clean === "single"
    || clean === "single_narrator"
    || clean === "single-narrator"
    || clean === "solo"
    || clean === "voiceover"
    || clean === "monologue"
    || clean === "audiobook"
  ) {
    return "narrator";
  }
  if (
    clean === "two_host"
    || clean === "two-host"
    || clean === "twohost"
    || clean === "podcast"
    || clean === "dialogue"
    || clean === "dialog"
    || clean === "hosts"
    || clean === "conversation"
    || clean === "conversational"
  ) {
    return "two_host";
  }
  return mode === "cinematic" ? "narrator" : "two_host";
}

export function getVideoCanvasSize(aspectRatio: VideoAspectRatio): { width: number; height: number } {
  return aspectRatio === "portrait"
    ? { width: 1080, height: 1920 }
    : { width: 1920, height: 1080 };
}

/**
 * Locked artwork window geometry for Explainer scenes:
 * - Landscape (1920x1080): exact 4:3 right-hand cutout (800x600) strictly inside 88px/56px/150px safe margins
 * - Portrait (1080x1920): exact 16:9 top cutout (904x508) strictly inside 88px/56px/150px safe margins
 */
export function getExplainerArtworkRect(aspectRatio: VideoAspectRatio): VideoArtworkRect {
  if (aspectRatio === "portrait") {
    return { x: SAFE_MARGIN_X, y: 158, w: 904, h: 508, r: 22 };
  }
  return { x: 1032, y: 186, w: 800, h: 600, r: 22 };
}

function buildFontStack(fontName: string, kind: "display" | "body" | "mono"): string {
  if (kind === "mono") {
    return `'${fontName}', 'Liberation Mono', 'DejaVu Sans Mono', monospace`;
  }
  const lower = fontName.toLowerCase();
  const isSerif = lower.includes("playfair") || lower.includes("merriweather") || lower.includes("georgia") || lower.includes("serif");
  if (isSerif) {
    return `'${fontName}', 'Noto Serif', 'Liberation Serif', 'DejaVu Serif', Georgia, serif`;
  }
  return `'${fontName}', 'Noto Sans', 'Liberation Sans', 'DejaVu Sans', Arial, sans-serif`;
}

function blendHex(hexA: string, hexB: string, ratioB: number): string {
  if (!isValidHexColor(hexA) || !isValidHexColor(hexB)) return hexA;
  const a = parseInt(hexA.slice(1), 16);
  const b = parseInt(hexB.slice(1), 16);
  const mix = (ca: number, cb: number) =>
    Math.max(0, Math.min(255, Math.round(ca * (1 - ratioB) + cb * ratioB)));
  const toHex = (n: number) => n.toString(16).padStart(2, "0").toUpperCase();
  return `#${toHex(mix((a >> 16) & 255, (b >> 16) & 255))}${toHex(mix((a >> 8) & 255, (b >> 8) & 255))}${toHex(mix(a & 255, b & 255))}`;
}

function paletteFromVisualTheme(theme: VisualThemeDefinition): VideoPalette {
  const accessibleAccentHex = ensureAccessibleColorOnBg(theme.accentHex, theme.canvasBgHex, 4.5);
  const accessibleSecondaryHex = ensureAccessibleColorOnBg(theme.secondaryHex, theme.canvasBgHex, 4.2);
  const accentInkHex = pickContrastingInkHex(theme.accentHex, "#FFFFFF", "#0F172A");
  const borderHex = theme.isDark
    ? blendHex(theme.surfaceBgHex, theme.inkHex, 0.16)
    : blendHex(theme.canvasBgHex, theme.inkHex, 0.14);
  const gridHex = theme.isDark
    ? blendHex(theme.surfaceBgHex, theme.inkHex, 0.12)
    : blendHex(theme.canvasBgHex, theme.inkHex, 0.09);

  return {
    visualThemeId: theme.id,
    themeName: theme.name,
    shortName: theme.shortName,
    isDark: theme.isDark,
    canvasBgHex: theme.canvasBgHex,
    surfaceBgHex: theme.surfaceBgHex,
    darkBgHex: theme.darkBgHex,
    accentHex: theme.accentHex,
    secondaryHex: theme.secondaryHex,
    accessibleAccentHex,
    accessibleSecondaryHex,
    accentInkHex,
    inkHex: theme.inkHex,
    mutedInkHex: theme.mutedInkHex,
    borderHex,
    gridHex,
    displayFontCss: buildFontStack(theme.displayFont, "display"),
    bodyFontCss: buildFontStack(theme.bodyFont, "body"),
    monoFontCss: buildFontStack(theme.monoFont, "mono"),
    artDirection: theme.slidesArtDirection,
  };
}

export function resolveVideoPalette(
  style: ReportStyle,
  brandKit?: BrandKit,
  visualThemeId?: string,
): VideoPalette {
  const explicitTheme = getVisualThemeById(visualThemeId);
  if (explicitTheme) {
    return paletteFromVisualTheme(explicitTheme);
  }

  const cleanKit = sanitizeBrandKit(brandKit);
  if (cleanKit?.enabled) {
    const canvasBgHex = cleanKit.canvasHex || "#FFFFFF";
    const inkHex = pickContrastingInkHex(canvasBgHex, "#F8FAFC", "#0F172A");
    const isDark = inkHex === "#F8FAFC";
    const surfaceBgHex = isDark
      ? blendHex(canvasBgHex, "#FFFFFF", 0.08)
      : mixWithWhiteHex(cleanKit.primaryHex, 0.07);
    const mutedInkHex = isDark ? "#CBD5E1" : "#475569";
    const accessibleAccentHex = ensureAccessibleColorOnBg(cleanKit.primaryHex, canvasBgHex, 4.5);
    const accessibleSecondaryHex = ensureAccessibleColorOnBg(cleanKit.secondaryHex, canvasBgHex, 4.2);
    const fontPair = BRAND_FONT_PRESETS[cleanKit.fontPreset || "editorial"] || BRAND_FONT_PRESETS.editorial;
    return {
      visualThemeId: "brand_kit",
      themeName: `${cleanKit.brandName} Brand`,
      shortName: cleanKit.brandName.slice(0, 18),
      isDark,
      canvasBgHex,
      surfaceBgHex,
      darkBgHex: isDark ? darkenHex(canvasBgHex, 0.5) : cleanKit.primaryHex,
      accentHex: cleanKit.primaryHex,
      secondaryHex: cleanKit.secondaryHex,
      accessibleAccentHex,
      accessibleSecondaryHex,
      accentInkHex: pickContrastingInkHex(cleanKit.primaryHex, "#FFFFFF", "#0F172A"),
      inkHex,
      mutedInkHex,
      borderHex: isDark ? blendHex(surfaceBgHex, "#FFFFFF", 0.16) : blendHex(canvasBgHex, "#0F172A", 0.13),
      gridHex: isDark ? blendHex(surfaceBgHex, "#FFFFFF", 0.10) : blendHex(canvasBgHex, "#0F172A", 0.08),
      displayFontCss: buildFontStack(fontPair.displayFont, "display"),
      bodyFontCss: buildFontStack(fontPair.bodyFont, "body"),
      monoFontCss: buildFontStack("JetBrains Mono", "mono"),
      artDirection: `Refined editorial studio photography and clean architectural minimalism in ${cleanKit.primaryHex} and ${cleanKit.secondaryHex} tailored for ${cleanKit.brandName}.`,
      brandName: cleanKit.brandName,
    };
  }

  return paletteFromVisualTheme(resolveVisualTheme(undefined, style));
}

// ---- 2. Clause-Aware Subtitles & SRT Generation ----------------------------

const DANGLING_END_WORDS = new Set([
  "and", "or", "but", "nor", "so", "yet",
  "the", "a", "an",
  "of", "to", "in", "for", "with", "on", "at", "by", "from", "into", "onto", "over", "under", "about", "as",
  "that", "which", "who", "whom", "whose", "where", "when", "while", "if", "than", "then",
  "is", "are", "was", "were", "be", "has", "have", "had",
  "its", "their", "our", "your", "his", "her", "this", "these", "those",
]);

function normalizeWordToken(word: string): string {
  return word.replace(/^["'“‘(\[]+|["'”’.,!?;:)\]]+$/g, "").toLowerCase();
}

function isDanglingEndWord(word: string): boolean {
  if (!word) return false;
  // A word ending a complete sentence (e.g. "brought in.") is terminal, not dangling.
  if (/[.!?]["'”’)\]]*$/.test(word)) return false;
  const bare = normalizeWordToken(word);
  return DANGLING_END_WORDS.has(bare);
}

/**
 * Splits spoken narration into ~10-16 word caption chunks strictly preferring sentence/clause
 * boundaries (. ? ! — ; ,) and NEVER ending a chunk on a dangling article, conjunction, or
 * preposition ("and", "or", "but", "the", "a", "an", "of", "to", "in", "for", "with", "that", "which").
 */
export function splitCaptionChunksClauseAware(text: string, durationSec: number): CaptionChunk[] {
  const clean = String(text || "").replace(/\s+/g, " ").trim();
  const safeDur = Number.isFinite(durationSec) && durationSec > 0 ? durationSec : 1;
  if (!clean) return [];

  const words = clean.split(" ").filter(Boolean);
  if (words.length === 0) return [];
  if (words.length <= 16) {
    return [{
      text: clean,
      startOffset: 0,
      endOffset: safeDur,
      durationSec: safeDur,
    }];
  }

  const rawChunks: string[] = [];
  let cursor = 0;

  while (cursor < words.length) {
    const remaining = words.length - cursor;
    if (remaining <= 16) {
      rawChunks.push(words.slice(cursor).join(" "));
      break;
    }

    // Balanced target prevents awkward 2-3 word orphan tails on the final chunk
    const idealTarget = remaining <= 26 ? Math.round(remaining / 2) : 13;
    const minLen = Math.max(5, Math.min(8, idealTarget - 4));
    const maxLen = Math.min(remaining - 4, 17);
    const searchMax = Math.max(minLen, maxLen);

    let bestLen = Math.min(Math.max(idealTarget, minLen), searchMax);
    let bestScore = -Infinity;

    for (let len = minLen; len <= searchMax; len++) {
      const endWord = words[cursor + len - 1];
      const nextWord = words[cursor + len] || "";
      const tailRemaining = remaining - len;

      let score = -Math.abs(len - idealTarget) * 3.5;

      // Strongest preference: sentence termination (. ? !)
      if (/[.!?]["'”’)\]]*$/.test(endWord)) {
        score += 110;
      } else if (/[—–;:]["'”’)\]]*$/.test(endWord)) {
        // Strong clause pause (em-dash, semicolon, colon)
        score += 75;
      } else if (/[,]["'”’)\]]*$/.test(endWord)) {
        // Comma clause boundary
        score += 55;
      }

      // Hard penalty for dangling articles/conjunctions/prepositions at chunk end
      if (isDanglingEndWord(endWord)) {
        score -= 240;
      }

      // Mild bonus if the next chunk starts on a natural clause connector or capitalized word
      if (/^(?:and|but|while|because|however|yet|so|which|where|when|although|instead|meanwhile)$/i.test(normalizeWordToken(nextWord))) {
        score += 18;
      }

      // Avoid splitting immediately between a standalone number/currency and its unit
      if (/^[$€£¥]?\d+(?:[.,]\d+)?$/.test(endWord) && /^(?:percent|billion|million|thousand|trillion|gigawatts?|megawatts?|dollars?|euros?|years?|months?|days?|hours?|times|x)$/i.test(normalizeWordToken(nextWord))) {
        score -= 45;
      }

      // Keep chunks comfortably inside the 10-16 word sweet spot unless a sentence ends cleanly
      if (len >= 10 && len <= 16) {
        score += 12;
      }

      // Penalize leaving a tiny non-sentence orphan at the end
      if (tailRemaining < 5 && !/[.!?]["'”’)\]]*$/.test(endWord)) {
        score -= 40;
      }

      if (score > bestScore) {
        bestScore = score;
        bestLen = len;
      }
    }

    // Strict post-guard: NEVER end a chunk on a dangling word if any nearby non-dangling cut exists
    if (isDanglingEndWord(words[cursor + bestLen - 1])) {
      let fixedLen = bestLen;
      for (let delta = 1; delta <= 6; delta++) {
        const back = bestLen - delta;
        if (back >= 4 && !isDanglingEndWord(words[cursor + back - 1])) {
          fixedLen = back;
          break;
        }
        const fwd = bestLen + delta;
        if (fwd < remaining - 2 && fwd <= 19 && !isDanglingEndWord(words[cursor + fwd - 1])) {
          fixedLen = fwd;
          break;
        }
      }
      bestLen = fixedLen;
    }

    rawChunks.push(words.slice(cursor, cursor + bestLen).join(" "));
    cursor += bestLen;
  }

  // Weight duration proportionally to spoken syllable/char length + natural punctuation pauses
  const weights = rawChunks.map(chunk => {
    const wc = chunk.split(/\s+/).length;
    const pauseBonus = (chunk.match(/[.!?]/g)?.length || 0) * 2.2
      + (chunk.match(/[,;:—–]/g)?.length || 0) * 1.1;
    return Math.max(1, wc + chunk.length * 0.14 + pauseBonus);
  });
  const totalWeight = weights.reduce((acc, w) => acc + w, 0);

  let running = 0;
  return rawChunks.map((chunkText, idx) => {
    const isLast = idx === rawChunks.length - 1;
    const chunkDur = isLast
      ? Math.max(0.2, safeDur - running)
      : Math.max(0.2, (weights[idx] / totalWeight) * safeDur);
    const startOffset = Number(running.toFixed(3));
    const endOffset = isLast ? Number(safeDur.toFixed(3)) : Number((running + chunkDur).toFixed(3));
    running = endOffset;
    return {
      text: chunkText,
      startOffset,
      endOffset,
      durationSec: Number((endOffset - startOffset).toFixed(3)),
    };
  });
}

function formatSrtTimestamp(sec: number): string {
  const clamped = Math.max(0, Number.isFinite(sec) ? sec : 0);
  const totalMs = Math.round(clamped * 1000);
  const hours = Math.floor(totalMs / 3_600_000);
  const minutes = Math.floor((totalMs % 3_600_000) / 60_000);
  const seconds = Math.floor((totalMs % 60_000) / 1000);
  const millis = totalMs % 1000;
  return `${String(hours).padStart(2, "0")}:${String(minutes).padStart(2, "0")}:${String(seconds).padStart(2, "0")},${String(millis).padStart(3, "0")}`;
}

export function buildSrtSubtitles(cues: SubtitleCue[]): string {
  const valid = cues
    .map(c => ({
      start: Math.max(0, Number(c.start) || 0),
      end: Math.max(0, Number(c.end) || 0),
      text: String(c.text || "").replace(/\s+/g, " ").trim(),
      speaker: c.speaker ? String(c.speaker).trim() : undefined,
    }))
    .filter(c => c.text.length > 0 && c.end > c.start + 0.04)
    .sort((a, b) => a.start - b.start);

  if (valid.length === 0) return "";

  const blocks: string[] = [];
  for (let i = 0; i < valid.length; i++) {
    const cue = valid[i];
    const nextStart = i + 1 < valid.length ? valid[i + 1].start : Infinity;
    const safeEnd = Math.max(cue.start + 0.15, Math.min(cue.end, nextStart - 0.02));
    const lineText = cue.speaker ? `${cue.speaker}: ${cue.text}` : cue.text;
    blocks.push(
      `${i + 1}\n${formatSrtTimestamp(cue.start)} --> ${formatSrtTimestamp(safeEnd)}\n${lineText}`,
    );
  }
  return `${blocks.join("\n\n")}\n`;
}

function formatWebVttTimestamp(sec: number): string {
  const clamped = Math.max(0, Number.isFinite(sec) ? sec : 0);
  const totalMs = Math.round(clamped * 1000);
  const hours = Math.floor(totalMs / 3_600_000);
  const minutes = Math.floor((totalMs % 3_600_000) / 60_000);
  const seconds = Math.floor((totalMs % 60_000) / 1000);
  const millis = totalMs % 1000;
  return `${String(hours).padStart(2, "0")}:${String(minutes).padStart(2, "0")}:${String(seconds).padStart(2, "0")}.${String(millis).padStart(3, "0")}`;
}

export function buildWebVttSubtitles(cues: SubtitleCue[]): string {
  const valid = cues
    .map(c => ({
      start: Math.max(0, Number(c.start) || 0),
      end: Math.max(0, Number(c.end) || 0),
      text: String(c.text || "").replace(/\s+/g, " ").trim(),
      speaker: c.speaker ? String(c.speaker).trim() : undefined,
    }))
    .filter(c => c.text.length > 0 && c.end > c.start + 0.04)
    .sort((a, b) => a.start - b.start);

  if (valid.length === 0) return "";

  const blocks: string[] = [];
  for (let i = 0; i < valid.length; i++) {
    const cue = valid[i];
    const nextStart = i + 1 < valid.length ? valid[i + 1].start : Infinity;
    const safeEnd = Math.max(cue.start + 0.15, Math.min(cue.end, nextStart - 0.02));
    const safeText = cue.text.replace(/-->/g, "→");
    const lineText = cue.speaker ? `${cue.speaker}: ${safeText}` : safeText;
    blocks.push(
      `${formatWebVttTimestamp(cue.start)} --> ${formatWebVttTimestamp(safeEnd)}\n${lineText}`,
    );
  }
  return `WEBVTT\n\n${blocks.join("\n\n")}\n\n`;
}

export function computeVideoChapters(
  scenes: Array<{ title: string; kicker?: string; durationSec: number }>,
  crossfadeSec: number,
): VideoChapter[] {
  if (!Array.isArray(scenes) || scenes.length === 0) return [];
  const safeCrossfade = Math.max(0, Number.isFinite(crossfadeSec) ? crossfadeSec : 0);
  const durations = scenes.map(s =>
    Number.isFinite(s.durationSec) && s.durationSec > 0 ? s.durationSec : 0,
  );

  // Mirror stitchVideoClipsWithXfade's exact xfade offset math so chapter boundaries align
  // frame-accurately with the stitched video transitions and audio segment starts.
  const offsets: number[] = [0];
  let cumulative = durations[0];
  for (let i = 1; i < scenes.length; i++) {
    const minPair = Math.min(durations[i - 1], durations[i]);
    const xfadeDur = safeCrossfade > 0 && minPair > 0
      ? Math.min(safeCrossfade, Math.max(0.15, minPair * 0.25))
      : 0;
    const offset = xfadeDur > 0
      ? Math.max(0.1, Number((cumulative - xfadeDur).toFixed(3)))
      : Number(cumulative.toFixed(3));
    offsets.push(offset);
    cumulative = offset + durations[i];
  }

  const round1 = (t: number) => Math.round(Math.max(0, t) * 10) / 10;

  return scenes.map((scene, i) => {
    const rawStart = offsets[i];
    const rawEnd = i + 1 < scenes.length ? offsets[i + 1] : cumulative;
    const startSeconds = round1(rawStart);
    const endSeconds = Math.max(startSeconds, round1(rawEnd));
    const title = String(scene.title || "").trim() || `Chapter ${i + 1}`;
    const kicker = scene.kicker ? String(scene.kicker).trim() : undefined;
    return {
      index: i,
      title,
      ...(kicker ? { kicker } : {}),
      startSeconds,
      endSeconds,
    };
  });
}

// ---- 3. Clean Plain-Text & XML/SVG Helpers ---------------------------------

const INTERNAL_BRAND_RE =
  /\b(?:nano\s*banana(?:\s+pro|\s+\d+)?|google\s+genai|vertex\s*ai|imagen(?:\s*\d+)?|veo(?:\s*\d+(?:\.\d+)?)?|meeker\s+internal|adk\s+agent)\b/gi;
const STRICT_FOOTER_BRAND_RE =
  /\b(?:nano\s*banana(?:\s+pro|\s+\d+)?|gemini(?:\s+[\d.]+(?:\s*(?:pro|flash|ultra|live|image|preview))*)?|vertex\s*ai|google\s+genai|imagen(?:\s*\d+)?|veo(?:\s*\d+(?:\.\d+)?)?|meeker\s+internal|adk\s+agent)\b/gi;
const GENERATED_CREDIT_RE = /\b(?:generated|created|powered|rendered|made|produced)\s+(?:by|with|using)\s+[^.,;|]+/gi;

function stripInternalMentions(raw: string, strictFooter = false): string {
  return String(raw || "")
    .replace(GENERATED_CREDIT_RE, "")
    .replace(strictFooter ? STRICT_FOOTER_BRAND_RE : INTERNAL_BRAND_RE, "")
    .replace(/\(\s*\)/g, "")
    .replace(/\s*[,;|·—–-]+\s*$/g, "")
    .replace(/^\s*[,;|·—–-]+\s*/g, "")
    .replace(/\s{2,}/g, " ")
    .trim();
}

function cleanSlideText(raw: unknown, maxLen: number): string {
  const cleaned = String(raw || "")
    .replace(/```[\s\S]*?```/g, " ")
    .replace(/!\[[^\]]*\]\([^)]+\)/g, " ")
    .replace(/\[([^\]]+)\]\([^)]+\)/g, "$1")
    .replace(/\[\d+(?:\s*,\s*\d+)*\]/g, "")
    .replace(/\{\{\s*FIGURE\s*:[^}]*\}\}/gi, "")
    .replace(/[*_`~#>|]/g, "")
    .replace(/\s+/g, " ")
    .trim();
  const stripped = stripInternalMentions(cleaned, false);
  if (stripped.length <= maxLen) return stripped;
  const budget = Math.max(1, maxLen - 1);
  let cutIdx = budget;
  if (stripped[budget] && !/\s/.test(stripped[budget])) {
    const lastSpace = stripped.lastIndexOf(" ", budget);
    if (lastSpace > 0) cutIdx = lastSpace;
  }
  const best = stripped.slice(0, cutIdx).replace(/[\s,;:(\[/\-–—&]+$/, "").trim();
  return `${best || stripped.slice(0, budget).trimEnd()}…`;
}

function escXml(s: string): string {
  return String(s ?? "")
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&apos;");
}

function wrapSvgText(
  raw: string,
  maxWidthPx: number,
  fontSizePx: number,
  maxLines: number,
  widthRatio = 0.56,
): string[] {
  const clean = String(raw || "").replace(/\s+/g, " ").trim();
  if (!clean) return [];
  const maxChars = Math.max(8, Math.floor((maxWidthPx * 0.92) / (fontSizePx * widthRatio)));
  if (clean.length <= maxChars || maxLines <= 1) {
    return [clean.length <= maxChars ? clean : `${clean.slice(0, Math.max(4, maxChars - 1)).trimEnd()}…`];
  }
  const words = clean.split(" ");
  const lines: string[] = [];
  let current = "";
  for (let i = 0; i < words.length; i++) {
    const word = words[i];
    const candidate = current ? `${current} ${word}` : word;
    if (candidate.length <= maxChars) {
      current = candidate;
    } else if (!current) {
      lines.push(`${word.slice(0, Math.max(4, maxChars - 1))}…`);
      if (lines.length >= maxLines) return lines;
    } else {
      lines.push(current);
      if (lines.length >= maxLines - 1) {
        const rest = words.slice(i).join(" ");
        lines.push(rest.length <= maxChars ? rest : `${rest.slice(0, Math.max(4, maxChars - 1)).trimEnd()}…`);
        return lines;
      }
      current = word;
    }
  }
  if (current) {
    lines.push(current.length <= maxChars ? current : `${current.slice(0, Math.max(4, maxChars - 1)).trimEnd()}…`);
  }
  return lines.slice(0, maxLines);
}

function svgTextBlock(opts: {
  x: number;
  y: number;
  lines: string[];
  lineHeight: number;
  fontFamily: string;
  fontSize: number;
  fontWeight?: number | string;
  fill: string;
  anchor?: "start" | "middle" | "end";
  letterSpacing?: number;
}): string {
  if (opts.lines.length === 0) return "";
  const anchorAttr = opts.anchor && opts.anchor !== "start" ? ` text-anchor="${opts.anchor}"` : "";
  const weightAttr = opts.fontWeight ? ` font-weight="${opts.fontWeight}"` : "";
  const lsAttr = opts.letterSpacing ? ` letter-spacing="${opts.letterSpacing}"` : "";
  if (opts.lines.length === 1) {
    return `<text x="${opts.x.toFixed(1)}" y="${opts.y.toFixed(1)}"${anchorAttr} font-family="${escXml(opts.fontFamily)}" font-size="${opts.fontSize}"${weightAttr}${lsAttr} fill="${opts.fill}">${escXml(opts.lines[0])}</text>`;
  }
  const tspans = opts.lines
    .map((line, i) => `<tspan x="${opts.x.toFixed(1)}" dy="${i === 0 ? 0 : opts.lineHeight}">${escXml(line)}</tspan>`)
    .join("");
  return `<text x="${opts.x.toFixed(1)}" y="${opts.y.toFixed(1)}"${anchorAttr} font-family="${escXml(opts.fontFamily)}" font-size="${opts.fontSize}"${weightAttr}${lsAttr} fill="${opts.fill}">${tspans}</text>`;
}

function roundedRectSubpath(x: number, y: number, w: number, h: number, r: number): string {
  const rad = Math.min(r, w / 2, h / 2);
  return [
    `M ${(x + rad).toFixed(1)} ${y.toFixed(1)}`,
    `H ${(x + w - rad).toFixed(1)}`,
    `A ${rad.toFixed(1)} ${rad.toFixed(1)} 0 0 1 ${(x + w).toFixed(1)} ${(y + rad).toFixed(1)}`,
    `V ${(y + h - rad).toFixed(1)}`,
    `A ${rad.toFixed(1)} ${rad.toFixed(1)} 0 0 1 ${(x + w - rad).toFixed(1)} ${(y + h).toFixed(1)}`,
    `H ${(x + rad).toFixed(1)}`,
    `A ${rad.toFixed(1)} ${rad.toFixed(1)} 0 0 1 ${x.toFixed(1)} ${(y + h - rad).toFixed(1)}`,
    `V ${(y + rad).toFixed(1)}`,
    `A ${rad.toFixed(1)} ${rad.toFixed(1)} 0 0 1 ${(x + rad).toFixed(1)} ${y.toFixed(1)}`,
    "Z",
  ].join(" ");
}

function buildSourceLine(sources?: GroundingSource[], brandKit?: BrandKit): string {
  const names: string[] = [];
  const seen = new Set<string>();
  for (const s of sources || []) {
    let host = "";
    try {
      const u = new URL(s.uri);
      const h = u.hostname.replace(/^www\./i, "");
      if (h && !h.includes("vertexaisearch.cloud.google.com")) host = h;
    } catch {
      // Fallback to title
    }
    const label = stripInternalMentions(host || cleanSlideText(s.title, 28), true);
    if (!label || seen.has(label.toLowerCase())) continue;
    seen.add(label.toLowerCase());
    names.push(label);
    if (names.length >= 3) break;
  }
  if (names.length > 0) return `Sources: ${names.join(" · ")}`;
  const cleanKit = sanitizeBrandKit(brandKit);
  return cleanKit?.enabled ? `${cleanKit.brandName} Research` : "Meeker Research Brief";
}

// ---- 4. Embedded Deterministic Chart SVG (Light & Dark Theme Aware!) -------

function embedChartIntoVideoSvg(opts: {
  spec: PublicationChartSpec;
  style: ReportStyle;
  palette: VideoPalette;
  x: number;
  y: number;
  width: number;
  height: number;
}): string {
  const { spec, style, palette, x, y, width, height } = opts;
  const chartBrandKit: BrandKit = {
    enabled: true,
    brandName: palette.brandName || "",
    primaryHex: palette.accessibleAccentHex,
    secondaryHex: palette.accessibleSecondaryHex,
    canvasHex: palette.surfaceBgHex,
  };

  let rawSvg = renderPublicationChartSVG(
    spec,
    palette.isDark ? "technical" : style,
    {
      canvasBgHex: palette.isDark ? undefined : palette.surfaceBgHex,
      borderless: true,
      showTopRule: false,
      brandKit: chartBrandKit,
    },
  );

  // Re-map technical light tokens cleanly to dark theme tokens when rendering on dark canvases
  if (palette.isDark) {
    rawSvg = rawSvg
      .replace(/fill="#F8FAFC"/gi, `fill="${palette.surfaceBgHex}"`)
      .replace(/fill="#FFFFFF"/gi, `fill="${palette.canvasBgHex}"`)
      .replace(/fill="#0F172A"/gi, `fill="${palette.inkHex}"`)
      .replace(/fill="#475569"/gi, `fill="${palette.mutedInkHex}"`)
      .replace(/fill="#334155"/gi, `fill="${palette.inkHex}"`)
      .replace(/stroke="#334155"/gi, `stroke="${palette.mutedInkHex}"`)
      .replace(/stroke="#E2E8F0"/gi, `stroke="${palette.gridHex}"`)
      .replace(/fill="#64748B"/gi, `fill="${palette.mutedInkHex}"`)
      .replace(/stroke="#64748B"/gi, `stroke="${palette.mutedInkHex}"`);
  }

  // Strip outer <svg ...> opening & closing tags and wrap inside nested positioned <svg>
  const inner = rawSvg
    .replace(/^<svg\b[^>]*>/i, "")
    .replace(/<\/svg>\s*$/i, "");

  return [
    `<rect x="${x}" y="${y}" width="${width}" height="${height}" rx="20" fill="${palette.surfaceBgHex}" stroke="${palette.borderHex}" stroke-width="1.5"/>`,
    `<svg x="${x + 14}" y="${y + 14}" width="${width - 28}" height="${height - 28}" viewBox="0 0 920 520" preserveAspectRatio="xMidYMid meet">`,
    inner,
    `</svg>`,
  ].join("\n");
}

// ---- 5. Deterministic Slide, Data Plate, Lower-Third & Caption SVG Renderers

function renderSlideHeaderChrome(opts: {
  width: number;
  kicker: string;
  palette: VideoPalette;
  brandLabel?: string;
}): string {
  const { width, kicker, palette, brandLabel } = opts;
  const innerRight = width - SAFE_MARGIN_X;
  const headerY = SAFE_MARGIN_TOP;
  const pillText = cleanSlideText(kicker || "INSIGHT", 32).toUpperCase();
  const pillW = Math.min(460, Math.max(150, pillText.length * 12.2 + 44));
  const cleanBrand = brandLabel ? cleanSlideText(brandLabel, 28) : "";

  const elements: string[] = [
    // Subtle top accent bar spanning safe width
    `<rect x="${SAFE_MARGIN_X}" y="${headerY - 18}" width="104" height="5" rx="2.5" fill="${palette.accessibleAccentHex}"/>`,
    // Kicker pill
    `<rect x="${SAFE_MARGIN_X}" y="${headerY}" width="${pillW.toFixed(0)}" height="38" rx="19" fill="${palette.surfaceBgHex}" stroke="${palette.borderHex}" stroke-width="1.2"/>`,
    `<circle cx="${SAFE_MARGIN_X + 20}" cy="${headerY + 19}" r="5" fill="${palette.accessibleAccentHex}"/>`,
    `<text x="${SAFE_MARGIN_X + 34}" y="${headerY + 25}" font-family="${escXml(palette.monoFontCss)}" font-size="16" font-weight="700" letter-spacing="1.2" fill="${palette.accessibleAccentHex}">${escXml(pillText)}</text>`,
  ];
  // Only render an explicit user-configured Brand Kit name — NEVER visual style/theme names or scene/page numbers!
  if (cleanBrand) {
    elements.push(
      `<text x="${innerRight}" y="${headerY + 25}" text-anchor="end" font-family="${escXml(palette.bodyFontCss)}" font-size="16" font-weight="600" fill="${palette.mutedInkHex}">${escXml(cleanBrand)}</text>`,
    );
  }
  elements.push(
    // Crisp hairline divider
    `<line x1="${SAFE_MARGIN_X}" y1="${headerY + 58}" x2="${innerRight}" y2="${headerY + 58}" stroke="${palette.borderHex}" stroke-width="1.2"/>`,
  );
  return elements.join("\n");
}

function renderSlideFooterChrome(opts: {
  width: number;
  height: number;
  palette: VideoPalette;
  footerSourceLine?: string;
}): string {
  const { width, height, palette, footerSourceLine } = opts;
  const footerY = height - SAFE_MARGIN_BOTTOM - 8;
  const innerRight = width - SAFE_MARGIN_X;
  const sourceText = cleanSlideText(footerSourceLine || "Meeker Research", width > 1200 ? 96 : 56);

  return [
    `<line x1="${SAFE_MARGIN_X}" y1="${footerY - 22}" x2="${innerRight}" y2="${footerY - 22}" stroke="${palette.borderHex}" stroke-width="1"/>`,
    `<text x="${SAFE_MARGIN_X}" y="${footerY + 5}" font-family="${escXml(palette.bodyFontCss)}" font-size="16" fill="${palette.mutedInkHex}">${escXml(sourceText)}</text>`,
  ].join("\n");
}

/**
 * Renders a deterministic 1920x1080 (landscape) or 1080x1920 (portrait) Explainer scene SVG.
 * - Enforces locked safe margins: 88px left/right, 56px top, 150px bottom clearance.
 * - When `scene.hasArtworkWindow` is true, punches a 100% transparent rounded-rectangle cutout
 *   using `fill-rule="evenodd"` + crisp border frame so Nano Banana artwork animates via
 *   Ken Burns strictly inside that window while typography & chrome remain 100% locked!
 */
export function renderVideoSceneSvg(opts: {
  scene: VideoExplainerScene;
  totalScenes: number;
  aspectRatio: VideoAspectRatio;
  palette: VideoPalette;
  style: ReportStyle;
  brandKit?: BrandKit;
  footerSourceLine?: string;
}): string {
  const { scene, aspectRatio, palette, style, footerSourceLine } = opts;
  const { width, height } = getVideoCanvasSize(aspectRatio);
  const isPortrait = aspectRatio === "portrait";
  const innerW = width - SAFE_MARGIN_X * 2;
  const brandLabel = palette.brandName || "";

  const layers: string[] = [];

  // 1. Background layer (with transparent cutout hole if scene displays Nano Banana artwork!)
  if (scene.hasArtworkWindow) {
    const art = getExplainerArtworkRect(aspectRatio);
    const outerPath = `M 0 0 H ${width} V ${height} H 0 Z`;
    const holePath = roundedRectSubpath(art.x, art.y, art.w, art.h, art.r);
    layers.push(
      `<path d="${outerPath} ${holePath}" fill="${palette.canvasBgHex}" fill-rule="evenodd"/>`,
    );
    // Crisp architectural frame border strictly around the transparent artwork cutout
    layers.push(
      `<rect x="${art.x}" y="${art.y}" width="${art.w}" height="${art.h}" rx="${art.r}" ry="${art.r}" fill="none" stroke="${palette.borderHex}" stroke-width="2.5"/>`,
      `<rect x="${art.x + 1}" y="${art.y + 1}" width="${art.w - 2}" height="${art.h - 2}" rx="${art.r - 1}" ry="${art.r - 1}" fill="none" stroke="${palette.accessibleAccentHex}" stroke-opacity="0.35" stroke-width="1"/>`,
    );
  } else {
    layers.push(`<rect x="0" y="0" width="${width}" height="${height}" fill="${palette.canvasBgHex}"/>`);
  }

  // Subtle geometric theme decoration (blueprint drafting ticks on dark/technical themes, strictly in safe corners)
  if (palette.visualThemeId === "vintage_blueprint") {
    layers.push(
      `<line x1="${SAFE_MARGIN_X - 24}" y1="${SAFE_MARGIN_TOP - 18}" x2="${SAFE_MARGIN_X - 24}" y2="${height - SAFE_MARGIN_BOTTOM}" stroke="${palette.gridHex}" stroke-width="1" stroke-dasharray="6,6"/>`,
    );
  }

  // 2. Locked Header & Footer Chrome (strictly inside 88px/56px/150px safe margins)
  layers.push(renderSlideHeaderChrome({
    width,
    kicker: scene.kicker,
    palette,
    brandLabel,
  }));
  layers.push(renderSlideFooterChrome({
    width,
    height,
    palette,
    footerSourceLine,
  }));

  // 3. Scene Layout Body
  if (scene.layout === "chart" && scene.chartSpec) {
    if (!isPortrait) {
      // Landscape Chart Plate (1920x1080)
      const headLines = wrapSvgText(scene.headline, innerW, 44, 2, 0.56);
      layers.push(svgTextBlock({
        x: SAFE_MARGIN_X,
        y: 176,
        lines: headLines,
        lineHeight: 52,
        fontFamily: palette.displayFontCss,
        fontSize: 44,
        fontWeight: 700,
        fill: palette.inkHex,
      }));
      const subY = 176 + (headLines.length - 1) * 52 + 34;
      const subLines = wrapSvgText(scene.subtitle, innerW, 22, 2, 0.53);
      layers.push(svgTextBlock({
        x: SAFE_MARGIN_X,
        y: subY,
        lines: subLines,
        lineHeight: 30,
        fontFamily: palette.bodyFontCss,
        fontSize: 22,
        fill: palette.mutedInkHex,
      }));

      const contentTop = Math.max(286, subY + subLines.length * 30 + 18);
      const contentH = Math.max(460, height - SAFE_MARGIN_BOTTOM - 46 - contentTop);
      const hasRightPanel = Boolean(scene.stat || (scene.bullets && scene.bullets.length > 0));
      const chartW = hasRightPanel ? 1160 : innerW;

      layers.push(embedChartIntoVideoSvg({
        spec: scene.chartSpec,
        style,
        palette,
        x: SAFE_MARGIN_X,
        y: contentTop,
        width: chartW,
        height: contentH,
      }));

      if (hasRightPanel) {
        const panelX = SAFE_MARGIN_X + chartW + 36;
        const panelW = innerW - chartW - 36;
        let curY = contentTop;

        if (scene.stat) {
          const statH = 196;
          layers.push(
            `<rect x="${panelX}" y="${curY}" width="${panelW}" height="${statH}" rx="20" fill="${palette.surfaceBgHex}" stroke="${palette.borderHex}" stroke-width="1.5"/>`,
            `<rect x="${panelX}" y="${curY}" width="8" height="${statH}" rx="4" fill="${palette.accessibleAccentHex}"/>`,
            svgTextBlock({
              x: panelX + 30,
              y: curY + 76,
              lines: wrapSvgText(scene.stat.value, panelW - 56, 56, 1, 0.58),
              lineHeight: 60,
              fontFamily: palette.displayFontCss,
              fontSize: 56,
              fontWeight: 800,
              fill: palette.accessibleAccentHex,
            }),
            svgTextBlock({
              x: panelX + 30,
              y: curY + 120,
              lines: wrapSvgText(scene.stat.label, panelW - 56, 21, 2, 0.54),
              lineHeight: 27,
              fontFamily: palette.bodyFontCss,
              fontSize: 21,
              fontWeight: 700,
              fill: palette.inkHex,
            }),
            scene.stat.note
              ? svgTextBlock({
                  x: panelX + 30,
                  y: curY + 170,
                  lines: wrapSvgText(scene.stat.note, panelW - 56, 16.5, 1, 0.53),
                  lineHeight: 22,
                  fontFamily: palette.bodyFontCss,
                  fontSize: 16.5,
                  fill: palette.mutedInkHex,
                })
              : "",
          );
          curY += statH + 22;
        }

        const takeaways = (scene.bullets || []).slice(0, 2);
        const remainingH = contentTop + contentH - curY;
        const cardH = takeaways.length > 0 ? Math.min(180, Math.floor((remainingH - (takeaways.length - 1) * 16) / takeaways.length)) : 0;
        takeaways.forEach((b, idx) => {
          const cy = curY + idx * (cardH + 16);
          layers.push(
            `<rect x="${panelX}" y="${cy}" width="${panelW}" height="${cardH}" rx="18" fill="${palette.surfaceBgHex}" stroke="${palette.borderHex}" stroke-width="1.2"/>`,
            svgTextBlock({
              x: panelX + 26,
              y: cy + 38,
              lines: wrapSvgText(b.label.toUpperCase(), panelW - 52, 16, 1, 0.58),
              lineHeight: 22,
              fontFamily: palette.monoFontCss,
              fontSize: 16,
              fontWeight: 700,
              fill: palette.accessibleSecondaryHex,
              letterSpacing: 0.7,
            }),
            svgTextBlock({
              x: panelX + 26,
              y: cy + 72,
              lines: wrapSvgText(b.text, panelW - 52, 19.5, 3, 0.54),
              lineHeight: 26,
              fontFamily: palette.bodyFontCss,
              fontSize: 19.5,
              fill: palette.inkHex,
            }),
          );
        });
      }
    } else {
      // Portrait Chart Plate (1080x1920)
      const headLines = wrapSvgText(scene.headline, innerW, 46, 3, 0.56);
      layers.push(svgTextBlock({
        x: SAFE_MARGIN_X,
        y: 184,
        lines: headLines,
        lineHeight: 56,
        fontFamily: palette.displayFontCss,
        fontSize: 46,
        fontWeight: 700,
        fill: palette.inkHex,
      }));
      const subY = 184 + (headLines.length - 1) * 56 + 40;
      const subLines = wrapSvgText(scene.subtitle, innerW, 24, 2, 0.54);
      layers.push(svgTextBlock({
        x: SAFE_MARGIN_X,
        y: subY,
        lines: subLines,
        lineHeight: 34,
        fontFamily: palette.bodyFontCss,
        fontSize: 24,
        fill: palette.mutedInkHex,
      }));

      const chartTop = Math.max(390, subY + subLines.length * 34 + 28);
      const chartH = 560;
      layers.push(embedChartIntoVideoSvg({
        spec: scene.chartSpec,
        style,
        palette,
        x: SAFE_MARGIN_X,
        y: chartTop,
        width: innerW,
        height: chartH,
      }));

      let curY = chartTop + chartH + 34;
      if (scene.stat) {
        layers.push(
          `<rect x="${SAFE_MARGIN_X}" y="${curY}" width="${innerW}" height="170" rx="20" fill="${palette.surfaceBgHex}" stroke="${palette.borderHex}" stroke-width="1.5"/>`,
          `<rect x="${SAFE_MARGIN_X}" y="${curY}" width="10" height="170" rx="5" fill="${palette.accessibleAccentHex}"/>`,
          svgTextBlock({
            x: SAFE_MARGIN_X + 34,
            y: curY + 78,
            lines: wrapSvgText(scene.stat.value, 320, 56, 1, 0.58),
            lineHeight: 60,
            fontFamily: palette.displayFontCss,
            fontSize: 56,
            fontWeight: 800,
            fill: palette.accessibleAccentHex,
          }),
          svgTextBlock({
            x: SAFE_MARGIN_X + 360,
            y: curY + 62,
            lines: wrapSvgText(scene.stat.label, innerW - 390, 24, 2, 0.54),
            lineHeight: 30,
            fontFamily: palette.bodyFontCss,
            fontSize: 24,
            fontWeight: 700,
            fill: palette.inkHex,
          }),
          scene.stat.note
            ? svgTextBlock({
                x: SAFE_MARGIN_X + 360,
                y: curY + 126,
                lines: wrapSvgText(scene.stat.note, innerW - 390, 19, 1, 0.53),
                lineHeight: 24,
                fontFamily: palette.bodyFontCss,
                fontSize: 19,
                fill: palette.mutedInkHex,
              })
            : "",
        );
        curY += 196;
      }

      const takeaways = (scene.bullets || []).slice(0, 2);
      takeaways.forEach((b, idx) => {
        const cy = curY + idx * 182;
        if (cy + 162 > height - SAFE_MARGIN_BOTTOM - 36) return;
        layers.push(
          `<rect x="${SAFE_MARGIN_X}" y="${cy}" width="${innerW}" height="162" rx="18" fill="${palette.surfaceBgHex}" stroke="${palette.borderHex}" stroke-width="1.2"/>`,
          svgTextBlock({
            x: SAFE_MARGIN_X + 28,
            y: cy + 42,
            lines: wrapSvgText(b.label.toUpperCase(), innerW - 56, 18, 1, 0.58),
            lineHeight: 24,
            fontFamily: palette.monoFontCss,
            fontSize: 18,
            fontWeight: 700,
            fill: palette.accessibleSecondaryHex,
            letterSpacing: 0.8,
          }),
          svgTextBlock({
            x: SAFE_MARGIN_X + 28,
            y: cy + 82,
            lines: wrapSvgText(b.text, innerW - 56, 22, 3, 0.54),
            lineHeight: 29,
            fontFamily: palette.bodyFontCss,
            fontSize: 22,
            fill: palette.inkHex,
          }),
        );
      });
    }
  } else {
    // Artwork-window layouts: "hero" | "stat" | "bullets"
    const colX = SAFE_MARGIN_X;
    const colW = isPortrait ? innerW : 888;
    const contentStartY = isPortrait
      ? (scene.hasArtworkWindow ? 726 : 196)
      : 204;

    const headSize = scene.layout === "hero" ? (isPortrait ? 56 : 56) : (isPortrait ? 48 : 44);
    const headLH = Math.round(headSize * 1.18);
    const headMaxLines = scene.layout === "hero" ? 3 : 2;
    const headLines = wrapSvgText(scene.headline, colW, headSize, headMaxLines, 0.57);

    layers.push(svgTextBlock({
      x: colX,
      y: contentStartY,
      lines: headLines,
      lineHeight: headLH,
      fontFamily: palette.displayFontCss,
      fontSize: headSize,
      fontWeight: 800,
      fill: palette.inkHex,
    }));

    let curY = contentStartY + (headLines.length - 1) * headLH + 42;
    const subSize = scene.layout === "hero" ? 26 : 22;
    const subLH = Math.round(subSize * 1.38);
    const subLines = wrapSvgText(scene.subtitle, colW, subSize, scene.layout === "hero" ? 4 : 2, 0.54);
    layers.push(svgTextBlock({
      x: colX,
      y: curY,
      lines: subLines,
      lineHeight: subLH,
      fontFamily: palette.bodyFontCss,
      fontSize: subSize,
      fill: palette.mutedInkHex,
    }));
    curY += subLines.length * subLH + 28;

    const maxBottomY = height - SAFE_MARGIN_BOTTOM - 44;

    if (scene.layout === "stat" && scene.stat) {
      const cardH = Math.min(isPortrait ? 270 : 244, Math.max(170, maxBottomY - curY - 140));
      layers.push(
        `<rect x="${colX}" y="${curY}" width="${colW}" height="${cardH}" rx="22" fill="${palette.surfaceBgHex}" stroke="${palette.borderHex}" stroke-width="1.5"/>`,
        `<rect x="${colX}" y="${curY}" width="10" height="${cardH}" rx="5" fill="${palette.accessibleAccentHex}"/>`,
        svgTextBlock({
          x: colX + 36,
          y: curY + 96,
          lines: wrapSvgText(scene.stat.value, colW - 72, 74, 1, 0.58),
          lineHeight: 80,
          fontFamily: palette.displayFontCss,
          fontSize: 74,
          fontWeight: 800,
          fill: palette.accessibleAccentHex,
        }),
        svgTextBlock({
          x: colX + 36,
          y: curY + 148,
          lines: wrapSvgText(scene.stat.label, colW - 72, 26, 2, 0.54),
          lineHeight: 33,
          fontFamily: palette.bodyFontCss,
          fontSize: 26,
          fontWeight: 700,
          fill: palette.inkHex,
        }),
        scene.stat.note
          ? svgTextBlock({
              x: colX + 36,
              y: curY + cardH - 28,
              lines: wrapSvgText(scene.stat.note, colW - 72, 19, 1, 0.53),
              lineHeight: 24,
              fontFamily: palette.bodyFontCss,
              fontSize: 19,
              fill: palette.mutedInkHex,
            })
          : "",
      );
      curY += cardH + 24;
    }

    const bullets = (scene.bullets || []).slice(0, scene.layout === "hero" ? 2 : 3);
    if (bullets.length > 0 && curY + 100 < maxBottomY) {
      const gap = isPortrait ? 20 : 16;
      const availH = maxBottomY - curY;
      const cardH = Math.min(isPortrait ? 185 : 142, Math.max(96, Math.floor((availH - gap * (bullets.length - 1)) / bullets.length)));
      bullets.forEach((b, idx) => {
        const by = curY + idx * (cardH + gap);
        if (by + cardH > maxBottomY + 4) return;
        const badgeColor = idx % 2 === 0 ? palette.accessibleAccentHex : palette.accessibleSecondaryHex;
        const badgeInk = pickContrastingInkHex(badgeColor, "#FFFFFF", "#0F172A");
        layers.push(
          `<rect x="${colX}" y="${by}" width="${colW}" height="${cardH}" rx="18" fill="${palette.surfaceBgHex}" stroke="${palette.borderHex}" stroke-width="1.2"/>`,
          `<rect x="${colX + 22}" y="${by + 22}" width="34" height="34" rx="10" fill="${badgeColor}"/>`,
          `<text x="${colX + 39}" y="${by + 45}" text-anchor="middle" font-family="${escXml(palette.monoFontCss)}" font-size="16" font-weight="700" fill="${badgeInk}">${idx + 1}</text>`,
          svgTextBlock({
            x: colX + 72,
            y: by + 44,
            lines: wrapSvgText(b.label, colW - 96, 21, 1, 0.56),
            lineHeight: 26,
            fontFamily: palette.bodyFontCss,
            fontSize: 21,
            fontWeight: 700,
            fill: palette.inkHex,
          }),
          svgTextBlock({
            x: colX + 72,
            y: by + 76,
            lines: wrapSvgText(b.text, colW - 96, 19.5, cardH >= 145 ? 3 : 2, 0.54),
            lineHeight: 25,
            fontFamily: palette.bodyFontCss,
            fontSize: 19.5,
            fill: palette.mutedInkHex,
          }),
        );
      });
    } else if (scene.layout === "hero" && scene.stat && curY + 130 < maxBottomY) {
      // Hero accent KPI pill at bottom of left/lower hero column
      layers.push(
        `<rect x="${colX}" y="${curY + 12}" width="${colW}" height="128" rx="20" fill="${palette.surfaceBgHex}" stroke="${palette.borderHex}" stroke-width="1.5"/>`,
        `<rect x="${colX}" y="${curY + 12}" width="8" height="128" rx="4" fill="${palette.accessibleAccentHex}"/>`,
        svgTextBlock({
          x: colX + 32,
          y: curY + 78,
          lines: wrapSvgText(scene.stat.value, 280, 44, 1, 0.58),
          lineHeight: 48,
          fontFamily: palette.displayFontCss,
          fontSize: 44,
          fontWeight: 800,
          fill: palette.accessibleAccentHex,
        }),
        svgTextBlock({
          x: colX + 318,
          y: curY + 62,
          lines: wrapSvgText(scene.stat.label, colW - 344, 21, 2, 0.54),
          lineHeight: 26,
          fontFamily: palette.bodyFontCss,
          fontSize: 21,
          fontWeight: 700,
          fill: palette.inkHex,
        }),
        scene.stat.note
          ? svgTextBlock({
              x: colX + 318,
              y: curY + 114,
              lines: wrapSvgText(scene.stat.note, colW - 344, 16.5, 1, 0.53),
              lineHeight: 22,
              fontFamily: palette.bodyFontCss,
              fontSize: 16.5,
              fill: palette.mutedInkHex,
            })
          : "",
      );
    }
  }

  return [
    `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ${width} ${height}" width="${width}" height="${height}">`,
    ...layers.filter(Boolean),
    `</svg>`,
  ].join("\n");
}

/**
 * Renders a razor-sharp themed Data/KPI Scorecard plate for Cinematic segments c2 & c4.
 */
export function renderCinematicDataPlateSvg(opts: {
  segment: VideoCinematicSegment;
  totalSegments: number;
  aspectRatio: VideoAspectRatio;
  palette: VideoPalette;
  style: ReportStyle;
  footerSourceLine?: string;
}): string {
  const { segment, aspectRatio, palette, style, footerSourceLine } = opts;
  const { width, height } = getVideoCanvasSize(aspectRatio);
  const isPortrait = aspectRatio === "portrait";
  const innerW = width - SAFE_MARGIN_X * 2;
  const brandLabel = palette.brandName || "";

  const layers: string[] = [
    `<rect x="0" y="0" width="${width}" height="${height}" fill="${palette.canvasBgHex}"/>`,
    renderSlideHeaderChrome({
      width,
      kicker: segment.kicker,
      palette,
      brandLabel,
    }),
    renderSlideFooterChrome({
      width,
      height,
      palette,
      footerSourceLine,
    }),
  ];

  // Title & Subtitle
  const headSize = isPortrait ? 46 : 44;
  const headLines = wrapSvgText(segment.headline, innerW, headSize, 2, 0.56);
  layers.push(svgTextBlock({
    x: SAFE_MARGIN_X,
    y: 176,
    lines: headLines,
    lineHeight: Math.round(headSize * 1.18),
    fontFamily: palette.displayFontCss,
    fontSize: headSize,
    fontWeight: 800,
    fill: palette.inkHex,
  }));
  const subY = 176 + (headLines.length - 1) * Math.round(headSize * 1.18) + 34;
  const subLines = wrapSvgText(segment.subtitle, innerW, isPortrait ? 23 : 21, 2, 0.54);
  layers.push(svgTextBlock({
    x: SAFE_MARGIN_X,
    y: subY,
    lines: subLines,
    lineHeight: isPortrait ? 31 : 28,
    fontFamily: palette.bodyFontCss,
    fontSize: isPortrait ? 23 : 21,
    fill: palette.mutedInkHex,
  }));

  // 3 KPI Strip
  const kpis = (segment.kpis || []).slice(0, 3);
  let nextY = subY + subLines.length * (isPortrait ? 31 : 28) + 24;
  if (kpis.length > 0) {
    if (!isPortrait) {
      const gap = 28;
      const cardW = Math.floor((innerW - gap * (kpis.length - 1)) / kpis.length);
      const cardH = 158;
      kpis.forEach((kpi, idx) => {
        const kx = SAFE_MARGIN_X + idx * (cardW + gap);
        const topAccent = idx === 0 ? palette.accessibleAccentHex : idx === 1 ? palette.accessibleSecondaryHex : palette.accessibleAccentHex;
        layers.push(
          `<rect x="${kx}" y="${nextY}" width="${cardW}" height="${cardH}" rx="18" fill="${palette.surfaceBgHex}" stroke="${palette.borderHex}" stroke-width="1.5"/>`,
          `<rect x="${kx}" y="${nextY}" width="${cardW}" height="5" rx="2.5" fill="${topAccent}"/>`,
          svgTextBlock({
            x: kx + 26,
            y: nextY + 66,
            lines: wrapSvgText(kpi.value, cardW - 52, 46, 1, 0.58),
            lineHeight: 50,
            fontFamily: palette.displayFontCss,
            fontSize: 46,
            fontWeight: 800,
            fill: topAccent,
          }),
          svgTextBlock({
            x: kx + 26,
            y: nextY + 104,
            lines: wrapSvgText(kpi.label, cardW - 52, 19.5, 1, 0.54),
            lineHeight: 24,
            fontFamily: palette.bodyFontCss,
            fontSize: 19.5,
            fontWeight: 700,
            fill: palette.inkHex,
          }),
          kpi.note
            ? svgTextBlock({
                x: kx + 26,
                y: nextY + 134,
                lines: wrapSvgText(kpi.note, cardW - 52, 16, 1, 0.53),
                lineHeight: 20,
                fontFamily: palette.bodyFontCss,
                fontSize: 16,
                fill: palette.mutedInkHex,
              })
            : "",
        );
      });
      nextY += cardH + 28;
    } else {
      const cardH = 114;
      const gap = 16;
      kpis.forEach((kpi, idx) => {
        const ky = nextY + idx * (cardH + gap);
        const accent = idx % 2 === 0 ? palette.accessibleAccentHex : palette.accessibleSecondaryHex;
        layers.push(
          `<rect x="${SAFE_MARGIN_X}" y="${ky}" width="${innerW}" height="${cardH}" rx="18" fill="${palette.surfaceBgHex}" stroke="${palette.borderHex}" stroke-width="1.5"/>`,
          `<rect x="${SAFE_MARGIN_X}" y="${ky}" width="8" height="${cardH}" rx="4" fill="${accent}"/>`,
          svgTextBlock({
            x: SAFE_MARGIN_X + 30,
            y: ky + 70,
            lines: wrapSvgText(kpi.value, 280, 44, 1, 0.58),
            lineHeight: 48,
            fontFamily: palette.displayFontCss,
            fontSize: 44,
            fontWeight: 800,
            fill: accent,
          }),
          svgTextBlock({
            x: SAFE_MARGIN_X + 320,
            y: ky + 48,
            lines: wrapSvgText(kpi.label, innerW - 348, 22, 1, 0.54),
            lineHeight: 26,
            fontFamily: palette.bodyFontCss,
            fontSize: 22,
            fontWeight: 700,
            fill: palette.inkHex,
          }),
          kpi.note
            ? svgTextBlock({
                x: SAFE_MARGIN_X + 320,
                y: ky + 84,
                lines: wrapSvgText(kpi.note, innerW - 348, 17.5, 1, 0.53),
                lineHeight: 22,
                fontFamily: palette.bodyFontCss,
                fontSize: 17.5,
                fill: palette.mutedInkHex,
              })
            : "",
        );
      });
      nextY += kpis.length * cardH + (kpis.length - 1) * gap + 28;
    }
  }

  const maxBottomY = height - SAFE_MARGIN_BOTTOM - 44;
  const panelH = Math.max(280, maxBottomY - nextY);

  // Lower Body: Scorecard Table (c2) OR Chart/Frontier Breakdown (c4)
  if (segment.tableRows && segment.tableRows.length > 0) {
    const cols = segment.tableColumns || ["BENCHMARK", "METRIC", "CONTEXT", "TAKEAWAY"];
    const rows = segment.tableRows.slice(0, isPortrait ? 5 : 4);
    const headerH = 56;
    const rowH = Math.min(isPortrait ? 156 : 86, Math.floor((panelH - headerH) / Math.max(1, rows.length)));
    const tableH = headerH + rowH * rows.length;

    layers.push(
      `<rect x="${SAFE_MARGIN_X}" y="${nextY}" width="${innerW}" height="${tableH}" rx="20" fill="${palette.surfaceBgHex}" stroke="${palette.borderHex}" stroke-width="1.5"/>`,
      `<rect x="${SAFE_MARGIN_X}" y="${nextY}" width="${innerW}" height="${headerH}" rx="20" fill="${palette.darkBgHex}"/>`,
      `<rect x="${SAFE_MARGIN_X}" y="${nextY + headerH - 18}" width="${innerW}" height="18" fill="${palette.darkBgHex}"/>`,
    );

    const headerInk = pickContrastingInkHex(palette.darkBgHex, "#FFFFFF", "#0F172A");
    const colOffsets = isPortrait
      ? [0.03, 0.34, 0.58, 0.78]
      : [0.025, 0.29, 0.50, 0.71];
    const colWidths = isPortrait
      ? [innerW * 0.29, innerW * 0.22, innerW * 0.19, innerW * 0.20]
      : [innerW * 0.25, innerW * 0.20, innerW * 0.20, innerW * 0.27];

    cols.forEach((col, cIdx) => {
      layers.push(
        `<text x="${(SAFE_MARGIN_X + innerW * colOffsets[cIdx]).toFixed(1)}" y="${nextY + 35}" font-family="${escXml(palette.monoFontCss)}" font-size="${isPortrait ? 15 : 16}" font-weight="700" letter-spacing="0.9" fill="${headerInk}">${escXml(cleanSlideText(col, 20).toUpperCase())}</text>`,
      );
    });

    rows.forEach((row, rIdx) => {
      const ry = nextY + headerH + rIdx * rowH;
      if (row.highlight) {
        layers.push(
          `<rect x="${SAFE_MARGIN_X + 2}" y="${ry}" width="${innerW - 4}" height="${rowH}" fill="${palette.accessibleAccentHex}" fill-opacity="${palette.isDark ? "0.14" : "0.08"}"/>`,
          `<rect x="${SAFE_MARGIN_X + 2}" y="${ry}" width="6" height="${rowH}" fill="${palette.accessibleAccentHex}"/>`,
        );
      } else if (rIdx % 2 === 1) {
        layers.push(
          `<rect x="${SAFE_MARGIN_X + 2}" y="${ry}" width="${innerW - 4}" height="${rowH}" fill="${palette.inkHex}" fill-opacity="0.03"/>`,
        );
      }
      if (rIdx > 0) {
        layers.push(`<line x1="${SAFE_MARGIN_X}" y1="${ry}" x2="${SAFE_MARGIN_X + innerW}" y2="${ry}" stroke="${palette.borderHex}" stroke-width="1"/>`);
      }

      const cells = [row.entity, row.metricA, row.metricB, row.verdict];
      const cellFontSize = isPortrait ? 18 : 19;
      cells.forEach((val, cIdx) => {
        const cx = SAFE_MARGIN_X + innerW * colOffsets[cIdx];
        const lines = wrapSvgText(val, colWidths[cIdx], cellFontSize, isPortrait ? 3 : 2, 0.56);
        const startY = ry + Math.max(30, (rowH - (lines.length - 1) * 24) / 2 + 6);
        layers.push(svgTextBlock({
          x: cx,
          y: startY,
          lines,
          lineHeight: 24,
          fontFamily: cIdx === 1 ? palette.monoFontCss : palette.bodyFontCss,
          fontSize: cellFontSize,
          fontWeight: cIdx === 0 || (cIdx === 1 && row.highlight) ? 700 : 500,
          fill: cIdx === 1 && row.highlight ? palette.accessibleAccentHex : cIdx === 3 ? palette.mutedInkHex : palette.inkHex,
        }));
      });
    });
  } else if (segment.chartSpec && !isPortrait) {
    const chartW = Math.round(innerW * 0.58);
    layers.push(embedChartIntoVideoSvg({
      spec: segment.chartSpec,
      style,
      palette,
      x: SAFE_MARGIN_X,
      y: nextY,
      width: chartW,
      height: panelH,
    }));
    const bullets = (segment.bullets || []).slice(0, 3);
    const rightX = SAFE_MARGIN_X + chartW + 28;
    const rightW = innerW - chartW - 28;
    const gap = 16;
    const cardH = Math.floor((panelH - gap * Math.max(0, bullets.length - 1)) / Math.max(1, bullets.length));
    bullets.forEach((b, idx) => {
      const by = nextY + idx * (cardH + gap);
      layers.push(
        `<rect x="${rightX}" y="${by}" width="${rightW}" height="${cardH}" rx="18" fill="${palette.surfaceBgHex}" stroke="${palette.borderHex}" stroke-width="1.2"/>`,
        svgTextBlock({
          x: rightX + 24,
          y: by + 38,
          lines: wrapSvgText(b.label.toUpperCase(), rightW - 48, 15.5, 1, 0.58),
          lineHeight: 22,
          fontFamily: palette.monoFontCss,
          fontSize: 15.5,
          fontWeight: 700,
          fill: idx % 2 === 0 ? palette.accessibleAccentHex : palette.accessibleSecondaryHex,
        }),
        svgTextBlock({
          x: rightX + 24,
          y: by + 70,
          lines: wrapSvgText(b.text, rightW - 48, 18.5, 2, 0.54),
          lineHeight: 24,
          fontFamily: palette.bodyFontCss,
          fontSize: 18.5,
          fill: palette.inkHex,
        }),
      );
    });
  } else {
    // Frontier 3-column (landscape) or stacked (portrait) breakdown cards
    const bullets = (segment.bullets || []).slice(0, 3);
    if (!isPortrait && bullets.length > 0) {
      const gap = 28;
      const cardW = Math.floor((innerW - gap * (bullets.length - 1)) / bullets.length);
      bullets.forEach((b, idx) => {
        const bx = SAFE_MARGIN_X + idx * (cardW + gap);
        const accent = idx % 2 === 0 ? palette.accessibleAccentHex : palette.accessibleSecondaryHex;
        const badgeInk = pickContrastingInkHex(accent, "#FFFFFF", "#0F172A");
        layers.push(
          `<rect x="${bx}" y="${nextY}" width="${cardW}" height="${panelH}" rx="20" fill="${palette.surfaceBgHex}" stroke="${palette.borderHex}" stroke-width="1.5"/>`,
          `<rect x="${bx + 28}" y="${nextY + 28}" width="44" height="44" rx="12" fill="${accent}"/>`,
          `<text x="${bx + 50}" y="${nextY + 57}" text-anchor="middle" font-family="${escXml(palette.monoFontCss)}" font-size="20" font-weight="800" fill="${badgeInk}">0${idx + 1}</text>`,
          svgTextBlock({
            x: bx + 28,
            y: nextY + 114,
            lines: wrapSvgText(b.label, cardW - 56, 26, 2, 0.56),
            lineHeight: 33,
            fontFamily: palette.displayFontCss,
            fontSize: 26,
            fontWeight: 700,
            fill: palette.inkHex,
          }),
          svgTextBlock({
            x: bx + 28,
            y: nextY + 194,
            lines: wrapSvgText(b.text, cardW - 56, 21, 5, 0.54),
            lineHeight: 30,
            fontFamily: palette.bodyFontCss,
            fontSize: 21,
            fill: palette.mutedInkHex,
          }),
        );
      });
    } else {
      const gap = 22;
      const cardH = Math.min(270, Math.floor((panelH - gap * Math.max(0, bullets.length - 1)) / Math.max(1, bullets.length)));
      bullets.forEach((b, idx) => {
        const by = nextY + idx * (cardH + gap);
        const accent = idx % 2 === 0 ? palette.accessibleAccentHex : palette.accessibleSecondaryHex;
        layers.push(
          `<rect x="${SAFE_MARGIN_X}" y="${by}" width="${innerW}" height="${cardH}" rx="20" fill="${palette.surfaceBgHex}" stroke="${palette.borderHex}" stroke-width="1.5"/>`,
          `<rect x="${SAFE_MARGIN_X}" y="${by}" width="8" height="${cardH}" rx="4" fill="${accent}"/>`,
          svgTextBlock({
            x: SAFE_MARGIN_X + 34,
            y: by + 56,
            lines: wrapSvgText(b.label, innerW - 68, 28, 1, 0.56),
            lineHeight: 34,
            fontFamily: palette.displayFontCss,
            fontSize: 28,
            fontWeight: 700,
            fill: palette.inkHex,
          }),
          svgTextBlock({
            x: SAFE_MARGIN_X + 34,
            y: by + 104,
            lines: wrapSvgText(b.text, innerW - 68, 22, 4, 0.54),
            lineHeight: 30,
            fontFamily: palette.bodyFontCss,
            fontSize: 22,
            fill: palette.mutedInkHex,
          }),
        );
      });
    }
  }

  return [
    `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ${width} ${height}" width="${width}" height="${height}">`,
    ...layers.filter(Boolean),
    `</svg>`,
  ].join("\n");
}

/**
 * Subtle translucent upper-left lower-third overlay rendered onto Veo 3.1 living-motion scenes.
 * 100% transparent outside the sleek glass badge so the cinema footage shines through unobstructed.
 */
export function renderCinematicLowerThirdSvg(opts: {
  kicker: string;
  headline: string;
  badge?: string;
  aspectRatio: VideoAspectRatio;
  palette: VideoPalette;
}): string {
  const { kicker, headline, badge, aspectRatio, palette } = opts;
  const { width, height } = getVideoCanvasSize(aspectRatio);
  const isPortrait = aspectRatio === "portrait";
  const boxX = SAFE_MARGIN_X;
  const boxY = SAFE_MARGIN_TOP + 12;
  const boxW = isPortrait ? Math.min(820, width - SAFE_MARGIN_X * 2) : 780;
  const headLines = wrapSvgText(cleanSlideText(headline, 66), boxW - 56, isPortrait ? 30 : 32, 2, 0.56);
  const boxH = 54 + headLines.length * (isPortrait ? 38 : 40) + 18;
  const label = cleanSlideText(badge || kicker || "BRIEFING", 28).toUpperCase();

  return [
    `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ${width} ${height}" width="${width}" height="${height}">`,
    `<rect x="${boxX}" y="${boxY}" width="${boxW}" height="${boxH}" rx="18" fill="#0A0E17" fill-opacity="0.72" stroke="#FFFFFF" stroke-opacity="0.22" stroke-width="1.5"/>`,
    `<rect x="${boxX}" y="${boxY}" width="7" height="${boxH}" rx="3.5" fill="${palette.accentHex}"/>`,
    `<text x="${boxX + 28}" y="${boxY + 34}" font-family="${escXml(palette.monoFontCss)}" font-size="15.5" font-weight="700" letter-spacing="1.4" fill="${ensureAccessibleColorOnBg(palette.accentHex, "#0A0E17", 4.5)}">${escXml(label)}</text>`,
    svgTextBlock({
      x: boxX + 28,
      y: boxY + 72,
      lines: headLines,
      lineHeight: isPortrait ? 38 : 40,
      fontFamily: palette.displayFontCss,
      fontSize: isPortrait ? 30 : 32,
      fontWeight: 700,
      fill: "#F8FAFC",
    }),
    `</svg>`,
  ].join("\n");
}

/**
 * Transparent monumental cinema title overlay for 2.5D Parallax Cover scenes (`sceneIndex === 0`).
 * Contains ZERO full-canvas opaque background rect so `z-scene` shines cleanly behind the title
 * while `z-mid` and `z-near` depth planes float directly IN FRONT of the typography!
 */
export function renderParallaxCoverOverlaySvg(opts: {
  kicker?: string;
  title: string;
  subtitle?: string;
  aspectRatio: VideoAspectRatio;
  palette: VideoPalette;
  brandLabel?: string;
  inkTone?: "light" | "dark";
}): string {
  const { kicker, title, subtitle, aspectRatio, palette, brandLabel, inkTone = "light" } = opts;
  const { width, height } = getVideoCanvasSize(aspectRatio);
  const isPortrait = aspectRatio === "portrait";
  const centerX = width / 2;

  const isLightInk = inkTone === "light";
  const titleFill = isLightInk ? "#FFFFFF" : palette.inkHex;
  const subFill = isLightInk ? "#E2E8F0" : palette.mutedInkHex;
  const shadowColor = isLightInk ? "#04070E" : palette.canvasBgHex;
  const shadowOpacity = isLightInk ? "0.78" : "0.90";

  const kickerLabel = cleanSlideText(kicker || brandLabel || "VISUAL BRIEFING", 34).toUpperCase();
  const pillW = Math.min(isPortrait ? 520 : 560, Math.max(190, kickerLabel.length * 12.6 + 52));
  const pillH = 40;
  const pillX = centerX - pillW / 2;
  const pillY = isPortrait ? 204 : 132;

  const cleanTitle = cleanSlideText(title || "Executive Research Brief", 68);
  const titleMaxW = isPortrait ? width - SAFE_MARGIN_X * 2 : width - 280;
  const rawLines = wrapSvgText(cleanTitle, titleMaxW, isPortrait ? 68 : 82, 3, 0.56);
  const titleFontSize = isPortrait
    ? (rawLines.length >= 3 ? 58 : 68)
    : (rawLines.length >= 3 ? 68 : 82);
  const titleLines = wrapSvgText(cleanTitle, titleMaxW, titleFontSize, 3, 0.56);
  const titleLineH = Math.round(titleFontSize * 1.14);
  const titleStartY = pillY + pillH + (isPortrait ? 86 : 94);

  const ruleY = titleStartY + (titleLines.length - 1) * titleLineH + (isPortrait ? 34 : 36);
  const ruleW = isPortrait ? 104 : 124;

  const cleanSub = subtitle ? cleanSlideText(subtitle, 118) : "";
  const subFontSize = isPortrait ? 26 : 28;
  const subMaxW = isPortrait ? width - SAFE_MARGIN_X * 2 - 20 : 1260;
  const subLines = cleanSub ? wrapSvgText(cleanSub, subMaxW, subFontSize, isPortrait ? 3 : 2, 0.52) : [];
  const subStartY = ruleY + (isPortrait ? 50 : 48);

  const elements: string[] = [
    `<defs>`,
    `  <filter id="parallaxCoverShadow" x="-15%" y="-15%" width="130%" height="140%">`,
    `    <feDropShadow dx="0" dy="6" stdDeviation="12" flood-color="${shadowColor}" flood-opacity="${shadowOpacity}"/>`,
    `  </filter>`,
    `</defs>`,
    // Compact kicker badge pill strictly inside the open upper pocket (no full-bleed background rect!)
    `<rect x="${pillX.toFixed(1)}" y="${pillY}" width="${pillW.toFixed(1)}" height="${pillH}" rx="20" fill="${palette.accentHex}" fill-opacity="0.94" filter="url(#parallaxCoverShadow)"/>`,
    `<text x="${centerX.toFixed(1)}" y="${pillY + 26}" text-anchor="middle" font-family="${escXml(palette.monoFontCss)}" font-size="16" font-weight="700" letter-spacing="1.8" fill="${palette.accentInkHex}">${escXml(kickerLabel)}</text>`,
    // Monumental display title sandwiched between z-scene and z-mid/z-near
    `<g filter="url(#parallaxCoverShadow)">`,
    svgTextBlock({
      x: centerX,
      y: titleStartY,
      lines: titleLines,
      lineHeight: titleLineH,
      fontFamily: palette.displayFontCss,
      fontSize: titleFontSize,
      fontWeight: 800,
      fill: titleFill,
      anchor: "middle",
    }),
    `<rect x="${(centerX - ruleW / 2).toFixed(1)}" y="${ruleY}" width="${ruleW}" height="5" rx="2.5" fill="${palette.accentHex}"/>`,
    subLines.length > 0
      ? svgTextBlock({
          x: centerX,
          y: subStartY,
          lines: subLines,
          lineHeight: Math.round(subFontSize * 1.34),
          fontFamily: palette.bodyFontCss,
          fontSize: subFontSize,
          fontWeight: 500,
          fill: subFill,
          anchor: "middle",
        })
      : "",
    `</g>`,
  ].filter(Boolean);

  return [
    `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ${width} ${height}" width="${width}" height="${height}">`,
    ...elements,
    `</svg>`,
  ].join("\n");
}

/**
 * Clean frosted-glass burned-in caption pill SVG (ONLY used when `burnCaptions === true`).
 * Positioned strictly inside the locked 150px bottom safe zone so captions NEVER touch slide content!
 */
export function renderCaptionPillSvg(opts: {
  text: string;
  speaker?: string;
  aspectRatio: VideoAspectRatio;
  palette: VideoPalette;
}): string {
  const { text, speaker, aspectRatio, palette } = opts;
  const { width, height } = getVideoCanvasSize(aspectRatio);
  const isPortrait = aspectRatio === "portrait";
  const fontSize = isPortrait ? 27 : 29;
  const lineH = Math.round(fontSize * 1.32);
  const maxTextW = isPortrait ? width - 160 : 1380;
  const speakerPrefixW = speaker ? 116 : 0;
  const lines = wrapSvgText(text, maxTextW - speakerPrefixW, fontSize, 2, 0.54);
  if (lines.length === 0) {
    return `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ${width} ${height}" width="${width}" height="${height}"></svg>`;
  }

  const longestChars = Math.max(...lines.map(l => l.length), 10);
  const estTextW = Math.min(maxTextW - speakerPrefixW, Math.round(longestChars * fontSize * 0.56));
  const pillW = Math.min(width - 96, Math.max(360, estTextW + speakerPrefixW + 68));
  const pillH = lines.length === 1 ? 74 : 110;
  const pillX = Math.round((width - pillW) / 2);
  // Strictly inside bottom 150px safe margin (y >= height - 134)
  const pillY = height - pillH - 28;

  const badgeColor = speaker === "Cohost" ? palette.secondaryHex : palette.accentHex;
  const badgeInk = pickContrastingInkHex(badgeColor, "#FFFFFF", "#0F172A");

  const elements: string[] = [
    `<rect x="${pillX}" y="${pillY}" width="${pillW}" height="${pillH}" rx="20" fill="#0B111E" fill-opacity="0.82" stroke="#FFFFFF" stroke-opacity="0.22" stroke-width="1.5"/>`,
  ];

  if (speaker) {
    const badgeY = pillY + Math.round((pillH - 34) / 2);
    elements.push(
      `<rect x="${pillX + 20}" y="${badgeY}" width="92" height="34" rx="10" fill="${badgeColor}"/>`,
      `<text x="${pillX + 66}" y="${badgeY + 23}" text-anchor="middle" font-family="${escXml(palette.monoFontCss)}" font-size="14.5" font-weight="800" letter-spacing="0.8" fill="${badgeInk}">${escXml(speaker.toUpperCase().slice(0, 8))}</text>`,
    );
    const textCenterX = pillX + 126 + (pillW - 146) / 2;
    const textStartY = lines.length === 1 ? pillY + 47 : pillY + 44;
    elements.push(svgTextBlock({
      x: textCenterX,
      y: textStartY,
      lines,
      lineHeight: lineH,
      anchor: "middle",
      fontFamily: palette.bodyFontCss,
      fontSize,
      fontWeight: 600,
      fill: "#FFFFFF",
    }));
  } else {
    const textStartY = lines.length === 1 ? pillY + 47 : pillY + 44;
    elements.push(svgTextBlock({
      x: width / 2,
      y: textStartY,
      lines,
      lineHeight: lineH,
      anchor: "middle",
      fontFamily: palette.bodyFontCss,
      fontSize,
      fontWeight: 600,
      fill: "#FFFFFF",
    }));
  }

  return [
    `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ${width} ${height}" width="${width}" height="${height}">`,
    ...elements,
    `</svg>`,
  ].join("\n");
}

// ---- 6. Grounded Storyboard Scripting (Explainer 6-Scene & Cinematic 5-Seg)

function extractFallbackChartFromReport(
  report: Pick<WhitePaperReport, "title" | "keyMetrics" | "markdown" | "sources">,
): PublicationChartSpec | undefined {
  const points: ChartDataPoint[] = [];
  let unit: string | undefined;

  for (const m of (report.keyMetrics || []).slice(0, 6)) {
    const match = String(m.value || "").match(/(-?\d+(?:[.,]\d+)?)\s*(%|x|B|M|K|GW|GWh|Wh\/kg|ms)?/i);
    if (!match) continue;
    const val = Number(match[1].replace(/,/g, ""));
    if (!Number.isFinite(val)) continue;
    if (!unit) {
      if (String(m.value).trim().startsWith("$")) unit = "$";
      else if (match[2]) unit = match[2];
    }
    points.push({
      label: cleanSlideText(m.label, 24),
      value: val,
      highlight: points.length === 0,
    });
  }

  if (points.length >= 2) {
    return {
      kind: "horizontalBar",
      title: cleanSlideText(`${report.title} — Key Benchmarks`, 58),
      subtitle: "Verified quantitative metrics from research brief",
      unit,
      points: points.slice(0, 5),
      sourceNote: buildSourceLine(report.sources),
    };
  }
  return undefined;
}

function sanitizeChartSpec(
  raw: unknown,
  report: Pick<WhitePaperReport, "title" | "keyMetrics" | "markdown" | "sources">,
): PublicationChartSpec | undefined {
  if (!raw || typeof raw !== "object") {
    return extractFallbackChartFromReport(report);
  }
  const obj = raw as Record<string, unknown>;
  const rawPts = Array.isArray(obj.points) ? obj.points : [];
  const points: ChartDataPoint[] = [];
  for (const item of rawPts) {
    if (!item || typeof item !== "object") continue;
    const p = item as Record<string, unknown>;
    const val = Number(p.value);
    const label = cleanSlideText(p.label, 28);
    if (!label || !Number.isFinite(val)) continue;
    points.push({ label, value: val, highlight: Boolean(p.highlight) });
    if (points.length >= 6) break;
  }
  if (points.length < 2) {
    return extractFallbackChartFromReport(report);
  }
  const rawKind = String(obj.kind || "").trim();
  const kind: PublicationChartSpec["kind"] = rawKind === "bar" ? "bar" : "horizontalBar";
  return {
    kind,
    title: cleanSlideText(obj.title || report.title || "Quantitative Comparison", 60),
    subtitle: obj.subtitle ? cleanSlideText(obj.subtitle, 84) : undefined,
    unit: obj.unit ? cleanSlideText(obj.unit, 14) : undefined,
    sourceNote: buildSourceLine(report.sources),
    points,
  };
}

function sanitizeTurns(
  rawTurns: unknown,
  rawNarration: unknown,
  narrationFormat: VideoNarrationFormat,
  fallbackText: string,
): { turns: VideoDialogueTurn[]; narration: string } {
  const out: VideoDialogueTurn[] = [];
  if (narrationFormat === "two_host" && Array.isArray(rawTurns)) {
    for (const item of rawTurns) {
      if (!item || typeof item !== "object") continue;
      const rec = item as Record<string, unknown>;
      const rawSpeaker = String(rec.speaker || "").toLowerCase();
      const speaker: "Host" | "Cohost" =
        rawSpeaker.includes("cohost") || rawSpeaker.includes("co-host") || rawSpeaker === "b" || rawSpeaker === "2"
          ? "Cohost"
          : rawSpeaker.includes("host") || rawSpeaker === "a" || rawSpeaker === "1"
            ? "Host"
            : (out.length % 2 === 0 ? "Host" : "Cohost");
      const text = scrubForSpokenAudio(String(rec.text || "").replace(/^(?:host|co-?host)\s*[:—-]\s*/i, ""));
      if (text.length >= 8) {
        out.push({ speaker, text });
      }
      if (out.length >= 4) break;
    }
  }

  if (out.length === 0) {
    const cleanNarration = scrubForSpokenAudio(String(rawNarration || fallbackText || ""));
    if (narrationFormat === "two_host") {
      const sentences = cleanNarration.split(/(?<=[.!?])\s+/).filter(Boolean);
      if (sentences.length >= 2) {
        const mid = Math.ceil(sentences.length / 2);
        out.push({ speaker: "Host", text: sentences.slice(0, mid).join(" ") });
        out.push({ speaker: "Cohost", text: sentences.slice(mid).join(" ") });
      } else if (cleanNarration) {
        out.push({ speaker: "Host", text: cleanNarration });
      }
    } else if (cleanNarration) {
      out.push({ speaker: "Host", text: cleanNarration });
    }
  }

  if (out.length === 0) {
    out.push({ speaker: "Host", text: scrubForSpokenAudio(fallbackText) || "Key verified findings from the research brief." });
  }

  return {
    turns: out,
    narration: out.map(t => t.text).join(" "),
  };
}

function buildStrictNoTextImagePrompt(rawPrompt: string, palette: VideoPalette, aspectHint: string): string {
  const cleaned = stripInternalMentions(String(rawPrompt || "").replace(/\s+/g, " ").trim());
  const darkGuard = palette.isDark
    ? `Rich dark ground matching ${palette.canvasBgHex} and ${palette.surfaceBgHex} with luminous highlights in ${palette.accentHex} and ${palette.secondaryHex}. Never use a white or bright paper background.`
    : `Balanced tonal palette harmonizing with ${palette.canvasBgHex}, accented with ${palette.accentHex} and ${palette.secondaryHex}.`;
  return [
    cleaned || "Clean evocative editorial visual representing modern research and technology.",
    `Art direction (${palette.themeName}): ${palette.artDirection}`,
    darkGuard,
    `Composition framed cleanly for ${aspectHint} aspect ratio with generous breathing room around the focal subject.`,
    "CRITICAL STRICT RULE: ZERO text, ZERO words, ZERO letters, ZERO numbers, ZERO labels, ZERO magazine covers, ZERO book covers, ZERO UI screenshots, ZERO watermarks, ZERO borders or frames inside the image. Pure visual art only.",
  ].join(" ");
}

function buildFallbackExplainerStoryboard(
  report: Pick<WhitePaperReport, "title" | "subtitle" | "abstract" | "keyMetrics" | "markdown" | "sources">,
  narrationFormat: VideoNarrationFormat,
  palette: VideoPalette,
  brandKit?: BrandKit,
): ExplainerStoryboard {
  const title = cleanSlideText(report.title || "Research Briefing", 64);
  const subtitle = cleanSlideText(report.subtitle || report.abstract || "Evidence-based executive breakdown", 112);
  const metrics = (report.keyMetrics || []).slice(0, 4);
  const chartSpec = extractFallbackChartFromReport(report);

  const sectionHeads = (report.markdown || "")
    .split(/^##\s+/m)
    .slice(1)
    .map(raw => {
      const lines = raw.split("\n");
      const heading = cleanSlideText(lines[0] || "", 52);
      const body = scrubForSpokenAudio(lines.slice(1).join(" ")).slice(0, 320);
      return { heading, body };
    })
    .filter(s => s.heading && !/^(?:references?|sources?)$/i.test(s.heading));

  const m0 = metrics[0] || { value: "Key Shift", label: "Primary Benchmark", note: "Verified finding" };
  const m1 = metrics[1] || { value: "High Impact", label: "Operational Signal", note: "Core takeaway" };

  const rawDefs: Array<Omit<VideoExplainerScene, "turns" | "narration"> & { fallbackSpeech: string }> = [
    {
      id: "s1",
      index: 1,
      kicker: "EXECUTIVE BRIEF",
      headline: title,
      subtitle,
      layout: "hero",
      stat: { value: cleanSlideText(m0.value, 18), label: cleanSlideText(m0.label, 42), note: m0.note ? cleanSlideText(m0.note, 56) : undefined },
      imagePrompt: `Editorial hero artwork capturing the core theme of ${title}, sculptural clarity and dramatic lighting.`,
      hasArtworkWindow: true,
      fallbackSpeech: `${title}. ${scrubForSpokenAudio(report.abstract || subtitle).slice(0, 260)}`,
    },
    {
      id: "s2",
      index: 2,
      kicker: "BY THE NUMBERS",
      headline: chartSpec ? cleanSlideText(chartSpec.title, 56) : "Core Quantitative Benchmarks",
      subtitle: "Verified metrics extracted directly from the research dossier.",
      layout: chartSpec ? "chart" : "stat",
      chartSpec,
      stat: { value: cleanSlideText(m0.value, 18), label: cleanSlideText(m0.label, 42), note: m0.note ? cleanSlideText(m0.note, 56) : undefined },
      bullets: metrics.slice(1, 3).map(m => ({
        label: cleanSlideText(m.label, 34),
        text: cleanSlideText(`${m.value}${m.note ? ` — ${m.note}` : ""}`, 96),
      })),
      imagePrompt: chartSpec ? undefined : `Precision minimalist geometric sculpture representing quantitative growth for ${title}.`,
      hasArtworkWindow: !chartSpec,
      fallbackSpeech: `Looking closely at the headline numbers: ${m0.label} reaches ${m0.value}. ${m1.label} stands at ${m1.value}, setting the pace for the broader shift.`,
    },
    {
      id: "s3",
      index: 3,
      kicker: "DEFINING METRIC",
      headline: sectionHeads[0]?.heading || "What Is Driving the Shift",
      subtitle: cleanSlideText(sectionHeads[0]?.body || subtitle, 108),
      layout: "stat",
      stat: { value: cleanSlideText(m1.value, 18), label: cleanSlideText(m1.label, 42), note: m1.note ? cleanSlideText(m1.note, 56) : undefined },
      bullets: [
        { label: "Structural Driver", text: cleanSlideText(sectionHeads[0]?.body || report.abstract || subtitle, 110) },
      ],
      imagePrompt: `Architectural visual metaphor illustrating ${sectionHeads[0]?.heading || title} with crisp depth and tactile materials.`,
      hasArtworkWindow: true,
      fallbackSpeech: sectionHeads[0]?.body || `A deeper look reveals how ${m1.label} at ${m1.value} reshapes baseline assumptions across the sector.`,
    },
    {
      id: "s4",
      index: 4,
      kicker: "KEY FINDINGS",
      headline: sectionHeads[1]?.heading || "Three Pillars of Execution",
      subtitle: "Critical mechanisms and operational patterns identified in the evidence.",
      layout: "bullets",
      bullets: [0, 1, 2].map(i => ({
        label: cleanSlideText(sectionHeads[i]?.heading || `Finding ${i + 1}`, 34),
        text: cleanSlideText(sectionHeads[i]?.body || report.abstract || "Grounded insight from verified sources.", 112),
      })),
      imagePrompt: `Clean modular visual metaphor showing interconnected systems for ${title}, balanced composition.`,
      hasArtworkWindow: true,
      fallbackSpeech: sectionHeads[1]?.body || "Three operational dynamics stand out when you examine the evidence side by side, each compounding measurable gains.",
    },
    {
      id: "s5",
      index: 5,
      kicker: "STRATEGIC TRADE-OFFS",
      headline: sectionHeads[2]?.heading || "Risks, Bottlenecks & Inflection",
      subtitle: "Where execution succeeds — and what constraints leaders must manage.",
      layout: "bullets",
      bullets: [
        { label: "Primary Bottleneck", text: cleanSlideText(sectionHeads[2]?.body || "Implementation timelines and integration friction require disciplined staging.", 112) },
        { label: "Competitive Edge", text: cleanSlideText(sectionHeads[3]?.body || "Early movers compound cost and learning advantages over trailing peers.", 112) },
      ],
      imagePrompt: `Atmospheric studio still-life symbolizing balance, precision tension, and forward trajectory for ${title}.`,
      hasArtworkWindow: true,
      fallbackSpeech: sectionHeads[2]?.body || "Every major shift carries real constraints. Managing execution bottlenecks while preserving momentum separates leaders from laggards.",
    },
    {
      id: "s6",
      index: 6,
      kicker: "BOTTOM LINE",
      headline: "Actionable Takeaway & Next Steps",
      subtitle: "What decision-makers should prioritize over the coming quarters.",
      layout: "hero",
      bullets: [
        { label: "Immediate Priority", text: cleanSlideText(report.abstract || subtitle, 112) },
        { label: "Long-Term Signal", text: cleanSlideText(`Anchor plans around ${m0.label} (${m0.value}) and track quarterly velocity.`, 112) },
      ],
      imagePrompt: `Inspiring horizon-oriented editorial artwork symbolizing clarity and forward momentum for ${title}.`,
      hasArtworkWindow: true,
      fallbackSpeech: `The bottom line on ${title}: anchor strategy to the verified benchmarks, move decisively on high-leverage pilots, and track real outcomes.`,
    },
  ];

  return {
    mode: "explainer",
    title,
    subtitle,
    footerSourceLine: buildSourceLine(report.sources, brandKit),
    scenes: rawDefs.map(d => {
      const spoken = sanitizeTurns(undefined, d.fallbackSpeech, narrationFormat, d.fallbackSpeech);
      return {
        id: d.id,
        index: d.index,
        kicker: d.kicker,
        headline: d.headline,
        subtitle: d.subtitle,
        layout: d.layout,
        stat: d.stat,
        bullets: d.bullets,
        chartSpec: d.chartSpec,
        imagePrompt: d.imagePrompt ? buildStrictNoTextImagePrompt(d.imagePrompt, palette, "4:3") : undefined,
        hasArtworkWindow: d.hasArtworkWindow,
        turns: spoken.turns,
        narration: spoken.narration,
      };
    }),
  };
}

async function scriptExplainerStoryboard(
  ai: GoogleGenAI,
  opts: {
    report: WhitePaperReport;
    aspectRatio: VideoAspectRatio;
    narrationFormat: VideoNarrationFormat;
    palette: VideoPalette;
    brandKit?: BrandKit;
    instructions?: string;
  },
): Promise<ExplainerStoryboard> {
  const { report, aspectRatio, narrationFormat, palette, brandKit, instructions } = opts;
  const artworkRatio = aspectRatio === "portrait" ? "16:9" : "4:3";
  const metricsBlock = (report.keyMetrics || [])
    .slice(0, 6)
    .map(m => `- ${m.label}: ${m.value}${m.note ? ` (${m.note})` : ""}`)
    .join("\n");

  const prompt = [
    `You are an executive video showrunner scripting a tight, NotebookLM-style 6-scene visual explainer video grounded STRICTLY in the research report below.`,
    `NARRATION FORMAT: ${narrationFormat === "two_host" ? 'TWO-HOST DIALOGUE ("Host" and "Cohost" trading 2-3 punchy, natural spoken turns per scene, ~32-48 words total per scene)' : 'SINGLE NARRATOR (crisp, authoritative spoken voiceover per scene, ~30-46 words per scene)'}.`,
    `VISUAL THEME: ${palette.themeName} (${palette.isDark ? "DARK canvas" : "LIGHT canvas"}).`,
    instructions ? `USER CREATIVE INSTRUCTIONS: ${instructions}` : "",
    "",
    `TITLE: ${report.title}`,
    report.subtitle ? `SUBTITLE: ${report.subtitle}` : "",
    report.abstract ? `ABSTRACT: ${report.abstract}` : "",
    metricsBlock ? `VERIFIED METRICS:\n${metricsBlock}` : "",
    "",
    "REPORT CONTENT:",
    (report.markdown || "").slice(0, 18_000),
    "",
    "Return ONLY valid JSON matching this EXACT schema:",
    `{
  "title": "Crisp video title (<= 56 chars)",
  "subtitle": "Tight 1-line subtitle (<= 96 chars)",
  "scenes": [
    {
      "kicker": "2-3 WORD UPPERCASE TAG",
      "headline": "Sharp slide headline (<= 54 chars)",
      "subtitle": "Concise supporting line (<= 98 chars)",
      "layout": "hero | chart | stat | bullets",
      "stat": { "value": "$78/kWh", "label": "Short metric label", "note": "Optional brief context" },
      "bullets": [
        { "label": "Short Bold Label (<= 26 chars)", "text": "Concise grounded point (<= 96 chars)" }
      ],
      "chartSpec": {
        "kind": "horizontalBar",
        "title": "Chart title",
        "subtitle": "Chart subtitle",
        "unit": "%",
        "points": [
          { "label": "Category A", "value": 68, "highlight": true },
          { "label": "Category B", "value": 42 }
        ]
      },
      "imagePrompt": "Evocative text-free visual scene prompt (REQUIRED for non-chart scenes; strictly ZERO text, words, letters, numbers, or magazine covers!)",
      "turns": [
        { "speaker": "Host", "text": "Spoken line..." },
        { "speaker": "Cohost", "text": "Spoken response..." }
      ],
      "narration": "Combined clean spoken prose if narrator mode."
    }
  ]
}`,
    "",
    "STRICT PRODUCTION RULES:",
    "1. Produce EXACTLY 6 scenes following this visual arc:",
    '   - Scene 1: layout="hero" (Cold open! Jump straight into the single sharpest verified number or insight — NEVER say "Welcome to the video" or "Today we are talking about").',
    '   - Scene 2: layout="chart" (MUST include a grounded `chartSpec` using kind="horizontalBar" or "bar" with 3-5 numeric `points` extracted directly from the report + 1 `stat` and up to 2 takeaway `bullets`).',
    '   - Scene 3: layout="stat" (Highlight a standout verified KPI in `stat` + 1 supporting bullet + bespoke `imagePrompt`).',
    '   - Scene 4: layout="bullets" (3 sharp, scannable `bullets` explaining the core mechanics + bespoke `imagePrompt`).',
    '   - Scene 5: layout="bullets" or "stat" (Key trade-offs, bottlenecks, or competitive edge + bespoke `imagePrompt`).',
    '   - Scene 6: layout="hero" (Actionable verdict and closing takeaway + bespoke `imagePrompt`).',
    "2. STRICT FACTUAL GROUNDING: Every figure, date, percentage, and claim MUST come directly from the report above.",
    "3. PURE SPOKEN ENGLISH IN `turns`/`narration`: ZERO markdown, ZERO URLs, ZERO [1] citations, ZERO stage directions like [laughs] or (pause), ZERO speaker prefixes inside `text`. Keep each scene spoken script ~32-48 words so the whole 6-scene video lands at a tight, punchy ~75-105 seconds!",
    `4. STRICTLY NO TEXT IN \`imagePrompt\`: Every \`imagePrompt\` MUST describe a pure, borderless ${artworkRatio} visual scene or sculptural/editorial metaphor with ZERO words, ZERO letters, ZERO charts, ZERO UI screens, and ZERO magazine/book covers.`,
  ].filter(Boolean).join("\n");

  for (const model of [WHITEPAPER_AUTHOR_MODEL, WHITEPAPER_FAST_MODEL]) {
    try {
      const res = await withRetry(
        () => ai.models.generateContent({
          model,
          contents: prompt,
          config: {
            responseMimeType: "application/json",
            thinkingConfig: {
              thinkingLevel: model === WHITEPAPER_FAST_MODEL ? ThinkingLevel.LOW : ThinkingLevel.MEDIUM,
            },
            maxOutputTokens: 32_768,
          },
        }),
        { maxAttempts: 3, baseDelayMs: 700, label: `video-studio:explainer-script:${model}` },
      );
      const rawText = (res.text || "").trim();
      if (!rawText) continue;
      const parsed = JSON.parse(cleanJsonString(rawText)) as Record<string, unknown>;
      const rawScenes = Array.isArray(parsed?.scenes) ? parsed.scenes : [];
      if (rawScenes.length < 4) continue;

      const fallback = buildFallbackExplainerStoryboard(report, narrationFormat, palette, brandKit);
      const scenes: VideoExplainerScene[] = [];

      for (let i = 0; i < 6; i++) {
        const rawItem = (rawScenes[i] && typeof rawScenes[i] === "object")
          ? (rawScenes[i] as Record<string, unknown>)
          : null;
        const fb = fallback.scenes[i];
        if (!rawItem) {
          scenes.push(fb);
          continue;
        }

        const rawLayout = String(rawItem.layout || fb.layout).trim().toLowerCase();
        let layout: ExplainerSceneLayout =
          rawLayout === "hero" || rawLayout === "chart" || rawLayout === "stat" || rawLayout === "bullets"
            ? rawLayout
            : fb.layout;

        let chartSpec: PublicationChartSpec | undefined;
        if (i === 1 || layout === "chart") {
          chartSpec = sanitizeChartSpec(rawItem.chartSpec, report);
          if (chartSpec) {
            layout = "chart";
          } else {
            layout = "stat";
          }
        }

        const rawStat = rawItem.stat && typeof rawItem.stat === "object"
          ? (rawItem.stat as Record<string, unknown>)
          : null;
        const stat: VideoStatBlock | undefined = rawStat && rawStat.value && rawStat.label
          ? {
              value: cleanSlideText(rawStat.value, 22),
              label: cleanSlideText(rawStat.label, 48),
              note: rawStat.note ? cleanSlideText(rawStat.note, 64) : undefined,
            }
          : fb.stat;

        const rawBullets = Array.isArray(rawItem.bullets) ? rawItem.bullets : [];
        const bullets: VideoBulletItem[] = rawBullets
          .filter((b): b is Record<string, unknown> => Boolean(b && typeof b === "object"))
          .map(b => ({
            label: cleanSlideText(b.label || "Key Point", 34),
            text: cleanSlideText(b.text || "", 115),
          }))
          .filter(b => b.text.length >= 6)
          .slice(0, 3);

        const hasArtworkWindow = layout !== "chart";
        const spoken = sanitizeTurns(rawItem.turns, rawItem.narration, narrationFormat, fb.narration);

        scenes.push({
          id: `s${i + 1}`,
          index: i + 1,
          kicker: cleanSlideText(rawItem.kicker || fb.kicker, 30).toUpperCase(),
          headline: cleanSlideText(rawItem.headline || fb.headline, 62),
          subtitle: cleanSlideText(rawItem.subtitle || fb.subtitle, 114),
          layout,
          stat,
          bullets: bullets.length > 0 ? bullets : fb.bullets,
          chartSpec,
          imagePrompt: hasArtworkWindow
            ? buildStrictNoTextImagePrompt(String(rawItem.imagePrompt || fb.imagePrompt || ""), palette, artworkRatio)
            : undefined,
          hasArtworkWindow,
          turns: spoken.turns,
          narration: spoken.narration,
        });
      }

      return {
        mode: "explainer",
        title: cleanSlideText(parsed.title || report.title, 64),
        subtitle: cleanSlideText(parsed.subtitle || report.subtitle || report.abstract, 112),
        footerSourceLine: buildSourceLine(report.sources, brandKit),
        scenes,
      };
    } catch (err: any) {
      console.warn(`[video-studio] Explainer script model ${model} failed:`, String(err?.message || err).slice(0, 180));
    }
  }

  return buildFallbackExplainerStoryboard(report, narrationFormat, palette, brandKit);
}

function buildFallbackCinematicStoryboard(
  report: Pick<WhitePaperReport, "title" | "subtitle" | "abstract" | "keyMetrics" | "markdown" | "sources">,
  narrationFormat: VideoNarrationFormat,
  palette: VideoPalette,
  aspectRatio: VideoAspectRatio,
  brandKit?: BrandKit,
): CinematicStoryboard {
  const ratioStr = aspectRatio === "portrait" ? "9:16" : "16:9";
  const title = cleanSlideText(report.title || "Executive Documentary Brief", 62);
  const subtitle = cleanSlideText(report.subtitle || report.abstract || "High-impact visual analysis", 108);
  const metrics = (report.keyMetrics || []).slice(0, 6);
  const chartSpec = extractFallbackChartFromReport(report);

  const mkKpis = (slice: WhitePaperMetric[]): VideoStatBlock[] => {
    const out = slice.map(m => ({
      value: cleanSlideText(m.value, 18),
      label: cleanSlideText(m.label, 38),
      note: m.note ? cleanSlideText(m.note, 48) : undefined,
    }));
    while (out.length < 3) {
      out.push({
        value: out.length === 0 ? "Verified" : out.length === 1 ? "High Signal" : "2026 Outlook",
        label: out.length === 0 ? "Research Core" : out.length === 1 ? "Strategic Velocity" : "Forward Horizon",
        note: "Grounded dossier insight",
      });
    }
    return out.slice(0, 3);
  };

  const c2Rows: VideoCinematicScorecardRow[] = metrics.slice(0, 4).map((m, i) => ({
    entity: cleanSlideText(m.label, 28),
    metricA: cleanSlideText(m.value, 18),
    metricB: cleanSlideText(m.note || "Verified benchmark", 26),
    verdict: i === 0 ? "Headline inflection" : "Confirmed driver",
    highlight: i === 0,
  }));
  while (c2Rows.length < 3) {
    c2Rows.push({
      entity: `Dimension ${c2Rows.length + 1}`,
      metricA: "Accelerating",
      metricB: "Cross-sector adoption",
      verdict: "Monitor quarterly",
    });
  }

  const rawSegs: Array<Omit<VideoCinematicSegment, "turns" | "narration"> & { fallbackSpeech: string }> = [
    {
      id: "c1",
      index: 1,
      kind: "veo_motion",
      kicker: "OPENING SIGNAL",
      headline: title,
      subtitle,
      lowerThirdBadge: "EXECUTIVE FILM",
      keyframePrompt: buildStrictNoTextImagePrompt(`Wide cinematic establishing shot representing ${title}, dramatic architectural atmosphere, rich natural volumetric lighting.`, palette, ratioStr),
      motionPrompt: `Smooth slow cinematic dolly forward with subtle atmospheric light drift across the scene. Calm documentary cinema motion, steady 24fps film feel, zero text, zero cuts, no faces.`,
      fallbackSpeech: `${title}. ${scrubForSpokenAudio(report.abstract || subtitle).slice(0, 210)}`,
    },
    {
      id: "c2",
      index: 2,
      kind: "data_plate",
      kicker: "EVIDENCE SCORECARD",
      headline: "Benchmark Scorecard & Key Figures",
      subtitle: "Side-by-side verified indicators defining the current landscape.",
      kpis: mkKpis(metrics.slice(0, 3)),
      tableColumns: ["INDICATOR", "BENCHMARK", "CONTEXT", "IMPLICATION"],
      tableRows: c2Rows,
      fallbackSpeech: `The scorecard tells the story immediately. ${metrics.slice(0, 2).map(m => `${m.label} reaches ${m.value}`).join(", while ") || "Every benchmark confirms sustained structural momentum"}.`,
    },
    {
      id: "c3",
      index: 3,
      kind: "veo_motion",
      kicker: "DEEP FEATURE",
      headline: "Inside the Structural Inflection",
      subtitle: "How core mechanics are compounding across production deployments.",
      lowerThirdBadge: "DEEP DIVE",
      keyframePrompt: buildStrictNoTextImagePrompt(`Tactile macro cinematic environment symbolizing precision engineering and momentum for ${title}, rich depth of field.`, palette, ratioStr),
      motionPrompt: `Gentle slow lateral camera glide with subtle depth parallax and soft specular light motion. Continuous fluid cinema movement, zero text, zero cuts, no human faces.`,
      fallbackSpeech: "Beneath the headline metrics, fundamental execution economics are shifting faster than legacy forecasts anticipated, rewarding teams built for speed.",
    },
    {
      id: "c4",
      index: 4,
      kind: "data_plate",
      kicker: "FRONTIER BREAKDOWN",
      headline: "Strategic Frontier & Priorities",
      subtitle: "Three decisive levers shaping the next phase of advantage.",
      kpis: mkKpis(metrics.slice(2, 5).length > 0 ? metrics.slice(2, 5) : metrics.slice(0, 3)),
      chartSpec,
      bullets: [
        { label: "Scale Velocity", text: "Deploying repeatable workflows compounds operational returns quickly." },
        { label: "Risk Discipline", text: "Resolving core bottlenecks early prevents downstream cost spikes." },
        { label: "Strategic Positioning", text: "Aligning capital with verified benchmarks creates durable leadership." },
      ],
      fallbackSpeech: "Three frontier levers separate outperformers from the field: scaling repeatable systems, resolving bottlenecks early, and anchoring investments to hard benchmarks.",
    },
    {
      id: "c5",
      index: 5,
      kind: "veo_motion",
      kicker: "THE VERDICT",
      headline: "Looking Ahead With Clarity",
      subtitle: "The window to act on verified signal is open right now.",
      lowerThirdBadge: "CLOSING TAKEAWAY",
      keyframePrompt: buildStrictNoTextImagePrompt(`Expansive golden-hour architectural horizon symbolizing clarity, foresight, and next-generation progress for ${title}.`, palette, ratioStr),
      motionPrompt: `Slow majestic aerial push-in toward luminous horizon light with tranquil drifting atmosphere. Graceful cinematic closing shot, zero text, zero cuts, no faces.`,
      fallbackSpeech: `The evidence on ${title} is unambiguous. Teams that translate these verified benchmarks into focused execution today will define the standard tomorrow.`,
    },
  ];

  return {
    mode: "cinematic",
    title,
    subtitle,
    footerSourceLine: buildSourceLine(report.sources, brandKit),
    segments: rawSegs.map(seg => {
      const spoken = sanitizeTurns(undefined, seg.fallbackSpeech, narrationFormat, seg.fallbackSpeech);
      return {
        ...seg,
        turns: spoken.turns,
        narration: spoken.narration,
      };
    }),
  };
}

async function scriptCinematicStoryboard(
  ai: GoogleGenAI,
  opts: {
    report: WhitePaperReport;
    aspectRatio: VideoAspectRatio;
    narrationFormat: VideoNarrationFormat;
    palette: VideoPalette;
    brandKit?: BrandKit;
    instructions?: string;
  },
): Promise<CinematicStoryboard> {
  const { report, aspectRatio, narrationFormat, palette, brandKit, instructions } = opts;
  const ratioStr = aspectRatio === "portrait" ? "9:16" : "16:9";
  const metricsBlock = (report.keyMetrics || [])
    .slice(0, 6)
    .map(m => `- ${m.label}: ${m.value}${m.note ? ` (${m.note})` : ""}`)
    .join("\n");

  const prompt = [
    `You are a documentary film director scripting a prestige 5-segment hybrid cinematic video grounded STRICTLY in the research report below.`,
    `STRUCTURE: Exactly 5 cohesive segments:`,
    `  - c1 (veo_motion): Hook — vivid living-motion opening shot + cold-open narration (~24-34 words, ~9-13s).`,
    `  - c2 (data_plate): Scorecard — 3 crisp KPIs + 4-row comparative Scorecard table (~30-42 words).`,
    `  - c3 (veo_motion): Deep Feature — immersive living-motion visual metaphor + sharp analytical narration (~24-34 words, ~9-13s).`,
    `  - c4 (data_plate): Frontier Breakdown — 3 crisp KPIs + 3 strategic frontier levers (+ optional horizontalBar chartSpec) (~30-42 words).`,
    `  - c5 (veo_motion): Closing — inspiring living-motion horizon shot + bottom-line verdict (~22-32 words, ~8-12s).`,
    `NARRATION FORMAT: ${narrationFormat === "two_host" ? 'TWO-HOST DIALOGUE ("Host" and "Cohost", 2 concise turns per segment)' : 'SINGLE NARRATOR (cinematic documentary voiceover)'}.`,
    `VISUAL THEME: ${palette.themeName} (${palette.isDark ? "DARK canvas" : "LIGHT canvas"}).`,
    instructions ? `USER CREATIVE INSTRUCTIONS: ${instructions}` : "",
    "",
    `TITLE: ${report.title}`,
    report.subtitle ? `SUBTITLE: ${report.subtitle}` : "",
    report.abstract ? `ABSTRACT: ${report.abstract}` : "",
    metricsBlock ? `VERIFIED METRICS:\n${metricsBlock}` : "",
    "",
    "REPORT CONTENT:",
    (report.markdown || "").slice(0, 18_000),
    "",
    "Return ONLY valid JSON matching this EXACT schema:",
    `{
  "title": "Prestige title (<= 58 chars)",
  "subtitle": "Tight 1-line subtitle (<= 98 chars)",
  "segments": [
    {
      "id": "c1",
      "kind": "veo_motion",
      "kicker": "2-3 WORD TAG",
      "headline": "Crisp lower-third headline (<= 54 chars)",
      "subtitle": "Brief supporting context",
      "lowerThirdBadge": "SHORT UPPERCASE BADGE",
      "keyframePrompt": "Rich ${ratioStr} cinema still frame prompt (ZERO text, ZERO letters, ZERO faces/people, ZERO logos)",
      "motionPrompt": "Gentle continuous camera & atmospheric motion direction (slow dolly/glide, ZERO cuts, ZERO text, ZERO people)",
      "turns": [{ "speaker": "Host", "text": "..." }],
      "narration": "Clean spoken narration"
    },
    {
      "id": "c2",
      "kind": "data_plate",
      "kicker": "SCORECARD",
      "headline": "Comparative Scorecard Headline",
      "subtitle": "Supporting line",
      "kpis": [
        { "value": "68%", "label": "KPI 1", "note": "brief context" },
        { "value": "$78", "label": "KPI 2", "note": "brief context" },
        { "value": "3.4x", "label": "KPI 3", "note": "brief context" }
      ],
      "tableColumns": ["CATEGORY", "METRIC", "BENCHMARK", "SIGNAL"],
      "tableRows": [
        { "entity": "Row 1", "metricA": "68%", "metricB": "2025", "verdict": "Leading growth", "highlight": true }
      ],
      "turns": [{ "speaker": "Host", "text": "..." }],
      "narration": "Clean spoken narration"
    }
  ]
}`,
    "",
    "STRICT RULES:",
    "1. Segments MUST strictly alternate: c1=veo_motion, c2=data_plate, c3=veo_motion, c4=data_plate, c5=veo_motion.",
    "2. c2 MUST include 3 `kpis` and 3-4 `tableRows`. c4 MUST include 3 `kpis` and 3 `bullets` (and optionally `chartSpec` with kind='horizontalBar' and 3-5 numeric `points`).",
    "3. STRICT FACTUAL GROUNDING: Every stat, number, date, and row MUST come from the report.",
    "4. ZERO text/letters/words/numbers/people/faces in `keyframePrompt` and `motionPrompt` (safe for personGeneration='dont_allow').",
    "5. Keep `veo_motion` narration punchy (~22-34 words) so clips flow seamlessly with zero rush.",
  ].filter(Boolean).join("\n");

  for (const model of [WHITEPAPER_AUTHOR_MODEL, WHITEPAPER_FAST_MODEL]) {
    try {
      const res = await withRetry(
        () => ai.models.generateContent({
          model,
          contents: prompt,
          config: {
            responseMimeType: "application/json",
            thinkingConfig: {
              thinkingLevel: model === WHITEPAPER_FAST_MODEL ? ThinkingLevel.LOW : ThinkingLevel.MEDIUM,
            },
            maxOutputTokens: 32_768,
          },
        }),
        { maxAttempts: 3, baseDelayMs: 700, label: `video-studio:cinematic-script:${model}` },
      );
      const rawText = (res.text || "").trim();
      if (!rawText) continue;
      const parsed = JSON.parse(cleanJsonString(rawText)) as Record<string, unknown>;
      const rawSegs = Array.isArray(parsed?.segments) ? parsed.segments : [];
      if (rawSegs.length < 3) continue;

      const fallback = buildFallbackCinematicStoryboard(report, narrationFormat, palette, aspectRatio, brandKit);
      const expectedKinds: Array<"veo_motion" | "data_plate"> = [
        "veo_motion",
        "data_plate",
        "veo_motion",
        "data_plate",
        "veo_motion",
      ];

      const segments: VideoCinematicSegment[] = expectedKinds.map((kind, i) => {
        const fb = fallback.segments[i];
        const rawItem = (rawSegs[i] && typeof rawSegs[i] === "object")
          ? (rawSegs[i] as Record<string, unknown>)
          : null;
        if (!rawItem) return fb;

        const spoken = sanitizeTurns(rawItem.turns, rawItem.narration, narrationFormat, fb.narration);

        if (kind === "veo_motion") {
          const motionClean = stripInternalMentions(String(rawItem.motionPrompt || fb.motionPrompt || ""))
            .replace(/\b(?:text|title|words|letters|people|person|face|human)\b/gi, "")
            .trim();
          return {
            id: `c${i + 1}`,
            index: i + 1,
            kind: "veo_motion",
            kicker: cleanSlideText(rawItem.kicker || fb.kicker, 28).toUpperCase(),
            headline: cleanSlideText(rawItem.headline || fb.headline, 60),
            subtitle: cleanSlideText(rawItem.subtitle || fb.subtitle, 108),
            lowerThirdBadge: cleanSlideText(rawItem.lowerThirdBadge || rawItem.kicker || fb.lowerThirdBadge || "FEATURE", 24).toUpperCase(),
            keyframePrompt: buildStrictNoTextImagePrompt(
              `${String(rawItem.keyframePrompt || fb.keyframePrompt || "")} Strictly architectural/environmental/object visual with zero human figures or faces.`,
              palette,
              ratioStr,
            ),
            motionPrompt: `${motionClean || fb.motionPrompt} Smooth continuous cinema camera movement, zero cuts, no text overlays, no people.`,
            turns: spoken.turns,
            narration: spoken.narration,
          };
        }

        const rawKpis = Array.isArray(rawItem.kpis) ? rawItem.kpis : [];
        const kpis: VideoStatBlock[] = rawKpis
          .filter((k): k is Record<string, unknown> => Boolean(k && typeof k === "object"))
          .map(k => ({
            value: cleanSlideText(k.value || "", 20),
            label: cleanSlideText(k.label || "", 40),
            note: k.note ? cleanSlideText(k.note, 52) : undefined,
          }))
          .filter(k => k.value && k.label)
          .slice(0, 3);

        const rawRows = Array.isArray(rawItem.tableRows) ? rawItem.tableRows : [];
        const tableRows: VideoCinematicScorecardRow[] = rawRows
          .filter((r): r is Record<string, unknown> => Boolean(r && typeof r === "object"))
          .map(r => ({
            entity: cleanSlideText(r.entity || "", 32),
            metricA: cleanSlideText(r.metricA || "", 22),
            metricB: cleanSlideText(r.metricB || "", 28),
            verdict: cleanSlideText(r.verdict || "", 40),
            highlight: Boolean(r.highlight),
          }))
          .filter(r => r.entity && r.metricA)
          .slice(0, 5);

        const rawCols = Array.isArray(rawItem.tableColumns) ? rawItem.tableColumns : [];
        const tableColumns: [string, string, string, string] | undefined =
          rawCols.length >= 4
            ? [
                cleanSlideText(rawCols[0], 18),
                cleanSlideText(rawCols[1], 18),
                cleanSlideText(rawCols[2], 18),
                cleanSlideText(rawCols[3], 18),
              ]
            : fb.tableColumns;

        const rawBullets = Array.isArray(rawItem.bullets) ? rawItem.bullets : [];
        const bullets: VideoBulletItem[] = rawBullets
          .filter((b): b is Record<string, unknown> => Boolean(b && typeof b === "object"))
          .map(b => ({
            label: cleanSlideText(b.label || "", 32),
            text: cleanSlideText(b.text || "", 124),
          }))
          .filter(b => b.label && b.text)
          .slice(0, 3);

        const chartSpec = i === 3 && rawItem.chartSpec
          ? sanitizeChartSpec(rawItem.chartSpec, report)
          : undefined;

        return {
          id: `c${i + 1}`,
          index: i + 1,
          kind: "data_plate",
          kicker: cleanSlideText(rawItem.kicker || fb.kicker, 28).toUpperCase(),
          headline: cleanSlideText(rawItem.headline || fb.headline, 60),
          subtitle: cleanSlideText(rawItem.subtitle || fb.subtitle, 108),
          kpis: kpis.length >= 2 ? kpis : fb.kpis,
          ...(i === 1
            ? {
                tableColumns,
                tableRows: tableRows.length >= 2 ? tableRows : fb.tableRows,
              }
            : {
                bullets: bullets.length >= 2 ? bullets : fb.bullets,
                ...(chartSpec ? { chartSpec } : {}),
              }),
          turns: spoken.turns,
          narration: spoken.narration,
        };
      });

      return {
        mode: "cinematic",
        title: cleanSlideText(parsed.title || report.title, 62),
        subtitle: cleanSlideText(parsed.subtitle || report.subtitle || report.abstract, 108),
        footerSourceLine: buildSourceLine(report.sources, brandKit),
        segments,
      };
    } catch (err: any) {
      console.warn(`[video-studio] Cinematic script model ${model} failed:`, String(err?.message || err).slice(0, 180));
    }
  }

  return buildFallbackCinematicStoryboard(report, narrationFormat, palette, aspectRatio, brandKit);
}

// ---- 7. Media Generation Helpers (Nano Banana 3, Gemini Omni 1.2 / Vertex Veo 3.1, TTS) ----

async function generateVideoArtworkImage(
  ai: GoogleGenAI,
  prompt: string,
  aspectRatio: "4:3" | "16:9" | "9:16" | "3:4",
  referenceImage?: { data: Buffer; mimeType: string },
): Promise<{ data: Buffer; mimeType: string; model: string }> {
  const refOpts = referenceImage ? { referenceImages: [referenceImage] } : undefined;
  // For standard ratios supported by generateImageWithGoogleModel, use the shared helper with Diagram -> Image fallback
  if (aspectRatio !== "9:16") {
    try {
      return await generateImageWithGoogleModel(ai, prompt, WHITEPAPER_DIAGRAM_MODEL, aspectRatio, "2K", refOpts);
    } catch (err: any) {
      if (WHITEPAPER_DIAGRAM_MODEL === WHITEPAPER_IMAGE_MODEL) {
        throw err;
      }
      console.warn(
        `[video-studio] Diagram model (${WHITEPAPER_DIAGRAM_MODEL}) failed for ${aspectRatio}, falling back to ${WHITEPAPER_IMAGE_MODEL}:`,
        String(err?.message || err).slice(0, 160),
      );
      return await generateImageWithGoogleModel(ai, prompt, WHITEPAPER_IMAGE_MODEL, aspectRatio, "2K", refOpts);
    }
  }

  // Portrait 9:16 keyframe for Cinematic Veo mode (falls back to 3:4 if 9:16 is unsupported on a model)
  const models = [WHITEPAPER_DIAGRAM_MODEL, WHITEPAPER_IMAGE_MODEL, WHITEPAPER_IMAGE_FALLBACK_MODEL]
    .filter((v, i, a) => Boolean(v) && a.indexOf(v) === i);
  let lastErr: unknown;
  for (const model of models) {
    for (const ratio of ["9:16", "3:4"] as const) {
      try {
        const contents: any = referenceImage
          ? [
              { inlineData: { mimeType: referenceImage.mimeType || "image/png", data: referenceImage.data.toString("base64") } },
              { text: prompt },
            ]
          : prompt;
        const res = await withRetry(
          () => ai.models.generateContent({
            model,
            contents,
            config: {
              responseModalities: ["IMAGE"],
              imageConfig: {
                aspectRatio: ratio,
                imageSize: "2K",
              },
            },
          }),
          { maxAttempts: 3, baseDelayMs: 700, label: `video-studio:artwork:${model}` },
        );
        const parts = res.candidates?.[0]?.content?.parts || [];
        const img = parts.find((p: any) => p.inlineData?.data && (p.inlineData.mimeType || "").startsWith("image/"));
        if (img?.inlineData?.data) {
          return {
            data: Buffer.from(img.inlineData.data, "base64"),
            mimeType: img.inlineData.mimeType || "image/png",
            model,
          };
        }
      } catch (err: any) {
        lastErr = err;
        console.warn(`[video-studio] 9:16 artwork attempt (${model}, ${ratio}) failed:`, String(err?.message || err).slice(0, 140));
      }
    }
  }
  throw lastErr instanceof Error ? lastErr : new Error("Failed to generate portrait 9:16 keyframe artwork");
}

async function generateCriticizedVideoArtworkImage(opts: {
  ai: GoogleGenAI;
  prompt: string;
  title: string;
  aspectRatio: "4:3" | "16:9" | "9:16" | "3:4";
  palette?: VideoPalette;
  isKeyframe?: boolean;
}): Promise<{ data: Buffer; mimeType: string; model: string; qa: VisualQaSummary }> {
  const { ai, prompt, title, aspectRatio, palette, isKeyframe } = opts;
  const pvAspect: "16:9" | "4:3" | "3:4" | "3:2" | "1:1" =
    aspectRatio === "9:16" ? "3:4" : aspectRatio;
  const pv = await runPaperVizPipeline({
    ai,
    title,
    communicativeIntent: isKeyframe
      ? `Cinematic opening video keyframe depicting "${title}" with strong focal subject and crisp lighting`
      : `Editorial scene illustration depicting "${title}"`,
    draftPrompt: prompt,
    palette: {
      canvasHex: palette?.canvasBgHex || "#0F172A",
      inkHex: palette?.inkHex || "#F8FAFC",
      accentHex: palette?.accentHex || "#D97706",
      secondaryHex: palette?.secondaryHex || "#0891B2",
      isDark: palette?.isDark ?? true,
      styleName: palette?.themeName || "Editorial Video",
    },
    surfaceRule: isKeyframe
      ? "Full-bleed cinematic keyframe with coherent anatomy, crisp lighting, clean depth, and ZERO baked-in text, letters, captions, borders, or watermarks."
      : "Clean borderless editorial visual filling the frame with strong subject clarity and ZERO garbled text, stray letters, or watermarks.",
    aspectRatio: pvAspect,
    mode: "cover",
    runPlanner: false,
    runStylist: false,
    maxCriticRounds: 2,
    earlyStopScore: 85,
    fastModel: WHITEPAPER_FAST_MODEL,
    renderImage: async ({ prompt: renderPrompt, referenceImage }) =>
      generateVideoArtworkImage(ai, renderPrompt, aspectRatio, referenceImage),
  });
  return {
    data: pv.data,
    mimeType: pv.mimeType,
    model: pv.model,
    qa: buildVisualQaSummaryFromPipeline(pv, "paperviz"),
  };
}

export interface ParallaxScenePlanesResult {
  sceneData: Buffer;
  sceneMimeType: string;
  midData?: Buffer;
  nearData?: Buffer;
  width: number;
  height: number;
  planeCount: number;
}

async function callParallaxPlaneImageModel(
  ai: GoogleGenAI,
  prompt: string,
  ratio: "16:9" | "9:16",
  options: GoogleImageGenOptions,
): Promise<{ data: Buffer; mimeType: string; model: string }> {
  try {
    return await generateImageWithGoogleModel(
      ai,
      prompt,
      WHITEPAPER_IMAGE_MODEL,
      ratio as "16:9" | "4:3" | "3:4" | "1:1",
      "2K",
      options,
    );
  } catch (err) {
    if (ratio === "9:16") {
      return await generateImageWithGoogleModel(
        ai,
        prompt,
        WHITEPAPER_IMAGE_MODEL,
        "3:4",
        "2K",
        options,
      );
    }
    throw err;
  }
}

/**
 * Generates up to 3 synchronized 2.5D parallax depth planes (`z-scene`, `z-mid`, `z-near`) for a
 * video scene using Nano Banana 3 native OPAQUE + reference-conditioned TRANSPARENT RGBA layers:
 * - Step A: Generate `z-scene` opaque backdrop plate leaving calm negative space & open corners.
 * - Step B: In parallel, generate `z-mid` and `z-near` with `referenceImages: [z-scene]` and
 *   `{ background: "TRANSPARENT", outputMimeType: "image/png" }` on `WHITEPAPER_IMAGE_MODEL` at `2K`.
 * - Step C: Clean each transparent plane via `cleanRgbaPngBuffer(..., { width, height, alphaFloor: 20 })`
 *   and validate `transparentPct >= 25 && solidPct >= 2`; omit failed planes gracefully without throwing.
 */
export async function generateParallaxScenePlanes(opts: {
  ai: GoogleGenAI;
  visualPrompt: string;
  artDirection: string;
  aspectRatio: VideoAspectRatio | "16:9" | "9:16";
  palette?: VideoPalette;
  isCover?: boolean;
  sceneLabel?: string;
}): Promise<ParallaxScenePlanesResult> {
  const { ai, visualPrompt, artDirection, aspectRatio, palette, isCover = false, sceneLabel = "scene" } = opts;
  const isPortrait = aspectRatio === "portrait" || aspectRatio === "9:16";
  const width = isPortrait ? 1080 : 1920;
  const height = isPortrait ? 1920 : 1080;
  const ratio: "16:9" | "9:16" = isPortrait ? "9:16" : "16:9";
  const cleanSubject = stripInternalMentions(String(visualPrompt || "").replace(/\s+/g, " ").trim())
    || "Clean architectural editorial visual representing modern research and technology.";
  const paletteCue = palette
    ? isCover
      ? `Rich deep atmospheric twilight mood (${palette.darkBgHex}) across the upper-center pocket accented with luminous ${palette.accentHex} and ${palette.secondaryHex} highlights so monumental white title typography reads effortlessly.`
      : palette.isDark
        ? `Rich dark ground harmonizing with ${palette.canvasBgHex} and ${palette.surfaceBgHex}, illuminated by ${palette.accentHex} and ${palette.secondaryHex}.`
        : `Balanced editorial tonal palette harmonizing with ${palette.canvasBgHex}, accented with ${palette.accentHex} and ${palette.secondaryHex}.`
    : "";

  const scenePrompt = [
    `${isPortrait ? "Vertical 9:16" : "Widescreen 16:9"} layered 2.5D background environment plate (${ratio}): ${cleanSubject}`,
    artDirection ? `Art direction: ${artDirection}` : "",
    paletteCue,
    isCover
      ? "COMPOSITION FOR 2.5D COVER Z-SANDWICH: Leave a calm, uncluttered open atmospheric sky/backdrop pocket across the upper-center 50% of the frame for a monumental display title, and leave open breathing room along the lower-right and outer corners for separate midground and foreground depth layers."
      : "COMPOSITION FOR 2.5D PARALLAX WINDOW: Leave calm negative space and open corners along the lower-right and far outer edges so separate transparent midground and foreground planes can glide cleanly in front with realistic depth separation.",
    "CRITICAL STRICT RULE: ZERO text, ZERO words, ZERO letters, ZERO numbers, ZERO watermarks, ZERO logos, ZERO borders or frames.",
  ].filter(Boolean).join(" ");

  // Step A: Generate z-scene opaque plate on WHITEPAPER_IMAGE_MODEL at 2K
  const sceneGen = await callParallaxPlaneImageModel(ai, scenePrompt, ratio, {
    background: "OPAQUE",
    outputMimeType: "image/png",
  });
  const sceneRefPng = sceneGen.data;
  const sceneRefMime = sceneGen.mimeType || "image/png";

  const midPrompt = [
    `Using the attached ${ratio} scene plate as exact reference for lighting, color palette, lens perspective, and artistic medium, render ONLY an isolated midground focal prop, architectural form, or sculptural structure belonging to this world.`,
    isCover
      ? "PLACEMENT: Grounded element entering naturally from the lower-right and lower-center edge, rising gracefully into the middle third so it can overlap the lower baseline of a cover title, while leaving the upper 55% and left side completely empty and transparent."
      : "PLACEMENT: Grounded midground focal prop/structure entering cleanly from the lower-right or lower edge toward the lower-middle zone so it stays framed cleanly during parallax drift, leaving >=55% of the frame completely empty and transparent.",
    "STRICT TRANSPARENCY RULE: Background MUST be 100% pure alpha transparent everywhere outside the subject. Crisp clean edges, zero rectangular frames, zero drop-shadow boxes, zero background wall/sky, zero text.",
  ].join(" ");

  const nearPrompt = [
    `Using the attached ${ratio} scene plate as exact reference for lighting, color temperature, and artistic medium, render ONLY subtle close-to-camera near-lens foreground framing elements with soft shallow depth-of-field bokeh.`,
    isCover
      ? "PLACEMENT: Anchor strictly along the far outer left edge and extreme lower corners, leaving >=75% of the center and upper title pocket completely empty and transparent."
      : "PLACEMENT: Anchor strictly along the far outer left/right edge and extreme lower corners with subtle shallow-DOF bokeh, leaving >=75% of the center completely empty and transparent.",
    "STRICT TRANSPARENCY RULE: Background MUST be 100% pure alpha transparent everywhere outside these outer edge framing elements. Never block the center. Zero borders, zero text.",
  ].join(" ");

  // Step B: In parallel, generate z-mid and z-near reference-conditioned transparent planes
  // + encode z-scene to crisp JPEG for fast FFmpeg decoding
  const [midOutcome, nearOutcome, encodedScene] = await Promise.all([
    callParallaxPlaneImageModel(ai, midPrompt, ratio, {
      background: "TRANSPARENT",
      outputMimeType: "image/png",
      referenceImages: [{ data: sceneRefPng, mimeType: sceneRefMime }],
    }).catch(err => {
      console.warn(
        `[video-studio] Parallax z-mid generation skipped on ${sceneLabel}:`,
        String(err?.message || err).slice(0, 140),
      );
      return null;
    }),
    callParallaxPlaneImageModel(ai, nearPrompt, ratio, {
      background: "TRANSPARENT",
      outputMimeType: "image/png",
      referenceImages: [{ data: sceneRefPng, mimeType: sceneRefMime }],
    }).catch(err => {
      console.warn(
        `[video-studio] Parallax z-near generation skipped on ${sceneLabel}:`,
        String(err?.message || err).slice(0, 140),
      );
      return null;
    }),
    encodeOpaqueJpegBuffer(sceneRefPng, { width, height, quality: 3 }).catch(() => null),
  ]);

  // Step C: Clean transparent RGBA planes & validate transparentPct >= 25 && solidPct >= 2
  const cleanPlane = async (
    raw: { data: Buffer; mimeType: string } | null,
    planeName: "z-mid" | "z-near",
  ): Promise<Buffer | undefined> => {
    if (!raw?.data || raw.data.length < 256) return undefined;
    try {
      const cleaned = await cleanRgbaPngBuffer(raw.data, { width, height, alphaFloor: 20 });
      if (cleaned.transparentPct >= 25 && cleaned.solidPct >= 2) {
        return cleaned.data;
      }
      console.warn(
        `[video-studio] Parallax ${planeName} rejected on ${sceneLabel} (transparent=${cleaned.transparentPct}%, solid=${cleaned.solidPct}%); omitting plane cleanly.`,
      );
      return undefined;
    } catch (cleanErr: any) {
      console.warn(
        `[video-studio] Parallax ${planeName} alpha clean failed on ${sceneLabel}:`,
        String(cleanErr?.message || cleanErr).slice(0, 140),
      );
      return undefined;
    }
  };

  const [midData, nearData] = await Promise.all([
    cleanPlane(midOutcome, "z-mid"),
    cleanPlane(nearOutcome, "z-near"),
  ]);

  const sceneData = encodedScene && encodedScene.length > 500 ? encodedScene : sceneRefPng;
  const sceneMimeType = encodedScene && encodedScene.length > 500 ? "image/jpeg" : sceneRefMime;
  const planeCount = 1 + (midData ? 1 : 0) + (nearData ? 1 : 0);

  return {
    sceneData,
    sceneMimeType,
    ...(midData ? { midData } : {}),
    ...(nearData ? { nearData } : {}),
    width,
    height,
    planeCount,
  };
}

function createVeoVertexClient(): GoogleGenAI {
  const project = process.env.GOOGLE_CLOUD_PROJECT || process.env.FIREBASE_PROJECT_ID || "";
  const location = process.env.VEO_LOCATION || "us-central1";
  return new GoogleGenAI({
    vertexai: true,
    project,
    location,
    httpOptions: { timeout: 120_000 },
  });
}

export const MAX_GENERATED_CLIP_BYTES = 64 * 1024 * 1024; // 64 MiB hard cap per generated video clip

/**
 * Validate that a model-returned video download URL points exclusively to a trusted Google
 * HTTPS media host with no embedded credentials or non-default port (prevents SSRF).
 */
export function isTrustedGeneratedMediaUrl(rawUrl: string): boolean {
  const trimmed = String(rawUrl || "").trim();
  if (!trimmed) return false;
  let parsed: URL;
  try {
    parsed = new URL(trimmed);
  } catch {
    return false;
  }
  if (parsed.protocol !== "https:") return false;
  if (parsed.username || parsed.password) return false;
  if (parsed.port !== "" && parsed.port !== "443") return false;
  const host = parsed.hostname.toLowerCase();
  if (!host || host.endsWith(".") || host.includes("..") || !/^[a-z0-9-]+(?:\.[a-z0-9-]+)*$/.test(host)) {
    return false;
  }
  if (
    host === "storage.googleapis.com" ||
    host === "generativelanguage.googleapis.com" ||
    host === "aiplatform.googleapis.com" ||
    /^[a-z0-9-]+-aiplatform\.googleapis\.com$/.test(host) ||
    (host.endsWith(".aiplatform.googleapis.com") && host.length > ".aiplatform.googleapis.com".length) ||
    (host.endsWith(".googleusercontent.com") && host.length > ".googleusercontent.com".length)
  ) {
    return true;
  }
  return false;
}

/**
 * Download a generated video clip from a trusted Google media URL with redirects disabled
 * (`redirect: "manual"`) and streaming byte-cap enforcement to prevent SSRF and memory OOM.
 */
export async function fetchTrustedGeneratedMediaBuffer(
  rawUrl: string,
  opts?: {
    timeoutMs?: number;
    maxBytes?: number;
    fetchImpl?: typeof fetch;
  },
): Promise<Buffer> {
  const trimmedUrl = String(rawUrl || "").trim();
  if (!isTrustedGeneratedMediaUrl(trimmedUrl)) {
    throw Object.assign(new Error("Untrusted generated media URL rejected"), { status: 400, nonRetryable: true });
  }
  const timeoutMs = opts?.timeoutMs ?? 45_000;
  const maxBytes = opts?.maxBytes ?? MAX_GENERATED_CLIP_BYTES;
  const fetchFn = opts?.fetchImpl ?? fetch;

  const res = await fetchFn(trimmedUrl, {
    redirect: "manual",
    signal: AbortSignal.timeout(timeoutMs),
  });
  if (res.status >= 300 && res.status < 400) {
    await res.body?.cancel().catch(() => {});
    throw Object.assign(new Error(`Generated media redirect HTTP ${res.status} rejected`), {
      status: res.status,
      nonRetryable: true,
    });
  }
  if (!res.ok) {
    await res.body?.cancel().catch(() => {});
    const retryable = res.status === 408 || res.status === 429 || res.status >= 500;
    throw Object.assign(new Error(`Generated media download HTTP ${res.status}`), {
      status: res.status,
      nonRetryable: !retryable,
    });
  }

  const contentLengthRaw = res.headers.get("content-length");
  if (contentLengthRaw) {
    const declared = Number(contentLengthRaw);
    if (Number.isFinite(declared) && declared > maxBytes) {
      await res.body?.cancel().catch(() => {});
      throw Object.assign(new Error(`Generated media Content-Length ${declared} exceeds ${maxBytes} byte limit`), {
        status: 413,
        nonRetryable: true,
      });
    }
  }

  if (!res.body) {
    const buf = Buffer.from(await res.arrayBuffer());
    if (buf.length > maxBytes) {
      throw Object.assign(new Error(`Generated media payload ${buf.length} exceeds ${maxBytes} byte limit`), {
        status: 413,
        nonRetryable: true,
      });
    }
    return buf;
  }

  const reader = res.body.getReader();
  const chunks: Buffer[] = [];
  let totalBytes = 0;
  try {
    while (true) {
      const { done, value } = await reader.read();
      if (done) break;
      if (!value || value.byteLength === 0) continue;
      totalBytes += value.byteLength;
      if (totalBytes > maxBytes) {
        await reader.cancel().catch(() => {});
        throw Object.assign(new Error(`Generated media stream exceeded ${maxBytes} byte limit`), {
          status: 413,
          nonRetryable: true,
        });
      }
      chunks.push(Buffer.from(value.buffer, value.byteOffset, value.byteLength));
    }
  } finally {
    reader.releaseLock();
  }
  return Buffer.concat(chunks, totalBytes);
}

/**
 * Generates a 1080p living-motion clip.
 * Primary (when GEMINI_API_KEY is configured): Gemini Omni 1.2 Flash (`gemini-omni-1.2-flash`)
 * via Interactions API (first-frame image-to-video, 10s, 1080p, no dialogue/audio).
 * Fallback: Vertex AI Veo 3.1 Fast (fallback Veo 3.0 Fast).
 * Returns null (never throws) if unavailable or filtered on this scene so ONLY this clip
 * falls back cleanly to smooth Ken Burns animation of its Nano Banana keyframe!
 */
async function generateVeoLivingClip(opts: {
  keyframeData: Buffer;
  keyframeMimeType: string;
  motionPrompt: string;
  aspectRatio: VideoAspectRatio;
  segmentId: string;
  onHeartbeat?: () => void;
}): Promise<{ mp4: Buffer; model: string } | null> {
  const { keyframeData, keyframeMimeType, motionPrompt, aspectRatio, segmentId, onHeartbeat } = opts;
  const ratioStr = aspectRatio === "portrait" ? "9:16" : "16:9";

  // 1. Primary: Gemini Omni 1.2 Flash via Interactions API when GEMINI_API_KEY is configured
  const geminiApiKey = (process.env.GEMINI_API_KEY || "").trim();
  if (geminiApiKey && process.env.DISABLE_OMNI_VIDEO !== "true") {
    try {
      const omniAi = new GoogleGenAI({
        apiKey: geminiApiKey,
        vertexai: false,
        httpOptions: { timeout: 600_000 },
      });
      onHeartbeat?.();
      const interaction: any = await withRetry(
        () => (omniAi as any).interactions.create({
          model: OMNI_VIDEO_MODEL,
          input: [
            {
              type: "image",
              data: keyframeData.toString("base64"),
              mime_type: keyframeMimeType || "image/png",
            },
            {
              type: "text",
              text: `Use this image as the starting frame. ${motionPrompt} Single unbroken continuous shot, no scene cuts, no dialogue, no extra sound effects.`,
            },
          ],
          response_format: {
            type: "video",
            aspect_ratio: ratioStr,
            duration: "10s",
            resolution: "1080p",
          },
        }),
        { maxAttempts: 2, baseDelayMs: 1_000, label: `video-studio:omni:${segmentId}` },
      );
      onHeartbeat?.();
      const videoData = interaction?.output_video?.data;
      if (typeof videoData === "string" && videoData.length > 10_000) {
        const buf = Buffer.from(videoData, "base64");
        if (buf.length > 10_000) {
          return { mp4: buf, model: OMNI_VIDEO_MODEL };
        }
      }
      const videoUri = interaction?.output_video?.uri;
      if (typeof videoUri === "string" && videoUri.trim()) {
        const buf = await fetchTrustedGeneratedMediaBuffer(videoUri, { timeoutMs: 45_000 });
        if (buf.length > 10_000) {
          return { mp4: buf, model: OMNI_VIDEO_MODEL };
        }
      }
      throw new Error(`Gemini Omni (${OMNI_VIDEO_MODEL}) returned no video bytes for ${segmentId}`);
    } catch (omniErr: any) {
      console.warn(
        `[video-studio] Gemini Omni (${OMNI_VIDEO_MODEL}) unavailable for ${segmentId}, falling back to Vertex Veo:`,
        String(omniErr?.message || omniErr).slice(0, 180),
      );
    }
  }

  // 2. Fallback: Vertex AI Veo 3.1 Fast -> Veo 3.0 Fast
  const veoAi = createVeoVertexClient();
  const candidates = [VEO_PRIMARY_MODEL, VEO_FALLBACK_MODEL].filter((v, i, a) => Boolean(v) && a.indexOf(v) === i);

  for (const model of candidates) {
    try {
      let operation = await withRetry(
        () => veoAi.models.generateVideos({
          model,
          source: {
            prompt: motionPrompt,
            image: {
              imageBytes: keyframeData.toString("base64"),
              mimeType: keyframeMimeType || "image/png",
            },
          },
          config: {
            aspectRatio: ratioStr,
            durationSeconds: 8,
            resolution: "1080p",
            numberOfVideos: 1,
            generateAudio: false,
            personGeneration: "dont_allow",
          },
        }),
        { maxAttempts: 3, baseDelayMs: 700, label: `video-studio:veo-start:${model}` },
      );

      const deadline = Date.now() + 240_000;
      while (!operation.done && Date.now() < deadline) {
        await new Promise(r => setTimeout(r, 6_000));
        onHeartbeat?.();
        const currentOp = operation;
        operation = await withRetry(
          () => veoAi.operations.getVideosOperation({ operation: currentOp }),
          { maxAttempts: 3, baseDelayMs: 700, label: `video-studio:veo-poll:${segmentId}` },
        );
      }

      if (!operation.done) {
        throw new Error(`Veo operation timed out after 240s for ${segmentId}`);
      }
      if (operation.error) {
        throw new Error(`Veo error: ${JSON.stringify(operation.error).slice(0, 220)}`);
      }

      const generated = operation.response?.generatedVideos?.[0]?.video;
      if (generated?.videoBytes) {
        const buf = Buffer.from(generated.videoBytes, "base64");
        if (buf.length > 10_000) {
          return { mp4: buf, model };
        }
      }
      if (typeof generated?.uri === "string" && generated.uri.trim()) {
        const uri = generated.uri;
        const buf = await withRetry(
          () => fetchTrustedGeneratedMediaBuffer(uri, { timeoutMs: 45_000 }),
          {
            maxAttempts: 3,
            baseDelayMs: 700,
            label: `video-studio:veo-download:${segmentId}`,
            shouldRetry: (err: any) => !err?.nonRetryable && isTransientError(err),
          },
        );
        if (buf.length > 10_000) {
          return { mp4: buf, model };
        }
      }
      const raiReasons = operation.response?.raiMediaFilteredReasons?.join("; ");
      throw new Error(raiReasons ? `Veo filtered: ${raiReasons}` : "Veo returned empty video payload");
    } catch (err: any) {
      console.warn(
        `[video-studio] Veo model ${model} failed on ${segmentId}, trying fallback:`,
        String(err?.message || err).slice(0, 180),
      );
    }
  }

  console.warn(`[video-studio] All Veo models skipped on ${segmentId}; falling back to Ken Burns keyframe animation.`);
  return null;
}

async function synthesizeTurnWithRetry(text: string, voiceName: string): Promise<Buffer> {
  const cleaned = scrubForSpokenAudio(text);
  if (!cleaned) {
    return ensureWavBuffer(Buffer.alloc(24_000 * 2, 0), 24_000, 1);
  }
  const res = await withRetry(
    () => synthesizeSpeechWav({ text: cleaned, voiceName, style: "research" }),
    { maxAttempts: 3, baseDelayMs: 700, label: `video-studio:tts:${voiceName}` },
  );
  return res.wav;
}

interface SynthesizedSegmentAudio {
  wav: Buffer;
  durationSec: number;
  relativeCues: SubtitleCue[];
}

async function synthesizeSegmentAudio(opts: {
  turns: VideoDialogueTurn[];
  hostVoice: string;
  cohostVoice: string;
  narrationFormat: VideoNarrationFormat;
}): Promise<SynthesizedSegmentAudio> {
  const { turns, hostVoice, cohostVoice, narrationFormat } = opts;
  const leadMs = 260;
  const handoffMs = 170;
  const tailMs = 420;

  // Synthesize turns in parallel (each scene has 1-3 short turns)
  const wavs = await Promise.all(
    turns.map(t => {
      const voice = narrationFormat === "two_host" && t.speaker === "Cohost" ? cohostVoice : hostVoice;
      return synthesizeTurnWithRetry(t.text, voice);
    }),
  );

  let sampleRate = 24_000;
  let channels = 1;
  const pcmParts: Buffer[] = [];
  const relativeCues: SubtitleCue[] = [];

  const firstParsed = wavs[0] ? extractPcmFromWav(wavs[0]) : null;
  if (firstParsed) {
    sampleRate = firstParsed.sampleRate;
    channels = firstParsed.channels;
  }
  const bytesPerSec = sampleRate * channels * 2;
  const makeSilence = (ms: number) => Buffer.alloc(Math.round((sampleRate * ms) / 1000) * channels * 2, 0);

  let cursorSec = 0;
  const leadBuf = makeSilence(leadMs);
  pcmParts.push(leadBuf);
  cursorSec += leadBuf.length / bytesPerSec;

  for (let i = 0; i < turns.length; i++) {
    const parsed = extractPcmFromWav(wavs[i]);
    const turnDur = parsed.pcm.length / (parsed.sampleRate * parsed.channels * 2);
    pcmParts.push(parsed.pcm);

    const chunks = splitCaptionChunksClauseAware(turns[i].text, Math.max(0.25, turnDur));
    for (const chunk of chunks) {
      relativeCues.push({
        start: Number((cursorSec + chunk.startOffset).toFixed(3)),
        end: Number((cursorSec + chunk.endOffset).toFixed(3)),
        text: chunk.text,
        ...(narrationFormat === "two_host" ? { speaker: turns[i].speaker } : {}),
      });
    }
    cursorSec += turnDur;

    if (i < turns.length - 1) {
      const gap = makeSilence(handoffMs);
      pcmParts.push(gap);
      cursorSec += gap.length / bytesPerSec;
    }
  }

  const tailBuf = makeSilence(tailMs);
  pcmParts.push(tailBuf);
  cursorSec += tailBuf.length / bytesPerSec;

  const masterPcm = Buffer.concat(pcmParts);
  const wav = ensureWavBuffer(masterPcm, sampleRate, channels);
  return {
    wav,
    durationSec: Number(Math.max(1.5, cursorSec).toFixed(3)),
    relativeCues,
  };
}

// ---- 8. Low-Level Binary Media Tools (rsvg-convert, ffprobe, ffmpeg) -------

async function rasterizeExactSvgToPng(svgContent: string, width: number, height: number, outPath: string): Promise<void> {
  const png = await new Promise<Buffer>((resolve, reject) => {
    const child = execFile(
      "rsvg-convert",
      ["-w", String(width), "-h", String(height), "-f", "png"],
      { encoding: "buffer", maxBuffer: 64 * 1024 * 1024, timeout: 30_000 },
      (err, stdout) => {
        if (err) return reject(err);
        resolve(Buffer.isBuffer(stdout) ? stdout : Buffer.from(stdout));
      },
    );
    if (child.stdin) {
      child.stdin.on("error", () => {});
      child.stdin.end(Buffer.from(svgContent, "utf8"));
    }
  });
  if (png.length < 128) {
    throw new Error(`rsvg-convert returned invalid PNG (${png.length} bytes)`);
  }
  await fs.writeFile(outPath, png);
}

export async function probeDurationSec(filePath: string): Promise<number> {
  const { stdout } = await execFileAsync(
    "ffprobe",
    [
      "-v", "error",
      "-show_entries", "format=duration",
      "-of", "default=noprint_wrappers=1:nokey=1",
      filePath,
    ],
    { timeout: 15_000 },
  );
  const parsed = Number.parseFloat(String(stdout || "").trim());
  if (!Number.isFinite(parsed) || parsed <= 0) {
    throw new Error(`ffprobe could not determine valid duration for ${path.basename(filePath)}`);
  }
  return parsed;
}

function buildKenBurnsPanExpr(sceneIndex: number, totalFrames: number): { panX: string; panY: string } {
  const frames = Math.max(1, totalFrames);
  switch (sceneIndex % 4) {
    case 0:
      // Smooth centered zoom-in
      return {
        panX: "iw/2-(iw/zoom/2)",
        panY: "ih/2-(ih/zoom/2)",
      };
    case 1:
      // Subtle left-to-right editorial drift while zooming 1.00 -> 1.07
      return {
        panX: `(iw-iw/zoom)*(0.25+0.50*on/${frames})`,
        panY: "(ih-ih/zoom)*0.46",
      };
    case 2:
      // Subtle right-to-left drift while zooming 1.00 -> 1.07
      return {
        panX: `(iw-iw/zoom)*(0.75-0.50*on/${frames})`,
        panY: "(ih-ih/zoom)*0.54",
      };
    default:
      // Subtle upward reveal while zooming 1.00 -> 1.07
      return {
        panX: "(iw-iw/zoom)*0.50",
        panY: `(ih-ih/zoom)*(0.65-0.30*on/${frames})`,
      };
  }
}

/**
 * Loops a decoded, scaled, and format-converted single static frame (`size=1` bounds RAM)
 * with exact integer PTS ticks so downstream `overlay` and alpha `fade` advance at `fps`.
 */
export function staticLoopFilter(fps = VIDEO_FPS, timescale?: number): string {
  return timescale != null
    ? `loop=loop=-1:size=1:start=0,settb=1/${timescale},setpts=N*(${timescale}/${fps})`
    : `loop=loop=-1:size=1:start=0,settb=1/${fps},setpts=N`;
}

/**
 * Renders an Explainer scene with artwork-only Ken Burns strictly clipped to the transparent
 * rounded-rectangle window cutout while the slide overlay stays 100% locked and rock-steady!
 */
async function renderExplainerArtworkClip(opts: {
  artworkPath: string;
  overlayPngPath: string;
  outPath: string;
  durationSec: number;
  aspectRatio: VideoAspectRatio;
  canvasBgHex: string;
  sceneIndex: number;
}): Promise<void> {
  const { artworkPath, overlayPngPath, outPath, durationSec, aspectRatio, canvasBgHex, sceneIndex } = opts;
  const { width, height } = getVideoCanvasSize(aspectRatio);
  const art = getExplainerArtworkRect(aspectRatio);
  const totalFrames = Math.max(VIDEO_FPS, Math.ceil(durationSec * VIDEO_FPS) + 2);
  const { panX, panY } = buildKenBurnsPanExpr(sceneIndex, totalFrames);
  const bgColor = `0x${canvasBgHex.replace(/^#/, "")}`;

  const filterComplex = [
    `[1:v]scale=${art.w * 2}:${art.h * 2}:force_original_aspect_ratio=increase,crop=${art.w * 2}:${art.h * 2},zoompan=z='1+0.07*(on/${totalFrames})':x='${panX}':y='${panY}':d=${totalFrames}:s=${art.w}x${art.h}:fps=${VIDEO_FPS},format=rgba[art]`,
    `[0:v][art]overlay=x=${art.x}:y=${art.y}:shortest=1[base]`,
    `[2:v]format=rgba,${staticLoopFilter(VIDEO_FPS)}[slide]`,
    `[base][slide]overlay=0:0:shortest=1,setsar=1,fps=${VIDEO_FPS},format=yuv420p,settb=1/${VIDEO_TIMESCALE},setpts=PTS-STARTPTS[vout]`,
  ].join(";");

  await runFfmpeg(
    "explainer-artwork",
    [
      "-y",
      "-threads", "2",
      "-f", "lavfi", "-i", `color=c=${bgColor}:s=${width}x${height}:r=${VIDEO_FPS}:d=${durationSec.toFixed(3)}`,
      "-i", artworkPath,
      "-i", overlayPngPath,
      "-filter_complex", filterComplex,
      "-map", "[vout]",
      "-t", durationSec.toFixed(3),
      "-r", String(VIDEO_FPS),
      "-video_track_timescale", String(VIDEO_TIMESCALE),
      "-c:v", "libx264",
      "-preset", "superfast",
      "-crf", "17",
      "-pix_fmt", "yuv420p",
      ...UNIFORM_COLOR_FLAGS,
      "-an",
      outPath,
    ],
    180_000,
  );
}

export interface ParallaxCoverFilterOptions {
  aspectRatio: VideoAspectRatio;
  durationSec: number;
  hasMid: boolean;
  hasNear: boolean;
  sceneIndex?: number;
  fps?: number;
  timescale?: number;
}

export interface ExplainerParallaxFilterOptions {
  aspectRatio: VideoAspectRatio;
  durationSec: number;
  hasMid: boolean;
  hasNear: boolean;
  sceneIndex?: number;
  fps?: number;
  timescale?: number;
}

function roundEvenUp(n: number): number {
  return Math.max(2, Math.ceil(n / 2) * 2);
}

function buildParallaxDriftExpr(driftPx: number, dir: 1 | -1, durStr: string): string {
  const d = Math.max(2, Math.round(driftPx));
  // Clamped linear t/duration drift guarantees constant cinema glide across xfade dissolves
  // and keeps the overscanned plane strictly covering the viewport with zero edge exposure.
  return dir === 1
    ? `'-4-${d}*min(1\\,t/${durStr})'`
    : `'-${d + 4}+${d}*min(1\\,t/${durStr})'`;
}

/**
 * Pure FFmpeg filter_complex builder for full-bleed 2.5D Z-sandwiched Cover scenes:
 *   [0:v] base canvas -> [1:v] z-scene (1.0x) -> [2:v] transparent title overlay (locked)
 *   -> optional z-mid (2.2x, format=rgba) -> optional z-near (3.8x, format=rgba) -> [vout].
 * Uses pure `scale` + `overlay=x='...':y='...'` (ZERO zoompan alpha glitches!).
 */
export function buildParallaxCoverFilterComplex(opts: ParallaxCoverFilterOptions): string {
  const {
    aspectRatio,
    durationSec,
    hasMid,
    hasNear,
    sceneIndex = 0,
    fps = VIDEO_FPS,
    timescale = VIDEO_TIMESCALE,
  } = opts;
  const { width, height } = getVideoCanvasSize(aspectRatio);
  const durStr = Math.max(1.0, durationSec).toFixed(3);
  const dir: 1 | -1 = sceneIndex % 2 === 0 ? 1 : -1;

  const baseDriftX = Math.max(20, Math.round(width * 0.022));
  const baseDriftY = Math.max(8, Math.round(height * 0.009));

  const sceneDriftX = baseDriftX; // 1.0x
  const sceneDriftY = baseDriftY;
  const midDriftX = Math.round(baseDriftX * 2.2); // 2.2x
  const midDriftY = Math.round(baseDriftY * 2.2);
  const nearDriftX = Math.round(baseDriftX * 3.8); // 3.8x
  const nearDriftY = Math.round(baseDriftY * 3.8);

  const sceneW = roundEvenUp(width + sceneDriftX + 8);
  const sceneH = roundEvenUp(height + sceneDriftY + 8);
  const midW = roundEvenUp(width + midDriftX + 8);
  const midH = roundEvenUp(height + midDriftY + 8);
  const nearW = roundEvenUp(width + nearDriftX + 8);
  const nearH = roundEvenUp(height + nearDriftY + 8);
  const staticLoop = staticLoopFilter(fps);

  const filters: string[] = [
    `[0:v]format=rgba[canvas]`,
    `[1:v]scale=${sceneW}:${sceneH}:force_original_aspect_ratio=increase,crop=${sceneW}:${sceneH},format=rgba,${staticLoop}[zscene]`,
    `[canvas][zscene]overlay=x=${buildParallaxDriftExpr(sceneDriftX, dir, durStr)}:y=${buildParallaxDriftExpr(sceneDriftY, 1, durStr)}:shortest=1[s0]`,
    `[2:v]format=rgba,${staticLoop},fade=t=in:st=0.20:d=0.45:alpha=1[title]`,
    `[s0][title]overlay=x=0:y=0:shortest=1[s1]`,
  ];

  let prevLabel = "s1";
  let nextInputIdx = 3;

  if (hasMid) {
    const midIdx = nextInputIdx++;
    filters.push(
      `[${midIdx}:v]scale=${midW}:${midH}:force_original_aspect_ratio=increase,crop=${midW}:${midH},format=rgba,${staticLoop}[zmid]`,
      `[${prevLabel}][zmid]overlay=x=${buildParallaxDriftExpr(midDriftX, dir, durStr)}:y=${buildParallaxDriftExpr(midDriftY, 1, durStr)}:shortest=1[s2]`,
    );
    prevLabel = "s2";
  }

  if (hasNear) {
    const nearIdx = nextInputIdx++;
    filters.push(
      `[${nearIdx}:v]scale=${nearW}:${nearH}:force_original_aspect_ratio=increase,crop=${nearW}:${nearH},format=rgba,${staticLoop}[znear]`,
      `[${prevLabel}][znear]overlay=x=${buildParallaxDriftExpr(nearDriftX, dir, durStr)}:y=${buildParallaxDriftExpr(nearDriftY, 1, durStr)}:shortest=1[s3]`,
    );
    prevLabel = "s3";
  }

  filters.push(`[${prevLabel}]fps=${fps},format=yuv420p,settb=1/${timescale}[vout]`);
  return filters.join(";");
}

/**
 * Renders a full-bleed Z-sandwiched 2.5D Cover clip (`z-scene` -> transparent title overlay -> `z-mid` -> `z-near`).
 */
export async function renderParallaxCoverClip(opts: {
  scenePath: string;
  midPath?: string;
  nearPath?: string;
  titleOverlayPngPath: string;
  outPath: string;
  durationSec: number;
  aspectRatio: VideoAspectRatio;
  canvasBgHex?: string;
  sceneIndex?: number;
}): Promise<void> {
  const {
    scenePath,
    midPath,
    nearPath,
    titleOverlayPngPath,
    outPath,
    durationSec,
    aspectRatio,
    canvasBgHex = "#0A0E17",
    sceneIndex = 0,
  } = opts;
  const { width, height } = getVideoCanvasSize(aspectRatio);
  const durStr = Math.max(1.0, durationSec).toFixed(3);
  const bgColor = `0x${canvasBgHex.replace(/^#/, "")}`;

  const filterComplex = buildParallaxCoverFilterComplex({
    aspectRatio,
    durationSec,
    hasMid: Boolean(midPath),
    hasNear: Boolean(nearPath),
    sceneIndex,
  });

  const inputArgs: string[] = [
    "-f", "lavfi", "-i", `color=c=${bgColor}:s=${width}x${height}:r=${VIDEO_FPS}:d=${durStr}`,
    "-i", scenePath,
    "-i", titleOverlayPngPath,
  ];
  if (midPath) {
    inputArgs.push("-i", midPath);
  }
  if (nearPath) {
    inputArgs.push("-i", nearPath);
  }

  await runFfmpeg(
    "parallax-cover",
    [
      "-y",
      "-threads", "2",
      ...inputArgs,
      "-filter_complex", filterComplex,
      "-map", "[vout]",
      "-t", durStr,
      "-r", String(VIDEO_FPS),
      "-video_track_timescale", String(VIDEO_TIMESCALE),
      "-c:v", "libx264",
      "-preset", "superfast",
      "-crf", "17",
      "-pix_fmt", "yuv420p",
      ...UNIFORM_COLOR_FLAGS,
      "-an",
      outPath,
    ],
    180_000,
  );
}

/**
 * Pure FFmpeg filter_complex builder for Explainer artwork-window scenes with multi-plane 2.5D depth:
 * - Composites `z-scene` (1.0x), optional `z-mid` (2.2x, format=rgba), and optional `z-near` (3.8x, format=rgba)
 *   strictly clipped inside the rounded artwork window dimensions (`art.w x art.h`).
 * - Places the multi-plane window at `(art.x, art.y)` strictly BEHIND `[2:v]` (the locked Explainer slide
 *   overlay PNG with transparent rounded cutout) so slide margins & typography stay 100% locked!
 */
export function buildExplainerParallaxFilterComplex(opts: ExplainerParallaxFilterOptions): string {
  const {
    aspectRatio,
    durationSec,
    hasMid,
    hasNear,
    sceneIndex = 0,
    fps = VIDEO_FPS,
    timescale = VIDEO_TIMESCALE,
  } = opts;
  const art = getExplainerArtworkRect(aspectRatio);
  const durStr = Math.max(1.0, durationSec).toFixed(3);
  const dir: 1 | -1 = sceneIndex % 2 === 0 ? 1 : -1;

  const baseDriftX = Math.max(18, Math.round(art.w * 0.03));
  const baseDriftY = Math.max(6, Math.round(art.h * 0.012));

  const sceneDriftX = baseDriftX; // 1.0x
  const sceneDriftY = baseDriftY;
  const midDriftX = Math.round(baseDriftX * 2.2); // 2.2x
  const midDriftY = Math.round(baseDriftY * 2.2);
  const nearDriftX = Math.round(baseDriftX * 3.8); // 3.8x
  const nearDriftY = Math.round(baseDriftY * 3.8);

  const sceneW = roundEvenUp(art.w + sceneDriftX + 8);
  const sceneH = roundEvenUp(art.h + sceneDriftY + 8);
  const midW = roundEvenUp(art.w + midDriftX + 8);
  const midH = roundEvenUp(art.h + midDriftY + 8);
  const nearW = roundEvenUp(art.w + nearDriftX + 8);
  const nearH = roundEvenUp(art.h + nearDriftY + 8);
  const staticLoop = staticLoopFilter(fps);

  const filters: string[] = [
    `[0:v]format=rgba,split=2[bg][bgwin]`,
    `[bgwin]crop=${art.w}:${art.h}:${art.x}:${art.y}[wbase]`,
    `[1:v]scale=${sceneW}:${sceneH}:force_original_aspect_ratio=increase,crop=${sceneW}:${sceneH}:(iw-${sceneW})/2:(ih-${sceneH})*0.58,format=rgba,${staticLoop}[zscene]`,
    `[wbase][zscene]overlay=x=${buildParallaxDriftExpr(sceneDriftX, dir, durStr)}:y=${buildParallaxDriftExpr(sceneDriftY, 1, durStr)}:shortest=1[w0]`,
  ];

  let prevWinLabel = "w0";
  let nextInputIdx = 3;

  if (hasMid) {
    const midIdx = nextInputIdx++;
    filters.push(
      `[${midIdx}:v]scale=${midW}:${midH}:force_original_aspect_ratio=increase,crop=${midW}:${midH}:(iw-${midW})/2:(ih-${midH})*0.58,format=rgba,${staticLoop}[zmid]`,
      `[${prevWinLabel}][zmid]overlay=x=${buildParallaxDriftExpr(midDriftX, dir, durStr)}:y=${buildParallaxDriftExpr(midDriftY, 1, durStr)}:shortest=1[w1]`,
    );
    prevWinLabel = "w1";
  }

  if (hasNear) {
    const nearIdx = nextInputIdx++;
    filters.push(
      `[${nearIdx}:v]scale=${nearW}:${nearH}:force_original_aspect_ratio=increase,crop=${nearW}:${nearH}:(iw-${nearW})/2:(ih-${nearH})*0.58,format=rgba,${staticLoop}[znear]`,
      `[${prevWinLabel}][znear]overlay=x=${buildParallaxDriftExpr(nearDriftX, dir, durStr)}:y=${buildParallaxDriftExpr(nearDriftY, 1, durStr)}:shortest=1[w2]`,
    );
    prevWinLabel = "w2";
  }

  filters.push(
    `[bg][${prevWinLabel}]overlay=x=${art.x}:y=${art.y}:shortest=1[stage]`,
    `[2:v]format=rgba,${staticLoop}[slide]`,
    `[stage][slide]overlay=0:0:shortest=1,fps=${fps},format=yuv420p,settb=1/${timescale}[vout]`,
  );

  return filters.join(";");
}

/**
 * Renders an Explainer visual scene with multi-plane 2.5D depth strictly behind the locked slide overlay.
 * Gracefully falls back to `renderExplainerArtworkClip` when both `midPath` and `nearPath` are absent!
 */
export async function renderExplainerParallaxClip(opts: {
  scenePath: string;
  midPath?: string;
  nearPath?: string;
  overlayPngPath: string;
  outPath: string;
  durationSec: number;
  aspectRatio: VideoAspectRatio;
  canvasBgHex: string;
  sceneIndex: number;
}): Promise<void> {
  const {
    scenePath,
    midPath,
    nearPath,
    overlayPngPath,
    outPath,
    durationSec,
    aspectRatio,
    canvasBgHex,
    sceneIndex,
  } = opts;

  // Seamless fallback if neither foreground depth plane is present
  if (!midPath && !nearPath) {
    await renderExplainerArtworkClip({
      artworkPath: scenePath,
      overlayPngPath,
      outPath,
      durationSec,
      aspectRatio,
      canvasBgHex,
      sceneIndex,
    });
    return;
  }

  const { width, height } = getVideoCanvasSize(aspectRatio);
  const durStr = Math.max(1.0, durationSec).toFixed(3);
  const bgColor = `0x${canvasBgHex.replace(/^#/, "")}`;

  const filterComplex = buildExplainerParallaxFilterComplex({
    aspectRatio,
    durationSec,
    hasMid: Boolean(midPath),
    hasNear: Boolean(nearPath),
    sceneIndex,
  });

  const inputArgs: string[] = [
    "-f", "lavfi", "-i", `color=c=${bgColor}:s=${width}x${height}:r=${VIDEO_FPS}:d=${durStr}`,
    "-i", scenePath,
    "-i", overlayPngPath,
  ];
  if (midPath) {
    inputArgs.push("-i", midPath);
  }
  if (nearPath) {
    inputArgs.push("-i", nearPath);
  }

  await runFfmpeg(
    "explainer-parallax",
    [
      "-y",
      "-threads", "2",
      ...inputArgs,
      "-filter_complex", filterComplex,
      "-map", "[vout]",
      "-t", durStr,
      "-r", String(VIDEO_FPS),
      "-video_track_timescale", String(VIDEO_TIMESCALE),
      "-c:v", "libx264",
      "-preset", "superfast",
      "-crf", "17",
      "-pix_fmt", "yuv420p",
      ...UNIFORM_COLOR_FLAGS,
      "-an",
      outPath,
    ],
    180_000,
  );
}

/**
 * Renders a razor-sharp locked static data/chart/scorecard plate with exact uniform timebase.
 */
async function renderLockedPlateClip(opts: {
  platePngPath: string;
  outPath: string;
  durationSec: number;
}): Promise<void> {
  const { platePngPath, outPath, durationSec } = opts;
  await runFfmpeg(
    "locked-plate",
    [
      "-y",
      "-threads", "2",
      "-i", platePngPath,
      "-vf", `setsar=1,format=yuv420p,${staticLoopFilter(VIDEO_FPS, VIDEO_TIMESCALE)}`,
      "-t", durationSec.toFixed(3),
      "-r", String(VIDEO_FPS),
      "-video_track_timescale", String(VIDEO_TIMESCALE),
      "-c:v", "libx264",
      "-preset", "superfast",
      "-crf", "17",
      "-pix_fmt", "yuv420p",
      ...UNIFORM_COLOR_FLAGS,
      "-an",
      outPath,
    ],
    120_000,
  );
}

/**
 * Renders a Cinematic living-motion Veo clip (0.78x slow-motion = setpts=1.28*PTS ~10.24s,
 * seamless reverse-mirror boomerang xfade tail if spoken duration > 10.2s, ZERO freeze frames,
 * plus translucent upper-left lower-third overlay).
 */
async function renderCinematicVeoClip(opts: {
  rawVeoPath: string;
  lowerThirdPngPath: string;
  outPath: string;
  targetDurationSec: number;
  aspectRatio: VideoAspectRatio;
}): Promise<void> {
  const { rawVeoPath, lowerThirdPngPath, outPath, targetDurationSec, aspectRatio } = opts;
  const { width, height } = getVideoCanvasSize(aspectRatio);
  const rawDur = await probeDurationSec(rawVeoPath);
  const slowDur = rawDur * 1.28; // 0.78x smooth cinema slow-motion (~10.24s for 8s Veo)
  const mirrorFade = 0.6;
  const ltFadeOutStart = Math.max(0.9, targetDurationSec - 0.55).toFixed(3);

  const scaleCrop = `scale=${width}:${height}:force_original_aspect_ratio=increase,crop=${width}:${height},format=yuv420p`;
  const ltChain = `[1:v]format=rgba,${staticLoopFilter(VIDEO_FPS)},fade=t=in:st=0.35:d=0.45:alpha=1,fade=t=out:st=${ltFadeOutStart}:d=0.45:alpha=1[lt]`;

  let videoChain: string;
  if (targetDurationSec <= slowDur - 0.05) {
    videoChain = `[0:v]${scaleCrop},setpts=1.28*(PTS-STARTPTS),fps=${VIDEO_FPS},settb=1/${VIDEO_TIMESCALE},trim=0:${targetDurationSec.toFixed(3)},setpts=PTS-STARTPTS[vid]`;
  } else if (targetDurationSec <= slowDur * 2 - mirrorFade - 0.1) {
    // Reverse ONLY the exact needed tail at native 24fps BEFORE slow-mo (3x lower Cloud Run RAM, zero seam!)
    const needTailSlow = targetDurationSec - slowDur + mirrorFade + 0.35;
    const needTailRaw = Math.min(rawDur, needTailSlow / 1.28);
    const revStartRaw = Math.max(0, rawDur - needTailRaw);
    const offset1 = Math.max(0.5, slowDur - mirrorFade).toFixed(3);
    videoChain = [
      `[0:v]${scaleCrop},split=2[rawfwd][rawrev]`,
      `[rawfwd]setpts=1.28*(PTS-STARTPTS),fps=${VIDEO_FPS},settb=1/${VIDEO_TIMESCALE}[fwd]`,
      `[rawrev]trim=start=${revStartRaw.toFixed(3)},setpts=PTS-STARTPTS,reverse,setpts=1.28*(PTS-STARTPTS),fps=${VIDEO_FPS},settb=1/${VIDEO_TIMESCALE}[rev]`,
      `[fwd][rev]xfade=transition=fade:duration=${mirrorFade}:offset=${offset1},trim=0:${targetDurationSec.toFixed(3)},setpts=PTS-STARTPTS[vid]`,
    ].join(";");
  } else {
    // Extended boomerang (forward -> reverse -> forward) for longer narration segments
    const offset1 = Math.max(0.5, slowDur - mirrorFade).toFixed(3);
    const midDur = slowDur * 2 - mirrorFade;
    const offset2 = Math.max(1.0, midDur - mirrorFade).toFixed(3);
    videoChain = [
      `[0:v]${scaleCrop},split=3[rawfwd1][rawrev][rawfwd2]`,
      `[rawfwd1]setpts=1.28*(PTS-STARTPTS),fps=${VIDEO_FPS},settb=1/${VIDEO_TIMESCALE}[fwd1]`,
      `[rawrev]reverse,setpts=1.28*(PTS-STARTPTS),fps=${VIDEO_FPS},settb=1/${VIDEO_TIMESCALE}[rev]`,
      `[rawfwd2]setpts=1.28*(PTS-STARTPTS),fps=${VIDEO_FPS},settb=1/${VIDEO_TIMESCALE}[fwd2]`,
      `[fwd1][rev]xfade=transition=fade:duration=${mirrorFade}:offset=${offset1}[pair]`,
      `[pair][fwd2]xfade=transition=fade:duration=${mirrorFade}:offset=${offset2},trim=0:${targetDurationSec.toFixed(3)},setpts=PTS-STARTPTS[vid]`,
    ].join(";");
  }

  const filterComplex = [
    videoChain,
    ltChain,
    `[vid][lt]overlay=0:0:shortest=1,setsar=1,fps=${VIDEO_FPS},format=yuv420p,settb=1/${VIDEO_TIMESCALE},setpts=PTS-STARTPTS[vout]`,
  ].join(";");

  await runFfmpeg(
    "cinematic-veo",
    [
      "-y",
      "-threads", "2",
      "-i", rawVeoPath,
      "-i", lowerThirdPngPath,
      "-filter_complex", filterComplex,
      "-map", "[vout]",
      "-t", targetDurationSec.toFixed(3),
      "-r", String(VIDEO_FPS),
      "-video_track_timescale", String(VIDEO_TIMESCALE),
      "-c:v", "libx264",
      "-preset", "superfast",
      "-crf", "17",
      "-pix_fmt", "yuv420p",
      ...UNIFORM_COLOR_FLAGS,
      "-an",
      outPath,
    ],
    180_000,
  );
}

/**
 * Graceful fallback for a single Cinematic scene when Veo fails/filters:
 * Smooth full-frame Ken Burns animation on its Nano Banana keyframe + lower-third overlay.
 */
async function renderCinematicKenBurnsFallbackClip(opts: {
  keyframePath: string;
  lowerThirdPngPath: string;
  outPath: string;
  targetDurationSec: number;
  aspectRatio: VideoAspectRatio;
  segmentIndex: number;
}): Promise<void> {
  const { keyframePath, lowerThirdPngPath, outPath, targetDurationSec, aspectRatio, segmentIndex } = opts;
  const { width, height } = getVideoCanvasSize(aspectRatio);
  const totalFrames = Math.max(VIDEO_FPS, Math.ceil(targetDurationSec * VIDEO_FPS) + 2);
  const { panX, panY } = buildKenBurnsPanExpr(segmentIndex, totalFrames);
  const ltFadeOutStart = Math.max(0.9, targetDurationSec - 0.55).toFixed(3);

  const filterComplex = [
    `[0:v]scale=${width * 2}:${height * 2}:force_original_aspect_ratio=increase,crop=${width * 2}:${height * 2},zoompan=z='1+0.07*(on/${totalFrames})':x='${panX}':y='${panY}':d=${totalFrames}:s=${width}x${height}:fps=${VIDEO_FPS},format=yuv420p[vid]`,
    `[1:v]format=rgba,${staticLoopFilter(VIDEO_FPS)},fade=t=in:st=0.35:d=0.45:alpha=1,fade=t=out:st=${ltFadeOutStart}:d=0.45:alpha=1[lt]`,
    `[vid][lt]overlay=0:0:shortest=1,setsar=1,fps=${VIDEO_FPS},format=yuv420p,settb=1/${VIDEO_TIMESCALE},setpts=PTS-STARTPTS[vout]`,
  ].join(";");

  await runFfmpeg(
    "cinematic-fallback",
    [
      "-y",
      "-threads", "2",
      "-i", keyframePath,
      "-i", lowerThirdPngPath,
      "-filter_complex", filterComplex,
      "-map", "[vout]",
      "-t", targetDurationSec.toFixed(3),
      "-r", String(VIDEO_FPS),
      "-video_track_timescale", String(VIDEO_TIMESCALE),
      "-c:v", "libx264",
      "-preset", "superfast",
      "-crf", "17",
      "-pix_fmt", "yuv420p",
      ...UNIFORM_COLOR_FLAGS,
      "-an",
      outPath,
    ],
    180_000,
  );
}

async function probeVideoDimensions(filePath: string): Promise<{ width: number; height: number }> {
  try {
    const { stdout } = await execFileAsync(
      "ffprobe",
      ["-v", "error", "-select_streams", "v:0", "-show_entries", "stream=width,height", "-of", "csv=s=x:p=0", filePath],
      { timeout: 15_000 },
    );
    const m = stdout.trim().match(/^(\d+)x(\d+)$/);
    if (m) {
      const w = Number(m[1]);
      const h = Number(m[2]);
      if (w >= 64 && h >= 64) return { width: w, height: h };
    }
  } catch {}
  return { width: 1920, height: 1080 };
}

async function runXfadeBatch(opts: {
  clipPaths: string[];
  durations: number[];
  xfadeDurations: number[];
  width: number;
  height: number;
  outPath: string;
  label: string;
}): Promise<number> {
  const { clipPaths, durations, xfadeDurations, width, height, outPath, label } = opts;
  if (clipPaths.length === 1) {
    await fs.copyFile(clipPaths[0], outPath);
    return durations[0];
  }

  const inputArgs: string[] = [];
  const filterParts: string[] = [];
  for (let i = 0; i < clipPaths.length; i++) {
    inputArgs.push("-i", clipPaths[i]);
    // Normalize dimensions, SAR=1:1, fps=30, yuv420p, and timebase (AFTER fps!) so Debian FFmpeg
    // xfade NEVER rejects mismatched SAR (1:1 vs 0:1), timebase, or color ranges across mixed scene types!
    filterParts.push(
      `[${i}:v]scale=${width}:${height}:force_original_aspect_ratio=decrease,pad=${width}:${height}:(ow-iw)/2:(oh-ih)/2,setsar=1,fps=${VIDEO_FPS},format=yuv420p,settb=1/${VIDEO_TIMESCALE},setpts=PTS-STARTPTS[v${i}]`,
    );
  }

  let prevLabel = "v0";
  let cumulative = durations[0];
  for (let i = 1; i < clipPaths.length; i++) {
    const xfadeDur = xfadeDurations[i - 1];
    const offset = Math.max(0.1, Number((cumulative - xfadeDur).toFixed(3)));
    const nextLabel = i === clipPaths.length - 1 ? "vout" : `x${i}`;
    filterParts.push(
      `[${prevLabel}][v${i}]xfade=transition=fade:duration=${xfadeDur.toFixed(3)}:offset=${offset.toFixed(3)}[${nextLabel}]`,
    );
    prevLabel = nextLabel;
    cumulative = offset + durations[i];
  }

  await runFfmpeg(
    label,
    [
      "-y",
      "-threads", "2",
      ...inputArgs,
      "-filter_complex", filterParts.join(";"),
      "-map", "[vout]",
      "-r", String(VIDEO_FPS),
      "-video_track_timescale", String(VIDEO_TIMESCALE),
      "-c:v", "libx264",
      "-preset", "superfast",
      "-crf", "17",
      "-pix_fmt", "yuv420p",
      ...UNIFORM_COLOR_FLAGS,
      "-an",
      outPath,
    ],
    300_000,
  );

  return await probeDurationSec(outPath);
}

/**
 * Stitches uniform-timebase scene clips via bounded-memory chunked `xfade` (<= 4 decoders per pass)
 * with full SAR/timebase/color normalization, plus an automatic lossless concat fallback so
 * long multi-scene videos never hit Cloud Run timeouts, OOM, or Debian FFmpeg xfade mismatches!
 */
export async function stitchVideoClipsWithXfade(
  clipPaths: string[],
  outPath: string,
): Promise<{ durationSec: number; clipDurations: number[]; usedXfade: boolean }> {
  if (clipPaths.length === 0) {
    throw new Error("No scene clips available to stitch.");
  }
  const durations = await Promise.all(clipPaths.map(p => probeDurationSec(p)));
  if (clipPaths.length === 1) {
    await fs.copyFile(clipPaths[0], outPath);
    return { durationSec: durations[0], clipDurations: durations, usedXfade: true };
  }

  const { width, height } = await probeVideoDimensions(clipPaths[0]);
  const seamXfades: number[] = [];
  for (let i = 1; i < durations.length; i++) {
    seamXfades.push(Math.min(XFADE_DURATION_SEC, Math.max(0.15, Math.min(durations[i - 1], durations[i]) * 0.25)));
  }

  const chunkDir = path.dirname(outPath);
  const tempChunks: string[] = [];

  try {
    if (clipPaths.length <= 4) {
      const totalDur = await runXfadeBatch({
        clipPaths,
        durations,
        xfadeDurations: seamXfades,
        width,
        height,
        outPath,
        label: "stitch-xfade",
      });
      return { durationSec: totalDur, clipDurations: durations, usedXfade: true };
    }

    // Balanced chunks of <= 4 clips keep peak simultaneous H.264 decoders & RAM low on 2-vCPU Cloud Run
    const maxPerChunk = 4;
    const chunkPaths: string[] = [];
    const chunkDurations: number[] = [];
    const interChunkXfades: number[] = [];

    for (let start = 0, cIdx = 0; start < clipPaths.length; start += maxPerChunk, cIdx++) {
      const end = Math.min(clipPaths.length, start + maxPerChunk);
      const subPaths = clipPaths.slice(start, end);
      const subDurs = durations.slice(start, end);
      const subXfades = seamXfades.slice(start, Math.max(start, end - 1));
      const chunkOut = path.join(chunkDir, `xfade_chunk_${cIdx}.mp4`);
      tempChunks.push(chunkOut);

      const cDur = await runXfadeBatch({
        clipPaths: subPaths,
        durations: subDurs,
        xfadeDurations: subXfades,
        width,
        height,
        outPath: chunkOut,
        label: `stitch-xfade-chunk-${cIdx}`,
      });
      chunkPaths.push(chunkOut);
      chunkDurations.push(cDur);
      if (end < clipPaths.length) {
        interChunkXfades.push(seamXfades[end - 1]);
      }
    }

    const totalDur = await runXfadeBatch({
      clipPaths: chunkPaths,
      durations: chunkDurations,
      xfadeDurations: interChunkXfades,
      width,
      height,
      outPath,
      label: "stitch-xfade-merge",
    });
    return { durationSec: totalDur, clipDurations: durations, usedXfade: true };
  } catch (xfadeErr: any) {
    console.warn("[video-studio] xfade stitch failed, falling back to lossless concat demuxer:", xfadeErr?.message || xfadeErr);
    const listPath = path.join(chunkDir, "concat_fallback.txt");
    tempChunks.push(listPath);
    const listText = clipPaths
      .map(p => `file '${p.replace(/'/g, "'\\''")}'`)
      .join("\n") + "\n";
    await fs.writeFile(listPath, listText, "utf8");
    await runFfmpeg(
      "stitch-concat-fallback",
      [
        "-y",
        "-f", "concat",
        "-safe", "0",
        "-i", listPath,
        "-c", "copy",
        outPath,
      ],
      120_000,
    );
    return { durationSec: await probeDurationSec(outPath), clipDurations: durations, usedXfade: false };
  } finally {
    await Promise.all(tempChunks.map(p => fs.rm(p, { force: true }).catch(() => {})));
  }
}

/**
 * Broadcast-loud audio mastering:
 * - Voiceover normalized to -15 LUFS (`loudnorm=I=-15:TP=-1.5:LRA=11`)
 * - Subtle warm/cinematic ambient harmonic pad at `volume=0.05` with clean fade-in/fade-out
 * - Mixed with `amix=inputs=2:duration=first:normalize=0` (NEVER default normalize=1!) + `alimiter=limit=0.92`
 * - Encoded to AAC 192k, 48000 Hz stereo!
 */
async function masterBroadcastAudio(opts: {
  segmentWavs: Buffer[];
  mode: VideoProductionMode;
  tmpDir: string;
  outM4aPath: string;
}): Promise<number> {
  const { segmentWavs, mode, tmpDir, outM4aPath } = opts;
  let sampleRate = 24_000;
  let channels = 1;
  const pcmParts: Buffer[] = [];

  for (const wav of segmentWavs) {
    const parsed = extractPcmFromWav(wav);
    sampleRate = parsed.sampleRate;
    channels = parsed.channels;
    pcmParts.push(parsed.pcm);
  }
  // Gentle 0.55s closing breath so final chord resolves smoothly
  pcmParts.push(Buffer.alloc(Math.round(sampleRate * 0.55) * channels * 2, 0));

  const voiceWav = ensureWavBuffer(Buffer.concat(pcmParts), sampleRate, channels);
  const voiceWavPath = path.join(tmpDir, "voiceover_raw.wav");
  await fs.writeFile(voiceWavPath, voiceWav);

  try {
    const voiceDur = await probeDurationSec(voiceWavPath);
    const fadeOutStart = Math.max(1.5, voiceDur - 2.2).toFixed(3);
    const padDur = (voiceDur + 1.0).toFixed(3);

    // Warm editorial harmonic chord (explainer) vs deeper lush ambient drone (cinematic)
    const aevalExpr = mode === "cinematic"
      ? "0.30*sin(2*PI*73.42*t)+0.24*sin(2*PI*110.00*t)+0.20*sin(2*PI*146.83*t)+0.16*sin(2*PI*220.00*t)*(0.85+0.15*sin(2*PI*0.12*t))|0.30*sin(2*PI*73.65*t)+0.24*sin(2*PI*110.22*t)+0.20*sin(2*PI*147.10*t)+0.16*sin(2*PI*219.65*t)*(0.85+0.15*cos(2*PI*0.10*t))"
      : "0.28*sin(2*PI*130.81*t)+0.24*sin(2*PI*196.00*t)+0.20*sin(2*PI*261.63*t)+0.14*sin(2*PI*329.63*t)*(0.90+0.10*sin(2*PI*0.15*t))|0.28*sin(2*PI*131.05*t)+0.24*sin(2*PI*196.30*t)+0.20*sin(2*PI*261.25*t)+0.14*sin(2*PI*330.10*t)*(0.90+0.10*cos(2*PI*0.13*t))";

    const filterComplex = [
      `[0:a]aresample=48000,aformat=channel_layouts=stereo,loudnorm=I=-15:TP=-1.5:LRA=11[vo]`,
      `[1:a]lowpass=f=420,volume=0.05,afade=t=in:st=0:d=1.4,afade=t=out:st=${fadeOutStart}:d=2.0[bed]`,
      `[vo][bed]amix=inputs=2:duration=first:normalize=0,alimiter=limit=0.92[aout]`,
    ].join(";");

    await runFfmpeg(
      "master-audio",
      [
        "-y",
        "-threads", "2",
        "-i", voiceWavPath,
        "-f", "lavfi", "-i", `aevalsrc=${aevalExpr}:s=48000:d=${padDur}`,
        "-filter_complex", filterComplex,
        "-map", "[aout]",
        "-c:a", "aac",
        "-b:a", "192k",
        "-ar", "48000",
        "-ac", "2",
        outM4aPath,
      ],
      180_000,
    );
  } finally {
    // Cloud Run /tmp is RAM-backed tmpfs; reclaim uncompressed WAV immediately after AAC encode.
    await fs.unlink(voiceWavPath).catch(() => {});
  }

  return await probeDurationSec(outM4aPath);
}

/**
 * Optionally composites frosted-glass burned-in caption pills onto the stitched video in bounded
 * batches (keeping ffmpeg command length and RAM crisp on Cloud Run).
 */
async function compositeBurnedCaptionPills(opts: {
  inVideoPath: string;
  outVideoPath: string;
  cues: SubtitleCue[];
  aspectRatio: VideoAspectRatio;
  palette: VideoPalette;
  tmpDir: string;
}): Promise<void> {
  const { inVideoPath, outVideoPath, cues, aspectRatio, palette, tmpDir } = opts;
  if (cues.length === 0) {
    await fs.copyFile(inVideoPath, outVideoPath);
    return;
  }
  const { width, height } = getVideoCanvasSize(aspectRatio);

  // Rasterize each cue pill SVG -> transparent PNG in parallel batches
  const pngPaths: Array<{ path: string; cue: SubtitleCue }> = [];
  const batchSize = 8;
  for (let start = 0; start < cues.length; start += batchSize) {
    const slice = cues.slice(start, start + batchSize);
    const rendered = await Promise.all(
      slice.map(async (cue, offset) => {
        const idx = start + offset;
        const pPath = path.join(tmpDir, `cap_${idx}.png`);
        const svg = renderCaptionPillSvg({
          text: cue.text,
          speaker: cue.speaker,
          aspectRatio,
          palette,
        });
        await rasterizeExactSvgToPng(svg, width, height, pPath);
        return { path: pPath, cue };
      }),
    );
    pngPaths.push(...rendered);
  }

  // Apply overlay passes in groups of 14 cues per ffmpeg pass
  const groupSize = 14;
  let currentIn = inVideoPath;
  for (let g = 0; g < pngPaths.length; g += groupSize) {
    const group = pngPaths.slice(g, g + groupSize);
    const isFinalPass = g + groupSize >= pngPaths.length;
    const passOut = isFinalPass ? outVideoPath : path.join(tmpDir, `burned_pass_${g}.mp4`);

    const inputArgs = ["-i", currentIn];
    const filters: string[] = [];
    let prev = "0:v";

    group.forEach((entry, idx) => {
      inputArgs.push("-i", entry.path);
      const inputIdx = idx + 1;
      const next = idx === group.length - 1 ? "vout" : `c${idx}`;
      const st = Math.max(0, entry.cue.start).toFixed(3);
      const et = Math.max(entry.cue.start + 0.1, entry.cue.end).toFixed(3);
      filters.push(`[${prev}][${inputIdx}:v]overlay=0:0:enable='between(t,${st},${et})'[${next}]`);
      prev = next;
    });

    await runFfmpeg(
      `burn-captions-${g}`,
      [
        "-y",
        "-threads", "2",
        ...inputArgs,
        "-filter_complex", filters.join(";"),
        "-map", "[vout]",
        "-r", String(VIDEO_FPS),
        "-video_track_timescale", String(VIDEO_TIMESCALE),
        "-c:v", "libx264",
        "-preset", "superfast",
        "-crf", "17",
        "-pix_fmt", "yuv420p",
        ...UNIFORM_COLOR_FLAGS,
        "-an",
        passOut,
      ],
      240_000,
    );

    const previousIn = currentIn;
    currentIn = passOut;
    // Immediately reclaim prior burned pass MP4 and consumed caption PNGs from tmpfs RAM.
    const cleanupPaths: string[] = group.map(entry => entry.path);
    if (previousIn !== inVideoPath) {
      cleanupPaths.push(previousIn);
    }
    await Promise.all(cleanupPaths.map(p => fs.unlink(p).catch(() => {})));
  }
}

/**
 * Final broadcast MP4 encode (+faststart for instant iOS AVPlayer streaming, libx264 crf 23
 * capped at 4500k VBV to stay comfortably under Cloud Run's 32 MiB HTTP/1.1 response limit,
 * broadcast AAC 192k stereo, and ALWAYS embedded native mov_text soft closed-caption track!).
 */
async function muxFinalMp4(opts: {
  videoPath: string;
  audioPath: string;
  srtPath?: string;
  outMp4Path: string;
}): Promise<void> {
  const { videoPath, audioPath, srtPath, outMp4Path } = opts;
  const args: string[] = [
    "-y",
    "-threads", "2",
    "-i", videoPath,
    "-i", audioPath,
  ];
  if (srtPath) {
    args.push("-i", srtPath);
  }
  args.push(
    "-map", "0:v:0",
    "-map", "1:a:0",
  );
  if (srtPath) {
    args.push(
      "-map", "2:s:0",
      "-c:s", "mov_text",
      "-metadata:s:s:0", "language=eng",
      "-metadata:s:s:0", "title=English",
    );
  }
  args.push(
    "-c:v", "libx264",
    "-preset", "veryfast",
    "-crf", "23",
    "-maxrate", "4500k",
    "-bufsize", "9000k",
    "-pix_fmt", "yuv420p",
    ...UNIFORM_COLOR_FLAGS,
    "-c:a", "copy",
    "-movflags", "+faststart",
    outMp4Path,
  );
  await runFfmpeg("mux-final-mp4", args, 300_000);
}

async function extractPosterThumbnail(
  openingClipPath: string,
  outJpgPath: string,
  aspectRatio: VideoAspectRatio,
): Promise<Buffer> {
  const thumbWidth = aspectRatio === "portrait" ? 720 : 1280;
  await execFileAsync(
    "ffmpeg",
    [
      "-y",
      "-ss", "0.8",
      "-i", openingClipPath,
      "-frames:v", "1",
      "-vf", `scale=${thumbWidth}:-2`,
      "-q:v", "3",
      outJpgPath,
    ],
    { timeout: 30_000 },
  );
  return await fs.readFile(outJpgPath);
}

// ---- 9. Multi-Variant History, Action Item Mirroring & Pipeline ------------

export function synthesizeLegacyVideoVariant(report: WhitePaperReport): VideoVariant | null {
  if (!report.videoAssetId) return null;
  const legacyStyle = normalizeReportStyle(report.videoStyle || report.style);
  const legacyTheme = resolveVisualTheme(report.videoThemeId, legacyStyle);
  const legacyMode = normalizeVideoProductionMode(report.videoMode);
  return {
    id: "legacy-main",
    assetId: report.videoAssetId,
    ...(report.videoThumbnailAssetId ? { thumbnailAssetId: report.videoThumbnailAssetId } : {}),
    ...(report.videoVttAssetId ? { vttAssetId: report.videoVttAssetId } : {}),
    mode: legacyMode,
    aspectRatio: normalizeVideoAspectRatio(report.videoAspectRatio),
    narrationFormat: normalizeVideoNarrationFormat(report.videoNarrationFormat, legacyMode),
    burnCaptions: Boolean(report.videoBurnCaptions),
    style: legacyStyle,
    visualThemeId: normalizeVisualThemeId(report.videoThemeId) || report.videoThemeId || legacyTheme.id,
    visualThemeName: legacyTheme.name,
    title: report.videoTitle || report.title || report.query || "Video Brief",
    ...(report.videoDurationSeconds !== undefined ? { durationSeconds: report.videoDurationSeconds } : {}),
    ...(report.videoByteSize !== undefined ? { byteSize: report.videoByteSize } : {}),
    ...(report.videoChapters && report.videoChapters.length > 0 ? { chapters: report.videoChapters } : {}),
    ...(report.videoDriveUrl ? { driveUrl: report.videoDriveUrl } : {}),
    createdAt: report.exportedVideoAt || report.updatedAt || report.createdAt || new Date().toISOString(),
  };
}

function ensureLegacyVideoVariantSeeded(report: WhitePaperReport): VideoVariant[] {
  if (report.videoVariants && report.videoVariants.length > 0) {
    return [...report.videoVariants];
  }
  const legacy = synthesizeLegacyVideoVariant(report);
  return legacy ? [legacy] : [];
}

export function appendVideoVariant(
  report: WhitePaperReport,
  newVariant: VideoVariant,
  maxVariants = MAX_VIDEO_VARIANTS,
): { nextVariants: VideoVariant[]; droppedVariants: VideoVariant[] } {
  const existing: VideoVariant[] = [...(report.videoVariants || [])];

  if (
    existing.length === 0
    && report.videoAssetId
    && report.videoAssetId !== newVariant.assetId
  ) {
    const legacy = synthesizeLegacyVideoVariant(report);
    if (legacy) existing.push(legacy);
  }

  const deduped = existing.filter(v => v.id !== newVariant.id && v.assetId !== newVariant.assetId);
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

function findMatchingVideoVariant(
  report: WhitePaperReport,
  criteria: {
    mode: VideoProductionMode;
    aspectRatio: VideoAspectRatio;
    narrationFormat: VideoNarrationFormat;
    burnCaptions: boolean;
    visualThemeId: string;
  },
): VideoVariant | null {
  const targetTheme = normalizeVisualThemeId(criteria.visualThemeId) || criteria.visualThemeId;
  const variants = ensureLegacyVideoVariantSeeded(report);
  for (let i = variants.length - 1; i >= 0; i--) {
    const v = variants[i];
    const vTheme = normalizeVisualThemeId(v.visualThemeId) || v.visualThemeId;
    if (
      v.mode === criteria.mode
      && v.aspectRatio === criteria.aspectRatio
      && v.narrationFormat === criteria.narrationFormat
      && Boolean(v.burnCaptions) === criteria.burnCaptions
      && vTheme === targetTheme
    ) {
      return v;
    }
  }
  return null;
}

async function mirrorVideoStateToActionItem(
  store: DataStore,
  userId: string,
  actionItemId: string,
  patch: Partial<ActionItemRecord>,
): Promise<ActionItemRecord | null> {
  if (!actionItemId) return null;
  const linked = await store.getActionItem(userId, actionItemId).catch(() => null);
  if (!linked || linked.status === "dismissed" || linked.status === "undone") {
    return null;
  }
  const updated = await store.updateActionItem(userId, actionItemId, patch).catch(() => null);
  if (updated) {
    emitUserSyncEvent(userId, { type: "action_upsert", item: updated });
  }
  return updated;
}

function formatVideoStageLabels(
  mode: VideoProductionMode,
  aspectRatio: VideoAspectRatio,
): { modeLabel: string; aspectLabel: string } {
  return {
    modeLabel: mode === "cinematic" ? "Cinematic Veo" : mode === "parallax" ? "2.5D Parallax" : "Explainer",
    aspectLabel: aspectRatio === "portrait" ? "9:16 portrait" : "16:9 widescreen",
  };
}

export interface CinematicKeyframeAsset {
  data: Buffer;
  mimeType: string;
  filePath: string;
}

export type CinematicMotionRenderTier = "veo" | "ken_burns" | "emergency_plate";

/**
 * Generates Nano Banana 3 starting keyframes for Cinematic veo_motion segments in parallel,
 * catching per-segment failures cleanly (matching Explainer/Parallax semantics) so surviving
 * segments proceed and failed segments fall back to the themed data plate without aborting.
 */
export async function generateCinematicKeyframes(opts: {
  ai: GoogleGenAI;
  veoSegments: VideoCinematicSegment[];
  aspectRatio: VideoAspectRatio;
  palette: VideoPalette;
  tmpDir: string;
  videoQaEntries: VisualQaSummary[];
  generateImage?: (args: {
    ai: GoogleGenAI;
    prompt: string;
    title: string;
    aspectRatio: "4:3" | "16:9" | "9:16" | "3:4";
    palette?: VideoPalette;
    isKeyframe?: boolean;
  }) => Promise<{ data: Buffer; mimeType: string; model?: string; qa: VisualQaSummary }>;
  warn?: (message: string) => void;
}): Promise<Map<string, CinematicKeyframeAsset>> {
  const {
    ai,
    veoSegments,
    aspectRatio,
    palette,
    tmpDir,
    videoQaEntries,
    generateImage = generateCriticizedVideoArtworkImage,
    warn = (msg: string) => console.warn(msg),
  } = opts;
  const keyframeAspect: "16:9" | "9:16" = aspectRatio === "portrait" ? "9:16" : "16:9";
  const keyframeBySegId = new Map<string, CinematicKeyframeAsset>();

  await Promise.all(
    veoSegments.map(async seg => {
      let filePath: string | undefined;
      try {
        const img = await generateImage({
          ai,
          prompt: seg.keyframePrompt || seg.headline,
          title: seg.headline || seg.id,
          aspectRatio: keyframeAspect,
          palette,
          isKeyframe: true,
        });
        const ext = img.mimeType.includes("jpeg") || img.mimeType.includes("jpg") ? "jpg" : "png";
        filePath = path.join(tmpDir, `${seg.id}_keyframe.${ext}`);
        await fs.writeFile(filePath, img.data);
        videoQaEntries.push(img.qa);
        keyframeBySegId.set(seg.id, { data: img.data, mimeType: img.mimeType, filePath });
      } catch (kfErr: any) {
        if (filePath) {
          await fs.unlink(filePath).catch(() => {});
        }
        warn(
          `[video-studio] Cinematic keyframe generation failed on ${seg.id}, falling back to emergency_plate: ${String(kfErr?.message || kfErr).slice(0, 150)}`,
        );
      }
    }),
  );

  return keyframeBySegId;
}

/**
 * Materializes a single Cinematic veo_motion segment with cascading fault recovery:
 *   1. renderCinematicVeoClip (healthy Veo/Omni MP4 + translucent lower-third)
 *   2. renderCinematicKenBurnsFallbackClip (Nano Banana keyframe + lower-third)
 *   3. renderLockedPlateClip (emergency themed data plate)
 * Unlinks rawVeoPath, lower-third PNG, keyframe image, and emergency plate PNG in finally
 * blocks so RAM-backed tmpfs files are reclaimed immediately even on failed tiers.
 */
export async function materializeCinematicVeoMotionSegment(opts: {
  segment: VideoCinematicSegment;
  segmentIndex: number;
  totalSegments: number;
  aspectRatio: VideoAspectRatio;
  palette: VideoPalette;
  style: ReportStyle;
  footerSourceLine?: string;
  tmpDir: string;
  outPath: string;
  targetDurationSec: number;
  rawVeoPath?: string;
  keyframePath?: string;
  lowerThirdPngPath?: string;
  rasterizeSvg?: (svgContent: string, width: number, height: number, outPath: string) => Promise<void>;
  warn?: (message: string) => void;
}): Promise<{ tier: CinematicMotionRenderTier }> {
  const {
    segment,
    segmentIndex,
    totalSegments,
    aspectRatio,
    palette,
    style,
    footerSourceLine,
    tmpDir,
    outPath,
    targetDurationSec,
    rawVeoPath,
    keyframePath,
    rasterizeSvg = rasterizeExactSvgToPng,
    warn = (msg: string) => console.warn(msg),
  } = opts;
  const { width, height } = getVideoCanvasSize(aspectRatio);
  let ltPngPath = opts.lowerThirdPngPath;
  let emergencyPlatePath: string | undefined;

  try {
    let hasLowerThird = Boolean(ltPngPath);
    if ((rawVeoPath || keyframePath) && !ltPngPath) {
      const ltSvg = renderCinematicLowerThirdSvg({
        kicker: segment.kicker,
        headline: segment.headline,
        badge: segment.lowerThirdBadge,
        aspectRatio,
        palette,
      });
      ltPngPath = path.join(tmpDir, `${segment.id}_lt.png`);
      try {
        await rasterizeSvg(ltSvg, width, height, ltPngPath);
        hasLowerThird = true;
      } catch (ltErr: any) {
        warn(
          `[video-studio] Cinematic lower-third rasterization failed on ${segment.id}, falling back to emergency_plate: ${String(ltErr?.message || ltErr).slice(0, 180)}`,
        );
      }
    }

    if (rawVeoPath && hasLowerThird) {
      try {
        await renderCinematicVeoClip({
          rawVeoPath,
          lowerThirdPngPath: ltPngPath!,
          outPath,
          targetDurationSec,
          aspectRatio,
        });
        return { tier: "veo" };
      } catch (veoErr: any) {
        await fs.unlink(outPath).catch(() => {});
        const nextTier = keyframePath ? "ken_burns" : "emergency_plate";
        warn(
          `[video-studio] Cinematic Veo render failed on ${segment.id}, falling back to ${nextTier}: ${String(veoErr?.message || veoErr).slice(0, 180)}`,
        );
      } finally {
        await fs.unlink(rawVeoPath).catch(() => {});
      }
    }

    if (keyframePath && hasLowerThird) {
      try {
        await renderCinematicKenBurnsFallbackClip({
          keyframePath,
          lowerThirdPngPath: ltPngPath!,
          outPath,
          targetDurationSec,
          aspectRatio,
          segmentIndex,
        });
        return { tier: "ken_burns" };
      } catch (kbErr: any) {
        await fs.unlink(outPath).catch(() => {});
        warn(
          `[video-studio] Cinematic Ken Burns fallback failed on ${segment.id}, falling back to emergency_plate: ${String(kbErr?.message || kbErr).slice(0, 180)}`,
        );
      } finally {
        await fs.unlink(keyframePath).catch(() => {});
      }
    }

    // Extreme safety net: render a themed plate if even keyframe was missing or prior tiers failed
    if (!rawVeoPath && !keyframePath) {
      warn(
        `[video-studio] Cinematic segment ${segment.id} has no Veo clip or keyframe, falling back to emergency_plate.`,
      );
    }
    const emergencySvg = renderCinematicDataPlateSvg({
      segment: { ...segment, kpis: [{ value: segment.kicker, label: segment.headline }] },
      totalSegments,
      aspectRatio,
      palette,
      style,
      footerSourceLine,
    });
    emergencyPlatePath = path.join(tmpDir, `${segment.id}_fallback.png`);
    await rasterizeSvg(emergencySvg, width, height, emergencyPlatePath);
    await renderLockedPlateClip({
      platePngPath: emergencyPlatePath,
      outPath,
      durationSec: targetDurationSec,
    });
    return { tier: "emergency_plate" };
  } finally {
    await Promise.all(
      [rawVeoPath, ltPngPath, keyframePath, emergencyPlatePath]
        .filter((p): p is string => Boolean(p))
        .map(p => fs.unlink(p).catch(() => {})),
    );
  }
}

async function runVideoPipeline(opts: {
  store: DataStore;
  userId: string;
  report: WhitePaperReport;
  mode: VideoProductionMode;
  aspectRatio: VideoAspectRatio;
  narrationFormat: VideoNarrationFormat;
  burnCaptions: boolean;
  style: ReportStyle;
  visualThemeId: string;
  paletteVisualThemeId?: string;
  voiceName: string;
  cohostVoiceName: string;
  brandKit?: BrandKit;
  googleAccessToken?: string;
  instructions?: string;
  freshResearchQuery?: string;
  replaceVariantId?: string;
  jobKey: string;
  runId: string;
}): Promise<void> {
  const {
    store,
    userId,
    mode,
    aspectRatio,
    narrationFormat,
    burnCaptions,
    style,
    visualThemeId,
    paletteVisualThemeId,
    voiceName,
    cohostVoiceName,
    brandKit,
    googleAccessToken,
    instructions,
    freshResearchQuery,
    replaceVariantId,
    jobKey,
    runId,
  } = opts;

  let current = { ...opts.report };
  const theme = resolveVisualTheme(visualThemeId, style);
  const palette = resolveVideoPalette(style, brandKit, paletteVisualThemeId);
  const { modeLabel, aspectLabel } = formatVideoStageLabels(mode, aspectRatio);
  const { width, height } = getVideoCanvasSize(aspectRatio);

  const variantId = `vid_${crypto.randomUUID().replace(/-/g, "").slice(0, 10)}`;
  const assetId = `video-${variantId}`;
  const thumbnailAssetId = `video-thumb-${variantId}`;
  const candidateVttAssetId = `video-vtt-${variantId}`;

  const reg = registerStudioJob({
    kind: "video",
    userId,
    reportId: current.id,
    actionItemId: current.actionItemId || undefined,
    label: `${modeLabel} ${theme.shortName} video (${aspectLabel})`,
  });

  const isSuperseded = () => {
    const active = activeVideoJobs.get(jobKey);
    return Boolean(active && active.runId !== runId);
  };

  const checkpoint = async (
    status: WhitePaperVideoStatus,
    stage: string,
    progress: number,
    extra: Partial<WhitePaperReport> = {},
  ): Promise<boolean> => {
    if (isSuperseded()) return false;
    reg.touch();
    const saved = await store.updateWhitePaperReport(userId, current.id, latest => ({
      ...latest,
      ...extra,
      videoStatus: status,
      videoStage: stage,
      videoProgress: progress,
      videoMode: mode,
      videoAspectRatio: aspectRatio,
      videoNarrationFormat: narrationFormat,
      videoBurnCaptions: burnCaptions,
      videoStyle: style,
      updatedAt: new Date().toISOString(),
    }));
    if (!saved) return false;
    current = saved;
    emitUserSyncEvent(userId, { type: "report_update", report: current });

    await mirrorVideoStateToActionItem(store, userId, current.actionItemId, {
      videoStatus: status,
      videoProgress: progress,
      videoMode: mode,
      ...(extra.videoDurationSeconds !== undefined ? { videoDurationSeconds: extra.videoDurationSeconds } : {}),
      ...(extra.videoDriveUrl !== undefined ? { videoDriveUrl: extra.videoDriveUrl } : {}),
      ...(extra.videoVariants !== undefined ? { videoVariantCount: extra.videoVariants.length } : {}),
    });
    return true;
  };

  let tmpDirToClean: string | undefined;

  try {
    const tmpDir = await fs.mkdtemp(path.join(os.tmpdir(), `meeker-video-${variantId}-`));
    tmpDirToClean = tmpDir;
    const ai = createGenAIClient();
    const dateCtx = getCurrentDateContext();

    // Stage 0: Standalone Google-Search-grounded synthesis when starting without an existing paper
    if (!usesOnlyProjectSources(current) && freshResearchQuery && (current.markdown || "").trim().length < 180) {
      if (!(await checkpoint("researching", "Researching verified facts & figures via Google Search...", 12))) {
        return;
      }
      const searchPrompt = [
        buildResearchPrompt(freshResearchQuery, "deep"),
        "IMPORTANT: Prioritize exact quantitative benchmarks, comparisons, dates, and authoritative sources suitable for an executive narrated video.",
      ].join("\n\n");
      const response = await askAgent(groundedSearcher, searchPrompt, { userId });
      const rawSources = extractUniqueGroundingSources(response.grounding);
      let resolvedSources = await resolveGroundingSources(rawSources, 16);
      if (isDecisionsApiEnabled() && resolvedSources.length >= 2) {
        const graded = await gradeResearchSourcesWithDecisions(
          freshResearchQuery,
          resolvedSources,
          { currentYear: dateCtx.currentYear, minKeep: 5 },
        ).catch(() => null);
        if (graded && graded.filtered.length > 0) {
          emitDecisionTelemetry(
            "video_source_grading",
            `Graded ${graded.ranked.length} sources for Video Studio (kept ${graded.filtered.length}, dropped ${graded.droppedCount}) in ${graded.latencyMs}ms`,
            {
              evaluated: graded.ranked.length,
              kept: graded.filtered.length,
              dropped: graded.droppedCount,
              latencyMs: graded.latencyMs,
            },
            userId,
          );
          resolvedSources = graded.filtered;
        }
      }

      const { condensed, inDepth } = splitTiers(response.text || "");
      const workingMarkdown = inDepth || condensed || response.text || freshResearchQuery;
      const workingAbstract = condensed || workingMarkdown.slice(0, 480);
      const wc = Math.max(1, workingMarkdown.trim().split(/\s+/).filter(Boolean).length);

      const savedGrounding = await store.updateWhitePaperReport(userId, current.id, latestForGrounding => ({
        ...latestForGrounding,
        abstract: workingAbstract,
        markdown: workingMarkdown,
        sources: resolvedSources,
        wordCount: wc,
        estimatedReadMinutes: Math.max(1, Math.ceil(wc / 220)),
        updatedAt: new Date().toISOString(),
      }));
      if (savedGrounding) current = savedGrounding;
      emitUserSyncEvent(userId, { type: "report_update", report: current });

      if (current.actionItemId) {
        const latestAction = await store.getActionItem(userId, current.actionItemId).catch(() => null);
        if (latestAction && (latestAction.status === "dismissed" || latestAction.status === "undone")) {
          return;
        }
        await mirrorVideoStateToActionItem(store, userId, current.actionItemId, {
          status: "completed",
          condensedAnswer: workingAbstract,
          detailedAnswer: workingMarkdown,
          sources: resolvedSources,
        });
      }
    }

    // Stage 1: Storyboard & Script Generation
    if (!(await checkpoint(
      "scripting",
      `Scripting ${modeLabel} ${theme.shortName} storyboard (${aspectLabel})...`,
      22,
    ))) {
      return;
    }

    let videoTitle = current.title || current.query || "Meeker Video Brief";
    let sceneCount = 0;
    const clipPaths: string[] = [];
    const segmentWavs: Buffer[] = [];
    const globalCues: SubtitleCue[] = [];

    const usesExplainerStoryboard = mode === "explainer" || mode === "parallax";
    const explainerStoryboard = usesExplainerStoryboard
      ? await scriptExplainerStoryboard(ai, {
          report: current,
          aspectRatio,
          narrationFormat,
          palette,
          brandKit,
          instructions,
        })
      : null;
    const cinematicStoryboard = mode === "cinematic"
      ? await scriptCinematicStoryboard(ai, {
          report: current,
          aspectRatio,
          narrationFormat,
          palette,
          brandKit,
          instructions,
        })
      : null;
    if (isSuperseded()) return;

    if (explainerStoryboard) {
      videoTitle = explainerStoryboard.title;
      sceneCount = explainerStoryboard.scenes.length;
    } else if (cinematicStoryboard) {
      videoTitle = cinematicStoryboard.title;
      sceneCount = cinematicStoryboard.segments.length;
    }

    const renderStats = STUDIO_RENDER_SEMAPHORE.stats();
    if (renderStats.active >= renderStats.maxConcurrent) {
      if (!(await checkpoint("rendering", "Waiting for render slot...", 26))) {
        return;
      }
    }

    const renderResult = await STUDIO_RENDER_SEMAPHORE.withPermit(async () => {
      reg.touch();
      if (isSuperseded()) return null;
      const videoQaEntries: VisualQaSummary[] = [];

      if (explainerStoryboard) {
        const storyboard = explainerStoryboard;
        const isParallaxMode = mode === "parallax";

        interface SceneParallaxPlanePaths {
          scenePath: string;
          midPath?: string;
          nearPath?: string;
          isCover: boolean;
        }

        const artworkFiles: Array<string | null> = new Array(storyboard.scenes.length).fill(null);
        const parallaxPlanes: Array<SceneParallaxPlanePaths | null> = new Array(storyboard.scenes.length).fill(null);

        if (isParallaxMode) {
          // Stage 2 (Parallax Mode): Multi-plane 2.5D depth generation for Cover + up to 4 artwork scenes
          const parallaxSceneIndices: number[] = [];
          const fallbackArtworkIndices: number[] = [];
          let nonCoverParallaxCount = 0;

          storyboard.scenes.forEach((scene, idx) => {
            if (idx === 0) {
              parallaxSceneIndices.push(idx);
            } else if (scene.hasArtworkWindow && scene.imagePrompt) {
              if (nonCoverParallaxCount < 4) {
                parallaxSceneIndices.push(idx);
                nonCoverParallaxCount++;
              } else {
                fallbackArtworkIndices.push(idx);
              }
            }
          });

          if (!(await checkpoint(
            "illustrating",
            `Building ${parallaxSceneIndices.length} multi-plane 2.5D ${theme.shortName} depth scenes...`,
            36,
            current.videoAssetId ? {} : { videoTitle },
          ))) {
            return null;
          }

          // Bounded parallel batches of 2 scenes (up to 6 images/batch) with heartbeat touches
          for (let start = 0; start < parallaxSceneIndices.length; start += 2) {
            if (isSuperseded()) return null;
            const batchIndices = parallaxSceneIndices.slice(start, start + 2);
            await Promise.all(
              batchIndices.map(async idx => {
                const scene = storyboard.scenes[idx];
                const isCover = idx === 0;
                const promptSeed = scene.imagePrompt
                  || `Editorial hero artwork depicting ${scene.headline} for ${storyboard.title}`;
                try {
                  const planes = await generateParallaxScenePlanes({
                    ai,
                    visualPrompt: promptSeed,
                    artDirection: palette.artDirection,
                    aspectRatio,
                    palette,
                    isCover,
                    sceneLabel: scene.id,
                  });
                  const sceneExt = planes.sceneMimeType.includes("jpeg") || planes.sceneMimeType.includes("jpg") ? "jpg" : "png";
                  const scenePath = path.join(tmpDir, `${scene.id}_z_scene.${sceneExt}`);
                  await fs.writeFile(scenePath, planes.sceneData);

                  let midPath: string | undefined;
                  if (planes.midData) {
                    midPath = path.join(tmpDir, `${scene.id}_z_mid.png`);
                    await fs.writeFile(midPath, planes.midData);
                  }
                  let nearPath: string | undefined;
                  if (planes.nearData) {
                    nearPath = path.join(tmpDir, `${scene.id}_z_near.png`);
                    await fs.writeFile(nearPath, planes.nearData);
                  }
                  parallaxPlanes[idx] = { scenePath, midPath, nearPath, isCover };
                  artworkFiles[idx] = scenePath;
                } catch (planeErr: any) {
                  console.warn(
                    `[video-studio] Parallax plane generation failed on ${scene.id}, falling back cleanly:`,
                    String(planeErr?.message || planeErr).slice(0, 150),
                  );
                }
              }),
            );
            reg.touch();
          }

          // Any extra visual scene beyond the 4-scene parallax cap gets single-plane artwork cleanly
          if (fallbackArtworkIndices.length > 0) {
            const artworkAspect: "4:3" | "16:9" = aspectRatio === "portrait" ? "16:9" : "4:3";
            await Promise.all(
              fallbackArtworkIndices.map(async idx => {
                const scene = storyboard.scenes[idx];
                if (!scene.imagePrompt) return;
                try {
                  const img = await generateCriticizedVideoArtworkImage({
                    ai,
                    prompt: scene.imagePrompt,
                    title: scene.headline || scene.id,
                    aspectRatio: artworkAspect,
                    palette,
                  });
                  videoQaEntries.push(img.qa);
                  const ext = img.mimeType.includes("jpeg") || img.mimeType.includes("jpg") ? "jpg" : "png";
                  const filePath = path.join(tmpDir, `${scene.id}_art.${ext}`);
                  await fs.writeFile(filePath, img.data);
                  artworkFiles[idx] = filePath;
                } catch (artErr: any) {
                  console.warn(
                    `[video-studio] Fallback artwork generation failed on ${scene.id}:`,
                    String(artErr?.message || artErr).slice(0, 140),
                  );
                }
              }),
            );
          }
        } else {
          // Stage 2 (Explainer Mode): Parallel Nano Banana 3 artwork generation (aspect matched to window!)
          if (!(await checkpoint(
            "illustrating",
            `Illustrating ${storyboard.scenes.filter(s => s.hasArtworkWindow).length} custom ${theme.shortName} scenes...`,
            38,
            current.videoAssetId ? {} : { videoTitle },
          ))) {
            return null;
          }

          const artworkAspect: "4:3" | "16:9" = aspectRatio === "portrait" ? "16:9" : "4:3";
          const artworkBatchSize = 3;
          for (let start = 0; start < storyboard.scenes.length; start += artworkBatchSize) {
            if (isSuperseded()) return null;
            const batch = storyboard.scenes.slice(start, start + artworkBatchSize);
            const generatedBatch = await Promise.all(
              batch.map(async scene => {
                if (!scene.hasArtworkWindow || !scene.imagePrompt) return null;
                try {
                  const img = await generateCriticizedVideoArtworkImage({
                    ai,
                    prompt: scene.imagePrompt,
                    title: scene.headline || scene.id,
                    aspectRatio: artworkAspect,
                    palette,
                  });
                  videoQaEntries.push(img.qa);
                  const ext = img.mimeType.includes("jpeg") || img.mimeType.includes("jpg") ? "jpg" : "png";
                  const filePath = path.join(tmpDir, `${scene.id}_art.${ext}`);
                  await fs.writeFile(filePath, img.data);
                  return filePath;
                } catch (artErr: any) {
                  console.warn(`[video-studio] Artwork generation failed on ${scene.id}, falling back to locked text plate:`, String(artErr?.message || artErr).slice(0, 150));
                  return null;
                }
              }),
            );
            generatedBatch.forEach((f, offset) => {
              artworkFiles[start + offset] = f;
            });
            reg.touch();
          }
        }
        if (isSuperseded()) return null;

        // Stage 3: Gemini 3.8 Flash TTS Narration Synthesis (Two-Host or Narrator)
        const voiceLabel = narrationFormat === "two_host" ? `${voiceName} & ${cohostVoiceName}` : voiceName;
        if (!(await checkpoint(
          "narrating",
          `Recording ${sceneCount} narrated scenes (${voiceLabel})...`,
          58,
        ))) {
          return null;
        }

        const audioSegments: SynthesizedSegmentAudio[] = [];
        for (let start = 0; start < storyboard.scenes.length; start += 3) {
          const batch = storyboard.scenes.slice(start, start + 3);
          const batchRes = await Promise.all(
            batch.map(scene =>
              synthesizeSegmentAudio({
                turns: scene.turns,
                hostVoice: voiceName,
                cohostVoice: cohostVoiceName,
                narrationFormat,
              }),
            ),
          );
          audioSegments.push(...batchRes);
          reg.touch();
        }
        if (isSuperseded()) return null;

        // Build exact zero-drift global subtitle timeline
        let audioTimelineCursor = 0;
        audioSegments.forEach(seg => {
          segmentWavs.push(seg.wav);
          for (const cue of seg.relativeCues) {
            globalCues.push({
              start: Number((audioTimelineCursor + cue.start).toFixed(3)),
              end: Number((audioTimelineCursor + cue.end).toFixed(3)),
              text: cue.text,
              speaker: cue.speaker,
            });
          }
          audioTimelineCursor += seg.durationSec;
        });

        // Stage 4: Rasterize locked-margin SVG plates + render multi-plane 2.5D or Ken Burns clips
        if (!(await checkpoint(
          "rendering",
          isParallaxMode
            ? `Compositing ${sceneCount} multi-plane 2.5D ${aspectLabel} video scenes...`
            : `Rendering ${sceneCount} locked-margin ${aspectLabel} video scenes...`,
          74,
        ))) {
          return null;
        }

        for (let i = 0; i < storyboard.scenes.length; i++) {
          if (isSuperseded()) return null;
          reg.touch();
          const scene = storyboard.scenes[i];
          const planes = parallaxPlanes[i];
          const artPath = artworkFiles[i];
          const isLast = i === storyboard.scenes.length - 1;
          // Extend non-final clips by exact xfade overlap so audio & video NEVER drift!
          const clipDur = audioSegments[i].durationSec + (isLast ? 0.55 : XFADE_DURATION_SEC);
          const clipOut = path.join(tmpDir, `scene_${i}.mp4`);

          if (isParallaxMode && i === 0 && planes?.scenePath) {
            // Full-bleed Z-sandwiched 2.5D Cover title card (z-scene -> transparent title -> z-mid -> z-near)
            const coverSvg = renderParallaxCoverOverlaySvg({
              kicker: scene.kicker,
              title: scene.headline || storyboard.title,
              subtitle: scene.subtitle || storyboard.subtitle,
              aspectRatio,
              palette,
              brandLabel: palette.brandName,
              inkTone: "light",
            });
            const coverOverlayPngPath = path.join(tmpDir, `${scene.id}_cover_title.png`);
            await rasterizeExactSvgToPng(coverSvg, width, height, coverOverlayPngPath);
            await renderParallaxCoverClip({
              scenePath: planes.scenePath,
              midPath: planes.midPath,
              nearPath: planes.nearPath,
              titleOverlayPngPath: coverOverlayPngPath,
              outPath: clipOut,
              durationSec: clipDur,
              aspectRatio,
              canvasBgHex: palette.darkBgHex,
              sceneIndex: i,
            });
            await Promise.all(
              [coverOverlayPngPath, planes.scenePath, planes.midPath, planes.nearPath]
                .filter((p): p is string => Boolean(p))
                .map(p => fs.unlink(p).catch(() => {})),
            );
            clipPaths.push(clipOut);
            continue;
          }

          const effectiveScene: VideoExplainerScene = artPath
            ? scene
            : { ...scene, hasArtworkWindow: false };

          const svg = renderVideoSceneSvg({
            scene: effectiveScene,
            totalScenes: storyboard.scenes.length,
            aspectRatio,
            palette,
            style,
            brandKit,
            footerSourceLine: storyboard.footerSourceLine,
          });
          const overlayPngPath = path.join(tmpDir, `${scene.id}_slide.png`);
          await rasterizeExactSvgToPng(svg, width, height, overlayPngPath);

          if (isParallaxMode && planes?.scenePath && effectiveScene.hasArtworkWindow) {
            // Multi-plane 2.5D parallax strictly behind locked Explainer slide overlay PNG
            // (seamlessly falls back to renderExplainerArtworkClip if both midPath & nearPath are absent)
            await renderExplainerParallaxClip({
              scenePath: planes.scenePath,
              midPath: planes.midPath,
              nearPath: planes.nearPath,
              overlayPngPath,
              outPath: clipOut,
              durationSec: clipDur,
              aspectRatio,
              canvasBgHex: palette.canvasBgHex,
              sceneIndex: i,
            });
          } else if (artPath && effectiveScene.hasArtworkWindow) {
            await renderExplainerArtworkClip({
              artworkPath: artPath,
              overlayPngPath,
              outPath: clipOut,
              durationSec: clipDur,
              aspectRatio,
              canvasBgHex: palette.canvasBgHex,
              sceneIndex: i,
            });
          } else {
            await renderLockedPlateClip({
              platePngPath: overlayPngPath,
              outPath: clipOut,
              durationSec: clipDur,
            });
          }
          await Promise.all(
            [overlayPngPath, artPath, planes?.scenePath, planes?.midPath, planes?.nearPath]
              .filter((p): p is string => Boolean(p))
              .map(p => fs.unlink(p).catch(() => {})),
          );
          clipPaths.push(clipOut);
        }
      } else if (cinematicStoryboard) {
        // ---- CINEMATIC MODE: Hybrid Vertex AI Veo 3.1 Fast + Crisp Data Plates ----
        const storyboard = cinematicStoryboard;

        const veoSegments = storyboard.segments.filter(s => s.kind === "veo_motion");
        if (!(await checkpoint(
          "illustrating",
          `Creating ${veoSegments.length} cinematic ${theme.shortName} keyframes...`,
          32,
          current.videoAssetId ? {} : { videoTitle },
        ))) {
          return null;
        }

        // 1. Generate 3 Nano Banana 3 starting keyframes (16:9 or 9:16) with PaperViz Vision Critic before Veo animation
        const keyframeBySegId = await generateCinematicKeyframes({
          ai,
          veoSegments,
          aspectRatio,
          palette,
          tmpDir,
          videoQaEntries,
        });
        if (isSuperseded()) return null;

        // 2. Launch 3 Vertex AI Veo 3.1 Fast living-motion generations in parallel (+ TTS in parallel!)
        if (!(await checkpoint(
          "illustrating",
          `Animating ${veoSegments.length} living-motion scenes with Veo 3.1 Fast...`,
          46,
        ))) {
          return null;
        }

        const veoFilesBySegId = new Map<string, string>();
        const [veoResults, audioSegments] = await Promise.all([
          Promise.all(
            veoSegments.map(async seg => {
              const kf = keyframeBySegId.get(seg.id);
              if (!kf) return { id: seg.id, filePath: null as string | null };
              const clip = await generateVeoLivingClip({
                keyframeData: kf.data,
                keyframeMimeType: kf.mimeType,
                motionPrompt: seg.motionPrompt || "Smooth slow cinema camera dolly with soft atmospheric light.",
                aspectRatio,
                segmentId: seg.id,
                onHeartbeat: () => reg.touch(),
              });
              if (!clip) return { id: seg.id, filePath: null as string | null };
              const rawPath = path.join(tmpDir, `${seg.id}_veo_raw.mp4`);
              await fs.writeFile(rawPath, clip.mp4);
              return { id: seg.id, filePath: rawPath };
            }),
          ),
          (async () => {
            const segments: SynthesizedSegmentAudio[] = [];
            for (let start = 0; start < storyboard.segments.length; start += 3) {
              const batch = storyboard.segments.slice(start, start + 3);
              const batchRes = await Promise.all(
                batch.map(seg =>
                  synthesizeSegmentAudio({
                    turns: seg.turns,
                    hostVoice: voiceName,
                    cohostVoice: cohostVoiceName,
                    narrationFormat,
                  }),
                ),
              );
              segments.push(...batchRes);
              reg.touch();
            }
            return segments;
          })(),
        ]);
        if (isSuperseded()) return null;

        for (const r of veoResults) {
          if (r.filePath) veoFilesBySegId.set(r.id, r.filePath);
        }

        if (!(await checkpoint(
          "narrating",
          `Mastering narration & ${veoFilesBySegId.size}/${veoSegments.length} Veo motion clips...`,
          68,
        ))) {
          return null;
        }

        // Build exact zero-drift global subtitle timeline
        let audioTimelineCursor = 0;
        audioSegments.forEach(seg => {
          segmentWavs.push(seg.wav);
          for (const cue of seg.relativeCues) {
            globalCues.push({
              start: Number((audioTimelineCursor + cue.start).toFixed(3)),
              end: Number((audioTimelineCursor + cue.end).toFixed(3)),
              text: cue.text,
              speaker: cue.speaker,
            });
          }
          audioTimelineCursor += seg.durationSec;
        });

        if (!(await checkpoint(
          "rendering",
          `Compositing living-motion scenes & themed data plates...`,
          78,
        ))) {
          return null;
        }

        for (let i = 0; i < storyboard.segments.length; i++) {
          if (isSuperseded()) return null;
          reg.touch();
          const seg = storyboard.segments[i];
          const isLast = i === storyboard.segments.length - 1;
          const targetDur = audioSegments[i].durationSec + (isLast ? 0.55 : XFADE_DURATION_SEC);
          const clipOut = path.join(tmpDir, `scene_${i}.mp4`);

          if (seg.kind === "veo_motion") {
            await materializeCinematicVeoMotionSegment({
              segment: seg,
              segmentIndex: i,
              totalSegments: storyboard.segments.length,
              aspectRatio,
              palette,
              style,
              footerSourceLine: storyboard.footerSourceLine,
              tmpDir,
              outPath: clipOut,
              targetDurationSec: targetDur,
              rawVeoPath: veoFilesBySegId.get(seg.id),
              keyframePath: keyframeBySegId.get(seg.id)?.filePath,
            });
          } else {
            const plateSvg = renderCinematicDataPlateSvg({
              segment: seg,
              totalSegments: storyboard.segments.length,
              aspectRatio,
              palette,
              style,
              footerSourceLine: storyboard.footerSourceLine,
            });
            const platePngPath = path.join(tmpDir, `${seg.id}_plate.png`);
            await rasterizeExactSvgToPng(plateSvg, width, height, platePngPath);
            await renderLockedPlateClip({
              platePngPath,
              outPath: clipOut,
              durationSec: targetDur,
            });
            await fs.unlink(platePngPath).catch(() => {});
          }
          clipPaths.push(clipOut);
        }
      }

      // Stage 5: Uniform-Timebase xfade Stitching + Broadcast Audio Mastering + Soft CC (+ Optional Burned Pills)
      if (!(await checkpoint(
        "rendering",
        "Mastering broadcast audio, captions & final MP4...",
        86,
      ))) {
        return null;
      }

      const stitchedVideoPath = path.join(tmpDir, "stitched_video.mp4");
      const masteredAudioPath = path.join(tmpDir, "mastered_audio.m4a");
      const thumbPath = path.join(tmpDir, "poster.jpg");

      const chapterMeta: Array<{ title: string; kicker?: string }> = explainerStoryboard
        ? explainerStoryboard.scenes.map(s => ({ title: s.headline, kicker: s.kicker }))
        : cinematicStoryboard
          ? cinematicStoryboard.segments.map(s => ({ title: s.headline, kicker: s.kicker }))
          : [];

      // Master audio + extract poster first (~3s), then give chunked xfade stitch 100% uncontested CPU & RAM
      const [, thumbBytes] = await Promise.all([
        masterBroadcastAudio({ segmentWavs, mode, tmpDir, outM4aPath: masteredAudioPath }),
        extractPosterThumbnail(clipPaths[0], thumbPath, aspectRatio),
      ]);
      if (isSuperseded()) return null;
      reg.touch();

      const stitchRes = await stitchVideoClipsWithXfade(clipPaths, stitchedVideoPath);
      // Reclaim all per-scene clips from RAM-backed tmpfs immediately after stitch finishes.
      await Promise.all(clipPaths.map(p => fs.unlink(p).catch(() => {})));
      if (isSuperseded()) return null;
      reg.touch();

      const chapters = computeVideoChapters(
        stitchRes.clipDurations.map((durationSec, idx) => ({
          title: chapterMeta[idx]?.title || `Chapter ${idx + 1}`,
          kicker: chapterMeta[idx]?.kicker,
          durationSec,
        })),
        stitchRes.usedXfade ? XFADE_DURATION_SEC : 0,
      );

      // Optional burned-in frosted-glass caption pills (ONLY when burnCaptions === true)
      let muxVideoSourcePath = stitchedVideoPath;
      if (burnCaptions && globalCues.length > 0) {
        const burnedPath = path.join(tmpDir, "stitched_burned.mp4");
        await compositeBurnedCaptionPills({
          inVideoPath: stitchedVideoPath,
          outVideoPath: burnedPath,
          cues: globalCues,
          aspectRatio,
          palette,
          tmpDir,
        });
        await fs.unlink(stitchedVideoPath).catch(() => {});
        muxVideoSourcePath = burnedPath;
      }

      // ALWAYS write & embed native soft .srt closed-caption track (mov_text) + build WebVTT sidecar
      const srtContent = buildSrtSubtitles(globalCues);
      const vttContent = buildWebVttSubtitles(globalCues);
      let srtPath: string | undefined;
      if (srtContent.trim().length > 0) {
        srtPath = path.join(tmpDir, "captions.srt");
        await fs.writeFile(srtPath, srtContent, "utf8");
      }

      const finalMp4Path = path.join(tmpDir, "final_video.mp4");
      await muxFinalMp4({
        videoPath: muxVideoSourcePath,
        audioPath: masteredAudioPath,
        srtPath,
        outMp4Path: finalMp4Path,
      });
      await Promise.all(
        [muxVideoSourcePath, masteredAudioPath, srtPath, thumbPath]
          .filter((p): p is string => Boolean(p))
          .map(p => fs.unlink(p).catch(() => {})),
      );
      if (isSuperseded()) return null;

      const [mp4Bytes, finalDurationSec] = await Promise.all([
        fs.readFile(finalMp4Path),
        probeDurationSec(finalMp4Path),
      ]);
      await fs.unlink(finalMp4Path).catch(() => {});
      return {
        mp4Bytes,
        thumbBytes,
        finalDurationSec,
        chapters,
        vttContent,
        qaSummary: aggregateVisualQaSummaries(videoQaEntries, "paperviz"),
      };
    });

    if (!renderResult || isSuperseded()) return;
    const { mp4Bytes, thumbBytes, finalDurationSec, chapters, vttContent, qaSummary: videoQa } = renderResult;
    const durationSeconds = Math.max(1, Math.round(finalDurationSec));
    const slug = slugifyTitle(videoTitle || current.title || "video").slice(0, 44);
    const mp4FileName = `${slug}-${mode}-${theme.id}-${aspectRatio}.mp4`;
    const thumbFileName = `${slug}-${mode}-${theme.id}-${aspectRatio}-poster.jpg`;
    const vttFileName = `${slug}-captions.vtt`;
    const vttAssetId = vttContent.trim().length > 0 ? candidateVttAssetId : undefined;

    // Store MP4, JPEG poster thumbnail, and WebVTT caption sidecar via store.saveWhitePaperAssetBlob
    await Promise.all([
      store.saveWhitePaperAssetBlob(userId, current.id, {
        assetId,
        fileName: mp4FileName,
        mimeType: "video/mp4",
        data: mp4Bytes,
      }),
      store.saveWhitePaperAssetBlob(userId, current.id, {
        assetId: thumbnailAssetId,
        fileName: thumbFileName,
        mimeType: "image/jpeg",
        data: thumbBytes,
      }),
      ...(vttAssetId
        ? [
            store.saveWhitePaperAssetBlob(userId, current.id, {
              assetId: vttAssetId,
              fileName: vttFileName,
              mimeType: "text/vtt",
              data: Buffer.from(vttContent, "utf8"),
            }),
          ]
        : []),
    ]);

    // Stage 6: Optional non-fatal Google Drive upload into "Meeker Videos"
    let driveUrl: string | undefined;
    let exportedAt: string | undefined;
    const cleanToken = googleAccessToken?.trim();
    if (cleanToken) {
      if (!(await checkpoint("rendering", "Saving video to Google Drive...", 94))) return;
      try {
        const folder = await withRetry(
          () => gdriveEnsureFolder(cleanToken, "Meeker Videos"),
          { maxAttempts: 3, baseDelayMs: 700, label: "video-studio:drive-folder" },
        );
        const uploaded = await withRetry(
          () => gdriveUploadBinaryFile(cleanToken, {
            fileName: mp4FileName,
            mimeType: "video/mp4",
            data: mp4Bytes,
            folderId: folder.id,
          }),
          { maxAttempts: 3, baseDelayMs: 700, label: "video-studio:drive-upload" },
        );
        driveUrl = uploaded.webViewLink;
        exportedAt = new Date().toISOString();
      } catch (driveErr: any) {
        // Strictly non-fatal: MP4 & thumbnail are already safely persisted in Meeker cloud storage!
        console.warn("[video-studio] Optional Google Drive upload skipped:", driveErr?.message || driveErr);
      }
    }

    if (isSuperseded()) return;
    const latestBeforeComplete = (await store.getWhitePaperReport(userId, current.id)) || current;
    const completedAt = exportedAt || new Date().toISOString();
    const newVariant: VideoVariant = {
      id: variantId,
      assetId,
      thumbnailAssetId,
      ...(vttAssetId ? { vttAssetId } : {}),
      mode,
      aspectRatio,
      narrationFormat,
      burnCaptions,
      style,
      visualThemeId: theme.id,
      visualThemeName: theme.name,
      title: videoTitle,
      durationSeconds,
      byteSize: mp4Bytes.length,
      sceneCount,
      ...(chapters.length > 0 ? { chapters } : {}),
      ...(driveUrl ? { driveUrl } : {}),
      ...(videoQa ? { qa: videoQa } : {}),
      createdAt: completedAt,
    };

    let baseReportForAppend = latestBeforeComplete;
    let replacedVariant: VideoVariant | undefined;
    if (replaceVariantId) {
      const seeded = ensureLegacyVideoVariantSeeded(latestBeforeComplete);
      replacedVariant = seeded.find(v => v.id === replaceVariantId || v.assetId === replaceVariantId);
      if (replacedVariant) {
        baseReportForAppend = {
          ...latestBeforeComplete,
          videoVariants: seeded.filter(v => v.id !== replacedVariant!.id),
          ...(latestBeforeComplete.videoAssetId === replacedVariant.assetId ? { videoAssetId: undefined } : {}),
        };
      }
    }

    const { nextVariants, droppedVariants } = appendVideoVariant(baseReportForAppend, newVariant);
    const variantsToEvict = replacedVariant ? [...droppedVariants, replacedVariant] : droppedVariants;
    if (variantsToEvict.length > 0) {
      await Promise.all(
        variantsToEvict.flatMap(dropped => [
          store.deleteWhitePaperAssetBlob(userId, current.id, dropped.assetId).catch(() => {}),
          ...(dropped.thumbnailAssetId
            ? [store.deleteWhitePaperAssetBlob(userId, current.id, dropped.thumbnailAssetId).catch(() => {})]
            : []),
          ...(dropped.vttAssetId
            ? [store.deleteWhitePaperAssetBlob(userId, current.id, dropped.vttAssetId).catch(() => {})]
            : []),
        ]),
      );
    }

    const readyStage = `${modeLabel} · ${theme.shortName} (${aspectLabel}, ${durationSeconds}s) ready`;
    await checkpoint("completed", readyStage, 100, {
      videoAssetId: assetId,
      videoThumbnailAssetId: thumbnailAssetId,
      videoVttAssetId: vttAssetId,
      videoThemeId: theme.id,
      videoVariants: nextVariants,
      videoTitle,
      videoMode: mode,
      videoAspectRatio: aspectRatio,
      videoNarrationFormat: narrationFormat,
      videoBurnCaptions: burnCaptions,
      videoStyle: style,
      videoDurationSeconds: durationSeconds,
      videoByteSize: mp4Bytes.length,
      videoChapters: chapters.length > 0 ? chapters : undefined,
      videoDriveUrl: driveUrl,
      ...(exportedAt ? { exportedVideoAt: exportedAt } : {}),
      videoError: undefined,
    });

    console.log(
      `[video-studio] Completed ${mode} (${aspectRatio}, narration=${narrationFormat}, burnCaptions=${burnCaptions}, theme=${theme.id}, variant=${variantId}, total=${nextVariants.length}) for ${current.id}: ${(mp4Bytes.length / (1024 * 1024)).toFixed(2)} MB, ${durationSeconds}s, ${sceneCount} scenes${driveUrl ? ", Drive synced" : ""}`,
    );

    emitAdkEvent(
      createEvent({
        author: "video_studio",
        invocationId: `video-${current.id}`,
        content: {
          role: "model",
          parts: [{
            text: `Produced ${modeLabel} ${theme.name} ${aspectLabel} video "${videoTitle}" (${durationSeconds}s, ${sceneCount} scenes)`,
          }],
        },
        actions: createEventActions({
          stateDelta: {
            reportId: current.id,
            variantId,
            variantCount: nextVariants.length,
            mode,
            aspectRatio,
            narrationFormat,
            burnCaptions,
            style,
            visualThemeId: theme.id,
            visualThemeName: theme.name,
            durationSeconds,
            byteSize: mp4Bytes.length,
            sceneCount,
            driveSynced: Boolean(driveUrl),
          },
        }),
      }),
      userId,
    );

    const mins = Math.floor(durationSeconds / 60);
    const secs = durationSeconds % 60;
    const durLabel = mins > 0 ? `${mins}m ${secs}s` : `${secs}s`;
    void notifyUserJobCompletePush(store, userId, {
      title: "Video Ready",
      subtitle: videoTitle.slice(0, 100),
      body: `${modeLabel} · ${theme.name} (${aspectLabel}, ${durLabel}) is ready to watch or share.`,
      deepLink: `meeker://research?id=${encodeURIComponent(current.actionItemId || current.id)}`,
      threadId: "meeker-video",
      category: "MEEKER_VIDEO",
    });
  } catch (err: any) {
    const msg = String(err?.message || "Video generation failed").slice(0, 280);
    console.warn(`[video-studio] Failed for ${current.id}:`, msg);
    await checkpoint("failed", "Video generation failed", 0, {
      videoError: msg,
    });
  } finally {
    reg.finish();
    if (tmpDirToClean) {
      await fs.rm(tmpDirToClean, { recursive: true, force: true }).catch(() => {});
    }
  }
}

// ---- 10. Public Entrypoints ------------------------------------------------

export async function startWhitePaperVideo(opts: {
  store: DataStore;
  userId: string;
  reportId: string;
  mode?: VideoProductionMode | string;
  aspectRatio?: VideoAspectRatio | string;
  narrationFormat?: VideoNarrationFormat | string;
  burnCaptions?: boolean;
  style?: ReportStyle;
  visualTheme?: string;
  voiceName?: string;
  cohostVoiceName?: string;
  createNewVariant?: boolean;
  replaceVariantId?: string;
  googleAccessToken?: string;
  brandKit?: BrandKit;
  force?: boolean;
  fallbackReport?: FallbackWhitePaperSeed;
  instructions?: string;
}): Promise<WhitePaperReport> {
  const { store, userId, reportId, force, fallbackReport, googleAccessToken } = opts;
  const cleanInstructions = opts.instructions?.trim().slice(0, 2400) || undefined;

  const report = await hydrateFallbackWhitePaperReport({
    store,
    userId,
    reportId,
    fallbackReport,
    purpose: "video studio",
  });
  if (!report) throw new Error("White paper report not found");
  if (report.status !== "completed") {
    throw new Error("Wait until the white paper finishes generating before creating a video.");
  }

  const prefs = await store.getPreferences(userId).catch(() => null);
  const mode = normalizeVideoProductionMode(
    opts.mode || report.videoMode || prefs?.defaultVideoMode,
  );
  const aspectRatio = normalizeVideoAspectRatio(
    opts.aspectRatio || report.videoAspectRatio || prefs?.defaultVideoAspectRatio,
  );
  const narrationFormat = normalizeVideoNarrationFormat(
    opts.narrationFormat || (!opts.mode ? report.videoNarrationFormat : undefined),
    mode,
  );
  const burnCaptions = opts.burnCaptions !== undefined
    ? Boolean(opts.burnCaptions)
    : (prefs?.defaultVideoBurnCaptions ?? false);

  const explicitThemeFromOpt = getVisualThemeById(opts.visualTheme);
  const style = normalizeReportStyle(
    opts.style || explicitThemeFromOpt?.baseStyle || report.videoStyle || report.style || prefs?.reportStyle,
  );
  const brandKit = opts.brandKit !== undefined
    ? (opts.brandKit.enabled ? sanitizeBrandKit(opts.brandKit) : undefined)
    : (prefs?.brandKit?.enabled ? sanitizeBrandKit(prefs.brandKit) : undefined);

  const visualThemeId =
    normalizeVisualThemeId(opts.visualTheme)
    || (opts.createNewVariant ? undefined : normalizeVisualThemeId(report.videoThemeId))
    || normalizeVisualThemeId(prefs?.defaultVideoThemeId)
    || resolveVisualTheme(undefined, style).id;
  const theme = resolveVisualTheme(visualThemeId, style);

  const defaultStyleThemeId = resolveVisualTheme(undefined, style).id;
  const priorNonDefaultThemeId = !opts.createNewVariant
    ? (() => {
        const id = normalizeVisualThemeId(report.videoThemeId);
        return id && id !== defaultStyleThemeId ? id : undefined;
      })()
    : undefined;
  const paletteVisualThemeId =
    normalizeVisualThemeId(opts.visualTheme)
    || priorNonDefaultThemeId
    || normalizeVisualThemeId(prefs?.defaultVideoThemeId)
    || (!brandKit?.enabled ? visualThemeId : undefined);

  const voiceName = normalizeVoiceName(opts.voiceName || prefs?.voiceName || DEFAULT_VOICE_NAME);
  const cohostVoiceName = pickContrastingCohostVoice(voiceName, opts.cohostVoiceName);

  // Cache-hit switching: return immediately if an existing variant matches all render axes
  if (!force && !cleanInstructions && !opts.createNewVariant) {
    const matched = findMatchingVideoVariant(report, {
      mode,
      aspectRatio,
      narrationFormat,
      burnCaptions,
      visualThemeId,
    });
    if (matched) {
      const existingAsset = await store.openWhitePaperAssetStream(userId, reportId, matched.assetId).catch(() => null);
      if (existingAsset && existingAsset.byteSize > 0) {
        const currentThemeId = normalizeVisualThemeId(report.videoThemeId) || report.videoThemeId;
        if (
          report.videoStatus === "completed"
          && report.videoAssetId === matched.assetId
          && report.videoMode === matched.mode
          && report.videoAspectRatio === matched.aspectRatio
          && currentThemeId === matched.visualThemeId
        ) {
          return report;
        }
        const matchedTheme = resolveVisualTheme(matched.visualThemeId, matched.style);
        const { modeLabel, aspectLabel } = formatVideoStageLabels(matched.mode, matched.aspectRatio);
        const switched = (await store.updateWhitePaperReport(userId, reportId, cur => {
          const seededVariants = ensureLegacyVideoVariantSeeded(cur);
          return {
            ...cur,
            videoStatus: "completed",
            videoProgress: 100,
            videoStage: `${modeLabel} · ${matchedTheme.shortName} (${aspectLabel}${matched.durationSeconds ? `, ${matched.durationSeconds}s` : ""}) ready`,
            videoAssetId: matched.assetId,
            videoThumbnailAssetId: matched.thumbnailAssetId,
            videoVttAssetId: matched.vttAssetId,
            videoThemeId: matched.visualThemeId,
            videoMode: matched.mode,
            videoAspectRatio: matched.aspectRatio,
            videoNarrationFormat: matched.narrationFormat,
            videoBurnCaptions: matched.burnCaptions,
            videoStyle: matched.style,
            videoTitle: matched.title,
            videoDurationSeconds: matched.durationSeconds,
            videoByteSize: matched.byteSize,
            videoChapters: matched.chapters,
            videoDriveUrl: matched.driveUrl,
            videoVariants: seededVariants.length > 0 ? seededVariants : cur.videoVariants,
            videoError: undefined,
            updatedAt: new Date().toISOString(),
          };
        })) || report;
        emitUserSyncEvent(userId, { type: "report_update", report: switched });
        await mirrorVideoStateToActionItem(store, userId, switched.actionItemId, {
          videoStatus: "completed",
          videoProgress: 100,
          videoMode: matched.mode,
          videoDurationSeconds: matched.durationSeconds,
          videoDriveUrl: matched.driveUrl,
          videoVariantCount: (switched.videoVariants || []).length,
        });
        return switched;
      }
    }
  }

  const jobKey = `${userId}::${reportId}::video`;
  const signature = `${mode}|${aspectRatio}|${narrationFormat}|${burnCaptions}|${style}|${visualThemeId}|${opts.createNewVariant ? "new" : "reuse"}|${cleanInstructions || ""}`;
  const active = activeVideoJobs.get(jobKey);
  if (!force && active && active.signature === signature) {
    return report;
  }

  const now = new Date().toISOString();
  const { modeLabel, aspectLabel } = formatVideoStageLabels(mode, aspectRatio);
  const queued = (await store.updateWhitePaperReport(userId, reportId, cur => {
    const preservedVariants = ensureLegacyVideoVariantSeeded(cur);
    return {
      ...cur,
      ...(preservedVariants.length > 0 ? { videoVariants: preservedVariants } : {}),
      videoStatus: "queued",
      videoProgress: 4,
      videoStage: `Queued ${modeLabel} ${theme.shortName} video (${aspectLabel})...`,
      videoMode: mode,
      videoAspectRatio: aspectRatio,
      videoNarrationFormat: narrationFormat,
      videoBurnCaptions: burnCaptions,
      videoStyle: style,
      videoError: undefined,
      updatedAt: now,
    };
  })) || report;

  emitUserSyncEvent(userId, { type: "report_update", report: queued });
  await mirrorVideoStateToActionItem(store, userId, queued.actionItemId, {
    videoStatus: "queued",
    videoProgress: 4,
    videoMode: mode,
  });

  const runId = crypto.randomBytes(6).toString("hex");
  const promise = runVideoPipeline({
    store,
    userId,
    report: queued,
    mode,
    aspectRatio,
    narrationFormat,
    burnCaptions,
    style,
    visualThemeId,
    paletteVisualThemeId,
    voiceName,
    cohostVoiceName,
    brandKit,
    googleAccessToken,
    instructions: cleanInstructions,
    replaceVariantId: opts.replaceVariantId,
    jobKey,
    runId,
  })
    .catch(err => console.error("[video-studio] Uncaught job failure:", err))
    .finally(() => {
      const cur = activeVideoJobs.get(jobKey);
      if (cur?.runId === runId) activeVideoJobs.delete(jobKey);
    });

  activeVideoJobs.set(jobKey, { promise, signature, runId });
  return queued;
}

export async function startStandaloneVideo(opts: {
  store: DataStore;
  userId: string;
  query: string;
  mode?: VideoProductionMode | string;
  aspectRatio?: VideoAspectRatio | string;
  narrationFormat?: VideoNarrationFormat | string;
  burnCaptions?: boolean;
  style?: ReportStyle;
  visualTheme?: string;
  voiceName?: string;
  cohostVoiceName?: string;
  createNewVariant?: boolean;
  actionItemId?: string;
  googleAccessToken?: string;
  brandKit?: BrandKit;
  instructions?: string;
}): Promise<WhitePaperReport> {
  const { store, userId, googleAccessToken } = opts;
  const cleanQuery = opts.query.trim();
  if (cleanQuery.length < 2) {
    throw new Error("Please provide a topic or question for the video.");
  }
  const cleanInstructions = opts.instructions?.trim().slice(0, 1500) || undefined;
  const actionItemId = opts.actionItemId?.trim() || "";
  const reportId = actionItemId
    ? briefVideoReportIdForItem(actionItemId)
    : `wp_vid_${crypto.randomBytes(8).toString("hex")}`;

  const [existing, prefs, linkedItem] = await Promise.all([
    store.getWhitePaperReport(userId, reportId).catch(() => null),
    store.getPreferences(userId).catch(() => null),
    actionItemId ? store.getActionItem(userId, actionItemId).catch(() => null) : Promise.resolve(null),
  ]);

  const mode = normalizeVideoProductionMode(
    opts.mode || existing?.videoMode || prefs?.defaultVideoMode,
  );
  const aspectRatio = normalizeVideoAspectRatio(
    opts.aspectRatio || existing?.videoAspectRatio || prefs?.defaultVideoAspectRatio,
  );
  const narrationFormat = normalizeVideoNarrationFormat(
    opts.narrationFormat || (!opts.mode ? existing?.videoNarrationFormat : undefined),
    mode,
  );
  const burnCaptions = opts.burnCaptions !== undefined
    ? Boolean(opts.burnCaptions)
    : (prefs?.defaultVideoBurnCaptions ?? false);

  const explicitThemeFromOpt = getVisualThemeById(opts.visualTheme);
  const style = normalizeReportStyle(
    opts.style || explicitThemeFromOpt?.baseStyle || existing?.videoStyle || existing?.style || prefs?.reportStyle,
  );
  const brandKit = opts.brandKit !== undefined
    ? (opts.brandKit.enabled ? sanitizeBrandKit(opts.brandKit) : undefined)
    : (prefs?.brandKit?.enabled ? sanitizeBrandKit(prefs.brandKit) : undefined);

  const visualThemeId =
    normalizeVisualThemeId(opts.visualTheme)
    || (opts.createNewVariant ? undefined : normalizeVisualThemeId(existing?.videoThemeId))
    || normalizeVisualThemeId(prefs?.defaultVideoThemeId)
    || resolveVisualTheme(undefined, style).id;
  const theme = resolveVisualTheme(visualThemeId, style);
  const defaultStyleThemeId = resolveVisualTheme(undefined, style).id;
  const priorNonDefaultThemeId = !opts.createNewVariant
    ? (() => {
        const id = normalizeVisualThemeId(existing?.videoThemeId);
        return id && id !== defaultStyleThemeId ? id : undefined;
      })()
    : undefined;
  const paletteVisualThemeId =
    normalizeVisualThemeId(opts.visualTheme)
    || priorNonDefaultThemeId
    || normalizeVisualThemeId(prefs?.defaultVideoThemeId)
    || (!brandKit?.enabled ? visualThemeId : undefined);

  const voiceName = normalizeVoiceName(opts.voiceName || prefs?.voiceName || DEFAULT_VOICE_NAME);
  const cohostVoiceName = pickContrastingCohostVoice(voiceName, opts.cohostVoiceName);

  const seedMarkdown = (existing?.markdown && existing.markdown.trim().length >= 180)
    ? existing.markdown
    : (linkedItem?.detailedAnswer || "");
  const seedAbstract = existing?.abstract || linkedItem?.condensedAnswer || "";
  const seedSources = (existing?.sources && existing.sources.length > 0)
    ? existing.sources
    : (linkedItem?.sources || []);
  const needsResearch = !usesOnlyProjectSources(existing) && seedMarkdown.trim().length < 180;

  const jobKey = `${userId}::${reportId}::video`;
  const signature = `standalone|${mode}|${aspectRatio}|${narrationFormat}|${burnCaptions}|${style}|${visualThemeId}|${cleanQuery}|${cleanInstructions || ""}`;
  const active = activeVideoJobs.get(jobKey);
  if (active && active.signature === signature && existing) {
    return existing;
  }

  const now = new Date().toISOString();
  const wordCount = Math.max(1, (seedMarkdown || cleanQuery).trim().split(/\s+/).filter(Boolean).length);
  const initialStatus: WhitePaperVideoStatus = needsResearch ? "researching" : "queued";
  const { modeLabel, aspectLabel } = formatVideoStageLabels(mode, aspectRatio);
  const initialStage = needsResearch
    ? "Researching verified facts & figures..."
    : `Queued ${modeLabel} ${theme.shortName} video (${aspectLabel})...`;

  const preservedVariants = existing ? ensureLegacyVideoVariantSeeded(existing) : [];
  const shell: WhitePaperReport = existing
    ? {
        ...existing,
        ...(preservedVariants.length > 0 ? { videoVariants: preservedVariants } : {}),
        query: existing.query || cleanQuery,
        abstract: seedAbstract || existing.abstract,
        markdown: seedMarkdown || existing.markdown,
        sources: seedSources.length > 0 ? seedSources : existing.sources,
        videoStatus: initialStatus,
        videoProgress: 5,
        videoStage: initialStage,
        videoMode: mode,
        videoAspectRatio: aspectRatio,
        videoNarrationFormat: narrationFormat,
        videoBurnCaptions: burnCaptions,
        videoStyle: style,
        videoError: undefined,
        updatedAt: now,
      }
    : {
        id: reportId,
        userId,
        actionItemId,
        query: cleanQuery,
        title: cleanQuery.slice(0, 140),
        abstract: seedAbstract,
        markdown: seedMarkdown,
        sources: seedSources,
        assets: [],
        style,
        engine: "video-studio-grounded",
        status: "completed",
        stageLabel: "Complete",
        progressPercent: 100,
        wordCount,
        estimatedReadMinutes: Math.max(1, Math.ceil(wordCount / 220)),
        videoStatus: initialStatus,
        videoProgress: 5,
        videoStage: initialStage,
        videoMode: mode,
        videoAspectRatio: aspectRatio,
        videoNarrationFormat: narrationFormat,
        videoBurnCaptions: burnCaptions,
        videoStyle: style,
        videoThemeId: visualThemeId,
        createdAt: now,
        updatedAt: now,
      };

  const saved = await store.upsertWhitePaperReport(shell);
  emitUserSyncEvent(userId, { type: "report_update", report: saved });

  await mirrorVideoStateToActionItem(store, userId, actionItemId, {
    videoStatus: initialStatus,
    videoProgress: 5,
    videoMode: mode,
  });

  const runId = crypto.randomBytes(6).toString("hex");
  const promise = runVideoPipeline({
    store,
    userId,
    report: saved,
    mode,
    aspectRatio,
    narrationFormat,
    burnCaptions,
    style,
    visualThemeId,
    paletteVisualThemeId,
    voiceName,
    cohostVoiceName,
    brandKit,
    googleAccessToken,
    instructions: cleanInstructions,
    freshResearchQuery: needsResearch ? cleanQuery : undefined,
    jobKey,
    runId,
  })
    .catch(err => console.error("[video-studio] Uncaught standalone job failure:", err))
    .finally(() => {
      const cur = activeVideoJobs.get(jobKey);
      if (cur?.runId === runId) activeVideoJobs.delete(jobKey);
    });

  activeVideoJobs.set(jobKey, { promise, signature, runId });
  return saved;
}

export async function refineWhitePaperVideo(opts: {
  store: DataStore;
  userId: string;
  reportId: string;
  instructions: string;
  mode?: VideoProductionMode | string;
  aspectRatio?: VideoAspectRatio | string;
  narrationFormat?: VideoNarrationFormat | string;
  burnCaptions?: boolean;
  style?: ReportStyle;
  visualTheme?: string;
  voiceName?: string;
  sourceVariantId?: string;
  createNewVariant?: boolean;
  googleAccessToken?: string;
  brandKit?: BrandKit;
}): Promise<WhitePaperReport> {
  const { store, userId, reportId, googleAccessToken } = opts;
  const cleanInstructions = String(opts.instructions || "").trim().slice(0, 1500);
  if (cleanInstructions.length < 3) {
    throw new Error("Please specify how you want to refine the video.");
  }

  const report = await store.getWhitePaperReport(userId, reportId);
  if (!report) {
    throw new Error("White paper report not found");
  }
  if (report.status !== "completed") {
    throw new Error("Wait until the white paper finishes generating before refining a video.");
  }

  const prefs = await store.getPreferences(userId).catch(() => null);
  const existingVariants = ensureLegacyVideoVariantSeeded(report);
  const requestedSourceId = opts.sourceVariantId?.trim();
  const sourceVariant =
    (requestedSourceId
      ? existingVariants.find(v => v.id === requestedSourceId || v.assetId === requestedSourceId)
      : undefined)
    || existingVariants.find(v => v.assetId === report.videoAssetId)
    || existingVariants[existingVariants.length - 1];

  const mode = normalizeVideoProductionMode(
    opts.mode || sourceVariant?.mode || report.videoMode || prefs?.defaultVideoMode,
  );
  const aspectRatio = normalizeVideoAspectRatio(
    opts.aspectRatio || sourceVariant?.aspectRatio || report.videoAspectRatio || prefs?.defaultVideoAspectRatio,
  );
  const narrationFormat = normalizeVideoNarrationFormat(
    opts.narrationFormat || sourceVariant?.narrationFormat || report.videoNarrationFormat,
    mode,
  );
  const burnCaptions = opts.burnCaptions !== undefined
    ? Boolean(opts.burnCaptions)
    : (sourceVariant?.burnCaptions ?? report.videoBurnCaptions ?? prefs?.defaultVideoBurnCaptions ?? false);

  const explicitThemeFromOpt = getVisualThemeById(opts.visualTheme);
  const style = normalizeReportStyle(
    opts.style
      || explicitThemeFromOpt?.baseStyle
      || sourceVariant?.style
      || report.videoStyle
      || report.style
      || prefs?.reportStyle,
  );
  const visualTheme =
    normalizeVisualThemeId(opts.visualTheme)
    || normalizeVisualThemeId(sourceVariant?.visualThemeId)
    || normalizeVisualThemeId(report.videoThemeId)
    || normalizeVisualThemeId(prefs?.defaultVideoThemeId)
    || resolveVisualTheme(undefined, style).id;

  const priorChapters = sourceVariant?.chapters || report.videoChapters || [];
  const priorContextParts: string[] = [];
  const priorTitle = sourceVariant?.title || report.videoTitle;
  const priorMode = sourceVariant?.mode || report.videoMode;
  const priorAspect = sourceVariant?.aspectRatio || report.videoAspectRatio;
  if (priorTitle || priorMode) {
    const priorModeDesc = priorMode === "cinematic"
      ? "Cinematic Veo 3.1"
      : priorMode === "parallax"
        ? "2.5D Parallax"
        : "Explainer";
    const priorAspectDesc = priorAspect === "portrait" ? "9:16 portrait" : "16:9 landscape";
    priorContextParts.push(
      `PRIOR VIDEO VERSION: "${(priorTitle || report.title).slice(0, 120)}" (${priorModeDesc}, ${priorAspectDesc}${sourceVariant?.durationSeconds ? `, ${sourceVariant.durationSeconds}s` : ""}).`,
    );
  }
  if (priorChapters.length > 0) {
    const chapterSummary = priorChapters
      .slice(0, 8)
      .map(ch => `${ch.index + 1}. ${ch.title.slice(0, 60)} (${Math.round(ch.startSeconds)}s-${Math.round(ch.endSeconds)}s)`)
      .join("; ");
    priorContextParts.push(`PRIOR CHAPTERS: ${chapterSummary}.`);
  }
  priorContextParts.push(
    `USER REFINEMENT REQUEST (apply faithfully while keeping grounded accuracy): ${cleanInstructions}`,
  );
  const composedInstructions = priorContextParts.join("\n").slice(0, 2400);

  const createNewVariant = opts.createNewVariant ?? true;
  return await startWhitePaperVideo({
    store,
    userId,
    reportId,
    mode,
    aspectRatio,
    narrationFormat,
    burnCaptions,
    style,
    visualTheme,
    voiceName: opts.voiceName,
    createNewVariant,
    replaceVariantId: !createNewVariant ? sourceVariant?.id : undefined,
    googleAccessToken,
    brandKit: opts.brandKit,
    instructions: composedInstructions,
    force: true,
  });
}

function collectRetainedAssetIds(report: WhitePaperReport): Set<string> {
  const retained = new Set<string>();
  const add = (...ids: Array<string | undefined | null>) => {
    for (const raw of ids) {
      const id = String(raw || "").trim();
      if (id) retained.add(id);
    }
  };
  for (const a of report.assets || []) add(a.id);
  for (const s of report.userSources || []) add(s.blobAssetId);
  add(
    report.googleSheetSpecAssetId, report.googleSheetXlsxAssetId, report.googleSheetHtmlAssetId,
    report.infographicAssetId, report.videoAssetId, report.videoThumbnailAssetId, report.videoVttAssetId,
    report.parallaxStoryThumbnailAssetId, report.tutorialPdfAssetId, report.tutorialHtmlAssetId,
    report.tutorialTexAssetId, report.tutorialThumbnailAssetId, report.explainerThumbnailAssetId,
    report.knowledgeMapThumbnailAssetId, report.practiceExamThumbnailAssetId,
    report.decisionMatrixThumbnailAssetId, report.fullAudioAssetId,
  );
  for (const v of report.whitePaperVariants || []) add(v.markdownAssetId);
  for (const v of report.googleDocVariants || []) add(v.markdownAssetId, v.htmlAssetId, v.docxAssetId);
  for (const v of report.slidesVariants || []) add(v.storyboardAssetId, v.htmlAssetId, v.handoutAssetId, v.pptxAssetId, v.thumbnailAssetId);
  for (const v of report.sheetVariants || []) add(v.specAssetId, v.xlsxAssetId, v.htmlAssetId);
  for (const v of report.infographicVariants || []) add(v.assetId, v.svgAssetId, v.planAssetId, v.id ? `infographic-plan-${v.id}` : undefined, ...(v.carouselAssetIds || []));
  if ((report.infographicVariants || []).length > 0 || report.infographicAssetId) add("infographic-plan");
  for (const v of report.videoVariants || []) add(v.assetId, v.thumbnailAssetId, v.vttAssetId);
  for (const v of report.parallaxStoryVariants || []) {
    add(v.thumbnailAssetId);
    for (const sc of v.scenes || []) add(sc.sceneAssetId, sc.midAssetId, sc.nearAssetId);
  }
  for (const v of report.tutorialVariants || []) add(v.pdfAssetId, v.worksheetPdfAssetId, v.worksheetTexAssetId, v.htmlAssetId, v.texAssetId, v.jsonAssetId, v.thumbnailAssetId, v.audioWalkthroughAssetId);
  for (const v of report.studyDeckVariants || []) add(v.cardsAssetId, v.htmlAssetId, v.thumbnailAssetId);
  for (const v of report.explainerVariants || []) add(v.specAssetId, v.htmlAssetId, v.thumbnailAssetId);
  for (const v of report.knowledgeMapVariants || []) add(v.specAssetId, v.svgAssetId, v.htmlAssetId, v.thumbnailAssetId);
  for (const v of report.practiceExamVariants || []) add(v.specAssetId, v.packetAssetId, v.answerKeyAssetId, v.htmlAssetId, v.thumbnailAssetId, v.attemptsAssetId);
  for (const v of report.decisionMatrixVariants || []) add(v.specAssetId, v.memoAssetId, v.htmlAssetId, v.thumbnailAssetId);
  for (const v of report.audioVariants || []) add(v.assetId, v.transcriptAssetId);
  return retained;
}

export async function deleteVideoVariant(opts: {
  store: DataStore;
  userId: string;
  reportId: string;
  variantId: string;
}): Promise<WhitePaperReport> {
  const { store, userId, reportId } = opts;
  const cleanVariantId = String(opts.variantId || "").trim();
  if (!cleanVariantId) {
    throw new Error("Video variant ID is required");
  }

  let candidateBlobs: Array<string | undefined | null> = [];
  let actionPatch: Partial<ActionItemRecord> = {};
  const saved = await store.updateWhitePaperReport(userId, reportId, latest => {
    candidateBlobs = [];
    actionPatch = {};
    const now = new Date().toISOString();
    const latestVariants = ensureLegacyVideoVariantSeeded(latest);
    const targetIndex = latestVariants.findIndex(
      v => v.id === cleanVariantId || v.assetId === cleanVariantId,
    );
    if (targetIndex === -1) {
      throw new Error("Video variant not found");
    }

    const target = latestVariants[targetIndex];
    candidateBlobs = [target.assetId, target.thumbnailAssetId, target.vttAssetId];

    const remaining = latestVariants.filter((_, idx) => idx !== targetIndex);
    if (remaining.length === 0) {
      actionPatch = {
        videoStatus: undefined,
        videoProgress: undefined,
        videoMode: undefined,
        videoDurationSeconds: undefined,
        videoDriveUrl: undefined,
        videoVariantCount: 0,
      };
      return {
        ...latest,
        videoVariants: [],
        videoStatus: undefined,
        videoProgress: undefined,
        videoStage: undefined,
        videoMode: undefined,
        videoAspectRatio: undefined,
        videoNarrationFormat: undefined,
        videoBurnCaptions: undefined,
        videoStyle: undefined,
        videoThemeId: undefined,
        videoAssetId: undefined,
        videoThumbnailAssetId: undefined,
        videoVttAssetId: undefined,
        videoTitle: undefined,
        videoDurationSeconds: undefined,
        videoByteSize: undefined,
        videoChapters: undefined,
        videoDriveUrl: undefined,
        videoError: undefined,
        exportedVideoAt: undefined,
        updatedAt: now,
      };
    }
    if (latest.videoAssetId === target.assetId) {
      const fallback = remaining[remaining.length - 1];
      const fallbackTheme = resolveVisualTheme(fallback.visualThemeId, fallback.style);
      const { modeLabel, aspectLabel } = formatVideoStageLabels(fallback.mode, fallback.aspectRatio);
      actionPatch = {
        videoMode: fallback.mode,
        videoDurationSeconds: fallback.durationSeconds,
        videoDriveUrl: fallback.driveUrl,
        videoVariantCount: remaining.length,
      };
      return {
        ...latest,
        videoVariants: remaining,
        videoAssetId: fallback.assetId,
        videoThumbnailAssetId: fallback.thumbnailAssetId,
        videoVttAssetId: fallback.vttAssetId,
        videoThemeId: fallback.visualThemeId,
        videoMode: fallback.mode,
        videoAspectRatio: fallback.aspectRatio,
        videoNarrationFormat: fallback.narrationFormat,
        videoBurnCaptions: fallback.burnCaptions,
        videoStyle: fallback.style,
        videoTitle: fallback.title,
        videoDurationSeconds: fallback.durationSeconds,
        videoByteSize: fallback.byteSize,
        videoChapters: fallback.chapters,
        videoDriveUrl: fallback.driveUrl,
        ...(latest.videoStatus === "completed"
          ? {
              videoStage: `${modeLabel} · ${fallbackTheme.shortName} (${aspectLabel}${fallback.durationSeconds ? `, ${fallback.durationSeconds}s` : ""}) ready`,
            }
          : {}),
        updatedAt: now,
      };
    }
    actionPatch = {
      videoVariantCount: remaining.length,
    };
    return {
      ...latest,
      videoVariants: remaining,
      updatedAt: now,
    };
  });

  if (!saved) {
    throw new Error("White paper report not found");
  }

  const retained = collectRetainedAssetIds(saved);
  const safeBlobs = Array.from(
    new Set(
      candidateBlobs
        .map(x => String(x || "").trim())
        .filter(id => id.length > 0 && !retained.has(id)),
    ),
  );
  if (safeBlobs.length > 0) {
    await Promise.all(
      safeBlobs.map(aid => store.deleteWhitePaperAssetBlob(userId, saved.id, aid).catch(() => {})),
    );
  }
  emitUserSyncEvent(userId, { type: "report_update", report: saved });
  await mirrorVideoStateToActionItem(store, userId, saved.actionItemId, actionPatch);
  return saved;
}

// ---- 11. Built-in Self-Check (`npx tsx src/services/video-studio.ts`) ------

if (import.meta.url && process.argv[1] === fileURLToPath(import.meta.url)) {
  // 1. Normalization helpers (mode, aspectRatio, narrationFormat, report ID)
  assert.equal(normalizeVideoProductionMode(undefined), "explainer");
  assert.equal(normalizeVideoProductionMode("explainer"), "explainer");
  assert.equal(normalizeVideoProductionMode("parallax"), "parallax");
  assert.equal(normalizeVideoProductionMode("2.5d"), "parallax");
  assert.equal(normalizeVideoProductionMode("25d"), "parallax");
  assert.equal(normalizeVideoProductionMode("depth"), "parallax");
  assert.equal(normalizeVideoProductionMode("multiplane"), "parallax");
  assert.equal(normalizeVideoProductionMode("layered"), "parallax");
  assert.equal(normalizeVideoProductionMode("cinematic"), "cinematic");
  assert.equal(normalizeVideoProductionMode("VEO"), "cinematic");
  assert.equal(normalizeVideoProductionMode("documentary"), "cinematic");

  assert.equal(normalizeVideoAspectRatio(undefined), "landscape");
  assert.equal(normalizeVideoAspectRatio("16:9"), "landscape");
  assert.equal(normalizeVideoAspectRatio("portrait"), "portrait");
  assert.equal(normalizeVideoAspectRatio("9:16"), "portrait");
  assert.equal(normalizeVideoAspectRatio("vertical"), "portrait");

  assert.equal(normalizeVideoNarrationFormat(undefined, "explainer"), "two_host");
  assert.equal(normalizeVideoNarrationFormat(undefined, "parallax"), "two_host");
  assert.equal(normalizeVideoNarrationFormat(undefined, "cinematic"), "narrator");
  assert.equal(normalizeVideoNarrationFormat("two_host", "cinematic"), "two_host");
  assert.equal(normalizeVideoNarrationFormat("narrator", "explainer"), "narrator");
  assert.equal(normalizeVideoNarrationFormat("narrator", "parallax"), "narrator");
  assert.equal(normalizeVideoNarrationFormat("podcast"), "two_host");
  assert.equal(normalizeVideoNarrationFormat("solo"), "narrator");

  const vidShort = briefVideoReportIdForItem("item_42-xyz");
  assert.equal(vidShort, "wp_vid_item_42-xyz");
  const vidLong = briefVideoReportIdForItem("x".repeat(100));
  assert.ok(vidLong.startsWith("wp_vid_") && vidLong.length <= 64);

  // 2. Clause-aware caption splitting (zero dangling "and" / "the" / "of" / "to" / "with" endings!)
  const sampleSpeech =
    "Global grid battery storage surged 68 percent in 2025, and utility operators added 178 gigawatt-hours across major power markets. Meanwhile, turnkey LFP pack costs fell below 78 dollars per kilowatt-hour — unlocking sub-four-year paybacks for commercial fleets and regional utilities.";
  const chunks = splitCaptionChunksClauseAware(sampleSpeech, 18.0);
  assert.ok(chunks.length >= 2 && chunks.length <= 5, `expected 2-5 chunks, got ${chunks.length}`);
  assert.equal(chunks[0].startOffset, 0);
  assert.equal(chunks[chunks.length - 1].endOffset, 18.0);
  const forbiddenEnd = new Set(["and", "or", "but", "the", "a", "an", "of", "to", "in", "for", "with", "that", "which"]);
  for (const ch of chunks) {
    const words = ch.text.split(/\s+/);
    const lastBare = normalizeWordToken(words[words.length - 1]);
    assert.ok(
      !forbiddenEnd.has(lastBare),
      `Chunk must NEVER end on dangling word "${lastBare}": "${ch.text}"`,
    );
    assert.ok(ch.endOffset > ch.startOffset);
  }
  // Stress-test run-on sentence with NO punctuation where index 13 would land directly on "and" / "the" / "of"
  const runOn =
    "Grid operators rapidly scale clean dispatchable storage resources across western states and the federal regulators of transmission corridors monitor the interconnection queues in every regional market";
  const runOnChunks = splitCaptionChunksClauseAware(runOn, 12.0);
  assert.ok(runOnChunks.length >= 2);
  for (const ch of runOnChunks) {
    const words = ch.text.split(/\s+/);
    const lastBare = normalizeWordToken(words[words.length - 1]);
    assert.ok(!forbiddenEnd.has(lastBare), `Run-on chunk ended on dangling word "${lastBare}": "${ch.text}"`);
  }

  // 3. SRT & WebVTT subtitle formatting + exact xfade chapter timing math
  const sampleCues: SubtitleCue[] = [
    { start: 0, end: 3.45, text: "Battery storage surged 68 percent in 2025.", speaker: "Host" },
    { start: 3.5, end: 7.125, text: "Turnkey LFP prices hit record lows.", speaker: "Cohost" },
  ];
  const srt = buildSrtSubtitles(sampleCues);
  assert.ok(srt.includes("1\n00:00:00,000 --> 00:00:03,450\nHost: Battery storage surged 68 percent in 2025."));
  assert.ok(srt.includes("2\n00:00:03,500 --> 00:00:07,125\nCohost: Turnkey LFP prices hit record lows."));

  const vtt = buildWebVttSubtitles(sampleCues);
  assert.ok(vtt.startsWith("WEBVTT\n\n"), "WebVTT must begin with WEBVTT header");
  assert.ok(vtt.includes("00:00:00.000 --> 00:00:03.450\nHost: Battery storage surged 68 percent in 2025."));
  assert.ok(vtt.includes("00:00:03.500 --> 00:00:07.125\nCohost: Turnkey LFP prices hit record lows."));
  assert.ok(!vtt.includes("00:00:00,000"), "WebVTT must use dot milliseconds, never SRT commas");
  assert.equal(buildWebVttSubtitles([]), "");

  // 3b. computeVideoChapters across 6 clips with xfade overlap (both audio-compensated & uniform durations)
  const sixClipChapters = computeVideoChapters(
    [
      { title: "The Inflection Point", kicker: "OPENING", durationSec: 10.45 },
      { title: "Cost Curve Collapse", kicker: "DATA", durationSec: 12.45 },
      { title: "Regional Deployments", kicker: "MARKETS", durationSec: 8.45 },
      { title: "Grid Resilience", kicker: "OPERATIONS", durationSec: 11.45 },
      { title: "Supply Chain Shift", kicker: "SUPPLY", durationSec: 9.45 },
      { title: "Strategic Playbook", kicker: "TAKEAWAY", durationSec: 10.55 },
    ],
    XFADE_DURATION_SEC,
  );
  assert.equal(sixClipChapters.length, 6);
  assert.deepEqual(
    sixClipChapters.map(c => [c.index, c.startSeconds, c.endSeconds]),
    [
      [0, 0, 10],
      [1, 10, 22],
      [2, 22, 30],
      [3, 30, 41],
      [4, 41, 50],
      [5, 50, 60.6],
    ],
  );
  assert.equal(sixClipChapters[0].kicker, "OPENING");
  assert.equal(sixClipChapters[5].title, "Strategic Playbook");

  const uniformSix = computeVideoChapters(
    Array.from({ length: 6 }, (_, i) => ({ title: `Scene ${i + 1}`, durationSec: 10.0 })),
    XFADE_DURATION_SEC,
  );
  assert.equal(uniformSix[0].startSeconds, 0);
  // 6 * 10.0 - 5 * 0.45 = 57.75 -> rounds cleanly to 57.8
  assert.equal(uniformSix[5].endSeconds, 57.8);
  for (let i = 0; i < 5; i++) {
    assert.equal(uniformSix[i].endSeconds, uniformSix[i + 1].startSeconds, "Chapters must tile contiguously");
  }
  assert.deepEqual(computeVideoChapters([], XFADE_DURATION_SEC), []);

  // 4. renderVideoSceneSvg across light & dark themes, landscape (1920x1080) & portrait (1080x1920),
  //    artwork cutout window, locked safe margins (88/56/150), and embedded vector chart SVG!
  const testChartSpec: PublicationChartSpec = {
    kind: "horizontalBar",
    title: "2025 Grid Storage Additions",
    subtitle: "Utility-scale commissioned capacity",
    unit: "GWh",
    points: [
      { label: "North America", value: 64, highlight: true },
      { label: "Asia-Pacific", value: 82 },
      { label: "Europe", value: 32 },
    ],
    sourceNote: "Sources: iea.org · bnef.com",
  };
  const artworkScene: VideoExplainerScene = {
    id: "s1",
    index: 1,
    kicker: "EXECUTIVE BRIEF",
    headline: "Global Grid Storage Hits an Inflection Point",
    subtitle: "Utility battery deployments jumped 68% in 2025 as LFP turnkey pack costs reached historic lows.",
    layout: "stat",
    stat: { value: "178 GWh", label: "Commissioned Utility Capacity", note: "Up 68% YoY worldwide" },
    bullets: [
      { label: "Fast Payback", text: "Sub-4-year payback unlocks rapid commercial adoption." },
      { label: "Grid Resilience", text: "Four-hour systems absorb evening solar ramp peaks cleanly." },
    ],
    hasArtworkWindow: true,
    turns: [{ speaker: "Host", text: "Battery storage crossed 178 gigawatt-hours." }],
    narration: "Battery storage crossed 178 gigawatt-hours.",
  };
  const chartScene: VideoExplainerScene = {
    id: "s2",
    index: 2,
    kicker: "BY THE NUMBERS",
    headline: "Regional Utility Storage Breakdown",
    subtitle: "Asia-Pacific and North America lead global grid-scale capacity additions.",
    layout: "chart",
    chartSpec: testChartSpec,
    stat: { value: "$78/kWh", label: "2026 LFP Turnkey Pack", note: "Down 24% since 2024" },
    bullets: [{ label: "Cost Floor", text: "Cell oversupply compressed turnkey hardware costs across major tenders." }],
    hasArtworkWindow: false,
    turns: [{ speaker: "Host", text: "Asia-Pacific leads at 82 gigawatt-hours." }],
    narration: "Asia-Pacific leads at 82 gigawatt-hours.",
  };

  for (const themeId of ["editorial_magazine", "eclipse_dark", "vintage_blueprint"]) {
    const pal = resolveVideoPalette("editorial", undefined, themeId);
    for (const ar of ["landscape", "portrait"] as const) {
      const { width, height } = getVideoCanvasSize(ar);
      const artSvg = renderVideoSceneSvg({
        scene: artworkScene,
        totalScenes: 6,
        aspectRatio: ar,
        palette: pal,
        style: "editorial",
        footerSourceLine: "Sources: iea.org · reuters.com",
      });
      assert.ok(artSvg.startsWith(`<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ${width} ${height}"`));
      assert.ok(artSvg.trim().endsWith("</svg>"));
      assert.ok(artSvg.includes(`fill-rule="evenodd"`), `${themeId}/${ar} artwork scene must punch transparent window cutout`);
      assert.ok(artSvg.includes(`x="${SAFE_MARGIN_X}"`), `${themeId}/${ar} must respect 88px left safe margin`);
      assert.ok(artSvg.includes("178 GWh"), `${themeId}/${ar} must include hero stat`);
      assert.ok(!artSvg.includes("01 / 06"), `${themeId}/${ar} must NEVER stamp scene/page counters on video frames`);
      assert.ok(!artSvg.includes(pal.themeName), `${themeId}/${ar} must NEVER stamp visual style/theme names on video frames`);

      const chartSvg = renderVideoSceneSvg({
        scene: chartScene,
        totalScenes: 6,
        aspectRatio: ar,
        palette: pal,
        style: "editorial",
        footerSourceLine: "Sources: iea.org · reuters.com",
      });
      assert.ok(chartSvg.startsWith(`<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ${width} ${height}"`));
      assert.ok(chartSvg.trim().endsWith("</svg>"));
      assert.ok(chartSvg.includes(`viewBox="0 0 920 520"`), `${themeId}/${ar} must embed publication chart SVG`);
      assert.ok(chartSvg.includes("North America") && chartSvg.includes("82 GWh"));
      assert.ok(!chartSvg.includes("02 / 06") && !chartSvg.includes(pal.themeName), `${themeId}/${ar} chart scene must NEVER render page counters or theme names`);
      if (pal.isDark) {
        assert.ok(chartSvg.includes(pal.canvasBgHex), `${themeId} dark chart slide must use dark canvas`);
        assert.ok(!chartSvg.includes(`fill="#F8FAFC"`), `${themeId} dark chart must remap light cardBg`);
      }
    }
  }

  // Also verify cinematic data plate, lower-third & caption pill SVG renderers
  const darkPal = resolveVideoPalette("technical", undefined, "eclipse_dark");
  const plateSvg = renderCinematicDataPlateSvg({
    segment: {
      id: "c2",
      index: 2,
      kind: "data_plate",
      kicker: "SCORECARD",
      headline: "Grid Storage Scorecard",
      subtitle: "Comparing leading battery chemistries.",
      kpis: [
        { value: "68%", label: "YoY Growth", note: "2025 record" },
        { value: "$78/kWh", label: "LFP Pack", note: "Turnkey benchmark" },
        { value: "3.8 yrs", label: "Payback", note: "Commercial median" },
      ],
      tableColumns: ["CHEMISTRY", "PACK COST", "CYCLE LIFE", "VERDICT"],
      tableRows: [
        { entity: "LFP", metricA: "$78/kWh", metricB: "6,000+", verdict: "Grid standard", highlight: true },
        { entity: "Sodium-Ion", metricA: "$65/kWh", metricB: "4,000", verdict: "Emerging cold-climate" },
      ],
      turns: [],
      narration: "",
    },
    totalSegments: 5,
    aspectRatio: "landscape",
    palette: darkPal,
    style: "technical",
  });
  assert.ok(plateSvg.startsWith("<svg ") && plateSvg.includes("LFP") && plateSvg.includes("$78/kWh") && plateSvg.endsWith("</svg>"));

  const ltSvg = renderCinematicLowerThirdSvg({
    kicker: "OPENING SIGNAL",
    headline: "The Battery Inflection",
    badge: "EXECUTIVE FILM",
    aspectRatio: "landscape",
    palette: darkPal,
  });
  assert.ok(ltSvg.startsWith("<svg ") && ltSvg.includes("EXECUTIVE FILM") && ltSvg.endsWith("</svg>"));

  const capSvg = renderCaptionPillSvg({
    text: "Utility storage jumped 68 percent in 2025.",
    speaker: "Host",
    aspectRatio: "portrait",
    palette: darkPal,
  });
  assert.ok(capSvg.startsWith("<svg ") && capSvg.includes("HOST") && capSvg.endsWith("</svg>"));

  // 4b. 2.5D Multi-Plane Parallax Cover SVG + Static Loop Filter & Clip Filter Builders (PERF-1)
  const expectedLoop30 = `loop=loop=-1:size=1:start=0,settb=1/${VIDEO_FPS},setpts=N`;
  const expectedPlateLoop = `loop=loop=-1:size=1:start=0,settb=1/${VIDEO_TIMESCALE},setpts=N*(${VIDEO_TIMESCALE}/${VIDEO_FPS})`;
  assert.equal(staticLoopFilter(VIDEO_FPS), expectedLoop30);
  assert.equal(staticLoopFilter(VIDEO_FPS, VIDEO_TIMESCALE), expectedPlateLoop);

  const findSeg = (fc: string, outLabel: string): string => {
    const seg = fc.split(";").find(s => s.endsWith(`[${outLabel}]`));
    assert.ok(seg, `Missing [${outLabel}] segment in "${fc}"`);
    return seg;
  };
  const assertStaticLoopChain = (
    chain: string,
    loopExpr: string,
    fmt: "rgba" | "yuv420p",
    opts?: { scaleCrop?: boolean; fadeIn?: boolean; fadeOut?: boolean; label?: string },
  ) => {
    const lbl = opts?.label ?? chain;
    const loopIdx = chain.indexOf(loopExpr);
    assert.ok(loopIdx >= 0, `${lbl}: missing "${loopExpr}"`);
    const fmtIdx = chain.indexOf(`format=${fmt}`);
    assert.ok(fmtIdx >= 0 && fmtIdx < loopIdx, `${lbl}: format=${fmt} must precede loop`);
    if (opts?.scaleCrop) {
      const sIdx = chain.indexOf("scale=");
      const cIdx = chain.indexOf("crop=");
      assert.ok(sIdx >= 0 && sIdx < loopIdx && cIdx >= 0 && cIdx < loopIdx, `${lbl}: scale+crop must precede loop`);
    }
    const loopEnd = loopIdx + loopExpr.length;
    if (opts?.fadeIn) assert.ok(chain.indexOf("fade=t=in:") >= loopEnd, `${lbl}: fade=t=in must follow loop+setpts`);
    if (opts?.fadeOut) assert.ok(chain.indexOf("fade=t=out:") >= loopEnd, `${lbl}: fade=t=out must follow loop+setpts`);
  };
  // Negative controls: loop ahead of scale/crop/format or fade before loop must fail
  assert.throws(() => assertStaticLoopChain(`[1:v]${expectedLoop30},scale=1920:1080,crop=1920:1080,format=rgba[zscene]`, expectedLoop30, "rgba", { scaleCrop: true }));
  assert.throws(() => assertStaticLoopChain(`[2:v]format=rgba,fade=t=in:st=0.20:d=0.45:alpha=1,${expectedLoop30}[title]`, expectedLoop30, "rgba", { fadeIn: true }));

  for (const ar of ["landscape", "portrait"] as const) {
    const { width, height } = getVideoCanvasSize(ar);
    const coverSvg = renderParallaxCoverOverlaySvg({
      kicker: "EXECUTIVE BRIEF",
      title: "Global Grid Storage Hits an Inflection Point",
      subtitle: "Utility battery deployments surged 68% in 2025 as turnkey LFP costs hit record lows.",
      aspectRatio: ar,
      palette: darkPal,
    });
    assert.ok(coverSvg.startsWith(`<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ${width} ${height}"`));
    assert.ok(coverSvg.endsWith("</svg>"));
    assert.ok(!coverSvg.includes(`<rect x="0" y="0" width="${width}" height="${height}"`), `${ar} parallax cover SVG must have NO full-canvas opaque background rect`);
    assert.ok(coverSvg.includes("parallaxCoverShadow") && coverSvg.includes("EXECUTIVE BRIEF"));

    const coverFilter = buildParallaxCoverFilterComplex({
      aspectRatio: ar,
      durationSec: 10.45,
      hasMid: true,
      hasNear: true,
      sceneIndex: 0,
    });
    assert.ok(!coverFilter.includes("zoompan"), "Parallax cover filter must NEVER use zoompan");
    assert.ok(coverFilter.includes("[zscene]") && coverFilter.includes("[title]") && coverFilter.includes("[zmid]") && coverFilter.includes("[znear]"));
    for (const lbl of ["zscene", "zmid", "znear"] as const) {
      assertStaticLoopChain(findSeg(coverFilter, lbl), expectedLoop30, "rgba", { scaleCrop: true, label: `cover/${ar}/${lbl}` });
    }
    const titleSeg = findSeg(coverFilter, "title");
    assertStaticLoopChain(titleSeg, expectedLoop30, "rgba", { fadeIn: true, label: `cover/${ar}/title` });
    assert.ok(titleSeg.includes("fade=t=in:st=0.20:d=0.45:alpha=1"));
    assert.ok(coverFilter.includes(`fps=${VIDEO_FPS},format=yuv420p,settb=1/${VIDEO_TIMESCALE}[vout]`));
    // Verify strict Z-sandwich ordering: zscene -> title -> zmid -> znear
    const idxSceneOv = coverFilter.indexOf("[canvas][zscene]overlay=");
    const idxTitleOv = coverFilter.indexOf("[s0][title]overlay=");
    const idxMidOv = coverFilter.indexOf("[s1][zmid]overlay=");
    const idxNearOv = coverFilter.indexOf("[s2][znear]overlay=");
    assert.ok(idxSceneOv >= 0 && idxTitleOv > idxSceneOv && idxMidOv > idxTitleOv && idxNearOv > idxMidOv, "Cover Z-sandwich order must be z-scene -> title -> z-mid -> z-near");
    // Verify distinct parallax drift speeds (1.0x < 2.2x < 3.8x)
    const driftMatches = [...coverFilter.matchAll(/overlay=x='-4-(\d+)\*min\(1\\,t\/10\.450\)'/g)].map(m => Number(m[1]));
    assert.equal(driftMatches.length, 3, `Expected 3 distinct parallax drift layers on cover (${ar})`);
    assert.ok(driftMatches[0] < driftMatches[1] && driftMatches[1] < driftMatches[2], `Cover drift rates must increase monotonically: ${driftMatches.join(" < ")}`);

    // Partial planes (near only, no mid) must remap input index [3:v] cleanly
    const coverNearOnly = buildParallaxCoverFilterComplex({
      aspectRatio: ar,
      durationSec: 8.5,
      hasMid: false,
      hasNear: true,
      sceneIndex: 0,
    });
    assert.ok(!coverNearOnly.includes("[zmid]") && coverNearOnly.includes("[3:v]") && coverNearOnly.includes("[s1][znear]overlay="));
    assertStaticLoopChain(findSeg(coverNearOnly, "znear"), expectedLoop30, "rgba", { scaleCrop: true, label: `cover-near/${ar}` });

    const winFilter = buildExplainerParallaxFilterComplex({
      aspectRatio: ar,
      durationSec: 12.0,
      hasMid: true,
      hasNear: true,
      sceneIndex: 2,
    });
    assert.ok(!winFilter.includes("zoompan"), "Explainer parallax filter must NEVER use zoompan");
    assert.ok(winFilter.includes("[wbase][zscene]overlay=") && winFilter.includes("[w0][zmid]overlay=") && winFilter.includes("[w1][znear]overlay="));
    for (const lbl of ["zscene", "zmid", "znear"] as const) {
      assertStaticLoopChain(findSeg(winFilter, lbl), expectedLoop30, "rgba", { scaleCrop: true, label: `win/${ar}/${lbl}` });
    }
    assertStaticLoopChain(findSeg(winFilter, "slide"), expectedLoop30, "rgba", { label: `win/${ar}/slide` });
    const art = getExplainerArtworkRect(ar);
    const idxWinPlace = winFilter.indexOf(`[bg][w2]overlay=x=${art.x}:y=${art.y}:shortest=1[stage]`);
    const idxSlideTop = winFilter.indexOf("[stage][slide]overlay=0:0:shortest=1");
    assert.ok(idxWinPlace > 0 && idxSlideTop > idxWinPlace, "Explainer parallax planes must sit strictly behind locked slide overlay PNG");
    const winDrifts = [...winFilter.matchAll(/overlay=x='-4-(\d+)\*min\(1\\,t\/12\.000\)'/g)].map(m => Number(m[1]));
    assert.equal(winDrifts.length, 3, `Expected 3 distinct parallax drift layers in window (${ar})`);
    assert.ok(winDrifts[0] < winDrifts[1] && winDrifts[1] < winDrifts[2], `Window drift rates must increase monotonically: ${winDrifts.join(" < ")}`);

    const winNearOnly = buildExplainerParallaxFilterComplex({
      aspectRatio: ar,
      durationSec: 9.0,
      hasMid: false,
      hasNear: true,
      sceneIndex: 2,
    });
    assert.ok(!winNearOnly.includes("[zmid]") && winNearOnly.includes("[3:v]") && winNearOnly.includes("[w0][znear]overlay="));
    assertStaticLoopChain(findSeg(winNearOnly, "znear"), expectedLoop30, "rgba", { scaleCrop: true, label: `win-near/${ar}` });
  }

  // 5. appendVideoVariant 6-variant rolling cap + blob eviction + deleteVideoVariant active fallback & full clear
  void (async () => {
    const { InMemoryStore } = await import("./firebase");
    const store = new InMemoryStore();
    const userId = "test-video-user";
    const actionItemId = "act_vid_1";
    const reportId = "wp_vid_test_1";
    const now = new Date().toISOString();

    await store.upsertActionItem({
      id: actionItemId,
      userId,
      sessionId: "sess_vid",
      kind: "searchQuery",
      title: "Grid Storage Video Test",
      notes: "Video variant self-check",
      status: "completed",
      uncertain: false,
      explicitCommand: true,
      createdAt: now,
      updatedAt: now,
    });

    let report: WhitePaperReport = {
      id: reportId,
      userId,
      actionItemId,
      query: "Grid Storage Outlook",
      title: "Grid Storage Outlook 2026",
      abstract: "Utility storage surged 68% in 2025.",
      markdown: "## Overview\nBattery storage crossed 178 GWh worldwide in 2025.",
      sources: [],
      assets: [],
      style: "editorial",
      engine: "whitepaper",
      status: "completed",
      stageLabel: "Complete",
      progressPercent: 100,
      wordCount: 20,
      estimatedReadMinutes: 1,
      videoStatus: "completed",
      videoProgress: 100,
      videoMode: "explainer",
      videoAspectRatio: "landscape",
      videoNarrationFormat: "two_host",
      videoBurnCaptions: false,
      videoStyle: "editorial",
      videoThemeId: "editorial_magazine",
      createdAt: now,
      updatedAt: now,
    };
    await store.upsertWhitePaperReport(report);

    // Append 8 variants -> verify strict MAX_VIDEO_VARIANTS = 6 rolling cap & dropped eviction (incl. VTT & chapters)
    const allDropped: VideoVariant[] = [];
    for (let i = 1; i <= 8; i++) {
      const variantChapters: VideoChapter[] = computeVideoChapters(
        [
          { title: `Chapter ${i}A`, kicker: "INTRO", durationSec: 12.45 },
          { title: `Chapter ${i}B`, kicker: "INSIGHT", durationSec: 14.55 },
        ],
        XFADE_DURATION_SEC,
      );
      const v: VideoVariant = {
        id: `vid_${i}`,
        assetId: `video-vid_${i}`,
        thumbnailAssetId: `video-thumb-vid_${i}`,
        vttAssetId: `video-vtt-vid_${i}`,
        mode: i % 2 === 0 ? "cinematic" : "explainer",
        aspectRatio: i % 3 === 0 ? "portrait" : "landscape",
        narrationFormat: i % 2 === 0 ? "narrator" : "two_host",
        burnCaptions: false,
        style: "editorial",
        visualThemeId: i % 2 === 0 ? "eclipse_dark" : "editorial_magazine",
        visualThemeName: i % 2 === 0 ? "Eclipse Dark" : "Editorial Magazine",
        title: `Video Variant ${i}`,
        durationSeconds: 60 + i,
        byteSize: 1024 * i,
        sceneCount: i % 2 === 0 ? 5 : 6,
        chapters: variantChapters,
        createdAt: new Date(Date.now() + i * 1000).toISOString(),
      };
      await store.saveWhitePaperAssetBlob(userId, reportId, {
        assetId: v.assetId,
        fileName: `${v.id}.mp4`,
        mimeType: "video/mp4",
        data: Buffer.from(`mp4-${i}`),
      });
      await store.saveWhitePaperAssetBlob(userId, reportId, {
        assetId: v.thumbnailAssetId!,
        fileName: `${v.id}.jpg`,
        mimeType: "image/jpeg",
        data: Buffer.from(`jpg-${i}`),
      });
      await store.saveWhitePaperAssetBlob(userId, reportId, {
        assetId: v.vttAssetId!,
        fileName: `${v.id}-captions.vtt`,
        mimeType: "text/vtt",
        data: Buffer.from(`WEBVTT\n\n00:00:00.000 --> 00:00:02.000\nVariant ${i}\n\n`, "utf8"),
      });

      const { nextVariants, droppedVariants } = appendVideoVariant(report, v);
      for (const dropped of droppedVariants) {
        allDropped.push(dropped);
        await store.deleteWhitePaperAssetBlob(userId, reportId, dropped.assetId);
        if (dropped.thumbnailAssetId) {
          await store.deleteWhitePaperAssetBlob(userId, reportId, dropped.thumbnailAssetId);
        }
        if (dropped.vttAssetId) {
          await store.deleteWhitePaperAssetBlob(userId, reportId, dropped.vttAssetId);
        }
      }
      report = await store.upsertWhitePaperReport({
        ...report,
        videoVariants: nextVariants,
        videoAssetId: v.assetId,
        videoThumbnailAssetId: v.thumbnailAssetId,
        videoVttAssetId: v.vttAssetId,
        videoChapters: v.chapters,
        videoMode: v.mode,
        videoAspectRatio: v.aspectRatio,
        videoThemeId: v.visualThemeId,
        videoTitle: v.title,
        videoDurationSeconds: v.durationSeconds,
      });
    }

    assert.equal(report.videoVariants?.length, MAX_VIDEO_VARIANTS);
    assert.equal(allDropped.length, 2);
    assert.equal(allDropped[0].id, "vid_1");
    assert.equal(allDropped[1].id, "vid_2");
    assert.equal(report.videoVariants?.[0].id, "vid_3");
    assert.equal(report.videoVariants?.[5].id, "vid_8");
    assert.equal(await store.getWhitePaperAssetBlob(userId, reportId, "video-vid_1"), null);
    assert.equal(await store.getWhitePaperAssetBlob(userId, reportId, "video-thumb-vid_1"), null);
    assert.equal(await store.getWhitePaperAssetBlob(userId, reportId, "video-vtt-vid_1"), null);
    assert.equal(await store.getWhitePaperAssetBlob(userId, reportId, "video-vid_2"), null);
    assert.equal(await store.getWhitePaperAssetBlob(userId, reportId, "video-vtt-vid_2"), null);
    assert.ok(await store.getWhitePaperAssetBlob(userId, reportId, "video-vid_8"));
    assert.ok(await store.getWhitePaperAssetBlob(userId, reportId, "video-vtt-vid_8"));

    // Delete active variant vid_8 -> must fall back to vid_7 (including VTT + chapters) and evict vid_8 blobs
    const afterDelActive = await deleteVideoVariant({
      store,
      userId,
      reportId,
      variantId: "vid_8",
    });
    assert.equal(afterDelActive.videoVariants?.length, 5);
    assert.equal(afterDelActive.videoAssetId, "video-vid_7");
    assert.equal(afterDelActive.videoThumbnailAssetId, "video-thumb-vid_7");
    assert.equal(afterDelActive.videoVttAssetId, "video-vtt-vid_7");
    assert.equal(afterDelActive.videoChapters?.[0]?.title, "Chapter 7A");
    assert.equal(afterDelActive.videoTitle, "Video Variant 7");
    assert.equal(afterDelActive.videoMode, "explainer");
    assert.equal(await store.getWhitePaperAssetBlob(userId, reportId, "video-vid_8"), null);
    assert.equal(await store.getWhitePaperAssetBlob(userId, reportId, "video-thumb-vid_8"), null);
    assert.equal(await store.getWhitePaperAssetBlob(userId, reportId, "video-vtt-vid_8"), null);
    assert.ok(await store.getWhitePaperAssetBlob(userId, reportId, "video-vtt-vid_7"));
    const actAfter5 = await store.getActionItem(userId, actionItemId);
    assert.equal(actAfter5?.videoVariantCount, 5);

    // Delete non-active variant vid_4 -> active vid_7 stays active, vid_4 VTT blob deleted, count drops to 4
    const afterDelNonActive = await deleteVideoVariant({
      store,
      userId,
      reportId,
      variantId: "vid_4",
    });
    assert.equal(afterDelNonActive.videoVariants?.length, 4);
    assert.equal(afterDelNonActive.videoAssetId, "video-vid_7");
    assert.equal(afterDelNonActive.videoVttAssetId, "video-vtt-vid_7");
    assert.equal(await store.getWhitePaperAssetBlob(userId, reportId, "video-vid_4"), null);
    assert.equal(await store.getWhitePaperAssetBlob(userId, reportId, "video-vtt-vid_4"), null);

    // Delete all remaining variants -> clears videoStatus, videoAssetId, videoThumbnailAssetId, videoVttAssetId, videoChapters
    for (const remId of ["vid_3", "vid_5", "vid_6", "vid_7"]) {
      await deleteVideoVariant({ store, userId, reportId, variantId: remId });
    }
    const cleared = await store.getWhitePaperReport(userId, reportId);
    assert.equal(cleared?.videoVariants?.length, 0);
    assert.equal(cleared?.videoStatus, undefined);
    assert.equal(cleared?.videoAssetId, undefined);
    assert.equal(cleared?.videoThumbnailAssetId, undefined);
    assert.equal(cleared?.videoVttAssetId, undefined);
    assert.equal(cleared?.videoChapters, undefined);
    assert.equal(await store.getWhitePaperAssetBlob(userId, reportId, "video-vtt-vid_7"), null);
    const actAfter0 = await store.getActionItem(userId, actionItemId);
    assert.equal(actAfter0?.videoVariantCount, 0);
    assert.equal(actAfter0?.videoStatus, undefined);

    // 5b. Transactional deleteVideoVariant guarantees (REL-1)
    {
      const wrapStore = (ov: Partial<Pick<DataStore, "getWhitePaperReport" | "updateWhitePaperReport" | "upsertWhitePaperReport" | "deleteWhitePaperAssetBlob">>): DataStore =>
        new Proxy(store, { get: (t, p, r) => (p in ov ? ov[p as keyof typeof ov] : typeof Reflect.get(t, p, r) === "function" ? Reflect.get(t, p, r).bind(t) : Reflect.get(t, p, r)) });
      const seedBlobs = (rid: string, ids: string[]) => Promise.all(ids.map(assetId =>
        store.saveWhitePaperAssetBlob(userId, rid, { assetId, fileName: `${assetId}.bin`, mimeType: "application/octet-stream", data: Buffer.from(assetId) }),
      ));
      const hasBlobs = (rid: string, ids: string[]) => Promise.all(ids.map(async id => (await store.getWhitePaperAssetBlob(userId, rid, id)) !== null));
      const mkVid = (id: string, over: Partial<VideoVariant> = {}): VideoVariant => ({
        id, assetId: `video-${id}`, thumbnailAssetId: `video-thumb-${id}`, vttAssetId: `video-vtt-${id}`,
        mode: "explainer", aspectRatio: "landscape", narrationFormat: "two_host", burnCaptions: false,
        style: "editorial", visualThemeId: "editorial_magazine", visualThemeName: "Editorial Magazine",
        title: `Title ${id}`, durationSeconds: 45, createdAt: now, ...over,
      });
      const mkAct = (id: string, whitePaperId: string, over: Partial<ActionItemRecord> = {}): ActionItemRecord => ({
        id, userId, sessionId: `sess_${id}`, kind: "searchQuery", title: id, notes: "", status: "completed",
        uncertain: false, explicitCommand: false, whitePaperId, createdAt: now, updatedAt: now, ...over,
      });
      const syncEvents: Array<{ type: string; id: string }> = [];
      const unsubSync = subscribeToUserSyncEvents(userId, evt => {
        if (evt.type === "report_update") syncEvents.push({ type: evt.type, id: evt.report.id });
        else if (evt.type === "action_upsert") syncEvents.push({ type: evt.type, id: evt.item.id });
      });
      try {
        // (a) Transient tx abort: 0 pre-tx reads, 0 blob deletes, 0 sync events; blobs/report/action unchanged
        const vFail = mkVid("vid_1", { durationSeconds: 50, driveUrl: "https://drive.google.com/vid1" });
        await store.upsertActionItem(mkAct("act_v_fail", "wp_v_fail", { videoStatus: "completed", videoProgress: 100, videoMode: "explainer", videoDurationSeconds: 50, videoDriveUrl: vFail.driveUrl, videoVariantCount: 1 }));
        await seedBlobs("wp_v_fail", [vFail.assetId, vFail.thumbnailAssetId!, vFail.vttAssetId!]);
        await store.upsertWhitePaperReport({ ...report, id: "wp_v_fail", actionItemId: "act_v_fail", videoStatus: "completed", videoProgress: 100, videoAssetId: vFail.assetId, videoThumbnailAssetId: vFail.thumbnailAssetId, videoVttAssetId: vFail.vttAssetId, videoVariants: [vFail] });
        let failGets = 0;
        const failDels: string[] = [];
        syncEvents.length = 0;
        const failStore = wrapStore({
          async getWhitePaperReport(uid, rid) { failGets++; return store.getWhitePaperReport(uid, rid); },
          async updateWhitePaperReport(uid, rid, mutator) { const cur = await store.getWhitePaperReport(uid, rid); if (cur) mutator(cur); throw new Error("ABORTED: transient tx error"); },
          async deleteWhitePaperAssetBlob(uid, rid, aid) { failDels.push(aid); return store.deleteWhitePaperAssetBlob(uid, rid, aid); },
        });
        await assert.rejects(() => deleteVideoVariant({ store: failStore, userId, reportId: "wp_v_fail", variantId: "vid_1" }), /ABORTED: transient tx error/);
        assert.deepEqual([failGets, failDels.length, syncEvents.length], [0, 0, 0]);
        assert.deepEqual(await hasBlobs("wp_v_fail", [vFail.assetId, vFail.thumbnailAssetId!, vFail.vttAssetId!]), [true, true, true]);
        assert.equal((await store.getWhitePaperReport(userId, "wp_v_fail"))?.videoVariants?.length, 1);
        assert.equal((await store.getActionItem(userId, "act_v_fail"))?.videoVariantCount, 1);

        // (b) Concurrently deleted report (null commit): rejects /not found/i, 0 upserts/deletes/events, preserves blobs/action
        const vMid = mkVid("vid_mid");
        await store.upsertActionItem(mkAct("act_v_null", "wp_v_null_mid", { videoStatus: "completed", videoVariantCount: 1 }));
        await seedBlobs("wp_v_null_missing", ["orphan-vid-mp4"]);
        await seedBlobs("wp_v_null_mid", [vMid.assetId, vMid.thumbnailAssetId!, vMid.vttAssetId!]);
        await store.upsertWhitePaperReport({ ...report, id: "wp_v_null_mid", actionItemId: "act_v_null", videoStatus: "completed", videoAssetId: vMid.assetId, videoVariants: [vMid] });
        let nullUpserts = 0;
        const nullDels: string[] = [];
        syncEvents.length = 0;
        const nullStore = wrapStore({
          async updateWhitePaperReport(uid, rid, mutator) { const cur = await store.getWhitePaperReport(uid, rid); if (cur) mutator(cur); return null; },
          async upsertWhitePaperReport(rep) { nullUpserts++; return store.upsertWhitePaperReport(rep); },
          async deleteWhitePaperAssetBlob(uid, rid, aid) { nullDels.push(aid); return store.deleteWhitePaperAssetBlob(uid, rid, aid); },
        });
        await assert.rejects(() => deleteVideoVariant({ store: nullStore, userId, reportId: "wp_v_null_missing", variantId: "vid_1" }), /not found/i);
        await assert.rejects(() => deleteVideoVariant({ store: nullStore, userId, reportId: "wp_v_null_mid", variantId: "vid_mid" }), /not found/i);
        assert.deepEqual([nullUpserts, nullDels.length, syncEvents.length, await store.getWhitePaperReport(userId, "wp_v_null_missing")], [0, 0, 0, null]);
        assert.equal((await store.getActionItem(userId, "act_v_null"))?.videoVariantCount, 1);
        assert.deepEqual([...await hasBlobs("wp_v_null_missing", ["orphan-vid-mp4"]), ...await hasBlobs("wp_v_null_mid", [vMid.assetId, vMid.thumbnailAssetId!, vMid.vttAssetId!])], [true, true, true, true]);

        // (c1) Concurrent target removal throws /variant not found/i with 0 blob deletes and 0 events
        const vGone = mkVid("vid_gone"), vKeep = mkVid("vid_keep");
        await seedBlobs("wp_v_gone", [vGone.assetId, vGone.thumbnailAssetId!, vGone.vttAssetId!, vKeep.assetId]);
        await store.upsertWhitePaperReport({ ...report, id: "wp_v_gone", actionItemId: "", videoStatus: "completed", videoAssetId: vKeep.assetId, videoVariants: [vGone, vKeep] });
        const goneDels: string[] = [];
        let injGone = false;
        syncEvents.length = 0;
        const concGoneStore = wrapStore({
          async updateWhitePaperReport(uid, rid, mutator) {
            if (!injGone && rid === "wp_v_gone") {
              injGone = true;
              await store.updateWhitePaperReport(uid, rid, cur => ({ ...cur, videoVariants: (cur.videoVariants || []).filter(v => v.id !== "vid_gone") }));
            }
            return store.updateWhitePaperReport(uid, rid, mutator);
          },
          async deleteWhitePaperAssetBlob(uid, rid, aid) { goneDels.push(aid); return store.deleteWhitePaperAssetBlob(uid, rid, aid); },
        });
        await assert.rejects(() => deleteVideoVariant({ store: concGoneStore, userId, reportId: "wp_v_gone", variantId: "vid_gone" }), /variant not found/i);
        assert.deepEqual([goneDels.length, syncEvents.length], [0, 0]);
        assert.deepEqual(await hasBlobs("wp_v_gone", [vGone.assetId, vGone.thumbnailAssetId!, vGone.vttAssetId!, vKeep.assetId]), [true, true, true, true]);

        // (c2) Concurrent sibling append before deleting legacy-main preserves new sibling & updates fallback metadata
        const vSib = mkVid("vid_sib", { mode: "parallax", durationSeconds: 82 });
        await store.upsertActionItem(mkAct("act_v_sib", "wp_v_sib", { videoStatus: "completed", videoVariantCount: 1 }));
        await seedBlobs("wp_v_sib", [VIDEO_ASSET_ID, vSib.assetId, vSib.thumbnailAssetId!, vSib.vttAssetId!]);
        await store.upsertWhitePaperReport({ ...report, id: "wp_v_sib", actionItemId: "act_v_sib", videoStatus: "completed", videoAssetId: VIDEO_ASSET_ID, videoThumbnailAssetId: undefined, videoVttAssetId: undefined, videoVariants: undefined });
        let injSib = false;
        const concSibStore = wrapStore({
          async updateWhitePaperReport(uid, rid, mutator) {
            if (!injSib && rid === "wp_v_sib") {
              injSib = true;
              await store.updateWhitePaperReport(uid, rid, cur => ({ ...cur, videoVariants: appendVideoVariant(cur, vSib).nextVariants }));
            }
            return store.updateWhitePaperReport(uid, rid, mutator);
          },
        });
        const afterSib = await deleteVideoVariant({ store: concSibStore, userId, reportId: "wp_v_sib", variantId: "legacy-main" });
        assert.deepEqual([afterSib.videoVariants?.map(v => v.id), afterSib.videoAssetId, afterSib.videoStatus], [["vid_sib"], vSib.assetId, "completed"]);
        assert.deepEqual(await hasBlobs("wp_v_sib", [VIDEO_ASSET_ID, vSib.assetId, vSib.thumbnailAssetId!, vSib.vttAssetId!]), [false, true, true, true]);
        assert.equal((await store.getActionItem(userId, "act_v_sib"))?.videoVariantCount, 1);

        // (c3) Retained-asset filtering protects blobs referenced by remaining variants, saved.assets, and saved.userSources
        const vS1 = mkVid("vid_s1", { assetId: "vid-s1-unique", thumbnailAssetId: "shared-vid-rem-thumb", vttAssetId: "shared-vid-asset-vtt" });
        const vS2 = mkVid("vid_s2", { assetId: "shared-vid-src-mp4", thumbnailAssetId: "vid-s2-unique", vttAssetId: undefined });
        const vSRem = mkVid("vid_srem", { assetId: "vid-srem-mp4", thumbnailAssetId: "shared-vid-rem-thumb", vttAssetId: "vid-srem-vtt" });
        await seedBlobs("wp_v_shared", ["vid-s1-unique", "shared-vid-rem-thumb", "shared-vid-asset-vtt", "shared-vid-src-mp4", "vid-s2-unique", "vid-srem-mp4", "vid-srem-vtt"]);
        await store.upsertWhitePaperReport({
          ...report, id: "wp_v_shared", actionItemId: "", videoStatus: "completed", videoAssetId: vSRem.assetId, videoVariants: [vS1, vS2, vSRem],
          assets: [{ id: "shared-vid-asset-vtt", kind: "chart", title: "Fig", caption: "C", fileName: "f.vtt", mimeType: "text/vtt", createdAt: now }],
          userSources: [{ id: "src_v1", kind: "text", title: "Src", summary: "S", extractedExcerpt: "E", wordCount: 5, blobAssetId: "shared-vid-src-mp4", addedAt: now }],
        });
        await deleteVideoVariant({ store, userId, reportId: "wp_v_shared", variantId: "vid_s1" });
        assert.deepEqual(await hasBlobs("wp_v_shared", ["vid-s1-unique", "shared-vid-rem-thumb", "shared-vid-asset-vtt"]), [false, true, true]);
        await deleteVideoVariant({ store, userId, reportId: "wp_v_shared", variantId: "vid_s2" });
        assert.deepEqual(await hasBlobs("wp_v_shared", ["vid-s2-unique", "shared-vid-src-mp4", "vid-srem-mp4"]), [false, true, true]);

        // (d) 2-attempt Firestore tx retry resets candidateBlobs & actionPatch
        const vA1 = mkVid("vid_retry", { assetId: "vr-a1", thumbnailAssetId: "vr-t1", vttAssetId: "vr-v1", mode: "explainer", durationSeconds: 30, driveUrl: "https://drive.google.com/a1" });
        const vA2 = mkVid("vid_retry", { assetId: "vr-a2", thumbnailAssetId: "vr-t2", vttAssetId: "vr-v2", mode: "explainer", durationSeconds: 40 });
        const vKeep2 = mkVid("vid_keep_a2", { assetId: "vk-a2", thumbnailAssetId: "vk-t2", vttAssetId: "vk-v2", mode: "parallax", durationSeconds: 75, driveUrl: "https://drive.google.com/keep-a2" });
        await store.upsertActionItem(mkAct("act_v_retry", "wp_v_retry", { videoStatus: "completed", videoProgress: 100, videoMode: "explainer", videoDurationSeconds: 30, videoDriveUrl: vA1.driveUrl, videoVariantCount: 1 }));
        await seedBlobs("wp_v_retry", ["vr-a1", "vr-t1", "vr-v1", "vr-a2", "vr-t2", "vr-v2", "vk-a2", "vk-t2", "vk-v2"]);
        await store.upsertWhitePaperReport({ ...report, id: "wp_v_retry", actionItemId: "act_v_retry", videoStatus: "completed", videoProgress: 100, videoAssetId: vA1.assetId, videoThumbnailAssetId: vA1.thumbnailAssetId, videoVttAssetId: vA1.vttAssetId, videoVariants: [vA1] });
        const retryDels: string[] = [];
        syncEvents.length = 0;
        const retryStore = wrapStore({
          async updateWhitePaperReport(uid, rid, mutator) {
            const snap1 = await store.getWhitePaperReport(uid, rid);
            assert.ok(snap1);
            mutator(snap1); // aborted attempt 1 sees [vA1] (last-variant clear + a1 blobs)
            await store.updateWhitePaperReport(uid, rid, cur => ({ ...cur, videoAssetId: vA2.assetId, videoThumbnailAssetId: vA2.thumbnailAssetId, videoVttAssetId: vA2.vttAssetId, videoVariants: [vA2, vKeep2] }));
            return store.updateWhitePaperReport(uid, rid, mutator); // committed attempt 2 deletes only a2 blobs & mirrors vKeep2
          },
          async deleteWhitePaperAssetBlob(uid, rid, aid) { retryDels.push(aid); return store.deleteWhitePaperAssetBlob(uid, rid, aid); },
        });
        const afterRetry = await deleteVideoVariant({ store: retryStore, userId, reportId: "wp_v_retry", variantId: "vid_retry" });
        assert.deepEqual([afterRetry.videoVariants?.map(v => v.id), afterRetry.videoAssetId], [["vid_keep_a2"], vKeep2.assetId]);
        assert.deepEqual([...retryDels].sort(), ["vr-a2", "vr-t2", "vr-v2"]);
        assert.deepEqual(await hasBlobs("wp_v_retry", ["vr-a1", "vr-t1", "vr-v1", "vr-a2", "vr-t2", "vr-v2", "vk-a2"]), [true, true, true, false, false, false, true]);
        const actRetry = await store.getActionItem(userId, "act_v_retry");
        assert.deepEqual([actRetry?.videoStatus, actRetry?.videoProgress, actRetry?.videoMode, actRetry?.videoDurationSeconds, actRetry?.videoDriveUrl, actRetry?.videoVariantCount], ["completed", 100, "parallax", 75, "https://drive.google.com/keep-a2", 1]);
        assert.ok(syncEvents.some(e => e.type === "report_update" && e.id === "wp_v_retry"));
      } finally {
        unsubSync();
      }
    }

    // 6. PERF-1: Cache-hit probe must use openWhitePaperAssetStream without downloading full MP4 blob
    {
      const probeReportId = "wp_vid_cache_probe";
      await store.upsertWhitePaperReport({
        ...report,
        id: probeReportId,
        status: "completed",
        videoStatus: "completed",
        videoMode: "explainer",
        videoAspectRatio: "landscape",
        videoNarrationFormat: "two_host",
        videoBurnCaptions: true,
        videoThemeId: "editorial_magazine",
        videoAssetId: "video-probe-v1",
        videoVariants: [
          {
            id: "probe_v1",
            assetId: "video-probe-v1",
            mode: "explainer",
            aspectRatio: "landscape",
            narrationFormat: "two_host",
            burnCaptions: true,
            style: "editorial",
            visualThemeId: "editorial_magazine",
            visualThemeName: "Editorial Magazine",
            title: "Cached Explainer",
            durationSeconds: 45,
            createdAt: now,
          },
        ],
      });
      await store.saveWhitePaperAssetBlob(userId, probeReportId, {
        assetId: "video-probe-v1",
        fileName: "cached.mp4",
        mimeType: "video/mp4",
        data: Buffer.from("fake-mp4-bytes"),
      });
      let blobReads = 0;
      let streamProbes = 0;
      const spiedStore: DataStore = Object.assign(Object.create(Object.getPrototypeOf(store)), store, {
        getWhitePaperAssetBlob: async (uid: string, rid: string, aid: string) => {
          blobReads++;
          return store.getWhitePaperAssetBlob(uid, rid, aid);
        },
        openWhitePaperAssetStream: async (uid: string, rid: string, aid: string) => {
          streamProbes++;
          return store.openWhitePaperAssetStream(uid, rid, aid);
        },
      });
      const cachedRes = await startWhitePaperVideo({
        store: spiedStore,
        userId,
        reportId: probeReportId,
        mode: "explainer",
        aspectRatio: "landscape",
        narrationFormat: "two_host",
        burnCaptions: true,
        visualTheme: "editorial_magazine",
      });
      assert.equal(cachedRes.videoAssetId, "video-probe-v1");
      assert.equal(streamProbes, 1, "Video cache-hit probe must use openWhitePaperAssetStream");
      assert.equal(blobReads, 0, "Video cache-hit probe must NOT download full blob via getWhitePaperAssetBlob");
    }

    // 7. refineWhitePaperVideo validation guards (404 not found, 409 incomplete report, short instructions)
    await assert.rejects(
      () => refineWhitePaperVideo({ store, userId, reportId: "wp_missing", instructions: "Make it punchier" }),
      /not found/i,
    );
    await assert.rejects(
      () => refineWhitePaperVideo({ store, userId, reportId, instructions: "ok" }),
      /specify how you want to refine/i,
    );
    await store.upsertWhitePaperReport({ ...report, id: "wp_writing", status: "writing" });
    await assert.rejects(
      () => refineWhitePaperVideo({ store, userId, reportId: "wp_writing", instructions: "Add stronger closing takeaway" }),
      /wait until/i,
    );

    // 7. formatFfmpegFailure & real 6-clip mixed-SAR chunked stitchVideoClipsWithXfade E2E verification
    const formattedErr = formatFfmpegFailure("stitch-xfade", {
      code: 1,
      stderr: "ffmpeg version 6.1\n[Parsed_xfade_0] First input link main timebase 1/30000 do not match\nError reinitializing filters!",
    });
    assert.ok(formattedErr.includes("First input link main timebase") && !formattedErr.includes("ffmpeg version"), "formatFfmpegFailure must surface actual stderr tail");

    const stitchTmp = await fs.mkdtemp(path.join(os.tmpdir(), "meeker-vid-stitch-check-"));
    try {
      const mixedClips: string[] = [];
      for (let i = 0; i < 6; i++) {
        const clipPath = path.join(stitchTmp, `s_${i}.mp4`);
        // Alternate SAR=1:1 lavfi clips with SAR=0:1 / different-size clips to prove normalization + >4 chunking!
        const vf = i % 2 === 0
          ? "setsar=1,format=yuv420p,settb=1/30000"
          : "scale=640:360,setsar=0,format=yuv420p";
        await runFfmpeg(`selfcheck-gen-${i}`, [
          "-y", "-f", "lavfi", "-i", `color=c=0x${i % 2 === 0 ? "112233" : "334455"}:s=640x360:r=30:d=1.2`,
          "-vf", vf, "-r", "30", "-c:v", "libx264", "-preset", "ultrafast", "-an", clipPath,
        ], 30_000);
        mixedClips.push(clipPath);
      }
      const stitchedOut = path.join(stitchTmp, "stitched.mp4");
      const stitchCheck = await stitchVideoClipsWithXfade(mixedClips, stitchedOut);
      assert.equal(stitchCheck.usedXfade, true, "Chunked 6-clip mixed-SAR stitch must succeed via xfade");
      assert.equal(stitchCheck.clipDurations.length, 6);
      // 6 clips * 1.2s = 7.2s minus 5 seams * 0.30s (25% of 1.2s) = 5.7s
      assert.ok(stitchCheck.durationSec >= 5.2 && stitchCheck.durationSec <= 6.2, `Unexpected stitched duration: ${stitchCheck.durationSec}`);
    } finally {
      await fs.rm(stitchTmp, { recursive: true, force: true }).catch(() => {});
    }

    // 8. Remote generated media URL SSRF, redirect, and bounded streaming checks
    for (const validUrl of [
      "https://storage.googleapis.com/meeker-veo/clip.mp4",
      "https://generativelanguage.googleapis.com/v1beta/files/abc:download",
      "https://us-central1-aiplatform.googleapis.com/v1/projects/p/locations/us-central1/media/clip.mp4",
      "https://lh3.googleusercontent.com/meeker-clip",
      "https://storage.googleapis.com:443/bucket/clip.mp4",
    ]) {
      assert.equal(isTrustedGeneratedMediaUrl(validUrl), true, `Expected trusted Google media URL: ${validUrl}`);
    }
    let unexpectedFetchCalls = 0;
    const countingFetch = (async () => {
      unexpectedFetchCalls++;
      return new Response(new Uint8Array(16), { status: 200 });
    }) as unknown as typeof fetch;
    for (const blockedUrl of [
      "http://storage.googleapis.com/bucket/clip.mp4",
      "https://169.254.169.254/computeMetadata/v1/",
      "https://metadata.google.internal/computeMetadata/v1/",
      "https://storage.googleapis.com@evil.example/clip.mp4",
      "https://storage.googleapis.com.evil.example/clip.mp4",
      "https://storage.googleapis.com:8443/bucket/clip.mp4",
      "https://evil-aiplatform.googleapis.com.attacker.test/clip.mp4",
      "https://storage.googleapis.com./bucket/clip.mp4",
    ]) {
      assert.equal(isTrustedGeneratedMediaUrl(blockedUrl), false, `Expected blocked URL: ${blockedUrl}`);
      await assert.rejects(
        () => fetchTrustedGeneratedMediaBuffer(blockedUrl, { fetchImpl: countingFetch }),
        /Untrusted generated media URL/i,
      );
    }
    assert.equal(unexpectedFetchCalls, 0, "Blocked URLs must never invoke fetch");

    // Redirect rejection (redirect: 'manual' + 302 rejected)
    let sawManualRedirect = false;
    await assert.rejects(
      () =>
        fetchTrustedGeneratedMediaBuffer("https://storage.googleapis.com/bucket/redir.mp4", {
          fetchImpl: (async (_u: any, init?: RequestInit) => {
            sawManualRedirect = init?.redirect === "manual";
            return new Response(null, { status: 302, headers: { location: "http://169.254.169.254/" } });
          }) as unknown as typeof fetch,
        }),
      /redirect HTTP 302/i,
    );
    assert.equal(sawManualRedirect, true, "fetchTrustedGeneratedMediaBuffer must pass redirect: 'manual'");

    // Content-Length upfront oversize rejection
    let clBodyCancelled = false;
    await assert.rejects(
      () =>
        fetchTrustedGeneratedMediaBuffer("https://storage.googleapis.com/bucket/huge-cl.mp4", {
          maxBytes: 1024,
          fetchImpl: (async () => {
            const stream = new ReadableStream<Uint8Array>({
              cancel() { clBodyCancelled = true; },
            });
            return new Response(stream, { status: 200, headers: { "content-length": "999999" } });
          }) as unknown as typeof fetch,
        }),
      /Content-Length 999999 exceeds 1024 byte limit/i,
    );
    assert.equal(clBodyCancelled, true, "Oversized Content-Length response body must be cancelled");

    // Streaming overflow cancellation (without relying on Content-Length)
    let streamCancelled = false;
    await assert.rejects(
      () =>
        fetchTrustedGeneratedMediaBuffer("https://storage.googleapis.com/bucket/huge.mp4", {
          maxBytes: 1024,
          fetchImpl: (async () => {
            let emitted = 0;
            const stream = new ReadableStream<Uint8Array>({
              pull(controller) {
                emitted++;
                controller.enqueue(new Uint8Array(600));
                if (emitted >= 10) controller.close();
              },
              cancel() {
                streamCancelled = true;
              },
            });
            return new Response(stream, { status: 200 });
          }) as unknown as typeof fetch,
        }),
      /exceeded 1024 byte limit/i,
    );
    assert.equal(streamCancelled, true, "Oversized generated media stream must cancel the reader immediately");

    // Positive bounded download check (including trimmed URL passthrough) + non-retryable 302 retry-count guard
    let receivedUrl = "";
    const okMedia = await fetchTrustedGeneratedMediaBuffer("  https://storage.googleapis.com/bucket/ok.mp4  ", {
      maxBytes: 1024,
      fetchImpl: (async (u: any) => {
        receivedUrl = String(u);
        return new Response(Buffer.from("mp4-ok-payload"), { status: 200 });
      }) as unknown as typeof fetch,
    });
    assert.equal(receivedUrl, "https://storage.googleapis.com/bucket/ok.mp4");
    assert.equal(okMedia.toString("utf8"), "mp4-ok-payload");

    let nonRetryAttempts = 0;
    await assert.rejects(
      () =>
        withRetry(
          async () => {
            nonRetryAttempts++;
            return fetchTrustedGeneratedMediaBuffer("https://storage.googleapis.com/bucket/redir.mp4", {
              fetchImpl: (async () => new Response(null, { status: 302, headers: { location: "https://evil.example/" } })) as unknown as typeof fetch,
            });
          },
          { maxAttempts: 3, baseDelayMs: 1, shouldRetry: (err: any) => !err?.nonRetryable && isTransientError(err) },
        ),
      /redirect HTTP 302/i,
    );
    assert.equal(nonRetryAttempts, 1, "Non-retryable 302 redirect must not be retried by withRetry");

    // 9. PERF-1: Zero demuxer -loop across all six clip renderers + real FFmpeg E2E probe, fade & drift checks
    {
      const selfSrc = await fs.readFile(fileURLToPath(import.meta.url), "utf8");
      const rStart = selfSrc.indexOf("async function renderExplainerArtworkClip(");
      const rEnd = selfSrc.indexOf("async function probeVideoDimensions(");
      assert.ok(rStart > 0 && rEnd > rStart, "Could not locate six static-image clip renderers in source");
      const checkNoDemuxerLoopSrc = (src: string) => {
        const hits = src.match(/["']-loop["']/g) ?? [];
        assert.equal(hits.length, 0, `Static-image clip renderers must have zero demuxer -loop flags (found ${hits.length})`);
      };
      checkNoDemuxerLoopSrc(selfSrc.slice(rStart, rEnd));
      assert.throws(() => checkNoDemuxerLoopSrc(`"-loop", "1", "-i", platePngPath`));
    }

    const loopTmp = await fs.mkdtemp(path.join(os.tmpdir(), "meeker-vid-static-loop-"));
    const recordedArgv = new Map<string, string[][]>();
    ffmpegArgvObserver = (label, args) => {
      const list = recordedArgv.get(label) ?? [];
      list.push([...args]);
      recordedArgv.set(label, list);
    };
    try {
      const targetDur = 2.0;
      const p = (name: string) => path.join(loopTmp, name);
      const [scenePath, midPath, nearPath, titlePath, ltPath, expOverlayPath, platePath, rawVeoPath] = [
        "scene.jpg", "mid.png", "near.png", "title.png", "lt.png", "exp_ov.png", "plate.png", "raw_veo.mp4",
      ].map(p);
      const genBoxOverlay = (label: string, color: string, w: number, h: number, x: number, y: number, out: string) =>
        runFfmpeg(label, [
          "-y", "-f", "lavfi", "-i", "color=c=black@0.0:s=1920x1080:d=0.1,format=rgba",
          "-f", "lavfi", "-i", `color=c=${color}:s=${w}x${h}:d=0.1,format=rgba`,
          "-filter_complex", `[0:v][1:v]overlay=x=${x}:y=${y}:format=rgb`, "-frames:v", "1", out,
        ], 30_000);
      await Promise.all([
        runFfmpeg("sc-scene", ["-y", "-f", "lavfi", "-i", "color=c=0x102848:s=1920x1080:d=0.1,drawgrid=w=120:h=120:t=12:c=0x22AACC", "-frames:v", "1", scenePath], 30_000),
        genBoxOverlay("sc-mid", "0x00CC44", 300, 280, 1150, 280, midPath),
        genBoxOverlay("sc-near", "0xFFCC00", 250, 220, 1450, 500, nearPath),
        genBoxOverlay("sc-title", "0xFF0000", 400, 200, 200, 400, titlePath),
        genBoxOverlay("sc-lt", "0xFF0000", 400, 140, 120, 120, ltPath),
        genBoxOverlay("sc-exp", "0x1E293B", 1032, 1080, 0, 0, expOverlayPath),
        runFfmpeg("sc-plate", ["-y", "-f", "lavfi", "-i", "color=c=0x14243B:s=1920x1080:d=0.1", "-frames:v", "1", platePath], 30_000),
        runFfmpeg("sc-veo", ["-y", "-f", "lavfi", "-i", "color=c=0x102848:s=640x360:r=24:d=2.5", "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p", "-an", rawVeoPath], 30_000),
      ]);

      const [coverOut, expParOut, expArtOut, expFbOut, plateOut, veoOut, kbOut] = [
        "cover.mp4", "exp_par.mp4", "exp_art.mp4", "exp_fb.mp4", "plate.mp4", "veo.mp4", "kb.mp4",
      ].map(p);
      await Promise.all([
        renderParallaxCoverClip({ scenePath, midPath, nearPath, titleOverlayPngPath: titlePath, outPath: coverOut, durationSec: targetDur, aspectRatio: "landscape", canvasBgHex: "#0A0E17", sceneIndex: 0 }),
        renderExplainerParallaxClip({ scenePath, midPath, nearPath, overlayPngPath: expOverlayPath, outPath: expParOut, durationSec: targetDur, aspectRatio: "landscape", canvasBgHex: "#0A0E17", sceneIndex: 0 }),
        renderExplainerArtworkClip({ artworkPath: scenePath, overlayPngPath: expOverlayPath, outPath: expArtOut, durationSec: targetDur, aspectRatio: "landscape", canvasBgHex: "#0A0E17", sceneIndex: 0 }),
        renderExplainerParallaxClip({ scenePath, overlayPngPath: expOverlayPath, outPath: expFbOut, durationSec: targetDur, aspectRatio: "landscape", canvasBgHex: "#0A0E17", sceneIndex: 1 }),
        renderLockedPlateClip({ platePngPath: platePath, outPath: plateOut, durationSec: targetDur }),
        renderCinematicVeoClip({ rawVeoPath, lowerThirdPngPath: ltPath, outPath: veoOut, targetDurationSec: targetDur, aspectRatio: "landscape" }),
        renderCinematicKenBurnsFallbackClip({ keyframePath: scenePath, lowerThirdPngPath: ltPath, outPath: kbOut, targetDurationSec: targetDur, aspectRatio: "landscape", segmentIndex: 1 }),
      ]);

      // Verify recorded live FFmpeg argv across all six clip renderers
      const assertCleanArgv = (argv: string[], label: string) => {
        assert.ok(!argv.includes("-loop") && !argv.includes("-framerate"), `${label}: must not pass demuxer -loop/-framerate`);
        assert.ok(argv.indexOf("-t") > argv.lastIndexOf("-i"), `${label}: -t must only appear as output flag after all -i`);
      };
      assert.throws(() => assertCleanArgv(["-loop", "1", "-i", "a.png", "-t", "2.000", "o.mp4"], "neg-loop-argv"));
      const flagVal = (argv: string[], flag: string) => {
        const i = argv.indexOf(flag);
        assert.ok(i >= 0 && i + 1 < argv.length, `Missing ${flag}`);
        return argv[i + 1];
      };
      assert.equal(recordedArgv.get("explainer-artwork")?.length, 2, "Explainer parallax without mid/near must fall back to renderExplainerArtworkClip");
      for (const lbl of ["parallax-cover", "explainer-parallax", "explainer-artwork", "locked-plate", "cinematic-veo", "cinematic-fallback"] as const) {
        const calls = recordedArgv.get(lbl) ?? [];
        assert.ok(calls.length >= 1, `Expected live FFmpeg argv for ${lbl}`);
        for (const argv of calls) assertCleanArgv(argv, lbl);
      }
      assertStaticLoopChain(findSeg(flagVal(recordedArgv.get("explainer-artwork")![0], "-filter_complex"), "slide"), expectedLoop30, "rgba", { label: "explainer-artwork/slide" });
      assertStaticLoopChain(flagVal(recordedArgv.get("locked-plate")![0], "-vf"), expectedPlateLoop, "yuv420p", { label: "locked-plate/vf" });
      for (const lbl of ["cinematic-veo", "cinematic-fallback"] as const) {
        const ltSeg = findSeg(flagVal(recordedArgv.get(lbl)![0], "-filter_complex"), "lt");
        assertStaticLoopChain(ltSeg, expectedLoop30, "rgba", { fadeIn: true, fadeOut: true, label: `${lbl}/lt` });
        assert.ok(ltSeg.includes("fade=t=in:st=0.35:d=0.45:alpha=1,fade=t=out:st=1.450:d=0.45:alpha=1"));
      }

      // Probe metadata across all 7 rendered clips
      for (const [name, clipPath] of [
        ["parallax-cover", coverOut], ["explainer-parallax", expParOut], ["explainer-artwork", expArtOut],
        ["explainer-parallax-fallback", expFbOut], ["locked-plate", plateOut], ["cinematic-veo", veoOut], ["cinematic-fallback", kbOut],
      ] as const) {
        const { stdout } = await execFileAsync("ffprobe", [
          "-v", "error", "-select_streams", "v:0",
          "-show_entries", "stream=width,height,pix_fmt,r_frame_rate,avg_frame_rate,time_base,color_space,color_range",
          "-show_entries", "format=duration", "-of", "json", clipPath,
        ], { timeout: 15_000 });
        const parsed = JSON.parse(String(stdout));
        const st = parsed.streams?.[0] ?? {};
        const dur = Number.parseFloat(parsed.format?.duration ?? "0");
        const [fNum, fDen] = String(st.avg_frame_rate || "0/1").split("/").map(Number);
        assert.equal(st.width, 1920, `${name}: width`);
        assert.equal(st.height, 1080, `${name}: height`);
        assert.equal(st.pix_fmt, "yuv420p", `${name}: pix_fmt`);
        assert.equal(st.r_frame_rate, `${VIDEO_FPS}/1`, `${name}: r_frame_rate`);
        assert.ok(Math.abs((fDen ? fNum / fDen : fNum) - VIDEO_FPS) <= 0.5, `${name}: avg_frame_rate=${st.avg_frame_rate}`);
        assert.equal(st.time_base, `1/${VIDEO_TIMESCALE}`, `${name}: time_base`);
        assert.equal(st.color_space, "bt709", `${name}: color_space`);
        assert.equal(st.color_range, "tv", `${name}: color_range`);
        assert.ok(Math.abs(dur - targetDur) <= 0.1, `${name}: duration=${dur}s outside +/-0.1s of ${targetDur}s`);
      }

      // Sample RGB patches to prove alpha fades advance across timestamps & parallax planes drift continuously
      const sampleRgb = async (file: string, tSec: number, x: number, y: number, w: number, h: number): Promise<Buffer> => {
        const { stdout } = await execFileAsync("ffmpeg", [
          "-hide_banner", "-loglevel", "error", "-ss", tSec.toFixed(3), "-i", file,
          "-frames:v", "1", "-vf", `format=rgb24,crop=${w}:${h}:${x}:${y}`, "-f", "rawvideo", "-pix_fmt", "rgb24", "-",
        ], { encoding: "buffer", maxBuffer: 16 * 1024 * 1024, timeout: 15_000 });
        const buf = Buffer.isBuffer(stdout) ? stdout : Buffer.from(stdout);
        assert.equal(buf.length, w * h * 3);
        return buf;
      };
      const meanR = (rgb: Buffer) => {
        let s = 0;
        for (let i = 0; i < rgb.length; i += 3) s += rgb[i];
        return s / (rgb.length / 3);
      };
      const meanDiff = (a: Buffer, b: Buffer) => {
        let s = 0;
        for (let i = 0; i < a.length; i++) s += Math.abs(a[i] - b[i]);
        return s / a.length;
      };

      const [cT0, cT1, cD0, cD1, eW0, eW1, eM0, eM1] = await Promise.all([
        sampleRgb(coverOut, 0.05, 340, 480, 40, 40), sampleRgb(coverOut, 1.00, 340, 480, 40, 40),
        sampleRgb(coverOut, 0.00, 1200, 300, 300, 300), sampleRgb(coverOut, 1.50, 1200, 300, 300, 300),
        sampleRgb(expParOut, 0.00, 1150, 260, 300, 300), sampleRgb(expParOut, 1.50, 1150, 260, 300, 300),
        sampleRgb(expParOut, 0.00, 100, 100, 20, 20), sampleRgb(expParOut, 1.50, 100, 100, 20, 20),
      ]);
      assert.ok(meanR(cT0) < 70 && meanR(cT1) > 200, `Cover title fade-in failed (t=0.05 meanR=${meanR(cT0).toFixed(1)}, t=1.00 meanR=${meanR(cT1).toFixed(1)})`);
      assert.ok(meanDiff(cD0, cD1) > 8, "Parallax cover must drift between t=0.0s and t=1.5s");
      assert.ok(meanDiff(eW0, eW1) > 8, "Explainer parallax window must drift between t=0.0s and t=1.5s");
      assert.ok(meanDiff(eM0, eM1) < 2, "Explainer locked slide margin must remain stationary");

      for (const [name, clipPath] of [["cinematic-veo", veoOut], ["cinematic-fallback", kbOut]] as const) {
        const [lt0, lt1, lt2] = await Promise.all([
          sampleRgb(clipPath, 0.10, 240, 170, 40, 40),
          sampleRgb(clipPath, 1.00, 240, 170, 40, 40),
          sampleRgb(clipPath, 1.93, 240, 170, 40, 40),
        ]);
        assert.ok(meanR(lt0) < 70 && meanR(lt1) > 200 && meanR(lt2) < 70, `${name} lower-third fade failed (early=${meanR(lt0).toFixed(1)}, mid=${meanR(lt1).toFixed(1)}, end=${meanR(lt2).toFixed(1)})`);
      }
    } finally {
      ffmpegArgvObserver = null;
      await fs.rm(loopTmp, { recursive: true, force: true }).catch(() => {});
    }

    // 10. REL-1: Cinematic partial keyframe failure, corrupt Veo -> Ken Burns -> themed plate recovery & healthy Veo regression
    const relTmp = await fs.mkdtemp(path.join(os.tmpdir(), "meeker-vid-cinematic-rel-"));
    const relArgv: Array<{ label: string; args: string[] }> = [];
    ffmpegArgvObserver = (label, args) => {
      relArgv.push({ label, args: [...args] });
    };
    try {
      const makeVeoSeg = (id: string, index: number, kicker: string, headline: string): VideoCinematicSegment => ({
        id,
        index,
        kind: "veo_motion",
        kicker,
        headline,
        subtitle: `Subtitle for ${headline}`,
        keyframePrompt: `Cinema frame depicting ${headline}`,
        motionPrompt: "Slow continuous dolly shot with soft atmospheric light.",
        lowerThirdBadge: "EXECUTIVE FILM",
        turns: [{ speaker: "Host", text: `Narration for ${headline}.` }],
        narration: `Narration for ${headline}.`,
      });
      const assertUnlinked = async (filePath: string, desc: string) => {
        await assert.rejects(
          () => fs.access(filePath),
          (err: any) => err?.code === "ENOENT",
          `${desc} must be unlinked (${filePath})`,
        );
      };
      const assertClipMetadata = async (clipPath: string, expectedDur: number, label: string) => {
        const { stdout } = await execFileAsync("ffprobe", [
          "-v", "error", "-select_streams", "v:0",
          "-show_entries", "stream=codec_name,width,height,pix_fmt,r_frame_rate,avg_frame_rate,time_base,color_space,color_range",
          "-show_entries", "format=duration", "-of", "json", clipPath,
        ], { timeout: 15_000 });
        const parsed = JSON.parse(String(stdout));
        const st = parsed.streams?.[0] ?? {};
        const dur = Number.parseFloat(parsed.format?.duration ?? "0");
        const [fNum, fDen] = String(st.avg_frame_rate || "0/1").split("/").map(Number);
        assert.equal(st.codec_name, "h264", `${label}: codec_name`);
        assert.equal(st.width, 1920, `${label}: width`);
        assert.equal(st.height, 1080, `${label}: height`);
        assert.equal(st.pix_fmt, "yuv420p", `${label}: pix_fmt`);
        assert.equal(st.r_frame_rate, `${VIDEO_FPS}/1`, `${label}: r_frame_rate`);
        assert.ok(Math.abs((fDen ? fNum / fDen : fNum) - VIDEO_FPS) <= 0.5, `${label}: avg_frame_rate=${st.avg_frame_rate}`);
        assert.equal(st.time_base, `1/${VIDEO_TIMESCALE}`, `${label}: time_base`);
        assert.equal(st.color_space, "bt709", `${label}: color_space`);
        assert.equal(st.color_range, "tv", `${label}: color_range`);
        assert.ok(Math.abs(dur - expectedDur) <= 0.1, `${label}: duration=${dur}s outside +/-0.1s of ${expectedDur}s`);
      };

      // 10a. Partial Cinematic keyframe failure: 3 veo_motion segments, segment 2 rejects, 1 & 3 survive
      {
        const segs = [
          makeVeoSeg("c1", 1, "SIGNAL 01", "Grid Storage Inflection"),
          makeVeoSeg("c2", 2, "SIGNAL 02", "Filtered Visual Scene"),
          makeVeoSeg("c3", 3, "SIGNAL 03", "Industrial Scaleout"),
        ];
        const qaEntries: VisualQaSummary[] = [];
        const kfWarnings: string[] = [];
        const seenAspects: string[] = [];
        const seenKeyframeFlags: boolean[] = [];

        const surviving = await generateCinematicKeyframes({
          ai: {} as GoogleGenAI,
          veoSegments: segs,
          aspectRatio: "landscape",
          palette: darkPal,
          tmpDir: relTmp,
          videoQaEntries: qaEntries,
          generateImage: async ({ title, aspectRatio: ar, isKeyframe }) => {
            seenAspects.push(ar);
            seenKeyframeFlags.push(Boolean(isKeyframe));
            if (title === "Filtered Visual Scene") {
              throw new Error("Safety filter blocked keyframe generation");
            }
            const isThird = title === "Industrial Scaleout";
            return {
              data: Buffer.from(`fake-image-${title}`),
              mimeType: isThird ? "image/jpeg" : "image/png",
              model: "test-image-model",
              qa: {
                score: isThird ? 92 : 88,
                passed: true,
                rounds: 1,
                engine: "paperviz",
              },
            };
          },
          warn: msg => kfWarnings.push(msg),
        });

        assert.equal(surviving.size, 2, "Exactly 2 surviving keyframes must be returned when segment 2 rejects");
        assert.ok(surviving.has("c1") && !surviving.has("c2") && surviving.has("c3"), "Keyframes must contain c1 and c3 and omit c2");
        assert.equal(qaEntries.length, 2, "Failed keyframe must not push to videoQaEntries");
        assert.ok(qaEntries.every(q => q.score === 88 || q.score === 92), "QA entries must belong only to surviving keyframes");
        const aggQa = aggregateVisualQaSummaries(qaEntries, "paperviz");
        assert.equal(aggQa?.auditedCount, 2, "Aggregated PaperViz QA must count only surviving keyframes");
        assert.equal(aggQa?.score, 90, "Aggregated PaperViz QA score must reflect surviving keyframes only");
        assert.equal(kfWarnings.length, 1, "Exactly one warning must be emitted for failed segment 2");
        assert.ok(kfWarnings[0].includes("c2"), `Keyframe failure warning must name segment c2 (got: ${kfWarnings[0]})`);
        assert.ok(seenAspects.every(a => a === "16:9"), "Landscape cinematic keyframes must request 16:9 aspect");
        assert.ok(seenKeyframeFlags.every(Boolean), "Cinematic keyframes must pass isKeyframe=true");
        assert.ok(surviving.get("c1")!.filePath.endsWith("c1_keyframe.png"));
        assert.ok(surviving.get("c3")!.filePath.endsWith("c3_keyframe.jpg"));
        assert.equal((await fs.readFile(surviving.get("c1")!.filePath)).toString("utf8"), "fake-image-Grid Storage Inflection");
        assert.equal((await fs.readFile(surviving.get("c3")!.filePath)).toString("utf8"), "fake-image-Industrial Scaleout");
        await assertUnlinked(path.join(relTmp, "c2_keyframe.png"), "failed segment c2 keyframe png");
        await assertUnlinked(path.join(relTmp, "c2_keyframe.jpg"), "failed segment c2 keyframe jpg");

        // Portrait keyframe aspect mapping check
        const portraitAspects: string[] = [];
        const portraitMap = await generateCinematicKeyframes({
          ai: {} as GoogleGenAI,
          veoSegments: [makeVeoSeg("cp1", 1, "PORTRAIT", "Vertical Scene")],
          aspectRatio: "portrait",
          palette: darkPal,
          tmpDir: relTmp,
          videoQaEntries: [],
          generateImage: async ({ aspectRatio: ar }) => {
            portraitAspects.push(ar);
            return {
              data: Buffer.from("portrait-kf"),
              mimeType: "image/png",
              qa: { score: 91, passed: true, rounds: 1, engine: "paperviz" },
            };
          },
        });
        assert.deepEqual(portraitAspects, ["9:16"], "Portrait cinematic keyframes must request 9:16 aspect");
        assert.ok(portraitMap.has("cp1"));
      }

      // Generate shared real-FFmpeg fixture templates (valid keyframe PNG, lower-third PNG, plate PNG, valid Veo MP4)
      const relP = (name: string) => path.join(relTmp, name);
      const [tplKfPng, tplLtPng, tplPlatePng, tplHealthyVeo] = [
        "tpl_kf.png", "tpl_lt.png", "tpl_plate.png", "tpl_veo.mp4",
      ].map(relP);
      await Promise.all([
        runFfmpeg("rel-tpl-kf", [
          "-y", "-f", "lavfi", "-i", "color=c=0x102848:s=1920x1080:d=0.1,drawgrid=w=120:h=120:t=8:c=0x22AACC",
          "-frames:v", "1", tplKfPng,
        ], 30_000),
        runFfmpeg("rel-tpl-lt", [
          "-y", "-f", "lavfi", "-i", "color=c=black@0.0:s=1920x1080:d=0.1,format=rgba",
          "-f", "lavfi", "-i", "color=c=0xFF3333:s=420x140:d=0.1,format=rgba",
          "-filter_complex", "[0:v][1:v]overlay=x=100:y=100:format=rgb", "-frames:v", "1", tplLtPng,
        ], 30_000),
        runFfmpeg("rel-tpl-plate", [
          "-y", "-f", "lavfi", "-i", "color=c=0x14243B:s=1920x1080:d=0.1",
          "-frames:v", "1", tplPlatePng,
        ], 30_000),
        runFfmpeg("rel-tpl-veo", [
          "-y", "-f", "lavfi", "-i", "color=c=0x14335A:s=640x360:r=24:d=2.5",
          "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p", "-an", tplHealthyVeo,
        ], 30_000),
      ]);
      relArgv.length = 0; // Reset observer after template generation

      const targetDur = 2.0;

      // 10b. Corrupt >10 KB non-MP4 Veo file + valid 1920x1080 keyframe PNG -> Ken Burns fallback + cleanup
      {
        const seg = makeVeoSeg("c_corrupt_veo", 1, "FALLBACK TEST", "Corrupt Veo Recovery");
        const rawVeoPath = relP("c_corrupt_veo_raw.mp4");
        const keyframePath = relP("c_corrupt_veo_kf.png");
        const ltPngPath = relP("c_corrupt_veo_lt.png");
        const clipOut = relP("c_corrupt_veo_out.mp4");
        await Promise.all([
          fs.writeFile(rawVeoPath, Buffer.alloc(16 * 1024, 0x58)), // >10 KB corrupt non-MP4 payload
          fs.copyFile(tplKfPng, keyframePath),
          fs.copyFile(tplLtPng, ltPngPath),
        ]);

        const warnings: string[] = [];
        const beforeCount = relArgv.length;
        const res = await materializeCinematicVeoMotionSegment({
          segment: seg,
          segmentIndex: 1,
          totalSegments: 5,
          aspectRatio: "landscape",
          palette: darkPal,
          style: "technical",
          footerSourceLine: "Sources: iea.org",
          tmpDir: relTmp,
          outPath: clipOut,
          targetDurationSec: targetDur,
          rawVeoPath,
          keyframePath,
          lowerThirdPngPath: ltPngPath,
          warn: msg => warnings.push(msg),
        });

        assert.equal(res.tier, "ken_burns", "Corrupt Veo with healthy keyframe must fall back to ken_burns");
        assert.ok(
          warnings.some(w => w.includes("c_corrupt_veo") && w.includes("ken_burns")),
          `Expected warning identifying c_corrupt_veo and ken_burns fallback (got: ${warnings.join(" | ")})`,
        );
        const invoked = relArgv.slice(beforeCount).map(c => c.label);
        assert.ok(invoked.includes("cinematic-fallback"), `Expected cinematic-fallback FFmpeg invocation (got: ${invoked.join(", ")})`);
        await assertUnlinked(rawVeoPath, "corrupt rawVeoPath");
        await assertUnlinked(ltPngPath, "lower-third PNG");
        await assertUnlinked(keyframePath, "keyframe PNG");
        await assertClipMetadata(clipOut, targetDur, "corrupt-veo-ken-burns");
      }

      // 10c. Double-corrupt (corrupt >10 KB Veo + corrupt/unreadable keyframe) -> cascade to emergency themed plate + cleanup
      {
        const seg = makeVeoSeg("c_double_corrupt", 2, "SAFETY NET", "Emergency Themed Plate Cascade");
        const rawVeoPath = relP("c_double_corrupt_raw.mp4");
        const keyframePath = relP("c_double_corrupt_kf.png");
        const ltPngPath = relP("c_double_corrupt_lt.png");
        const expectedFallbackPng = relP("c_double_corrupt_fallback.png");
        const clipOut = relP("c_double_corrupt_out.mp4");
        await Promise.all([
          fs.writeFile(rawVeoPath, Buffer.alloc(16 * 1024, 0x59)), // >10 KB corrupt non-MP4
          fs.writeFile(keyframePath, Buffer.from("corrupt-unreadable-keyframe-bytes", "utf8")),
          fs.copyFile(tplLtPng, ltPngPath),
        ]);

        const warnings: string[] = [];
        const rasterizedSvgs: string[] = [];
        const beforeCount = relArgv.length;
        const res = await materializeCinematicVeoMotionSegment({
          segment: seg,
          segmentIndex: 2,
          totalSegments: 5,
          aspectRatio: "landscape",
          palette: darkPal,
          style: "technical",
          footerSourceLine: "Sources: iea.org",
          tmpDir: relTmp,
          outPath: clipOut,
          targetDurationSec: targetDur,
          rawVeoPath,
          keyframePath,
          lowerThirdPngPath: ltPngPath,
          rasterizeSvg: async (svg, w, h, out) => {
            assert.equal(w, 1920);
            assert.equal(h, 1080);
            rasterizedSvgs.push(svg);
            await fs.copyFile(tplPlatePng, out);
          },
          warn: msg => warnings.push(msg),
        });

        assert.equal(res.tier, "emergency_plate", "Double-corrupt segment must cascade to emergency_plate");
        assert.ok(
          warnings.some(w => w.includes("c_double_corrupt") && w.includes("ken_burns")),
          `Expected Veo->ken_burns warning (got: ${warnings.join(" | ")})`,
        );
        assert.ok(
          warnings.some(w => w.includes("c_double_corrupt") && w.includes("emergency_plate")),
          `Expected KenBurns->emergency_plate warning (got: ${warnings.join(" | ")})`,
        );
        assert.equal(rasterizedSvgs.length, 1, "Emergency plate SVG must be rasterized once");
        assert.ok(
          rasterizedSvgs[0].startsWith("<svg ")
            && rasterizedSvgs[0].includes("SAFETY NET")
            && rasterizedSvgs[0].includes("Emergency Themed Plate Cascade")
            && rasterizedSvgs[0].endsWith("</svg>"),
          "Emergency plate SVG must contain segment kicker and headline",
        );
        const invoked = relArgv.slice(beforeCount).map(c => c.label);
        assert.ok(invoked.includes("locked-plate"), `Expected locked-plate FFmpeg invocation (got: ${invoked.join(", ")})`);
        await assertUnlinked(rawVeoPath, "double-corrupt rawVeoPath");
        await assertUnlinked(ltPngPath, "double-corrupt ltPngPath");
        await assertUnlinked(keyframePath, "double-corrupt keyframePath");
        await assertUnlinked(expectedFallbackPng, "double-corrupt emergency plate PNG");
        await assertClipMetadata(clipOut, targetDur, "double-corrupt-emergency-plate");
      }

      // 10d. Missing keyframe (omitted from Stage 1) -> direct emergency plate without lower-third rasterization
      {
        const seg = makeVeoSeg("c2", 2, "OMITTED KEYFRAME", "Filtered Visual Scene");
        const expectedFallbackPng = relP("c2_fallback.png");
        const clipOut = relP("c2_missing_kf_out.mp4");
        const warnings: string[] = [];
        let rasterCalls = 0;
        const res = await materializeCinematicVeoMotionSegment({
          segment: seg,
          segmentIndex: 1,
          totalSegments: 3,
          aspectRatio: "landscape",
          palette: darkPal,
          style: "technical",
          footerSourceLine: "Sources: iea.org",
          tmpDir: relTmp,
          outPath: clipOut,
          targetDurationSec: targetDur,
          rasterizeSvg: async (_svg, _w, _h, out) => {
            rasterCalls++;
            await fs.copyFile(tplPlatePng, out);
          },
          warn: msg => warnings.push(msg),
        });
        assert.equal(res.tier, "emergency_plate", "Missing keyframe segment must render emergency_plate");
        assert.equal(rasterCalls, 1, "Missing keyframe segment should skip lower-third rasterization and only rasterize emergency plate");
        assert.ok(warnings.some(w => w.includes("c2") && w.includes("emergency_plate")));
        await assertUnlinked(expectedFallbackPng, "missing-keyframe emergency plate PNG");
        await assertUnlinked(relP("c2_lt.png"), "unused lower-third PNG");
        await assertClipMetadata(clipOut, targetDur, "missing-keyframe-emergency-plate");
      }

      // 10e. Healthy Veo regression: renders via renderCinematicVeoClip (observed via ffmpegArgvObserver), zero warnings, full cleanup
      {
        const seg = makeVeoSeg("c_healthy_veo", 0, "OPENING SIGNAL", "Healthy Living Motion");
        const rawVeoPath = relP("c_healthy_veo_raw.mp4");
        const keyframePath = relP("c_healthy_veo_kf.png");
        const expectedLtPath = relP("c_healthy_veo_lt.png");
        const clipOut = relP("c_healthy_veo_out.mp4");
        await Promise.all([
          fs.copyFile(tplHealthyVeo, rawVeoPath),
          fs.copyFile(tplKfPng, keyframePath),
        ]);

        const warnings: string[] = [];
        const rasterizedLtSvgs: string[] = [];
        const beforeCount = relArgv.length;
        const res = await materializeCinematicVeoMotionSegment({
          segment: seg,
          segmentIndex: 0,
          totalSegments: 5,
          aspectRatio: "landscape",
          palette: darkPal,
          style: "technical",
          footerSourceLine: "Sources: iea.org",
          tmpDir: relTmp,
          outPath: clipOut,
          targetDurationSec: targetDur,
          rawVeoPath,
          keyframePath,
          rasterizeSvg: async (svg, _w, _h, out) => {
            rasterizedLtSvgs.push(svg);
            await fs.copyFile(tplLtPng, out);
          },
          warn: msg => warnings.push(msg),
        });

        assert.equal(res.tier, "veo", "Healthy Veo fixture must render via primary veo tier");
        assert.equal(warnings.length, 0, `Healthy Veo fixture must emit zero warnings (got: ${warnings.join(" | ")})`);
        assert.equal(rasterizedLtSvgs.length, 1, "Healthy Veo fixture must rasterize lower-third SVG once");
        assert.ok(rasterizedLtSvgs[0].includes("EXECUTIVE FILM") && rasterizedLtSvgs[0].includes("Healthy Living Motion"));
        const invoked = relArgv.slice(beforeCount).map(c => c.label);
        assert.deepEqual(invoked, ["cinematic-veo"], `Healthy Veo fixture must invoke only cinematic-veo (got: ${invoked.join(", ")})`);
        await assertUnlinked(rawVeoPath, "healthy rawVeoPath");
        await assertUnlinked(expectedLtPath, "healthy generated ltPngPath");
        await assertUnlinked(keyframePath, "healthy keyframePath");
        await assertClipMetadata(clipOut, targetDur, "healthy-veo-regression");
      }

      // 10f. Finally cleanup guarantee even when emergency plate rasterization itself throws
      {
        const seg = makeVeoSeg("c_total_fail", 3, "TOTAL FAIL", "Cleanup Under Throw");
        const rawVeoPath = relP("c_total_fail_raw.mp4");
        const keyframePath = relP("c_total_fail_kf.png");
        const ltPngPath = relP("c_total_fail_lt.png");
        const expectedFallbackPng = relP("c_total_fail_fallback.png");
        const clipOut = relP("c_total_fail_out.mp4");
        await Promise.all([
          fs.writeFile(rawVeoPath, Buffer.alloc(16 * 1024, 0x5A)),
          fs.writeFile(keyframePath, Buffer.from("bad-kf", "utf8")),
          fs.copyFile(tplLtPng, ltPngPath),
        ]);
        await assert.rejects(
          () =>
            materializeCinematicVeoMotionSegment({
              segment: seg,
              segmentIndex: 3,
              totalSegments: 5,
              aspectRatio: "landscape",
              palette: darkPal,
              style: "technical",
              tmpDir: relTmp,
              outPath: clipOut,
              targetDurationSec: targetDur,
              rawVeoPath,
              keyframePath,
              lowerThirdPngPath: ltPngPath,
              rasterizeSvg: async (_svg, _w, _h, out) => {
                await fs.writeFile(out, Buffer.from("partial-png", "utf8"));
                throw new Error("Simulated rsvg-convert failure");
              },
              warn: () => {},
            }),
          /Simulated rsvg-convert failure/,
        );
        await assertUnlinked(rawVeoPath, "total-fail rawVeoPath");
        await assertUnlinked(ltPngPath, "total-fail ltPngPath");
        await assertUnlinked(keyframePath, "total-fail keyframePath");
        await assertUnlinked(expectedFallbackPng, "total-fail partial emergency plate PNG");
      }
    } finally {
      ffmpegArgvObserver = null;
      await fs.rm(relTmp, { recursive: true, force: true }).catch(() => {});
    }

    console.log(
      `video-studio self-check ✓ (normalization + parallax aliases, clause-aware captions, SRT & WebVTT, 6-clip chunked mixed-SAR xfade stitch, light/dark 16:9 & 9:16 scene/chart/plate/parallax-cover SVGs, static loop filter & zero demuxer -loop across all 6 clip renderers + real FFmpeg fade/drift/probe E2E, Cinematic partial keyframe & Veo/KenBurns/emergency-plate fault recovery + tmpfs cleanup E2E, 6-variant rolling cap + VTT blob eviction, deleteVideoVariant, refineWhitePaperVideo & SSRF/bounded-stream media fetch guards verified)`,
    );
  })().catch(err => {
    console.error("[video-studio] self-check FAILED:", err);
    process.exit(1);
  });
}
