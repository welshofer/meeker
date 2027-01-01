// Multi-stage Publication White-Paper Engine powered by:
// 1. Opportunistic Google Gemini Deep Research Agent (Interactions API) with instant seamless fallback
// 2. Vertex AI Multi-Agent Researcher (6 parallel Google-Search-grounded tracks on Gemini 4 Hydrogen),
//    Gemini 4 Neon Lead Author, and Gemini 4 Carbon 3-Persona Coherence & Editorial Verification Review
// 3. Visual Art Director + Hybrid Visual Studio:
//    - Nano Banana 3 (`gemini-nano-banana-3`) for editorial hero art, diagrams, photos & native RGBA cutouts
//    - Nano Banana 2.1 (`gemini-nano-banana-2.1`) as the active high-efficiency image fallback
//    - Deterministic Vector SVG (`chart-svg.ts`) for 100% mathematically accurate data charts
import assert from "node:assert/strict";
import crypto from "node:crypto";
import { fileURLToPath } from "node:url";
import zlib from "node:zlib";
import { z } from "zod";
import { Background, GoogleGenAI, ImageTask, ThinkingLevel, type ImageConfig } from "@google/genai";
import type {
  ActionItemRecord,
  EditorialVoice,
  GroundingSource,
  ProjectOriginKind,
  ReportStyle,
  WhitePaperAsset,
  WhitePaperAssetBlob,
  WhitePaperAssetKind,
  WhitePaperJobStatus,
  WhitePaperLengthPreset,
  WhitePaperMetric,
  WhitePaperReport,
  WhitePaperVariant,
  WhitePaperVariantStatus,
} from "../types";
import { briefSlidesReportIdForItem, type DataStore } from "./firebase";
import { cleanJsonString, hydrateReportAssetsBounded, safeSeg, usesOnlyProjectSources } from "../utils/server-utils";
import {
  auditTufteChartSpec,
  renderAnnotatedCutoutSVG,
  renderPublicationChartSVG,
  type AnnotatedCutoutCallout,
  type ChartKind,
  type ChartSlopeItem,
  type PublicationChartSpec,
} from "./chart-svg";
import {
  buildWhitePaperExportMarkdown,
  isSvgAssetBlob,
  normalizeReportStyle,
  normalizeSafeRasterMime,
  renderWhitePaperStandaloneHTML,
  sanitizeSvgMarkup,
} from "./report-html";
import { getVisualThemeById, normalizeVisualThemeId, resolveVisualTheme } from "./visual-themes";
import { buildZipArchive } from "./zip-builder";
import { createEvent, createEventActions, emitAdkEvent } from "./adk-events";
import { emitDecisionTelemetry, gradeResearchSourcesWithDecisions, isDecisionsApiEnabled } from "./decisions";
import { notifyUserJobCompletePush } from "./push-notifications";
import { emitUserSyncEvent } from "./sync-events";
import { synthesizeSpeechWav } from "./tts";
import {
  buildVisualQaSummaryFromPipeline,
  runPaperVizPipeline,
} from "./paperviz-engine";
import { registerStudioJob, STUDIO_RENDER_SEMAPHORE, withRetry } from "../utils/resilience";

export const WHITEPAPER_FAST_MODEL = process.env.GEMINI_MODEL || "gemini-4-hydrogen";
export const WHITEPAPER_AUTHOR_MODEL = process.env.GEMINI_WHITEPAPER_AUTHOR_MODEL || "gemini-4-neon";
export const WHITEPAPER_CARBON_MODEL = process.env.GEMINI_DEEP_REASONING_MODEL || "gemini-4-carbon";
export const WHITEPAPER_IMAGE_MODEL = process.env.GEMINI_IMAGE_MODEL || "gemini-nano-banana-3";
export const WHITEPAPER_DIAGRAM_MODEL = process.env.GEMINI_DIAGRAM_MODEL || "gemini-nano-banana-3";
export const WHITEPAPER_IMAGE_FALLBACK_MODEL = process.env.GEMINI_IMAGE_FALLBACK_MODEL || "gemini-nano-banana-2.1";
export const DEEP_RESEARCH_AGENT = process.env.GEMINI_DEEP_RESEARCH_AGENT || "deep-research-max-preview-04-2026";

const WHITEPAPER_AUTHOR_RESPONSE_JSON_SCHEMA = z.toJSONSchema(
  z.object({
    title: z.string(),
    subtitle: z.string(),
    abstract: z.string(),
    keyMetrics: z.array(
      z.object({
        label: z.string(),
        value: z.string(),
        note: z.string().optional(),
      }),
    ),
    figureSlots: z.array(
      z.object({
        id: z.string(),
        sectionHeading: z.string(),
        expectedTopic: z.string(),
        recommendedKind: z.enum(["chart", "diagram", "infographic", "photo"]),
      }),
    ),
    markdown: z.string(),
  }),
  { target: "draft-7" },
);

const WHITEPAPER_REVIEW_RESPONSE_JSON_SCHEMA = z.toJSONSchema(
  z.object({
    reviewScore: z.number(),
    editorialSummary: z.string(),
    abstract: z.string(),
    markdown: z.string(),
  }),
  { target: "draft-7" },
);

export function extractUserResearchInstructions(
  item: Pick<ActionItemRecord, "notes" | "deliverableInstructions">,
  explicitInstructions?: string,
): string | undefined {
  const candidates = [explicitInstructions, item.deliverableInstructions, item.notes];
  for (const raw of candidates) {
    const cleaned = (raw || "").trim();
    if (!cleaned) continue;
    if (/^full illustrated white paper\b/i.test(cleaned)) continue;
    if (/^manually added$/i.test(cleaned)) continue;
    return cleaned.slice(0, 4000);
  }
  return undefined;
}

const activeJobs = new Map<string, Promise<void>>();

export function createGenAIClient(timeoutMs = 300_000): GoogleGenAI {
  const useVertex = process.env.GOOGLE_GENAI_USE_VERTEXAI !== "false";
  if (useVertex) {
    const project = process.env.GOOGLE_CLOUD_PROJECT || process.env.FIREBASE_PROJECT_ID || "";
    const location = process.env.GOOGLE_CLOUD_LOCATION || "global";
    return new GoogleGenAI({ vertexai: true, project, location, httpOptions: { timeout: timeoutMs } });
  }
  return new GoogleGenAI({ apiKey: process.env.GEMINI_API_KEY, httpOptions: { timeout: timeoutMs } });
}

export function createDeepResearchClient(): GoogleGenAI | null {
  if (process.env.ENABLE_DEEP_RESEARCH_AGENT === "false") return null;
  const apiKey = (process.env.GEMINI_API_KEY || "").trim();
  if (!apiKey) return null;
  // Deep Research Preview is exclusively served by the Gemini Developer Interactions API (v1beta).
  // Explicitly set vertexai: false so GOOGLE_GENAI_USE_VERTEXAI=true on Cloud Run never hijacks
  // this client onto Vertex AI (which returns HTTP 404 text/html for /v1beta/interactions).
  return new GoogleGenAI({
    vertexai: false,
    apiKey,
    httpOptions: { apiVersion: "v1beta", timeout: 60_000 },
  });
}

export function whitePaperIdForItem(actionItemId: string): string {
  return `wp_${safeSeg(actionItemId, "item")}`.slice(0, 64);
}

export function slugifyTitle(title: string): string {
  const clean = title
    .toLowerCase()
    .replace(/[^a-z0-9\s-]/g, "")
    .trim()
    .split(/\s+/)
    .slice(0, 7)
    .join("-")
    .replace(/-+/g, "-");
  return clean || "meeker-white-paper";
}

function countWords(text: string): number {
  const trimmed = (text || "").trim();
  return trimmed ? trimmed.split(/\s+/).length : 0;
}

export function getCurrentDateContext(now = new Date()): {
  isoDate: string;
  fullDate: string;
  monthYear: string;
  currentYear: number;
  priorYear: number;
  legacyYear: number;
} {
  const currentYear = now.getUTCFullYear();
  const months = [
    "January", "February", "March", "April", "May", "June",
    "July", "August", "September", "October", "November", "December",
  ];
  const monthName = months[now.getUTCMonth()] || "December";
  const day = now.getUTCDate();
  return {
    isoDate: now.toISOString().slice(0, 10),
    fullDate: `${monthName} ${day}, ${currentYear}`,
    monthYear: `${monthName} ${currentYear}`,
    currentYear,
    priorYear: currentYear - 1,
    legacyYear: currentYear - 2,
  };
}

export function cleanFigureCaption(raw: string, sourceNote?: string): string {
  let text = String(raw || "").trim();
  text = text.replace(/^\*+|\*+$/g, "").trim();
  text = text.replace(/^figure\s+\d+\s*[:.—–-]\s*/i, "").trim();
  if (sourceNote) {
    const escaped = sourceNote.trim().replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
    text = text.replace(new RegExp(`\\s*\\(${escaped}\\)\\s*$`, "i"), "").trim();
    const withoutPrefix = sourceNote.trim().replace(/^source:\s*/i, "");
    if (withoutPrefix) {
      const escNoPrefix = withoutPrefix.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
      text = text.replace(new RegExp(`\\s*\\((?:source:\\s*)?${escNoPrefix}\\)\\s*$`, "i"), "").trim();
    }
  }
  text = text.replace(/\s*\(source:\s*[^)]+\)\s*$/i, "").trim();
  return text;
}

export function buildWhitePaperAudioSummaryScript(report: {
  title: string;
  subtitle?: string;
  abstract?: string;
  keyMetrics?: WhitePaperMetric[];
}): string {
  const parts: string[] = [];
  const title = (report.title || "").trim();
  if (title) {
    parts.push(`${title}.`);
  }
  const subtitle = (report.subtitle || "").trim();
  if (subtitle && subtitle.toLowerCase() !== title.toLowerCase()) {
    parts.push(`${subtitle}.`);
  }
  const abstract = (report.abstract || "").trim();
  if (abstract) {
    parts.push(abstract);
  }
  const metrics = (report.keyMetrics || []).slice(0, 4);
  if (metrics.length > 0) {
    const metricBits = metrics.map(m => {
      const note = m.note ? `, ${m.note}` : "";
      return `${m.label}: ${m.value}${note}`;
    });
    parts.push(`Key figures at a glance. ${metricBits.join(". ")}.`);
  }
  return parts.join(" ").replace(/\s+/g, " ").trim();
}

const HIGH_AUTHORITY_HOST_PATTERNS: RegExp[] = [
  /(^|\.)google\.com$/i,
  /(^|\.)google$/i,
  /(^|\.)ai\.google\.dev$/i,
  /(^|\.)deepmind\.google$/i,
  /(^|\.)googleapis\.com$/i,
  /(^|\.)arxiv\.org$/i,
  /(^|\.)gov$/i,
  /(^|\.)edu$/i,
  /(^|\.)github\.com$/i,
  /(^|\.)nature\.com$/i,
  /(^|\.)ieee\.org$/i,
  /(^|\.)acm\.org$/i,
  /(^|\.)gartner\.com$/i,
  /(^|\.)mckinsey\.com$/i,
  /(^|\.)forrester\.com$/i,
  /(^|\.)bcg\.com$/i,
  /(^|\.)bain\.com$/i,
  /(^|\.)anthropic\.com$/i,
  /(^|\.)openai\.com$/i,
  /(^|\.)aws\.amazon\.com$/i,
  /(^|\.)microsoft\.com$/i,
  /(^|\.)kubernetes\.io$/i,
  /(^|\.)owasp\.org$/i,
  /(^|\.)reuters\.com$/i,
  /(^|\.)bloomberg\.com$/i,
  /(^|\.)ft\.com$/i,
  /(^|\.)economist\.com$/i,
  /(^|\.)arstechnica\.com$/i,
  /(^|\.)techcrunch\.com$/i,
  /(^|\.)wired\.com$/i,
];

const LOW_AUTHORITY_HOST_PATTERNS: RegExp[] = [
  /(^|\.)medium\.com$/i,
  /(^|\.)dev\.to$/i,
  /(^|\.)linkedin\.com$/i,
  /(^|\.)llm-stats\.com$/i,
  /(^|\.)neuroflash\.com$/i,
  /(^|\.)click-vision\.com$/i,
  /(^|\.)geeksforgeeks\.org$/i,
  /(^|\.)analyticsvidhya\.com$/i,
  /(^|\.)towardsdatascience\.com$/i,
];

function sourceAuthorityScore(host: string): number {
  const clean = host.toLowerCase().replace(/^www\./, "");
  if (HIGH_AUTHORITY_HOST_PATTERNS.some(re => re.test(clean))) return 30;
  if (LOW_AUTHORITY_HOST_PATTERNS.some(re => re.test(clean))) return -25;
  return 0;
}

function cleanResolvedUrl(raw: string): string {
  try {
    const u = new URL(raw);
    const tracking = ["utm_source", "utm_medium", "utm_campaign", "utm_term", "utm_content", "fbclid", "gclid", "mc_cid", "mc_eid"];
    for (const k of tracking) u.searchParams.delete(k);
    u.hash = "";
    return u.toString();
  } catch {
    return raw;
  }
}

export function synthesizeSourceTitle(resolvedUri: string, originalTitle?: string): string {
  const rawTitle = (originalTitle || "").trim();
  try {
    const u = new URL(resolvedUri);
    const host = u.hostname.replace(/^www\./i, "");
    const looksLikeBareDomain =
      !rawTitle
      || rawTitle.toLowerCase() === host.toLowerCase()
      || rawTitle.toLowerCase() === u.hostname.toLowerCase()
      || /^https?:\/\//i.test(rawTitle)
      || (/^[a-z0-9.-]+\.[a-z]{2,}$/i.test(rawTitle) && !rawTitle.includes(" "));

    if (!looksLikeBareDomain && rawTitle.length >= 6) {
      return rawTitle.slice(0, 180);
    }

    const segments = u.pathname
      .split("/")
      .map(s => decodeURIComponent(s).trim())
      .filter(s => s && !/^(en|us|blog|articles|article|post|posts|news|docs|documentation|p|s|v\d+|\d{4}|\d{1,2})$/i.test(s));
    const slug = segments[segments.length - 1] || segments[0] || "";
    const cleanedSlug = slug
      .replace(/\.(html?|php|aspx?|md|pdf)$/i, "")
      .replace(/[-_]+/g, " ")
      .replace(/\b[a-f0-9]{8,}\b/gi, "")
      .replace(/\s+/g, " ")
      .trim();

    if (cleanedSlug.length >= 4) {
      const titled = cleanedSlug.replace(/\b([a-z])([a-z0-9]*)/gi, (_m, a: string, b: string) => {
        const word = a + b;
        if (/^(ai|ml|api|sdk|llm|gpu|tpu|gcp|aws|cve|sdlc|ci|cd|cli|sql|pdf|mcp|adk|roi|sla|rag|iot)$/i.test(word)) {
          return word.toUpperCase();
        }
        return a.toUpperCase() + b.toLowerCase();
      });
      return `${host} — ${titled}`.slice(0, 180);
    }
    return host;
  } catch {
    return (rawTitle || resolvedUri).slice(0, 180);
  }
}

/**
 * Strictly validates that a grounding citation URI is a genuine Vertex AI Search
 * grounding redirect over HTTPS on the canonical host without userinfo or custom port.
 * Prevents SSRF bypasses that embed the redirect substring in paths, queries, or fragments.
 */
export function isTrustedVertexGroundingRedirectUrl(uri: string): boolean {
  try {
    const parsed = new URL(uri);
    return parsed.protocol === "https:"
      && parsed.hostname.toLowerCase() === "vertexaisearch.cloud.google.com"
      && parsed.pathname.startsWith("/grounding-api-redirect/")
      && parsed.pathname.length > "/grounding-api-redirect/".length
      && !parsed.username
      && !parsed.password
      && !parsed.port;
  } catch {
    return false;
  }
}

async function resolveSingleRedirectUrl(uri: string, perRequestTimeoutMs = 2_500): Promise<string> {
  if (!isTrustedVertexGroundingRedirectUrl(uri)) {
    return cleanResolvedUrl(uri);
  }
  const timeoutMs = Math.max(500, Math.min(4_000, perRequestTimeoutMs));
  const headers = { "User-Agent": "Mozilla/5.0 (compatible; MeekerResearch/2.0)" };
  try {
    const head = await fetch(uri, {
      method: "HEAD",
      redirect: "manual",
      signal: AbortSignal.timeout(timeoutMs),
      headers,
    });
    const loc = head.headers.get("location");
    if (loc && /^https?:\/\//i.test(loc)) {
      return cleanResolvedUrl(loc);
    }
    if (head.status === 405 || head.status === 403 || head.status === 400) {
      const get = await fetch(uri, {
        method: "GET",
        redirect: "manual",
        signal: AbortSignal.timeout(timeoutMs),
        headers,
      });
      const loc2 = get.headers.get("location");
      try { await get.body?.cancel(); } catch {}
      if (loc2 && /^https?:\/\//i.test(loc2)) {
        return cleanResolvedUrl(loc2);
      }
    }
  } catch {
    // Keep original URI on transient timeout
  }
  return uri;
}

export async function resolveGroundingSources(
  rawSources: GroundingSource[],
  maxOut = 26,
  maxTotalMs = 6_000,
): Promise<GroundingSource[]> {
  if (!rawSources.length) return [];
  const concurrency = 10;
  const deadline = Date.now() + Math.max(1_000, maxTotalMs);
  const resolved: Array<{ uri: string; title: string; host: string; score: number; origIdx: number }> = [];

  for (let start = 0; start < rawSources.length; start += concurrency) {
    const batch = rawSources.slice(start, start + concurrency);
    const remainingMs = deadline - Date.now();
    const results = await Promise.all(
      batch.map(async (src, offset) => {
        if (!src?.uri) return null;
        const finalUri = remainingMs > 400
          ? await resolveSingleRedirectUrl(src.uri, Math.min(2_500, remainingMs))
          : cleanResolvedUrl(src.uri);
        let host = "";
        try { host = new URL(finalUri).hostname.replace(/^www\./i, "").toLowerCase(); } catch {}
        const title = synthesizeSourceTitle(finalUri, src.title);
        return {
          uri: finalUri,
          title,
          host,
          score: sourceAuthorityScore(host),
          origIdx: start + offset,
        };
      }),
    );
    for (const r of results) {
      if (r) resolved.push(r);
    }
  }

  // Sort high-authority official docs & research ahead of SEO/blog aggregators, preserving relative order on ties.
  resolved.sort((a, b) => (b.score - a.score) || (a.origIdx - b.origIdx));

  const seenUrls = new Set<string>();
  const domainCounts = new Map<string, number>();
  const out: GroundingSource[] = [];

  for (const item of resolved) {
    const canonical = item.uri.replace(/\/+$/, "").toLowerCase();
    if (seenUrls.has(canonical)) continue;
    const maxForDomain = item.score < 0 ? 2 : 4;
    const count = domainCounts.get(item.host) || 0;
    if (item.host && count >= maxForDomain) continue;
    seenUrls.add(canonical);
    if (item.host) domainCounts.set(item.host, count + 1);
    out.push({ uri: item.uri, title: item.title });
    if (out.length >= maxOut) break;
  }
  return out;
}

export interface EditorialVoiceProfile {
  id: EditorialVoice;
  name: string;
  styleGuidance: string;
  toneGuidance: string;
  analyticalLens: string;
  reviewerEmphasis: string;
}

export const EDITORIAL_VOICES: Record<EditorialVoice, EditorialVoiceProfile> = {
  briefer: {
    id: "briefer",
    name: "Executive Briefer",
    styleGuidance:
      "Answer-first boardroom synthesis: lead every section with the bottom line, keep one core idea per paragraph, and present crisp trade-offs with quantitative rigor and zero throat-clearing.",
    toneGuidance: "Crisp, conclusive, boardroom-ready, and decision-oriented.",
    analyticalLens: "What does a senior decision-maker need to weigh and act on right now?",
    reviewerEmphasis:
      "Enforce decision utility and clarity; flag buried ledes, paragraphs carrying multiple competing ideas, and passages that hedge instead of quantifying trade-offs.",
  },
  operator: {
    id: "operator",
    name: "Plain-Spoken Operator",
    styleGuidance:
      "Direct, practical prose with short sentences, concrete operational mechanics, numbers before adjectives, and zero consultant jargon or buzzwords.",
    toneGuidance: "Direct, unhedged, pragmatic, and grounded in production reality.",
    analyticalLens: "What concrete mechanics work on Monday morning, and what breaks in real deployments?",
    reviewerEmphasis:
      "Strip fluff, consultant jargon, hedging, and vague abstractions; demand actionable specificity, concrete mechanics, and numbers up front.",
  },
  analyst: {
    id: "analyst",
    name: "Skeptical Analyst",
    styleGuidance:
      "Evidence-first scrutiny carrying caveats inline: actively name weak claims, methodology limits, vendor bias, and counter-evidence rather than repeating marketing numbers.",
    toneGuidance: "Measured, forensic, and constructively adversarial toward convenient claims.",
    analyticalLens: "Who benefits from this figure, how was it measured, and what does the counter-evidence show?",
    reviewerEmphasis:
      "Challenge overclaiming, survivorship bias, cherry-picked benchmarks, and vendor hype; flag any strong claim missing methodology limits or counter-evidence.",
  },
  scholar: {
    id: "scholar",
    name: "Academic Survey",
    styleGuidance:
      "Methodical literature synthesis in formal register: foreground methodologies, explicit uncertainty bounds, scope conditions, and balanced comparisons of competing schools of thought.",
    toneGuidance: "Careful, exhaustive, balanced, and conceptually precise.",
    analyticalLens: "What does primary literature actually establish, within what uncertainty bounds, and where do schools diverge?",
    reviewerEmphasis:
      "Enforce citation accuracy, conceptual precision, explicit uncertainty bounds, and balanced attribution; flag scope overreach and uncited synthesis.",
  },
  narrator: {
    id: "narrator",
    name: "Explanatory Narrator",
    styleGuidance:
      "Vivid, clear, structured teaching prose: build intuition before formalism and concrete examples before abstract frameworks, accessible to smart non-specialists without dumbing down the science or data.",
    toneGuidance: "Engaging, lucid, patient, and intellectually generous.",
    analyticalLens: "Could a smart non-specialist follow every mechanism and data point without stumbling over undefined jargon?",
    reviewerEmphasis:
      "Enforce narrative momentum, clear first-use definitions, and intuition before formalism; flag unearned jargon and abrupt conceptual leaps.",
  },
};

export function normalizeEditorialVoice(raw?: string | null): EditorialVoice {
  const normalized = String(raw || "").trim().toLowerCase();
  if (!normalized) return "briefer";
  if (normalized in EDITORIAL_VOICES) return normalized as EditorialVoice;
  const compact = normalized.replace(/[^a-z]+/g, " ").trim();
  if (compact === "executive briefer" || compact === "executive" || compact === "brief" || compact === "boardroom") {
    return "briefer";
  }
  if (compact === "plain spoken operator" || compact === "plain spoken" || compact === "practical") {
    return "operator";
  }
  if (compact === "skeptical analyst" || compact === "skeptical" || compact === "critical") {
    return "analyst";
  }
  if (compact === "academic survey" || compact === "academic" || compact === "literature survey") {
    return "scholar";
  }
  if (compact === "explanatory narrator" || compact === "explanatory" || compact === "educator") {
    return "narrator";
  }
  return "briefer";
}

export function styleArtDirection(style: ReportStyle): string {
  const subtractiveCore = "Uniform flat pure #FFFFFF seamless background (never warm cream, beige, card boxes, heavy borders, or drop shadows), #111111 ink, neutral grays for supporting elements, generous open margins, and one restrained focal accent.";
  switch (style) {
    case "consulting":
      return `McKinsey/BCG strategy consulting aesthetic: deep navy (#0F2942) focal accent with slate-gray supporting marks, razor-sharp geometric clarity, zero clutter. ${subtractiveCore}`;
    case "academic":
      return `Nature/IEEE scientific journal aesthetic: understated deep slate blue (#1E3A5F) focal accent with scholarly precision, clean vector-like clarity. ${subtractiveCore}`;
    case "technical":
      return `Modern systems engineering whitepaper aesthetic: cobalt blue (#1D4ED8) focal accent, crisp technical linework, high-precision blueprint clarity. ${subtractiveCore}`;
    case "minimalist":
      return `Swiss modernist gallery aesthetic: stark charcoal (#111111) with one restrained cobalt or vermilion focal accent, disciplined whitespace, geometric balance. ${subtractiveCore}`;
    case "tufte":
      return `Authentic Edward Tufte archival Graphics Press aesthetic: crisp charcoal ink (#111111), muted warm stone grays (#555555) for context and hairline annotations, and restrained vermilion-crimson (#A62C2B) plus muted slate-blue (#355C7D) strictly for focal data series; classical serif direct labeling right beside plotted marks, zero legend boxes, zero chart boxes, zero grid clutter, zero decorative icons, zero drop shadows, zero figure numbers. ${subtractiveCore}`;
    case "editorial":
    default:
      return `High-end editorial magazine aesthetic (The Economist / Financial Times Weekend): charcoal ink, burnished amber (#B45309) focal accent, clean editorial restraint and crisp studio lighting. ${subtractiveCore}`;
  }
}

function dedupeSources(lists: GroundingSource[][], maxSources = 60): GroundingSource[] {
  const seen = new Set<string>();
  const out: GroundingSource[] = [];
  for (const list of lists) {
    for (const s of list) {
      if (!s?.uri || seen.has(s.uri)) continue;
      seen.add(s.uri);
      out.push({ uri: s.uri, title: (s.title || s.uri).trim().slice(0, 220) });
      if (out.length >= maxSources) return out;
    }
  }
  return out;
}

export function extractUniqueGroundingSources(grounding: any): GroundingSource[] {
  const out: GroundingSource[] = [];
  const seen = new Set<string>();
  for (const chunk of grounding?.groundingChunks ?? []) {
    const uri = chunk?.web?.uri;
    if (typeof uri !== "string" || !uri || seen.has(uri)) continue;
    seen.add(uri);
    out.push({ uri, title: String(chunk?.web?.title || uri) });
  }
  return out;
}

function extractGroundingFromResponse(res: any): GroundingSource[] {
  return extractUniqueGroundingSources(res?.candidates?.[0]?.groundingMetadata);
}

export function extractUrlsFromText(text: string): GroundingSource[] {
  const out: GroundingSource[] = [];
  const seen = new Set<string>();
  const addUrl = (rawUri: string, rawTitle?: string) => {
    const uri = rawUri.replace(/[.,;:!?)\]]+$/, "").trim();
    if (!/^https?:\/\/\S+$/i.test(uri) || seen.has(uri)) return;
    seen.add(uri);
    const title = (rawTitle || "").trim();
    out.push({ uri, title: title || uri });
  };

  // 1. Standard Markdown links: [Title](https://...)
  const mdLinkRegex = /\[([^\]]{2,160})\]\((https?:\/\/[^)\s]+)\)/g;
  let m: RegExpExecArray | null;
  while ((m = mdLinkRegex.exec(text)) !== null) {
    addUrl(m[2], m[1]);
  }

  // 2. Reference-style footnotes: [1]: https://... "Optional Title"
  const refDefRegex = /^\s*\[([^\]]{1,40})\]:\s*(https?:\/\/\S+)(?:\s+["'(]([^"')]{2,160})["')])?/gm;
  while ((m = refDefRegex.exec(text)) !== null) {
    addUrl(m[2], m[3] || m[1]);
  }

  // 3. Bare URLs (e.g. numbered References / Sources lines emitted by Deep Research)
  const bareUrlRegex = /https?:\/\/[^\s<>()[\]"']+/g;
  while ((m = bareUrlRegex.exec(text)) !== null) {
    addUrl(m[0]);
  }
  return out;
}

export function extractDeepResearchOutput(state: any): string {
  if (typeof state?.output_text === "string" && state.output_text.trim()) {
    return state.output_text.trim();
  }
  const steps = Array.isArray(state?.steps) ? state.steps : [];
  const modelTextParts: string[] = [];
  for (const step of steps) {
    if (step?.type && step.type !== "model_output" && step.type !== "text") continue;
    const contents = Array.isArray(step?.content) ? step.content : [];
    for (const c of contents) {
      if (c?.type === "text" && typeof c.text === "string" && c.text.trim()) {
        modelTextParts.push(c.text.trim());
      }
    }
  }
  if (modelTextParts.length > 0) return modelTextParts.join("\n\n").trim();

  // Fallback for any steps without explicit type="model_output" or legacy outputs array
  const fallbackSteps = steps
    .flatMap((s: any) => Array.isArray(s?.content) ? s.content : [])
    .filter((c: any) => c?.type === "text" && typeof c.text === "string")
    .map((c: any) => c.text.trim())
    .filter(Boolean);
  if (fallbackSteps.length > 0) return fallbackSteps.join("\n\n").trim();

  const legacyOutputs = Array.isArray(state?.outputs) ? state.outputs : [];
  return legacyOutputs
    .filter((o: any) => typeof o?.text === "string" && o.text.trim())
    .map((o: any) => o.text.trim())
    .join("\n\n")
    .trim();
}

export function extractDeepResearchSources(state: any, markdownText: string): GroundingSource[] {
  const structured: GroundingSource[] = [];
  const seen = new Set<string>();
  const add = (uri: unknown, title?: unknown) => {
    if (typeof uri !== "string") return;
    const clean = uri.replace(/[.,;:!?)\]]+$/, "").trim();
    if (!/^https?:\/\/\S+$/i.test(clean) || seen.has(clean)) return;
    seen.add(clean);
    const cleanTitle = typeof title === "string" && title.trim() ? title.trim().slice(0, 220) : clean;
    structured.push({ uri: clean, title: cleanTitle });
  };

  const inspectAnnotations = (annotations: any) => {
    if (!Array.isArray(annotations)) return;
    for (const ann of annotations) {
      add(ann?.url || ann?.uri || ann?.source || ann?.url_citation?.url, ann?.title || ann?.url_citation?.title);
    }
  };

  for (const step of Array.isArray(state?.steps) ? state.steps : []) {
    for (const c of Array.isArray(step?.content) ? step.content : []) {
      inspectAnnotations(c?.annotations);
      if (c?.type === "google_search_result" || c?.type === "url_context_result") {
        const results = Array.isArray(c?.result) ? c.result : [c?.result];
        for (const r of results) {
          add(r?.url || r?.uri, r?.title);
        }
      }
    }
  }
  for (const out of Array.isArray(state?.outputs) ? state.outputs : []) {
    inspectAnnotations(out?.annotations);
  }
  if (state?.groundingMetadata) {
    for (const s of extractUniqueGroundingSources(state.groundingMetadata)) {
      add(s.uri, s.title);
    }
  }
  return dedupeSources([structured, extractUrlsFromText(markdownText)], 60);
}

