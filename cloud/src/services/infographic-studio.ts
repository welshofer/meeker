// Grounded Infographic Studio — transforms any White Paper, Research Brief, or standalone
// voice/text query into a publication-grade visual infographic in Portrait (3:4 poster / mobile)
// or Landscape (16:9 executive 1-pager / keynote banner), powered by:
//   - Google-Search-grounded research synthesis (when starting standalone without existing research)
//   - Structured Infographic Plan architect (Gemini 3.1 Pro -> Gemini 3.8 Flash fallback)
//   - High-resolution visual rendering via Nano Banana 3 (gemini-nano-banana-3 -> gemini-nano-banana-2.1)
//   - Blob storage outside Firestore (image + JSON plan for iterative refinements)
//   - Optional non-fatal filing into "Meeker Infographics" in Google Drive.
import assert from "node:assert/strict";
import crypto from "node:crypto";
import { fileURLToPath } from "node:url";
import { ThinkingLevel, type GoogleGenAI } from "@google/genai";
import { askAgent, groundedSearcher } from "../agents/agents";
import type {
  ActionItemRecord,
  BrandKit,
  GroundingSource,
  InfographicFormat,
  InfographicOrientation,
  InfographicRenderMode,
  InfographicVariant,
  ReportStyle,
  VisualQaSummary,
  WhitePaperInfographicStatus,
  WhitePaperMetric,
  WhitePaperReport,
} from "../types";
import { buildResearchPrompt, cleanJsonString, safeSeg, splitTiers, usesOnlyProjectSources } from "../utils/server-utils";
import { registerStudioJob, STUDIO_RENDER_SEMAPHORE } from "../utils/resilience";
import { createEvent, createEventActions, emitAdkEvent } from "./adk-events";
import {
  BRAND_FONT_PRESETS,
  mixWithWhiteHex,
  pickContrastingInkHex,
  sanitizeBrandKit,
} from "./brand-kit";
import {
  emitDecisionTelemetry,
  gradeResearchSourcesWithDecisions,
  isDecisionsApiEnabled,
} from "./decisions";
import type { DataStore } from "./firebase";
import { notifyUserJobCompletePush } from "./push-notifications";
import { normalizeReportStyle } from "./report-html";
import { emitUserSyncEvent, subscribeToUserSyncEvents } from "./sync-events";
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
  WHITEPAPER_IMAGE_MODEL,
  createGenAIClient,
  extractUniqueGroundingSources,
  generateImageWithGoogleModel,
  getCurrentDateContext,
  resolveGroundingSources,
  slugifyTitle,
} from "./whitepaper";
import { hydrateFallbackWhitePaperReport, rasterizeSvgToPng, type FallbackWhitePaperSeed } from "./whitepaper-extras";
import { cleanRgbaPngBuffer } from "./parallax-studio";
import {
  composeCarouselCardSvgs,
  composeHybridVectorInfographicSvg,
  renderPublicInfographicHtml,
} from "./infographic-vector";
import {
  buildVisualQaSummaryFromPipeline,
  runPaperVizPipeline,
} from "./paperviz-engine";
import { gdriveEnsureFolder, gdriveUploadBinaryFile } from "./workspace-tools";

export const INFOGRAPHIC_ASSET_ID = "infographic-main";
export const INFOGRAPHIC_PLAN_ASSET_ID = "infographic-plan";
export const MAX_INFOGRAPHIC_VARIANTS = 12;
export const MAX_CAROUSEL_RASTER_CONCURRENCY = 2;

export interface InfographicSection {
  heading: string;
  stat?: string;
  statLabel?: string;
  bullets: string[];
  visualCue: string;
}

export interface InfographicPlan {
  title: string;
  subtitle: string;
  orientation: InfographicOrientation;
  visualTheme: string;
  visualThemeId?: string;
  sections: InfographicSection[];
  footerSourceLine: string;
  imagePrompt: string;
}

interface ActiveInfographicJob {
  promise: Promise<void>;
  signature: string;
  runId: string;
}

const activeInfographicJobs = new Map<string, ActiveInfographicJob>();

// ---- 1. Normalization & Deterministic ID Helpers ---------------------------

export function normalizeInfographicOrientation(raw?: string | null): InfographicOrientation {
  const clean = String(raw || "").trim().toLowerCase();
  if (
    clean === "landscape"
    || clean === "wide"
    || clean === "widescreen"
    || clean === "horizontal"
    || clean === "16:9"
    || clean === "16x9"
  ) {
    return "landscape";
  }
  return "portrait";
}

export function normalizeInfographicFormat(raw?: string | null, fallbackOrientation?: InfographicOrientation): InfographicFormat {
  const clean = String(raw || "").trim().toLowerCase();
  if (clean === "carousel" || clean === "cards" || clean === "social") return "carousel";
  if (clean === "print_sheet" || clean === "print" || clean === "letter" || clean === "handout") return "print_sheet";
  if (clean === "landscape" || clean === "wide" || clean === "16:9") return "landscape";
  if (clean === "portrait" || clean === "poster" || clean === "3:4") return "portrait";
  return fallbackOrientation === "landscape" ? "landscape" : "portrait";
}

export function normalizeInfographicRenderMode(raw?: string | null, format?: InfographicFormat): InfographicRenderMode {
  const clean = String(raw || "").trim().toLowerCase();
  if (clean === "hybrid_vector" || clean === "vector" || clean === "hybrid") return "hybrid_vector";
  if (clean === "illustrated" || clean === "raster" || clean === "4k") {
    // Carousels and print sheets always compose deterministically in hybrid vector mode
    return format === "carousel" || format === "print_sheet" ? "hybrid_vector" : "illustrated";
  }
  if (format === "carousel" || format === "print_sheet") return "hybrid_vector";
  return "illustrated";
}

export function resolveInfographicVariant(
  report: WhitePaperReport,
  requestedVariantId?: string,
): InfographicVariant | null {
  const variants = ensureLegacyVariantSeeded(report);
  const clean = String(requestedVariantId || "").trim();
  if (clean && variants.length > 0) {
    const hit = variants.find(v => v.id === clean || v.assetId === clean);
    if (hit) return hit;
  }
  return variants.length > 0 ? variants[variants.length - 1] : null;
}

export function briefInfographicReportIdForItem(actionItemId: string): string {
  return `wp_info_${safeSeg(actionItemId, "item")}`.slice(0, 64);
}

export interface InfographicPalette {
  styleName: string;
  visualThemeId: string;
  isDark: boolean;
  primaryHex: string;
  secondaryHex: string;
  accentHex: string;
  canvasHex: string;
  cardBgHex: string;
  darkBgHex: string;
  inkHex: string;
  mutedInkHex: string;
  headerInkHex: string;
  displayFont: string;
  bodyFont: string;
  aestheticNotes: string;
  brandName?: string;
}

function paletteFromVisualTheme(theme: VisualThemeDefinition): InfographicPalette {
  const headerInkHex = pickContrastingInkHex(
    theme.darkBgHex,
    theme.isDark ? theme.inkHex : "#FFFFFF",
    "#0F172A",
  );
  return {
    styleName: theme.name,
    visualThemeId: theme.id,
    isDark: theme.isDark,
    primaryHex: theme.darkBgHex,
    secondaryHex: theme.secondaryHex,
    accentHex: theme.accentHex,
    canvasHex: theme.canvasBgHex,
    cardBgHex: theme.surfaceBgHex,
    darkBgHex: theme.darkBgHex,
    inkHex: theme.inkHex,
    mutedInkHex: theme.mutedInkHex,
    headerInkHex,
    displayFont: theme.displayFont,
    bodyFont: theme.bodyFont,
    aestheticNotes: theme.infographicDirection,
  };
}

export function resolveInfographicPalette(
  style: ReportStyle,
  brandKit?: BrandKit,
  visualThemeId?: string,
): InfographicPalette {
  const explicitTheme = getVisualThemeById(visualThemeId);
  if (explicitTheme) {
    return paletteFromVisualTheme(explicitTheme);
  }

  const cleanKit = sanitizeBrandKit(brandKit);
  if (cleanKit?.enabled) {
    const primaryHex = cleanKit.primaryHex;
    const secondaryHex = cleanKit.secondaryHex;
    const canvasHex = cleanKit.canvasHex || "#FFFFFF";
    const cardBgHex = mixWithWhiteHex(primaryHex, 0.08);
    const headerInkHex = pickContrastingInkHex(primaryHex);
    const inkHex = pickContrastingInkHex(canvasHex);
    const isDark = inkHex === "#FFFFFF";
    const fontPair = BRAND_FONT_PRESETS[cleanKit.fontPreset || "editorial"] || BRAND_FONT_PRESETS.editorial;
    return {
      styleName: `${cleanKit.brandName} Brand System`,
      visualThemeId: "brand_kit",
      isDark,
      primaryHex,
      secondaryHex,
      accentHex: secondaryHex,
      canvasHex,
      cardBgHex,
      darkBgHex: primaryHex,
      inkHex,
      mutedInkHex: isDark ? "#CBD5E1" : "#475569",
      headerInkHex,
      displayFont: fontPair.displayFont,
      bodyFont: fontPair.bodyFont,
      aestheticNotes: `Custom brand design language for ${cleanKit.brandName} with crisp Swiss grid discipline, generous margins, and flat vector data graphics.`,
      brandName: cleanKit.brandName,
    };
  }

  return paletteFromVisualTheme(resolveVisualTheme(undefined, style));
}

const LIGHT_CANVAS_PHRASE_RE =
  /\b(?:pure\s+|crisp\s+|bright\s+|warm\s+|off-)?(?:white|cream|ivory|light|paper|newsprint)\s+(?:background|canvas|backdrop|paper|stock|surface)\b/gi;

function enforceDarkCanvasText(raw: string, palette: InfographicPalette): string {
  if (!palette.isDark) return raw;
  return raw.replace(LIGHT_CANVAS_PHRASE_RE, `rich dark ${palette.canvasHex} canvas`);
}

const INTERNAL_TOOL_ONLY_RE = /\b(?:nano\s*banana(?:\s+pro|\s+\d+)?|google\s+genai|vertex\s*ai|imagen(?:\s*\d+)?|veo(?:\s*\d+)?|meeker\s+internal|adk\s+agent)\b/gi;
const FOOTER_INTERNAL_BRAND_RE = /\b(?:nano\s*banana(?:\s+pro|\s+\d+)?|gemini(?:\s+[\d.]+(?:\s*(?:pro|flash|ultra|live|image|preview))*)?|vertex\s*ai|google\s+genai|imagen(?:\s*\d+)?|veo(?:\s*\d+)?|meeker\s+internal|adk\s+agent)\b/gi;
const GENERATED_CREDIT_RE = /\b(?:generated|created|powered|rendered|made|produced)\s+(?:by|with|using)\s+[^.,;|]+/gi;

function stripInternalToolMentions(raw: string, strictFooter = false): string {
  return String(raw || "")
    .replace(GENERATED_CREDIT_RE, "")
    .replace(strictFooter ? FOOTER_INTERNAL_BRAND_RE : INTERNAL_TOOL_ONLY_RE, "")
    .replace(/\(\s*\)/g, "")
    .replace(/\s*[,;|·—–-]+\s*$/g, "")
    .replace(/^\s*[,;|·—–-]+\s*/g, "")
    .replace(/\s{2,}/g, " ")
    .trim();
}

