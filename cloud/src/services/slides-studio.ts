// Executive Google Slides Studio powered by Gemini Storyboard Architect + Nano Banana 3/Pro Visuals
// + Native Google Slides API v1 pixel-exact widescreen (16:9 · 720×405 pt) layout renderer.
//
// Pipeline:
//   1. Storyboard & Layout Director (Gemini 3.1 Pro / Flash): distills the full research paper into
//      10–12 punchy, zero-wall-of-text slides across 10 curated visual layouts with presenter notes.
//   2. Hybrid Nano Banana Visual Studio:
//      - Reuses accurate white-paper SVG data charts (rasterized to 1800px PNG via rsvg-convert)
//      - Generates 3–4 brand-new bespoke slide visuals live via Nano Banana 3 (`gemini-nano-banana-3`)
//        and Nano Banana Pro (`gemini-3-pro-image`) tailored to each slide's exact layout & aspect ratio.
//   3. Native Google Slides API v1 Renderer:
//      - Creates presentation directly in the user's Google account (works with existing `drive.file` scope!)
//      - Renders exact 16:9 typography (real Google Fonts per style), rounded cards, accent bars,
//        native styled tables, aspect-fitted high-res visuals, running footers, and native Speaker Notes
//      - Automatically files the deck into "Meeker Presentations" in Google Drive.
import assert from "node:assert/strict";
import crypto from "node:crypto";
import { execFile } from "node:child_process";
import fs from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import { promisify } from "node:util";
import { fileURLToPath } from "node:url";
import type { GoogleGenAI } from "@google/genai";
import type {
  ReportStyle,
  WhitePaperAsset,
  WhitePaperAssetBlob,
  WhitePaperReport,
  WhitePaperSlidesStatus,
} from "../types";
import type { DataStore } from "./firebase";
import { cleanJsonString, safeSeg } from "../utils/server-utils";
import { normalizeReportStyle } from "./report-html";
import {
  createGenAIClient,
  generateImageWithGoogleModel,
  getCurrentDateContext,
  slugifyTitle,
  styleArtDirection,
  WHITEPAPER_AUTHOR_MODEL,
  WHITEPAPER_DIAGRAM_MODEL,
  WHITEPAPER_FAST_MODEL,
  WHITEPAPER_IMAGE_MODEL,
} from "./whitepaper";
import { rasterizeSvgToPng, type FallbackWhitePaperSeed } from "./whitepaper-extras";
import {
  gdriveEnsureFolder,
  gdriveMoveFileToFolder,
  gslidesBatchUpdate,
  gslidesCreatePresentation,
  gslidesGetSlideNotesIds,
} from "./workspace-tools";
import { createEvent, createEventActions, emitAdkEvent } from "./adk-events";

const execFileAsync = promisify(execFile);

export const SLIDE_WIDTH_PT = 720;
export const SLIDE_HEIGHT_PT = 405;
const MARGIN_X = 36;
const CONTENT_WIDTH = SLIDE_WIDTH_PT - MARGIN_X * 2; // 648 pt

const activeSlidesJobs = new Map<string, Promise<void>>();

// ---- 1. Design Systems (5 Executive Presentation Themes) -------------------

export interface RgbColor {
  red: number;
  green: number;
  blue: number;
}

export interface SlideTheme {
  style: ReportStyle;
  name: string;
  canvasBg: RgbColor;
  darkBg: RgbColor;
  darkSurface: RgbColor;
  cardBg: RgbColor;
  cardBorder: RgbColor;
  accent: RgbColor;
  accentSecondary: RgbColor;
  accentSoft: RgbColor;
  ink: RgbColor;
  inkMuted: RgbColor;
  inkOnDark: RgbColor;
  inkMutedOnDark: RgbColor;
  tableHeaderBg: RgbColor;
  tableHeaderInk: RgbColor;
  tableStripeBg: RgbColor;
  displayFont: string;
  bodyFont: string;
  monoFont: string;
}