export function extractDeepResearchThinkingSummary(state: any): string | null {
  const steps = Array.isArray(state?.steps) ? state.steps : [];
  for (let i = steps.length - 1; i >= 0; i--) {
    const step = steps[i];
    const contents = Array.isArray(step?.content) ? step.content : [];
    for (let j = contents.length - 1; j >= 0; j--) {
      const c = contents[j];
      if (c?.type === "thought" || step?.type === "thought") {
        const raw = Array.isArray(c?.summary)
          ? c.summary.map((s: any) => (typeof s === "string" ? s : s?.text || "")).join(" ")
          : typeof c?.summary === "string"
            ? c.summary
            : typeof c?.text === "string"
              ? c.text
              : "";
        const clean = raw.replace(/\*\*|__|#+/g, "").replace(/\s+/g, " ").trim();
        if (clean.length >= 8) {
          return clean.slice(0, 96);
        }
      }
    }
  }
  return null;
}

export interface ResearchTrack {
  id: string;
  angle: string;
  searchPrompt: string;
}

export interface SectionSpec {
  heading: string;
  thesis: string;
  plannedWords: number;
}

export interface ResearchPlan {
  title: string;
  subtitle: string;
  thesis: string;
  subQuestions: string[];
  expectedDisagreements: string[];
  sections: string[];
  sectionSpecs: SectionSpec[];
  tracks: ResearchTrack[];
}

interface FigureSlotSpec {
  id: string;
  sectionHeading: string;
  expectedTopic: string;
  recommendedKind: "chart" | "diagram" | "infographic" | "photo";
  surroundingContext?: string;
}

export type VisualRenderMode =
  | "svg_chart"
  | "svg_slopegraph"
  | "svg_dot_plot"
  | "svg_flow"
  | "svg_timeline"
  | "svg_small_multiples"
  | "cutout_annotated"
  | "nano_banana_direct";

export interface CutoutPlanSpec {
  /** Text-free isolated subject description rendered on a transparent RGBA canvas. */
  subjectPrompt: string;
  /** Omit top canvas heading when the standalone cutaway is named directly in prose. */
  omitHeading?: boolean;
  /** 2–6 concise margin callouts pointing to exact normalized subject coordinates (0..1). */
  callouts: AnnotatedCutoutCallout[];
}

export interface VisualBrief {
  id: string;
  kind: WhitePaperAssetKind;
  renderMode?: VisualRenderMode;
  title: string;
  caption: string;
  sourceNote?: string;
  prompt?: string;
  chartSpec?: PublicationChartSpec;
  cutoutSpec?: CutoutPlanSpec;
  surroundingContext?: string;
}

function extractSurroundingFigureContexts(
  markdown: string,
  declaredSlots: FigureSlotSpec[],
): FigureSlotSpec[] {
  const ids = ["fig-1", "fig-2", "fig-3", "fig-4"];
  const byId = new Map<string, FigureSlotSpec>();
  for (const s of declaredSlots) {
    if (s?.id) byId.set(s.id.toLowerCase(), s);
  }

  return ids.map((id, idx) => {
    const tokenRe = new RegExp(`\\{\\{\\s*FIGURE\\s*:\\s*${id}\\s*\\}\\}`, "i");
    const m = tokenRe.exec(markdown);
    let surrounding = "";
    let heading = "";
    if (m) {
      const start = Math.max(0, m.index - 420);
      const end = Math.min(markdown.length, m.index + m[0].length + 420);
      surrounding = markdown.slice(start, end).replace(/\s+/g, " ").trim();
      const before = markdown.slice(0, m.index);
      const headings = [...before.matchAll(/^#{2,3}\s+(.+)$/gm)];
      if (headings.length > 0) heading = headings[headings.length - 1][1].trim();
    }
    const existing = byId.get(id);
    const defaultKind: FigureSlotSpec["recommendedKind"] =
      idx === 0 ? "chart" : idx === 1 ? "diagram" : idx === 2 ? "chart" : "infographic";
    return {
      id,
      sectionHeading: existing?.sectionHeading || heading || `Section ${idx + 1}`,
      expectedTopic: existing?.expectedTopic || (surrounding ? `Visual directly illustrating the surrounding prose for Figure ${idx + 1}` : `Key exhibit ${idx + 1}`),
      recommendedKind: existing?.recommendedKind || defaultKind,
      surroundingContext: surrounding,
    };
  });
}

// ---- Stage 1: Google Gemini Deep Research Agent via Interactions API -------

export const DEFAULT_DEEP_RESEARCH_BUDGET_MS = 20 * 60_000;

export async function tryGeminiDeepResearch(
  query: string,
  budgetMs: number,
  isAborted: () => Promise<boolean>,
  options?: {
    instructions?: string;
    onProgress?: (stageLabel: string, elapsedMs: number) => Promise<void> | void;
    clientOverride?: any;
    pollIntervalMs?: number;
  },
): Promise<{ markdown: string; sources: GroundingSource[]; engine: string } | null> {
  const client = options?.clientOverride ?? createDeepResearchClient();
  if (!client || !(client as any).interactions?.create) return null;

  const dateCtx = getCurrentDateContext();
  const customInstructions = (options?.instructions || "").trim();
  const researchInput = [
    `CURRENT DATE: ${dateCtx.fullDate}.`,
    `Conduct an exhaustive, authoritative, publication-grade deep research investigation on: "${query}".`,
    customInstructions ? `USER INSTRUCTIONS & SPECIFIC REQUIREMENTS:\n${customInstructions}` : "",
    `Focus strictly on current ${dateCtx.currentYear} developments, latest production models/releases/pricing/benchmarks as of ${dateCtx.monthYear}, and clearly distinguish legacy ${dateCtx.legacyYear}–early ${dateCtx.priorYear} systems as historical baselines rather than current state of the art.`,
    "Prioritize primary official documentation, vendor release notes, regulatory filings, peer-reviewed papers, and authoritative industry/academic benchmarks over generic blog posts or SEO listicles.",
    "Verify conflicting claims across multiple independent sources, explain methodological caveats, include concrete tables of hard metrics/specs/pricing/dates, cover real-world production case studies, risks/counterarguments, and deliver an actionable strategic roadmap.",
    "Format in thorough GitHub-Flavored Markdown with numbered ## sections, ### subsections, Markdown comparison tables, and inline Markdown source links [Source Title](https://...) throughout.",
  ].filter(Boolean).join("\n");

  const agentCandidates = Array.from(
    new Set([DEEP_RESEARCH_AGENT, "deep-research-max-preview-04-2026", "deep-research-preview-04-2026"]),
  );
  let created: any = null;
  let usedAgent = DEEP_RESEARCH_AGENT;

  for (const candidateAgent of agentCandidates) {
    try {
      created = await (client as any).interactions.create({
        agent: candidateAgent,
        input: researchInput,
        background: true,
        agent_config: { type: "deep-research", thinking_summaries: "auto" },
      });
      usedAgent = candidateAgent;
      if (created?.id) break;
    } catch (createErr: any) {
      console.warn(
        `[whitepaper] Deep Research create failed for ${candidateAgent}:`,
        String(createErr?.message || createErr).slice(0, 180),
      );
    }
  }

  if (!created?.id) {
    console.warn("[whitepaper] Deep Research agent unavailable; falling back to grounded Vertex multi-agent dossiers.");
    return null;
  }

  const startedAt = Date.now();
  const deadline = startedAt + Math.max(15_000, budgetMs);
  const pollMs = Math.max(50, options?.pollIntervalMs ?? 7_000);
  let poll = 0;
  let consecutivePollErrors = 0;
  let lastSummary = "";
  let lastHeartbeatAt = startedAt;
  console.log(`[whitepaper] Started Google Deep Research (${usedAgent}, id=${created.id}, budget=${Math.round(budgetMs / 60_000)}m)`);

  try {
    while (Date.now() < deadline) {
      await new Promise(r => setTimeout(r, poll === 0 ? Math.min(pollMs, 5_000) : pollMs));
      poll++;
      if (await isAborted()) {
        await (client as any).interactions.cancel?.(created.id).catch(() => {});
        return null;
      }

      let state: any;
      try {
        state = await (client as any).interactions.get(created.id);
        consecutivePollErrors = 0;
      } catch (pollErr: any) {
        consecutivePollErrors++;
        console.warn(
          `[whitepaper] Deep Research poll error #${consecutivePollErrors} (${created.id}):`,
          String(pollErr?.message || pollErr).slice(0, 140),
        );
        if (consecutivePollErrors >= 6) {
          console.warn(`[whitepaper] Deep Research aborted after ${consecutivePollErrors} consecutive poll errors.`);
          return null;
        }
        continue;
      }

      const status = String(state?.status || "").toLowerCase();
      if (status === "completed") {
        const text = extractDeepResearchOutput(state);
        if (text.length < 400) {
          console.warn(`[whitepaper] Deep Research returned unexpectedly short text (${text.length} chars); using fallback.`);
          return null;
        }
        const sources = extractDeepResearchSources(state, text);
        const elapsedSec = Math.round((Date.now() - startedAt) / 1000);
        console.log(
          `[whitepaper] Deep Research completed (${usedAgent}, ${text.length} chars, ${sources.length} sources in ${elapsedSec}s)`,
        );
        return { markdown: text, sources, engine: usedAgent };
      }

      if (status === "failed" || status === "cancelled" || status === "canceled") {
        const errCode = state?.errors?.[0]?.code || state?.errors?.[0]?.message || state?.error || status;
        console.warn(`[whitepaper] Deep Research agent terminated (${errCode}); falling back to Vertex multi-agent dossiers.`);
        return null;
      }

      // Emit live thinking summary or periodic heartbeat so iOS shows real progress and stale reaper never trips
      const now = Date.now();
      const elapsedMs = now - startedAt;
      const thoughtSummary = extractDeepResearchThinkingSummary(state);
      if (options?.onProgress && (thoughtSummary && thoughtSummary !== lastSummary || now - lastHeartbeatAt >= 18_000)) {
        lastHeartbeatAt = now;
        if (thoughtSummary) lastSummary = thoughtSummary;
        const mins = Math.floor(elapsedMs / 60_000);
        const secs = Math.floor((elapsedMs % 60_000) / 1000);
        const clock = mins > 0 ? `${mins}m ${String(secs).padStart(2, "0")}s` : `${secs}s`;
        const label = lastSummary
          ? `Deep Research (${clock}): ${lastSummary}`
          : `Google Deep Research investigating & verifying primary sources (${clock})...`;
        await Promise.resolve(options.onProgress(label, elapsedMs)).catch(() => {});
      }
    }

    console.warn(`[whitepaper] Deep Research exceeded ${Math.round(budgetMs / 60_000)}m budget; cancelling and using fallback.`);
    await (client as any).interactions.cancel?.(created.id).catch(() => {});
    return null;
  } catch (err: any) {
    console.warn(`[whitepaper] Deep Research failed (${String(err?.message || err).slice(0, 140)}); falling back to Vertex multi-agent dossiers.`);
    return null;
  }
}

// ---- Stage 2: Vertex AI Multi-Agent Research & Authoring Engine ------------

async function planResearch(ai: GoogleGenAI, query: string, instructions?: string): Promise<ResearchPlan> {
  const dateCtx = getCurrentDateContext();
  const customInstructions = (instructions || "").trim();
  const prompt = `You are a Chief Research Architect designing an authoritative, publication-grade white paper on:
"${query}"
${customInstructions ? `\nUSER RESEARCH INSTRUCTIONS & FOCUS:\n${customInstructions}\n` : ""}
TODAY'S DATE: ${dateCtx.fullDate} (${dateCtx.monthYear}).
CRITICAL FRESHNESS RULE: Design all 6 search tracks to gather the LATEST ${dateCtx.currentYear} (and late ${dateCtx.priorYear}) releases, official documentation, primary engineering benchmarks, current production pricing, and recent case studies. Explicitly ask for ${dateCtx.currentYear} flagship generations and avoid anchoring the research on deprecated ${dateCtx.legacyYear}/early-${dateCtx.priorYear} products or models unless framed purely as historical baselines.

Think before searching: define the concrete sub-questions the paper must answer, identify where credible sources or methodologies are likely to disagree (so the research tracks actively seek counter-evidence and nuance), and design a thesis-per-section outline where every section states the exact argument it exists to prove.

Return ONLY valid JSON matching this schema:
{
  "title": "Formal, compelling white-paper publication title (6-14 words)",
  "subtitle": "Crisp analytical subtitle explaining scope and value (10-20 words)",
  "thesis": "2-sentence central analytical thesis reflecting ${dateCtx.monthYear} reality",
  "subQuestions": [
    "Concrete sub-question 1 the paper must answer with ${dateCtx.currentYear} evidence",
    "Concrete sub-question 2...",
    "Concrete sub-question 3...",
    "Concrete sub-question 4...",
    "Concrete sub-question 5..."
  ],
  "expectedDisagreements": [
    "Disagreement 1: where credible sources, vendor benchmarks, or methodologies likely conflict",
    "Disagreement 2: another key trade-off or measurement dispute to investigate from both sides",
    "Disagreement 3: contested forecast, cost assumption, or adoption bottleneck"
  ],
  "sectionSpecs": [
    { "heading": "1. Executive Context & Industry Landscape", "thesis": "One sharp sentence stating what this section proves with evidence.", "plannedWords": 450 },
    { "heading": "2. Core Mechanics, Architecture & Technical Foundations", "thesis": "One sharp sentence stating what this section proves.", "plannedWords": 550 },
    { "heading": "3. Quantitative Benchmarks, Economics & Cost Analysis", "thesis": "One sharp sentence stating what this section proves.", "plannedWords": 600 },
    { "heading": "4. Market Leaders, Case Studies & Real-World Adoption", "thesis": "One sharp sentence stating what this section proves.", "plannedWords": 550 },
    { "heading": "5. Risks, Limitations & Counterarguments", "thesis": "One sharp sentence stating what this section proves.", "plannedWords": 500 },
    { "heading": "6. Strategic Roadmap & Actionable Recommendations", "thesis": "One sharp sentence stating what this section proves.", "plannedWords": 450 }
  ],
  "sections": [
    "1. Executive Context & Industry Landscape",
    "2. Core Mechanics, Architecture & Technical Foundations",
    "3. Quantitative Benchmarks, Economics & Cost Analysis",
    "4. Market Leaders, Case Studies & Real-World Adoption",
    "5. Risks, Limitations & Counterarguments",
    "6. Strategic Roadmap & Actionable Recommendations"
  ],
  "tracks": [
    { "id": "t1", "angle": "Current ${dateCtx.currentYear} landscape, latest releases & macro drivers", "searchPrompt": "Specific ${dateCtx.currentYear} Google Search prompt targeting official docs, latest release dates, and hard numbers..." },
    { "id": "t2", "angle": "Current ${dateCtx.currentYear} technical architecture & specifications", "searchPrompt": "..." },
    { "id": "t3", "angle": "${dateCtx.currentYear} quantitative benchmarks, current pricing & ROI", "searchPrompt": "..." },
    { "id": "t4", "angle": "Production enterprise deployments & verified case studies", "searchPrompt": "..." },
    { "id": "t5", "angle": "Current risks, security advisories, limitations & critiques", "searchPrompt": "..." },
    { "id": "t6", "angle": "${dateCtx.currentYear}-${dateCtx.currentYear + 3} roadmap, emerging capabilities & playbook", "searchPrompt": "..." }
  ]
}
Customize subQuestions (3-7 items), expectedDisagreements (2-3 items), every sectionSpecs entry (5-6 sections), sections, and all 6 search tracks specifically to "${query}" as of ${dateCtx.monthYear}.`;

  const res = await ai.models.generateContent({
    model: WHITEPAPER_FAST_MODEL,
    contents: prompt,
    config: {
      responseMimeType: "application/json",
      thinkingConfig: { thinkingLevel: ThinkingLevel.LOW },
      maxOutputTokens: 32_768,
    },
  });
  const parsed = JSON.parse(cleanJsonString(res.text || "{}"));
  const tracks: ResearchTrack[] = Array.isArray(parsed.tracks) && parsed.tracks.length >= 3
    ? parsed.tracks.slice(0, 6).map((t: any, idx: number) => ({
        id: String(t.id || `t${idx + 1}`),
        angle: String(t.angle || `Track ${idx + 1}`),
        searchPrompt: String(t.searchPrompt || `${query} ${t.angle || ""}`),
      }))
    : [
        { id: "t1", angle: "Latest landscape & market data", searchPrompt: `Latest ${dateCtx.priorYear}-${dateCtx.currentYear} overview, statistics, and market data for ${query}` },
        { id: "t2", angle: "Technical deep dive", searchPrompt: `Technical architecture, specifications, and mechanics of ${query}` },
        { id: "t3", angle: "Quantitative benchmarks & costs", searchPrompt: `Quantitative benchmarks, pricing, costs, and performance comparisons for ${query}` },
        { id: "t4", angle: "Case studies & leaders", searchPrompt: `Leading companies, real-world case studies, and deployments of ${query}` },
        { id: "t5", angle: "Risks & counterarguments", searchPrompt: `Key risks, limitations, failures, and expert critiques regarding ${query}` },
        { id: "t6", angle: "Future roadmap", searchPrompt: `${dateCtx.currentYear}-${dateCtx.currentYear + 4} forecast, roadmap, and strategic recommendations for ${query}` },
      ];

  const defaultSections = [
    "1. Executive Context & Landscape",
    "2. Technical & Operational Foundations",
    "3. Quantitative Analysis & Benchmarks",
    "4. Comparative Leaders & Case Studies",
    "5. Risks, Trade-offs & Counterarguments",
    "6. Strategic Playbook & Outlook",
  ];

  const parsedSectionSpecs: SectionSpec[] = Array.isArray(parsed.sectionSpecs)
    ? parsed.sectionSpecs
        .filter((s: any) => s && typeof s.heading === "string" && s.heading.trim())
        .slice(0, 8)
        .map((s: any) => ({
          heading: String(s.heading).trim().slice(0, 140),
          thesis: String(s.thesis || `Establish verified ${dateCtx.currentYear} findings for ${String(s.heading).trim()}.`).trim().slice(0, 320),
          plannedWords: Math.max(250, Math.min(900, Math.round(Number(s.plannedWords) || 500))),
        }))
    : [];

  const sections: string[] = parsedSectionSpecs.length >= 4
    ? parsedSectionSpecs.map(s => s.heading)
    : Array.isArray(parsed.sections) && parsed.sections.length >= 4
      ? parsed.sections.map((s: any) => String(s).trim()).filter(Boolean)
      : defaultSections;

  const sectionSpecs: SectionSpec[] = parsedSectionSpecs.length >= 4
    ? parsedSectionSpecs
    : sections.map(heading => ({
        heading,
        thesis: `Present grounded ${dateCtx.currentYear} evidence and trade-offs for ${heading} in the context of ${query}.`,
        plannedWords: 500,
      }));

  const rawSubQuestions: string[] = Array.isArray(parsed.subQuestions)
    ? parsed.subQuestions.map((q: any) => String(q || "").trim()).filter(Boolean).slice(0, 7)
    : [];
  const subQuestions: string[] = rawSubQuestions.length >= 3
    ? rawSubQuestions
    : [
        `What is the verified ${dateCtx.currentYear} state of the art and adoption baseline for ${query}?`,
        `Which architectural mechanics and operational bottlenecks govern real-world performance?`,
        `How do current ${dateCtx.currentYear} benchmarks, unit economics, and total costs compare across leading approaches?`,
        `What measurable outcomes and failure modes appear in production deployments?`,
        `What concrete trade-offs and phased actions should decision-makers execute over the next 12-36 months?`,
      ];

  const rawDisagreements: string[] = Array.isArray(parsed.expectedDisagreements)
    ? parsed.expectedDisagreements.map((d: any) => String(d || "").trim()).filter(Boolean).slice(0, 4)
    : [];
  const expectedDisagreements: string[] = rawDisagreements.length >= 2
    ? rawDisagreements
    : [
        `Vendor-reported benchmark gains vs. independent production performance and total cost of ownership for ${query}.`,
        `Short-term operational complexity and lock-in risks vs. long-term scalability and ROI timelines.`,
      ];

  return {
    title: String(parsed.title || query).trim(),
    subtitle: String(parsed.subtitle || "An evidence-based technical and strategic white paper").trim(),
    thesis: String(parsed.thesis || "").trim(),
    subQuestions,
    expectedDisagreements,
    sections,
    sectionSpecs,
    tracks,
  };
}

async function runGroundedTrack(
  ai: GoogleGenAI,
  query: string,
  track: ResearchTrack,
  planContext?: { subQuestions?: string[]; expectedDisagreements?: string[] },
): Promise<{ angle: string; findings: string; sources: GroundingSource[] }> {
  const dateCtx = getCurrentDateContext();
  const subQBlock = planContext?.subQuestions?.length
    ? [
        "",
        "PAPER SUB-QUESTIONS (actively gather verifiable facts for whichever sub-questions intersect your angle):",
        ...planContext.subQuestions.map((q, idx) => `${idx + 1}. ${q}`),
      ]
    : [];
  const disagreeBlock = planContext?.expectedDisagreements?.length
    ? [
        "",
        "EXPECTED DISAGREEMENTS & METHODOLOGICAL TENSIONS (actively search for counter-evidence, measurement caveats, and both sides of these disputes):",
        ...planContext.expectedDisagreements.map((d, idx) => `${idx + 1}. ${d}`),
      ]
    : [];
  try {
    const res = await ai.models.generateContent({
      model: WHITEPAPER_FAST_MODEL,
      contents: [
        `TODAY'S DATE: ${dateCtx.fullDate}.`,
        `Research Topic: "${query}"`,
        `Assigned Investigation Angle: ${track.angle}`,
        `Research Prompt: ${track.searchPrompt}`,
        ...subQBlock,
        ...disagreeBlock,
        "",
        `Use live Google Search thoroughly to capture the LATEST ${dateCtx.currentYear} state of the art. Produce a dense, deeply sourced research memo (650-950 words) packed with:`,
        `- Concrete numbers, percentages, dollar figures, benchmarks, and EXACT publication/release dates or years`,
        `- Primary official documentation, vendor announcements, peer-reviewed papers, or named enterprise case studies (avoid low-authority SEO listicles or outdated ${dateCtx.legacyYear} blog posts)`,
        `- Explicit identification of current ${dateCtx.currentYear} production models/versions vs. deprecated ${dateCtx.legacyYear}/early-${dateCtx.priorYear} predecessors`,
        "- Direct factual comparisons, methodological caveats, and counter-evidence where credible sources disagree",
        "No fluff or filler. Stick strictly to verified facts found via Google Search.",
      ].join("\n"),
      config: {
        tools: [{ googleSearch: {} }],
        thinkingConfig: { thinkingLevel: ThinkingLevel.MEDIUM },
      },
    });
    return {
      angle: track.angle,
      findings: (res.text || "").trim(),
      sources: extractGroundingFromResponse(res),
    };
  } catch (err: any) {
    console.warn(`[whitepaper] Track "${track.angle}" failed:`, err?.message || err);
    return { angle: track.angle, findings: "", sources: [] };
  }
}

export interface AuthoredDraft {
  title: string;
  subtitle: string;
  abstract: string;
  keyMetrics: WhitePaperMetric[];
  markdown: string;
  figureSlots: FigureSlotSpec[];
}

async function authorWhitePaper(
  ai: GoogleGenAI,
  query: string,
  plan: ResearchPlan,
  dossiers: Array<{ angle: string; findings: string }>,
  sources: GroundingSource[],
  deepResearchSeed?: string,
  editorialVoice: EditorialVoice = "briefer",
  instructions?: string,
  style?: ReportStyle,
): Promise<AuthoredDraft> {
  const dateCtx = getCurrentDateContext();
  const voice = EDITORIAL_VOICES[normalizeEditorialVoice(editorialVoice)];
  const sourceCatalog = sources
    .map((s, idx) => `[${idx + 1}] ${s.title} — ${s.uri}`)
    .join("\n");

  const hasDeepResearch = Boolean(deepResearchSeed && deepResearchSeed.trim().length >= 800);
  const researchBody = [
    deepResearchSeed ? `AUTHORITATIVE GOOGLE DEEP RESEARCH REPORT (PRESERVE FULL DEPTH, DATA, TABLES & CITATIONS):\n${deepResearchSeed.slice(0, 90_000)}` : "",
    dossiers
      .filter(d => d.findings)
      .map((d, i) => `### Supplemental Research Track ${i + 1}: ${d.angle}\n${d.findings}`)
      .join("\n\n"),
  ].filter(Boolean).join("\n\n");

  const outlineBlock = plan.sectionSpecs.length > 0
    ? plan.sectionSpecs
        .map(s => `- ${s.heading} (~${s.plannedWords} words) — Section Thesis: ${s.thesis}`)
        .join("\n")
    : plan.sections.map(s => `- ${s}`).join("\n");

  const subQuestionsBlock = plan.subQuestions.length > 0
    ? `\nRESEARCH SUB-QUESTIONS THIS PAPER MUST ANSWER:\n${plan.subQuestions.map((q, i) => `${i + 1}. ${q}`).join("\n")}\n`
    : "";

  const disagreementsBlock = plan.expectedDisagreements.length > 0
    ? `\nEXPECTED SOURCE DISAGREEMENTS & TENSIONS TO ADDRESS HONESTLY:\n${plan.expectedDisagreements.map((d, i) => `${i + 1}. ${d}`).join("\n")}\n`
    : "";

  const customInstructionsBlock = (instructions || "").trim()
    ? `\nUSER RESEARCH INSTRUCTIONS (HONOR STRICTLY):\n${instructions!.trim()}\n`
    : "";

  const prompt = `You are a Principal Research Fellow and Executive Editor writing a flagship, publication-grade white paper.

TODAY'S DATE: ${dateCtx.fullDate} (${dateCtx.monthYear}).
TOPIC: "${query}"
SUGGESTED TITLE: ${plan.title}
SUGGESTED SUBTITLE: ${plan.subtitle}
CENTRAL THESIS: ${plan.thesis || "Synthesize verified current-year evidence into an actionable publication."}${customInstructionsBlock}

COMMISSIONED EDITORIAL VOICE (${voice.name} / "${voice.id}") — FOLLOW STRICTLY THROUGHOUT:
- Style Guidance: ${voice.styleGuidance}
- Tone Guidance: ${voice.toneGuidance}
- Analytical Lens: ${voice.analyticalLens}

THESIS-PER-SECTION OUTLINE:
${outlineBlock}
${subQuestionsBlock}${disagreementsBlock}
VERIFIED SOURCE CATALOG (cite inline using [1], [2], ... matching ONLY these numbers):
${sourceCatalog || "(Cite authoritative domain sources found in the research notes.)"}

EVIDENCE DOSSIER:
${researchBody}

CRITICAL TEMPORAL & FACTUAL RIGOR RULES (MANDATORY):
- Today is ${dateCtx.fullDate}. Reconcile dates across all dossiers so the entire white paper is 100% temporally consistent!
- Anchor your core architecture, pricing tables, benchmarks, and strategic recommendations on the LATEST verified ${dateCtx.currentYear} models, platforms, and releases found in the Evidence Dossier.
- NEVER build your primary technical architecture or pricing tables around legacy ${dateCtx.legacyYear} or early-${dateCtx.priorYear} models/versions (e.g., deprecated older model generations) when newer ${dateCtx.currentYear} generations exist in the dossier! If older ${dateCtx.legacyYear}/${dateCtx.priorYear} numbers are mentioned at all, explicitly label them "(historical baseline)" and contrast them with current ${dateCtx.currentYear} figures.
- Never contradict yourself between sections (e.g., quoting outdated low benchmark scores in Section 3 while noting benchmark saturation in Section 5).
- Explicitly address the Research Sub-Questions and reconcile or transparently contrast the Expected Source Disagreements using verified evidence.

${hasDeepResearch
  ? "WRITE A COMPLETE, EXHAUSTIVE, PUBLICATION-GRADE WHITE PAPER (3,500–6,500 words). CRITICAL: Do NOT compress, flatten, or summarize away the depth of the Google Deep Research Report above — preserve every substantive finding, quantitative benchmark, comparison table, technical detail, caveat, counterargument, and primary source citation in full analytical rigor."
  : "WRITE A COMPLETE, SERIOUS, PUBLICATION-GRADE WHITE PAPER (2,800–4,500 words) with exhaustive analytical depth, primary data tables, and rigorous counterarguments."}
Return ONLY valid JSON with this exact schema:
{
  "title": "Polished publication title",
  "subtitle": "Crisp subtitle",
  "abstract": "110-160 word authoritative Executive Abstract summarizing thesis, strongest ${dateCtx.currentYear} evidence, and strategic takeaway",
  "keyMetrics": [
    { "label": "Short KPI label (2-4 words)", "value": "Punchy figure e.g. 450 Wh/kg or $14.2B", "note": "Brief context with year (4-8 words)" }
  ],
  "figureSlots": [
    { "id": "fig-1", "sectionHeading": "Exact ## section heading where {{FIGURE:fig-1}} appears", "expectedTopic": "Exact metric/comparison/subject the surrounding prose says Figure 1 illustrates", "recommendedKind": "chart" },
    { "id": "fig-2", "sectionHeading": "Exact ## section heading where {{FIGURE:fig-2}} appears", "expectedTopic": "Exact architecture/workflow the surrounding prose says Figure 2 illustrates", "recommendedKind": "diagram" },
    { "id": "fig-3", "sectionHeading": "Exact ## section heading where {{FIGURE:fig-3}} appears", "expectedTopic": "Exact quantitative data or comparison the surrounding prose says Figure 3 illustrates", "recommendedKind": "chart" },
    { "id": "fig-4", "sectionHeading": "Exact ## section heading where {{FIGURE:fig-4}} appears", "expectedTopic": "Exact framework/benchmark/scenario the surrounding prose says Figure 4 illustrates", "recommendedKind": "infographic" }
  ],
  "markdown": "Full GitHub-Flavored Markdown body (WITHOUT repeating the top # Title or Abstract)"
}

REQUIREMENTS FOR "markdown":
1. Organize into 5–6 numbered ## sections matching the Thesis-Per-Section Outline (e.g. "## 1. Executive Context & Market Inflection") with rich analytical prose, ### subsections, **bold lead-in** findings, and at least TWO structured GFM comparison/data tables. Never leave any section or subsection empty.
2. Include 2–3 high-impact editorial callouts using blockquotes (> **Key Finding:** ... or > **Strategic Takeaway:** ...).
3. CLAIM-LEVEL CITATION CONTRACT (MANDATORY): Every substantive claim-bearing body paragraph MUST carry at least one verified inline citation like [1] or [2][4] matching ONLY indices 1..${Math.max(1, sources.length)} in the Verified Source Catalog above. Never invent citation numbers below 1 or beyond ${Math.max(1, sources.length)}.
4. ZERO PLACEHOLDERS (MANDATORY): Strictly forbid TODO, TBD, TKTK, FIXME, [insert ...], or lorem ipsum anywhere in the paper.
5. Place EXACTLY FOUR figure placement anchors on their own standalone lines where visual assets naturally elevate the argument:
   - {{FIGURE:fig-1}}
   - {{FIGURE:fig-2}}
   - {{FIGURE:fig-3}}
   - {{FIGURE:fig-4}}
   ${style === "tufte"
     ? [
         "NEVER refer to visuals by figure number (NEVER write \"Figure 1\", \"as shown in Figure 3\", or \"Table 1\") — place each {{FIGURE:fig-N}} anchor directly adjacent to the paragraph discussing its subject and refer directly to the data itself, while ensuring every entry in \"figureSlots\" matches what the surrounding prose depicts!",
         "   - CRISPY / TUFTE FINDING-FIRST EXHIBITS: Write every `figureSlots[].expectedTopic` as a declarative empirical takeaway with verified numbers (e.g., \"AI Infrastructure Capex Tripled to $300B While Entry-Level Hiring Stalled\"), NEVER a generic variable label (\"Capex by Year\"). Favor 2-period before/after comparisons (`slopegraph`), ranked category comparisons (`dotPlot`), or shared-unit `smallMultiples` — NEVER request pie/donut charts or dual y-axes.",
         "   - CRISPY INLINE SPARKLINES: When a booktabs comparison table cell or `keyMetrics[].note` summarizes a verified 4–12 point sequential series from sources, you may emit compact inline `spark(v1, v2, ...)` trend notation (e.g., `spark(14, 19, 27, 41, 58)`), which renders as a word-sized inline SVG sparkline directly beside the numerals.",
       ].join("\n")
     : "Reference each figure accurately in surrounding prose (e.g., \"As illustrated in Figure 1, ...\") and ensure every entry in \"figureSlots\" matches what the prose says that figure depicts!"}
6. End with a concrete, numbered Strategic Roadmap / Actionable Playbook section (avoid mixing nested unordered bullets inside top-level numbered steps; use crisp bold lead-ins per numbered item). Do NOT include a References section in markdown (it is appended automatically from the verified catalog).`;

  const tryAuthor = async (model: string) => {
    const res = await ai.models.generateContent({
      model,
      contents: prompt,
      config: {
        responseMimeType: "application/json",
        responseJsonSchema: WHITEPAPER_AUTHOR_RESPONSE_JSON_SCHEMA,
        thinkingConfig: {
          thinkingLevel: model === WHITEPAPER_FAST_MODEL ? ThinkingLevel.MEDIUM : ThinkingLevel.HIGH,
        },
        maxOutputTokens: 65_536,
      },
    });
    return JSON.parse(cleanJsonString(res.text || "{}"));
  };

  let parsed: any;
  try {
    parsed = await tryAuthor(WHITEPAPER_AUTHOR_MODEL);
  } catch (err: any) {
    console.warn(`[whitepaper] Author model ${WHITEPAPER_AUTHOR_MODEL} failed, falling back to ${WHITEPAPER_FAST_MODEL}:`, err?.message || err);
    parsed = await tryAuthor(WHITEPAPER_FAST_MODEL);
  }

  const keyMetrics: WhitePaperMetric[] = Array.isArray(parsed.keyMetrics)
    ? parsed.keyMetrics
        .slice(0, 4)
        .filter((m: any) => m?.label && m?.value)
        .map((m: any) => ({
          label: String(m.label).slice(0, 48),
          value: String(m.value).slice(0, 32),
          note: m.note ? String(m.note).slice(0, 80) : undefined,
        }))
    : [];

  const validSlotKinds = new Set(["chart", "diagram", "infographic", "photo"]);
  const declaredSlots: FigureSlotSpec[] = Array.isArray(parsed.figureSlots)
    ? parsed.figureSlots
        .filter((s: any) => s?.id)
        .map((s: any) => ({
          id: safeSeg(s.id, "fig-1"),
          sectionHeading: String(s.sectionHeading || "").slice(0, 140),
          expectedTopic: String(s.expectedTopic || "").slice(0, 320),
          recommendedKind: validSlotKinds.has(s.recommendedKind) ? s.recommendedKind : "infographic",
        }))
    : [];

  const markdown = String(parsed.markdown || "").trim();
  const figureSlots = extractSurroundingFigureContexts(markdown, declaredSlots);

  return {
    title: String(parsed.title || plan.title).trim(),
    subtitle: String(parsed.subtitle || plan.subtitle).trim(),
    abstract: String(parsed.abstract || plan.thesis || "").trim(),
    keyMetrics,
    markdown,
    figureSlots,
  };
}

// ---- Stage 2.5: Mechanical Acceptance & Citation Coverage Gate -------------

export interface WhitePaperContractReport {
  totalBodyParagraphs: number;
  citedBodyParagraphs: number;
  citationCoverage: number; // 0..1
  unknownCitations: number[]; // [N] where N < 1 || N > sourceCount
  unusedSourcesCount: number;
  emptySections: string[];
  placeholders: string[]; // TODO, TBD, TKTK, FIXME, [insert ...]
  weakestSections: Array<{ heading: string; coverage: number; uncitedCount: number }>;
  missingFigureAnchors: string[];
  passes: boolean;
  issues: string[];
}

const CITATION_BRACKET_RE = /\[(\d+(?:\s*,\s*\d+)*)\](?!\()/g;
const PLACEHOLDER_RE = /\b(?:TODO|TBD|TKTK|FIXME)\b|\[\s*insert\b[^\]]*\]|\blorem\s+ipsum\b/gi;
const TABLE_SEPARATOR_RE = /^\s*\|?(?:\s*:?-{2,}:?\s*\|)+\s*:?-{2,}:?\s*\|?\s*$/;
const FIGURE_ANCHOR_LINE_RE = /^\s*\{\{\s*FIGURE\s*:[^}]+\}\}\s*$/i;
const IMAGE_LINE_RE = /^\s*!\[[^\]]*\]\([^)]+\)\s*$/;
const FIGURE_CAPTION_LINE_RE = /^\s*\*Figure\s+\d+\s*[:.—–-].*\*\s*$/i;
const HORIZONTAL_RULE_RE = /^\s*(?:[-*_]\s*){3,}$/;
const REF_DEF_LINE_RE = /^\s*\[\d+\]:\s+\S+/;
const LIST_ITEM_RE = /^\s*(?:[-*+]|\d+[.)])\s+(.*)$/;
const HEADING_RE = /^(#{1,6})\s+(.+?)\s*#*$/;
const CODE_FENCE_RE = /^\s*(?:```|~~~)/;

function extractCitationNumbers(text: string): number[] {
  const nums: number[] = [];
  CITATION_BRACKET_RE.lastIndex = 0;
  let m: RegExpExecArray | null;
  while ((m = CITATION_BRACKET_RE.exec(text)) !== null) {
    for (const part of m[1].split(",")) {
      const n = Number(part.trim());
      if (Number.isInteger(n)) nums.push(n);
    }
  }
  return nums;
}

function escapeRegExp(literal: string): string {
  return literal.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
}

export function checkWhitePaperContract(
  markdown: string,
  sourceCount: number,
  expectedFigureIds?: string[],
): WhitePaperContractReport {
  const safeSourceCount = Math.max(0, Math.floor(Number(sourceCount) || 0));
  const normalized = String(markdown || "").replace(/\r\n/g, "\n");
  const lines = normalized.split("\n");

  const usedCitations = new Set<number>();
  const unknownCitationsSet = new Set<number>();
  const placeholderSet = new Set<string>();
  const emptySections: string[] = [];

  interface SectionTracker {
    heading: string;
    hasContent: boolean;
    total: number;
    cited: number;
  }

  const sections: SectionTracker[] = [];
  let currentL2: SectionTracker | null = null;
  let currentL3: { heading: string; hasContent: boolean } | null = null;

  const ensureSection = (): SectionTracker => {
    if (currentL2) return currentL2;
    const intro: SectionTracker = { heading: "Introduction", hasContent: false, total: 0, cited: 0 };
    currentL2 = intro;
    sections.push(intro);
    return intro;
  };

  const markContent = () => {
    if (currentL2) currentL2.hasContent = true;
    if (currentL3) currentL3.hasContent = true;
  };

  const scanLineCitations = (text: string) => {
    for (const n of extractCitationNumbers(text)) {
      if (n < 1 || n > safeSourceCount) {
        unknownCitationsSet.add(n);
      } else {
        usedCitations.add(n);
      }
    }
  };

  const scanPlaceholders = (text: string) => {
    PLACEHOLDER_RE.lastIndex = 0;
    let m: RegExpExecArray | null;
    while ((m = PLACEHOLDER_RE.exec(text)) !== null) {
      placeholderSet.add(m[0].trim());
    }
  };

  let totalBodyParagraphs = 0;
  let citedBodyParagraphs = 0;
  let paragraphBuffer: string[] = [];
  let inCodeFence = false;
  let inBlockquote = false;

  const flushParagraph = () => {
    inBlockquote = false;
    if (paragraphBuffer.length === 0) return;
    const rawBlock = paragraphBuffer.join(" ").replace(/\s+/g, " ").trim();
    paragraphBuffer = [];
    if (!rawBlock) return;
    const plainForLength = rawBlock.replace(/[*_`]/g, "").replace(/\s+/g, " ").trim();
    if (plainForLength.length < 40) return;

    const nums = extractCitationNumbers(rawBlock);
    const hasValidCitation = nums.some(n => n >= 1 && n <= safeSourceCount);
    const sec = ensureSection();
    sec.hasContent = true;
    sec.total++;
    totalBodyParagraphs++;
    if (hasValidCitation) {
      sec.cited++;
      citedBodyParagraphs++;
    }
  };

  for (const rawLine of lines) {
    const trimmed = rawLine.trim();

    if (CODE_FENCE_RE.test(rawLine)) {
      flushParagraph();
      if (!inCodeFence) markContent();
      inCodeFence = !inCodeFence;
      continue;
    }

    if (inCodeFence) {
      continue;
    }

    scanPlaceholders(rawLine);

    if (!trimmed) {
      flushParagraph();
      continue;
    }

    const headingMatch = HEADING_RE.exec(trimmed);
    if (headingMatch) {
      flushParagraph();
      const level = headingMatch[1].length;
      const headingText = headingMatch[2].trim();
      if (level <= 2) {
        if (currentL3 && !currentL3.hasContent) {
          emptySections.push(currentL3.heading);
        }
        currentL3 = null;
        if (currentL2 && !currentL2.hasContent) {
          emptySections.push(currentL2.heading);
        }
        currentL2 = { heading: headingText, hasContent: false, total: 0, cited: 0 };
        sections.push(currentL2);
      } else {
        if (currentL3 && !currentL3.hasContent) {
          emptySections.push(currentL3.heading);
        }
        currentL3 = { heading: headingText, hasContent: false };
      }
      continue;
    }

    if (
      HORIZONTAL_RULE_RE.test(trimmed)
      || FIGURE_ANCHOR_LINE_RE.test(trimmed)
      || IMAGE_LINE_RE.test(trimmed)
      || FIGURE_CAPTION_LINE_RE.test(trimmed)
      || REF_DEF_LINE_RE.test(trimmed)
    ) {
      flushParagraph();
      continue;
    }

    if (TABLE_SEPARATOR_RE.test(trimmed)) {
      flushParagraph();
      continue;
    }

    // Pipe-delimited GFM table rows: mark section non-empty and scan citations, but do not count table rows as uncited body paragraphs.
    if (trimmed.startsWith("|")) {
      flushParagraph();
      markContent();
      scanLineCitations(trimmed);
      continue;
    }

    markContent();
    scanLineCitations(trimmed);

    // Blockquote lines: strip leading '>' markers and buffer as prose
    if (trimmed.startsWith(">")) {
      if (!inBlockquote) flushParagraph();
      inBlockquote = true;
      const quoteBody = trimmed.replace(/^>+\s*/, "").trim();
      if (quoteBody) paragraphBuffer.push(quoteBody);
      continue;
    }

    if (inBlockquote) {
      flushParagraph();
    }

    // Bullet or numbered list items: start a fresh span per item so multi-line wrapped items stay intact
    const listMatch = LIST_ITEM_RE.exec(rawLine);
    if (listMatch) {
      flushParagraph();
      const itemBody = listMatch[1].trim();
      if (itemBody) {
        paragraphBuffer.push(itemBody);
      }
      continue;
    }

    paragraphBuffer.push(trimmed);
  }

  flushParagraph();
  if (currentL3 && !currentL3.hasContent) {
    emptySections.push(currentL3.heading);
  }
  if (currentL2 && !currentL2.hasContent) {
    emptySections.push(currentL2.heading);
  }

  const missingFigureAnchors: string[] = [];
  for (const figId of expectedFigureIds || []) {
    const cleanId = String(figId || "").trim();
    if (!cleanId) continue;
    const anchorRe = new RegExp(`\\{\\{\\s*FIGURE\\s*:\\s*${escapeRegExp(cleanId)}\\s*\\}\\}`, "i");
    if (!anchorRe.test(normalized)) {
      missingFigureAnchors.push(cleanId);
    }
  }

  const citationCoverage = totalBodyParagraphs > 0
    ? Number((citedBodyParagraphs / totalBodyParagraphs).toFixed(4))
    : 0;

  const unknownCitations = Array.from(unknownCitationsSet).sort((a, b) => a - b);
  const unusedSourcesCount = Math.max(0, safeSourceCount - usedCitations.size);
  const placeholders = Array.from(placeholderSet);

  const weakestSections = sections
    .filter(s => s.total > 0 && s.total - s.cited > 0)
    .map(s => ({
      heading: s.heading,
      coverage: Number((s.cited / s.total).toFixed(4)),
      uncitedCount: s.total - s.cited,
    }))
    .sort((a, b) => (a.coverage - b.coverage) || (b.uncitedCount - a.uncitedCount))
    .slice(0, 3);

  const issues: string[] = [];
  if (totalBodyParagraphs === 0) {
    issues.push("Document contains no substantive body paragraphs.");
  }
  if (safeSourceCount > 0 && totalBodyParagraphs > 0 && citationCoverage < 0.7) {
    issues.push(
      `Low citation coverage: ${Math.round(citationCoverage * 100)}% (${citedBodyParagraphs}/${totalBodyParagraphs} body paragraphs cited; target >= 70%).`,
    );
  }
  if (unknownCitations.length > 0) {
    issues.push(
      `Unknown citation reference(s) outside 1..${safeSourceCount}: ${unknownCitations.map(n => `[${n}]`).join(", ")}.`,
    );
  }
  if (emptySections.length > 0) {
    issues.push(`Empty section(s) with no substantive content: ${emptySections.join(", ")}.`);
  }
  if (placeholders.length > 0) {
    issues.push(`Unresolved placeholder(s) found: ${placeholders.join(", ")}.`);
  }
  if (missingFigureAnchors.length > 0) {
    issues.push(
      `Missing required figure anchor(s): ${missingFigureAnchors.map(id => `{{FIGURE:${id}}}`).join(", ")}.`,
    );
  }

  return {
    totalBodyParagraphs,
    citedBodyParagraphs,
    citationCoverage,
    unknownCitations,
    unusedSourcesCount,
    emptySections,
    placeholders,
    weakestSections,
    missingFigureAnchors,
    passes: issues.length === 0,
    issues,
  };
}

