// Grounded Infographic Studio — transforms any White Paper, Research Brief, or standalone
// voice/text query into a publication-grade visual infographic in Portrait (3:4 poster / mobile)
// or Landscape (16:9 executive 1-pager / keynote banner), powered by:
//   - Google-Search-grounded research synthesis (when starting standalone without existing research)
//   - Structured Infographic Plan architect (Gemini 3.1 Pro -> Gemini 3.8 Flash fallback)
//   - High-resolution visual rendering via Nano Banana Pro (gemini-3-pro-image -> Nano Banana 3 -> Flash Image)
//   - Blob storage outside Firestore (image + JSON plan for iterative refinements)
//   - Optional non-fatal filing into "Meeker Infographics" in Google Drive.
import assert from "node:assert/strict";
import crypto from "node:crypto";
import { fileURLToPath } from "node:url";
import type { GoogleGenAI } from "@google/genai";
import { askAgent, groundedSearcher } from "../agents/agents";
import type {
  ActionItemRecord,
  BrandKit,
  GroundingSource,
  InfographicOrientation,
  ReportStyle,
  WhitePaperInfographicStatus,
  WhitePaperMetric,
  WhitePaperReport,
} from "../types";
import { buildResearchPrompt, cleanJsonString, safeSeg, splitTiers } from "../utils/server-utils";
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
import { emitUserSyncEvent } from "./sync-events";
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
import { hydrateFallbackWhitePaperReport, type FallbackWhitePaperSeed } from "./whitepaper-extras";
import { gdriveEnsureFolder, gdriveUploadBinaryFile } from "./workspace-tools";

export const INFOGRAPHIC_ASSET_ID = "infographic-main";
export const INFOGRAPHIC_PLAN_ASSET_ID = "infographic-plan";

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

export function briefInfographicReportIdForItem(actionItemId: string): string {
  return `wp_info_${safeSeg(actionItemId, "item")}`.slice(0, 64);
}

interface InfographicPalette {
  styleName: string;
  primaryHex: string;
  secondaryHex: string;
  accentHex: string;
  canvasHex: string;
  cardBgHex: string;
  inkHex: string;
  mutedInkHex: string;
  headerInkHex: string;
  displayFont: string;
  bodyFont: string;
  aestheticNotes: string;
  brandName?: string;
}

