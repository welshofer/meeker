// Executive Google Slides Studio v2 powered by:
//   - Two-Pass SCQA Pyramid Storyboard Architect + Brutal Editorial Critic (Gemini 3.1 Pro / Flash)
//   - Cohesive "Visual Art Bible" across Nano Banana 3 / Nano Banana Pro + On-Demand 2400px SVG Charts (incl. Waterfall)
//   - 15 Curated Executive Layouts rendered via pixel-exact native Google Slides API v1 (16:9 · 720×405 pt)
//   - Automated Multimodal Vision QA Loop (fetches rendered slide PNG thumbnails, detects overflow/clipping, patches live)
//   - Automatic filing into "Meeker Presentations" in Google Drive (zero extra OAuth scopes beyond `drive.file`).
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
  BrandKit,
  ReportStyle,
  SlideCritiquePreset,
  SlideDeckMode,
  SlidesVariant,
  WhitePaperAssetBlob,
  WhitePaperReport,
  WhitePaperSlidesStatus,
} from "../types";
import {
  BRAND_FONT_PRESETS,
  contrastRatio,
  darkenHex,
  ensureAccessibleColorOnBg,
  isValidHexColor,
  mixWithWhiteHex,
  pickContrastingInkHex,
  relativeLuminance,
  sanitizeBrandKit,
} from "./brand-kit";
import { askAgent, groundedSearcher } from "../agents/agents";
import type { DataStore } from "./firebase";
import { buildResearchPrompt, cleanJsonString, splitTiers } from "../utils/server-utils";
import { normalizeReportStyle } from "./report-html";
import {
  REPORT_STYLE_PALETTES,
  renderPublicationChartSVG,
  type ChartKind,
  type PublicationChartSpec,
} from "./chart-svg";
import {
  getVisualThemeById,
  normalizeVisualThemeId,
  resolveVisualTheme,
  VISUAL_THEMES,
  type VisualThemeDefinition,
} from "./visual-themes";
import {
  createGenAIClient,
  extractUniqueGroundingSources,
  generateImageWithGoogleModel,
  getCurrentDateContext,
  resolveGroundingSources,
  slugifyTitle,
  styleArtDirection,
  WHITEPAPER_AUTHOR_MODEL,
  WHITEPAPER_DIAGRAM_MODEL,
  WHITEPAPER_FAST_MODEL,
  WHITEPAPER_IMAGE_MODEL,
} from "./whitepaper";
import { hydrateFallbackWhitePaperReport, rasterizeSvgToPng, type FallbackWhitePaperSeed } from "./whitepaper-extras";
import { cleanRgbaPngBuffer, inspectPngAlpha } from "./parallax-studio";
import {
  gdriveEnsureFolder,
  gdriveMoveFileToFolder,
  gslidesBatchUpdate,
  gslidesCreatePresentation,
  gslidesGetPageThumbnail,
  gslidesGetSlideNotesIds,
  gslidesGetSlideObjectIds,
} from "./workspace-tools";
import { createEvent, createEventActions, emitAdkEvent } from "./adk-events";
import {
  emitDecisionTelemetry,
  evaluateSlideThumbnailsWithDecisions,
  gradeResearchSourcesWithDecisions,
  isDecisionsApiEnabled,
} from "./decisions";
import { notifyUserJobCompletePush } from "./push-notifications";
import { emitUserSyncEvent } from "./sync-events";
import { registerStudioJob } from "../utils/resilience";
import {
  AUDIENCE_COPY_STANDARD,
  DEFINITION_FIDELITY_STANDARD,
  EDITORIAL_DIMENSIONS,
  GOAL_PROFILES,
  NARRATIVE_VISUAL_SUPPORT_STANDARD,
  assignBeatsToSlides,
  computeEditorialHealthSummary,
  detectAudienceCopyLeaks,
  enforceLayoutVarietyAndNormalize,
  estimateDeckTiming,
  extractPaperNumbers,
  findUngroundedSlideNumbers,
  formatBeatPlanForPrompt,
  selectNarrativeArc,
  waterfillMarkdownSections,
  type EditorialDimension,
  type NarrativeValence,
} from "./narrative-engine";

const execFileAsync = promisify(execFile);

export const SLIDE_WIDTH_PT = 720;
export const SLIDE_HEIGHT_PT = 405;
const MARGIN_X = 36;
const CONTENT_WIDTH = SLIDE_WIDTH_PT - MARGIN_X * 2; // 648 pt

const activeSlidesJobs = new Map<string, Promise<void>>();

// ---- 1. Deck Modes & Design Systems (5 Executive Presentation Themes) ------

export interface SlideDeckModeMeta {
  mode: SlideDeckMode;
  name: string;
  shortName: string;
  slideRange: string;
  minSlides: number;
  maxSlides: number;
  maxBulletsPerSlide: number;
  maxBulletWords: number;
  guidance: string;
}

export const SLIDE_DECK_MODE_META: Record<SlideDeckMode, SlideDeckModeMeta> = {
  executive: {
    mode: "executive",
    name: "Executive Brief",
    shortName: "Executive",
    slideRange: "8–10",
    minSlides: 8,
    maxSlides: 10,
    maxBulletsPerSlide: 3,
    maxBulletWords: 13,
    guidance:
      "Boardroom decision memo. Answer-first SCQA arc: Cover → Executive Summary → Big Stat Spotlight → Quantitative Chart → Comparison Table or 2×2 Matrix → Strategic Trade-off Contrast → 90-Day Roadmap → Closing. Ruthlessly concise, zero filler.",
  },
  strategy: {
    mode: "strategy",
    name: "Strategy Deck",
    shortName: "Strategy",
    slideRange: "11–13",
    minSlides: 11,
    maxSlides: 13,
    maxBulletsPerSlide: 4,
    maxBulletWords: 14,
    guidance:
      "Full McKinsey SCQA consulting story arc. Combine quantitative charts (including waterfall or benchmark bars), a 2×2 strategic matrix, a Two-Column Contrast (Before vs After), a dark mid-deck Quote or Section Divider breather, a Process Flow or Three Pillars, a Comparison Table, a phased Roadmap, and Closing Takeaways.",
  },
  keynote: {
    mode: "keynote",
    name: "Keynote Visual",
    shortName: "Keynote",
    slideRange: "10–12",
    minSlides: 10,
    maxSlides: 12,
    maxBulletsPerSlide: 3,
    maxBulletWords: 10,
    guidance:
      "Apple Keynote / TED storytelling aesthetic. Ultra-low text density, dramatic breathing room, bold Big Stat Spotlight slides, dark Quote Insight breather, high-impact visual splits and Full Visual Showcase, and crisp Three Pillars or Process Flow. Move narrative depth to speakerNotes.",
  },
  technical: {
    mode: "technical",
    name: "Technical Deep-Dive",
    shortName: "Technical",
    slideRange: "11–13",
    minSlides: 11,
    maxSlides: 13,
    maxBulletsPerSlide: 4,
    maxBulletWords: 15,
    guidance:
      "Principal Systems Architect briefing. Lead with architectural thesis & KPIs, showcase end-to-end topology (full_visual_showcase), break down pipeline stages (process_chevron_flow), compare architectures (comparison_table + two_column_contrast), ground claims with exact quantitative charts (render_chart or existing_asset), and conclude with an engineering rollout roadmap.",
  },
};

export function normalizeSlideDeckMode(raw?: string | null): SlideDeckMode {
  const clean = String(raw || "").trim().toLowerCase();
  if (clean === "executive" || clean === "exec" || clean === "board" || clean === "brief") return "executive";
  if (clean === "keynote" || clean === "ted" || clean === "visual" || clean === "pitch") return "keynote";
  if (clean === "technical" || clean === "tech" || clean === "architecture" || clean === "engineering") return "technical";
  return "strategy";
}

export interface RgbColor {
  red: number;
  green: number;
  blue: number;
}

export interface SlideTheme {
  style: ReportStyle;
  name: string;
  visualThemeId?: string;
  isDark?: boolean;
  canvasBgHex: string;
  darkBgHex: string;
  accentHex: string;
  canvasBg: RgbColor;
  darkBg: RgbColor;
  darkSurface: RgbColor;
  cardBg: RgbColor;
  cardShadow: RgbColor;
  cardBorder: RgbColor;
  accent: RgbColor;
  accentSecondary: RgbColor;
  accentOnDark: RgbColor;
  accentSoft: RgbColor;
  ink: RgbColor;
  inkMuted: RgbColor;
  inkOnDark: RgbColor;
  inkMutedOnDark: RgbColor;
  inkOnAccent: RgbColor;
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

function rgbToHex(c: RgbColor): string {
  const ch = (v: number) => Math.max(0, Math.min(255, Math.round(v * 255))).toString(16).padStart(2, "0").toUpperCase();
  return `#${ch(c.red)}${ch(c.green)}${ch(c.blue)}`;
}

function contrastingInkForRgb(bg: RgbColor): RgbColor {
  return hexToRgb(pickContrastingInkHex(rgbToHex(bg), "#FFFFFF", "#0F172A"));
}

function buildSlideThemeFromVisualTheme(style: ReportStyle, theme: VisualThemeDefinition): SlideTheme {
  const canvasBgHex = theme.canvasBgHex;
  const darkBgHex = theme.darkBgHex;
  const accentHex = ensureAccessibleColorOnBg(theme.accentHex, canvasBgHex, 4.5);
  const secondaryHex = ensureAccessibleColorOnBg(theme.secondaryHex, canvasBgHex, 3.8);
  const inkOnAccentHex = pickContrastingInkHex(accentHex, "#FFFFFF", "#0F172A");

  if (theme.isDark) {
    // mixWithWhiteHex(hex, tintRatio) blends tintRatio of hex + (1 - tintRatio) of white;
    // tintRatio=0.86 lifts dark surface by 14% white for crisp dark-mode hairline borders.
    const darkBorderHex = mixWithWhiteHex(theme.surfaceBgHex, 0.86);
    const accentOnDarkHex = ensureAccessibleColorOnBg(theme.accentHex, darkBgHex, 4.5);
    return {
      style,
      name: theme.name,
      visualThemeId: theme.id,
      isDark: true,
      canvasBgHex,
      darkBgHex,
      accentHex,
      canvasBg: hexToRgb(canvasBgHex),
      darkBg: hexToRgb(darkBgHex),
      darkSurface: hexToRgb(theme.surfaceBgHex),
      cardBg: hexToRgb(theme.surfaceBgHex),
      cardShadow: hexToRgb(darkBgHex),
      cardBorder: hexToRgb(darkBorderHex),
      accent: hexToRgb(accentHex),
      accentSecondary: hexToRgb(secondaryHex),
      accentOnDark: hexToRgb(accentOnDarkHex),
      accentSoft: hexToRgb(theme.surfaceBgHex),
      ink: hexToRgb(theme.inkHex),
      inkMuted: hexToRgb(theme.mutedInkHex),
      inkOnDark: hexToRgb(theme.inkHex),
      inkMutedOnDark: hexToRgb(theme.mutedInkHex),
      inkOnAccent: hexToRgb(inkOnAccentHex),
      tableHeaderBg: hexToRgb(darkBgHex),
      tableHeaderInk: hexToRgb(theme.inkHex),
      tableStripeBg: hexToRgb(theme.surfaceBgHex),
      displayFont: theme.displayFont,
      bodyFont: theme.bodyFont,
      monoFont: theme.monoFont,
    };
  }

  const lightCardHex = theme.surfaceBgHex.toUpperCase() === canvasBgHex.toUpperCase() ? "#FFFFFF" : theme.surfaceBgHex;
  const lightBorderHex = darkenHex(canvasBgHex, 0.90);
  const lightShadowHex = darkenHex(canvasBgHex, 0.92);
  const darkSurfaceHex = mixWithWhiteHex(darkBgHex, 0.92);
  const accentOnDarkHex = ensureAccessibleColorOnBg(theme.secondaryHex, darkBgHex, 4.5);
  return {
    style,
    name: theme.name,
    visualThemeId: theme.id,
    isDark: false,
    canvasBgHex,
    darkBgHex,
    accentHex,
    canvasBg: hexToRgb(canvasBgHex),
    darkBg: hexToRgb(darkBgHex),
    darkSurface: hexToRgb(darkSurfaceHex),
    cardBg: hexToRgb(lightCardHex),
    cardShadow: hexToRgb(lightShadowHex),
    cardBorder: hexToRgb(lightBorderHex),
    accent: hexToRgb(accentHex),
    accentSecondary: hexToRgb(secondaryHex),
    accentOnDark: hexToRgb(accentOnDarkHex),
    accentSoft: hexToRgb(mixWithWhiteHex(theme.accentHex, 0.10)),
    ink: hexToRgb(theme.inkHex),
    inkMuted: hexToRgb(theme.mutedInkHex),
    inkOnDark: hexToRgb("#FFFFFF"),
    inkMutedOnDark: hexToRgb("#CBD5E1"),
    inkOnAccent: hexToRgb(inkOnAccentHex),
    tableHeaderBg: hexToRgb(darkBgHex),
    tableHeaderInk: hexToRgb("#FFFFFF"),
    tableStripeBg: hexToRgb(mixWithWhiteHex(theme.accentHex, 0.05)),
    displayFont: theme.displayFont,
    bodyFont: theme.bodyFont,
    monoFont: theme.monoFont,
  };
}

export function getSlideTheme(style: ReportStyle, brandKit?: BrandKit, visualThemeId?: string): SlideTheme {
  // Explicit visualThemeId always takes precedence (even over an enabled Brand Kit)
  // so re-rendering a deck in any of the 20 curated themes renders that exact visual identity.
  const visualTheme = visualThemeId ? getVisualThemeById(visualThemeId) : undefined;
  if (visualTheme) {
    return buildSlideThemeFromVisualTheme(style, visualTheme);
  }

  const base = getBaseSlideTheme(style);
  const bk = brandKit?.enabled ? sanitizeBrandKit(brandKit) : undefined;
  if (!bk) return base;

  const rawPrimaryHex = isValidHexColor(bk.primaryHex) ? bk.primaryHex : base.accentHex;
  const rawSecondaryHex = isValidHexColor(bk.secondaryHex) ? bk.secondaryHex : rawPrimaryHex;
  const canvasBgHex = bk.canvasHex && isValidHexColor(bk.canvasHex) ? bk.canvasHex : base.canvasBgHex;
  // Guarantee WCAG AA contrast against both light canvas and dark covers/dividers
  const primaryHex = ensureAccessibleColorOnBg(rawPrimaryHex, canvasBgHex, 4.5);
  const secondaryHex = ensureAccessibleColorOnBg(rawSecondaryHex, canvasBgHex, 3.8);
  const darkBgHex = darkenHex(primaryHex, 0.22);
  const darkSurfaceHex = darkenHex(primaryHex, 0.34);
  const accentOnDarkHex = ensureAccessibleColorOnBg(rawSecondaryHex, darkBgHex, 4.5);
  const inkOnAccentHex = pickContrastingInkHex(primaryHex, "#FFFFFF", "#0F172A");
  const accentSoftHex = mixWithWhiteHex(primaryHex, 0.12);
  const fontOverride = bk.fontPreset ? BRAND_FONT_PRESETS[bk.fontPreset] : undefined;

  return {
    ...base,
    name: bk.brandName ? `${bk.brandName} Brand` : base.name,
    canvasBgHex,
    darkBgHex,
    accentHex: primaryHex,
    canvasBg: hexToRgb(canvasBgHex),
    darkBg: hexToRgb(darkBgHex),
    darkSurface: hexToRgb(darkSurfaceHex),
    accent: hexToRgb(primaryHex),
    accentSecondary: hexToRgb(secondaryHex),
    accentOnDark: hexToRgb(accentOnDarkHex),
    accentSoft: hexToRgb(accentSoftHex),
    inkOnAccent: hexToRgb(inkOnAccentHex),
    tableHeaderBg: hexToRgb(primaryHex),
    tableHeaderInk: hexToRgb(inkOnAccentHex),
    ...(fontOverride ? { displayFont: fontOverride.displayFont, bodyFont: fontOverride.bodyFont } : {}),
  };
}

function getBaseSlideTheme(style: ReportStyle): SlideTheme {
  switch (style) {
    case "consulting":
      return {
        style: "consulting",
        name: "Executive Consulting",
        canvasBgHex: "#F7FAFC",
        darkBgHex: "#0B2239",
        accentHex: "#0F2942",
        canvasBg: hexToRgb("#F7FAFC"),
        darkBg: hexToRgb("#0B2239"),
        darkSurface: hexToRgb("#133252"),
        cardBg: hexToRgb("#FFFFFF"),
        cardShadow: hexToRgb("#DDE6F0"),
        cardBorder: hexToRgb("#CBD5E1"),
        accent: hexToRgb("#0F2942"),
        accentSecondary: hexToRgb("#0284C7"),
        accentOnDark: hexToRgb("#38BDF8"),
        accentSoft: hexToRgb("#E0F2FE"),
        ink: hexToRgb("#0F172A"),
        inkMuted: hexToRgb("#475569"),
        inkOnDark: hexToRgb("#FFFFFF"),
        inkMutedOnDark: hexToRgb("#CBD5E1"),
        inkOnAccent: hexToRgb("#FFFFFF"),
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
        canvasBgHex: "#FCFCFA",
        darkBgHex: "#14263D",
        accentHex: "#1E3A5F",
        canvasBg: hexToRgb("#FCFCFA"),
        darkBg: hexToRgb("#14263D"),
        darkSurface: hexToRgb("#1E3654"),
        cardBg: hexToRgb("#FFFFFF"),
        cardShadow: hexToRgb("#E6E2DA"),
        cardBorder: hexToRgb("#D6D3CD"),
        accent: hexToRgb("#1E3A5F"),
        accentSecondary: hexToRgb("#881337"),
        accentOnDark: hexToRgb("#FDA4AF"),
        accentSoft: hexToRgb("#EEF2F6"),
        ink: hexToRgb("#18181B"),
        inkMuted: hexToRgb("#52525B"),
        inkOnDark: hexToRgb("#FAFAFA"),
        inkMutedOnDark: hexToRgb("#CBD5E1"),
        inkOnAccent: hexToRgb("#FFFFFF"),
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
        canvasBgHex: "#F4F7FB",
        darkBgHex: "#0B1120",
        accentHex: "#1D4ED8",
        canvasBg: hexToRgb("#F4F7FB"),
        darkBg: hexToRgb("#0B1120"),
        darkSurface: hexToRgb("#162038"),
        cardBg: hexToRgb("#FFFFFF"),
        cardShadow: hexToRgb("#DCE3F0"),
        cardBorder: hexToRgb("#CBD5E1"),
        accent: hexToRgb("#1D4ED8"),
        accentSecondary: hexToRgb("#0891B2"),
        accentOnDark: hexToRgb("#22D3EE"),
        accentSoft: hexToRgb("#DBEAFE"),
        ink: hexToRgb("#0F172A"),
        inkMuted: hexToRgb("#475569"),
        inkOnDark: hexToRgb("#F8FAFC"),
        inkMutedOnDark: hexToRgb("#94A3B8"),
        inkOnAccent: hexToRgb("#FFFFFF"),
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
        canvasBgHex: "#FFFFFF",
        darkBgHex: "#111111",
        accentHex: "#111111",
        canvasBg: hexToRgb("#FFFFFF"),
        darkBg: hexToRgb("#111111"),
        darkSurface: hexToRgb("#1F1F1F"),
        cardBg: hexToRgb("#F8F8F8"),
        cardShadow: hexToRgb("#E6E6E6"),
        cardBorder: hexToRgb("#E2E2E2"),
        accent: hexToRgb("#111111"),
        accentSecondary: hexToRgb("#DC2626"),
        accentOnDark: hexToRgb("#F87171"),
        accentSoft: hexToRgb("#F3F4F6"),
        ink: hexToRgb("#111111"),
        inkMuted: hexToRgb("#525252"),
        inkOnDark: hexToRgb("#FFFFFF"),
        inkMutedOnDark: hexToRgb("#A3A3A3"),
        inkOnAccent: hexToRgb("#FFFFFF"),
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
        canvasBgHex: "#FAF7F2",
        darkBgHex: "#1A1614",
        accentHex: "#B45309",
        canvasBg: hexToRgb("#FAF7F2"),
        darkBg: hexToRgb("#1A1614"),
        darkSurface: hexToRgb("#292320"),
        cardBg: hexToRgb("#FFFFFF"),
        cardShadow: hexToRgb("#EAE0D3"),
        cardBorder: hexToRgb("#E6DDD2"),
        accent: hexToRgb("#B45309"),
        accentSecondary: hexToRgb("#0F766E"),
        accentOnDark: hexToRgb("#F59E0B"),
        accentSoft: hexToRgb("#FEF3C7"),
        ink: hexToRgb("#1C1917"),
        inkMuted: hexToRgb("#57534E"),
        inkOnDark: hexToRgb("#FAF7F2"),
        inkMutedOnDark: hexToRgb("#D6CFC7"),
        inkOnAccent: hexToRgb("#FFFFFF"),
        tableHeaderBg: hexToRgb("#292320"),
        tableHeaderInk: hexToRgb("#FAF7F2"),
        tableStripeBg: hexToRgb("#F5EFE6"),
        displayFont: "Playfair Display",
        bodyFont: "DM Sans",
        monoFont: "IBM Plex Mono",
      };
  }
}

// ---- 2. Slide Deck Storyboard Schema (15 Curated Executive Layouts) --------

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
  | "closing_takeaways"
  | "big_stat_spotlight"
  | "two_column_contrast"
  | "quote_insight"
  | "two_by_two_matrix"
  | "process_chevron_flow";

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
  /** Optional 0-based column index (typically >= 1) to visually spotlight as the recommended/leading option. */
  highlightColumn?: number;
}

export interface SlideContrastSpec {
  leftTitle: string;
  leftTag?: string;
  leftPoints: SlideBullet[];
  rightTitle: string;
  rightTag?: string;
  rightPoints: SlideBullet[];
}

export interface SlideQuoteSpec {
  quote: string;
  attribution: string;
  role?: string;
  context?: string;
  /** True ONLY for authentic verbatim quotations; false/omitted renders as an editorial Key Insight spotlight without fake quote marks. */
  isVerbatimQuote?: boolean;
}

export interface SlideMatrixQuadrant {
  title: string;
  body: string;
  tag?: string;
}

export interface SlideMatrixSpec {
  xAxisLabel: string;
  xLowLabel: string;
  xHighLabel: string;
  yAxisLabel: string;
  yLowLabel: string;
  yHighLabel: string;
  /** Four quadrants ordered: [0] Top-Left, [1] Top-Right (winning zone), [2] Bottom-Left, [3] Bottom-Right. */
  quadrants: SlideMatrixQuadrant[];
  /** 0-based quadrant index to highlight (defaults to 1 = Top-Right). */
  highlightIndex?: number;
}

export interface SlideProcessStep {
  step?: string;
  title: string;
  body: string;
  metric?: string;
}

export interface SlideVisualDirective {
  source: "existing_asset" | "generate_nano_banana" | "render_chart";
  existingAssetId?: string;
  modelTier?: "nano_banana_3" | "nano_banana_pro";
  aspectRatio?: "16:9" | "4:3" | "3:4" | "1:1";
  prompt?: string;
  chartSpec?: PublicationChartSpec;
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
  contrast?: SlideContrastSpec;
  quote?: SlideQuoteSpec;
  matrix?: SlideMatrixSpec;
  processSteps?: SlideProcessStep[];
  visual?: SlideVisualDirective;
  speakerNotes: string;
  beatIndex?: number;
  beatName?: string;
  purpose?: string;
  intent?: string;
  expectedIntensity?: number;
  expectedValence?: NarrativeValence;
}

export type PresentationTone = "educational" | "general" | "executive";

export interface DeckStoryboard {
  deckTitle: string;
  deckSubtitle: string;
  deckMode: SlideDeckMode;
  audienceTone?: PresentationTone;
  visualArtBible: string;
  narrativeArcId?: string;
  narrativeArcName?: string;
  narrativeArcReasoning?: string;
  audiencePersona?: string;
  presentationGoal?: string;
  editorialScoreSummary?: string;
  slides: SlideSpec[];
}

export function detectPresentationTone(
  audience?: string,
  instructions?: string,
  query?: string,
  deckMode?: SlideDeckMode,
): PresentationTone {
  const combinedBrief = `${audience || ""} ${instructions || ""}`.trim();
  if (
    /\b(student|students|freshm[ae]n|sophomore|undergrad|undergraduate|college|university|high\s+school|middle\s+school|classroom|lecture|educat\w*|teach\w*|learn\w*|beginner|101|seminar|course|syllabus|public|general\s+audience|layperson)\b/i.test(
      combinedBrief,
    )
  ) {
    return "educational";
  }
  if (
    /\b(executive|board|boardroom|c-suite|ceo|cfo|cto|vp|investor|vc|client|stakeholder|enterprise|leadership|partner|mckinsey|consulting)\b/i.test(
      combinedBrief,
    )
  ) {
    return "executive";
  }
  if (deckMode === "executive") return "executive";
  const q = (query || "").trim();
  if (
    q
    && !/\b(enterprise|b2b|saas|revenue|roi|ebitda|market\s+share|go-to-market|gtm|pricing|sales|startup|fundrais|vc|m&a|roadmap|kpi|okr|quarterly|board)\b/i.test(
      q,
    )
    && /\b(warming|climate|history|biology|physics|chemistry|astronomy|ecology|geology|psychology|philosophy|literature|nutrition|health|science|ocean|evolution|space|planet|civilization|democracy)\b/i.test(
      q,
    )
  ) {
    return "general";
  }
  return "executive";
}

export function shouldRunStage0Grounding(
  report: Pick<WhitePaperReport, "markdown" | "sources" | "query" | "title">,
  freshTopicQuery?: string,
): boolean {
  const topic = (freshTopicQuery || report.query || report.title || "").trim();
  if (!topic) return false;
  const mdLen = (report.markdown || "").trim().length;
  const sourceCount = (report.sources || []).length;
  // Always run fresh live Google Search grounding if there are zero verified sources OR thin (<650 char) notes!
  return sourceCount === 0 || (Boolean(freshTopicQuery) && mdLen < 650);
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
  /** True for canvas-matched vector charts / seamless graphics that sit directly on the slide canvas without a boxed card border. */
  borderless?: boolean;
  /** True when the visual is a verified native RGBA transparent cutout floating directly over the slide canvas. */
  transparentCutout?: boolean;
}

export interface SlideTextTrackEntry {
  slideId: string;
  layout: SlideLayoutKind;
  titleIds: Array<{ id: string; fontSize: number }>;
  bodyIds: Array<{ id: string; fontSize: number; lineSpacing: number }>;
  tableIds: Array<{ id: string; rows: number; cols: number; fontSize: number }>;
}

// ---- 2b. Deterministic Typography & Layout Geometry Solver -----------------

export interface FitTextOptions {
  fontSize: number;
  minFontSize?: number;
  lineSpacing?: number;
  fontFamily?: string;
  weight?: number;
  shapeType?: "TEXT_BOX" | "ROUND_RECTANGLE" | "RECTANGLE" | "CHEVRON" | "ELLIPSE";
  spaceBelow?: number;
  allowTruncate?: boolean;
}

export interface FitTextResult {
  text: string;
  fontSize: number;
  lineSpacing: number;
  estimatedLines: number;
  estimatedHeight: number;
  wasShrunk: boolean;
  wasTruncated: boolean;
}

function estimateCharWidthRatio(fontFamily: string, weight: number, text: string): number {
  const fam = fontFamily.toLowerCase();
  const isMono = fam.includes("mono") || fam.includes("courier");
  const isSerif = fam.includes("playfair") || fam.includes("merriweather") || fam.includes("georgia") || fam.includes("serif");
  let base = isMono ? 0.62 : isSerif ? 0.54 : 0.52;
  if (weight >= 650) base += 0.04;
  else if (weight >= 550) base += 0.02;
  const letters = text.replace(/[^A-Za-z]/g, "");
  if (letters.length > 0) {
    const upperCount = letters.replace(/[^A-Z]/g, "").length;
    base += (upperCount / letters.length) * 0.09;
  }
  // Conservative 7% buffer to absorb Google Fonts kerning & word-wrap variance
  return base * 1.07;
}

function countWrappedLinesForText(text: string, maxCharsPerLine: number): { totalLines: number; paragraphs: number } {
  const safeMax = Math.max(4, Math.floor(maxCharsPerLine));
  const paras = text.split("\n");
  let totalLines = 0;
  for (const para of paras) {
    const trimmed = para.trim();
    if (!trimmed) {
      totalLines += 1;
      continue;
    }
    const words = trimmed.split(/\s+/);
    let lineLen = 0;
    let paraLines = 1;
    for (const word of words) {
      if (word.length > safeMax) {
        if (lineLen > 0) {
          paraLines += 1;
          lineLen = 0;
        }
        const chunks = Math.ceil(word.length / safeMax);
        paraLines += Math.max(0, chunks - 1);
        lineLen = word.length % safeMax || safeMax;
      } else if (lineLen === 0) {
        lineLen = word.length;
      } else if (lineLen + 1 + word.length <= safeMax) {
        lineLen += 1 + word.length;
      } else {
        paraLines += 1;
        lineLen = word.length;
      }
    }
    totalLines += paraLines;
  }
  return { totalLines: Math.max(1, totalLines), paragraphs: Math.max(1, paras.length) };
}

function truncateTextToMaxLines(text: string, maxCharsPerLine: number, maxLines: number): string {
  const safeMax = Math.max(6, Math.floor(maxCharsPerLine));
  const allowedLines = Math.max(1, Math.floor(maxLines));
  if (countWrappedLinesForText(text, safeMax).totalLines <= allowedLines) return text;
  const words = text.replace(/\n+/g, " ").trim().split(/\s+/).filter(Boolean);
  if (!words.length) return "";
  let lo = 1;
  let hi = words.length;
  let best = `${words[0].slice(0, Math.max(4, safeMax - 1))}…`;
  while (lo <= hi) {
    const mid = (lo + hi) >> 1;
    const candidate = `${words.slice(0, mid).join(" ").replace(/[,;:\-–—\s]+$/, "")}…`;
    if (countWrappedLinesForText(candidate, safeMax).totalLines <= allowedLines) {
      best = candidate;
      lo = mid + 1;
    } else {
      hi = mid - 1;
    }
  }
  return best;
}

/**
 * Deterministically solves font size, line spacing, and worst-case truncation so text ALWAYS fits
 * cleanly inside a Google Slides shape (accounting for Slides' hidden 7.2pt L/R + 3.6pt T/B margins
 * and angled CHEVRON edge insets).
 */
export function fitTextToBox(
  textRaw: string,
  boxW: number,
  boxH: number,
  opts: FitTextOptions,
): FitTextResult {
  const text = sanitizeSlideText(textRaw);
  const startSize = opts.fontSize;
  const startLineSpacing = opts.lineSpacing ?? 116;
  if (!text) {
    return {
      text: "",
      fontSize: startSize,
      lineSpacing: startLineSpacing,
      estimatedLines: 0,
      estimatedHeight: 0,
      wasShrunk: false,
      wasTruncated: false,
    };
  }

  const shape = opts.shapeType || "TEXT_BOX";
  const padX = shape === "CHEVRON"
    ? Math.max(22, boxW * 0.28)
    : shape === "ELLIPSE"
      ? Math.max(6, boxW * 0.16)
      : shape === "ROUND_RECTANGLE" && boxH <= 26
        ? 10
        : 14.4;
  const padY = boxH <= 24 ? 3.2 : 7.2;
  const usableW = Math.max(18, boxW - padX);
  const usableH = Math.max(10, boxH - padY);
  const charRatio = estimateCharWidthRatio(opts.fontFamily || "Inter", opts.weight || 400, text);
  const spaceBelow = opts.spaceBelow ?? 0;
  const minSize = Math.min(startSize, opts.minFontSize ?? Math.max(7.2, Number((startSize * 0.66).toFixed(1))));

  const measure = (candidateText: string, size: number, ls: number) => {
    const maxChars = usableW / Math.max(2.5, size * charRatio);
    const { totalLines, paragraphs } = countWrappedLinesForText(candidateText, maxChars);
    // 1.18 accounts for real Google Fonts ascender+descender line-box height at 100% lineSpacing
    const lineH = size * (ls / 100) * 1.18;
    const height = totalLines * lineH + Math.max(0, paragraphs - 1) * spaceBelow;
    return { totalLines, height, maxChars };
  };

  let chosenSize = startSize;
  let chosenLs = startLineSpacing;
  let m = measure(text, chosenSize, chosenLs);

  while (m.height > usableH && chosenSize > minSize) {
    chosenSize = Math.max(minSize, Number((chosenSize - 0.5).toFixed(1)));
    if (chosenLs > 108 && chosenSize <= startSize - 1.5) {
      chosenLs = Math.max(106, chosenLs - 4);
    }
    m = measure(text, chosenSize, chosenLs);
  }

  // Final spacing tighten pass at minSize before ever truncating
  if (m.height > usableH && chosenLs > 104) {
    chosenLs = 104;
    m = measure(text, chosenSize, chosenLs);
  }

  let finalText = text;
  let wasTruncated = false;
  if (m.height > usableH && opts.allowTruncate !== false) {
    const lineH = chosenSize * (chosenLs / 100) * 1.18;
    const maxLines = Math.max(1, Math.floor(usableH / lineH));
    finalText = truncateTextToMaxLines(text, m.maxChars, maxLines);
    m = measure(finalText, chosenSize, chosenLs);
    wasTruncated = finalText !== text;
  }

  return {
    text: finalText,
    fontSize: chosenSize,
    lineSpacing: chosenLs,
    estimatedLines: m.totalLines,
    estimatedHeight: Number((m.height + padY).toFixed(2)),
    wasShrunk: chosenSize < startSize,
    wasTruncated,
  };
}

export interface FitBulletsResult {
  bullets: SlideBullet[];
  fontSize: number;
  lineSpacing: number;
  spaceBelow: number;
  estimatedHeight: number;
  wasShrunk: boolean;
}

/**
 * Fits a multi-bullet hanging-indent list cleanly inside `(boxW, boxH)` by stepping fontSize,
 * lineSpacing, and inter-bullet spaceBelow downward before gently clamping outlier bullet bodies.
 */
export function fitBulletsToBox(
  bullets: SlideBullet[],
  boxW: number,
  boxH: number,
  opts: {
    fontFamily?: string;
    fontSize: number;
    minFontSize?: number;
    lineSpacing: number;
    spaceBelow: number;
  },
): FitBulletsResult {
  const cleaned = bullets
    .map(b => ({ lead: sanitizeSlideText(b.lead), body: sanitizeSlideText(b.body) }))
    .filter(b => b.lead || b.body);
  if (!cleaned.length) {
    return {
      bullets: [],
      fontSize: opts.fontSize,
      lineSpacing: opts.lineSpacing,
      spaceBelow: opts.spaceBelow,
      estimatedHeight: 0,
      wasShrunk: false,
    };
  }

  // 14.4pt shape L/R padding + 13pt hanging indentStart
  const usableW = Math.max(40, boxW - 27.4);
  const usableH = Math.max(24, boxH - 7.2);
  const minSize = Math.min(opts.fontSize, opts.minFontSize ?? 8.6);
  const sampleText = cleaned.map(b => `${b.lead} ${b.body}`).join(" ");
  const charRatio = estimateCharWidthRatio(opts.fontFamily || "Inter", 500, sampleText);

  const measureList = (items: SlideBullet[], size: number, ls: number, sb: number) => {
    const maxChars = usableW / Math.max(2.5, size * charRatio);
    let totalLines = 0;
    for (const item of items) {
      const full = item.lead && item.body ? `${item.lead} — ${item.body}` : (item.lead || item.body);
      totalLines += countWrappedLinesForText(full, maxChars).totalLines;
    }
    const lineH = size * (ls / 100) * 1.18;
    const height = totalLines * lineH + Math.max(0, items.length - 1) * sb;
    return { height, totalLines, maxChars };
  };

  let size = opts.fontSize;
  let ls = opts.lineSpacing;
  let sb = opts.spaceBelow;
  let m = measureList(cleaned, size, ls, sb);

  while (m.height > usableH && size > minSize) {
    size = Math.max(minSize, Number((size - 0.5).toFixed(1)));
    ls = Math.max(108, ls - 2);
    sb = Math.max(4.5, Number((sb - 0.8).toFixed(1)));
    m = measureList(cleaned, size, ls, sb);
  }

  let finalItems = cleaned;
  if (m.height > usableH) {
    ls = Math.min(ls, 108);
    sb = Math.min(sb, 4.5);
    const lineH = size * (ls / 100) * 1.18;
    const availPerBullet = Math.max(lineH, (usableH - Math.max(0, cleaned.length - 1) * sb) / cleaned.length);
    const maxLinesEach = Math.max(1, Math.floor(availPerBullet / lineH));
    finalItems = cleaned.map(item => {
      if (!item.body) return item;
      const budget = Math.max(16, Math.floor(m.maxChars * maxLinesEach * 0.9) - item.lead.length - 4);
      if (item.body.length <= budget) return item;
      return {
        lead: item.lead,
        body: truncateTextToMaxLines(item.body, budget, 1),
      };
    });
    m = measureList(finalItems, size, ls, sb);
  }

  return {
    bullets: finalItems,
    fontSize: size,
    lineSpacing: ls,
    spaceBelow: sb,
    estimatedHeight: Number((m.height + 7.2).toFixed(2)),
    wasShrunk: size < opts.fontSize,
  };
}

export interface TableLayoutPlan {
  colWidths: number[];
  headerFontSize: number;
  cellFontSize: number;
  lineSpacing: number;
  rowHeights: number[];
}

/**
 * Computes proportional column widths and row-safe font sizing for Google Slides tables so wide prose
 * columns get room to breathe, compact numeric columns don't waste space, and total height stays <= totalH.
 */