export function computeWhitePaperQualityScore(
  contract: WhitePaperContractReport,
  expectedFigureCount: number,
  reviewScore?: number,
): number {
  if (contract.totalBodyParagraphs === 0) return 0;

  const citationPts = Math.max(0, Math.min(1, contract.citationCoverage)) * 35;

  let contractPts = 25;
  contractPts -= Math.min(15, contract.unknownCitations.length * 6);
  contractPts -= Math.min(16, contract.placeholders.length * 8);
  contractPts -= Math.min(12, contract.emptySections.length * 6);
  contractPts = Math.max(0, contractPts);

  const figurePts = expectedFigureCount <= 0
    ? 15
    : ((expectedFigureCount - Math.min(expectedFigureCount, contract.missingFigureAnchors.length)) / expectedFigureCount) * 15;

  const hasNumericReview = typeof reviewScore === "number" && Number.isFinite(reviewScore);
  const reviewPts = hasNumericReview
    ? (Math.max(0, Math.min(100, reviewScore)) / 100) * 25
    : ((citationPts + contractPts + figurePts) / 75) * 22;

  return Math.max(0, Math.min(100, Math.round(citationPts + contractPts + figurePts + reviewPts)));
}

// ---- Stage 2.6: Full-Context Coherence & 3-Persona Editorial Review --------

export interface CoherenceReviewResult {
  draft: AuthoredDraft;
  contract: WhitePaperContractReport;
  citationCoverage: number;
  qualityScore: number;
  reviewScore?: number;
  editorialSummary: string;
  reviewApplied: boolean;
}

export async function coherenceAndReviewWhitePaper(
  ai: GoogleGenAI,
  query: string,
  plan: ResearchPlan,
  draft: AuthoredDraft,
  sources: GroundingSource[],
  editorialVoice: EditorialVoice = "briefer",
  expectedFigureIds: string[] = ["fig-1", "fig-2", "fig-3", "fig-4"],
): Promise<CoherenceReviewResult> {
  const voice = EDITORIAL_VOICES[normalizeEditorialVoice(editorialVoice)];
  const dateCtx = getCurrentDateContext();
  const initialContract = checkWhitePaperContract(draft.markdown, sources.length, expectedFigureIds);

  const sourceCatalog = sources
    .map((s, idx) => `[${idx + 1}] ${s.title} — ${s.uri}`)
    .join("\n");

  const contractDiagnostics = [
    `- Citation coverage: ${Math.round(initialContract.citationCoverage * 100)}% (${initialContract.citedBodyParagraphs}/${initialContract.totalBodyParagraphs} body paragraphs cited)`,
    initialContract.weakestSections.length > 0
      ? `- Weakest sections needing citations: ${initialContract.weakestSections.map(s => `${s.heading} (${Math.round(s.coverage * 100)}%, ${s.uncitedCount} uncited)`).join("; ")}`
      : "- Weakest sections: none",
    initialContract.unknownCitations.length > 0
      ? `- Unknown [N] citations to fix or remove (valid range 1..${sources.length}): ${initialContract.unknownCitations.map(n => `[${n}]`).join(", ")}`
      : "- Unknown citations: none",
    initialContract.placeholders.length > 0
      ? `- Placeholders to eliminate completely: ${initialContract.placeholders.join(", ")}`
      : "- Placeholders: none",
    initialContract.emptySections.length > 0
      ? `- Empty sections to fill or merge: ${initialContract.emptySections.join(", ")}`
      : "- Empty sections: none",
    initialContract.missingFigureAnchors.length > 0
      ? `- Missing figure anchors to restore on standalone lines: ${initialContract.missingFigureAnchors.map(id => `{{FIGURE:${id}}}`).join(", ")}`
      : `- All required figure anchors present (${expectedFigureIds.map(id => `{{FIGURE:${id}}}`).join(", ")}) — PRESERVE ALL OF THEM!`,
  ].join("\n");

  const prompt = `You are executing a single-pass FULL-CONTEXT COHERENCE & 3-PERSONA EDITORIAL REVIEW on a draft white paper.

TODAY'S DATE: ${dateCtx.fullDate} (${dateCtx.monthYear}).
TOPIC: "${query}"
TITLE: ${draft.title}
SUBTITLE: ${draft.subtitle}

COMMISSIONED EDITORIAL VOICE: ${voice.name} ("${voice.id}")
- Style Guidance: ${voice.styleGuidance}
- Tone Guidance: ${voice.toneGuidance}
- Analytical Lens: ${voice.analyticalLens}
- Reviewer Emphasis (ENFORCE STRICTLY): ${voice.reviewerEmphasis}

${plan.subQuestions.length > 0 ? `SUB-QUESTIONS TO VERIFY COVERAGE:\n${plan.subQuestions.map((q, i) => `${i + 1}. ${q}`).join("\n")}\n` : ""}
${plan.expectedDisagreements.length > 0 ? `EXPECTED DISAGREEMENTS TO RECONCILE HONESTLY:\n${plan.expectedDisagreements.map((d, i) => `${i + 1}. ${d}`).join("\n")}\n` : ""}
MECHANICAL CONTRACT DIAGNOSTICS (FIX EVERY ISSUE LISTED BELOW):
${contractDiagnostics}

VERIFIED SOURCE CATALOG (ONLY cite numbers 1..${Math.max(1, sources.length)}):
${sourceCatalog || "(No numbered catalog sources provided.)"}

APPLY ALL THREE EDITORIAL PERSONAS IN ONE COHESIVE REVISION:
1. DOMAIN EXPERT: Verify technical accuracy, ensure 100% temporal consistency with ${dateCtx.fullDate} (current ${dateCtx.currentYear} state of the art vs. clearly labeled historical baselines), and reconcile or transparently contrast source disagreements.
2. SKEPTICAL READER: Tighten or qualify unsupported claims, attach verified inline [N] citations from the catalog to uncited claim-bearing paragraphs (especially in weakest sections), fix or remove every unknown [N] citation outside 1..${sources.length}, and eliminate all hype, filler, and placeholders (TODO/TBD/TKTK/FIXME/[insert ...]).
3. SENIOR EDITOR: Enforce "${voice.name}" voice (${voice.reviewerEmphasis}), eliminate cross-section repetition, ensure crisp transitions and smooth narrative coherence, keep every section substantive (no empty headings), and PRESERVE ALL FOUR figure anchors on their own standalone lines: ${expectedFigureIds.map(id => `{{FIGURE:${id}}}`).join(", ")}.

CURRENT ABSTRACT:
${draft.abstract}

CURRENT DRAFT MARKDOWN:
${draft.markdown}

Return ONLY valid JSON matching this schema:
{
  "reviewScore": 88,
  "editorialSummary": "1-2 concise sentences summarizing key 3-persona checks and improvements applied",
  "abstract": "Polished 110-160 word Executive Abstract",
  "markdown": "Complete revised GitHub-Flavored Markdown body (WITHOUT top # Title or References section, and NEVER truncated)"
}`;

  try {
    let parsed: any = null;
    const reviewModels = Array.from(new Set([WHITEPAPER_CARBON_MODEL, WHITEPAPER_AUTHOR_MODEL, WHITEPAPER_FAST_MODEL]));
    let lastReviewErr: unknown;
    for (const model of reviewModels) {
      try {
        const res = await ai.models.generateContent({
          model,
          contents: prompt,
          config: {
            responseMimeType: "application/json",
            responseJsonSchema: WHITEPAPER_REVIEW_RESPONSE_JSON_SCHEMA,
            thinkingConfig: {
              // Carbon 4 hits 504 DEADLINE_EXCEEDED at HIGH thinking on 4,500+ word Deep Research drafts;
              // MEDIUM preserves full 3-persona editorial rigor while completing reliably inside gateway timeouts.
              thinkingLevel: (model === WHITEPAPER_FAST_MODEL || model === WHITEPAPER_CARBON_MODEL)
                ? ThinkingLevel.MEDIUM
                : ThinkingLevel.HIGH,
            },
            maxOutputTokens: 65_536,
          },
        });
        parsed = JSON.parse(cleanJsonString(res.text || "{}"));
        break;
      } catch (reviewErr: any) {
        lastReviewErr = reviewErr;
        console.warn(`[whitepaper] 3-persona coherence review (${model}) failed:`, String(reviewErr?.message || reviewErr).slice(0, 160));
      }
    }
    if (!parsed) throw lastReviewErr || new Error("Coherence review failed across candidate models");
    const rawReviewScore = typeof parsed.reviewScore === "number"
      ? parsed.reviewScore
      : typeof parsed.reviewScore === "string" && parsed.reviewScore.trim() !== ""
        ? Number(parsed.reviewScore)
        : NaN;
    const reviewScore = Number.isFinite(rawReviewScore)
      ? Math.max(0, Math.min(100, Math.round(rawReviewScore)))
      : undefined;
    const editorialSummary = typeof parsed.editorialSummary === "string"
      ? parsed.editorialSummary.trim().slice(0, 400)
      : "";
    const revisedMarkdown = typeof parsed.markdown === "string" ? parsed.markdown.trim() : "";
    const revisedAbstract = typeof parsed.abstract === "string" && parsed.abstract.trim().length >= 60
      ? parsed.abstract.trim()
      : draft.abstract;

    const isTruncated = !revisedMarkdown
      || (draft.markdown.length >= 600 && revisedMarkdown.length < draft.markdown.length * 0.65);

    if (!isTruncated) {
      const revisedContract = checkWhitePaperContract(revisedMarkdown, sources.length, expectedFigureIds);
      const regressedFigures = revisedContract.missingFigureAnchors.length > initialContract.missingFigureAnchors.length;
      const regressedPlaceholders = revisedContract.placeholders.length > initialContract.placeholders.length;
      const regressedUnknowns = revisedContract.unknownCitations.length > initialContract.unknownCitations.length;
      const regressedCoverage = revisedContract.totalBodyParagraphs > 0
        && revisedContract.citationCoverage + 0.05 < initialContract.citationCoverage;

      if (
        revisedContract.totalBodyParagraphs > 0
        && !regressedFigures
        && !regressedPlaceholders
        && !regressedUnknowns
        && !regressedCoverage
      ) {
        const updatedDraft: AuthoredDraft = {
          ...draft,
          abstract: revisedAbstract,
          markdown: revisedMarkdown,
          figureSlots: extractSurroundingFigureContexts(revisedMarkdown, draft.figureSlots),
        };
        const qualityScore = computeWhitePaperQualityScore(revisedContract, expectedFigureIds.length, reviewScore);
        return {
          draft: updatedDraft,
          contract: revisedContract,
          citationCoverage: revisedContract.citationCoverage,
          qualityScore,
          reviewScore,
          editorialSummary,
          reviewApplied: true,
        };
      }
      console.warn(
        `[whitepaper] Coherence pass rejected (regressedFigures=${regressedFigures}, regressedPlaceholders=${regressedPlaceholders}, regressedUnknowns=${regressedUnknowns}, regressedCoverage=${regressedCoverage}); keeping original draft.`,
      );
    } else {
      console.warn(
        `[whitepaper] Coherence pass returned truncated markdown (${revisedMarkdown.length} vs ${draft.markdown.length} chars); keeping original draft.`,
      );
    }

    const fallbackQuality = computeWhitePaperQualityScore(initialContract, expectedFigureIds.length, reviewScore);
    return {
      draft,
      contract: initialContract,
      citationCoverage: initialContract.citationCoverage,
      qualityScore: fallbackQuality,
      reviewScore,
      editorialSummary,
      reviewApplied: false,
    };
  } catch (err: any) {
    console.warn("[whitepaper] Coherence & 3-persona review failed (keeping original draft):", err?.message || err);
    const fallbackQuality = computeWhitePaperQualityScore(initialContract, expectedFigureIds.length);
    return {
      draft,
      contract: initialContract,
      citationCoverage: initialContract.citationCoverage,
      qualityScore: fallbackQuality,
      editorialSummary: "",
      reviewApplied: false,
    };
  }
}

// ---- Stage 3: Visual Art Director & Hybrid Visual Studio -------------------

async function planVisualAssets(
  ai: GoogleGenAI,
  draft: AuthoredDraft,
  style: ReportStyle,
): Promise<VisualBrief[]> {
  const artDir = styleArtDirection(style);
  const slotById = new Map(draft.figureSlots.map(s => [s.id.toLowerCase(), s]));
  const slotContractText = draft.figureSlots
    .map((slot, idx) => [
      `- ${slot.id} (Figure ${idx + 1}):`,
      `  Section: ${slot.sectionHeading}`,
      `  Recommended Kind: ${slot.recommendedKind}`,
      `  Required Topic (MUST MATCH PROSE 1-to-1): ${slot.expectedTopic}`,
      slot.surroundingContext ? `  Exact Surrounding Prose: "${slot.surroundingContext}"` : "",
    ].filter(Boolean).join("\n"))
    .join("\n\n");

  const isTufte = style === "tufte";
  const tufteVisualRules = isTufte
    ? `\nCRISPY / TUFTE DATA-VIZ INTEGRITY CONTRACT (MANDATORY FOR THIS EDITION):
- FINDING-FIRST TITLES: Every chart title MUST state the empirical takeaway or finding (e.g., "AI Infrastructure Capex Tripled to $300B While Entry-Level Hiring Stalled"), NEVER a generic variable label ("Capex by Year", "Metric Comparison").
- TUFTE-NATIVE CHART SELECTION: Prefer \`slopegraph\` (renderMode="svg_slopegraph") for 2-period before/after comparisons, \`dotPlot\` (renderMode="svg_dot_plot") for ranked comparisons across categories, and \`smallMultiples\` (renderMode="svg_small_multiples") with SHARED IDENTICAL UNITS across panels (NEVER dual y-axes!).
- ZERO PIE / DONUT CHARTS: NEVER emit \`chartSpec.kind="donut"\` under Crispy — always express composition or ranked shares using \`dotPlot\`, sorted \`horizontalBar\`, or \`slopegraph\`.
- GRAY-FIRST FOCAL HIGHLIGHTING: Set \`highlight: true\` on AT MOST ONE focal point/item/node per chart so Crispy renders a single vermilion-crimson (#A62C2B) highlight against calm neutral gray peers.
- INLINE SPARKLINES CONTEXT: Booktabs tables and KPI notes in the manuscript may already carry word-sized inline \`spark(v1, v2, ...)\` trends — never duplicate a table's numbers in a redundant chart.\n`
    : "";

  const prompt = `You are a Publication Visual Art Director trained in subtractive research visualization (one unboxed subject at full scale on seamless #FFFFFF ground, tabular numbers, single restrained focal accent, zero chartjunk).

TITLE: ${draft.title}
SUBTITLE: ${draft.subtitle}
VISUAL STYLE SYSTEM: ${artDir}
${tufteVisualRules}
MANDATORY FIGURE SLOT CONTRACT (CRITICAL — DO NOT SWAP OR DEVIATE FROM EACH FIGURE'S EXACT TOPIC):
${slotContractText}

WHITE PAPER EXCERPT (contains {{FIGURE:fig-1}} through {{FIGURE:fig-4}}):
${draft.markdown.slice(0, 14_000)}

ROUTING BY VISUAL FAMILY (CHOOSE THE BEST FIT FOR EACH SLOT):
1. Tables & spec matrices ALREADY live as native Markdown tables in the white paper — NEVER create a chart or image that duplicates an adjacent Markdown table!
2. Quantitative charts, multi-metric comparisons, timelines, and software/process flows -> EXACT DETERMINISTIC SVG ("chartSpec"):
   - 2-period before/after comparisons across 3-8 items (HIGHEST priority for before/after shifts): kind="chart", renderMode="svg_slopegraph", chartSpec.kind="slopegraph" with "slopeColumns": ["Start Period", "End Period"] and "slopeItems": [{ "label": "Segment", "startValue": 12, "endValue": 38, "highlight": true }].
   - Ranked comparisons across categories (high data-ink ratio): kind="chart", renderMode="svg_dot_plot", chartSpec.kind="dotPlot" with "points": [{ "label": "Category", "value": 42, "highlight": true }].
   - Quantitative data (>=3 verified numbers from the white paper): kind="chart", renderMode="svg_chart", chartSpec.kind in ${isTufte ? `["horizontalBar","bar","line","waterfall","slopegraph","dotPlot"] (NEVER "donut"!)` : `["bar","horizontalBar","line","donut","waterfall","slopegraph","dotPlot"]`}.
   - Comparing 2-4 related metrics across categories (ALWAYS prefer over dual axes; keep SHARED IDENTICAL UNITS across panels!): kind="chart", renderMode="svg_small_multiples", chartSpec.kind="smallMultiples" with "panels": [{ "title", "unit", "categories", "values", "highlightIndex" }].
   - Chronological milestones / roadmaps: kind="chart", renderMode="svg_timeline", chartSpec.kind="timeline" with "milestones": [{ "date", "label", "detail", "highlight" }].
   - Software pipelines, AI agent loops, architecture stacks, decision workflows (crisp exact text, zero garbled raster labels!): kind="diagram", renderMode="svg_flow", chartSpec.kind="flow" with "nodes": [{ "id", "label", "sublabel", "lane", "highlight" }] and "edges": [{ "from", "to", "label" }].
3. Hardware cutaways, physical assemblies, layered devices, anatomy -> TRANSPARENT CUTOUT + SVG LEADER CALLOUTS ("cutout_annotated"):
   - kind="diagram", renderMode="cutout_annotated", with "cutoutSpec": { "subjectPrompt": "Isolated, centered, 100% TEXT-FREE physical cutaway / exploded isometric assembly on transparent background...", "callouts": [{ "label": "<=24 chars", "detail": "<=32 chars", "side": "left|right", "targetX": 0.35, "targetY": 0.4, "highlight": true }] }.
   - Provide 4 to 6 concise callouts balanced across "left" and "right" margins with accurate normalized (targetX, targetY) coordinates inside [0.15..0.85]. NEVER ask for text inside subjectPrompt!
4. Maps, biology, natural science, editorial scenes, physical metaphors -> DIRECT NANO BANANA 3 ("nano_banana_direct"):
   - kind="diagram" | "infographic" | "photo", renderMode="nano_banana_direct", prompt specifying uniform seamless flat #FFFFFF ground (no card frame, no shadows, no warm cream/beige background), 3:2 editorial composition, minimal short labels only (or zero text on editorial scenes), single restrained accent + neutral grays.

ADAPTIVE RESTRAINT & VARIETY:
- Always emit "cover" PLUS 2 to 4 figure assets (subset of fig-1..fig-4).
- Include all 4 figures when the white paper has 4 distinct, evidence-backed visual opportunities; emit 2 to 3 figures on text-first conceptual topics rather than forcing filler.
- NEVER repeat the same chart kind twice (e.g. pair a slopegraph or dotPlot with smallMultiples, flow, timeline, or cutout_annotated).
- Use concise finding-first declarative sentence-case titles ("AI Infrastructure Capex Tripled to $300B While Entry-Level Hiring Stalled", NOT generic "Capex by Year"). Avoid subtitles, buzzwords, raw slugs, or em dashes.

Return valid JSON:
{
  "assets": [
    {
      "id": "cover",
      "kind": "cover",
      "renderMode": "nano_banana_direct",
      "title": "Cover hero artwork title",
      "caption": "Editorial cover illustration",
      "prompt": "Detailed studio art-direction prompt for a 16:9 widescreen editorial hero cover visual matching the style system. CRITICAL: ZERO text, ZERO words, ZERO letters, ZERO numbers, ZERO logos inside the cover image — pure high-end editorial visual composition."
    },
    {
      "id": "fig-1",
      "kind": "chart | diagram | infographic | photo",
      "renderMode": "svg_chart | svg_slopegraph | svg_dot_plot | svg_small_multiples | svg_timeline | svg_flow | cutout_annotated | nano_banana_direct",
      "title": "Concise finding-first declarative sentence-case title fulfilling fig-1 slot contract",
      "caption": "1-2 sentence publication caption interpreting what Figure 1 shows. DO NOT start with 'Figure 1:' and DO NOT include '(Source: ...)' inside caption.",
      "sourceNote": "Source: Named sources from the white paper [1][2]",
      "chartSpec": { "...include for svg_chart / svg_slopegraph / svg_dot_plot / svg_small_multiples / svg_timeline / svg_flow..." },
      "cutoutSpec": { "...include ONLY for cutout_annotated..." },
      "prompt": "...include ONLY for nano_banana_direct..."
    }
  ]
}

STRICT ALIGNMENT & QUALITY RULES:
1. NEVER mismatch a figure with its surrounding prose! Every asset fig-1..fig-4 MUST depict the exact topic stated in its slot contract and Exact Surrounding Prose above.
2. For any numeric chartSpec, EVERY number MUST come directly from verified figures in the white paper text above. Keep labels concise and uniquely distinguishing. Set \`highlight: true\` on AT MOST ONE focal bar/point/slope item/milestone/node carrying the main takeaway.
3. NEVER prefix captions with "Figure N:" and NEVER append "(Source: ...)" inside "caption" (put attribution exclusively in "sourceNote").`;

  const res = await ai.models.generateContent({
    model: WHITEPAPER_FAST_MODEL,
    contents: prompt,
    config: {
      responseMimeType: "application/json",
      thinkingConfig: { thinkingLevel: ThinkingLevel.LOW },
      maxOutputTokens: 32_768,
    },
  });
  const parsed = JSON.parse(cleanJsonString(res.text || "{}"));
  const rawList: any[] = Array.isArray(parsed.assets) ? parsed.assets : [];

  const validKinds = new Set<WhitePaperAssetKind>(["cover", "chart", "diagram", "infographic", "photo"]);
  const validRenderModes = new Set<VisualRenderMode>([
    "svg_chart",
    "svg_slopegraph",
    "svg_dot_plot",
    "svg_flow",
    "svg_timeline",
    "svg_small_multiples",
    "cutout_annotated",
    "nano_banana_direct",
  ]);
  const out: VisualBrief[] = [];
  for (const item of rawList.slice(0, 5)) {
    const id = safeSeg(item?.id, `fig-${out.length}`);
    const kind: WhitePaperAssetKind = validKinds.has(item?.kind) ? item.kind : (id === "cover" ? "cover" : "infographic");
    const renderMode: VisualRenderMode | undefined = validRenderModes.has(item?.renderMode) ? item.renderMode : undefined;
    const sourceNote = item?.sourceNote ? String(item.sourceNote).slice(0, 160) : undefined;
    const rawCaption = String(item?.caption || item?.title || "").slice(0, 320);
    const cleanedCaption = cleanFigureCaption(rawCaption, sourceNote) || String(item?.title || "").slice(0, 140);

    let cutoutSpec: CutoutPlanSpec | undefined;
    if (item?.cutoutSpec && typeof item.cutoutSpec === "object") {
      const subjectPrompt = String(item.cutoutSpec.subjectPrompt || "").trim().slice(0, 1200);
      const rawCallouts = Array.isArray(item.cutoutSpec.callouts) ? item.cutoutSpec.callouts : [];
      const callouts: AnnotatedCutoutCallout[] = rawCallouts
        .filter((c: any) => String(c?.label || "").trim().length > 0 && Number.isFinite(Number(c?.targetX)) && Number.isFinite(Number(c?.targetY)))
        .slice(0, 6)
        .map((c: any, idx: number) => ({
          label: String(c.label).trim().slice(0, 36),
          detail: c.detail ? String(c.detail).trim().slice(0, 48) : undefined,
          side: c.side === "left" || c.side === "right" ? c.side : (idx % 2 === 0 ? "left" : "right"),
          targetX: Math.max(0.08, Math.min(0.92, Number(c.targetX))),
          targetY: Math.max(0.08, Math.min(0.92, Number(c.targetY))),
          highlight: Boolean(c.highlight),
        }));
      if (subjectPrompt.length >= 12 && callouts.length >= 2) {
        cutoutSpec = {
          subjectPrompt,
          omitHeading: Boolean(item.cutoutSpec.omitHeading),
          callouts,
        };
      }
    }

    const matchedSlot = slotById.get(id.toLowerCase());
    const cleanTitle = String(item?.title || draft.title).slice(0, 140);
    const chartSpec = item?.chartSpec && typeof item.chartSpec === "object"
      ? sanitizeWhitePaperChartSpec(item.chartSpec as PublicationChartSpec, cleanTitle, sourceNote, renderMode)
      : undefined;
    out.push({
      id,
      kind,
      renderMode,
      title: cleanTitle,
      caption: cleanedCaption,
      sourceNote,
      prompt: item?.prompt ? String(item.prompt).slice(0, 1600) : undefined,
      chartSpec,
      cutoutSpec,
      surroundingContext: matchedSlot?.surroundingContext,
    });
  }

  // Ensure at least a cover exists even if JSON was partial
  if (!out.some(a => a.id === "cover")) {
    out.unshift({
      id: "cover",
      kind: "cover",
      renderMode: "nano_banana_direct",
      title: draft.title,
      caption: "Editorial cover artwork",
      prompt: `Minimalist editorial cover illustration representing ${draft.title}. ${artDir} No text, no words, no watermarks.`,
    });
  }
  return out;
}

export function hasValidChartData(spec?: PublicationChartSpec): boolean {
  if (!spec) return false;
  if (spec.kind === "line") {
    return Array.isArray(spec.categories) && spec.categories.length >= 2
      && Array.isArray(spec.series) && spec.series.length >= 1
      && spec.series.some(s => Array.isArray(s.values) && s.values.filter(v => Number.isFinite(Number(v))).length >= 2);
  }
  if (spec.kind === "slopegraph") {
    return Array.isArray(spec.slopeItems)
      && spec.slopeItems.filter(
        item =>
          String(item?.label || "").trim().length > 0
          && Number.isFinite(Number(item?.startValue))
          && Number.isFinite(Number(item?.endValue)),
      ).length >= 2;
  }
  if (spec.kind === "timeline") {
    const validMilestones = Array.isArray(spec.milestones)
      && spec.milestones.filter(m => String(m?.label || "").trim().length > 0).length >= 2;
    const validPoints = Array.isArray(spec.points)
      && spec.points.filter(p => String(p?.label || "").trim().length > 0 && Number.isFinite(Number(p?.value))).length >= 2;
    return validMilestones || validPoints;
  }
  if (spec.kind === "flow") {
    return Array.isArray(spec.nodes)
      && spec.nodes.filter(n => String(n?.id || "").trim().length > 0 && String(n?.label || "").trim().length > 0).length >= 2;
  }
  if (spec.kind === "smallMultiples") {
    return Array.isArray(spec.panels)
      && spec.panels.filter(
        p => Array.isArray(p?.categories) && Array.isArray(p?.values)
          && p.categories.length >= 2
          && p.values.filter(v => Number.isFinite(Number(v))).length >= 2,
      ).length >= 2;
  }
  return Array.isArray(spec.points) && spec.points.filter(p => Number.isFinite(Number(p?.value))).length >= 2;
}

function hasValidCutoutSpec(spec?: CutoutPlanSpec): boolean {
  return Boolean(
    spec
    && typeof spec.subjectPrompt === "string"
    && spec.subjectPrompt.trim().length >= 12
    && Array.isArray(spec.callouts)
    && spec.callouts.filter(c => String(c?.label || "").trim().length > 0 && Number.isFinite(c?.targetX) && Number.isFinite(c?.targetY)).length >= 2,
  );
}

export type GoogleImageAspectRatio = "16:9" | "3:2" | "4:3" | "3:4" | "2:3" | "4:5" | "5:4" | "1:1" | "21:9";

export interface GoogleImageGenOptions {
  background?: "AUTO" | "TRANSPARENT" | "OPAQUE";
  outputMimeType?: "image/png" | "image/jpeg";
  referenceImages?: Array<{ data: Buffer; mimeType: string }>;
  /**
   * Nano Banana 3 thinking level (`MINIMAL` | `MEDIUM` | `HIGH`).
   * NEVER accepts `LOW` (HTTP 400 on gemini-nano-banana-3).
   * Stripped automatically on non-Nano-Banana-3 fallback models.
   */
  thinkingLevel?: "MINIMAL" | "MEDIUM" | "HIGH";
  /** Optional Nano Banana 3 specialized task (`SVG_LAYERING` or `UPSCALE`). */
  task?: "SVG_LAYERING" | "UPSCALE";
}

function mapNanoBananaThinkingLevel(level?: "MINIMAL" | "MEDIUM" | "HIGH"): ThinkingLevel | undefined {
  if (level === "HIGH") return ThinkingLevel.HIGH;
  if (level === "MEDIUM") return ThinkingLevel.MEDIUM;
  if (level === "MINIMAL") return ThinkingLevel.MINIMAL;
  return undefined;
}

function isUnsupportedImageConfigError(err: unknown): boolean {
  const msg = String((err as any)?.message || err || "");
  const status = Number((err as any)?.status || (err as any)?.code || 0);
  const looksLike400 =
    status === 400
    || /\b400\b|INVALID_ARGUMENT|BAD_REQUEST|not supported|unsupported|unknown name|cannot find field/i.test(msg);
  if (!looksLike400) return false;
  return /background|output_?mime_?type|image_?config|transparency|thinking_?config|thinking_?level|svg_?layering|upscale|\btask\b/i.test(msg);
}