function cleanPlainLine(raw: unknown, maxLen: number): string {
  const cleaned = String(raw || "")
    .replace(/```[\s\S]*?```/g, " ")
    .replace(/!\[[^\]]*\]\([^)]+\)/g, " ")
    .replace(/\[([^\]]+)\]\([^)]+\)/g, "$1")
    .replace(/\[\d+(?:\s*,\s*\d+)*\]/g, "")
    .replace(/\{\{\s*FIGURE\s*:[^}]*\}\}/gi, "")
    .replace(/[*_`~#>|]/g, "")
    .replace(/\s+/g, " ")
    .trim();
  if (cleaned.length <= maxLen) return cleaned;
  let cutIdx = maxLen;
  if (cleaned[maxLen] && !/\s/.test(cleaned[maxLen])) {
    const lastSpace = cleaned.lastIndexOf(" ", maxLen);
    if (lastSpace > 0) cutIdx = lastSpace;
  }
  const head = cleaned.slice(0, cutIdx).replace(/[\s,;:(\[/\-–—&]+$/, "").trim();
  return head || cleaned.slice(0, maxLen).trim();
}

function extractSourceDisplayNames(sources?: GroundingSource[]): string[] {
  const out: string[] = [];
  const seen = new Set<string>();
  for (const s of sources || []) {
    let label = "";
    try {
      const url = new URL(s.uri);
      const host = url.hostname.replace(/^www\./i, "");
      if (host && !host.includes("vertexaisearch.cloud.google.com")) {
        label = host;
      }
    } catch {
      // Fallback to title
    }
    if (!label && s.title) {
      label = cleanPlainLine(s.title, 32);
    }
    const safe = stripInternalToolMentions(label);
    if (!safe) continue;
    const key = safe.toLowerCase();
    if (seen.has(key)) continue;
    seen.add(key);
    out.push(safe);
    if (out.length >= 4) break;
  }
  return out;
}

export function sanitizeInfographicSourceLine(
  raw: string | undefined,
  sources?: GroundingSource[],
  brandKit?: BrandKit,
): string {
  const cleanKit = sanitizeBrandKit(brandKit);
  const cleaned = cleanPlainLine(stripInternalToolMentions(raw || "", true), 120);
  if (cleaned.length >= 8 && !/^sources?\s*:?\s*$/i.test(cleaned)) {
    return /^sources?\s*:/i.test(cleaned) ? cleaned : `Sources: ${cleaned}`;
  }
  const sourceNames = extractSourceDisplayNames(sources);
  if (sourceNames.length > 0) {
    return `Sources: ${sourceNames.join(" · ")}`.slice(0, 120);
  }
  if (cleanKit?.enabled && cleanKit.brandName) {
    return `Prepared by ${cleanKit.brandName} · Verified Research Synthesis`.slice(0, 120);
  }
  return "Sources: Verified Research & Primary Reports";
}

function extractFallbackSectionsFromReport(ctx: {
  title: string;
  abstract?: string;
  keyMetrics?: WhitePaperMetric[];
  markdown?: string;
}): InfographicSection[] {
  const sections: InfographicSection[] = [];
  const metrics = (ctx.keyMetrics || []).filter(m => m?.label && m?.value).slice(0, 4);

  // Pull ## headings & concise first facts from markdown
  const md = (ctx.markdown || "").replace(/\r\n/g, "\n");
  const headingBlocks: Array<{ heading: string; bullets: string[] }> = [];
  const parts = md.split(/^##\s+/m).slice(1);
  for (const part of parts) {
    const lines = part.split("\n");
    const heading = cleanPlainLine(lines[0] || "", 48).replace(/^\d+\.\s*/, "");
    if (!heading || /^references?$/i.test(heading) || /^sources?$/i.test(heading)) continue;
    const body = lines.slice(1).join("\n");
    const rawBullets = body
      .split(/\n/)
      .map(l => l.trim())
      .filter(l => /^[-*•]\s+/.test(l))
      .map(l => cleanPlainLine(l.replace(/^[-*•]\s+/, ""), 72))
      .filter(b => b.length >= 12)
      .slice(0, 2);

    let bullets = rawBullets;
    if (bullets.length === 0) {
      const prose = cleanPlainLine(body, 220);
      const sentences = prose
        .split(/(?<=[.!?])\s+/)
        .map(s => cleanPlainLine(s, 72))
        .filter(s => s.length >= 14)
        .slice(0, 2);
      bullets = sentences;
    }
    if (bullets.length > 0) {
      headingBlocks.push({ heading, bullets });
    }
    if (headingBlocks.length >= 6) break;
  }

  for (let i = 0; i < Math.max(headingBlocks.length, metrics.length); i++) {
    if (sections.length >= 5) break;
    const hb = headingBlocks[i];
    const m = metrics[i];
    if (hb) {
      sections.push({
        heading: hb.heading,
        ...(m ? { stat: cleanPlainLine(m.value, 24), statLabel: cleanPlainLine(m.label, 38) } : {}),
        bullets: hb.bullets,
        visualCue: i === 0
          ? "Bold hero KPI callout card with clean directional indicator icon"
          : i % 2 === 1
            ? "Minimal horizontal comparison bar graphic with crisp flat icon"
            : "Structured 2-step flow diagram with subtle hairline divider",
      });
    } else if (m) {
      sections.push({
        heading: cleanPlainLine(m.label, 48),
        stat: cleanPlainLine(m.value, 24),
        statLabel: cleanPlainLine(m.label, 38),
        bullets: [cleanPlainLine(m.note || `Verified benchmark for ${m.label}.`, 72)],
        visualCue: "Highlighted metric badge with minimalist vector icon",
      });
    }
  }

  // Ensure at least 4 structured blocks even for very short briefs
  const abstractSentences = cleanPlainLine(ctx.abstract || ctx.title, 360)
    .split(/(?<=[.!?])\s+/)
    .map(s => cleanPlainLine(s, 72))
    .filter(s => s.length >= 10);

  const fallbackTemplates: Array<{ heading: string; cue: string; defaultBullet: string }> = [
    { heading: "Core Thesis", cue: "Executive callout banner with focal emblem icon", defaultBullet: cleanPlainLine(ctx.title, 72) },
    { heading: "Key Drivers", cue: "Compact 3-node driver diagram with crisp arrows", defaultBullet: "Primary verified factors shaping current outcomes." },
    { heading: "Comparative Impact", cue: "Side-by-side flat vector comparison visual", defaultBullet: "Measured operational and economic trade-offs." },
    { heading: "Strategic Takeaway", cue: "Action-oriented summary card with bold accent bar", defaultBullet: "Priority next steps grounded in current evidence." },
  ];

  let idx = 0;
  while (sections.length < 4 && idx < fallbackTemplates.length) {
    const tpl = fallbackTemplates[idx];
    const sentence = abstractSentences[idx] || tpl.defaultBullet;
    sections.push({
      heading: tpl.heading,
      bullets: [sentence],
      visualCue: tpl.cue,
    });
    idx++;
  }

  return sections.slice(0, 6);
}

function defaultCompositionPrompt(
  title: string,
  orientation: InfographicOrientation,
  palette: InfographicPalette,
): string {
  if (palette.isDark) {
    if (orientation === "landscape") {
      return `Dark-canvas ${palette.styleName} 16:9 widescreen one-pager infographic titled "${title}". Edge-to-edge rich dark canvas in ${palette.canvasHex} with elevated dark cards in ${palette.cardBgHex}, deep masthead bar in ${palette.darkBgHex}, crisp high-contrast ${palette.inkHex} typography, luminous ${palette.accentHex} and ${palette.secondaryHex} data highlights, horizontal 3-column flow around a central clean vector diagram, and compact bottom takeaway & source footer.`;
    }
    return `Dark-canvas ${palette.styleName} 3:4 vertical poster infographic titled "${title}". Edge-to-edge rich dark canvas in ${palette.canvasHex} with elevated dark cards in ${palette.cardBgHex}, deep header banner in ${palette.darkBgHex}, oversized hero stat strip in luminous ${palette.accentHex} and ${palette.secondaryHex}, crisp high-contrast ${palette.inkHex} typography, alternating visual and structured callout bands, and clean bottom takeaway & source footer.`;
  }
  if (orientation === "landscape") {
    return `${palette.styleName} 16:9 widescreen one-pager infographic titled "${title}". Horizontal 3-zone panoramic structure: crisp top masthead bar in ${palette.primaryHex}, left-to-right 3-column flow of quantified data callouts on ${palette.cardBgHex} cards around a central clean vector diagram, and compact bottom takeaway & source footer on ${palette.canvasHex} canvas with ${palette.accentHex} and ${palette.secondaryHex} highlights.`;
  }
  return `${palette.styleName} 3:4 vertical poster infographic titled "${title}". Top-to-bottom visual hierarchy: bold header banner in ${palette.primaryHex}, oversized hero stat strip accented in ${palette.accentHex} and ${palette.secondaryHex}, alternating visual and structured callout bands on ${palette.cardBgHex} panels over ${palette.canvasHex} canvas, and clean bottom takeaway & source footer.`;
}

export function normalizeInfographicPlan(
  raw: unknown,
  ctx: {
    title: string;
    subtitle?: string;
    abstract?: string;
    keyMetrics?: WhitePaperMetric[];
    markdown?: string;
    sources?: GroundingSource[];
    orientation: InfographicOrientation;
    style: ReportStyle;
    brandKit?: BrandKit;
    visualThemeId?: string;
  },
): InfographicPlan {
  const orientation = normalizeInfographicOrientation(ctx.orientation);
  const style = normalizeReportStyle(ctx.style);
  const explicitTheme = getVisualThemeById(ctx.visualThemeId);
  const palette = resolveInfographicPalette(style, ctx.brandKit, explicitTheme?.id);
  const obj = raw && typeof raw === "object" ? (raw as Record<string, unknown>) : {};

  const title = cleanPlainLine(
    stripInternalToolMentions(typeof obj.title === "string" && obj.title.trim() ? obj.title : ctx.title),
    64,
  ) || cleanPlainLine(ctx.title, 64) || "Executive Research Visual";

  const fallbackSubtitle = ctx.subtitle?.trim()
    || (ctx.abstract || "").split(/(?<=[.!?])\s+/)[0]
    || `Key verified findings and data synthesis on ${title}`;
  const subtitle = cleanPlainLine(
    stripInternalToolMentions(typeof obj.subtitle === "string" && obj.subtitle.trim() ? obj.subtitle : fallbackSubtitle),
    120,
  ) || cleanPlainLine(fallbackSubtitle, 120);

  const defaultTheme = `${palette.styleName} (${palette.isDark ? "dark canvas" : "light canvas"}) — Canvas ${palette.canvasHex}, Surface ${palette.cardBgHex}, Accent ${palette.accentHex}, Secondary ${palette.secondaryHex}, Ink ${palette.inkHex}; ${palette.displayFont} display headline paired with ${palette.bodyFont} labels.`;
  const rawTheme = typeof obj.visualTheme === "string" && obj.visualTheme.trim() ? obj.visualTheme : defaultTheme;
  const visualTheme = cleanPlainLine(
    enforceDarkCanvasText(stripInternalToolMentions(rawTheme), palette),
    240,
  ) || defaultTheme;

  const parsedSections: InfographicSection[] = [];
  if (Array.isArray(obj.sections)) {
    for (const item of obj.sections.slice(0, 6)) {
      if (!item || typeof item !== "object") continue;
      const rec = item as Record<string, unknown>;
      const heading = cleanPlainLine(stripInternalToolMentions(String(rec.heading || "")), 48);
      if (!heading) continue;
      const stat = rec.stat ? cleanPlainLine(stripInternalToolMentions(String(rec.stat)), 28) : undefined;
      const statLabel = rec.statLabel ? cleanPlainLine(stripInternalToolMentions(String(rec.statLabel)), 44) : undefined;
      const bullets = Array.isArray(rec.bullets)
        ? rec.bullets
            .map(b => cleanPlainLine(stripInternalToolMentions(String(b || "")), 78))
            .filter(b => b.length >= 4)
            .slice(0, 3)
        : [];
      const visualCue = cleanPlainLine(
        enforceDarkCanvasText(
          stripInternalToolMentions(String(rec.visualCue || "Clean vector icon and structured data callout")),
          palette,
        ),
        110,
      ) || "Clean vector icon and structured data callout";
      parsedSections.push({
        heading,
        ...(stat ? { stat } : {}),
        ...(stat && statLabel ? { statLabel } : {}),
        bullets: bullets.length > 0 ? bullets : [statLabel || heading],
        visualCue,
      });
    }
  }

  const sections = parsedSections.length >= 4
    ? parsedSections.slice(0, 6)
    : (() => {
        const fallbacks = extractFallbackSectionsFromReport(ctx);
        const merged = [...parsedSections];
        for (const fb of fallbacks) {
          if (merged.length >= 4) break;
          if (!merged.some(s => s.heading.toLowerCase() === fb.heading.toLowerCase())) {
            merged.push(fb);
          }
        }
        return merged.slice(0, 6);
      })();

  const footerSourceLine = sanitizeInfographicSourceLine(
    typeof obj.footerSourceLine === "string" ? obj.footerSourceLine : undefined,
    ctx.sources,
    ctx.brandKit,
  );

  const rawPrompt = typeof obj.imagePrompt === "string"
    ? enforceDarkCanvasText(stripInternalToolMentions(obj.imagePrompt), palette)
    : "";
  const imagePrompt = cleanPlainLine(
    rawPrompt.length >= 40 ? rawPrompt : defaultCompositionPrompt(title, orientation, palette),
    1_100,
  );

  return {
    title,
    subtitle,
    orientation,
    visualTheme,
    ...(explicitTheme ? { visualThemeId: explicitTheme.id } : {}),
    sections,
    footerSourceLine,
    imagePrompt,
  };
}

// ---- 2. Deterministic Render Prompt Assembly (Unit-Testable) ---------------

export function buildInfographicRenderPrompt(
  plan: InfographicPlan,
  style: ReportStyle,
  brandKit?: BrandKit,
  visualThemeId?: string,
): string {
  const orientation = normalizeInfographicOrientation(plan.orientation);
  const resolvedStyle = normalizeReportStyle(style);
  const effectiveThemeId = visualThemeId ?? plan.visualThemeId;
  const palette = resolveInfographicPalette(resolvedStyle, brandKit, effectiveThemeId);
  const aspectLabel = orientation === "portrait" ? "3:4 vertical portrait" : "16:9 widescreen landscape";

  const layoutArchitecture = orientation === "portrait"
    ? (palette.isDark
        ? [
            "PORTRAIT POSTER LAYOUT (3:4 VERTICAL FLOW — TOP TO BOTTOM):",
            `1. HEADER BANNER: Clean full-width top masthead in ${palette.darkBgHex} with crisp ${palette.headerInkHex} headline and concise 1-sentence subtitle.`,
            `2. HERO STAT STRIP: High-impact horizontal strip right below the header highlighting 2–3 oversized verified figures in luminous ${palette.accentHex} and ${palette.secondaryHex}.`,
            `3. ALTERNATING VISUAL & CALLOUT BANDS: 3–4 cleanly separated elevated dark modules (${palette.cardBgHex}) over the ${palette.canvasHex} canvas combining crisp vector icons, mini-charts/diagrams, and high-contrast ${palette.inkHex} 1-line data callouts.`,
            `4. BOTTOM TAKEAWAY & SOURCE FOOTER: Grounded executive takeaway ribbon above a compact subtle ${palette.mutedInkHex} footer citing only the verified sources.`,
          ].join("\n")
        : [
            "PORTRAIT POSTER LAYOUT (3:4 VERTICAL FLOW — TOP TO BOTTOM):",
            `1. HEADER BANNER: Clean full-width top masthead in ${palette.primaryHex} with crisp ${palette.headerInkHex} headline and concise 1-sentence subtitle.`,
            `2. HERO STAT STRIP: High-impact horizontal strip right below the header highlighting 2–3 oversized verified figures in ${palette.accentHex} and ${palette.secondaryHex}.`,
            `3. ALTERNATING VISUAL & CALLOUT BANDS: 3–4 cleanly separated horizontal sections on ${palette.cardBgHex} cards over ${palette.canvasHex} combining editorial vector icons, mini-charts/diagrams, and crisp 1-line data callouts.`,
            "4. BOTTOM TAKEAWAY & SOURCE FOOTER: Grounded executive takeaway ribbon above a compact subtle footer citing only the verified sources.",
          ].join("\n"))
    : (palette.isDark
        ? [
            "LANDSCAPE EXECUTIVE ONE-PAGER LAYOUT (16:9 HORIZONTAL PANORAMA — 3 ZONES):",
            `1. TOP MASTHEAD: Sleek full-width horizontal title bar in ${palette.darkBgHex} with crisp ${palette.headerInkHex} headline, 1-sentence thesis, and top-right headline KPI badge in ${palette.accentHex}.`,
            `2. PANORAMIC 3-COLUMN BODY: Balanced left-to-right flow of elevated dark data cards (${palette.cardBgHex}) over the ${palette.canvasHex} canvas anchored around a central hero visual diagram or comparison chart.`,
            `3. BOTTOM ACTION STRIP & SOURCE FOOTER: Concise horizontal takeaway strip spanning the bottom edge in crisp ${palette.inkHex} with a subtle ${palette.mutedInkHex} single-line verified source attribution.`,
          ].join("\n")
        : [
            "LANDSCAPE EXECUTIVE ONE-PAGER LAYOUT (16:9 HORIZONTAL PANORAMA — 3 ZONES):",
            `1. TOP MASTHEAD: Sleek full-width horizontal title bar in ${palette.primaryHex} with crisp ${palette.headerInkHex} headline, 1-sentence thesis, and top-right headline KPI badge in ${palette.accentHex}.`,
            `2. PANORAMIC 3-COLUMN BODY: Balanced left-to-right flow of quantified data callout cards (${palette.cardBgHex}) over ${palette.canvasHex} anchored around a central hero visual diagram or comparison chart.`,
            "3. BOTTOM ACTION STRIP & SOURCE FOOTER: Concise horizontal takeaway strip spanning the bottom edge with a clean single-line verified source attribution.",
          ].join("\n"));

  const sectionLines = plan.sections.map((sec, idx) => {
    const statPart = sec.stat
      ? ` | HERO STAT: "${sec.stat}"${sec.statLabel ? ` (${sec.statLabel})` : ""}`
      : "";
    const bulletPart = sec.bullets.slice(0, 3).map(b => `• ${stripInternalToolMentions(b)}`).join("  ");
    const cue = enforceDarkCanvasText(stripInternalToolMentions(sec.visualCue), palette);
    return `Section ${idx + 1} — ${stripInternalToolMentions(sec.heading)}${statPart}\n  Copy: ${bulletPart}\n  Visual cue: ${cue}`;
  }).join("\n");

  const brandHeader = palette.brandName
    ? `BRAND IDENTITY: Styled for "${palette.brandName}" using exact brand colors Primary ${palette.primaryHex}, Secondary ${palette.secondaryHex}, Canvas ${palette.canvasHex}, Body Ink ${palette.inkHex}.`
    : `VISUAL THEME (${palette.styleName} — ${palette.isDark ? "DARK CANVAS" : "LIGHT CANVAS"}): Canvas ${palette.canvasHex}, Card Surface ${palette.cardBgHex}, Masthead/Dark ${palette.darkBgHex}, Primary Accent ${palette.accentHex}, Secondary ${palette.secondaryHex}, Body Ink ${palette.inkHex}, Muted Ink ${palette.mutedInkHex}, Header Text ${palette.headerInkHex}.`;

  const isTufte = palette.visualThemeId === "tufte_evidence" || style === "tufte";
  const canvasDirective = palette.isDark
    ? [
        `DARK-CANVAS RENDERING REQUIREMENT (${palette.styleName}):`,
        `- Fill the entire edge-to-edge poster canvas in rich dark ${palette.canvasHex}, with lifted dark cards/modules in ${palette.cardBgHex} and deep masthead band in ${palette.darkBgHex}.`,
        `- Render all headlines, hero metrics, and labels in crisp high-contrast light ink (${palette.inkHex} primary, ${palette.mutedInkHex} secondary) illuminated by ${palette.accentHex} and ${palette.secondaryHex} data highlights.`,
        `- Maintain deep dark atmospheric contrast across 100% of the frame with zero pale or paper-colored backdrop fills.`,
      ].join("\n")
    : isTufte
      ? [
          "ARCHIVAL BROADSHEET CANVAS (Edward Tufte / Charles Minard Homage):",
          `- Fill the entire edge-to-edge broadsheet in crisp pure white paper (${palette.canvasHex}) with fine charcoal ink (${palette.inkHex}), muted stone-gray annotations (${palette.mutedInkHex}), restrained vermilion-crimson (${palette.accentHex}) focal data highlights, and muted slate-blue (${palette.secondaryHex}) secondary comparisons.`,
          "- ZERO dark masthead banners, ZERO cream or beige background boxes, ZERO rounded cards, ZERO shaded panel boxes, ZERO decorative icons, ZERO figure numbers, ZERO legend boxes — place direct horizontal serif labels right beside every plotted line, curve, slopegraph endpoint, small multiple, and borderless booktabs table.",
        ].join("\n")
      : `CANVAS SURFACE (${palette.styleName}): Render edge-to-edge on ${palette.canvasHex} canvas with ${palette.cardBgHex} panels, ${palette.inkHex} body ink, ${palette.mutedInkHex} captions, and ${palette.accentHex} / ${palette.secondaryHex} accents.`;

  const safeTitle = stripInternalToolMentions(plan.title);
  const safeSubtitle = stripInternalToolMentions(plan.subtitle);
  const safeFooter = sanitizeInfographicSourceLine(plan.footerSourceLine, undefined, brandKit);
  const safeTheme = enforceDarkCanvasText(stripInternalToolMentions(plan.visualTheme), palette);
  const safeArtDirection = enforceDarkCanvasText(stripInternalToolMentions(plan.imagePrompt), palette);

  return [
    `Create a single, ultra-crisp, publication-grade ${aspectLabel} editorial infographic.`,
    "",
    brandHeader,
    canvasDirective,
    `TYPOGRAPHY & ART DIRECTION: ${palette.displayFont} display headers paired with ${palette.bodyFont} body labels. ${palette.aestheticNotes}`,
    `THEME BRIEF: ${safeTheme}`,
    "",
    layoutArchitecture,
    "",
    "EXACT CONTENT TO RENDER (USE ONLY THESE VERIFIED FACTS & NUMBERS — NEVER INVENT EXTRA STATS):",
    `HEADLINE: "${safeTitle}"`,
    `SUBTITLE: "${safeSubtitle}"`,
    sectionLines,
    `FOOTER: "${safeFooter}"`,
    "",
    `COMPOSITION NOTES: ${safeArtDirection}`,
    "",
    "STRICT LEGIBILITY & DESIGN CRAFT RULES:",
    `- Crystal-clear high-contrast typography (${palette.inkHex} on ${palette.canvasHex}/${palette.cardBgHex}) with strong visual hierarchy (oversized numbers, bold short section titles, ultra-concise 3–10 word labels).`,
    "- ZERO walls of tiny illegible paragraph text, ZERO overlapping labels, ZERO clipped edges, ZERO gibberish or misspelled words.",
    isTufte
      ? "- Classical Bembo/EB Garamond serif typography, direct inline labeling, high-density micro/macro visual layering (small multiples, slopegraphs, sparklines, range frames, borderless 3-rule booktabs tables), whisper-thin hairline dividers, and ZERO decorative icons, ZERO card boxes, and ZERO figure numbers."
      : "- Crisp editorial vector icons, subtle hairline dividers, clean alignment grid, and generous negative space and padding around every module.",
    "- Flat 2D editorial graphic poster filling the entire frame edge-to-edge (no 3D mockups, no tilted paper frames, no hands holding posters).",
    `- Strictly NO stock watermarks, NO AI generator logos, NO internal software credits, NO visual style or theme preset names (NEVER print "${palette.styleName}" or any style/theme label as visible text), and NO slide/page numbers (e.g., "01 / 06") anywhere in the artwork or footer.`,
  ].join("\n");
}

// ---- 3. Structured Planning with Gemini ------------------------------------

export async function planInfographic(
  ai: GoogleGenAI,
  opts: {
    report: Pick<
      WhitePaperReport,
      "title" | "subtitle" | "abstract" | "keyMetrics" | "markdown" | "sources" | "query"
    >;
    orientation: InfographicOrientation;
    style: ReportStyle;
    brandKit?: BrandKit;
    visualThemeId?: string;
    instructions?: string;
    existingPlan?: InfographicPlan;
  },
): Promise<InfographicPlan> {
  const orientation = normalizeInfographicOrientation(opts.orientation);
  const style = normalizeReportStyle(opts.style);
  const palette = resolveInfographicPalette(style, opts.brandKit, opts.visualThemeId);
  const dateCtx = getCurrentDateContext();
  const sourceHints = extractSourceDisplayNames(opts.report.sources);

  const kpiBlock = (opts.report.keyMetrics || [])
    .slice(0, 6)
    .map(m => `- ${m.label}: ${m.value}${m.note ? ` (${m.note})` : ""}`)
    .join("\n");

  const orientationSpec = orientation === "portrait"
    ? "Portrait (3:4 vertical editorial poster — Header Banner -> Hero Stat Strip -> 3–4 alternating visual/callout bands -> Bottom Takeaway & Source Footer)."
    : "Landscape (16:9 widescreen executive 1-pager — Top Masthead -> 3-column panoramic flow of quantified blocks + central hero diagram -> Bottom Action Strip & Source Footer).";

  const darkThemeDirective = palette.isDark
    ? `DARK CANVAS REQUIREMENT (${palette.styleName}): Render strictly on rich dark ${palette.canvasHex} canvas with elevated dark cards (${palette.cardBgHex}), masthead (${palette.darkBgHex}), crisp high-contrast ${palette.inkHex} typography, and luminous ${palette.accentHex} / ${palette.secondaryHex} highlights. Never request a pale, cream, or light-paper backdrop in visualTheme or imagePrompt.`
    : (palette.visualThemeId === "tufte_evidence" || style === "tufte")
      ? `TUFTE BROADSHEET REQUIREMENT: Compose an Edward Tufte / Charles Minard archival broadsheet on pure white paper (${palette.canvasHex}) with classical serif typography, direct inline labels, small multiples, slopegraphs, inline sparklines, and borderless booktabs tables. Strictly omit dark masthead banners, cream/tinted background blocks, boxed KPI cards, decorative vector icons, legend boxes, and figure numbers.`
      : "";

  const refinementSection = opts.existingPlan
    ? [
        "",
        "EXISTING INFOGRAPHIC PLAN TO REFINE:",
        JSON.stringify(opts.existingPlan, null, 2).slice(0, 8_000),
        "",
        `USER REFINEMENT INSTRUCTIONS (APPLY EVERY REQUESTED CHANGE ACCURATELY):`,
        `"${opts.instructions || `Re-compose cleanly in ${orientation} orientation.`}"`,
        "- Preserve all verified statistics and accurate content the user did NOT ask to remove.",
        `- Ensure the updated plan strictly targets "${orientation}" (${orientation === "portrait" ? "3:4" : "16:9"}) layout hierarchy.`,
        `- Update visualTheme and imagePrompt so they faithfully follow the active theme "${palette.styleName}" (${palette.isDark ? `DARK CANVAS ${palette.canvasHex}` : `LIGHT CANVAS ${palette.canvasHex}`}).`,
      ].join("\n")
    : opts.instructions
      ? `\nUSER FOCUS / DIRECTION:\n"${opts.instructions}"\n`
      : "";

  const prompt = [
    `You are an elite Information Designer at The Economist & McKinsey creating a structured JSON Infographic Plan (${dateCtx.fullDate}).`,
    "",
    `TARGET ORIENTATION: ${orientationSpec}`,
    `VISUAL STYLE: ${palette.styleName} (Theme ID: ${palette.visualThemeId}, Mode: ${palette.isDark ? "DARK CANVAS" : "LIGHT CANVAS"}; Canvas ${palette.canvasHex}, Surface ${palette.cardBgHex}, Masthead ${palette.darkBgHex}, Accent ${palette.accentHex}, Secondary ${palette.secondaryHex}, Ink ${palette.inkHex}; Fonts: ${palette.displayFont} + ${palette.bodyFont}).`,
    `ART DIRECTION: ${palette.aestheticNotes}`,
    darkThemeDirective,
    palette.brandName ? `ACTIVE BRAND KIT: ${palette.brandName} (MUST use Primary ${palette.primaryHex} & Secondary ${palette.secondaryHex}).` : "",
    "",
    `TOPIC / TITLE: ${opts.report.title || opts.report.query}`,
    opts.report.subtitle ? `SUBTITLE: ${opts.report.subtitle}` : "",
    opts.report.abstract ? `EXECUTIVE ABSTRACT:\n${opts.report.abstract.slice(0, 1_500)}` : "",
    kpiBlock ? `VERIFIED KEY METRICS:\n${kpiBlock}` : "",
    sourceHints.length > 0 ? `VERIFIED SOURCES: ${sourceHints.join(", ")}` : "",
    refinementSection,
    "",
    "GROUNDED RESEARCH CONTENT:",
    (opts.report.markdown || opts.report.abstract || opts.report.query || "").slice(0, 18_000),
    "",
    "Return ONLY valid JSON with this exact schema:",
    `{
  "title": "Punchy headline <= 64 chars (no trailing period)",
  "subtitle": "Crisp 1-sentence thesis <= 120 chars",
  "orientation": "${orientation}",
  "visualTheme": "Concise palette & typography brief matching Canvas ${palette.canvasHex} / Surface ${palette.cardBgHex} / Accent ${palette.accentHex} / Secondary ${palette.secondaryHex} / Ink ${palette.inkHex}",
  "sections": [
    {
      "heading": "Short 2-5 word block heading",
      "stat": "Optional exact verified stat from the text above (e.g. '91%' or '$4.2B' — omit if no exact number)",
      "statLabel": "Optional crisp 2-5 word label for stat",
      "bullets": ["Ultra-concise bullet <= 10 words", "Second crisp bullet <= 10 words"],
      "visualCue": "Concrete vector visual/icon/mini-chart cue suited to ${palette.styleName}"
    }
  ],
  "footerSourceLine": "Compact verified source attribution (e.g. 'Sources: IEA · Reuters · Nature')",
  "imagePrompt": "One cohesive composition art-direction prompt tailored for ${orientation === "portrait" ? "3:4 vertical poster" : "16:9 widescreen panoramic 1-pager"} on ${palette.isDark ? `a rich dark ${palette.canvasHex} canvas with crisp ${palette.inkHex} typography` : `a ${palette.canvasHex} canvas`} with generous negative space, high-contrast typography, short legible labels, and zero clutter."
}`,
    "",
    "NON-NEGOTIABLE RULES:",
    "1. Produce 4 to 6 sections. Keep every heading, statLabel, and bullet ultra-short so rendered text is 100% crisp and legible.",
    "2. EVERY single statistic, percentage, dollar figure, date, and benchmark MUST come strictly from verified numbers in the research content above. Never fabricate numbers!",
    "3. footerSourceLine MUST cite only real verified sources from the research — NEVER mention internal AI tools, image models, or software names.",
    "4. Output pure JSON only — no markdown fences or commentary.",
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
      return normalizeInfographicPlan(parsed, {
        title: opts.report.title || opts.report.query,
        subtitle: opts.report.subtitle,
        abstract: opts.report.abstract,
        keyMetrics: opts.report.keyMetrics,
        markdown: opts.report.markdown,
        sources: opts.report.sources,
        orientation,
        style,
        brandKit: opts.brandKit,
        visualThemeId: opts.visualThemeId,
      });
    } catch (err: any) {
      console.warn(`[infographic-studio] Plan model ${model} failed:`, String(err?.message || err).slice(0, 180));
    }
  }

  return normalizeInfographicPlan(null, {
    title: opts.report.title || opts.report.query,
    subtitle: opts.report.subtitle,
    abstract: opts.report.abstract,
    keyMetrics: opts.report.keyMetrics,
    markdown: opts.report.markdown,
    sources: opts.report.sources,
    orientation,
    style,
    brandKit: opts.brandKit,
    visualThemeId: opts.visualThemeId,
  });
}

// ---- 4. High-Resolution Infographic Rendering ------------------------------

export async function renderInfographicImage(
  ai: GoogleGenAI,
  plan: InfographicPlan,
  style: ReportStyle,
  brandKit?: BrandKit,
  visualThemeId?: string,
  onStage?: (stage: string, round: number, totalRounds: number) => Promise<void> | void,
): Promise<{
  data: Buffer;
  mimeType: string;
  model: string;
  prompt: string;
  aspectRatio: "3:4" | "16:9";
  criticScore?: number;
  criticRounds?: number;
  qa?: VisualQaSummary;
}> {
  const aspectRatio: "3:4" | "16:9" = plan.orientation === "portrait" ? "3:4" : "16:9";
  const palette = resolveInfographicPalette(style, brandKit, visualThemeId);
  const fullPrompt = buildInfographicRenderPrompt(plan, style, brandKit, visualThemeId);

  const verifiedFacts: string[] = [
    `Title: ${plan.title}`,
    `Subtitle: ${plan.subtitle}`,
    ...plan.sections.flatMap(sec => [
      `Section: ${sec.heading}${sec.stat ? ` — ${sec.stat} (${sec.statLabel || ""})` : ""}`,
      ...sec.bullets.map(b => `  • ${b}`),
    ]),
    ...(plan.footerSourceLine ? [`Footer: ${plan.footerSourceLine}`] : []),
  ];
  const verifiedLabels = [
    plan.title,
    ...plan.sections.flatMap(s => [s.heading, ...(s.stat ? [s.stat] : [])]),
  ].filter(Boolean);

  // PaperVizAgent closed-loop pipeline: Stylist decluttering -> Nano Banana 3 4K render <-> 2-round Vision Critic
  const paperViz = await runPaperVizPipeline({
    ai,
    title: plan.title,
    communicativeIntent: `${plan.subtitle} (${plan.orientation} editorial infographic)`,
    draftPrompt: fullPrompt,
    preferredArchetypeId: "infographic_dashboard",
    palette: {
      canvasHex: palette.canvasHex,
      surfaceHex: palette.cardBgHex,
      inkHex: palette.inkHex,
      accentHex: palette.accentHex,
      secondaryHex: palette.secondaryHex,
      mutedHex: palette.mutedInkHex,
      isDark: palette.isDark,
      styleName: palette.styleName,
    },
    surfaceRule: `Full-bleed ${aspectRatio} ${palette.isDark ? `dark ${palette.canvasHex}` : `clean ${palette.canvasHex}`} editorial poster with >= 25% whitespace, crisp readable 4K typography, and zero edge clipping.`,
    aspectRatio,
    mode: "infographic",
    verifiedLabels,
    verifiedFacts,
    runPlanner: false,
    runStylist: true,
    maxCriticRounds: 2,
    earlyStopScore: 88,
    fastModel: WHITEPAPER_FAST_MODEL,
    onStage,
    renderImage: async ({ prompt, referenceImage }) => {
      const renderOpts = referenceImage
        ? { thinkingLevel: "HIGH" as const, referenceImages: [referenceImage] }
        : { thinkingLevel: "HIGH" as const };
      try {
        return await generateImageWithGoogleModel(ai, prompt, WHITEPAPER_DIAGRAM_MODEL, aspectRatio, "4K", renderOpts);
      } catch (primaryErr: any) {
        if (WHITEPAPER_DIAGRAM_MODEL === WHITEPAPER_IMAGE_MODEL) {
          throw primaryErr;
        }
        console.warn(
          `[infographic-studio] Diagram model (${WHITEPAPER_DIAGRAM_MODEL}) 4K chain failed, falling back to ${WHITEPAPER_IMAGE_MODEL}:`,
          String(primaryErr?.message || primaryErr).slice(0, 160),
        );
        return await generateImageWithGoogleModel(ai, prompt, WHITEPAPER_IMAGE_MODEL, aspectRatio, "4K", renderOpts);
      }
    },
  });

  return {
    data: paperViz.data,
    mimeType: paperViz.mimeType,
    model: paperViz.model,
    prompt: paperViz.styledPrompt,
    aspectRatio,
    criticScore: paperViz.finalScore,
    criticRounds: paperViz.roundsExecuted,
    qa: buildVisualQaSummaryFromPipeline(paperViz, "paperviz"),
  };
}

export type SvgRasterizer = (svgBuffer: Buffer, widthPx?: number) => Promise<Buffer | null>;

/**
 * Rasterizes carousel card SVGs with bounded concurrency (default 2) and persists each card blob.
 * Deliberately does NOT acquire STUDIO_RENDER_SEMAPHORE: callers hold the outer render permit
 * (preventing re-entrant deadlock when STUDIO_RENDER_CONCURRENCY = 1).
 */
export async function rasterizeAndSaveCarouselCards(opts: {
  store: DataStore;
  userId: string;
  reportId: string;
  variantId: string;
  slug: string;
  cardSvgs: string[];
  maxConcurrency?: number;
  rasterize?: SvgRasterizer;
}): Promise<string[]> {
  const { store, userId, reportId, variantId, slug, cardSvgs } = opts;
  const rasterize: SvgRasterizer = opts.rasterize ?? rasterizeSvgToPng;
  const rawConcurrency = opts.maxConcurrency ?? MAX_CAROUSEL_RASTER_CONCURRENCY;
  const concurrency = Number.isFinite(rawConcurrency)
    ? Math.max(1, Math.floor(rawConcurrency))
    : MAX_CAROUSEL_RASTER_CONCURRENCY;
  const carouselAssetIds = cardSvgs.map((_, idx) => `infographic-card-${variantId}-${idx + 1}`);
  if (cardSvgs.length === 0) return carouselAssetIds;

  let nextIndex = 0;
  let hasError = false;
  let firstError: unknown;
  const workerCount = Math.min(concurrency, cardSvgs.length);
  const runWorker = async (): Promise<void> => {
    while (true) {
      if (hasError) return;
      const idx = nextIndex++;
      if (idx >= cardSvgs.length) return;
      try {
        const cardSvg = cardSvgs[idx];
        const cardId = carouselAssetIds[idx];
        const svgBuffer = Buffer.from(cardSvg, "utf8");
        let cardPng: Buffer | null = null;
        try {
          const candidate = await rasterize(svgBuffer, 1080);
          cardPng = candidate && candidate.byteLength > 0 ? candidate : null;
        } catch {
          cardPng = null;
        }
        if (hasError) return;
        await store.saveWhitePaperAssetBlob(userId, reportId, {
          assetId: cardId,
          fileName: `${slug}-card-${idx + 1}.${cardPng ? "png" : "svg"}`,
          mimeType: cardPng ? "image/png" : "image/svg+xml",
          data: cardPng || svgBuffer,
        });
      } catch (err) {
        if (!hasError) {
          hasError = true;
          firstError = err;
        }
        return;
      }
    }
  };

  const settled = await Promise.allSettled(Array.from({ length: workerCount }, () => runWorker()));
  if (!hasError) {
    for (const outcome of settled) {
      if (outcome.status === "rejected") {
        hasError = true;
        firstError = outcome.reason;
        break;
      }
    }
  }
  if (hasError) throw firstError;
  return carouselAssetIds;
}

// ---- 5. Action Item Mirroring & Background Pipeline ------------------------

// ---- 5. Multi-Variant History, Action Item Mirroring & Pipeline ------------

export function synthesizeLegacyInfographicVariant(report: WhitePaperReport): InfographicVariant | null {
  if (!report.infographicAssetId) return null;
  const legacyStyle = normalizeReportStyle(report.infographicStyle || report.style);
  const legacyTheme = resolveVisualTheme(report.infographicThemeId, legacyStyle);
  return {
    id: "legacy-main",
    assetId: report.infographicAssetId,
    orientation: normalizeInfographicOrientation(report.infographicOrientation),
    style: legacyStyle,
    visualThemeId: normalizeVisualThemeId(report.infographicThemeId) || report.infographicThemeId || legacyTheme.id,
    visualThemeName: legacyTheme.name,
    title: report.infographicTitle || report.title || report.query || "Infographic",
    ...(report.infographicCaption ? { caption: report.infographicCaption } : {}),
    ...(report.infographicDriveUrl ? { driveUrl: report.infographicDriveUrl } : {}),
    createdAt: report.exportedInfographicAt || report.updatedAt || report.createdAt || new Date().toISOString(),
  };
}

function ensureLegacyVariantSeeded(report: WhitePaperReport): InfographicVariant[] {
  if (report.infographicVariants && report.infographicVariants.length > 0) {
    return [...report.infographicVariants];
  }
  const legacy = synthesizeLegacyInfographicVariant(report);
  return legacy ? [legacy] : [];
}

export function appendInfographicVariant(
  report: WhitePaperReport,
  newVariant: InfographicVariant,
  maxVariants = MAX_INFOGRAPHIC_VARIANTS,
): { nextVariants: InfographicVariant[]; droppedVariants: InfographicVariant[] } {
  const existing: InfographicVariant[] = [...(report.infographicVariants || [])];

  // Legacy migration: preserve an existing single-asset infographic when creating the first variant list
  if (
    existing.length === 0
    && report.infographicAssetId
    && report.infographicAssetId !== newVariant.assetId
  ) {
    const legacy = synthesizeLegacyInfographicVariant(report);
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

function findMatchingInfographicVariant(
  report: WhitePaperReport,
  orientation: InfographicOrientation,
  visualThemeId: string,
): InfographicVariant | null {
  const normalizedTarget = normalizeVisualThemeId(visualThemeId) || visualThemeId;
  const variants = ensureLegacyVariantSeeded(report);
  for (let i = variants.length - 1; i >= 0; i--) {
    const v = variants[i];
    const vThemeId = normalizeVisualThemeId(v.visualThemeId) || v.visualThemeId;
    if (v.orientation === orientation && vThemeId === normalizedTarget) {
      return v;
    }
  }
  return null;
}

async function mirrorInfographicStateToActionItem(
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

async function runInfographicPipeline(opts: {
  store: DataStore;
  userId: string;
  report: WhitePaperReport;
  orientation: InfographicOrientation;
  format?: InfographicFormat;
  renderMode?: InfographicRenderMode;
  style: ReportStyle;
  visualTheme?: string;
  paletteVisualThemeId?: string;
  createNewVariant?: boolean;
  sourceVariantId?: string;
  brandKit?: BrandKit;
  googleAccessToken?: string;
  instructions?: string;
  freshResearchQuery?: string;
  isRefinement?: boolean;
  jobKey: string;
  runId: string;
}): Promise<void> {
  const {
    store,
    userId,
    orientation,
    style,
    visualTheme,
    paletteVisualThemeId,
    sourceVariantId,
    brandKit,
    googleAccessToken,
    instructions,
    freshResearchQuery,
    isRefinement,
    jobKey,
    runId,
  } = opts;
  const format = normalizeInfographicFormat(opts.format, orientation);
  const renderMode = normalizeInfographicRenderMode(opts.renderMode, format);
  let current = { ...opts.report };
  const theme = resolveVisualTheme(visualTheme, style);
  const effectivePaletteThemeId = paletteVisualThemeId !== undefined
    ? paletteVisualThemeId
    : (normalizeVisualThemeId(visualTheme) || (!brandKit?.enabled ? theme.id : undefined));

  const variantId = `var_${crypto.randomUUID().replace(/-/g, "").slice(0, 10)}`;
  const assetId = `infographic-${variantId}`;
  const planAssetId = `infographic-plan-${variantId}`;

  const reg = registerStudioJob({
    kind: "infographic",
    userId,
    reportId: current.id,
    actionItemId: current.actionItemId || undefined,
    label: `${isRefinement ? "Refine " : ""}${theme.shortName} ${orientation} infographic`,
  });

  const isSuperseded = () => {
    const active = activeInfographicJobs.get(jobKey);
    return Boolean(active && active.runId !== runId);
  };

  const checkpoint = async (
    status: WhitePaperInfographicStatus,
    stage: string,
    progress: number,
    extra: Partial<WhitePaperReport> = {},
  ): Promise<boolean> => {
    if (isSuperseded()) return false;
    reg.touch();
    const saved = await store.updateWhitePaperReport(userId, current.id, latest => ({
      ...latest,
      ...extra,
      infographicStatus: status,
      infographicStage: stage,
      infographicProgress: progress,
      infographicOrientation: orientation,
      infographicStyle: style,
      updatedAt: new Date().toISOString(),
    }));
    if (!saved) return false;
    current = saved;
    emitUserSyncEvent(userId, { type: "report_update", report: current });

    await mirrorInfographicStateToActionItem(store, userId, current.actionItemId, {
      infographicStatus: status,
      infographicProgress: progress,
      infographicOrientation: orientation,
      ...(extra.infographicDriveUrl !== undefined ? { infographicDriveUrl: extra.infographicDriveUrl } : {}),
      ...(extra.infographicVariants !== undefined ? { infographicVariantCount: extra.infographicVariants.length } : {}),
    });
    return true;
  };

  try {
    const ai = createGenAIClient();
    const dateCtx = getCurrentDateContext();

    // Stage 0: Standalone grounded Google Search synthesis when no existing research exists
    if (!usesOnlyProjectSources(current) && freshResearchQuery && (current.markdown || "").trim().length < 180) {
      if (!(await checkpoint("researching", "Researching verified facts & figures via Google Search...", 16))) {
        return;
      }
      const searchPrompt = [
        buildResearchPrompt(freshResearchQuery, "deep"),
        "IMPORTANT: Prioritize exact, up-to-date quantitative statistics, key metrics, comparisons, and named authoritative sources suitable for a crisp executive infographic.",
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
            "infographic_source_grading",
            `Graded ${graded.ranked.length} sources for Infographic (kept ${graded.filtered.length}, dropped ${graded.droppedCount}) in ${graded.latencyMs}ms`,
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
        await mirrorInfographicStateToActionItem(store, userId, current.actionItemId, {
          status: "completed",
          condensedAnswer: workingAbstract,
          detailedAnswer: workingMarkdown,
          sources: resolvedSources,
        });
      }
    }

    // Stage 1: Load existing plan when refining (+ optional quick search if refinement asks for fresh stats)
    let existingPlan: InfographicPlan | undefined;
    if (isRefinement) {
      const planCandidates: string[] = [];
      if (sourceVariantId) {
        planCandidates.push(`infographic-plan-${sourceVariantId}`);
      }
      planCandidates.push(INFOGRAPHIC_PLAN_ASSET_ID);
      for (const candidateAssetId of planCandidates) {
        try {
          const planBlob = await store.getWhitePaperAssetBlob(userId, current.id, candidateAssetId);
          if (planBlob?.data) {
            const parsed = JSON.parse(planBlob.data.toString("utf8"));
            if (parsed && typeof parsed === "object" && Array.isArray(parsed.sections)) {
              existingPlan = parsed as InfographicPlan;
              break;
            }
          }
        } catch {
          // Try next candidate
        }
      }

      if (!usesOnlyProjectSources(current) && instructions && instructions.length >= 6) {
        try {
          const supRes = await ai.models.generateContent({
            model: WHITEPAPER_FAST_MODEL,
            contents: [
              `Infographic topic: "${current.title || current.query}"`,
              `User refinement request: "${instructions}"`,
              `Today is ${dateCtx.fullDate}. If the refinement introduces any new metric, comparison, or recent development, use Google Search to gather concise verified numbers (100–220 words). If purely visual/layout, summarize key supporting points briefly.`,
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
          if (supText.length >= 50 || supSources.length > 0) {
            const savedSup = await store.updateWhitePaperReport(userId, current.id, latest => {
              const mergedSources = Array.from(
                new Map([...(latest.sources || []), ...supSources].map(s => [s.uri, s])).values(),
              );
              return {
                ...latest,
                markdown: supText.length >= 50
                  ? `${latest.markdown || ""}\n\n---\n\n## Infographic Refinement Data (${dateCtx.fullDate})\n\n${supText}`.trim()
                  : latest.markdown,
                sources: mergedSources,
                updatedAt: new Date().toISOString(),
              };
            });
            if (savedSup) current = savedSup;
          }
        } catch (supErr: any) {
          console.warn("[infographic-studio] Refinement supplemental search skipped:", supErr?.message || supErr);
        }
      }
    }

    const orientationLabel = orientation === "landscape" ? "16:9 widescreen" : "3:4 poster";
    if (!(await checkpoint(
      "planning",
      isRefinement
        ? `Refining ${theme.shortName} ${orientationLabel} infographic layout...`
        : `Designing ${theme.shortName} ${orientationLabel} infographic blueprint...`,
      38,
    ))) {
      return;
    }

    const plan = await planInfographic(ai, {
      report: current,
      orientation,
      style,
      brandKit,
      visualThemeId: effectivePaletteThemeId,
      instructions,
      existingPlan,
    });

    // Save structured JSON plan blob under both variant-specific planAssetId and latest INFOGRAPHIC_PLAN_ASSET_ID
    const planBuffer = Buffer.from(JSON.stringify(plan, null, 2), "utf8");
    await Promise.all([
      store.saveWhitePaperAssetBlob(userId, current.id, {
        assetId: planAssetId,
        fileName: `${planAssetId}.json`,
        mimeType: "application/json",
        data: planBuffer,
      }).catch(err => {
        console.warn("[infographic-studio] Could not persist variant plan JSON blob:", err?.message || err);
      }),
      store.saveWhitePaperAssetBlob(userId, current.id, {
        assetId: INFOGRAPHIC_PLAN_ASSET_ID,
        fileName: "infographic-plan.json",
        mimeType: "application/json",
        data: planBuffer,
      }).catch(err => {
        console.warn("[infographic-studio] Could not persist latest plan JSON blob:", err?.message || err);
      }),
    ]);

    // Stage 2: Render Hybrid Vector SVG (+ optional 5-8 Card Carousel) OR 4K Illustrated Poster
    const renderStats = STUDIO_RENDER_SEMAPHORE.stats();
    if (renderStats.active >= renderStats.maxConcurrent) {
      if (!(await checkpoint("rendering", "Waiting for render slot...", 60))) {
        return;
      }
    }

    let svgAssetId: string | undefined;
    let carouselAssetIds: string[] | undefined;
    const slug = slugifyTitle(plan.title || current.title || "infographic").slice(0, 44);
    let rendered: {
      data: Buffer;
      mimeType: string;
      model: string;
      aspectRatio: string;
      qa?: VisualQaSummary;
    } | null = null;

    if (renderMode === "hybrid_vector") {
      rendered = await STUDIO_RENDER_SEMAPHORE.withPermit(async () => {
        reg.touch();
        const modeStage = format === "carousel"
          ? `Composing ${theme.shortName} swipeable vector carousel...`
          : `Composing ${theme.shortName} hybrid-vector infographic...`;
        if (!(await checkpoint(
          "rendering",
          modeStage,
          68,
          current.infographicAssetId ? {} : { infographicTitle: plan.title, infographicCaption: plan.subtitle },
        ))) {
          return null;
        }
        const palette = resolveInfographicPalette(style, brandKit, effectivePaletteThemeId);
        // Optional focal transparent cutout from Nano Banana (strictly non-fatal fallback to pure vector)
        let cutoutPngBase64: string | undefined;
        try {
          const focalSubject = plan.sections[0]?.visualCue || plan.title;
          const cutRes = await generateImageWithGoogleModel(
            ai,
            `Single clean minimalist editorial illustration icon of "${focalSubject}" on a pure solid #FFFFFF background, zero text, zero numbers, crisp vector-style geometry matching ${palette.accentHex} and ${palette.secondaryHex}.`,
            WHITEPAPER_IMAGE_MODEL,
            "1:1",
            "1K",
            { thinkingLevel: "MINIMAL" },
          );
          if (cutRes?.data && cutRes.data.byteLength > 256) {
            const cleaned = await cleanRgbaPngBuffer(cutRes.data).catch(() => cutRes.data);
            cutoutPngBase64 = cleaned.toString("base64");
          }
        } catch {
          cutoutPngBase64 = undefined;
        }

        const primarySvg = composeHybridVectorInfographicSvg({
          plan,
          palette,
          format: format === "carousel" ? "portrait" : format,
          cutoutPngBase64,
        });
        svgAssetId = `infographic-svg-${variantId}`;
        await store.saveWhitePaperAssetBlob(userId, current.id, {
          assetId: svgAssetId,
          fileName: `${slug}-infographic-${theme.id}-${format}.svg`,
          mimeType: "image/svg+xml",
          data: Buffer.from(primarySvg, "utf8"),
        });

        let previewSvgForRaster = primarySvg;
        if (format === "carousel") {
          const cardSvgs = composeCarouselCardSvgs({ plan, palette, cutoutPngBase64 });
          carouselAssetIds = await rasterizeAndSaveCarouselCards({
            store,
            userId,
            reportId: current.id,
            variantId,
            slug,
            cardSvgs,
          });
          previewSvgForRaster = cardSvgs[0] || primarySvg;
        }

        const rasterPng = await rasterizeSvgToPng(
          Buffer.from(previewSvgForRaster, "utf8"),
          format === "landscape" ? 1920 : 1440,
        ).catch(() => null);
        return {
          data: rasterPng || Buffer.from(previewSvgForRaster, "utf8"),
          mimeType: rasterPng ? "image/png" : "image/svg+xml",
          model: "hybrid-vector-svg",
          aspectRatio: format === "landscape" ? "16:9" : format === "carousel" ? "4:5" : "3:4",
        };
      });
    } else {
      rendered = await STUDIO_RENDER_SEMAPHORE.withPermit(async () => {
        reg.touch();
        if (!(await checkpoint(
          "rendering",
          `Rendering high-res ${theme.shortName} ${orientationLabel} infographic...`,
          66,
          current.infographicAssetId
            ? {}
            : {
                infographicTitle: plan.title,
                infographicCaption: plan.subtitle,
              },
        ))) {
          return null;
        }
        return await renderInfographicImage(ai, plan, style, brandKit, effectivePaletteThemeId, async (stageLabel, round) => {
          const pct = round === 0 ? 64 : round === 1 ? 74 : 84;
          await checkpoint("rendering", stageLabel, pct);
        });
      });
    }
    if (!rendered || isSuperseded()) return;

    const ext = rendered.mimeType.includes("svg")
      ? "svg"
      : rendered.mimeType.includes("jpeg") || rendered.mimeType.includes("jpg")
        ? "jpg"
        : rendered.mimeType.includes("webp")
          ? "webp"
          : "png";
    const fileName = `${slug}-infographic-${theme.id}-${format}.${ext}`;

    await store.saveWhitePaperAssetBlob(userId, current.id, {
      assetId,
      fileName,
      mimeType: rendered.mimeType,
      data: rendered.data,
    });

    // Stage 3: Optional non-fatal Google Drive filing into "Meeker Infographics"
    let driveUrl: string | undefined;
    let exportedAt: string | undefined;
    const cleanToken = googleAccessToken?.trim();
    if (cleanToken) {
      if (!(await checkpoint("rendering", "Saving infographic to Google Drive...", 88))) return;
      try {
        const folder = await gdriveEnsureFolder(cleanToken, "Meeker Infographics");
        const uploaded = await gdriveUploadBinaryFile(cleanToken, {
          fileName,
          mimeType: rendered.mimeType,
          data: rendered.data,
          folderId: folder.id,
        });
        driveUrl = uploaded.webViewLink;
        exportedAt = new Date().toISOString();
      } catch (driveErr: any) {
        // Strictly non-fatal: infographic is already rendered & saved in Meeker cloud storage!
        console.warn("[infographic-studio] Optional Google Drive upload skipped:", driveErr?.message || driveErr);
      }
    }

    if (isSuperseded()) return;
    const latestBeforeComplete = (await store.getWhitePaperReport(userId, current.id)) || current;
    const completedAt = exportedAt || new Date().toISOString();
    const newVariant: InfographicVariant = {
      id: variantId,
      assetId,
      orientation,
      format,
      renderMode,
      ...(svgAssetId ? { svgAssetId } : {}),
      ...(carouselAssetIds && carouselAssetIds.length > 0 ? { carouselAssetIds } : {}),
      planAssetId,
      style,
      visualThemeId: theme.id,
      visualThemeName: theme.name,
      title: plan.title,
      ...(plan.subtitle ? { caption: plan.subtitle } : {}),
      ...(driveUrl ? { driveUrl } : {}),
      ...(rendered.qa ? { qa: rendered.qa } : {}),
      createdAt: completedAt,
    };
    const { nextVariants, droppedVariants } = appendInfographicVariant(latestBeforeComplete, newVariant);
    if (droppedVariants.length > 0) {
      await Promise.all(
        droppedVariants.flatMap(dropped => [
          store.deleteWhitePaperAssetBlob(userId, current.id, dropped.assetId).catch(() => {}),
          store.deleteWhitePaperAssetBlob(userId, current.id, `infographic-plan-${dropped.id}`).catch(() => {}),
          ...(dropped.svgAssetId ? [store.deleteWhitePaperAssetBlob(userId, current.id, dropped.svgAssetId).catch(() => {})] : []),
          ...(dropped.carouselAssetIds || []).map(cid => store.deleteWhitePaperAssetBlob(userId, current.id, cid).catch(() => {})),
        ]),
      );
    }

    const readyStage = `${theme.shortName} ${orientationLabel} infographic ready`;

    await checkpoint("completed", readyStage, 100, {
      infographicAssetId: assetId,
      infographicThemeId: theme.id,
      infographicVariants: nextVariants,
      infographicTitle: plan.title,
      infographicCaption: plan.subtitle,
      infographicOrientation: orientation,
      infographicStyle: style,
      infographicDriveUrl: driveUrl,
      ...(exportedAt ? { exportedInfographicAt: exportedAt } : {}),
      infographicError: undefined,
    });

    console.log(
      `[infographic-studio] Completed ${orientation} (${rendered.aspectRatio}, theme=${theme.id}, variant=${variantId}, total=${nextVariants.length}) infographic for ${current.id}: ${(rendered.data.length / 1024).toFixed(0)} KB (${rendered.mimeType}, model=${rendered.model}${driveUrl ? ", Drive synced" : ""})`,
    );

    emitAdkEvent(
      createEvent({
        author: "infographic_studio",
        invocationId: `infographic-${current.id}`,
        content: {
          role: "model",
          parts: [{
            text: `${isRefinement ? "Refined" : "Created"} ${theme.name} ${orientationLabel} infographic "${plan.title}" (${plan.sections.length} visual blocks)`,
          }],
        },
        actions: createEventActions({
          stateDelta: {
            reportId: current.id,
            variantId,
            variantCount: nextVariants.length,
            orientation,
            style,
            visualThemeId: theme.id,
            visualThemeName: theme.name,
            aspectRatio: rendered.aspectRatio,
            model: rendered.model,
            byteSize: rendered.data.length,
            sectionCount: plan.sections.length,
            driveSynced: Boolean(driveUrl),
          },
        }),
      }),
      userId,
    );

    void notifyUserJobCompletePush(store, userId, {
      title: isRefinement ? "Infographic Updated" : "Infographic Ready",
      subtitle: plan.title.slice(0, 100),
      body: `${theme.name} · ${orientation === "landscape" ? "16:9 Widescreen" : "3:4 Poster"} infographic (${plan.sections.length} visual callouts) is ready to view or share.`,
      deepLink: `meeker://research?id=${encodeURIComponent(current.actionItemId || current.id)}`,
      threadId: "meeker-infographic",
      category: "MEEKER_INFOGRAPHIC",
    });
  } catch (err: any) {
    const msg = String(err?.message || "Infographic generation failed").slice(0, 280);
    console.warn(`[infographic-studio] Failed for ${current.id}:`, msg);
    await checkpoint("failed", "Infographic generation failed", 0, {
      infographicError: msg,
    });
  } finally {
    reg.finish();
  }
}