export function hexToRgb(hex: string): RgbColor {
  const clean = hex.replace(/^#/, "").trim();
  const full = clean.length === 3
    ? clean.split("").map(c => c + c).join("")
    : clean.padEnd(6, "0").slice(0, 6);
  const num = parseInt(full, 16);
  return {
    red: Number((((num >> 16) & 255) / 255).toFixed(4)),
    green: Number((((num >> 8) & 255) / 255).toFixed(4)),
    blue: Number(((num & 255) / 255).toFixed(4)),
  };
}

export function getSlideTheme(style: ReportStyle): SlideTheme {
  switch (style) {
    case "consulting":
      return {
        style: "consulting",
        name: "Executive Consulting",
        canvasBg: hexToRgb("#F7FAFC"),
        darkBg: hexToRgb("#0B2239"),
        darkSurface: hexToRgb("#133252"),
        cardBg: hexToRgb("#FFFFFF"),
        cardBorder: hexToRgb("#CBD5E1"),
        accent: hexToRgb("#0F2942"),
        accentSecondary: hexToRgb("#0284C7"),
        accentSoft: hexToRgb("#E0F2FE"),
        ink: hexToRgb("#0F172A"),
        inkMuted: hexToRgb("#475569"),
        inkOnDark: hexToRgb("#FFFFFF"),
        inkMutedOnDark: hexToRgb("#CBD5E1"),
        tableHeaderBg: hexToRgb("#0F2942"),
        tableHeaderInk: hexToRgb("#FFFFFF"),
        tableStripeBg: hexToRgb("#F1F5F9"),
        displayFont: "Inter",
        bodyFont: "Inter",
        monoFont: "IBM Plex Mono",
      };
    case "academic":
      return {
        style: "academic",
        name: "Academic Symposium",
        canvasBg: hexToRgb("#FCFCFA"),
        darkBg: hexToRgb("#14263D"),
        darkSurface: hexToRgb("#1E3654"),
        cardBg: hexToRgb("#FFFFFF"),
        cardBorder: hexToRgb("#D6D3CD"),
        accent: hexToRgb("#1E3A5F"),
        accentSecondary: hexToRgb("#881337"),
        accentSoft: hexToRgb("#EEF2F6"),
        ink: hexToRgb("#18181B"),
        inkMuted: hexToRgb("#52525B"),
        inkOnDark: hexToRgb("#FAFAFA"),
        inkMutedOnDark: hexToRgb("#CBD5E1"),
        tableHeaderBg: hexToRgb("#1E3A5F"),
        tableHeaderInk: hexToRgb("#FFFFFF"),
        tableStripeBg: hexToRgb("#F4F5F7"),
        displayFont: "Merriweather",
        bodyFont: "Source Sans 3",
        monoFont: "IBM Plex Mono",
      };
    case "technical":
      return {
        style: "technical",
        name: "Systems Blueprint",
        canvasBg: hexToRgb("#F4F7FB"),
        darkBg: hexToRgb("#0B1120"),
        darkSurface: hexToRgb("#162038"),
        cardBg: hexToRgb("#FFFFFF"),
        cardBorder: hexToRgb("#CBD5E1"),
        accent: hexToRgb("#1D4ED8"),
        accentSecondary: hexToRgb("#0891B2"),
        accentSoft: hexToRgb("#DBEAFE"),
        ink: hexToRgb("#0F172A"),
        inkMuted: hexToRgb("#475569"),
        inkOnDark: hexToRgb("#F8FAFC"),
        inkMutedOnDark: hexToRgb("#94A3B8"),
        tableHeaderBg: hexToRgb("#0F172A"),
        tableHeaderInk: hexToRgb("#F8FAFC"),
        tableStripeBg: hexToRgb("#EFF6FF"),
        displayFont: "Space Grotesk",
        bodyFont: "Inter",
        monoFont: "IBM Plex Mono",
      };
    case "minimalist":
      return {
        style: "minimalist",
        name: "Swiss Minimalist",
        canvasBg: hexToRgb("#FFFFFF"),
        darkBg: hexToRgb("#111111"),
        darkSurface: hexToRgb("#1F1F1F"),
        cardBg: hexToRgb("#F7F7F7"),
        cardBorder: hexToRgb("#E2E2E2"),
        accent: hexToRgb("#111111"),
        accentSecondary: hexToRgb("#DC2626"),
        accentSoft: hexToRgb("#F3F4F6"),
        ink: hexToRgb("#111111"),
        inkMuted: hexToRgb("#525252"),
        inkOnDark: hexToRgb("#FFFFFF"),
        inkMutedOnDark: hexToRgb("#A3A3A3"),
        tableHeaderBg: hexToRgb("#111111"),
        tableHeaderInk: hexToRgb("#FFFFFF"),
        tableStripeBg: hexToRgb("#F5F5F5"),
        displayFont: "Plus Jakarta Sans",
        bodyFont: "Inter",
        monoFont: "IBM Plex Mono",
      };
    case "editorial":
    default:
      return {
        style: "editorial",
        name: "Editorial Magazine",
        canvasBg: hexToRgb("#FAF7F2"),
        darkBg: hexToRgb("#1A1614"),
        darkSurface: hexToRgb("#292320"),
        cardBg: hexToRgb("#FFFFFF"),
        cardBorder: hexToRgb("#E6DDD2"),
        accent: hexToRgb("#B45309"),
        accentSecondary: hexToRgb("#0F766E"),
        accentSoft: hexToRgb("#FEF3C7"),
        ink: hexToRgb("#1C1917"),
        inkMuted: hexToRgb("#57534E"),
        inkOnDark: hexToRgb("#FAF7F2"),
        inkMutedOnDark: hexToRgb("#D6CFC7"),
        tableHeaderBg: hexToRgb("#292320"),
        tableHeaderInk: hexToRgb("#FAF7F2"),
        tableStripeBg: hexToRgb("#F5EFE6"),
        displayFont: "Playfair Display",
        bodyFont: "DM Sans",
        monoFont: "IBM Plex Mono",
      };
  }
}

// ---- 2. Slide Deck Storyboard Schema ---------------------------------------

export type SlideLayoutKind =
  | "cover"
  | "executive_summary"
  | "section_divider"
  | "split_visual_right"
  | "split_visual_left"
  | "full_visual_showcase"
  | "three_pillars"
  | "comparison_table"
  | "recommendations_roadmap"
  | "closing_takeaways";

export interface SlideBullet {
  lead: string;
  body: string;
}

export interface SlideMetric {
  value: string;
  label: string;
  note?: string;
}

export interface SlidePillar {
  number?: string;
  title: string;
  body: string;
  tag?: string;
}

export interface SlideRoadmapStep {
  phase: string;
  horizon: string;
  title: string;
  actions: string[];
  impact?: string;
}

export interface SlideTableSpec {
  headers: string[];
  rows: string[][];
}

export interface SlideVisualDirective {
  source: "existing_asset" | "generate_nano_banana";
  existingAssetId?: string;
  modelTier?: "nano_banana_3" | "nano_banana_pro";
  aspectRatio?: "16:9" | "4:3";
  prompt?: string;
  caption?: string;
  sourceNote?: string;
}

export interface SlideSpec {
  id: string;
  layout: SlideLayoutKind;
  eyebrow?: string;
  title: string;
  subtitle?: string;
  sectionNumber?: string;
  callout?: string;
  bullets?: SlideBullet[];
  metrics?: SlideMetric[];
  pillars?: SlidePillar[];
  table?: SlideTableSpec;
  roadmap?: SlideRoadmapStep[];
  visual?: SlideVisualDirective;
  speakerNotes: string;
}

export interface DeckStoryboard {
  deckTitle: string;
  deckSubtitle: string;
  slides: SlideSpec[];
}

export interface MaterializedSlideImage {
  slideId: string;
  assetId: string;
  fileName: string;
  mimeType: string;
  width: number;
  height: number;
  url: string;
  token: string;
  caption?: string;
  sourceNote?: string;
  generatedByNanoBanana: boolean;
}

// ---- 3. Image Dimension Parser & Optimization ------------------------------

export function parseImageDimensions(buf: Buffer, mimeType: string): { width: number; height: number } {
  // PNG: signature (8) + IHDR length (4) + "IHDR" (4) + width (4 BE) + height (4 BE)
  if (
    buf.length >= 24
    && buf[0] === 0x89
    && buf[1] === 0x50
    && buf[2] === 0x4e
    && buf[3] === 0x47
  ) {
    const w = buf.readUInt32BE(16);
    const h = buf.readUInt32BE(20);
    if (w > 0 && h > 0) return { width: w, height: h };
  }
  // JPEG: scan SOF markers (0xC0..0xC3, 0xC5..0xC7, 0xC9..0xCB, 0xCD..0xCF)
  if (buf.length >= 4 && buf[0] === 0xff && buf[1] === 0xd8) {
    let offset = 2;
    while (offset + 8 < buf.length) {
      if (buf[offset] !== 0xff) {
        offset++;
        continue;
      }
      const marker = buf[offset + 1];
      if (marker === 0xd9 || marker === 0xda) break;
      const segLen = buf.readUInt16BE(offset + 2);
      if (
        (marker >= 0xc0 && marker <= 0xc3)
        || (marker >= 0xc5 && marker <= 0xc7)
        || (marker >= 0xc9 && marker <= 0xcb)
        || (marker >= 0xcd && marker <= 0xcf)
      ) {
        if (offset + 9 <= buf.length) {
          const h = buf.readUInt16BE(offset + 5);
          const w = buf.readUInt16BE(offset + 7);
          if (w > 0 && h > 0) return { width: w, height: h };
        }
        break;
      }
      if (segLen < 2) break;
      offset += 2 + segLen;
    }
  }
  if (mimeType.includes("svg")) return { width: 920, height: 500 };
  return { width: 1600, height: 900 };
}

export function fitBoxToAspect(
  frame: { x: number; y: number; w: number; h: number },
  imgW: number,
  imgH: number,
): { x: number; y: number; w: number; h: number } {
  const safeW = Math.max(1, imgW);
  const safeH = Math.max(1, imgH);
  const imgRatio = safeW / safeH;
  const frameRatio = frame.w / frame.h;
  let drawW = frame.w;
  let drawH = frame.h;
  if (imgRatio > frameRatio) {
    drawH = frame.w / imgRatio;
  } else {
    drawW = frame.h * imgRatio;
  }
  return {
    x: Number((frame.x + (frame.w - drawW) / 2).toFixed(2)),
    y: Number((frame.y + (frame.h - drawH) / 2).toFixed(2)),
    w: Number(drawW.toFixed(2)),
    h: Number(drawH.toFixed(2)),
  };
}

async function optimizeSlideImageBlob(
  blob: WhitePaperAssetBlob,
): Promise<{ data: Buffer; mimeType: string; fileName: string } | null> {
  // 1. Rasterize vector SVG charts at crisp 1800px resolution for Google Slides
  if (blob.mimeType.toLowerCase().includes("svg") || blob.fileName.toLowerCase().endsWith(".svg")) {
    const png = await rasterizeSvgToPng(blob.data, 1800);
    if (!png) return null;
    return {
      data: png,
      mimeType: "image/png",
      fileName: blob.fileName.replace(/\.svg$/i, ".png"),
    };
  }

  // 2. Keep already compact PNG/JPEG untouched
  if (blob.data.length <= 1_200_000 && (blob.mimeType.includes("png") || blob.mimeType.includes("jpeg") || blob.mimeType.includes("jpg"))) {
    return {
      data: blob.data,
      mimeType: blob.mimeType.includes("jpg") ? "image/jpeg" : blob.mimeType,
      fileName: blob.fileName,
    };
  }

  // 3. Compress multi-MB 2K PNG/WebP into razor-sharp 1800px high-quality JPEG so Slides fetches rapidly
  const tmpDir = await fs.mkdtemp(path.join(os.tmpdir(), "meeker-slide-img-"));
  try {
    const ext = blob.mimeType.includes("jpeg") || blob.mimeType.includes("jpg") ? "jpg"
      : blob.mimeType.includes("webp") ? "webp" : "png";
    const inPath = path.join(tmpDir, `in.${ext}`);
    const outPath = path.join(tmpDir, "out.jpg");
    await fs.writeFile(inPath, blob.data);
    await execFileAsync(
      "ffmpeg",
      ["-y", "-i", inPath, "-vf", "scale='min(1800,iw)':-2", "-q:v", "3", outPath],
      { timeout: 20_000 },
    );
    const jpeg = await fs.readFile(outPath);
    if (jpeg.length > 1_000) {
      return {
        data: jpeg,
        mimeType: "image/jpeg",
        fileName: blob.fileName.replace(/\.[^.]+$/, ".jpg"),
      };
    }
  } catch {
    // Fallback to raw image if ffmpeg unavailable locally
  } finally {
    await fs.rm(tmpDir, { recursive: true, force: true }).catch(() => {});
  }
  return {
    data: blob.data,
    mimeType: blob.mimeType.includes("png") ? "image/png" : "image/jpeg",
    fileName: blob.fileName,
  };
}

// ---- 4. Stage 1: AI Presentation Architect & Visual Storyboarder -----------

const VALID_LAYOUTS = new Set<SlideLayoutKind>([
  "cover",
  "executive_summary",
  "section_divider",
  "split_visual_right",
  "split_visual_left",
  "full_visual_showcase",
  "three_pillars",
  "comparison_table",
  "recommendations_roadmap",
  "closing_takeaways",
]);

function stripMd(raw: string): string {
  return String(raw || "")
    .replace(/\[([^\]]+)\]\([^)]+\)/g, "$1")
    .replace(/\*\*\*(.+?)\*\*\*/g, "$1")
    .replace(/\*\*(.+?)\*\*/g, "$1")
    .replace(/__(.+?)__/g, "$1")
    .replace(/(?<!\*)\*(?!\s)(.+?)(?<!\s)\*(?!\*)/g, "$1")
    .replace(/`([^`]+)`/g, "$1")
    .replace(/\s+/g, " ")
    .trim();
}

export function normalizeDeckStoryboard(
  raw: any,
  report: WhitePaperReport,
  style: ReportStyle,
): DeckStoryboard {
  const dateCtx = getCurrentDateContext();
  const deckTitle = stripMd(raw?.deckTitle || report.title || report.query || "Meeker Research Briefing").slice(0, 120);
  const deckSubtitle = stripMd(raw?.deckSubtitle || report.subtitle || report.abstract.slice(0, 140) || `Executive Research Briefing · ${dateCtx.monthYear}`).slice(0, 180);

  const existingIds = new Set(report.assets.map(a => a.id));
  const rawSlides: any[] = Array.isArray(raw?.slides) ? raw.slides : [];
  const slides: SlideSpec[] = [];

  for (let i = 0; i < Math.min(rawSlides.length, 13); i++) {
    const s = rawSlides[i] || {};
    const layout: SlideLayoutKind = VALID_LAYOUTS.has(s.layout) ? s.layout : "split_visual_right";
    const title = stripMd(s.title || `Slide ${i + 1}`).slice(0, 115);
    const eyebrow = s.eyebrow ? stripMd(s.eyebrow).toUpperCase().slice(0, 38) : undefined;
    const subtitle = s.subtitle ? stripMd(s.subtitle).slice(0, 190) : undefined;
    const callout = s.callout ? stripMd(s.callout).slice(0, 220) : undefined;
    const sectionNumber = s.sectionNumber ? stripMd(s.sectionNumber).slice(0, 6) : undefined;

    const bullets: SlideBullet[] | undefined = Array.isArray(s.bullets)
      ? s.bullets
          .slice(0, 4)
          .map((b: any) => {
            if (typeof b === "string") {
              const clean = stripMd(b);
              const splitIdx = clean.indexOf(": ");
              if (splitIdx > 2 && splitIdx < 42) {
                return { lead: clean.slice(0, splitIdx).trim(), body: clean.slice(splitIdx + 2).trim() };
              }
              return { lead: "", body: clean };
            }
            return {
              lead: stripMd(b?.lead || "").slice(0, 48),
              body: stripMd(b?.body || b?.text || "").slice(0, 175),
            };
          })
          .filter((b: SlideBullet) => b.lead || b.body)
      : undefined;

    const metrics: SlideMetric[] | undefined = Array.isArray(s.metrics)
      ? s.metrics
          .slice(0, 4)
          .filter((m: any) => m?.value && m?.label)
          .map((m: any) => ({
            value: stripMd(m.value).slice(0, 20),
            label: stripMd(m.label).slice(0, 44),
            note: m.note ? stripMd(m.note).slice(0, 72) : undefined,
          }))
      : undefined;

    const pillars: SlidePillar[] | undefined = Array.isArray(s.pillars)
      ? s.pillars
          .slice(0, 3)
          .filter((p: any) => p?.title)
          .map((p: any, idx: number) => ({
            number: stripMd(p.number || `0${idx + 1}`).slice(0, 4),
            title: stripMd(p.title).slice(0, 44),
            body: stripMd(p.body || "").slice(0, 210),
            tag: p.tag ? stripMd(p.tag).slice(0, 32) : undefined,
          }))
      : undefined;

    let table: SlideTableSpec | undefined;
    if (s.table && Array.isArray(s.table.headers) && Array.isArray(s.table.rows)) {
      const headers = s.table.headers.slice(0, 5).map((h: any) => stripMd(h).slice(0, 34));
      const rows = s.table.rows
        .slice(0, 5)
        .filter((r: any) => Array.isArray(r) && r.length > 0)
        .map((r: any[]) =>
          headers.map((_: string, colIdx: number) => stripMd(r[colIdx] ?? "—").slice(0, 78)),
        );
      if (headers.length >= 2 && rows.length >= 2) {
        table = { headers, rows };
      }
    }

    const roadmap: SlideRoadmapStep[] | undefined = Array.isArray(s.roadmap)
      ? s.roadmap
          .slice(0, 4)
          .filter((r: any) => r?.title)
          .map((r: any, idx: number) => ({
            phase: stripMd(r.phase || `Phase ${idx + 1}`).slice(0, 18),
            horizon: stripMd(r.horizon || "").slice(0, 22),
            title: stripMd(r.title).slice(0, 42),
            actions: (Array.isArray(r.actions) ? r.actions : [])
              .slice(0, 3)
              .map((a: any) => stripMd(a).slice(0, 96))
              .filter(Boolean),
            impact: r.impact ? stripMd(r.impact).slice(0, 68) : undefined,
          }))
      : undefined;

    let visual: SlideVisualDirective | undefined;
    if (s.visual && typeof s.visual === "object") {
      const wantExisting = s.visual.source === "existing_asset" && s.visual.existingAssetId && existingIds.has(String(s.visual.existingAssetId));
      if (wantExisting) {
        visual = {
          source: "existing_asset",
          existingAssetId: String(s.visual.existingAssetId),
          caption: s.visual.caption ? stripMd(s.visual.caption).slice(0, 140) : undefined,
          sourceNote: s.visual.sourceNote ? stripMd(s.visual.sourceNote).slice(0, 90) : undefined,
        };
      } else if (s.visual.prompt && stripMd(s.visual.prompt).length >= 16) {
        visual = {
          source: "generate_nano_banana",
          modelTier: s.visual.modelTier === "nano_banana_pro" ? "nano_banana_pro" : "nano_banana_3",
          aspectRatio: s.visual.aspectRatio === "4:3" ? "4:3" : "16:9",
          prompt: stripMd(s.visual.prompt).slice(0, 1200),
          caption: s.visual.caption ? stripMd(s.visual.caption).slice(0, 140) : undefined,
          sourceNote: s.visual.sourceNote ? stripMd(s.visual.sourceNote).slice(0, 90) : "Visual: Nano Banana Studio",
        };
      }
    }

    slides.push({
      id: `s${String(slides.length + 1).padStart(2, "0")}`,
      layout,
      eyebrow,
      title,
      subtitle,
      sectionNumber,
      callout,
      bullets,
      metrics,
      pillars,
      table,
      roadmap,
      visual,
      speakerNotes: stripMd(s.speakerNotes || `Present key findings for ${title}.`).slice(0, 1_400),
    });
  }

  // Ensure a cover slide always leads the deck
  if (!slides.length || slides[0].layout !== "cover") {
    slides.unshift({
      id: "s00",
      layout: "cover",
      eyebrow: "MEEKER RESEARCH · EXECUTIVE BRIEFING",
      title: deckTitle,
      subtitle: deckSubtitle,
      visual: existingIds.has("cover")
        ? { source: "existing_asset", existingAssetId: "cover" }
        : {
            source: "generate_nano_banana",
            modelTier: "nano_banana_3",
            aspectRatio: "4:3",
            prompt: `High-end editorial presentation cover art representing "${deckTitle}". ${styleArtDirection(style)} Dramatic studio composition, rich depth, zero text, zero letters, zero logos.`,
          },
      speakerNotes: `Welcome everyone. Today we'll walk through our research findings on ${deckTitle}.`,
    });
  }

  // Ensure at least 3 bespoke Nano Banana visuals are planned across the deck (capped at 4 for speed & polish)
  const nanoCount = slides.filter(s => s.visual?.source === "generate_nano_banana").length;
  if (nanoCount < 2) {
    const candidates = slides.filter(
      s =>
        (s.layout === "cover" || s.layout === "split_visual_right" || s.layout === "split_visual_left" || s.layout === "full_visual_showcase")
        && !s.visual,
    );
    let added = 0;
    for (const c of candidates) {
      if (nanoCount + added >= 3) break;
      c.visual = {
        source: "generate_nano_banana",
        modelTier: c.layout === "full_visual_showcase" ? "nano_banana_pro" : "nano_banana_3",
        aspectRatio: c.layout === "full_visual_showcase" ? "16:9" : "4:3",
        prompt: `Executive presentation artwork illustrating "${c.title}" in the context of "${deckTitle}". ${styleArtDirection(style)} Studio lighting, ultra-clean editorial composition, zero garbled text.`,
        caption: c.title,
        sourceNote: "Visual: Nano Banana 3",
      };
      added++;
    }
  }

  // Cap freshly generated Nano Banana images at 4 so parallel generation stays blazing fast (~15-25s)
  let seenNewNano = 0;
  for (const s of slides) {
    if (s.visual?.source === "generate_nano_banana") {
      seenNewNano++;
      if (seenNewNano > 4) {
        const fallbackAsset = report.assets.find(a => a.kind !== "cover");
        if (fallbackAsset) {
          s.visual = {
            source: "existing_asset",
            existingAssetId: fallbackAsset.id,
            caption: fallbackAsset.caption || fallbackAsset.title,
            sourceNote: fallbackAsset.sourceNote,
          };
        } else {
          s.visual = undefined;
        }
      }
    }
  }

  // Ensure a closing slide caps the deck
  if (slides[slides.length - 1]?.layout !== "closing_takeaways") {
    slides.push({
      id: `s${String(slides.length + 1).padStart(2, "0")}`,
      layout: "closing_takeaways",
      eyebrow: "SYNTHESIS & NEXT STEPS",
      title: "Key Takeaways & Verified Sources",
      bullets: [
        { lead: "Core Thesis", body: stripMd(report.abstract).slice(0, 150) || deckSubtitle },
        { lead: "Immediate Action", body: "Prioritize high-leverage pilot execution backed by the quantitative benchmarks in this briefing." },
        { lead: "Full Reference", body: `Consult the companion ${report.wordCount.toLocaleString()}-word Meeker White Paper for complete methodology.` },
      ],
      speakerNotes: "Thank you for your time. Here are the three takeaways to anchor our next discussion.",
    });
  }

  // Re-index clean deterministic slide IDs (`slide_01`..`slide_13`)
  slides.forEach((s, idx) => {
    s.id = `slide_${String(idx + 1).padStart(2, "0")}`;
  });

  return { deckTitle, deckSubtitle, slides };
}