export async function generateImageWithGoogleModel(
  ai: GoogleGenAI,
  prompt: string,
  preferredModel: string,
  aspectRatio: GoogleImageAspectRatio = "16:9",
  imageSize: "1K" | "2K" | "4K" = "2K",
  options?: GoogleImageGenOptions,
): Promise<{ data: Buffer; mimeType: string; model: string; svgText?: string }> {
  const wantsBackground = Boolean(options?.background);
  const wantsNb3Feature = wantsBackground || Boolean(options?.task);
  const baseCandidates = wantsNb3Feature
    ? [WHITEPAPER_IMAGE_MODEL, preferredModel, WHITEPAPER_IMAGE_FALLBACK_MODEL]
    : [preferredModel, WHITEPAPER_IMAGE_FALLBACK_MODEL];
  const candidates = baseCandidates.filter((v, i, a) => Boolean(v) && a.indexOf(v) === i);
  const sizesToTry: Array<"1K" | "2K" | "4K"> = imageSize === "4K" ? ["4K", "2K"] : [imageSize];
  const contents = options?.referenceImages?.length
    ? [
        ...options.referenceImages.map(ref => ({
          inlineData: {
            mimeType: ref.mimeType || "image/png",
            data: ref.data.toString("base64"),
          },
        })),
        { text: prompt },
      ]
    : prompt;
  const mappedThinking = mapNanoBananaThinkingLevel(options?.thinkingLevel);

  let lastErr: any;
  for (const model of candidates) {
    const isNanoBanana3 = /nano-banana-3/i.test(model);
    for (const size of sizesToTry) {
      const buildImageConfig = (includeBg: boolean, includeMime: boolean, includeTask: boolean): ImageConfig => {
        const cfg: ImageConfig = {
          aspectRatio,
          imageSize: size,
        };
        if (includeBg && options?.background) {
          cfg.background = options.background as Background;
          if (includeMime) {
            cfg.outputMimeType = options.outputMimeType || "image/png";
          }
        } else if (includeMime && options?.outputMimeType) {
          cfg.outputMimeType = options.outputMimeType;
        }
        if (includeTask && options?.task) {
          cfg.task = options.task as ImageTask;
        }
        return cfg;
      };

      // Keep Nano Banana 3 native features intact on gemini-nano-banana-3; strip them on non-NB3
      // fallback models so fallbacks never 400 on unsupported fields.
      const allowBgOnModel = !wantsBackground || isNanoBanana3;
      const allowMimeOnModel = isNanoBanana3 || !wantsBackground;
      const allowTaskOnModel = isNanoBanana3 && Boolean(options?.task);
      const allowThinkingOnModel = isNanoBanana3 && Boolean(mappedThinking);
      const attempts: Array<{ label: string; imageConfig: ImageConfig; thinkingLevel?: ThinkingLevel }> = [
        {
          label: "primary",
          imageConfig: buildImageConfig(allowBgOnModel, allowMimeOnModel, allowTaskOnModel),
          ...(allowThinkingOnModel ? { thinkingLevel: mappedThinking } : {}),
        },
      ];

      for (let attemptIdx = 0; attemptIdx < attempts.length; attemptIdx++) {
        const attempt = attempts[attemptIdx];
        try {
          const wantsSvgText = attempt.imageConfig.task === ImageTask.SVG_LAYERING;
          const reqConfig: Record<string, any> = {
            responseModalities: wantsSvgText ? ["TEXT", "IMAGE"] : ["IMAGE"],
            imageConfig: attempt.imageConfig,
          };
          if (attempt.thinkingLevel) {
            reqConfig.thinkingConfig = { thinkingLevel: attempt.thinkingLevel };
          }
          const res = await ai.models.generateContent({
            model,
            contents,
            config: reqConfig,
          });
          const parts = res.candidates?.[0]?.content?.parts || [];
          const textBlob = wantsSvgText
            ? parts
                .filter((p: any) => typeof p.text === "string" && !p.thought)
                .map((p: any) => p.text)
                .join("\n")
            : "";
          const sanitizedSvg = /<svg(?=[\s/>])/i.test(textBlob) ? sanitizeSvgMarkup(textBlob) : "";
          const img = parts.find((p: any) => p.inlineData?.data && p.inlineData?.mimeType?.startsWith("image/"));
          if (img?.inlineData?.data) {
            const rawMime = String(img.inlineData.mimeType || "");
            const rawBuf = Buffer.from(img.inlineData.data, "base64");
            if (isSvgAssetBlob(rawMime, undefined, rawBuf)) {
              const cleanInlineSvg = sanitizeSvgMarkup(rawBuf.toString("utf8"));
              if (cleanInlineSvg) {
                return {
                  data: Buffer.from(cleanInlineSvg, "utf8"),
                  mimeType: "image/svg+xml",
                  model,
                  svgText: cleanInlineSvg,
                };
              }
            } else {
              const safeRasterMime = normalizeSafeRasterMime(rawMime);
              if (safeRasterMime) {
                return {
                  data: rawBuf,
                  mimeType: safeRasterMime,
                  model,
                  ...(sanitizedSvg ? { svgText: sanitizedSvg } : {}),
                };
              }
            }
          }
          if (sanitizedSvg) {
            return {
              data: Buffer.from(sanitizedSvg, "utf8"),
              mimeType: "image/svg+xml",
              model,
              svgText: sanitizedSvg,
            };
          }
          lastErr = new Error(`Model ${model} (${size}) returned no image data`);
        } catch (err: any) {
          lastErr = err;
          console.warn(
            `[whitepaper] Image model ${model} (${size}${attempt.label !== "primary" ? `, ${attempt.label}` : ""}) failed:`,
            String(err?.message || err).slice(0, 160),
          );

          if (attempt.label === "primary" && isUnsupportedImageConfigError(err)) {
            const msg = String(err?.message || err || "");
            if (isNanoBanana3 && /thinking_?config|thinking_?level/i.test(msg) && attempt.thinkingLevel) {
              attempts.push({
                label: "without-thinkingConfig",
                imageConfig: attempt.imageConfig,
              });
            } else if (isNanoBanana3 && /svg_?layering|upscale|\btask\b/i.test(msg) && attempt.imageConfig.task) {
              attempts.push({
                label: "without-task",
                imageConfig: buildImageConfig(Boolean(attempt.imageConfig.background), Boolean(attempt.imageConfig.outputMimeType), false),
                ...(attempt.thinkingLevel ? { thinkingLevel: attempt.thinkingLevel } : {}),
              });
            } else if (
              isNanoBanana3
              && /output_?mime_?type/i.test(msg)
              && attempt.imageConfig.outputMimeType
              && attempt.imageConfig.background
            ) {
              // Retry nano-banana-3 preserving native background while omitting outputMimeType
              attempts.push({
                label: "without-outputMimeType",
                imageConfig: buildImageConfig(true, false, Boolean(attempt.imageConfig.task)),
                ...(attempt.thinkingLevel ? { thinkingLevel: attempt.thinkingLevel } : {}),
              });
            } else if (attempt.imageConfig.background || attempt.imageConfig.outputMimeType || attempt.imageConfig.task || attempt.thinkingLevel) {
              // Explicit 400 on background/imageConfig -> retry without optional fields
              attempts.push({
                label: "stripped-imageConfig",
                imageConfig: buildImageConfig(false, false, false),
              });
            }
          }
        }
      }
    }
  }
  throw lastErr || new Error("Image generation failed");
}

export type VisualAuditMode = "cover" | "cutout" | "figure";

export interface VisualAuditResult {
  pass: boolean;
  severity: "ok" | "fix" | "drop";
  issues: string[];
  fixPrompt?: string;
}

/**
 * Multimodal Visual QA audit modeled on Google DemoLab research-visuals:
 * inspects generated Nano Banana 3 rasters for spelling errors, garbled glyphs, unwanted baked-in
 * text on cutouts/covers, wrong arrow directions, clipping, warm-ground/card-box bleed, and
 * mismatch against surrounding prose. Always fails open if the audit model itself errors.
 */
export async function auditVisualAssetWithVision(
  ai: GoogleGenAI,
  image: { data: Buffer; mimeType: string },
  brief: VisualBrief,
  mode: VisualAuditMode,
): Promise<VisualAuditResult> {
  if (!image?.data?.length || !image.mimeType?.startsWith("image/") || image.mimeType.includes("svg")) {
    return { pass: true, severity: "ok", issues: [] };
  }
  const checklist = mode === "cutout"
    ? [
        "1. MUST BE 100% TEXT-FREE: fail with severity='fix' if ANY text, words, letters, numbers, labels, arrows, or leader lines appear anywhere in the image.",
        "2. Subject isolation & framing: subject must be cleanly centered, unclipped, on a transparent/clean isolated ground with NO rectangular card box, border, or opaque poster background.",
        "3. Factual accuracy: object/cutaway must accurately match the requested physical/hardware subject.",
      ].join("\n")
    : mode === "cover"
      ? [
          "1. MUST BE 100% TEXT-FREE: fail with severity='fix' if ANY words, letters, watermarks, or garbled title text appear on the cover art.",
          "2. Visual integrity: no severe anatomical/geometric glitches, awkward cropping, or low-contrast muddy composition.",
        ].join("\n")
      : [
          "1. Spelling & legibility: fail if ANY visible label has misspelled words, garbled glyphs, overlapping text, or clipped edges.",
          "2. Factual & directional accuracy: check arrow directions, units, and numeric values against the surrounding prose below; fail if numbers/units contradict prose.",
          "3. Subtractive craft: background should be clean, uniform, and seamless (flag heavy card boxes, drop shadows, or warm beige/cream border artifacts if severe).",
        ].join("\n");

  const auditPrompt = `You are a strict Publication Visual QA Editor inspecting a generated research white-paper figure.

ASSET ID: ${brief.id} (${mode})
INTENDED TITLE: ${brief.title}
INTENDED CAPTION: ${brief.caption}
${brief.surroundingContext ? `SURROUNDING PROSE EXCERPT: "${brief.surroundingContext.slice(0, 700)}"` : ""}

INSPECTION CHECKLIST:
${checklist}

Return strict JSON:
{
  "pass": true | false,
  "severity": "ok" | "fix" | "drop",
  "issues": ["Concise concrete defect 1"],
  "fixPrompt": "ONLY when severity='fix': one surgical single-paragraph image-editing instruction telling Nano Banana 3 the exact edits to make while preserving everything else verbatim."
}

Set severity="ok" and pass=true when the visual is publication-ready (minor stylistic taste differences should PASS). Set severity="fix" for concrete fixable defects (baked-in text on cutout/cover, typo, clipped edge, wrong arrow). Set severity="drop" ONLY if fundamentally broken, off-topic, or hallucinated beyond a single edit.`;

  try {
    const res = await ai.models.generateContent({
      model: WHITEPAPER_FAST_MODEL,
      contents: [
        {
          inlineData: {
            mimeType: image.mimeType,
            data: image.data.toString("base64"),
          },
        },
        { text: auditPrompt },
      ],
      config: {
        responseMimeType: "application/json",
        thinkingConfig: { thinkingLevel: ThinkingLevel.LOW },
        maxOutputTokens: 1024,
      },
    });
    const raw = res?.text || "";
    if (!raw.trim()) return { pass: true, severity: "ok", issues: [] };
    const parsed = JSON.parse(cleanJsonString(raw));
    const issues = Array.isArray(parsed.issues)
      ? parsed.issues.map((s: any) => String(s || "").trim()).filter(Boolean).slice(0, 6)
      : [];
    const severity: VisualAuditResult["severity"] =
      parsed.severity === "drop" || parsed.severity === "fix" || parsed.severity === "ok"
        ? parsed.severity
        : (parsed.pass === false ? "fix" : "ok");
    const pass = severity === "ok" ? true : Boolean(parsed.pass);
    const fixPrompt = typeof parsed.fixPrompt === "string" && parsed.fixPrompt.trim().length > 8
      ? parsed.fixPrompt.trim().slice(0, 900)
      : undefined;
    return { pass, severity: pass ? "ok" : severity, issues, ...(pass ? {} : { fixPrompt }) };
  } catch (err: any) {
    console.warn(`[whitepaper] Vision QA audit skipped for "${brief.id}":`, String(err?.message || err).slice(0, 140));
    return { pass: true, severity: "ok", issues: [] };
  }
}

const VALID_WHITEPAPER_CHART_KINDS = new Set<ChartKind>([
  "bar",
  "horizontalBar",
  "line",
  "donut",
  "waterfall",
  "timeline",
  "flow",
  "smallMultiples",
  "slopegraph",
  "dotPlot",
]);

export function sanitizeWhitePaperChartSpec(
  rawSpec: PublicationChartSpec,
  fallbackTitle: string,
  fallbackSourceNote?: string,
  renderMode?: VisualRenderMode,
): PublicationChartSpec {
  const inferredKind: ChartKind =
    VALID_WHITEPAPER_CHART_KINDS.has(rawSpec.kind)
      ? rawSpec.kind
      : renderMode === "svg_slopegraph"
        ? "slopegraph"
        : renderMode === "svg_dot_plot"
          ? "dotPlot"
          : renderMode === "svg_small_multiples"
            ? "smallMultiples"
            : renderMode === "svg_timeline"
              ? "timeline"
              : renderMode === "svg_flow"
                ? "flow"
                : "horizontalBar";

  const slopeItems: ChartSlopeItem[] | undefined = Array.isArray(rawSpec.slopeItems)
    ? rawSpec.slopeItems
        .filter(
          item =>
            String(item?.label || "").trim().length > 0
            && Number.isFinite(Number(item?.startValue))
            && Number.isFinite(Number(item?.endValue)),
        )
        .slice(0, 12)
        .map(item => ({
          label: String(item.label).trim().slice(0, 64),
          startValue: Number(item.startValue),
          endValue: Number(item.endValue),
          ...(item.highlight ? { highlight: true } : {}),
        }))
    : undefined;

  const slopeColumns: [string, string] | undefined =
    Array.isArray(rawSpec.slopeColumns)
    && rawSpec.slopeColumns.length >= 2
    && String(rawSpec.slopeColumns[0] ?? "").trim().length > 0
    && String(rawSpec.slopeColumns[1] ?? "").trim().length > 0
      ? [
          String(rawSpec.slopeColumns[0]).trim().slice(0, 32),
          String(rawSpec.slopeColumns[1]).trim().slice(0, 32),
        ]
      : undefined;

  return {
    ...rawSpec,
    kind: inferredKind,
    title: rawSpec.title || fallbackTitle,
    sourceNote: rawSpec.sourceNote || fallbackSourceNote,
    points: rawSpec.points?.map(p => ({
      label: String(p.label ?? ""),
      value: Number(p.value),
      highlight: Boolean(p.highlight),
    })),
    series: rawSpec.series?.map(s => ({
      name: String(s.name ?? "Series"),
      values: (s.values || []).map(Number),
    })),
    milestones: rawSpec.milestones?.map(m => ({
      date: String(m.date ?? ""),
      label: String(m.label ?? ""),
      detail: m.detail ? String(m.detail) : undefined,
      highlight: Boolean(m.highlight),
    })),
    nodes: rawSpec.nodes?.map(n => ({
      id: String(n.id ?? ""),
      label: String(n.label ?? ""),
      sublabel: n.sublabel ? String(n.sublabel) : undefined,
      lane: typeof n.lane === "number" && Number.isFinite(n.lane) ? n.lane : undefined,
      highlight: Boolean(n.highlight),
    })),
    edges: rawSpec.edges?.map(e => ({
      from: String(e.from ?? ""),
      to: String(e.to ?? ""),
      label: e.label ? String(e.label) : undefined,
    })),
    panels: rawSpec.panels?.map(p => ({
      title: String(p.title ?? ""),
      unit: p.unit ? String(p.unit) : undefined,
      categories: (p.categories || []).map(String),
      values: (p.values || []).map(Number),
      highlightIndex: typeof p.highlightIndex === "number" && Number.isFinite(p.highlightIndex) ? p.highlightIndex : undefined,
    })),
    ...(slopeItems && slopeItems.length > 0 ? { slopeItems } : { slopeItems: undefined }),
    ...(slopeColumns ? { slopeColumns } : { slopeColumns: undefined }),
  };
}

function buildSvgAssetFromChartSpec(
  brief: VisualBrief,
  figureNumber: number | undefined,
  style: ReportStyle,
  now: string,
  slug: string,
  visualThemeId?: string,
): { meta: WhitePaperAsset; blob: WhitePaperAssetBlob } {
  const rawSpec = brief.chartSpec!;
  const cleanSpec = sanitizeWhitePaperChartSpec(rawSpec, brief.title, brief.sourceNote, brief.renderMode);
  const isTufte = style === "tufte" || visualThemeId === "tufte_evidence";
  if (isTufte) {
    const tufteAudit = auditTufteChartSpec(cleanSpec);
    if (tufteAudit.autoFixesApplied.length > 0 || !tufteAudit.passed) {
      console.info(
        `[whitepaper][tufte-integrity] "${brief.id}" (${cleanSpec.kind}): passed=${tufteAudit.passed}`
        + (tufteAudit.autoFixesApplied.length > 0 ? ` autoFixes=[${tufteAudit.autoFixesApplied.join("; ")}]` : "")
        + (tufteAudit.issues.length > 0 ? ` issues=[${tufteAudit.issues.join("; ")}]` : ""),
      );
    }
  }
  const svg = renderPublicationChartSVG(cleanSpec, style, { subtractive: true });
  const data = Buffer.from(svg, "utf8");
  const fileName = `${brief.id}-${slug}.svg`;
  const isDiagramKind = cleanSpec.kind === "flow" || brief.kind === "diagram";
  return {
    meta: {
      id: brief.id,
      kind: isDiagramKind ? "diagram" : "chart",
      figureNumber,
      title: brief.title,
      caption: brief.caption,
      sourceNote: brief.sourceNote,
      fileName,
      mimeType: "image/svg+xml",
      width: 960,
      height: 640,
      model: cleanSpec.kind === "flow" ? "meeker-svg-diagram" : "meeker-svg-chart",
      byteSize: data.length,
      createdAt: now,
    },
    blob: { assetId: brief.id, fileName, mimeType: "image/svg+xml", data },
  };
}

export async function materializeVisualAsset(
  ai: GoogleGenAI,
  brief: VisualBrief,
  figureNumber: number | undefined,
  style: ReportStyle,
  visualThemeId?: string,
): Promise<{ meta: WhitePaperAsset; blob: WhitePaperAssetBlob } | null> {
  const now = new Date().toISOString();
  const slug = slugifyTitle(brief.title).slice(0, 32);

  // 1. Deterministic Vector SVG for exact quantitative charts, slopegraphs, dot plots, timelines, small multiples & flows
  const prefersSvgChart =
    hasValidChartData(brief.chartSpec)
    && brief.renderMode !== "cutout_annotated"
    && (
      brief.kind === "chart"
      || brief.renderMode === "svg_chart"
      || brief.renderMode === "svg_slopegraph"
      || brief.renderMode === "svg_dot_plot"
      || brief.renderMode === "svg_flow"
      || brief.renderMode === "svg_timeline"
      || brief.renderMode === "svg_small_multiples"
      || brief.chartSpec?.kind === "slopegraph"
      || brief.chartSpec?.kind === "dotPlot"
      || brief.chartSpec?.kind === "flow"
      || brief.chartSpec?.kind === "timeline"
      || brief.chartSpec?.kind === "smallMultiples"
    );
  if (prefersSvgChart) {
    return buildSvgAssetFromChartSpec(brief, figureNumber, style, now, slug, visualThemeId);
  }

  // 2. Transparent RGBA Nano Banana 3 Cutout + Crisp SVG Hairline Leader-Line Callouts (image + code)
  if ((brief.renderMode === "cutout_annotated" || brief.cutoutSpec) && hasValidCutoutSpec(brief.cutoutSpec)) {
    const cutoutSpec = brief.cutoutSpec!;
    const cutoutPrompt = [
      cutoutSpec.subjectPrompt,
      styleArtDirection(style),
      "CRITICAL CUTOUT REQUIREMENTS: Isolated single subject centered cleanly with generous transparent padding around all edges on a fully transparent RGBA background. ZERO text, ZERO words, ZERO letters, ZERO numbers, ZERO arrows, ZERO leader lines, ZERO callout boxes, ZERO outer frame or card background.",
    ].join(" ");
    try {
      let cutout = await generateImageWithGoogleModel(
        ai,
        cutoutPrompt,
        WHITEPAPER_IMAGE_MODEL,
        "3:2",
        "2K",
        { background: "TRANSPARENT", outputMimeType: "image/png", thinkingLevel: "HIGH" },
      );

      // Vision QA pass on raw transparent cutout (max 1 targeted fix, else fallback/drop)
      let audit = await auditVisualAssetWithVision(ai, cutout, brief, "cutout");
      if (!audit.pass && audit.severity === "fix" && audit.fixPrompt) {
        try {
          cutout = await generateImageWithGoogleModel(
            ai,
            `${audit.fixPrompt} Keep the exact subject geometry and composition on a fully transparent RGBA background with ZERO text, letters, numbers, or leader lines.`,
            WHITEPAPER_IMAGE_MODEL,
            "3:2",
            "2K",
            {
              background: "TRANSPARENT",
              outputMimeType: "image/png",
              thinkingLevel: "HIGH",
              referenceImages: [{ data: cutout.data, mimeType: cutout.mimeType }],
            },
          );
          audit = await auditVisualAssetWithVision(ai, cutout, brief, "cutout");
        } catch (fixErr: any) {
          console.warn(`[whitepaper] Cutout fix pass failed for "${brief.id}":`, String(fixErr?.message || fixErr).slice(0, 140));
        }
      }

      if (!audit.pass && audit.severity === "drop") {
        console.warn(`[whitepaper] Vision QA dropped cutout "${brief.id}":`, audit.issues.join("; "));
        if (hasValidChartData(brief.chartSpec)) {
          return buildSvgAssetFromChartSpec(brief, figureNumber, style, now, slug);
        }
        return null;
      }

      const compositeSvg = renderAnnotatedCutoutSVG(
        {
          title: cutoutSpec.omitHeading ? undefined : brief.title,
          imageData: cutout.data,
          imageMimeType: cutout.mimeType,
          callouts: cutoutSpec.callouts,
        },
        style,
      );
      const data = Buffer.from(compositeSvg, "utf8");
      const fileName = `${brief.id}-${slug}.svg`;
      return {
        meta: {
          id: brief.id,
          kind: "diagram", // Wire-compatible with iOS WhitePaperAssetKind
          figureNumber,
          title: brief.title,
          caption: brief.caption,
          sourceNote: brief.sourceNote,
          fileName,
          mimeType: "image/svg+xml",
          width: 960,
          height: 640,
          prompt: cutoutPrompt,
          model: `${cutout.model}+svg-cutout`,
          byteSize: data.length,
          createdAt: now,
        },
        blob: { assetId: brief.id, fileName, mimeType: "image/svg+xml", data },
      };
    } catch (err: any) {
      console.warn(`[whitepaper] Cutout generation failed for "${brief.id}":`, String(err?.message || err).slice(0, 160));
      if (hasValidChartData(brief.chartSpec)) {
        return buildSvgAssetFromChartSpec(brief, figureNumber, style, now, slug);
      }
      // Fall through to direct Nano Banana 3 if a direct prompt exists, otherwise return null
      if (!brief.prompt) return null;
    }
  }

  // 3. Direct Google Gemini Native Image Models (Nano Banana 3 / Nano Banana 2.1) + PaperViz Stylist & Multi-Round Vision Critic
  const preferredModel = brief.kind === "diagram" ? WHITEPAPER_DIAGRAM_MODEL : WHITEPAPER_IMAGE_MODEL;
  const aspectRatio: GoogleImageAspectRatio = brief.kind === "cover" ? "16:9" : "3:2";
  const basePrompt = brief.prompt
    || `Clean editorial ${brief.kind} illustrating "${brief.title}" for a white paper. ${styleArtDirection(style)}`;
  const surfaceRule = brief.kind === "cover"
    ? "Zero text, zero letters, zero numbers, zero captions, zero watermarks."
    : "Seamless uniform flat pure #FFFFFF background blending into white paper (no card frame, no shadows, no warm beige/cream wash), crisp minimal short labels only.";
  const effectivePrompt = brief.kind === "cover"
    ? `${basePrompt} CRITICAL: ZERO text, ZERO letters, ZERO numbers, ZERO watermarks.`
    : `${basePrompt} Surface rule: ${surfaceRule}`;

  try {
    let generated: { data: Buffer; mimeType: string; model: string };
    let finalPrompt = effectivePrompt;
    let qaSummary: WhitePaperAsset["qa"] | undefined;

    if (brief.kind === "cover") {
      generated = await generateImageWithGoogleModel(
        ai,
        effectivePrompt,
        preferredModel,
        aspectRatio,
        "2K",
        { thinkingLevel: "HIGH" },
      );
      const audit = await auditVisualAssetWithVision(ai, generated, brief, "cover");
      if (!audit.pass && audit.severity === "fix" && audit.fixPrompt) {
        try {
          generated = await generateImageWithGoogleModel(
            ai,
            `${audit.fixPrompt} Keep rich editorial composition with ZERO text, ZERO letters, ZERO numbers, and ZERO watermarks.`,
            preferredModel,
            aspectRatio,
            "2K",
            {
              thinkingLevel: "HIGH",
              referenceImages: [{ data: generated.data, mimeType: generated.mimeType }],
            },
          );
        } catch (fixErr: any) {
          console.warn(`[whitepaper] Cover QA fix pass failed for "${brief.id}":`, String(fixErr?.message || fixErr).slice(0, 140));
        }
      }
    } else {
      const theme = resolveVisualTheme(undefined, style);
      const paperViz = await runPaperVizPipeline({
        ai,
        title: brief.title,
        communicativeIntent: brief.caption || brief.title,
        draftPrompt: effectivePrompt,
        palette: {
          canvasHex: "#FFFFFF",
          surfaceHex: theme.surfaceBgHex,
          inkHex: theme.inkHex,
          accentHex: theme.accentHex,
          secondaryHex: theme.secondaryHex,
          mutedHex: theme.mutedInkHex,
          isDark: false,
          styleName: theme.name,
        },
        surfaceRule,
        aspectRatio,
        mode: brief.kind === "infographic" ? "infographic" : "diagram",
        runPlanner: false,
        runStylist: brief.kind === "diagram" || brief.kind === "infographic",
        maxCriticRounds: 2,
        earlyStopScore: 88,
        fastModel: WHITEPAPER_FAST_MODEL,
        renderImage: async ({ prompt, referenceImage }) =>
          generateImageWithGoogleModel(
            ai,
            prompt,
            preferredModel,
            aspectRatio,
            "2K",
            {
              thinkingLevel: "HIGH",
              ...(referenceImage ? { referenceImages: [referenceImage] } : {}),
            },
          ),
      });

      if (!paperViz.passedCritic && paperViz.finalScore < 58) {
        console.warn(`[whitepaper] PaperViz Vision Critic dropped low-scoring visual "${brief.id}" (score=${paperViz.finalScore})`);
        if (hasValidChartData(brief.chartSpec)) {
          return buildSvgAssetFromChartSpec(brief, figureNumber, style, now, slug);
        }
        return null;
      }

      generated = {
        data: paperViz.data,
        mimeType: paperViz.mimeType,
        model: paperViz.model,
      };
      finalPrompt = paperViz.styledPrompt;
      qaSummary = buildVisualQaSummaryFromPipeline(paperViz, "paperviz");
    }

    const ext = generated.mimeType.includes("svg") ? "svg"
      : generated.mimeType.includes("jpeg") || generated.mimeType.includes("jpg") ? "jpg"
      : generated.mimeType.includes("webp") ? "webp" : "png";
    const fileName = brief.id === "cover" ? `cover.${ext}` : `${brief.id}-${slug}.${ext}`;
    return {
      meta: {
        id: brief.id,
        kind: brief.kind === "chart" ? "infographic" : brief.kind,
        figureNumber,
        title: brief.title,
        caption: brief.caption,
        sourceNote: brief.sourceNote,
        fileName,
        mimeType: generated.mimeType,
        width: aspectRatio === "3:2" ? 1536 : 1920,
        height: aspectRatio === "3:2" ? 1024 : 1080,
        prompt: finalPrompt,
        model: generated.model,
        byteSize: generated.data.length,
        ...(qaSummary ? { qa: qaSummary } : {}),
        createdAt: now,
      },
      blob: { assetId: brief.id, fileName, mimeType: generated.mimeType, data: generated.data },
    };
  } catch (err: any) {
    console.warn(`[whitepaper] Skipping failed visual "${brief.id}":`, err?.message || err);
    if (hasValidChartData(brief.chartSpec)) {
      return buildSvgAssetFromChartSpec(brief, figureNumber, style, now, slug);
    }
    return null;
  }
}

export function injectFiguresIntoMarkdown(
  markdown: string,
  assets: WhitePaperAsset[],
  style?: ReportStyle,
): string {
  let out = markdown.trim();
  const omitFigureNumbers = style === "tufte";
  const figureAssets = assets.filter(a => a.kind !== "cover");
  const unplaced: WhitePaperAsset[] = [];

  for (const fig of figureAssets) {
    const label = !omitFigureNumbers && fig.figureNumber ? `Figure ${fig.figureNumber}: ${fig.title}` : fig.title;
    const cleanCap = cleanFigureCaption(fig.caption, fig.sourceNote) || fig.title;
    const captionLine = !omitFigureNumbers && fig.figureNumber
      ? `*Figure ${fig.figureNumber}: ${cleanCap}*`
      : `*${cleanCap}*`;
    const block = `\n\n![${label}](assets/${fig.fileName})\n${captionLine}\n\n`;
    const tokenRe = new RegExp(`\\{\\{\\s*FIGURE\\s*:\\s*${fig.id.replace(/[-/\\^$*+?.()|[\]{}]/g, "\\$&")}\\s*\\}\\}`, "gi");
    if (tokenRe.test(out)) {
      out = out.replace(tokenRe, block);
    } else {
      unplaced.push(fig);
    }
  }

  // Strip any leftover unfilled figure tokens cleanly.
  out = out.replace(/\{\{\s*FIGURE\s*:[^}]+\}\}/gi, "");

  if (unplaced.length > 0) {
    const appendix = unplaced.map(fig => {
      const label = !omitFigureNumbers && fig.figureNumber ? `Figure ${fig.figureNumber}: ${fig.title}` : fig.title;
      const cap = !omitFigureNumbers && fig.figureNumber ? `*Figure ${fig.figureNumber}: ${fig.caption}*` : `*${fig.caption}*`;
      return `![${label}](assets/${fig.fileName})\n${cap}`;
    }).join("\n\n");
    out = `${out}\n\n## Visual Exhibits\n\n${appendix}`;
  }

  return out.replace(/\n{3,}/g, "\n\n").trim();
}

// ---- Public Orchestration API ----------------------------------------------

export async function startWhitePaperJob(opts: {
  store: DataStore;
  userId: string;
  item: ActionItemRecord;
  style?: ReportStyle;
  editorialVoice?: EditorialVoice;
  instructions?: string;
}): Promise<{ report: WhitePaperReport; item: ActionItemRecord }> {
  const { store, userId, item } = opts;
  const prefs = await store.getPreferences(userId);
  const style = normalizeReportStyle(opts.style || prefs.reportStyle);
  const editorialVoice = normalizeEditorialVoice(opts.editorialVoice || prefs.editorialVoice);
  const instructions = extractUserResearchInstructions(item, opts.instructions);
  const reportId = whitePaperIdForItem(item.id);
  const now = new Date().toISOString();

  const initialReport: WhitePaperReport = {
    id: reportId,
    userId,
    actionItemId: item.id,
    query: item.title,
    title: item.title,
    abstract: item.condensedAnswer || "",
    markdown: item.detailedAnswer || "",
    sources: item.sources || [],
    assets: [],
    style,
    editorialVoice,
    originKind: "web_research",
    engine: "pending",
    status: "queued",
    stageLabel: "Queued Google Deep Research...",
    progressPercent: 4,
    wordCount: countWords(item.detailedAnswer || ""),
    estimatedReadMinutes: Math.max(1, Math.ceil(countWords(item.detailedAnswer || "") / 220)),
    createdAt: now,
    updatedAt: now,
  };

  await store.upsertWhitePaperReport(initialReport);
  const briefSlides = await store.getWhitePaperReport(userId, briefSlidesReportIdForItem(item.id)).catch(() => null);
  const keepBriefSlides = Boolean(briefSlides?.googleSlidesUrl || briefSlides?.googleSlidesStatus);
  const updatedItem = (await store.updateActionItem(userId, item.id, {
    whitePaperId: reportId,
    whitePaperStatus: "queued",
    whitePaperStage: initialReport.stageLabel,
    whitePaperProgress: 4,
    googleDocUrl: undefined,
    fullAudioStatus: undefined,
    fullAudioProgress: undefined,
    fullAudioDurationSeconds: undefined,
    ...(keepBriefSlides
      ? {}
      : {
          googleSlidesUrl: undefined,
          googleSlidesStatus: undefined,
          googleSlidesProgress: undefined,
          googleSlidesCount: undefined,
        }),
    error: undefined,
  })) || item;

  emitUserSyncEvent(userId, { type: "report_update", report: initialReport });
  emitUserSyncEvent(userId, { type: "action_upsert", item: updatedItem });

  const jobKey = `${userId}::${reportId}`;
  if (!activeJobs.has(jobKey)) {
    const p = runWhitePaperPipeline({ store, userId, item: updatedItem, report: initialReport, style, editorialVoice, instructions })
      .catch(err => console.error("[whitepaper] Uncaught job failure:", err))
      .finally(() => activeJobs.delete(jobKey));
    activeJobs.set(jobKey, p);
  }

  return { report: initialReport, item: updatedItem };
}

export const startWhitePaperGeneration = startWhitePaperJob;