export function computeTableLayout(
  headers: string[],
  rows: string[][],
  numericCols: Set<number>,
  totalW: number,
  totalH: number,
  bodyFont = "Inter",
): TableLayoutPlan {
  const cols = Math.max(1, headers.length);
  const allRows = [headers, ...rows];

  const colWeights: number[] = [];
  for (let c = 0; c < cols; c++) {
    const lens = allRows.map(r => sanitizeSlideText(r[c] || "").length).sort((a, b) => a - b);
    const p85 = lens[Math.min(lens.length - 1, Math.floor(lens.length * 0.85))] || 8;
    if (c === 0) {
      colWeights.push(Math.max(18, Math.min(44, p85 * 1.15)));
    } else if (numericCols.has(c)) {
      colWeights.push(Math.max(10, Math.min(20, Math.max(p85, sanitizeSlideText(headers[c] || "").length) * 0.95)));
    } else {
      colWeights.push(Math.max(14, Math.min(42, p85)));
    }
  }
  const sumW = colWeights.reduce((a, b) => a + b, 0) || 1;
  const rawWidths = colWeights.map(w => Math.max(58, (w / sumW) * totalW));
  const scale = totalW / rawWidths.reduce((a, b) => a + b, 0);
  const colWidths = rawWidths.map(w => Number((w * scale).toFixed(2)));
  // Adjust last column for rounding so sum equals exact totalW
  const drift = Number((totalW - colWidths.reduce((a, b) => a + b, 0)).toFixed(2));
  colWidths[colWidths.length - 1] = Number((colWidths[colWidths.length - 1] + drift).toFixed(2));

  const charRatio = estimateCharWidthRatio(bodyFont, 500, allRows.flat().join(" "));
  const estimateHeights = (headerSize: number, cellSize: number, ls: number) => {
    const heights: number[] = [];
    for (let r = 0; r < allRows.length; r++) {
      const fs = r === 0 ? headerSize : cellSize;
      let maxLines = 1;
      for (let c = 0; c < cols; c++) {
        const cellUsableW = Math.max(36, colWidths[c] - 11);
        const maxChars = cellUsableW / Math.max(2.5, fs * charRatio);
        const lines = countWrappedLinesForText(sanitizeSlideText(allRows[r]?.[c] || "—"), maxChars).totalLines;
        if (lines > maxLines) maxLines = lines;
      }
      heights.push(Number((maxLines * fs * (ls / 100) * 1.22 + 9).toFixed(2)));
    }
    return heights;
  };

  let headerFontSize = 10.2;
  let cellFontSize = 9.8;
  let lineSpacing = 112;
  let rowHeights = estimateHeights(headerFontSize, cellFontSize, lineSpacing);
  let totalEst = rowHeights.reduce((a, b) => a + b, 0);

  while (totalEst > totalH && cellFontSize > 7.8) {
    cellFontSize = Math.max(7.8, Number((cellFontSize - 0.4).toFixed(1)));
    headerFontSize = Math.max(8.2, Number((headerFontSize - 0.4).toFixed(1)));
    lineSpacing = Math.max(104, lineSpacing - 2);
    rowHeights = estimateHeights(headerFontSize, cellFontSize, lineSpacing);
    totalEst = rowHeights.reduce((a, b) => a + b, 0);
  }

  return { colWidths, headerFontSize, cellFontSize, lineSpacing, rowHeights };
}

// ---- 3. Image Dimension Parser & Optimization ------------------------------

export function parseImageDimensions(buf: Buffer, mimeType: string): { width: number; height: number } {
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
  if (mimeType.includes("svg")) return { width: 920, height: 520 };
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

const TRANSPARENT_CUTOUT_ELIGIBLE_LAYOUTS = new Set<string>([
  "split_visual_right",
  "split_visual_left",
  "full_visual_showcase",
  "executive_summary",
  "three_pillars",
  "recommendations_roadmap",
  "closing_takeaways",
  "big_stat_spotlight",
  "two_column_contrast",
  "two_by_two_matrix",
  "process_chevron_flow",
  // Defensive semantic aliases
  "split_visual",
  "split_metric",
  "featured_insight",
  "framework",
  "timeline",
  "hero_split",
  "two_column",
]);

const FULL_BLEED_OPAQUE_LAYOUT_RE = /^(cover|section_divider|divider|full_bleed|photo_bleed|full_bleed_photo|photo_hero|quote_insight|comparison_table)$/i;
const FULL_BLEED_PHOTO_PROMPT_RE = /\b(full[- ]bleed|panoramic|landscape|skyline|aerial photo|photograph of a room)\b/i;

/**
 * Decides whether a generated slide visual should use Nano Banana 3 native RGBA transparent cutout mode.
 * Returns true for editorial focal visuals on split/content/feature layouts (not full-bleed cover/divider
 * photos, not dense diagram-model schematics, not vector charts, and not scenic/panoramic photo prompts).
 */
export function shouldUseTransparentSlideCutout(opts: {
  layout: string;
  preferredModel: string;
  hasChartSpec?: boolean;
  prompt?: string;
}): boolean {
  if (opts.preferredModel !== WHITEPAPER_IMAGE_MODEL) return false;
  if (opts.hasChartSpec) return false;
  const cleanLayout = String(opts.layout || "").trim().toLowerCase();
  if (!cleanLayout || FULL_BLEED_OPAQUE_LAYOUT_RE.test(cleanLayout)) return false;
  if (!TRANSPARENT_CUTOUT_ELIGIBLE_LAYOUTS.has(cleanLayout)) return false;
  if (opts.prompt && FULL_BLEED_PHOTO_PROMPT_RE.test(opts.prompt)) return false;
  return true;
}

function getCutoutTargetDims(aspectRatio: "16:9" | "4:3" | "3:4" | "1:1"): { width: number; height: number } {
  switch (aspectRatio) {
    case "16:9":
      return { width: 1600, height: 900 };
    case "3:4":
      return { width: 1080, height: 1440 };
    case "1:1":
      return { width: 1200, height: 1200 };
    case "4:3":
    default:
      return { width: 1440, height: 1080 };
  }
}

function hasPngSignature(buf: Buffer): boolean {
  return (
    buf.length >= 8
    && buf[0] === 0x89
    && buf[1] === 0x50
    && buf[2] === 0x4e
    && buf[3] === 0x47
    && buf[4] === 0x0d
    && buf[5] === 0x0a
    && buf[6] === 0x1a
    && buf[7] === 0x0a
  );
}

function hasPngAlphaColorType(buf: Buffer): boolean {
  if (!hasPngSignature(buf) || buf.length < 26) return false;
  if (buf.toString("ascii", 12, 16) !== "IHDR") return false;
  const colorType = buf[25];
  return colorType === 6 || colorType === 4;
}

export async function optimizeSlideImageBlob(
  blob: WhitePaperAssetBlob,
  svgWidthPx = 2400,
  coverTarget?: { widthPx: number; heightPx: number },
  opts?: { preserveAlpha?: boolean },
): Promise<{ data: Buffer; mimeType: string; fileName: string } | null> {
  // 1. Rasterize vector SVG charts at ultra-crisp 2400px retina resolution for projection slides
  if (blob.mimeType.toLowerCase().includes("svg") || blob.fileName.toLowerCase().endsWith(".svg")) {
    const png = await rasterizeSvgToPng(blob.data, svgWidthPx);
    if (!png) return null;
    return {
      data: png,
      mimeType: "image/png",
      fileName: blob.fileName.replace(/\.svg$/i, ".png"),
    };
  }

  const isPng = blob.mimeType.toLowerCase().includes("png") || hasPngSignature(blob.data);
  const pngFileName = /\.png$/i.test(blob.fileName)
    ? blob.fileName
    : blob.fileName.replace(/\.[^.]+$/, ".png");

  // 2. Determine whether alpha transparency must be strictly preserved (NEVER flatten to JPEG!)
  let mustPreserveAlpha = Boolean(opts?.preserveAlpha) && isPng;
  if (!mustPreserveAlpha && !coverTarget && isPng && blob.data.length > 1_400_000 && hasPngAlphaColorType(blob.data)) {
    const alphaInfo = await inspectPngAlpha(blob.data).catch(() => null);
    if (alphaInfo && alphaInfo.hasAlphaChannel && alphaInfo.transparentPct >= 5) {
      mustPreserveAlpha = true;
    }
  }

  if (mustPreserveAlpha) {
    // Already cleanly sized transparent PNG cutout (<= 2.5 MB, no cover crop): keep untouched!
    if (!coverTarget && blob.data.length <= 2_500_000) {
      return {
        data: blob.data,
        mimeType: "image/png",
        fileName: pngFileName,
      };
    }
    // Oversized transparent PNG: resize cleanly as lossless RGBA PNG (never JPEG!)
    const tmpDir = await fs.mkdtemp(path.join(os.tmpdir(), "meeker-slide-png-"));
    try {
      const inPath = path.join(tmpDir, "in.png");
      const outPath = path.join(tmpDir, "out.png");
      await fs.writeFile(inPath, blob.data);
      const vf = coverTarget
        ? `scale=${coverTarget.widthPx}:${coverTarget.heightPx}:force_original_aspect_ratio=increase,crop=${coverTarget.widthPx}:${coverTarget.heightPx}`
        : "scale='min(1600,iw)':-2:flags=lanczos";
      await execFileAsync(
        "ffmpeg",
        ["-y", "-v", "error", "-i", inPath, "-vf", vf, "-frames:v", "1", "-c:v", "png", "-pix_fmt", "rgba", "-pred", "mixed", outPath],
        { timeout: 25_000 },
      );
      const resizedPng = await fs.readFile(outPath);
      if (resizedPng.length > 128 && hasPngSignature(resizedPng)) {
        return {
          data: resizedPng,
          mimeType: "image/png",
          fileName: pngFileName,
        };
      }
    } catch {
      // Fall back to original transparent PNG untouched — never convert to JPEG!
    } finally {
      await fs.rm(tmpDir, { recursive: true, force: true }).catch(() => {});
    }
    return {
      data: blob.data,
      mimeType: "image/png",
      fileName: pngFileName,
    };
  }

  // 3. Keep already compact PNG/JPEG untouched when no full-bleed aspect cover-crop is requested
  if (
    !coverTarget
    && blob.data.length <= 1_400_000
    && (blob.mimeType.includes("png") || blob.mimeType.includes("jpeg") || blob.mimeType.includes("jpg"))
  ) {
    return {
      data: blob.data,
      mimeType: blob.mimeType.includes("jpg") ? "image/jpeg" : blob.mimeType,
      fileName: blob.fileName,
    };
  }

  // 4. Optimize (and center cover-crop for full-bleed cover/divider panels so there is ZERO letterboxing)
  const tmpDir = await fs.mkdtemp(path.join(os.tmpdir(), "meeker-slide-img-"));
  try {
    const ext = blob.mimeType.includes("jpeg") || blob.mimeType.includes("jpg") ? "jpg"
      : blob.mimeType.includes("webp") ? "webp" : "png";
    const inPath = path.join(tmpDir, `in.${ext}`);
    const outPath = path.join(tmpDir, "out.jpg");
    await fs.writeFile(inPath, blob.data);
    const vf = coverTarget
      ? `scale=${coverTarget.widthPx}:${coverTarget.heightPx}:force_original_aspect_ratio=increase,crop=${coverTarget.widthPx}:${coverTarget.heightPx}`
      : "scale='min(2000,iw)':-2";
    await execFileAsync(
      "ffmpeg",
      ["-y", "-i", inPath, "-vf", vf, "-q:v", "2", outPath],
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

// ---- 4. Stage 1: Two-Pass SCQA Presentation Architect + Editorial Critic ---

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
  "big_stat_spotlight",
  "two_column_contrast",
  "quote_insight",
  "two_by_two_matrix",
  "process_chevron_flow",
]);

const VALID_CHART_KINDS = new Set<ChartKind>(["bar", "horizontalBar", "line", "donut", "waterfall"]);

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

function sanitizeChartSpec(raw: any, fallbackTitle: string): PublicationChartSpec | undefined {
  if (!raw || typeof raw !== "object") return undefined;
  let kind: ChartKind = VALID_CHART_KINDS.has(raw.kind) ? raw.kind : "bar";
  const title = stripMd(raw.title || fallbackTitle).slice(0, 68);
  const subtitle = raw.subtitle ? stripMd(raw.subtitle).slice(0, 92) : undefined;
  const unit = raw.unit ? stripMd(raw.unit).slice(0, 14) : undefined;
  const rawSource = raw.sourceNote ? stripMd(raw.sourceNote).slice(0, 100) : undefined;
  const sourceNote = rawSource && !/nano\s*banana/i.test(rawSource) ? rawSource : undefined;

  if (kind === "line") {
    const categories = Array.isArray(raw.categories)
      ? raw.categories.slice(0, 10).map((c: any) => stripMd(c).slice(0, 18)).filter(Boolean)
      : [];
    const series = Array.isArray(raw.series)
      ? raw.series
          .slice(0, 4)
          .filter((s: any) => s?.name && Array.isArray(s.values))
          .map((s: any) => ({
            name: stripMd(s.name).slice(0, 26),
            values: s.values.slice(0, categories.length).map((v: any) => Number(v)),
          }))
          .filter((s: any) => s.values.filter(Number.isFinite).length >= 2)
      : [];
    const hasNonZero = series.some((s: any) => s.values.some((v: number) => Number.isFinite(v) && v !== 0));
    if (categories.length >= 2 && series.length >= 1 && hasNonZero) {
      return { kind, title, subtitle, unit, sourceNote, categories, series };
    }
    return undefined;
  }

  let points = Array.isArray(raw.points)
    ? raw.points
        .slice(0, 8)
        .filter((p: any) => p?.label !== undefined && Number.isFinite(Number(p?.value)))
        .map((p: any) => ({
          label: stripMd(p.label).slice(0, 34),
          value: Number(p.value),
          highlight: Boolean(p.highlight),
        }))
    : [];
  if (points.length < 2) return undefined;
  // Never emit a degenerate all-zero chart (e.g., malformed/unparsed values)
  if (!points.some((p: { value: number }) => Math.abs(p.value) > 1e-9)) return undefined;

  // Normalize fractional donut percentages (e.g. 0.6, 0.2, 0.1, 0.1 with unit "%") -> 60, 20, 10, 10
  if (kind === "donut") {
    const positiveOnly = points.filter((p: { value: number }) => p.value > 0);
    if (positiveOnly.length < 2) {
      kind = "horizontalBar";
    } else {
      points = positiveOnly;
      const sum = points.reduce((acc: number, p: { value: number }) => acc + p.value, 0);
      if ((unit || "").trim() === "%" && sum > 0.92 && sum <= 1.08) {
        points = points.map((p: { label: string; value: number; highlight: boolean }) => ({
          ...p,
          value: Number((p.value * 100).toFixed(1)),
        }));
      }
    }
  }

  return { kind, title, subtitle, unit, sourceNote, points };
}

function normalizeBulletsList(raw: any, maxItems: number): SlideBullet[] | undefined {
  if (!Array.isArray(raw)) return undefined;
  const out = raw
    .slice(0, maxItems)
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
        lead: stripMd(b?.lead || "").slice(0, 44),
        body: stripMd(b?.body || b?.text || "").slice(0, 155),
      };
    })
    .filter((b: SlideBullet) => b.lead || b.body);
  return out.length > 0 ? out : undefined;
}

export function clampTargetSlideCount(raw?: number | null): number | undefined {
  if (typeof raw !== "number" || !Number.isFinite(raw)) return undefined;
  const rounded = Math.round(raw);
  if (rounded < 5) return 5;
  if (rounded > 30) return 30;
  return rounded;
}

export function chunkSlidesBatchRequests<T>(requests: T[], chunkSize = 420): T[][] {
  if (requests.length <= chunkSize) return requests.length ? [requests] : [];
  const chunks: T[][] = [];
  for (let i = 0; i < requests.length; i += chunkSize) {
    chunks.push(requests.slice(i, i + chunkSize));
  }
  return chunks;
}

async function sendSlidesBatches(
  googleAccessToken: string,
  presentationId: string,
  requests: Array<Record<string, unknown>>,
  timeoutMs = 90_000,
): Promise<void> {
  for (const chunk of chunkSlidesBatchRequests(requests, 420)) {
    await gslidesBatchUpdate(googleAccessToken, presentationId, chunk, timeoutMs);
  }
}

function buildReportNumberSource(
  report: Pick<WhitePaperReport, "title" | "subtitle" | "abstract" | "markdown" | "keyMetrics">,
): string {
  const metricsText = (report.keyMetrics || [])
    .map(m => `${m.value} ${m.label} ${m.note || ""}`)
    .join("\n");
  return [report.title, report.subtitle || "", report.abstract, metricsText, report.markdown]
    .filter(Boolean)
    .join("\n\n");
}

function extractMarkdownSectionHeadings(markdown: string): string[] {
  return String(markdown || "")
    .split("\n")
    .map(line => line.match(/^##\s+(.+)$/)?.[1]?.trim())
    .filter((h): h is string => Boolean(h))
    .slice(0, 12);
}

export function buildVisualArtBible(
  theme: SlideTheme,
  visualTheme?: VisualThemeDefinition,
  rawArtBible?: string,
): string {
  const cleanedRaw = stripMd(rawArtBible || "").trim();
  if (visualTheme) {
    const medium = stripMd(visualTheme.slidesArtDirection).trim();
    if (!cleanedRaw) {
      return `${medium} Cohesive ${theme.name} palette (canvas ${theme.canvasBgHex}, dark ${theme.darkBgHex}, accent ${theme.accentHex}), generous negative space, zero watermarks.`.slice(0, 520);
    }
    const probe = medium.slice(0, 40).toLowerCase();
    if (probe && cleanedRaw.toLowerCase().includes(probe)) {
      return cleanedRaw.slice(0, 520);
    }
    return `${medium} ${cleanedRaw}`.slice(0, 520);
  }
  return (
    cleanedRaw
    || `Cohesive ${theme.name} architectural editorial aesthetic; crisp studio lighting, refined ${theme.accentHex} accents, calm generous negative space, museum-grade finish.`
  ).slice(0, 420);
}

export function normalizeDeckStoryboard(
  raw: any,
  report: WhitePaperReport,
  style: ReportStyle,
  deckMode: SlideDeckMode = "strategy",
  targetSlideCount?: number,
  audienceTone?: PresentationTone,
  visualTheme?: VisualThemeDefinition,
): DeckStoryboard {
  const dateCtx = getCurrentDateContext();
  const modeMeta = SLIDE_DECK_MODE_META[deckMode] || SLIDE_DECK_MODE_META.strategy;
  const theme = getSlideTheme(style, undefined, visualTheme?.id);
  const effectiveTarget = clampTargetSlideCount(targetSlideCount);
  const resolvedTone: PresentationTone = audienceTone
    || (raw?.audienceTone === "educational" || raw?.audienceTone === "general" || raw?.audienceTone === "executive"
      ? raw.audienceTone
      : "executive");
  const deckTitle = stripMd(raw?.deckTitle || report.title || report.query || "Meeker Research Briefing").slice(0, 120);
  const deckSubtitle = stripMd(
    raw?.deckSubtitle || report.subtitle || report.abstract.slice(0, 140) || `Research Briefing · ${dateCtx.monthYear}`,
  ).slice(0, 180);
  const visualArtBible = buildVisualArtBible(theme, visualTheme, raw?.visualArtBible);
  const narrativeArcId = typeof raw?.narrativeArcId === "string" && raw.narrativeArcId.trim()
    ? raw.narrativeArcId.trim().slice(0, 60)
    : undefined;
  const narrativeArcName = typeof raw?.narrativeArcName === "string" && raw.narrativeArcName.trim()
    ? stripMd(raw.narrativeArcName).slice(0, 80)
    : undefined;
  const narrativeArcReasoning = typeof raw?.narrativeArcReasoning === "string" && raw.narrativeArcReasoning.trim()
    ? stripMd(raw.narrativeArcReasoning).slice(0, 280)
    : undefined;
  const audiencePersona = typeof raw?.audiencePersona === "string" && raw.audiencePersona.trim()
    ? stripMd(raw.audiencePersona).slice(0, 60)
    : undefined;
  const presentationGoal = typeof raw?.presentationGoal === "string" && raw.presentationGoal.trim()
    ? stripMd(raw.presentationGoal).slice(0, 40)
    : undefined;

  const existingIds = new Set(report.assets.map(a => a.id));
  const rawSlides: any[] = Array.isArray(raw?.slides) ? raw.slides : [];
  let slides: SlideSpec[] = [];
  const maxSlidesAllowed = effectiveTarget
    ? Math.min(30, Math.max(effectiveTarget, modeMeta.maxSlides))
    : Math.max(modeMeta.maxSlides, 15);

  const cleanSourceNote = (val: unknown): string | undefined => {
    const cleaned = val ? stripMd(String(val)).slice(0, 90) : "";
    if (!cleaned || /nano\s*banana/i.test(cleaned)) return undefined;
    return cleaned;
  };

  for (let i = 0; i < Math.min(rawSlides.length, maxSlidesAllowed); i++) {
    const s = rawSlides[i] || {};
    const layout: SlideLayoutKind = VALID_LAYOUTS.has(s.layout) ? s.layout : "split_visual_right";
    let title = stripMd(s.title || `Slide ${i + 1}`).slice(0, 110);
    let eyebrow = s.eyebrow ? stripMd(s.eyebrow).toUpperCase().slice(0, 38) : undefined;
    const subtitle = s.subtitle ? stripMd(s.subtitle).slice(0, 180) : undefined;
    const callout = s.callout ? stripMd(s.callout).slice(0, 210) : undefined;
    const sectionNumber = s.sectionNumber ? stripMd(s.sectionNumber).slice(0, 6) : undefined;

    // Eliminate triple-repeated "01" / "ACT 01" / "Act 01: ..." headers on dark section dividers
    if (layout === "section_divider") {
      const strippedDividerTitle = title.replace(/^(?:act|part|section|chapter)\s*(?:0?\d+|[ivx]+)\s*[:\-–—.]\s*/i, "").trim();
      if (strippedDividerTitle.length >= 6) {
        title = strippedDividerTitle;
      }
      if (eyebrow && /^(?:act|part|section|chapter)\s*0?\d+$/i.test(eyebrow)) {
        eyebrow = undefined;
      }
    }

    // Parse up to 10 bullets so enforceLayoutVarietyAndNormalize can spill overflow cleanly into speakerNotes
    const bullets = normalizeBulletsList(s.bullets, 10);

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
            body: stripMd(p.body || "").slice(0, 195),
            tag: p.tag ? stripMd(p.tag).slice(0, 32) : undefined,
          }))
      : undefined;

    let table: SlideTableSpec | undefined;
    if (s.table && Array.isArray(s.table.headers) && Array.isArray(s.table.rows)) {
      const headers = s.table.headers.slice(0, 5).map((h: any) => stripMd(h).slice(0, 32));
      const rows = s.table.rows
        .slice(0, 5)
        .filter((r: any) => Array.isArray(r) && r.length > 0)
        .map((r: any[]) =>
          headers.map((_: string, colIdx: number) => stripMd(r[colIdx] ?? "—").slice(0, 72)),
        );
      if (headers.length >= 2 && rows.length >= 2) {
        const rawHighlight = Number(s.table.highlightColumn);
        const highlightColumn = Number.isInteger(rawHighlight) && rawHighlight >= 1 && rawHighlight < headers.length
          ? rawHighlight
          : undefined;
        table = { headers, rows, highlightColumn };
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
              .map((a: any) => stripMd(a).slice(0, 92))
              .filter(Boolean),
            impact: r.impact ? stripMd(r.impact).slice(0, 64) : undefined,
          }))
      : undefined;

    let contrast: SlideContrastSpec | undefined;
    if (s.contrast && typeof s.contrast === "object") {
      const leftPoints = normalizeBulletsList(s.contrast.leftPoints, 4) || [];
      const rightPoints = normalizeBulletsList(s.contrast.rightPoints, 4) || [];
      if (s.contrast.leftTitle && s.contrast.rightTitle && (leftPoints.length > 0 || rightPoints.length > 0)) {
        contrast = {
          leftTitle: stripMd(s.contrast.leftTitle).slice(0, 44),
          leftTag: s.contrast.leftTag ? stripMd(s.contrast.leftTag).slice(0, 26) : undefined,
          leftPoints,
          rightTitle: stripMd(s.contrast.rightTitle).slice(0, 44),
          rightTag: s.contrast.rightTag ? stripMd(s.contrast.rightTag).slice(0, 26) : undefined,
          rightPoints,
        };
      }
    }

    let quote: SlideQuoteSpec | undefined;
    if (s.quote && typeof s.quote === "object" && stripMd(s.quote.quote || "").length >= 12) {
      quote = {
        quote: stripMd(s.quote.quote).slice(0, 260),
        attribution: stripMd(s.quote.attribution || report.title).slice(0, 80),
        role: s.quote.role ? stripMd(s.quote.role).slice(0, 80) : undefined,
        context: s.quote.context ? stripMd(s.quote.context).slice(0, 130) : undefined,
        isVerbatimQuote: s.quote.isVerbatimQuote === true,
      };
    }

    let matrix: SlideMatrixSpec | undefined;
    if (s.matrix && typeof s.matrix === "object" && Array.isArray(s.matrix.quadrants) && s.matrix.quadrants.length >= 1) {
      // Preserve 1..4 quadrants here so enforceLayoutVarietyAndNormalize salvages malformed (<4) matrices cleanly
      const quadrants = s.matrix.quadrants.slice(0, 4).map((q: any, qIdx: number) => ({
        title: stripMd(q?.title || `Quadrant ${qIdx + 1}`).slice(0, 40),
        body: stripMd(q?.body || "").slice(0, 130),
        tag: q?.tag ? stripMd(q.tag).slice(0, 28) : undefined,
      }));
      const rawHi = Number(s.matrix.highlightIndex);
      matrix = {
        xAxisLabel: stripMd(s.matrix.xAxisLabel || "STRATEGIC LEVERAGE").toUpperCase().slice(0, 32),
        xLowLabel: stripMd(s.matrix.xLowLabel || "Low").slice(0, 20),
        xHighLabel: stripMd(s.matrix.xHighLabel || "High").slice(0, 20),
        yAxisLabel: stripMd(s.matrix.yAxisLabel || "EXECUTION IMPACT").toUpperCase().slice(0, 32),
        yLowLabel: stripMd(s.matrix.yLowLabel || "Low").slice(0, 20),
        yHighLabel: stripMd(s.matrix.yHighLabel || "High").slice(0, 20),
        quadrants,
        highlightIndex: Number.isInteger(rawHi) && rawHi >= 0 && rawHi <= 3 ? rawHi : 1,
      };
    }

    const processSteps: SlideProcessStep[] | undefined = Array.isArray(s.processSteps)
      ? s.processSteps
          .slice(0, 5)
          .filter((st: any) => st?.title)
          .map((st: any, idx: number) => ({
            step: stripMd(st.step || `0${idx + 1}`).slice(0, 8),
            title: stripMd(st.title).slice(0, 34),
            body: stripMd(st.body || "").slice(0, 145),
            metric: st.metric ? stripMd(st.metric).slice(0, 28) : undefined,
          }))
      : undefined;

    let visual: SlideVisualDirective | undefined;
    if (s.visual && typeof s.visual === "object") {
      const wantExisting =
        s.visual.source === "existing_asset"
        && s.visual.existingAssetId
        && existingIds.has(String(s.visual.existingAssetId));
      const cleanChartSpec = s.visual.source === "render_chart"
        ? sanitizeChartSpec(s.visual.chartSpec, title)
        : undefined;

      if (wantExisting) {
        visual = {
          source: "existing_asset",
          existingAssetId: String(s.visual.existingAssetId),
          caption: s.visual.caption ? stripMd(s.visual.caption).slice(0, 140) : undefined,
          sourceNote: cleanSourceNote(s.visual.sourceNote),
        };
      } else if (cleanChartSpec) {
        visual = {
          source: "render_chart",
          chartSpec: cleanChartSpec,
          caption: s.visual.caption ? stripMd(s.visual.caption).slice(0, 140) : cleanChartSpec.subtitle,
          sourceNote: cleanSourceNote(s.visual.sourceNote || cleanChartSpec.sourceNote),
        };
      } else if (s.visual.prompt && stripMd(s.visual.prompt).length >= 14) {
        const defaultRatio = layout === "cover" || layout === "section_divider"
          ? "3:4"
          : layout === "full_visual_showcase"
            ? "16:9"
            : "4:3";
        const ar = s.visual.aspectRatio === "16:9" || s.visual.aspectRatio === "4:3" || s.visual.aspectRatio === "3:4" || s.visual.aspectRatio === "1:1"
          ? s.visual.aspectRatio
          : defaultRatio;
        visual = {
          source: "generate_nano_banana",
          modelTier: s.visual.modelTier === "nano_banana_pro" ? "nano_banana_pro" : "nano_banana_3",
          aspectRatio: ar,
          prompt: stripMd(s.visual.prompt).slice(0, 1200),
          caption: s.visual.caption ? stripMd(s.visual.caption).slice(0, 140) : undefined,
          sourceNote: cleanSourceNote(s.visual.sourceNote),
        };
      }
    }

    const rawBeatIdx = Number(s.beatIndex);
    const beatIndex = Number.isInteger(rawBeatIdx) && rawBeatIdx >= -1 && rawBeatIdx <= 20 ? rawBeatIdx : undefined;
    const beatName = s.beatName ? stripMd(s.beatName).slice(0, 64) : undefined;
    const purpose = s.purpose ? stripMd(s.purpose).slice(0, 180) : undefined;
    const intent = s.intent ? stripMd(s.intent).slice(0, 120) : undefined;
    const rawIntensity = Number(s.expectedIntensity);
    const expectedIntensity = Number.isFinite(rawIntensity)
      ? Math.max(0, Math.min(1, Number(rawIntensity.toFixed(2))))
      : undefined;
    const expectedValence: NarrativeValence | undefined =
      s.expectedValence === "negative" || s.expectedValence === "neutral" || s.expectedValence === "positive"
        ? s.expectedValence
        : undefined;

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
      contrast,
      quote,
      matrix,
      processSteps,
      visual,
      speakerNotes: stripMd(s.speakerNotes || `Present key findings for ${title}.`).slice(0, 1_500),
      ...(beatIndex !== undefined ? { beatIndex } : {}),
      ...(beatName ? { beatName } : {}),
      ...(purpose ? { purpose } : {}),
      ...(intent ? { intent } : {}),
      ...(expectedIntensity !== undefined ? { expectedIntensity } : {}),
      ...(expectedValence ? { expectedValence } : {}),
    });
  }

  // Ensure a cover slide always leads the deck
  if (!slides.length || slides[0].layout !== "cover") {
    slides.unshift({
      id: "s00",
      layout: "cover",
      eyebrow: resolvedTone === "educational"
        ? "EDUCATIONAL BRIEFING"
        : resolvedTone === "general"
          ? "RESEARCH PRESENTATION"
          : `MEEKER RESEARCH · ${modeMeta.name.toUpperCase()}`,
      title: deckTitle,
      subtitle: deckSubtitle,
      visual: existingIds.has("cover")
        ? { source: "existing_asset", existingAssetId: "cover" }
        : {
            source: "generate_nano_banana",
            modelTier: "nano_banana_3",
            aspectRatio: "3:4",
            prompt: `High-end dark-canvas editorial presentation cover art representing "${deckTitle}". Deep solid ${theme.darkBgHex} obsidian background, luminous ${theme.accentHex} accents, rich architectural depth, zero white background, zero text, zero letters, zero logos.`,
          },
      speakerNotes: `Welcome everyone. Today we'll walk through our findings on ${deckTitle}.`,
    });
  }

  // Ensure a closing slide caps the deck (without exceeding an explicit targetSlideCount)
  if (slides[slides.length - 1]?.layout !== "closing_takeaways") {
    const closingSlide: SlideSpec = {
      id: `s${String(slides.length + 1).padStart(2, "0")}`,
      layout: "closing_takeaways",
      eyebrow: resolvedTone === "educational" ? "SYNTHESIS & KEY TAKEAWAYS" : "SYNTHESIS & NEXT STEPS",
      title: "Key Takeaways & Verified Sources",
      bullets: [
        { lead: "Core Thesis", body: stripMd(report.abstract).slice(0, 145) || deckSubtitle },
        { lead: "Key Evidence", body: "Ground decisions and understanding in the verified quantitative data presented across this deck." },
        { lead: "Further Reading", body: "Explore the verified primary sources linked alongside this presentation for deeper study." },
      ],
      speakerNotes: "Thank you for your attention. Here are the three core takeaways and verified sources to anchor our discussion.",
    };
    if (effectiveTarget && slides.length >= effectiveTarget) {
      slides[effectiveTarget - 1] = closingSlide;
      slides.length = effectiveTarget;
    } else {
      slides.push(closingSlide);
    }
  }

  // Always enforce deterministic layout variety, malformed-matrix salvage, numeric bullet promotion,
  // section-divider capping (<= 3), dominance capping, and overflow bullet spilling into speakerNotes!
  const shaped = enforceLayoutVarietyAndNormalize(slides, { maxBullets: 4, maxSectionDividers: 3 });
  slides = shaped.slides;

  // Enforce big_stat_spotlight 3-bullet visual ceiling while spilling any 4th bullet into speakerNotes
  for (const s of slides) {
    if (s.layout === "big_stat_spotlight" && s.bullets && s.bullets.length > 3) {
      const overflow = s.bullets.slice(3);
      s.bullets = s.bullets.slice(0, 3);
      const extra = overflow.map(b => (b.lead ? `${b.lead} — ${b.body}` : b.body)).join("; ");
      if (extra) {
        s.speakerNotes = `${s.speakerNotes} Additional detail: ${extra}.`.slice(0, 1_500);
      }
    }
  }

  // Ensure every full_visual_showcase slide ALWAYS has a visual directive (so visual slides can NEVER be blank!)
  for (const s of slides) {
    if (s.layout === "full_visual_showcase" && !s.visual) {
      s.visual = {
        source: "generate_nano_banana",
        modelTier: "nano_banana_pro",
        aspectRatio: "16:9",
        prompt: `Clean, publication-grade 16:9 visual diagram illustrating "${s.title}" in the context of "${deckTitle}". ${visualArtBible} Flat ${theme.canvasBgHex} canvas, clear composition filling 85% of frame, high contrast.`,
      };
    }
  }

  // Ensure at least 2 bespoke Nano Banana visuals are planned across visual slides
  const nanoCount = slides.filter(s => s.visual?.source === "generate_nano_banana").length;
  if (nanoCount < 2) {
    const candidates = slides.filter(
      s =>
        (s.layout === "cover" || s.layout === "full_visual_showcase" || s.layout === "split_visual_right" || s.layout === "split_visual_left")
        && !s.visual,
    );
    let added = 0;
    for (const c of candidates) {
      if (nanoCount + added >= 3) break;
      c.visual = {
        source: "generate_nano_banana",
        modelTier: c.layout === "full_visual_showcase" ? "nano_banana_pro" : "nano_banana_3",
        aspectRatio: c.layout === "cover" ? "3:4" : c.layout === "full_visual_showcase" ? "16:9" : "4:3",
        prompt: `Publication-grade editorial artwork illustrating "${c.title}" in the context of "${deckTitle}". ${visualArtBible} Crisp studio lighting, bold framing, zero text, zero watermarks.`,
      };
      added++;
    }
  }

  // Prioritize Nano Banana budget by visual necessity so cover & full_visual_showcase NEVER get stripped!
  // (Unlimited `render_chart` vector charts are allowed since SVG->PNG rasterization takes <150ms.)
  const maxNewNano = effectiveTarget && effectiveTarget >= 20 ? 8 : effectiveTarget && effectiveTarget >= 15 ? 6 : 4;
  const nanoPriority = (layout: SlideLayoutKind): number => {
    if (layout === "cover") return 0;
    if (layout === "full_visual_showcase") return 1;
    if (layout === "split_visual_right" || layout === "split_visual_left") return 2;
    if (layout === "section_divider") return 3;
    return 4;
  };
  const nanoSlidesRanked = slides
    .map((s, idx) => ({ slide: s, idx, prio: nanoPriority(s.layout) }))
    .filter(item => item.slide.visual?.source === "generate_nano_banana")
    .sort((a, b) => a.prio - b.prio || a.idx - b.idx);

  for (let i = maxNewNano; i < nanoSlidesRanked.length; i++) {
    const target = nanoSlidesRanked[i].slide;
    // Never strip a full_visual_showcase slide if we can avoid it
    if (target.layout === "full_visual_showcase") continue;
    const fallbackAsset = report.assets.find(a => a.kind !== "cover");
    if (fallbackAsset) {
      target.visual = {
        source: "existing_asset",
        existingAssetId: fallbackAsset.id,
        caption: fallbackAsset.caption || fallbackAsset.title,
        sourceNote: cleanSourceNote(fallbackAsset.sourceNote),
      };
    } else {
      target.visual = undefined;
    }
  }

  // Re-index clean deterministic slide IDs (`slide_01`..`slide_30`)
  slides.forEach((s, idx) => {
    s.id = `slide_${String(idx + 1).padStart(2, "0")}`;
  });

  const paperNumbers = extractPaperNumbers(buildReportNumberSource(report));
  const health = computeEditorialHealthSummary(slides, paperNumbers);

  return {
    deckTitle,
    deckSubtitle,
    deckMode,
    audienceTone: resolvedTone,
    visualArtBible,
    ...(narrativeArcId ? { narrativeArcId } : {}),
    ...(narrativeArcName ? { narrativeArcName } : {}),
    ...(narrativeArcReasoning ? { narrativeArcReasoning } : {}),
    ...(audiencePersona ? { audiencePersona } : {}),
    ...(presentationGoal ? { presentationGoal } : {}),
    editorialScoreSummary: health.summary,
    slides,
  };
}

interface StoryboardCustomization {
  targetSlideCount?: number;
  audience?: string;
  instructions?: string;
  visualTheme?: VisualThemeDefinition;
  brandKit?: BrandKit;
}