// ---- 6. Public Entrypoints -------------------------------------------------

export async function startWhitePaperInfographic(opts: {
  store: DataStore;
  userId: string;
  reportId: string;
  orientation?: InfographicOrientation;
  format?: InfographicFormat;
  renderMode?: InfographicRenderMode;
  style?: ReportStyle;
  visualTheme?: string;
  createNewVariant?: boolean;
  sourceVariantId?: string;
  googleAccessToken?: string;
  brandKit?: BrandKit;
  force?: boolean;
  fallbackReport?: FallbackWhitePaperSeed;
  instructions?: string;
}): Promise<WhitePaperReport> {
  const { store, userId, reportId, force, fallbackReport, googleAccessToken } = opts;
  const cleanInstructions = opts.instructions?.trim().slice(0, 1500) || undefined;

  const report = await hydrateFallbackWhitePaperReport({
    store,
    userId,
    reportId,
    fallbackReport,
    purpose: "infographic studio",
  });
  if (!report) throw new Error("White paper report not found");
  if (report.status !== "completed") {
    throw new Error("Wait until the white paper finishes generating before creating an infographic.");
  }

  const prefs = await store.getPreferences(userId).catch(() => null);
  const orientation = normalizeInfographicOrientation(
    opts.orientation || report.infographicOrientation || prefs?.defaultInfographicOrientation,
  );
  const explicitThemeFromOpt = getVisualThemeById(opts.visualTheme);
  const style = normalizeReportStyle(
    opts.style || explicitThemeFromOpt?.baseStyle || report.infographicStyle || report.style || prefs?.reportStyle,
  );
  const brandKit = opts.brandKit !== undefined
    ? (opts.brandKit.enabled ? sanitizeBrandKit(opts.brandKit) : undefined)
    : (prefs?.brandKit?.enabled ? sanitizeBrandKit(prefs.brandKit) : undefined);

  const visualThemeId =
    normalizeVisualThemeId(opts.visualTheme)
    || (opts.createNewVariant ? undefined : normalizeVisualThemeId(report.infographicThemeId))
    || normalizeVisualThemeId(prefs?.defaultInfographicThemeId)
    || resolveVisualTheme(undefined, style).id;
  const theme = resolveVisualTheme(visualThemeId, style);

  const defaultStyleThemeId = resolveVisualTheme(undefined, style).id;
  const priorNonDefaultThemeId = !opts.createNewVariant
    ? (() => {
        const id = normalizeVisualThemeId(report.infographicThemeId);
        return id && id !== defaultStyleThemeId ? id : undefined;
      })()
    : undefined;
  const paletteVisualThemeId =
    normalizeVisualThemeId(opts.visualTheme)
    || priorNonDefaultThemeId
    || normalizeVisualThemeId(prefs?.defaultInfographicThemeId)
    || (!brandKit?.enabled ? visualThemeId : undefined);

  const format = normalizeInfographicFormat(opts.format, orientation);
  const renderMode = normalizeInfographicRenderMode(opts.renderMode, format);
  // Return immediately if an existing variant already matches orientation, format, renderMode AND visualThemeId
  // (unless forced, instructed, or explicitly asked to create a new variant)
  if (!force && !cleanInstructions && !opts.createNewVariant && renderMode === "illustrated" && (format === "portrait" || format === "landscape")) {
    const matched = findMatchingInfographicVariant(report, orientation, visualThemeId);
    if (matched) {
      const existingAsset = await store.openWhitePaperAssetStream(userId, reportId, matched.assetId).catch(() => null);
      if (existingAsset && existingAsset.byteSize > 0) {
        const currentThemeId = normalizeVisualThemeId(report.infographicThemeId) || report.infographicThemeId;
        if (
          report.infographicStatus === "completed"
          && report.infographicAssetId === matched.assetId
          && report.infographicOrientation === matched.orientation
          && currentThemeId === matched.visualThemeId
        ) {
          return report;
        }
        const matchedTheme = resolveVisualTheme(matched.visualThemeId, matched.style);
        const matchedOrientLabel = matched.orientation === "landscape" ? "16:9 widescreen" : "3:4 poster";
        const switched = (await store.updateWhitePaperReport(userId, reportId, cur => {
          const seededVariants = ensureLegacyVariantSeeded(cur);
          return {
            ...cur,
            infographicStatus: "completed",
            infographicProgress: 100,
            infographicStage: `${matchedTheme.shortName} ${matchedOrientLabel} infographic ready`,
            infographicAssetId: matched.assetId,
            infographicThemeId: matched.visualThemeId,
            infographicOrientation: matched.orientation,
            infographicStyle: matched.style,
            infographicTitle: matched.title,
            infographicCaption: matched.caption,
            infographicDriveUrl: matched.driveUrl,
            infographicVariants: seededVariants.length > 0 ? seededVariants : cur.infographicVariants,
            infographicError: undefined,
            updatedAt: new Date().toISOString(),
          };
        })) || report;
        emitUserSyncEvent(userId, { type: "report_update", report: switched });
        await mirrorInfographicStateToActionItem(store, userId, switched.actionItemId, {
          infographicStatus: "completed",
          infographicProgress: 100,
          infographicOrientation: matched.orientation,
          infographicDriveUrl: matched.driveUrl,
          infographicVariantCount: (switched.infographicVariants || []).length,
        });
        return switched;
      }
    }
  }

  const jobKey = `${userId}::${reportId}::infographic`;
  const signature = `${orientation}|${style}|${visualThemeId}|${opts.createNewVariant ? "new" : "reuse"}|${cleanInstructions || ""}`;
  const active = activeInfographicJobs.get(jobKey);
  if (!force && active && active.signature === signature) {
    return report;
  }

  const now = new Date().toISOString();
  const orientationLabel = orientation === "landscape" ? "16:9 widescreen" : "3:4 poster";
  // Preserve any pre-existing legacy single-asset render before overwriting orientation/style/theme while queued
  const queued = (await store.updateWhitePaperReport(userId, reportId, cur => {
    const preservedVariants = ensureLegacyVariantSeeded(cur);
    return {
      ...cur,
      ...(preservedVariants.length > 0 ? { infographicVariants: preservedVariants } : {}),
      infographicStatus: "queued",
      infographicProgress: 5,
      infographicStage: cleanInstructions
        ? `Designing ${theme.shortName} ${orientationLabel} infographic...`
        : `Queued ${theme.shortName} ${orientationLabel} infographic...`,
      infographicOrientation: orientation,
      infographicStyle: style,
      infographicError: undefined,
      updatedAt: now,
    };
  })) || report;

  emitUserSyncEvent(userId, { type: "report_update", report: queued });
  await mirrorInfographicStateToActionItem(store, userId, queued.actionItemId, {
    infographicStatus: "queued",
    infographicProgress: 5,
    infographicOrientation: orientation,
  });

  const runId = crypto.randomBytes(6).toString("hex");
  const promise = runInfographicPipeline({
    store,
    userId,
    report: queued,
    orientation,
    format,
    renderMode,
    style,
    visualTheme: visualThemeId,
    paletteVisualThemeId,
    createNewVariant: opts.createNewVariant,
    sourceVariantId: opts.sourceVariantId,
    brandKit,
    googleAccessToken,
    instructions: cleanInstructions,
    jobKey,
    runId,
  })
    .catch(err => console.error("[infographic-studio] Uncaught job failure:", err))
    .finally(() => {
      const cur = activeInfographicJobs.get(jobKey);
      if (cur?.runId === runId) activeInfographicJobs.delete(jobKey);
    });

  activeInfographicJobs.set(jobKey, { promise, signature, runId });
  return queued;
}