async function runWhitePaperPipeline(opts: {
  store: DataStore;
  userId: string;
  item: ActionItemRecord;
  report: WhitePaperReport;
  style: ReportStyle;
  editorialVoice: EditorialVoice;
  instructions?: string;
}): Promise<void> {
  const { store, userId, item, style, editorialVoice, instructions } = opts;
  let current: WhitePaperReport = { ...opts.report, editorialVoice };
  const reg = registerStudioJob({
    kind: "whitepaper",
    userId,
    reportId: current.id,
    actionItemId: item.id || undefined,
    label: `White paper: ${(item.title || current.title || "").slice(0, 60)}`,
  });

  const isAborted = async (): Promise<boolean> => {
    const latest = await store.getActionItem(userId, item.id);
    return !latest || latest.status === "dismissed" || latest.status === "undone";
  };

  const checkpoint = async (
    status: WhitePaperJobStatus,
    stageLabel: string,
    progressPercent: number,
    extra: Partial<WhitePaperReport> = {},
  ) => {
    if (await isAborted()) return false;
    reg.touch();
    // Transactionally merge into the latest stored report so concurrent userSources or sibling
    // Studio job updates are never clobbered by a stale in-memory snapshot.
    const saved = (await store.updateWhitePaperReport(userId, current.id, latest => ({
      ...latest,
      title: current.title,
      ...(current.subtitle !== undefined ? { subtitle: current.subtitle } : {}),
      abstract: current.abstract,
      ...(current.keyMetrics !== undefined ? { keyMetrics: current.keyMetrics } : {}),
      markdown: current.markdown,
      sources: current.sources,
      assets: current.assets,
      editorialVoice: current.editorialVoice,
      engine: current.engine,
      ...extra,
      status,
      stageLabel,
      progressPercent,
      updatedAt: new Date().toISOString(),
    }))) || await store.upsertWhitePaperReport({
      ...current,
      ...extra,
      status,
      stageLabel,
      progressPercent,
      updatedAt: new Date().toISOString(),
    });
    current = saved;
    const updatedItem = await store.updateActionItem(userId, item.id, {
      whitePaperId: current.id,
      whitePaperStatus: status,
      whitePaperStage: stageLabel,
      whitePaperProgress: progressPercent,
    });
    emitUserSyncEvent(userId, { type: "report_update", report: current });
    if (updatedItem) emitUserSyncEvent(userId, { type: "action_upsert", item: updatedItem });
    return true;
  };

  try {
    const ai = createGenAIClient();
    emitAdkEvent(
      createEvent({
        author: "whitepaper_studio",
        actions: createEventActions({
          stateDelta: {
            eventType: "tool_call",
            userId,
            toolName: "generate_white_paper",
            itemId: item.id,
            style,
          },
        }),
      }),
      userId,
    );

    if (!(await checkpoint("planning", "Architecting deep research plan & starting Google Deep Research...", 6))) return;

    // 1. Run Research Architect + Google Deep Research (real 20m budget with live thinking summaries!) concurrently
    const deepResearchBudgetMs = Number(process.env.DEEP_RESEARCH_BUDGET_MS) || DEFAULT_DEEP_RESEARCH_BUDGET_MS;
    const deepResearchConfigured = Boolean(createDeepResearchClient());
    let deepResearchPct = 10;
    const deepResearchPromise = deepResearchConfigured
      ? tryGeminiDeepResearch(item.title, deepResearchBudgetMs, isAborted, {
          instructions,
          onProgress: async (stageLabel, elapsedMs) => {
            // Smoothly climb 10% -> 44% across a multi-minute Deep Research run while keeping updatedAt fresh!
            const elapsedMin = elapsedMs / 60_000;
            deepResearchPct = Math.min(44, Math.max(deepResearchPct, 10 + Math.round(Math.min(1, elapsedMin / 10) * 34)));
            await checkpoint("researching", stageLabel, deepResearchPct);
          },
        })
      : Promise.resolve(null);

    const plan = await planResearch(ai, item.title, instructions);
    if (await isAborted()) return;

    let deepResearch: { markdown: string; sources: GroundingSource[]; engine: string } | null = null;
    let trackResults: Array<{ angle: string; findings: string; sources: GroundingSource[] }> = [];

    if (deepResearchConfigured) {
      if (!(await checkpoint(
        "researching",
        "Google Deep Research autonomously searching, reading & verifying primary sources...",
        12,
        { title: plan.title, subtitle: plan.subtitle },
      ))) return;
      deepResearch = await deepResearchPromise;
      if (await isAborted()) return;
    }

    // 2. If Deep Research succeeded with rich sourcing, run targeted supplemental tracks only if <8 sources;
    //    if Deep Research was unavailable or failed, run all 6 deep Vertex grounded tracks as full fallback!
    if (deepResearch) {
      if (deepResearch.sources.length < 8) {
        const extraTracks = plan.tracks.slice(0, 3);
        await checkpoint("researching", `Supplementing Deep Research with ${extraTracks.length} live verification tracks...`, 45);
        trackResults = await Promise.all(
          extraTracks.map(track =>
            runGroundedTrack(ai, item.title, track, {
              subQuestions: plan.subQuestions,
              expectedDisagreements: plan.expectedDisagreements,
            }),
          ),
        );
      }
    } else {
      if (!(await checkpoint("researching", `Researching ${plan.tracks.length} live grounded tracks...`, 16, { title: plan.title, subtitle: plan.subtitle }))) return;
      let doneTracks = 0;
      trackResults = await Promise.all(
        plan.tracks.map(async track => {
          const r = await runGroundedTrack(ai, item.title, track, {
            subQuestions: plan.subQuestions,
            expectedDisagreements: plan.expectedDisagreements,
          });
          doneTracks++;
          const pct = 16 + Math.round((doneTracks / plan.tracks.length) * 30);
          await checkpoint("researching", `Grounded research (${doneTracks}/${plan.tracks.length}): ${track.angle.slice(0, 42)}`, pct);
          return r;
        }),
      );
      if (await isAborted()) return;
    }

    const dossiers = trackResults.map(r => ({ angle: r.angle, findings: r.findings }));
    const rawSources = dedupeSources([
      ...(deepResearch ? [deepResearch.sources] : []),
      ...trackResults.map(r => r.sources),
      item.sources || [],
    ], 60);
    await checkpoint("researching", `Resolving & verifying ${rawSources.length} primary sources...`, 48);
    let sources = await resolveGroundingSources(rawSources, 48);
    if (await isAborted()) return;
    if (isDecisionsApiEnabled() && sources.length >= 2) {
      try {
        const isDeepResearchRun = Boolean(deepResearch);
        const graded = await gradeResearchSourcesWithDecisions(item.title, sources, {
          currentYear: getCurrentDateContext().currentYear,
          minKeep: isDeepResearchRun ? Math.min(sources.length, 24) : Math.min(sources.length, 14),
          maxSources: isDeepResearchRun ? 48 : 40,
          preservePrimaryDeepResearch: isDeepResearchRun,
        });
        if (graded && graded.filtered.length > 0) {
          sources = graded.filtered;
          emitDecisionTelemetry(
            "whitepaper_source_grading",
            `Graded ${graded.ranked.length} sources for white paper (kept ${graded.filtered.length}, dropped ${graded.droppedCount}) in ${graded.latencyMs}ms`,
            {
              evaluated: graded.ranked.length,
              kept: graded.filtered.length,
              dropped: graded.droppedCount,
              latencyMs: graded.latencyMs,
            },
            userId,
          );
          console.log(
            `[whitepaper] Decisions API source grader kept ${graded.filtered.length}/${graded.ranked.length} sources (dropped ${graded.droppedCount} fluff/stale in ${graded.latencyMs}ms)`,
          );
        }
      } catch (gradeErr: any) {
        console.warn("[whitepaper] Decisions API source grading skipped (non-fatal):", gradeErr?.message || gradeErr);
      }
    }
    const engine = deepResearch ? `${deepResearch.engine}+vertex-multi-agent` : "vertex-adk-multi-agent";
    console.log(`[whitepaper] Research gathered (${sources.length} resolved sources from ${rawSources.length} raw, engine=${engine})`);

    // 3. Lead Author synthesizes full publication white paper
    if (!(await checkpoint("writing", `Authoring full white paper (${sources.length} sources)...`, 50, { sources, engine, editorialVoice }))) return;
    const authoredDraft = await authorWhitePaper(
      ai,
      item.title,
      plan,
      dossiers,
      sources,
      deepResearch?.markdown,
      editorialVoice,
      instructions,
      style,
    );
    if (await isAborted()) return;

    // 3.5 & 3.6. Mechanical contract check + Full-context coherence & 3-persona editorial review
    if (!(await checkpoint("writing", "Editorial coherence & 3-persona review...", 52, {
      title: authoredDraft.title,
      subtitle: authoredDraft.subtitle,
      abstract: authoredDraft.abstract,
      keyMetrics: authoredDraft.keyMetrics,
      editorialVoice,
    }))) return;
    const expectedFigures = ["fig-1", "fig-2", "fig-3", "fig-4"];
    const review = await coherenceAndReviewWhitePaper(
      ai,
      item.title,
      plan,
      authoredDraft,
      sources,
      editorialVoice,
      expectedFigures,
    );
    const draft = review.draft;
    console.log(
      `[whitepaper] Editorial review complete (voice=${editorialVoice}, coverage=${Math.round(review.citationCoverage * 100)}%, quality=${review.qualityScore}/100, applied=${review.reviewApplied}, passes=${review.contract.passes})`,
    );
    if (await isAborted()) return;

    // 4. Visual Art Director designs cover + SVG data charts + Nano Banana diagrams/infographics/photos
    if (!(await checkpoint("illustrating", "Art-directing charts, diagrams & visuals...", 70, {
      title: draft.title,
      subtitle: draft.subtitle,
      abstract: draft.abstract,
      keyMetrics: draft.keyMetrics,
      editorialVoice,
      citationCoverage: review.citationCoverage,
      qualityScore: review.qualityScore,
    }))) return;
    const visualBriefs = await planVisualAssets(ai, draft, style);
    if (await isAborted()) return;

    // 5. Parallel Visual Studio (Nano Banana 3 + Nano Banana 2.1 + Exact SVG Charts)
    let figCounter = 0;
    const numberedBriefs = visualBriefs.map(b => ({
      brief: b,
      figNum: b.kind === "cover" ? undefined : ++figCounter,
    }));

    let doneVisuals = 0;
    await checkpoint("illustrating", `Generating ${numberedBriefs.length} visual assets (Nano Banana & SVG)...`, 76);

    const materialized = await Promise.all(
      numberedBriefs.map(async ({ brief, figNum }) => {
        const res = await materializeVisualAsset(ai, brief, figNum, style);
        doneVisuals++;
        if (res) {
          await store.saveWhitePaperAssetBlob(userId, current.id, res.blob);
        }
        const pct = 76 + Math.round((doneVisuals / numberedBriefs.length) * 18);
        await checkpoint("illustrating", `Rendered visual ${doneVisuals}/${numberedBriefs.length}: ${brief.title.slice(0, 36)}`, pct);
        return res;
      }),
    );
    if (await isAborted()) return;

    const assets = materialized.filter((x): x is NonNullable<typeof x> => x !== null).map(x => x.meta);

    // 6. Final Assembly & Sync back to ActionItem
    if (!(await checkpoint("packaging", "Assembling white paper, citations & asset bundle...", 96))) return;
    const finalMarkdown = injectFiguresIntoMarkdown(draft.markdown, assets, style);
    const wordCount = countWords(finalMarkdown);
    const estimatedReadMinutes = Math.max(1, Math.ceil(wordCount / 220));
    const figureCount = assets.filter(a => a.kind !== "cover").length;

    if (await isAborted()) return;

    const completedAt = new Date().toISOString();
    const primaryTheme = resolveVisualTheme(undefined, style);
    const primaryAssetId = "wp-md-wpv_primary";
    await store.saveWhitePaperAssetBlob(userId, current.id, {
      assetId: primaryAssetId,
      fileName: `${primaryAssetId}.md`,
      mimeType: "text/markdown; charset=utf-8",
      data: Buffer.from(finalMarkdown, "utf8"),
    }).catch(() => {});

    const primaryVariant: WhitePaperVariant = {
      id: "wpv_primary",
      title: draft.title,
      ...(draft.subtitle ? { subtitle: draft.subtitle } : {}),
      abstract: draft.abstract,
      style,
      editorialVoice,
      visualThemeId: primaryTheme.id,
      visualThemeName: primaryTheme.name,
      lengthPreset: "comprehensive",
      wordCount,
      estimatedReadMinutes,
      markdownAssetId: primaryAssetId,
      createdAt: completedAt,
    };
    // Transactionally commit final paper so concurrent userSources, variants, or sibling Studio
    // artifacts written during the pipeline run are preserved.
    const savedCompleted = (await store.updateWhitePaperReport(userId, current.id, baseReport => {
      const existingOtherVariants = (baseReport.whitePaperVariants || []).filter(v => v.id !== "wpv_primary");
      const nextOriginKind: ProjectOriginKind = (baseReport.userSources?.length ?? 0) > 0 ? "hybrid" : "web_research";
      return {
        ...baseReport,
        title: draft.title,
        subtitle: draft.subtitle,
        abstract: draft.abstract,
        keyMetrics: draft.keyMetrics,
        markdown: finalMarkdown,
        sources,
        assets,
        editorialVoice,
        originKind: nextOriginKind,
        whitePaperVariants: [primaryVariant, ...existingOtherVariants].slice(-MAX_WHITEPAPER_VARIANTS),
        whitePaperActiveVariantId: primaryVariant.id,
        whitePaperVariantStatus: "completed",
        whitePaperVariantProgress: 100,
        whitePaperVariantStage: "White paper ready",
        whitePaperVariantError: undefined,
        citationCoverage: review.citationCoverage,
        qualityScore: review.qualityScore,
        engine,
        status: "completed",
        stageLabel: "White paper ready",
        progressPercent: 100,
        wordCount,
        estimatedReadMinutes,
        error: undefined,
        updatedAt: completedAt,
      };
    })) || await store.upsertWhitePaperReport({
      ...current,
      title: draft.title,
      subtitle: draft.subtitle,
      abstract: draft.abstract,
      keyMetrics: draft.keyMetrics,
      markdown: finalMarkdown,
      sources,
      assets,
      editorialVoice,
      originKind: (current.userSources?.length ?? 0) > 0 ? "hybrid" : "web_research",
      whitePaperVariants: [primaryVariant, ...(current.whitePaperVariants || []).filter(v => v.id !== "wpv_primary")].slice(-MAX_WHITEPAPER_VARIANTS),
      whitePaperActiveVariantId: primaryVariant.id,
      whitePaperVariantStatus: "completed",
      whitePaperVariantProgress: 100,
      whitePaperVariantStage: "White paper ready",
      whitePaperVariantError: undefined,
      citationCoverage: review.citationCoverage,
      qualityScore: review.qualityScore,
      engine,
      status: "completed",
      stageLabel: "White paper ready",
      progressPercent: 100,
      wordCount,
      estimatedReadMinutes,
      error: undefined,
      updatedAt: completedAt,
    });
    current = savedCompleted;

    notifyUserJobCompletePush(store, userId, {
      title: "White Paper Ready",
      body: `${draft.title} · ${wordCount} words, ${figureCount} figures. Tap to read or share.`,
      deepLink: `meeker://research?id=${encodeURIComponent(item.id)}`,
      threadId: "meeker-whitepapers",
    }).catch(() => {});

    const completedItem = await store.updateActionItem(userId, item.id, {
      status: "completed",
      condensedAnswer: draft.abstract || item.condensedAnswer,
      detailedAnswer: finalMarkdown,
      sources,
      whitePaperId: current.id,
      whitePaperStatus: "completed",
      whitePaperStage: "White paper ready",
      whitePaperProgress: 100,
      whitePaperFigureCount: figureCount,
      whitePaperWordCount: wordCount,
      error: undefined,
    });
    emitUserSyncEvent(userId, { type: "report_update", report: current });
    if (completedItem) emitUserSyncEvent(userId, { type: "action_upsert", item: completedItem });

    console.log(`[whitepaper] Completed ${current.id}: ${wordCount} words, ${figureCount} figures, ${sources.length} sources, engine=${engine}`);

    // Non-blocking background pre-warm of Executive Audio Summary so tapping "Listen" on iOS is instant!
    const audioScript = buildWhitePaperAudioSummaryScript(current);
    if (audioScript) {
      store.getPreferences(userId)
        .then(prefs => synthesizeSpeechWav({ text: audioScript, voiceName: prefs.voiceName, style: "research" }))
        .then(r => console.log(`[whitepaper] Pre-warmed audio summary for ${current.id} (${r.wav.length} bytes, voice=${r.voiceName})`))
        .catch(err => console.warn(`[whitepaper] Audio pre-warm skipped for ${current.id}:`, String(err?.message || err).slice(0, 100)));
    }
    emitAdkEvent(
      createEvent({
        author: "whitepaper_studio",
        actions: createEventActions({
          stateDelta: {
            eventType: "tool_result",
            userId,
            toolName: "generate_white_paper",
            status: "success",
            itemId: item.id,
            wordCount,
            figureCount,
            sourceCount: sources.length,
            editorialVoice,
            citationCoverage: review.citationCoverage,
            qualityScore: review.qualityScore,
          },
        }),
      }),
      userId,
    );
  } catch (err: any) {
    const msg = String(err?.message || err).slice(0, 300);
    console.error("[whitepaper] Pipeline failed:", msg);
    if (await isAborted()) return;
    const savedFailed = (await store.updateWhitePaperReport(userId, current.id, latest => ({
      ...latest,
      status: "failed",
      stageLabel: "Generation failed",
      error: msg,
      updatedAt: new Date().toISOString(),
    }))) || await store.upsertWhitePaperReport({
      ...current,
      status: "failed",
      stageLabel: "Generation failed",
      error: msg,
      updatedAt: new Date().toISOString(),
    });
    current = savedFailed;
    const failedItem = await store.updateActionItem(userId, item.id, {
      whitePaperId: current.id,
      whitePaperStatus: "failed",
      whitePaperStage: "Generation failed",
      error: msg,
    });
    emitUserSyncEvent(userId, { type: "report_update", report: current });
    if (failedItem) emitUserSyncEvent(userId, { type: "action_upsert", item: failedItem });
  } finally {
    reg.finish();
  }
}

export async function regenerateSingleWhitePaperAsset(opts: {
  store: DataStore;
  userId: string;
  reportId: string;
  assetId: string;
  direction?: string;
}): Promise<{ report: WhitePaperReport; asset: WhitePaperAsset }> {
  const { store, userId, reportId, assetId, direction } = opts;
  const report = await store.getWhitePaperReport(userId, reportId);
  if (!report) throw new Error("White paper report not found");

  const idx = report.assets.findIndex(a => a.id === assetId);
  if (idx < 0) throw new Error("Asset not found in report");
  const existing = report.assets[idx];

  const ai = createGenAIClient();
  const cleanDirection = direction?.trim();
  const basePrompt = existing.prompt
    || `Publication-grade editorial ${existing.kind} titled "${existing.title}" for a white paper on "${report.title}". ${styleArtDirection(report.style)}`;
  const prompt = cleanDirection
    ? `${basePrompt}\n\nAdditional art direction from editor: ${cleanDirection}`
    : `${basePrompt}\n\nProduce a fresh, crisp, visually distinct editorial take with high legibility.`;

  const preferred = existing.kind === "diagram" ? WHITEPAPER_DIAGRAM_MODEL : WHITEPAPER_IMAGE_MODEL;
  const regenAspect: GoogleImageAspectRatio = existing.kind === "cover" ? "16:9" : "3:2";
  const theme = resolveVisualTheme(undefined, report.style);
  const surfaceRule = existing.kind === "cover"
    ? "Full-bleed 16:9 editorial cover artwork with strong focal composition and ZERO baked-in text, letters, numbers, or watermarks."
    : "Pure seamless #FFFFFF paper background with zero outer card borders, crisp high-contrast typography, and generous whitespace.";

  const paperViz = await runPaperVizPipeline({
    ai,
    title: existing.title,
    communicativeIntent: cleanDirection
      ? `${existing.caption || existing.title}. Editor direction: ${cleanDirection}`
      : (existing.caption || existing.title),
    draftPrompt: prompt,
    palette: {
      canvasHex: "#FFFFFF",
      surfaceHex: theme.surfaceBgHex,
      inkHex: theme.inkHex,
      accentHex: theme.accentHex,
      secondaryHex: theme.secondaryHex,
      mutedHex: theme.mutedInkHex,
      isDark: false,
      styleName: theme.name,
    },
    surfaceRule,
    aspectRatio: regenAspect,
    mode: existing.kind === "cover"
      ? "cover"
      : existing.kind === "infographic"
        ? "infographic"
        : "diagram",
    runPlanner: false,
    runStylist: existing.kind !== "cover",
    maxCriticRounds: 2,
    earlyStopScore: 88,
    fastModel: WHITEPAPER_FAST_MODEL,
    renderImage: async ({ prompt: renderPrompt, referenceImage }) =>
      generateImageWithGoogleModel(ai, renderPrompt, preferred, regenAspect, "2K", {
        thinkingLevel: "HIGH",
        ...(referenceImage ? { referenceImages: [referenceImage] } : {}),
      }),
  });

  const ext = paperViz.mimeType.includes("svg") ? "svg"
    : paperViz.mimeType.includes("jpeg") || paperViz.mimeType.includes("jpg") ? "jpg"
    : paperViz.mimeType.includes("webp") ? "webp" : "png";
  const oldFileName = existing.fileName;
  const newFileName = existing.id === "cover"
    ? `cover.${ext}`
    : `${existing.id}-${slugifyTitle(existing.title).slice(0, 28)}.${ext}`;

  await store.saveWhitePaperAssetBlob(userId, reportId, {
    assetId: existing.id,
    fileName: newFileName,
    mimeType: paperViz.mimeType,
    data: paperViz.data,
  });

  const nextAsset: WhitePaperAsset = {
    ...existing,
    fileName: newFileName,
    mimeType: paperViz.mimeType,
    prompt: paperViz.styledPrompt,
    model: paperViz.model,
    byteSize: paperViz.data.length,
    qa: buildVisualQaSummaryFromPipeline(paperViz, "paperviz"),
    createdAt: new Date().toISOString(),
  };

  let finalMarkdown = report.markdown;
  const updatedReport = (await store.updateWhitePaperReport(userId, reportId, latest => {
    const latestAssets = [...(latest.assets || [])];
    const latestIdx = latestAssets.findIndex(a => a.id === assetId);
    if (latestIdx >= 0) {
      latestAssets[latestIdx] = nextAsset;
    } else {
      latestAssets.push(nextAsset);
    }
    finalMarkdown = oldFileName !== newFileName
      ? (latest.markdown || "").split(`assets/${oldFileName}`).join(`assets/${newFileName}`)
      : latest.markdown;
    return {
      ...latest,
      assets: latestAssets,
      markdown: finalMarkdown,
      updatedAt: new Date().toISOString(),
    };
  })) || report;

  await store.updateActionItem(userId, updatedReport.actionItemId, {
    detailedAnswer: finalMarkdown,
  });

  return { report: updatedReport, asset: nextAsset };
}

/**
 * Surgically refines an existing completed White Paper from voice or text instructions
 * (e.g., "Add a section on solid-state batteries with a comparison chart" or "Make the tone more
 * accessible for college freshmen"). Runs fast targeted Google Search grounding for any newly
 * requested topics, updates markdown/abstract/keyMetrics, renders any new SVG data chart, and
 * mirrors changes via SSE + APNs push.
 */
export async function refineWhitePaperJob(opts: {
  store: DataStore;
  userId: string;
  reportId: string;
  instructions: string;
  style?: ReportStyle;
  editorialVoice?: EditorialVoice;
}): Promise<WhitePaperReport> {
  const { store, userId, reportId } = opts;
  const cleanInstructions = opts.instructions.trim().slice(0, 1500);
  if (cleanInstructions.length < 3) {
    throw new Error("Please specify how you want to refine the white paper.");
  }
  const existing = await store.getWhitePaperReport(userId, reportId);
  if (!existing) throw new Error("White paper report not found");
  if (existing.status !== "completed") {
    throw new Error("Wait until the white paper finishes generating before refining it.");
  }

  const chosenStyle = normalizeReportStyle(opts.style || existing.style);
  const chosenVoice = normalizeEditorialVoice(opts.editorialVoice || existing.editorialVoice);
  const jobKey = `${userId}::${reportId}::refine`;
  if (activeJobs.has(jobKey)) return existing;

  const nowStart = new Date().toISOString();
  const refineStageLabel = `Refining paper: "${cleanInstructions.slice(0, 52)}"...`;
  const queued = (await store.updateWhitePaperReport(userId, reportId, cur => ({
    ...cur,
    style: chosenStyle,
    editorialVoice: chosenVoice,
    status: "writing",
    stageLabel: refineStageLabel,
    progressPercent: 15,
    error: undefined,
    updatedAt: nowStart,
  }))) || existing;
  emitUserSyncEvent(userId, { type: "report_update", report: queued });
  if (queued.actionItemId) {
    const updatedAction = await store.updateActionItem(userId, queued.actionItemId, {
      whitePaperStatus: "writing",
      whitePaperProgress: 15,
      whitePaperStage: queued.stageLabel,
    }).catch(() => null);
    if (updatedAction) emitUserSyncEvent(userId, { type: "action_upsert", item: updatedAction });
  }

  const run = (async () => {
    let current = queued;
    const reg = registerStudioJob({
      kind: "whitepaper",
      userId,
      reportId: current.id,
      actionItemId: current.actionItemId || undefined,
      label: `Refine white paper: ${(current.title || "").slice(0, 60)}`,
    });
    const checkpoint = async (
      status: WhitePaperJobStatus,
      stageLabel: string,
      progressPercent: number,
      extra: Partial<WhitePaperReport> = {},
    ) => {
      reg.touch();
      const saved = await store.updateWhitePaperReport(userId, current.id, latest => ({
        ...latest,
        ...extra,
        style: chosenStyle,
        status,
        stageLabel,
        progressPercent,
        updatedAt: new Date().toISOString(),
      }));
      if (!saved) return false;
      current = saved;
      emitUserSyncEvent(userId, { type: "report_update", report: current });
      if (current.actionItemId) {
        const updatedAction = await store.updateActionItem(userId, current.actionItemId, {
          whitePaperStatus: status,
          whitePaperProgress: progressPercent,
          whitePaperStage: stageLabel,
          ...(extra.abstract ? { condensedAnswer: extra.abstract } : {}),
          ...(extra.markdown ? { detailedAnswer: extra.markdown } : {}),
          ...(extra.sources ? { sources: extra.sources } : {}),
        }).catch(() => null);
        if (updatedAction) emitUserSyncEvent(userId, { type: "action_upsert", item: updatedAction });
      }
      return true;
    };

    try {
      const ai = createGenAIClient();
      const dateCtx = getCurrentDateContext();
      const prefs = await store.getPreferences(userId).catch(() => null);
      const brandKit = prefs?.brandKit?.enabled ? prefs.brandKit : undefined;

      // 1. Targeted live Google Search supplement for any newly requested section, comparison, or data
      let supplementalText = "";
      let mergedSources = [...(existing.sources || [])];
      if (!usesOnlyProjectSources(existing)) {
        if (!(await checkpoint("researching", "Gathering latest verified facts for your edits...", 32))) return;
        try {
          const supRes = await ai.models.generateContent({
            model: WHITEPAPER_FAST_MODEL,
            contents: [
              `Existing white paper title: "${existing.title}"`,
              `User refinement request: "${cleanInstructions}"`,
              `Today is ${dateCtx.fullDate}. If the refinement introduces new topics, stats, comparisons, or recent developments, use Google Search to produce a concise, evidence-rich 250–450 word memo with concrete ${dateCtx.currentYear} numbers and citations.`,
            ].join("\n"),
            config: {
              tools: [{ googleSearch: {} }],
              thinkingConfig: { thinkingLevel: ThinkingLevel.LOW },
            },
          });
          supplementalText = (supRes.text || "").trim();
          const rawSupSources = extractUniqueGroundingSources(supRes.candidates?.[0]?.groundingMetadata);
          const resolvedSup = await resolveGroundingSources(rawSupSources, 10);
          if (resolvedSup.length > 0) {
            mergedSources = Array.from(new Map([...mergedSources, ...resolvedSup].map(s => [s.uri, s])).values());
          }
        } catch (supErr: any) {
          console.warn("[whitepaper] Refine supplemental search skipped:", supErr?.message || supErr);
        }
      }

      // 2. Surgical revision of markdown, abstract, key metrics, and optional new SVG chart
      if (!(await checkpoint("writing", "Revising white paper manuscript...", 62))) return;
      const existingAssetsList = (existing.assets || [])
        .map(a => `- ![Figure ${a.figureNumber ?? ""}: ${a.title}](assets/${a.fileName})`)
        .join("\n");

      const activeVariantThemeId = existing.whitePaperVariants?.find(
        v => v.id === existing.whitePaperActiveVariantId,
      )?.visualThemeId;
      const isCrispyRefine = chosenStyle === "tufte" || activeVariantThemeId === "tufte_evidence";

      const voiceProfile = EDITORIAL_VOICES[chosenVoice];
      const refinePrompt = [
        `You are a Principal Research Editor applying SURGICAL ITERATIVE REFINEMENTS to a publication-grade White Paper (${dateCtx.fullDate}).`,
        "",
        `EDITORIAL VOICE TO MAINTAIN (${voiceProfile.name}):`,
        `- Style: ${voiceProfile.styleGuidance}`,
        `- Tone: ${voiceProfile.toneGuidance}`,
        `- Reviewer Standard: ${voiceProfile.reviewerEmphasis}`,
        "",
        `USER REFINEMENT REQUEST (EXECUTE EVERY CHANGE FAITHFULLY):`,
        `"${cleanInstructions}"`,
        "",
        "RULES:",
        "- Preserve existing sections, verified facts, inline citations [1]..[N], and existing `![Figure ...](assets/...)` image links unless the user asked to replace or cut them.",
        "- Integrate new sections, tighter phrasing, tone shifts, or comparative tables seamlessly in clean GitHub-Flavored Markdown.",
        isCrispyRefine
          ? "- CRISPY / TUFTE DATA-VIZ RULES: If adding a chart via `newChartSpec`, write a finding-first empirical title (never a generic label), prefer `slopegraph` (with `slopeColumns` + `slopeItems`), `dotPlot`, `smallMultiples` (shared identical units, never dual y-axes), sorted `horizontalBar`, or `line`, NEVER emit `donut`, and set `highlight: true` on at most ONE focal item. In booktabs tables or `keyMetrics[].note`, you may use compact inline `spark(v1, v2, ...)` trend notation for verified 4–12 point sequential series. Place `{{NEW_CHART}}` where the chart belongs."
          : "- If the user explicitly asks for a new chart/graph (or a new quantitative comparison strongly benefits from one), include ONE `newChartSpec` object (`kind`: bar|horizontalBar|line|donut|waterfall|slopegraph|dotPlot, `title`, `subtitle`, `unit`, `points` or `categories`+`series` or `slopeColumns`+`slopeItems`, `sourceNote`) and place `{{NEW_CHART}}` where it belongs in `markdown`. Otherwise omit `newChartSpec`.",
        "- Return ONLY valid JSON:",
        `{
  "title": "Updated or preserved paper title",
  "subtitle": "Updated or preserved subtitle",
  "abstract": "Concise 2-4 sentence executive abstract",
  "keyMetrics": [{ "label": "Metric", "value": "Value", "note": "Context" }],
  "markdown": "Full revised GitHub-Flavored Markdown paper",
  "newChartSpec": null
}`,
        "",
        `EXISTING ASSETS TO PRESERVE:\n${existingAssetsList || "(none)"}`,
        "",
        `EXISTING PAPER TITLE: ${existing.title}`,
        `EXISTING ABSTRACT: ${existing.abstract}`,
        `EXISTING MARKDOWN:\n${existing.markdown.slice(0, 28_000)}`,
        supplementalText ? `\nNEW VERIFIED RESEARCH SUPPLEMENT:\n${supplementalText.slice(0, 8_000)}` : "",
      ].join("\n");

      let parsed: any = null;
      for (const model of [WHITEPAPER_AUTHOR_MODEL, WHITEPAPER_FAST_MODEL]) {
        try {
          const res = await ai.models.generateContent({
            model,
            contents: refinePrompt,
            config: {
              responseMimeType: "application/json",
              thinkingConfig: {
                thinkingLevel: model === WHITEPAPER_FAST_MODEL ? ThinkingLevel.LOW : ThinkingLevel.MEDIUM,
              },
              maxOutputTokens: 65_536,
            },
          });
          parsed = JSON.parse(cleanJsonString(res.text || "{}"));
          if (typeof parsed?.markdown === "string" && parsed.markdown.trim().length > 100) break;
        } catch (err: any) {
          console.warn(`[whitepaper] Refine author ${model} failed:`, err?.message || err);
        }
      }

      if (!parsed || typeof parsed.markdown !== "string" || parsed.markdown.trim().length < 80) {
        throw new Error("Could not generate revised white paper content.");
      }

      let nextMarkdown = parsed.markdown.trim();
      const nextAssets: WhitePaperAsset[] = [...(existing.assets || [])];

      // 3. Optional deterministic SVG chart rendering if requested
      if (parsed.newChartSpec && typeof parsed.newChartSpec === "object") {
        try {
          const spec = sanitizeWhitePaperChartSpec(
            parsed.newChartSpec as PublicationChartSpec,
            existing.title,
            undefined,
          );
          if (hasValidChartData(spec)) {
            if (isCrispyRefine) {
              const tufteAudit = auditTufteChartSpec(spec);
              if (tufteAudit.autoFixesApplied.length > 0 || !tufteAudit.passed) {
                console.info(
                  `[whitepaper][tufte-integrity] refine newChartSpec (${spec.kind}): passed=${tufteAudit.passed}`
                  + (tufteAudit.autoFixesApplied.length > 0 ? ` autoFixes=[${tufteAudit.autoFixesApplied.join("; ")}]` : "")
                  + (tufteAudit.issues.length > 0 ? ` issues=[${tufteAudit.issues.join("; ")}]` : ""),
                );
              }
            }
            const svg = renderPublicationChartSVG(spec, chosenStyle, { brandKit, subtractive: true });
            if (svg.includes("<svg")) {
              const maxFig = nextAssets.reduce((m, a) => Math.max(m, a.figureNumber || 0), 0);
              const nextFig = maxFig + 1;
              const assetId = `fig-${nextFig}-rev-${String(Date.now()).slice(-4)}`;
              const fileName = `${assetId}-${slugifyTitle(spec.title || "chart").slice(0, 28)}.svg`;
              const buf = Buffer.from(svg, "utf8");
              await store.saveWhitePaperAssetBlob(userId, current.id, {
                assetId,
                fileName,
                mimeType: "image/svg+xml",
                data: buf,
              });
              const chartAsset: WhitePaperAsset = {
                id: assetId,
                kind: "chart",
                figureNumber: isCrispyRefine ? undefined : nextFig,
                title: String(spec.title || `Figure ${nextFig}`).slice(0, 90),
                caption: cleanFigureCaption(String(spec.subtitle || spec.title || ""), spec.sourceNote),
                sourceNote: spec.sourceNote ? String(spec.sourceNote).slice(0, 120) : undefined,
                fileName,
                mimeType: "image/svg+xml",
                byteSize: buf.length,
                createdAt: new Date().toISOString(),
              };
              nextAssets.push(chartAsset);
              const figBlock = isCrispyRefine
                ? `\n\n![${chartAsset.title}](assets/${fileName})\n*${chartAsset.caption}*\n\n`
                : `\n\n![Figure ${nextFig}: ${chartAsset.title}](assets/${fileName})\n*Figure ${nextFig}: ${chartAsset.caption}*\n\n`;
              if (nextMarkdown.includes("{{NEW_CHART}}")) {
                nextMarkdown = nextMarkdown.replace("{{NEW_CHART}}", figBlock.trim());
              } else {
                nextMarkdown = `${nextMarkdown}${figBlock}`;
              }
            }
          }
        } catch (chartErr: any) {
          console.warn("[whitepaper] Refine optional chart skipped:", chartErr?.message || chartErr);
        }
      }
      nextMarkdown = nextMarkdown.replace(/\{\{NEW_CHART\}\}/g, "").trim();

      const nextTitle = String(parsed.title || existing.title).trim().slice(0, 200) || existing.title;
      const nextSubtitle = parsed.subtitle ? String(parsed.subtitle).trim().slice(0, 240) : existing.subtitle;
      const nextAbstract = String(parsed.abstract || existing.abstract).trim().slice(0, 1200) || existing.abstract;
      const nextKeyMetrics: WhitePaperMetric[] | undefined = Array.isArray(parsed.keyMetrics) && parsed.keyMetrics.length > 0
        ? parsed.keyMetrics
            .slice(0, 6)
            .filter((m: any) => m?.label && m?.value)
            .map((m: any) => ({
              label: String(m.label).trim().slice(0, 80),
              value: String(m.value).trim().slice(0, 48),
              note: m.note ? String(m.note).trim().slice(0, 120) : undefined,
            }))
        : existing.keyMetrics;
      const wc = Math.max(1, nextMarkdown.split(/\s+/).filter(Boolean).length);
      const refinedReadMinutes = Math.max(1, Math.ceil(wc / 220));
      const refinedContract = checkWhitePaperContract(nextMarkdown, mergedSources.length);
      const refinedQuality = computeWhitePaperQualityScore(refinedContract, 0);

      // Keep active White Paper variant metadata & markdown blob in sync with the refined manuscript
      const latestForVariantSync = (await store.getWhitePaperReport(userId, current.id)) || current;
      const activeVariantId = latestForVariantSync.whitePaperActiveVariantId || "wpv_primary";
      let syncedVariants = latestForVariantSync.whitePaperVariants;
      if (Array.isArray(syncedVariants) && syncedVariants.length > 0) {
        const idx = syncedVariants.findIndex(v => v.id === activeVariantId);
        if (idx >= 0) {
          const target = syncedVariants[idx];
          const assetId = target.markdownAssetId || `wp-md-${target.id}`;
          await store.saveWhitePaperAssetBlob(userId, current.id, {
            assetId,
            fileName: `${assetId}.md`,
            mimeType: "text/markdown; charset=utf-8",
            data: Buffer.from(nextMarkdown, "utf8"),
          }).catch(() => {});
          syncedVariants = syncedVariants.map((v, i) =>
            i === idx
              ? {
                  ...v,
                  title: nextTitle,
                  ...(nextSubtitle ? { subtitle: nextSubtitle } : {}),
                  abstract: nextAbstract,
                  style: chosenStyle,
                  editorialVoice: chosenVoice,
                  wordCount: wc,
                  estimatedReadMinutes: refinedReadMinutes,
                  markdownAssetId: assetId,
                }
              : v,
          );
        }
      }

      await checkpoint("completed", "White paper refined", 100, {
        title: nextTitle,
        subtitle: nextSubtitle,
        abstract: nextAbstract,
        keyMetrics: nextKeyMetrics,
        markdown: nextMarkdown,
        sources: mergedSources,
        assets: nextAssets,
        editorialVoice: chosenVoice,
        ...(syncedVariants ? { whitePaperVariants: syncedVariants } : {}),
        citationCoverage: refinedContract.citationCoverage,
        qualityScore: refinedQuality,
        wordCount: wc,
        estimatedReadMinutes: refinedReadMinutes,
        // Clear stale audio flags so user can re-render updated narration if desired
        fullAudioStatus: undefined,
        fullAudioStage: undefined,
        fullAudioProgress: undefined,
        error: undefined,
      });

      emitAdkEvent(
        createEvent({
          author: "whitepaper_studio",
          invocationId: `wp-refine-${current.id}`,
          content: { role: "model", parts: [{ text: `Refined white paper "${nextTitle}" (${wc} words)` }] },
          actions: createEventActions({ stateDelta: { reportId: current.id, wordCount: wc, sourceCount: mergedSources.length } }),
        }),
        userId,
      );

      void notifyUserJobCompletePush(store, userId, {
        title: "White Paper Updated",
        subtitle: nextTitle.slice(0, 100),
        body: `Your edits are live (${wc.toLocaleString()} words · ${mergedSources.length} verified sources).`,
        deepLink: `meeker://research?id=${encodeURIComponent(current.actionItemId || current.id)}`,
        threadId: "meeker-whitepaper",
      });
    } catch (err: any) {
      const msg = String(err?.message || "White paper refinement failed").slice(0, 260);
      console.warn(`[whitepaper] Refine failed for ${reportId}:`, msg);
      // Restore completed status cleanly while surfacing the refinement error so the existing paper is never lost!
      await checkpoint("completed", "Refinement failed (original preserved)", 100, {
        error: msg,
      });
    } finally {
      reg.finish();
    }
  })().finally(() => activeJobs.delete(jobKey));

  activeJobs.set(jobKey, run);
  return queued;
}

