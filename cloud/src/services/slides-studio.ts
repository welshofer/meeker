// Executive Google Slides Studio v2 powered by:
//   - Two-Pass SCQA Pyramid Storyboard Architect + Brutal Editorial Critic (Gemini 3.1 Pro / Flash)
//   - Cohesive "Visual Art Bible" across Nano Banana 3 / Nano Banana 2.1 + On-Demand 2400px SVG Charts (incl. Waterfall)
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
import { ThinkingLevel, type GoogleGenAI } from "@google/genai";
import type {
  BrandKit,
  ReportStyle,
  SlideCritiquePreset,
  SlideDeckMode,
  SlidesVariant,
  WhitePaperAsset,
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
import { buildResearchPrompt, cleanJsonString, splitTiers, usesOnlyProjectSources } from "../utils/server-utils";
import { normalizeReportStyle } from "./report-html";
import {
  auditTufteChartSpec,
  renderPublicationChartSVG,
  reportChartForSlide,
  type ChartKind,
  type ChartSlopeItem,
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
  WHITEPAPER_CARBON_MODEL,
  WHITEPAPER_DIAGRAM_MODEL,
  WHITEPAPER_FAST_MODEL,
  WHITEPAPER_IMAGE_MODEL,
} from "./whitepaper";
import { hydrateFallbackWhitePaperReport, rasterizeSvgToPng, type FallbackWhitePaperSeed } from "./whitepaper-extras";
import {
  aggregateVisualQaSummaries,
  auditAndRecoverPlotSvg,
  buildVisualQaSummaryFromPipeline,
  runPaperVizPipeline,
} from "./paperviz-engine";
import type { VisualQaSummary } from "../types";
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
  buildEditablePptxBuffer,
  injectSlidesCspNonce,
  renderNativeSlideDeckHtml,
  renderSlideDeckCoverSvg,
  renderSlidesHandoutHtml,
  type EmbeddedSlideImage,
} from "./slides-native";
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
      "Open with the decision and its strongest evidence. Use a chart for scale, a direct comparison for the trade-off and a practical next step with timing where known.",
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
      "Explain what changed, who it affects and what to do. Show scale in a chart, compare alternatives on common criteria and spell out the trade-offs. Use a matrix or roadmap only when the evidence calls for one.",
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
      "Build each slide around one image, comparison or verified figure. Use very few words and put the story behind the evidence in speakerNotes.",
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
      "Explain how the system works. Trace a real request through its stages, compare alternatives under the same test conditions and state limits beside measurements. End with the next engineering decision.",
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
    case "tufte":
      return {
        style: "tufte",
        name: "Crispy",
        canvasBgHex: "#FFFFFF",
        darkBgHex: "#262320",
        accentHex: "#A62C2B",
        canvasBg: hexToRgb("#FFFFFF"),
        darkBg: hexToRgb("#262320"),
        darkSurface: hexToRgb("#332F2B"),
        cardBg: hexToRgb("#FFFFFF"),
        cardShadow: hexToRgb("#F2F2F0"),
        cardBorder: hexToRgb("#E2E0DA"),
        accent: hexToRgb("#A62C2B"),
        accentSecondary: hexToRgb("#355C7D"),
        accentOnDark: hexToRgb("#E07A74"),
        accentSoft: hexToRgb("#F7F7F5"),
        ink: hexToRgb("#111111"),
        inkMuted: hexToRgb("#555555"),
        inkOnDark: hexToRgb("#FFFFFF"),
        inkMutedOnDark: hexToRgb("#D6D3C8"),
        inkOnAccent: hexToRgb("#FFFFFF"),
        tableHeaderBg: hexToRgb("#F7F7F5"),
        tableHeaderInk: hexToRgb("#111111"),
        tableStripeBg: hexToRgb("#FFFFFF"),
        displayFont: "EB Garamond",
        bodyFont: "EB Garamond",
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
  report: Pick<WhitePaperReport, "markdown" | "sources" | "query" | "title">
    & Partial<Pick<WhitePaperReport, "originKind" | "engine">>,
  freshTopicQuery?: string,
): boolean {
  if (usesOnlyProjectSources(report)) return false;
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

export interface SlidePaperVizRouting {
  mode: "diagram" | "cover";
  runStylist: boolean;
  maxCriticRounds: number;
  earlyStopScore: number;
  surfaceRule: string;
}

export function resolveSlidePaperVizRouting(opts: {
  layout: string;
  isDiagramDirective: boolean;
  useTransparentCutout: boolean;
  featureScene: boolean;
  isDarkCanvas: boolean;
  targetBgHex: string;
}): SlidePaperVizRouting {
  const { layout, isDiagramDirective, useTransparentCutout, featureScene, isDarkCanvas, targetBgHex } = opts;
  if (useTransparentCutout) {
    return {
      mode: "cover",
      runStylist: false,
      maxCriticRounds: 2,
      earlyStopScore: 86,
      surfaceRule: `Isolated single focal subject on a completely transparent RGBA background (zero outer frame, zero background box, zero cast floor shadow) designed for a ${isDarkCanvas ? "dark" : "light"} slide canvas, with ZERO text, ZERO letters, ZERO numbers, and ZERO watermarks.`,
    };
  }
  const isDiagramSlide = !featureScene && (isDiagramDirective || layout === "full_visual_showcase");
  if (isDiagramSlide) {
    return {
      mode: "diagram",
      runStylist: true,
      maxCriticRounds: 2,
      earlyStopScore: 88,
      surfaceRule: isDarkCanvas
        ? `Seamless edge-to-edge solid dark ${targetBgHex} canvas (NEVER white, cream, or beige background boxes), crisp high-contrast short labels (1-3 words), non-crossing arrows, and zero outer frame.`
        : `Seamless edge-to-edge solid ${targetBgHex} canvas blending cleanly into the slide (no outer card frame or drop shadow), crisp short labels (1-3 words), and non-crossing connectors.`,
    };
  }
  return {
    mode: "cover",
    runStylist: false,
    maxCriticRounds: 2,
    earlyStopScore: 86,
    surfaceRule: featureScene
      ? `Full-bleed portrait editorial scene filling all four edges with strong focal subject in center 80% and ZERO text, ZERO letters, ZERO numbers, and ZERO watermarks.`
      : isDarkCanvas
        ? `Seamless edge-to-edge deep solid dark ${targetBgHex} background (NEVER a white, cream, or light box), no borders or frames, and ZERO text, ZERO letters, ZERO numbers, or watermarks.`
        : `Seamless edge-to-edge solid ${targetBgHex} background with no outer card box or border, and ZERO text, ZERO letters, ZERO numbers, or watermarks.`,
  };
}

/**
 * Decides whether a generated slide visual should use Nano Banana 3 native RGBA transparent cutout mode.
 * Returns true for editorial focal visuals on split/content/feature layouts (not full-bleed cover/divider
 * photos, not dense diagram-model schematics, not vector charts, and not scenic/panoramic photo prompts).
 */
export function shouldUseTransparentSlideCutout(opts: {
  layout: string;
  preferredModel: string;
  isDiagram?: boolean;
  hasChartSpec?: boolean;
  prompt?: string;
}): boolean {
  if (opts.isDiagram) return false;
  if (!/nano-banana-3/i.test(opts.preferredModel) && opts.preferredModel !== WHITEPAPER_IMAGE_MODEL) return false;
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

function isSvgAsset(asset: Pick<WhitePaperAsset, "mimeType" | "fileName">): boolean {
  return /svg/i.test(asset.mimeType) || /\.svg$/i.test(asset.fileName);
}

export async function optimizeSlideImageBlob(
  blob: WhitePaperAssetBlob,
  svgWidthPx = 2400,
  coverTarget?: { widthPx: number; heightPx: number },
  opts?: { preserveAlpha?: boolean },
): Promise<{ data: Buffer; mimeType: string; fileName: string } | null> {
  // 1. Rasterize vector SVG charts at ultra-crisp 2400px retina resolution for projection slides
  if (isSvgAsset(blob)) {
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

const VALID_CHART_KINDS = new Set<ChartKind>([
  "bar",
  "horizontalBar",
  "line",
  "donut",
  "waterfall",
  "slopegraph",
  "dotPlot",
]);

function stripMd(raw: unknown): string {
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

/**
 * Word-boundary-safe text clamp. NEVER chops a word in half (e.g. "chea", "conteste", "LIABILIT").
 * Preserves full text whenever it fits within `maxChars`; when genuinely oversized, backs up to
 * the last clean word boundary and strips trailing dangling connectors/punctuation.
 */
export function clampAtWordBoundary(
  raw: unknown,
  maxChars: number,
  opts?: { ellipsis?: boolean },
): string {
  const clean = stripMd(raw);
  if (!clean || clean.length <= maxChars) return clean;
  const useEllipsis = opts?.ellipsis === true;
  const budget = useEllipsis ? Math.max(1, maxChars - 1) : Math.max(1, maxChars);
  let cutIdx = budget;
  if (clean[budget] && !/\s/.test(clean[budget])) {
    const lastSpace = clean.lastIndexOf(" ", budget);
    if (lastSpace > 0) {
      cutIdx = lastSpace;
    }
  }
  const trimmed = clean
    .slice(0, cutIdx)
    .replace(/[\s,;:(\[/\-–—&]+$/, "")
    .trim();
  if (!trimmed) {
    return useEllipsis ? `${clean.slice(0, budget)}…` : clean.slice(0, budget);
  }
  return useEllipsis ? `${trimmed}…` : trimmed;
}

function enforceSingleFocalHighlight<T extends { highlight?: boolean }>(items: T[]): T[] {
  let seen = false;
  return items.map(item => {
    if (item.highlight) {
      if (!seen) {
        seen = true;
        return item;
      }
      return { ...item, highlight: false };
    }
    return item;
  });
}

function finalizeTufteSlideChartSpec(spec: PublicationChartSpec, contextLabel: string): PublicationChartSpec {
  const audit = auditTufteChartSpec(spec);
  if (spec.kind === "donut") {
    spec.kind = "dotPlot";
    if (Array.isArray(spec.points)) {
      spec.points = [...spec.points].sort((a, b) => b.value - a.value);
    }
  }
  if (Array.isArray(spec.points)) {
    spec.points = enforceSingleFocalHighlight(spec.points);
  }
  if (Array.isArray(spec.slopeItems)) {
    spec.slopeItems = enforceSingleFocalHighlight(spec.slopeItems);
  }
  if (audit.autoFixesApplied.length > 0 || !audit.passed) {
    console.info(
      `[slides-studio][tufte-integrity] ${contextLabel} (${spec.kind}): passed=${audit.passed}`
      + (audit.autoFixesApplied.length > 0 ? ` autoFixes=[${audit.autoFixesApplied.join("; ")}]` : "")
      + (audit.issues.length > 0 ? ` issues=[${audit.issues.join("; ")}]` : ""),
    );
  }
  return spec;
}

function sanitizeChartSpec(
  raw: any,
  fallbackTitle: string,
  opts?: { isTufte?: boolean },
): PublicationChartSpec | undefined {
  if (!raw || typeof raw !== "object") return undefined;
  let kind: ChartKind = VALID_CHART_KINDS.has(raw.kind) ? raw.kind : "bar";
  const title = clampAtWordBoundary(raw.title || fallbackTitle, 96);
  const subtitle = raw.subtitle ? clampAtWordBoundary(raw.subtitle, 130) : undefined;
  const unit = raw.unit ? clampAtWordBoundary(raw.unit, 18) : undefined;
  const rawSource = raw.sourceNote ? clampAtWordBoundary(raw.sourceNote, 120) : undefined;
  const sourceNote = rawSource && !/nano\s*banana/i.test(rawSource) ? rawSource : undefined;

  if (kind === "slopegraph") {
    const slopeItems: ChartSlopeItem[] = Array.isArray(raw.slopeItems)
      ? raw.slopeItems
          .slice(0, 10)
          .filter(
            (item: any) =>
              item?.label !== undefined
              && stripMd(item.label).length > 0
              && Number.isFinite(Number(item?.startValue))
              && Number.isFinite(Number(item?.endValue)),
          )
          .map((item: any) => ({
            label: clampAtWordBoundary(item.label, 48),
            startValue: Number(item.startValue),
            endValue: Number(item.endValue),
            ...(item.highlight ? { highlight: true } : {}),
          }))
      : [];
    const slopeColumns: [string, string] | undefined =
      Array.isArray(raw.slopeColumns)
      && raw.slopeColumns.length >= 2
      && stripMd(raw.slopeColumns[0]).length > 0
      && stripMd(raw.slopeColumns[1]).length > 0
        ? [
            clampAtWordBoundary(raw.slopeColumns[0], 24),
            clampAtWordBoundary(raw.slopeColumns[1], 24),
          ]
        : undefined;
    const hasNonZero = slopeItems.some(
      item => Math.abs(item.startValue) > 1e-9 || Math.abs(item.endValue) > 1e-9,
    );
    if (slopeItems.length >= 2 && hasNonZero) {
      const spec: PublicationChartSpec = {
        kind,
        title,
        subtitle,
        unit,
        sourceNote,
        slopeItems,
        ...(slopeColumns ? { slopeColumns } : {}),
      };
      return opts?.isTufte ? finalizeTufteSlideChartSpec(spec, `"${title}"`) : spec;
    }
    return undefined;
  }

  if (kind === "line") {
    const categories = Array.isArray(raw.categories)
      ? raw.categories.slice(0, 10).map((c: any) => clampAtWordBoundary(c, 28)).filter(Boolean)
      : [];
    const series = Array.isArray(raw.series)
      ? raw.series
          .slice(0, 4)
          .filter((s: any) => s?.name && Array.isArray(s.values))
          .map((s: any) => ({
            name: clampAtWordBoundary(s.name, 40),
            values: s.values.slice(0, categories.length).map((v: any) => Number(v)),
          }))
          .filter((s: any) => s.values.filter(Number.isFinite).length >= 2)
      : [];
    const hasNonZero = series.some((s: any) => s.values.some((v: number) => Number.isFinite(v) && v !== 0));
    if (categories.length >= 2 && series.length >= 1 && hasNonZero) {
      const spec: PublicationChartSpec = { kind, title, subtitle, unit, sourceNote, categories, series };
      return opts?.isTufte ? finalizeTufteSlideChartSpec(spec, `"${title}"`) : spec;
    }
    return undefined;
  }

  let points = Array.isArray(raw.points)
    ? raw.points
        .slice(0, 8)
        .filter((p: any) => p?.label !== undefined && Number.isFinite(Number(p?.value)))
        .map((p: any) => ({
          label: clampAtWordBoundary(p.label, 48),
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
      kind = opts?.isTufte ? "dotPlot" : "horizontalBar";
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

  const reference = raw.benchmark;
  const label = typeof reference?.label === "string" ? stripMd(reference.label).trim() : "";
  const benchmark = kind === "horizontalBar" && label && label.length <= 24 && Number.isFinite(reference?.value)
    ? { label, value: Number(reference.value) } : undefined;
  const spec: PublicationChartSpec = { kind, title, subtitle, unit, sourceNote, points, ...(benchmark ? { benchmark } : {}) };
  return opts?.isTufte ? finalizeTufteSlideChartSpec(spec, `"${title}"`) : spec;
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
        lead: clampAtWordBoundary(b?.lead || "", 64),
        body: clampAtWordBoundary(b?.body || b?.text || "", 220),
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

// Report infographics and raster diagrams have their layout baked into the
// pixels. Don't offer them to the planner or pick them as budget fallbacks.
// An explicit existing_asset selection in a saved storyboard still works.
function canAutoReuseOnSlide(asset: Pick<WhitePaperAsset, "kind" | "fileName" | "mimeType">): boolean {
  return asset.kind === "cover" || asset.kind === "photo"
    || (asset.kind === "chart" && isSvgAsset(asset));
}

// Scale only explicit ranges in the same unit. A sequence of named phases
// alone says nothing about their relative durations.
function roadmapScale(steps: SlideRoadmapStep[]): { offset: number; span: number; duration: number }[] | undefined {
  if (steps.length < 2) return;
  const intervals: Array<{ start: number; end: number; unit: string }> = [];
  for (const step of steps) {
    const m = step.horizon?.match(/^(days?|weeks?|months?|years?|quarters?)\s+(\d{1,4})\s*[-–—]\s*(\d{1,4})$/i);
    if (!m || !/^((phase|step|stage)\s*\d+)?$/i.test(step.phase)) return;
    const unit = m[1].toLowerCase().replace(/s$/, "");
    const start = Number(m[2]), end = Number(m[3]);
    const last = intervals.at(-1);
    if (start > end || (last && (last.unit !== unit || last.end >= start))) return;
    intervals.push({ start, end, unit });
  }
  const origin = intervals[0].start;
  const duration = intervals[intervals.length - 1].end - origin + 1;
  if (intervals.some(r => (r.end - r.start + 1) / duration < 0.02)) return;
  return intervals.map(({ start, end }) => ({ offset: (start - origin) / duration, span: (end - start + 1) / duration, duration }));
}

function canIllustrateSummary(slide: SlideSpec): slide is SlideSpec & { metrics: SlideMetric[] } {
  const metrics = slide.metrics || [];
  return slide.layout === "executive_summary" && metrics.length >= 2 && metrics.length <= 3
    && (slide.callout || slide.subtitle || "").length <= 148
    && metrics.every(m => m.value.length <= 8 && m.label.length <= 32 && (m.note?.length || 0) <= 55);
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
  const isTufteDeck = style === "tufte" || visualTheme?.id === "tufte_evidence";
  const effectiveTarget = clampTargetSlideCount(targetSlideCount);
  const resolvedTone: PresentationTone = audienceTone
    || (raw?.audienceTone === "educational" || raw?.audienceTone === "general" || raw?.audienceTone === "executive"
      ? raw.audienceTone
      : "executive");
  const deckTitle = clampAtWordBoundary(raw?.deckTitle || report.title || report.query || "Meeker Research Briefing", 130);
  const deckSubtitle = clampAtWordBoundary(
    raw?.deckSubtitle || report.subtitle || clampAtWordBoundary(report.abstract, 160) || `Research Briefing · ${dateCtx.monthYear}`,
    200,
  );
  const visualArtBible = buildVisualArtBible(theme, visualTheme, raw?.visualArtBible);
  const narrativeArcId = typeof raw?.narrativeArcId === "string" && raw.narrativeArcId.trim()
    ? raw.narrativeArcId.trim().slice(0, 60)
    : undefined;
  const narrativeArcName = typeof raw?.narrativeArcName === "string" && raw.narrativeArcName.trim()
    ? clampAtWordBoundary(raw.narrativeArcName, 80)
    : undefined;
  const narrativeArcReasoning = typeof raw?.narrativeArcReasoning === "string" && raw.narrativeArcReasoning.trim()
    ? clampAtWordBoundary(raw.narrativeArcReasoning, 280)
    : undefined;
  const audiencePersona = typeof raw?.audiencePersona === "string" && raw.audiencePersona.trim()
    ? clampAtWordBoundary(raw.audiencePersona, 64)
    : undefined;
  const presentationGoal = typeof raw?.presentationGoal === "string" && raw.presentationGoal.trim()
    ? clampAtWordBoundary(raw.presentationGoal, 48)
    : undefined;

  const existingIds = new Set(report.assets.map(a => a.id));
  const rawSlides: any[] = Array.isArray(raw?.slides) ? raw.slides : [];
  let slides: SlideSpec[] = [];
  const maxSlidesAllowed = effectiveTarget
    ? Math.min(30, Math.max(effectiveTarget, modeMeta.maxSlides))
    : Math.max(modeMeta.maxSlides, 15);

  const cleanSourceNote = (val: unknown): string | undefined => {
    const cleaned = val ? clampAtWordBoundary(String(val), 110) : "";
    if (!cleaned || /nano\s*banana/i.test(cleaned)) return undefined;
    return cleaned;
  };

  for (let i = 0; i < Math.min(rawSlides.length, maxSlidesAllowed); i++) {
    const s = rawSlides[i] || {};
    const layout: SlideLayoutKind = VALID_LAYOUTS.has(s.layout) ? s.layout : "split_visual_right";
    let title = clampAtWordBoundary(s.title || `Slide ${i + 1}`, 130);
    let eyebrow = s.eyebrow ? clampAtWordBoundary(s.eyebrow, 48).toUpperCase() : undefined;
    const subtitle = s.subtitle ? clampAtWordBoundary(s.subtitle, 220) : undefined;
    const callout = s.callout ? clampAtWordBoundary(s.callout, 260) : undefined;
    const sectionNumber = s.sectionNumber ? clampAtWordBoundary(s.sectionNumber, 8) : undefined;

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
            value: clampAtWordBoundary(m.value, 28),
            label: clampAtWordBoundary(m.label, 60),
            note: m.note ? clampAtWordBoundary(m.note, 96) : undefined,
          }))
      : undefined;

    const pillars: SlidePillar[] | undefined = Array.isArray(s.pillars)
      ? s.pillars
          .slice(0, 3)
          .filter((p: any) => p?.title)
          .map((p: any, idx: number) => ({
            number: clampAtWordBoundary(p.number || `0${idx + 1}`, 6),
            title: clampAtWordBoundary(p.title, 60),
            body: clampAtWordBoundary(p.body || "", 240),
            tag: p.tag ? clampAtWordBoundary(p.tag, 44) : undefined,
          }))
      : undefined;

    let table: SlideTableSpec | undefined;
    if (s.table && Array.isArray(s.table.headers) && Array.isArray(s.table.rows)) {
      const headers = s.table.headers.slice(0, 5).map((h: any) => clampAtWordBoundary(h, 44));
      const rows = s.table.rows
        .slice(0, 5)
        .filter((r: any) => Array.isArray(r) && r.length > 0)
        .map((r: any[]) =>
          headers.map((_: string, colIdx: number) => clampAtWordBoundary(r[colIdx] ?? "—", 110)),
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
            phase: clampAtWordBoundary(r.phase || `Phase ${idx + 1}`, 28),
            horizon: clampAtWordBoundary(r.horizon || "", 32),
            title: clampAtWordBoundary(r.title, 60),
            actions: (Array.isArray(r.actions) ? r.actions : [])
              .slice(0, 3)
              .map((a: any) => clampAtWordBoundary(a, 140))
              .filter(Boolean),
            impact: r.impact ? clampAtWordBoundary(r.impact, 96) : undefined,
          }))
      : undefined;

    let contrast: SlideContrastSpec | undefined;
    if (s.contrast && typeof s.contrast === "object") {
      const leftPoints = normalizeBulletsList(s.contrast.leftPoints, 4) || [];
      const rightPoints = normalizeBulletsList(s.contrast.rightPoints, 4) || [];
      if (s.contrast.leftTitle && s.contrast.rightTitle && (leftPoints.length > 0 || rightPoints.length > 0)) {
        contrast = {
          leftTitle: clampAtWordBoundary(s.contrast.leftTitle, 64),
          leftTag: s.contrast.leftTag ? clampAtWordBoundary(s.contrast.leftTag, 40) : undefined,
          leftPoints,
          rightTitle: clampAtWordBoundary(s.contrast.rightTitle, 64),
          rightTag: s.contrast.rightTag ? clampAtWordBoundary(s.contrast.rightTag, 40) : undefined,
          rightPoints,
        };
      }
    }

    let quote: SlideQuoteSpec | undefined;
    if (s.quote && typeof s.quote === "object" && stripMd(s.quote.quote || "").length >= 12) {
      quote = {
        quote: clampAtWordBoundary(s.quote.quote, 280),
        attribution: clampAtWordBoundary(s.quote.attribution || report.title, 96),
        role: s.quote.role ? clampAtWordBoundary(s.quote.role, 96) : undefined,
        context: s.quote.context ? clampAtWordBoundary(s.quote.context, 150) : undefined,
        isVerbatimQuote: s.quote.isVerbatimQuote === true,
      };
    }

    let matrix: SlideMatrixSpec | undefined;
    if (s.matrix && typeof s.matrix === "object" && Array.isArray(s.matrix.quadrants) && s.matrix.quadrants.length >= 1) {
      // Preserve 1..4 quadrants here so enforceLayoutVarietyAndNormalize salvages malformed (<4) matrices cleanly
      const quadrants = s.matrix.quadrants.slice(0, 4).map((q: any, qIdx: number) => ({
        title: clampAtWordBoundary(q?.title || `Quadrant ${qIdx + 1}`, 56),
        body: clampAtWordBoundary(q?.body || "", 170),
        tag: q?.tag ? clampAtWordBoundary(q.tag, 40) : undefined,
      }));
      const rawHi = Number(s.matrix.highlightIndex);
      matrix = {
        xAxisLabel: clampAtWordBoundary(s.matrix.xAxisLabel || "STRATEGIC LEVERAGE", 56).toUpperCase(),
        xLowLabel: clampAtWordBoundary(s.matrix.xLowLabel || "Low", 36),
        xHighLabel: clampAtWordBoundary(s.matrix.xHighLabel || "High", 36),
        yAxisLabel: clampAtWordBoundary(s.matrix.yAxisLabel || "EXECUTION IMPACT", 56).toUpperCase(),
        yLowLabel: clampAtWordBoundary(s.matrix.yLowLabel || "Low", 36),
        yHighLabel: clampAtWordBoundary(s.matrix.yHighLabel || "High", 36),
        quadrants,
        highlightIndex: Number.isInteger(rawHi) && rawHi >= 0 && rawHi <= 3 ? rawHi : 1,
      };
    }

    const processSteps: SlideProcessStep[] | undefined = Array.isArray(s.processSteps)
      ? s.processSteps
          .slice(0, 5)
          .filter((st: any) => st?.title)
          .map((st: any, idx: number) => ({
            step: clampAtWordBoundary(st.step || `0${idx + 1}`, 12),
            title: clampAtWordBoundary(st.title, 52),
            body: clampAtWordBoundary(st.body || "", 190),
            metric: st.metric ? clampAtWordBoundary(st.metric, 40) : undefined,
          }))
      : undefined;

    let visual: SlideVisualDirective | undefined;
    if (s.visual && typeof s.visual === "object") {
      const wantExisting =
        s.visual.source === "existing_asset"
        && s.visual.existingAssetId
        && existingIds.has(String(s.visual.existingAssetId));
      const cleanChartSpec = s.visual.source === "render_chart"
        ? sanitizeChartSpec(s.visual.chartSpec, title, { isTufte: isTufteDeck })
        : undefined;

      if (wantExisting) {
        visual = {
          source: "existing_asset",
          existingAssetId: String(s.visual.existingAssetId),
          caption: s.visual.caption ? clampAtWordBoundary(s.visual.caption, 160) : undefined,
          sourceNote: cleanSourceNote(s.visual.sourceNote),
        };
      } else if (cleanChartSpec) {
        visual = {
          source: "render_chart",
          chartSpec: cleanChartSpec,
          caption: s.visual.caption ? clampAtWordBoundary(s.visual.caption, 160) : cleanChartSpec.subtitle,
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
          caption: s.visual.caption ? clampAtWordBoundary(s.visual.caption, 160) : undefined,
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
      title: "Key findings",
      bullets: [
        { lead: "", body: stripMd(report.abstract || deckSubtitle).split(/(?<=[.!?])\s+/)[0] },
        ...(report.keyMetrics || []).slice(0, 2).map(m => ({
          lead: m.label, body: [m.value, m.note].filter(Boolean).join(" "),
        })),
      ],
      speakerNotes: stripMd(report.abstract || deckSubtitle),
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

  // Give the opening numbers a concrete subject. Stay inside the existing image budget.
  const opening = slides.find(canIllustrateSummary);
  if (opening && !opening.visual) {
    opening.visual = {
      source: "generate_nano_banana", modelTier: "nano_banana_3", aspectRatio: "3:4",
      prompt: `Illustrate the real-world subject of "${opening.title}" in "${deckTitle}". Show a specific place, object or activity that explains why ${opening.metrics.map(m => m.label).join(", ")} matter. Give the scene a distinct foreground and a single point of focus.`,
    };
  }

  // Prioritize Nano Banana budget by visual necessity so cover & full_visual_showcase NEVER get stripped!
  // (Unlimited `render_chart` vector charts are allowed since SVG->PNG rasterization takes <150ms.)
  const maxNewNano = effectiveTarget && effectiveTarget >= 20 ? 8 : effectiveTarget && effectiveTarget >= 15 ? 6 : 4;
  const nanoPriority = (layout: SlideLayoutKind): number => {
    if (layout === "cover") return 0;
    if (layout === "full_visual_showcase") return 1;
    if (layout === "split_visual_right" || layout === "split_visual_left") return 2;
    if (layout === "executive_summary") return 3;
    if (layout === "section_divider") return 4;
    return 5;
  };
  const nanoSlidesRanked = slides
    .map((s, idx) => ({ slide: s, idx, prio: nanoPriority(s.layout) }))
    .filter(item => item.slide.visual?.source === "generate_nano_banana")
    .sort((a, b) => a.prio - b.prio || a.idx - b.idx);

  for (let i = maxNewNano; i < nanoSlidesRanked.length; i++) {
    const target = nanoSlidesRanked[i].slide;
    // Never strip a full_visual_showcase slide if we can avoid it
    if (target.layout === "full_visual_showcase") continue;
    if (target.layout === "executive_summary" || target.layout === "section_divider") {
      target.visual = undefined;
      continue;
    }
    const fallbackAsset = report.assets.find(a => a.kind !== "cover" && canAutoReuseOnSlide(a));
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
  // An invented baseline would change both the scale and the interpretation of the chart.
  for (const slide of slides) {
    const chart = slide.visual?.chartSpec;
    if (chart?.benchmark && !paperNumbers.has(String(Math.abs(chart.benchmark.value)))) delete chart.benchmark;
  }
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

const SLIDE_ARTWORK_STANDARD = [
  "Show the subject directly. Omit slide headings, decorative rules, badges, rounded panels, frames and VS markers.",
  "Use square corners by default. If the subject itself requires rounded rectangles, use one absolute corner radius across the slide, regardless of rectangle size.",
  "Only a fully nested rectangle with uniform padding may use a smaller radius. Keep the corners concentric. The inner radius equals the outer radius minus the padding, with a minimum of zero.",
].join(" ");

const SLIDE_EDITORIAL_STANDARD = `PROJECTED COPY AND ARTWORK
- Vary the composition with the argument. Establish the stakes with a concrete scene, show the evidence at scale, then contrast the alternatives. Preserve quantitative detail, decision criteria and tradeoffs. Use specific examples in place of generic category summaries.
- When the data supports a threshold comparison, supply horizontalBar with benchmark { label, value } using the same units as the points. Keep both the reference and the comparison grounded in the source.
- Use sentence case for titles, leads and labels. Preserve proper names, acronyms and verbatim quotes. State one specific finding per content headline in at most 68 characters. Prefer a named subject and a precise verb. Cut generic claims about transformation, paradigms and strategic value.
- Use each supporting line for fresh evidence, a qualification or a consequence. State what a number measures and keep the relevant unit, period and baseline visible. Avoid repeating chart labels or the headline in prose.
- For two-column comparisons, use two or three paired points in the same order. Match criteria and units. Identify the periods when comparing past and present. Give both sides short, parallel headings and similar amounts of text.
- Use short metric labels and verb-led roadmap actions. Include an outcome only when the source gives a specific result or a way to judge progress.
- Omit eyebrow labels, decorative tags, VS markers and repeated category headings. Request only the artwork in image prompts. ${SLIDE_ARTWORK_STANDARD}`;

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
    ? `\n- **MULTI-CHAPTER ARC (${targetCount} SLIDES)**: Use up to 3 dark \`section_divider\` slides at genuine changes of subject. Use \`sectionNumber\` for numbering ("01", "02", "03") and give each section a short descriptive title without a chapter prefix. Every slide MUST advance a unique sub-point with zero filler or repetition.`
    : "";
  const audienceBlock = custom.audience?.trim()
    ? `\nTARGET AUDIENCE (CRITICAL — TUNE VOCABULARY, EXAMPLES, & ENGAGEMENT DIRECTLY TO THIS GROUP): ${custom.audience.trim()}`
    : "";
  const instructionsBlock = custom.instructions?.trim()
    ? `\nUSER BRIEF & MANDATORY REQUIREMENTS (FOLLOW EVERY DETAIL): ${custom.instructions.trim()}`
    : "";

  const personaIntro = tone === "educational"
    ? `Teach the subject in a Google Slides presentation of ${slideTargetLabel}. Explain each unfamiliar idea with a concrete example from the research.`
    : tone === "general"
      ? `Write a Google Slides presentation of ${slideTargetLabel} for a general audience. Lead with the main finding and explain what it means in everyday language.`
      : `Write a ${modeMeta.name} Google Slides presentation of ${slideTargetLabel}. Use the selected narrative arc to connect the evidence to a decision the audience can make.`;

  const toneGuardrails = tone === "educational"
    ? `\n6. **AUDIENCE-AUTHENTIC VOICE (ZERO CORPORATE JARGON)**:
   - Write like a beloved university professor or Kurzgesagt / TED-Ed scriptwriter — clear, rigorous, factual, engaging, and accessible.
   - STRICTLY FORBIDDEN corporate/consulting clichés: NEVER use "capital allocation", "capture value", "strategic leadership", "boardroom", "macro vulnerability", "90-day rollout", "stakeholder alignment", "corporate carbon disclosures", or "Strategy Deck" framing unless explicitly requested!
   - On \`recommendations_roadmap\`, name the stages of the process or the actual time periods in the research. Omit invented dates and business planning milestones.
   - On \`closing_takeaways\`, address the audience authentically (curious students / informed citizens), NOT C-suite executives.`
    : "";

  const reusableAssets = report.assets.filter(canAutoReuseOnSlide);
  const existingAssetInventory = reusableAssets.length > 0
    ? reusableAssets
        .map(a => `- id="${a.id}" | kind=${a.kind} | title="${a.title}" | caption="${a.caption}"${a.sourceNote ? ` | source="${a.sourceNote}"` : ""}`)
        .join("\n")
    : "(No pre-existing white paper assets — design crisp render_chart quantitative charts & bespoke Nano Banana visuals directly!)";

  const kpiBlock = (report.keyMetrics || []).length > 0
    ? report.keyMetrics!.map(m => `- ${m.value} — ${m.label}${m.note ? ` (${m.note})` : ""}`).join("\n")
    : "(Extract the strongest verified quantitative metrics directly from the research text.)";

  const sourcesHint = (report.sources || []).length > 0
    ? report.sources.slice(0, 12).map((s, idx) => `[${idx + 1}] ${s.title} (${s.uri})`).join("\n")
    : "(Cite only sources explicitly identified in the research. Omit unsupported attributions.)";

  const isTufteDeck = style === "tufte" || visualTheme?.id === "tufte_evidence";
  const prompt = `${personaIntro}

DATE: ${dateCtx.fullDate}. Prefer the latest verified measurements available for the question. Preserve the dates attached to the data. Distinguish forecasts from observations.
DECK MODE: ${modeMeta.name} (${deckMode})${tone === "executive" ? ` — ${modeMeta.guidance}` : ""}${audienceBlock}${instructionsBlock}
STYLE THEME: ${theme.name} (${visualTheme ? visualTheme.id : style}${theme.isDark ? " · DARK MODE" : ""}) — content slide canvas ${theme.canvasBgHex}, dark cover/divider canvas ${theme.darkBgHex}, accent ${theme.accentHex}.${isTufteDeck ? "\nTUFTE / CRISPY EVIDENCE DIRECTIVE (Homage to The Cognitive Style of PowerPoint & Tufte Graphical Integrity): Favor high-resolution quantitative exhibits (split_visual_right, split_visual_left, full_visual_showcase, comparison_table, two_column_contrast) over generic bullet slides; write finding-first declarative empirical headlines on EVERY slide and chart (e.g., \"AI Capex Tripled to $300B While Entry-Level Hiring Stalled\" — NEVER generic variable titles like \"Capex by Year\"); prefer `slopegraph`, `dotPlot`, sorted `horizontalBar`, or `line` with direct inline labels; NEVER request `donut`/pie charts or dual y-axes; set `highlight: true` on the single focal takeaway bar/point/slope item per chart (gray-first peers + single crimson accent); keep copy concise, factual, and free of corporate pitch slogans or figure numbers; use exact units and explicit source attributions." : ""}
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

${SLIDE_EDITORIAL_STANDARD}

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
   - Write each title so a reader can identify the finding without reading the body. Keep the scope of each claim within the evidence.
   - NEVER repeat the exact same layout on consecutive slides, and keep \`section_divider\` <= 3 total!
   - Include dark visual breathers mid-deck (\`section_divider\` OR \`quote_insight\`) to create magazine pacing.
2. **Choose the layout that best explains each point. Supply only the fields it uses.**
   - \`cover\`: Clear title and a one-line subtitle that identifies the scope. Use right-side artwork with \`aspectRatio: "3:4"\` and a deep dark ${theme.darkBgHex} background.
   - \`executive_summary\`: One sentence of context (up to 22 words) in \`callout\` and three comparable verified measures in \`metrics\`. Use a fourth only if essential. Use a qualitative layout when the source lacks these measures. Keep units with the values, labels to 1–4 words and notes to at most 7 words. Identify the shared denominator or time period once. For the opening summary with three short measures, commission a full-bleed 3:4 editorial scene via generate_nano_banana. Show the subject at human scale in a setting distinct from the cover. Keep the numbers in editable slide text.
   - \`big_stat_spotlight\`: One verified figure in \`metrics\`. Use two brief points to explain its scale and consequence. Choose another layout if the research lacks a supporting measure.
   - \`two_column_contrast\`: Name the alternatives in \`leftTitle\` and \`rightTitle\` (up to 4 words each). Supply the same number of \`leftPoints\` and \`rightPoints\`, 2–3 per side. Give each pair the same short criterion as its lead. It appears once beside both findings. Keep each body to 10 words or fewer.
   - \`quote_insight\`: Only a verified, exact quotation may set \`isVerbatimQuote: true\`. For a synthesis, set it to false, name the actual source and keep the finding in your own words. Never invent a quotation or speaker.
   - \`two_by_two_matrix\`: Name two measurable axes and their endpoints. Supply exactly four quadrants with short titles and one concrete example each. Set \`highlightIndex\` to the most relevant quadrant.
   - \`process_chevron_flow\`: Show 4–5 stages in order. Use 1–3 words for each title and a short explanation of what happens at that stage. Omit unsupported metrics.
   - \`split_visual_right\` / \`split_visual_left\`: Pair a \`render_chart\`, \`existing_asset\` or subject-specific illustration with 2–3 points. Explain the pattern, a meaningful exception or why the comparison matters. Avoid listing the plotted values again.
   - \`full_visual_showcase\`: One 16:9 diagram or chart and a short interpretive \`callout\`. Also supply 2–3 backup \`bullets\` or a concise \`subtitle\` in case the image is unavailable.
   - \`three_pillars\`: Three distinct ideas, each with a concrete 2–4 word title and one sentence of evidence.
   - \`comparison_table\`: Compare 3–5 columns over 4–5 rows with consistent units. Keep cells short, specify \`highlightColumn\` and add a one-sentence \`callout\` explaining the key difference. Choose another layout if the data cannot support these rows.
   - \`section_divider\`: Short chapter title and full-bleed artwork at right, \`aspectRatio: "3:4"\` on deep dark ${theme.darkBgHex}.
   - \`recommendations_roadmap\`: Three stages, or four if necessary. Use \`phase\` for sequence, \`horizon\` for a verified time range if available, and \`title\` for a concrete task in 2–4 words. Give two specific actions per stage, at most 8 words each. Optional \`impact\` names a practical result in up to 6 words.
   - \`closing_takeaways\`: Three concrete findings or next steps. Sources are linked separately.
3. **ZERO WALLS OF TEXT, ZERO INVENTED NUMBERS & ZERO INTERNAL BRANDING**:
   - Use up to ${modeMeta.maxBulletsPerSlide} bullets per slide and up to ${modeMeta.maxBulletWords} words per bullet. Keep \`lead\` to 1–3 useful words or leave it empty if \`body\` stands alone. Put additional context in \`speakerNotes\`.
   - EVERY statistic, percentage, dollar figure, or chart value MUST come directly from the verified research text above — NEVER fabricate numbers!
   - NEVER repeat the same headline statistic on two different slides.
   - NEVER put "Nano Banana", meta-commentary ("this slide shows", "in this deck"), or internal tool names in visible slide fields! Only put real external data citations (e.g., "Source: NOAA Global Monitoring Lab, 2026") in \`sourceNote\`.
4. **UNIFIED VISUAL ART BIBLE + ACCURATE DATA CHARTS**:
   - Author ONE \`visualArtBible\` (1–2 sentences) anchored in the theme art medium ("${artDir}"), palette harmony, and lighting style. ${theme.isDark ? `CRITICAL DARK-MODE THEME: ALL slides use deep dark surfaces (${theme.canvasBgHex} / ${theme.darkBgHex}) — NEVER request white, cream, or light paper backgrounds on ANY visual!` : `Do NOT lock \`visualArtBible\` to a white/cream background because dark cover/divider slides need rich dark ${theme.darkBgHex} backdrops while light slides use ${theme.canvasBgHex}!`}
   - Commission **${nanoTargetLabel}** (\`source: "generate_nano_banana"\`):
     * \`nano_banana_3\` for pure editorial/conceptual art ("zero text, zero letters, zero numbers, zero watermarks") matching the theme art medium. Use \`"3:4"\` on \`cover\` & \`section_divider\` (explicitly on a deep dark ${theme.darkBgHex} background!), \`"4:3"\` on split slides (subject filling 80–85% of frame on clean ${theme.canvasBgHex}).
     * \`nano_banana_pro\` for crisp conceptual diagrams (\`"16:9"\` on \`full_visual_showcase\`).
   - Where the evidence supports it, use ${chartTargetLabel} via \`source: "render_chart"\` and \`chartSpec\` (${isTufteDeck ? `\`slopegraph | dotPlot | horizontalBar | line | bar | waterfall\` — NEVER \`donut\` or dual y-axes!` : `\`bar | horizontalBar | line | donut | waterfall | slopegraph | dotPlot\``}). Use ONLY verified numbers. Otherwise choose a qualitative layout.
     * ${isTufteDeck ? "Under Crispy, write finding-first empirical titles on every chart (stating the takeaway, never a generic label). State units once, keep labels short, order categories by value unless naturally ordered, and set `highlight: true` on AT MOST ONE single focal takeaway bar/point/slope item." : "The chart title names the measure and scope in up to 6 words. Let the slide headline explain the result. State units once, keep labels short and order categories by value unless they have a natural sequence. Highlight only the point that supports the claim."}
     * For \`slopegraph\` (ideal for 2-period before/after comparisons across 3–8 items), supply \`slopeColumns: ["Start Period", "End Period"]\` and \`slopeItems: [{ "label": "Segment", "startValue": 12, "endValue": 38, "highlight": true }]\` in shared units, with \`highlight: true\` on at most ONE focal item.
     * For \`dotPlot\` (ideal for clean ranked comparisons across categories), supply 3–8 ordered \`points\` with \`highlight: true\` on the single focal takeaway point.
     * For \`line\`, provide ordered \`categories\` and \`series\` with a name and one numeric value per category. Use \`points\` for other chart types.
     * ${isTufteDeck ? "NEVER emit `donut` or dual y-axes under Crispy — replace part-to-whole or share comparisons with `dotPlot`, sorted `horizontalBar`, or `slopegraph`." : "For `donut` with `unit: \"%\"`, values MUST be whole percentages summing to ~100 (e.g., 60, 20, 10, 10 — NEVER 0.6, 0.2!)."}
     * For \`horizontalBar\` / \`bar\`, negative values (e.g. -18% GDP contraction) and positive values are BOTH supported cleanly — NEVER supply all zeros!
     * On \`horizontalBar\` only, include \`benchmark\` when the research provides a relevant median, target or comparison value. Use a short label (up to 24 characters, omit the number) and its verified numeric value in the chart's units. Highlight the group that supports the claim. Omit the benchmark when unavailable.
     * For \`waterfall\`, supply baseline (positive), intermediate deltas (negative for reductions, positive for additions), and final target/net bar with \`highlight: true\`.
5. **DETAILED PRESENTER SPEAKER NOTES**: Write natural, engaging, ready-to-deliver presenter talking points (3–5 full sentences, explaining the "why" and smooth transitions to the next slide) for EVERY single slide.${toneGuardrails}

Return ONLY valid JSON. The schema below shows field types. Replace all illustrative values with verified content, follow the item counts specified for each layout and omit irrelevant or unavailable optional fields.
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
      "title": "Specific finding in sentence case (<= 68 characters)",
      "subtitle": "Optional concise subheadline",
      "sectionNumber": "01",
      "callout": "One sentence adding context or explaining a consequence",
      "bullets": [ { "lead": "Short label", "body": "Specific evidence within ${modeMeta.maxBulletWords} words." } ],
      "metrics": [ { "value": "Verified amount with unit", "label": "Measure", "note": "Optional scope or year" } ],
      "pillars": [ { "number": "01", "title": "Short heading", "body": "One sentence of evidence." } ],
      "table": { "headers": ["Dimension", "Option A", "Option B"], "rows": [["Metric 1", "Val A", "Val B"], ["Metric 2", "Val A", "Val B"], ["Metric 3", "Val A", "Val B"], ["Metric 4", "Val A", "Val B"]], "highlightColumn": 2 },
      "roadmap": [ { "phase": "Phase 1", "horizon": "Source time range", "title": "Name the task", "actions": ["First action", "Second action"], "impact": "Optional result" } ],
      "contrast": {
        "leftTitle": "First alternative",
        "leftPoints": [{ "lead": "First criterion", "body": "First finding." }, { "lead": "Second criterion", "body": "Second finding." }],
        "rightTitle": "Second alternative",
        "rightPoints": [{ "lead": "First criterion", "body": "Comparable finding." }, { "lead": "Second criterion", "body": "Comparable finding." }]
      },
      "quote": { "quote": "Exact quotation or attributed synthesis.", "attribution": "Verified author or source", "role": "Verified role if relevant", "context": "Optional context", "isVerbatimQuote": false },
      "matrix": {
        "xAxisLabel": "Cost",
        "xLowLabel": "Low",
        "xHighLabel": "High",
        "yAxisLabel": "Benefit",
        "yLowLabel": "Low",
        "yHighLabel": "High",
        "highlightIndex": 1,
        "quadrants": [
          { "title": "First option", "body": "What places it here." },
          { "title": "Second option", "body": "What places it here." },
          { "title": "Third option", "body": "What places it here." },
          { "title": "Fourth option", "body": "What places it here." }
        ]
      },
      "processSteps": [
        { "step": "01", "title": "Short action", "body": "What happens here.", "metric": "Optional measurement" }
      ],
      "visual": {
        "source": "generate_nano_banana | render_chart | existing_asset",
        "existingAssetId": "fig-1",
        "modelTier": "nano_banana_3 | nano_banana_pro",
        "aspectRatio": "3:4 | 4:3 | 16:9",
        "prompt": "Show one specific subject or relationship in the chosen medium.",
        "chartSpec": {
          "kind": "${isTufteDeck ? "slopegraph | dotPlot | horizontalBar | line | bar | waterfall" : "bar | horizontalBar | line | donut | waterfall | slopegraph | dotPlot"}",
          "title": "${isTufteDeck ? "Finding-first empirical chart headline" : "Measure and scope"}",
          "subtitle": "Optional subtitle",
          "unit": "$ | % | Gt | ppm | °C",
          "benchmark": { "label": "Reference group", "value": 45 },
          "points": [{ "label": "Group A", "value": 50 }, { "label": "Group B", "value": 42 }, { "label": "Group C", "value": 32, "highlight": true }],
          "slopeColumns": ["2023", "2026"],
          "slopeItems": [{ "label": "Segment A", "startValue": 14, "endValue": 48, "highlight": true }, { "label": "Segment B", "startValue": 22, "endValue": 26 }],
          "sourceNote": "Source: Authoritative Institution (Year)"
        },
        "caption": "Concise visual caption (optional)",
        "sourceNote": "Real external data source (omit for conceptual art)"
      },
      "speakerNotes": "Natural presenter talking points (3-5 full sentences)."
    }
  ]
}`;

  const maxOut = targetCount && targetCount >= 15 ? 65_536 : 32_768;
  const tryPlan = async (model: string) => {
    const res = await ai.models.generateContent({
      model,
      contents: prompt,
      config: {
        responseMimeType: "application/json",
        thinkingConfig: {
          thinkingLevel: model === WHITEPAPER_FAST_MODEL ? ThinkingLevel.LOW : ThinkingLevel.MEDIUM,
        },
        maxOutputTokens: maxOut,
      },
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
    contrast: s.contrast,
    quote: s.quote,
    matrix: s.matrix ? { xAxisLabel: s.matrix.xAxisLabel, yAxisLabel: s.matrix.yAxisLabel, quadrantCount: s.matrix.quadrants.length } : undefined,
    processSteps: s.processSteps?.map(st => ({ step: st.step, title: st.title, metric: st.metric })),
    roadmap: s.roadmap,
    visual: s.visual
      ? {
          source: s.visual.source,
          chartKind: s.visual.chartSpec?.kind,
          chartTitle: s.visual.chartSpec?.title,
          chartUnit: s.visual.chartSpec?.unit,
          imagePrompt: s.visual.prompt?.slice(0, 400),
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
- story: Reading the headlines alone tracks the argument through "${draft.narrativeArcName || "selected arc"}". Flag vague headlines that conceal what changed and unsupported causal claims.
- substance: Every slide earns its place with verified evidence, concrete mechanisms, explicit baselines/years, and accurate definitions (no fabricated quotes or unsupported stats).
- economy: Zero walls of text (<= ${modeMeta.maxBulletsPerSlide} crisp bullets, <= ${modeMeta.maxBulletWords} words/bullet), zero redundant title/subtitle/bullet repetition, zero repeated headline metrics across slides.
- visualPlan: Comparisons align point by point, metric labels identify what the figure measures, and roadmap steps name actions. Each chart explains the headline. Tables have 4–5 rows and a clear takeaway. Check for dark cover/divider backgrounds and artwork that would duplicate the slide layout.
- delivery: Natural 3–5 sentence speakerNotes that add explanation/transitions (not reading slides back), balanced pacing (~${timing.totalMinutes} min estimated; dense slides: ${timing.denseSlideIndices.map(i => i + 1).join(", ") || "none"}).

${AUDIENCE_COPY_STANDARD}

${SLIDE_EDITORIAL_STANDARD}

${NARRATIVE_VISUAL_SUPPORT_STANDARD}

${DEFINITION_FIDELITY_STANDARD}

DRAFT STORYBOARD OUTLINE (${draft.slides.length} slides):
${JSON.stringify(compactSlides)}

GROUNDED RESEARCH EXCERPTS (WATERFILLED):
${waterfillMarkdownSections(report.markdown, 10_000)}

RULES:
- Flag ONLY genuine, concrete defects with exact 0-based \`slideIndex\` (0 to ${draft.slides.length - 1}). The outline abbreviates images, tables and notes. Judge only what is present.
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
        thinkingConfig: { thinkingLevel: ThinkingLevel.LOW },
        maxOutputTokens: 32_768,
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

${SLIDE_EDITORIAL_STANDARD}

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
3. Preserve valid \`visual\` blocks unless fixing a broken chart, missing visual support, a background mismatch or artwork that duplicates slide text or decoration. Never emit "Nano Banana" in captions/sourceNotes.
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
        thinkingConfig: {
          thinkingLevel: model === WHITEPAPER_FAST_MODEL ? ThinkingLevel.LOW : ThinkingLevel.MEDIUM,
        },
        maxOutputTokens: 65_536,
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

  const isTufteRefine = style === "tufte" || custom.visualTheme?.id === "tufte_evidence";
  const themeArtNote = custom.visualTheme
    ? `\n6. **Visual Theme Art Direction (${custom.visualTheme.name})**: Ensure \`visualArtBible\` and any new/updated Nano Banana image prompts follow this medium: ${custom.visualTheme.slidesArtDirection}${custom.visualTheme.isDark ? ` (DARK MODE canvas ${custom.visualTheme.canvasBgHex} / ${custom.visualTheme.darkBgHex} — never request white/cream backgrounds).` : ""}`
    : "";
  const tufteRefineNote = isTufteRefine
    ? `\n7. **Crispy / Tufte Chart & Headline Discipline**: Use finding-first empirical headlines, prefer \`slopegraph\` (with \`slopeColumns\` + \`slopeItems\`), \`dotPlot\`, sorted \`horizontalBar\`, or \`line\` with direct labels, NEVER request \`donut\` or dual y-axes, and set \`highlight: true\` on at most ONE focal takeaway item per chart.`
    : "";

  const prompt = `You are a Principal Presentation Editor applying SURGICAL ITERATIVE REFINEMENTS to an existing Google Slides storyboard (${dateCtx.fullDate}).

USER'S REFINEMENT REQUEST (EXECUTE EVERY SINGLE CHANGE ACCURATELY):
"${refinementInstructions}"

RULES:
1. **Surgical Fidelity**: Preserve slides the user did NOT ask to change! Apply the user's requested edits cleanly (splitting dense slides, converting text slides into charts/visuals, adding new slides at the requested position, updating tone/data, tightening bullets, or revising speaker notes).
2. **Slide Count**: ${explicitTarget ? `Target EXACTLY ${explicitTarget} slides.` : "Keep the deck length natural for the requested additions/removals (within 5–30 slides, keeping Slide 1 as `cover` and final slide as `closing_takeaways`)."}
3. **15-Layout Toolkit & Zero Broken Charts**: Follow the exact same JSON schema and rules — zero consecutive duplicate layouts, <= 3 \`section_divider\` slides, 4–5 rows on \`comparison_table\` with a bottom \`callout\`, dark background prompts on \`cover\`/\`section_divider\`, ${isTufteRefine ? "no `donut` charts (use `slopegraph`/`dotPlot`/sorted `horizontalBar`)" : "whole percentages on `donut`"}, non-zero values on every \`render_chart\`, and ZERO "Nano Banana" branding or meta-commentary ("this slide shows") in visible copy.
4. **Audience Voice (${tone})**: ${tone === "educational" ? "Keep clear, factual, engaging university-lecture tone with ZERO corporate jargon." : "Keep sharp executive publication tone."}
5. **Fresh Grounded Evidence**: Incorporate ONLY verified facts and numbers from the research context below wherever the user asked for new topics, comparisons, or updated metrics.${themeArtNote}${tufteRefineNote}

Apply these standards to new and edited material only. Legacy decoration fields are optional. Preserve the substance of any labels needed to interpret the evidence in the main copy.
${SLIDE_EDITORIAL_STANDARD}

EXISTING STORYBOARD JSON (1-based \`slideNumber\` matches what the user sees in Google Slides):
${JSON.stringify(indexedExisting).slice(0, 32_000)}

GROUNDED RESEARCH CONTEXT & LATEST SUPPLEMENTAL FINDINGS (WATERFILLED):
${waterfillMarkdownSections(report.markdown, 16_000)}

Return ONLY the complete updated storyboard as valid JSON matching the exact same schema (omit the helper \`slideNumber\` field).`;

  const maxOut = Math.max(existing.slides.length, explicitTarget ?? 12) >= 15 ? 65_536 : 32_768;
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
          maxOutputTokens: maxOut,
        },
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

function slideChartOptions(theme: SlideTheme, title: string, wide: boolean) {
  return {
    title, wide,
    inkHex: rgbToHex(theme.ink),
    mutedInkHex: rgbToHex(theme.inkMuted),
    accentHex: theme.accentHex,
  };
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
}): Promise<{ imagesBySlideId: Map<string, MaterializedSlideImage>; createdTokens: string[]; createdAssetIds: string[]; qaSummary?: VisualQaSummary }> {
  const { ai, store, userId, report, storyboard, style, brandKit, visualTheme, publicBaseUrl, onVisualProgress } = opts;
  const visualSlides = storyboard.slides.filter(s => Boolean(s.visual));
  const imagesBySlideId = new Map<string, MaterializedSlideImage>();
  const createdTokens: string[] = [];
  const createdAssetIds: string[] = [];
  const qaSummaries: VisualQaSummary[] = [];
  if (!visualSlides.length) return { imagesBySlideId, createdTokens, createdAssetIds };

  const runNonce = crypto.randomBytes(4).toString("hex");
  const theme = opts.theme || getSlideTheme(style, brandKit, visualTheme?.id);
  const activeVisualTheme = theme.visualThemeId ? (visualTheme || getVisualThemeById(theme.visualThemeId)) : undefined;
  const artDir = activeVisualTheme ? activeVisualTheme.slidesArtDirection : styleArtDirection(style);
  const chartBrandKit: BrandKit | undefined = activeVisualTheme
    ? {
        enabled: true,
        brandName: brandKit?.enabled ? brandKit.brandName : "",
        primaryHex: theme.accentHex,
        secondaryHex: ensureAccessibleColorOnBg(activeVisualTheme.secondaryHex, theme.canvasBgHex, 3.8),
        canvasHex: theme.canvasBgHex,
      }
    : brandKit;
  let completed = 0;
  const expiresAt = Date.now() + 15 * 60 * 1000;

  // Bound concurrent Nano Banana + rsvg-convert/ffmpeg rasterization workers to prevent Cloud Run OOM / 429 storms.
  const MAX_VISUAL_CONCURRENCY = 3;
  let nextIdx = 0;
  const worker = async () => {
    while (nextIdx < visualSlides.length) {
      const idx = nextIdx++;
      const slide = visualSlides[idx];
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
          const isTufteChart = style === "tufte" || activeVisualTheme?.id === "tufte_evidence";
          const renderSpec: PublicationChartSpec = {
            ...directive.chartSpec,
            sourceNote: directive.chartSpec.sourceNote || sourceNote,
          };
          if (isTufteChart) {
            finalizeTufteSlideChartSpec(renderSpec, slide.id);
          }
          let svgStr = renderPublicationChartSVG(
            renderSpec,
            style,
            {
              canvasBgHex: theme.canvasBgHex,
              borderless: true,
              showTopRule: false,
              brandKit: chartBrandKit,
              slide: slideChartOptions(theme, slide.title, slide.layout === "full_visual_showcase"),
            },
          );
          const svgQa = await auditAndRecoverPlotSvg({
            ai,
            svg: svgStr,
            title: directive.chartSpec.title || slide.title,
            communicativeIntent: `${slide.title}${slide.subtitle ? ` — ${slide.subtitle}` : ""}`,
            backdropHex: theme.canvasBgHex,
            passThreshold: 82,
            model: WHITEPAPER_FAST_MODEL,
          });
          svgStr = svgQa.svg;
          if (svgQa.qa) qaSummaries.push(svgQa.qa);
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
        const featureScene = canIllustrateSummary(slide) && directive.source === "generate_nano_banana";
        const coverTarget = featureScene ? { widthPx: 1216, heightPx: 1620 }
          : slide.layout === "cover"
          ? { widthPx: 1376, heightPx: 1620 }
          : slide.layout === "section_divider"
            ? { widthPx: 1296, heightPx: 1600 }
            : undefined;

        // Path B: Reuse pre-existing white paper chart/visual asset (2400px PNG if SVG; cover-cropped if full-bleed)
        if (!finalData && directive.source === "existing_asset" && directive.existingAssetId) {
          const meta = report.assets.find(a => a.id === directive.existingAssetId);
          const rawBlob = await store.getWhitePaperAssetBlob(userId, report.id, directive.existingAssetId);
          if (rawBlob) {
            const isSvg = isSvgAsset(rawBlob);
            const slideBlob = isSvg && meta?.kind === "chart"
              ? { ...rawBlob, data: Buffer.from(reportChartForSlide(rawBlob.data.toString("utf8"))) }
              : rawBlob;
            const optimized = await optimizeSlideImageBlob(slideBlob, 2400, isSvg ? undefined : coverTarget);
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

        // Path C: Generate fresh bespoke visual via Nano Banana 3 / Nano Banana 2.1 using the Visual Art Bible
        if (!finalData) {
          const isDarkFeatureLayout = slide.layout === "cover" || slide.layout === "section_divider" || slide.layout === "quote_insight";
          const isDarkCanvas = Boolean(theme.isDark) || isDarkFeatureLayout;
          const targetBgHex = isDarkFeatureLayout ? theme.darkBgHex : theme.canvasBgHex;
          const isDiagramDirective = directive.modelTier === "nano_banana_pro";
          const preferredModel = isDiagramDirective
            ? WHITEPAPER_DIAGRAM_MODEL
            : WHITEPAPER_IMAGE_MODEL;
          const aspectRatio = featureScene ? "3:4" : directive.aspectRatio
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

          const useTransparentCutout = !featureScene && shouldUseTransparentSlideCutout({
            layout: slide.layout,
            preferredModel,
            isDiagram: isDiagramDirective,
            hasChartSpec: Boolean(directive.chartSpec),
            prompt: basePrompt,
          });

          let gen: { data: Buffer; mimeType: string };
          let preserveAlpha = false;
          const pvRouting = resolveSlidePaperVizRouting({
            layout: slide.layout,
            isDiagramDirective,
            useTransparentCutout,
            featureScene,
            isDarkCanvas,
            targetBgHex,
          });
          const slidePalette = {
            canvasHex: targetBgHex,
            surfaceHex: isDarkCanvas ? theme.darkBgHex : theme.canvasBgHex,
            inkHex: isDarkCanvas ? "#F8FAFC" : rgbToHex(theme.ink),
            accentHex: theme.accentHex,
            secondaryHex: rgbToHex(theme.accentSecondary),
            isDark: isDarkCanvas,
            styleName: activeVisualTheme?.name || style,
          };
          const slideIntent = [
            slide.title,
            slide.subtitle,
            slide.callout,
            ...(slide.bullets || []).slice(0, 4),
          ].filter(Boolean).join(" — ");

          if (useTransparentCutout) {
            const cutoutPrompt = [
              `ISOLATED FOCAL VISUAL ON COMPLETELY TRANSPARENT BACKGROUND: Create a clean, high-craft editorial object, sculptural metaphor, or crisp conceptual illustration floating freely with zero rectangular frame, zero card border, zero background wall/paper, and zero cast floor shadow on the background. Crisp silhouette edges so it floats natively over a ${isDarkCanvas ? "dark" : "light"} slide canvas with ${theme.accentHex} accents. ZERO text, ZERO letters, ZERO numbers, ZERO watermarks.`,
              basePrompt,
              `UNIFIED VISUAL ART BIBLE: ${storyboard.visualArtBible}`,
              themeArtCue,
              SLIDE_ARTWORK_STANDARD,
            ].filter(Boolean).join(" ");

            const pvCutout = await runPaperVizPipeline({
              ai,
              title: slide.title,
              communicativeIntent: slideIntent,
              draftPrompt: cutoutPrompt,
              palette: slidePalette,
              surfaceRule: pvRouting.surfaceRule,
              aspectRatio,
              mode: pvRouting.mode,
              runPlanner: false,
              runStylist: pvRouting.runStylist,
              maxCriticRounds: pvRouting.maxCriticRounds,
              earlyStopScore: pvRouting.earlyStopScore,
              fastModel: WHITEPAPER_FAST_MODEL,
              renderImage: async ({ prompt, referenceImage }) =>
                generateImageWithGoogleModel(
                  ai,
                  prompt,
                  WHITEPAPER_IMAGE_MODEL,
                  aspectRatio,
                  "2K",
                  {
                    background: "TRANSPARENT",
                    outputMimeType: "image/png",
                    thinkingLevel: "HIGH",
                    ...(referenceImage ? { referenceImages: [referenceImage] } : {}),
                  },
                ),
            });
            gen = { data: pvCutout.data, mimeType: pvCutout.mimeType };
            qaSummaries.push(buildVisualQaSummaryFromPipeline(pvCutout, "paperviz"));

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
            const bgMatchHint = featureScene
              ? `Portrait feature illustration for the left page of an editorial spread. Fill all four edges with a vivid scene in the deck's medium. Choose one recognizable subject, dramatic scale, layered depth and a strong diagonal. Anchor the palette in ${theme.accentHex} and ${theme.darkBgHex} with a contrasting ${rgbToHex(theme.accentSecondary)} focal detail. Keep important subjects inside the center 80%. No text, lettering, numbers, logos or diagrams.`
              : isDarkCanvas
              ? `CRITICAL BACKGROUND REQUIREMENT: Seamless dark-mode editorial artwork on a DEEP SOLID DARK ${targetBgHex} background edge-to-edge — NEVER use a white, cream, beige, or light paper background, and NO borders or frames. Luminous ${theme.accentHex} accents emerging from deep dark atmospheric space.`
              : isDiagramDirective
                ? `Show the specific mechanism on a seamless solid ${targetBgHex} background. Fill 85% of the frame. Place short, high-contrast labels (1–3 words) beside the parts they describe. Use connectors only for real relationships.`
                : `Bold seamless editorial illustration filling 80–85% of the frame on a clean solid ${targetBgHex} background with refined ${theme.accentHex} accents; NO outer box or border, ZERO text, ZERO letters, ZERO numbers, ZERO watermarks.`;
            const visualPrompt = [
              bgMatchHint,
              basePrompt,
              `UNIFIED VISUAL ART BIBLE: ${storyboard.visualArtBible}`,
              themeArtCue,
              SLIDE_ARTWORK_STANDARD,
            ].filter(Boolean).join(" ");

            const pvRendered = await runPaperVizPipeline({
              ai,
              title: slide.title,
              communicativeIntent: slideIntent,
              draftPrompt: visualPrompt,
              palette: slidePalette,
              surfaceRule: pvRouting.surfaceRule,
              aspectRatio,
              mode: pvRouting.mode,
              runPlanner: false,
              runStylist: pvRouting.runStylist,
              maxCriticRounds: pvRouting.maxCriticRounds,
              earlyStopScore: pvRouting.earlyStopScore,
              fastModel: WHITEPAPER_FAST_MODEL,
              renderImage: async ({ prompt, referenceImage }) => {
                const renderOpts = {
                  thinkingLevel: "HIGH" as const,
                  ...(referenceImage ? { referenceImages: [referenceImage] } : {}),
                };
                try {
                  return await generateImageWithGoogleModel(ai, prompt, preferredModel, aspectRatio, "2K", renderOpts);
                } catch (primaryErr: any) {
                  if (preferredModel !== WHITEPAPER_IMAGE_MODEL) {
                    console.warn(`[slides-studio] Diagram model failed on ${slide.id}, retrying with ${WHITEPAPER_IMAGE_MODEL}:`, primaryErr?.message || primaryErr);
                    return await generateImageWithGoogleModel(ai, prompt, WHITEPAPER_IMAGE_MODEL, aspectRatio, "2K", renderOpts);
                  }
                  throw primaryErr;
                }
              },
            });
            gen = { data: pvRendered.data, mimeType: pvRendered.mimeType };
            qaSummaries.push(buildVisualQaSummaryFromPipeline(pvRendered, "paperviz"));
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
          const assetId = `slide-vis-${runNonce}-${slide.id}`;
          await store.saveWhitePaperAssetBlob(userId, report.id, {
            assetId,
            fileName: finalFileName,
            mimeType: finalMime,
            data: finalData,
          });
          createdAssetIds.push(assetId);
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
    }
  };

  await Promise.all(
    Array.from({ length: Math.min(MAX_VISUAL_CONCURRENCY, visualSlides.length) }, () => worker()),
  );

  const qaSummary = aggregateVisualQaSummaries(qaSummaries, "paperviz");
  return { imagesBySlideId, createdTokens, createdAssetIds, qaSummary };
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
    shapeType: "RECTANGLE" | "TEXT_BOX",
    x: number,
    y: number,
    w: number,
    h: number,
    styleOpts?: {
      fill?: RgbColor;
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
        },
      };
      fields.push("shapeBackgroundFill.solidFill");
    } else {
      shapeProperties.shapeBackgroundFill = { propertyState: "NOT_RENDERED" };
      fields.push("shapeBackgroundFill.propertyState");
    }

    shapeProperties.outline = { propertyState: "NOT_RENDERED" };
    fields.push("outline.propertyState");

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
      minFontSize?: number;
      autoFit?: boolean;
      allowTruncate?: boolean;
      color: RgbColor;
      italic?: boolean;
      align?: "START" | "CENTER" | "END";
      valign?: "TOP" | "MIDDLE" | "BOTTOM";
      lineSpacing?: number;
      spaceBelow?: number;
      trackRole?: "title" | "body" | "none";
      layoutForTrack?: SlideLayoutKind;
    },
  ): string | null => {
    const rawClean = sanitizeSlideText(textRaw);
    if (!rawClean) return null;
    const fontFamily = opts.fontFamily || theme.bodyFont;
    const weight = opts.weight || 400;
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
          spaceBelow: opts.spaceBelow,
          allowTruncate: opts.allowTruncate,
        });
    const text = fitted.text;
    const finalFontSize = fitted.fontSize;
    const lineSpacing = fitted.lineSpacing;

    const id = addShape(slideId, "TEXT_BOX", x, y, w, h, {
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

  const addSlideHeader = (slideId: string, slide: SlideSpec, color = theme.ink) => {
    // Keep a common first baseline. Long legacy titles may occupy a second line.
    const title = { fontFamily: theme.displayFont, weight: 700, fontSize: 27, minFontSize: 21, lineSpacing: 104 };
    const single = fitTextToBox(slide.title, CONTENT_WIDTH, 41, title);
    addText(slideId, slide.title, MARGIN_X, 18, CONTENT_WIDTH, 66, {
      ...title,
      fontSize: single.wasTruncated ? 24 : single.fontSize,
      minFontSize: 16,
      color,
      trackRole: "title",
    });
  };

  const addSlideFooter = (slideId: string, slideNum: number, total: number, dark = false, start = MARGIN_X) => {
    const style = {
      color: dark ? theme.inkMutedOnDark : theme.inkMuted,
      fontSize: 9, lineSpacing: 100, trackRole: "none" as const,
    };
    const y = SLIDE_HEIGHT_PT - 28;
    // Only show an explicit customer brand. Repeating the deck title competes with sources.
    if (brandName) addText(slideId, brandName, start, y, Math.min(460, SLIDE_WIDTH_PT - MARGIN_X - start - 90), 17, style);
    addText(slideId, slideNum + " / " + total, SLIDE_WIDTH_PT - MARGIN_X - 80, y, 80, 17, {
      ...style, align: "END",
    });
  };

  // Each point stays editable as one text box. Measure paired rows together so longer text
  // on one side of a comparison never pushes the following pair out of alignment.
  const addPoints = (
    slideId: string,
    columns: SlideBullet[][],
    x: number, y: number, width: number, height: number,
    options: { size?: number; dark?: boolean; gap?: number; labelWidth?: number; contrast?: boolean } = {},
  ) => {
    const rows = Math.max(0, ...columns.map(col => col.length));
    if (!rows) return;
    const gap = options.gap ?? 32;
    const labelW = options.labelWidth ?? 0;
    const colW = (width - labelW - gap * (columns.length - 1)) / columns.length;
    const ink = options.dark ? theme.inkOnDark : theme.ink;
    const muted = options.dark ? theme.inkMutedOnDark : theme.inkMuted;
    const contents = columns.map(col => col.map(p => {
      const lead = labelW ? "" : sanitizeSlideText(p.lead);
      const body = sanitizeSlideText(p.body);
      return { lead, text: [lead, body].filter(Boolean).join("\n") };
    }));
    let size = options.size ?? (rows <= 2 ? 15 : 13.5);
    const measure = () => Array.from({ length: rows }, (_, row) => Math.max(...contents.map(col =>
      fitTextToBox(col[row]?.text || "", colW, height, {
        fontFamily: theme.bodyFont, weight: 500, fontSize: size, minFontSize: size,
        lineSpacing: 115, allowTruncate: false,
      }).estimatedHeight,
    )));
    let heights = measure();
    const sum = () => heights.reduce((a, b) => a + b, 0);
    while (sum() + (rows - 1) * 7 > height && size > 10) {
      size -= 0.5;
      heights = measure();
    }
    const rowGap = rows === 1 ? 0 : Math.max(2, Math.min(labelW ? 35 : 23, (height - sum()) / (rows - 1)));
    const scale = Math.min(1, (height - rowGap * (rows - 1)) / Math.max(1, sum()));
    let top = y;
    heights.forEach((h, row) => {
      const boxH = h * scale;
      if (labelW) addText(slideId, columns[0][row].lead, x, top, labelW - 10, boxH, {
        fontSize: size, weight: 700, color: options.contrast ? theme.accentOnDark : ink, lineSpacing: 115, trackRole: "body",
      });
      contents.forEach((col, index) => {
        const point = col[row];
        if (!point?.text) return;
        const fitted = fitTextToBox(point.text, colW, boxH, {
          fontFamily: theme.bodyFont, weight: 500, fontSize: size, minFontSize: 9.5, lineSpacing: 115,
        });
        const id = addText(slideId, fitted.text, x + labelW + index * (colW + gap), top, colW, boxH, {
          color: options.contrast && index === 1 ? ink : point.lead || labelW ? muted : ink,
          fontSize: fitted.fontSize, lineSpacing: fitted.lineSpacing,
          autoFit: false, trackRole: "body",
        });
        if (id && point.lead && fitted.text.startsWith(point.lead)) {
          reqs.push({
            updateTextStyle: {
              objectId: id,
              textRange: { type: "FIXED_RANGE", startIndex: 0, endIndex: point.lead.length },
              style: {
                weightedFontFamily: { fontFamily: theme.bodyFont, weight: 700 },
                foregroundColor: { opaqueColor: { rgbColor: ink } },
              },
              fields: "weightedFontFamily,foregroundColor",
            },
          });
        }
      });
      top += boxH + rowGap;
    });
  };

  const addCallout = (slideId: string, text: string, x = MARGIN_X, width = CONTENT_WIDTH) => {
    addText(slideId, text, x, 315, width, 54, {
      color: theme.ink, fontSize: 13, minFontSize: 10, weight: 600, lineSpacing: 110, trackRole: "body",
    });
  };

  const addMetrics = (slideId: string, metrics: SlideMetric[], y: number, bottom = 369) => {
    const entries = metrics.slice(0, 4);
    const gap = 16;
    const w = (CONTENT_WIDTH + gap) / entries.length - gap;
    // Use a common type size and value baseline even for e.g. "$120,000" beside "8%".
    const valueStyle = {
      fontSize: entries.length === 1 ? 62 : entries.length === 4 ? 40 : 49,
      minFontSize: 16, weight: 700, fontFamily: theme.displayFont, lineSpacing: 100,
    };
    const size = Math.min(...entries.map(m => {
      const unit = estimateCharWidthRatio(theme.displayFont, 700, m.value);
      const singleLineSize = Math.floor((w - 14.4) / (unit * Math.max(1, m.value.length)) * 2) / 2;
      return Math.max(valueStyle.minFontSize, Math.min(valueStyle.fontSize, singleLineSize));
    }));
    const labelStyle = { fontSize: entries.length > 3 ? 13 : 15, weight: 700, lineSpacing: 106 };
    const labelHeight = Math.max(...entries.map(m => fitTextToBox(m.label, w, 48, {
      ...labelStyle, fontFamily: theme.bodyFont,
    }).estimatedHeight));
    entries.forEach((m, i) => {
      const x = MARGIN_X + i * (w + gap);
      addText(slideId, m.value, x, y, w, 83, {
        ...valueStyle, fontSize: size, color: theme.accent, valign: "BOTTOM", trackRole: "none",
      });
      addText(slideId, m.label, x, y + 89, w, labelHeight, {
        ...labelStyle, color: theme.ink, trackRole: "body",
      });
      const noteY = y + 92 + labelHeight;
      if (m.note) addText(slideId, m.note, x, noteY, w, bottom - noteY, {
        color: theme.inkMuted, fontSize: 12, lineSpacing: 115, trackRole: "body",
      });
    });
  };

  const addVisual = (
    slideId: string,
    img: MaterializedSlideImage | undefined,
    frame: { x: number; y: number; w: number; h: number },
    opts?: { fullBleed?: boolean },
  ) => {
    if (!img) return;
    const showCaption = !opts?.fullBleed && Boolean(img.caption || img.sourceNote);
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

    const innerBox = { ...frame, h: frame.h - captionBandH };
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
      addText(slideId, capText, frame.x, frame.y + frame.h - captionBandH, frame.w, captionBandH, {
        fontFamily: theme.bodyFont,
        weight: 400,
        fontSize: 8.4,
        italic: true,
        color: theme.inkMuted,
        valign: "MIDDLE",
        lineSpacing: 108,
      });
    }
  };

  // ---- Render Every Slide (15 Executive Layouts) ----
  const totalSlides = storyboard.slides.length;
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
      case "cover": {
        setSlideBg(slideId, theme.darkBg);
        if (img) addVisual(slideId, img, { x: 376, y: 0, w: 344, h: SLIDE_HEIGHT_PT }, { fullBleed: true });
        const w = img ? 316 : CONTENT_WIDTH;
        const sub = slide.subtitle || storyboard.deckSubtitle;
        const titleBottom = sub ? 200 : 258;
        addText(slideId, slide.title, MARGIN_X, 36, w, titleBottom - 36, {
          fontFamily: theme.displayFont, weight: 700, fontSize: img ? 35 : 42, minFontSize: 18,
          color: theme.inkOnDark, lineSpacing: 103, valign: "BOTTOM", trackRole: "title",
        });
        if (sub) addText(slideId, sub, MARGIN_X, titleBottom + 9, w, brandLogoUrl ? 102 : 115, {
          color: theme.inkMutedOnDark, fontSize: 15, minFontSize: 10, lineSpacing: 118, trackRole: "body",
        });
        addText(slideId, [!brandLogoUrl && brandName, dateLabel].filter(Boolean).join("    "), MARGIN_X, 354, w, 24, {
          fontSize: 10, color: theme.inkMutedOnDark,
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
                elementProperties: elemProps(slideId, MARGIN_X + 7, 321, 88, 28),
              },
            },
          });
        }
        break;
      }

      case "executive_summary": {
        setSlideBg(slideId, theme.canvasBg);
        const thesis = slide.callout || slide.subtitle || storyboard.deckSubtitle;
        if (img && canIllustrateSummary(slide) && slide.visual?.source === "generate_nano_banana") {
          const x = 327, w = SLIDE_WIDTH_PT - MARGIN_X - x;
          addVisual(slideId, img, { x: 0, y: 0, w: 304, h: SLIDE_HEIGHT_PT }, { fullBleed: true });
          addText(slideId, slide.title, x, 17, w, 79, {
            fontFamily: theme.displayFont, fontSize: 27, minFontSize: 17, weight: 700,
            lineSpacing: 104, color: theme.ink, trackRole: "title",
          });
          if (thesis) addText(slideId, thesis, x, 97, w, 72, {
            fontSize: 14, minFontSize: 11, lineSpacing: 113, color: theme.inkMuted, trackRole: "body",
          });
          const metrics = slide.metrics;
          const top = thesis ? 177 : 118;
          const rowH = (369 - top) / metrics.length;
          const number = { fontFamily: theme.displayFont, weight: 700, fontSize: 35, lineSpacing: 100 };
          const size = Math.min(...metrics.map(m => {
            const width = estimateCharWidthRatio(theme.displayFont, 700, m.value) * m.value.length;
            return Math.min(number.fontSize, Math.floor(104 / Math.max(1, width) * 2) / 2);
          }));
          metrics.forEach((m, i) => {
            const y = top + rowH * i;
            addText(slideId, m.value, x, y, 119, 52, {
              ...number, fontSize: size, color: theme.accent, trackRole: "none", valign: "MIDDLE",
            });
            addText(slideId, m.label, x + 121, y, w - 121, m.note ? 25 : 52, {
              weight: 700, fontSize: 14, color: theme.ink, lineSpacing: 104, valign: "MIDDLE", trackRole: "body",
            });
            if (m.note) addText(slideId, m.note, x + 121, y + 25, w - 121, 37, {
              fontSize: 11.5, color: theme.inkMuted, lineSpacing: 106, trackRole: "body",
            });
          });
          addSlideFooter(slideId, slideNum, totalSlides, false, x);
          break;
        }
        addSlideHeader(slideId, slide);
        if (thesis) addText(slideId, thesis, MARGIN_X, 87, CONTENT_WIDTH - 24, 81, {
          fontSize: 17, minFontSize: 12, lineSpacing: 115, color: theme.inkMuted, trackRole: "body",
        });
        if (slide.metrics?.length) {
          addMetrics(slideId, slide.metrics, thesis ? 172 : 111);
        } else if (slide.bullets?.length) {
          const y = thesis ? 182 : 92;
          addPoints(slideId, [slide.bullets], MARGIN_X, y, CONTENT_WIDTH, 368 - y);
        }
        addSlideFooter(slideId, slideNum, totalSlides);
        break;
      }

      case "big_stat_spotlight": {
        setSlideBg(slideId, theme.canvasBg);
        addSlideHeader(slideId, slide);
        const hero = slide.metrics?.[0];
        if (hero) {
          addText(slideId, hero.value, MARGIN_X, 88, 292, 108, {
            fontFamily: theme.displayFont, color: theme.accent, fontSize: 74, weight: 700,
            minFontSize: 18, lineSpacing: 100, valign: "MIDDLE", trackRole: "none",
          });
          addText(slideId, hero.label, MARGIN_X, 200, 292, 59, {
            color: theme.ink, fontSize: 19, weight: 700, lineSpacing: 108,
          });
          if (hero.note) addText(slideId, hero.note, MARGIN_X, 264, 292, 84, {
            color: theme.inkMuted, fontSize: 14, lineSpacing: 115,
          });
        }
        const x = hero ? MARGIN_X + 322 : MARGIN_X;
        const w = SLIDE_WIDTH_PT - MARGIN_X - x;
        const pointsH = slide.callout ? 203 : 258;
        if (slide.bullets?.length) {
          addPoints(slideId, [slide.bullets], x, 102, w, pointsH);
        } else if (slide.subtitle) {
          addText(slideId, slide.subtitle, x, 102, w, pointsH, { color: theme.ink, fontSize: 17 });
        }
        if (slide.callout) addCallout(slideId, slide.callout, x, w);
        addSlideFooter(slideId, slideNum, totalSlides);
        break;
      }

      case "two_column_contrast": {
        const c = slide.contrast;
        setSlideBg(slideId, c ? theme.darkBg : theme.canvasBg);
        const bottom = slide.callout ? 304 : 368;
        if (c) {
          // Keep distinct legacy leads. Shared criteria read once down the left margin.
          const matches = c.leftPoints.length === c.rightPoints.length && c.leftPoints.every((p, i) =>
            p.lead && p.body && c.rightPoints[i].body && p.lead.toLowerCase() === c.rightPoints[i].lead.toLowerCase(),
          );
          const labelWidth = matches ? 116 : 0;
          const gap = 46;
          const w = (CONTENT_WIDTH - labelWidth - gap) / 2;
          // The second alternative gets a contrasting field below the headline.
          const split = MARGIN_X + labelWidth + w + gap / 2;
          const paper = ensureAccessibleColorOnBg(darkenHex(theme.accentHex, 0.69), rgbToHex(theme.inkOnDark), 8);
          const fieldTop = 84;
          const fieldBottom = slide.callout ? 308 : SLIDE_HEIGHT_PT;
          addShape(slideId, "RECTANGLE", split, fieldTop, SLIDE_WIDTH_PT - split, fieldBottom - fieldTop, { fill: hexToRgb(paper) });
          addSlideHeader(slideId, slide, theme.inkOnDark);
          const heads = [c.leftTitle, c.rightTitle];
          const style = { fontFamily: theme.displayFont, fontSize: 21, weight: 700, lineSpacing: 105 };
          const size = Math.min(...heads.map(t => fitTextToBox(t, w, 54, style).fontSize));
          const headH = Math.max(...heads.map(t => fitTextToBox(t, w, 54, { ...style, fontSize: size }).estimatedHeight));
          heads.forEach((title, i) => addText(slideId, title, MARGIN_X + labelWidth + i * (w + gap), 99, w, headH, {
            ...style, fontSize: size, color: theme.inkOnDark, trackRole: "body",
          }));
          const y = 99 + headH + (matches ? 22 : 13);
          addPoints(slideId, [c.leftPoints, c.rightPoints], MARGIN_X, y, CONTENT_WIDTH, bottom - y, {
            gap, labelWidth, dark: true, contrast: true,
          });
          if (slide.callout) addText(slideId, slide.callout, MARGIN_X, 315, CONTENT_WIDTH, 54, {
            color: theme.inkOnDark, fontSize: 13, weight: 600, lineSpacing: 110, trackRole: "body",
          });
        } else {
          addSlideHeader(slideId, slide);
          addPoints(slideId, [slide.bullets || []], MARGIN_X, 91, CONTENT_WIDTH, bottom - 91);
          if (slide.callout) addCallout(slideId, slide.callout);
        }
        addSlideFooter(slideId, slideNum, totalSlides, !!c);
        break;
      }

      case "quote_insight": {
        setSlideBg(slideId, theme.darkBg);
        const q = slide.quote;
        const copy = q?.quote || slide.callout || slide.subtitle || slide.title;
        const text = q?.isVerbatimQuote && !/^[“"]/.test(copy) ? "“" + copy + "”" : copy;
        addText(slideId, text, MARGIN_X + 22, 39, CONTENT_WIDTH - 44, 207, {
          color: theme.inkOnDark, fontFamily: theme.displayFont, fontSize: 30,
          minFontSize: 16, weight: 600, lineSpacing: 112, valign: "BOTTOM", trackRole: "title",
        });
        if (q?.attribution) addText(slideId, q.attribution, MARGIN_X + 22, 268, CONTENT_WIDTH - 44, 35, {
          color: theme.accentOnDark, fontSize: 14, weight: 600, lineSpacing: 105,
        });
        const context = [q?.role, q?.context].filter(Boolean).join(", ");
        if (context) addText(slideId, context, MARGIN_X + 22, 304, CONTENT_WIDTH - 44, 53, {
          color: theme.inkMutedOnDark, fontSize: 12,
        });
        addSlideFooter(slideId, slideNum, totalSlides, true);
        break;
      }

      case "two_by_two_matrix": {
        setSlideBg(slideId, theme.canvasBg);
        addSlideHeader(slideId, slide);
        const mat = slide.matrix;
        if (!mat) {
          addPoints(slideId, [slide.bullets || []], MARGIN_X, 91, CONTENT_WIDTH, 270);
          addSlideFooter(slideId, slideNum, totalSlides);
          break;
        }
        // The only boundaries here encode position along the two axes.
        const x = MARGIN_X + 95;
        const y = 91;
        const w = (CONTENT_WIDTH - 95) / 2;
        const h = 116;
        const axis = { color: theme.inkMuted, fontSize: 11, minFontSize: 8.5, lineSpacing: 106 };
        addText(slideId, mat.yHighLabel, MARGIN_X, y, 88, 34, axis);
        addText(slideId, mat.yAxisLabel, MARGIN_X, y + 66, 88, 96, {
          ...axis, weight: 700, color: theme.ink, valign: "MIDDLE",
        });
        addText(slideId, mat.yLowLabel, MARGIN_X, y + 2 * h - 34, 88, 34, { ...axis, valign: "BOTTOM" });
        mat.quadrants.slice(0, 4).forEach((q, i) => {
          const left = x + (i % 2) * w;
          const top = y + Math.floor(i / 2) * h;
          const focus = i === (mat.highlightIndex ?? 1);
          addShape(slideId, "RECTANGLE", left, top, w - 2, h - 2, {
            fill: focus ? theme.accentSoft : theme.tableStripeBg,
          });
          addText(slideId, q.title, left + 6, top + 6, w - 14, 35, {
            color: focus ? theme.accent : theme.ink, fontSize: 14, minFontSize: 10.5, weight: 700, lineSpacing: 104,
          });
          addText(slideId, q.body, left + 6, top + 41, w - 14, q.tag ? 48 : 67, {
            color: theme.ink, fontSize: 11.5, minFontSize: 9, lineSpacing: 110,
          });
          if (q.tag) addText(slideId, q.tag, left + 6, top + 89, w - 14, 20, {
            ...axis, fontSize: 10, weight: 600,
          });
        });
        addText(slideId, mat.xLowLabel, x, 331, 156, 36, axis);
        addText(slideId, mat.xAxisLabel, x + 156, 331, Math.max(120, w * 2 - 312), 36, {
          ...axis, color: theme.ink, weight: 700, align: "CENTER",
        });
        addText(slideId, mat.xHighLabel, x + w * 2 - 156, 331, 156, 36, { ...axis, align: "END" });
        addSlideFooter(slideId, slideNum, totalSlides);
        break;
      }

      // Keep the legacy process layout key for saved decks. Sequence comes from the step numbers.
      case "process_chevron_flow":
      case "three_pillars": {
        setSlideBg(slideId, theme.canvasBg);
        addSlideHeader(slideId, slide);
        const process = slide.layout === "process_chevron_flow";
        const items = process
          ? slide.processSteps?.map(s => ({ title: s.title, body: s.body, detail: s.metric, number: s.step }))
          : slide.pillars?.map(p => ({ title: p.title, body: p.body, detail: p.tag, number: p.number }));
        const columns = items?.length ? items : (slide.bullets || []).slice(0, process ? 5 : 3).map(b => ({
          title: b.lead, body: b.body, detail: undefined, number: undefined,
        }));
        const intro = slide.callout && process ? undefined : slide.subtitle;
        if (intro) addText(slideId, intro, MARGIN_X, 85, CONTENT_WIDTH, 44, {
          color: theme.inkMuted, fontSize: 14, lineSpacing: 110,
        });
        const y = intro ? 140 : 99;
        const end = slide.callout ? 303 : 365;
        const gap = 11;
        const w = (CONTENT_WIDTH + gap) / Math.max(1, columns.length) - gap;
        const dense = columns.length >= 4;
        columns.forEach((entry, i) => {
          const x = MARGIN_X + (w + gap) * i;
          const offset = process ? 42 : 0;
          if (process) addText(slideId, entry.number || String(i + 1), x, y, w, 39, {
            color: theme.accent, fontSize: 23, weight: 600, lineSpacing: 100, trackRole: "none",
          });
          addText(slideId, entry.title, x, y + offset, w, 48, {
            color: process ? theme.ink : theme.accent, fontSize: dense ? 14 : 16, weight: 700, lineSpacing: 106,
          });
          const top = y + offset + 49;
          const detailH = entry.detail ? 35 : 0;
          addText(slideId, entry.body, x, top, w, end - top - detailH, {
            color: theme.ink, fontSize: dense ? 12 : 13, minFontSize: 9, lineSpacing: 115,
          });
          if (entry.detail) addText(slideId, entry.detail, x, end - detailH, w, detailH, {
            color: theme.inkMuted, fontSize: 11, weight: 600, lineSpacing: 105, valign: "BOTTOM",
          });
        });
        if (slide.callout) addCallout(slideId, slide.callout);
        addSlideFooter(slideId, slideNum, totalSlides);
        break;
      }

      case "section_divider": {
        setSlideBg(slideId, theme.darkBg);
        const w = img ? 330 : CONTENT_WIDTH;
        if (img) addVisual(slideId, img, { x: 396, y: 0, w: 324, h: SLIDE_HEIGHT_PT }, { fullBleed: true });
        addText(slideId, slide.sectionNumber || String(slideNum).padStart(2, "0"), MARGIN_X, 44, w, 68, {
          color: theme.accentOnDark, fontSize: 46, weight: 600, lineSpacing: 100, trackRole: "none",
        });
        addText(slideId, slide.title, MARGIN_X, 130, w, 116, {
          color: theme.inkOnDark, fontFamily: theme.displayFont, weight: 700, fontSize: 29,
          lineSpacing: 105, minFontSize: 16, trackRole: "title",
        });
        const sub = slide.subtitle || slide.callout;
        if (sub) addText(slideId, sub, MARGIN_X, 253, w, 103, {
          color: theme.inkMutedOnDark, fontSize: 15, lineSpacing: 115,
        });
        break;
      }

      case "split_visual_right":
      case "split_visual_left": {
        setSlideBg(slideId, theme.canvasBg);
        addSlideHeader(slideId, slide);
        const artLeft = slide.layout === "split_visual_left";
        const artW = slide.visual?.source === "render_chart" ? 362 : 342;
        const gap = 22;
        const textW = img ? CONTENT_WIDTH - artW - gap : CONTENT_WIDTH;
        const x = img && artLeft ? MARGIN_X + artW + gap : MARGIN_X;
        if (img) {
          const artX = (artLeft ? MARGIN_X : MARGIN_X + textW + gap) + 6;
          addVisual(slideId, img, { x: artX, y: 87, w: artW - 12, h: 271 });
        }
        const h = slide.callout ? 204 : 264;
        if (slide.bullets?.length) {
          addPoints(slideId, [slide.bullets], x, 94, textW, h);
        } else if (slide.subtitle) {
          addText(slideId, slide.subtitle, x, 94, textW, h, { color: theme.ink, fontSize: 16 });
        }
        if (slide.callout) addCallout(slideId, slide.callout, x, textW);
        addSlideFooter(slideId, slideNum, totalSlides);
        break;
      }

      case "full_visual_showcase": {
        setSlideBg(slideId, theme.canvasBg);
        addSlideHeader(slideId, slide);
        const h = slide.callout ? 223 : 278;
        if (img) {
          addVisual(slideId, img, { x: MARGIN_X + 6, y: 85, w: CONTENT_WIDTH - 12, h });
        } else if (slide.metrics?.length) {
          addMetrics(slideId, slide.metrics, 96, slide.callout ? 307 : 369);
        } else {
          const points = slide.bullets?.length ? slide.bullets
            : slide.pillars?.length ? slide.pillars.map(p => ({ lead: p.title, body: p.body }))
            : [slide.subtitle, slide.visual?.caption, !slide.callout && slide.speakerNotes]
                .filter((s): s is string => Boolean(s)).slice(0, 2).map(body => ({ lead: "", body }));
          addPoints(slideId, [points], MARGIN_X, 90, CONTENT_WIDTH, h - 5, { size: 16 });
        }
        if (slide.callout) addCallout(slideId, slide.callout);
        addSlideFooter(slideId, slideNum, totalSlides);
        break;
      }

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
              elementProperties: elemProps(slideId, MARGIN_X, 91, CONTENT_WIDTH, tableH),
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
          addPoints(slideId, [slide.bullets], MARGIN_X, 94, CONTENT_WIDTH, 214);
        }

        if (slide.callout) addCallout(slideId, slide.callout);
        addSlideFooter(slideId, slideNum, totalSlides);
        break;
      }

      case "recommendations_roadmap": {
        setSlideBg(slideId, theme.canvasBg);
        addSlideHeader(slideId, slide);
        const steps: SlideRoadmapStep[] = (slide.roadmap?.length ? slide.roadmap
          : (slide.bullets || []).map((b, i) => ({
            phase: "Step " + (i + 1), horizon: "", title: b.lead, actions: [b.body],
          }))).slice(0, 4);
        const scale = roadmapScale(steps);
        const rowH = Math.min(110, 276 / Math.max(1, steps.length));
        const dense = steps.length === 4;
        steps.forEach((step, i) => {
          const y = 91 + rowH * i;
          const h = rowH - 9;
          if (scale) {
            const { offset, span, duration } = scale[i];
            const plotX = MARGIN_X + 7, plotW = 122;
            // Short schedules get one mark per time unit. Use a continuous
            // scale for longer plans so individual days don't turn into noise.
            if (duration <= 12) {
              const stepW = plotW / duration;
              for (let j = 0; j < duration; j++) {
                const midpoint = (j + 0.5) / duration;
                const active = midpoint > offset && midpoint < offset + span;
                addShape(slideId, "RECTANGLE", plotX + j * stepW, y + 33, stepW - 1.5, 23, {
                  fill: active ? theme.accent : theme.accentSoft,
                });
              }
            } else {
              addShape(slideId, "RECTANGLE", plotX, y + 33, plotW, 23, { fill: theme.accentSoft });
              addShape(slideId, "RECTANGLE", plotX + plotW * offset, y + 33, plotW * span, 23, { fill: theme.accent });
            }
          }
          // Named phases use the dates as written, without inferring durations.
          const phase = step.horizon && !/^(phase|step|stage)\s*\d+$/i.test(step.phase)
            && step.phase !== step.horizon ? step.phase : "";
          addText(slideId, step.horizon || step.phase, MARGIN_X, y, 138, scale ? 30 : phase ? h * 0.55 : h, {
            fontSize: dense ? 14 : 15, weight: 700, color: theme.accent, lineSpacing: 106,
          });
          if (phase) addText(slideId, phase, MARGIN_X, y + h * 0.55, 138, h * 0.45, {
            fontSize: 11, color: theme.inkMuted, lineSpacing: 106,
          });
          const titleStyle = { fontFamily: theme.bodyFont, fontSize: dense ? 14 : 15, weight: 700, lineSpacing: 106 };
          const titleHeight = step.impact
            ? fitTextToBox(step.title, 196, h * 0.56, titleStyle).estimatedHeight
            : h;
          addText(slideId, step.title, MARGIN_X + 156, y, 196, titleHeight, {
            ...titleStyle, color: theme.ink, trackRole: "body",
          });
          if (step.impact) addText(slideId, step.impact, MARGIN_X + 156, y + titleHeight, 196, h - titleHeight, {
            fontSize: 11.5, color: theme.inkMuted, lineSpacing: 108,
          });
          addText(slideId, step.actions.join("\n"), MARGIN_X + 360, y, CONTENT_WIDTH - 360, h, {
            fontSize: dense ? 12 : 13, minFontSize: 9, color: theme.ink,
            lineSpacing: 112, spaceBelow: 4, trackRole: "body",
          });
        });
        addSlideFooter(slideId, slideNum, totalSlides);
        break;
      }

      case "closing_takeaways": {
        setSlideBg(slideId, theme.darkBg);
        const w = sources.length ? 386 : CONTENT_WIDTH;
        addText(slideId, slide.title, MARGIN_X, 28, w, 68, {
          fontFamily: theme.displayFont, fontSize: 25, minFontSize: 16, weight: 700,
          color: theme.inkOnDark, lineSpacing: 106, trackRole: "title",
        });
        const takeaways = slide.bullets?.length ? slide.bullets.slice(0, 3)
          : [{ lead: "", body: slide.callout || slide.subtitle || storyboard.deckSubtitle || "" }];
        addPoints(slideId, [takeaways], MARGIN_X, 106, w, 252, { dark: true, size: 14 });
        const panelX = 438;
        const panelW = SLIDE_WIDTH_PT - MARGIN_X - panelX;
        const curatedSources = sources.slice(0, 7);
        if (curatedSources.length > 0) {
          addText(slideId, "Sources", panelX + 16, 35, panelW - 32, 32, {
            fontSize: 15, weight: 700, color: theme.inkOnDark, lineSpacing: 110,
          });
          const srcBoxW = panelW - 32;
          const srcBoxH = 280;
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
            const label = clampAtWordBoundary(sanitizeSlideText(s.title || host || s.uri), 64, { ellipsis: true });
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
        }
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

    // Prefer calibrated Gemini Decisions API (`gemini-decision-2`) when GEMINI_API_KEY is configured:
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
            "Flag only genuine visual defects such as clipped text, collisions, an overflowing table cell, or overlapping text in adjacent columns. Intentional whitespace between aligned text groups needs no change.",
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
        config: {
          responseMimeType: "application/json",
          thinkingConfig: { thinkingLevel: ThinkingLevel.LOW },
          maxOutputTokens: 32_768,
        },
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
  storyboardAssetId?: string;
  htmlAssetId?: string;
  handoutAssetId?: string;
  pptxAssetId?: string;
  thumbnailAssetId?: string;
  syncedToGoogleSlides?: boolean;
  qa?: VisualQaSummary;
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
    ...(opts.storyboardAssetId ? { storyboardAssetId: opts.storyboardAssetId } : {}),
    ...(opts.htmlAssetId ? { htmlAssetId: opts.htmlAssetId } : {}),
    ...(opts.handoutAssetId ? { handoutAssetId: opts.handoutAssetId } : {}),
    ...(opts.pptxAssetId ? { pptxAssetId: opts.pptxAssetId } : {}),
    ...(opts.thumbnailAssetId ? { thumbnailAssetId: opts.thumbnailAssetId } : {}),
    ...(opts.syncedToGoogleSlides !== undefined ? { syncedToGoogleSlides: opts.syncedToGoogleSlides } : {}),
    ...(opts.qa ? { qa: opts.qa } : {}),
    createdAt: opts.createdAt,
  };

  if (existingIdx >= 0) {
    nextVariants[existingIdx] = variant;
  } else {
    nextVariants.push(variant);
  }

  return nextVariants.length > 12 ? nextVariants.slice(-12) : nextVariants;
}

export function resolveSlidesVariant(
  report: WhitePaperReport,
  requestedVariantId?: string,
): SlidesVariant | null {
  const variants = Array.isArray(report.slidesVariants) ? report.slidesVariants : [];
  const cleanId = String(requestedVariantId || "").trim();
  if (cleanId && variants.length > 0) {
    const hit = variants.find(v => v.id === cleanId || v.slidesId === cleanId);
    if (hit) return hit;
  }
  if (variants.length > 0) {
    return variants[variants.length - 1];
  }
  if (report.googleSlidesStatus === "completed" && (report.googleSlidesId || report.googleSlidesUrl)) {
    const resolvedStyle = normalizeReportStyle(report.googleSlidesStyle || report.style);
    const theme = resolveVisualTheme(report.googleSlidesThemeId, resolvedStyle);
    return {
      id: "sl_legacy",
      slidesId: report.googleSlidesId || "slides-legacy",
      slidesUrl: report.googleSlidesUrl || "",
      ...(report.googleSlidesFolderUrl ? { folderUrl: report.googleSlidesFolderUrl } : {}),
      title: report.googleSlidesTitle || report.title,
      style: resolvedStyle,
      visualThemeId: theme.id,
      visualThemeName: theme.name,
      deckMode: report.googleSlidesMode || "strategy",
      ...(report.googleSlidesCount !== undefined ? { slideCount: report.googleSlidesCount } : {}),
      ...(report.narrativeArcName ? { narrativeArcName: report.narrativeArcName } : {}),
      syncedToGoogleSlides: Boolean(report.googleSlidesUrl),
      createdAt: report.exportedToSlidesAt || report.updatedAt,
    };
  }
  return null;
}

export async function startGoogleSlidesJob(opts: {
  store: DataStore;
  userId: string;
  reportId: string;
  googleAccessToken?: string;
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
  const queuedStage = refinementInstructions
    ? `Refining Google Slides deck: "${refinementInstructions.slice(0, 56)}"...`
    : freshTopicQuery && !usesOnlyProjectSources(report)
      ? `Researching topic & planning ${countPrefix}deck...`
      : `Starting ${countPrefix}${SLIDE_DECK_MODE_META[chosenMode].name} (${getSlideTheme(chosenStyle, brandKit, slideThemeVisualId).name})...`;
  const queued = (await store.updateWhitePaperReport(userId, reportId, cur => ({
    ...cur,
    googleSlidesStyle: chosenStyle,
    googleSlidesMode: chosenMode,
    googleSlidesStatus: "queued",
    googleSlidesProgress: 5,
    googleSlidesStage: queuedStage,
    googleSlidesError: undefined,
    updatedAt: now,
  }))) || await store.upsertWhitePaperReport({
    ...report,
    googleSlidesStyle: chosenStyle,
    googleSlidesMode: chosenMode,
    googleSlidesStatus: "queued",
    googleSlidesProgress: 5,
    googleSlidesStage: queuedStage,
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
  googleAccessToken?: string;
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
  googleAccessToken?: string;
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
  const ephemeralAssetIdsToClean: string[] = [];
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
    const saved = await store.updateWhitePaperReport(userId, current.id, latest => ({
      ...latest,
      ...extra,
      googleSlidesStyle: style,
      googleSlidesMode: deckMode,
      googleSlidesStatus: status,
      googleSlidesStage: stage,
      googleSlidesProgress: progress,
      updatedAt: new Date().toISOString(),
    }));
    if (!saved) return false;
    current = saved;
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
                thinkingConfig: { thinkingLevel: ThinkingLevel.LOW },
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

      const savedGrounding = await store.updateWhitePaperReport(userId, current.id, latestForGrounding => ({
        ...latestForGrounding,
        abstract: combinedAbstract,
        markdown: combinedMarkdown,
        sources: resolvedSources,
        wordCount: wc,
        estimatedReadMinutes: Math.max(1, Math.ceil(wc / 220)),
        updatedAt: new Date().toISOString(),
      }));
      if (savedGrounding) current = savedGrounding;
      console.log(
        `[slides-studio] Stage 0 grounding ready for "${groundingTopic.slice(0, 50)}": ${wc} words, ${resolvedSources.length} verified sources`,
      );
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
      if (!usesOnlyProjectSources(current)) {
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
            config: {
              tools: [{ googleSearch: {} }],
              thinkingConfig: { thinkingLevel: ThinkingLevel.LOW },
            },
          });
          const supText = (supRes.text || "").trim();
          const supSources = await resolveGroundingSources(
            extractUniqueGroundingSources(supRes.candidates?.[0]?.groundingMetadata),
            8,
          );
          if (supText.length >= 60 || supSources.length > 0) {
            const savedSup = await store.updateWhitePaperReport(userId, current.id, latest => {
              const mergedSources = Array.from(
                new Map([...(latest.sources || []), ...supSources].map(s => [s.uri, s])).values(),
              );
              const mergedMd = supText.length >= 60
                ? `${latest.markdown || ""}\n\n---\n\n## Refinement Research (${dateCtx.fullDate})\n\n${supText}`.trim()
                : latest.markdown;
              return {
                ...latest,
                markdown: mergedMd,
                sources: mergedSources,
                updatedAt: new Date().toISOString(),
              };
            });
            if (savedSup) current = savedSup;
          }
        } catch (supErr: any) {
          console.warn("[slides-studio] Refinement supplemental search skipped:", supErr?.message || supErr);
        }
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
    const { imagesBySlideId, createdTokens, createdAssetIds, qaSummary: slidesVisualQa } = await materializeSlideImages({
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
    ephemeralAssetIdsToClean.push(...createdAssetIds);

    // Stage 3: Build Standalone Native 16:9 HTML5 Deck, 2-Up Handout, Editable .pptx & SVG Cover
    const hasGoogleOAuth = Boolean(googleAccessToken && googleAccessToken !== "sandbox");
    const shouldCreateFreshDeck =
      !priorSlidesId
      || opts.createNewVariant === true
      || (Boolean(opts.visualTheme) && resolvedVisualTheme.id !== priorThemeId && !refinementInstructions);
    const isRefiningExisting = Boolean(hasGoogleOAuth && refinementInstructions && current.googleSlidesId && !shouldCreateFreshDeck);
    if (!(await checkpoint("building", `${isRefiningExisting ? "Updating" : "Rendering"} ${totalSlides}-slide ${modeMeta.shortName} deck (${theme.name})...`, 70))) return;
    const safeDeckTitle = clampAtWordBoundary(
      (storyboard.deckTitle || current.title || "Meeker Research Presentation")
        .replace(/[\\/:*?"<>|]/g, " ")
        .replace(/\s+/g, " ")
        .trim(),
      140,
    );
    // Never append internal visual style/theme names (e.g. "— Crispy", "— Collage") onto Drive artifact titles.
    const presentationTitle = safeDeckTitle;

    // Collect embedded raster/SVG bytes for standalone native HTML5, 2-up handout & .pptx export BEFORE ephemeral cleanup
    const embeddedImagesBySlideId = new Map<string, EmbeddedSlideImage>();
    await Promise.all(
      Array.from(imagesBySlideId.entries()).map(async ([sid, imgMeta]) => {
        const blob = await store.getWhitePaperAssetBlob(userId, current.id, imgMeta.assetId).catch(() => null);
        if (blob && blob.data.byteLength > 0) {
          embeddedImagesBySlideId.set(sid, {
            mimeType: blob.mimeType || imgMeta.mimeType || "image/png",
            base64: blob.data.toString("base64"),
            data: blob.data,
            width: imgMeta.width,
            height: imgMeta.height,
          });
        }
      }),
    );

    const nativeSlug = slugifyTitle(safeDeckTitle);
    const nativeKey = crypto.randomBytes(5).toString("hex");
    const storyboardAssetId = `slides-sb-${nativeKey}`;
    const htmlAssetId = `slides-html-${nativeKey}`;
    const handoutAssetId = `slides-handout-${nativeKey}`;
    const pptxAssetId = `slides-pptx-${nativeKey}`;
    const thumbnailAssetId = `slides-thumb-${nativeKey}`;

    const nativeHandoutHtml = renderSlidesHandoutHtml({
      storyboard,
      theme,
      imagesBySlideId: embeddedImagesBySlideId,
    });
    const nativePptxBuf = buildEditablePptxBuffer({
      storyboard,
      theme,
      imagesBySlideId: embeddedImagesBySlideId,
    });
    const nativeCoverSvg = renderSlideDeckCoverSvg(storyboard, theme);

    await Promise.all([
      store.saveWhitePaperAssetBlob(userId, current.id, {
        assetId: storyboardAssetId,
        fileName: `${nativeSlug}-storyboard.json`,
        mimeType: "application/json",
        data: Buffer.from(JSON.stringify({ storyboard, style, visualThemeId: resolvedVisualTheme.id, deckMode }), "utf8"),
      }),
      store.saveWhitePaperAssetBlob(userId, current.id, {
        assetId: handoutAssetId,
        fileName: `${nativeSlug}-handout.html`,
        mimeType: "text/html; charset=utf-8",
        data: Buffer.from(nativeHandoutHtml, "utf8"),
      }),
      store.saveWhitePaperAssetBlob(userId, current.id, {
        assetId: pptxAssetId,
        fileName: `${nativeSlug}.pptx`,
        mimeType: "application/vnd.openxmlformats-officedocument.presentationml.presentation",
        data: nativePptxBuf,
      }),
      store.saveWhitePaperAssetBlob(userId, current.id, {
        assetId: thumbnailAssetId,
        fileName: `${nativeSlug}-cover.svg`,
        mimeType: "image/svg+xml",
        data: Buffer.from(nativeCoverSvg, "utf8"),
      }),
    ]);

    let presentationId = `native_${nativeKey}`;
    let presentationUrl = "";
    let initialSlideIdToDelete: string | undefined;
    let slideIdsToDelete: string[] = [];
    let revIdPrefix: string | undefined;
    let updatedInPlace = false;
    let embeddedVisualCount = embeddedImagesBySlideId.size;
    let qaFixes = 0;
    let folderUrl: string | undefined = current.googleSlidesFolderUrl;
    let syncedToGoogleSlides = false;

    if (hasGoogleOAuth && googleAccessToken) {
      try {
        let gPresentationId = "";
        let gPresentationUrl = "";
        if (isRefiningExisting && current.googleSlidesId && !current.googleSlidesId.startsWith("native_")) {
          try {
            const existingSlideIds = await gslidesGetSlideObjectIds(googleAccessToken, current.googleSlidesId);
            if (existingSlideIds.length > 0) {
              gPresentationId = current.googleSlidesId;
              gPresentationUrl = current.googleSlidesUrl || `https://docs.google.com/presentation/d/${gPresentationId}/edit`;
              slideIdsToDelete = existingSlideIds;
              revIdPrefix = `r${String(Date.now()).slice(-5)}`;
              storyboard.slides.forEach((s, idx) => {
                const oldId = s.id;
                const nextSlideId = `${revIdPrefix}_s${String(idx + 1).padStart(2, "0")}`;
                s.id = nextSlideId;
                const mappedImg = imagesBySlideId.get(oldId);
                if (mappedImg) {
                  imagesBySlideId.delete(oldId);
                  imagesBySlideId.set(nextSlideId, { ...mappedImg, slideId: nextSlideId });
                }
                const mappedEmb = embeddedImagesBySlideId.get(oldId);
                if (mappedEmb) {
                  embeddedImagesBySlideId.delete(oldId);
                  embeddedImagesBySlideId.set(nextSlideId, mappedEmb);
                }
              });
              updatedInPlace = true;
            }
          } catch (inPlaceErr: any) {
            console.warn("[slides-studio] Could not update existing presentation in-place, creating a fresh deck:", inPlaceErr?.message || inPlaceErr);
          }
        }

        if (!gPresentationId) {
          const created = await gslidesCreatePresentation(googleAccessToken, presentationTitle);
          gPresentationId = created.presentationId;
          gPresentationUrl = created.webViewLink;
          initialSlideIdToDelete = created.initialSlideId;
        }

        // Stage ephemeral brand logo if configured in user's Brand Kit
        let brandLogoUrl: string | undefined;
        if (brandKit?.logoDataUrl) {
          try {
            const { decodeBrandLogoDataUrl } = await import("./brand-kit");
            const decoded = decodeBrandLogoDataUrl(brandKit.logoDataUrl);
            if (decoded) {
              const logoAssetId = `brand-logo-cover-${crypto.randomBytes(4).toString("hex")}`;
              await store.saveWhitePaperAssetBlob(userId, current.id, {
                assetId: logoAssetId,
                fileName: decoded.mimeType === "image/png" ? "brand-logo.png" : "brand-logo.jpg",
                mimeType: decoded.mimeType,
                data: decoded.data,
              });
              ephemeralAssetIdsToClean.push(logoAssetId);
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
          } catch {}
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

        await sendSlidesBatches(googleAccessToken, gPresentationId, structureRequests, 90_000);

        if (imageRequests.length > 0) {
          if (!(await checkpoint("building", `Embedding ${imageRequests.length} bespoke visuals & charts...`, 80))) return;
          try {
            await gslidesBatchUpdate(googleAccessToken, gPresentationId, imageRequests.map(i => i.request), 90_000);
            embeddedVisualCount = imageRequests.length;
          } catch (batchErr: any) {
            console.warn("[slides-studio] Batch image insert fell back to individual inserts:", batchErr?.message || batchErr);
            let inserted = 0;
            for (const item of imageRequests) {
              try {
                await gslidesBatchUpdate(googleAccessToken, gPresentationId, [item.request], 45_000);
                inserted++;
              } catch (singleErr: any) {
                console.warn(`[slides-studio] Single image insert skipped (${item.slideId}):`, singleErr?.message || singleErr);
              }
            }
            embeddedVisualCount = Math.max(embeddedVisualCount, inserted);
          }
        }

        if (!(await checkpoint("building", "Writing presenter speaker notes...", 88))) return;
        try {
          const notesMap = await gslidesGetSlideNotesIds(googleAccessToken, gPresentationId);
          const noteRequests: Array<Record<string, unknown>> = [];
          for (const slide of storyboard.slides) {
            const notesObjId = notesMap.get(slide.id);
            const cleanNotes = sanitizeSlideText(slide.speakerNotes);
            if (notesObjId && cleanNotes) {
              noteRequests.push({
                insertText: { objectId: notesObjId, insertionIndex: 0, text: cleanNotes },
              });
            }
          }
          if (noteRequests.length > 0) {
            await sendSlidesBatches(googleAccessToken, gPresentationId, noteRequests, 45_000);
          }
        } catch (notesErr: any) {
          console.warn("[slides-studio] Speaker notes warning:", notesErr?.message || notesErr);
        }

        if (!(await checkpoint("building", "Running Multimodal Vision QA on rendered slides...", 93))) return;
        try {
          qaFixes = await runVisualQaAndPatch({
            ai,
            googleAccessToken,
            presentationId: gPresentationId,
            storyboard,
            slideTextRegistry,
            userId,
          });
        } catch (qaErr: any) {
          console.warn("[slides-studio] Vision QA skipped (non-fatal):", qaErr?.message || qaErr);
        }

        if (!updatedInPlace) {
          if (!(await checkpoint("building", "Filing deck into Meeker Presentations...", 97))) return;
          try {
            const folder = await gdriveEnsureFolder(googleAccessToken, "Meeker Presentations");
            folderUrl = folder.webViewLink;
            await gdriveMoveFileToFolder(googleAccessToken, gPresentationId, folder.id);
          } catch (folderErr: any) {
            console.warn("[slides-studio] Drive folder move warning:", folderErr?.message || folderErr);
          }
        }

        presentationId = gPresentationId;
        presentationUrl = gPresentationUrl;
        syncedToGoogleSlides = true;
      } catch (googleSyncErr: any) {
        // Non-fatal! Native deck + PPTX + Handout are already built and saved.
        console.warn("[slides-studio] Optional Google Slides sync failed; keeping standalone native deck:", String(googleSyncErr?.message || googleSyncErr).slice(0, 180));
      }
    }

    // Save the final Native HTML5 deck (linking to Google Slides if synced)
    const nativeDeckHtml = renderNativeSlideDeckHtml({
      storyboard,
      theme,
      imagesBySlideId: embeddedImagesBySlideId,
      googleSlidesUrl: presentationUrl || undefined,
    });
    await store.saveWhitePaperAssetBlob(userId, current.id, {
      assetId: htmlAssetId,
      fileName: `${nativeSlug}-slides.html`,
      mimeType: "text/html; charset=utf-8",
      data: Buffer.from(nativeDeckHtml, "utf8"),
    });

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
      storyboardAssetId,
      htmlAssetId,
      handoutAssetId,
      pptxAssetId,
      thumbnailAssetId,
      syncedToGoogleSlides,
      ...(slidesVisualQa ? { qa: slidesVisualQa } : {}),
      createdAt: now,
    });
    const statusText = syncedToGoogleSlides
      ? `${totalSlides} slides · ${embeddedVisualCount} visuals${qaSuffix} ${updatedInPlace ? "updated in Google Slides" : "ready (Native + Google Slides)"}`
      : `${totalSlides} slides · ${embeddedVisualCount} visuals ready (Native + PPTX)`;
    await checkpoint(
      "completed",
      statusText,
      100,
      {
        googleSlidesId: presentationId,
        googleSlidesUrl: presentationUrl || current.googleSlidesUrl,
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
      `[slides-studio] ${syncedToGoogleSlides ? (updatedInPlace ? "Refined in-place" : "Created+Synced") : "Created Native"} Slides "${finalDeckTitle}" (${presentationId}, ${totalSlides} slides, ${embeddedVisualCount} visuals, mode=${deckMode}, style=${style}, theme=${resolvedVisualTheme.id}, variants=${nextVariants.length}, qaFixes=${qaFixes})`,
    );
    notifyUserJobCompletePush(store, userId, {
      title: syncedToGoogleSlides && updatedInPlace ? "Slides Updated" : "Slide Deck Ready",
      body: `${finalDeckTitle} · ${totalSlides} slides ready to present or export as PowerPoint.`,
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
    if (ephemeralAssetIdsToClean.length > 0) {
      await Promise.all(
        ephemeralAssetIdsToClean.map(aid => store.deleteWhitePaperAssetBlob(userId, current.id, aid).catch(() => {})),
      );
    }
  }
}

export async function syncSlidesVariantToGoogleSlides(opts: {
  store: DataStore;
  userId: string;
  reportId: string;
  variantId?: string;
  googleAccessToken: string;
  publicBaseUrl: string;
}): Promise<{ report: WhitePaperReport; slidesUrl: string; slidesId: string }> {
  const { store, userId, reportId, variantId, googleAccessToken } = opts;
  if (!googleAccessToken || googleAccessToken === "sandbox") {
    throw new Error("Connect your Google account in Settings to sync to Google Slides.");
  }
  const report = await store.getWhitePaperReport(userId, reportId);
  if (!report) throw new Error("Research report not found");
  const variant = resolveSlidesVariant(report, variantId);
  if (!variant) throw new Error("Slide deck variant not found");
  if (variant.syncedToGoogleSlides && variant.slidesUrl) {
    return { report, slidesUrl: variant.slidesUrl, slidesId: variant.slidesId };
  }
  const sbAssetId = variant.storyboardAssetId || SLIDES_STORYBOARD_BLOB_ID;
  const sbBlob = await store.getWhitePaperAssetBlob(userId, reportId, sbAssetId);
  if (!sbBlob || !sbBlob.data.byteLength) {
    throw new Error("Slide storyboard not found for syncing. Please regenerate the deck.");
  }
  const parsed = JSON.parse(sbBlob.data.toString("utf8"));
  const storyboard: DeckStoryboard = parsed?.storyboard || parsed;
  if (!storyboard || !Array.isArray(storyboard.slides) || storyboard.slides.length === 0) {
    throw new Error("Invalid slide storyboard.");
  }
  const prefs = await store.getPreferences(userId).catch(() => null);
  const brandKit = prefs?.brandKit?.enabled ? sanitizeBrandKit(prefs.brandKit) : undefined;
  const style = normalizeReportStyle(parsed?.style || variant.style || report.style);
  const theme = getSlideTheme(style, brandKit, variant.visualThemeId);
  const dateCtx = getCurrentDateContext();

  const created = await gslidesCreatePresentation(googleAccessToken, variant.title || storyboard.deckTitle);
  const { structureRequests } = buildSlidesApiRequests({
    storyboard,
    theme,
    imagesBySlideId: new Map(),
    sources: report.sources || [],
    dateLabel: dateCtx.fullDate,
    initialSlideIdToDelete: created.initialSlideId,
    brandName: brandKit?.brandName,
  });
  await sendSlidesBatches(googleAccessToken, created.presentationId, structureRequests, 90_000);

  try {
    const notesMap = await gslidesGetSlideNotesIds(googleAccessToken, created.presentationId);
    const noteReqs: Array<Record<string, unknown>> = [];
    for (const slide of storyboard.slides) {
      const notesObjId = notesMap.get(slide.id);
      const cleanNotes = sanitizeSlideText(slide.speakerNotes);
      if (notesObjId && cleanNotes) {
        noteReqs.push({ insertText: { objectId: notesObjId, insertionIndex: 0, text: cleanNotes } });
      }
    }
    if (noteReqs.length > 0) {
      await sendSlidesBatches(googleAccessToken, created.presentationId, noteReqs, 45_000);
    }
  } catch {}

  let folderUrl = variant.folderUrl || report.googleSlidesFolderUrl;
  try {
    const folder = await gdriveEnsureFolder(googleAccessToken, "Meeker Presentations");
    folderUrl = folder.webViewLink;
    await gdriveMoveFileToFolder(googleAccessToken, created.presentationId, folder.id);
  } catch {}

  const saved = (await store.updateWhitePaperReport(userId, report.id, latest => {
    const updatedVariants = (latest.slidesVariants || []).map(v =>
      v.id === variant.id
        ? {
            ...v,
            slidesId: created.presentationId,
            slidesUrl: created.webViewLink,
            ...(folderUrl ? { folderUrl } : {}),
            syncedToGoogleSlides: true,
          }
        : v,
    );
    return {
      ...latest,
      googleSlidesId: created.presentationId,
      googleSlidesUrl: created.webViewLink,
      googleSlidesFolderUrl: folderUrl,
      slidesVariants: updatedVariants,
      updatedAt: new Date().toISOString(),
    };
  })) || await store.upsertWhitePaperReport({
    ...report,
    googleSlidesId: created.presentationId,
    googleSlidesUrl: created.webViewLink,
    googleSlidesFolderUrl: folderUrl,
    slidesVariants: (report.slidesVariants || []).map(v =>
      v.id === variant.id
        ? {
            ...v,
            slidesId: created.presentationId,
            slidesUrl: created.webViewLink,
            ...(folderUrl ? { folderUrl } : {}),
            syncedToGoogleSlides: true,
          }
        : v,
    ),
    updatedAt: new Date().toISOString(),
  });
  emitUserSyncEvent(userId, { type: "report_update", report: saved });
  if (saved.actionItemId) {
    const linked = await store.updateActionItem(userId, saved.actionItemId, {
      googleSlidesUrl: created.webViewLink,
    }).catch(() => null);
    if (linked) emitUserSyncEvent(userId, { type: "action_upsert", item: linked });
  }
  return { report: saved, slidesUrl: created.webViewLink, slidesId: created.presentationId };
}

export { injectSlidesCspNonce };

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
    let parsed: any = null;
    const critiqueModels = Array.from(new Set([WHITEPAPER_CARBON_MODEL, WHITEPAPER_AUTHOR_MODEL, WHITEPAPER_FAST_MODEL]));
    let lastCritiqueErr: unknown;
    for (const model of critiqueModels) {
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
        parsed = JSON.parse(cleanJsonString(res.text || "{}"));
        break;
      } catch (critErr: any) {
        lastCritiqueErr = critErr;
        console.warn(`[slides-studio] Narrative critique (${model}) failed:`, String(critErr?.message || critErr).slice(0, 160));
      }
    }
    if (!parsed) throw lastCritiqueErr || new Error("Narrative critique failed across candidate models");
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
  for (const st of ["editorial", "consulting", "academic", "technical", "minimalist", "tufte"] as ReportStyle[]) {
    const t = getSlideTheme(st);
    assert.ok(t.displayFont.length > 0 && t.canvasBgHex.startsWith("#") && t.darkBgHex.startsWith("#"));
    assert.ok(t.cardShadow.red >= 0 && t.cardShadow.red <= 1);
  }
  assert.equal(normalizeSlideDeckMode("board"), "executive");
  assert.equal(normalizeSlideDeckMode("keynote"), "keynote");
  assert.equal(normalizeSlideDeckMode("tech"), "technical");
  assert.equal(normalizeSlideDeckMode(undefined), "strategy");

  const raster = { fileName: "figure.png", mimeType: "image/png" };
  for (const kind of ["diagram", "infographic", "chart"] as const) {
    assert.equal(canAutoReuseOnSlide({ kind, ...raster }), false);
  }
  assert.ok(canAutoReuseOnSlide({ kind: "chart", fileName: "chart.svg", mimeType: "image/svg+xml" }));
  assert.ok(canAutoReuseOnSlide({ kind: "photo", ...raster }));

  const phase = (horizon: string) => ({ phase: "Phase 1", title: "A", horizon, actions: [] });
  const calendar = roadmapScale(["Months 1–3", "Months 4–6", "Months 7–12"].map(phase));
  assert.deepEqual(calendar?.map(r => [r.offset, r.span]), [[0, 0.25], [0.25, 0.25], [0.5, 0.5]]);
  for (const ranges of [["Start", "Launch"], ["Days 1–2", "Weeks 3–4"], ["Months 1–6", "Months 4–8"]]) {
    assert.equal(roadmapScale(ranges.map(phase)), undefined);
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
          xAxisLabel: "OUTPUT VERIFICATION AMBIGUITY",
          xLowLabel: "Deterministic & cheap",
          xHighLabel: "Ambiguous & contested",
          yAxisLabel: "COMMERCIAL & REGULATORY LIABILITY",
          yLowLabel: "Low liability",
          yHighLabel: "High liability",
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
  // Regression: 2x2 matrix axis labels must NEVER be sliced mid-word ("chea", "conteste", "LIABILIT")
  const matSlide = storyboard.slides.find(s => s.layout === "two_by_two_matrix");
  assert.equal(matSlide?.matrix?.xLowLabel, "Deterministic & cheap");
  assert.equal(matSlide?.matrix?.xHighLabel, "Ambiguous & contested");
  assert.equal(matSlide?.matrix?.yAxisLabel, "COMMERCIAL & REGULATORY LIABILITY");
  assert.equal(clampAtWordBoundary("Deterministic & cheap", 20), "Deterministic");
  assert.equal(clampAtWordBoundary("COMMERCIAL & REGULATORY LIABILITY", 32), "COMMERCIAL & REGULATORY");
  assert.equal(storyboard.slides[5].visual?.source, "render_chart");
  assert.equal(storyboard.slides[5].visual?.chartSpec?.kind, "waterfall");
  const benchmarkChart = (value: unknown) => normalizeDeckStoryboard({
    slides: [{ layout: "split_visual_left", title: "Verification rates by team", visual: {
      source: "render_chart", chartSpec: {
        kind: "horizontalBar", unit: "%", benchmark: { label: "Overall", value },
        points: [{ label: "Team A", value: 81 }, { label: "Team B", value: 94 }],
      },
    } }],
  }, sampleReport, "editorial").slides.find(s => s.visual?.chartSpec)?.visual?.chartSpec;
  assert.equal(benchmarkChart(94.2)?.benchmark?.value, 94.2);
  assert.equal(benchmarkChart(72.6)?.benchmark, undefined);
  assert.equal(benchmarkChart(null)?.benchmark, undefined);

  // Crispy / Tufte slopegraph, dotPlot preservation, donut auto-promotion & single-highlight enforcement
  {
    const tufteThemeDef = resolveVisualTheme("tufte_evidence", "tufte");
    const crispyDeck = normalizeDeckStoryboard(
      {
        slides: [
          {
            layout: "split_visual_right",
            title: "AI Infrastructure Capex Tripled to $300B While Hiring Stalled",
            bullets: [{ lead: "Capex Surge", body: "Hyperscaler capex rose from $98B to $302B." }],
            visual: {
              source: "render_chart",
              chartSpec: {
                kind: "slopegraph",
                title: "AI Infrastructure Capex Tripled to $300B While Hiring Stalled",
                unit: "$B",
                slopeColumns: ["2023", "2026"],
                slopeItems: [
                  { label: "AI Capex", startValue: 98, endValue: 302, highlight: true },
                  { label: "Cloud Core", startValue: 74, endValue: 112, highlight: true },
                  { label: "Broken", startValue: Number.NaN, endValue: 10 },
                ],
              },
            },
          },
          {
            layout: "split_visual_left",
            title: "Custom ASICs Cut Median Inference Cost 68%",
            bullets: [{ lead: "Efficiency", body: "ASIC clusters average $1.4/M tokens." }],
            visual: {
              source: "render_chart",
              chartSpec: {
                kind: "dotPlot",
                title: "Custom ASICs Cut Median Inference Cost 68%",
                unit: "$",
                points: [
                  { label: "Custom ASIC", value: 1.4, highlight: true },
                  { label: "H200 Cluster", value: 4.3 },
                ],
              },
            },
          },
          {
            layout: "split_visual_right",
            title: "Enterprise Compute Share Shifted Toward Inference",
            bullets: [{ lead: "Share", body: "Inference accounts for 65% of cluster hours." }],
            visual: {
              source: "render_chart",
              chartSpec: {
                kind: "donut",
                title: "Enterprise Compute Share Shifted Toward Inference",
                unit: "%",
                points: [
                  { label: "Training", value: 0.35 },
                  { label: "Inference", value: 0.65, highlight: true },
                ],
              },
            },
          },
        ],
      },
      sampleReport,
      "tufte",
      "strategy",
      undefined,
      undefined,
      tufteThemeDef,
    );
    const chartSpecs = crispyDeck.slides.map(s => s.visual?.chartSpec).filter(Boolean);
    const slopeSpec = chartSpecs.find(c => c!.kind === "slopegraph");
    assert.ok(slopeSpec, "Crispy deck must preserve slopegraph chartSpec");
    assert.deepEqual(slopeSpec!.slopeColumns, ["2023", "2026"]);
    assert.equal(slopeSpec!.slopeItems?.length, 2, "Must filter invalid NaN slopeItems");
    assert.equal(slopeSpec!.slopeItems?.filter(i => i.highlight).length, 1, "Crispy must enforce at most 1 focal highlight");

    const dotSpecs = chartSpecs.filter(c => c!.kind === "dotPlot");
    assert.equal(dotSpecs.length, 2, "Crispy deck must preserve dotPlot AND promote donut -> dotPlot");
    assert.equal(chartSpecs.some(c => c!.kind === "donut"), false, "Crispy deck must never emit a donut chart");
    const promotedDonut = dotSpecs.find(c => c!.title.includes("Compute Share"));
    assert.ok(promotedDonut && promotedDonut.points?.[0].value === 65, "Promoted donut must normalize fractional % and sort descending");
  }
  const fourMetrics = storyboard.slides[1];
  assert.ok(!canIllustrateSummary(fourMetrics));
  const feature = normalizeDeckStoryboard({
    slides: [{ ...fourMetrics, metrics: fourMetrics.metrics?.slice(0, 3) }],
  }, sampleReport, "editorial").slides[1];
  assert.ok(canIllustrateSummary(feature));
  assert.equal(feature.visual?.source, "generate_nano_banana");

  const images = new Map<string, MaterializedSlideImage>();
  for (const s of storyboard.slides) {
    if (s.visual) {
      images.set(s.id, {
        slideId: s.id,
        assetId: `slide-vis-${s.id}`,
        fileName: `${s.id}.png`,
        mimeType: "image/png",
        width: s.layout === "cover" || s.layout === "section_divider" || canIllustrateSummary(s) ? 1200 : 1600,
        height: s.layout === "cover" || s.layout === "section_divider" || canIllustrateSummary(s) ? 1600 : 1200,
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

  // Run these against the API operations. Edited legacy decks may still have tags in their JSON.
  const assertOpenLayouts = (result: BuiltSlideRequests, specs: SlideSpec[]) => {
    const layouts = new Map(specs.map(slide => [slide.id, slide.layout]));
    for (const op of result.structureRequests) {
      const shape = op.createShape as { shapeType: string; elementProperties: { pageObjectId: string } } | undefined;
      if (shape && shape.shapeType !== "TEXT_BOX") {
        assert.equal(shape.shapeType, "RECTANGLE");
        const layout = layouts.get(shape.elementProperties.pageObjectId);
        const { size, transform } = shape.elementProperties as any;
        if (layout === "two_column_contrast") {
          assert.equal(transform.translateY, 84);
          assert.ok([308, SLIDE_HEIGHT_PT].includes(transform.translateY + size.height.magnitude));
          assert.equal(transform.translateX + size.width.magnitude, SLIDE_WIDTH_PT);
        } else if (layout === "recommendations_roadmap") {
          assert.equal(size.height.magnitude, 23);
          assert.ok(size.width.magnitude > 0 && size.width.magnitude <= 122);
        } else assert.equal(layout, "two_by_two_matrix");
      }
      if (op.insertText) {
        const text = (op.insertText as { text: string }).text;
        assert.ok(!/^(?:VS|EXECUTIVE THESIS|CORE THESIS|WHY IT MATTERS|BEFORE|AFTER|SHIFT|SUMMARY|MEEKER RESEARCH)$/i.test(text));
        assert.ok(!text.includes("▸"));
      }
    }
  };
  // Check text presence, placement and grouping as well as absence of decoration.
  const paired = {
    id: "shared_criteria", layout: "two_column_contrast" as const, title: "How rankings changed",
    eyebrow: "METHODOLOGY SHIFT", speakerNotes: "",
    contrast: {
      leftTitle: "Earlier rankings", rightTitle: "New rankings",
      leftPoints: [{ lead: "Location", body: "Warm weather" }, { lead: "Savings", body: "Housing cost" }],
      rightPoints: [{ lead: "Location", body: "Access to care" }, { lead: "Savings", body: "Long-term costs" }],
    },
  };
  const shared = buildSlidesApiRequests({
    storyboard: { ...storyboard, slides: [paired] },
    theme: getSlideTheme("editorial"), sources: [], imagesBySlideId: new Map(), dateLabel: "",
  });
  const positions = new Map<string, { translateX: number; translateY: number }>();
  const printed = new Map<string, { translateX: number; translateY: number }>();
  for (const request of shared.structureRequests) {
    if (request.createShape) {
      const shape = request.createShape as any;
      positions.set(shape.objectId, shape.elementProperties.transform);
    }
    if (request.insertText) {
      const { objectId, text } = request.insertText as any;
      assert.ok(!printed.has(text), "Show a shared criterion once");
      printed.set(text, positions.get(objectId)!);
    }
  }
  assert.ok(!printed.has(paired.eyebrow));
  for (const [i, left] of paired.contrast.leftPoints.entries()) {
    const label = printed.get(left.lead)!;
    const first = printed.get(left.body)!;
    const second = printed.get(paired.contrast.rightPoints[i].body)!;
    assert.equal(label.translateY, first.translateY);
    assert.equal(first.translateY, second.translateY);
    assert.ok(label.translateX < first.translateX && first.translateX < second.translateX);
    assert.equal(first.translateX, printed.get(paired.contrast.leftTitle)!.translateX);
    assert.equal(second.translateX, printed.get(paired.contrast.rightTitle)!.translateX);
  }
  assertOpenLayouts(shared, [paired]);
  assertOpenLayouts(built, storyboard.slides);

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

  // Empty web citations are expected for user-supplied material.
  const imported = { markdown: "Short field note", sources: [], query: "Kelp", title: "Kelp", engine: "source-ingestion" };
  assert.equal(shouldRunStage0Grounding(imported, "Kelp"), false);
  assert.equal(shouldRunStage0Grounding({ ...imported, originKind: "user_sources" }, "Kelp"), false);
  assert.equal(shouldRunStage0Grounding({ ...imported, originKind: "hybrid" }, "Kelp"), true);
  assert.equal(
    shouldRunStage0Grounding({ markdown: "Create a 25-slide deck on global warming for college freshmen covering causes, outcomes, impacts, and mitigations with detailed speaker notes.", sources: [], query: "Global warming", title: "Global warming" }, "Global warming"),
    true,
    "Zero sources on a web project should trigger Stage 0 grounding",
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
  assertOpenLayouts(builtEdu, board25.slides);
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
  assertOpenLayouts(builtDark, storyboard.slides);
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

  // Use the live Slides palette rather than replacing color strings in finished SVG.
  const eclipseDef = getVisualThemeById("eclipse_dark")!;
  const darkChartSvg = renderPublicationChartSVG(
    {
      kind: "bar", title: "Latency benchmark", unit: "ms",
      points: [{ label: "Baseline", value: 420 }, { label: "Optimized", value: 140, highlight: true }],
    },
    "technical",
    { canvasBgHex: eclipseTheme.canvasBgHex, slide: slideChartOptions(eclipseTheme, "Latency drops", false) },
  );
  assert.ok(darkChartSvg.toLowerCase().includes(rgbToHex(eclipseTheme.ink).toLowerCase()), "Dark chart ink must match the slide");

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
    shouldUseTransparentSlideCutout({ layout: "split_visual_right", preferredModel: WHITEPAPER_DIAGRAM_MODEL, isDiagram: true }),
    false,
  );
  assert.equal(
    shouldUseTransparentSlideCutout({ layout: "split_visual_right", preferredModel: "gemini-nano-banana-2.1" }),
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

  // Verify PaperViz routing policy for Slides: full Stylist+Critic on diagrams/showcase, fast zero-text Critic on covers & cutouts
  const diagramSlideRoute = resolveSlidePaperVizRouting({
    layout: "full_visual_showcase",
    isDiagramDirective: true,
    useTransparentCutout: false,
    featureScene: false,
    isDarkCanvas: false,
    targetBgHex: "#FFFFFF",
  });
  assert.equal(diagramSlideRoute.mode, "diagram");
  assert.equal(diagramSlideRoute.runStylist, true, "Diagram/showcase slides must run decoupled PaperViz Stylist pass");
  assert.equal(diagramSlideRoute.maxCriticRounds, 2);

  const darkCoverRoute = resolveSlidePaperVizRouting({
    layout: "cover",
    isDiagramDirective: false,
    useTransparentCutout: false,
    featureScene: false,
    isDarkCanvas: true,
    targetBgHex: "#0B2545",
  });
  assert.equal(darkCoverRoute.mode, "cover");
  assert.equal(darkCoverRoute.runStylist, false, "Editorial covers skip Stylist for low latency while keeping Vision Critic guard");
  assert.ok(darkCoverRoute.surfaceRule.includes("#0B2545") && darkCoverRoute.surfaceRule.includes("ZERO text"));

  const cutoutRoute = resolveSlidePaperVizRouting({
    layout: "split_visual_right",
    isDiagramDirective: false,
    useTransparentCutout: true,
    featureScene: false,
    isDarkCanvas: false,
    targetBgHex: "#FFFFFF",
  });
  assert.equal(cutoutRoute.mode, "cover");
  assert.ok(cutoutRoute.surfaceRule.includes("transparent RGBA"));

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