export async function startStandaloneInfographic(opts: {
  store: DataStore;
  userId: string;
  query: string;
  orientation?: InfographicOrientation;
  format?: InfographicFormat;
  renderMode?: InfographicRenderMode;
  style?: ReportStyle;
  visualTheme?: string;
  createNewVariant?: boolean;
  sourceVariantId?: string;
  actionItemId?: string;
  googleAccessToken?: string;
  brandKit?: BrandKit;
  instructions?: string;
}): Promise<WhitePaperReport> {
  const { store, userId, googleAccessToken } = opts;
  const cleanQuery = opts.query.trim();
  if (cleanQuery.length < 2) {
    throw new Error("Please provide a topic or question for the infographic.");
  }
  const cleanInstructions = opts.instructions?.trim().slice(0, 1500) || undefined;
  const actionItemId = opts.actionItemId?.trim() || "";
  const reportId = actionItemId
    ? briefInfographicReportIdForItem(actionItemId)
    : `wp_info_${crypto.randomBytes(8).toString("hex")}`;

  const [existing, prefs, linkedItem] = await Promise.all([
    store.getWhitePaperReport(userId, reportId).catch(() => null),
    store.getPreferences(userId).catch(() => null),
    actionItemId ? store.getActionItem(userId, actionItemId).catch(() => null) : Promise.resolve(null),
  ]);

  const orientation = normalizeInfographicOrientation(
    opts.orientation || existing?.infographicOrientation || linkedItem?.requestedInfographicOrientation || prefs?.defaultInfographicOrientation,
  );
  const explicitThemeFromOpt = getVisualThemeById(opts.visualTheme);
  const style = normalizeReportStyle(
    opts.style || explicitThemeFromOpt?.baseStyle || existing?.infographicStyle || existing?.style || prefs?.reportStyle,
  );
  const brandKit = opts.brandKit !== undefined
    ? (opts.brandKit.enabled ? sanitizeBrandKit(opts.brandKit) : undefined)
    : (prefs?.brandKit?.enabled ? sanitizeBrandKit(prefs.brandKit) : undefined);

  const visualThemeId =
    normalizeVisualThemeId(opts.visualTheme)
    || (opts.createNewVariant ? undefined : normalizeVisualThemeId(existing?.infographicThemeId))
    || normalizeVisualThemeId(prefs?.defaultInfographicThemeId)
    || resolveVisualTheme(undefined, style).id;
  const theme = resolveVisualTheme(visualThemeId, style);
  const defaultStyleThemeId = resolveVisualTheme(undefined, style).id;
  const priorNonDefaultThemeId = !opts.createNewVariant
    ? (() => {
        const id = normalizeVisualThemeId(existing?.infographicThemeId);
        return id && id !== defaultStyleThemeId ? id : undefined;
      })()
    : undefined;
  const paletteVisualThemeId =
    normalizeVisualThemeId(opts.visualTheme)
    || priorNonDefaultThemeId
    || normalizeVisualThemeId(prefs?.defaultInfographicThemeId)
    || (!brandKit?.enabled ? visualThemeId : undefined);

  const seedMarkdown = (existing?.markdown && existing.markdown.trim().length >= 180)
    ? existing.markdown
    : (linkedItem?.detailedAnswer || "");
  const seedAbstract = existing?.abstract || linkedItem?.condensedAnswer || "";
  const seedSources = (existing?.sources && existing.sources.length > 0)
    ? existing.sources
    : (linkedItem?.sources || []);
  const needsResearch = !usesOnlyProjectSources(existing) && seedMarkdown.trim().length < 180;

  const jobKey = `${userId}::${reportId}::infographic`;
  const signature = `standalone|${orientation}|${style}|${visualThemeId}|${cleanQuery}|${cleanInstructions || ""}`;
  const active = activeInfographicJobs.get(jobKey);
  if (active && active.signature === signature && existing) {
    return existing;
  }

  const now = new Date().toISOString();
  const wordCount = Math.max(1, (seedMarkdown || cleanQuery).trim().split(/\s+/).filter(Boolean).length);
  const initialStatus: WhitePaperInfographicStatus = needsResearch ? "researching" : "queued";
  const orientationLabel = orientation === "landscape" ? "16:9 widescreen" : "3:4 poster";
  const initialStage = needsResearch
    ? "Researching verified facts & statistics..."
    : `Queued ${theme.shortName} ${orientationLabel} infographic...`;

  const preservedVariants = existing ? ensureLegacyVariantSeeded(existing) : [];
  const shell: WhitePaperReport = existing
    ? {
        ...existing,
        ...(preservedVariants.length > 0 ? { infographicVariants: preservedVariants } : {}),
        query: existing.query || cleanQuery,
        abstract: seedAbstract || existing.abstract,
        markdown: seedMarkdown || existing.markdown,
        sources: seedSources.length > 0 ? seedSources : existing.sources,
        infographicStatus: initialStatus,
        infographicProgress: 6,
        infographicStage: initialStage,
        infographicOrientation: orientation,
        infographicStyle: style,
        infographicError: undefined,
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
        engine: "infographic-studio-grounded",
        status: "completed",
        stageLabel: "Complete",
        progressPercent: 100,
        wordCount,
        estimatedReadMinutes: Math.max(1, Math.ceil(wordCount / 220)),
        infographicStatus: initialStatus,
        infographicProgress: 6,
        infographicStage: initialStage,
        infographicOrientation: orientation,
        infographicStyle: style,
        infographicThemeId: visualThemeId,
        createdAt: now,
        updatedAt: now,
      };

  const saved = await store.upsertWhitePaperReport(shell);
  emitUserSyncEvent(userId, { type: "report_update", report: saved });

  await mirrorInfographicStateToActionItem(store, userId, actionItemId, {
    infographicStatus: initialStatus,
    infographicProgress: 6,
    infographicOrientation: orientation,
  });

  const runId = crypto.randomBytes(6).toString("hex");
  const format = normalizeInfographicFormat(opts.format, orientation);
  const renderMode = normalizeInfographicRenderMode(opts.renderMode, format);
  const promise = runInfographicPipeline({
    store,
    userId,
    report: saved,
    orientation,
    format,
    renderMode,
    style,
    visualTheme: visualThemeId,
    paletteVisualThemeId,
    createNewVariant: opts.createNewVariant,
    sourceVariantId: opts.sourceVariantId,
    brandKit,
    googleAccessToken,
    instructions: cleanInstructions,
    freshResearchQuery: needsResearch ? cleanQuery : undefined,
    jobKey,
    runId,
  })
    .catch(err => console.error("[infographic-studio] Uncaught standalone job failure:", err))
    .finally(() => {
      const cur = activeInfographicJobs.get(jobKey);
      if (cur?.runId === runId) activeInfographicJobs.delete(jobKey);
    });

  activeInfographicJobs.set(jobKey, { promise, signature, runId });
  return saved;
}