export const DEFAULT_ZIP_ASSET_HYDRATION_CONCURRENCY = 4;
// 12 MiB raw assets -> ~16 MiB base64 in standalone HTML + 12 MiB raw ZIP assets = ~28 MiB (< 32 MiB Cloud Run limit).
export const DEFAULT_ZIP_ASSET_HYDRATION_MAX_BYTES = 12 * 1024 * 1024;

export async function buildWhitePaperZipBundle(opts: {
  store: DataStore;
  userId: string;
  reportId: string;
  style?: ReportStyle;
  assetConcurrency?: number;
  maxAssetBytes?: number;
}): Promise<{ fileName: string; buffer: Buffer }> {
  const { store, userId, reportId } = opts;
  const report = await store.getWhitePaperReport(userId, reportId);
  if (!report) throw new Error("White paper report not found");

  const blobs = await hydrateReportAssetsBounded(
    report.assets,
    asset => store.getWhitePaperAssetBlob(userId, reportId, asset.id),
    {
      concurrency: opts.assetConcurrency ?? DEFAULT_ZIP_ASSET_HYDRATION_CONCURRENCY,
      maxTotalBytes: opts.maxAssetBytes ?? DEFAULT_ZIP_ASSET_HYDRATION_MAX_BYTES,
    },
  );
  const includedAssetIds = new Set(blobs.map(b => b.assetId));
  const omittedAssetIds = report.assets.filter(a => !includedAssetIds.has(a.id)).map(a => a.id);

  const slug = slugifyTitle(report.title);
  const style = normalizeReportStyle(opts.style || report.style);
  const markdown = buildWhitePaperExportMarkdown(report);
  const sanitizedBlobs = blobs.map(b => {
    if (!isSvgAssetBlob(b.mimeType, b.fileName, b.data)) return b;
    const safe = sanitizeSvgMarkup(b.data.toString("utf8"));
    return safe ? { ...b, data: Buffer.from(safe, "utf8") } : { ...b, data: Buffer.alloc(0) };
  });
  const standaloneHtml = renderWhitePaperStandaloneHTML(report, sanitizedBlobs, style);

  const sourcesManifest: Record<string, unknown> = {
    title: report.title,
    sources: report.sources,
    assets: report.assets,
    ...(omittedAssetIds.length > 0 ? { omittedAssetIds } : {}),
  };

  const entries = [
    { name: `${slug}/${slug}.md`, data: markdown },
    { name: `${slug}/${slug}.html`, data: standaloneHtml },
    { name: `${slug}/sources.json`, data: JSON.stringify(sourcesManifest, null, 2) },
    ...sanitizedBlobs.map(b => ({ name: `${slug}/assets/${b.fileName}`, data: b.data })),
  ];

  return {
    fileName: `${slug}-whitepaper.zip`,
    buffer: buildZipArchive(entries),
  };
}

// ---- Multi-Variant White Paper Peer Artifact & Web Research Enrichment -----

const MAX_WHITEPAPER_VARIANTS = 6;

const activeVariantJobs = new Map<string, { promise: Promise<void>; signature: string; runId: string }>();
const activeEnrichJobs = new Map<string, Promise<void>>();

/**
 * Synthesizes a virtual primary WhitePaperVariant (`wpv_primary`) for legacy completed
 * web-research reports that predate multi-variant support, while excluding pure BYOS
 * user-source stubs until a styled White Paper variant has actually been authored.
 */
export function synthesizeLegacyWhitePaperVariants(report: WhitePaperReport): WhitePaperVariant[] {
  if (Array.isArray(report.whitePaperVariants) && report.whitePaperVariants.length > 0) {
    return report.whitePaperVariants;
  }
  const isPureByosStub =
    report.originKind === "user_sources"
    || report.engine === "source-ingestion"
    || report.engine === "byos-source-ingest";
  if (
    !isPureByosStub
    && report.status === "completed"
    && (report.wordCount || 0) >= 120
    && (report.markdown || "").trim().length > 200
  ) {
    const style = normalizeReportStyle(report.style);
    const theme = resolveVisualTheme(undefined, style);
    return [
      {
        id: "wpv_primary",
        title: report.title,
        ...(report.subtitle ? { subtitle: report.subtitle } : {}),
        abstract: report.abstract || "",
        style,
        ...(report.editorialVoice ? { editorialVoice: report.editorialVoice } : {}),
        visualThemeId: theme.id,
        visualThemeName: theme.name,
        wordCount: report.wordCount,
        estimatedReadMinutes: report.estimatedReadMinutes || Math.max(1, Math.ceil(report.wordCount / 220)),
        createdAt: report.createdAt,
      },
    ];
  }
  return [];
}

async function snapshotLegacyPrimaryVariantIfNeeded(
  store: DataStore,
  userId: string,
  report: WhitePaperReport,
): Promise<WhitePaperVariant[]> {
  const base = synthesizeLegacyWhitePaperVariants(report);
  if (base.length === 0) return [];
  const next: WhitePaperVariant[] = [];
  for (const variant of base) {
    if (variant.id === "wpv_primary" && !variant.markdownAssetId && (report.markdown || "").trim().length > 0) {
      const primaryAssetId = "wp-md-wpv_primary";
      await store.saveWhitePaperAssetBlob(userId, report.id, {
        assetId: primaryAssetId,
        fileName: `${primaryAssetId}.md`,
        mimeType: "text/markdown; charset=utf-8",
        data: Buffer.from(report.markdown, "utf8"),
      });
      next.push({ ...variant, markdownAssetId: primaryAssetId });
    } else {
      next.push(variant);
    }
  }
  return next;
}

function appendWhitePaperVariant(
  existingVariants: WhitePaperVariant[],
  newVariant: WhitePaperVariant,
  maxVariants = MAX_WHITEPAPER_VARIANTS,
): { nextVariants: WhitePaperVariant[]; droppedVariants: WhitePaperVariant[] } {
  const deduped = existingVariants.filter(v => v.id !== newVariant.id);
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

function normalizeLengthPreset(raw?: string | null): WhitePaperLengthPreset {
  return raw === "brief" ? "brief" : "comprehensive";
}

function styleAuthoringGuidance(style: ReportStyle): string {
  switch (style) {
    case "consulting":
      return "McKinsey/BCG Strategy Consulting Dossier: Pyramid Principle answer-first structure, MECE numbered sections, quantified financial/operational impact tables, explicit strategic trade-offs, and a concrete phased execution roadmap.";
    case "academic":
      return "Nature/IEEE Academic Paper: rigorous scholarly register, clear methodology and evidence synthesis, explicit scope conditions and uncertainty bounds, comparative evidence tables, and critical limitations / open research questions.";
    case "technical":
      return "Principal Systems Engineering White Paper: concrete architectural mechanics, quantitative performance/latency/cost benchmarks, failure modes and operational trade-offs, and an actionable implementation blueprint.";
    case "minimalist":
      return "Swiss Modernist Executive Monograph: high-density signal-only clarity, crisp short paragraphs, scannable comparative tables, and zero throat-clearing or filler.";
    case "tufte":
      return "Edward Tufte Evidence Monograph (Graphics Press / Beautiful Evidence / Crispy): high information density with micro/macro analytical clarity, finding-first declarative headings and exhibits (state the empirical takeaway, never generic labels like 'Capex by Year'), radical spatial proximity (NEVER write 'Figure 1', 'Table 2', or 'see below' — discuss each adjacent visual directly where it sits), crisp booktabs comparative tables with exact tabular numbers and units, optional compact inline `spark(v1, v2, ...)` trend notation in table cells or KPI notes when summarizing a verified 4–12 point sequential series from sources, inline cited evidence [n] ready for right-margin sidenotes, and zero fluff, sloganizing, pie/donut charts, or decorative filler.";
    case "editorial":
    default:
      return "Flagship Editorial Magazine Feature (The Economist / Financial Times Weekend): compelling analytical narrative arc, authoritative thesis-driven prose, provocative pull-quote blockquotes, sharp comparative tables, and unmistakable strategic stakes.";
  }
}

export function buildProjectKnowledgeContext(report: WhitePaperReport): {
  userSourcesBlock: string;
  sourceCatalogBlock: string;
  existingReportBlock: string;
  existingAssetsBlock: string;
  isUserSourcesOnly: boolean;
} {
  const isUserSourcesOnly = usesOnlyProjectSources(report);

  const userSources = Array.isArray(report.userSources) ? report.userSources : [];
  const perSourceBudget = userSources.length > 0
    ? Math.max(2_500, Math.floor(38_000 / userSources.length))
    : 0;

  const userSourcesBlock = userSources.length > 0
    ? userSources
        .map((src, idx) => {
          const originTag = src.url || src.fileName || src.kind;
          const lines = [
            `### User Source ${idx + 1}: ${src.title} (${src.kind} · ${originTag})`,
            `Summary: ${src.summary}`,
          ];
          if (src.keyPoints && src.keyPoints.length > 0) {
            lines.push(`Key Points:\n${src.keyPoints.map(p => `- ${p}`).join("\n")}`);
          }
          if (src.extractedExcerpt) {
            lines.push(`Extracted Content:\n${src.extractedExcerpt.slice(0, perSourceBudget)}`);
          }
          return lines.join("\n");
        })
        .join("\n\n")
    : "";

  const sources = Array.isArray(report.sources) ? report.sources : [];
  const sourceCatalogBlock = sources.length > 0
    ? sources.map((s, idx) => `[${idx + 1}] ${s.title} — ${s.uri}`).join("\n")
    : "";

  const metricsLines = (report.keyMetrics || [])
    .map(m => `- ${m.label}: ${m.value}${m.note ? ` (${m.note})` : ""}`)
    .join("\n");

  const existingParts: string[] = [];
  if (report.title) existingParts.push(`Project Title: ${report.title}`);
  if (report.subtitle) existingParts.push(`Project Subtitle: ${report.subtitle}`);
  if (report.abstract) existingParts.push(`Existing Abstract:\n${report.abstract}`);
  if (metricsLines) existingParts.push(`Key Metrics:\n${metricsLines}`);
  if (report.markdown && report.markdown.trim()) {
    existingParts.push(`Existing Project Knowledge / Manuscript:\n${report.markdown.slice(0, 26_000)}`);
  }

  const figureAssets = (report.assets || []).filter(a => a.kind !== "cover");
  const existingAssetsBlock = figureAssets.length > 0
    ? figureAssets
        .map(a => `- ![Figure ${a.figureNumber ?? ""}: ${a.title}](assets/${a.fileName}) — ${a.caption}`)
        .join("\n")
    : "";

  return {
    userSourcesBlock,
    sourceCatalogBlock,
    existingReportBlock: existingParts.join("\n\n"),
    existingAssetsBlock,
    isUserSourcesOnly,
  };
}

function stripUnknownAssetLinks(markdown: string, assets: WhitePaperAsset[]): string {
  const validFiles = new Set((assets || []).map(a => a.fileName));
  return markdown.replace(/!\[[^\]]*\]\(assets\/([^)\s]+)\)/g, (match, fileName: string) =>
    validFiles.has(fileName) ? match : "",
  );
}

function findMatchingWhitePaperVariant(
  variants: WhitePaperVariant[],
  style: ReportStyle,
  visualThemeId: string,
  editorialVoice: EditorialVoice,
  lengthPreset: WhitePaperLengthPreset,
): WhitePaperVariant | undefined {
  const targetTheme = normalizeVisualThemeId(visualThemeId) || visualThemeId;
  for (let i = variants.length - 1; i >= 0; i--) {
    const v = variants[i];
    const vTheme = normalizeVisualThemeId(v.visualThemeId) || v.visualThemeId;
    const vVoice = normalizeEditorialVoice(v.editorialVoice);
    const vLen = normalizeLengthPreset(v.lengthPreset);
    if (v.style === style && vTheme === targetTheme && vVoice === editorialVoice && vLen === lengthPreset) {
      return v;
    }
  }
  return undefined;
}

/**
 * Generates a styled White Paper peer-artifact variant grounded strictly in the project's
 * knowledge (`userSources`, `sources`, existing `abstract`/`markdown`/`keyMetrics`).
 * Respects `originKind === "user_sources"` by executing ZERO web searches.
 * Supports up to 6 rolling variants per project, snapshotting any legacy `"wpv_primary"`
 * markdown into `wp-md-wpv_primary` before overwriting `report.markdown`.
 */
export async function generateWhitePaperVariantForReport(opts: {
  store: DataStore;
  userId: string;
  reportId: string;
  style?: ReportStyle;
  editorialVoice?: EditorialVoice;
  visualThemeId?: string;
  lengthPreset?: WhitePaperLengthPreset;
  instructions?: string;
  forceRegenerate?: boolean;
}): Promise<{ report: WhitePaperReport; status: string; variantId?: string; cached?: boolean }> {
  const { store, userId, reportId, forceRegenerate } = opts;

  const report = await store.getWhitePaperReport(userId, reportId);
  if (!report) {
    throw new Error("White paper report not found");
  }
  const hasKnowledge =
    report.status === "completed"
    || (report.markdown || "").trim().length >= 40
    || (report.userSources?.length ?? 0) > 0;
  if (!hasKnowledge) {
    throw new Error("Wait until the research report finishes generating before creating a White Paper variant.");
  }

  const prefs = await store.getPreferences(userId).catch(() => null);
  const explicitTheme = getVisualThemeById(opts.visualThemeId);
  const style = normalizeReportStyle(opts.style || explicitTheme?.baseStyle || report.style || prefs?.reportStyle);
  const theme =
    style === "tufte" && explicitTheme && explicitTheme.baseStyle !== "tufte"
      ? resolveVisualTheme("tufte_evidence", "tufte")
      : resolveVisualTheme(opts.visualThemeId, style);
  const editorialVoice = normalizeEditorialVoice(opts.editorialVoice || report.editorialVoice || prefs?.editorialVoice);
  const lengthPreset = normalizeLengthPreset(opts.lengthPreset);
  const cleanInstructions = (opts.instructions || "").trim().slice(0, 1500);

  // 1. Reuse matching cached variant when !forceRegenerate and no custom instructions were passed
  if (!forceRegenerate && !cleanInstructions) {
    const existingVariants = synthesizeLegacyWhitePaperVariants(report);
    const matched = findMatchingWhitePaperVariant(existingVariants, style, theme.id, editorialVoice, lengthPreset);
    if (matched) {
      let cachedMarkdown = "";
      if (matched.markdownAssetId) {
        const blob = await store.getWhitePaperAssetBlob(userId, reportId, matched.markdownAssetId).catch(() => null);
        if (blob?.data?.length) cachedMarkdown = blob.data.toString("utf8");
      }
      if (!cachedMarkdown.trim() && (matched.id === report.whitePaperActiveVariantId || matched.id === "wpv_primary")) {
        cachedMarkdown = report.markdown || "";
      }
      if (cachedMarkdown.trim().length > 100) {
        if (
          report.whitePaperActiveVariantId === matched.id
          && report.whitePaperVariantStatus === "completed"
          && Array.isArray(report.whitePaperVariants)
          && report.whitePaperVariants.length > 0
        ) {
          return { report, status: "completed", variantId: matched.id, cached: true };
        }
        const snapshotted = await snapshotLegacyPrimaryVariantIfNeeded(store, userId, report);
        const switched = (await store.updateWhitePaperReport(userId, reportId, cur => ({
          ...cur,
          title: matched.title || cur.title,
          subtitle: matched.subtitle ?? cur.subtitle,
          abstract: matched.abstract || cur.abstract,
          markdown: cachedMarkdown,
          style: matched.style,
          editorialVoice: matched.editorialVoice || editorialVoice,
          wordCount: matched.wordCount || countWords(cachedMarkdown),
          estimatedReadMinutes: matched.estimatedReadMinutes || Math.max(1, Math.ceil(countWords(cachedMarkdown) / 220)),
          whitePaperVariants: snapshotted.length > 0 ? snapshotted : (cur.whitePaperVariants || existingVariants),
          whitePaperActiveVariantId: matched.id,
          whitePaperVariantStatus: "completed",
          whitePaperVariantProgress: 100,
          whitePaperVariantStage: `${theme.shortName} white paper ready`,
          whitePaperVariantError: undefined,
          updatedAt: new Date().toISOString(),
        }))) || report;
        emitUserSyncEvent(userId, { type: "report_update", report: switched });
        return { report: switched, status: "completed", variantId: matched.id, cached: true };
      }
    }
  }

  // 2. Deduplicate in-flight jobs per (userId, reportId)
  const jobKey = `${userId}::${reportId}::whitepaper_variant`;
  const signature = `${style}|${theme.id}|${editorialVoice}|${lengthPreset}|${cleanInstructions.toLowerCase()}`;
  const active = activeVariantJobs.get(jobKey);
  if (!forceRegenerate && active && active.signature === signature) {
    return { report, status: report.whitePaperVariantStatus || "queued" };
  }

  // 3. Snapshot legacy wpv_primary BEFORE overwriting anything so prior White Paper text is never lost
  const preservedVariants = await snapshotLegacyPrimaryVariantIfNeeded(store, userId, report);

  // 4. Persist immediate queued status transactionally so concurrent studio updates are never clobbered
  const lengthLabel = lengthPreset === "brief" ? "Executive Brief" : "Comprehensive Edition";
  const now = new Date().toISOString();
  const queued = (await store.updateWhitePaperReport(userId, reportId, latestForQueue => ({
    ...latestForQueue,
    ...(preservedVariants.length > 0 ? { whitePaperVariants: preservedVariants } : {}),
    whitePaperVariantStatus: "queued",
    whitePaperVariantProgress: 8,
    whitePaperVariantStage: `Queued ${theme.shortName} ${lengthLabel}...`,
    whitePaperVariantError: undefined,
    updatedAt: now,
  }))) || report;
  emitUserSyncEvent(userId, { type: "report_update", report: queued });

  const runId = crypto.randomBytes(6).toString("hex");
  const promise = (async () => {
    let current = { ...queued };
    const variantId = `wpv_${crypto.randomUUID().replace(/-/g, "").slice(0, 10)}`;
    const reg = registerStudioJob({
      kind: "whitepaper_variant",
      userId,
      reportId: current.id,
      actionItemId: current.actionItemId || undefined,
      label: `${theme.shortName} white paper (${lengthPreset})`,
    });

    const isSuperseded = () => {
      const cur = activeVariantJobs.get(jobKey);
      return Boolean(cur && cur.runId !== runId);
    };

    const checkpoint = async (
      status: WhitePaperVariantStatus,
      stage: string,
      progress: number,
      extra: Partial<WhitePaperReport> = {},
    ): Promise<boolean> => {
      if (isSuperseded()) return false;
      reg.touch();
      const saved = await store.updateWhitePaperReport(userId, current.id, latest => ({
        ...latest,
        ...extra,
        whitePaperVariantStatus: status,
        whitePaperVariantStage: stage,
        whitePaperVariantProgress: progress,
        updatedAt: new Date().toISOString(),
      }));
      if (!saved) return false;
      current = saved;
      emitUserSyncEvent(userId, { type: "report_update", report: current });
      return true;
    };

    try {
      const semStats = STUDIO_RENDER_SEMAPHORE.stats();
      if (semStats.active >= semStats.maxConcurrent) {
        if (!(await checkpoint("queued", "Waiting for Studio authoring slot...", 12))) return;
      }

      const authored = await STUDIO_RENDER_SEMAPHORE.withPermit(async () => {
        if (isSuperseded()) return null;
        reg.touch();
        const voiceProfile = EDITORIAL_VOICES[editorialVoice];
        const dateCtx = getCurrentDateContext();
        const latestSourceReport = (await store.getWhitePaperReport(userId, current.id)) || current;
        const knowledge = buildProjectKnowledgeContext(latestSourceReport);

        if (!(await checkpoint(
          "writing",
          `Authoring ${theme.shortName} ${lengthLabel} (${voiceProfile.name})...`,
          28,
        ))) {
          return null;
        }

        const wordTarget = lengthPreset === "brief"
          ? "1,200–1,800 words across 3–4 focused numbered ## sections, at least 1 structured GFM comparison/data table, and 1–2 editorial blockquote callouts"
          : "3,000–4,500 words across 5–6 deep numbered ## sections with ### subsections, at least 2 structured GFM comparison/data tables, and 2–3 editorial blockquote callouts";

        const groundingContract = knowledge.isUserSourcesOnly
          ? [
              "STRICT PRIVACY & GROUNDING CONTRACT (USER-SOURCES-ONLY PROJECT):",
              "- Ground EVERY claim, metric, finding, quote, and recommendation STRICTLY in the User Sources and Project Knowledge provided below.",
              "- Do NOT rely on external web knowledge or invent statistics, benchmarks, or citations not present in the provided sources.",
              "- When referencing a User Source without a numbered URL entry, attribute it inline by document/source title (e.g., \"According to *Source Title*...\").",
              knowledge.sourceCatalogBlock
                ? `- For URLs listed in the Numbered Source Catalog below, you may also cite inline using [1]..[${latestSourceReport.sources.length}]. Never invent indices outside 1..${latestSourceReport.sources.length}.`
                : "- Do NOT invent numeric [N] citations because no numbered web catalog is attached.",
            ].join("\n")
          : [
              "GROUNDING & CITATION CONTRACT:",
              `- Synthesize faithfully from the Project Knowledge, User Sources, and Verified Source Catalog (indices 1..${Math.max(1, latestSourceReport.sources.length)}).`,
              latestSourceReport.sources.length > 0
                ? `- Cite verified facts inline with [1]..[${latestSourceReport.sources.length}] matching ONLY the Verified Source Catalog below. Never invent indices outside 1..${latestSourceReport.sources.length}.`
                : "- Attribute facts clearly to the provided project sources.",
              knowledge.userSourcesBlock
                ? "- Integrate insights and evidence from the attached User Sources alongside web research findings."
                : "",
            ].filter(Boolean).join("\n");

        const prompt = [
          `You are a Principal Research Fellow and Executive Editor authoring a publication-grade White Paper edition (${dateCtx.fullDate}).`,
          "",
          `PUBLICATION STYLE (${style.toUpperCase()} · Visual Theme: ${theme.name}):`,
          styleAuthoringGuidance(style),
          "",
          `COMMISSIONED EDITORIAL VOICE (${voiceProfile.name} / "${voiceProfile.id}") — FOLLOW STRICTLY:`,
          `- Style Guidance: ${voiceProfile.styleGuidance}`,
          `- Tone Guidance: ${voiceProfile.toneGuidance}`,
          `- Analytical Lens: ${voiceProfile.analyticalLens}`,
          "",
          `LENGTH & STRUCTURAL TARGET (${lengthPreset.toUpperCase()}):`,
          `Write ${wordTarget}.`,
          "",
          cleanInstructions ? `CUSTOM USER INSTRUCTIONS (EXECUTE FAITHFULLY):\n"${cleanInstructions}"\n` : "",
          groundingContract,
          "",
          knowledge.sourceCatalogBlock ? `VERIFIED SOURCE CATALOG:\n${knowledge.sourceCatalogBlock}\n` : "",
          knowledge.userSourcesBlock ? `ATTACHED USER SOURCES:\n${knowledge.userSourcesBlock}\n` : "",
          knowledge.existingReportBlock ? `PROJECT KNOWLEDGE BASE:\n${knowledge.existingReportBlock}\n` : "",
          knowledge.existingAssetsBlock
            ? `OPTIONAL EXISTING VISUAL EXHIBITS (reference ONLY exact paths below if directly relevant; do not invent new image links):\n${knowledge.existingAssetsBlock}\n`
            : "",
          "OUTPUT REQUIREMENTS:",
          "- Format `markdown` in clean GitHub-Flavored Markdown WITHOUT repeating the top # Title, Abstract, or a References section.",
          "- Every section must be substantive (zero empty sections, zero TODO/TBD/TKTK/FIXME/[insert ...] placeholders).",
          "- End with a concrete, numbered Strategic Playbook / Recommendations section.",
          "- Return ONLY valid JSON matching this exact schema:",
          `{
  "title": "Compelling publication title tailored to this edition",
  "subtitle": "Crisp analytical subtitle (10-20 words)",
  "abstract": "100-155 word executive abstract summarizing core thesis, strongest grounded evidence, and strategic takeaway",
  "keyMetrics": [
    { "label": "Short KPI label (2-4 words)", "value": "Punchy grounded figure", "note": "Brief context (4-8 words)" }
  ],
  "markdown": "Complete GitHub-Flavored Markdown manuscript body"
}`,
        ].filter(Boolean).join("\n");

        const ai = createGenAIClient();
        let parsed: any = null;
        let lastErr: unknown;

        for (const model of [WHITEPAPER_AUTHOR_MODEL, WHITEPAPER_FAST_MODEL]) {
          try {
            const res = await withRetry(
              () =>
                ai.models.generateContent({
                  model,
                  contents: prompt,
                  config: {
                    responseMimeType: "application/json",
                    thinkingConfig: {
                      thinkingLevel: model === WHITEPAPER_FAST_MODEL ? ThinkingLevel.LOW : ThinkingLevel.MEDIUM,
                    },
                    maxOutputTokens: 65_536,
                  },
                }),
              {
                maxAttempts: 2,
                baseDelayMs: model === WHITEPAPER_AUTHOR_MODEL ? 1_200 : 800,
                label: `wp-variant-${model}`,
              },
            );
            const candidate = JSON.parse(cleanJsonString(res.text || "{}"));
            if (typeof candidate?.markdown === "string" && candidate.markdown.trim().length >= 160) {
              parsed = candidate;
              break;
            }
            lastErr = new Error(`Model ${model} returned insufficient white paper markdown`);
          } catch (err: any) {
            lastErr = err;
            console.warn(`[whitepaper] Variant author ${model} failed:`, String(err?.message || err).slice(0, 160));
          }
        }

        if (!parsed || typeof parsed.markdown !== "string" || parsed.markdown.trim().length < 160) {
          throw lastErr instanceof Error ? lastErr : new Error("Could not generate styled White Paper variant.");
        }

        if (!(await checkpoint("writing", "Formatting & packaging white paper edition...", 84))) {
          return null;
        }

        return { parsed, latestSourceReport };
      });

      if (!authored || isSuperseded()) return;

      const { parsed, latestSourceReport } = authored;
      const rawMarkdown = stripUnknownAssetLinks(String(parsed.markdown || "").trim(), latestSourceReport.assets || [])
        .replace(/\{\{\s*FIGURE\s*:[^}]+\}\}/gi, "")
        .replace(/\n{3,}/g, "\n\n")
        .trim();
      const nextTitle = String(parsed.title || latestSourceReport.title).trim().slice(0, 200) || latestSourceReport.title;
      const nextSubtitle = parsed.subtitle
        ? String(parsed.subtitle).trim().slice(0, 240)
        : latestSourceReport.subtitle;
      const nextAbstract = String(parsed.abstract || latestSourceReport.abstract || "").trim().slice(0, 1200)
        || latestSourceReport.abstract;
      const parsedMetrics: WhitePaperMetric[] = Array.isArray(parsed.keyMetrics)
        ? parsed.keyMetrics
            .slice(0, 6)
            .filter((m: any) => m?.label && m?.value)
            .map((m: any) => ({
              label: String(m.label).trim().slice(0, 64),
              value: String(m.value).trim().slice(0, 48),
              note: m.note ? String(m.note).trim().slice(0, 120) : undefined,
            }))
        : [];
      const nextKeyMetrics = parsedMetrics.length > 0 ? parsedMetrics : latestSourceReport.keyMetrics;
      const wordCount = Math.max(1, countWords(rawMarkdown));
      const estimatedReadMinutes = Math.max(1, Math.ceil(wordCount / 220));
      const completedAt = new Date().toISOString();
      const markdownAssetId = `wp-md-${variantId}`;

      // Save new variant markdown blob first so it is durable before report points to it
      await store.saveWhitePaperAssetBlob(userId, current.id, {
        assetId: markdownAssetId,
        fileName: `${markdownAssetId}.md`,
        mimeType: "text/markdown; charset=utf-8",
        data: Buffer.from(rawMarkdown, "utf8"),
      });

      // Re-read latest report right before final write and ensure legacy primary is snapshotted
      const latestBeforeComplete = (await store.getWhitePaperReport(userId, current.id)) || current;
      const baseVariants = await snapshotLegacyPrimaryVariantIfNeeded(store, userId, latestBeforeComplete);

      const newVariant: WhitePaperVariant = {
        id: variantId,
        title: nextTitle,
        ...(nextSubtitle ? { subtitle: nextSubtitle } : {}),
        abstract: nextAbstract,
        style,
        editorialVoice,
        visualThemeId: theme.id,
        visualThemeName: theme.name,
        lengthPreset,
        wordCount,
        estimatedReadMinutes,
        markdownAssetId,
        createdAt: completedAt,
      };

      const { nextVariants, droppedVariants } = appendWhitePaperVariant(baseVariants, newVariant, MAX_WHITEPAPER_VARIANTS);
      if (droppedVariants.length > 0 && typeof store.deleteWhitePaperAssetBlob === "function") {
        await Promise.all(
          droppedVariants
            .filter(v => Boolean(v.markdownAssetId))
            .map(v => store.deleteWhitePaperAssetBlob(userId, current.id, v.markdownAssetId!).catch(() => {})),
        );
      }

      const readyStage = `${theme.shortName} white paper ready (${wordCount.toLocaleString()} words)`;
      const savedOk = await checkpoint("completed", readyStage, 100, {
        title: nextTitle,
        subtitle: nextSubtitle,
        abstract: nextAbstract,
        keyMetrics: nextKeyMetrics,
        markdown: rawMarkdown,
        style,
        editorialVoice,
        wordCount,
        estimatedReadMinutes,
        whitePaperVariants: nextVariants,
        whitePaperActiveVariantId: variantId,
        whitePaperVariantError: undefined,
      });
      if (!savedOk) return;

      if (current.actionItemId && typeof store.updateActionItem === "function") {
        const mirroredItem = await store.updateActionItem(userId, current.actionItemId, {
          condensedAnswer: nextAbstract || undefined,
          detailedAnswer: rawMarkdown,
          whitePaperWordCount: wordCount,
        }).catch(() => null);
        if (mirroredItem) emitUserSyncEvent(userId, { type: "action_upsert", item: mirroredItem });
      }

      console.log(
        `[whitepaper] Variant completed for ${current.id}: variant=${variantId}, style=${style}, theme=${theme.id}, preset=${lengthPreset}, words=${wordCount}`,
      );

      emitAdkEvent(
        createEvent({
          author: "whitepaper_studio",
          invocationId: `wp-variant-${current.id}`,
          content: {
            role: "model",
            parts: [{ text: `Authored ${theme.name} White Paper variant "${nextTitle}" (${wordCount} words)` }],
          },
          actions: createEventActions({
            stateDelta: {
              reportId: current.id,
              variantId,
              style,
              editorialVoice,
              visualThemeId: theme.id,
              lengthPreset,
              wordCount,
              variantCount: nextVariants.length,
            },
          }),
        }),
        userId,
      );

      void notifyUserJobCompletePush(store, userId, {
        title: "White Paper Ready",
        subtitle: nextTitle.slice(0, 100),
        body: `${theme.name} · ${wordCount.toLocaleString()} words. Tap to read or export.`,
        deepLink: `meeker://research?id=${encodeURIComponent(current.actionItemId || current.id)}`,
        threadId: "meeker-whitepapers",
      }).catch(() => {});
    } catch (err: any) {
      const msg = String(err?.message || "White paper variant generation failed").slice(0, 280);
      console.warn(`[whitepaper] Variant generation failed for ${current.id}:`, msg);
      await checkpoint("failed", "White paper generation failed", 0, {
        whitePaperVariantError: msg,
      });
    } finally {
      reg.finish();
    }
  })().finally(() => {
    const cur = activeVariantJobs.get(jobKey);
    if (cur && cur.runId === runId) {
      activeVariantJobs.delete(jobKey);
    }
  });

  activeVariantJobs.set(jobKey, { promise, signature, runId });
  return { report: queued, status: "queued" };
}