async function planPresentationStoryboard(
  ai: GoogleGenAI,
  report: WhitePaperReport,
  style: ReportStyle,
  deckMode: SlideDeckMode,
  custom: StoryboardCustomization = {},
): Promise<DeckStoryboard> {
  const visualTheme = custom.visualTheme;
  const artDir = visualTheme ? visualTheme.slidesArtDirection : styleArtDirection(style);
  const theme = getSlideTheme(style, custom.brandKit, visualTheme?.id);
  const modeMeta = SLIDE_DECK_MODE_META[deckMode];
  const dateCtx = getCurrentDateContext();
  const targetCount = clampTargetSlideCount(custom.targetSlideCount);
  const plannedSlideCount = targetCount ?? Math.round((modeMeta.minSlides + modeMeta.maxSlides) / 2);
  const tone = detectPresentationTone(custom.audience, custom.instructions, report.query || report.title, deckMode);
  const slideTargetLabel = targetCount ? `EXACTLY ${targetCount} slides` : `${modeMeta.slideRange} slides`;
  const nanoTargetLabel = targetCount && targetCount >= 20 ? "5–7 Nano Banana visuals" : targetCount && targetCount >= 15 ? "4–5 Nano Banana visuals" : "3–4 Nano Banana visuals";
  const chartTargetLabel = targetCount && targetCount >= 18 ? "4–6 crisp quantitative charts" : "1–2 crisp quantitative charts";

  // Wave 1 Narrative Engine: Select Canonical Narrative Arc + Audience Persona + Presentation Goal + Beat Allocation
  const sectionHeadings = extractMarkdownSectionHeadings(report.markdown);
  const arcSelection = await selectNarrativeArc({
    ai,
    topic: report.title || report.query,
    abstract: report.abstract,
    audience: custom.audience,
    instructions: custom.instructions,
    deckMode,
    slideCount: plannedSlideCount,
    sectionHeadings,
  });
  const selectedArc = arcSelection.arc;
  const persona = arcSelection.persona;
  const goalProfile = GOAL_PROFILES[arcSelection.goal];
  const beatAssignments = assignBeatsToSlides(plannedSlideCount, selectedArc);
  const beatPlanText = formatBeatPlanForPrompt(plannedSlideCount, selectedArc);
  // Waterfill section budgeting guarantees late Conclusions / Mitigations / Roadmaps are NEVER chopped off!
  const budgetedResearchMarkdown = waterfillMarkdownSections(report.markdown, 26_000);

  const chapterGuidance = targetCount && targetCount >= 16
    ? `\n- **MULTI-CHAPTER ARC (${targetCount} SLIDES)**: Use at most 3 dark \`section_divider\` slides (sectionNumber "01", "02", "03") to pace the deck's major narrative transitions cleanly. Do NOT prefix divider titles with "Act 01:" or "Part 1:" (the giant 01 number is already shown!) and make each divider's \`eyebrow\` a thematic category (e.g., "PHYSICAL MECHANISMS", "REGIONAL IMPACTS", "SOLUTIONS & POLICY"), NOT "ACT 01". Every slide MUST advance a unique sub-point with zero filler or repetition.`
    : "";
  const audienceBlock = custom.audience?.trim()
    ? `\nTARGET AUDIENCE (CRITICAL — TUNE VOCABULARY, EXAMPLES, & ENGAGEMENT DIRECTLY TO THIS GROUP): ${custom.audience.trim()}`
    : "";
  const instructionsBlock = custom.instructions?.trim()
    ? `\nUSER BRIEF & MANDATORY REQUIREMENTS (FOLLOW EVERY DETAIL): ${custom.instructions.trim()}`
    : "";

  const personaIntro = tone === "educational"
    ? `You are an Award-Winning University Lecturer and TED-Ed / National Geographic Visual Science Educator.
Transform this verified ${dateCtx.currentYear} research material into a GORGEOUS, ENGAGING, FACTUAL **${slideTargetLabel} Google Slides presentation** tailored to your audience — crystal-clear narrative arc, vivid real-world mental models, 15 varied layouts, accurate quantitative charts, and a cohesive visual art style.`
    : tone === "general"
      ? `You are a Principal Editorial Presentation Designer (The Economist / National Geographic / Apple Keynote).
Transform this verified ${dateCtx.currentYear} research material into a GORGEOUS, PUBLICATION-GRADE **${slideTargetLabel} Google Slides presentation** using clear answer-first storytelling, rich visual rhythm across 15 layouts, accurate quantitative charts, and a unified visual art style.`
      : `You are a Principal Presentation Designer and McKinsey / Apple Keynote Editorial Director.
Transform this research material into a GORGEOUS, PUBLICATION-GRADE **${slideTargetLabel} Google Slides deck** (${modeMeta.name} mode) structured by the selected **Canonical Narrative Arc**, rich visual rhythm across 15 layouts, bespoke quantitative charts, and a unified **Nano Banana Visual Art Bible**.`;

  const toneGuardrails = tone === "educational"
    ? `\n6. **AUDIENCE-AUTHENTIC VOICE (ZERO CORPORATE JARGON)**:
   - Write like a beloved university professor or Kurzgesagt / TED-Ed scriptwriter — clear, rigorous, factual, engaging, and accessible.
   - STRICTLY FORBIDDEN corporate/consulting clichés: NEVER use "capital allocation", "capture value", "strategic leadership", "boardroom", "macro vulnerability", "90-day rollout", "stakeholder alignment", "corporate carbon disclosures", or "Strategy Deck" framing unless explicitly requested!
   - On \`recommendations_roadmap\`, frame phases as clear thematic/temporal horizons (e.g., "Near-Term · 2025–2030", "Mid-Term · 2030–2040", "Long-Term · 2040–2050" or "Grid", "Transport", "Industry", "Policy"), NOT corporate pilot quarters.
   - On \`closing_takeaways\`, address the audience authentically (curious students / informed citizens), NOT C-suite executives.`
    : "";

  const existingAssetInventory = report.assets.length > 0
    ? report.assets
        .map(a => `- id="${a.id}" | kind=${a.kind} | title="${a.title}" | caption="${a.caption}"${a.sourceNote ? ` | source="${a.sourceNote}"` : ""}`)
        .join("\n")
    : "(No pre-existing white paper assets — design crisp render_chart quantitative charts & bespoke Nano Banana visuals directly!)";

  const kpiBlock = (report.keyMetrics || []).length > 0
    ? report.keyMetrics!.map(m => `- ${m.value} — ${m.label}${m.note ? ` (${m.note})` : ""}`).join("\n")
    : "(Extract the strongest verified quantitative metrics directly from the research text.)";

  const sourcesHint = (report.sources || []).length > 0
    ? report.sources.slice(0, 12).map((s, idx) => `[${idx + 1}] ${s.title} (${s.uri})`).join("\n")
    : "(Cite exact authoritative institutions from the research text such as NOAA, NASA, IPCC, IEA, WMO.)";

  const prompt = `${personaIntro}

DATE: ${dateCtx.fullDate} (ALWAYS use the latest ${dateCtx.currentYear}/${dateCtx.priorYear} verified measurements from the research content below — NEVER default to outdated 2021–2023 figures!)
DECK MODE: ${modeMeta.name} (${deckMode})${tone === "executive" ? ` — ${modeMeta.guidance}` : ""}${audienceBlock}${instructionsBlock}
STYLE THEME: ${theme.name} (${visualTheme ? visualTheme.id : style}${theme.isDark ? " · DARK MODE" : ""}) — content slide canvas ${theme.canvasBgHex}, dark cover/divider canvas ${theme.darkBgHex}, accent ${theme.accentHex}.
THEME ART DIRECTION MEDIUM (MANDATORY FOR ALL SUPPORTING VISUALS): ${artDir}
TOPIC TITLE: ${report.title}
SUBTITLE: ${report.subtitle || ""}
ABSTRACT: ${report.abstract}

SELECTED NARRATIVE ARC: ${selectedArc.name} (${selectedArc.id})
- Premise: ${selectedArc.premise}
- Arc Crafting Hint: ${selectedArc.llmHint}
- Selection Rationale: ${arcSelection.reasoning}

AUDIENCE PERSONA & GOAL PROFILE:
- Persona: ${persona.name} (${persona.description})
- Voice Directive: ${persona.voiceDirective}
- Preferred Vocabulary: ${persona.preferredTerms.join(", ")}
- Strictly Avoid Terms: ${persona.avoidTerms.join(", ")}
- Assumed Concepts: ${persona.assumedConcepts.join(", ")}
- Concepts Needing Plain Explanation: ${persona.needsExplanation.join(", ")}
- Peak Emotional Intensity Cap: ${persona.peakIntensity}
- Presentation Goal: ${goalProfile.name} — ${goalProfile.directive}
- Closing Rule: ${goalProfile.closingRule}

BEAT-BY-BEAT SLIDE ALLOCATION PLAN (FOLLOW THIS PROGRESSION MONOTONICALLY):
${beatPlanText}

${AUDIENCE_COPY_STANDARD}

${NARRATIVE_VISUAL_SUPPORT_STANDARD}

${DEFINITION_FIDELITY_STANDARD}

KEY METRICS:
${kpiBlock}

VERIFIED SOURCES AVAILABLE:
${sourcesHint}

EXISTING WHITE PAPER VISUAL ASSETS (reuse exact SVG data charts via source="existing_asset" where appropriate!):
${existingAssetInventory}

FULL RESEARCH CONTENT (WATERFILL-BUDGETED ACROSS ALL SECTIONS):
${budgetedResearchMarkdown}

DESIGN & STORYTELLING RULES (STRICT — FOLLOW EVERY ONE):
1. **CLEAR HORIZONTAL LOGIC, BEAT PROGRESSION & EXACT LENGTH (${slideTargetLabel})**:
   - Produce **${slideTargetLabel}** (Slide 1 is \`cover\`, final slide is \`closing_takeaways\`).${chapterGuidance}
   - Populate \`beatName\`, \`purpose\`, \`expectedIntensity\` (0.0–1.0), and \`expectedValence\` ("negative" | "neutral" | "positive") on EVERY slide following the beat plan above.
   - Reading ONLY your slide titles from Slide 1 to the end must tell the ENTIRE story!
   - Every content slide title MUST be a crisp **action headline** (<= 68 chars, stating the conclusion — NEVER passive labels like "Overview").
   - NEVER repeat the exact same layout on consecutive slides, and keep \`section_divider\` <= 3 total!
   - Include dark visual breathers mid-deck (\`section_divider\` OR \`quote_insight\`) to create magazine pacing.
2. **USE OUR FULL 15-LAYOUT TOOLKIT** (pick the highest-signal layout for each point!):
   - \`cover\`: Slide 1 hero cover (full-bleed right dark-backdrop artwork with \`aspectRatio: "3:4"\`; prompt MUST specify deep dark ${theme.darkBgHex} background — NO white/cream background!).
   - \`executive_summary\`: Sharp 1-2 sentence thesis callout + 3–4 KPI metric cards using the latest verified ${dateCtx.currentYear} figures.
   - \`big_stat_spotlight\`: ONE show-stopping hero stat (\`metrics: [{ value, label, note }]\` with 1 killer stat + 2–3 sharp "Why It Matters" bullets + optional callout).
   - \`two_column_contrast\`: Side-by-side comparison via \`contrast: { leftTitle, leftTag, leftPoints, rightTitle, rightTag, rightPoints }\`. Keep \`leftTag\` & \`rightTag\` ultra-short (1–3 words, <= 18 chars so they NEVER truncate!).
   - \`quote_insight\`: Dramatic dark breathing-room **Key Insight Spotlight** via \`quote: { quote, attribution, role, context, isVerbatimQuote }\`. CRITICAL: NEVER fabricate or paraphrase a fake quote! Set \`isVerbatimQuote: false\` when writing a sharp synthesis thesis (and attribute the grounded institution/report finding honestly, e.g. "IPCC AR6 Synthesis Report"), and set \`isVerbatimQuote: true\` ONLY if quoting a real verbatim sentence from the research!
   - \`two_by_two_matrix\`: Clear 2×2 framework via \`matrix: { xAxisLabel, xLowLabel, xHighLabel, yAxisLabel, yLowLabel, yHighLabel, quadrants[4], highlightIndex }\`. MUST supply EXACTLY 4 quadrants. Keep every quadrant \`tag\` ultra-short (1–2 words, <= 14 chars, e.g., "Top Priority", "Quick Win", "High Cost", "Low Impact") so pill badges NEVER clip!
   - \`process_chevron_flow\`: 4–5 step physical mechanism, lifecycle, or system pipeline via \`processSteps: [{ step, title, body, metric }]\`.
   - \`split_visual_right\` / \`split_visual_left\`: Crisp bullets paired with a bespoke \`render_chart\` quantitative chart, \`existing_asset\` chart, or editorial artwork.
   - \`full_visual_showcase\`: Center-stage 16:9 Nano Banana Pro conceptual diagram OR flagship \`render_chart\` (e.g., waterfall bridge or multi-series trend line) + dark takeaway banner. ALWAYS also provide 2–3 backup \`bullets\` or a crisp \`subtitle\` as safety content!
   - \`three_pillars\`: 3 elevated cards with numbered badges 01/02/03, sharp titles, concise insight, optional bottom metric tag.
   - \`comparison_table\`: Economist-style borderless data table (3–5 cols, **4–5 rich rows** with real metrics, set \`highlightColumn\` to spotlight the key column, AND ALWAYS include a crisp bottom \`callout\` takeaway!).
   - \`section_divider\`: Dramatic dark chapter break with full-bleed right dark-backdrop ambient artwork (\`aspectRatio: "3:4"\`, deep ${theme.darkBgHex} background — NO white/cream background!).
   - \`recommendations_roadmap\`: 3–4 phased timeline/pathway cards with phase, horizon, title, 2–3 crisp actions, impact badge.
   - \`closing_takeaways\`: Final slide with 3 decisive takeaways (paired automatically with clickable Verified Sources).
3. **ZERO WALLS OF TEXT, ZERO INVENTED NUMBERS & ZERO INTERNAL BRANDING**:
   - Bullets: max ${modeMeta.maxBulletsPerSlide} per slide; each bullet has a 2–4 word \`lead\` and ultra-tight \`body\` (<= ${modeMeta.maxBulletWords} words). Push nuance, scientific mechanisms, relatable examples, and caveats into \`speakerNotes\`!
   - EVERY statistic, percentage, dollar figure, or chart value MUST come directly from the verified research text above — NEVER fabricate numbers!
   - NEVER repeat the same headline statistic on two different slides.
   - NEVER put "Nano Banana", meta-commentary ("this slide shows", "in this deck"), or internal tool names in visible slide fields! Only put real external data citations (e.g., "Source: NOAA Global Monitoring Lab, 2026") in \`sourceNote\`.
4. **UNIFIED VISUAL ART BIBLE + ACCURATE DATA CHARTS**:
   - Author ONE \`visualArtBible\` (1–2 sentences) anchored in the theme art medium ("${artDir}"), palette harmony, and lighting style. ${theme.isDark ? `CRITICAL DARK-MODE THEME: ALL slides use deep dark surfaces (${theme.canvasBgHex} / ${theme.darkBgHex}) — NEVER request white, cream, or light paper backgrounds on ANY visual!` : `Do NOT lock \`visualArtBible\` to a white/cream background because dark cover/divider slides need rich dark ${theme.darkBgHex} backdrops while light slides use ${theme.canvasBgHex}!`}
   - Commission **${nanoTargetLabel}** (\`source: "generate_nano_banana"\`):
     * \`nano_banana_3\` for pure editorial/conceptual art ("zero text, zero letters, zero numbers, zero watermarks") matching the theme art medium. Use \`"3:4"\` on \`cover\` & \`section_divider\` (explicitly on a deep dark ${theme.darkBgHex} background!), \`"4:3"\` on split slides (subject filling 80–85% of frame on clean ${theme.canvasBgHex}).
     * \`nano_banana_pro\` for crisp conceptual diagrams (\`"16:9"\` on \`full_visual_showcase\`).
   - Include **${chartTargetLabel}** via \`source: "render_chart"\` + exact \`chartSpec\` (\`bar | horizontalBar | line | donut | waterfall\`, using ONLY verified numbers from the research content!):
     * For \`donut\` with \`unit: "%"\`, values MUST be whole percentages summing to ~100 (e.g., 60, 20, 10, 10 — NEVER 0.6, 0.2!).
     * For \`horizontalBar\` / \`bar\`, negative values (e.g. -18% GDP contraction) and positive values are BOTH supported cleanly — NEVER supply all zeros!
     * For \`waterfall\`, supply baseline (positive), intermediate deltas (negative for reductions, positive for additions), and final target/net bar with \`highlight: true\`.
5. **DETAILED PRESENTER SPEAKER NOTES**: Write natural, engaging, ready-to-deliver presenter talking points (3–5 full sentences, explaining the "why" and smooth transitions to the next slide) for EVERY single slide.${toneGuardrails}

Return ONLY valid JSON matching this schema:
{
  "deckTitle": "Concise presentation title",
  "deckSubtitle": "Compelling 1-line subtitle",
  "visualArtBible": "Unified 1-2 sentence visual direction (medium, palette, lighting — works on both dark ${theme.darkBgHex} and light ${theme.canvasBgHex} canvases)",
  "slides": [
    {
      "layout": "cover | executive_summary | big_stat_spotlight | two_column_contrast | quote_insight | two_by_two_matrix | process_chevron_flow | section_divider | split_visual_right | split_visual_left | full_visual_showcase | three_pillars | comparison_table | recommendations_roadmap | closing_takeaways",
      "beatName": "Exact beat name from the beat plan above",
      "purpose": "Concise 1-sentence communicative job of this slide in the arc",
      "intent": "Optional short rhetorical intent (e.g. quantify stakes, prove mechanism)",
      "expectedIntensity": 0.65,
      "expectedValence": "negative | neutral | positive",
      "eyebrow": "SHORT UPPERCASE TAG",
      "title": "Action headline stating the slide takeaway (<= 68 chars)",
      "subtitle": "Optional concise subheadline",
      "sectionNumber": "01",
      "callout": "Highlighted thesis or bottom synthesis takeaway",
      "bullets": [ { "lead": "Short Lead", "body": "Crisp point <= ${modeMeta.maxBulletWords} words." } ],
      "metrics": [ { "value": "427 ppm", "label": "Short Metric Label", "note": "Scope / year" } ],
      "pillars": [ { "number": "01", "title": "Pillar Title", "body": "Sharp 1-2 sentence insight.", "tag": "Key Impact" } ],
      "table": { "headers": ["Dimension", "Option A", "Option B"], "rows": [["Metric 1", "Val A", "Val B"], ["Metric 2", "Val A", "Val B"], ["Metric 3", "Val A", "Val B"], ["Metric 4", "Val A", "Val B"]], "highlightColumn": 2 },
      "roadmap": [ { "phase": "Phase 1", "horizon": "2025–2030", "title": "Foundation", "actions": ["Action 1", "Action 2"], "impact": "Expected outcome" } ],
      "contrast": {
        "leftTitle": "Baseline",
        "leftTag": "Historic",
        "leftPoints": [{ "lead": "Factor", "body": "Concise point." }],
        "rightTitle": "Current Reality",
        "rightTag": "Modern Driver",
        "rightPoints": [{ "lead": "Factor", "body": "Concise point." }]
      },
      "quote": { "quote": "High-impact synthesis insight or verified verbatim quote.", "attribution": "IPCC AR6 Synthesis Report", "role": "Key Scientific Finding", "context": "Optional brief context", "isVerbatimQuote": false },
      "matrix": {
        "xAxisLabel": "IMPLEMENTATION COMPLEXITY",
        "xLowLabel": "Low",
        "xHighLabel": "High",
        "yAxisLabel": "OVERALL IMPACT",
        "yLowLabel": "Low",
        "yHighLabel": "High",
        "highlightIndex": 1,
        "quadrants": [
          { "title": "Quick Wins", "body": "Immediate low-friction gains.", "tag": "Start Here" },
          { "title": "High-Leverage Core", "body": "Transformative primary pathway.", "tag": "Top Priority" },
          { "title": "Low Yield", "body": "Limited impact relative to effort.", "tag": "Low Yield" },
          { "title": "Long-Term Bets", "body": "Requires multi-decade scaling.", "tag": "Long-Term" }
        ]
      },
      "processSteps": [
        { "step": "01", "title": "Step One", "body": "Concise explanation.", "metric": "Key stat" },
        { "step": "02", "title": "Step Two", "body": "Concise explanation.", "metric": "Key stat" }
      ],
      "visual": {
        "source": "generate_nano_banana | render_chart | existing_asset",
        "existingAssetId": "fig-1",
        "modelTier": "nano_banana_3 | nano_banana_pro",
        "aspectRatio": "3:4 | 4:3 | 16:9",
        "prompt": "Detailed studio visual prompt...",
        "chartSpec": {
          "kind": "bar | horizontalBar | line | donut | waterfall",
          "title": "Short Chart Title",
          "subtitle": "Optional subtitle",
          "unit": "$ | % | Gt | ppm | °C",
          "points": [{ "label": "Baseline", "value": 50 }, { "label": "Clean Grid", "value": -18 }, { "label": "Target", "value": 32, "highlight": true }],
          "sourceNote": "Source: Authoritative Institution (Year)"
        },
        "caption": "Concise visual caption (optional)",
        "sourceNote": "Real external data source (omit for conceptual art)"
      },
      "speakerNotes": "Natural presenter talking points (3-5 full sentences)."
    }
  ]
}`;

  const maxOut = targetCount && targetCount >= 15 ? 32_768 : 16_384;
  const tryPlan = async (model: string) => {
    const res = await ai.models.generateContent({
      model,
      contents: prompt,
      config: { responseMimeType: "application/json", temperature: 0.35, maxOutputTokens: maxOut },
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

  const normalized = normalizeDeckStoryboard(
    {
      ...parsed,
      narrativeArcId: selectedArc.id,
      narrativeArcName: selectedArc.name,
      narrativeArcReasoning: arcSelection.reasoning,
      audiencePersona: persona.name,
      presentationGoal: arcSelection.goal,
    },
    report,
    style,
    deckMode,
    targetCount,
    tone,
    visualTheme,
  );

  // Backfill any missing per-slide beat metadata deterministically from the allocated arc beats
  const finalAssignments =
    normalized.slides.length === beatAssignments.length
      ? beatAssignments
      : assignBeatsToSlides(normalized.slides.length, selectedArc);
  normalized.slides.forEach((slide, idx) => {
    const assigned = finalAssignments[idx];
    if (!assigned) return;
    if (slide.beatIndex === undefined) slide.beatIndex = assigned.beatIndex;
    if (!slide.beatName) slide.beatName = assigned.beatName;
    if (!slide.purpose) slide.purpose = assigned.purpose;
    if (slide.expectedIntensity === undefined) slide.expectedIntensity = assigned.targetIntensity;
    if (!slide.expectedValence) slide.expectedValence = assigned.targetValence;
  });

  console.log(
    `[slides-studio] Storyboard planned: arc="${selectedArc.name}" (${arcSelection.source}), persona="${persona.id}", goal="${arcSelection.goal}", slides=${normalized.slides.length}`,
  );
  return normalized;
}

// ---- 4b. Two-Phase 6-Dimension Editorial Review → Surgical Slide Patch ----

interface EditorialReviewIssue {
  slideIndex: number;
  dimension: EditorialDimension;
  severity: "critical" | "major" | "minor";
  repairRequired: boolean;
  issue: string;
  fix: string;
}

interface StoryboardEditorialReview {
  dimensions: Record<EditorialDimension, { status: "pass" | "revise"; evidence: string }>;
  issues: EditorialReviewIssue[];
  repairSlideIndices: number[];
}

async function reviewPresentationStoryboard(
  ai: GoogleGenAI,
  draft: DeckStoryboard,
  report: WhitePaperReport,
  custom: StoryboardCustomization = {},
): Promise<StoryboardEditorialReview> {
  const paperNumbers = extractPaperNumbers(buildReportNumberSource(report));
  const copyLeaks = detectAudienceCopyLeaks(draft.slides);
  const ungrounded = findUngroundedSlideNumbers(draft.slides, paperNumbers);
  const timing = estimateDeckTiming(draft.slides);

  const deterministicIssues: EditorialReviewIssue[] = [];
  for (const leak of copyLeaks) {
    deterministicIssues.push({
      slideIndex: leak.slideIndex,
      dimension: "briefFit",
      severity: "critical",
      repairRequired: true,
      issue: `Audience-visible ${leak.field} leaks internal/meta copy ("${leak.matchedText}"): "${leak.excerpt}"`,
      fix: `Rewrite ${leak.field} into direct, audience-facing subject copy with zero meta-commentary, placeholders, or internal tool names.`,
    });
  }

  // Group ungrounded numbers by slideIndex so each flagged slide gets one crisp consolidated repair directive
  const ungroundedBySlide = new Map<number, string[]>();
  for (const finding of ungrounded) {
    const list = ungroundedBySlide.get(finding.slideIndex) || [];
    if (list.length < 4 && !list.includes(finding.token)) {
      list.push(finding.token);
      ungroundedBySlide.set(finding.slideIndex, list);
    }
  }
  for (const [slideIndex, tokens] of ungroundedBySlide) {
    deterministicIssues.push({
      slideIndex,
      dimension: "substance",
      severity: "major",
      repairRequired: true,
      issue: `Slide ${slideIndex + 1} contains numeric figure(s) not grounded in the research text: ${tokens.join(", ")}.`,
      fix: `Replace ungrounded figure(s) (${tokens.join(", ")}) with exact verified numbers from the source research, or express the point qualitatively without invented statistics.`,
    });
  }

  const defaultDims = Object.fromEntries(
    EDITORIAL_DIMENSIONS.map(d => [d, { status: "pass" as const, evidence: "No major issues flagged." }]),
  ) as Record<EditorialDimension, { status: "pass" | "revise"; evidence: string }>;

  const compactSlides = draft.slides.map((s, slideIndex) => ({
    slideIndex,
    slideNumber: slideIndex + 1,
    layout: s.layout,
    beatName: s.beatName,
    purpose: s.purpose,
    title: s.title,
    subtitle: s.subtitle,
    callout: s.callout,
    bullets: s.bullets,
    metrics: s.metrics,
    pillars: s.pillars,
    table: s.table ? { headers: s.table.headers, rowCount: s.table.rows.length } : undefined,
    contrast: s.contrast ? { leftTitle: s.contrast.leftTitle, leftTag: s.contrast.leftTag, rightTitle: s.contrast.rightTitle, rightTag: s.contrast.rightTag } : undefined,
    quote: s.quote,
    matrix: s.matrix ? { xAxisLabel: s.matrix.xAxisLabel, yAxisLabel: s.matrix.yAxisLabel, quadrantCount: s.matrix.quadrants.length } : undefined,
    processSteps: s.processSteps?.map(st => ({ step: st.step, title: st.title, metric: st.metric })),
    roadmap: s.roadmap?.map(r => ({ phase: r.phase, horizon: r.horizon, title: r.title })),
    visual: s.visual
      ? {
          source: s.visual.source,
          chartKind: s.visual.chartSpec?.kind,
          chartTitle: s.visual.chartSpec?.title,
          caption: s.visual.caption,
          sourceNote: s.visual.sourceNote,
        }
      : undefined,
    speakerNotesPreview: s.speakerNotes.slice(0, 260),
    estimatedSeconds: timing.perSlideSeconds[slideIndex],
  }));

  const modeMeta = SLIDE_DECK_MODE_META[draft.deckMode];
  const reviewPrompt = `You are a Principal Editorial Director auditing a draft Google Slides storyboard across 6 strict editorial dimensions:
- briefFit: Matches requested audience (${custom.audience || draft.audiencePersona || draft.audienceTone || "general"}), goal (${draft.presentationGoal || "inform"}), voice purity (zero corporate clichés in educational decks), and brief requirements.
- story: Reading titles 1..N tells a coherent, causal narrative following "${draft.narrativeArcName || "selected arc"}" with strong opening promise and closing insight.
- substance: Every slide earns its place with verified evidence, concrete mechanisms, explicit baselines/years, and accurate definitions (no fabricated quotes or unsupported stats).
- economy: Zero walls of text (<= ${modeMeta.maxBulletsPerSlide} crisp bullets, <= ${modeMeta.maxBulletWords} words/bullet), zero redundant title/subtitle/bullet repetition, zero repeated headline metrics across slides.
- visualPlan: Layouts match content shape, dark cover/divider prompts use dark backgrounds, tables have 4–5 rows + callout, pill tags <= 14 chars, and explanatory slides visibly illustrate their spoken point.
- delivery: Natural 3–5 sentence speakerNotes that add explanation/transitions (not reading slides back), balanced pacing (~${timing.totalMinutes} min estimated; dense slides: ${timing.denseSlideIndices.map(i => i + 1).join(", ") || "none"}).

${AUDIENCE_COPY_STANDARD}

${NARRATIVE_VISUAL_SUPPORT_STANDARD}

${DEFINITION_FIDELITY_STANDARD}

DRAFT STORYBOARD OUTLINE (${draft.slides.length} slides):
${JSON.stringify(compactSlides)}

GROUNDED RESEARCH EXCERPTS (WATERFILLED):
${waterfillMarkdownSections(report.markdown, 10_000)}

RULES:
- Flag ONLY genuine, concrete defects with exact 0-based \`slideIndex\` (0 to ${draft.slides.length - 1}).
- Set \`repairRequired: true\` ONLY for critical/major issues that materially hurt clarity, grounding, audience voice, visual support, or horizontal logic. Do NOT nitpick or invent quotas — passing a strong deck is encouraged!
- Return at most 8 actionable issues.

Return ONLY valid JSON:
{
  "dimensions": {
    "briefFit": { "status": "pass | revise", "evidence": "Concise evidence" },
    "story": { "status": "pass | revise", "evidence": "Concise evidence" },
    "substance": { "status": "pass | revise", "evidence": "Concise evidence" },
    "economy": { "status": "pass | revise", "evidence": "Concise evidence" },
    "visualPlan": { "status": "pass | revise", "evidence": "Concise evidence" },
    "delivery": { "status": "pass | revise", "evidence": "Concise evidence" }
  },
  "issues": [
    {
      "slideIndex": 2,
      "dimension": "briefFit | story | substance | economy | visualPlan | delivery",
      "severity": "critical | major | minor",
      "repairRequired": true,
      "issue": "Specific concrete defect on this slide",
      "fix": "Concrete surgical edit instruction for this slide"
    }
  ]
}`;

  const llmIssues: EditorialReviewIssue[] = [];
  const dimensions = { ...defaultDims };

  try {
    const res = await ai.models.generateContent({
      model: WHITEPAPER_FAST_MODEL,
      contents: reviewPrompt,
      config: {
        responseMimeType: "application/json",
        temperature: 0.15,
        maxOutputTokens: 4_096,
      },
    });
    const parsed = JSON.parse(cleanJsonString(res.text || "{}"));
    if (parsed?.dimensions && typeof parsed.dimensions === "object") {
      for (const dim of EDITORIAL_DIMENSIONS) {
        const entry = parsed.dimensions[dim];
        if (entry && typeof entry === "object") {
          dimensions[dim] = {
            status: entry.status === "revise" ? "revise" : "pass",
            evidence: stripMd(entry.evidence || "Reviewed.").slice(0, 220),
          };
        }
      }
    }
    if (Array.isArray(parsed?.issues)) {
      for (const rawIssue of parsed.issues.slice(0, 10)) {
        const slideIndex = Number(rawIssue?.slideIndex);
        if (!Number.isInteger(slideIndex) || slideIndex < 0 || slideIndex >= draft.slides.length) continue;
        const dim: EditorialDimension = (EDITORIAL_DIMENSIONS as readonly string[]).includes(rawIssue?.dimension)
          ? (rawIssue.dimension as EditorialDimension)
          : "economy";
        const severity: "critical" | "major" | "minor" =
          rawIssue?.severity === "critical" || rawIssue?.severity === "major" ? rawIssue.severity : "minor";
        const issueText = stripMd(rawIssue?.issue || "").slice(0, 240);
        const fixText = stripMd(rawIssue?.fix || "").slice(0, 260);
        if (!issueText || !fixText) continue;
        llmIssues.push({
          slideIndex,
          dimension: dim,
          severity,
          repairRequired: rawIssue?.repairRequired === true || severity === "critical",
          issue: issueText,
          fix: fixText,
        });
      }
    }
  } catch (err: any) {
    console.warn("[slides-studio] Editorial review LLM pass fell back to deterministic audit:", err?.message || err);
  }

  // Merge deterministic findings (always repairRequired) + LLM findings
  const mergedIssues = [...deterministicIssues, ...llmIssues];
  if (copyLeaks.length > 0) {
    dimensions.briefFit = {
      status: "revise",
      evidence: `${copyLeaks.length} audience-copy leak(s) detected deterministically.`,
    };
  }
  if (ungroundedBySlide.size > 0) {
    dimensions.substance = {
      status: "revise",
      evidence: `Ungrounded numeric token(s) detected on ${ungroundedBySlide.size} slide(s).`,
    };
  }

  // Prioritize slides with critical/major deterministic or LLM repairRequired findings (max 8 slides patched per pass)
  const priorityBySlide = new Map<number, number>();
  for (const item of mergedIssues) {
    if (!item.repairRequired) continue;
    const weight = item.severity === "critical" ? 3 : item.severity === "major" ? 2 : 1;
    priorityBySlide.set(item.slideIndex, (priorityBySlide.get(item.slideIndex) ?? 0) + weight);
  }
  const repairSlideIndices = Array.from(priorityBySlide.entries())
    .sort((a, b) => b[1] - a[1] || a[0] - b[0])
    .slice(0, 8)
    .map(([idx]) => idx)
    .sort((a, b) => a - b);

  return { dimensions, issues: mergedIssues, repairSlideIndices };
}

async function revisePresentationStoryboard(
  ai: GoogleGenAI,
  draft: DeckStoryboard,
  review: StoryboardEditorialReview,
  report: WhitePaperReport,
  style: ReportStyle,
  custom: StoryboardCustomization = {},
): Promise<DeckStoryboard> {
  if (review.repairSlideIndices.length === 0) {
    return draft;
  }

  const targetCount = clampTargetSlideCount(custom.targetSlideCount);
  const tone = draft.audienceTone || detectPresentationTone(custom.audience, custom.instructions, report.query || report.title, draft.deckMode);
  const modeMeta = SLIDE_DECK_MODE_META[draft.deckMode];
  const allowedIndices = new Set(review.repairSlideIndices);

  const deckOutline = draft.slides.map((s, idx) => ({
    slideIndex: idx,
    slideNumber: idx + 1,
    layout: s.layout,
    beatName: s.beatName,
    title: s.title,
  }));

  const flaggedPayload = review.repairSlideIndices.map(slideIndex => ({
    slideIndex,
    slideNumber: slideIndex + 1,
    currentSlide: draft.slides[slideIndex],
    requiredFixes: review.issues
      .filter(i => i.slideIndex === slideIndex && i.repairRequired)
      .map(i => ({ dimension: i.dimension, severity: i.severity, issue: i.issue, fix: i.fix })),
  }));

  const prompt = `You are a Principal Presentation Editor applying SURGICAL SLIDE-LEVEL REPAIRS to ONLY the flagged slides below.
Untouched slides, deck slide count (${draft.slides.length}), narrative arc ("${draft.narrativeArcName || "selected arc"}"), and Visual Art Bible MUST remain completely intact!

VISUAL ART BIBLE (KEEP COHESIVE):
${draft.visualArtBible}

DECK MODE & VOICE:
- Mode: ${modeMeta.name} (${draft.deckMode}) — max ${modeMeta.maxBulletsPerSlide} bullets/slide, max ${modeMeta.maxBulletWords} words/bullet
- Audience: ${custom.audience || draft.audiencePersona || tone} (Goal: ${draft.presentationGoal || "inform"})
- ${tone === "educational" ? "Strictly educational university-lecture voice — ZERO corporate buzzwords." : "Sharp publication-grade editorial tone."}

${AUDIENCE_COPY_STANDARD}

${DEFINITION_FIDELITY_STANDARD}

FULL DECK OUTLINE (FOR CONTINUITY & AVOIDING DUPLICATE LAYOUTS/STATS):
${JSON.stringify(deckOutline)}

FLAGGED SLIDES REQUIRING SURGICAL PATCHES (PATCH ONLY THESE slideIndex VALUES):
${JSON.stringify(flaggedPayload)}

VERIFIED RESEARCH CONTEXT (USE ONLY NUMBERS GROUNDED HERE):
${waterfillMarkdownSections(report.markdown, 14_000)}

RULES:
1. Return ONLY \`{ "changes": [ { "slideIndex": <int>, "slide": { ...complete repaired SlideSpec } } ] }\` for the flagged indices: [${review.repairSlideIndices.join(", ")}].
2. Keep slide 0 as \`cover\` and slide ${draft.slides.length - 1} as \`closing_takeaways\` if included.
3. Preserve valid \`visual\` blocks unless fixing a broken chart, missing visual support, or dark-background prompt. Never emit "Nano Banana" in captions/sourceNotes.
4. Preserve \`beatIndex\`, \`beatName\`, \`purpose\`, \`expectedIntensity\`, and \`expectedValence\` on every patched slide.
5. Every numeric statistic or chart value MUST match the verified research context above.

Return ONLY valid JSON:
{
  "changes": [
    {
      "slideIndex": 0,
      "slide": { ... }
    }
  ]
}`;

  const tryRevise = async (model: string) => {
    const res = await ai.models.generateContent({
      model,
      contents: prompt,
      config: {
        responseMimeType: "application/json",
        temperature: 0.2,
        maxOutputTokens: 16_384,
      },
    });
    return JSON.parse(cleanJsonString(res.text || "{}"));
  };

  let parsed: any = null;
  for (const model of [WHITEPAPER_AUTHOR_MODEL, WHITEPAPER_FAST_MODEL]) {
    try {
      parsed = await tryRevise(model);
      if (Array.isArray(parsed?.changes)) break;
    } catch (err: any) {
      console.warn(`[slides-studio] Surgical revision (${model}) failed:`, err?.message || err);
    }
  }

  if (!Array.isArray(parsed?.changes) || parsed.changes.length === 0) {
    return draft;
  }

  const mergedSlides = draft.slides.map(s => ({ ...s }));
  const seen = new Set<number>();
  let appliedCount = 0;

  for (const change of parsed.changes) {
    const idx = Number(change?.slideIndex);
    if (!Number.isInteger(idx) || !allowedIndices.has(idx) || seen.has(idx)) continue;
    const nextSlide = change?.slide;
    if (!nextSlide || typeof nextSlide !== "object") continue;
    const prev = mergedSlides[idx];
    // Preserve bookend layout invariants
    const safeLayout =
      idx === 0
        ? "cover"
        : idx === mergedSlides.length - 1
          ? "closing_takeaways"
          : nextSlide.layout || prev.layout;
    mergedSlides[idx] = {
      ...prev,
      ...nextSlide,
      layout: safeLayout,
      beatIndex: nextSlide.beatIndex ?? prev.beatIndex,
      beatName: nextSlide.beatName || prev.beatName,
      purpose: nextSlide.purpose || prev.purpose,
      expectedIntensity: nextSlide.expectedIntensity ?? prev.expectedIntensity,
      expectedValence: nextSlide.expectedValence || prev.expectedValence,
    };
    seen.add(idx);
    appliedCount += 1;
  }

  if (appliedCount === 0) return draft;

  return normalizeDeckStoryboard(
    {
      ...draft,
      slides: mergedSlides,
    },
    report,
    style,
    draft.deckMode,
    targetCount ?? draft.slides.length,
    tone,
    custom.visualTheme,
  );
}

/**
 * Pass 2: Two-Phase 6-Dimension Editorial Review → Surgical slideIndex-Patch Revision.
 * Replaces blind full-deck rewrites: audits briefFit/story/substance/economy/visualPlan/delivery
 * + deterministic copy-leak & numeric-grounding checks, then patches ONLY flagged slides.
 */
async function critiqueAndRefineStoryboard(
  ai: GoogleGenAI,
  draft: DeckStoryboard,
  report: WhitePaperReport,
  style: ReportStyle,
  custom: StoryboardCustomization = {},
): Promise<DeckStoryboard> {
  try {
    const review = await reviewPresentationStoryboard(ai, draft, report, custom);
    const revisedDims = EDITORIAL_DIMENSIONS.filter(d => review.dimensions[d]?.status === "revise");
    if (review.repairSlideIndices.length === 0) {
      console.log(
        `[slides-studio] Editorial review passed cleanly (6/6 dimensions, ${draft.slides.length} slides; ${draft.editorialScoreSummary || ""})`,
      );
      return draft;
    }

    const patched = await revisePresentationStoryboard(ai, draft, review, report, style, custom);
    console.log(
      `[slides-studio] Editorial review flagged [${revisedDims.join(", ") || "targeted"}] -> surgically patched ${review.repairSlideIndices.length}/${draft.slides.length} slide(s); ${patched.editorialScoreSummary || ""}`,
    );
    return patched;
  } catch (err: any) {
    console.warn("[slides-studio] Two-phase editorial review/revision skipped (keeping Pass 1 storyboard):", err?.message || err);
    return draft;
  }
}

/**
 * Iterative Conversational Refinement: surgically updates an existing DeckStoryboard
 * according to natural-language voice or text feedback (e.g., "Make slide 12 more visual",
 * "Add a slide on nuclear fusion after slide 18", "Simplify slide 6 and tighten speaker notes")
 * while keeping untouched slides, visual art bible, and audience voice cohesive!
 */
async function refinePresentationStoryboardWithGemini(
  ai: GoogleGenAI,
  existing: DeckStoryboard,
  report: WhitePaperReport,
  style: ReportStyle,
  refinementInstructions: string,
  custom: StoryboardCustomization = {},
): Promise<DeckStoryboard> {
  const dateCtx = getCurrentDateContext();
  const tone = existing.audienceTone || detectPresentationTone(custom.audience, custom.instructions, report.query || report.title, existing.deckMode);
  const explicitTarget = clampTargetSlideCount(custom.targetSlideCount);

  const indexedExisting = {
    ...existing,
    slides: existing.slides.map((s, idx) => ({ slideNumber: idx + 1, ...s })),
  };

  const themeArtNote = custom.visualTheme
    ? `\n6. **Visual Theme Art Direction (${custom.visualTheme.name})**: Ensure \`visualArtBible\` and any new/updated Nano Banana image prompts follow this medium: ${custom.visualTheme.slidesArtDirection}${custom.visualTheme.isDark ? ` (DARK MODE canvas ${custom.visualTheme.canvasBgHex} / ${custom.visualTheme.darkBgHex} — never request white/cream backgrounds).` : ""}`
    : "";

  const prompt = `You are a Principal Presentation Editor applying SURGICAL ITERATIVE REFINEMENTS to an existing Google Slides storyboard (${dateCtx.fullDate}).

USER'S REFINEMENT REQUEST (EXECUTE EVERY SINGLE CHANGE ACCURATELY):
"${refinementInstructions}"

RULES:
1. **Surgical Fidelity**: Preserve slides the user did NOT ask to change! Apply the user's requested edits cleanly (splitting dense slides, converting text slides into charts/visuals, adding new slides at the requested position, updating tone/data, tightening bullets, or revising speaker notes).
2. **Slide Count**: ${explicitTarget ? `Target EXACTLY ${explicitTarget} slides.` : "Keep the deck length natural for the requested additions/removals (within 5–30 slides, keeping Slide 1 as `cover` and final slide as `closing_takeaways`)."}
3. **15-Layout Toolkit & Zero Broken Charts**: Follow the exact same JSON schema and rules — zero consecutive duplicate layouts, <= 3 \`section_divider\` slides, pill tags <= 14 chars, 4–5 rows on \`comparison_table\` with a bottom \`callout\`, dark background prompts on \`cover\`/\`section_divider\`, whole percentages on \`donut\`, non-zero values on every \`render_chart\`, and ZERO "Nano Banana" branding or meta-commentary ("this slide shows") in visible copy.
4. **Audience Voice (${tone})**: ${tone === "educational" ? "Keep clear, factual, engaging university-lecture tone with ZERO corporate jargon." : "Keep sharp executive publication tone."}
5. **Fresh Grounded Evidence**: Incorporate ONLY verified facts and numbers from the research context below wherever the user asked for new topics, comparisons, or updated metrics.${themeArtNote}

EXISTING STORYBOARD JSON (1-based \`slideNumber\` matches what the user sees in Google Slides):
${JSON.stringify(indexedExisting).slice(0, 32_000)}

GROUNDED RESEARCH CONTEXT & LATEST SUPPLEMENTAL FINDINGS (WATERFILLED):
${waterfillMarkdownSections(report.markdown, 16_000)}

Return ONLY the complete updated storyboard as valid JSON matching the exact same schema (omit the helper \`slideNumber\` field).`;

  const maxOut = Math.max(existing.slides.length, explicitTarget ?? 12) >= 15 ? 32_768 : 16_384;
  for (const model of [WHITEPAPER_AUTHOR_MODEL, WHITEPAPER_FAST_MODEL]) {
    try {
      const res = await ai.models.generateContent({
        model,
        contents: prompt,
        config: { responseMimeType: "application/json", temperature: 0.25, maxOutputTokens: maxOut },
      });
      const parsed = JSON.parse(cleanJsonString(res.text || "{}"));
      if (Array.isArray(parsed?.slides) && parsed.slides.length >= 4) {
        const nextCount = explicitTarget ?? Math.min(30, Math.max(5, parsed.slides.length));
        return normalizeDeckStoryboard(
          {
            ...parsed,
            narrativeArcId: parsed.narrativeArcId || existing.narrativeArcId,
            narrativeArcName: parsed.narrativeArcName || existing.narrativeArcName,
            narrativeArcReasoning: parsed.narrativeArcReasoning || existing.narrativeArcReasoning,
            audiencePersona: parsed.audiencePersona || existing.audiencePersona,
            presentationGoal: parsed.presentationGoal || existing.presentationGoal,
          },
          report,
          style,
          existing.deckMode,
          nextCount,
          tone,
          custom.visualTheme,
        );
      }
    } catch (err: any) {
      console.warn(`[slides-studio] Refinement architect ${model} failed:`, err?.message || err);
    }
  }
  return existing;
}

// ---- 5. Stage 2: Parallel Nano Banana Visual Studio + 2400px SVG Charts ----

function adaptChartSvgForDarkTheme(svgStr: string, visualTheme: VisualThemeDefinition): string {
  const basePal = REPORT_STYLE_PALETTES.technical;
  const darkGridHex = mixWithWhiteHex(visualTheme.surfaceBgHex, 0.86);
  const replacements: Array<[string, string]> = [
    [basePal.title, visualTheme.inkHex],
    [basePal.axis, visualTheme.inkHex],
    [basePal.subtitle, visualTheme.mutedInkHex],
    [basePal.muted, visualTheme.mutedInkHex],
    [basePal.grid, darkGridHex],
    [basePal.border, darkGridHex],
    ["#B91C1C", "#F87171"],
    ["#991B1B", "#F87171"],
  ];
  let out = svgStr;
  for (const [from, to] of replacements) {
    out = out.split(`"${from}"`).join(`"${to}"`);
  }
  return out;
}

async function materializeSlideImages(opts: {
  ai: GoogleGenAI;
  store: DataStore;
  userId: string;
  report: WhitePaperReport;
  storyboard: DeckStoryboard;
  style: ReportStyle;
  brandKit?: BrandKit;
  visualTheme?: VisualThemeDefinition;
  theme?: SlideTheme;
  publicBaseUrl: string;
  onVisualProgress?: (done: number, total: number, label: string) => Promise<void>;
}): Promise<{ imagesBySlideId: Map<string, MaterializedSlideImage>; createdTokens: string[] }> {
  const { ai, store, userId, report, storyboard, style, brandKit, visualTheme, publicBaseUrl, onVisualProgress } = opts;
  const visualSlides = storyboard.slides.filter(s => Boolean(s.visual));
  const imagesBySlideId = new Map<string, MaterializedSlideImage>();
  const createdTokens: string[] = [];
  if (!visualSlides.length) return { imagesBySlideId, createdTokens };

  const theme = opts.theme || getSlideTheme(style, brandKit, visualTheme?.id);
  const activeVisualTheme = theme.visualThemeId ? (visualTheme || getVisualThemeById(theme.visualThemeId)) : undefined;
  const artDir = activeVisualTheme ? activeVisualTheme.slidesArtDirection : styleArtDirection(style);
  const chartBrandKit: BrandKit | undefined = activeVisualTheme
    ? {
        enabled: true,
        brandName: activeVisualTheme.name,
        primaryHex: theme.accentHex,
        secondaryHex: ensureAccessibleColorOnBg(activeVisualTheme.secondaryHex, theme.canvasBgHex, 3.8),
        canvasHex: theme.canvasBgHex,
      }
    : brandKit;
  let completed = 0;
  const expiresAt = Date.now() + 15 * 60 * 1000;

  await Promise.all(
    visualSlides.map(async (slide, idx) => {
      const directive = slide.visual!;
      try {
        let finalData: Buffer | null = null;
        let finalMime = "image/jpeg";
        let finalFileName = `${slide.id}-visual.jpg`;
        let generatedByNanoBanana = false;
        let borderless = false;
        let transparentCutout = false;
        let caption = directive.caption;
        let sourceNote = directive.sourceNote;

        // Path A: On-demand bespoke vector SVG chart -> 2400px theme-matched borderless PNG
        // Omit redundant Google Slides caption/source band because the SVG chart already renders its own title, subtitle, and source footer!
        if (directive.source === "render_chart" && directive.chartSpec) {
          const rawSvgStr = renderPublicationChartSVG(
            directive.chartSpec,
            theme.isDark ? "technical" : style,
            {
              canvasBgHex: theme.canvasBgHex,
              borderless: true,
              showTopRule: false,
              brandKit: chartBrandKit,
            },
          );
          const svgStr = theme.isDark && activeVisualTheme
            ? adaptChartSvgForDarkTheme(rawSvgStr, activeVisualTheme)
            : rawSvgStr;
          const png = await rasterizeSvgToPng(Buffer.from(svgStr, "utf8"), 2400);
          if (png && png.length > 500) {
            finalData = png;
            finalMime = "image/png";
            finalFileName = `${slide.id}-chart-${slugifyTitle(directive.chartSpec.title).slice(0, 24)}.png`;
            borderless = true;
            caption = undefined;
            sourceNote = undefined;
          }
        }

        // Exact full-bleed pixel targets for edge-to-edge cover (344x405pt) and divider (324x400pt) panels
        const coverTarget = slide.layout === "cover"
          ? { widthPx: 1376, heightPx: 1620 }
          : slide.layout === "section_divider"
            ? { widthPx: 1296, heightPx: 1600 }
            : undefined;

        // Path B: Reuse pre-existing white paper chart/visual asset (2400px PNG if SVG; cover-cropped if full-bleed)
        if (!finalData && directive.source === "existing_asset" && directive.existingAssetId) {
          const meta = report.assets.find(a => a.id === directive.existingAssetId);
          const rawBlob = await store.getWhitePaperAssetBlob(userId, report.id, directive.existingAssetId);
          if (rawBlob) {
            const isSvg = rawBlob.mimeType.toLowerCase().includes("svg") || rawBlob.fileName.toLowerCase().endsWith(".svg");
            const optimized = await optimizeSlideImageBlob(rawBlob, 2400, isSvg ? undefined : coverTarget);
            if (optimized) {
              finalData = optimized.data;
              finalMime = optimized.mimeType;
              finalFileName = optimized.fileName;
              borderless = isSvg;
              caption = caption || meta?.caption || meta?.title;
              sourceNote = sourceNote || meta?.sourceNote;
            }
          }
        }

        // Path C: Generate fresh bespoke visual via Nano Banana 3 / Nano Banana Pro using the Visual Art Bible
        if (!finalData) {
          const isDarkFeatureLayout = slide.layout === "cover" || slide.layout === "section_divider" || slide.layout === "quote_insight";
          const isDarkCanvas = Boolean(theme.isDark) || isDarkFeatureLayout;
          const targetBgHex = isDarkFeatureLayout ? theme.darkBgHex : theme.canvasBgHex;
          const preferredModel = directive.modelTier === "nano_banana_pro"
            ? WHITEPAPER_DIAGRAM_MODEL
            : WHITEPAPER_IMAGE_MODEL;
          const aspectRatio = directive.aspectRatio
            || (slide.layout === "cover" || slide.layout === "section_divider"
              ? "3:4"
              : slide.layout === "full_visual_showcase"
                ? "16:9"
                : "4:3");

          const basePrompt = directive.prompt
            || `Presentation visual illustrating "${slide.title}" in the context of "${storyboard.deckTitle}".`;
          const themeArtCue = activeVisualTheme
            ? isDarkFeatureLayout && !activeVisualTheme.isDark
              ? `THEME ART MEDIUM (ADAPTED TO SOLID DARK ${theme.darkBgHex} BACKGROUND): ${activeVisualTheme.slidesArtDirection}`
              : `THEME ART MEDIUM: ${activeVisualTheme.slidesArtDirection}`
            : isDarkCanvas
              ? ""
              : artDir;

          const useTransparentCutout = shouldUseTransparentSlideCutout({
            layout: slide.layout,
            preferredModel,
            hasChartSpec: Boolean(directive.chartSpec),
            prompt: basePrompt,
          });

          let gen: { data: Buffer; mimeType: string };
          let preserveAlpha = false;

          if (useTransparentCutout) {
            const cutoutPrompt = [
              `ISOLATED FOCAL VISUAL ON COMPLETELY TRANSPARENT BACKGROUND: Create a clean, high-craft editorial object, sculptural metaphor, or crisp conceptual illustration floating freely with zero rectangular frame, zero card border, zero background wall/paper, and zero cast floor shadow on the background. Crisp silhouette edges so it floats natively over a ${isDarkCanvas ? "dark" : "light"} slide canvas with ${theme.accentHex} accents. ZERO text, ZERO letters, ZERO numbers, ZERO watermarks.`,
              basePrompt,
              `UNIFIED VISUAL ART BIBLE: ${storyboard.visualArtBible}`,
              themeArtCue,
            ].filter(Boolean).join(" ");

            gen = await generateImageWithGoogleModel(
              ai,
              cutoutPrompt,
              WHITEPAPER_IMAGE_MODEL,
              aspectRatio,
              "2K",
              { background: "TRANSPARENT", outputMimeType: "image/png" },
            );

            try {
              const targetDims = getCutoutTargetDims(aspectRatio);
              const cleaned = await cleanRgbaPngBuffer(gen.data, {
                width: targetDims.width,
                height: targetDims.height,
                alphaFloor: 24,
              });
              if (cleaned.transparentPct >= 20 && cleaned.solidPct >= 4) {
                gen = { data: cleaned.data, mimeType: "image/png" };
                preserveAlpha = true;
              } else {
                console.warn(
                  `[slides-studio] Transparent cutout alpha below threshold on ${slide.id} (transparent=${cleaned.transparentPct}%, solid=${cleaned.solidPct}%); falling back cleanly to opaque visual.`,
                );
              }
            } catch (cleanErr: any) {
              console.warn(
                `[slides-studio] Transparent cutout RGBA cleaning skipped on ${slide.id}; using opaque visual:`,
                String(cleanErr?.message || cleanErr).slice(0, 140),
              );
            }
          } else {
            // Put canvas background rule FIRST so it overrides any conflicting paper cues in prompts!
            const bgMatchHint = isDarkCanvas
              ? `CRITICAL BACKGROUND REQUIREMENT: Seamless dark-mode editorial artwork on a DEEP SOLID DARK ${targetBgHex} background edge-to-edge — NEVER use a white, cream, beige, or light paper background, and NO borders or frames. Luminous ${theme.accentHex} accents emerging from deep dark atmospheric space.`
              : preferredModel === WHITEPAPER_DIAGRAM_MODEL
                ? `Clean publication-grade conceptual diagram on a flat solid ${targetBgHex} background filling 85% of the frame boldly (no tiny floating icon, no outer card frame); crisp minimal labels (1-3 words max per node), high contrast.`
                : `Bold seamless editorial illustration filling 80–85% of the frame on a clean solid ${targetBgHex} background with refined ${theme.accentHex} accents; NO outer box or border, ZERO text, ZERO letters, ZERO numbers, ZERO watermarks.`;
            const visualPrompt = [
              bgMatchHint,
              basePrompt,
              `UNIFIED VISUAL ART BIBLE: ${storyboard.visualArtBible}`,
              themeArtCue,
            ].filter(Boolean).join(" ");

            try {
              gen = await generateImageWithGoogleModel(ai, visualPrompt, preferredModel, aspectRatio);
            } catch (primaryErr: any) {
              if (preferredModel !== WHITEPAPER_IMAGE_MODEL) {
                console.warn(`[slides-studio] Diagram model failed on ${slide.id}, retrying with ${WHITEPAPER_IMAGE_MODEL}:`, primaryErr?.message || primaryErr);
                gen = await generateImageWithGoogleModel(ai, visualPrompt, WHITEPAPER_IMAGE_MODEL, aspectRatio);
              } else {
                throw primaryErr;
              }
            }
          }

          const ext = preserveAlpha
            ? "png"
            : gen.mimeType.includes("jpeg") || gen.mimeType.includes("jpg")
              ? "jpg"
              : gen.mimeType.includes("webp")
                ? "webp"
                : "png";
          const optimized = await optimizeSlideImageBlob(
            {
              assetId: `slide-vis-${idx + 1}`,
              fileName: `slide-${idx + 1}-${slugifyTitle(slide.title).slice(0, 28)}.${ext}`,
              mimeType: preserveAlpha ? "image/png" : gen.mimeType,
              data: gen.data,
            },
            2400,
            preserveAlpha ? undefined : coverTarget,
            { preserveAlpha },
          );
          if (optimized) {
            finalData = optimized.data;
            finalMime = optimized.mimeType;
            finalFileName = optimized.fileName;
            generatedByNanoBanana = true;
            transparentCutout = preserveAlpha;
            borderless = preserveAlpha ? true : !isDarkFeatureLayout;
            // Never leak internal tool/model names ("Visual: Nano Banana Studio") into slide captions
            if (sourceNote && /nano\s*banana/i.test(sourceNote)) {
              sourceNote = undefined;
            }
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
            borderless,
            ...(transparentCutout ? { transparentCutout: true } : {}),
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
  slideTextRegistry: Map<string, SlideTextTrackEntry>;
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

function isNumericCellValue(raw: string): boolean {
  const s = sanitizeSlideText(raw);
  if (!s || s === "—" || s === "-" || s === "N/A") return false;
  return /^[~≈<>±+\-$€£¥]*\d[\d,.\-/–—]*\s*(?:%|x|X|ms|s|min|hr|hrs|mo|yr|yrs|K|M|B|T|GB|TB|Wh\/kg|kWh|\/M|\/mo|\/yr|bps|pt|pts)?$/i.test(s);
}

export function buildSlidesApiRequests(opts: {
  storyboard: DeckStoryboard;
  theme: SlideTheme;
  imagesBySlideId: Map<string, MaterializedSlideImage>;
  sources: Array<{ uri: string; title: string }>;
  dateLabel: string;
  initialSlideIdToDelete?: string;
  slideIdsToDelete?: string[];
  idPrefix?: string;
  brandName?: string;
  brandLogoUrl?: string;
}): BuiltSlideRequests {
  const {
    storyboard,
    theme,
    imagesBySlideId,
    sources,
    dateLabel,
    initialSlideIdToDelete,
    slideIdsToDelete,
    idPrefix,
    brandName,
    brandLogoUrl,
  } = opts;
  const colophonBrand = (brandName || "MEEKER RESEARCH").toUpperCase().slice(0, 40);
  const reqs: Array<Record<string, unknown>> = [];
  const imageRequests: Array<{ slideId: string; objectId: string; request: Record<string, unknown> }> = [];
  const slideTextRegistry = new Map<string, SlideTextTrackEntry>();
  let counter = 0;
  const revPrefix = idPrefix ? `${idPrefix.replace(/[^a-zA-Z0-9_]/g, "").slice(0, 8)}_` : "";

  const nextId = (prefix: string): string => {
    counter++;
    const clean = prefix.replace(/[^a-zA-Z0-9_]/g, "").slice(0, 12) || "el";
    return `${revPrefix}${clean}_${String(counter).padStart(4, "0")}`;
  };

  const ensureTrack = (slideId: string, layout: SlideLayoutKind): SlideTextTrackEntry => {
    let entry = slideTextRegistry.get(slideId);
    if (!entry) {
      entry = { slideId, layout, titleIds: [], bodyIds: [], tableIds: [] };
      slideTextRegistry.set(slideId, entry);
    }
    return entry;
  };
  let currentLayout: SlideLayoutKind = "cover";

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
    shapeType: "RECTANGLE" | "ROUND_RECTANGLE" | "ELLIPSE" | "TEXT_BOX" | "CHEVRON",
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
        weight: pt(styleOpts.borderWeight ?? 0.75),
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

  /**
   * Renders a modern borderless elevated surface using a subtle canvas-blended faux-elevation
   * under-layer (Google Slides API v1 `ShapeProperties.shadow` is read-only) plus an optional
   * cleanly inset rounded accent pill (never a square strip poking past rounded corners!).
   */
  const addElevatedCard = (
    slideId: string,
    x: number,
    y: number,
    w: number,
    h: number,
    opts?: {
      fill?: RgbColor;
      borderColor?: RgbColor;
      accentTop?: RgbColor;
      accentLeft?: RgbColor;
      shadow?: boolean;
    },
  ) => {
    if (opts?.shadow !== false) {
      addShape(slideId, "ROUND_RECTANGLE", x + 1.5, y + 2.5, w, h, {
        fill: theme.cardShadow,
      });
    }
    const resolvedBorder = opts?.borderColor ?? (theme.isDark ? theme.cardBorder : undefined);
    addShape(slideId, "ROUND_RECTANGLE", x, y, w, h, {
      fill: opts?.fill || theme.cardBg,
      borderColor: resolvedBorder,
      borderWeight: resolvedBorder ? 0.65 : undefined,
    });
    if (opts?.accentTop) {
      addShape(slideId, "ROUND_RECTANGLE", x + 14, y + 10, Math.min(42, Math.max(24, w * 0.2)), 3.5, {
        fill: opts.accentTop,
      });
    }
    if (opts?.accentLeft) {
      addShape(slideId, "ROUND_RECTANGLE", x + 10, y + 12, 3.5, Math.max(18, h - 24), {
        fill: opts.accentLeft,
      });
    }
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
      minFontSize?: number;
      autoFit?: boolean;
      allowTruncate?: boolean;
      color: RgbColor;
      italic?: boolean;
      align?: "START" | "CENTER" | "END";
      valign?: "TOP" | "MIDDLE" | "BOTTOM";
      lineSpacing?: number;
      spaceBelow?: number;
      fill?: RgbColor;
      fillAlpha?: number;
      borderColor?: RgbColor;
      shapeType?: "TEXT_BOX" | "ROUND_RECTANGLE" | "RECTANGLE" | "CHEVRON" | "ELLIPSE";
      trackRole?: "title" | "body" | "none";
      layoutForTrack?: SlideLayoutKind;
    },
  ): string | null => {
    const rawClean = sanitizeSlideText(textRaw);
    if (!rawClean) return null;
    const fontFamily = opts.fontFamily || theme.bodyFont;
    const weight = opts.weight || 400;
    const shapeType = opts.shapeType || "TEXT_BOX";
    const fitted = opts.autoFit === false
      ? {
          text: rawClean,
          fontSize: opts.fontSize,
          lineSpacing: opts.lineSpacing ?? 116,
        }
      : fitTextToBox(rawClean, w, h, {
          fontSize: opts.fontSize,
          minFontSize: opts.minFontSize,
          lineSpacing: opts.lineSpacing ?? 116,
          fontFamily,
          weight,
          shapeType,
          spaceBelow: opts.spaceBelow,
          allowTruncate: opts.allowTruncate,
        });
    const text = fitted.text;
    const finalFontSize = fitted.fontSize;
    const lineSpacing = fitted.lineSpacing;

    const id = addShape(slideId, shapeType, x, y, w, h, {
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
            fontFamily,
            weight,
          },
          fontSize: pt(finalFontSize),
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
          lineSpacing,
          ...(opts.spaceBelow !== undefined ? { spaceBelow: pt(opts.spaceBelow) } : {}),
        },
        fields: opts.spaceBelow !== undefined ? "alignment,lineSpacing,spaceBelow" : "alignment,lineSpacing",
      },
    });
    const trackLayout = opts.layoutForTrack || currentLayout;
    if (opts.trackRole !== "none") {
      const role: "title" | "body" | null = opts.trackRole
        ?? (finalFontSize >= 17 && h >= 32 ? "title" : finalFontSize >= 9 && h >= 22 ? "body" : null);
      if (role) {
        const entry = ensureTrack(slideId, trackLayout);
        if (role === "title") {
          entry.titleIds.push({ id, fontSize: finalFontSize });
        } else {
          entry.bodyIds.push({ id, fontSize: finalFontSize, lineSpacing });
        }
      }
    }
    return id;
  };

  /**
   * Projection-grade bullets with native Google Slides hanging indentation
   * (`indentStart: 13pt, indentFirstLine: 0pt`) and deterministic box-height fitting
   * so wrapped bullets NEVER collide with callouts, cards, or slide footers.
   */
  const addStyledBullets = (
    slideId: string,
    layout: SlideLayoutKind,
    bullets: SlideBullet[],
    x: number,
    y: number,
    w: number,
    h: number,
    opts: {
      dark?: boolean;
      fontSize?: number;
      minFontSize?: number;
      accentColor?: RgbColor;
      spaceBelow?: number;
      lineSpacing?: number;
    } = {},
  ) => {
    const initialValid = bullets.filter(b => sanitizeSlideText(b.lead) || sanitizeSlideText(b.body));
    if (!initialValid.length) return;
    const fitted = fitBulletsToBox(initialValid, w, h, {
      fontFamily: theme.bodyFont,
      fontSize: opts.fontSize ?? (initialValid.length >= 4 ? 12.0 : 13.0),
      minFontSize: opts.minFontSize ?? (w < 180 ? 8.2 : 9.0),
      lineSpacing: opts.lineSpacing ?? 122,
      spaceBelow: opts.spaceBelow ?? (initialValid.length >= 4 ? 9.5 : 12),
    });
    const valid = fitted.bullets;
    if (!valid.length) return;

    const id = addShape(slideId, "TEXT_BOX", x, y, w, h, { contentAlignment: "TOP" });

    const accent = opts.accentColor || (opts.dark ? theme.accentOnDark : theme.accent);
    const bodyColor = opts.dark ? theme.inkOnDark : theme.ink;
    const mutedBody = opts.dark ? theme.inkMutedOnDark : theme.inkMuted;
    const fontSize = fitted.fontSize;
    const lineSpacing = fitted.lineSpacing;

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
      cursor += line.length + 1;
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
          indentStart: pt(13),
          indentFirstLine: pt(0),
          lineSpacing,
          spaceBelow: pt(fitted.spaceBelow),
        },
        fields: "alignment,indentStart,indentFirstLine,lineSpacing,spaceBelow",
      },
    });

    ensureTrack(slideId, layout).bodyIds.push({ id, fontSize, lineSpacing });
  };

  const splitBulletTypography = (bullets: SlideBullet[], hasCallout: boolean) => {
    const totalChars = bullets.reduce(
      (sum, b) => sum + sanitizeSlideText(b.lead).length + sanitizeSlideText(b.body).length,
      0,
    );
    if (hasCallout && (bullets.length >= 4 || totalChars > 260)) {
      return { fontSize: 10.6, spaceBelow: 6.5, lineSpacing: 116 };
    }
    if (hasCallout && bullets.length >= 3 && totalChars > 200) {
      return { fontSize: 11.4, spaceBelow: 8, lineSpacing: 120 };
    }
    if (!hasCallout && bullets.length >= 4 && totalChars > 320) {
      return { fontSize: 11.4, spaceBelow: 8.5, lineSpacing: 120 };
    }
    return { fontSize: bullets.length <= 3 ? 12.8 : 11.8, spaceBelow: bullets.length <= 3 ? 12 : 9, lineSpacing: 124 };
  };

  const addSlideHeader = (slideId: string, slide: SlideSpec, opts?: { maxWidth?: number; compact?: boolean }) => {
    const w = opts?.maxWidth ?? CONTENT_WIDTH;
    const eyebrowY = opts?.compact ? 15 : 19;
    const titleY = opts?.compact ? 30 : 35;
    const titleH = opts?.compact ? 40 : 50;
    const titleSize = slide.title.length > 92 ? 17 : slide.title.length > 72 ? 19.5 : slide.title.length > 52 ? 22 : 24.5;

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
      lineSpacing: 110,
      trackRole: "title",
      layoutForTrack: slide.layout,
    });
    // Sleek editorial hairline divider
    const ruleY = opts?.compact ? 73 : 88;
    addShape(slideId, "ROUND_RECTANGLE", MARGIN_X, ruleY, 44, 2.5, { fill: theme.accent });
    addShape(slideId, "RECTANGLE", MARGIN_X + 50, ruleY + 0.9, w - 50, 0.65, { fill: theme.cardBorder });
  };

  const addSlideFooter = (slideId: string, slideNum: number, totalSlides: number, dark = false) => {
    const footerY = SLIDE_HEIGHT_PT - 21;
    const textColor = dark ? theme.inkMutedOnDark : theme.inkMuted;
    if (!dark) {
      addShape(slideId, "RECTANGLE", MARGIN_X, footerY - 4, CONTENT_WIDTH, 0.5, { fill: theme.cardBorder });
    }
    const shortDeckTitle = storyboard.deckTitle.length > 64
      ? `${storyboard.deckTitle.slice(0, 61)}…`
      : storyboard.deckTitle;
    addText(slideId, `${colophonBrand}  ·  ${shortDeckTitle}`, MARGIN_X, footerY, 520, 14, {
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

  /**
   * Renders a visual directly on the canvas (borderless for canvas-matched charts & illustrations)
   * or inside a subtle elevated matte card when needed — eliminating the clunky "picture-in-a-box" feel.
   */
  const estimatePillWidth = (
    label: string,
    fontSize: number,
    fontFamily: string,
    minW: number,
    maxW: number,
  ): number => {
    const clean = sanitizeSlideText(label);
    const ratio = estimateCharWidthRatio(fontFamily, 700, clean);
    // 22pt accounts for Google Slides' 14.4pt L/R shape inset + crisp pill side margins
    const needed = Math.ceil(clean.length * fontSize * ratio + 22);
    return Math.max(minW, Math.min(maxW, needed));
  };

  /**
   * Draws a badge shape (ROUND_RECTANGLE or ELLIPSE) with a centered, wider transparent TEXT_BOX
   * overlay so compact 2-char labels ("VS", "01", "02", "03") NEVER wrap vertically from Slides'
   * hidden 7.2pt left/right shape insets!
   */
  const addOverlayBadge = (
    slideId: string,
    label: string,
    x: number,
    y: number,
    w: number,
    h: number,
    opts: {
      shapeType: "ROUND_RECTANGLE" | "ELLIPSE";
      fill: RgbColor;
      color: RgbColor;
      fontSize: number;
      fontFamily?: string;
    },
  ) => {
    addShape(slideId, opts.shapeType, x, y, w, h, { fill: opts.fill });
    const overlayW = Math.max(w + 18, 48);
    const overlayX = x + (w - overlayW) / 2;
    addText(slideId, label, overlayX, y, overlayW, h, {
      fontFamily: opts.fontFamily || theme.monoFont,
      weight: 700,
      fontSize: opts.fontSize,
      autoFit: false,
      color: opts.color,
      shapeType: "TEXT_BOX",
      align: "CENTER",
      valign: "MIDDLE",
      lineSpacing: 100,
      trackRole: "none",
    });
  };

  const addVisual = (
    slideId: string,
    img: MaterializedSlideImage | undefined,
    frame: { x: number; y: number; w: number; h: number },
    opts?: { fullBleed?: boolean; darkFrame?: boolean; showCaption?: boolean; pad?: number },
  ) => {
    if (!img) return;
    const showCaption = !opts?.fullBleed && opts?.showCaption !== false && Boolean(img.caption || img.sourceNote);
    const captionBandH = showCaption ? 28 : 0;

    if (opts?.fullBleed) {
      // Images materialized for cover/section_divider are pre-cropped via ffmpeg to the exact panel ratio;
      // use exact edge-to-edge frame when ratio matches within 5%, else aspect-fit safely.
      const imgRatio = Math.max(1, img.width) / Math.max(1, img.height);
      const frameRatio = frame.w / frame.h;
      const box = Math.abs(imgRatio - frameRatio) / frameRatio <= 0.05
        ? frame
        : fitBoxToAspect(frame, img.width, img.height);
      const imgId = nextId("img");
      imageRequests.push({
        slideId,
        objectId: imgId,
        request: {
          createImage: {
            objectId: imgId,
            url: img.url,
            elementProperties: elemProps(slideId, box.x, box.y, box.w, box.h),
          },
        },
      });
      return;
    }

    const useBorderless = Boolean(img.transparentCutout) || (Boolean(img.borderless) && !opts?.darkFrame);
    const pad = useBorderless ? 2 : (opts?.pad ?? 8);

    if (!useBorderless) {
      if (opts?.darkFrame) {
        addShape(slideId, "ROUND_RECTANGLE", frame.x, frame.y, frame.w, frame.h, {
          fill: theme.darkSurface,
        });
      } else {
        addElevatedCard(slideId, frame.x, frame.y, frame.w, frame.h);
      }
    }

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

    if (showCaption) {
      const capText = [img.caption, img.sourceNote].filter(Boolean).join("  ·  ").slice(0, 140);
      addText(slideId, capText, frame.x + 6, frame.y + frame.h - captionBandH + 2, frame.w - 12, captionBandH - 2, {
        fontFamily: theme.bodyFont,
        weight: 400,
        fontSize: 8.4,
        italic: true,
        color: opts?.darkFrame ? theme.inkMutedOnDark : theme.inkMuted,
        valign: "MIDDLE",
        lineSpacing: 108,
      });
    }
  };

  // ---- Render Every Slide (15 Executive Layouts) ----
  const totalSlides = storyboard.slides.length;
  const modeLabel = SLIDE_DECK_MODE_META[storyboard.deckMode]?.name || "Strategy Deck";

  storyboard.slides.forEach((slide, idx) => {
    const slideId = slide.id;
    const slideNum = idx + 1;
    const img = imagesBySlideId.get(slideId);
    currentLayout = slide.layout;

    reqs.push({
      createSlide: {
        objectId: slideId,
        insertionIndex: idx,
        slideLayoutReference: { predefinedLayout: "BLANK" },
      },
    });

    switch (slide.layout) {
      // 1. FULL-BLEED EDITORIAL COVER
      case "cover": {
        setSlideBg(slideId, theme.darkBg);
        addShape(slideId, "RECTANGLE", 0, 0, 6, SLIDE_HEIGHT_PT, { fill: theme.accent });

        // Full-bleed edge-to-edge right hero panel (no clunky box!)
        const hasArt = Boolean(img);
        if (img) {
          addShape(slideId, "RECTANGLE", 376, 0, 344, SLIDE_HEIGHT_PT, { fill: theme.darkSurface });
          addVisual(slideId, img, { x: 376, y: 0, w: 344, h: SLIDE_HEIGHT_PT }, { fullBleed: true });
          // Sleek vertical accent seam separating typography and full-bleed art
          addShape(slideId, "RECTANGLE", 374, 0, 2.2, SLIDE_HEIGHT_PT, { fill: theme.accent });
        }

        const textW = hasArt ? 316 : CONTENT_WIDTH - 40;
        const defaultCoverEyebrow = storyboard.audienceTone === "educational"
          ? "EDUCATIONAL BRIEFING"
          : storyboard.audienceTone === "general"
            ? "RESEARCH PRESENTATION"
            : `MEEKER RESEARCH · ${modeLabel.toUpperCase()}`;
        const coverEyebrow = slide.eyebrow || defaultCoverEyebrow;
        const coverEyebrowW = estimatePillWidth(coverEyebrow, 8.5, theme.monoFont, 130, Math.min(296, textW));
        addText(slideId, coverEyebrow, MARGIN_X, 38, coverEyebrowW, 21, {
          fontFamily: theme.monoFont,
          weight: 600,
          fontSize: 8.5,
          minFontSize: 7.2,
          color: theme.inkOnDark,
          fill: theme.darkSurface,
          borderColor: theme.accent,
          shapeType: "ROUND_RECTANGLE",
          align: "CENTER",
          valign: "MIDDLE",
        });

        const titleSize = slide.title.length > 88 ? 20.5 : slide.title.length > 68 ? 24 : slide.title.length > 48 ? 28 : 33;
        addText(slideId, slide.title, MARGIN_X, 78, textW, 138, {
          fontFamily: theme.displayFont,
          weight: 700,
          fontSize: titleSize,
          color: theme.inkOnDark,
          lineSpacing: 110,
          trackRole: "title",
          layoutForTrack: slide.layout,
        });

        addShape(slideId, "ROUND_RECTANGLE", MARGIN_X, 224, 54, 3.2, { fill: theme.accent });

        const coverSub = slide.subtitle || storyboard.deckSubtitle;
        if (coverSub) {
          const subMaxH = brandLogoUrl ? 74 : 92;
          addText(slideId, coverSub, MARGIN_X, 238, textW, subMaxH, {
            fontFamily: theme.bodyFont,
            weight: 400,
            fontSize: coverSub.length > 140 ? 11.2 : 13,
            minFontSize: 9.5,
            color: theme.inkMutedOnDark,
            lineSpacing: 124,
            trackRole: "body",
            layoutForTrack: slide.layout,
          });
        }

        const metaParts = [
          dateLabel,
          ...(sources.length > 0 ? [`${sources.length} Verified Source${sources.length === 1 ? "" : "s"}`] : []),
          theme.name,
        ];
        const metaLine = metaParts.join("  ·  ");
        addText(slideId, metaLine, MARGIN_X, SLIDE_HEIGHT_PT - 38, textW, 18, {
          fontFamily: theme.monoFont,
          weight: 500,
          fontSize: 8.2,
          color: theme.inkMutedOnDark,
        });
        if (brandLogoUrl) {
          const logoId = nextId("logo");
          imageRequests.push({
            slideId,
            objectId: logoId,
            request: {
              createImage: {
                objectId: logoId,
                url: brandLogoUrl,
                elementProperties: elemProps(slideId, MARGIN_X, SLIDE_HEIGHT_PT - 74, 88, 28),
              },
            },
          });
        }
        break;
      }

      // 2. EXECUTIVE SUMMARY + ELEVATED KPI CARDS
      case "executive_summary": {
        setSlideBg(slideId, theme.canvasBg);
        addSlideHeader(slideId, slide);

        const thesisText = slide.callout || slide.subtitle || storyboard.deckSubtitle;
        const thesisBadge = storyboard.audienceTone === "educational" || storyboard.audienceTone === "general"
          ? "CORE THESIS"
          : "EXECUTIVE THESIS";
        addElevatedCard(slideId, MARGIN_X, 100, CONTENT_WIDTH, 76, { accentLeft: theme.accent });
        addText(slideId, thesisBadge, MARGIN_X + 24, 108, 220, 12, {
          fontFamily: theme.monoFont,
          weight: 700,
          fontSize: 8,
          color: theme.accent,
        });
        addText(slideId, thesisText, MARGIN_X + 24, 123, CONTENT_WIDTH - 40, 46, {
          fontFamily: theme.bodyFont,
          weight: 500,
          fontSize: thesisText.length > 155 ? 11.4 : 12.8,
          color: theme.ink,
          lineSpacing: 122,
          trackRole: "body",
          layoutForTrack: slide.layout,
        });

        const kpis = (slide.metrics && slide.metrics.length > 0 ? slide.metrics : []).slice(0, 4);
        if (kpis.length > 0) {
          const gap = 14;
          const cardW = (CONTENT_WIDTH - gap * (kpis.length - 1)) / kpis.length;
          const cardY = 192;
          const cardH = 168;
          kpis.forEach((m, mIdx) => {
            const cx = MARGIN_X + mIdx * (cardW + gap);
            const barColor = mIdx % 2 === 0 ? theme.accent : theme.accentSecondary;
            addElevatedCard(slideId, cx, cardY, cardW, cardH, { accentTop: barColor });
            const valSize = m.value.length > 9 ? 22 : m.value.length > 6 ? 27 : 33;
            addText(slideId, m.value, cx + 14, cardY + 24, cardW - 28, 46, {
              fontFamily: theme.displayFont,
              weight: 700,
              fontSize: valSize,
              color: barColor,
              lineSpacing: 102,
            });
            addText(slideId, m.label, cx + 14, cardY + 76, cardW - 28, 38, {
              fontFamily: theme.bodyFont,
              weight: 700,
              fontSize: 11.6,
              color: theme.ink,
              lineSpacing: 116,
            });
            if (m.note) {
              addText(slideId, m.note, cx + 14, cardY + 118, cardW - 28, 38, {
                fontFamily: theme.bodyFont,
                weight: 400,
                fontSize: 9.8,
                color: theme.inkMuted,
                lineSpacing: 118,
              });
            }
          });
        } else if (slide.bullets?.length) {
          addStyledBullets(slideId, slide.layout, slide.bullets, MARGIN_X, 194, CONTENT_WIDTH, 166);
        }

        addSlideFooter(slideId, slideNum, totalSlides);
        break;
      }

      // 3. BIG STAT SPOTLIGHT (NEW LAYOUT #11 — HERO 68–80PT SINGLE METRIC + "WHY IT MATTERS")
      case "big_stat_spotlight": {
        setSlideBg(slideId, theme.canvasBg);
        addSlideHeader(slideId, slide);

        const hero = slide.metrics?.[0] || {
          value: "10x",
          label: slide.eyebrow || "Key Inflection Point",
          note: slide.subtitle,
        };

        // Left: Monumental elevated Hero Stat card
        const leftW = 294;
        const cardH = 260;
        addElevatedCard(slideId, MARGIN_X, 102, leftW, cardH, { fill: theme.darkBg, shadow: true });
        addShape(slideId, "ROUND_RECTANGLE", MARGIN_X + 20, 118, 42, 3.5, { fill: theme.accentSecondary });

        const heroValSize = hero.value.length > 7 ? 42 : hero.value.length > 5 ? 54 : 68;
        addText(slideId, hero.value, MARGIN_X + 20, 134, leftW - 40, 96, {
          fontFamily: theme.displayFont,
          weight: 700,
          fontSize: heroValSize,
          color: theme.inkOnDark,
          lineSpacing: 100,
          valign: "MIDDLE",
        });
        addText(slideId, hero.label, MARGIN_X + 20, 238, leftW - 40, 44, {
          fontFamily: theme.bodyFont,
          weight: 700,
          fontSize: 14,
          color: theme.accentOnDark,
          lineSpacing: 116,
        });
        if (hero.note) {
          addText(slideId, hero.note, MARGIN_X + 20, 286, leftW - 40, 56, {
            fontFamily: theme.bodyFont,
            weight: 400,
            fontSize: 10.8,
            color: theme.inkMutedOnDark,
            lineSpacing: 124,
          });
        }

        // Right: "WHY IT MATTERS" sharp insights + optional synthesis callout
        const rightX = MARGIN_X + leftW + 24;
        const rightW = CONTENT_WIDTH - leftW - 24;
        addText(slideId, "WHY IT MATTERS", rightX, 106, rightW, 16, {
          fontFamily: theme.monoFont,
          weight: 700,
          fontSize: 8.8,
          color: theme.accent,
        });
        const hasCallout = Boolean(slide.callout);
        const bulletH = hasCallout ? 174 : 232;
        if (slide.bullets?.length) {
          addStyledBullets(slideId, slide.layout, slide.bullets.slice(0, 3), rightX, 128, rightW, bulletH, {
            fontSize: 12.8,
            spaceBelow: 13,
            lineSpacing: 124,
          });
        } else if (slide.subtitle) {
          addText(slideId, slide.subtitle, rightX, 128, rightW, bulletH, {
            fontFamily: theme.bodyFont,
            weight: 400,
            fontSize: 13.5,
            color: theme.ink,
            lineSpacing: 130,
            trackRole: "body",
            layoutForTrack: slide.layout,
          });
        }
        if (slide.callout) {
          addElevatedCard(slideId, rightX, 310, rightW, 52, { fill: theme.accentSoft, accentLeft: theme.accent, shadow: false });
          addText(slideId, slide.callout, rightX + 22, 314, rightW - 32, 44, {
            fontFamily: theme.bodyFont,
            weight: 600,
            fontSize: slide.callout.length > 125 ? 9.8 : 10.8,
            color: theme.ink,
            valign: "MIDDLE",
            lineSpacing: 116,
          });
        }

        addSlideFooter(slideId, slideNum, totalSlides);
        break;
      }

      // 4. TWO-COLUMN CONTRAST (NEW LAYOUT #12 — BEFORE vs AFTER / LEGACY vs TARGET)
      case "two_column_contrast": {
        setSlideBg(slideId, theme.canvasBg);
        addSlideHeader(slideId, slide);

        const cSpec: SlideContrastSpec = slide.contrast || {
          leftTitle: "Current Baseline",
          leftTag: "BEFORE",
          leftPoints: (slide.bullets || []).slice(0, 2),
          rightTitle: "Target Architecture",
          rightTag: "AFTER",
          rightPoints: (slide.bullets || []).slice(2, 4),
        };

        const hasCallout = Boolean(slide.callout);
        const colGap = 34;
        const colW = (CONTENT_WIDTH - colGap) / 2; // 307 pt each with crisp 34pt VS gutter
        const colH = hasCallout ? 206 : 258;
        const topY = 102;
        const rightX = MARGIN_X + colW + colGap;

        // Left Card (Neutral Baseline)
        addElevatedCard(slideId, MARGIN_X, topY, colW, colH, { accentTop: theme.inkMuted });
        if (cSpec.leftTag) {
          addText(slideId, cSpec.leftTag.toUpperCase(), MARGIN_X + 16, topY + 20, colW - 32, 16, {
            fontFamily: theme.monoFont,
            weight: 700,
            fontSize: 8.0,
            minFontSize: 6.8,
            color: theme.inkMuted,
          });
        }
        addText(slideId, cSpec.leftTitle, MARGIN_X + 16, topY + (cSpec.leftTag ? 38 : 22), colW - 32, 32, {
          fontFamily: theme.displayFont,
          weight: 700,
          fontSize: 16,
          color: theme.ink,
          lineSpacing: 112,
        });
        addStyledBullets(slideId, slide.layout, cSpec.leftPoints.slice(0, 4), MARGIN_X + 16, topY + 76, colW - 32, colH - 86, {
          fontSize: cSpec.leftPoints.length >= 4 ? 10.6 : 11.8,
          accentColor: theme.inkMuted,
          spaceBelow: cSpec.leftPoints.length >= 4 ? 7 : 10,
          lineSpacing: 120,
        });

        // Right Card (Highlighted Target State)
        addElevatedCard(slideId, rightX, topY, colW, colH, {
          fill: theme.cardBg,
          borderColor: theme.accent,
          accentTop: theme.accent,
        });
        if (cSpec.rightTag) {
          const rightTagUpper = cSpec.rightTag.toUpperCase();
          const rightPillW = estimatePillWidth(rightTagUpper, 8.0, theme.monoFont, 84, colW - 32);
          addText(slideId, rightTagUpper, rightX + 16, topY + 20, rightPillW, 18, {
            fontFamily: theme.monoFont,
            weight: 700,
            fontSize: 8.0,
            minFontSize: 6.6,
            color: theme.accent,
            fill: theme.accentSoft,
            shapeType: "ROUND_RECTANGLE",
            align: "CENTER",
            valign: "MIDDLE",
          });
        }
        addText(slideId, cSpec.rightTitle, rightX + 16, topY + (cSpec.rightTag ? 42 : 22), colW - 32, 32, {
          fontFamily: theme.displayFont,
          weight: 700,
          fontSize: 16,
          color: theme.accent,
          lineSpacing: 112,
        });
        addStyledBullets(slideId, slide.layout, cSpec.rightPoints.slice(0, 4), rightX + 16, topY + 78, colW - 32, colH - 88, {
          fontSize: cSpec.rightPoints.length >= 4 ? 10.6 : 11.8,
          accentColor: theme.accentSecondary,
          spaceBelow: cSpec.rightPoints.length >= 4 ? 7 : 10,
          lineSpacing: 120,
        });

        // Crisp circular VS divider badge with wider overlay TEXT_BOX so "VS" NEVER wraps vertically!
        addOverlayBadge(
          slideId,
          "VS",
          MARGIN_X + colW + (colGap - 32) / 2,
          topY + colH / 2 - 16,
          32,
          32,
          {
            shapeType: "ELLIPSE",
            fill: theme.darkBg,
            color: theme.inkOnDark,
            fontSize: 9.2,
          },
        );

        if (slide.callout) {
          addElevatedCard(slideId, MARGIN_X, 318, CONTENT_WIDTH, 44, {
            fill: theme.darkBg,
            accentLeft: theme.accentSecondary,
            shadow: false,
          });
          addText(slideId, slide.callout, MARGIN_X + 24, 322, CONTENT_WIDTH - 38, 36, {
            fontFamily: theme.bodyFont,
            weight: 600,
            fontSize: 10.8,
            color: theme.inkOnDark,
            valign: "MIDDLE",
          });
        }

        addSlideFooter(slideId, slideNum, totalSlides);
        break;
      }

      // 5. QUOTE / EDITORIAL INSIGHT BREATHER (NEW LAYOUT #13 — DARK BREATHING ROOM)
      case "quote_insight": {
        setSlideBg(slideId, theme.darkBg);
        addShape(slideId, "RECTANGLE", 0, 0, SLIDE_WIDTH_PT, 5, { fill: theme.accent });

        const q = slide.quote || {
          quote: slide.callout || slide.subtitle || slide.title,
          attribution: storyboard.deckTitle,
          role: slide.eyebrow || "Key Research Insight",
        };

        if (slide.eyebrow) {
          addText(slideId, slide.eyebrow, MARGIN_X + 54, 48, 460, 16, {
            fontFamily: theme.monoFont,
            weight: 600,
            fontSize: 9,
            color: theme.accentOnDark,
          });
        }

        // Render giant opening quotation mark ONLY for authentic verbatim quotes;
        // render a crisp vertical editorial accent bar for synthesis insights!
        if (q.isVerbatimQuote) {
          addText(slideId, "“", MARGIN_X + 12, 62, 90, 92, {
            fontFamily: theme.displayFont,
            weight: 700,
            fontSize: 92,
            autoFit: false,
            color: theme.accentOnDark,
            lineSpacing: 100,
            trackRole: "none",
          });
        } else {
          addShape(slideId, "ROUND_RECTANGLE", MARGIN_X + 34, 112, 4.5, 144, {
            fill: theme.accentOnDark,
          });
        }

        const quoteSize = q.quote.length > 210 ? 18 : q.quote.length > 145 ? 21 : 25;
        addText(slideId, q.quote, MARGIN_X + 54, 108, CONTENT_WIDTH - 96, 152, {
          fontFamily: theme.displayFont,
          weight: q.isVerbatimQuote ? 500 : 700,
          italic: Boolean(q.isVerbatimQuote),
          fontSize: quoteSize,
          color: theme.inkOnDark,
          lineSpacing: 128,
          valign: "MIDDLE",
          trackRole: "title",
          layoutForTrack: slide.layout,
        });

        addShape(slideId, "ROUND_RECTANGLE", MARGIN_X + 54, 272, 56, 3, { fill: theme.accentSecondary });

        addText(slideId, q.attribution, MARGIN_X + 54, 286, CONTENT_WIDTH - 100, 24, {
          fontFamily: theme.bodyFont,
          weight: 700,
          fontSize: 13.5,
          color: theme.inkOnDark,
        });

        const subAttribution = [q.role, q.context].filter(Boolean).join("  ·  ");
        if (subAttribution) {
          addText(slideId, subAttribution, MARGIN_X + 54, 312, CONTENT_WIDTH - 100, 32, {
            fontFamily: theme.bodyFont,
            weight: 400,
            fontSize: 10.5,
            color: theme.inkMutedOnDark,
            lineSpacing: 120,
          });
        }

        addSlideFooter(slideId, slideNum, totalSlides, true);
        break;
      }

      // 6. STRATEGIC 2×2 MATRIX (NEW LAYOUT #14)
      case "two_by_two_matrix": {
        setSlideBg(slideId, theme.canvasBg);
        addSlideHeader(slideId, slide, { compact: true });

        const mat: SlideMatrixSpec = slide.matrix || {
          xAxisLabel: "IMPLEMENTATION EFFORT",
          xLowLabel: "Low",
          xHighLabel: "High",
          yAxisLabel: "IMPACT",
          yLowLabel: "Low",
          yHighLabel: "High",
          highlightIndex: 1,
          quadrants: [
            { title: "Quick Wins", body: "Immediate high-signal gains." },
            { title: "Strategic Bets", body: "Core differentiating capability." },
            { title: "Low Priority", body: "Defer until core roadmap ships." },
            { title: "Long-Term R&D", body: "Invest selectively over time." },
          ],
        };

        const gridLeft = MARGIN_X + 58;
        const gridTop = 88;
        const gridW = CONTENT_WIDTH - 58; // 590 pt
        const gridH = 248;
        const gap = 12;
        const qW = (gridW - gap) / 2; // 289 pt
        const qH = (gridH - gap) / 2; // 118 pt
        const hiIdx = mat.highlightIndex ?? 1;

        // Y-axis spine + pole labels
        addShape(slideId, "RECTANGLE", gridLeft - 10, gridTop + 4, 2, gridH - 8, { fill: theme.accent });
        addText(slideId, mat.yHighLabel.toUpperCase(), MARGIN_X - 4, gridTop + 6, 54, 26, {
          fontFamily: theme.monoFont,
          weight: 700,
          fontSize: 7.6,
          color: theme.accent,
          align: "END",
          lineSpacing: 110,
        });
        addText(slideId, mat.yAxisLabel, MARGIN_X - 4, gridTop + gridH / 2 - 18, 54, 36, {
          fontFamily: theme.monoFont,
          weight: 700,
          fontSize: 7.4,
          color: theme.inkMuted,
          align: "END",
          valign: "MIDDLE",
          lineSpacing: 112,
        });
        addText(slideId, mat.yLowLabel.toUpperCase(), MARGIN_X - 4, gridTop + gridH - 24, 54, 22, {
          fontFamily: theme.monoFont,
          weight: 600,
          fontSize: 7.6,
          color: theme.inkMuted,
          align: "END",
          valign: "BOTTOM",
        });

        // 4 Quadrant Cards: [0] TL, [1] TR, [2] BL, [3] BR
        mat.quadrants.slice(0, 4).forEach((q, qIdx) => {
          const col = qIdx % 2;
          const row = Math.floor(qIdx / 2);
          const qx = gridLeft + col * (qW + gap);
          const qy = gridTop + row * (qH + gap);
          const isWinner = qIdx === hiIdx;

          addElevatedCard(slideId, qx, qy, qW, qH, {
            fill: isWinner ? theme.accentSoft : theme.cardBg,
            borderColor: isWinner ? theme.accent : undefined,
            accentLeft: isWinner ? theme.accent : theme.cardBorder,
          });

          const tagW = q.tag
            ? estimatePillWidth(q.tag, 7.4, theme.monoFont, 64, Math.min(136, Math.round(qW * 0.46)))
            : 0;
          addText(slideId, q.title, qx + 22, qy + 12, qW - (tagW ? tagW + 38 : 34), 26, {
            fontFamily: theme.displayFont,
            weight: 700,
            fontSize: 13.2,
            minFontSize: 10.5,
            color: isWinner ? theme.accent : theme.ink,
            lineSpacing: 110,
          });

          if (q.tag) {
            addText(slideId, q.tag, qx + qW - tagW - 10, qy + 12, tagW, 19, {
              fontFamily: theme.monoFont,
              weight: 700,
              fontSize: 7.4,
              minFontSize: 6.2,
              color: isWinner ? theme.inkOnAccent : theme.accent,
              fill: isWinner ? theme.accent : theme.accentSoft,
              shapeType: "ROUND_RECTANGLE",
              align: "CENTER",
              valign: "MIDDLE",
            });
          }

          addText(slideId, q.body, qx + 22, qy + 42, qW - 34, qH - 52, {
            fontFamily: theme.bodyFont,
            weight: 400,
            fontSize: 10.6,
            color: isWinner ? theme.ink : theme.inkMuted,
            lineSpacing: 122,
            trackRole: "body",
            layoutForTrack: slide.layout,
          });
        });

        // X-axis rail + pole labels
        const xAxisY = gridTop + gridH + 10;
        addShape(slideId, "RECTANGLE", gridLeft, xAxisY, gridW, 2, { fill: theme.accent });
        addText(slideId, mat.xLowLabel.toUpperCase(), gridLeft, xAxisY + 6, 140, 14, {
          fontFamily: theme.monoFont,
          weight: 600,
          fontSize: 8,
          color: theme.inkMuted,
        });
        addText(slideId, mat.xAxisLabel, gridLeft + gridW / 2 - 120, xAxisY + 6, 240, 14, {
          fontFamily: theme.monoFont,
          weight: 700,
          fontSize: 8.2,
          color: theme.ink,
          align: "CENTER",
        });
        addText(slideId, mat.xHighLabel.toUpperCase(), gridLeft + gridW - 140, xAxisY + 6, 140, 14, {
          fontFamily: theme.monoFont,
          weight: 700,
          fontSize: 8,
          color: theme.accent,
          align: "END",
        });

        addSlideFooter(slideId, slideNum, totalSlides);
        break;
      }

      // 7. PROCESS CHEVRON FLOW (NEW LAYOUT #15 — 4–5 STEP HORIZONTAL ARCHITECTURE / PIPELINE)
      case "process_chevron_flow": {
        setSlideBg(slideId, theme.canvasBg);
        addSlideHeader(slideId, slide);

        const steps: SlideProcessStep[] = (slide.processSteps && slide.processSteps.length >= 2
          ? slide.processSteps
          : (slide.bullets || []).slice(0, 4).map((b, i) => ({
              step: `0${i + 1}`,
              title: b.lead || `Stage ${i + 1}`,
              body: b.body,
            }))
        ).slice(0, 5);

        const count = Math.max(1, steps.length);
        const gap = 8;
        const colW = (CONTENT_WIDTH - gap * (count - 1)) / count;
        const chevY = 104;
        const chevH = 44;
        const cardY = 158;
        const cardH = slide.callout ? 150 : 204;

        steps.forEach((st, sIdx) => {
          const cx = MARGIN_X + sIdx * (colW + gap);
          const isFinal = sIdx === count - 1;
          const chevFill = isFinal ? theme.accent : sIdx % 2 === 0 ? theme.darkBg : theme.accentSecondary;
          const chevInk = isFinal
            ? theme.inkOnAccent
            : sIdx % 2 === 0
              ? theme.inkOnDark
              : contrastingInkForRgb(theme.accentSecondary);

          // Native Google Slides CHEVRON header shape!
          addText(slideId, `${st.step || `0${sIdx + 1}`}  ${st.title}`, cx, chevY, colW, chevH, {
            fontFamily: theme.displayFont,
            weight: 700,
            fontSize: count >= 5 ? 9.8 : 11,
            color: chevInk,
            fill: chevFill,
            shapeType: "CHEVRON",
            align: "CENTER",
            valign: "MIDDLE",
            lineSpacing: 108,
          });

          // Elevated detail card underneath each chevron
          addElevatedCard(slideId, cx, cardY, colW, cardH, {
            borderColor: isFinal ? theme.accent : undefined,
          });
          addText(slideId, st.body, cx + 11, cardY + 14, colW - 22, cardH - (st.metric ? 52 : 24), {
            fontFamily: theme.bodyFont,
            weight: 400,
            fontSize: count >= 5 ? 9.8 : 10.8,
            color: theme.inkMuted,
            lineSpacing: 124,
            trackRole: "body",
            layoutForTrack: slide.layout,
          });
          if (st.metric) {
            addText(slideId, st.metric, cx + 10, cardY + cardH - 32, colW - 20, 22, {
              fontFamily: theme.monoFont,
              weight: 700,
              fontSize: 8.6,
              color: isFinal ? theme.accent : theme.ink,
              fill: theme.accentSoft,
              shapeType: "ROUND_RECTANGLE",
              align: "CENTER",
              valign: "MIDDLE",
            });
          }
        });

        if (slide.callout) {
          addElevatedCard(slideId, MARGIN_X, 320, CONTENT_WIDTH, 42, {
            fill: theme.accentSoft,
            accentLeft: theme.accent,
            shadow: false,
          });
          addText(slideId, slide.callout, MARGIN_X + 24, 324, CONTENT_WIDTH - 36, 34, {
            fontFamily: theme.bodyFont,
            weight: 600,
            fontSize: 10.6,
            color: theme.ink,
            valign: "MIDDLE",
          });
        }

        addSlideFooter(slideId, slideNum, totalSlides);
        break;
      }

      // 8. FULL-BLEED CHAPTER / SECTION DIVIDER
      case "section_divider": {
        setSlideBg(slideId, theme.darkBg);
        addShape(slideId, "RECTANGLE", 0, 0, SLIDE_WIDTH_PT, 5, { fill: theme.accent });

        const hasArt = Boolean(img);
        if (img) {
          addShape(slideId, "RECTANGLE", 396, 5, 324, SLIDE_HEIGHT_PT - 5, { fill: theme.darkSurface });
          addVisual(slideId, img, { x: 396, y: 5, w: 324, h: SLIDE_HEIGHT_PT - 5 }, { fullBleed: true });
          addShape(slideId, "RECTANGLE", 394, 5, 2.2, SLIDE_HEIGHT_PT - 5, { fill: theme.accentSecondary });
        }

        const leftW = hasArt ? 336 : CONTENT_WIDTH - 40;
        addText(slideId, slide.sectionNumber || String(slideNum).padStart(2, "0"), MARGIN_X, 54, 128, 68, {
          fontFamily: theme.monoFont,
          weight: 700,
          fontSize: 56,
          autoFit: false,
          color: theme.accentOnDark,
          lineSpacing: 100,
          trackRole: "none",
        });
        if (slide.eyebrow) {
          addText(slideId, slide.eyebrow, MARGIN_X, 128, leftW, 16, {
            fontFamily: theme.monoFont,
            weight: 600,
            fontSize: 9,
            color: theme.inkMutedOnDark,
          });
        }
        addText(slideId, slide.title, MARGIN_X, 150, leftW, 110, {
          fontFamily: theme.displayFont,
          weight: 700,
          fontSize: slide.title.length > 82 ? 21 : slide.title.length > 58 ? 25 : 30,
          color: theme.inkOnDark,
          lineSpacing: 112,
          trackRole: "title",
          layoutForTrack: slide.layout,
        });
        addShape(slideId, "ROUND_RECTANGLE", MARGIN_X, 268, 52, 3, { fill: theme.accentSecondary });
        const dividerSub = slide.subtitle || slide.callout || "";
        if (dividerSub) {
          addText(slideId, dividerSub, MARGIN_X, 282, leftW, 74, {
            fontFamily: theme.bodyFont,
            weight: 400,
            fontSize: dividerSub.length > 130 ? 11.4 : 13,
            color: theme.inkMutedOnDark,
            lineSpacing: 124,
          });
        }

        addSlideFooter(slideId, slideNum, totalSlides, true);
        break;
      }

      // 9. SPLIT: NARRATIVE LEFT + BORDERLESS VISUAL / CHART RIGHT
      case "split_visual_right": {
        setSlideBg(slideId, theme.canvasBg);
        addSlideHeader(slideId, slide);

        const leftW = img ? 288 : CONTENT_WIDTH;
        const bodyTop = 100;
        const hasCallout = Boolean(slide.callout);
        const bulletsH = hasCallout ? 202 : 262;

        if (slide.bullets?.length) {
          addStyledBullets(
            slideId,
            slide.layout,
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
            fontSize: 13.5,
            color: theme.ink,
            lineSpacing: 130,
            trackRole: "body",
            layoutForTrack: slide.layout,
          });
        }

        if (slide.callout) {
          addElevatedCard(slideId, MARGIN_X, 310, leftW, 52, {
            fill: theme.accentSoft,
            accentLeft: theme.accent,
            shadow: false,
          });
          addText(slideId, slide.callout, MARGIN_X + 20, 314, leftW - 30, 44, {
            fontFamily: theme.bodyFont,
            weight: 600,
            fontSize: slide.callout.length > 130 ? 9.2 : 10.2,
            color: theme.ink,
            valign: "MIDDLE",
            lineSpacing: 114,
          });
        }

        if (img) {
          addVisual(slideId, img, { x: MARGIN_X + leftW + 18, y: 100, w: CONTENT_WIDTH - leftW - 18, h: 262 });
        }
        addSlideFooter(slideId, slideNum, totalSlides);
        break;
      }

      // 10. SPLIT: BORDERLESS VISUAL / CHART LEFT + INSIGHTS RIGHT
      case "split_visual_left": {
        setSlideBg(slideId, theme.canvasBg);
        addSlideHeader(slideId, slide);

        const visualW = img ? 342 : 0;
        const rightX = img ? MARGIN_X + visualW + 18 : MARGIN_X;
        const rightW = img ? CONTENT_WIDTH - visualW - 18 : CONTENT_WIDTH;

        if (img) {
          addVisual(slideId, img, { x: MARGIN_X, y: 100, w: visualW, h: 262 });
        }

        const hasCallout = Boolean(slide.callout);
        const bulletsH = hasCallout ? 202 : 262;
        if (slide.bullets?.length) {
          addStyledBullets(
            slideId,
            slide.layout,
            slide.bullets,
            rightX,
            100,
            rightW,
            bulletsH,
            splitBulletTypography(slide.bullets, hasCallout),
          );
        } else if (slide.subtitle) {
          addText(slideId, slide.subtitle, rightX, 100, rightW, bulletsH, {
            fontFamily: theme.bodyFont,
            weight: 400,
            fontSize: 13.5,
            color: theme.ink,
            lineSpacing: 130,
            trackRole: "body",
            layoutForTrack: slide.layout,
          });
        }

        if (slide.callout) {
          addElevatedCard(slideId, rightX, 310, rightW, 52, {
            fill: theme.cardBg,
            accentLeft: theme.accent,
          });
          addText(slideId, slide.callout, rightX + 20, 314, rightW - 28, 44, {
            fontFamily: theme.bodyFont,
            weight: 600,
            fontSize: slide.callout.length > 130 ? 9.2 : 10.2,
            color: theme.ink,
            valign: "MIDDLE",
            lineSpacing: 114,
          });
        }
        addSlideFooter(slideId, slideNum, totalSlides);
        break;
      }

      // 11. FULL-WIDTH VISUAL / CHART SHOWCASE + DARK TAKEAWAY BANNER
      case "full_visual_showcase": {
        setSlideBg(slideId, theme.canvasBg);
        addSlideHeader(slideId, slide, { compact: true });

        const bannerH = slide.callout ? 42 : 0;
        const visualH = bannerH ? 248 : 294;
        if (img) {
          addVisual(slideId, img, { x: MARGIN_X, y: 80, w: CONTENT_WIDTH, h: visualH }, { pad: 6 });
        } else if (slide.bullets?.length) {
          addStyledBullets(slideId, slide.layout, slide.bullets, MARGIN_X, 92, CONTENT_WIDTH, visualH - 12);
        } else if (slide.pillars?.length) {
          const fallbackPillars = slide.pillars.slice(0, 3);
          const gap = 14;
          const cardW = (CONTENT_WIDTH - gap * (fallbackPillars.length - 1)) / fallbackPillars.length;
          fallbackPillars.forEach((p, pIdx) => {
            const cx = MARGIN_X + pIdx * (cardW + gap);
            const cap = pIdx === 1 ? theme.accentSecondary : theme.accent;
            addElevatedCard(slideId, cx, 92, cardW, visualH - 18, { accentTop: cap });
            addText(slideId, p.title, cx + 16, 112, cardW - 32, 36, {
              fontFamily: theme.displayFont,
              weight: 700,
              fontSize: 14.5,
              color: theme.ink,
              lineSpacing: 112,
            });
            addText(slideId, p.body, cx + 16, 152, cardW - 32, visualH - 86, {
              fontFamily: theme.bodyFont,
              weight: 400,
              fontSize: 11.4,
              color: theme.inkMuted,
              lineSpacing: 126,
              trackRole: "body",
              layoutForTrack: slide.layout,
            });
          });
        } else if (slide.metrics?.length) {
          const fallbackMetrics = slide.metrics.slice(0, 3);
          const gap = 14;
          const cardW = (CONTENT_WIDTH - gap * (fallbackMetrics.length - 1)) / fallbackMetrics.length;
          fallbackMetrics.forEach((m, mIdx) => {
            const cx = MARGIN_X + mIdx * (cardW + gap);
            const cap = mIdx % 2 === 0 ? theme.accent : theme.accentSecondary;
            addElevatedCard(slideId, cx, 96, cardW, visualH - 24, { accentTop: cap });
            addText(slideId, m.value, cx + 16, 122, cardW - 32, 52, {
              fontFamily: theme.displayFont,
              weight: 700,
              fontSize: 32,
              color: cap,
            });
            addText(slideId, m.label, cx + 16, 182, cardW - 32, 42, {
              fontFamily: theme.bodyFont,
              weight: 700,
              fontSize: 12.5,
              color: theme.ink,
            });
          });
        } else {
          // Synthesize clean key-point cards from subtitle or speakerNotes so a blank middle is IMPOSSIBLE!
          const fallbackText = sanitizeSlideText(slide.subtitle || slide.speakerNotes || slide.title);
          const sentences = fallbackText
            .split(/(?<=[.!?])\s+/)
            .map(s => s.trim())
            .filter(s => s.length >= 16)
            .slice(0, 3);
          const fallbackBullets: SlideBullet[] = sentences.length > 0
            ? sentences.map((s, sIdx) => ({ lead: `Key Point ${sIdx + 1}`, body: s.slice(0, 145) }))
            : [{ lead: "Key Finding", body: fallbackText.slice(0, 180) }];
          addElevatedCard(slideId, MARGIN_X, 90, CONTENT_WIDTH, visualH - 16, { accentLeft: theme.accent });
          addStyledBullets(slideId, slide.layout, fallbackBullets, MARGIN_X + 22, 106, CONTENT_WIDTH - 44, visualH - 44, {
            fontSize: 13.5,
            spaceBelow: 14,
            lineSpacing: 126,
          });
        }

        if (slide.callout) {
          const bannerY = 80 + visualH + 8;
          addElevatedCard(slideId, MARGIN_X, bannerY, CONTENT_WIDTH, bannerH, {
            fill: theme.darkBg,
            accentLeft: theme.accentSecondary,
            shadow: false,
          });
          addText(slideId, slide.callout, MARGIN_X + 24, bannerY + 4, CONTENT_WIDTH - 36, bannerH - 8, {
            fontFamily: theme.bodyFont,
            weight: 600,
            fontSize: 10.8,
            color: theme.inkOnDark,
            valign: "MIDDLE",
            lineSpacing: 116,
          });
        }
        addSlideFooter(slideId, slideNum, totalSlides);
        break;
      }

      // 12. THREE-COLUMN ELEVATED PILLARS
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

        const topY = slide.subtitle ? 122 : 102;
        if (slide.subtitle) {
          addText(slideId, slide.subtitle, MARGIN_X, 95, CONTENT_WIDTH, 22, {
            fontFamily: theme.bodyFont,
            weight: 400,
            fontSize: 11.4,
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
          const capInk = pIdx === 1 ? contrastingInkForRgb(theme.accentSecondary) : theme.inkOnAccent;
          addElevatedCard(slideId, cx, topY, cardW, cardH, { accentTop: capColor });

          addOverlayBadge(slideId, p.number || `0${pIdx + 1}`, cx + 16, topY + 22, 36, 24, {
            shapeType: "ROUND_RECTANGLE",
            fill: capColor,
            color: capInk,
            fontSize: 11,
          });

          addText(slideId, p.title, cx + 16, topY + 56, cardW - 32, 46, {
            fontFamily: theme.displayFont,
            weight: 700,
            fontSize: 15,
            color: theme.ink,
            lineSpacing: 112,
          });

          addText(slideId, p.body, cx + 16, topY + 106, cardW - 32, cardH - (p.tag ? 150 : 118), {
            fontFamily: theme.bodyFont,
            weight: 400,
            fontSize: 11.4,
            color: theme.inkMuted,
            lineSpacing: 126,
            trackRole: "body",
            layoutForTrack: slide.layout,
          });

          if (p.tag) {
            addText(slideId, p.tag, cx + 16, topY + cardH - 34, cardW - 32, 22, {
              fontFamily: theme.monoFont,
              weight: 600,
              fontSize: 8.6,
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

      // 13. ECONOMIST / FT-GRADE BORDERLESS COMPARISON TABLE (RIGHT-ALIGNED NUMBERS + HIGHLIGHT COLUMN)
      case "comparison_table": {
        setSlideBg(slideId, theme.canvasBg);
        addSlideHeader(slideId, slide);

        if (slide.table && slide.table.headers.length >= 2 && slide.table.rows.length >= 1) {
          const cols = slide.table.headers.length;
          const totalRows = 1 + slide.table.rows.length;
          const tableId = nextId("tbl");
          const tableH = slide.callout ? 212 : 258;
          const highlightCol = slide.table.highlightColumn;

          // Detect numeric columns so numbers right-align cleanly like Financial Times / Economist tables
          const numericCols = new Set<number>();
          for (let c = 1; c < cols; c++) {
            const dataVals = slide.table.rows.map(r => r[c] ?? "").filter(Boolean);
            const numericCount = dataVals.filter(isNumericCellValue).length;
            if (dataVals.length > 0 && numericCount / dataVals.length >= 0.6) {
              numericCols.add(c);
            }
          }

          const tablePlan = computeTableLayout(
            slide.table.headers,
            slide.table.rows,
            numericCols,
            CONTENT_WIDTH,
            tableH,
            theme.bodyFont,
          );

          reqs.push({
            createTable: {
              objectId: tableId,
              elementProperties: elemProps(slideId, MARGIN_X, 100, CONTENT_WIDTH, tableH),
              rows: totalRows,
              columns: cols,
            },
          });

          // Apply proportional column widths so prose columns breathe and numeric columns stay tight
          for (let c = 0; c < cols; c++) {
            reqs.push({
              updateTableColumnProperties: {
                objectId: tableId,
                columnIndices: [c],
                tableColumnProperties: {
                  columnWidth: pt(tablePlan.colWidths[c]),
                },
                fields: "columnWidth",
              },
            });
          }

          const allRows: string[][] = [slide.table.headers, ...slide.table.rows];
          const dataRowCount = Math.max(1, totalRows - 1);
          const headerTargetH = Math.max(28, Math.min(40, tablePlan.rowHeights[0] || 30));
          const balancedDataRowH = Math.min(54, Math.floor((tableH - headerTargetH) / dataRowCount));
          for (let r = 0; r < totalRows; r++) {
            const isHeader = r === 0;
            const rowFontSize = isHeader ? tablePlan.headerFontSize : tablePlan.cellFontSize;
            const computedRowH = tablePlan.rowHeights[r] || 24;
            const finalRowH = isHeader
              ? headerTargetH
              : Math.max(24, Math.min(54, Math.max(computedRowH, balancedDataRowH)));
            reqs.push({
              updateTableRowProperties: {
                objectId: tableId,
                rowIndices: [r],
                tableRowProperties: {
                  minRowHeight: pt(finalRowH),
                },
                fields: "minRowHeight",
              },
            });
            for (let c = 0; c < cols; c++) {
              const isHighlighted = highlightCol !== undefined && c === highlightCol;
              const bg = isHeader
                ? isHighlighted ? theme.accent : theme.tableHeaderBg
                : isHighlighted
                  ? theme.accentSoft
                  : r % 2 === 0
                    ? theme.tableStripeBg
                    : theme.cardBg;
              const fg = isHeader
                ? isHighlighted ? theme.inkOnAccent : theme.tableHeaderInk
                : isHighlighted
                  ? theme.accent
                  : theme.ink;
              const cellAlign = numericCols.has(c) ? "END" : "START";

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
                        weight: isHeader || c === 0 || isHighlighted ? 700 : 400,
                      },
                      fontSize: pt(rowFontSize),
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
                      alignment: cellAlign,
                      lineSpacing: tablePlan.lineSpacing,
                    },
                    fields: "alignment,lineSpacing",
                  },
                });
              }
            }
          }

          ensureTrack(slideId, slide.layout).tableIds.push({
            id: tableId,
            rows: totalRows,
            cols,
            fontSize: tablePlan.cellFontSize,
          });

          const fullTableRange = {
            location: { rowIndex: 0, columnIndex: 0 },
            rowSpan: totalRows,
            columnSpan: cols,
          };
          // Hide heavy spreadsheet OUTER & INNER_VERTICAL borders via transparent alpha: 0
          for (const hiddenPos of ["OUTER", "INNER_VERTICAL"] as const) {
            reqs.push({
              updateTableBorderProperties: {
                objectId: tableId,
                tableRange: fullTableRange,
                borderPosition: hiddenPos,
                tableBorderProperties: {
                  tableBorderFill: { solidFill: { color: { rgbColor: theme.canvasBg }, alpha: 0 } },
                },
                fields: "tableBorderFill.solidFill.color,tableBorderFill.solidFill.alpha",
              },
            });
          }
          // Retain razor-thin horizontal row dividers only
          reqs.push({
            updateTableBorderProperties: {
              objectId: tableId,
              tableRange: fullTableRange,
              borderPosition: "INNER_HORIZONTAL",
              tableBorderProperties: {
                tableBorderFill: { solidFill: { color: { rgbColor: theme.cardBorder }, alpha: 1 } },
                weight: pt(0.6),
                dashStyle: "SOLID",
              },
              fields: "tableBorderFill.solidFill.color,tableBorderFill.solidFill.alpha,weight,dashStyle",
            },
          });
        } else if (slide.bullets?.length) {
          addStyledBullets(slideId, slide.layout, slide.bullets, MARGIN_X, 100, CONTENT_WIDTH, 220);
        }

        if (slide.callout) {
          addElevatedCard(slideId, MARGIN_X, 322, CONTENT_WIDTH, 42, {
            fill: theme.accentSoft,
            accentLeft: theme.accent,
            shadow: false,
          });
          addText(slideId, slide.callout, MARGIN_X + 24, 326, CONTENT_WIDTH - 36, 34, {
            fontFamily: theme.bodyFont,
            weight: 600,
            fontSize: 10.6,
            color: theme.ink,
            valign: "MIDDLE",
          });
        }
        addSlideFooter(slideId, slideNum, totalSlides);
        break;
      }

      // 14. PHASED EXECUTION ROADMAP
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

        addShape(slideId, "RECTANGLE", MARGIN_X + 20, 115, CONTENT_WIDTH - 40, 2.2, { fill: theme.cardBorder });

        steps.forEach((step, sIdx) => {
          const cx = MARGIN_X + sIdx * (cardW + gap);
          const pillColor = sIdx % 2 === 0 ? theme.accent : theme.accentSecondary;
          const pillInk = sIdx % 2 === 0 ? theme.inkOnAccent : contrastingInkForRgb(theme.accentSecondary);

          const pillLabel = step.horizon ? `${step.phase} · ${step.horizon}` : step.phase;
          addText(slideId, pillLabel, cx, 103, cardW, 24, {
            fontFamily: theme.monoFont,
            weight: 700,
            fontSize: 8.4,
            minFontSize: 7.0,
            color: pillInk,
            fill: pillColor,
            shapeType: "ROUND_RECTANGLE",
            align: "CENTER",
            valign: "MIDDLE",
          });

          addElevatedCard(slideId, cx, 136, cardW, 228);
          addText(slideId, step.title, cx + 12, 146, cardW - 24, 40, {
            fontFamily: theme.displayFont,
            weight: 700,
            fontSize: 13,
            color: theme.ink,
            lineSpacing: 112,
          });

          const actionBullets: SlideBullet[] = step.actions.map(a => ({ lead: "", body: a }));
          addStyledBullets(slideId, slide.layout, actionBullets, cx + 12, 190, cardW - 24, step.impact ? 122 : 164, {
            fontSize: 10.2,
            accentColor: pillColor,
            spaceBelow: 6.5,
            lineSpacing: 118,
          });

          if (step.impact) {
            addText(slideId, step.impact, cx + 12, 322, cardW - 24, 34, {
              fontFamily: theme.bodyFont,
              weight: 600,
              fontSize: 8.8,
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

      // 15. CLOSING TAKEAWAYS + CLICKABLE VERIFIED SOURCES
      case "closing_takeaways": {
        setSlideBg(slideId, theme.darkBg);
        addShape(slideId, "RECTANGLE", 0, 0, SLIDE_WIDTH_PT, 5, { fill: theme.accent });

        addText(slideId, slide.eyebrow || "SYNTHESIS & KEY TAKEAWAYS", MARGIN_X, 26, 380, 14, {
          fontFamily: theme.monoFont,
          weight: 600,
          fontSize: 8.5,
          color: theme.accentOnDark,
        });
        addText(slideId, slide.title, MARGIN_X, 42, 400, 48, {
          fontFamily: theme.displayFont,
          weight: 700,
          fontSize: 23,
          color: theme.inkOnDark,
          lineSpacing: 112,
          trackRole: "title",
          layoutForTrack: slide.layout,
        });

        const takeaways = (slide.bullets || []).slice(0, 3);
        takeaways.forEach((tk, tIdx) => {
          const ty = 104 + tIdx * 86;
          addShape(slideId, "ROUND_RECTANGLE", MARGIN_X, ty, 392, 74, {
            fill: theme.darkSurface,
          });
          const badgeFill = tIdx === 1 ? theme.accentSecondary : theme.accent;
          const badgeInk = tIdx === 1 ? contrastingInkForRgb(theme.accentSecondary) : theme.inkOnAccent;
          addShape(slideId, "ROUND_RECTANGLE", MARGIN_X + 8, ty + 12, 3, 50, {
            fill: badgeFill,
          });
          addOverlayBadge(slideId, `0${tIdx + 1}`, MARGIN_X + 20, ty + 14, 36, 24, {
            shapeType: "ROUND_RECTANGLE",
            fill: badgeFill,
            color: badgeInk,
            fontSize: 10.5,
          });
          addText(slideId, tk.lead || `Takeaway ${tIdx + 1}`, MARGIN_X + 64, ty + 10, 316, 18, {
            fontFamily: theme.bodyFont,
            weight: 700,
            fontSize: 11.8,
            color: theme.inkOnDark,
          });
          addText(slideId, tk.body, MARGIN_X + 64, ty + 30, 316, 38, {
            fontFamily: theme.bodyFont,
            weight: 400,
            fontSize: 10.2,
            color: theme.inkMutedOnDark,
            lineSpacing: 118,
            trackRole: "body",
            layoutForTrack: slide.layout,
          });
        });

        // Right-hand Clickable Verified Sources & Colophon Panel
        const panelX = 446;
        const panelW = SLIDE_WIDTH_PT - MARGIN_X - panelX;
        addShape(slideId, "ROUND_RECTANGLE", panelX, 44, panelW, 316, {
          fill: theme.darkSurface,
          borderColor: theme.accentSecondary,
          borderWeight: 0.7,
        });
        addText(slideId, "VERIFIED SOURCES", panelX + 16, 58, panelW - 32, 14, {
          fontFamily: theme.monoFont,
          weight: 700,
          fontSize: 8.5,
          color: theme.accentOnDark,
        });

        const curatedSources = sources.slice(0, 7);
        if (curatedSources.length > 0) {
          const srcBoxW = panelW - 32;
          const srcBoxH = 244;
          const srcBoxId = addShape(slideId, "TEXT_BOX", panelX + 16, 80, srcBoxW, srcBoxH, {
            contentAlignment: "TOP",
          });
          const srcLines: string[] = [];
          const linkSpans: Array<{ start: number; end: number; url: string }> = [];
          let cursor = 0;

          curatedSources.forEach((s, sIdx) => {
            let host = "";
            let validUrl = "";
            try {
              const u = new URL(s.uri);
              if (u.protocol === "https:" || u.protocol === "http:") {
                host = u.hostname.replace(/^www\./, "");
                validUrl = u.toString();
              }
            } catch {}
            const prefix = `[${sIdx + 1}]  `;
            const label = sanitizeSlideText(s.title || host || s.uri).slice(0, 56);
            const line = `${prefix}${label}`;
            if (validUrl && label.length > 0) {
              linkSpans.push({
                start: cursor + prefix.length,
                end: cursor + line.length,
                url: validUrl,
              });
            }
            srcLines.push(line);
            cursor += line.length + 1;
          });

          const fittedSources = fitTextToBox(srcLines.join("\n"), srcBoxW - 18, srcBoxH, {
            fontFamily: theme.bodyFont,
            fontSize: 9.0,
            minFontSize: 7.4,
            lineSpacing: 126,
            spaceBelow: 5,
            allowTruncate: false,
          });

          reqs.push({ insertText: { objectId: srcBoxId, insertionIndex: 0, text: srcLines.join("\n") } });
          reqs.push({
            updateTextStyle: {
              objectId: srcBoxId,
              textRange: { type: "ALL" },
              style: {
                weightedFontFamily: { fontFamily: theme.bodyFont, weight: 400 },
                fontSize: pt(fittedSources.fontSize),
                foregroundColor: { opaqueColor: { rgbColor: theme.inkMutedOnDark } },
              },
              fields: "weightedFontFamily,fontSize,foregroundColor",
            },
          });
          for (const span of linkSpans) {
            reqs.push({
              updateTextStyle: {
                objectId: srcBoxId,
                textRange: { type: "FIXED_RANGE", startIndex: span.start, endIndex: span.end },
                style: {
                  link: { url: span.url },
                  foregroundColor: { opaqueColor: { rgbColor: theme.inkOnDark } },
                  underline: true,
                },
                fields: "link,foregroundColor,underline",
              },
            });
          }
          reqs.push({
            updateParagraphStyle: {
              objectId: srcBoxId,
              textRange: { type: "ALL" },
              style: {
                alignment: "START",
                indentStart: pt(18),
                indentFirstLine: pt(0),
                lineSpacing: fittedSources.lineSpacing,
                spaceBelow: pt(5),
              },
              fields: "alignment,indentStart,indentFirstLine,lineSpacing,spaceBelow",
            },
          });
          ensureTrack(slideId, slide.layout).bodyIds.push({
            id: srcBoxId,
            fontSize: fittedSources.fontSize,
            lineSpacing: fittedSources.lineSpacing,
          });
        } else {
          addText(slideId, "See slide speaker notes for source context and discussion references.", panelX + 16, 80, panelW - 32, 120, {
            fontFamily: theme.bodyFont,
            weight: 400,
            fontSize: 9,
            color: theme.inkMutedOnDark,
            lineSpacing: 132,
          });
        }

        addText(
          slideId,
          `${dateLabel}  ·  ${theme.name}`,
          panelX + 16,
          332,
          panelW - 32,
          18,
          {
            fontFamily: theme.monoFont,
            weight: 500,
            fontSize: 7.6,
            color: theme.inkMutedOnDark,
            lineSpacing: 110,
          },
        );

        addSlideFooter(slideId, slideNum, totalSlides, true);
        break;
      }
    }
  });

  const toDelete = Array.from(
    new Set([
      ...(initialSlideIdToDelete ? [initialSlideIdToDelete] : []),
      ...(slideIdsToDelete || []),
    ].filter(Boolean)),
  );
  for (const oldId of toDelete) {
    reqs.push({ deleteObject: { objectId: oldId } });
  }

  return { structureRequests: reqs, imageRequests, slideTextRegistry };
}

// ---- 7. Stage 4: Automated Multimodal Vision QA Loop -----------------------

interface VisionQaIssue {
  slideId: string;
  issue: "shrink_body_text" | "shrink_title" | "tighten_spacing" | "shrink_table_text";
  reason?: string;
}

export function buildVisionQaPatchRequests(
  issues: VisionQaIssue[],
  slideTextRegistry: Map<string, SlideTextTrackEntry>,
): Array<Record<string, unknown>> {
  const patchReqs: Array<Record<string, unknown>> = [];
  const seenKey = new Set<string>();

  for (const item of issues.slice(0, 12)) {
    const entry = slideTextRegistry.get(item.slideId);
    if (!entry) continue;
    const dedupe = `${item.slideId}::${item.issue}`;
    if (seenKey.has(dedupe)) continue;
    seenKey.add(dedupe);

    if (item.issue === "shrink_title") {
      for (const t of entry.titleIds) {
        const nextSize = Math.max(13.5, Number((t.fontSize - 2.0).toFixed(1)));
        if (nextSize < t.fontSize) {
          t.fontSize = nextSize;
          patchReqs.push({
            updateTextStyle: {
              objectId: t.id,
              textRange: { type: "ALL" },
              style: { fontSize: pt(nextSize) },
              fields: "fontSize",
            },
          });
        }
      }
    } else if (item.issue === "shrink_body_text") {
      for (const b of entry.bodyIds) {
        const nextSize = Math.max(7.8, Number((b.fontSize - 1.3).toFixed(1)));
        if (nextSize < b.fontSize) {
          b.fontSize = nextSize;
          patchReqs.push({
            updateTextStyle: {
              objectId: b.id,
              textRange: { type: "ALL" },
              style: { fontSize: pt(nextSize) },
              fields: "fontSize",
            },
          });
        }
      }
    } else if (item.issue === "tighten_spacing") {
      for (const b of entry.bodyIds) {
        const nextLine = Math.max(104, b.lineSpacing - 10);
        b.lineSpacing = nextLine;
        patchReqs.push({
          updateParagraphStyle: {
            objectId: b.id,
            textRange: { type: "ALL" },
            style: { lineSpacing: nextLine, spaceBelow: pt(3.5) },
            fields: "lineSpacing,spaceBelow",
          },
        });
      }
    } else if (item.issue === "shrink_table_text") {
      for (const tbl of entry.tableIds) {
        const nextSize = Math.max(7.4, Number((tbl.fontSize - 1.0).toFixed(1)));
        if (nextSize < tbl.fontSize) {
          tbl.fontSize = nextSize;
          for (let r = 0; r < tbl.rows; r++) {
            for (let c = 0; c < tbl.cols; c++) {
              patchReqs.push({
                updateTextStyle: {
                  objectId: tbl.id,
                  cellLocation: { rowIndex: r, columnIndex: c },
                  textRange: { type: "ALL" },
                  style: { fontSize: pt(r === 0 ? nextSize + 0.4 : nextSize) },
                  fields: "fontSize",
                },
              });
            }
          }
        }
      }
    }
  }
  return patchReqs;
}

async function runVisualQaAndPatch(opts: {
  ai: GoogleGenAI;
  googleAccessToken: string;
  presentationId: string;
  storyboard: DeckStoryboard;
  slideTextRegistry: Map<string, SlideTextTrackEntry>;
  userId?: string;
}): Promise<number> {
  const { ai, googleAccessToken, presentationId, storyboard, slideTextRegistry, userId } = opts;

  // Inspect up to 30 text/table slides so every slide in custom 25-30 slide decks gets Decisions API QA
  let slidesToInspect = storyboard.slides
    .filter(s => {
      const reg = slideTextRegistry.get(s.id);
      return Boolean(reg && (reg.titleIds.length > 0 || reg.bodyIds.length > 0 || reg.tableIds.length > 0));
    })
    .slice(0, 30);

  if (!slidesToInspect.length) return 0;

  let totalPatchedCount = 0;

  // Up to 2 passes: Pass 1 checks the whole deck; Pass 2 re-verifies ONLY slides patched in Pass 1
  for (let pass = 1; pass <= 2 && slidesToInspect.length > 0; pass++) {
    const renderedThumbs: Array<{ slideId: string; layout: SlideLayoutKind; pngBase64: string }> = [];
    for (let i = 0; i < slidesToInspect.length; i += 6) {
      const batch = slidesToInspect.slice(i, i + 6);
      const results = await Promise.all(
        batch.map(async slide => {
          try {
            const thumb = await gslidesGetPageThumbnail(googleAccessToken, presentationId, slide.id, "MEDIUM");
            const resp = await fetch(thumb.contentUrl, { signal: AbortSignal.timeout(12_000) });
            if (!resp.ok) return null;
            const buf = Buffer.from(await resp.arrayBuffer());
            if (buf.length < 500) return null;
            return { slideId: slide.id, layout: slide.layout, pngBase64: buf.toString("base64") };
          } catch {
            return null;
          }
        }),
      );
      for (const r of results) {
        if (r) renderedThumbs.push(r);
      }
    }

    if (!renderedThumbs.length) break;

    let validIssues: VisionQaIssue[] = [];

    // Prefer calibrated Gemini Decisions API (`gemini-decision-1`) when GEMINI_API_KEY is configured:
    // ~200ms high-resolution per-slide rubric grading with calibrated probabilities and zero output tokens.
    let usedDecisionsApi = false;
    if (isDecisionsApiEnabled()) {
      try {
        const qaScores = await evaluateSlideThumbnailsWithDecisions(
          renderedThumbs.map(t => ({
            slideId: t.slideId,
            layout: t.layout,
            pngBase64: t.pngBase64,
            mimeType: "image/png",
            hasTable: (slideTextRegistry.get(t.slideId)?.tableIds.length ?? 0) > 0,
          })),
        );
        usedDecisionsApi = true;
        validIssues = qaScores
          .filter(s => s.selectedIssue !== null)
          .map(s => ({
            slideId: s.slideId,
            issue: s.selectedIssue!,
            reason: s.reason,
          }));
        const avgPolish = qaScores.length
          ? (qaScores.reduce((sum, s) => sum + s.polishScore, 0) / qaScores.length).toFixed(2)
          : "n/a";
        emitDecisionTelemetry(
          "slides_visual_qa",
          `Slides Vision QA pass ${pass}: graded ${qaScores.length} slides (avg polish ${avgPolish}/4, flagged ${validIssues.length})`,
          {
            pass,
            slideCount: qaScores.length,
            avgPolish,
            flaggedCount: validIssues.length,
            flaggedSlides: validIssues.map(v => `${v.slideId}:${v.issue}`),
          },
          userId,
        );
        console.log(
          `[slides-studio] Decisions API Vision QA pass ${pass}: graded ${qaScores.length} slide(s) (avg polish=${avgPolish}/4, flagged=${validIssues.length})`,
        );
      } catch (decErr: any) {
        console.warn("[slides-studio] Decisions API Vision QA failed, falling back to Flash Vision:", decErr?.message || decErr);
      }
    }

    if (!usedDecisionsApi) {
      const parts: Array<Record<string, unknown>> = [
        {
          text: [
            `You are an executive Presentation Visual QA Inspector examining rendered 16:9 Google Slides PNG thumbnails (Pass ${pass}).`,
            "Flag ONLY genuine visual defects where text overflows a card/pill/table, collides with another element/footer/divider line, or gets visibly clipped.",
            "Do NOT nitpick clean slides. If a slide looks crisp and legible, omit it completely!",
            "",
            "Return ONLY valid JSON: { \"issues\": [ { \"slideId\": \"slide_04\", \"issue\": \"shrink_body_text\" | \"shrink_title\" | \"tighten_spacing\" | \"shrink_table_text\", \"reason\": \"brief cause\" } ] }",
            "Slides attached in order:",
            renderedThumbs.map(t => `- ${t.slideId} (${t.layout})`).join("\n"),
          ].join("\n"),
        },
      ];

      for (const t of renderedThumbs) {
        parts.push({ text: `Slide ${t.slideId} (${t.layout}):` });
        parts.push({
          inlineData: {
            mimeType: "image/png",
            data: t.pngBase64,
          },
        });
      }

      const res = await ai.models.generateContent({
        model: WHITEPAPER_FAST_MODEL,
        contents: [{ role: "user", parts: parts as any }],
        config: { responseMimeType: "application/json", temperature: 0.1 },
      });

      const parsed = JSON.parse(cleanJsonString(res.text || "{}"));
      validIssues = Array.isArray(parsed?.issues)
        ? parsed.issues
            .filter((i: any) =>
              typeof i?.slideId === "string"
              && (i.issue === "shrink_body_text"
                || i.issue === "shrink_title"
                || i.issue === "tighten_spacing"
                || i.issue === "shrink_table_text"),
            )
            .map((i: any) => ({
              slideId: i.slideId,
              issue: i.issue,
              reason: typeof i.reason === "string" ? i.reason.slice(0, 100) : undefined,
            }))
        : [];
    }

    if (!validIssues.length) break;

    const patchReqs = buildVisionQaPatchRequests(validIssues, slideTextRegistry);
    if (!patchReqs.length) break;

    await sendSlidesBatches(googleAccessToken, presentationId, patchReqs, 45_000);
    const patchedIds = new Set(validIssues.map(v => v.slideId));
    totalPatchedCount += patchedIds.size;
    console.log(`[slides-studio] Vision QA pass ${pass} patched ${patchedIds.size} slide(s) (${patchReqs.length} ops) in ${presentationId}`);

    // Narrow Pass 2 strictly to the slides just modified
    slidesToInspect = storyboard.slides.filter(s => patchedIds.has(s.id));
  }

  return totalPatchedCount;
}

// ---- 8. Public Async Job Orchestrator --------------------------------------

const SLIDES_STORYBOARD_BLOB_ID = "slides-storyboard-json";

export interface PriorSlidesDeckMeta {
  slidesId?: string;
  style?: ReportStyle;
  deckMode?: SlideDeckMode;
  themeId?: string;
  narrativeArcName?: string;
}

export function buildNextSlidesVariants(opts: {
  latest: Pick<
    WhitePaperReport,
    | "slidesVariants"
    | "googleSlidesId"
    | "googleSlidesUrl"
    | "googleSlidesFolderUrl"
    | "googleSlidesTitle"
    | "title"
    | "googleSlidesStyle"
    | "style"
    | "googleSlidesThemeId"
    | "googleSlidesMode"
    | "googleSlidesCount"
    | "narrativeArcName"
    | "exportedToSlidesAt"
    | "updatedAt"
  >;
  priorMeta?: PriorSlidesDeckMeta;
  presentationId: string;
  presentationUrl: string;
  folderUrl?: string;
  title: string;
  style: ReportStyle;
  visualTheme: VisualThemeDefinition;
  deckMode: SlideDeckMode;
  slideCount?: number;
  narrativeArcName?: string;
  createdAt: string;
}): SlidesVariant[] {
  const { latest, priorMeta } = opts;
  const nextVariants: SlidesVariant[] = [...(latest.slidesVariants || [])];

  // Legacy migration: preserve an existing single-deck presentation as variant #0 before appending a new variant.
  if (
    nextVariants.length === 0
    && latest.googleSlidesId
    && latest.googleSlidesUrl
    && latest.googleSlidesId !== opts.presentationId
  ) {
    const legacyStyle = priorMeta?.style || latest.googleSlidesStyle || latest.style;
    const legacyThemeId = priorMeta?.themeId ?? latest.googleSlidesThemeId;
    const legacyTheme = resolveVisualTheme(legacyThemeId, legacyStyle);
    const legacyArcName = priorMeta?.narrativeArcName ?? latest.narrativeArcName;
    nextVariants.push({
      id: "sl_legacy",
      slidesId: latest.googleSlidesId,
      slidesUrl: latest.googleSlidesUrl,
      ...(latest.googleSlidesFolderUrl ? { folderUrl: latest.googleSlidesFolderUrl } : {}),
      title: latest.googleSlidesTitle || latest.title,
      style: legacyStyle,
      visualThemeId: legacyThemeId || legacyTheme.id,
      visualThemeName: legacyTheme.name,
      deckMode: priorMeta?.deckMode || latest.googleSlidesMode || "strategy",
      ...(latest.googleSlidesCount !== undefined ? { slideCount: latest.googleSlidesCount } : {}),
      ...(legacyArcName ? { narrativeArcName: legacyArcName } : {}),
      createdAt: latest.exportedToSlidesAt || latest.updatedAt,
    });
  }

  const existingIdx = nextVariants.findIndex(v => v.slidesId === opts.presentationId);
  const variant: SlidesVariant = {
    id: existingIdx >= 0 ? nextVariants[existingIdx].id : `sl_${crypto.randomBytes(5).toString("hex")}`,
    slidesId: opts.presentationId,
    slidesUrl: opts.presentationUrl,
    ...(opts.folderUrl ? { folderUrl: opts.folderUrl } : {}),
    title: opts.title,
    style: opts.style,
    visualThemeId: opts.visualTheme.id,
    visualThemeName: opts.visualTheme.name,
    deckMode: opts.deckMode,
    ...(opts.slideCount !== undefined ? { slideCount: opts.slideCount } : {}),
    ...(opts.narrativeArcName ? { narrativeArcName: opts.narrativeArcName } : {}),
    createdAt: opts.createdAt,
  };

  if (existingIdx >= 0) {
    nextVariants[existingIdx] = variant;
  } else {
    nextVariants.push(variant);
  }

  return nextVariants.length > 12 ? nextVariants.slice(-12) : nextVariants;
}

export async function startGoogleSlidesJob(opts: {
  store: DataStore;
  userId: string;
  reportId: string;
  googleAccessToken: string;
  publicBaseUrl: string;
  style?: ReportStyle;
  deckMode?: SlideDeckMode;
  visualTheme?: string;
  createNewVariant?: boolean;
  targetSlideCount?: number;
  audience?: string;
  instructions?: string;
  refinementInstructions?: string;
  freshTopicQuery?: string;
  force?: boolean;
  fallbackReport?: FallbackWhitePaperSeed;
}): Promise<WhitePaperReport> {
  const { store, userId, reportId, googleAccessToken, publicBaseUrl, force, fallbackReport } = opts;
  const targetSlideCount = clampTargetSlideCount(opts.targetSlideCount);
  const audience = opts.audience?.trim().slice(0, 120) || undefined;
  const instructions = opts.instructions?.trim().slice(0, 1200) || undefined;
  const refinementInstructions = opts.refinementInstructions?.trim().slice(0, 1500) || undefined;
  const freshTopicQuery = opts.freshTopicQuery?.trim() || undefined;

  let report = await hydrateFallbackWhitePaperReport({
    store,
    userId,
    reportId,
    fallbackReport,
    purpose: "Google Slides generation",
  });

  if (!report && freshTopicQuery) {
    const nowInit = new Date().toISOString();
    const inferredActionId = fallbackReport?.actionItemId
      || (reportId.startsWith("slides_")
        ? reportId.slice("slides_".length)
        : reportId.startsWith("wp_")
          ? reportId.slice("wp_".length)
          : "");
    report = await store.upsertWhitePaperReport({
      id: reportId,
      userId,
      actionItemId: inferredActionId,
      query: freshTopicQuery,
      title: fallbackReport?.title || freshTopicQuery,
      abstract: fallbackReport?.abstract || "",
      markdown: fallbackReport?.markdown || "",
      sources: fallbackReport?.sources || [],
      assets: [],
      style: normalizeReportStyle(opts.style || fallbackReport?.style),
      engine: "slides-studio-grounded",
      status: "completed",
      stageLabel: "Complete",
      progressPercent: 100,
      wordCount: Math.max(1, (fallbackReport?.markdown || freshTopicQuery).split(/\s+/).length),
      estimatedReadMinutes: 1,
      createdAt: nowInit,
      updatedAt: nowInit,
    });
  }

  if (!report) throw new Error("Research report not found");
  if (report.status !== "completed") {
    throw new Error("Wait until the white paper finishes generating before creating Google Slides.");
  }

  const prefs = await store.getPreferences(userId).catch(() => null);
  const brandKit = prefs?.brandKit?.enabled ? sanitizeBrandKit(prefs.brandKit) : undefined;
  const chosenStyle = normalizeReportStyle(opts.style || report.style);
  const chosenMode = normalizeSlideDeckMode(opts.deckMode || report.googleSlidesMode || brandKit?.defaultDeckMode);
  const visualThemeId =
    normalizeVisualThemeId(opts.visualTheme)
    || (!opts.createNewVariant ? normalizeVisualThemeId(report.googleSlidesThemeId) : undefined)
    || normalizeVisualThemeId(prefs?.defaultSlidesThemeId)
    || resolveVisualTheme(undefined, chosenStyle).id;
  const resolvedVisualTheme = resolveVisualTheme(visualThemeId, chosenStyle);
  const defaultStyleThemeId = resolveVisualTheme(undefined, chosenStyle).id;
  const hasExplicitThemeSelection = Boolean(
    normalizeVisualThemeId(opts.visualTheme)
    || normalizeVisualThemeId(prefs?.defaultSlidesThemeId)
    || (!opts.createNewVariant
      && normalizeVisualThemeId(report.googleSlidesThemeId)
      && normalizeVisualThemeId(report.googleSlidesThemeId) !== defaultStyleThemeId),
  );
  const slideThemeVisualId = !brandKit || hasExplicitThemeSelection ? resolvedVisualTheme.id : undefined;

  const priorDeckMeta: PriorSlidesDeckMeta = {
    slidesId: report.googleSlidesId,
    style: report.googleSlidesStyle || report.style,
    deckMode: report.googleSlidesMode || "strategy",
    themeId: report.googleSlidesThemeId,
    narrativeArcName: report.narrativeArcName,
  };

  const jobKey = `${userId}::${reportId}::slides`;
  if (!force && activeSlidesJobs.has(jobKey)) {
    return report;
  }

  const countPrefix = targetSlideCount ? `${targetSlideCount}-slide ` : "";
  const now = new Date().toISOString();
  const queued = await store.upsertWhitePaperReport({
    ...report,
    googleSlidesStyle: chosenStyle,
    googleSlidesMode: chosenMode,
    googleSlidesStatus: "queued",
    googleSlidesProgress: 5,
    googleSlidesStage: refinementInstructions
      ? `Refining Google Slides deck: "${refinementInstructions.slice(0, 56)}"...`
      : freshTopicQuery
        ? `Researching topic & planning ${countPrefix}deck...`
        : `Starting ${countPrefix}${SLIDE_DECK_MODE_META[chosenMode].name} (${getSlideTheme(chosenStyle, brandKit, slideThemeVisualId).name})...`,
    googleSlidesError: undefined,
    updatedAt: now,
  });

  emitUserSyncEvent(userId, { type: "report_update", report: queued });

  if (queued.actionItemId) {
    const linked = await store.getActionItem(userId, queued.actionItemId).catch(() => null);
    if (linked && linked.status !== "dismissed" && linked.status !== "undone") {
      const updated = await store.updateActionItem(userId, queued.actionItemId, {
        googleSlidesStatus: "queued",
        googleSlidesProgress: 5,
      }).catch(() => null);
      if (updated) emitUserSyncEvent(userId, { type: "action_upsert", item: updated });
    }
  }

  const job = runGoogleSlidesPipeline({
    store,
    userId,
    report: queued,
    googleAccessToken,
    publicBaseUrl,
    style: chosenStyle,
    deckMode: chosenMode,
    visualTheme: opts.visualTheme,
    createNewVariant: opts.createNewVariant,
    resolvedVisualTheme,
    slideThemeVisualId,
    priorDeckMeta,
    brandKit,
    targetSlideCount,
    audience,
    instructions,
    refinementInstructions,
    freshTopicQuery,
  })
    .catch(err => console.error("[slides-studio] Uncaught slides pipeline error:", err))
    .finally(() => activeSlidesJobs.delete(jobKey));

  activeSlidesJobs.set(jobKey, job);
  return queued;
}

/**
 * Surgically refines an existing Google Slides presentation in-place from voice or text instructions,
 * preserving the exact same Google Slides link in Drive whenever accessible!
 */
export async function refineGoogleSlidesJob(opts: {
  store: DataStore;
  userId: string;
  reportId: string;
  googleAccessToken: string;
  publicBaseUrl: string;
  instructions: string;
  style?: ReportStyle;
  deckMode?: SlideDeckMode;
  visualTheme?: string;
  createNewVariant?: boolean;
  targetSlideCount?: number;
}): Promise<WhitePaperReport> {
  const cleanInstructions = opts.instructions.trim();
  if (cleanInstructions.length < 3) {
    throw new Error("Please specify how you want to refine the slides.");
  }
  return await startGoogleSlidesJob({
    store: opts.store,
    userId: opts.userId,
    reportId: opts.reportId,
    googleAccessToken: opts.googleAccessToken,
    publicBaseUrl: opts.publicBaseUrl,
    style: opts.style,
    deckMode: opts.deckMode,
    visualTheme: opts.visualTheme,
    createNewVariant: opts.createNewVariant,
    targetSlideCount: opts.targetSlideCount,
    refinementInstructions: cleanInstructions,
    force: true,
  });
}

async function runGoogleSlidesPipeline(opts: {
  store: DataStore;
  userId: string;
  report: WhitePaperReport;
  googleAccessToken: string;
  publicBaseUrl: string;
  style: ReportStyle;
  deckMode: SlideDeckMode;
  visualTheme?: string;
  createNewVariant?: boolean;
  resolvedVisualTheme?: VisualThemeDefinition;
  slideThemeVisualId?: string;
  priorDeckMeta?: PriorSlidesDeckMeta;
  brandKit?: BrandKit;
  targetSlideCount?: number;
  audience?: string;
  instructions?: string;
  refinementInstructions?: string;
  freshTopicQuery?: string;
}): Promise<void> {
  const {
    store,
    userId,
    googleAccessToken,
    publicBaseUrl,
    style,
    deckMode,
    brandKit,
    targetSlideCount,
    audience,
    instructions,
    refinementInstructions,
    freshTopicQuery,
  } = opts;
  let current = { ...opts.report };
  const tokensToClean: string[] = [];
  const priorSlidesId = opts.priorDeckMeta?.slidesId ?? current.googleSlidesId;
  const priorThemeId = opts.priorDeckMeta?.themeId ?? current.googleSlidesThemeId;
  const resolvedVisualTheme =
    opts.resolvedVisualTheme
    || resolveVisualTheme(
      normalizeVisualThemeId(opts.visualTheme)
        || (!opts.createNewVariant ? normalizeVisualThemeId(priorThemeId) : undefined),
      style,
    );
  const activeVisualThemeForSlide = opts.slideThemeVisualId !== undefined
    ? getVisualThemeById(opts.slideThemeVisualId)
    : !brandKit || Boolean(normalizeVisualThemeId(opts.visualTheme))
      ? resolvedVisualTheme
      : undefined;

  const reg = registerStudioJob({
    kind: "slides",
    userId,
    reportId: current.id,
    actionItemId: current.actionItemId || undefined,
    label: refinementInstructions
      ? `Refine Google Slides (${resolvedVisualTheme.shortName})`
      : `Google Slides (${SLIDE_DECK_MODE_META[deckMode].shortName}, ${resolvedVisualTheme.shortName})`,
  });

  const checkpoint = async (
    status: WhitePaperSlidesStatus,
    stage: string,
    progress: number,
    extra: Partial<WhitePaperReport> = {},
  ) => {
    reg.touch();
    const latest = await store.getWhitePaperReport(userId, current.id);
    if (!latest) return false;
    current = {
      ...latest,
      ...extra,
      googleSlidesStyle: style,
      googleSlidesMode: deckMode,
      googleSlidesStatus: status,
      googleSlidesStage: stage,
      googleSlidesProgress: progress,
      updatedAt: new Date().toISOString(),
    };
    await store.upsertWhitePaperReport(current);
    emitUserSyncEvent(userId, { type: "report_update", report: current });
    if (current.actionItemId) {
      const linked = await store.getActionItem(userId, current.actionItemId).catch(() => null);
      if (linked && linked.status !== "dismissed" && linked.status !== "undone") {
        const updated = await store.updateActionItem(userId, current.actionItemId, {
          googleSlidesStatus: status,
          googleSlidesProgress: progress,
          ...(extra.googleSlidesUrl !== undefined ? { googleSlidesUrl: extra.googleSlidesUrl } : {}),
          ...(extra.googleSlidesCount !== undefined ? { googleSlidesCount: extra.googleSlidesCount } : {}),
          ...(extra.slidesVariants !== undefined ? { slidesVariantCount: extra.slidesVariants.length } : {}),
        }).catch(() => null);
        if (updated) emitUserSyncEvent(userId, { type: "action_upsert", item: updated });
      }
    }
    return true;
  };

  try {
    const ai = createGenAIClient();
    const theme = getSlideTheme(style, brandKit, activeVisualThemeForSlide?.id);
    const modeMeta = SLIDE_DECK_MODE_META[deckMode];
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
            deckMode,
            visualThemeId: resolvedVisualTheme.id,
          },
        }),
      }),
      userId,
    );

    // Stage 0: Guarantee live Google Search grounding whenever a deck has zero verified sources
    // OR starts from a brief/fresh topic (<650 chars). Uses direct Gemini Google Search tool
    // (proven in whitepaper.ts) + Decisions API source grading so EVERY slide cites real current-year data!
    const groundingTopic = (freshTopicQuery || current.query || current.title || "").trim();
    if (shouldRunStage0Grounding(current, freshTopicQuery) && groundingTopic) {
      if (!(await checkpoint("planning", "Researching latest verified facts, statistics & citations...", 8))) return;
      const trackAngles = (targetSlideCount ?? 12) >= 16
        ? [
            {
              label: "Foundations & Verified Causes",
              prompt: `Latest ${dateCtx.currentYear}/${dateCtx.priorYear} scientific consensus, primary causes, core physical/structural mechanisms, and authoritative baseline measurements (e.g. exact ppm, °C, rates, and publication years) for: ${groundingTopic}`,
            },
            {
              label: "Observed Empirical Outcomes & Recent Measurements",
              prompt: `Latest ${dateCtx.currentYear}/${dateCtx.priorYear} measured empirical outcomes, record-year data, multi-decade trends, and benchmark statistics suitable for quantitative charts on: ${groundingTopic}`,
            },
            {
              label: "Human, Ecological & Economic Impacts",
              prompt: `Regional, ecological, public health, infrastructure, and economic impacts with concrete verified percentages, dollar figures, and named institutional reports (${dateCtx.priorYear}–${dateCtx.currentYear}) for: ${groundingTopic}`,
            },
            {
              label: "Actionable Mitigations, Solutions & Outlook",
              prompt: `Concrete ${dateCtx.currentYear} mitigations, clean technology cost curves, policy frameworks, emissions/abatement pathways, and realistic outlook benchmarks for: ${groundingTopic}`,
            },
          ]
        : [
            {
              label: "Core Evidence & Current Data",
              prompt: `Latest ${dateCtx.currentYear}/${dateCtx.priorYear} authoritative facts, measurements, dates, and structured statistics for: ${groundingTopic}`,
            },
            {
              label: "Impacts, Trade-Offs & Solutions",
              prompt: `Verified ${dateCtx.currentYear} impacts, quantitative comparisons, and actionable takeaways for: ${groundingTopic}`,
            },
          ];

      const briefSuffix = [
        audience ? `Target audience: ${audience}.` : "",
        instructions ? `User requirements: ${instructions}.` : "",
        `Today's date is ${dateCtx.fullDate}. Prioritize the LATEST ${dateCtx.currentYear} and ${dateCtx.priorYear} authoritative primary sources (e.g. IPCC, NOAA, NASA, WMO, IEA, peer-reviewed journals, official data agencies) and avoid outdated ${dateCtx.legacyYear} figures when newer measurements exist.`,
        "Write a dense, evidence-rich 350–500 word research memo packed with concrete numbers, units, years, and comparative data suitable for charts and slides.",
      ].filter(Boolean).join(" ");

      const trackResults = await Promise.all(
        trackAngles.map(async track => {
          try {
            const res = await ai.models.generateContent({
              model: WHITEPAPER_FAST_MODEL,
              contents: `Research Topic: "${groundingTopic}"\nTrack: ${track.label}\nFocus: ${track.prompt}\n\n${briefSuffix}`,
              config: {
                tools: [{ googleSearch: {} }],
                temperature: 0.2,
              },
            });
            const findings = (res.text || "").trim();
            const sources = extractUniqueGroundingSources(res.candidates?.[0]?.groundingMetadata);
            if (findings.length >= 80 && sources.length > 0) {
              return { label: track.label, findings, sources };
            }
            // Fallback to ADK groundedSearcher if direct response returned zero grounding chunks
            const fallback = await askAgent(groundedSearcher, `${buildResearchPrompt(track.prompt, "deep")}\n\n${briefSuffix}`, { userId }).catch(() => ({
              text: "",
              grounding: undefined,
            }));
            const fallbackParts = splitTiers(fallback.text || "");
            const fallbackSources = extractUniqueGroundingSources(fallback.grounding);
            return {
              label: track.label,
              findings: findings.length >= (fallbackParts.inDepth || "").length ? findings : (fallbackParts.inDepth || fallbackParts.condensed || findings),
              sources: sources.length >= fallbackSources.length ? sources : fallbackSources,
            };
          } catch (err: any) {
            console.warn(`[slides-studio] Stage 0 search track "${track.label}" failed:`, err?.message || err);
            const fallback = await askAgent(groundedSearcher, `${buildResearchPrompt(track.prompt, "deep")}\n\n${briefSuffix}`, { userId }).catch(() => ({
              text: "",
              grounding: undefined,
            }));
            const fallbackParts = splitTiers(fallback.text || "");
            return {
              label: track.label,
              findings: fallbackParts.inDepth || fallbackParts.condensed || "",
              sources: extractUniqueGroundingSources(fallback.grounding),
            };
          }
        }),
      );

      const rawSources = trackResults.flatMap(r => r.sources);
      const dedupedRaw = Array.from(new Map(rawSources.map(s => [s.uri, s])).values());
      let resolvedSources = await resolveGroundingSources(dedupedRaw, 20);
      if (isDecisionsApiEnabled() && resolvedSources.length >= 2) {
        const graded = await gradeResearchSourcesWithDecisions(
          groundingTopic,
          resolvedSources,
          { currentYear: dateCtx.currentYear, minKeep: 6 },
        ).catch(() => null);
        if (graded && graded.filtered.length > 0) {
          emitDecisionTelemetry(
            "slides_source_grading",
            `Graded ${graded.ranked.length} sources for fresh Slides deck (kept ${graded.filtered.length}, dropped ${graded.droppedCount}) in ${graded.latencyMs}ms`,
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

      const combinedAbstract = trackResults
        .map(r => r.findings.split(/\n\n+/)[0] || "")
        .filter(Boolean)
        .join(" ")
        .slice(0, 600) || groundingTopic;
      const combinedMarkdown = trackResults
        .map(r => `## ${r.label}\n\n${r.findings}`)
        .filter(s => s.trim().length > 30)
        .join("\n\n---\n\n") || groundingTopic;
      const wc = Math.max(1, combinedMarkdown.split(/\s+/).length);

      current = {
        ...current,
        abstract: combinedAbstract,
        markdown: combinedMarkdown,
        sources: resolvedSources,
        wordCount: wc,
        estimatedReadMinutes: Math.max(1, Math.ceil(wc / 220)),
        updatedAt: new Date().toISOString(),
      };
      console.log(
        `[slides-studio] Stage 0 grounding ready for "${groundingTopic.slice(0, 50)}": ${wc} words, ${resolvedSources.length} verified sources`,
      );
      await store.upsertWhitePaperReport(current);
      if (current.actionItemId) {
        const latestAction = await store.getActionItem(userId, current.actionItemId).catch(() => null);
        if (latestAction && (latestAction.status === "dismissed" || latestAction.status === "undone")) return;
        const hydratedItem = await store.updateActionItem(userId, current.actionItemId, {
          status: "completed",
          condensedAnswer: combinedAbstract,
          detailedAnswer: combinedMarkdown,
          sources: resolvedSources,
        }).catch(() => null);
        if (hydratedItem) emitUserSyncEvent(userId, { type: "action_upsert", item: hydratedItem });
      }
    }

    // Stage 1: Storyboard Architect (+ Critic) OR Surgical Iterative Refinement
    let storyboard: DeckStoryboard;
    if (refinementInstructions) {
      // Optional fast live Google Search supplement so requests like "add a slide on nuclear fusion"
      // bring in fresh verified facts & citations!
      if (!(await checkpoint("planning", "Checking latest grounded evidence for your edits...", 12))) return;
      try {
        const supRes = await ai.models.generateContent({
          model: WHITEPAPER_FAST_MODEL,
          contents: [
            `Presentation topic: "${current.title || current.query}"`,
            `User refinement request: "${refinementInstructions}"`,
            `Today is ${dateCtx.fullDate}. If the refinement introduces any new topic, metric, comparison, or recent event, use Google Search to gather concise, verified ${dateCtx.currentYear} facts and numbers (150–300 words). If the request is purely layout/tone/simplification, summarize any helpful supporting points briefly.`,
          ].join("\n"),
          config: { tools: [{ googleSearch: {} }], temperature: 0.2 },
        });
        const supText = (supRes.text || "").trim();
        const supSources = await resolveGroundingSources(
          extractUniqueGroundingSources(supRes.candidates?.[0]?.groundingMetadata),
          8,
        );
        if (supText.length >= 60 || supSources.length > 0) {
          const mergedSources = Array.from(
            new Map([...(current.sources || []), ...supSources].map(s => [s.uri, s])).values(),
          );
          const mergedMd = supText.length >= 60
            ? `${current.markdown || ""}\n\n---\n\n## Refinement Research (${dateCtx.fullDate})\n\n${supText}`.trim()
            : current.markdown;
          current = {
            ...current,
            markdown: mergedMd,
            sources: mergedSources,
            updatedAt: new Date().toISOString(),
          };
          await store.upsertWhitePaperReport(current);
        }
      } catch (supErr: any) {
        console.warn("[slides-studio] Refinement supplemental search skipped:", supErr?.message || supErr);
      }

      if (!(await checkpoint("planning", "Applying your surgical slide refinements...", 18))) return;
      let existingStoryboard: DeckStoryboard | null = null;
      try {
        const blob = await store.getWhitePaperAssetBlob(userId, current.id, SLIDES_STORYBOARD_BLOB_ID);
        if (blob?.data) {
          const parsed = JSON.parse(blob.data.toString("utf8"));
          if (parsed && Array.isArray(parsed.slides) && parsed.slides.length >= 2) {
            existingStoryboard = parsed as DeckStoryboard;
          }
        }
      } catch {
        existingStoryboard = null;
      }

      if (existingStoryboard) {
        storyboard = await refinePresentationStoryboardWithGemini(
          ai,
          existingStoryboard,
          current,
          style,
          refinementInstructions,
          {
            targetSlideCount,
            audience,
            instructions: refinementInstructions,
            visualTheme: activeVisualThemeForSlide,
            brandKit,
          },
        );
      } else {
        const draftStoryboard = await planPresentationStoryboard(ai, current, style, deckMode, {
          targetSlideCount: targetSlideCount || current.googleSlidesCount,
          audience,
          instructions: [instructions, refinementInstructions].filter(Boolean).join(" "),
          visualTheme: activeVisualThemeForSlide,
          brandKit,
        });
        storyboard = await critiqueAndRefineStoryboard(ai, draftStoryboard, current, style, {
          targetSlideCount: targetSlideCount || current.googleSlidesCount,
          audience,
          instructions: refinementInstructions,
          visualTheme: activeVisualThemeForSlide,
          brandKit,
        });
      }
    } else {
      const deckLabel = targetSlideCount ? `${targetSlideCount}-slide ${modeMeta.name}` : modeMeta.name;
      if (!(await checkpoint("planning", `Architecting ${deckLabel} (${theme.name}) story arc...`, 14))) return;
      const draftStoryboard = await planPresentationStoryboard(ai, current, style, deckMode, {
        targetSlideCount,
        audience,
        instructions,
        visualTheme: activeVisualThemeForSlide,
        brandKit,
      });

      // Stage 1B: Editorial Critic Pass (horizontal logic, word diet, layout rhythm)
      if (!(await checkpoint("planning", `Editorial critic polishing ${draftStoryboard.slides.length} slides & speaker notes...`, 22))) return;
      storyboard = await critiqueAndRefineStoryboard(ai, draftStoryboard, current, style, {
        targetSlideCount,
        audience,
        instructions,
        visualTheme: activeVisualThemeForSlide,
        brandKit,
      });
    }

    // Persist storyboard JSON as an asset blob (outside Firestore 1MB doc!) for future iterative refinements
    await store.saveWhitePaperAssetBlob(userId, current.id, {
      assetId: SLIDES_STORYBOARD_BLOB_ID,
      fileName: "slides-storyboard.json",
      mimeType: "application/json",
      data: Buffer.from(JSON.stringify(storyboard), "utf8"),
    }).catch(() => {});

    const totalSlides = storyboard.slides.length;
    const visualCountPlanned = storyboard.slides.filter(s => Boolean(s.visual)).length;

    // Stage 2: Parallel Nano Banana Visual Bible + 2400px SVG Charts
    if (
      !(await checkpoint(
        "illustrating",
        `Creating ${visualCountPlanned} Nano Banana visuals & 2400px data charts...`,
        28,
        {
          narrativeArcName: storyboard.narrativeArcName,
          narrativeArcReasoning: storyboard.narrativeArcReasoning,
          editorialScoreSummary: storyboard.editorialScoreSummary,
        },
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
      brandKit,
      visualTheme: activeVisualThemeForSlide,
      theme,
      publicBaseUrl,
      onVisualProgress: async (done, total, label) => {
        const pct = 28 + Math.round((done / Math.max(1, total)) * 38);
        await checkpoint("illustrating", `Visual ${done}/${total} ready: ${label.slice(0, 42)}`, pct);
      },
    });
    tokensToClean.push(...createdTokens);

    // Stage 3: Native Google Slides API v1 15-Layout Renderer (In-Place Swap on Refine OR Fresh Themed Variant!)
    const shouldCreateFreshDeck =
      !priorSlidesId
      || opts.createNewVariant === true
      || (Boolean(opts.visualTheme) && resolvedVisualTheme.id !== priorThemeId && !refinementInstructions);
    const isRefiningExisting = Boolean(refinementInstructions && current.googleSlidesId && !shouldCreateFreshDeck);
    if (!(await checkpoint("building", `${isRefiningExisting ? "Updating" : "Rendering"} ${totalSlides}-slide ${modeMeta.shortName} deck (${theme.name}) in Google Slides...`, 70))) return;
    const safeDeckTitle = (storyboard.deckTitle || current.title || "Meeker Research Presentation")
      .replace(/[\\/:*?"<>|]/g, " ")
      .replace(/\s+/g, " ")
      .trim()
      .slice(0, 140);
    const hadPriorDeck = Boolean(priorSlidesId || (current.slidesVariants?.length || 0) > 0);
    const themeTitleSuffix = ` — ${resolvedVisualTheme.shortName}`;
    const presentationTitle =
      shouldCreateFreshDeck && hadPriorDeck && !safeDeckTitle.endsWith(themeTitleSuffix)
        ? `${safeDeckTitle.slice(0, Math.max(1, 140 - themeTitleSuffix.length))}${themeTitleSuffix}`
        : safeDeckTitle;

    let presentationId = "";
    let presentationUrl = "";
    let initialSlideIdToDelete: string | undefined;
    let slideIdsToDelete: string[] = [];
    let revIdPrefix: string | undefined;
    let updatedInPlace = false;

    if (isRefiningExisting && current.googleSlidesId) {
      try {
        const existingSlideIds = await gslidesGetSlideObjectIds(googleAccessToken, current.googleSlidesId);
        if (existingSlideIds.length > 0) {
          presentationId = current.googleSlidesId;
          presentationUrl = current.googleSlidesUrl || `https://docs.google.com/presentation/d/${presentationId}/edit`;
          slideIdsToDelete = existingSlideIds;
          revIdPrefix = `r${String(Date.now()).slice(-5)}`;
          // Scope slide objectIds with revision prefix so zero IDs collide with existing pages before deletion!
          storyboard.slides.forEach((s, idx) => {
            const oldId = s.id;
            const nextSlideId = `${revIdPrefix}_s${String(idx + 1).padStart(2, "0")}`;
            s.id = nextSlideId;
            const mappedImg = imagesBySlideId.get(oldId);
            if (mappedImg) {
              imagesBySlideId.delete(oldId);
              imagesBySlideId.set(nextSlideId, { ...mappedImg, slideId: nextSlideId });
            }
          });
          updatedInPlace = true;
        }
      } catch (inPlaceErr: any) {
        console.warn("[slides-studio] Could not update existing presentation in-place, creating a fresh deck:", inPlaceErr?.message || inPlaceErr);
      }
    }

    if (!presentationId) {
      const created = await gslidesCreatePresentation(googleAccessToken, presentationTitle);
      presentationId = created.presentationId;
      presentationUrl = created.webViewLink;
      initialSlideIdToDelete = created.initialSlideId;
    }

    // Stage ephemeral brand logo if configured in user's Brand Kit
    let brandLogoUrl: string | undefined;
    if (brandKit?.logoDataUrl) {
      try {
        const { decodeBrandLogoDataUrl } = await import("./brand-kit");
        const decoded = decodeBrandLogoDataUrl(brandKit.logoDataUrl);
        if (decoded) {
          const logoAssetId = "brand-logo-cover";
          await store.saveWhitePaperAssetBlob(userId, current.id, {
            assetId: logoAssetId,
            fileName: decoded.mimeType === "image/png" ? "brand-logo.png" : "brand-logo.jpg",
            mimeType: decoded.mimeType,
            data: decoded.data,
          });
          const logoTok = crypto.randomBytes(24).toString("hex");
          await store.saveEphemeralSlideMediaToken({
            token: logoTok,
            userId,
            reportId: current.id,
            assetId: logoAssetId,
            expiresAt: Date.now() + 15 * 60 * 1000,
          });
          tokensToClean.push(logoTok);
          brandLogoUrl = `${publicBaseUrl.replace(/\/+$/, "")}/api/slides/media/${logoTok}`;
        }
      } catch {
        // Non-fatal: continue building deck without cover logo
      }
    }

    const { structureRequests, imageRequests, slideTextRegistry } = buildSlidesApiRequests({
      storyboard,
      theme,
      imagesBySlideId,
      sources: current.sources || [],
      dateLabel: dateCtx.fullDate,
      initialSlideIdToDelete,
      slideIdsToDelete,
      idPrefix: revIdPrefix,
      brandName: brandKit?.brandName,
      brandLogoUrl,
    });

    // Batch 1: All slides, elevated surfaces, typography, tables, chevrons, matrices, clickable links (auto-chunked for 25-30 slide decks!)
    await sendSlidesBatches(googleAccessToken, presentationId, structureRequests, 90_000);

    // Batch 2: Embed Nano Banana artwork & borderless 2400px charts (resilient per-image fallback)
    let embeddedVisualCount = 0;
    if (imageRequests.length > 0) {
      if (
        !(await checkpoint(
          "building",
          `Embedding ${imageRequests.length} bespoke visuals & charts...`,
          80,
        ))
      ) {
        return;
      }
      try {
        await gslidesBatchUpdate(
          googleAccessToken,
          presentationId,
          imageRequests.map(i => i.request),
          90_000,
        );
        embeddedVisualCount = imageRequests.length;
      } catch (batchErr: any) {
        console.warn("[slides-studio] Batch image insert fell back to individual inserts:", batchErr?.message || batchErr);
        for (const item of imageRequests) {
          try {
            await gslidesBatchUpdate(googleAccessToken, presentationId, [item.request], 45_000);
            embeddedVisualCount++;
          } catch (singleErr: any) {
            console.warn(`[slides-studio] Single image insert skipped (${item.slideId}):`, singleErr?.message || singleErr);
          }
        }
      }
    }

    // Batch 3: Native Presenter Speaker Notes
    if (!(await checkpoint("building", "Writing presenter speaker notes...", 88))) return;
    try {
      const notesMap = await gslidesGetSlideNotesIds(googleAccessToken, presentationId);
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
        await sendSlidesBatches(googleAccessToken, presentationId, noteRequests, 45_000);
      }
    } catch (notesErr: any) {
      console.warn("[slides-studio] Speaker notes warning:", notesErr?.message || notesErr);
    }

    // Stage 4: Automated Multimodal Vision QA Loop (inspects rendered slide PNGs & patches overflow)
    let qaFixes = 0;
    if (!(await checkpoint("building", "Running Multimodal Vision QA on rendered slides...", 93))) return;
    try {
      qaFixes = await runVisualQaAndPatch({
        ai,
        googleAccessToken,
        presentationId,
        storyboard,
        slideTextRegistry,
        userId,
      });
    } catch (qaErr: any) {
      console.warn("[slides-studio] Vision QA skipped (non-fatal):", qaErr?.message || qaErr);
    }

    // File presentation neatly into "Meeker Presentations" folder in Google Drive (skip redundant move on in-place update)
    let folderUrl: string | undefined = current.googleSlidesFolderUrl;
    if (!updatedInPlace) {
      if (!(await checkpoint("building", "Filing deck into Meeker Presentations...", 97))) return;
      try {
        const folder = await gdriveEnsureFolder(googleAccessToken, "Meeker Presentations");
        folderUrl = folder.webViewLink;
        await gdriveMoveFileToFolder(googleAccessToken, presentationId, folder.id);
      } catch (folderErr: any) {
        console.warn("[slides-studio] Drive folder move warning:", folderErr?.message || folderErr);
      }
    }

    const now = new Date().toISOString();
    const qaSuffix = qaFixes > 0 ? ` · ${qaFixes} QA polish${qaFixes === 1 ? "" : "es"}` : "";
    const latestForVariants = (await store.getWhitePaperReport(userId, current.id)) || current;
    const finalDeckTitle = updatedInPlace ? safeDeckTitle : presentationTitle;
    const nextVariants = buildNextSlidesVariants({
      latest: latestForVariants,
      priorMeta: opts.priorDeckMeta,
      presentationId,
      presentationUrl,
      folderUrl,
      title: finalDeckTitle,
      style,
      visualTheme: resolvedVisualTheme,
      deckMode,
      slideCount: totalSlides,
      narrativeArcName: storyboard.narrativeArcName,
      createdAt: now,
    });
    await checkpoint(
      "completed",
      `${totalSlides} slides · ${embeddedVisualCount} visuals${qaSuffix} ${updatedInPlace ? "updated in Google Slides" : "saved to Google Slides"}`,
      100,
      {
        googleSlidesId: presentationId,
        googleSlidesUrl: presentationUrl,
        googleSlidesFolderUrl: folderUrl,
        googleSlidesTitle: finalDeckTitle,
        googleSlidesStyle: style,
        googleSlidesThemeId: resolvedVisualTheme.id,
        googleSlidesMode: deckMode,
        googleSlidesCount: totalSlides,
        googleSlidesVisualCount: embeddedVisualCount,
        googleSlidesQaFixes: qaFixes,
        slidesVariants: nextVariants,
        narrativeArcName: storyboard.narrativeArcName,
        narrativeArcReasoning: storyboard.narrativeArcReasoning,
        editorialScoreSummary: storyboard.editorialScoreSummary,
        googleSlidesError: undefined,
        exportedToSlidesAt: now,
      },
    );

    console.log(
      `[slides-studio] ${updatedInPlace ? "Refined in-place" : "Created"} Google Slides "${finalDeckTitle}" (${presentationId}, ${totalSlides} slides, ${embeddedVisualCount} visuals, mode=${deckMode}, style=${style}, theme=${resolvedVisualTheme.id}, variants=${nextVariants.length}, qaFixes=${qaFixes}, arc="${storyboard.narrativeArcName || "default"}")`,
    );
    notifyUserJobCompletePush(store, userId, {
      title: updatedInPlace ? "Google Slides Updated" : "Google Slides Deck Ready",
      body: `${finalDeckTitle} · ${totalSlides} slides ${updatedInPlace ? "refined in Google Slides." : "saved to Google Slides."}`,
      deepLink: `meeker://research?id=${encodeURIComponent(current.actionItemId || current.id)}`,
      threadId: "meeker-slides",
    }).catch(() => {});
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
    reg.finish();
    if (tokensToClean.length > 0) {
      await Promise.all(tokensToClean.map(t => store.deleteEphemeralSlideMediaToken(t).catch(() => {})));
    }
  }
}

// ---- 8b. Targeted On-Demand Slide Deck Critique Presets --------------------

export interface SlideCritiqueFinding {
  slideNumber?: number;
  severity: "high" | "medium" | "low";
  dimension: string;
  issue: string;
  suggestion: string;
}

export interface SlideCritiqueResult {
  preset: SlideCritiquePreset;
  headline: string;
  summary: string;
  estimatedMinutes: number;
  narrativeArcName?: string;
  findings: SlideCritiqueFinding[];
  suggestedRefinementPrompt: string;
}

const CRITIQUE_PRESET_META: Record<
  SlideCritiquePreset,
  { label: string; focus: string; defaultRefinement: string }
> = {
  counter_narrative: {
    label: "Counter-Narrative Red Team",
    focus:
      "Act as a sharp, fair skeptic in the room. Identify the deck's weakest assumptions, unaddressed counter-arguments, missing risks or tradeoffs, one-sided comparisons, and any overconfident claims that need honest caveats or stronger proof.",
    defaultRefinement:
      "Strengthen the deck against skeptical pushback: add explicit tradeoff caveats, address the strongest counter-argument directly, and ground every bold claim with verified baselines.",
  },
  throughline: {
    label: "Throughline & Horizontal Logic",
    focus:
      "Audit horizontal logic by reading ONLY the slide titles from Slide 1 to the end. Flag passive topic labels ('Overview', 'Background'), broken causal jumps between consecutive slides, redundant slides that don't advance the narrative arc, and weak transitions in speakerNotes.",
    defaultRefinement:
      "Tighten the horizontal throughline: rewrite passive titles into decisive causal action headlines, smooth beat-to-beat transitions in speaker notes, and eliminate redundant points.",
  },
  belief_shift: {
    label: "Belief Shift & Audience Persuasion",
    focus:
      "Evaluate whether the deck starts from the audience's current mental model, builds credible tension and proof, and lands a memorable shift in understanding or conviction by the closing slide. Flag missed opportunities for concrete contrast, human-scale consequences, or clearer closing synthesis.",
    defaultRefinement:
      "Sharpen the belief shift: anchor the opening in the audience's starting assumption, amplify the contrast between current reality and the key insight, and make the closing takeaways concrete and memorable.",
  },
  cold_open: {
    label: "Cold Open & First-3-Slides Hook",
    focus:
      "Audit Slides 1–3 ruthlessly for immediate hook strength, clarity of stakes, and elimination of throat-clearing. Flag generic covers, buried conclusions, slow setup before the core question appears, and weak opening speaker notes.",
    defaultRefinement:
      "Upgrade Slides 1–3 for a sharper cold open: open with a concrete hook and unmistakable stakes, lead with the core thesis immediately, and tighten the opening speaker notes.",
  },
  timing: {
    label: "Pacing, Density & Delivery Timing",
    focus:
      "Audit pacing, spoken duration, on-slide word density, and breather cadence. Flag overloaded slides that will stall delivery or overwhelm viewers at projection scale, recommend exact bullets to move into speakerNotes, and suggest where to trim or split to hit a crisp delivery rhythm.",
    defaultRefinement:
      "Tighten pacing and visual breathing room: trim dense slides to <= 3 concise bullets, push nuance into speaker notes, and streamline slow transitions for a crisp delivery cadence.",
  },
};

function synthesizeLightweightStoryboardFromReport(report: WhitePaperReport): DeckStoryboard {
  const mode = normalizeSlideDeckMode(report.googleSlidesMode);
  const style = normalizeReportStyle(report.googleSlidesStyle || report.style);
  const slides: SlideSpec[] = [
    {
      id: "slide_01",
      layout: "cover",
      title: stripMd(report.googleSlidesTitle || report.title || report.query || "Presentation").slice(0, 110),
      subtitle: stripMd(report.subtitle || report.abstract).slice(0, 180),
      speakerNotes: `Welcome everyone. Today we examine ${report.title}.`,
    },
  ];

  if (report.keyMetrics && report.keyMetrics.length > 0) {
    slides.push({
      id: "slide_02",
      layout: "executive_summary",
      title: stripMd(report.abstract.split(/[.!?]/)[0] || report.title).slice(0, 110),
      callout: stripMd(report.abstract).slice(0, 210),
      metrics: report.keyMetrics.slice(0, 4).map(m => ({
        value: stripMd(m.value).slice(0, 20),
        label: stripMd(m.label).slice(0, 44),
        note: m.note ? stripMd(m.note).slice(0, 72) : undefined,
      })),
      speakerNotes: stripMd(report.abstract).slice(0, 600),
    });
  }

  const mdSections = String(report.markdown || "")
    .split(/\n(?=##\s+)/)
    .map(block => block.trim())
    .filter(Boolean);

  for (const block of mdSections.slice(0, 8)) {
    const lines = block.split("\n");
    const headingMatch = lines[0]?.match(/^##\s+(.+)$/);
    const heading = stripMd(headingMatch ? headingMatch[1] : report.title).slice(0, 96);
    const bodyText = stripMd((headingMatch ? lines.slice(1) : lines).join(" "));
    if (!bodyText) continue;
    const sentences = bodyText
      .split(/(?<=[.!?])\s+/)
      .map(s => s.trim())
      .filter(s => s.length >= 16);
    const bullets: SlideBullet[] = sentences.slice(0, 3).map((sent, idx) => ({
      lead: `Point ${idx + 1}`,
      body: sent.slice(0, 150),
    }));
    slides.push({
      id: `slide_${String(slides.length + 1).padStart(2, "0")}`,
      layout: slides.length % 2 === 0 ? "split_visual_right" : "split_visual_left",
      title: heading,
      bullets: bullets.length > 0 ? bullets : [{ lead: "Overview", body: bodyText.slice(0, 150) }],
      speakerNotes: bodyText.slice(0, 800),
    });
  }

  slides.push({
    id: `slide_${String(slides.length + 1).padStart(2, "0")}`,
    layout: "closing_takeaways",
    title: "Key Takeaways & Verified Sources",
    bullets: [
      { lead: "Core Thesis", body: stripMd(report.abstract).slice(0, 145) || stripMd(report.title) },
    ],
    speakerNotes: "Thank you for joining. Let us open the floor for discussion.",
  });

  return normalizeDeckStoryboard(
    {
      deckTitle: report.googleSlidesTitle || report.title,
      deckSubtitle: report.subtitle || report.abstract.slice(0, 140),
      narrativeArcName: report.narrativeArcName,
      narrativeArcReasoning: report.narrativeArcReasoning,
      slides,
    },
    report,
    style,
    mode,
  );
}

/**
 * Runs a targeted editorial critique preset (`counter_narrative`, `throughline`, `belief_shift`,
 * `cold_open`, or `timing`) against the saved slide deck storyboard (combining deterministic
 * timing/copy-leak/grounding diagnostics with a focused Gemini critique pass) and returns
 * structured findings + a ready-to-apply `suggestedRefinementPrompt`.
 */
export async function critiqueWhitePaperSlides(opts: {
  store: DataStore;
  userId: string;
  reportId: string;
  preset: SlideCritiquePreset;
  fallbackReport?: FallbackWhitePaperSeed;
}): Promise<SlideCritiqueResult> {
  const { store, userId, reportId, preset, fallbackReport } = opts;
  const presetMeta = CRITIQUE_PRESET_META[preset] || CRITIQUE_PRESET_META.throughline;

  const report = await hydrateFallbackWhitePaperReport({
    store,
    userId,
    reportId,
    fallbackReport,
    purpose: "Google Slides critique",
  });
  if (!report) {
    throw new Error("Research report not found");
  }

  // Load saved storyboard asset blob (primary ID + legacy alias fallback), else synthesize cleanly
  let storyboard: DeckStoryboard | null = null;
  for (const blobId of [SLIDES_STORYBOARD_BLOB_ID, "slides-storyboard"]) {
    try {
      const blob = await store.getWhitePaperAssetBlob(userId, report.id, blobId);
      if (blob?.data) {
        const parsed = JSON.parse(blob.data.toString("utf8"));
        if (parsed && Array.isArray(parsed.slides) && parsed.slides.length >= 2) {
          storyboard = parsed as DeckStoryboard;
          break;
        }
      }
    } catch {
      // Try next fallback
    }
  }
  if (!storyboard) {
    storyboard = synthesizeLightweightStoryboardFromReport(report);
  }

  // Deterministic diagnostics (always run — instant & 100% factual)
  const timing = estimateDeckTiming(storyboard.slides);
  const copyLeaks = detectAudienceCopyLeaks(storyboard.slides);
  const paperNumbers = extractPaperNumbers(buildReportNumberSource(report));
  const ungrounded = findUngroundedSlideNumbers(storyboard.slides, paperNumbers);
  const health = computeEditorialHealthSummary(storyboard.slides, paperNumbers);

  const deterministicFindings: SlideCritiqueFinding[] = [];
  for (const leak of copyLeaks.slice(0, 3)) {
    deterministicFindings.push({
      slideNumber: leak.slideNumber,
      severity: "high",
      dimension: "audienceCopy",
      issue: `Audience-visible ${leak.field} contains internal or meta phrasing ("${leak.matchedText}").`,
      suggestion: `Rewrite ${leak.field} into direct subject-matter copy for the live audience.`,
    });
  }

  const ungroundedSlides = new Map<number, string[]>();
  for (const u of ungrounded) {
    const list = ungroundedSlides.get(u.slideNumber) || [];
    if (list.length < 3 && !list.includes(u.token)) {
      list.push(u.token);
      ungroundedSlides.set(u.slideNumber, list);
    }
  }
  for (const [slideNumber, tokens] of Array.from(ungroundedSlides.entries()).slice(0, 3)) {
    deterministicFindings.push({
      slideNumber,
      severity: "high",
      dimension: "substance",
      issue: `Contains numeric figure(s) not matched in the source research: ${tokens.join(", ")}.`,
      suggestion: `Verify these figures against the source paper or replace with grounded qualitative framing.`,
    });
  }

  if (preset === "timing" || timing.denseSlideIndices.length > 0) {
    for (const idx of timing.denseSlideIndices.slice(0, 3)) {
      deterministicFindings.push({
        slideNumber: idx + 1,
        severity: preset === "timing" ? "high" : "medium",
        dimension: "delivery",
        issue: `Slide ${idx + 1} ("${storyboard.slides[idx].title.slice(0, 48)}") is text-dense (~${timing.perSlideSeconds[idx]}s estimated talk time).`,
        suggestion: "Trim visible slide copy to 2–3 punchy points and move supporting explanation into speakerNotes.",
      });
    }
  }

  // Targeted Gemini critique pass for the selected preset
  const slideDigest = storyboard.slides.map((s, idx) => ({
    slideNumber: idx + 1,
    layout: s.layout,
    beatName: s.beatName,
    purpose: s.purpose,
    title: s.title,
    subtitle: s.subtitle,
    callout: s.callout,
    bullets: s.bullets?.map(b => `${b.lead ? `${b.lead}: ` : ""}${b.body}`),
    metrics: s.metrics?.map(m => `${m.value} ${m.label}`),
    pillars: s.pillars?.map(p => `${p.title}: ${p.body}`),
    tableSummary: s.table ? `${s.table.headers.join(" | ")} (${s.table.rows.length} rows)` : undefined,
    contrastSummary: s.contrast ? `${s.contrast.leftTitle} vs ${s.contrast.rightTitle}` : undefined,
    quote: s.quote?.quote,
    visualSource: s.visual?.source,
    estimatedSeconds: timing.perSlideSeconds[idx],
    speakerNotes: s.speakerNotes.slice(0, 320),
  }));

  const narrativeArcName = storyboard.narrativeArcName || report.narrativeArcName;
  const prompt = `You are a Principal Presentation Coach running the "${presetMeta.label}" critique preset (${preset}).

CRITIQUE FOCUS:
${presetMeta.focus}

DECK CONTEXT:
- Title: ${storyboard.deckTitle}
- Narrative Arc: ${narrativeArcName || "Unspecified"}
- Audience Persona: ${storyboard.audiencePersona || storyboard.audienceTone || "general"}
- Goal: ${storyboard.presentationGoal || "inform"}
- Slide Count: ${storyboard.slides.length} slides (~${timing.totalMinutes} min at 140 WPM, avg ${timing.averageSecondsPerSlide}s/slide)
- Editorial Health: ${health.summary}
- Dense Slide Numbers: ${timing.denseSlideIndices.map(i => i + 1).join(", ") || "None"}

SLIDE STORYBOARD DIGEST:
${JSON.stringify(slideDigest)}

SOURCE RESEARCH CONTEXT (WATERFILLED):
${waterfillMarkdownSections(report.markdown, 8_000)}

INSTRUCTIONS:
- Return 3 to 6 razor-sharp, concrete, slide-specific findings tailored strictly to the "${preset}" preset.
- Cite exact 1-based \`slideNumber\` whenever a finding applies to a specific slide (omit \`slideNumber\` only for deck-wide structural points).
- Also craft ONE ready-to-apply \`suggestedRefinementPrompt\` (2–3 specific sentences) that the user can send directly to the slide refiner to fix the top issues in one click.

Return ONLY valid JSON:
{
  "headline": "Sharp 1-line executive verdict (<= 90 chars)",
  "summary": "2-3 sentence synthesis of the deck's strengths and highest-leverage improvements for this preset.",
  "findings": [
    {
      "slideNumber": 2,
      "severity": "high | medium | low",
      "dimension": "story | substance | economy | visualPlan | delivery | briefFit",
      "issue": "Specific concrete weakness observed in the deck",
      "suggestion": "Concrete actionable fix"
    }
  ],
  "suggestedRefinementPrompt": "Ready-to-run refinement instruction referencing exact slide numbers and edits."
}`;

  let llmHeadline = "";
  let llmSummary = "";
  let llmFindings: SlideCritiqueFinding[] = [];
  let llmRefinement = "";

  try {
    const ai = createGenAIClient();
    const res = await ai.models.generateContent({
      model: WHITEPAPER_FAST_MODEL,
      contents: prompt,
      config: {
        responseMimeType: "application/json",
        temperature: 0.25,
        maxOutputTokens: 3_072,
      },
    });
    const parsed = JSON.parse(cleanJsonString(res.text || "{}"));
    llmHeadline = stripMd(parsed?.headline || "").slice(0, 120);
    llmSummary = stripMd(parsed?.summary || "").slice(0, 480);
    llmRefinement = stripMd(parsed?.suggestedRefinementPrompt || "").slice(0, 600);
    if (Array.isArray(parsed?.findings)) {
      llmFindings = parsed.findings
        .slice(0, 8)
        .map((f: any): SlideCritiqueFinding | null => {
          const issue = stripMd(f?.issue || "").slice(0, 240);
          const suggestion = stripMd(f?.suggestion || "").slice(0, 260);
          if (!issue || !suggestion) return null;
          const rawSlide = Number(f?.slideNumber);
          const slideNumber =
            Number.isInteger(rawSlide) && rawSlide >= 1 && rawSlide <= storyboard!.slides.length
              ? rawSlide
              : undefined;
          const severity: "high" | "medium" | "low" =
            f?.severity === "high" || f?.severity === "low" ? f.severity : "medium";
          const dimension = stripMd(f?.dimension || preset).slice(0, 32) || preset;
          return {
            ...(slideNumber !== undefined ? { slideNumber } : {}),
            severity,
            dimension,
            issue,
            suggestion,
          };
        })
        .filter((f: SlideCritiqueFinding | null): f is SlideCritiqueFinding => f !== null);
    }
  } catch (err: any) {
    console.warn(`[slides-studio] Slide critique (${preset}) fell back to deterministic diagnostics:`, err?.message || err);
  }

  // Merge deterministic + LLM findings cleanly, sorting high -> medium -> low
  const severityRank: Record<SlideCritiqueFinding["severity"], number> = { high: 0, medium: 1, low: 2 };
  const merged = [...deterministicFindings, ...llmFindings];
  const deduped: SlideCritiqueFinding[] = [];
  const seenKeys = new Set<string>();
  for (const f of merged) {
    const key = `${f.slideNumber ?? "deck"}::${f.dimension}::${f.issue.slice(0, 48).toLowerCase()}`;
    if (seenKeys.has(key)) continue;
    seenKeys.add(key);
    deduped.push(f);
  }
  deduped.sort((a, b) => severityRank[a.severity] - severityRank[b.severity] || (a.slideNumber ?? 999) - (b.slideNumber ?? 999));

  const finalFindings = deduped.slice(0, 8);
  const headline =
    llmHeadline
    || `${presetMeta.label}: ${finalFindings.length === 0 ? "Deck passes cleanly" : `${finalFindings.length} targeted improvement${finalFindings.length === 1 ? "" : "s"} identified`}`;
  const summary =
    llmSummary
    || `${health.summary}. Estimated delivery is ~${timing.totalMinutes} minutes across ${storyboard.slides.length} slides${narrativeArcName ? ` using the ${narrativeArcName} arc` : ""}.`;
  const suggestedRefinementPrompt =
    llmRefinement
    || (finalFindings.length > 0
      ? `${presetMeta.defaultRefinement} Specifically: ${finalFindings
          .slice(0, 3)
          .map(f => `${f.slideNumber ? `Slide ${f.slideNumber}: ` : ""}${f.suggestion}`)
          .join(" ")}`
      : presetMeta.defaultRefinement);

  return {
    preset,
    headline,
    summary,
    estimatedMinutes: timing.totalMinutes,
    ...(narrativeArcName ? { narrativeArcName } : {}),
    findings: finalFindings,
    suggestedRefinementPrompt,
  };
}

// ---- 9. Built-In Deterministic Self-Check (All 15 Layouts + QA Patches) ----

if (import.meta.url && process.argv[1] === fileURLToPath(import.meta.url)) {
  // 1. Verify hexToRgb, all 5 themes, & all 4 Deck Modes
  for (const st of ["editorial", "consulting", "academic", "technical", "minimalist"] as ReportStyle[]) {
    const t = getSlideTheme(st);
    assert.ok(t.displayFont.length > 0 && t.canvasBgHex.startsWith("#") && t.darkBgHex.startsWith("#"));
    assert.ok(t.cardShadow.red >= 0 && t.cardShadow.red <= 1);
  }
  assert.equal(normalizeSlideDeckMode("board"), "executive");
  assert.equal(normalizeSlideDeckMode("keynote"), "keynote");
  assert.equal(normalizeSlideDeckMode("tech"), "technical");
  assert.equal(normalizeSlideDeckMode(undefined), "strategy");

  // 2. Verify PNG header dimension parser + aspect ratio fitter
  const fakePng = Buffer.alloc(24);
  fakePng[0] = 0x89; fakePng[1] = 0x50; fakePng[2] = 0x4e; fakePng[3] = 0x47;
  fakePng.writeUInt32BE(1920, 16);
  fakePng.writeUInt32BE(1080, 20);
  assert.deepEqual(parseImageDimensions(fakePng, "image/png"), { width: 1920, height: 1080 });

  const fitted = fitBoxToAspect({ x: 100, y: 100, w: 300, h: 300 }, 1920, 1080);
  assert.equal(fitted.w, 300);
  assert.ok(Math.abs(fitted.h - 168.75) < 0.05);

  // 3. Verify ALL 15 layouts render valid Google Slides API v1 requests with zero empty insertText
  const sampleReport: WhitePaperReport = {
    id: "wp_test_v2",
    userId: "u1",
    actionItemId: "act_1",
    query: "Enterprise AI Agents 2026",
    title: "Architecting Enterprise AI Agent Platforms",
    subtitle: "Production reliability, latency economics, and governance in 2026",
    abstract: "Enterprise teams are transitioning from chat assistants to verified multi-agent execution loops.",
    keyMetrics: [
      { label: "CI Triage Reduction", value: "-64%", note: "median P50" },
      { label: "Verification Pass", value: "94.2%", note: "sandboxed runs" },
    ],
    markdown: "## Context\nMulti-agent systems scale safely with deterministic verification.",
    sources: [
      { uri: "https://cloud.google.com/architecture", title: "Google Cloud Architecture Center" },
      { uri: "https://ai.google.dev/gemini-api/docs", title: "Gemini API Developer Docs" },
    ],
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
      visualArtBible: "Warm architectural editorial illustration with crisp tungsten studio lighting.",
      slides: [
        { layout: "cover", eyebrow: "MEEKER RESEARCH", title: sampleReport.title, subtitle: sampleReport.subtitle, visual: { source: "generate_nano_banana", aspectRatio: "3:4", prompt: "Editorial hero composition" }, speakerNotes: "Intro." },
        { layout: "executive_summary", eyebrow: "SUMMARY", title: "Autonomous loops cut delivery latency by 64%", callout: sampleReport.abstract, metrics: [
          { value: "-64%", label: "CI Triage Time", note: "2026 benchmark" },
          { value: "94.2%", label: "Verification Rate", note: "sandboxed CI" },
          { value: "3.4x", label: "PR Throughput", note: "enterprise median" },
          { value: "18 ms", label: "Policy Gate", note: "P99 overhead" },
        ], speakerNotes: "Summary." },
        { layout: "big_stat_spotlight", eyebrow: "INFLECTION", title: "Verified execution cuts production spend by more than half", metrics: [{ value: "-58%", label: "Net Inference Cost", note: "Hybrid Flash + Pro routing with context caching" }], bullets: [
          { lead: "Prompt Caching", body: "Shared repository prefixes cut repeated token fees." },
          { lead: "Model Tiering", body: "Flash executes deterministic checks; Pro synthesizes." },
        ], callout: "Architecture beats brute-force scaling on every enterprise cost curve.", speakerNotes: "Big stat." },
        { layout: "two_column_contrast", eyebrow: "SHIFT", title: "Verified loops replace fragile single-prompt chat assistants", contrast: {
          leftTitle: "Legacy Chat Assistants",
          leftTag: "BEFORE",
          leftPoints: [
            { lead: "Manual Verification", body: "Engineers audit every snippet by hand." },
            { lead: "Stale Context", body: "No persistent memory across sessions." },
          ],
          rightTitle: "Autonomous Verified Loops",
          rightTag: "TARGET STATE",
          rightPoints: [
            { lead: "CI-Gated Patches", body: "Sandboxed build and test suites gate every merge." },
            { lead: "Shared Memory Bank", body: "Decisions persist cleanly across every run." },
          ],
        }, callout: "Teams adopting CI-gated agent loops ship 3.4x faster with fewer regressions.", speakerNotes: "Contrast." },
        { layout: "section_divider", sectionNumber: "01", eyebrow: "PART ONE", title: "Architecture & Verification Loops", subtitle: "Separating planning from deterministic execution.", visual: { source: "generate_nano_banana", aspectRatio: "3:4", prompt: "Atmospheric geometric light beams" }, speakerNotes: "Divider." },
        { layout: "split_visual_right", eyebrow: "COST BRIDGE", title: "Prompt caching and routing drive 58% unit-cost savings", bullets: [
          { lead: "Baseline Spend", body: "Unoptimized frontier inference averages $12/M tokens." },
          { lead: "Prompt Caching", body: "Shared context drops $4.2/M immediately." },
          { lead: "Flash Routing", body: "Routine extraction shifts to Flash (-$3.5/M)." },
          { lead: "Policy Overhead", body: "Deterministic verification adds only +$0.7/M." },
        ], callout: "Net cost settles at $5.0/M tokens with higher test pass rates.", visual: {
          source: "render_chart",
          chartSpec: {
            kind: "waterfall",
            title: "Inference Cost Bridge ($/M tokens)",
            unit: "$",
            points: [
              { label: "Baseline", value: 12 },
              { label: "Cache", value: -4.2 },
              { label: "Flash Route", value: -3.5 },
              { label: "Guardrails", value: 0.7 },
              { label: "Net Cost", value: 5.0, highlight: true },
            ],
          },
        }, speakerNotes: "Split right chart." },
        { layout: "split_visual_left", eyebrow: "ECONOMICS", title: "Hybrid routing sustains sub-second interactive triage", bullets: [
          { lead: "Fast Path", body: "Flash handles structured parsing in under 200ms." },
          { lead: "Deep Path", body: "Pro runs asynchronous multi-track synthesis." },
        ], visual: { source: "generate_nano_banana", aspectRatio: "4:3", prompt: "Editorial illustration of dual-lane routing" }, speakerNotes: "Split left." },
        { layout: "quote_insight", eyebrow: "CORE PRINCIPLE", title: "Verification beats raw parameter count", quote: {
          quote: "In production software engineering, deterministic verification harnesses outperform raw model scale by a factor of three.",
          attribution: "2026 Enterprise SDLC Benchmark",
          role: "Meeker Research Synthesis",
          context: "Across 140 production repositories",
        }, speakerNotes: "Quote breather." },
        { layout: "two_by_two_matrix", eyebrow: "PRIORITIZATION", title: "Target high-impact, deterministic workflows first", matrix: {
          xAxisLabel: "VERIFICATION DETERMINISM",
          xLowLabel: "Subjective",
          xHighLabel: "Deterministic",
          yAxisLabel: "BUSINESS IMPACT",
          yLowLabel: "Low",
          yHighLabel: "High",
          highlightIndex: 1,
          quadrants: [
            { title: "Human-in-Loop Drafts", body: "Strategy memos and design proposals.", tag: "Assistive" },
            { title: "CI-Gated Autonomy", body: "Migrations, tests, triage, and security patches.", tag: "Winning Zone" },
            { title: "Defer", body: "Low-volume bespoke admin work.", tag: "Skip" },
            { title: "Auto-Scripting", body: "Formatting and lint cleanup.", tag: "Quick Win" },
          ],
        }, speakerNotes: "2x2 Matrix." },
        { layout: "process_chevron_flow", eyebrow: "PIPELINE", title: "Four-stage execution loop guarantees auditability", processSteps: [
          { step: "01", title: "Ingest", body: "Ground request in repo & policy context.", metric: "<120 ms" },
          { step: "02", title: "Plan", body: "Decompose into bounded atomic edits.", metric: "SCQA" },
          { step: "03", title: "Verify", body: "Run compiler, tests, and secret scans.", metric: "94.2% pass" },
          { step: "04", title: "Ship", body: "Open PR with immutable provenance log.", metric: "Zero-trust" },
        ], callout: "Every stage emits structured ADK telemetry for audit compliance.", speakerNotes: "Process flow." },
        { layout: "full_visual_showcase", eyebrow: "BLUEPRINT", title: "Reference 4-layer autonomous platform topology", callout: "Control plane, sandboxed workers, memory bank, and policy guardrails.", visual: { source: "generate_nano_banana", modelTier: "nano_banana_pro", aspectRatio: "16:9", prompt: "Clean architecture diagram" }, speakerNotes: "Full visual." },
        { layout: "three_pillars", eyebrow: "PILLARS", title: "Three non-negotiable guardrails for production scale", pillars: [
          { number: "01", title: "Least Privilege", body: "Scoped short-lived tokens per agent task.", tag: "Zero Trust" },
          { number: "02", title: "Idempotent Writes", body: "Every side effect supports safe retries.", tag: "Reliability" },
          { number: "03", title: "Human Escalation", body: "Ambiguous decisions pause for explicit consent.", tag: "Governance" },
        ], speakerNotes: "Three pillars." },
        { layout: "comparison_table", eyebrow: "BENCHMARKS", title: "Plan + Verify delivers the highest reliability-per-dollar", table: {
          headers: ["Pattern", "P95 Latency", "Pass Rate", "Unit Cost"],
          rows: [
            ["Single Prompt", "1.8 s", "61%", "$12.0/M"],
            ["Plan + Verify", "4.2 s", "94%", "$5.0/M"],
            ["Parallel Swarm", "3.1 s", "96%", "$7.4/M"],
          ],
          highlightColumn: 2,
        }, callout: "Numeric columns right-align cleanly and spotlight the winning reliability tier.", speakerNotes: "Table." },
        { layout: "recommendations_roadmap", eyebrow: "ROADMAP", title: "90-day enterprise rollout sequence", roadmap: [
          { phase: "Phase 1", horizon: "Days 1–30", title: "Read-Only Pilot", actions: ["Deploy repo indexing", "Measure baseline triage"], impact: "Zero prod risk" },
          { phase: "Phase 2", horizon: "Days 31–60", title: "Sandboxed PRs", actions: ["Enable CI-gated patches", "Add human approval"], impact: "40% faster reviews" },
          { phase: "Phase 3", horizon: "Days 61–90", title: "Full Platform", actions: ["Roll out org-wide", "Enforce policy telemetry"], impact: "3x velocity" },
        ], speakerNotes: "Roadmap." },
        { layout: "closing_takeaways", eyebrow: "CLOSING", title: "Key Takeaways & Next Steps", bullets: [
          { lead: "Start with Verification", body: "Deterministic test harnesses unlock safe autonomy." },
          { lead: "Route Intentionally", body: "Match model tier to task complexity." },
          { lead: "Ship in Phases", body: "Expand scope only after telemetry proves stability." },
        ], speakerNotes: "Closing." },
      ],
    },
    sampleReport,
    "editorial",
    "strategy",
  );

  assert.equal(storyboard.slides.length, 15);
  assert.ok(storyboard.visualArtBible.length > 10);
  assert.equal(storyboard.slides[5].visual?.source, "render_chart");
  assert.equal(storyboard.slides[5].visual?.chartSpec?.kind, "waterfall");

  const images = new Map<string, MaterializedSlideImage>();
  for (const s of storyboard.slides) {
    if (s.visual) {
      images.set(s.id, {
        slideId: s.id,
        assetId: `slide-vis-${s.id}`,
        fileName: `${s.id}.png`,
        mimeType: "image/png",
        width: s.layout === "cover" || s.layout === "section_divider" ? 1200 : 1600,
        height: s.layout === "cover" || s.layout === "section_divider" ? 1600 : 1200,
        url: `https://meeker-cloud.example.run.app/api/slides/media/deadbeef`,
        token: "deadbeef",
        caption: "Sample visual",
        sourceNote: "Nano Banana 3",
        generatedByNanoBanana: s.visual.source === "generate_nano_banana",
        borderless: s.visual.source === "render_chart",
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

  assert.ok(built.structureRequests.length > 250);
  assert.ok(built.imageRequests.length >= 4);
  assert.ok(built.slideTextRegistry.size >= 10);

  // Verify native hanging indent (`indentStart: 13pt`, `indentFirstLine: 0pt`)
  assert.ok(
    built.structureRequests.some(
      r => (r.updateParagraphStyle as any)?.style?.indentStart?.magnitude === 13
        && (r.updateParagraphStyle as any)?.style?.indentFirstLine?.magnitude === 0,
    ),
    "Expected native hanging indent on styled bullets",
  );

  // Verify clickable hyperlinks on Verified Sources
  assert.ok(
    built.structureRequests.some(
      r => (r.updateTextStyle as any)?.style?.link?.url === "https://cloud.google.com/architecture",
    ),
    "Expected clickable hyperlink in Verified Sources",
  );

  // Verify Economist-style hidden OUTER & INNER_VERTICAL table borders (alpha: 0, no invalid propertyState!)
  assert.ok(
    built.structureRequests.some(
      r => (r.updateTableBorderProperties as any)?.borderPosition === "OUTER"
        && (r.updateTableBorderProperties as any)?.tableBorderProperties?.tableBorderFill?.solidFill?.alpha === 0,
    ),
    "Expected transparent OUTER table border",
  );
  assert.ok(
    built.structureRequests.some(
      r => (r.updateTableBorderProperties as any)?.borderPosition === "INNER_VERTICAL"
        && (r.updateTableBorderProperties as any)?.tableBorderProperties?.tableBorderFill?.solidFill?.alpha === 0,
    ),
    "Expected transparent INNER_VERTICAL table border",
  );

  // Verify numeric columns right-aligned in comparison table
  assert.ok(
    built.structureRequests.some(
      r => (r.updateParagraphStyle as any)?.cellLocation?.columnIndex === 2
        && (r.updateParagraphStyle as any)?.style?.alignment === "END",
    ),
    "Expected right-aligned numeric column in comparison table",
  );

  // Verify CHEVRON shape emitted for process_chevron_flow
  assert.ok(
    built.structureRequests.some(r => (r.createShape as any)?.shapeType === "CHEVRON"),
    "Expected CHEVRON shapes in process_chevron_flow",
  );

  // Verify proportional table column widths & row heights emitted for comparison_table
  assert.ok(
    built.structureRequests.some(r => Boolean(r.updateTableColumnProperties)),
    "Expected proportional updateTableColumnProperties in comparison_table",
  );
  assert.ok(
    built.structureRequests.some(r => Boolean(r.updateTableRowProperties)),
    "Expected updateTableRowProperties in comparison_table",
  );

  // Verify deterministic geometry solver prevents overflow in tight boxes, chevrons & tables
  const tightRoadmapFit = fitTextToBox(
    "Enterprise Multi-Region Autonomous Rollout & Governance Enforcement Architecture Phase",
    130,
    38,
    { fontSize: 13, fontFamily: "Playfair Display", weight: 700 },
  );
  assert.ok(tightRoadmapFit.wasShrunk, "Expected narrow roadmap title to shrink cleanly");
  assert.ok(tightRoadmapFit.estimatedHeight <= 38.5, `Expected fitted height <= 38.5pt, got ${tightRoadmapFit.estimatedHeight}`);

  const tightChevronFit = fitTextToBox("01  Enterprise Discovery & Governance Intake", 122, 44, {
    fontSize: 11,
    shapeType: "CHEVRON",
    weight: 700,
  });
  assert.ok(tightChevronFit.wasShrunk, "Expected chevron label to account for angled edge inset");
  assert.ok(tightChevronFit.estimatedHeight <= 44.5);

  const tablePlanCheck = computeTableLayout(
    ["Architecture Pattern & Deployment Topology", "P95", "Pass", "Cost"],
    [
      ["Single Frontier Prompt Without Verification Harness", "1.8 s", "61%", "$12/M"],
      ["Multi-Stage ADK Plan + Sandboxed CI Verify Loop", "4.2 s", "94%", "$5/M"],
    ],
    new Set([1, 2, 3]),
    CONTENT_WIDTH,
    212,
  );
  assert.ok(tablePlanCheck.colWidths[0] > tablePlanCheck.colWidths[1], "Expected prose column wider than numeric column");
  assert.ok(
    Math.abs(tablePlanCheck.colWidths.reduce((a, b) => a + b, 0) - CONTENT_WIDTH) < 0.1,
    "Expected proportional column widths to sum exactly to CONTENT_WIDTH",
  );

  // Verify WCAG Brand Kit theme safety for bright yellow primary color on white canvas
  const yellowBrandTheme = getSlideTheme("minimalist", {
    enabled: true,
    brandName: "Solar Labs",
    primaryHex: "#FACC15",
    secondaryHex: "#38BDF8",
    canvasHex: "#FFFFFF",
  });
  assert.notEqual(yellowBrandTheme.accentHex, "#FACC15", "Expected bright yellow accent on white canvas to auto-darken for WCAG AA");

  // Verify Vision QA patch builder produces surgical updates including shrink_table_text
  const qaOps = buildVisionQaPatchRequests(
    [
      { slideId: "slide_06", issue: "shrink_body_text", reason: "Dense 4 bullets" },
      { slideId: "slide_06", issue: "tighten_spacing", reason: "Near callout" },
      { slideId: "slide_13", issue: "shrink_table_text", reason: "Dense comparison table" },
    ],
    built.slideTextRegistry,
  );
  assert.ok(qaOps.length >= 10, "Expected Vision QA patch ops for flagged slides + table cells");

  // Verify zero empty insertText & valid unique objectIds across all 15 layouts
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
  // Verify 25-slide custom presentation normalization (must NOT clip at 15) & batch chunking
  const twentyFiveRawSlides = [
    { layout: "cover", title: "Global Warming: Science, Impacts & Solutions", speakerNotes: "Welcome to our college freshmen seminar on climate science." },
    ...Array.from({ length: 23 }, (_, idx) => ({
      layout: idx % 5 === 0 ? "section_divider" : idx === 4 ? "full_visual_showcase" : idx % 2 === 0 ? "split_visual_right" : "three_pillars",
      sectionNumber: idx % 5 === 0 ? `0${Math.floor(idx / 5) + 1}` : undefined,
      eyebrow: idx % 5 === 0 ? `ACT 0${Math.floor(idx / 5) + 1}` : "EVIDENCE",
      title: idx % 5 === 0
        ? `Act 0${Math.floor(idx / 5) + 1}: Physical Drivers Behind Planetary Warming`
        : `Insight ${idx + 1}: Verified Climate Evidence`,
      bullets: [{ lead: "Evidence", body: "Measured atmospheric forcing drives warming." }],
      pillars: [
        { number: "01", title: "Cause", body: "Fossil CO2 emissions." },
        { number: "02", title: "Impact", body: "Sea-level rise." },
        { number: "03", title: "Action", body: "Clean grid transition." },
      ],
      visual: idx % 5 === 0 || idx === 4 || idx % 2 === 0
        ? { source: "generate_nano_banana", prompt: "Atmospheric Earth systems studio diagram showing radiative forcing.", sourceNote: "Visual: Nano Banana Studio" }
        : undefined,
      speakerNotes: `Detailed 3-sentence presenter explanation for slide ${idx + 2}. Solar energy warms Earth's surface while greenhouse gases trap infrared radiation. This imbalance drives measurable ocean and atmospheric warming.`,
    })),
    { layout: "closing_takeaways", title: "Key Takeaways & Verified Sources", bullets: [{ lead: "Act Now", body: "Decarbonize power and transport." }], speakerNotes: "Closing summary." },
  ];
  const board25 = normalizeDeckStoryboard(
    { deckTitle: "Global Warming 101", deckSubtitle: "For College Freshmen", slides: twentyFiveRawSlides },
    sampleReport,
    "academic",
    "strategy",
    25,
    detectPresentationTone("college freshmen", "factual and engaging with speaker notes", "Global warming"),
  );
  assert.equal(board25.slides.length, 25, "Custom 25-slide deck must preserve all 25 slides without clipping at 15");
  assert.equal(board25.slides[24].id, "slide_25");
  assert.equal(board25.audienceTone, "educational", "College freshmen prompt must select educational tone");
  // Verify section_divider strips triple-repeated "Act 01:" prefix & redundant "ACT 01" eyebrow
  assert.equal(board25.slides[1].title, "Physical Drivers Behind Planetary Warming");
  assert.equal(board25.slides[1].eyebrow, undefined);
  // Verify full_visual_showcase NEVER loses its Nano Banana visual to budget capping
  assert.equal(board25.slides[5].layout, "full_visual_showcase");
  assert.equal(board25.slides[5].visual?.source, "generate_nano_banana");
  // Verify ZERO internal "Nano Banana" branding leaks into slide sourceNotes or closing colophon
  assert.ok(board25.slides.every(s => !/nano\s*banana/i.test(s.visual?.sourceNote || "")));
  assert.equal(chunkSlidesBatchRequests(Array.from({ length: 1000 }, (_, i) => i), 420).length, 3);

  // Verify Stage 0 grounding ALWAYS triggers when sources === 0 (even if item.notes was 160 chars!)
  assert.equal(
    shouldRunStage0Grounding({ markdown: "Create a 25-slide deck on global warming for college freshmen covering causes, outcomes, impacts, and mitigations with detailed speaker notes.", sources: [], query: "Global warming", title: "Global warming" }, "Global warming"),
    true,
    "Zero sources must ALWAYS trigger Stage 0 live Google Search grounding",
  );
  assert.equal(
    shouldRunStage0Grounding({ markdown: "A".repeat(2500), sources: [{ uri: "https://nasa.gov", title: "NASA" }], query: "Global warming", title: "Global warming" }, undefined),
    false,
    "Completed multi-source white paper must skip Stage 0 grounding",
  );

  // Verify zero-source cover NEVER prints "0 Verified Sources", zero "Nano Banana" colophon leak,
  // and full_visual_showcase with missing image renders fallback bullets instead of blank whitespace!
  const builtEdu = buildSlidesApiRequests({
    storyboard: board25,
    theme: getSlideTheme("academic"),
    imagesBySlideId: new Map(), // Simulate missing visual on full_visual_showcase!
    sources: [],
    dateLabel: "December 14, 2026",
  });
  const allEduText = builtEdu.structureRequests
    .map(r => String((r.insertText as any)?.text || ""))
    .join("\n");
  assert.ok(!allEduText.includes("0 Verified Sources"), "Cover must never print '0 Verified Sources'");
  assert.ok(!/Nano Banana/i.test(allEduText), "Rendered slides must never leak 'Nano Banana' branding");
  // Verify badge overlay TEXT_BOX for VS & 01/02/03 uses wide >=48pt container (never 28pt wrapped!)
  const badgeOverlayTextBoxes = built.structureRequests.filter(
    r => (r.createShape as any)?.shapeType === "TEXT_BOX"
      && ((r.createShape as any)?.elementProperties?.size?.width?.magnitude ?? 0) >= 48,
  );
  assert.ok(badgeOverlayTextBoxes.length >= 5, "Expected wide >=48pt overlay TEXT_BOXes for VS and 01/02/03 badges");
  // Verify non-verbatim quote_insight omits oversized opening quote mark
  const builtAllText = built.structureRequests.map(r => String((r.insertText as any)?.text || "")).join("\n");
  assert.ok(!builtAllText.includes("“"), "Non-verbatim quote_insight must not emit fake opening quotation marks");

  // Verify Wave 1 Narrative Engine integration in normalizeDeckStoryboard:
  // (a) editorialScoreSummary populated, (b) section_divider capped <= 3, (c) malformed matrix salvaged,
  // (d) narrative metadata preserved, (e) lightweight storyboard synthesis works cleanly for critique fallback
  assert.ok(storyboard.editorialScoreSummary?.includes("Editorial "), "Expected editorialScoreSummary on normalized storyboard");
  assert.ok(
    board25.slides.filter(s => s.layout === "section_divider").length <= 3,
    "25-slide deck must cap section_divider slides at <= 3",
  );
  const wave1Board = normalizeDeckStoryboard(
    {
      deckTitle: "Climate Science 101",
      deckSubtitle: "Evidence & Solutions",
      narrativeArcId: "learning_journey",
      narrativeArcName: "Learning Journey",
      narrativeArcReasoning: "Scaffolded educational progression for undergraduates.",
      audiencePersona: "Students & Educators",
      presentationGoal: "inform",
      slides: [
        { layout: "cover", title: "Climate Science 101", beatName: "Opening Cover", expectedIntensity: 0.35, expectedValence: "neutral", speakerNotes: "Welcome." },
        {
          layout: "two_by_two_matrix",
          title: "Malformed 3-Quadrant Tradeoff Matrix",
          beatName: "Nuance & Pitfalls",
          purpose: "Compare three adaptation levers",
          expectedIntensity: 0.72,
          expectedValence: "negative",
          matrix: {
            xAxisLabel: "COST",
            yAxisLabel: "IMPACT",
            quadrants: [
              { title: "Grid Storage", body: "Balances solar peaks." },
              { title: "Heat Pumps", body: "Decarbonizes buildings." },
              { title: "Transit", body: "Cuts urban tailpipe CO2." },
            ],
          },
          speakerNotes: "Three major levers.",
        },
        { layout: "closing_takeaways", title: "Key Takeaways", bullets: [{ lead: "Act", body: "Electrify cleanly." }], speakerNotes: "Closing." },
      ],
    },
    sampleReport,
    "academic",
    "strategy",
  );
  assert.equal(wave1Board.narrativeArcName, "Learning Journey");
  assert.equal(wave1Board.slides[1].layout, "three_pillars", "Malformed 3-quadrant matrix must salvage cleanly to three_pillars");
  assert.equal(wave1Board.slides[1].beatName, "Nuance & Pitfalls");
  assert.equal(wave1Board.slides[1].expectedIntensity, 0.72);
  const synthBoard = synthesizeLightweightStoryboardFromReport(sampleReport);
  assert.ok(synthBoard.slides.length >= 3 && synthBoard.slides[0].layout === "cover");

  // 4. Verify v2.4.0 20 Curated Visual Themes (light + dark WCAG contrast, Brand Kit override, Art Bible injection, & multi-variant tracking)
  const eclipseTheme = getSlideTheme("editorial", undefined, "eclipse_dark");
  assert.equal(eclipseTheme.name, "Eclipse Dark");
  assert.equal(eclipseTheme.isDark, true);
  assert.equal(eclipseTheme.canvasBgHex, "#090A0D");
  assert.ok(relativeLuminance(eclipseTheme.canvasBgHex) < 0.05, "eclipse_dark must produce a dark canvas");
  assert.ok(
    contrastRatio(rgbToHex(eclipseTheme.ink), eclipseTheme.canvasBgHex) >= 12,
    "eclipse_dark must pair dark canvas with high-contrast light ink",
  );
  assert.ok(
    contrastRatio(eclipseTheme.accentHex, eclipseTheme.canvasBgHex) >= 4.5,
    "eclipse_dark accent must meet WCAG AA contrast on dark canvas",
  );
  // Explicit visualThemeId must take precedence even when Brand Kit is enabled
  const eclipseOverBrand = getSlideTheme(
    "editorial",
    {
      enabled: true,
      brandName: "Acme Brand",
      primaryHex: "#1D4ED8",
      secondaryHex: "#0F766E",
      canvasHex: "#FFFFFF",
    },
    "eclipse_dark",
  );
  assert.equal(eclipseOverBrand.name, "Eclipse Dark");
  assert.equal(eclipseOverBrand.canvasBgHex, "#090A0D");

  // Distinct palettes & font pairings for swiss_modernism and cypress_gouache
  const swissTheme = getSlideTheme("consulting", undefined, "swiss_modernism");
  assert.equal(swissTheme.name, "Swiss Modernism");
  assert.equal(swissTheme.isDark, false);
  assert.equal(swissTheme.canvasBgHex, "#FFFFFF");
  assert.equal(swissTheme.displayFont, "Inter");
  assert.equal(swissTheme.bodyFont, "Inter");
  assert.ok(contrastRatio(swissTheme.accentHex, swissTheme.canvasBgHex) >= 4.5);

  const gouacheTheme = getSlideTheme("consulting", undefined, "cypress_gouache");
  assert.equal(gouacheTheme.name, "Cypress Gouache");
  assert.equal(gouacheTheme.isDark, false);
  assert.equal(gouacheTheme.canvasBgHex, "#F8F2DE");
  assert.equal(gouacheTheme.displayFont, "Playfair Display");
  assert.equal(gouacheTheme.bodyFont, "Source Sans 3");
  assert.notEqual(swissTheme.canvasBgHex, gouacheTheme.canvasBgHex);
  assert.notEqual(swissTheme.accentHex, gouacheTheme.accentHex);
  assert.notEqual(swissTheme.displayFont, gouacheTheme.displayFont);

  // Verify ALL 20 Visual Themes produce valid WCAG-accessible SlideThemes
  for (const vt of VISUAL_THEMES) {
    const resolved = getSlideTheme(vt.baseStyle, undefined, vt.id);
    assert.equal(resolved.name, vt.name);
    assert.equal(resolved.displayFont, vt.displayFont);
    assert.equal(resolved.bodyFont, vt.bodyFont);
    assert.equal(resolved.monoFont, vt.monoFont);
    assert.ok(
      contrastRatio(resolved.accentHex, resolved.canvasBgHex) >= 4.5,
      `Theme ${vt.id} accent ${resolved.accentHex} failed WCAG AA on ${resolved.canvasBgHex}`,
    );
    assert.ok(
      contrastRatio(rgbToHex(resolved.ink), resolved.canvasBgHex) >= 7,
      `Theme ${vt.id} ink contrast failed on ${resolved.canvasBgHex}`,
    );
  }

  // Verify dark-theme native 15-layout rendering produces valid zero-empty Google Slides API requests
  const builtDark = buildSlidesApiRequests({
    storyboard,
    theme: eclipseTheme,
    imagesBySlideId: images,
    sources: sampleReport.sources,
    dateLabel: "December 15, 2026",
  });
  assert.ok(builtDark.structureRequests.length > 250);
  for (const req of builtDark.structureRequests) {
    if (req.insertText) {
      assert.ok(String((req.insertText as any).text || "").length > 0, "Dark theme insertText must never be empty");
    }
  }

  // Verify buildVisualArtBible injects slidesArtDirection cleanly & idempotently
  const risoDef = getVisualThemeById("risograph_print")!;
  const risoTheme = getSlideTheme("editorial", undefined, "risograph_print");
  const risoBible = buildVisualArtBible(risoTheme, risoDef, "Clean editorial visual metaphor.");
  assert.ok(risoBible.toLowerCase().includes("risograph"), "Expected risograph art medium in Visual Art Bible");
  assert.equal(buildVisualArtBible(risoTheme, risoDef, risoBible), risoBible, "buildVisualArtBible must be idempotent");

  // Verify dark-theme 2400px SVG chart adaptation converts dark text/gridlines to light dark-mode ink
  const eclipseDef = getVisualThemeById("eclipse_dark")!;
  const darkChartSvg = adaptChartSvgForDarkTheme(
    renderPublicationChartSVG(
      {
        kind: "bar",
        title: "Latency Benchmark",
        unit: "ms",
        points: [
          { label: "Baseline", value: 420 },
          { label: "Optimized", value: 140, highlight: true },
        ],
      },
      "technical",
      {
        canvasBgHex: eclipseTheme.canvasBgHex,
        borderless: true,
        showTopRule: false,
        brandKit: {
          enabled: true,
          brandName: eclipseDef.name,
          primaryHex: eclipseTheme.accentHex,
          secondaryHex: eclipseDef.secondaryHex,
        },
      },
    ),
    eclipseDef,
  );
  assert.ok(darkChartSvg.includes(eclipseDef.inkHex), "Dark-theme SVG chart must use light theme ink");
  assert.ok(!darkChartSvg.includes(`fill="${REPORT_STYLE_PALETTES.technical.title}"`), "Dark-theme SVG chart must not keep dark title ink");

  // Verify multi-variant tracking: legacy migration (sl_legacy), append new themed variant, in-place replace, and 12-item cap
  const migratedVariants = buildNextSlidesVariants({
    latest: {
      ...sampleReport,
      googleSlidesId: "pres_old_1",
      googleSlidesUrl: "https://docs.google.com/presentation/d/pres_old_1/edit",
      googleSlidesTitle: "Original Deck",
      googleSlidesStyle: "editorial",
      googleSlidesMode: "strategy",
      googleSlidesCount: 12,
      exportedToSlidesAt: "2026-12-10T10:00:00.000Z",
    },
    presentationId: "pres_new_eclipse",
    presentationUrl: "https://docs.google.com/presentation/d/pres_new_eclipse/edit",
    title: "Architecting Enterprise AI Agent Platforms — Eclipse",
    style: "editorial",
    visualTheme: eclipseDef,
    deckMode: "strategy",
    slideCount: 15,
    narrativeArcName: "SCQA Executive",
    createdAt: "2026-12-15T02:00:00.000Z",
  });
  assert.equal(migratedVariants.length, 2);
  assert.equal(migratedVariants[0].id, "sl_legacy");
  assert.equal(migratedVariants[0].slidesId, "pres_old_1");
  assert.equal(migratedVariants[0].visualThemeId, "editorial_magazine");
  assert.equal(migratedVariants[1].slidesId, "pres_new_eclipse");
  assert.equal(migratedVariants[1].visualThemeId, "eclipse_dark");

  // In-place update replaces existing matching slidesId without duplicating
  const refinedVariants = buildNextSlidesVariants({
    latest: {
      ...sampleReport,
      slidesVariants: migratedVariants,
    },
    presentationId: "pres_new_eclipse",
    presentationUrl: "https://docs.google.com/presentation/d/pres_new_eclipse/edit",
    title: "Architecting Enterprise AI Agent Platforms — Eclipse",
    style: "editorial",
    visualTheme: eclipseDef,
    deckMode: "strategy",
    slideCount: 16,
    createdAt: "2026-12-15T03:00:00.000Z",
  });
  assert.equal(refinedVariants.length, 2);
  assert.equal(refinedVariants[1].id, migratedVariants[1].id);
  assert.equal(refinedVariants[1].slideCount, 16);

  // Cap at 12 newest variants
  let cappedVariants = refinedVariants;
  for (let i = 0; i < 15; i++) {
    cappedVariants = buildNextSlidesVariants({
      latest: { ...sampleReport, slidesVariants: cappedVariants },
      presentationId: `pres_cap_${i}`,
      presentationUrl: `https://docs.google.com/presentation/d/pres_cap_${i}/edit`,
      title: `Deck ${i}`,
      style: "consulting",
      visualTheme: getVisualThemeById("swiss_modernism")!,
      deckMode: "executive",
      slideCount: 10,
      createdAt: `2026-12-15T04:${String(i).padStart(2, "0")}:00.000Z`,
    });
  }
  assert.equal(cappedVariants.length, 12);
  assert.equal(cappedVariants[cappedVariants.length - 1].slidesId, "pres_cap_14");

  // Verify Pillar 3: Native Transparent-Cutout Slide Visual eligibility + PNG alpha preservation
  assert.equal(
    shouldUseTransparentSlideCutout({
      layout: "split_visual_right",
      preferredModel: WHITEPAPER_IMAGE_MODEL,
      prompt: "Sculptural translucent glass prism symbolizing multi-agent orchestration",
    }),
    true,
  );
  assert.equal(
    shouldUseTransparentSlideCutout({
      layout: "split_visual_left",
      preferredModel: WHITEPAPER_IMAGE_MODEL,
      prompt: "Minimalist metallic turbine blades representing throughput efficiency",
    }),
    true,
  );
  assert.equal(
    shouldUseTransparentSlideCutout({
      layout: "split_visual",
      preferredModel: WHITEPAPER_IMAGE_MODEL,
    }),
    true,
  );
  assert.equal(
    shouldUseTransparentSlideCutout({
      layout: "executive_summary",
      preferredModel: WHITEPAPER_IMAGE_MODEL,
    }),
    true,
  );
  // Must stay opaque for full-bleed cover/divider/photo layouts, diagram models, vector charts, and scenic photos
  assert.equal(
    shouldUseTransparentSlideCutout({ layout: "cover", preferredModel: WHITEPAPER_IMAGE_MODEL }),
    false,
  );
  assert.equal(
    shouldUseTransparentSlideCutout({ layout: "section_divider", preferredModel: WHITEPAPER_IMAGE_MODEL }),
    false,
  );
  assert.equal(
    shouldUseTransparentSlideCutout({ layout: "full_bleed", preferredModel: WHITEPAPER_IMAGE_MODEL }),
    false,
  );
  assert.equal(
    shouldUseTransparentSlideCutout({ layout: "photo_bleed", preferredModel: WHITEPAPER_IMAGE_MODEL }),
    false,
  );
  assert.equal(
    shouldUseTransparentSlideCutout({ layout: "split_visual_right", preferredModel: WHITEPAPER_DIAGRAM_MODEL }),
    false,
  );
  assert.equal(
    shouldUseTransparentSlideCutout({
      layout: "split_visual_right",
      preferredModel: WHITEPAPER_IMAGE_MODEL,
      hasChartSpec: true,
    }),
    false,
  );
  assert.equal(
    shouldUseTransparentSlideCutout({
      layout: "split_visual_right",
      preferredModel: WHITEPAPER_IMAGE_MODEL,
      prompt: "A sweeping panoramic skyline of Tokyo at twilight",
    }),
    false,
  );
  assert.equal(
    shouldUseTransparentSlideCutout({
      layout: "split_visual_left",
      preferredModel: WHITEPAPER_IMAGE_MODEL,
      prompt: "Wide aerial photo of solar farms across a desert landscape",
    }),
    false,
  );

  // Verify optimizeSlideImageBlob preserves image/png MIME type and PNG signature (89 50 4e 47) when preserveAlpha=true
  void (async () => {
    const sampleRgbaPng = Buffer.from(
      "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGP4z8DwHwAFAAH/iZk9HQAAAABJRU5ErkJggg==",
      "base64",
    );
    const preservedCompact = await optimizeSlideImageBlob(
      {
        assetId: "cutout-test-compact",
        fileName: "slide-cutout.png",
        mimeType: "image/png",
        data: sampleRgbaPng,
      },
      2400,
      undefined,
      { preserveAlpha: true },
    );
    assert.ok(preservedCompact, "optimizeSlideImageBlob must return a result for transparent PNG");
    assert.equal(preservedCompact.mimeType, "image/png", "preserveAlpha must preserve image/png MIME type");
    assert.ok(preservedCompact.fileName.endsWith(".png"));
    assert.deepEqual(
      Array.from(preservedCompact.data.subarray(0, 4)),
      [0x89, 0x50, 0x4e, 0x47],
      "preserveAlpha output must retain PNG signature 89 50 4e 47",
    );

    // Even if coverTarget forces FFmpeg re-encode, preserveAlpha=true MUST STILL keep PNG RGBA (never JPEG!)
    const preservedScaled = await optimizeSlideImageBlob(
      {
        assetId: "cutout-test-scaled",
        fileName: "slide-cutout-scaled.png",
        mimeType: "image/png",
        data: sampleRgbaPng,
      },
      2400,
      { widthPx: 160, heightPx: 120 },
      { preserveAlpha: true },
    );
    assert.ok(preservedScaled);
    assert.equal(preservedScaled.mimeType, "image/png", "preserveAlpha re-encode must NEVER flatten to JPEG");
    assert.deepEqual(
      Array.from(preservedScaled.data.subarray(0, 4)),
      [0x89, 0x50, 0x4e, 0x47],
      "preserveAlpha re-encoded output must retain PNG signature 89 50 4e 47",
    );

    console.log(
      `slides-studio self-check ✓ (${storyboard.slides.length} layouts, ${built.structureRequests.length} Slides API ops, ${built.imageRequests.length} visuals, ${qaOps.length} QA patch ops, ${VISUAL_THEMES.length} curated themes, multi-variant tracking, transparent cutout routing & PNG alpha preservation, 25-slide educational deck, grounding & Wave 1 narrative engine verified)`,
    );
  })().catch(err => {
    console.error("[slides-studio] self-check FAILED:", err);
    process.exit(1);
  });
}