function resolveInfographicPalette(style: ReportStyle, brandKit?: BrandKit): InfographicPalette {
  const cleanKit = sanitizeBrandKit(brandKit);
  if (cleanKit?.enabled) {
    const primaryHex = cleanKit.primaryHex;
    const secondaryHex = cleanKit.secondaryHex;
    const canvasHex = cleanKit.canvasHex || "#FFFFFF";
    const cardBgHex = mixWithWhiteHex(primaryHex, 0.08);
    const headerInkHex = pickContrastingInkHex(primaryHex);
    const inkHex = pickContrastingInkHex(canvasHex);
    const fontPair = BRAND_FONT_PRESETS[cleanKit.fontPreset || "editorial"] || BRAND_FONT_PRESETS.editorial;
    return {
      styleName: `${cleanKit.brandName} Brand System`,
      primaryHex,
      secondaryHex,
      accentHex: secondaryHex,
      canvasHex,
      cardBgHex,
      inkHex,
      mutedInkHex: inkHex === "#FFFFFF" ? "#CBD5E1" : "#475569",
      headerInkHex,
      displayFont: fontPair.displayFont,
      bodyFont: fontPair.bodyFont,
      aestheticNotes: `Custom brand design language for ${cleanKit.brandName} with crisp Swiss grid discipline, generous margins, and flat vector data graphics.`,
      brandName: cleanKit.brandName,
    };
  }

  switch (style) {
    case "consulting":
      return {
        styleName: "Executive Strategy Consulting",
        primaryHex: "#0F2942",
        secondaryHex: "#0284C7",
        accentHex: "#1D4ED8",
        canvasHex: "#FFFFFF",
        cardBgHex: "#F1F5F9",
        inkHex: "#0F172A",
        mutedInkHex: "#475569",
        headerInkHex: "#FFFFFF",
        displayFont: "Plus Jakarta Sans",
        bodyFont: "Inter",
        aestheticNotes: "McKinsey/BCG boardroom infographic aesthetic: deep navy authority, crisp ice-blue highlights, pure white canvas, razor-sharp geometric cards, zero decorative clutter.",
      };
    case "academic":
      return {
        styleName: "Scientific Journal Editorial",
        primaryHex: "#1E3A5F",
        secondaryHex: "#881337",
        accentHex: "#3B82F6",
        canvasHex: "#FFFFFF",
        cardBgHex: "#F8FAFC",
        inkHex: "#0F172A",
        mutedInkHex: "#475569",
        headerInkHex: "#FFFFFF",
        displayFont: "Merriweather",
        bodyFont: "Source Sans 3",
        aestheticNotes: "Nature/IEEE publication infographic aesthetic: understated slate navy and burgundy accents on crisp white paper, scholarly precision, clean structured figure panels.",
      };
    case "technical":
      return {
        styleName: "Systems Engineering Blueprint",
        primaryHex: "#111827",
        secondaryHex: "#1D4ED8",
        accentHex: "#0891B2",
        canvasHex: "#FFFFFF",
        cardBgHex: "#F3F4F6",
        inkHex: "#111827",
        mutedInkHex: "#4B5563",
        headerInkHex: "#FFFFFF",
        displayFont: "Space Grotesk",
        bodyFont: "Inter",
        aestheticNotes: "Modern systems architecture infographic: charcoal header, cobalt blue and cyan signal accents, crisp modular diagram panels, clean hairline rules.",
      };
    case "minimalist":
      return {
        styleName: "Swiss Modernist Gallery",
        primaryHex: "#18181B",
        secondaryHex: "#52525B",
        accentHex: "#B45309",
        canvasHex: "#FFFFFF",
        cardBgHex: "#FAFAFA",
        inkHex: "#18181B",
        mutedInkHex: "#52525B",
        headerInkHex: "#FFFFFF",
        displayFont: "Inter",
        bodyFont: "Inter",
        aestheticNotes: "Swiss modernist poster aesthetic: monochrome charcoal and pure white with a single warm amber accent, high negative space, bold typographic hierarchy.",
      };
    case "editorial":
    default:
      return {
        styleName: "Magazine Editorial",
        primaryHex: "#292524",
        secondaryHex: "#B45309",
        accentHex: "#0F766E",
        canvasHex: "#FAF7F2",
        cardBgHex: "#FFFFFF",
        inkHex: "#1C1917",
        mutedInkHex: "#57534E",
        headerInkHex: "#FAF7F2",
        displayFont: "Playfair Display",
        bodyFont: "DM Sans",
        aestheticNotes: "The Economist / Financial Times Weekend editorial infographic: warm cream paper canvas, charcoal masthead, burnished amber gold and muted teal accents, crisp serif headline paired with clean sans data labels.",
      };
  }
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
  const cut = cleaned.slice(0, maxLen).trim();
  const lastSpace = cut.lastIndexOf(" ");
  return (lastSpace > maxLen * 0.65 ? cut.slice(0, lastSpace) : cut).replace(/[,;:\s-]+$/, "").trim();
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
  if (orientation === "landscape") {
    return `Executive 16:9 widescreen one-pager infographic titled "${title}". Horizontal 3-zone panoramic structure: crisp top masthead bar in ${palette.primaryHex}, left-to-right 3-column flow of quantified data callouts around a central clean flat vector diagram, and compact bottom takeaway & source footer on ${palette.canvasHex} canvas with ${palette.secondaryHex} highlights.`;
  }
  return `Editorial 3:4 vertical poster infographic titled "${title}". Top-to-bottom visual hierarchy: bold header banner in ${palette.primaryHex}, oversized hero stat strip accented in ${palette.secondaryHex}, alternating visual and structured callout bands with flat vector icons on ${palette.canvasHex} canvas, and clean bottom takeaway & source footer.`;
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
  },
): InfographicPlan {
  const orientation = normalizeInfographicOrientation(ctx.orientation);
  const style = normalizeReportStyle(ctx.style);
  const palette = resolveInfographicPalette(style, ctx.brandKit);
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

  const defaultTheme = `${palette.styleName} — Primary ${palette.primaryHex}, Secondary ${palette.secondaryHex}, Canvas ${palette.canvasHex}; ${palette.displayFont} display headline paired with ${palette.bodyFont} labels.`;
  const visualTheme = cleanPlainLine(
    stripInternalToolMentions(typeof obj.visualTheme === "string" && obj.visualTheme.trim() ? obj.visualTheme : defaultTheme),
    220,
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
        stripInternalToolMentions(String(rec.visualCue || "Clean flat vector icon and structured data callout")),
        110,
      ) || "Clean flat vector icon and structured data callout";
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

  const rawPrompt = typeof obj.imagePrompt === "string" ? stripInternalToolMentions(obj.imagePrompt) : "";
  const imagePrompt = cleanPlainLine(
    rawPrompt.length >= 40 ? rawPrompt : defaultCompositionPrompt(title, orientation, palette),
    1_100,
  );

  return {
    title,
    subtitle,
    orientation,
    visualTheme,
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
): string {
  const orientation = normalizeInfographicOrientation(plan.orientation);
  const resolvedStyle = normalizeReportStyle(style);
  const palette = resolveInfographicPalette(resolvedStyle, brandKit);
  const aspectLabel = orientation === "portrait" ? "3:4 vertical portrait" : "16:9 widescreen landscape";

  const layoutArchitecture = orientation === "portrait"
    ? [
        "PORTRAIT POSTER LAYOUT (3:4 VERTICAL FLOW — TOP TO BOTTOM):",
        "1. HEADER BANNER: Clean full-width top masthead in primary color with bold headline and concise 1-sentence subtitle.",
        "2. HERO STAT STRIP: High-impact horizontal strip right below the header highlighting 2–3 oversized verified figures in accent color.",
        "3. ALTERNATING VISUAL & CALLOUT BANDS: 3–4 cleanly separated horizontal sections down the poster combining flat vector icons, mini-charts/diagrams, and crisp 1-line data callouts.",
        "4. BOTTOM TAKEAWAY & SOURCE FOOTER: Grounded executive takeaway ribbon above a compact subtle footer citing only the verified sources.",
      ].join("\n")
    : [
        "LANDSCAPE EXECUTIVE ONE-PAGER LAYOUT (16:9 HORIZONTAL PANORAMA — 3 ZONES):",
        "1. TOP MASTHEAD: Sleek full-width horizontal title bar with crisp headline, 1-sentence thesis, and top-right headline KPI badge.",
        "2. PANORAMIC 3-COLUMN BODY: Balanced left-to-right flow of quantified data callout cards anchored around a central hero visual diagram or comparison chart.",
        "3. BOTTOM ACTION STRIP & SOURCE FOOTER: Concise horizontal takeaway strip spanning the bottom edge with a clean single-line verified source attribution.",
      ].join("\n");

  const sectionLines = plan.sections.map((sec, idx) => {
    const statPart = sec.stat
      ? ` | HERO STAT: "${sec.stat}"${sec.statLabel ? ` (${sec.statLabel})` : ""}`
      : "";
    const bulletPart = sec.bullets.slice(0, 3).map(b => `• ${stripInternalToolMentions(b)}`).join("  ");
    const cue = stripInternalToolMentions(sec.visualCue);
    return `Section ${idx + 1} — ${stripInternalToolMentions(sec.heading)}${statPart}\n  Copy: ${bulletPart}\n  Visual cue: ${cue}`;
  }).join("\n");

  const brandHeader = palette.brandName
    ? `BRAND IDENTITY: Styled for "${palette.brandName}" using exact brand colors Primary ${palette.primaryHex}, Secondary ${palette.secondaryHex}, Canvas ${palette.canvasHex}.`
    : `STYLE PALETTE (${palette.styleName}): Primary ${palette.primaryHex}, Secondary ${palette.secondaryHex}, Accent ${palette.accentHex}, Canvas ${palette.canvasHex}, Card Surface ${palette.cardBgHex}, Body Ink ${palette.inkHex}, Header Text ${palette.headerInkHex}.`;

  const safeTitle = stripInternalToolMentions(plan.title);
  const safeSubtitle = stripInternalToolMentions(plan.subtitle);
  const safeFooter = sanitizeInfographicSourceLine(plan.footerSourceLine, undefined, brandKit);
  const safeTheme = stripInternalToolMentions(plan.visualTheme);
  const safeArtDirection = stripInternalToolMentions(plan.imagePrompt);

  return [
    `Create a single, ultra-crisp, publication-grade ${aspectLabel} editorial infographic.`,
    "",
    brandHeader,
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
    "- Crystal-clear high-contrast typography with strong visual hierarchy (oversized numbers, bold short section titles, ultra-concise 3–10 word labels).",
    "- ZERO walls of tiny illegible paragraph text, ZERO overlapping labels, ZERO clipped edges, ZERO gibberish or misspelled words.",
    "- Crisp flat editorial vector icons, subtle hairline dividers, clean alignment grid, and generous whitespace/padding around every module.",
    "- Flat 2D editorial graphic poster filling the entire frame edge-to-edge (no 3D mockups, no tilted paper frames, no hands holding posters).",
    "- Strictly NO stock watermarks, NO AI generator logos, NO internal software credits in the artwork or footer.",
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
    instructions?: string;
    existingPlan?: InfographicPlan;
  },
): Promise<InfographicPlan> {
  const orientation = normalizeInfographicOrientation(opts.orientation);
  const style = normalizeReportStyle(opts.style);
  const palette = resolveInfographicPalette(style, opts.brandKit);
  const dateCtx = getCurrentDateContext();
  const sourceHints = extractSourceDisplayNames(opts.report.sources);

  const kpiBlock = (opts.report.keyMetrics || [])
    .slice(0, 6)
    .map(m => `- ${m.label}: ${m.value}${m.note ? ` (${m.note})` : ""}`)
    .join("\n");

  const orientationSpec = orientation === "portrait"
    ? "Portrait (3:4 vertical editorial poster — Header Banner -> Hero Stat Strip -> 3–4 alternating visual/callout bands -> Bottom Takeaway & Source Footer)."
    : "Landscape (16:9 widescreen executive 1-pager — Top Masthead -> 3-column panoramic flow of quantified blocks + central hero diagram -> Bottom Action Strip & Source Footer).";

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
      ].join("\n")
    : opts.instructions
      ? `\nUSER FOCUS / DIRECTION:\n"${opts.instructions}"\n`
      : "";

  const prompt = [
    `You are an elite Information Designer at The Economist & McKinsey creating a structured JSON Infographic Plan (${dateCtx.fullDate}).`,
    "",
    `TARGET ORIENTATION: ${orientationSpec}`,
    `VISUAL STYLE: ${palette.styleName} (Primary ${palette.primaryHex}, Secondary ${palette.secondaryHex}, Canvas ${palette.canvasHex}; Fonts: ${palette.displayFont} + ${palette.bodyFont}).`,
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
  "visualTheme": "Concise palette & typography brief matching ${palette.primaryHex} / ${palette.secondaryHex} / ${palette.canvasHex}",
  "sections": [
    {
      "heading": "Short 2-5 word block heading",
      "stat": "Optional exact verified stat from the text above (e.g. '91%' or '$4.2B' — omit if no exact number)",
      "statLabel": "Optional crisp 2-5 word label for stat",
      "bullets": ["Ultra-concise bullet <= 10 words", "Second crisp bullet <= 10 words"],
      "visualCue": "Concrete flat-vector visual/icon/mini-chart cue for this block"
    }
  ],
  "footerSourceLine": "Compact verified source attribution (e.g. 'Sources: IEA · Reuters · Nature')",
  "imagePrompt": "One cohesive composition art-direction prompt tailored for ${orientation === "portrait" ? "3:4 vertical poster" : "16:9 widescreen panoramic 1-pager"} with generous whitespace, high-contrast typography, short legible labels, and zero clutter."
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
          temperature: 0.25,
          maxOutputTokens: 4096,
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
  });
}