/**
 * Loads a specific White Paper variant's Markdown (from blob storage or legacy fallback)
 * and renders styled standalone publication HTML using the variant's style & visualThemeId.
 */
export async function getWhitePaperVariantContent(opts: {
  store: DataStore;
  userId: string;
  reportId: string;
  variantId: string;
}): Promise<{ variant: WhitePaperVariant; markdown: string; html: string } | null> {
  const { store, userId, reportId, variantId } = opts;
  const report = await store.getWhitePaperReport(userId, reportId);
  if (!report) return null;

  const variants = synthesizeLegacyWhitePaperVariants(report);
  const variant = variants.find(v => v.id === variantId);
  if (!variant) return null;

  let markdown = "";
  if (variant.markdownAssetId) {
    const blob = await store.getWhitePaperAssetBlob(userId, reportId, variant.markdownAssetId).catch(() => null);
    if (blob?.data?.length) {
      markdown = blob.data.toString("utf8");
    }
  }
  if (!markdown.trim() && (variant.id === report.whitePaperActiveVariantId || variant.id === "wpv_primary")) {
    markdown = report.markdown || "";
  }
  if (!markdown.trim()) return null;

  const [blobsRaw, prefs] = await Promise.all([
    Promise.all((report.assets || []).map(a => store.getWhitePaperAssetBlob(userId, reportId, a.id).catch(() => null))),
    store.getPreferences(userId).catch(() => null),
  ]);
  const blobs = blobsRaw.filter((b): b is NonNullable<typeof b> => Boolean(b));

  const resolvedStyle = normalizeReportStyle(variant.style || report.style);
  const resolvedWordCount = variant.wordCount || countWords(markdown);
  const variantReport: WhitePaperReport = {
    ...report,
    title: variant.title || report.title,
    subtitle: variant.subtitle ?? report.subtitle,
    abstract: variant.abstract || report.abstract,
    markdown,
    style: resolvedStyle,
    editorialVoice: variant.editorialVoice || report.editorialVoice,
    wordCount: resolvedWordCount,
    estimatedReadMinutes: variant.estimatedReadMinutes || Math.max(1, Math.ceil(resolvedWordCount / 220)),
    updatedAt: variant.createdAt || report.updatedAt,
  };

  const html = renderWhitePaperStandaloneHTML(
    variantReport,
    blobs,
    resolvedStyle,
    prefs?.brandKit,
    variant.visualThemeId,
  );

  return { variant, markdown, html };
}