async function planPresentationStoryboard(
  ai: GoogleGenAI,
  report: WhitePaperReport,
  style: ReportStyle,
): Promise<DeckStoryboard> {
  const artDir = styleArtDirection(style);
  const theme = getSlideTheme(style);
  const dateCtx = getCurrentDateContext();

  const existingAssetInventory = report.assets.length > 0
    ? report.assets
        .map(a => `- id="${a.id}" | kind=${a.kind} | title="${a.title}" | caption="${a.caption}"${a.sourceNote ? ` | source="${a.sourceNote}"` : ""}`)
        .join("\n")
    : "(No pre-existing white paper assets — design bespoke Nano Banana visuals directly!)";

  const kpiBlock = (report.keyMetrics || []).length > 0
    ? report.keyMetrics!.map(m => `- ${m.value} — ${m.label}${m.note ? ` (${m.note})` : ""}`).join("\n")
    : "(Extract 4 strongest quantitative metrics directly from the research text.)";

  const prompt = `You are a Principal Presentation Designer and Editorial Art Director (combining McKinsey storytelling rigor with Apple Keynote / Economist visual craft).

Transform this research paper into a GORGEOUS, EXECUTIVE-READY **10–12 slide Google Slides deck** with rich visual variety, zero walls of text, and bespoke **Nano Banana** visual art direction.

DATE: ${dateCtx.fullDate}
STYLE THEME: ${theme.name} (${style}) — ${artDir}
PAPER TITLE: ${report.title}
SUBTITLE: ${report.subtitle || ""}
ABSTRACT: ${report.abstract}

KEY METRICS:
${kpiBlock}

EXISTING WHITE PAPER VISUAL ASSETS (reuse exact SVG data charts where data accuracy matters!):
${existingAssetInventory}

FULL RESEARCH PAPER CONTENT:
${report.markdown.slice(0, 18_000)}

DESIGN RULES (STRICT — FOLLOW EVERY ONE):
1. Produce **10 to 12 slides** telling a crisp executive story arc:
   - Slide 1: "cover" (dramatic hero cover with bespoke Nano Banana 3 artwork OR cover asset)
   - Slide 2: "executive_summary" (sharp 1-2 sentence thesis callout + 4 high-impact KPI metrics)
   - Middle Slides (7–8 slides): Dynamically mix layouts — NEVER repeat the exact same layout on consecutive slides! Use a strong variety from:
     * "split_visual_right" (left: crisp action headline + 3-4 bold-lead-in bullets; right: Nano Banana illustration OR rasterized white-paper chart)
     * "split_visual_left" (left: Nano Banana illustration OR rasterized chart; right: 3-4 crisp insights)
     * "three_pillars" (3 elevated rounded cards with numbered badges 01/02/03, sharp titles, 1-2 sentence insights, optional bottom stat tag)
     * "full_visual_showcase" (hero 16:9 Nano Banana Pro architecture diagram / infographic OR flagship chart taking center stage + bottom takeaway banner)
     * "comparison_table" (clean native table: 3-5 columns, 3-5 concise rows + bottom synthesis callout)
     * "section_divider" (optional 1 bold dark chapter break mid-deck with dramatic Nano Banana ambient artwork)
     * "recommendations_roadmap" (3-4 phased timeline cards with phase, horizon, title, 2-3 sharp actions, expected impact)
   - Final Slide: "closing_takeaways" (3 decisive executive takeaways; our renderer automatically pairs your takeaways with the paper's verified sources)
2. **NO WALLS OF TEXT**:
   - Slide titles MUST be McKinsey-style **action titles** (complete takeaway statement, max 72 chars — e.g. "Autonomous agents cut CI triage latency by 64% across production repos", NOT "Overview").
   - Bullets: max 4 per slide; each bullet has a punchy 2-4 word "lead" and concise "body" (<= 16 words). Put deep nuance into "speakerNotes" instead!
   - Table cells: crisp scannable values (<= 45 chars per cell).
3. **NANO BANANA VISUAL ART DIRECTION**:
   - Commission **EXACTLY 3 or 4 brand-new bespoke visuals** with \`source: "generate_nano_banana"\`!
   - Use \`modelTier: "nano_banana_3"\` for editorial hero art, concept illustrations, studio photography, and atmospheric visuals (CRITICAL: explicitly specify "zero text, zero words, zero letters, zero watermarks" in visual prompts for editorial illustrations so Nano Banana generates museum-grade pure imagery!).
   - Use \`modelTier: "nano_banana_pro"\` for crisp conceptual/architectural diagrams (with minimal 1-2 word clean labels on clean background matching the ${style} style).
   - Use \`aspectRatio: "4:3"\` for \`split_visual_right\`, \`split_visual_left\`, \`cover\`, and \`section_divider\` visuals; use \`aspectRatio: "16:9"\` for \`full_visual_showcase\`.
   - Reuse existing \`chart\` assets via \`source: "existing_asset"\` + \`existingAssetId\` so quantitative numbers stay 100% mathematically faithful!
4. **SPEAKER NOTES**: Write natural, conversational presenter talking points (2–4 sentences) for EVERY slide.

Return ONLY valid JSON matching this schema:
{
  "deckTitle": "Concise presentation title",
  "deckSubtitle": "Compelling 1-line deck subtitle",
  "slides": [
    {
      "layout": "cover | executive_summary | section_divider | split_visual_right | split_visual_left | full_visual_showcase | three_pillars | comparison_table | recommendations_roadmap | closing_takeaways",
      "eyebrow": "SHORT UPPERCASE TAG",
      "title": "Action headline stating the slide takeaway (<= 72 chars)",
      "subtitle": "Optional concise subheadline",
      "sectionNumber": "01 (for section_divider only)",
      "callout": "Highlighted thesis or bottom synthesis takeaway",
      "bullets": [ { "lead": "Short Bold Phrase", "body": "Crisp supporting point <= 16 words." } ],
      "metrics": [ { "value": "91%", "label": "Short Metric Label", "note": "Scope / year" } ],
      "pillars": [ { "number": "01", "title": "Pillar Title", "body": "2-sentence sharp insight.", "tag": "Key Impact" } ],
      "table": { "headers": ["Dimension", "Option A", "Option B"], "rows": [["Latency", "120 ms", "480 ms"]] },
      "roadmap": [ { "phase": "Phase 1", "horizon": "Days 1–30", "title": "Foundation", "actions": ["Action 1", "Action 2"], "impact": "Expected outcome" } ],
      "visual": {
        "source": "generate_nano_banana | existing_asset",
        "existingAssetId": "fig-1 (only when source=existing_asset)",
        "modelTier": "nano_banana_3 | nano_banana_pro",
        "aspectRatio": "4:3 | 16:9",
        "prompt": "Detailed Nano Banana studio visual prompt matching ${style} aesthetic...",
        "caption": "Concise visual caption",
        "sourceNote": "Source attribution"
      },
      "speakerNotes": "Natural presenter talking points for this slide."
    }
  ]
}`;

  const tryPlan = async (model: string) => {
    const res = await ai.models.generateContent({
      model,
      contents: prompt,
      config: { responseMimeType: "application/json", temperature: 0.35 },
    });
    return JSON.parse(cleanJsonString(res.text || "{}"));
  };

  let parsed: any;
  try {
    parsed = await tryPlan(WHITEPAPER_AUTHOR_MODEL);
  } catch (err: any) {
    console.warn(`[slides-studio] Storyboard author ${WHITEPAPER_AUTHOR_MODEL} failed, falling back to ${WHITEPAPER_FAST_MODEL}:`, err?.message || err);
    parsed = await tryPlan(WHITEPAPER_FAST_MODEL);
  }

  return normalizeDeckStoryboard(parsed, report, style);
}

// ---- 5. Stage 2: Parallel Nano Banana Visual Studio + Ephemeral Media ------

async function materializeSlideImages(opts: {
  ai: GoogleGenAI;
  store: DataStore;
  userId: string;
  report: WhitePaperReport;
  storyboard: DeckStoryboard;
  style: ReportStyle;
  publicBaseUrl: string;
  onVisualProgress?: (done: number, total: number, label: string) => Promise<void>;
}): Promise<{ imagesBySlideId: Map<string, MaterializedSlideImage>; createdTokens: string[] }> {
  const { ai, store, userId, report, storyboard, style, publicBaseUrl, onVisualProgress } = opts;
  const visualSlides = storyboard.slides.filter(s => Boolean(s.visual));
  const imagesBySlideId = new Map<string, MaterializedSlideImage>();
  const createdTokens: string[] = [];
  if (!visualSlides.length) return { imagesBySlideId, createdTokens };

  const artDir = styleArtDirection(style);
  let completed = 0;
  const expiresAt = Date.now() + 15 * 60 * 1000; // 15-minute ephemeral window

  // Process visuals in parallel (capped at 4 new Nano Banana generations + fast SVG rasterizations)
  await Promise.all(
    visualSlides.map(async (slide, idx) => {
      const directive = slide.visual!;
      try {
        let finalData: Buffer | null = null;
        let finalMime = "image/jpeg";
        let finalFileName = `${slide.id}-visual.jpg`;
        let generatedByNanoBanana = false;
        let caption = directive.caption;
        let sourceNote = directive.sourceNote;

        if (directive.source === "existing_asset" && directive.existingAssetId) {
          const meta = report.assets.find(a => a.id === directive.existingAssetId);
          const rawBlob = await store.getWhitePaperAssetBlob(userId, report.id, directive.existingAssetId);
          if (rawBlob) {
            const optimized = await optimizeSlideImageBlob(rawBlob);
            if (optimized) {
              finalData = optimized.data;
              finalMime = optimized.mimeType;
              finalFileName = optimized.fileName;
              caption = caption || meta?.caption || meta?.title;
              sourceNote = sourceNote || meta?.sourceNote;
            }
          }
        }

        // Generate fresh bespoke visual via Nano Banana 3 / Nano Banana Pro
        if (!finalData) {
          const preferredModel = directive.modelTier === "nano_banana_pro"
            ? WHITEPAPER_DIAGRAM_MODEL
            : WHITEPAPER_IMAGE_MODEL;
          const aspectRatio = directive.aspectRatio || (slide.layout === "full_visual_showcase" ? "16:9" : "4:3");
          const visualPrompt = directive.prompt
            || `High-end editorial presentation visual for "${slide.title}". ${artDir} Studio lighting, balanced negative space, crisp detail, zero text, zero watermarks.`;

          const gen = await generateImageWithGoogleModel(ai, visualPrompt, preferredModel, aspectRatio);
          const ext = gen.mimeType.includes("jpeg") || gen.mimeType.includes("jpg") ? "jpg"
            : gen.mimeType.includes("webp") ? "webp" : "png";
          const optimized = await optimizeSlideImageBlob({
            assetId: `slide-vis-${idx + 1}`,
            fileName: `slide-${idx + 1}-${slugifyTitle(slide.title).slice(0, 28)}.${ext}`,
            mimeType: gen.mimeType,
            data: gen.data,
          });
          if (optimized) {
            finalData = optimized.data;
            finalMime = optimized.mimeType;
            finalFileName = optimized.fileName;
            generatedByNanoBanana = true;
            sourceNote = sourceNote || (preferredModel === WHITEPAPER_DIAGRAM_MODEL ? "Diagram: Nano Banana Pro" : "Visual: Nano Banana 3");
          }
        }

        if (finalData && finalData.length > 500) {
          const dims = parseImageDimensions(finalData, finalMime);
          const assetId = `slide-vis-${slide.id}`;
          await store.saveWhitePaperAssetBlob(userId, report.id, {
            assetId,
            fileName: finalFileName,
            mimeType: finalMime,
            data: finalData,
          });
          const token = crypto.randomBytes(24).toString("hex");
          await store.saveEphemeralSlideMediaToken({
            token,
            userId,
            reportId: report.id,
            assetId,
            expiresAt,
          });
          createdTokens.push(token);
          const cleanBase = publicBaseUrl.replace(/\/+$/, "");
          imagesBySlideId.set(slide.id, {
            slideId: slide.id,
            assetId,
            fileName: finalFileName,
            mimeType: finalMime,
            width: dims.width,
            height: dims.height,
            url: `${cleanBase}/api/slides/media/${token}`,
            token,
            caption,
            sourceNote,
            generatedByNanoBanana,
          });
        }
      } catch (err: any) {
        console.warn(`[slides-studio] Visual materialization skipped for ${slide.id}:`, err?.message || err);
      } finally {
        completed++;
        if (onVisualProgress) {
          await onVisualProgress(completed, visualSlides.length, slide.title).catch(() => {});
        }
      }
    }),
  );

  return { imagesBySlideId, createdTokens };
}

