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
import { Background, GoogleGenAI, ThinkingLevel, type ImageConfig } from "@google/genai";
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
import { cleanJsonString, safeSeg, usesOnlyProjectSources } from "../utils/server-utils";
import { renderPublicationChartSVG, type PublicationChartSpec } from "./chart-svg";
import { buildWhitePaperExportMarkdown, normalizeReportStyle, renderWhitePaperStandaloneHTML } from "./report-html";
import { getVisualThemeById, normalizeVisualThemeId, resolveVisualTheme } from "./visual-themes";
import { buildZipArchive } from "./zip-builder";
import { createEvent, createEventActions, emitAdkEvent } from "./adk-events";
import { emitDecisionTelemetry, gradeResearchSourcesWithDecisions, isDecisionsApiEnabled } from "./decisions";
import { notifyUserJobCompletePush } from "./push-notifications";
import { emitUserSyncEvent } from "./sync-events";
import { synthesizeSpeechWav } from "./tts";
import { registerStudioJob, STUDIO_RENDER_SEMAPHORE, withRetry } from "../utils/resilience";

export const WHITEPAPER_FAST_MODEL = process.env.GEMINI_MODEL || "gemini-4-hydrogen";
export const WHITEPAPER_AUTHOR_MODEL = process.env.GEMINI_WHITEPAPER_AUTHOR_MODEL || "gemini-4-neon";
export const WHITEPAPER_CARBON_MODEL = process.env.GEMINI_DEEP_REASONING_MODEL || "gemini-4-carbon";
export const WHITEPAPER_IMAGE_MODEL = process.env.GEMINI_IMAGE_MODEL || "gemini-nano-banana-3";
export const WHITEPAPER_DIAGRAM_MODEL = process.env.GEMINI_DIAGRAM_MODEL || "gemini-nano-banana-3";
export const WHITEPAPER_IMAGE_FALLBACK_MODEL = process.env.GEMINI_IMAGE_FALLBACK_MODEL || "gemini-nano-banana-2.1";
export const DEEP_RESEARCH_AGENT = process.env.GEMINI_DEEP_RESEARCH_AGENT || "deep-research-preview-04-2026";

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