function upsertWebEnrichmentSection(existingMarkdown: string, enrichmentSection: string): string {
  const cleaned = (existingMarkdown || "").replace(/\r\n?/g, "\n");
  const lines = cleaned.split("\n");
  const startIdx = lines.findIndex(line => /^##\s+Web Research Enrichment\b/i.test(line.trim()));
  if (startIdx === -1) {
    const base = cleaned.trimEnd();
    return base ? `${base}\n\n${enrichmentSection.trim()}` : enrichmentSection.trim();
  }
  let endIdx = lines.length;
  for (let i = startIdx + 1; i < lines.length; i++) {
    if (/^##\s+/.test(lines[i].trim())) {
      endIdx = i;
      break;
    }
  }
  const before = lines.slice(0, startIdx).join("\n").trimEnd();
  const after = lines.slice(endIdx).join("\n").trimStart();
  return [before, enrichmentSection.trim(), after].filter(Boolean).join("\n\n").trim();
}

function mergeKeyMetricsPreservingUser(
  existing: WhitePaperMetric[] | undefined,
  discovered: WhitePaperMetric[],
): WhitePaperMetric[] | undefined {
  const out: WhitePaperMetric[] = [];
  const seen = new Set<string>();
  const add = (m: WhitePaperMetric) => {
    const key = m.label.trim().toLowerCase();
    if (!key || seen.has(key)) return;
    seen.add(key);
    out.push(m);
  };
  for (const m of existing || []) add(m);
  for (const m of discovered) add(m);
  return out.length > 0 ? out.slice(0, 6) : existing;
}

/**
 * Enriches an existing BYOS/user-sources (or completed) project with live Google-Search-grounded
 * web research. Deduplicates & appends newly discovered sources without shifting existing citation
 * indices, merges key metrics and grounded synthesis notes without deleting any `userSources` or
 * Studio artifacts, and updates `originKind` to `"hybrid"` (when `userSources` exist) or `"web_research"`.
 */
export async function enrichProjectWithWebResearch(opts: {
  store: DataStore;
  userId: string;
  reportId: string;
  instructions?: string;
}): Promise<{ report: WhitePaperReport; status: string }> {
  const { store, userId, reportId } = opts;
  const cleanInstructions = (opts.instructions || "").trim().slice(0, 1500);

  const report = await store.getWhitePaperReport(userId, reportId);
  if (!report) {
    throw new Error("White paper report not found");
  }
  const hasSeed =
    report.status === "completed"
    || (report.markdown || "").trim().length >= 40
    || (report.userSources?.length ?? 0) > 0;
  if (!hasSeed) {
    throw new Error("Wait until the project finishes loading before enriching with web research.");
  }

  const jobKey = `${userId}::${reportId}::enrich`;
  if (activeEnrichJobs.has(jobKey)) {
    return { report, status: report.enrichStatus || "running" };
  }

  const running = (await store.updateWhitePaperReport(userId, reportId, cur => ({
    ...cur,
    enrichStatus: "running",
    enrichStage: "Searching live web sources to enrich project knowledge...",
    enrichError: undefined,
    updatedAt: new Date().toISOString(),
  }))) || report;
  emitUserSyncEvent(userId, { type: "report_update", report: running });

  const reg = registerStudioJob({
    kind: "enrich",
    userId,
    reportId,
    actionItemId: report.actionItemId || undefined,
    label: `Web enrich: ${(report.title || reportId).slice(0, 60)}`,
  });

  const run = (async () => {
    const updateEnrichStage = async (stage: string): Promise<void> => {
      reg.touch();
      const next = await store.updateWhitePaperReport(userId, reportId, latest => ({
        ...latest,
        enrichStatus: "running",
        enrichStage: stage,
        enrichError: undefined,
        updatedAt: new Date().toISOString(),
      })).catch(() => null);
      if (next) emitUserSyncEvent(userId, { type: "report_update", report: next });
    };

    try {
      const ai = createGenAIClient();
      const dateCtx = getCurrentDateContext();
      const userSourceBrief = (report.userSources || [])
        .map((s, idx) => `${idx + 1}. ${s.title} (${s.kind}): ${s.summary}${(s.keyPoints?.length ?? 0) > 0 ? ` | Key points: ${s.keyPoints!.slice(0, 3).join("; ")}` : ""}`)
        .join("\n");

      const scopeBlock = [
        `PROJECT TITLE: ${report.title}`,
        report.subtitle ? `PROJECT SUBTITLE: ${report.subtitle}` : "",
        report.abstract ? `PROJECT ABSTRACT: ${report.abstract}` : "",
        userSourceBrief ? `USER SOURCES ALREADY IN PROJECT:\n${userSourceBrief}` : "",
        cleanInstructions ? `SPECIFIC ENRICHMENT FOCUS: ${cleanInstructions}` : "",
      ].filter(Boolean).join("\n\n");

      const searchAngles = [
        {
          angle: "Latest primary data, benchmarks & authoritative releases",
          prompt: `TODAY IS ${dateCtx.fullDate}. Using live Google Search, gather the latest ${dateCtx.currentYear} primary statistics, benchmarks, official documentation, and verified developments directly expanding on this project:\n\n${scopeBlock}\n\nProduce a dense 300-450 word factual memo with concrete figures, exact dates, and named authoritative sources.`,
        },
        {
          angle: "Independent market context, comparisons & real-world case studies",
          prompt: `TODAY IS ${dateCtx.fullDate}. Using live Google Search, gather independent comparative data, leading organizations, production case studies, and unit-economics context complementing this project:\n\n${scopeBlock}\n\nProduce a dense 300-450 word factual memo with specific named examples and hard numbers.`,
        },
        {
          angle: "Counter-evidence, risks, methodology caveats & forward outlook",
          prompt: `TODAY IS ${dateCtx.fullDate}. Using live Google Search, investigate limitations, counterarguments, methodology critiques, regulatory/operational risks, and ${dateCtx.currentYear}-${dateCtx.currentYear + 2} outlook relevant to this project:\n\n${scopeBlock}\n\nProduce a dense 250-400 word evidence-backed memo.`,
        },
      ];

      const memos = await Promise.all(
        searchAngles.map(async spec => {
          try {
            const res = await withRetry(
              () =>
                ai.models.generateContent({
                  model: WHITEPAPER_FAST_MODEL,
                  contents: spec.prompt,
                  config: {
                    tools: [{ googleSearch: {} }],
                    thinkingConfig: { thinkingLevel: ThinkingLevel.LOW },
                  },
                }),
              { maxAttempts: 2, baseDelayMs: 900, label: `enrich-search` },
            );
            return {
              angle: spec.angle,
              findings: (res.text || "").trim(),
              sources: extractGroundingFromResponse(res),
            };
          } catch (err: any) {
            console.warn(`[whitepaper] Enrichment track "${spec.angle}" skipped:`, String(err?.message || err).slice(0, 140));
            return { angle: spec.angle, findings: "", sources: [] as GroundingSource[] };
          }
        }),
      );

      await updateEnrichStage("Verifying & deduplicating newly discovered web sources...");

      const rawNewSources = dedupeSources(memos.map(m => m.sources));
      const resolvedNewSources = await resolveGroundingSources(rawNewSources, 16);

      const latestBeforeSynth = await store.getWhitePaperReport(userId, reportId);
      if (!latestBeforeSynth) return;

      // Preserve existing sources in-place so existing inline [1]..[K] citations never shift
      const existingSources = Array.isArray(latestBeforeSynth.sources) ? [...latestBeforeSynth.sources] : [];
      const seenCanonical = new Set(existingSources.map(s => s.uri.replace(/\/+$/, "").toLowerCase()));
      const addedSources: GroundingSource[] = [];
      for (const s of resolvedNewSources) {
        const canonical = s.uri.replace(/\/+$/, "").toLowerCase();
        if (seenCanonical.has(canonical)) continue;
        seenCanonical.add(canonical);
        addedSources.push(s);
      }
      const mergedSources = [...existingSources, ...addedSources];

      await updateEnrichStage(`Synthesizing ${addedSources.length} new web sources into project knowledge...`);

      const catalogLines = mergedSources.map((s, idx) => `[${idx + 1}] ${s.title} — ${s.uri}`).join("\n");
      const memoBody = memos
        .filter(m => m.findings)
        .map(m => `### ${m.angle}\n${m.findings}`)
        .join("\n\n");

      let synthesisMarkdown = "";
      let discoveredMetrics: WhitePaperMetric[] = [];

      if (memoBody.trim()) {
        try {
          const synthPrompt = [
            `You are a Senior Research Analyst integrating verified ${dateCtx.monthYear} live web research into an existing Meeker knowledge project.`,
            "",
            scopeBlock,
            "",
            `MERGED VERIFIED SOURCE CATALOG (cite inline using ONLY valid indices 1..${Math.max(1, mergedSources.length)}):`,
            catalogLines || "(No external catalog URLs)",
            "",
            `LIVE WEB RESEARCH FINDINGS:\n${memoBody.slice(0, 14_000)}`,
            "",
            "Return ONLY valid JSON:",
            `{
  "synthesisBody": "Concise 300-550 word GitHub-Flavored Markdown synthesis (NO top ## heading; use ### subsections, **bold lead-in** bullets, and one compact comparison/metric table if helpful) citing sources inline with [N].",
  "keyMetrics": [
    { "label": "Short metric label", "value": "Concrete figure", "note": "Brief context with year" }
  ]
}`,
          ].join("\n");

          const synthRes = await withRetry(
            () =>
              ai.models.generateContent({
                model: WHITEPAPER_FAST_MODEL,
                contents: synthPrompt,
                config: {
                  responseMimeType: "application/json",
                  thinkingConfig: { thinkingLevel: ThinkingLevel.LOW },
                  maxOutputTokens: 32_768,
                },
              }),
            { maxAttempts: 2, baseDelayMs: 800, label: "enrich-synth" },
          );
          const parsed = JSON.parse(cleanJsonString(synthRes.text || "{}"));
          if (typeof parsed?.synthesisBody === "string" && parsed.synthesisBody.trim().length >= 40) {
            synthesisMarkdown = parsed.synthesisBody.trim();
          }
          if (Array.isArray(parsed?.keyMetrics)) {
            discoveredMetrics = parsed.keyMetrics
              .slice(0, 4)
              .filter((m: any) => m?.label && m?.value)
              .map((m: any) => ({
                label: String(m.label).trim().slice(0, 64),
                value: String(m.value).trim().slice(0, 48),
                note: m.note ? String(m.note).trim().slice(0, 120) : undefined,
              }));
          }
        } catch (synthErr: any) {
          console.warn("[whitepaper] Enrichment synthesis fallback:", String(synthErr?.message || synthErr).slice(0, 140));
          synthesisMarkdown = memos
            .filter(m => m.findings)
            .map(m => `### ${m.angle}\n\n${m.findings.slice(0, 1_200)}`)
            .join("\n\n");
        }
      }

      // Snapshot any legacy primary White Paper before transactionally appending enrichment notes
      const latestForSnapshot = await store.getWhitePaperReport(userId, reportId);
      if (!latestForSnapshot) return;
      const snapshottedVariants = await snapshotLegacyPrimaryVariantIfNeeded(store, userId, latestForSnapshot);

      let finalAddedSources: GroundingSource[] = [];
      let finalMergedSources: GroundingSource[] = [];
      let nextMarkdown = "";
      let nextWordCount = 1;
      let nextOriginKind: ProjectOriginKind = "web_research";
      let completedStage = "";

      const saved = await store.updateWhitePaperReport(userId, reportId, latest => {
        // Re-merge sources against the freshest `latest.sources` inside the transaction
        const freshExistingSources = Array.isArray(latest.sources) ? [...latest.sources] : [];
        const freshSeen = new Set(freshExistingSources.map(s => s.uri.replace(/\/+$/, "").toLowerCase()));
        finalAddedSources = [];
        for (const s of addedSources) {
          const canonical = s.uri.replace(/\/+$/, "").toLowerCase();
          if (freshSeen.has(canonical)) continue;
          freshSeen.add(canonical);
          finalAddedSources.push(s);
        }
        finalMergedSources = [...freshExistingSources, ...finalAddedSources];

        const enrichmentSection = synthesisMarkdown
          ? [
              `## Web Research Enrichment (${dateCtx.monthYear})`,
              "",
              `> **Live Grounding Added:** ${finalAddedSources.length} verified web source${finalAddedSources.length === 1 ? "" : "s"} merged with project knowledge on ${dateCtx.fullDate}.`,
              "",
              synthesisMarkdown,
            ].join("\n")
          : "";

        nextMarkdown = enrichmentSection
          ? upsertWebEnrichmentSection(latest.markdown || "", enrichmentSection)
          : latest.markdown;
        nextWordCount = Math.max(1, countWords(nextMarkdown));
        const nextReadMinutes = Math.max(1, Math.ceil(nextWordCount / 220));
        nextOriginKind = (latest.userSources?.length ?? 0) > 0 ? "hybrid" : "web_research";
        const nextMetrics = mergeKeyMetricsPreservingUser(latest.keyMetrics, discoveredMetrics);
        completedStage = finalAddedSources.length > 0
          ? `Enriched with ${finalAddedSources.length} verified web source${finalAddedSources.length === 1 ? "" : "s"}`
          : "Web research enrichment verified (project already current)";

        return {
          ...latest,
          ...(snapshottedVariants.length > 0 ? { whitePaperVariants: snapshottedVariants } : {}),
          sources: finalMergedSources,
          keyMetrics: nextMetrics,
          markdown: nextMarkdown,
          wordCount: nextWordCount,
          estimatedReadMinutes: nextReadMinutes,
          originKind: nextOriginKind,
          enrichStatus: "completed",
          enrichStage: completedStage,
          enrichError: undefined,
          updatedAt: new Date().toISOString(),
        };
      });
      if (!saved) return;
      emitUserSyncEvent(userId, { type: "report_update", report: saved });

      if (saved.actionItemId && typeof store.updateActionItem === "function") {
        const mirroredItem = await store.updateActionItem(userId, saved.actionItemId, {
          sources: finalMergedSources,
          detailedAnswer: nextMarkdown,
          whitePaperWordCount: nextWordCount,
        }).catch(() => null);
        if (mirroredItem) emitUserSyncEvent(userId, { type: "action_upsert", item: mirroredItem });
      }

      console.log(
        `[whitepaper] Enriched ${saved.id}: +${finalAddedSources.length} sources (total=${finalMergedSources.length}), originKind=${nextOriginKind}`,
      );

      emitAdkEvent(
        createEvent({
          author: "whitepaper_studio",
          invocationId: `wp-enrich-${saved.id}`,
          content: {
            role: "model",
            parts: [{ text: `Enriched "${saved.title}" with ${finalAddedSources.length} verified web sources` }],
          },
          actions: createEventActions({
            stateDelta: {
              reportId: saved.id,
              addedSourcesCount: finalAddedSources.length,
              totalSourcesCount: finalMergedSources.length,
              originKind: nextOriginKind,
            },
          }),
        }),
        userId,
      );

      void notifyUserJobCompletePush(store, userId, {
        title: "Web Research Added",
        subtitle: saved.title.slice(0, 100),
        body: completedStage,
        deepLink: `meeker://research?id=${encodeURIComponent(saved.actionItemId || saved.id)}`,
        threadId: "meeker-whitepapers",
      }).catch(() => {});
    } catch (err: any) {
      const msg = String(err?.message || "Web research enrichment failed").slice(0, 280);
      console.warn(`[whitepaper] Enrichment failed for ${reportId}:`, msg);
      const failed = await store.updateWhitePaperReport(userId, reportId, latest => ({
        ...latest,
        enrichStatus: "failed",
        enrichStage: "Web enrichment failed",
        enrichError: msg,
        updatedAt: new Date().toISOString(),
      })).catch(() => null);
      if (failed) {
        emitUserSyncEvent(userId, { type: "report_update", report: failed });
      }
    }
  })().finally(() => {
    reg.finish();
    activeEnrichJobs.delete(jobKey);
  });

  activeEnrichJobs.set(jobKey, run);
  return { report: running, status: "running" };
}

if (import.meta.url && process.argv[1] === fileURLToPath(import.meta.url)) {
  const sampleAssets: WhitePaperAsset[] = [
    { id: "cover", kind: "cover", title: "Hero", caption: "Cover", fileName: "cover.jpg", mimeType: "image/jpeg", createdAt: "2026-12-13T00:00:00Z" },
    { id: "fig-1", kind: "chart", figureNumber: 1, title: "Cost Curve", caption: "Cost drops 48%.", sourceNote: "Source: BNEF [1]", fileName: "fig-1-cost.svg", mimeType: "image/svg+xml", createdAt: "2026-12-13T00:00:00Z" },
    { id: "fig-2", kind: "diagram", figureNumber: 2, title: "System Flow", caption: "End-to-end flow.", fileName: "fig-2-flow.png", mimeType: "image/png", createdAt: "2026-12-13T00:00:00Z" },
  ];
  const injected = injectFiguresIntoMarkdown("## 1. Intro\n\n{{FIGURE:fig-1}}\n\n## 2. Detail\n\nText.", sampleAssets);
  assert.ok(injected.includes("![Figure 1: Cost Curve](assets/fig-1-cost.svg)"));
  assert.ok(injected.includes("*Figure 1: Cost drops 48%.*"));
  assert.ok(!injected.includes("(Source: BNEF [1])"));
  assert.ok(injected.includes("![Figure 2: System Flow](assets/fig-2-flow.png)"));
  assert.ok(!injected.includes("{{FIGURE:"));
  assert.equal(slugifyTitle("Solid-State Batteries: 2026 Roadmap!"), "solid-state-batteries-2026-roadmap");
  assert.equal(cleanFigureCaption("Figure 2: Architecture diagram (Source: Google [1])", "Source: Google [1]"), "Architecture diagram");
  assert.equal(
    synthesizeSourceTitle("https://antigravity.google/blog/gemini-4-neon-in-google-antigravity/", "antigravity.google"),
    "antigravity.google — Gemini 4 Neon In Google Antigravity",
  );
  const summaryAudio = buildWhitePaperAudioSummaryScript({
    title: "Gemini 4 Neon Playbook",
    subtitle: "Late-2026 Prompt Engineering",
    abstract: "Prompting shifted toward structured agent contracts.",
    keyMetrics: [{ label: "Latency", value: "-42%", note: "with prompt caching" }],
  });
  assert.ok(summaryAudio.includes("Gemini 4 Neon Playbook.") && summaryAudio.includes("Key figures at a glance."));

  // 1. Editorial voices & normalizeEditorialVoice
  const allVoices: EditorialVoice[] = ["briefer", "operator", "analyst", "scholar", "narrator"];
  assert.deepEqual(Object.keys(EDITORIAL_VOICES).sort(), [...allVoices].sort());
  for (const voiceId of allVoices) {
    const profile = EDITORIAL_VOICES[voiceId];
    assert.equal(profile.id, voiceId);
    assert.ok(profile.name.length >= 6);
    assert.ok(profile.styleGuidance.length >= 20);
    assert.ok(profile.toneGuidance.length >= 10);
    assert.ok(profile.analyticalLens.length >= 15);
    assert.ok(profile.reviewerEmphasis.length >= 20);
    assert.equal(normalizeEditorialVoice(voiceId), voiceId);
    assert.equal(normalizeEditorialVoice(`  ${voiceId.toUpperCase()}  `), voiceId);
  }
  assert.equal(normalizeEditorialVoice(undefined), "briefer");
  assert.equal(normalizeEditorialVoice(null), "briefer");
  assert.equal(normalizeEditorialVoice(""), "briefer");
  assert.equal(normalizeEditorialVoice("unknown-mode"), "briefer");
  assert.equal(normalizeEditorialVoice("Executive Briefer"), "briefer");
  assert.equal(normalizeEditorialVoice("Plain-Spoken Operator"), "operator");
  assert.equal(normalizeEditorialVoice("Skeptical Analyst"), "analyst");
  assert.equal(normalizeEditorialVoice("Academic Survey"), "scholar");
  assert.equal(normalizeEditorialVoice("Explanatory Narrator"), "narrator");

  // 2. checkWhitePaperContract — high-coverage passing paper (ignoring headings, table separators, code fences, figure anchors, short transitions)
  const cleanPaper = [
    "## 1. Executive Context",
    "",
    "Three dynamics drive this shift:",
    "",
    "Enterprise inference budgets fell 58% across hyperscale deployments in 2026 as FP4 serving matured across production clusters [1].",
    "",
    "{{FIGURE:fig-1}}",
    "",
    "| Metric | 2024 | 2026 |",
    "| :--- | :---: | ---: |",
    "| Cost / 1M tok | $4.50 | $0.45 [2] |",
    "",
    "## 2. System Architecture",
    "",
    "Modern multi-agent pipelines decouple grounded evidence retrieval from synthesis to reduce hallucination rates by more than half [2, 3].",
    "",
    "```ts",
    "// Code fence contents and short snippets should never count as uncited prose",
    "const latencyMs = 120;",
    "```",
    "",
    "{{FIGURE:fig-2}}",
    "",
    "## 3. Benchmarks & Economics",
    "",
    "Independent evaluations confirm that structured contract checks catch citation drift before final publication [3][4].",
    "",
    "{{FIGURE:fig-3}}",
    "",
    "## 4. Roadmap",
    "",
    "1. **Standardize verification gates:** Deploy automated citation coverage checks prior to executive distribution",
    "   across all research workflows so multi-line wrapped items retain attribution [1][4].",
    "",
    "{{FIGURE:fig-4}}",
  ].join("\n");

  const cleanReport = checkWhitePaperContract(cleanPaper, 5, ["fig-1", "fig-2", "fig-3", "fig-4"]);
  assert.equal(cleanReport.passes, true);
  assert.deepEqual(cleanReport.issues, []);
  assert.equal(cleanReport.totalBodyParagraphs, 4);
  assert.equal(cleanReport.citedBodyParagraphs, 4);
  assert.equal(cleanReport.citationCoverage, 1);
  assert.deepEqual(cleanReport.unknownCitations, []);
  assert.equal(cleanReport.unusedSourcesCount, 1); // source [5] unused
  assert.deepEqual(cleanReport.emptySections, []);
  assert.deepEqual(cleanReport.placeholders, []);
  assert.deepEqual(cleanReport.missingFigureAnchors, []);
  assert.deepEqual(cleanReport.weakestSections, []);

  // 3. checkWhitePaperContract — uncited paragraphs & weakestSections detection
  const uncitedPaper = [
    "## 1. Grounded Intro",
    "",
    "Solid-state cathode density reached 450 Wh/kg in late 2026 pilot lines operated by tier-one cell manufacturers [1].",
    "",
    "## 2. Uncited Analysis",
    "",
    "Manufacturing yields remain the single largest barrier to commercial scale across automotive battery gigafactories worldwide.",
    "",
    "Supply chain bottlenecks in sulfide electrolytes could delay mass-market parity well past initial vendor projections.",
  ].join("\n");

  const uncitedReport = checkWhitePaperContract(uncitedPaper, 3);
  assert.equal(uncitedReport.passes, false);
  assert.equal(uncitedReport.totalBodyParagraphs, 3);
  assert.equal(uncitedReport.citedBodyParagraphs, 1);
  assert.ok(uncitedReport.citationCoverage > 0.3 && uncitedReport.citationCoverage < 0.35);
  assert.equal(uncitedReport.weakestSections.length, 1);
  assert.equal(uncitedReport.weakestSections[0].heading, "2. Uncited Analysis");
  assert.equal(uncitedReport.weakestSections[0].uncitedCount, 2);
  assert.equal(uncitedReport.weakestSections[0].coverage, 0);
  assert.ok(uncitedReport.issues.some(i => /Low citation coverage/i.test(i)));

  // 4. checkWhitePaperContract — unknown [99] and [0] citations (must not count as valid citations)
  const unknownCitePaper = [
    "## 1. Claims",
    "",
    "Unverified projections claim a 10x throughput jump across legacy accelerators without hardware changes [99].",
    "",
    "Zero-indexed citations should also fail validation cleanly under the mechanical contract gate [0].",
  ].join("\n");

  const unknownCiteReport = checkWhitePaperContract(unknownCitePaper, 4);
  assert.equal(unknownCiteReport.passes, false);
  assert.deepEqual(unknownCiteReport.unknownCitations, [0, 99]);
  assert.equal(unknownCiteReport.citedBodyParagraphs, 0);
  assert.equal(unknownCiteReport.citationCoverage, 0);
  assert.ok(unknownCiteReport.issues.some(i => i.includes("[99]") && i.includes("[0]")));

  // 5. checkWhitePaperContract — placeholder detection (TODO, TBD, TKTK, FIXME, [insert ...])
  const placeholderPaper = [
    "## 1. Draft Notes",
    "",
    "TODO verify final Q4 hyperscaler capex numbers with primary filings before board circulation [1].",
    "",
    "Regional energy pricing remains TBD pending utility tariff disclosures and [insert regional chart here] review [2].",
    "",
    "Add TKTK methodology note and FIXME cross-check on latency percentiles before release [1].",
  ].join("\n");

  const placeholderReport = checkWhitePaperContract(placeholderPaper, 2);
  assert.equal(placeholderReport.passes, false);
  assert.ok(placeholderReport.placeholders.includes("TODO"));
  assert.ok(placeholderReport.placeholders.includes("TBD"));
  assert.ok(placeholderReport.placeholders.includes("TKTK"));
  assert.ok(placeholderReport.placeholders.includes("FIXME"));
  assert.ok(placeholderReport.placeholders.includes("[insert regional chart here]"));
  assert.ok(placeholderReport.issues.some(i => /Unresolved placeholder/i.test(i)));

  // 6. checkWhitePaperContract — empty section detection
  const emptySectionPaper = [
    "## 1. Populated Overview",
    "",
    "Verified 2026 deployments show measurable gains in reliability when structured evaluation suites run before release [1].",
    "",
    "## 2. Empty Section",
    "",
    "## 3. Partially Populated",
    "",
    "### 3.1 Real Content",
    "",
    "Benchmark latency stabilized below 140 milliseconds across regional edge deployments in late 2026 [2].",
    "",
    "### 3.2 Empty Trailing Sub",
  ].join("\n");

  const emptySectionReport = checkWhitePaperContract(emptySectionPaper, 2);
  assert.equal(emptySectionReport.passes, false);
  assert.ok(emptySectionReport.emptySections.includes("2. Empty Section"));
  assert.ok(emptySectionReport.emptySections.includes("3.2 Empty Trailing Sub"));
  assert.ok(emptySectionReport.issues.some(i => /Empty section/i.test(i)));

  // 7. checkWhitePaperContract — missing {{FIGURE:fig-3}} anchor detection
  const missingFigPaper = [
    "## 1. Visuals",
    "",
    "Figure 1, Figure 2, and Figure 4 anchor key quantitative comparisons derived from primary 2026 telemetry [1][2].",
    "",
    "{{FIGURE:fig-1}}",
    "{{FIGURE:fig-2}}",
    "{{FIGURE:fig-4}}",
  ].join("\n");

  const missingFigReport = checkWhitePaperContract(missingFigPaper, 2, ["fig-1", "fig-2", "fig-3", "fig-4"]);
  assert.equal(missingFigReport.passes, false);
  assert.deepEqual(missingFigReport.missingFigureAnchors, ["fig-3"]);
  assert.ok(missingFigReport.issues.some(i => i.includes("{{FIGURE:fig-3}}")));

  // 8. computeWhitePaperQualityScore blending sanity checks
  const cleanScore = computeWhitePaperQualityScore(cleanReport, 4, 92);
  assert.ok(cleanScore >= 95 && cleanScore <= 100, `Expected high quality score, got ${cleanScore}`);
  const degradedScore = computeWhitePaperQualityScore(unknownCiteReport, 4, 55);
  assert.ok(degradedScore < 45, `Expected degraded quality score < 45, got ${degradedScore}`);

  // 9. generateImageWithGoogleModel — native Background.TRANSPARENT + referenceImages + fallback stripping
  (async () => {
    const calls: any[] = [];
    const fakeAi = {
      models: {
        async generateContent(req: any) {
          calls.push(req);
          if (req.model === WHITEPAPER_IMAGE_MODEL && calls.length === 1) {
            return {
              candidates: [{ content: { parts: [{ inlineData: { mimeType: "image/png", data: Buffer.from("png1").toString("base64") } }] } }],
            };
          }
          if (req.model === WHITEPAPER_IMAGE_MODEL) {
            throw Object.assign(new Error("503 service unavailable"), { status: 503 });
          }
          return {
            candidates: [{ content: { parts: [{ inlineData: { mimeType: "image/jpeg", data: Buffer.from("jpg2").toString("base64") } }] } }],
          };
        },
      },
    } as unknown as GoogleGenAI;

    const r1 = await generateImageWithGoogleModel(
      fakeAi,
      "Isolated botanical branch",
      WHITEPAPER_IMAGE_MODEL,
      "16:9",
      "2K",
      {
        background: "TRANSPARENT",
        outputMimeType: "image/png",
        referenceImages: [{ data: Buffer.from("refimg"), mimeType: "image/png" }],
      },
    );
    assert.equal(r1.model, WHITEPAPER_IMAGE_MODEL);
    assert.equal(r1.mimeType, "image/png");
    assert.equal(calls[0].config.imageConfig.background, Background.TRANSPARENT);
    assert.equal(calls[0].config.imageConfig.outputMimeType, "image/png");
    assert.ok(Array.isArray(calls[0].contents));
    assert.equal(calls[0].contents[0].inlineData.mimeType, "image/png");
    assert.equal(calls[0].contents[0].inlineData.data, Buffer.from("refimg").toString("base64"));
    assert.equal(calls[0].contents[1].text, "Isolated botanical branch");

    // Second call: nano-banana-3 throws 400 on outputMimeType -> retries nano-banana-3 keeping background intact
    const callsMime: any[] = [];
    const fakeAiMime400 = {
      models: {
        async generateContent(req: any) {
          callsMime.push(req);
          if (req.config?.imageConfig?.outputMimeType) {
            throw Object.assign(new Error("400 INVALID_ARGUMENT: outputMimeType is not supported"), { status: 400 });
          }
          return {
            candidates: [{ content: { parts: [{ inlineData: { mimeType: "image/png", data: Buffer.from("png_nb3").toString("base64") } }] } }],
          };
        },
      },
    } as unknown as GoogleGenAI;
    const rMime = await generateImageWithGoogleModel(
      fakeAiMime400,
      "Transparent leaf",
      WHITEPAPER_IMAGE_MODEL,
      "16:9",
      "2K",
      { background: "TRANSPARENT", outputMimeType: "image/png" },
    );
    assert.equal(rMime.model, WHITEPAPER_IMAGE_MODEL);
    assert.equal(callsMime.length, 2);
    assert.equal(callsMime[0].config.imageConfig.background, Background.TRANSPARENT);
    assert.equal(callsMime[0].config.imageConfig.outputMimeType, "image/png");
    assert.equal(callsMime[1].config.imageConfig.background, Background.TRANSPARENT);
    assert.equal(callsMime[1].config.imageConfig.outputMimeType, undefined);

    // Third call fails on nano-banana-3 (503) and falls back to WHITEPAPER_IMAGE_FALLBACK_MODEL with background stripped
    const r2 = await generateImageWithGoogleModel(
      fakeAi,
      "Fallback test",
      WHITEPAPER_IMAGE_MODEL,
      "16:9",
      "2K",
      { background: "TRANSPARENT" },
    );
    assert.equal(r2.model, WHITEPAPER_IMAGE_FALLBACK_MODEL);
    assert.equal(calls[1].model, WHITEPAPER_IMAGE_MODEL);
    assert.equal(calls[1].config.imageConfig.background, Background.TRANSPARENT);
    assert.equal(calls[2].model, WHITEPAPER_IMAGE_FALLBACK_MODEL);
    assert.equal(calls[2].config.imageConfig.background, undefined);
    assert.equal(calls[2].config.imageConfig.outputMimeType, undefined);

    // 9b. Nano Banana 3 research-visuals upgrades: 3:2 + thinkingLevel HIGH + 400 fallback + SVG_LAYERING
    const nb3OptCalls: any[] = [];
    const fakeAiNb3 = {
      models: {
        async generateContent(req: any) {
          nb3OptCalls.push(req);
          if (req.config?.thinkingConfig && nb3OptCalls.length === 1) {
            throw Object.assign(new Error("400 INVALID_ARGUMENT: thinkingConfig not supported"), { status: 400 });
          }
          if (req.config?.imageConfig?.task === ImageTask.SVG_LAYERING) {
            return {
              candidates: [{
                content: {
                  parts: [
                    { text: "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 960 640\"><rect width=\"960\" height=\"640\" fill=\"#FFFFFF\"/></svg>" },
                    { inlineData: { mimeType: "image/png", data: Buffer.from("svg_png").toString("base64") } },
                  ],
                },
              }],
            };
          }
          return {
            candidates: [{ content: { parts: [{ inlineData: { mimeType: "image/png", data: Buffer.from("nb3_32").toString("base64") } }] } }],
          };
        },
      },
    } as unknown as GoogleGenAI;

    const r32 = await generateImageWithGoogleModel(
      fakeAiNb3,
      "Editorial scientific diagram",
      WHITEPAPER_IMAGE_MODEL,
      "3:2",
      "2K",
      { thinkingLevel: "HIGH" },
    );
    assert.equal(r32.model, WHITEPAPER_IMAGE_MODEL);
    assert.equal(nb3OptCalls[0].config.imageConfig.aspectRatio, "3:2");
    assert.equal(nb3OptCalls[0].config.thinkingConfig.thinkingLevel, ThinkingLevel.HIGH);
    assert.equal(nb3OptCalls[1].config.thinkingConfig, undefined, "Should retry without thinkingConfig on 400");

    const rSvgLayer = await generateImageWithGoogleModel(
      fakeAiNb3,
      "Layered schematic",
      WHITEPAPER_IMAGE_MODEL,
      "3:2",
      "2K",
      { task: "SVG_LAYERING", thinkingLevel: "MEDIUM" },
    );
    assert.ok(rSvgLayer.svgText?.includes("<svg "), "SVG_LAYERING should surface extracted SVG text");
    assert.deepEqual(nb3OptCalls[2].config.responseModalities, ["TEXT", "IMAGE"]);

    // 9c. materializeVisualAsset — transparent cutout + SVG leader callouts + vision QA 1-retry fix + SVG fallback
    const cutoutFlowCalls: any[] = [];
    let visionTurn = 0;
    const fakeAiCutout = {
      models: {
        async generateContent(req: any) {
          cutoutFlowCalls.push(req);
          if (req.model === WHITEPAPER_FAST_MODEL) {
            visionTurn++;
            if (visionTurn === 1) {
              return {
                text: JSON.stringify({
                  pass: false,
                  severity: "fix",
                  issues: ["Unwanted label text baked onto battery tab"],
                  fixPrompt: "Remove all text from the battery tab while keeping the pouch cell geometry unchanged.",
                }),
              };
            }
            return { text: JSON.stringify({ pass: true, severity: "ok", issues: [] }) };
          }
          return {
            candidates: [{
              content: {
                parts: [{ inlineData: { mimeType: "image/png", data: Buffer.from(`cutout_v${cutoutFlowCalls.length}`).toString("base64") } }],
              },
            }],
          };
        },
      },
    } as unknown as GoogleGenAI;

    const cutoutRes = await materializeVisualAsset(
      fakeAiCutout,
      {
        id: "fig-2",
        kind: "diagram",
        renderMode: "cutout_annotated",
        title: "Solid-state pouch cell stack",
        caption: "Layered electrode architecture with sulfide solid separator.",
        sourceNote: "Source: Battery Lab [1]",
        cutoutSpec: {
          subjectPrompt: "Isometric cross-section cutaway of a solid-state lithium pouch battery cell",
          callouts: [
            { label: "Lithium anode", detail: "20 um foil", side: "left", targetX: 0.32, targetY: 0.30, highlight: true },
            { label: "Sulfide separator", detail: "Solid ceramic", side: "right", targetX: 0.65, targetY: 0.52 },
          ],
        },
      },
      2,
      "technical",
    );
    assert.ok(cutoutRes, "Cutout composite should succeed after 1 targeted vision QA fix");
    assert.equal(cutoutRes!.meta.kind, "diagram", "Must preserve iOS wire-safe kind='diagram'");
    assert.equal(cutoutRes!.meta.mimeType, "image/svg+xml");
    assert.ok(cutoutRes!.meta.model?.includes("+svg-cutout"));
    const cutoutSvgText = cutoutRes!.blob.data.toString("utf8");
    assert.ok(cutoutSvgText.includes("data:image/png;base64,") && cutoutSvgText.includes("Lithium anode") && cutoutSvgText.includes("<polyline "));
    // Verify image-to-image retry sent original cutout PNG in referenceImages with TRANSPARENT background
    const imgCalls = cutoutFlowCalls.filter(c => c.model === WHITEPAPER_IMAGE_MODEL);
    assert.equal(imgCalls.length, 2, "Should invoke Nano Banana 3 once initially + once for targeted QA fix");
    assert.equal(imgCalls[0].config.imageConfig.background, Background.TRANSPARENT);
    assert.equal(imgCalls[0].config.thinkingConfig.thinkingLevel, ThinkingLevel.HIGH);
    assert.ok(Array.isArray(imgCalls[1].contents) && imgCalls[1].contents[0].inlineData?.mimeType === "image/png");

    // 9d. materializeVisualAsset — persistent drop falls back to SVG flow diagram when chartSpec exists, or drops cleanly
    const fakeAiAlwaysDrop = {
      models: {
        async generateContent(req: any) {
          if (req.model === WHITEPAPER_FAST_MODEL) {
            return { text: JSON.stringify({ pass: false, severity: "drop", issues: ["Severely garbled anatomy"] }) };
          }
          return {
            candidates: [{ content: { parts: [{ inlineData: { mimeType: "image/png", data: Buffer.from("bad_img").toString("base64") } }] } }],
          };
        },
      },
    } as unknown as GoogleGenAI;

    const droppedNoFallback = await materializeVisualAsset(
      fakeAiAlwaysDrop,
      {
        id: "fig-3",
        kind: "infographic",
        renderMode: "nano_banana_direct",
        title: "Broken direct diagram",
        caption: "Should be dropped by Vision QA.",
        prompt: "Test direct figure",
      },
      3,
      "consulting",
    );
    assert.equal(droppedNoFallback, null, "Persistent severity='drop' with no SVG fallback must drop cleanly");

    const droppedWithFlowFallback = await materializeVisualAsset(
      fakeAiAlwaysDrop,
      {
        id: "fig-4",
        kind: "diagram",
        renderMode: "cutout_annotated",
        title: "Fallback pipeline flow",
        caption: "Falls back to crisp SVG flow.",
        cutoutSpec: {
          subjectPrompt: "Cutaway hardware pipeline module",
          callouts: [
            { label: "Ingress", side: "left", targetX: 0.25, targetY: 0.5 },
            { label: "Compute", side: "right", targetX: 0.75, targetY: 0.5 },
          ],
        },
        chartSpec: {
          kind: "flow",
          title: "Fallback pipeline flow",
          nodes: [
            { id: "a", label: "Ingress", lane: 0 },
            { id: "b", label: "Compute", lane: 1, highlight: true },
          ],
          edges: [{ from: "a", to: "b", label: "batch" }],
        },
      },
      4,
      "consulting",
    );
    assert.ok(droppedWithFlowFallback, "Dropped cutout with valid flow chartSpec should fall back cleanly to SVG");
    assert.equal(droppedWithFlowFallback!.meta.model, "meeker-svg-diagram");
    assert.equal(droppedWithFlowFallback!.meta.kind, "diagram");
    assert.ok(droppedWithFlowFallback!.blob.data.toString("utf8").includes("meeker-flow-arrow"));

    // 9e. Crispy / Tufte slopegraph + dotPlot sanitization, validation & auditTufteChartSpec rendering
    {
      const dirtySlopeSpec = sanitizeWhitePaperChartSpec(
        {
          kind: "slopegraph",
          title: "AI Infrastructure Capex Tripled to $300B While Entry-Level Hiring Stalled",
          unit: "$B",
          slopeColumns: ["2023", "2026"],
          slopeItems: [
            { label: "AI Capex", startValue: 98, endValue: 302, highlight: true },
            { label: "Cloud Core", startValue: 74, endValue: 112 },
            { label: "", startValue: 10, endValue: 20 },
            { label: "Corrupt", startValue: Number.NaN, endValue: 40 },
          ],
        },
        "Fallback",
        "Source: Industry Filings [1]",
        "svg_slopegraph",
      );
      assert.equal(dirtySlopeSpec.kind, "slopegraph");
      assert.deepEqual(dirtySlopeSpec.slopeColumns, ["2023", "2026"]);
      assert.equal(dirtySlopeSpec.slopeItems?.length, 2, "Must strip empty-label and NaN slopeItems");
      assert.equal(dirtySlopeSpec.slopeItems?.[0].highlight, true);
      assert.equal(hasValidChartData(dirtySlopeSpec), true);
      assert.equal(
        hasValidChartData({
          kind: "slopegraph",
          title: "Too few",
          slopeItems: [{ label: "Only One", startValue: 1, endValue: 2 }],
        }),
        false,
        "Slopegraph with < 2 valid items must fail validation",
      );

      const slopeRendered = await materializeVisualAsset(
        fakeAiAlwaysDrop,
        {
          id: "fig-slope",
          kind: "chart",
          renderMode: "svg_slopegraph",
          title: "AI Infrastructure Capex Tripled to $300B While Entry-Level Hiring Stalled",
          caption: "Hyperscaler capital investment surged while junior recruiting stayed flat.",
          sourceNote: "Source: SEC 10-K Filings [1]",
          chartSpec: dirtySlopeSpec,
        },
        undefined,
        "tufte",
        "tufte_evidence",
      );
      assert.ok(slopeRendered, "Crispy slopegraph should render directly to SVG");
      assert.equal(slopeRendered!.meta.mimeType, "image/svg+xml");
      assert.ok(slopeRendered!.blob.data.toString("utf8").includes("<svg"));

      const dotRendered = await materializeVisualAsset(
        fakeAiAlwaysDrop,
        {
          id: "fig-dot",
          kind: "chart",
          renderMode: "svg_dot_plot",
          title: "Inference Cost Fell 68% Faster on Custom Accelerators",
          caption: "Median dollar cost per million tokens across deployment tiers.",
          sourceNote: "Source: Benchmark Consortium [2]",
          chartSpec: {
            kind: "dotPlot",
            title: "Inference Cost Fell 68% Faster on Custom Accelerators",
            unit: "$",
            points: [
              { label: "Custom ASIC", value: 1.4, highlight: true },
              { label: "H200 Cluster", value: 4.3 },
              { label: "Legacy GPU", value: 7.8 },
            ],
          },
        },
        undefined,
        "tufte",
        "tufte_evidence",
      );
      assert.ok(dotRendered, "Crispy dotPlot should render directly to SVG");
      assert.equal(dotRendered!.meta.mimeType, "image/svg+xml");
      assert.ok(dotRendered!.blob.data.toString("utf8").includes("<svg"));

      const tufteDonutRendered = await materializeVisualAsset(
        fakeAiAlwaysDrop,
        {
          id: "fig-donut-tufte",
          kind: "chart",
          renderMode: "svg_chart",
          title: "Inference Accounts for 68% of Production Cluster Hours",
          caption: "Workloads shifted heavily from training to inference.",
          sourceNote: "Source: Cloud Telemetry [3]",
          chartSpec: {
            kind: "donut",
            title: "Inference Accounts for 68% of Production Cluster Hours",
            unit: "%",
            points: [
              { label: "Inference", value: 68, highlight: true },
              { label: "Training", value: 32 },
            ],
          },
        },
        undefined,
        "tufte",
        "tufte_evidence",
      );
      assert.ok(tufteDonutRendered, "Crispy donut spec should render via Tufte dot-plot auto-promotion");
      const tufteDonutSvg = tufteDonutRendered!.blob.data.toString("utf8");
      assert.ok(tufteDonutSvg.includes("<svg") && tufteDonutSvg.includes("<circle "), "Tufte donut must auto-promote to Cleveland dot plot circles");
    }

    // 10. synthesizeLegacyWhitePaperVariants + getWhitePaperVariantContent + rolling variant cap
    const longMarkdown = "## 1. Executive Context\n\n" + "Verified 2026 findings across enterprise infrastructure show dramatic efficiency improvements across production deployments. ".repeat(14);
    const legacyWebReport: WhitePaperReport = {
      id: "wp_legacy_web",
      userId: "u_wpv",
      actionItemId: "act_legacy_web",
      query: "Enterprise AI efficiency",
      title: "Enterprise AI Efficiency 2026",
      subtitle: "Benchmarks and infrastructure economics",
      abstract: "Inference costs fell 58% across production clusters.",
      markdown: longMarkdown,
      sources: [{ uri: "https://example.com/bench", title: "Benchmark Study" }],
      assets: [],
      style: "consulting",
      editorialVoice: "briefer",
      engine: "vertex-adk-multi-agent",
      status: "completed",
      stageLabel: "Complete",
      progressPercent: 100,
      wordCount: 240,
      estimatedReadMinutes: 2,
      createdAt: "2026-12-10T00:00:00.000Z",
      updatedAt: "2026-12-10T00:00:00.000Z",
    };
    const synthLegacy = synthesizeLegacyWhitePaperVariants(legacyWebReport);
    assert.equal(synthLegacy.length, 1);
    assert.equal(synthLegacy[0].id, "wpv_primary");
    assert.equal(synthLegacy[0].style, "consulting");
    assert.equal(synthLegacy[0].editorialVoice, "briefer");
    assert.equal(synthLegacy[0].visualThemeId, "executive_summary");
    assert.equal(synthLegacy[0].visualThemeName, "Executive Summary");
    assert.equal(synthLegacy[0].wordCount, 240);

    // Pure BYOS stubs MUST NOT synthesize a fake styled White Paper variant before authoring
    const byosStubReport: WhitePaperReport = {
      ...legacyWebReport,
      id: "wp_src_stub",
      originKind: "user_sources",
      engine: "source-ingestion",
    };
    assert.deepEqual(synthesizeLegacyWhitePaperVariants(byosStubReport), []);

    const byosAlternateStub: WhitePaperReport = {
      ...legacyWebReport,
      id: "wp_src_stub2",
      originKind: "user_sources",
      engine: "byos-source-ingest",
    };
    assert.deepEqual(synthesizeLegacyWhitePaperVariants(byosAlternateStub), []);

    const legacyByosNoOrigin: WhitePaperReport = {
      ...legacyWebReport,
      id: "wp_src_legacy_no_origin",
      originKind: undefined,
      engine: "source-ingestion",
    };
    assert.deepEqual(synthesizeLegacyWhitePaperVariants(legacyByosNoOrigin), []);

    // Once a BYOS project has an authored variant in whitePaperVariants, return it directly
    const byosWithAuthoredVariant: WhitePaperReport = {
      ...byosStubReport,
      whitePaperVariants: [
        {
          id: "wpv_custom1",
          title: "Private Brief Edition",
          abstract: "Grounded solely in user PDFs.",
          style: "technical",
          editorialVoice: "operator",
          visualThemeId: "eclipse_dark",
          visualThemeName: "Eclipse Dark",
          lengthPreset: "brief",
          wordCount: 1400,
          estimatedReadMinutes: 7,
          markdownAssetId: "wp-md-wpv_custom1",
          createdAt: "2026-12-15T12:00:00.000Z",
        },
      ],
      whitePaperActiveVariantId: "wpv_custom1",
    };
    assert.equal(synthesizeLegacyWhitePaperVariants(byosWithAuthoredVariant).length, 1);
    assert.equal(synthesizeLegacyWhitePaperVariants(byosWithAuthoredVariant)[0].id, "wpv_custom1");

    // Verify getWhitePaperVariantContent + snapshotLegacyPrimaryVariantIfNeeded against InMemoryStore
    const { InMemoryStore } = await import("./firebase");
    const wpStore = new InMemoryStore();
    await wpStore.upsertWhitePaperReport(legacyWebReport);
    const legacyContent = await getWhitePaperVariantContent({
      store: wpStore,
      userId: "u_wpv",
      reportId: legacyWebReport.id,
      variantId: "wpv_primary",
    });
    assert.ok(legacyContent);
    assert.equal(legacyContent.variant.id, "wpv_primary");
    assert.equal(legacyContent.markdown, longMarkdown);
    assert.ok(legacyContent.html.includes("Enterprise AI Efficiency 2026"));

    const snapshotted = await snapshotLegacyPrimaryVariantIfNeeded(wpStore, "u_wpv", legacyWebReport);
    assert.equal(snapshotted.length, 1);
    assert.equal(snapshotted[0].markdownAssetId, "wp-md-wpv_primary");
    const savedPrimaryBlob = await wpStore.getWhitePaperAssetBlob("u_wpv", legacyWebReport.id, "wp-md-wpv_primary");
    assert.equal(savedPrimaryBlob?.data.toString("utf8"), longMarkdown);

    await wpStore.upsertWhitePaperReport(byosWithAuthoredVariant);
    await wpStore.saveWhitePaperAssetBlob("u_wpv", byosWithAuthoredVariant.id, {
      assetId: "wp-md-wpv_custom1",
      fileName: "wp-md-wpv_custom1.md",
      mimeType: "text/markdown; charset=utf-8",
      data: Buffer.from("## 1. Private Findings\n\nStrictly grounded in attached PDFs.", "utf8"),
    });
    const customContent = await getWhitePaperVariantContent({
      store: wpStore,
      userId: "u_wpv",
      reportId: byosWithAuthoredVariant.id,
      variantId: "wpv_custom1",
    });
    assert.ok(customContent);
    assert.equal(customContent.variant.visualThemeId, "eclipse_dark");
    assert.ok(customContent.markdown.includes("Strictly grounded in attached PDFs."));
    assert.ok(customContent.html.includes("--wp-canvas-bg: #090A0D"));
    assert.equal(
      await getWhitePaperVariantContent({
        store: wpStore,
        userId: "u_wpv",
        reportId: byosWithAuthoredVariant.id,
        variantId: "wpv_missing",
      }),
      null,
    );

    // Rolling cap of 6 variants evicts oldest
    const sixVariants: WhitePaperVariant[] = Array.from({ length: 6 }, (_, idx) => ({
      id: `wpv_${idx + 1}`,
      title: `Variant ${idx + 1}`,
      abstract: "Abstract",
      style: "editorial",
      visualThemeId: "editorial_magazine",
      visualThemeName: "Editorial Magazine",
      wordCount: 1500,
      estimatedReadMinutes: 7,
      markdownAssetId: `wp-md-wpv_${idx + 1}`,
      createdAt: `2026-12-1${idx}T00:00:00.000Z`,
    }));
    const capped = appendWhitePaperVariant(sixVariants, {
      ...sixVariants[0],
      id: "wpv_7",
      title: "Variant 7",
      markdownAssetId: "wp-md-wpv_7",
    });
    assert.equal(capped.nextVariants.length, 6);
    assert.equal(capped.nextVariants[0].id, "wpv_2");
    assert.equal(capped.nextVariants[5].id, "wpv_7");
    assert.equal(capped.droppedVariants.length, 1);
    assert.equal(capped.droppedVariants[0].id, "wpv_1");

    // 11. Deep Research Interactions client & polling self-checks (vertexai: false + v1beta + thought summaries + citations + retry)
    const prevUseVertex = process.env.GOOGLE_GENAI_USE_VERTEXAI;
    const prevApiKey = process.env.GEMINI_API_KEY;
    const prevEnableDr = process.env.ENABLE_DEEP_RESEARCH_AGENT;
    try {
      process.env.GOOGLE_GENAI_USE_VERTEXAI = "true";
      process.env.GEMINI_API_KEY = "test-dr-key";
      delete process.env.ENABLE_DEEP_RESEARCH_AGENT;
      const drClient = createDeepResearchClient() as any;
      assert.ok(drClient, "createDeepResearchClient must initialize when GEMINI_API_KEY is set");
      assert.equal(drClient.vertexai, false, "Deep Research client MUST force vertexai: false even when GOOGLE_GENAI_USE_VERTEXAI=true");
      assert.equal(drClient.httpOptions?.apiVersion, "v1beta", "Deep Research client MUST pin apiVersion='v1beta'");
    } finally {
      if (prevUseVertex === undefined) delete process.env.GOOGLE_GENAI_USE_VERTEXAI;
      else process.env.GOOGLE_GENAI_USE_VERTEXAI = prevUseVertex;
      if (prevApiKey === undefined) delete process.env.GEMINI_API_KEY;
      else process.env.GEMINI_API_KEY = prevApiKey;
      if (prevEnableDr === undefined) delete process.env.ENABLE_DEEP_RESEARCH_AGENT;
      else process.env.ENABLE_DEEP_RESEARCH_AGENT = prevEnableDr;
    }

    const drProgressLabels: string[] = [];
    const drAttemptedAgents: string[] = [];
    let drCapturedInput = "";
    let drGetCount = 0;
    const longDrReport = "## 1. Deep Synthesis\n\n" + "Verified primary findings from 2026 DOE and IEA reports [1]. ".repeat(30) +
      "\n\n[DOE Report](https://energy.gov/2026-solid-state)\n\n[1]: https://iea.org/global-ev-2026 \"IEA Global EV 2026\"\nSee also https://nature.com/articles/s41560-026-0001.";
    const fakeDrClient = {
      interactions: {
        async create(req: any) {
          assert.equal(req.background, true);
          assert.equal(req.agent_config?.type, "deep-research");
          drAttemptedAgents.push(req.agent);
          drCapturedInput = String(req.input || "");
          if (drAttemptedAgents.length === 1 && req.agent === "deep-research-max-preview-04-2026") {
            throw new Error("Simulated Max tier unavailable — should fall back to deep-research-preview-04-2026");
          }
          return { id: "int_dr_test_1" };
        },
        async get(id: string) {
          assert.equal(id, "int_dr_test_1");
          drGetCount++;
          if (drGetCount === 1) {
            return {
              id,
              status: "in_progress",
              steps: [{ type: "thought", content: [{ type: "thought", summary: "Evaluating 2026 sulfide electrolyte manufacturing yields" }] }],
            };
          }
          if (drGetCount === 2) {
            throw new Error("503 transient poll error");
          }
          return {
            id,
            status: "completed",
            output_text: longDrReport,
            steps: [
              {
                type: "model_output",
                content: [
                  {
                    type: "text",
                    text: longDrReport,
                    annotations: [{ url: "https://arxiv.org/abs/2604.01234", title: "Solid-State Yield Benchmarks 2026" }],
                  },
                ],
              },
            ],
          };
        },
        async cancel() {},
      },
    };
    assert.equal(DEEP_RESEARCH_AGENT, process.env.GEMINI_DEEP_RESEARCH_AGENT || "deep-research-max-preview-04-2026");
    const drResult = await tryGeminiDeepResearch(
      "Solid-state battery manufacturing bottlenecks",
      30_000,
      async () => false,
      {
        instructions: "Compare sulfide vs oxide cell yield curves for 2026 gigafactories",
        clientOverride: fakeDrClient,
        pollIntervalMs: 50,
        onProgress: label => { drProgressLabels.push(label); },
      },
    );
    assert.ok(drResult, "tryGeminiDeepResearch should survive agent fallback + transient poll error and complete");
    assert.equal(drAttemptedAgents[0], DEEP_RESEARCH_AGENT);
    assert.equal(drResult!.engine, "deep-research-preview-04-2026");
    assert.ok(drCapturedInput.includes("Compare sulfide vs oxide cell yield curves"), "Should forward custom user instructions to Deep Research");
    assert.equal(extractUserResearchInstructions({ notes: "Full illustrated White Paper" }), undefined);
    assert.equal(extractUserResearchInstructions({ notes: "Focus on enterprise TCO" }), "Focus on enterprise TCO");
    assert.ok(drResult!.markdown.includes("Verified primary findings"));
    assert.ok(drProgressLabels.some(l => l.includes("sulfide electrolyte")), "Should emit live thinking summary progress");
    const drUris = drResult!.sources.map(s => s.uri);
    assert.ok(drUris.includes("https://arxiv.org/abs/2604.01234"), "Should extract structured step annotations");
    assert.ok(drUris.includes("https://energy.gov/2026-solid-state"), "Should extract markdown links");
    assert.ok(drUris.includes("https://iea.org/global-ev-2026"), "Should extract reference-style footnote URLs");
    assert.ok(drUris.includes("https://nature.com/articles/s41560-026-0001"), "Should extract bare URLs");

    // SEC-8: Strict Vertex grounding redirect allowlist blocks SSRF bypass shapes while resolving genuine redirects.
    {
      const ssrfCandidates = [
        "http://169.254.169.254/latest/meta-data/?r=vertexaisearch.cloud.google.com/grounding-api-redirect/abc",
        "http://127.0.0.1:8080/internal#vertexaisearch.cloud.google.com/grounding-api-redirect/abc",
        "https://evil.example/vertexaisearch.cloud.google.com/grounding-api-redirect/abc",
        "http://vertexaisearch.cloud.google.com/grounding-api-redirect/abc",
        "https://user@vertexaisearch.cloud.google.com/grounding-api-redirect/abc",
        "https://vertexaisearch.cloud.google.com:8443/grounding-api-redirect/abc",
        "https://vertexaisearch.cloud.google.com/grounding-api-redirect-evil/abc",
      ];
      for (const bad of ssrfCandidates) {
        assert.equal(isTrustedVertexGroundingRedirectUrl(bad), false, `SSRF URL must be rejected: ${bad}`);
      }
      const genuineRedirect = "https://vertexaisearch.cloud.google.com/grounding-api-redirect/AUZIYQ12345";
      assert.equal(isTrustedVertexGroundingRedirectUrl(genuineRedirect), true);

      const originalFetch = globalThis.fetch;
      const fetched: Array<{ url: string; method: string }> = [];
      try {
        globalThis.fetch = (async (input: Parameters<typeof fetch>[0], init?: Parameters<typeof fetch>[1]) => {
          const url = typeof input === "string" ? input : input instanceof URL ? input.toString() : input.url;
          const method = (init?.method || "GET").toUpperCase();
          fetched.push({ url, method });
          if (method === "HEAD") {
            return new Response(null, { status: 405 });
          }
          return new Response(null, {
            status: 302,
            headers: { location: "https://developer.apple.com/documentation/vision?utm_source=test" },
          });
        }) as typeof fetch;

        const out = await resolveGroundingSources(
          [
            ...ssrfCandidates.map((uri, i) => ({ uri, title: `Bad ${i}` })),
            { uri: genuineRedirect, title: "Apple Vision" },
          ],
          20,
          3_000,
        );
        assert.equal(fetched.length, 2, "Only the genuine Vertex redirect should trigger HEAD + 405 GET fallback");
        assert.deepEqual(
          fetched,
          [
            { url: genuineRedirect, method: "HEAD" },
            { url: genuineRedirect, method: "GET" },
          ],
        );
        assert.ok(
          out.some(s => s.uri === "https://developer.apple.com/documentation/vision"),
          "Genuine Vertex redirect should resolve and clean Location URL",
        );
      } finally {
        globalThis.fetch = originalFetch;
      }
    }

    // REL-5: buildWhitePaperZipBundle bounds concurrency & total asset bytes, isolates per-blob errors,
    // and records omittedAssetIds in sources.json only when assets are skipped.
    {
      const parseZipEntries = (buf: Buffer): Map<string, Buffer> => {
        const out = new Map<string, Buffer>();
        let pos = 0;
        while (pos + 30 <= buf.length && buf.readUInt32LE(pos) === 0x04034b50) {
          const method = buf.readUInt16LE(pos + 8);
          const compSize = buf.readUInt32LE(pos + 18);
          const nameLen = buf.readUInt16LE(pos + 26);
          const extraLen = buf.readUInt16LE(pos + 28);
          const name = buf.subarray(pos + 30, pos + 30 + nameLen).toString("utf8");
          const dataStart = pos + 30 + nameLen + extraLen;
          const payload = buf.subarray(dataStart, dataStart + compSize);
          out.set(name, method === 8 ? zlib.inflateRawSync(payload) : Buffer.from(payload));
          pos = dataStart + compSize;
        }
        return out;
      };

      const nowIso = new Date().toISOString();
      const zipReport: WhitePaperReport = {
        id: "wp_zip_rel5",
        userId: "u_zip",
        actionItemId: "act_zip",
        query: "ZIP Hydration Bounds",
        title: "ZIP Hydration Bounds",
        abstract: "Abstract",
        markdown: "# ZIP Hydration Bounds\n\nBody text.",
        sources: [],
        assets: [
          { id: "a1", kind: "chart", title: "Fig 1", caption: "Small 1", fileName: "fig1.svg", mimeType: "image/svg+xml", createdAt: nowIso },
          { id: "a2", kind: "diagram", title: "Fig 2", caption: "Transient Fail", fileName: "fig2.png", mimeType: "image/png", createdAt: nowIso },
          { id: "a3", kind: "photo", title: "Fig 3", caption: "Oversized", fileName: "fig3.png", mimeType: "image/png", createdAt: nowIso },
          { id: "a4", kind: "cover", title: "Fig 4", caption: "Small Trailing", fileName: "fig4.png", mimeType: "image/png", createdAt: nowIso },
        ],
        style: "editorial",
        engine: "test",
        status: "completed",
        stageLabel: "Completed",
        progressPercent: 100,
        wordCount: 10,
        estimatedReadMinutes: 1,
        createdAt: nowIso,
        updatedAt: nowIso,
      };

      let inFlight = 0;
      let maxInFlight = 0;
      const fakeZipStore = {
        getWhitePaperReport: async (_uid: string, rid: string) => (rid === zipReport.id ? zipReport : null),
        getWhitePaperAssetBlob: async (_uid: string, _rid: string, assetId: string): Promise<WhitePaperAssetBlob | null> => {
          inFlight++;
          maxInFlight = Math.max(maxInFlight, inFlight);
          await new Promise(r => setTimeout(r, 10));
          inFlight--;
          if (assetId === "a2") throw new Error("Simulated transient GCS read failure");
          if (assetId === "a1") return { assetId: "a1", fileName: "fig1.svg", mimeType: "image/svg+xml", data: Buffer.alloc(400, 0x61) };
          if (assetId === "a3") return { assetId: "a3", fileName: "fig3.png", mimeType: "image/png", data: Buffer.alloc(900, 0x63) };
          if (assetId === "a4") return { assetId: "a4", fileName: "fig4.png", mimeType: "image/png", data: Buffer.alloc(300, 0x64) };
          return null;
        },
      } as unknown as DataStore;

      const boundedBundle = await buildWhitePaperZipBundle({
        store: fakeZipStore,
        userId: "u_zip",
        reportId: zipReport.id,
        assetConcurrency: 2,
        maxAssetBytes: 1000,
      });
      assert.ok(maxInFlight <= 2, `ZIP asset hydration concurrency must be <= 2, got ${maxInFlight}`);
      const boundedEntries = parseZipEntries(boundedBundle.buffer);
      assert.ok(boundedEntries.has("zip-hydration-bounds/assets/fig1.svg"), "within-budget asset a1 must be included");
      assert.ok(boundedEntries.has("zip-hydration-bounds/assets/fig4.png"), "within-budget trailing asset a4 must be included");
      assert.equal(boundedEntries.has("zip-hydration-bounds/assets/fig2.png"), false, "failed asset a2 must be isolated and skipped");
      assert.equal(boundedEntries.has("zip-hydration-bounds/assets/fig3.png"), false, "oversized asset a3 must be skipped");
      const sourcesJson = JSON.parse(boundedEntries.get("zip-hydration-bounds/sources.json")!.toString("utf8"));
      assert.deepEqual(sourcesJson.omittedAssetIds, ["a2", "a3"], "sources.json must report omittedAssetIds when assets are skipped");

      // Normal report where all assets fit must NOT inject omittedAssetIds
      const smallReport: WhitePaperReport = { ...zipReport, id: "wp_zip_small", assets: [zipReport.assets[0]] };
      const smallStore = {
        getWhitePaperReport: async () => smallReport,
        getWhitePaperAssetBlob: async () => ({ assetId: "a1", fileName: "fig1.svg", mimeType: "image/svg+xml", data: Buffer.from("<svg/>") }),
      } as unknown as DataStore;
      const fullBundle = await buildWhitePaperZipBundle({ store: smallStore, userId: "u_zip", reportId: smallReport.id });
      const fullManifest = JSON.parse(parseZipEntries(fullBundle.buffer).get("zip-hydration-bounds/sources.json")!.toString("utf8"));
      assert.equal("omittedAssetIds" in fullManifest, false, "sources.json must omit omittedAssetIds when all assets hydrated cleanly");
      // SEC-3: generateImageWithGoogleModel & ZIP bundle must sanitize SVG outputs (inlineData + text)
      const hostileModelSvg = `<svg onload="alert(1)"><script>alert(2)</script><desc><title/></desc><use xlink:href="#g1"/><rect width="10" height="10"/></svg>`;
      const mockTextSvgAi = {
        models: {
          generateContent: async () => ({
            candidates: [{ content: { parts: [{ text: hostileModelSvg }] } }],
          }),
        },
      } as any;
      const textSvgGen = await generateImageWithGoogleModel(mockTextSvgAi, "chart", "gemini-3.1-flash-image-preview", "16:9", "1K", { task: ImageTask.SVG_LAYERING });
      assert.equal(textSvgGen.mimeType, "image/svg+xml");
      const textSvgOut = textSvgGen.data.toString("utf8");
      assert.ok(!/<script/i.test(textSvgOut) && !/onload=/i.test(textSvgOut) && textSvgOut.includes(`xmlns:xlink="http://www.w3.org/1999/xlink"`), "generateImageWithGoogleModel text SVG must be sanitized");

      const mockInlineSvgAi = {
        models: {
          generateContent: async () => ({
            candidates: [{
              content: {
                parts: [{
                  inlineData: {
                    mimeType: "image/svg+xml; charset=utf-8",
                    data: Buffer.from(hostileModelSvg, "utf8").toString("base64"),
                  },
                }],
              },
            }],
          }),
        },
      } as any;
      const inlineSvgGen = await generateImageWithGoogleModel(mockInlineSvgAi, "chart", "gemini-3.1-flash-image-preview", "16:9", "1K");
      assert.equal(inlineSvgGen.mimeType, "image/svg+xml");
      assert.ok(!/<script/i.test(inlineSvgGen.data.toString("utf8")) && !/onload=/i.test(inlineSvgGen.data.toString("utf8")), "generateImageWithGoogleModel inlineData SVG must be sanitized");

      const xssSvgStore = {
        getWhitePaperReport: async () => smallReport,
        getWhitePaperAssetBlob: async () => ({
          assetId: "a1",
          fileName: "fig1.svg",
          mimeType: "image/svg+xml; charset=utf-8",
          data: Buffer.from(hostileModelSvg, "utf8"),
        }),
      } as unknown as DataStore;
      const xssZip = await buildWhitePaperZipBundle({ store: xssSvgStore, userId: "u_zip", reportId: smallReport.id });
      const xssEntries = parseZipEntries(xssZip.buffer);
      const zipSvg = xssEntries.get("zip-hydration-bounds/assets/fig1.svg")!.toString("utf8");
      const zipHtml = xssEntries.get("zip-hydration-bounds/zip-hydration-bounds.html")!.toString("utf8");
      assert.ok(!/<script/i.test(zipSvg) && !/onload=/i.test(zipSvg) && !/<title\/>/i.test(zipSvg) && zipSvg.includes(`<rect width="10" height="10"/>`), "ZIP assets/*.svg must be sanitized and keep safe geometry");
      assert.ok(!/<script/i.test(zipHtml) && !/onload=/i.test(zipHtml), "ZIP standalone HTML must strip script and event handlers");
    }

    console.log("whitepaper self-check ✓");
  })().catch(err => {
    console.error("[whitepaper] self-check FAILED:", err);
    process.exit(1);
  });
}