// ---- 6. Stage 3: Pixel-Exact Native Google Slides API v1 Layout Renderer ---

interface BuiltSlideRequests {
  structureRequests: Array<Record<string, unknown>>;
  imageRequests: Array<{ slideId: string; objectId: string; request: Record<string, unknown> }>;
}

function pt(magnitude: number) {
  return { magnitude: Number(magnitude.toFixed(2)), unit: "PT" };
}

function elemProps(pageObjectId: string, x: number, y: number, w: number, h: number) {
  return {
    pageObjectId,
    size: { width: pt(w), height: pt(h) },
    transform: {
      scaleX: 1,
      scaleY: 1,
      translateX: Number(x.toFixed(2)),
      translateY: Number(y.toFixed(2)),
      unit: "PT",
    },
  };
}

function sanitizeSlideText(raw: string): string {
  return String(raw || "")
    .replace(/\r\n/g, "\n")
    .replace(/[\u0000-\u0008\u000B\u000C\u000E-\u001F]/g, "")
    .trim();
}

export function buildSlidesApiRequests(opts: {
  storyboard: DeckStoryboard;
  theme: SlideTheme;
  imagesBySlideId: Map<string, MaterializedSlideImage>;
  sources: Array<{ uri: string; title: string }>;
  dateLabel: string;
  initialSlideIdToDelete?: string;
}): BuiltSlideRequests {
  const { storyboard, theme, imagesBySlideId, sources, dateLabel, initialSlideIdToDelete } = opts;
  const reqs: Array<Record<string, unknown>> = [];
  const imageRequests: Array<{ slideId: string; objectId: string; request: Record<string, unknown> }> = [];
  let counter = 0;

  const nextId = (prefix: string): string => {
    counter++;
    const clean = prefix.replace(/[^a-zA-Z0-9_]/g, "").slice(0, 18) || "el";
    return `${clean}_${String(counter).padStart(4, "0")}`;
  };

  const setSlideBg = (slideId: string, color: RgbColor) => {
    reqs.push({
      updatePageProperties: {
        objectId: slideId,
        pageProperties: {
          pageBackgroundFill: {
            solidFill: { color: { rgbColor: color } },
          },
        },
        fields: "pageBackgroundFill.solidFill.color",
      },
    });
  };

  const addShape = (
    slideId: string,
    shapeType: "RECTANGLE" | "ROUND_RECTANGLE" | "ELLIPSE" | "TEXT_BOX",
    x: number,
    y: number,
    w: number,
    h: number,
    styleOpts?: {
      fill?: RgbColor;
      fillAlpha?: number;
      borderColor?: RgbColor;
      borderWeight?: number;
      contentAlignment?: "TOP" | "MIDDLE" | "BOTTOM";
    },
  ): string => {
    const id = nextId(shapeType === "TEXT_BOX" ? "txt" : "shp");
    reqs.push({
      createShape: {
        objectId: id,
        shapeType,
        elementProperties: elemProps(slideId, x, y, w, h),
      },
    });
    const shapeProperties: Record<string, unknown> = {};
    const fields: string[] = [];

    if (styleOpts?.fill) {
      shapeProperties.shapeBackgroundFill = {
        solidFill: {
          color: { rgbColor: styleOpts.fill },
          ...(styleOpts.fillAlpha !== undefined ? { alpha: styleOpts.fillAlpha } : {}),
        },
      };
      fields.push("shapeBackgroundFill.solidFill");
    } else {
      shapeProperties.shapeBackgroundFill = { propertyState: "NOT_RENDERED" };
      fields.push("shapeBackgroundFill.propertyState");
    }

    if (styleOpts?.borderColor) {
      shapeProperties.outline = {
        outlineFill: { solidFill: { color: { rgbColor: styleOpts.borderColor } } },
        weight: pt(styleOpts.borderWeight ?? 0.85),
        dashStyle: "SOLID",
      };
      fields.push("outline.outlineFill", "outline.weight", "outline.dashStyle");
    } else {
      shapeProperties.outline = { propertyState: "NOT_RENDERED" };
      fields.push("outline.propertyState");
    }

    if (styleOpts?.contentAlignment) {
      shapeProperties.contentAlignment = styleOpts.contentAlignment;
      fields.push("contentAlignment");
    }

    reqs.push({
      updateShapeProperties: {
        objectId: id,
        shapeProperties,
        fields: fields.join(","),
      },
    });
    return id;
  };

  const addText = (
    slideId: string,
    textRaw: string,
    x: number,
    y: number,
    w: number,
    h: number,
    opts: {
      fontFamily?: string;
      weight?: number;
      fontSize: number;
      color: RgbColor;
      italic?: boolean;
      align?: "START" | "CENTER" | "END";
      valign?: "TOP" | "MIDDLE" | "BOTTOM";
      lineSpacing?: number;
      spaceBelow?: number;
      fill?: RgbColor;
      fillAlpha?: number;
      borderColor?: RgbColor;
      shapeType?: "TEXT_BOX" | "ROUND_RECTANGLE" | "RECTANGLE";
    },
  ): string | null => {
    const text = sanitizeSlideText(textRaw);
    if (!text) return null;
    const id = addShape(slideId, opts.shapeType || "TEXT_BOX", x, y, w, h, {
      fill: opts.fill,
      fillAlpha: opts.fillAlpha,
      borderColor: opts.borderColor,
      contentAlignment: opts.valign || "TOP",
    });
    reqs.push({
      insertText: {
        objectId: id,
        insertionIndex: 0,
        text,
      },
    });
    reqs.push({
      updateTextStyle: {
        objectId: id,
        textRange: { type: "ALL" },
        style: {
          weightedFontFamily: {
            fontFamily: opts.fontFamily || theme.bodyFont,
            weight: opts.weight || 400,
          },
          fontSize: pt(opts.fontSize),
          foregroundColor: { opaqueColor: { rgbColor: opts.color } },
          italic: Boolean(opts.italic),
        },
        fields: "weightedFontFamily,fontSize,foregroundColor,italic",
      },
    });
    reqs.push({
      updateParagraphStyle: {
        objectId: id,
        textRange: { type: "ALL" },
        style: {
          alignment: opts.align || "START",
          lineSpacing: opts.lineSpacing ?? 116,
          ...(opts.spaceBelow !== undefined ? { spaceBelow: pt(opts.spaceBelow) } : {}),
        },
        fields: opts.spaceBelow !== undefined ? "alignment,lineSpacing,spaceBelow" : "alignment,lineSpacing",
      },
    });
    return id;
  };

  const addStyledBullets = (
    slideId: string,
    bullets: SlideBullet[],
    x: number,
    y: number,
    w: number,
    h: number,
    opts: {
      dark?: boolean;
      fontSize?: number;
      accentColor?: RgbColor;
      spaceBelow?: number;
      lineSpacing?: number;
    } = {},
  ) => {
    const valid = bullets.filter(b => sanitizeSlideText(b.lead) || sanitizeSlideText(b.body));
    if (!valid.length) return;
    const id = addShape(slideId, "TEXT_BOX", x, y, w, h, { contentAlignment: "TOP" });

    const accent = opts.accentColor || (opts.dark ? theme.accentSecondary : theme.accent);
    const bodyColor = opts.dark ? theme.inkOnDark : theme.ink;
    const mutedBody = opts.dark ? theme.inkMutedOnDark : theme.inkMuted;
    const fontSize = opts.fontSize ?? (valid.length >= 4 ? 11.2 : 12.2);

    interface RunSpan { start: number; end: number; color: RgbColor; weight: number }
    const spans: RunSpan[] = [];
    const lines: string[] = [];
    let cursor = 0;

    for (let i = 0; i < valid.length; i++) {
      const lead = sanitizeSlideText(valid[i].lead);
      const body = sanitizeSlideText(valid[i].body);
      const glyph = "▸  ";
      let line = glyph;
      spans.push({ start: cursor, end: cursor + 1, color: accent, weight: 700 });

      if (lead && body) {
        const leadStart = cursor + glyph.length;
        line += `${lead} — ${body}`;
        spans.push({ start: leadStart, end: leadStart + lead.length, color: bodyColor, weight: 700 });
        spans.push({ start: leadStart + lead.length, end: cursor + line.length, color: mutedBody, weight: 400 });
      } else {
        const text = lead || body;
        const textStart = cursor + glyph.length;
        line += text;
        spans.push({ start: textStart, end: textStart + text.length, color: bodyColor, weight: 500 });
      }
      lines.push(line);
      cursor += line.length + 1; // +1 for "\n"
    }

    const fullText = lines.join("\n");
    reqs.push({ insertText: { objectId: id, insertionIndex: 0, text: fullText } });
    reqs.push({
      updateTextStyle: {
        objectId: id,
        textRange: { type: "ALL" },
        style: {
          weightedFontFamily: { fontFamily: theme.bodyFont, weight: 400 },
          fontSize: pt(fontSize),
          foregroundColor: { opaqueColor: { rgbColor: bodyColor } },
        },
        fields: "weightedFontFamily,fontSize,foregroundColor",
      },
    });
    for (const sp of spans) {
      if (sp.end <= sp.start) continue;
      reqs.push({
        updateTextStyle: {
          objectId: id,
          textRange: { type: "FIXED_RANGE", startIndex: sp.start, endIndex: sp.end },
          style: {
            weightedFontFamily: { fontFamily: theme.bodyFont, weight: sp.weight },
            foregroundColor: { opaqueColor: { rgbColor: sp.color } },
          },
          fields: "weightedFontFamily,foregroundColor",
        },
      });
    }
    reqs.push({
      updateParagraphStyle: {
        objectId: id,
        textRange: { type: "ALL" },
        style: {
          alignment: "START",
          lineSpacing: opts.lineSpacing ?? 122,
          spaceBelow: pt(opts.spaceBelow ?? (valid.length >= 4 ? 9 : 12)),
        },
        fields: "alignment,lineSpacing,spaceBelow",
      },
    });
  };

  const splitBulletTypography = (bullets: SlideBullet[], hasCallout: boolean) => {
    const totalChars = bullets.reduce(
      (sum, b) => sum + sanitizeSlideText(b.lead).length + sanitizeSlideText(b.body).length,
      0,
    );
    if (hasCallout && (bullets.length >= 4 || totalChars > 280)) {
      return { fontSize: 9.8, spaceBelow: 5.5, lineSpacing: 114 };
    }
    if (hasCallout && (bullets.length >= 3 && totalChars > 210)) {
      return { fontSize: 10.6, spaceBelow: 7, lineSpacing: 118 };
    }
    if (!hasCallout && bullets.length >= 4 && totalChars > 340) {
      return { fontSize: 10.6, spaceBelow: 7.5, lineSpacing: 118 };
    }
    return {};
  };

  const addSlideHeader = (slideId: string, slide: SlideSpec, opts?: { maxWidth?: number; compact?: boolean }) => {
    const w = opts?.maxWidth ?? CONTENT_WIDTH;
    const eyebrowY = opts?.compact ? 16 : 20;
    const titleY = opts?.compact ? 31 : 36;
    const titleH = opts?.compact ? 38 : 48;
    const titleSize = slide.title.length > 96 ? 15.5 : slide.title.length > 74 ? 17.5 : slide.title.length > 54 ? 19.5 : 21.5;

    if (slide.eyebrow) {
      addText(slideId, slide.eyebrow, MARGIN_X, eyebrowY, w, 14, {
        fontFamily: theme.monoFont,
        weight: 600,
        fontSize: 8.5,
        color: theme.accent,
        lineSpacing: 100,
      });
    }
    addText(slideId, slide.title, MARGIN_X, titleY, w, titleH, {
      fontFamily: theme.displayFont,
      weight: 700,
      fontSize: titleSize,
      color: theme.ink,
      lineSpacing: 112,
    });
    // Crisp editorial hairline rule
    const ruleY = opts?.compact ? 72 : 86;
    addShape(slideId, "RECTANGLE", MARGIN_X, ruleY, 44, 2.5, { fill: theme.accent });
    addShape(slideId, "RECTANGLE", MARGIN_X + 48, ruleY + 0.9, w - 48, 0.75, { fill: theme.cardBorder });
  };

  const addSlideFooter = (slideId: string, slideNum: number, totalSlides: number, dark = false) => {
    const footerY = SLIDE_HEIGHT_PT - 22;
    const textColor = dark ? theme.inkMutedOnDark : theme.inkMuted;
    if (!dark) {
      addShape(slideId, "RECTANGLE", MARGIN_X, footerY - 4, CONTENT_WIDTH, 0.5, { fill: theme.cardBorder });
    }
    const shortDeckTitle = storyboard.deckTitle.length > 64
      ? `${storyboard.deckTitle.slice(0, 61)}…`
      : storyboard.deckTitle;
    addText(slideId, `MEEKER RESEARCH  ·  ${shortDeckTitle}`, MARGIN_X, footerY, 520, 14, {
      fontFamily: theme.monoFont,
      weight: 500,
      fontSize: 7.5,
      color: textColor,
      lineSpacing: 100,
    });
    addText(
      slideId,
      `${String(slideNum).padStart(2, "0")} / ${String(totalSlides).padStart(2, "0")}`,
      SLIDE_WIDTH_PT - MARGIN_X - 72,
      footerY,
      72,
      14,
      {
        fontFamily: theme.monoFont,
        weight: 600,
        fontSize: 8,
        color: dark ? theme.inkOnDark : theme.accent,
        align: "END",
        lineSpacing: 100,
      },
    );
  };

  const addFramedVisual = (
    slideId: string,
    img: MaterializedSlideImage | undefined,
    frame: { x: number; y: number; w: number; h: number },
    opts?: { darkFrame?: boolean; showCaption?: boolean; pad?: number },
  ) => {
    const showCaption = opts?.showCaption !== false;
    const captionBandH = showCaption && (img?.caption || img?.sourceNote) ? 34 : 0;
    const cardBg = opts?.darkFrame ? theme.darkSurface : theme.cardBg;
    const borderColor = opts?.darkFrame ? theme.accent : theme.cardBorder;
    const pad = opts?.pad ?? 8;

    addShape(slideId, "ROUND_RECTANGLE", frame.x, frame.y, frame.w, frame.h, {
      fill: cardBg,
      borderColor,
      borderWeight: 0.9,
    });

    if (img) {
      const innerBox = {
        x: frame.x + pad,
        y: frame.y + pad,
        w: Math.max(20, frame.w - pad * 2),
        h: Math.max(20, frame.h - pad * 2 - captionBandH),
      };
      const fitted = fitBoxToAspect(innerBox, img.width, img.height);
      const imgId = nextId("img");
      imageRequests.push({
        slideId,
        objectId: imgId,
        request: {
          createImage: {
            objectId: imgId,
            url: img.url,
            elementProperties: elemProps(slideId, fitted.x, fitted.y, fitted.w, fitted.h),
          },
        },
      });
    }

    if (showCaption && (img?.caption || img?.sourceNote)) {
      const capText = [img?.caption, img?.sourceNote].filter(Boolean).join("  ·  ").slice(0, 140);
      addText(slideId, capText, frame.x + 10, frame.y + frame.h - captionBandH + 2, frame.w - 20, captionBandH - 4, {
        fontFamily: theme.bodyFont,
        weight: 400,
        fontSize: 8,
        italic: true,
        color: opts?.darkFrame ? theme.inkMutedOnDark : theme.inkMuted,
        valign: "MIDDLE",
        lineSpacing: 108,
      });
    }
  };

  // ---- Render Every Slide ----
  const totalSlides = storyboard.slides.length;

  storyboard.slides.forEach((slide, idx) => {
    const slideId = slide.id;
    const slideNum = idx + 1;
    const img = imagesBySlideId.get(slideId);

    reqs.push({
      createSlide: {
        objectId: slideId,
        insertionIndex: idx,
        slideLayoutReference: { predefinedLayout: "BLANK" },
      },
    });

    switch (slide.layout) {
      // 1. HERO COVER SLIDE
      case "cover": {
        setSlideBg(slideId, theme.darkBg);
        // Subtle vertical accent stripe on left edge
        addShape(slideId, "RECTANGLE", 0, 0, 7, SLIDE_HEIGHT_PT, { fill: theme.accent });
        // Eyebrow pill
        addText(slideId, slide.eyebrow || "MEEKER RESEARCH · EXECUTIVE BRIEFING", MARGIN_X, 42, 260, 20, {
          fontFamily: theme.monoFont,
          weight: 600,
          fontSize: 8.5,
          color: theme.inkOnDark,
          fill: theme.darkSurface,
          borderColor: theme.accent,
          shapeType: "ROUND_RECTANGLE",
          align: "CENTER",
          valign: "MIDDLE",
        });

        const hasArt = Boolean(img);
        const textW = hasArt ? 330 : CONTENT_WIDTH - 40;
        const titleSize = slide.title.length > 90 ? 19.5 : slide.title.length > 72 ? 22 : slide.title.length > 52 ? 26 : 31;
        addText(slideId, slide.title, MARGIN_X, 82, textW, 132, {
          fontFamily: theme.displayFont,
          weight: 700,
          fontSize: titleSize,
          color: theme.inkOnDark,
          lineSpacing: 112,
        });

        // Accent divider bar
        addShape(slideId, "RECTANGLE", MARGIN_X, 224, 56, 3.2, { fill: theme.accent });

        const coverSub = slide.subtitle || storyboard.deckSubtitle;
        if (coverSub) {
          addText(slideId, coverSub, MARGIN_X, 238, textW, 82, {
            fontFamily: theme.bodyFont,
            weight: 400,
            fontSize: coverSub.length > 140 ? 10.8 : 12.5,
            color: theme.inkMutedOnDark,
            lineSpacing: coverSub.length > 140 ? 120 : 128,
          });
        }

        // Bottom metadata bar
        const metaLine = `${dateLabel}  ·  ${sources.length} Verified Sources  ·  ${theme.name}`;
        addText(slideId, metaLine, MARGIN_X, SLIDE_HEIGHT_PT - 42, textW, 18, {
          fontFamily: theme.monoFont,
          weight: 500,
          fontSize: 8.5,
          color: theme.inkMutedOnDark,
        });

        // Right-side Nano Banana cover artwork panel
        if (img) {
          addFramedVisual(
            slideId,
            img,
            { x: 386, y: 30, w: 300, h: 345 },
            { darkFrame: true, showCaption: false, pad: 10 },
          );
        }
        break;
      }

      // 2. EXECUTIVE SUMMARY + 4 KPI CARDS
      case "executive_summary": {
        setSlideBg(slideId, theme.canvasBg);
        addSlideHeader(slideId, slide);

        // Thesis callout box with vertical accent ribbon
        const thesisText = slide.callout || slide.subtitle || storyboard.deckSubtitle;
        addShape(slideId, "ROUND_RECTANGLE", MARGIN_X, 98, CONTENT_WIDTH, 76, {
          fill: theme.cardBg,
          borderColor: theme.cardBorder,
        });
        addShape(slideId, "RECTANGLE", MARGIN_X, 98, 5, 76, { fill: theme.accent });
        addText(slideId, "EXECUTIVE THESIS", MARGIN_X + 18, 106, 200, 12, {
          fontFamily: theme.monoFont,
          weight: 700,
          fontSize: 7.5,
          color: theme.accent,
        });
        addText(slideId, thesisText, MARGIN_X + 18, 120, CONTENT_WIDTH - 32, 48, {
          fontFamily: theme.bodyFont,
          weight: 500,
          fontSize: 12.2,
          color: theme.ink,
          lineSpacing: 124,
        });

        // 4 KPI Metric Cards
        const kpis = (slide.metrics && slide.metrics.length > 0 ? slide.metrics : []).slice(0, 4);
        if (kpis.length > 0) {
          const gap = 14;
          const cardW = (CONTENT_WIDTH - gap * (kpis.length - 1)) / kpis.length;
          const cardY = 192;
          const cardH = 166;
          kpis.forEach((m, mIdx) => {
            const cx = MARGIN_X + mIdx * (cardW + gap);
            const barColor = mIdx % 2 === 0 ? theme.accent : theme.accentSecondary;
            addShape(slideId, "ROUND_RECTANGLE", cx, cardY, cardW, cardH, {
              fill: theme.cardBg,
              borderColor: theme.cardBorder,
            });
            addShape(slideId, "RECTANGLE", cx, cardY, cardW, 4.5, { fill: barColor });
            const valSize = m.value.length > 9 ? 20 : m.value.length > 6 ? 24 : 28;
            addText(slideId, m.value, cx + 14, cardY + 20, cardW - 28, 42, {
              fontFamily: theme.displayFont,
              weight: 700,
              fontSize: valSize,
              color: barColor,
              lineSpacing: 105,
            });
            addText(slideId, m.label, cx + 14, cardY + 68, cardW - 28, 42, {
              fontFamily: theme.bodyFont,
              weight: 700,
              fontSize: 11,
              color: theme.ink,
              lineSpacing: 118,
            });
            if (m.note) {
              addText(slideId, m.note, cx + 14, cardY + 114, cardW - 28, 40, {
                fontFamily: theme.bodyFont,
                weight: 400,
                fontSize: 9.2,
                color: theme.inkMuted,
                lineSpacing: 118,
              });
            }
          });
        } else if (slide.bullets?.length) {
          addStyledBullets(slideId, slide.bullets, MARGIN_X, 194, CONTENT_WIDTH, 168);
        }

        addSlideFooter(slideId, slideNum, totalSlides);
        break;
      }

      // 3. DRAMATIC CHAPTER / SECTION DIVIDER
      case "section_divider": {
        setSlideBg(slideId, theme.darkBg);
        addShape(slideId, "RECTANGLE", 0, 0, SLIDE_WIDTH_PT, 5, { fill: theme.accent });

        const hasArt = Boolean(img);
        const leftW = hasArt ? 350 : CONTENT_WIDTH - 40;
        addText(slideId, slide.sectionNumber || String(slideNum).padStart(2, "0"), MARGIN_X, 56, 120, 64, {
          fontFamily: theme.monoFont,
          weight: 700,
          fontSize: 52,
          color: theme.accent,
          lineSpacing: 100,
        });
        if (slide.eyebrow) {
          addText(slideId, slide.eyebrow, MARGIN_X, 126, leftW, 16, {
            fontFamily: theme.monoFont,
            weight: 600,
            fontSize: 9,
            color: theme.inkMutedOnDark,
          });
        }
        addText(slideId, slide.title, MARGIN_X, 148, leftW, 108, {
          fontFamily: theme.displayFont,
          weight: 700,
          fontSize: slide.title.length > 82 ? 20 : slide.title.length > 58 ? 23.5 : 28,
          color: theme.inkOnDark,
          lineSpacing: 114,
        });
        addShape(slideId, "RECTANGLE", MARGIN_X, 266, 52, 3, { fill: theme.accentSecondary });
        const dividerSub = slide.subtitle || slide.callout || "";
        if (dividerSub) {
          addText(slideId, dividerSub, MARGIN_X, 280, leftW, 74, {
            fontFamily: theme.bodyFont,
            weight: 400,
            fontSize: dividerSub.length > 130 ? 11 : 12.5,
            color: theme.inkMutedOnDark,
            lineSpacing: dividerSub.length > 130 ? 120 : 126,
          });
        }

        if (img) {
          addFramedVisual(
            slideId,
            img,
            { x: 408, y: 46, w: 276, h: 308 },
            { darkFrame: true, showCaption: false, pad: 10 },
          );
        }
        addSlideFooter(slideId, slideNum, totalSlides, true);
        break;
      }

      // 4. SPLIT: NARRATIVE LEFT + BESPOKE VISUAL RIGHT
      case "split_visual_right": {
        setSlideBg(slideId, theme.canvasBg);
        addSlideHeader(slideId, slide);

        const leftW = img ? 304 : CONTENT_WIDTH;
        const bodyTop = 98;
        const hasCallout = Boolean(slide.callout);
        const bulletsH = hasCallout ? 204 : 262;

        if (slide.bullets?.length) {
          addStyledBullets(
            slideId,
            slide.bullets,
            MARGIN_X,
            bodyTop,
            leftW,
            bulletsH,
            splitBulletTypography(slide.bullets, hasCallout),
          );
        } else if (slide.subtitle) {
          addText(slideId, slide.subtitle, MARGIN_X, bodyTop, leftW, bulletsH, {
            fontFamily: theme.bodyFont,
            weight: 400,
            fontSize: 13,
            color: theme.ink,
            lineSpacing: 130,
          });
        }

        if (slide.callout) {
          addShape(slideId, "ROUND_RECTANGLE", MARGIN_X, 310, leftW, 52, {
            fill: theme.accentSoft,
            borderColor: theme.accent,
            borderWeight: 0.75,
          });
          addText(slideId, slide.callout, MARGIN_X + 12, 314, leftW - 24, 44, {
            fontFamily: theme.bodyFont,
            weight: 600,
            fontSize: slide.callout.length > 130 ? 8.8 : 9.8,
            color: theme.ink,
            valign: "MIDDLE",
            lineSpacing: slide.callout.length > 130 ? 112 : 118,
          });
        }

        if (img) {
          addFramedVisual(slideId, img, { x: MARGIN_X + leftW + 18, y: 98, w: CONTENT_WIDTH - leftW - 18, h: 264 });
        }
        addSlideFooter(slideId, slideNum, totalSlides);
        break;
      }

      // 5. SPLIT: BESPOKE VISUAL LEFT + INSIGHTS RIGHT
      case "split_visual_left": {
        setSlideBg(slideId, theme.canvasBg);
        addSlideHeader(slideId, slide);

        const visualW = img ? 326 : 0;
        const rightX = img ? MARGIN_X + visualW + 18 : MARGIN_X;
        const rightW = img ? CONTENT_WIDTH - visualW - 18 : CONTENT_WIDTH;

        if (img) {
          addFramedVisual(slideId, img, { x: MARGIN_X, y: 98, w: visualW, h: 264 });
        }

        const hasCallout = Boolean(slide.callout);
        const bulletsH = hasCallout ? 204 : 262;
        if (slide.bullets?.length) {
          addStyledBullets(
            slideId,
            slide.bullets,
            rightX,
            98,
            rightW,
            bulletsH,
            splitBulletTypography(slide.bullets, hasCallout),
          );
        } else if (slide.subtitle) {
          addText(slideId, slide.subtitle, rightX, 98, rightW, bulletsH, {
            fontFamily: theme.bodyFont,
            weight: 400,
            fontSize: 13,
            color: theme.ink,
            lineSpacing: 130,
          });
        }

        if (slide.callout) {
          addShape(slideId, "ROUND_RECTANGLE", rightX, 310, rightW, 52, {
            fill: theme.cardBg,
            borderColor: theme.accent,
            borderWeight: 0.9,
          });
          addShape(slideId, "RECTANGLE", rightX, 310, 4, 52, { fill: theme.accent });
          addText(slideId, slide.callout, rightX + 12, 314, rightW - 20, 44, {
            fontFamily: theme.bodyFont,
            weight: 600,
            fontSize: slide.callout.length > 130 ? 8.8 : 9.8,
            color: theme.ink,
            valign: "MIDDLE",
            lineSpacing: slide.callout.length > 130 ? 112 : 118,
          });
        }
        addSlideFooter(slideId, slideNum, totalSlides);
        break;
      }

      // 6. FULL-WIDTH VISUAL SHOWCASE + TAKEAWAY BANNER
      case "full_visual_showcase": {
        setSlideBg(slideId, theme.canvasBg);
        addSlideHeader(slideId, slide, { compact: true });

        const bannerH = slide.callout ? 42 : 0;
        const visualH = bannerH ? 248 : 294;
        if (img) {
          addFramedVisual(slideId, img, { x: MARGIN_X, y: 80, w: CONTENT_WIDTH, h: visualH }, { pad: 8 });
        } else if (slide.bullets?.length) {
          addStyledBullets(slideId, slide.bullets, MARGIN_X, 86, CONTENT_WIDTH, visualH);
        }

        if (slide.callout) {
          const bannerY = 80 + visualH + 8;
          addShape(slideId, "ROUND_RECTANGLE", MARGIN_X, bannerY, CONTENT_WIDTH, bannerH, {
            fill: theme.darkBg,
          });
          addShape(slideId, "RECTANGLE", MARGIN_X, bannerY, 5, bannerH, { fill: theme.accent });
          addText(slideId, slide.callout, MARGIN_X + 16, bannerY + 4, CONTENT_WIDTH - 28, bannerH - 8, {
            fontFamily: theme.bodyFont,
            weight: 600,
            fontSize: 10.5,
            color: theme.inkOnDark,
            valign: "MIDDLE",
            lineSpacing: 118,
          });
        }
        addSlideFooter(slideId, slideNum, totalSlides);
        break;
      }

      // 7. THREE-COLUMN PILLARS CARD GRID
      case "three_pillars": {
        setSlideBg(slideId, theme.canvasBg);
        addSlideHeader(slideId, slide);

        const pillars: SlidePillar[] = (slide.pillars && slide.pillars.length > 0
          ? slide.pillars
          : (slide.bullets || []).slice(0, 3).map((b, bIdx): SlidePillar => ({
              number: `0${bIdx + 1}`,
              title: b.lead || `Pillar ${bIdx + 1}`,
              body: b.body,
            }))
        ).slice(0, 3);

        const topY = slide.subtitle ? 120 : 102;
        if (slide.subtitle) {
          addText(slideId, slide.subtitle, MARGIN_X, 94, CONTENT_WIDTH, 22, {
            fontFamily: theme.bodyFont,
            weight: 400,
            fontSize: 10.8,
            color: theme.inkMuted,
          });
        }

        const gap = 16;
        const count = Math.max(1, pillars.length);
        const cardW = (CONTENT_WIDTH - gap * (count - 1)) / count;
        const cardH = 368 - topY;

        pillars.forEach((p, pIdx) => {
          const cx = MARGIN_X + pIdx * (cardW + gap);
          const capColor = pIdx === 1 ? theme.accentSecondary : theme.accent;
          addShape(slideId, "ROUND_RECTANGLE", cx, topY, cardW, cardH, {
            fill: theme.cardBg,
            borderColor: theme.cardBorder,
          });
          addShape(slideId, "RECTANGLE", cx, topY, cardW, 5, { fill: capColor });

          // Numbered badge
          addText(slideId, p.number || `0${pIdx + 1}`, cx + 16, topY + 18, 34, 24, {
            fontFamily: theme.monoFont,
            weight: 700,
            fontSize: 11,
            color: theme.inkOnDark,
            fill: capColor,
            shapeType: "ROUND_RECTANGLE",
            align: "CENTER",
            valign: "MIDDLE",
          });

          addText(slideId, p.title, cx + 16, topY + 52, cardW - 32, 46, {
            fontFamily: theme.displayFont,
            weight: 700,
            fontSize: 14,
            color: theme.ink,
            lineSpacing: 114,
          });

          addText(slideId, p.body, cx + 16, topY + 102, cardW - 32, cardH - (p.tag ? 148 : 114), {
            fontFamily: theme.bodyFont,
            weight: 400,
            fontSize: 10.6,
            color: theme.inkMuted,
            lineSpacing: 128,
          });

          if (p.tag) {
            addText(slideId, p.tag, cx + 16, topY + cardH - 34, cardW - 32, 22, {
              fontFamily: theme.monoFont,
              weight: 600,
              fontSize: 8.5,
              color: capColor,
              fill: theme.accentSoft,
              shapeType: "ROUND_RECTANGLE",
              align: "CENTER",
              valign: "MIDDLE",
            });
          }
        });
        addSlideFooter(slideId, slideNum, totalSlides);
        break;
      }

      // 8. NATIVE GOOGLE SLIDES STYLED COMPARISON TABLE
      case "comparison_table": {
        setSlideBg(slideId, theme.canvasBg);
        addSlideHeader(slideId, slide);

        if (slide.table && slide.table.headers.length >= 2 && slide.table.rows.length >= 1) {
          const cols = slide.table.headers.length;
          const totalRows = 1 + slide.table.rows.length;
          const tableId = nextId("tbl");
          const tableH = slide.callout ? 214 : 258;
          reqs.push({
            createTable: {
              objectId: tableId,
              elementProperties: elemProps(slideId, MARGIN_X, 98, CONTENT_WIDTH, tableH),
              rows: totalRows,
              columns: cols,
            },
          });

          const allRows: string[][] = [slide.table.headers, ...slide.table.rows];
          for (let r = 0; r < totalRows; r++) {
            const isHeader = r === 0;
            const bg = isHeader ? theme.tableHeaderBg : r % 2 === 0 ? theme.tableStripeBg : theme.cardBg;
            const fg = isHeader ? theme.tableHeaderInk : theme.ink;
            for (let c = 0; c < cols; c++) {
              reqs.push({
                updateTableCellProperties: {
                  objectId: tableId,
                  tableRange: {
                    location: { rowIndex: r, columnIndex: c },
                    rowSpan: 1,
                    columnSpan: 1,
                  },
                  tableCellProperties: {
                    tableCellBackgroundFill: {
                      solidFill: { color: { rgbColor: bg } },
                    },
                    contentAlignment: "MIDDLE",
                  },
                  fields: "tableCellBackgroundFill.solidFill.color,contentAlignment",
                },
              });
              const cellText = sanitizeSlideText(allRows[r]?.[c] || "—");
              if (cellText) {
                reqs.push({
                  insertText: {
                    objectId: tableId,
                    cellLocation: { rowIndex: r, columnIndex: c },
                    insertionIndex: 0,
                    text: cellText,
                  },
                });
                reqs.push({
                  updateTextStyle: {
                    objectId: tableId,
                    cellLocation: { rowIndex: r, columnIndex: c },
                    textRange: { type: "ALL" },
                    style: {
                      weightedFontFamily: {
                        fontFamily: theme.bodyFont,
                        weight: isHeader || c === 0 ? 700 : 400,
                      },
                      fontSize: pt(isHeader ? 9.8 : 9.4),
                      foregroundColor: { opaqueColor: { rgbColor: fg } },
                    },
                    fields: "weightedFontFamily,fontSize,foregroundColor",
                  },
                });
                reqs.push({
                  updateParagraphStyle: {
                    objectId: tableId,
                    cellLocation: { rowIndex: r, columnIndex: c },
                    textRange: { type: "ALL" },
                    style: {
                      alignment: "START",
                      lineSpacing: 112,
                    },
                    fields: "alignment,lineSpacing",
                  },
                });
              }
            }
          }
          reqs.push({
            updateTableBorderProperties: {
              objectId: tableId,
              tableRange: {
                location: { rowIndex: 0, columnIndex: 0 },
                rowSpan: totalRows,
                columnSpan: cols,
              },
              borderPosition: "INNER_HORIZONTAL",
              tableBorderProperties: {
                tableBorderFill: { solidFill: { color: { rgbColor: theme.cardBorder } } },
                weight: pt(0.6),
                dashStyle: "SOLID",
              },
              fields: "tableBorderFill.solidFill.color,weight,dashStyle",
            },
          });
        } else if (slide.bullets?.length) {
          addStyledBullets(slideId, slide.bullets, MARGIN_X, 98, CONTENT_WIDTH, 220);
        }

        if (slide.callout) {
          addShape(slideId, "ROUND_RECTANGLE", MARGIN_X, 322, CONTENT_WIDTH, 42, {
            fill: theme.accentSoft,
            borderColor: theme.accent,
            borderWeight: 0.75,
          });
          addText(slideId, slide.callout, MARGIN_X + 14, 326, CONTENT_WIDTH - 28, 34, {
            fontFamily: theme.bodyFont,
            weight: 600,
            fontSize: 10.2,
            color: theme.ink,
            valign: "MIDDLE",
          });
        }
        addSlideFooter(slideId, slideNum, totalSlides);
        break;
      }

      // 9. PHASED EXECUTION ROADMAP
      case "recommendations_roadmap": {
        setSlideBg(slideId, theme.canvasBg);
        addSlideHeader(slideId, slide);

        const steps: SlideRoadmapStep[] = (slide.roadmap && slide.roadmap.length > 0
          ? slide.roadmap
          : (slide.bullets || []).slice(0, 3).map((b, i) => ({
              phase: `Phase ${i + 1}`,
              horizon: `Step ${i + 1}`,
              title: b.lead || `Priority ${i + 1}`,
              actions: [b.body],
            }))
        ).slice(0, 4);

        const count = Math.max(1, steps.length);
        const gap = 12;
        const cardW = (CONTENT_WIDTH - gap * (count - 1)) / count;

        // Horizontal timeline rail behind phase pills
        addShape(slideId, "RECTANGLE", MARGIN_X + 20, 114, CONTENT_WIDTH - 40, 2.2, { fill: theme.cardBorder });

        steps.forEach((step, sIdx) => {
          const cx = MARGIN_X + sIdx * (cardW + gap);
          const pillColor = sIdx % 2 === 0 ? theme.accent : theme.accentSecondary;

          // Phase pill
          const pillLabel = step.horizon ? `${step.phase} · ${step.horizon}` : step.phase;
          addText(slideId, pillLabel, cx, 102, cardW, 24, {
            fontFamily: theme.monoFont,
            weight: 700,
            fontSize: 8.2,
            color: theme.inkOnDark,
            fill: pillColor,
            shapeType: "ROUND_RECTANGLE",
            align: "CENTER",
            valign: "MIDDLE",
          });

          // Card body
          addShape(slideId, "ROUND_RECTANGLE", cx, 134, cardW, 230, {
            fill: theme.cardBg,
            borderColor: theme.cardBorder,
          });
          addText(slideId, step.title, cx + 12, 144, cardW - 24, 40, {
            fontFamily: theme.displayFont,
            weight: 700,
            fontSize: 12.5,
            color: theme.ink,
            lineSpacing: 114,
          });

          const actionBullets: SlideBullet[] = step.actions.map(a => ({ lead: "", body: a }));
          addStyledBullets(slideId, actionBullets, cx + 12, 188, cardW - 24, step.impact ? 124 : 166, {
            fontSize: 9.6,
            accentColor: pillColor,
            spaceBelow: 6,
          });

          if (step.impact) {
            addText(slideId, step.impact, cx + 12, 322, cardW - 24, 34, {
              fontFamily: theme.bodyFont,
              weight: 600,
              fontSize: 8.6,
              color: pillColor,
              fill: theme.accentSoft,
              shapeType: "ROUND_RECTANGLE",
              valign: "MIDDLE",
              lineSpacing: 112,
            });
          }
        });
        addSlideFooter(slideId, slideNum, totalSlides);
        break;
      }

      // 10. CLOSING TAKEAWAYS + CURATED SOURCES
      case "closing_takeaways": {
        setSlideBg(slideId, theme.darkBg);
        addShape(slideId, "RECTANGLE", 0, 0, SLIDE_WIDTH_PT, 5, { fill: theme.accent });

        addText(slideId, slide.eyebrow || "SYNTHESIS & KEY TAKEAWAYS", MARGIN_X, 26, 380, 14, {
          fontFamily: theme.monoFont,
          weight: 600,
          fontSize: 8.5,
          color: theme.accentSecondary,
        });
        addText(slideId, slide.title, MARGIN_X, 42, 410, 48, {
          fontFamily: theme.displayFont,
          weight: 700,
          fontSize: 22,
          color: theme.inkOnDark,
          lineSpacing: 112,
        });

        const takeaways = (slide.bullets || []).slice(0, 3);
        takeaways.forEach((tk, tIdx) => {
          const ty = 104 + tIdx * 86;
          addShape(slideId, "ROUND_RECTANGLE", MARGIN_X, ty, 392, 74, {
            fill: theme.darkSurface,
            borderColor: theme.accent,
            borderWeight: 0.7,
          });
          addText(slideId, `0${tIdx + 1}`, MARGIN_X + 12, ty + 14, 28, 24, {
            fontFamily: theme.monoFont,
            weight: 700,
            fontSize: 10.5,
            color: theme.inkOnDark,
            fill: theme.accent,
            shapeType: "ROUND_RECTANGLE",
            align: "CENTER",
            valign: "MIDDLE",
          });
          addText(slideId, tk.lead || `Takeaway ${tIdx + 1}`, MARGIN_X + 50, ty + 10, 330, 18, {
            fontFamily: theme.bodyFont,
            weight: 700,
            fontSize: 11.2,
            color: theme.inkOnDark,
          });
          addText(slideId, tk.body, MARGIN_X + 50, ty + 29, 330, 40, {
            fontFamily: theme.bodyFont,
            weight: 400,
            fontSize: 9.8,
            color: theme.inkMutedOnDark,
            lineSpacing: 118,
          });
        });

        // Right-hand Sources & Colophon Panel
        const panelX = 446;
        const panelW = SLIDE_WIDTH_PT - MARGIN_X - panelX; // 238 pt
        addShape(slideId, "ROUND_RECTANGLE", panelX, 44, panelW, 316, {
          fill: theme.darkSurface,
          borderColor: theme.accentSecondary,
          borderWeight: 0.75,
        });
        addText(slideId, "VERIFIED SOURCES", panelX + 16, 58, panelW - 32, 14, {
          fontFamily: theme.monoFont,
          weight: 700,
          fontSize: 8.5,
          color: theme.accentSecondary,
        });

        const sourceLines = sources.slice(0, 6).map((s, sIdx) => {
          let host = "";
          try { host = new URL(s.uri).hostname.replace(/^www\./, ""); } catch {}
          const label = sanitizeSlideText(s.title || host || s.uri).slice(0, 64);
          return `[${sIdx + 1}]  ${label}`;
        });
        const sourcesText = sourceLines.length > 0
          ? sourceLines.join("\n")
          : "Grounded via Meeker Research Studio & Google Search.";
        addText(slideId, sourcesText, panelX + 16, 80, panelW - 32, 224, {
          fontFamily: theme.bodyFont,
          weight: 400,
          fontSize: 8.8,
          color: theme.inkMutedOnDark,
          lineSpacing: 132,
          spaceBelow: 6,
        });

        addText(slideId, `Produced by Meeker Slides Studio\nVisuals by Nano Banana 3 & Pro`, panelX + 16, 316, panelW - 32, 34, {
          fontFamily: theme.monoFont,
          weight: 500,
          fontSize: 7.8,
          color: theme.inkMutedOnDark,
          lineSpacing: 124,
        });

        addSlideFooter(slideId, slideNum, totalSlides, true);
        break;
      }
    }
  });

  // Delete the empty default slide created by presentations.create
  if (initialSlideIdToDelete) {
    reqs.push({ deleteObject: { objectId: initialSlideIdToDelete } });
  }

  return { structureRequests: reqs, imageRequests };
}