// ---- 4. High-Resolution Infographic Rendering ------------------------------

export async function renderInfographicImage(
  ai: GoogleGenAI,
  plan: InfographicPlan,
  style: ReportStyle,
  brandKit?: BrandKit,
): Promise<{
  data: Buffer;
  mimeType: string;
  model: string;
  prompt: string;
  aspectRatio: "3:4" | "16:9";
}> {
  const aspectRatio: "3:4" | "16:9" = plan.orientation === "portrait" ? "3:4" : "16:9";
  const fullPrompt = buildInfographicRenderPrompt(plan, style, brandKit);

  // Primary: Nano Banana Pro (WHITEPAPER_DIAGRAM_MODEL = gemini-3-pro-image) excels at crisp text & layouts.
  // Automatic fallback chain: WHITEPAPER_DIAGRAM_MODEL -> WHITEPAPER_IMAGE_MODEL -> WHITEPAPER_IMAGE_FALLBACK_MODEL.
  try {
    const rendered = await generateImageWithGoogleModel(ai, fullPrompt, WHITEPAPER_DIAGRAM_MODEL, aspectRatio);
    return { ...rendered, prompt: fullPrompt, aspectRatio };
  } catch (primaryErr: any) {
    console.warn(
      `[infographic-studio] Diagram model (${WHITEPAPER_DIAGRAM_MODEL}) chain failed, falling back to ${WHITEPAPER_IMAGE_MODEL}:`,
      String(primaryErr?.message || primaryErr).slice(0, 160),
    );
    const fallback = await generateImageWithGoogleModel(ai, fullPrompt, WHITEPAPER_IMAGE_MODEL, aspectRatio);
    return { ...fallback, prompt: fullPrompt, aspectRatio };
  }
}