function createDeepResearchClient(): GoogleGenAI | null {
  if (process.env.ENABLE_DEEP_RESEARCH_AGENT === "false") return null;
  if (process.env.GEMINI_API_KEY) {
    return new GoogleGenAI({ apiKey: process.env.GEMINI_API_KEY, httpOptions: { timeout: 30_000 } });
  }
  return createGenAIClient();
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

async function resolveSingleRedirectUrl(uri: string, perRequestTimeoutMs = 2_500): Promise<string> {
  if (!/vertexaisearch\.cloud\.google\.com\/grounding-api-redirect/i.test(uri)) {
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
  switch (style) {
    case "consulting":
      return "McKinsey/BCG strategy consulting aesthetic: deep navy (#0F2942), crisp ice blue (#0284C7), cool slate, pure white canvas, razor-sharp geometric clarity, zero clutter.";
    case "academic":
      return "Nature/IEEE scientific journal aesthetic: understated deep slate blue (#1E3A5F) and burgundy accents on crisp white paper, scholarly precision, clean vector-like composition.";
    case "technical":
      return "Modern systems engineering whitepaper aesthetic: slate dark headers, cobalt blue (#1D4ED8) and cyan accents, clean architectural lines, high-precision blueprint clarity.";
    case "minimalist":
      return "Swiss modernist gallery aesthetic: monochrome charcoal and pure white with one subtle warm accent, generous negative space, geometric balance.";
    case "editorial":
    default:
      return "High-end editorial magazine aesthetic (The Economist / Financial Times Weekend): warm charcoal, burnished amber gold (#B45309), muted teal and cream paper accents, refined studio lighting.";
  }
}

function dedupeSources(lists: GroundingSource[][]): GroundingSource[] {
  const seen = new Set<string>();
  const out: GroundingSource[] = [];
  for (const list of lists) {
    for (const s of list) {
      if (!s?.uri || seen.has(s.uri)) continue;
      seen.add(s.uri);
      out.push({ uri: s.uri, title: (s.title || s.uri).trim().slice(0, 220) });
      if (out.length >= 36) return out;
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

function extractUrlsFromText(text: string): GroundingSource[] {
  const out: GroundingSource[] = [];
  const seen = new Set<string>();
  const mdLinkRegex = /\[([^\]]{2,140})\]\((https?:\/\/[^)\s]+)\)/g;
  let m: RegExpExecArray | null;
  while ((m = mdLinkRegex.exec(text)) !== null) {
    const uri = m[2];
    if (!seen.has(uri)) {
      seen.add(uri);
      out.push({ uri, title: m[1].trim() });
    }
  }
  return out;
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

interface VisualBrief {
  id: string;
  kind: WhitePaperAssetKind;
  title: string;
  caption: string;
  sourceNote?: string;
  prompt?: string;
  chartSpec?: PublicationChartSpec;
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

// ---- Stage 1: Opportunistic Gemini Deep Research via Interactions API ------

async function tryGeminiDeepResearch(
  query: string,
  budgetMs: number,
  isAborted: () => Promise<boolean>,
): Promise<{ markdown: string; sources: GroundingSource[]; engine: string } | null> {
  const client = createDeepResearchClient();
  if (!client || !(client as any).interactions?.create) return null;

  try {
    const dateCtx = getCurrentDateContext();
    const created: any = await (client as any).interactions.create({
      agent: DEEP_RESEARCH_AGENT,
      input: [
        `CURRENT DATE: ${dateCtx.fullDate}.`,
        `Produce a dense, authoritative research synthesis on: "${query}".`,
        `Focus strictly on current ${dateCtx.currentYear} developments, latest production models/releases/pricing/benchmarks as of ${dateCtx.monthYear}, and clearly distinguish legacy ${dateCtx.legacyYear}–early ${dateCtx.priorYear} systems as historical baselines rather than current state of the art.`,
        "Prioritize primary official documentation, vendor release notes, peer-reviewed papers, and authoritative industry reports over generic blog posts.",
        "Include concrete up-to-date statistics, exact dates, quantitative benchmarks, named primary sources, counterarguments/risks, and actionable recommendations.",
        "Format in clean GitHub-Flavored Markdown with numbered ## sections and inline source links.",
      ].join("\n"),
      background: true,
      agent_config: { type: "deep-research", thinking_summaries: "auto" },
    });

    if (!created?.id) return null;
    const deadline = Date.now() + budgetMs;
    let poll = 0;

    while (Date.now() < deadline) {
      await new Promise(r => setTimeout(r, poll === 0 ? 3_500 : 4_500));
      poll++;
      if (await isAborted()) {
        await (client as any).interactions.cancel?.(created.id).catch(() => {});
        return null;
      }

      const state: any = await (client as any).interactions.get(created.id);
      const status = String(state?.status || "").toLowerCase();
      if (status === "completed") {
        const text = typeof state.output_text === "string" && state.output_text.trim()
          ? state.output_text.trim()
          : (state.steps || [])
              .flatMap((s: any) => Array.isArray(s?.content) ? s.content : [])
              .filter((c: any) => c?.type === "text" && typeof c.text === "string")
              .map((c: any) => c.text)
              .join("\n\n")
              .trim();
        if (text.length < 400) return null;
        const sources = extractUrlsFromText(text);
        return { markdown: text, sources, engine: DEEP_RESEARCH_AGENT };
      }

      if (status === "failed" || status === "cancelled" || status === "canceled") {
        const errCode = state?.errors?.[0]?.code || state?.errors?.[0]?.message || status;
        console.log(`[whitepaper] Deep Research agent unavailable (${errCode}); using Vertex multi-agent dossiers.`);
        return null;
      }
    }

    console.log(`[whitepaper] Deep Research exceeded ${Math.round(budgetMs / 1000)}s parallel budget; continuing with grounded dossiers.`);
    await (client as any).interactions.cancel?.(created.id).catch(() => {});
    return null;
  } catch (err: any) {
    console.log(`[whitepaper] Deep Research skipped (${String(err?.message || err).slice(0, 120)}); using Vertex multi-agent dossiers.`);
    return null;
  }
}

// ---- Stage 2: Vertex AI Multi-Agent Research & Authoring Engine ------------

async function planResearch(ai: GoogleGenAI, query: string): Promise<ResearchPlan> {
  const dateCtx = getCurrentDateContext();
  const prompt = `You are a Chief Research Architect designing an authoritative, publication-grade white paper on:
"${query}"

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
        `Use live Google Search thoroughly to capture the LATEST ${dateCtx.currentYear} state of the art. Produce a dense, evidence-rich research memo (350-500 words) packed with:`,
        `- Concrete numbers, percentages, dollar figures, benchmarks, and EXACT publication/release dates or years`,
        `- Primary official documentation, vendor announcements, peer-reviewed papers, or named enterprise case studies (avoid low-authority SEO listicles or outdated ${dateCtx.legacyYear} blog posts)`,
        `- Explicit identification of current ${dateCtx.currentYear} production models/versions vs. deprecated ${dateCtx.legacyYear}/early-${dateCtx.priorYear} predecessors`,
        "- Direct factual comparisons, methodological caveats, and counter-evidence where credible sources disagree",
        "No fluff or filler. Stick strictly to verified facts found via Google Search.",
      ].join("\n"),
      config: {
        tools: [{ googleSearch: {} }],
        thinkingConfig: { thinkingLevel: ThinkingLevel.LOW },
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
): Promise<AuthoredDraft> {
  const dateCtx = getCurrentDateContext();
  const voice = EDITORIAL_VOICES[normalizeEditorialVoice(editorialVoice)];
  const sourceCatalog = sources
    .map((s, idx) => `[${idx + 1}] ${s.title} — ${s.uri}`)
    .join("\n");

  const researchBody = [
    deepResearchSeed ? `GEMINI DEEP RESEARCH SYNTHESIS:\n${deepResearchSeed.slice(0, 14_000)}` : "",
    dossiers
      .filter(d => d.findings)
      .map((d, i) => `### Research Track ${i + 1}: ${d.angle}\n${d.findings}`)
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

  const prompt = `You are a Principal Research Fellow and Executive Editor writing a flagship, publication-grade white paper.

TODAY'S DATE: ${dateCtx.fullDate} (${dateCtx.monthYear}).
TOPIC: "${query}"
SUGGESTED TITLE: ${plan.title}
SUGGESTED SUBTITLE: ${plan.subtitle}
CENTRAL THESIS: ${plan.thesis || "Synthesize verified current-year evidence into an actionable publication."}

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

WRITE A COMPLETE, SERIOUS, PUBLICATION-GRADE WHITE PAPER (2,400–3,800 words).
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
   Reference each figure accurately in surrounding prose (e.g., "As illustrated in Figure 1, ...") and ensure every entry in "figureSlots" matches what the prose says that figure depicts!
6. End with a concrete, numbered Strategic Roadmap / Actionable Playbook section (avoid mixing nested unordered bullets inside top-level numbered steps; use crisp bold lead-ins per numbered item). Do NOT include a References section in markdown (it is appended automatically from the verified catalog).`;

  const tryAuthor = async (model: string) => {
    const res = await ai.models.generateContent({
      model,
      contents: prompt,
      config: {
        responseMimeType: "application/json",
        thinkingConfig: { thinkingLevel: ThinkingLevel.MEDIUM },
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
            thinkingConfig: {
              thinkingLevel: model === WHITEPAPER_FAST_MODEL ? ThinkingLevel.LOW : ThinkingLevel.MEDIUM,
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
  const slotContractText = draft.figureSlots
    .map((slot, idx) => [
      `- ${slot.id} (Figure ${idx + 1}):`,
      `  Section: ${slot.sectionHeading}`,
      `  Recommended Kind: ${slot.recommendedKind}`,
      `  Required Topic (MUST MATCH PROSE 1-to-1): ${slot.expectedTopic}`,
      slot.surroundingContext ? `  Exact Surrounding Prose: "${slot.surroundingContext}"` : "",
    ].filter(Boolean).join("\n"))
    .join("\n\n");

  const prompt = `You are a Publication Visual Art Director designing 5 cohesive, executive-grade visual assets for a white paper.

TITLE: ${draft.title}
SUBTITLE: ${draft.subtitle}
VISUAL STYLE SYSTEM: ${artDir}

MANDATORY FIGURE SLOT CONTRACT (CRITICAL — DO NOT SWAP OR DEVIATE FROM EACH FIGURE'S EXACT TOPIC):
${slotContractText}

WHITE PAPER EXCERPT (contains {{FIGURE:fig-1}} through {{FIGURE:fig-4}}):
${draft.markdown.slice(0, 14_000)}

Design EXACTLY 5 visual assets as valid JSON:
{
  "assets": [
    {
      "id": "cover",
      "kind": "cover",
      "title": "Cover hero artwork title",
      "caption": "Editorial cover illustration",
      "prompt": "Detailed studio art-direction prompt for a 16:9 widescreen hero cover visual matching the style system. CRITICAL: NO text, NO words, NO letters, NO logos inside the cover image — pure high-end editorial visual composition."
    },
    {
      "id": "fig-1",
      "kind": "chart | diagram | infographic | photo",
      "title": "Title directly fulfilling fig-1 slot contract",
      "caption": "1-2 sentence publication caption interpreting what Figure 1 shows. DO NOT start with 'Figure 1:' and DO NOT include '(Source: ...)' inside caption.",
      "sourceNote": "Source: Named sources from the white paper [1][2]",
      "chartSpec": {
        "kind": "bar | horizontalBar | line | donut",
        "title": "Chart headline",
        "subtitle": "Short axis/scope subtitle",
        "unit": "% | $ | Wh/kg | ms | etc",
        "points": [ { "label": "Concise Distinct Label (<=24 chars)", "value": 42, "highlight": true } ],
        "categories": ["2024", "2025", "2026"],
        "series": [ { "name": "Series A", "values": [10, 20, 35] } ]
      }
    },
    {
      "id": "fig-2",
      "kind": "diagram | chart | infographic | photo",
      "title": "Title directly fulfilling fig-2 slot contract",
      "caption": "Pure prose caption (NO leading 'Figure 2:' and NO trailing '(Source: ...)')",
      "sourceNote": "Source: Meeker Research Synthesis",
      "prompt": "Ultra-clean, flat editorial vector architecture/process diagram on pure white background matching the style system. Clear geometric boxes, crisp directional arrows, minimal legible short labels (max 2-3 words per box), generous whitespace, publication quality. Use ONLY the current models/technologies named in the white paper."
    },
    {
      "id": "fig-3",
      "kind": "chart | infographic | diagram | photo",
      "title": "Title directly fulfilling fig-3 slot contract",
      "caption": "Pure prose caption (NO leading 'Figure 3:' and NO trailing '(Source: ...)')",
      "sourceNote": "Source: ...",
      "chartSpec": { "...ONLY include if kind is chart and backed by >=3 real numbers matching fig-3's exact prose topic..." },
      "prompt": "...ONLY include if kind is infographic/diagram/photo — directly depicting fig-3's exact prose topic..."
    },
    {
      "id": "fig-4",
      "kind": "infographic | photo | diagram | chart",
      "title": "Title directly fulfilling fig-4 slot contract",
      "caption": "Pure prose caption (NO leading 'Figure 4:' and NO trailing '(Source: ...)')",
      "sourceNote": "Source: Meeker Visual Studio",
      "prompt": "Detailed editorial photography, architecture diagram, or executive visual framework prompt directly matching fig-4's exact prose topic, 16:9 widescreen, high contrast, studio quality."
    }
  ]
}

STRICT ALIGNMENT & QUALITY RULES:
1. NEVER mismatch a figure with its surrounding prose! Every single asset fig-1..fig-4 MUST depict the exact topic stated in its slot contract and Exact Surrounding Prose above.
2. For any "chart" asset, EVERY number in chartSpec MUST come directly from verified figures in the white paper text above (use "points" for bar/horizontalBar/donut; use "categories"+"series" for line). Keep each bar/category label concise and uniquely distinguishing (never duplicate prefixes that get hard to tell apart). If a slot's exact prose topic does not have >= 3 real numbers for a chart, make it an "infographic" or "diagram" matching that exact topic instead of substituting an unrelated chart!
3. Never repeat the same chart kind twice if you have two charts (e.g., pair a horizontalBar with a line or donut).
4. NEVER prefix captions with "Figure N:" and NEVER append "(Source: ...)" inside "caption" (put attribution exclusively in "sourceNote").`;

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
  const out: VisualBrief[] = [];
  for (const item of rawList.slice(0, 5)) {
    const id = safeSeg(item?.id, `fig-${out.length}`);
    const kind: WhitePaperAssetKind = validKinds.has(item?.kind) ? item.kind : (id === "cover" ? "cover" : "infographic");
    const sourceNote = item?.sourceNote ? String(item.sourceNote).slice(0, 160) : undefined;
    const rawCaption = String(item?.caption || item?.title || "").slice(0, 320);
    const cleanedCaption = cleanFigureCaption(rawCaption, sourceNote) || String(item?.title || "").slice(0, 140);
    out.push({
      id,
      kind,
      title: String(item?.title || draft.title).slice(0, 140),
      caption: cleanedCaption,
      sourceNote,
      prompt: item?.prompt ? String(item.prompt).slice(0, 1600) : undefined,
      chartSpec: item?.chartSpec && typeof item.chartSpec === "object" ? item.chartSpec : undefined,
    });
  }

  // Ensure at least a cover exists even if JSON was partial
  if (!out.some(a => a.id === "cover")) {
    out.unshift({
      id: "cover",
      kind: "cover",
      title: draft.title,
      caption: "Editorial cover artwork",
      prompt: `Minimalist editorial cover illustration representing ${draft.title}. ${artDir} No text, no words, no watermarks.`,
    });
  }
  return out;
}

function hasValidChartData(spec?: PublicationChartSpec): boolean {
  if (!spec) return false;
  if (spec.kind === "line") {
    return Array.isArray(spec.categories) && spec.categories.length >= 2
      && Array.isArray(spec.series) && spec.series.length >= 1
      && spec.series.some(s => Array.isArray(s.values) && s.values.filter(Number.isFinite).length >= 2);
  }
  return Array.isArray(spec.points) && spec.points.filter(p => Number.isFinite(Number(p?.value))).length >= 2;
}

export interface GoogleImageGenOptions {
  background?: "AUTO" | "TRANSPARENT" | "OPAQUE";
  outputMimeType?: "image/png" | "image/jpeg";
  referenceImages?: Array<{ data: Buffer; mimeType: string }>;
}

function isUnsupportedImageConfigError(err: unknown): boolean {
  const msg = String((err as any)?.message || err || "");
  const status = Number((err as any)?.status || (err as any)?.code || 0);
  const looksLike400 =
    status === 400
    || /\b400\b|INVALID_ARGUMENT|BAD_REQUEST|not supported|unsupported|unknown name|cannot find field/i.test(msg);
  if (!looksLike400) return false;
  return /background|output_?mime_?type|image_?config|transparency/i.test(msg);
}

export async function generateImageWithGoogleModel(
  ai: GoogleGenAI,
  prompt: string,
  preferredModel: string,
  aspectRatio: "16:9" | "4:3" | "3:4" | "1:1" = "16:9",
  imageSize: "1K" | "2K" | "4K" = "2K",
  options?: GoogleImageGenOptions,
): Promise<{ data: Buffer; mimeType: string; model: string }> {
  const wantsBackground = Boolean(options?.background);
  const baseCandidates = wantsBackground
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

  let lastErr: any;
  for (const model of candidates) {
    const isNanoBanana3 = /nano-banana-3/i.test(model);
    for (const size of sizesToTry) {
      const buildImageConfig = (includeBg: boolean, includeMime: boolean): ImageConfig => {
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
        return cfg;
      };

      // Keep background + outputMimeType intact on gemini-nano-banana-3; strip them on non-nano-banana-3
      // fallback models when options.background is set so fallbacks never 400 on unsupported fields.
      const allowBgOnModel = !wantsBackground || isNanoBanana3;
      const allowMimeOnModel = isNanoBanana3 || !wantsBackground;
      const attempts: Array<{ label: string; imageConfig: ImageConfig }> = [
        { label: "primary", imageConfig: buildImageConfig(allowBgOnModel, allowMimeOnModel) },
      ];

      for (let attemptIdx = 0; attemptIdx < attempts.length; attemptIdx++) {
        const attempt = attempts[attemptIdx];
        try {
          const res = await ai.models.generateContent({
            model,
            contents,
            config: {
              responseModalities: ["IMAGE"],
              imageConfig: attempt.imageConfig,
            },
          });
          const parts = res.candidates?.[0]?.content?.parts || [];
          const img = parts.find((p: any) => p.inlineData?.data && p.inlineData?.mimeType?.startsWith("image/"));
          if (img?.inlineData?.data) {
            return {
              data: Buffer.from(img.inlineData.data, "base64"),
              mimeType: img.inlineData.mimeType || "image/png",
              model,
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
            if (
              isNanoBanana3
              && /output_?mime_?type/i.test(msg)
              && attempt.imageConfig.outputMimeType
              && attempt.imageConfig.background
            ) {
              // Retry nano-banana-3 preserving native background while omitting outputMimeType
              attempts.push({ label: "without-outputMimeType", imageConfig: buildImageConfig(true, false) });
            } else if (attempt.imageConfig.background || attempt.imageConfig.outputMimeType) {
              // Explicit 400 on background/imageConfig -> retry without them
              attempts.push({ label: "stripped-imageConfig", imageConfig: buildImageConfig(false, false) });
            }
          }
        }
      }
    }
  }
  throw lastErr || new Error("Image generation failed");
}

async function materializeVisualAsset(
  ai: GoogleGenAI,
  brief: VisualBrief,
  figureNumber: number | undefined,
  style: ReportStyle,
): Promise<{ meta: WhitePaperAsset; blob: WhitePaperAssetBlob } | null> {
  const now = new Date().toISOString();
  const slug = slugifyTitle(brief.title).slice(0, 32);

  // 1. Deterministic Vector SVG for exact quantitative charts
  if (brief.kind === "chart" && hasValidChartData(brief.chartSpec)) {
    const cleanSpec: PublicationChartSpec = {
      ...brief.chartSpec!,
      title: brief.chartSpec!.title || brief.title,
      sourceNote: brief.chartSpec!.sourceNote || brief.sourceNote,
      points: brief.chartSpec!.points?.map(p => ({
        label: String(p.label ?? ""),
        value: Number(p.value),
        highlight: Boolean(p.highlight),
      })),
      series: brief.chartSpec!.series?.map(s => ({
        name: String(s.name ?? "Series"),
        values: (s.values || []).map(Number),
      })),
    };
    const svg = renderPublicationChartSVG(cleanSpec, style);
    const data = Buffer.from(svg, "utf8");
    const fileName = `${brief.id}-${slug}.svg`;
    return {
      meta: {
        id: brief.id,
        kind: "chart",
        figureNumber,
        title: brief.title,
        caption: brief.caption,
        sourceNote: brief.sourceNote,
        fileName,
        mimeType: "image/svg+xml",
        width: 920,
        height: 500,
        model: "meeker-svg-chart",
        byteSize: data.length,
        createdAt: now,
      },
      blob: { assetId: brief.id, fileName, mimeType: "image/svg+xml", data },
    };
  }

  // 2. Google Gemini Native Image Models (Nano Banana 3 / Nano Banana 2.1)
  const preferredModel = brief.kind === "diagram" ? WHITEPAPER_DIAGRAM_MODEL : WHITEPAPER_IMAGE_MODEL;
  const effectivePrompt = brief.prompt
    || `Clean editorial ${brief.kind} illustrating "${brief.title}" for a white paper. ${styleArtDirection(style)}`;

  try {
    const generated = await generateImageWithGoogleModel(ai, effectivePrompt, preferredModel, "16:9");
    const ext = generated.mimeType.includes("jpeg") || generated.mimeType.includes("jpg") ? "jpg"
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
        width: 1920,
        height: 1080,
        prompt: effectivePrompt,
        model: generated.model,
        byteSize: generated.data.length,
        createdAt: now,
      },
      blob: { assetId: brief.id, fileName, mimeType: generated.mimeType, data: generated.data },
    };
  } catch (err: any) {
    console.warn(`[whitepaper] Skipping failed visual "${brief.id}":`, err?.message || err);
    return null;
  }
}

export function injectFiguresIntoMarkdown(markdown: string, assets: WhitePaperAsset[]): string {
  let out = markdown.trim();
  const figureAssets = assets.filter(a => a.kind !== "cover");
  const unplaced: WhitePaperAsset[] = [];

  for (const fig of figureAssets) {
    const label = fig.figureNumber ? `Figure ${fig.figureNumber}: ${fig.title}` : fig.title;
    const cleanCap = cleanFigureCaption(fig.caption, fig.sourceNote) || fig.title;
    const captionLine = fig.figureNumber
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
      const label = fig.figureNumber ? `Figure ${fig.figureNumber}: ${fig.title}` : fig.title;
      const cap = fig.figureNumber ? `*Figure ${fig.figureNumber}: ${fig.caption}*` : `*${fig.caption}*`;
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
}): Promise<{ report: WhitePaperReport; item: ActionItemRecord }> {
  const { store, userId, item } = opts;
  const prefs = await store.getPreferences(userId);
  const style = normalizeReportStyle(opts.style || prefs.reportStyle);
  const editorialVoice = normalizeEditorialVoice(opts.editorialVoice || prefs.editorialVoice);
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
    stageLabel: "Queued white paper studio...",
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
    const p = runWhitePaperPipeline({ store, userId, item: updatedItem, report: initialReport, style, editorialVoice })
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
}): Promise<void> {
  const { store, userId, item, style, editorialVoice } = opts;
  let current = { ...opts.report, editorialVoice };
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
    // Re-read the latest stored report so concurrent userSources or sibling Studio job updates
    // are never clobbered by a stale in-memory snapshot.
    const latest = await store.getWhitePaperReport(userId, current.id).catch(() => null);
    current = {
      ...(latest ?? current),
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
    };
    await store.upsertWhitePaperReport(current);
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

    if (!(await checkpoint("planning", "Architecting white paper structure & search plan...", 8))) return;

    // 1. Run Research Architect + opportunistic Deep Research (60s parallel budget) concurrently
    const deepResearchBudgetMs = Number(process.env.DEEP_RESEARCH_BUDGET_MS) || 60_000;
    const deepResearchPromise = tryGeminiDeepResearch(item.title, deepResearchBudgetMs, isAborted);
    const plan = await planResearch(ai, item.title);
    if (await isAborted()) return;

    // 2. Immediately fire all 6 parallel Google-Search-grounded research tracks while Deep Research runs alongside!
    if (!(await checkpoint("researching", `Researching ${plan.tracks.length} live grounded tracks...`, 16, { title: plan.title, subtitle: plan.subtitle }))) return;
    let doneTracks = 0;
    const trackResults = await Promise.all(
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

    const deepResearch = await deepResearchPromise;
    if (await isAborted()) return;

    const dossiers = trackResults.map(r => ({ angle: r.angle, findings: r.findings }));
    const rawSources = dedupeSources([
      ...(deepResearch ? [deepResearch.sources] : []),
      ...trackResults.map(r => r.sources),
      item.sources || [],
    ]);
    await checkpoint("researching", `Resolving & verifying ${rawSources.length} primary sources...`, 48);
    let sources = await resolveGroundingSources(rawSources, 28);
    if (await isAborted()) return;
    if (isDecisionsApiEnabled() && sources.length >= 2) {
      try {
        const graded = await gradeResearchSourcesWithDecisions(item.title, sources, {
          currentYear: getCurrentDateContext().currentYear,
          minKeep: 6,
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
    const authoredDraft = await authorWhitePaper(ai, item.title, plan, dossiers, sources, deepResearch?.markdown, editorialVoice);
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
    const finalMarkdown = injectFiguresIntoMarkdown(draft.markdown, assets);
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
    // Re-read latest report right before committing so any concurrent userSources, variants,
    // or sibling Studio artifacts written during the pipeline run are preserved.
    const latestBeforeCommit = await store.getWhitePaperReport(userId, current.id).catch(() => null);
    const baseReport = latestBeforeCommit ?? current;
    const existingOtherVariants = (baseReport.whitePaperVariants || []).filter(v => v.id !== "wpv_primary");
    const nextOriginKind: ProjectOriginKind = (baseReport.userSources?.length ?? 0) > 0 ? "hybrid" : "web_research";

    current = {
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
    await store.upsertWhitePaperReport(current);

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
    current = {
      ...current,
      status: "failed",
      stageLabel: "Generation failed",
      error: msg,
      updatedAt: new Date().toISOString(),
    };
    await store.upsertWhitePaperReport(current);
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
  const basePrompt = existing.prompt
    || `Publication-grade editorial ${existing.kind} titled "${existing.title}" for a white paper on "${report.title}". ${styleArtDirection(report.style)}`;
  const prompt = direction?.trim()
    ? `${basePrompt}\n\nAdditional art direction from editor: ${direction.trim()}`
    : `${basePrompt}\n\nProduce a fresh, crisp, visually distinct editorial take with high legibility.`;

  const preferred = existing.kind === "diagram" ? WHITEPAPER_DIAGRAM_MODEL : WHITEPAPER_IMAGE_MODEL;
  const generated = await generateImageWithGoogleModel(ai, prompt, preferred, "16:9");
  const ext = generated.mimeType.includes("jpeg") || generated.mimeType.includes("jpg") ? "jpg"
    : generated.mimeType.includes("webp") ? "webp" : "png";
  const oldFileName = existing.fileName;
  const newFileName = existing.id === "cover"
    ? `cover.${ext}`
    : `${existing.id}-${slugifyTitle(existing.title).slice(0, 28)}.${ext}`;

  await store.saveWhitePaperAssetBlob(userId, reportId, {
    assetId: existing.id,
    fileName: newFileName,
    mimeType: generated.mimeType,
    data: generated.data,
  });

  const nextAsset: WhitePaperAsset = {
    ...existing,
    fileName: newFileName,
    mimeType: generated.mimeType,
    prompt,
    model: generated.model,
    byteSize: generated.data.length,
    createdAt: new Date().toISOString(),
  };

  const nextAssets = [...report.assets];
  nextAssets[idx] = nextAsset;
  const nextMarkdown = oldFileName !== newFileName
    ? report.markdown.split(`assets/${oldFileName}`).join(`assets/${newFileName}`)
    : report.markdown;

  const updatedReport = await store.upsertWhitePaperReport({
    ...report,
    assets: nextAssets,
    markdown: nextMarkdown,
  });

  await store.updateActionItem(userId, report.actionItemId, {
    detailedAnswer: nextMarkdown,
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
  const queued: WhitePaperReport = {
    ...existing,
    style: chosenStyle,
    editorialVoice: chosenVoice,
    status: "writing",
    stageLabel: `Refining paper: "${cleanInstructions.slice(0, 52)}"...`,
    progressPercent: 15,
    error: undefined,
    updatedAt: nowStart,
  };
  await store.upsertWhitePaperReport(queued);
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
      const latest = await store.getWhitePaperReport(userId, current.id);
      if (!latest) return false;
      current = {
        ...latest,
        ...extra,
        style: chosenStyle,
        status,
        stageLabel,
        progressPercent,
        updatedAt: new Date().toISOString(),
      };
      await store.upsertWhitePaperReport(current);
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
        "- If the user explicitly asks for a new chart/graph (or a new quantitative comparison strongly benefits from one), include ONE `newChartSpec` object (`kind`: bar|horizontalBar|line|donut|waterfall, `title`, `subtitle`, `unit`, `points` or `categories`+`series`, `sourceNote`) and place `{{NEW_CHART}}` where it belongs in `markdown`. Otherwise omit `newChartSpec`.",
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
          const spec = parsed.newChartSpec as PublicationChartSpec;
          const svg = renderPublicationChartSVG(spec, chosenStyle, { brandKit });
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
              figureNumber: nextFig,
              title: String(spec.title || `Figure ${nextFig}`).slice(0, 90),
              caption: cleanFigureCaption(String(spec.subtitle || spec.title || ""), spec.sourceNote),
              sourceNote: spec.sourceNote ? String(spec.sourceNote).slice(0, 120) : undefined,
              fileName,
              mimeType: "image/svg+xml",
              byteSize: buf.length,
              createdAt: new Date().toISOString(),
            };
            nextAssets.push(chartAsset);
            const figBlock = `\n\n![Figure ${nextFig}: ${chartAsset.title}](assets/${fileName})\n*Figure ${nextFig}: ${chartAsset.caption}*\n\n`;
            if (nextMarkdown.includes("{{NEW_CHART}}")) {
              nextMarkdown = nextMarkdown.replace("{{NEW_CHART}}", figBlock.trim());
            } else {
              nextMarkdown = `${nextMarkdown}${figBlock}`;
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

export async function buildWhitePaperZipBundle(opts: {
  store: DataStore;
  userId: string;
  reportId: string;
  style?: ReportStyle;
}): Promise<{ fileName: string; buffer: Buffer }> {
  const { store, userId, reportId } = opts;
  const report = await store.getWhitePaperReport(userId, reportId);
  if (!report) throw new Error("White paper report not found");

  const blobs: WhitePaperAssetBlob[] = [];
  for (const asset of report.assets) {
    const blob = await store.getWhitePaperAssetBlob(userId, reportId, asset.id);
    if (blob) blobs.push(blob);
  }

  const slug = slugifyTitle(report.title);
  const style = normalizeReportStyle(opts.style || report.style);
  const markdown = buildWhitePaperExportMarkdown(report);
  const standaloneHtml = renderWhitePaperStandaloneHTML(report, blobs, style);

  const entries = [
    { name: `${slug}/${slug}.md`, data: markdown },
    { name: `${slug}/${slug}.html`, data: standaloneHtml },
    { name: `${slug}/sources.json`, data: JSON.stringify({ title: report.title, sources: report.sources, assets: report.assets }, null, 2) },
    ...blobs.map(b => ({ name: `${slug}/assets/${b.fileName}`, data: b.data })),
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
  const theme = resolveVisualTheme(opts.visualThemeId, style);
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
        const switched = await store.upsertWhitePaperReport({
          ...report,
          title: matched.title || report.title,
          subtitle: matched.subtitle ?? report.subtitle,
          abstract: matched.abstract || report.abstract,
          markdown: cachedMarkdown,
          style: matched.style,
          editorialVoice: matched.editorialVoice || editorialVoice,
          wordCount: matched.wordCount || countWords(cachedMarkdown),
          estimatedReadMinutes: matched.estimatedReadMinutes || Math.max(1, Math.ceil(countWords(cachedMarkdown) / 220)),
          whitePaperVariants: snapshotted.length > 0 ? snapshotted : existingVariants,
          whitePaperActiveVariantId: matched.id,
          whitePaperVariantStatus: "completed",
          whitePaperVariantProgress: 100,
          whitePaperVariantStage: `${theme.shortName} white paper ready`,
          whitePaperVariantError: undefined,
          updatedAt: new Date().toISOString(),
        });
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

  // 4. Persist immediate queued status and return non-blocking response
  const lengthLabel = lengthPreset === "brief" ? "Executive Brief" : "Comprehensive Edition";
  const now = new Date().toISOString();
  const queued = await store.upsertWhitePaperReport({
    ...report,
    ...(preservedVariants.length > 0 ? { whitePaperVariants: preservedVariants } : {}),
    whitePaperVariantStatus: "queued",
    whitePaperVariantProgress: 8,
    whitePaperVariantStage: `Queued ${theme.shortName} ${lengthLabel}...`,
    whitePaperVariantError: undefined,
    updatedAt: now,
  });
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
      const latest = await store.getWhitePaperReport(userId, current.id);
      if (!latest) return false;
      current = {
        ...latest,
        ...extra,
        whitePaperVariantStatus: status,
        whitePaperVariantStage: stage,
        whitePaperVariantProgress: progress,
        updatedAt: new Date().toISOString(),
      };
      await store.upsertWhitePaperReport(current);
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

  const running = await store.upsertWhitePaperReport({
    ...report,
    enrichStatus: "running",
    enrichStage: "Searching live web sources to enrich project knowledge...",
    enrichError: undefined,
    updatedAt: new Date().toISOString(),
  });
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
      const latest = await store.getWhitePaperReport(userId, reportId).catch(() => null);
      if (!latest) return;
      const next = await store.upsertWhitePaperReport({
        ...latest,
        enrichStatus: "running",
        enrichStage: stage,
        enrichError: undefined,
        updatedAt: new Date().toISOString(),
      });
      emitUserSyncEvent(userId, { type: "report_update", report: next });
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

      // Re-read latest right before committing so zero concurrent userSources or Studio artifacts are ever clobbered
      const latest = await store.getWhitePaperReport(userId, reportId);
      if (!latest) return;

      // Preserve any legacy primary White Paper before appending enrichment notes to report.markdown
      const snapshottedVariants = await snapshotLegacyPrimaryVariantIfNeeded(store, userId, latest);

      // Re-merge sources against the freshest `latest.sources` in case another source was attached concurrently
      const freshExistingSources = Array.isArray(latest.sources) ? [...latest.sources] : [];
      const freshSeen = new Set(freshExistingSources.map(s => s.uri.replace(/\/+$/, "").toLowerCase()));
      const finalAddedSources: GroundingSource[] = [];
      for (const s of addedSources) {
        const canonical = s.uri.replace(/\/+$/, "").toLowerCase();
        if (freshSeen.has(canonical)) continue;
        freshSeen.add(canonical);
        finalAddedSources.push(s);
      }
      const finalMergedSources = [...freshExistingSources, ...finalAddedSources];

      const enrichmentSection = synthesisMarkdown
        ? [
            `## Web Research Enrichment (${dateCtx.monthYear})`,
            "",
            `> **Live Grounding Added:** ${finalAddedSources.length} verified web source${finalAddedSources.length === 1 ? "" : "s"} merged with project knowledge on ${dateCtx.fullDate}.`,
            "",
            synthesisMarkdown,
          ].join("\n")
        : "";

      const nextMarkdown = enrichmentSection
        ? upsertWebEnrichmentSection(latest.markdown || "", enrichmentSection)
        : latest.markdown;
      const nextWordCount = Math.max(1, countWords(nextMarkdown));
      const nextReadMinutes = Math.max(1, Math.ceil(nextWordCount / 220));
      const nextOriginKind: ProjectOriginKind = (latest.userSources?.length ?? 0) > 0 ? "hybrid" : "web_research";
      const nextMetrics = mergeKeyMetricsPreservingUser(latest.keyMetrics, discoveredMetrics);
      const completedStage = finalAddedSources.length > 0
        ? `Enriched with ${finalAddedSources.length} verified web source${finalAddedSources.length === 1 ? "" : "s"}`
        : "Web research enrichment verified (project already current)";

      const saved = await store.upsertWhitePaperReport({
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
      });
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
      const latest = await store.getWhitePaperReport(userId, reportId).catch(() => null);
      if (latest) {
        const failed = await store.upsertWhitePaperReport({
          ...latest,
          enrichStatus: "failed",
          enrichStage: "Web enrichment failed",
          enrichError: msg,
          updatedAt: new Date().toISOString(),
        });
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

    console.log("whitepaper self-check ✓");
  })().catch(err => {
    console.error("[whitepaper] self-check FAILED:", err);
    process.exit(1);
  });
}