// ---- 7. Public Async Job Orchestrator --------------------------------------

export async function startGoogleSlidesJob(opts: {
  store: DataStore;
  userId: string;
  reportId: string;
  googleAccessToken: string;
  publicBaseUrl: string;
  style?: ReportStyle;
  force?: boolean;
  fallbackReport?: FallbackWhitePaperSeed;
}): Promise<WhitePaperReport> {
  const { store, userId, reportId, googleAccessToken, publicBaseUrl, force, fallbackReport } = opts;
  let report = await store.getWhitePaperReport(userId, reportId);

  // Allow creating Google Slides directly from any grounded research brief OR cached report
  if (!report && fallbackReport && fallbackReport.markdown.trim().length >= 40) {
    const nowSeed = new Date().toISOString();
    const wc = fallbackReport.wordCount || fallbackReport.markdown.trim().split(/\s+/).length;
    report = await store.upsertWhitePaperReport({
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
    console.log(`[slides-studio] Hydrated report ${reportId} under user ${userId} for Google Slides generation`);
  }

  if (!report) throw new Error("Research report not found");
  if (report.status !== "completed") {
    throw new Error("Wait until the white paper finishes generating before creating Google Slides.");
  }

  const chosenStyle = normalizeReportStyle(opts.style || report.style);
  const jobKey = `${userId}::${reportId}::slides`;
  if (!force && activeSlidesJobs.has(jobKey)) {
    return report;
  }

  const now = new Date().toISOString();
  const queued = await store.upsertWhitePaperReport({
    ...report,
    googleSlidesStyle: chosenStyle,
    googleSlidesStatus: "queued",
    googleSlidesProgress: 5,
    googleSlidesStage: `Starting Google Slides Studio (${getSlideTheme(chosenStyle).name})...`,
    googleSlidesError: undefined,
    updatedAt: now,
  });

  if (queued.actionItemId) {
    const linked = await store.getActionItem(userId, queued.actionItemId).catch(() => null);
    if (linked && linked.status !== "dismissed" && linked.status !== "undone") {
      await store.updateActionItem(userId, queued.actionItemId, {
        googleSlidesStatus: "queued",
        googleSlidesProgress: 5,
      }).catch(() => {});
    }
  }

  const job = runGoogleSlidesPipeline({
    store,
    userId,
    report: queued,
    googleAccessToken,
    publicBaseUrl,
    style: chosenStyle,
  })
    .catch(err => console.error("[slides-studio] Uncaught slides pipeline error:", err))
    .finally(() => activeSlidesJobs.delete(jobKey));

  activeSlidesJobs.set(jobKey, job);
  return queued;
}

async function runGoogleSlidesPipeline(opts: {
  store: DataStore;
  userId: string;
  report: WhitePaperReport;
  googleAccessToken: string;
  publicBaseUrl: string;
  style: ReportStyle;
}): Promise<void> {
  const { store, userId, googleAccessToken, publicBaseUrl, style } = opts;
  let current = { ...opts.report };
  const tokensToClean: string[] = [];

  const checkpoint = async (
    status: WhitePaperSlidesStatus,
    stage: string,
    progress: number,
    extra: Partial<WhitePaperReport> = {},
  ) => {
    const latest = await store.getWhitePaperReport(userId, current.id);
    if (!latest) return false;
    current = {
      ...latest,
      ...extra,
      googleSlidesStyle: style,
      googleSlidesStatus: status,
      googleSlidesStage: stage,
      googleSlidesProgress: progress,
      updatedAt: new Date().toISOString(),
    };
    await store.upsertWhitePaperReport(current);
    if (current.actionItemId) {
      const linked = await store.getActionItem(userId, current.actionItemId).catch(() => null);
      if (linked && linked.status !== "dismissed" && linked.status !== "undone") {
        await store.updateActionItem(userId, current.actionItemId, {
          googleSlidesStatus: status,
          googleSlidesProgress: progress,
          ...(extra.googleSlidesUrl !== undefined ? { googleSlidesUrl: extra.googleSlidesUrl } : {}),
          ...(extra.googleSlidesCount !== undefined ? { googleSlidesCount: extra.googleSlidesCount } : {}),
        }).catch(() => {});
      }
    }
    return true;
  };

  try {
    const ai = createGenAIClient();
    const theme = getSlideTheme(style);
    const dateCtx = getCurrentDateContext();

    emitAdkEvent(
      createEvent({
        author: "slides_studio",
        actions: createEventActions({
          stateDelta: {
            eventType: "tool_call",
            userId,
            toolName: "create_google_slides",
            reportId: current.id,
            style,
          },
        }),
      }),
      userId,
    );

    // Stage 1: Storyboard & Layout Direction
    if (!(await checkpoint("planning", "Designing slide story arc & executive layouts...", 12))) return;
    const storyboard = await planPresentationStoryboard(ai, current, style);
    const totalSlides = storyboard.slides.length;
    const visualCountPlanned = storyboard.slides.filter(s => Boolean(s.visual)).length;

    // Stage 2: Parallel Nano Banana Visual Generation + SVG Chart Rasterization
    if (
      !(await checkpoint(
        "illustrating",
        `Creating ${visualCountPlanned} Nano Banana visuals & rasterizing charts...`,
        26,
      ))
    ) {
      return;
    }
    const { imagesBySlideId, createdTokens } = await materializeSlideImages({
      ai,
      store,
      userId,
      report: current,
      storyboard,
      style,
      publicBaseUrl,
      onVisualProgress: async (done, total, label) => {
        const pct = 26 + Math.round((done / Math.max(1, total)) * 42);
        await checkpoint("illustrating", `Visual ${done}/${total} ready: ${label.slice(0, 42)}`, pct);
      },
    });
    tokensToClean.push(...createdTokens);

    // Stage 3: Create Native Google Slides Presentation & Render All Layouts
    if (!(await checkpoint("building", `Building ${totalSlides}-slide deck in Google Slides...`, 74))) return;
    const safeDeckTitle = (storyboard.deckTitle || current.title || "Meeker Research Presentation")
      .replace(/[\\/:*?"<>|]/g, " ")
      .replace(/\s+/g, " ")
      .trim()
      .slice(0, 140);

    const created = await gslidesCreatePresentation(googleAccessToken, safeDeckTitle);

    const { structureRequests, imageRequests } = buildSlidesApiRequests({
      storyboard,
      theme,
      imagesBySlideId,
      sources: current.sources || [],
      dateLabel: dateCtx.fullDate,
      initialSlideIdToDelete: created.initialSlideId,
    });

    // Batch 1: All slides, shapes, typography, tables, and frames
    await gslidesBatchUpdate(googleAccessToken, created.presentationId, structureRequests, 90_000);

    // Batch 2: Embed Nano Banana visuals & rasterized charts (resilient fallback per image!)
    let embeddedVisualCount = 0;
    if (imageRequests.length > 0) {
      if (
        !(await checkpoint(
          "building",
          `Embedding ${imageRequests.length} Nano Banana visuals & charts into Google Slides...`,
          84,
        ))
      ) {
        return;
      }
      try {
        await gslidesBatchUpdate(
          googleAccessToken,
          created.presentationId,
          imageRequests.map(i => i.request),
          90_000,
        );
        embeddedVisualCount = imageRequests.length;
      } catch (batchErr: any) {
        console.warn("[slides-studio] Batch image insert fell back to individual inserts:", batchErr?.message || batchErr);
        for (const item of imageRequests) {
          try {
            await gslidesBatchUpdate(googleAccessToken, created.presentationId, [item.request], 45_000);
            embeddedVisualCount++;
          } catch (singleErr: any) {
            console.warn(`[slides-studio] Single image insert skipped (${item.slideId}):`, singleErr?.message || singleErr);
          }
        }
      }
    }

    // Batch 3: Native Presenter Speaker Notes
    if (!(await checkpoint("building", "Adding speaker notes & filing in Google Drive...", 93))) return;
    try {
      const notesMap = await gslidesGetSlideNotesIds(googleAccessToken, created.presentationId);
      const noteRequests: Array<Record<string, unknown>> = [];
      for (const slide of storyboard.slides) {
        const notesObjId = notesMap.get(slide.id);
        const cleanNotes = sanitizeSlideText(slide.speakerNotes);
        if (notesObjId && cleanNotes) {
          noteRequests.push({
            insertText: {
              objectId: notesObjId,
              insertionIndex: 0,
              text: cleanNotes,
            },
          });
        }
      }
      if (noteRequests.length > 0) {
        await gslidesBatchUpdate(googleAccessToken, created.presentationId, noteRequests, 45_000);
      }
    } catch (notesErr: any) {
      console.warn("[slides-studio] Speaker notes warning:", notesErr?.message || notesErr);
    }

    // File presentation neatly into "Meeker Presentations" folder in user's Google Drive
    let folderUrl: string | undefined;
    try {
      const folder = await gdriveEnsureFolder(googleAccessToken, "Meeker Presentations");
      folderUrl = folder.webViewLink;
      await gdriveMoveFileToFolder(googleAccessToken, created.presentationId, folder.id);
    } catch (folderErr: any) {
      console.warn("[slides-studio] Drive folder move warning:", folderErr?.message || folderErr);
    }

    const now = new Date().toISOString();
    await checkpoint(
      "completed",
      `${totalSlides} slides · ${embeddedVisualCount} visuals saved to Google Slides`,
      100,
      {
        googleSlidesId: created.presentationId,
        googleSlidesUrl: created.webViewLink,
        googleSlidesFolderUrl: folderUrl,
        googleSlidesTitle: safeDeckTitle,
        googleSlidesStyle: style,
        googleSlidesCount: totalSlides,
        googleSlidesVisualCount: embeddedVisualCount,
        googleSlidesError: undefined,
        exportedToSlidesAt: now,
      },
    );

    console.log(
      `[slides-studio] Created Google Slides "${safeDeckTitle}" (${created.presentationId}, ${totalSlides} slides, ${embeddedVisualCount} visuals, style=${style})`,
    );
  } catch (err: any) {
    const rawMsg = String(err?.message || err);
    const friendlyMsg = /HTTP 401|UNAUTHENTICATED|invalid credentials/i.test(rawMsg)
      ? "Google session expired — reconnect your Google account in Settings and try again."
      : /HTTP 403|insufficient|PERMISSION_DENIED/i.test(rawMsg)
        ? `Google Slides permission error: ${rawMsg.slice(0, 200)}`
        : rawMsg.slice(0, 260);
    console.error(`[slides-studio] Failed for ${current.id}:`, rawMsg);
    await checkpoint("failed", "Google Slides build failed", 0, {
      googleSlidesError: friendlyMsg,
    });
  } finally {
    // Always purge ephemeral media tokens once Google Slides has ingested the images
    if (tokensToClean.length > 0) {
      await Promise.all(tokensToClean.map(t => store.deleteEphemeralSlideMediaToken(t).catch(() => {})));
    }
  }
}

// ---- 8. Built-In Deterministic Self-Check ----------------------------------

if (import.meta.url && process.argv[1] === fileURLToPath(import.meta.url)) {
  // 1. Verify hexToRgb & all 5 themes
  for (const st of ["editorial", "consulting", "academic", "technical", "minimalist"] as ReportStyle[]) {
    const t = getSlideTheme(st);
    assert.ok(t.displayFont.length > 0);
    assert.ok(t.accent.red >= 0 && t.accent.red <= 1);
  }

  // 2. Verify PNG header dimension parser + aspect ratio fitter
  const fakePng = Buffer.alloc(24);
  fakePng[0] = 0x89; fakePng[1] = 0x50; fakePng[2] = 0x4e; fakePng[3] = 0x47;
  fakePng.writeUInt32BE(1920, 16);
  fakePng.writeUInt32BE(1080, 20);
  assert.deepEqual(parseImageDimensions(fakePng, "image/png"), { width: 1920, height: 1080 });

  const fitted = fitBoxToAspect({ x: 100, y: 100, w: 300, h: 300 }, 1920, 1080);
  assert.equal(fitted.w, 300);
  assert.ok(Math.abs(fitted.h - 168.75) < 0.05);
  assert.ok(Math.abs(fitted.y - 165.63) < 0.05);

  // 3. Verify full 10-layout deck renders valid Google Slides API v1 requests with zero empty insertText
  const sampleReport: WhitePaperReport = {
    id: "wp_test",
    userId: "u1",
    actionItemId: "act_1",
    query: "Enterprise AI Agents 2026",
    title: "Architecting Enterprise AI Agent Platforms",
    subtitle: "Production reliability, latency economics, and governance in 2026",
    abstract: "Enterprise teams are transitioning from chat copilots to verified multi-agent execution loops.",
    keyMetrics: [
      { label: "CI Triage Reduction", value: "-64%", note: "median P50" },
      { label: "Verification Pass", value: "94.2%", note: "sandboxed runs" },
    ],
    markdown: "## Context\nMulti-agent systems scale safely with deterministic verification.",
    sources: [{ uri: "https://cloud.google.com/architecture", title: "Google Cloud Architecture Center" }],
    assets: [],
    style: "editorial",
    engine: "vertex-adk-multi-agent",
    status: "completed",
    stageLabel: "Complete",
    progressPercent: 100,
    wordCount: 2400,
    estimatedReadMinutes: 11,
    createdAt: new Date().toISOString(),
    updatedAt: new Date().toISOString(),
  };

  const storyboard = normalizeDeckStoryboard(
    {
      deckTitle: sampleReport.title,
      deckSubtitle: sampleReport.subtitle,
      slides: [
        { layout: "cover", eyebrow: "MEEKER RESEARCH", title: sampleReport.title, subtitle: sampleReport.subtitle, visual: { source: "generate_nano_banana", prompt: "Editorial hero composition" }, speakerNotes: "Intro notes." },
        { layout: "executive_summary", eyebrow: "SUMMARY", title: "Autonomous loops cut delivery latency by 64%", callout: sampleReport.abstract, metrics: [
          { value: "-64%", label: "CI Triage Time", note: "2026 benchmark" },
          { value: "94.2%", label: "Verification Rate", note: "sandboxed CI" },
          { value: "3.4x", label: "PR Throughput", note: "enterprise median" },
          { value: "18 ms", label: "Policy Gate", note: "P99 overhead" },
        ], speakerNotes: "Summary notes." },
        { layout: "section_divider", sectionNumber: "01", eyebrow: "PART ONE", title: "Architecture & Verification Loops", subtitle: "Separating planning from deterministic execution.", visual: { source: "generate_nano_banana", prompt: "Atmospheric geometric light beams" }, speakerNotes: "Section break." },
        { layout: "split_visual_right", eyebrow: "EVIDENCE", title: "Deterministic harnesses eliminate silent regressions", bullets: [
          { lead: "Sandboxed Tests", body: "Every agent patch runs full CI before merge." },
          { lead: "Audit Trail", body: "Every tool call logs immutable provenance." },
          { lead: "Deterministic Rollbacks", body: "Failed checks revert cleanly with zero partial state." },
          { lead: "Policy Gates", body: "Sensitive actions require explicit human confirmation." },
        ], callout: "Key takeaway: verification beats raw model size across multi-step enterprise workflows.", visual: { source: "generate_nano_banana", prompt: "Clean studio diagram" }, speakerNotes: "Split right." },
        { layout: "split_visual_left", eyebrow: "ECONOMICS", title: "Hybrid model routing cuts inference spend by 58%", bullets: [
          { lead: "Fast Routing", body: "Flash handles extraction; Pro handles synthesis." },
          { lead: "Prompt Caching", body: "Shared repo context drops token cost sharply." },
        ], visual: { source: "generate_nano_banana", prompt: "Editorial illustration of efficiency" }, speakerNotes: "Split left." },
        { layout: "full_visual_showcase", eyebrow: "BLUEPRINT", title: "Reference 4-layer autonomous platform topology", callout: "Control plane, sandboxed workers, memory bank, and policy guardrails.", visual: { source: "generate_nano_banana", modelTier: "nano_banana_pro", aspectRatio: "16:9", prompt: "Clean architecture diagram" }, speakerNotes: "Full visual." },
        { layout: "three_pillars", eyebrow: "PILLARS", title: "Three non-negotiable guardrails for production scale", pillars: [
          { number: "01", title: "Least Privilege", body: "Scoped short-lived tokens per agent task.", tag: "Zero Trust" },
          { number: "02", title: "Idempotent Writes", body: "Every side effect supports safe retries.", tag: "Reliability" },
          { number: "03", title: "Human Escalation", body: "Ambiguous decisions pause for explicit consent.", tag: "Governance" },
        ], speakerNotes: "Three pillars." },
        { layout: "comparison_table", eyebrow: "BENCHMARKS", title: "Orchestration patterns compared across enterprise workloads", table: {
          headers: ["Pattern", "Latency", "Reliability", "Best Fit"],
          rows: [
            ["Single Agent", "Low", "Moderate", "Quick edits"],
            ["Plan + Verify", "Medium", "High", "Production PRs"],
            ["Parallel Swarm", "Low (wall)", "Very High", "Multi-module refactors"],
          ],
        }, callout: "Plan + Verify delivers the highest reliability-per-dollar ratio.", speakerNotes: "Table notes." },
        { layout: "recommendations_roadmap", eyebrow: "ROADMAP", title: "90-day enterprise rollout sequence", roadmap: [
          { phase: "Phase 1", horizon: "Days 1–30", title: "Read-Only Pilot", actions: ["Deploy repo indexing", "Measure baseline triage"], impact: "Zero production risk" },
          { phase: "Phase 2", horizon: "Days 31–60", title: "Sandboxed PRs", actions: ["Enable CI-gated patches", "Add human approval"], impact: "40% faster reviews" },
          { phase: "Phase 3", horizon: "Days 61–90", title: "Full Platform", actions: ["Roll out org-wide", "Enforce policy telemetry"], impact: "3x engineering velocity" },
        ], speakerNotes: "Roadmap notes." },
        { layout: "closing_takeaways", eyebrow: "CLOSING", title: "Key Takeaways & Next Steps", bullets: [
          { lead: "Start with Verification", body: "Deterministic test harnesses unlock safe autonomy." },
          { lead: "Route Intentionally", body: "Match model tier to task complexity." },
          { lead: "Ship in Phases", body: "Expand scope only after telemetry proves stability." },
        ], speakerNotes: "Closing notes." },
      ],
    },
    sampleReport,
    "editorial",
  );

  assert.equal(storyboard.slides.length, 10);
  const images = new Map<string, MaterializedSlideImage>();
  for (const s of storyboard.slides) {
    if (s.visual) {
      images.set(s.id, {
        slideId: s.id,
        assetId: `slide-vis-${s.id}`,
        fileName: `${s.id}.jpg`,
        mimeType: "image/jpeg",
        width: 1600,
        height: 1200,
        url: `https://meeker-cloud.example.run.app/api/slides/media/deadbeef`,
        token: "deadbeef",
        caption: "Sample visual",
        sourceNote: "Nano Banana 3",
        generatedByNanoBanana: true,
      });
    }
  }

  const built = buildSlidesApiRequests({
    storyboard,
    theme: getSlideTheme("editorial"),
    imagesBySlideId: images,
    sources: sampleReport.sources,
    dateLabel: "December 13, 2026",
    initialSlideIdToDelete: "p",
  });

  assert.ok(built.structureRequests.length > 100);
  assert.ok(built.imageRequests.length >= 3);
  // Verify dense 4-bullet + callout split slide steps down to compact 9.8pt typography to prevent overlap
  const hasCompactBulletScale = built.structureRequests.some(
    r => (r.updateTextStyle as any)?.style?.fontSize?.magnitude === 9.8,
  );
  assert.ok(hasCompactBulletScale, "Expected 4-bullet + callout split slide to use compact 9.8pt guard");
  const createdIds = new Set<string>();
  for (const req of built.structureRequests) {
    if (req.insertText) {
      assert.ok(String((req.insertText as any).text || "").length > 0, "insertText must never be empty");
    }
    const objId = (req.createSlide as any)?.objectId
      || (req.createShape as any)?.objectId
      || (req.createTable as any)?.objectId;
    if (objId) {
      assert.ok(objId.length >= 5 && objId.length <= 50, `Invalid objectId length: ${objId}`);
      assert.ok(/^[a-zA-Z0-9_][a-zA-Z0-9_-]*$/.test(objId), `Invalid objectId chars: ${objId}`);
      assert.ok(!createdIds.has(objId), `Duplicate objectId: ${objId}`);
      createdIds.add(objId);
    }
  }
  console.log(`slides-studio self-check ✓ (${storyboard.slides.length} layouts, ${built.structureRequests.length} Slides API ops, ${built.imageRequests.length} visuals)`);
}