// ---- 5. Action Item Mirroring & Background Pipeline ------------------------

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
  style: ReportStyle;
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
    brandKit,
    googleAccessToken,
    instructions,
    freshResearchQuery,
    isRefinement,
    jobKey,
    runId,
  } = opts;
  let current = { ...opts.report };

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
    const latest = await store.getWhitePaperReport(userId, current.id);
    if (!latest) return false;
    current = {
      ...latest,
      ...extra,
      infographicStatus: status,
      infographicStage: stage,
      infographicProgress: progress,
      infographicOrientation: orientation,
      infographicStyle: style,
      updatedAt: new Date().toISOString(),
    };
    await store.upsertWhitePaperReport(current);
    emitUserSyncEvent(userId, { type: "report_update", report: current });

    await mirrorInfographicStateToActionItem(store, userId, current.actionItemId, {
      infographicStatus: status,
      infographicProgress: progress,
      infographicOrientation: orientation,
      ...(extra.infographicDriveUrl ? { infographicDriveUrl: extra.infographicDriveUrl } : {}),
    });
    return true;
  };

  try {
    const ai = createGenAIClient();
    const dateCtx = getCurrentDateContext();

    // Stage 0: Standalone grounded Google Search synthesis when no existing research exists
    if (freshResearchQuery && (current.markdown || "").trim().length < 180) {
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

      current = {
        ...current,
        abstract: workingAbstract,
        markdown: workingMarkdown,
        sources: resolvedSources,
        wordCount: wc,
        estimatedReadMinutes: Math.max(1, Math.ceil(wc / 220)),
        updatedAt: new Date().toISOString(),
      };
      await store.upsertWhitePaperReport(current);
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
      try {
        const planBlob = await store.getWhitePaperAssetBlob(userId, current.id, INFOGRAPHIC_PLAN_ASSET_ID);
        if (planBlob?.data) {
          const parsed = JSON.parse(planBlob.data.toString("utf8"));
          if (parsed && typeof parsed === "object" && Array.isArray(parsed.sections)) {
            existingPlan = parsed as InfographicPlan;
          }
        }
      } catch {
        existingPlan = undefined;
      }

      if (instructions && instructions.length >= 6) {
        try {
          const supRes = await ai.models.generateContent({
            model: WHITEPAPER_FAST_MODEL,
            contents: [
              `Infographic topic: "${current.title || current.query}"`,
              `User refinement request: "${instructions}"`,
              `Today is ${dateCtx.fullDate}. If the refinement introduces any new metric, comparison, or recent development, use Google Search to gather concise verified numbers (100–220 words). If purely visual/layout, summarize key supporting points briefly.`,
            ].join("\n"),
            config: { tools: [{ googleSearch: {} }], temperature: 0.2 },
          });
          const supText = (supRes.text || "").trim();
          const supSources = await resolveGroundingSources(
            extractUniqueGroundingSources(supRes.candidates?.[0]?.groundingMetadata),
            8,
          );
          if (supText.length >= 50 || supSources.length > 0) {
            const mergedSources = Array.from(
              new Map([...(current.sources || []), ...supSources].map(s => [s.uri, s])).values(),
            );
            current = {
              ...current,
              markdown: supText.length >= 50
                ? `${current.markdown || ""}\n\n---\n\n## Infographic Refinement Data (${dateCtx.fullDate})\n\n${supText}`.trim()
                : current.markdown,
              sources: mergedSources,
              updatedAt: new Date().toISOString(),
            };
            await store.upsertWhitePaperReport(current);
          }
        } catch (supErr: any) {
          console.warn("[infographic-studio] Refinement supplemental search skipped:", supErr?.message || supErr);
        }
      }
    }

    const orientationLabel = orientation === "landscape" ? "16:9 widescreen" : "3:4 poster";
    if (!(await checkpoint("planning", isRefinement ? `Refining ${orientationLabel} infographic layout...` : `Designing ${orientationLabel} infographic blueprint...`, 38))) {
      return;
    }

    const plan = await planInfographic(ai, {
      report: current,
      orientation,
      style,
      brandKit,
      instructions,
      existingPlan,
    });

    // Save structured JSON plan blob so future iterative refinements edit cleanly
    await store.saveWhitePaperAssetBlob(userId, current.id, {
      assetId: INFOGRAPHIC_PLAN_ASSET_ID,
      fileName: "infographic-plan.json",
      mimeType: "application/json",
      data: Buffer.from(JSON.stringify(plan, null, 2), "utf8"),
    }).catch(err => {
      console.warn("[infographic-studio] Could not persist plan JSON blob:", err?.message || err);
    });

    // Stage 2: High-res infographic rendering (Nano Banana Pro -> Nano Banana 3 -> Flash Image)
    if (!(await checkpoint("rendering", `Rendering high-res ${orientationLabel} infographic...`, 66, {
      infographicTitle: plan.title,
      infographicCaption: plan.subtitle,
    }))) {
      return;
    }

    const rendered = await renderInfographicImage(ai, plan, style, brandKit);
    if (isSuperseded()) return;

    const ext = rendered.mimeType.includes("jpeg") || rendered.mimeType.includes("jpg")
      ? "jpg"
      : rendered.mimeType.includes("webp")
        ? "webp"
        : "png";
    const slug = slugifyTitle(plan.title || current.title || "infographic").slice(0, 44);
    const fileName = `${slug}-infographic-${orientation}.${ext}`;

    await store.saveWhitePaperAssetBlob(userId, current.id, {
      assetId: INFOGRAPHIC_ASSET_ID,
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

    const readyStage = orientation === "landscape"
      ? "16:9 widescreen infographic ready"
      : "3:4 poster infographic ready";

    await checkpoint("completed", readyStage, 100, {
      infographicAssetId: INFOGRAPHIC_ASSET_ID,
      infographicTitle: plan.title,
      infographicCaption: plan.subtitle,
      infographicOrientation: orientation,
      infographicStyle: style,
      ...(driveUrl ? { infographicDriveUrl: driveUrl, exportedInfographicAt: exportedAt } : {}),
      infographicError: undefined,
    });

    console.log(
      `[infographic-studio] Completed ${orientation} (${rendered.aspectRatio}) infographic for ${current.id}: ${(rendered.data.length / 1024).toFixed(0)} KB (${rendered.mimeType}, model=${rendered.model}${driveUrl ? ", Drive synced" : ""})`,
    );

    emitAdkEvent(
      createEvent({
        author: "infographic_studio",
        invocationId: `infographic-${current.id}`,
        content: {
          role: "model",
          parts: [{
            text: `${isRefinement ? "Refined" : "Created"} ${orientationLabel} infographic "${plan.title}" (${plan.sections.length} visual blocks)`,
          }],
        },
        actions: createEventActions({
          stateDelta: {
            reportId: current.id,
            orientation,
            style,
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
      body: `${orientation === "landscape" ? "16:9 Widescreen" : "3:4 Poster"} infographic (${plan.sections.length} visual callouts) is ready to view or share.`,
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
  }
}

// ---- 6. Public Entrypoints -------------------------------------------------

export async function startWhitePaperInfographic(opts: {
  store: DataStore;
  userId: string;
  reportId: string;
  orientation?: InfographicOrientation;
  style?: ReportStyle;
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
  const style = normalizeReportStyle(
    opts.style || report.infographicStyle || report.style || prefs?.reportStyle,
  );
  const brandKit = opts.brandKit !== undefined
    ? (opts.brandKit.enabled ? sanitizeBrandKit(opts.brandKit) : undefined)
    : (prefs?.brandKit?.enabled ? sanitizeBrandKit(prefs.brandKit) : undefined);

  // Return immediately if already completed for the same orientation & style (unless forced or instructed)
  if (
    !force
    && !cleanInstructions
    && report.infographicStatus === "completed"
    && report.infographicAssetId
    && report.infographicOrientation === orientation
    && (report.infographicStyle || report.style) === style
  ) {
    const existingBlob = await store.getWhitePaperAssetBlob(userId, reportId, report.infographicAssetId).catch(() => null);
    if (existingBlob) return report;
  }

  const jobKey = `${userId}::${reportId}::infographic`;
  const signature = `${orientation}|${style}|${cleanInstructions || ""}`;
  const active = activeInfographicJobs.get(jobKey);
  if (!force && active && active.signature === signature) {
    return report;
  }

  const now = new Date().toISOString();
  const orientationLabel = orientation === "landscape" ? "16:9 widescreen" : "3:4 poster";
  const queued = await store.upsertWhitePaperReport({
    ...report,
    infographicStatus: "queued",
    infographicProgress: 5,
    infographicStage: cleanInstructions
      ? `Designing ${orientationLabel} infographic...`
      : `Queued ${orientationLabel} infographic...`,
    infographicOrientation: orientation,
    infographicStyle: style,
    infographicError: undefined,
    updatedAt: now,
  });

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
    style,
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
  style?: ReportStyle;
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
  const style = normalizeReportStyle(
    opts.style || existing?.infographicStyle || existing?.style || prefs?.reportStyle,
  );
  const brandKit = opts.brandKit !== undefined
    ? (opts.brandKit.enabled ? sanitizeBrandKit(opts.brandKit) : undefined)
    : (prefs?.brandKit?.enabled ? sanitizeBrandKit(prefs.brandKit) : undefined);

  const seedMarkdown = (existing?.markdown && existing.markdown.trim().length >= 180)
    ? existing.markdown
    : (linkedItem?.detailedAnswer || "");
  const seedAbstract = existing?.abstract || linkedItem?.condensedAnswer || "";
  const seedSources = (existing?.sources && existing.sources.length > 0)
    ? existing.sources
    : (linkedItem?.sources || []);
  const needsResearch = seedMarkdown.trim().length < 180;

  const jobKey = `${userId}::${reportId}::infographic`;
  const signature = `standalone|${orientation}|${style}|${cleanQuery}|${cleanInstructions || ""}`;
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
    : `Queued ${orientationLabel} infographic...`;

  const shell: WhitePaperReport = existing
    ? {
        ...existing,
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
  const promise = runInfographicPipeline({
    store,
    userId,
    report: saved,
    orientation,
    style,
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
  style?: ReportStyle;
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
  const orientation = normalizeInfographicOrientation(
    opts.orientation || report.infographicOrientation || prefs?.defaultInfographicOrientation,
  );
  const style = normalizeReportStyle(
    opts.style || report.infographicStyle || report.style || prefs?.reportStyle,
  );
  const brandKit = opts.brandKit !== undefined
    ? (opts.brandKit.enabled ? sanitizeBrandKit(opts.brandKit) : undefined)
    : (prefs?.brandKit?.enabled ? sanitizeBrandKit(prefs.brandKit) : undefined);

  const now = new Date().toISOString();
  const queued = await store.upsertWhitePaperReport({
    ...report,
    infographicStatus: "planning",
    infographicProgress: 8,
    infographicStage: `Refining infographic: "${cleanInstructions.slice(0, 48)}"...`,
    infographicOrientation: orientation,
    infographicStyle: style,
    infographicError: undefined,
    updatedAt: now,
  });

  emitUserSyncEvent(userId, { type: "report_update", report: queued });
  await mirrorInfographicStateToActionItem(store, userId, queued.actionItemId, {
    infographicStatus: "planning",
    infographicProgress: 8,
    infographicOrientation: orientation,
  });

  const jobKey = `${userId}::${reportId}::infographic`;
  const runId = crypto.randomBytes(6).toString("hex");
  const signature = `refine|${orientation}|${style}|${cleanInstructions}`;

  const promise = runInfographicPipeline({
    store,
    userId,
    report: queued,
    orientation,
    style,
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
    footerSourceLine: "Sources: IEA · BNEF · Generated with Nano Banana Pro & Gemini",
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
      footerSourceLine: "Sources: Artificial Analysis · Generated by Gemini & Nano Banana Pro",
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

  console.log(
    `infographic-studio self-check ✓ (portrait 3:4 & landscape 16:9 prompts, BrandKit, plan normalization & zero internal branding verified)`,
  );
}