export async function refineWhitePaperInfographic(opts: {
  store: DataStore;
  userId: string;
  reportId: string;
  instructions: string;
  orientation?: InfographicOrientation;
  format?: InfographicFormat;
  renderMode?: InfographicRenderMode;
  style?: ReportStyle;
  visualTheme?: string;
  createNewVariant?: boolean;
  sourceVariantId?: string;
  googleAccessToken?: string;
  brandKit?: BrandKit;
}): Promise<WhitePaperReport> {
  const { store, userId, reportId, googleAccessToken } = opts;
  const cleanInstructions = opts.instructions.trim().slice(0, 1500);
  if (cleanInstructions.length < 3) {
    throw new Error("Please specify how you want to refine the infographic.");
  }

  const report = await store.getWhitePaperReport(userId, reportId);
  if (!report) {
    throw new Error("White paper report not found");
  }

  const prefs = await store.getPreferences(userId).catch(() => null);
  const existingVariants = ensureLegacyVariantSeeded(report);
  const requestedSourceId = opts.sourceVariantId?.trim();
  const sourceVariant = requestedSourceId
    ? existingVariants.find(v => v.id === requestedSourceId || v.assetId === requestedSourceId)
    : existingVariants.find(v => v.assetId === report.infographicAssetId);
  const resolvedSourceVariantId = sourceVariant?.id || requestedSourceId;

  const orientation = normalizeInfographicOrientation(
    opts.orientation || sourceVariant?.orientation || report.infographicOrientation || prefs?.defaultInfographicOrientation,
  );
  const format = normalizeInfographicFormat(opts.format || sourceVariant?.format, orientation);
  const renderMode = normalizeInfographicRenderMode(opts.renderMode || sourceVariant?.renderMode, format);
  const explicitThemeFromOpt = getVisualThemeById(opts.visualTheme);
  const style = normalizeReportStyle(
    opts.style || explicitThemeFromOpt?.baseStyle || sourceVariant?.style || report.infographicStyle || report.style || prefs?.reportStyle,
  );
  const brandKit = opts.brandKit !== undefined
    ? (opts.brandKit.enabled ? sanitizeBrandKit(opts.brandKit) : undefined)
    : (prefs?.brandKit?.enabled ? sanitizeBrandKit(prefs.brandKit) : undefined);

  const visualThemeId =
    normalizeVisualThemeId(opts.visualTheme)
    || normalizeVisualThemeId(sourceVariant?.visualThemeId)
    || normalizeVisualThemeId(report.infographicThemeId)
    || normalizeVisualThemeId(prefs?.defaultInfographicThemeId)
    || resolveVisualTheme(undefined, style).id;
  const paletteVisualThemeId =
    normalizeVisualThemeId(opts.visualTheme)
    || normalizeVisualThemeId(sourceVariant?.visualThemeId)
    || normalizeVisualThemeId(prefs?.defaultInfographicThemeId)
    || (!brandKit?.enabled ? visualThemeId : undefined);

  const now = new Date().toISOString();
  const queued = (await store.updateWhitePaperReport(userId, reportId, cur => {
    const curVariants = ensureLegacyVariantSeeded(cur);
    return {
      ...cur,
      ...(curVariants.length > 0 ? { infographicVariants: curVariants } : {}),
      infographicStatus: "planning",
      infographicProgress: 8,
      infographicStage: `Refining infographic: "${cleanInstructions.slice(0, 48)}"...`,
      infographicOrientation: orientation,
      infographicStyle: style,
      infographicError: undefined,
      updatedAt: now,
    };
  })) || report;

  emitUserSyncEvent(userId, { type: "report_update", report: queued });
  await mirrorInfographicStateToActionItem(store, userId, queued.actionItemId, {
    infographicStatus: "planning",
    infographicProgress: 8,
    infographicOrientation: orientation,
  });

  const jobKey = `${userId}::${reportId}::infographic`;
  const runId = crypto.randomBytes(6).toString("hex");
  const signature = `refine|${orientation}|${style}|${visualThemeId}|${resolvedSourceVariantId || ""}|${cleanInstructions}`;

  const promise = runInfographicPipeline({
    store,
    userId,
    report: queued,
    orientation,
    format,
    renderMode,
    style,
    visualTheme: visualThemeId,
    paletteVisualThemeId,
    createNewVariant: opts.createNewVariant ?? true,
    sourceVariantId: resolvedSourceVariantId,
    brandKit,
    googleAccessToken,
    instructions: cleanInstructions,
    isRefinement: true,
    jobKey,
    runId,
  })
    .catch(err => console.error("[infographic-studio] Uncaught refine job failure:", err))
    .finally(() => {
      const cur = activeInfographicJobs.get(jobKey);
      if (cur?.runId === runId) activeInfographicJobs.delete(jobKey);
    });

  activeInfographicJobs.set(jobKey, { promise, signature, runId });
  return queued;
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
  if ((report.infographicVariants || []).length > 0 || report.infographicAssetId) add(INFOGRAPHIC_PLAN_ASSET_ID);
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

export async function deleteInfographicVariant(opts: {
  store: DataStore;
  userId: string;
  reportId: string;
  variantId: string;
}): Promise<WhitePaperReport> {
  const { store, userId, reportId } = opts;
  const cleanVariantId = String(opts.variantId || "").trim();
  if (!cleanVariantId) {
    throw new Error("Infographic variant ID is required");
  }

  let candidateBlobs: Array<string | undefined | null> = [];
  let actionPatch: Partial<ActionItemRecord> = {};
  const saved = await store.updateWhitePaperReport(userId, reportId, latest => {
    candidateBlobs = [];
    actionPatch = {};
    const now = new Date().toISOString();
    const latestVariants = ensureLegacyVariantSeeded(latest);
    const targetIndex = latestVariants.findIndex(
      v => v.id === cleanVariantId || v.assetId === cleanVariantId,
    );
    if (targetIndex === -1) {
      throw new Error("Infographic variant not found");
    }

    const target = latestVariants[targetIndex];
    candidateBlobs = [
      target.assetId,
      `infographic-plan-${target.id}`,
      target.planAssetId,
      target.svgAssetId,
      ...(target.carouselAssetIds || []),
    ];
    if (
      latestVariants.length === 1
      && (target.id === "legacy-main" || target.assetId === INFOGRAPHIC_ASSET_ID)
    ) {
      candidateBlobs.push(INFOGRAPHIC_PLAN_ASSET_ID);
    }

    const remaining = latestVariants.filter((_, idx) => idx !== targetIndex);
    if (remaining.length === 0) {
      actionPatch = {
        infographicStatus: undefined,
        infographicProgress: undefined,
        infographicOrientation: undefined,
        infographicDriveUrl: undefined,
        infographicVariantCount: 0,
      };
      return {
        ...latest,
        infographicVariants: [],
        infographicStatus: undefined,
        infographicProgress: undefined,
        infographicStage: undefined,
        infographicAssetId: undefined,
        infographicThemeId: undefined,
        infographicOrientation: undefined,
        infographicStyle: undefined,
        infographicTitle: undefined,
        infographicCaption: undefined,
        infographicDriveUrl: undefined,
        infographicError: undefined,
        exportedInfographicAt: undefined,
        updatedAt: now,
      };
    }
    if (latest.infographicAssetId === target.assetId) {
      const fallback = remaining[remaining.length - 1];
      const fallbackTheme = resolveVisualTheme(fallback.visualThemeId, fallback.style);
      const fallbackOrientLabel = fallback.orientation === "landscape" ? "16:9 widescreen" : "3:4 poster";
      actionPatch = {
        infographicOrientation: fallback.orientation,
        infographicDriveUrl: fallback.driveUrl,
        infographicVariantCount: remaining.length,
      };
      return {
        ...latest,
        infographicVariants: remaining,
        infographicAssetId: fallback.assetId,
        infographicThemeId: fallback.visualThemeId,
        infographicOrientation: fallback.orientation,
        infographicStyle: fallback.style,
        infographicTitle: fallback.title,
        infographicCaption: fallback.caption,
        infographicDriveUrl: fallback.driveUrl,
        ...(latest.infographicStatus === "completed"
          ? { infographicStage: `${fallbackTheme.shortName} ${fallbackOrientLabel} infographic ready` }
          : {}),
        updatedAt: now,
      };
    }
    actionPatch = {
      infographicVariantCount: remaining.length,
    };
    return {
      ...latest,
      infographicVariants: remaining,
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
  await mirrorInfographicStateToActionItem(store, userId, saved.actionItemId, actionPatch);
  return saved;
}

/**
 * Instant deterministic copy patch for Hybrid Vector infographics & carousels (<150ms, zero AI regen).
 */
export async function patchInfographicVariantText(opts: {
  store: DataStore;
  userId: string;
  reportId: string;
  variantId: string;
  title?: string;
  subtitle?: string;
  footerSourceLine?: string;
  sections?: Array<{ heading: string; stat?: string; statLabel?: string; bullets: string[] }>;
  rasterize?: SvgRasterizer;
}): Promise<{ report: WhitePaperReport; plan: InfographicPlan }> {
  const { store, userId, reportId, variantId } = opts;
  const report = await store.getWhitePaperReport(userId, reportId);
  if (!report) throw new Error("White paper report not found");
  const variant = resolveInfographicVariant(report, variantId);
  if (!variant) throw new Error("Infographic variant not found");

  const planAssetId = variant.planAssetId || `infographic-plan-${variant.id}`;
  const planBlob = (await store.getWhitePaperAssetBlob(userId, reportId, planAssetId).catch(() => null))
    || (await store.getWhitePaperAssetBlob(userId, reportId, INFOGRAPHIC_PLAN_ASSET_ID).catch(() => null));
  if (!planBlob || !planBlob.data.byteLength) {
    throw new Error("Structured infographic plan not found for inline editing.");
  }
  const existingPlan = JSON.parse(planBlob.data.toString("utf8")) as InfographicPlan;
  const nextPlan: InfographicPlan = {
    ...existingPlan,
    ...(opts.title !== undefined && opts.title.trim() ? { title: opts.title.trim().slice(0, 120) } : {}),
    ...(opts.subtitle !== undefined ? { subtitle: opts.subtitle.trim().slice(0, 220) } : {}),
    ...(opts.footerSourceLine !== undefined ? { footerSourceLine: opts.footerSourceLine.trim().slice(0, 160) } : {}),
    ...(Array.isArray(opts.sections) && opts.sections.length > 0
      ? {
          sections: opts.sections.slice(0, 6).map((s, idx) => ({
            heading: String(s.heading || existingPlan.sections[idx]?.heading || `Section ${idx + 1}`).trim().slice(0, 80),
            ...(s.stat?.trim() ? { stat: s.stat.trim().slice(0, 28) } : {}),
            ...(s.statLabel?.trim() ? { statLabel: s.statLabel.trim().slice(0, 56) } : {}),
            bullets: (Array.isArray(s.bullets) ? s.bullets : []).map(b => String(b).trim().slice(0, 160)).filter(Boolean).slice(0, 5),
            visualCue: existingPlan.sections[idx]?.visualCue || "Structured card",
          })),
        }
      : {}),
  };

  const prefs = await store.getPreferences(userId).catch(() => null);
  const brandKit = prefs?.brandKit?.enabled ? sanitizeBrandKit(prefs.brandKit) : undefined;
  const palette = resolveInfographicPalette(variant.style, brandKit, variant.visualThemeId);
  const format: InfographicFormat = variant.format || (variant.orientation === "landscape" ? "landscape" : "portrait");
  const svgAssetId = variant.svgAssetId || `infographic-svg-${variant.id}`;
  const slug = slugifyTitle(nextPlan.title || report.title || "infographic").slice(0, 44);

  const primarySvg = composeHybridVectorInfographicSvg({
    plan: nextPlan,
    palette,
    format: format === "carousel" ? "portrait" : format,
  });

  const cardSvgs = format === "carousel" ? composeCarouselCardSvgs({ plan: nextPlan, palette }) : null;
  const previewSvg = cardSvgs?.[0] || primarySvg;
  const rasterize: SvgRasterizer = opts.rasterize ?? rasterizeSvgToPng;

  const { nextCarouselAssetIds, previewPng } = await STUDIO_RENDER_SEMAPHORE.withPermit(async () => {
    const carouselIds = cardSvgs
      ? await rasterizeAndSaveCarouselCards({
          store,
          userId,
          reportId,
          variantId: variant.id,
          slug,
          cardSvgs,
          rasterize,
        })
      : variant.carouselAssetIds;

    let renderedPreview: Buffer | null = null;
    try {
      const candidate = await rasterize(
        Buffer.from(previewSvg, "utf8"),
        format === "landscape" ? 1920 : 1440,
      );
      renderedPreview = candidate && candidate.byteLength > 0 ? candidate : null;
    } catch {
      renderedPreview = null;
    }

    return {
      nextCarouselAssetIds: carouselIds,
      previewPng: renderedPreview,
    };
  });

  await Promise.all([
    store.saveWhitePaperAssetBlob(userId, reportId, {
      assetId: planAssetId,
      fileName: `${planAssetId}.json`,
      mimeType: "application/json",
      data: Buffer.from(JSON.stringify(nextPlan, null, 2), "utf8"),
    }),
    store.saveWhitePaperAssetBlob(userId, reportId, {
      assetId: svgAssetId,
      fileName: `${slug}-infographic-${variant.visualThemeId}-${format}.svg`,
      mimeType: "image/svg+xml",
      data: Buffer.from(primarySvg, "utf8"),
    }),
    store.saveWhitePaperAssetBlob(userId, reportId, {
      assetId: variant.assetId,
      fileName: `${slug}-infographic-${variant.visualThemeId}-${format}.${previewPng ? "png" : "svg"}`,
      mimeType: previewPng ? "image/png" : "image/svg+xml",
      data: previewPng || Buffer.from(previewSvg, "utf8"),
    }),
  ]);

  const saved = (await store.updateWhitePaperReport(userId, reportId, latest => {
    const nextVariants = (latest.infographicVariants || []).map(v =>
      v.id === variant.id
        ? {
            ...v,
            title: nextPlan.title,
            caption: nextPlan.subtitle || v.caption,
            renderMode: "hybrid_vector" as const,
            svgAssetId,
            planAssetId,
            ...(nextCarouselAssetIds ? { carouselAssetIds: nextCarouselAssetIds } : {}),
          }
        : v,
    );
    return {
      ...latest,
      infographicTitle: latest.infographicAssetId === variant.assetId ? nextPlan.title : latest.infographicTitle,
      infographicCaption: latest.infographicAssetId === variant.assetId ? nextPlan.subtitle : latest.infographicCaption,
      infographicVariants: nextVariants,
      updatedAt: new Date().toISOString(),
    };
  })) || report;
  emitUserSyncEvent(userId, { type: "report_update", report: saved });
  return { report: saved, plan: nextPlan };
}

export { renderPublicInfographicHtml };

// ---- 7. Built-in Self-Tests (`tsx src/services/infographic-studio.ts`) -----

if (import.meta.url && process.argv[1] === fileURLToPath(import.meta.url)) {
  // 1. normalizeInfographicOrientation
  assert.equal(normalizeInfographicOrientation(undefined), "portrait");
  assert.equal(normalizeInfographicOrientation(""), "portrait");
  assert.equal(normalizeInfographicOrientation("portrait"), "portrait");
  assert.equal(normalizeInfographicOrientation("3:4"), "portrait");
  assert.equal(normalizeInfographicOrientation("landscape"), "landscape");
  assert.equal(normalizeInfographicOrientation("WIDE"), "landscape");
  assert.equal(normalizeInfographicOrientation("widescreen"), "landscape");
  assert.equal(normalizeInfographicOrientation("horizontal"), "landscape");
  assert.equal(normalizeInfographicOrientation("16:9"), "landscape");

  // 2. briefInfographicReportIdForItem
  const idShort = briefInfographicReportIdForItem("item_abc-123");
  assert.equal(idShort, "wp_info_item_abc-123");
  const idLong = briefInfographicReportIdForItem("a".repeat(120));
  assert.ok(idLong.startsWith("wp_info_"));
  assert.ok(idLong.length <= 64);

  // 3. Plan normalization + internal branding scrubbing + fallback sections
  const dirtyRawPlan = {
    title: "Global Grid Storage Surge 2026 [1] — Generated by Gemini",
    subtitle: "Utility-scale battery deployment jumped 68% in 2025 as LFP pack prices hit record lows.",
    orientation: "landscape",
    sections: [
      {
        heading: "Utility Deployments",
        stat: "68%",
        statLabel: "YoY Grid Capacity Growth",
        bullets: ["178 GWh commissioned worldwide [2]", "4-hour systems dominate peak shifting"],
        visualCue: "Rising column chart with clean battery glyph",
      },
      {
        heading: "Pack Cost Curve",
        stat: "$78/kWh",
        statLabel: "2026 LFP Turnkey Pack",
        bullets: ["Down 24% since 2024", "Enables sub-4-year payback"],
        visualCue: "Downward step-curve with price callout badge",
      },
    ],
    footerSourceLine: "Sources: IEA · BNEF · Generated with Nano Banana 3 & Gemini 4",
    imagePrompt: "Widescreen executive layout rendered by Nano Banana with crisp data cards.",
  };

  const normalizedLandscape = normalizeInfographicPlan(dirtyRawPlan, {
    title: "Global Grid Storage Surge 2026",
    abstract: "Grid-scale storage scaled rapidly across North America and Europe. Grid interconnection queues remain the chief bottleneck.",
    keyMetrics: [
      { label: "Global Additions", value: "178 GWh", note: "2025 record" },
      { label: "LFP Price", value: "$78/kWh", note: "turnkey benchmark" },
    ],
    markdown: [
      "## Grid Interconnection",
      "- Average wait times reach 38 months across major ISOs.",
      "## Regional Leaders",
      "- California and Texas account for 54% of US installations.",
    ].join("\n"),
    sources: [
      { title: "IEA Storage Outlook", uri: "https://www.iea.org/reports/grid-storage" },
      { title: "Reuters Energy", uri: "https://www.reuters.com/energy/batteries" },
    ],
    orientation: "landscape",
    style: "consulting",
  });

  assert.equal(normalizedLandscape.orientation, "landscape");
  assert.ok(normalizedLandscape.title.length <= 64);
  assert.ok(normalizedLandscape.subtitle.length <= 120);
  assert.ok(normalizedLandscape.sections.length >= 4 && normalizedLandscape.sections.length <= 6);
  assert.ok(!normalizedLandscape.footerSourceLine.toLowerCase().includes("nano banana"));
  assert.ok(!normalizedLandscape.footerSourceLine.toLowerCase().includes("gemini"));
  assert.ok(!normalizedLandscape.title.toLowerCase().includes("gemini"));
  assert.ok(!normalizedLandscape.imagePrompt.toLowerCase().includes("nano banana"));

  // 4. buildInfographicRenderPrompt — Portrait 3:4 vs Landscape 16:9 + BrandKit + Zero internal branding
  const portraitPlan = normalizeInfographicPlan(
    { ...dirtyRawPlan, orientation: "portrait" },
    {
      title: "Global Grid Storage Surge 2026",
      sources: [{ title: "IEA", uri: "https://www.iea.org/storage" }],
      orientation: "portrait",
      style: "editorial",
    },
  );
  const portraitPrompt = buildInfographicRenderPrompt(portraitPlan, "editorial");
  assert.ok(portraitPrompt.includes("3:4 vertical portrait"));
  assert.ok(portraitPrompt.includes("PORTRAIT POSTER LAYOUT"));
  assert.ok(portraitPrompt.includes("HEADER BANNER"));
  assert.ok(portraitPrompt.includes("HERO STAT STRIP"));
  assert.ok(portraitPrompt.includes("#B45309"));
  assert.ok(!portraitPrompt.toLowerCase().includes("nano banana"));
  assert.ok(!portraitPrompt.toLowerCase().includes("gemini"));

  const customBrandKit: BrandKit = {
    enabled: true,
    brandName: "Helios Energy Ventures",
    primaryHex: "#0B3D2E",
    secondaryHex: "#D97706",
    canvasHex: "#FFFFFF",
    fontPreset: "swiss",
  };
  const landscapeBrandPrompt = buildInfographicRenderPrompt(normalizedLandscape, "consulting", customBrandKit);
  assert.ok(landscapeBrandPrompt.includes("16:9 widescreen landscape"));
  assert.ok(landscapeBrandPrompt.includes("LANDSCAPE EXECUTIVE ONE-PAGER LAYOUT"));
  assert.ok(landscapeBrandPrompt.includes("Helios Energy Ventures"));
  assert.ok(landscapeBrandPrompt.includes("#0B3D2E"));
  assert.ok(landscapeBrandPrompt.includes("#D97706"));
  assert.ok(landscapeBrandPrompt.includes("Plus Jakarta Sans"));
  assert.ok(landscapeBrandPrompt.includes("68%"));
  assert.ok(landscapeBrandPrompt.includes("$78/kWh"));
  assert.ok(!landscapeBrandPrompt.toLowerCase().includes("nano banana"));
  assert.ok(!landscapeBrandPrompt.toLowerCase().includes("gemini"));
  assert.ok(!landscapeBrandPrompt.toLowerCase().includes("vertex ai"));

  // 5. Fallback plan when LLM returns null/invalid + topic mentioning Gemini is preserved in title while stripped from footer
  const fallbackPlan = normalizeInfographicPlan(null, {
    title: "Autonomous Delivery Systems",
    abstract: "Last-mile robotics cut urban fulfillment cost by 31% across pilot corridors.",
    keyMetrics: [{ label: "Cost Reduction", value: "31%", note: "urban pilots" }],
    orientation: "portrait",
    style: "minimalist",
  });
  assert.equal(fallbackPlan.orientation, "portrait");
  assert.ok(fallbackPlan.sections.length >= 4);
  assert.equal(fallbackPlan.sections[0].stat, "31%");
  assert.ok(!fallbackPlan.footerSourceLine.toLowerCase().includes("gemini"));

  const topicPlan = normalizeInfographicPlan(
    {
      title: "Gemini API Latency Benchmarks 2026",
      footerSourceLine: "Sources: Artificial Analysis · Generated by Gemini 4 & Nano Banana 3",
    },
    {
      title: "Gemini API Latency Benchmarks 2026",
      orientation: "landscape",
      style: "technical",
    },
  );
  assert.ok(topicPlan.title.includes("Gemini API Latency"), "legitimate subject topic should not be erased from headline");
  assert.ok(!topicPlan.footerSourceLine.toLowerCase().includes("gemini"), "footer must never mention Gemini");
  assert.ok(!topicPlan.footerSourceLine.toLowerCase().includes("nano banana"), "footer must never mention Nano Banana");

  // 6. Visual Themes (light & dark) — distinct palettes, BrandKit override, and dark-canvas prompts
  const swissPalette = resolveInfographicPalette("editorial", customBrandKit, "swiss_modernism");
  const blueprintPalette = resolveInfographicPalette("technical", customBrandKit, "vintage_blueprint");
  const eclipsePalette = resolveInfographicPalette("technical", customBrandKit, "eclipse_dark");
  const risoPalette = resolveInfographicPalette("editorial", customBrandKit, "risograph_print");

  // Explicit visualThemeId overrides enabled BrandKit so picking any theme visibly transforms the infographic
  assert.equal(swissPalette.visualThemeId, "swiss_modernism");
  assert.equal(swissPalette.isDark, false);
  assert.equal(swissPalette.accentHex, "#DC2626");
  assert.equal(swissPalette.brandName, undefined);

  assert.equal(blueprintPalette.visualThemeId, "vintage_blueprint");
  assert.equal(blueprintPalette.isDark, true);
  assert.equal(blueprintPalette.canvasHex, "#0B2545");
  assert.equal(blueprintPalette.inkHex, "#F0F9FF");
  assert.equal(blueprintPalette.accentHex, "#38BDF8");

  assert.equal(eclipsePalette.visualThemeId, "eclipse_dark");
  assert.equal(eclipsePalette.isDark, true);
  assert.equal(eclipsePalette.canvasHex, "#090A0D");
  assert.equal(eclipsePalette.inkHex, "#F7F8F8");
  assert.equal(eclipsePalette.accentHex, "#5E6AD2");

  assert.equal(risoPalette.visualThemeId, "risograph_print");
  assert.equal(risoPalette.isDark, false);
  assert.equal(risoPalette.canvasHex, "#F7F5EE");
  assert.equal(risoPalette.accentHex, "#E11D48");

  // Distinct palettes across all four themes
  assert.equal(
    new Set([swissPalette.accentHex, blueprintPalette.accentHex, eclipsePalette.accentHex, risoPalette.accentHex]).size,
    4,
  );
  assert.equal(
    new Set([swissPalette.canvasHex, blueprintPalette.canvasHex, eclipsePalette.canvasHex, risoPalette.canvasHex]).size,
    4,
  );

  // BrandKit still applies when no explicit visualThemeId is passed
  const brandOnlyPalette = resolveInfographicPalette("consulting", customBrandKit);
  assert.equal(brandOnlyPalette.visualThemeId, "brand_kit");
  assert.equal(brandOnlyPalette.brandName, "Helios Energy Ventures");
  assert.equal(brandOnlyPalette.primaryHex, "#0B3D2E");

  // Dark themes explicitly render on rich dark canvasHex + inkHex and NEVER instruct a white background
  const lightContaminatedPlan = normalizeInfographicPlan(
    {
      ...dirtyRawPlan,
      visualTheme: "Minimal graphic on pure white background with dark labels",
      imagePrompt: "Executive infographic laid out on a crisp white background with clean cards and bold headers.",
    },
    {
      title: "Global Grid Storage Surge 2026",
      orientation: "portrait",
      style: "technical",
      visualThemeId: "vintage_blueprint",
    },
  );
  assert.equal(lightContaminatedPlan.visualThemeId, "vintage_blueprint");
  assert.ok(!/white\s+(?:background|canvas|paper)/i.test(lightContaminatedPlan.visualTheme));
  assert.ok(!/white\s+(?:background|canvas|paper)/i.test(lightContaminatedPlan.imagePrompt));

  for (const darkId of [
    "vintage_blueprint",
    "compilers_canvas",
    "eclipse_dark",
    "cyber_galactic",
    "noir_monochrome",
    "vesper_luxe",
  ]) {
    const p = resolveInfographicPalette("technical", customBrandKit, darkId);
    assert.equal(p.isDark, true, `${darkId} must be dark`);
    const darkPrompt = buildInfographicRenderPrompt(lightContaminatedPlan, "technical", customBrandKit, darkId);
    assert.ok(darkPrompt.includes("DARK-CANVAS RENDERING REQUIREMENT"), `${darkId} must include dark-canvas directive`);
    assert.ok(darkPrompt.includes(p.canvasHex), `${darkId} prompt must include dark canvasHex ${p.canvasHex}`);
    assert.ok(darkPrompt.includes(p.inkHex), `${darkId} prompt must include high-contrast inkHex ${p.inkHex}`);
    assert.ok(!/white\s+(?:background|canvas|paper|backdrop)/i.test(darkPrompt), `${darkId} must never instruct a white background`);
    assert.ok(!/\bwhitespace\b/i.test(darkPrompt), `${darkId} should avoid 'whitespace' wording`);
  }

  const swissPrompt = buildInfographicRenderPrompt(portraitPlan, "minimalist", customBrandKit, "swiss_modernism");
  assert.ok(swissPrompt.includes("Swiss Modernism"));
  assert.ok(swissPrompt.includes("#DC2626"));
  assert.ok(!swissPrompt.includes("Helios Energy Ventures"), "explicit visual theme must override BrandKit");

  const risoPrompt = buildInfographicRenderPrompt(portraitPlan, "editorial", undefined, "risograph_print");
  assert.ok(risoPrompt.includes("Risograph Print"));
  assert.ok(risoPrompt.includes("#E11D48"));
  assert.ok(risoPrompt.includes("#F7F5EE"));

  // 7. Multi-variant preservation, legacy migration, cache-hit switching & deleteInfographicVariant
  void (async () => {
    const { InMemoryStore } = await import("./firebase");
    const store = new InMemoryStore();
    const userId = "test-user-variants";
    const actionItemId = "act_var_1";
    const reportId = "wp_var_1";
    const now = new Date().toISOString();

    await store.upsertActionItem({
      id: actionItemId,
      userId,
      sessionId: "sess_1",
      kind: "searchQuery",
      title: "Grid Storage Outlook",
      notes: "Infographic test",
      status: "completed",
      uncertain: false,
      explicitCommand: true,
      createdAt: now,
      updatedAt: now,
    });

    // Seed a legacy single-asset completed report (no infographicVariants array yet)
    const legacyReport: WhitePaperReport = {
      id: reportId,
      userId,
      actionItemId,
      query: "Grid Storage Outlook",
      title: "Grid Storage Outlook 2026",
      abstract: "Battery deployments surged 68%.",
      markdown: "## Storage\nUtility storage grew 68% in 2025 with 178 GWh added globally across key power markets.",
      sources: [],
      assets: [],
      style: "editorial",
      engine: "whitepaper",
      status: "completed",
      stageLabel: "Complete",
      progressPercent: 100,
      wordCount: 20,
      estimatedReadMinutes: 1,
      infographicStatus: "completed",
      infographicProgress: 100,
      infographicOrientation: "portrait",
      infographicStyle: "editorial",
      infographicAssetId: INFOGRAPHIC_ASSET_ID,
      infographicTitle: "Legacy Editorial Poster",
      infographicCaption: "First legacy render",
      infographicDriveUrl: "https://drive.google.com/file/d/legacy/view",
      createdAt: now,
      updatedAt: now,
    };
    await store.upsertWhitePaperReport(legacyReport);
    await store.saveWhitePaperAssetBlob(userId, reportId, {
      assetId: INFOGRAPHIC_ASSET_ID,
      fileName: "legacy.png",
      mimeType: "image/png",
      data: Buffer.from("legacy-png-bytes"),
    });

    // Legacy migration: appending a 2nd variant preserves "legacy-main" chronologically as variant 1
    const v2: InfographicVariant = {
      id: "var_blueprint2",
      assetId: "infographic-var_blueprint2",
      orientation: "landscape",
      style: "technical",
      visualThemeId: "vintage_blueprint",
      visualThemeName: "Vintage Blueprint",
      title: "Blueprint Storage Architecture",
      caption: "Cyanotype 16:9 variant",
      driveUrl: "https://drive.google.com/file/d/blueprint/view",
      createdAt: new Date(Date.now() + 1000).toISOString(),
    };
    const { nextVariants: twoVariants, droppedVariants: noneDropped } = appendInfographicVariant(legacyReport, v2);
    assert.equal(twoVariants.length, 2);
    assert.equal(noneDropped.length, 0);
    assert.equal(twoVariants[0].id, "legacy-main");
    assert.equal(twoVariants[0].assetId, INFOGRAPHIC_ASSET_ID);
    assert.equal(twoVariants[0].visualThemeId, "editorial_magazine");
    assert.equal(twoVariants[1].id, "var_blueprint2");
    assert.equal(twoVariants[1].visualThemeId, "vintage_blueprint");

    // Save 3 variants (legacy-main, var_blueprint2, var_eclipse3) and blobs
    const v3: InfographicVariant = {
      id: "var_eclipse3",
      assetId: "infographic-var_eclipse3",
      orientation: "portrait",
      style: "technical",
      visualThemeId: "eclipse_dark",
      visualThemeName: "Eclipse Dark",
      title: "Eclipse Dark Storage Poster",
      caption: "Obsidian dark variant",
      createdAt: new Date(Date.now() + 2000).toISOString(),
    };
    await store.saveWhitePaperAssetBlob(userId, reportId, {
      assetId: v2.assetId,
      fileName: "blueprint.png",
      mimeType: "image/png",
      data: Buffer.from("blueprint-png"),
    });
    await store.saveWhitePaperAssetBlob(userId, reportId, {
      assetId: v3.assetId,
      fileName: "eclipse.png",
      mimeType: "image/png",
      data: Buffer.from("eclipse-png"),
    });
    await store.saveWhitePaperAssetBlob(userId, reportId, {
      assetId: `infographic-plan-${v3.id}`,
      fileName: `infographic-plan-${v3.id}.json`,
      mimeType: "application/json",
      data: Buffer.from("{}"),
    });

    const threeVariantReport = await store.upsertWhitePaperReport({
      ...legacyReport,
      infographicAssetId: v3.assetId,
      infographicThemeId: v3.visualThemeId,
      infographicOrientation: v3.orientation,
      infographicStyle: v3.style,
      infographicTitle: v3.title,
      infographicCaption: v3.caption,
      infographicDriveUrl: undefined,
      infographicVariants: [...twoVariants, v3],
    });

    // Verify 12-variant cap drops oldest variants
    let cappedReport: WhitePaperReport = { ...threeVariantReport };
    for (let i = 4; i <= 14; i++) {
      const { nextVariants } = appendInfographicVariant(cappedReport, {
        id: `var_extra_${i}`,
        assetId: `infographic-var_extra_${i}`,
        orientation: "portrait",
        style: "editorial",
        visualThemeId: "swiss_modernism",
        visualThemeName: "Swiss Modernism",
        title: `Variant ${i}`,
        createdAt: now,
      });
      cappedReport = { ...cappedReport, infographicVariants: nextVariants };
    }
    assert.equal(cappedReport.infographicVariants?.length, MAX_INFOGRAPHIC_VARIANTS);
    assert.equal(cappedReport.infographicVariants?.[0].id, "var_eclipse3");
    assert.equal(cappedReport.infographicVariants?.[11].id, "var_extra_14");

    // Switching to an existing matching variant via startWhitePaperInfographic returns immediately without re-rendering
    // and probes existence via openWhitePaperAssetStream without downloading full blob bytes (PERF-1).
    let infoBlobReads = 0;
    let infoStreamProbes = 0;
    const spiedInfoStore: DataStore = Object.assign(Object.create(Object.getPrototypeOf(store)), store, {
      getWhitePaperAssetBlob: async (uid: string, rid: string, aid: string) => {
        infoBlobReads++;
        return store.getWhitePaperAssetBlob(uid, rid, aid);
      },
      openWhitePaperAssetStream: async (uid: string, rid: string, aid: string) => {
        infoStreamProbes++;
        return store.openWhitePaperAssetStream(uid, rid, aid);
      },
    });
    const switchedToBlueprint = await startWhitePaperInfographic({
      store: spiedInfoStore,
      userId,
      reportId,
      orientation: "landscape",
      visualTheme: "vintage_blueprint",
    });
    assert.equal(infoStreamProbes, 1, "Infographic cache-hit probe must use openWhitePaperAssetStream");
    assert.equal(infoBlobReads, 0, "Infographic cache-hit probe must NOT call getWhitePaperAssetBlob");
    assert.equal(switchedToBlueprint.infographicStatus, "completed");
    assert.equal(switchedToBlueprint.infographicAssetId, v2.assetId);
    assert.equal(switchedToBlueprint.infographicThemeId, "vintage_blueprint");
    assert.equal(switchedToBlueprint.infographicDriveUrl, v2.driveUrl);
    assert.equal(switchedToBlueprint.infographicVariants?.length, 3);

    // Switch back to v3 so v3 is active, then delete active v3 -> should switch active to v2!
    await store.upsertWhitePaperReport({
      ...switchedToBlueprint,
      infographicAssetId: v3.assetId,
      infographicThemeId: v3.visualThemeId,
      infographicOrientation: v3.orientation,
      infographicTitle: v3.title,
    });
    const afterDeleteActive = await deleteInfographicVariant({
      store,
      userId,
      reportId,
      variantId: v3.id,
    });
    assert.equal(afterDeleteActive.infographicVariants?.length, 2);
    assert.equal(afterDeleteActive.infographicAssetId, v2.assetId);
    assert.equal(afterDeleteActive.infographicThemeId, "vintage_blueprint");
    assert.equal(afterDeleteActive.infographicOrientation, "landscape");
    assert.equal(afterDeleteActive.infographicTitle, v2.title);
    assert.equal(afterDeleteActive.infographicDriveUrl, v2.driveUrl);
    assert.equal(await store.getWhitePaperAssetBlob(userId, reportId, v3.assetId), null);
    assert.equal(await store.getWhitePaperAssetBlob(userId, reportId, `infographic-plan-${v3.id}`), null);
    const actionAfter2 = await store.getActionItem(userId, actionItemId);
    assert.equal(actionAfter2?.infographicVariantCount, 2);

    // Delete non-active legacy-main -> v2 stays active, count drops to 1
    const afterDeleteLegacy = await deleteInfographicVariant({
      store,
      userId,
      reportId,
      variantId: "legacy-main",
    });
    assert.equal(afterDeleteLegacy.infographicVariants?.length, 1);
    assert.equal(afterDeleteLegacy.infographicAssetId, v2.assetId);
    assert.equal(await store.getWhitePaperAssetBlob(userId, reportId, INFOGRAPHIC_ASSET_ID), null);
    const actionAfter1 = await store.getActionItem(userId, actionItemId);
    assert.equal(actionAfter1?.infographicVariantCount, 1);

    // Delete final remaining variant v2 -> clears infographicStatus & infographicAssetId, count drops to 0
    const afterDeleteAll = await deleteInfographicVariant({
      store,
      userId,
      reportId,
      variantId: v2.id,
    });
    assert.equal(afterDeleteAll.infographicVariants?.length, 0);
    assert.equal(afterDeleteAll.infographicAssetId, undefined);
    assert.equal(afterDeleteAll.infographicStatus, undefined);
    assert.equal(afterDeleteAll.infographicThemeId, undefined);
    const actionAfter0 = await store.getActionItem(userId, actionItemId);
    assert.equal(actionAfter0?.infographicVariantCount, 0);

    // Direct delete of "legacy-main" on an unmigrated legacy report clears active fields & blobs (including INFOGRAPHIC_PLAN_ASSET_ID)
    const unmigratedId = "wp_legacy_direct_del";
    await store.upsertWhitePaperReport({ ...legacyReport, id: unmigratedId, infographicVariants: undefined });
    await store.saveWhitePaperAssetBlob(userId, unmigratedId, {
      assetId: INFOGRAPHIC_ASSET_ID,
      fileName: "legacy-direct.png",
      mimeType: "image/png",
      data: Buffer.from("legacy-direct"),
    });
    await store.saveWhitePaperAssetBlob(userId, unmigratedId, {
      assetId: INFOGRAPHIC_PLAN_ASSET_ID,
      fileName: "infographic-plan.json",
      mimeType: "application/json",
      data: Buffer.from("{}"),
    });
    const afterDirectLegacyDel = await deleteInfographicVariant({
      store,
      userId,
      reportId: unmigratedId,
      variantId: "legacy-main",
    });
    assert.equal(afterDirectLegacyDel.infographicVariants?.length, 0);
    assert.equal(afterDirectLegacyDel.infographicAssetId, undefined);
    assert.equal(afterDirectLegacyDel.infographicStatus, undefined);
    assert.equal(await store.getWhitePaperAssetBlob(userId, unmigratedId, INFOGRAPHIC_ASSET_ID), null);
    assert.equal(await store.getWhitePaperAssetBlob(userId, unmigratedId, INFOGRAPHIC_PLAN_ASSET_ID), null);

    // 7b. Transactional deleteInfographicVariant guarantees (REL-1)
    {
      const wrapStore = (ov: Partial<Pick<DataStore, "getWhitePaperReport" | "updateWhitePaperReport" | "upsertWhitePaperReport" | "deleteWhitePaperAssetBlob">>): DataStore =>
        new Proxy(store, { get: (t, p, r) => (p in ov ? ov[p as keyof typeof ov] : typeof Reflect.get(t, p, r) === "function" ? Reflect.get(t, p, r).bind(t) : Reflect.get(t, p, r)) });
      const seedBlobs = (rid: string, ids: string[]) => Promise.all(ids.map(assetId =>
        store.saveWhitePaperAssetBlob(userId, rid, { assetId, fileName: `${assetId}.bin`, mimeType: "application/octet-stream", data: Buffer.from(assetId) }),
      ));
      const hasBlobs = (rid: string, ids: string[]) => Promise.all(ids.map(async id => (await store.getWhitePaperAssetBlob(userId, rid, id)) !== null));
      const mkInfo = (id: string, over: Partial<InfographicVariant> = {}): InfographicVariant => ({
        id, assetId: `infographic-${id}`, planAssetId: `infographic-plan-${id}`, svgAssetId: `infographic-svg-${id}`,
        carouselAssetIds: [`infographic-card-${id}-1`], orientation: "portrait", style: "editorial",
        visualThemeId: "editorial_magazine", visualThemeName: "Editorial Magazine", title: `Title ${id}`, createdAt: now, ...over,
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
        const iFail = mkInfo("info_1", { driveUrl: "https://drive.google.com/info1" });
        const failIds = [iFail.assetId, iFail.planAssetId!, iFail.svgAssetId!, ...iFail.carouselAssetIds!];
        await store.upsertActionItem(mkAct("act_i_fail", "wp_i_fail", { infographicStatus: "completed", infographicProgress: 100, infographicOrientation: "portrait", infographicDriveUrl: iFail.driveUrl, infographicVariantCount: 1 }));
        await seedBlobs("wp_i_fail", failIds);
        await store.upsertWhitePaperReport({ ...legacyReport, id: "wp_i_fail", actionItemId: "act_i_fail", infographicStatus: "completed", infographicProgress: 100, infographicAssetId: iFail.assetId, infographicVariants: [iFail] });
        let failGets = 0;
        const failDels: string[] = [];
        syncEvents.length = 0;
        const failStore = wrapStore({
          async getWhitePaperReport(uid, rid) { failGets++; return store.getWhitePaperReport(uid, rid); },
          async updateWhitePaperReport(uid, rid, mutator) { const cur = await store.getWhitePaperReport(uid, rid); if (cur) mutator(cur); throw new Error("ABORTED: transient tx error"); },
          async deleteWhitePaperAssetBlob(uid, rid, aid) { failDels.push(aid); return store.deleteWhitePaperAssetBlob(uid, rid, aid); },
        });
        await assert.rejects(() => deleteInfographicVariant({ store: failStore, userId, reportId: "wp_i_fail", variantId: "info_1" }), /ABORTED: transient tx error/);
        assert.deepEqual([failGets, failDels.length, syncEvents.length], [0, 0, 0]);
        assert.deepEqual(await hasBlobs("wp_i_fail", failIds), [true, true, true, true]);
        assert.equal((await store.getWhitePaperReport(userId, "wp_i_fail"))?.infographicVariants?.length, 1);
        assert.equal((await store.getActionItem(userId, "act_i_fail"))?.infographicVariantCount, 1);

        // (b) Concurrently deleted report (null commit): rejects /not found/i, 0 upserts/deletes/events, preserves blobs/action
        const iMid = mkInfo("info_mid");
        const midIds = [iMid.assetId, iMid.planAssetId!, iMid.svgAssetId!, ...iMid.carouselAssetIds!];
        await store.upsertActionItem(mkAct("act_i_null", "wp_i_null_mid", { infographicStatus: "completed", infographicVariantCount: 1 }));
        await seedBlobs("wp_i_null_missing", ["orphan-info-png"]);
        await seedBlobs("wp_i_null_mid", midIds);
        await store.upsertWhitePaperReport({ ...legacyReport, id: "wp_i_null_mid", actionItemId: "act_i_null", infographicStatus: "completed", infographicAssetId: iMid.assetId, infographicVariants: [iMid] });
        let nullUpserts = 0;
        const nullDels: string[] = [];
        syncEvents.length = 0;
        const nullStore = wrapStore({
          async updateWhitePaperReport(uid, rid, mutator) { const cur = await store.getWhitePaperReport(uid, rid); if (cur) mutator(cur); return null; },
          async upsertWhitePaperReport(rep) { nullUpserts++; return store.upsertWhitePaperReport(rep); },
          async deleteWhitePaperAssetBlob(uid, rid, aid) { nullDels.push(aid); return store.deleteWhitePaperAssetBlob(uid, rid, aid); },
        });
        await assert.rejects(() => deleteInfographicVariant({ store: nullStore, userId, reportId: "wp_i_null_missing", variantId: "info_1" }), /not found/i);
        await assert.rejects(() => deleteInfographicVariant({ store: nullStore, userId, reportId: "wp_i_null_mid", variantId: "info_mid" }), /not found/i);
        assert.deepEqual([nullUpserts, nullDels.length, syncEvents.length, await store.getWhitePaperReport(userId, "wp_i_null_missing")], [0, 0, 0, null]);
        assert.equal((await store.getActionItem(userId, "act_i_null"))?.infographicVariantCount, 1);
        assert.deepEqual([...await hasBlobs("wp_i_null_missing", ["orphan-info-png"]), ...await hasBlobs("wp_i_null_mid", midIds)], [true, true, true, true, true]);

        // (c1) Concurrent target removal throws /variant not found/i with 0 blob deletes and 0 events
        const iGone = mkInfo("info_gone"), iKeep = mkInfo("info_keep");
        await seedBlobs("wp_i_gone", [iGone.assetId, iGone.planAssetId!, iGone.svgAssetId!, iKeep.assetId]);
        await store.upsertWhitePaperReport({ ...legacyReport, id: "wp_i_gone", actionItemId: "", infographicStatus: "completed", infographicAssetId: iKeep.assetId, infographicVariants: [iGone, iKeep] });
        const goneDels: string[] = [];
        let injGone = false;
        syncEvents.length = 0;
        const concGoneStore = wrapStore({
          async updateWhitePaperReport(uid, rid, mutator) {
            if (!injGone && rid === "wp_i_gone") {
              injGone = true;
              await store.updateWhitePaperReport(uid, rid, cur => ({ ...cur, infographicVariants: (cur.infographicVariants || []).filter(v => v.id !== "info_gone") }));
            }
            return store.updateWhitePaperReport(uid, rid, mutator);
          },
          async deleteWhitePaperAssetBlob(uid, rid, aid) { goneDels.push(aid); return store.deleteWhitePaperAssetBlob(uid, rid, aid); },
        });
        await assert.rejects(() => deleteInfographicVariant({ store: concGoneStore, userId, reportId: "wp_i_gone", variantId: "info_gone" }), /variant not found/i);
        assert.deepEqual([goneDels.length, syncEvents.length], [0, 0]);
        assert.deepEqual(await hasBlobs("wp_i_gone", [iGone.assetId, iGone.planAssetId!, iGone.svgAssetId!, iKeep.assetId]), [true, true, true, true]);

        // (c2) Concurrent sibling append before deleting legacy-main preserves INFOGRAPHIC_PLAN_ASSET_ID & new sibling
        const iSib = mkInfo("info_sib", { orientation: "landscape", driveUrl: "https://drive.google.com/info-sib" });
        const sibBlobs = [INFOGRAPHIC_ASSET_ID, "infographic-plan-legacy-main", INFOGRAPHIC_PLAN_ASSET_ID, iSib.assetId, iSib.planAssetId!, iSib.svgAssetId!, ...iSib.carouselAssetIds!];
        await store.upsertActionItem(mkAct("act_i_sib", "wp_i_sib", { infographicStatus: "completed", infographicVariantCount: 1 }));
        await seedBlobs("wp_i_sib", sibBlobs);
        await store.upsertWhitePaperReport({ ...legacyReport, id: "wp_i_sib", actionItemId: "act_i_sib", infographicStatus: "completed", infographicAssetId: INFOGRAPHIC_ASSET_ID, infographicVariants: undefined });
        let injSib = false;
        const concSibStore = wrapStore({
          async updateWhitePaperReport(uid, rid, mutator) {
            if (!injSib && rid === "wp_i_sib") {
              injSib = true;
              await store.updateWhitePaperReport(uid, rid, cur => ({ ...cur, infographicVariants: appendInfographicVariant(cur, iSib).nextVariants }));
            }
            return store.updateWhitePaperReport(uid, rid, mutator);
          },
        });
        const afterSib = await deleteInfographicVariant({ store: concSibStore, userId, reportId: "wp_i_sib", variantId: "legacy-main" });
        assert.deepEqual([afterSib.infographicVariants?.map(v => v.id), afterSib.infographicAssetId, afterSib.infographicStatus], [["info_sib"], iSib.assetId, "completed"]);
        assert.deepEqual(await hasBlobs("wp_i_sib", sibBlobs), [false, false, true, true, true, true, true]);
        const actSib = await store.getActionItem(userId, "act_i_sib");
        assert.deepEqual([actSib?.infographicVariantCount, actSib?.infographicOrientation, actSib?.infographicDriveUrl], [1, "landscape", iSib.driveUrl]);

        // (c3) Retained-asset filtering protects blobs referenced by remaining variants, saved.assets, and saved.userSources
        const iSDel = mkInfo("info_sdel", { assetId: "shared-i-src-png", planAssetId: "shared-i-rem-plan", svgAssetId: "shared-i-asset-svg", carouselAssetIds: ["shared-i-rem-card", "info-sdel-unique-card"] });
        const iSRem = mkInfo("info_srem", { assetId: "info-srem-png", planAssetId: "shared-i-rem-plan", svgAssetId: "info-srem-svg", carouselAssetIds: ["shared-i-rem-card"] });
        await seedBlobs("wp_i_shared", ["shared-i-src-png", "shared-i-rem-plan", "shared-i-asset-svg", "shared-i-rem-card", "info-sdel-unique-card", "infographic-plan-info_sdel", "info-srem-png", "info-srem-svg"]);
        await store.upsertWhitePaperReport({
          ...legacyReport, id: "wp_i_shared", actionItemId: "", infographicStatus: "completed", infographicAssetId: iSRem.assetId, infographicVariants: [iSDel, iSRem],
          assets: [{ id: "shared-i-asset-svg", kind: "diagram", title: "Diag", caption: "C", fileName: "d.svg", mimeType: "image/svg+xml", createdAt: now }],
          userSources: [{ id: "src_i1", kind: "image", title: "Src", summary: "S", extractedExcerpt: "E", wordCount: 5, blobAssetId: "shared-i-src-png", addedAt: now }],
        });
        await deleteInfographicVariant({ store, userId, reportId: "wp_i_shared", variantId: "info_sdel" });
        assert.deepEqual(await hasBlobs("wp_i_shared", ["shared-i-src-png", "shared-i-rem-plan", "shared-i-asset-svg", "shared-i-rem-card", "info-sdel-unique-card", "infographic-plan-info_sdel", "info-srem-png"]), [true, true, true, true, false, false, true]);

        // (d) 2-attempt Firestore tx retry resets candidateBlobs (incl. INFOGRAPHIC_PLAN_ASSET_ID) & actionPatch
        const iA1 = mkInfo("legacy-main", { assetId: INFOGRAPHIC_ASSET_ID, planAssetId: undefined, svgAssetId: "ir-svg-a1", carouselAssetIds: ["ir-card-a1"], orientation: "portrait", driveUrl: "https://drive.google.com/info-a1" });
        const iA2 = mkInfo("legacy-main", { assetId: INFOGRAPHIC_ASSET_ID, planAssetId: undefined, svgAssetId: "ir-svg-a2", carouselAssetIds: ["ir-card-a2"], orientation: "portrait" });
        const iKeep2 = mkInfo("info_keep_a2", { orientation: "landscape", driveUrl: "https://drive.google.com/info-keep-a2" });
        await store.upsertActionItem(mkAct("act_i_retry", "wp_i_retry", { infographicStatus: "completed", infographicProgress: 100, infographicOrientation: "portrait", infographicDriveUrl: iA1.driveUrl, infographicVariantCount: 1 }));
        await seedBlobs("wp_i_retry", [INFOGRAPHIC_ASSET_ID, "infographic-plan-legacy-main", INFOGRAPHIC_PLAN_ASSET_ID, "ir-svg-a1", "ir-card-a1", "ir-svg-a2", "ir-card-a2", iKeep2.assetId, iKeep2.planAssetId!]);
        await store.upsertWhitePaperReport({ ...legacyReport, id: "wp_i_retry", actionItemId: "act_i_retry", infographicStatus: "completed", infographicProgress: 100, infographicAssetId: INFOGRAPHIC_ASSET_ID, infographicVariants: [iA1] });
        const retryDels: string[] = [];
        syncEvents.length = 0;
        const retryStore = wrapStore({
          async updateWhitePaperReport(uid, rid, mutator) {
            const snap1 = await store.getWhitePaperReport(uid, rid);
            assert.ok(snap1);
            mutator(snap1); // aborted attempt 1 sees [legacy-main] (length 1 -> queues INFOGRAPHIC_PLAN_ASSET_ID + a1 blobs + last-variant clear)
            await store.updateWhitePaperReport(uid, rid, cur => ({ ...cur, infographicAssetId: INFOGRAPHIC_ASSET_ID, infographicVariants: [iA2, iKeep2] }));
            return store.updateWhitePaperReport(uid, rid, mutator); // committed attempt 2 preserves INFOGRAPHIC_PLAN_ASSET_ID & a1 blobs, mirrors iKeep2
          },
          async deleteWhitePaperAssetBlob(uid, rid, aid) { retryDels.push(aid); return store.deleteWhitePaperAssetBlob(uid, rid, aid); },
        });
        const afterRetry = await deleteInfographicVariant({ store: retryStore, userId, reportId: "wp_i_retry", variantId: "legacy-main" });
        assert.deepEqual([afterRetry.infographicVariants?.map(v => v.id), afterRetry.infographicAssetId], [["info_keep_a2"], iKeep2.assetId]);
        assert.deepEqual([...retryDels].sort(), [INFOGRAPHIC_ASSET_ID, "infographic-plan-legacy-main", "ir-card-a2", "ir-svg-a2"].sort());
        assert.deepEqual(await hasBlobs("wp_i_retry", [INFOGRAPHIC_ASSET_ID, "infographic-plan-legacy-main", INFOGRAPHIC_PLAN_ASSET_ID, "ir-svg-a1", "ir-card-a1", "ir-svg-a2", "ir-card-a2", iKeep2.assetId]), [false, false, true, true, true, false, false, true]);
        const actRetry = await store.getActionItem(userId, "act_i_retry");
        assert.deepEqual([actRetry?.infographicStatus, actRetry?.infographicProgress, actRetry?.infographicOrientation, actRetry?.infographicDriveUrl, actRetry?.infographicVariantCount], ["completed", 100, "landscape", "https://drive.google.com/info-keep-a2", 1]);
        assert.ok(syncEvents.some(e => e.type === "report_update" && e.id === "wp_i_retry"));
      } finally {
        unsubSync();
      }
    }

    // 8. Bounded carousel SVG rasterization helper (MAX_CAROUSEL_RASTER_CONCURRENCY = 2),
    // deterministic 1..8 ordering under out-of-order completion, null/reject SVG fallback,
    // and sequential post-card preview rasterization
    assert.equal(MAX_CAROUSEL_RASTER_CONCURRENCY, 2);
    const carouselReportId = "wp_carousel_bounded";
    const eightCardSvgs = Array.from(
      { length: 8 },
      (_, idx) => `<svg xmlns="http://www.w3.org/2000/svg" data-card="${idx + 1}"><text>Card ${idx + 1}</text></svg>`,
    );
    let helperInFlight = 0;
    let helperPeakInFlight = 0;
    let helperCardsDone = 0;
    let helperPreviewCardsDoneAtStart = -1;
    let helperPreviewInFlightAtStart = -1;
    const helperFinishOrder: number[] = [];
    const helperWidths: number[] = [];
    const mockHelperRasterizer: SvgRasterizer = async (svgBuffer, widthPx) => {
      helperInFlight++;
      helperPeakInFlight = Math.max(helperPeakInFlight, helperInFlight);
      helperWidths.push(widthPx ?? -1);
      try {
        if (widthPx === 1440) {
          helperPreviewCardsDoneAtStart = helperCardsDone;
          helperPreviewInFlightAtStart = helperInFlight;
          await new Promise(resolve => setTimeout(resolve, 6));
          return Buffer.from("preview-1440-bytes");
        }
        const raw = svgBuffer.toString("utf8");
        const m = raw.match(/data-card="(\d+)"/);
        const cardNum = m ? Number(m[1]) : 0;
        // Card 1 intentionally takes longer than cards 2-8 so cards finish out of order
        await new Promise(resolve => setTimeout(resolve, cardNum === 1 ? 45 : 5));
        helperFinishOrder.push(cardNum);
        if (cardNum === 4) return null;
        if (cardNum === 6) throw new Error("simulated rsvg-convert failure on card 6");
        return Buffer.from(`png-card-${cardNum}`);
      } finally {
        if (widthPx === 1080) helperCardsDone++;
        helperInFlight--;
      }
    };

    const boundedCardIds = await rasterizeAndSaveCarouselCards({
      store,
      userId,
      reportId: carouselReportId,
      variantId: "var_car_bound",
      slug: "carousel-bound",
      cardSvgs: eightCardSvgs,
      rasterize: mockHelperRasterizer,
    });
    const sequentialPreviewPng = await mockHelperRasterizer(Buffer.from(eightCardSvgs[0], "utf8"), 1440);

    assert.equal(helperInFlight, 0, "all bounded card + preview rasterizations must complete cleanly");
    assert.equal(
      helperPeakInFlight,
      MAX_CAROUSEL_RASTER_CONCURRENCY,
      "bounded carousel helper must use up to 2 concurrent workers and never exceed 2",
    );
    assert.ok(
      helperFinishOrder.indexOf(1) > 0,
      "card 1 must finish after faster sibling cards to verify out-of-order completion handling",
    );
    assert.equal(helperPreviewCardsDoneAtStart, 8, "preview rasterization must wait until all 8 cards finish");
    assert.equal(helperPreviewInFlightAtStart, 1, "preview must not overlap with carousel card workers");
    assert.deepEqual(helperWidths, [1080, 1080, 1080, 1080, 1080, 1080, 1080, 1080, 1440]);
    assert.equal(sequentialPreviewPng?.toString("utf8"), "preview-1440-bytes");
    assert.deepEqual(
      boundedCardIds,
      Array.from({ length: 8 }, (_, idx) => `infographic-card-var_car_bound-${idx + 1}`),
      "carouselAssetIds must preserve strict 1..8 ordering",
    );
    for (let cardNum = 1; cardNum <= 8; cardNum++) {
      const savedCard = await store.getWhitePaperAssetBlob(
        userId,
        carouselReportId,
        `infographic-card-var_car_bound-${cardNum}`,
      );
      assert.ok(savedCard, `card ${cardNum} blob must be persisted`);
      if (cardNum === 4 || cardNum === 6) {
        assert.equal(savedCard.mimeType, "image/svg+xml", `failed card ${cardNum} must fall back to image/svg+xml`);
        assert.equal(savedCard.fileName, `carousel-bound-card-${cardNum}.svg`);
        assert.equal(savedCard.data.toString("utf8"), eightCardSvgs[cardNum - 1]);
      } else {
        assert.equal(savedCard.mimeType, "image/png", `sibling card ${cardNum} must save as image/png`);
        assert.equal(savedCard.fileName, `carousel-bound-card-${cardNum}.png`);
        assert.equal(savedCard.data.toString("utf8"), `png-card-${cardNum}`);
      }
    }

    // 9. patchInfographicVariantText gates carousel + preview rasterization on STUDIO_RENDER_SEMAPHORE,
    // bounds concurrency <= 2, runs preview strictly after cards, and helper is non-reentrant under a 1-permit semaphore
    const { AsyncSemaphore } = await import("../utils/resilience");
    const withDeadlockGuard = async <T>(label: string, fn: () => Promise<T>, timeoutMs = 2_000): Promise<T> => {
      let timer: ReturnType<typeof setTimeout> | undefined;
      try {
        return await Promise.race([
          fn(),
          new Promise<never>((_, reject) => {
            timer = setTimeout(
              () => reject(new Error(`${label} timed out after ${timeoutMs}ms (possible semaphore deadlock)`)),
              timeoutMs,
            );
          }),
        ]);
      } finally {
        if (timer !== undefined) clearTimeout(timer);
      }
    };

    const patchReportId = "wp_patch_carousel_sem";
    const patchVariantId = "var_car_patch";
    const patchVariant: InfographicVariant = {
      id: patchVariantId,
      assetId: `infographic-${patchVariantId}`,
      orientation: "portrait",
      format: "carousel",
      renderMode: "hybrid_vector",
      svgAssetId: `infographic-svg-${patchVariantId}`,
      planAssetId: `infographic-plan-${patchVariantId}`,
      carouselAssetIds: Array.from({ length: 8 }, (_, idx) => `infographic-card-${patchVariantId}-${idx + 1}`),
      style: "editorial",
      visualThemeId: "swiss_modernism",
      visualThemeName: "Swiss Modernism",
      title: "Initial Carousel Title",
      caption: "Initial carousel subtitle",
      createdAt: now,
    };
    const sixSectionPlan: InfographicPlan = {
      title: "Initial Carousel Title",
      subtitle: "Initial carousel subtitle",
      orientation: "portrait",
      visualTheme: "Swiss Modernism",
      visualThemeId: "swiss_modernism",
      sections: Array.from({ length: 6 }, (_, idx) => ({
        heading: `Storage Pillar ${idx + 1}`,
        stat: `${20 + idx * 10}%`,
        statLabel: `Metric ${idx + 1}`,
        bullets: [`Key finding ${idx + 1}A`, `Key finding ${idx + 1}B`],
        visualCue: `Chart cue ${idx + 1}`,
      })),
      footerSourceLine: "Sources: IEA 2026",
      imagePrompt: "Swiss Modernism carousel layout",
    };
    await store.upsertWhitePaperReport({
      ...legacyReport,
      id: patchReportId,
      infographicAssetId: patchVariant.assetId,
      infographicThemeId: patchVariant.visualThemeId,
      infographicOrientation: patchVariant.orientation,
      infographicStyle: patchVariant.style,
      infographicTitle: patchVariant.title,
      infographicCaption: patchVariant.caption,
      infographicVariants: [patchVariant],
    });
    await store.saveWhitePaperAssetBlob(userId, patchReportId, {
      assetId: patchVariant.planAssetId!,
      fileName: `${patchVariant.planAssetId}.json`,
      mimeType: "application/json",
      data: Buffer.from(JSON.stringify(sixSectionPlan, null, 2), "utf8"),
    });

    const semMax = STUDIO_RENDER_SEMAPHORE.stats().maxConcurrent;
    const heldPermits: Array<() => void> = [];
    for (let i = 0; i < semMax; i++) {
      heldPermits.push(await STUDIO_RENDER_SEMAPHORE.acquire());
    }

    let patchRasterStarts = 0;
    let patchInFlight = 0;
    let patchPeakInFlight = 0;
    let patchCardCalls = 0;
    let patchCardsCompleted = 0;
    let patchPreviewCardsDoneAtStart = -1;
    let patchPreviewInFlightAtStart = -1;
    let patchPreviewWidth = -1;
    const mockPatchRasterizer: SvgRasterizer = async (_svgBuffer, widthPx) => {
      patchRasterStarts++;
      patchInFlight++;
      patchPeakInFlight = Math.max(patchPeakInFlight, patchInFlight);
      try {
        if (widthPx === 1080) {
          const cardCallIdx = ++patchCardCalls;
          await new Promise(resolve => setTimeout(resolve, cardCallIdx === 1 ? 35 : 4));
          if (cardCallIdx === 3) throw new Error("simulated patch card 3 reject");
          if (cardCallIdx === 5) return null;
          return Buffer.from(`patched-card-${cardCallIdx}`);
        }
        patchPreviewWidth = widthPx ?? -1;
        patchPreviewCardsDoneAtStart = patchCardsCompleted;
        patchPreviewInFlightAtStart = patchInFlight;
        await new Promise(resolve => setTimeout(resolve, 8));
        return Buffer.from("patched-preview-1440");
      } finally {
        if (widthPx === 1080) patchCardsCompleted++;
        patchInFlight--;
      }
    };

    let patchResult: { report: WhitePaperReport; plan: InfographicPlan };
    try {
      const patchPromise = patchInfographicVariantText({
        store,
        userId,
        reportId: patchReportId,
        variantId: patchVariantId,
        title: "Updated Grid Carousel 2027",
        subtitle: "Bounded semaphore subtitle",
        footerSourceLine: "Sources: IEA · BNEF 2027",
        rasterize: mockPatchRasterizer,
      });

      // While all STUDIO_RENDER_SEMAPHORE permits are held, no rasterization may begin
      await new Promise(resolve => setTimeout(resolve, 25));
      assert.equal(
        patchRasterStarts,
        0,
        "patchInfographicVariantText must wait for STUDIO_RENDER_SEMAPHORE before starting rasterization",
      );
      assert.ok(
        STUDIO_RENDER_SEMAPHORE.stats().queued >= 1,
        "patchInfographicVariantText must be queued on STUDIO_RENDER_SEMAPHORE while permits are exhausted",
      );

      // Release one held permit so patchInfographicVariantText proceeds
      heldPermits.pop()!();
      patchResult = await withDeadlockGuard("patchInfographicVariantText", () => patchPromise);
    } finally {
      while (heldPermits.length > 0) {
        heldPermits.pop()!();
      }
    }

    assert.equal(patchRasterStarts, 9, "6-section carousel edit must rasterize 8 cards + 1 preview");
    assert.equal(patchPeakInFlight, 2, "patchInfographicVariantText peak concurrency must stay <= 2 (reached 2)");
    assert.equal(patchInFlight, 0);
    assert.equal(patchPreviewWidth, 1440, "carousel preview must remain 1440px");
    assert.equal(patchPreviewCardsDoneAtStart, 8, "preview rasterization must run only after all 8 cards complete");
    assert.equal(patchPreviewInFlightAtStart, 1, "preview must never overlap as a 3rd/9th concurrent worker");
    assert.equal(patchResult.plan.title, "Updated Grid Carousel 2027");
    assert.equal(patchResult.plan.subtitle, "Bounded semaphore subtitle");
    assert.equal(patchResult.report.infographicTitle, "Updated Grid Carousel 2027");
    assert.equal(patchResult.report.infographicCaption, "Bounded semaphore subtitle");
    const updatedPatchVariant = patchResult.report.infographicVariants?.find(v => v.id === patchVariantId);
    assert.ok(updatedPatchVariant);
    assert.equal(updatedPatchVariant.title, "Updated Grid Carousel 2027");
    assert.deepEqual(
      updatedPatchVariant.carouselAssetIds,
      Array.from({ length: 8 }, (_, idx) => `infographic-card-${patchVariantId}-${idx + 1}`),
    );
    const persistedPreview = await store.getWhitePaperAssetBlob(userId, patchReportId, patchVariant.assetId);
    assert.equal(persistedPreview?.mimeType, "image/png");
    assert.equal(persistedPreview?.data.toString("utf8"), "patched-preview-1440");
    const persistedPlanBlob = await store.getWhitePaperAssetBlob(userId, patchReportId, patchVariant.planAssetId!);
    assert.ok(persistedPlanBlob?.data.toString("utf8").includes("Updated Grid Carousel 2027"));
    const persistedSvgBlob = await store.getWhitePaperAssetBlob(userId, patchReportId, patchVariant.svgAssetId!);
    assert.equal(persistedSvgBlob?.mimeType, "image/svg+xml");
    assert.ok(persistedSvgBlob?.data.toString("utf8").includes("Updated Grid Carousel 2027"));
    const patchedCard3 = await store.getWhitePaperAssetBlob(userId, patchReportId, `infographic-card-${patchVariantId}-3`);
    const patchedCard5 = await store.getWhitePaperAssetBlob(userId, patchReportId, `infographic-card-${patchVariantId}-5`);
    const patchedCard8 = await store.getWhitePaperAssetBlob(userId, patchReportId, `infographic-card-${patchVariantId}-8`);
    assert.equal(patchedCard3?.mimeType, "image/svg+xml", "rejected card 3 must fall back to image/svg+xml");
    assert.equal(patchedCard5?.mimeType, "image/svg+xml", "null card 5 must fall back to image/svg+xml");
    assert.equal(patchedCard8?.mimeType, "image/png", "sibling card 8 must save as image/png");

    // Landscape variant patch preserves 1920px preview width and falls back cleanly to image/svg+xml on failure
    const landscapeVariantId = "var_land_patch";
    const landscapeVariant: InfographicVariant = {
      id: landscapeVariantId,
      assetId: `infographic-${landscapeVariantId}`,
      orientation: "landscape",
      format: "landscape",
      renderMode: "hybrid_vector",
      svgAssetId: `infographic-svg-${landscapeVariantId}`,
      planAssetId: `infographic-plan-${landscapeVariantId}`,
      style: "technical",
      visualThemeId: "vintage_blueprint",
      visualThemeName: "Vintage Blueprint",
      title: "Landscape Storage Brief",
      createdAt: now,
    };
    await store.updateWhitePaperReport(userId, patchReportId, latest => ({
      ...latest,
      infographicVariants: [...(latest.infographicVariants || []), landscapeVariant],
    }));
    await store.saveWhitePaperAssetBlob(userId, patchReportId, {
      assetId: landscapeVariant.planAssetId!,
      fileName: `${landscapeVariant.planAssetId}.json`,
      mimeType: "application/json",
      data: Buffer.from(JSON.stringify({ ...sixSectionPlan, orientation: "landscape" }, null, 2), "utf8"),
    });
    const landscapeWidths: number[] = [];
    await patchInfographicVariantText({
      store,
      userId,
      reportId: patchReportId,
      variantId: landscapeVariantId,
      title: "Updated Landscape Brief",
      rasterize: async (_buf, widthPx) => {
        landscapeWidths.push(widthPx ?? -1);
        return null;
      },
    });
    assert.deepEqual(landscapeWidths, [1920], "landscape preview must preserve 1920px width");
    const landscapeFallback = await store.getWhitePaperAssetBlob(userId, patchReportId, landscapeVariant.assetId);
    assert.equal(landscapeFallback?.mimeType, "image/svg+xml", "null preview rasterization must fall back to image/svg+xml");

    // Non-reentrancy check: runInfographicPipeline-style outer permit call to rasterizeAndSaveCarouselCards
    // must complete immediately without deadlocking when all remaining STUDIO_RENDER_SEMAPHORE slots are held
    // (simulating STUDIO_RENDER_CONCURRENCY = 1) as well as under an explicit 1-permit AsyncSemaphore.
    const extraHeld: Array<() => void> = [];
    for (let i = 0; i < semMax - 1; i++) {
      extraHeld.push(await STUDIO_RENDER_SEMAPHORE.acquire());
    }
    try {
      const nestedIds = await withDeadlockGuard("outer STUDIO_RENDER_SEMAPHORE 1-slot non-reentrancy", () =>
        STUDIO_RENDER_SEMAPHORE.withPermit(async () => {
          assert.equal(
            STUDIO_RENDER_SEMAPHORE.stats().active,
            semMax,
            "outer permit must saturate STUDIO_RENDER_SEMAPHORE (0 free permits)",
          );
          return await rasterizeAndSaveCarouselCards({
            store,
            userId,
            reportId: "wp_non_reentrant_1",
            variantId: "var_nr1",
            slug: "non-reentrant",
            cardSvgs: eightCardSvgs.slice(0, 4),
            rasterize: async () => Buffer.from("nr-png"),
          });
        }),
      );
      assert.deepEqual(
        nestedIds,
        ["infographic-card-var_nr1-1", "infographic-card-var_nr1-2", "infographic-card-var_nr1-3", "infographic-card-var_nr1-4"],
      );
    } finally {
      while (extraHeld.length > 0) {
        extraHeld.pop()!();
      }
    }

    const singlePermitSem = new AsyncSemaphore(1, "test-single-render");
    const singlePermitIds = await withDeadlockGuard("explicit 1-permit AsyncSemaphore non-reentrancy", () =>
      singlePermitSem.withPermit(async () =>
        rasterizeAndSaveCarouselCards({
          store,
          userId,
          reportId: "wp_non_reentrant_2",
          variantId: "var_nr2",
          slug: "single-permit",
          cardSvgs: eightCardSvgs.slice(0, 4),
          rasterize: async () => Buffer.from("sp-png"),
        }),
      ),
    );
    assert.deepEqual(
      singlePermitIds,
      ["infographic-card-var_nr2-1", "infographic-card-var_nr2-2", "infographic-card-var_nr2-3", "infographic-card-var_nr2-4"],
    );

    // 10. Save-error cancellation & worker drain inside a 1-permit semaphore:
    // If one worker fails in saveWhitePaperAssetBlob while a sibling worker is still rasterizing,
    // the helper must stop claiming new cards, wait for all in-flight workers to settle before
    // rejecting (so the outer semaphore permit is never released while work is still running),
    // and never overlap with a queued next job.
    const drainSem = new AsyncSemaphore(1, "test-save-error-drain");
    const saveErrorSentinel = new Error("simulated blob storage write failure on card 2");
    let drainInFlight = 0;
    let drainRasterizeStarts = 0;
    let drainSaveAttempts = 0;
    let slowCardActivePermitsAtFinish = -1;
    let nextJobStartedWhileInFlight = false;
    let nextJobCompleted = false;

    const failingSaveStore: DataStore = Object.assign(Object.create(Object.getPrototypeOf(store)), store, {
      saveWhitePaperAssetBlob: async (
        uid: string,
        rid: string,
        blob: { assetId: string; fileName: string; mimeType: string; data: Buffer },
      ) => {
        drainSaveAttempts++;
        if (blob.assetId.endsWith("-2")) {
          throw saveErrorSentinel;
        }
        return store.saveWhitePaperAssetBlob(uid, rid, blob);
      },
    });

    const failingJobPromise = drainSem.withPermit(async () =>
      rasterizeAndSaveCarouselCards({
        store: failingSaveStore,
        userId,
        reportId: "wp_carousel_save_err",
        variantId: "var_save_err",
        slug: "save-err",
        cardSvgs: eightCardSvgs,
        rasterize: async svgBuffer => {
          drainRasterizeStarts++;
          drainInFlight++;
          try {
            const raw = svgBuffer.toString("utf8");
            const isCard1 = raw.includes('data-card="1"');
            await new Promise(resolve => setTimeout(resolve, isCard1 ? 50 : 5));
            if (isCard1) {
              slowCardActivePermitsAtFinish = drainSem.stats().active;
            }
            return Buffer.from(isCard1 ? "slow-card-1-png" : "fast-card-png");
          } finally {
            drainInFlight--;
          }
        },
      }),
    );

    // Queue a second job behind the failing job; it must not acquire the permit until all failing workers drain
    const queuedNextJobPromise = drainSem.withPermit(async () => {
      if (drainInFlight > 0) nextJobStartedWhileInFlight = true;
      nextJobCompleted = true;
    });

    let caughtSaveErr: unknown;
    try {
      await withDeadlockGuard("save-error worker drain", () => failingJobPromise);
    } catch (err) {
      caughtSaveErr = err;
    }
    const inFlightAtReject = drainInFlight;
    await withDeadlockGuard("queued job after save-error drain", () => queuedNextJobPromise);
    // Allow extra time to ensure no stray background worker continues rasterizing or writing blobs
    await new Promise(resolve => setTimeout(resolve, 40));

    assert.equal(caughtSaveErr, saveErrorSentinel, "helper must rethrow the first saveWhitePaperAssetBlob error");
    assert.equal(
      slowCardActivePermitsAtFinish,
      1,
      "semaphore permit must remain held until sibling in-flight rasterization finishes",
    );
    assert.equal(inFlightAtReject, 0, "all workers must be drained before rasterizeAndSaveCarouselCards rejects");
    assert.equal(nextJobStartedWhileInFlight, false, "queued next job must never overlap with draining workers");
    assert.equal(nextJobCompleted, true, "queued next job must proceed cleanly once failing job drains");
    assert.equal(
      drainRasterizeStarts,
      MAX_CAROUSEL_RASTER_CONCURRENCY,
      "sibling worker must stop after save failure instead of rasterizing remaining cards 3..8",
    );
    assert.equal(
      drainSaveAttempts,
      1,
      "slow sibling worker must skip blob save once hasError is already set",
    );
    assert.equal(drainSem.stats().active, 0, "drain semaphore must have 0 leaked active permits");
    assert.equal(drainSem.stats().queued, 0, "drain semaphore must have 0 stuck queued waiters");

    assert.equal(STUDIO_RENDER_SEMAPHORE.stats().active, 0, "STUDIO_RENDER_SEMAPHORE must have 0 leaked active permits");
    assert.equal(STUDIO_RENDER_SEMAPHORE.stats().queued, 0, "STUDIO_RENDER_SEMAPHORE must have 0 stuck queued waiters");

    console.log(
      `infographic-studio self-check ✓ (portrait 3:4 & landscape 16:9 prompts, BrandKit, 20 Visual Themes light/dark canvas, multi-variant history, legacy migration, deleteInfographicVariant, bounded carousel rasterization, save-error worker drain & STUDIO_RENDER_SEMAPHORE gating verified)`,
    );
  })().catch(err => {
    console.error("[infographic-studio] self-check FAILED:", err);
    process.exit(1);
  });
}
