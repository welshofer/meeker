// Multi-stage Publication White-Paper Engine powered by:
// 1. Opportunistic Google Gemini Deep Research Agent (Interactions API) with instant seamless fallback
// 2. Vertex AI Multi-Agent Researcher (6 parallel Google-Search-grounded tracks) + Gemini 3.1 Pro Lead Author
// 3. Visual Art Director + Hybrid Visual Studio:
//    - Nano Banana 3 (`gemini-nano-banana-3`) for editorial hero art, photos & executive infographics
//    - Nano Banana Pro (`gemini-3-pro-image`) for reasoning-driven architecture/process diagrams
//    - Deterministic Vector SVG (`chart-svg.ts`) for 100% mathematically accurate data charts
import assert from "node:assert/strict";
import { fileURLToPath } from "node:url";
import { GoogleGenAI } from "@google/genai";
import type {
  ActionItemRecord,
  GroundingSource,
  ReportStyle,
  WhitePaperAsset,
  WhitePaperAssetBlob,
  WhitePaperAssetKind,
  WhitePaperJobStatus,
  WhitePaperMetric,
  WhitePaperReport,
} from "../types";
import { briefSlidesReportIdForItem, type DataStore } from "./firebase";
import { cleanJsonString, safeSeg } from "../utils/server-utils";
import { renderPublicationChartSVG, type PublicationChartSpec } from "./chart-svg";
import { buildWhitePaperExportMarkdown, normalizeReportStyle, renderWhitePaperStandaloneHTML } from "./report-html";
import { buildZipArchive } from "./zip-builder";
import { createEvent, createEventActions, emitAdkEvent } from "./adk-events";
import { emitDecisionTelemetry, gradeResearchSourcesWithDecisions, isDecisionsApiEnabled } from "./decisions";
import { notifyUserJobCompletePush } from "./push-notifications";
import { emitUserSyncEvent } from "./sync-events";
import { synthesizeSpeechWav } from "./tts";

export const WHITEPAPER_FAST_MODEL = process.env.GEMINI_MODEL || "gemini-3.8-flash";
export const WHITEPAPER_AUTHOR_MODEL = process.env.GEMINI_WHITEPAPER_AUTHOR_MODEL || "gemini-3.1-pro-preview";
export const WHITEPAPER_IMAGE_MODEL = process.env.GEMINI_IMAGE_MODEL || "gemini-nano-banana-3";
export const WHITEPAPER_DIAGRAM_MODEL = process.env.GEMINI_DIAGRAM_MODEL || "gemini-3-pro-image";
export const WHITEPAPER_IMAGE_FALLBACK_MODEL = process.env.GEMINI_IMAGE_FALLBACK_MODEL || "gemini-3.1-flash-image";
export const DEEP_RESEARCH_AGENT = process.env.GEMINI_DEEP_RESEARCH_AGENT || "deep-research-preview-04-2026";

const activeJobs = new Map<string, Promise<void>>();

export function createGenAIClient(): GoogleGenAI {
  const useVertex = process.env.GOOGLE_GENAI_USE_VERTEXAI !== "false";
  if (useVertex) {
    const project = process.env.GOOGLE_CLOUD_PROJECT || process.env.FIREBASE_PROJECT_ID || "";
    const location = process.env.GOOGLE_CLOUD_LOCATION || "global";
    return new GoogleGenAI({ vertexai: true, project, location, httpOptions: { timeout: 120_000 } });
  }
  return new GoogleGenAI({ apiKey: process.env.GEMINI_API_KEY, httpOptions: { timeout: 120_000 } });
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

async function resolveSingleRedirectUrl(uri: string): Promise<string> {
  if (!/vertexaisearch\.cloud\.google\.com\/grounding-api-redirect/i.test(uri)) {
    return cleanResolvedUrl(uri);
  }
  const headers = { "User-Agent": "Mozilla/5.0 (compatible; MeekerResearch/2.0)" };
  try {
    const head = await fetch(uri, {
      method: "HEAD",
      redirect: "manual",
      signal: AbortSignal.timeout(4_000),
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
        signal: AbortSignal.timeout(4_000),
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
): Promise<GroundingSource[]> {
  if (!rawSources.length) return [];
  const concurrency = 10;
  const resolved: Array<{ uri: string; title: string; host: string; score: number; origIdx: number }> = [];

  for (let start = 0; start < rawSources.length; start += concurrency) {
    const batch = rawSources.slice(start, start + concurrency);
    const results = await Promise.all(
      batch.map(async (src, offset) => {
        if (!src?.uri) return null;
        const finalUri = await resolveSingleRedirectUrl(src.uri);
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

interface ResearchTrack {
  id: string;
  angle: string;
  searchPrompt: string;
}

interface ResearchPlan {
  title: string;
  subtitle: string;
  thesis: string;
  sections: string[];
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

Return ONLY valid JSON matching this schema:
{
  "title": "Formal, compelling white-paper publication title (6-14 words)",
  "subtitle": "Crisp analytical subtitle explaining scope and value (10-20 words)",
  "thesis": "2-sentence central analytical thesis reflecting ${dateCtx.monthYear} reality",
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
Customize every section title and all 6 search tracks specifically to "${query}" as of ${dateCtx.monthYear}.`;

  const res = await ai.models.generateContent({
    model: WHITEPAPER_FAST_MODEL,
    contents: prompt,
    config: { responseMimeType: "application/json", temperature: 0.3 },
  });
  const parsed = JSON.parse(cleanJsonString(res.text || "{}"));
  const tracks: ResearchTrack[] = Array.isArray(parsed.tracks) && parsed.tracks.length >= 3
    ? parsed.tracks.slice(0, 6).map((t: any, idx: number) => ({
        id: String(t.id || `t${idx + 1}`),
        angle: String(t.angle || `Track ${idx + 1}`),
        searchPrompt: String(t.searchPrompt || `${query} ${t.angle || ""}`),
      }))
    : [
        { id: "t1", angle: "Latest landscape & market data", searchPrompt: `Latest 2025-2026 overview, statistics, and market data for ${query}` },
        { id: "t2", angle: "Technical deep dive", searchPrompt: `Technical architecture, specifications, and mechanics of ${query}` },
        { id: "t3", angle: "Quantitative benchmarks & costs", searchPrompt: `Quantitative benchmarks, pricing, costs, and performance comparisons for ${query}` },
        { id: "t4", angle: "Case studies & leaders", searchPrompt: `Leading companies, real-world case studies, and deployments of ${query}` },
        { id: "t5", angle: "Risks & counterarguments", searchPrompt: `Key risks, limitations, failures, and expert critiques regarding ${query}` },
        { id: "t6", angle: "Future roadmap", searchPrompt: `2026-2030 forecast, roadmap, and strategic recommendations for ${query}` },
      ];

  return {
    title: String(parsed.title || query).trim(),
    subtitle: String(parsed.subtitle || "An evidence-based technical and strategic white paper").trim(),
    thesis: String(parsed.thesis || "").trim(),
    sections: Array.isArray(parsed.sections) && parsed.sections.length >= 4
      ? parsed.sections.map((s: any) => String(s))
      : [
          "1. Executive Context & Landscape",
          "2. Technical & Operational Foundations",
          "3. Quantitative Analysis & Benchmarks",
          "4. Comparative Leaders & Case Studies",
          "5. Risks, Trade-offs & Counterarguments",
          "6. Strategic Playbook & Outlook",
        ],
    tracks,
  };
}

async function runGroundedTrack(
  ai: GoogleGenAI,
  query: string,
  track: ResearchTrack,
): Promise<{ angle: string; findings: string; sources: GroundingSource[] }> {
  const dateCtx = getCurrentDateContext();
  try {
    const res = await ai.models.generateContent({
      model: WHITEPAPER_FAST_MODEL,
      contents: [
        `TODAY'S DATE: ${dateCtx.fullDate}.`,
        `Research Topic: "${query}"`,
        `Assigned Investigation Angle: ${track.angle}`,
        `Research Prompt: ${track.searchPrompt}`,
        "",
        `Use live Google Search thoroughly to capture the LATEST ${dateCtx.currentYear} state of the art. Produce a dense, evidence-rich research memo (350-500 words) packed with:`,
        `- Concrete numbers, percentages, dollar figures, benchmarks, and EXACT publication/release dates or years`,
        `- Primary official documentation, vendor announcements, peer-reviewed papers, or named enterprise case studies (avoid low-authority SEO listicles or outdated ${dateCtx.legacyYear} blog posts)`,
        `- Explicit identification of current ${dateCtx.currentYear} production models/versions vs. deprecated ${dateCtx.legacyYear}/early-${dateCtx.priorYear} predecessors`,
        "- Direct factual comparisons suitable for charts or tables",
        "No fluff or filler. Stick strictly to verified facts found via Google Search.",
      ].join("\n"),
      config: {
        tools: [{ googleSearch: {} }],
        temperature: 0.2,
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

interface AuthoredDraft {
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
): Promise<AuthoredDraft> {
  const dateCtx = getCurrentDateContext();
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

  const prompt = `You are a Principal Research Fellow and Executive Editor writing a flagship, publication-grade white paper.

TODAY'S DATE: ${dateCtx.fullDate} (${dateCtx.monthYear}).
TOPIC: "${query}"
SUGGESTED TITLE: ${plan.title}
SUGGESTED SUBTITLE: ${plan.subtitle}
OUTLINE SECTIONS:
${plan.sections.map(s => `- ${s}`).join("\n")}

VERIFIED SOURCE CATALOG (cite inline using [1], [2], ... matching ONLY these numbers):
${sourceCatalog || "(Cite authoritative domain sources found in the research notes.)"}

EVIDENCE DOSSIER:
${researchBody}

CRITICAL TEMPORAL & FACTUAL RIGOR RULES (MANDATORY):
- Today is ${dateCtx.fullDate}. Reconcile dates across all dossiers so the entire white paper is 100% temporally consistent!
- Anchor your core architecture, pricing tables, benchmarks, and strategic recommendations on the LATEST verified ${dateCtx.currentYear} models, platforms, and releases found in the Evidence Dossier.
- NEVER build your primary technical architecture or pricing tables around legacy ${dateCtx.legacyYear} or early-${dateCtx.priorYear} models/versions (e.g., deprecated older model generations) when newer ${dateCtx.currentYear} generations exist in the dossier! If older ${dateCtx.legacyYear}/${dateCtx.priorYear} numbers are mentioned at all, explicitly label them "(historical baseline)" and contrast them with current ${dateCtx.currentYear} figures.
- Never contradict yourself between sections (e.g., quoting outdated low benchmark scores in Section 3 while noting benchmark saturation in Section 5).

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
1. Organize into 5–6 numbered ## sections (e.g. "## 1. Executive Context & Market Inflection") with rich analytical prose, ### subsections, **bold lead-in** findings, and at least TWO structured GFM comparison/data tables.
2. Include 2–3 high-impact editorial callouts using blockquotes (> **Key Finding:** ... or > **Strategic Takeaway:** ...).
3. Cite verified facts inline with bracketed numbers like [1], [3], matching the Verified Source Catalog above. Never invent citation numbers beyond ${Math.max(1, sources.length)}.
4. Place EXACTLY FOUR figure placement anchors on their own standalone lines where visual assets naturally elevate the argument:
   - {{FIGURE:fig-1}}
   - {{FIGURE:fig-2}}
   - {{FIGURE:fig-3}}
   - {{FIGURE:fig-4}}
   Reference each figure accurately in surrounding prose (e.g., "As illustrated in Figure 1, ...") and ensure every entry in "figureSlots" matches what the prose says that figure depicts!
5. End with a concrete, numbered Strategic Roadmap / Actionable Playbook section (avoid mixing nested unordered bullets inside top-level numbered steps; use crisp bold lead-ins per numbered item). Do NOT include a References section in markdown (it is appended automatically from the verified catalog).`;

  const tryAuthor = async (model: string) => {
    const res = await ai.models.generateContent({
      model,
      contents: prompt,
      config: {
        responseMimeType: "application/json",
        temperature: 0.35,
        maxOutputTokens: 16_384,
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
    config: { responseMimeType: "application/json", temperature: 0.3 },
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

export async function generateImageWithGoogleModel(
  ai: GoogleGenAI,
  prompt: string,
  preferredModel: string,
  aspectRatio: "16:9" | "4:3" | "3:4" | "1:1" = "16:9",
): Promise<{ data: Buffer; mimeType: string; model: string }> {
  const candidates = [preferredModel, WHITEPAPER_IMAGE_FALLBACK_MODEL].filter((v, i, a) => Boolean(v) && a.indexOf(v) === i);
  let lastErr: any;
  for (const model of candidates) {
    try {
      const res = await ai.models.generateContent({
        model,
        contents: prompt,
        config: {
          responseModalities: ["IMAGE"],
          imageConfig: {
            aspectRatio,
            imageSize: "2K",
          },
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
      lastErr = new Error(`Model ${model} returned no image data`);
    } catch (err: any) {
      lastErr = err;
      console.warn(`[whitepaper] Image model ${model} failed:`, String(err?.message || err).slice(0, 160));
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

  // 2. Google Gemini Native Image Models (Nano Banana 3 / Nano Banana Pro)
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
}): Promise<{ report: WhitePaperReport; item: ActionItemRecord }> {
  const { store, userId, item } = opts;
  const prefs = await store.getPreferences(userId);
  const style = normalizeReportStyle(opts.style || prefs.reportStyle);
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
    const p = runWhitePaperPipeline({ store, userId, item: updatedItem, report: initialReport, style })
      .catch(err => console.error("[whitepaper] Uncaught job failure:", err))
      .finally(() => activeJobs.delete(jobKey));
    activeJobs.set(jobKey, p);
  }

  return { report: initialReport, item: updatedItem };
}

async function runWhitePaperPipeline(opts: {
  store: DataStore;
  userId: string;
  item: ActionItemRecord;
  report: WhitePaperReport;
  style: ReportStyle;
}): Promise<void> {
  const { store, userId, item, style } = opts;
  let current = { ...opts.report };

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
    current = {
      ...current,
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
        const r = await runGroundedTrack(ai, item.title, track);
        doneTracks++;
        const pct = 16 + Math.round((doneTracks / plan.tracks.length) * 34);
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
    await checkpoint("researching", `Resolving & verifying ${rawSources.length} primary sources...`, 53);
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
    if (!(await checkpoint("writing", `Authoring full white paper (${sources.length} sources)...`, 56, { sources, engine }))) return;
    const draft = await authorWhitePaper(ai, item.title, plan, dossiers, sources, deepResearch?.markdown);
    if (await isAborted()) return;

    // 4. Visual Art Director designs cover + SVG data charts + Nano Banana diagrams/infographics/photos
    if (!(await checkpoint("illustrating", "Art-directing charts, diagrams & visuals...", 70, {
      title: draft.title,
      subtitle: draft.subtitle,
      abstract: draft.abstract,
      keyMetrics: draft.keyMetrics,
    }))) return;
    const visualBriefs = await planVisualAssets(ai, draft, style);
    if (await isAborted()) return;

    // 5. Parallel Visual Studio (Nano Banana 3 + Nano Banana Pro + Exact SVG Charts)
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

    current = {
      ...current,
      title: draft.title,
      subtitle: draft.subtitle,
      abstract: draft.abstract,
      keyMetrics: draft.keyMetrics,
      markdown: finalMarkdown,
      sources,
      assets,
      engine,
      status: "completed",
      stageLabel: "White paper ready",
      progressPercent: 100,
      wordCount,
      estimatedReadMinutes,
      error: undefined,
      updatedAt: new Date().toISOString(),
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
  const jobKey = `${userId}::${reportId}::refine`;
  if (activeJobs.has(jobKey)) return existing;

  const nowStart = new Date().toISOString();
  const queued: WhitePaperReport = {
    ...existing,
    style: chosenStyle,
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
    const checkpoint = async (
      status: WhitePaperJobStatus,
      stageLabel: string,
      progressPercent: number,
      extra: Partial<WhitePaperReport> = {},
    ) => {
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
      if (!(await checkpoint("researching", "Gathering latest verified facts for your edits...", 32))) return;
      let supplementalText = "";
      let mergedSources = [...(existing.sources || [])];
      try {
        const supRes = await ai.models.generateContent({
          model: WHITEPAPER_FAST_MODEL,
          contents: [
            `Existing white paper title: "${existing.title}"`,
            `User refinement request: "${cleanInstructions}"`,
            `Today is ${dateCtx.fullDate}. If the refinement introduces new topics, stats, comparisons, or recent developments, use Google Search to produce a concise, evidence-rich 250–450 word memo with concrete ${dateCtx.currentYear} numbers and citations.`,
          ].join("\n"),
          config: { tools: [{ googleSearch: {} }], temperature: 0.2 },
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

      // 2. Surgical revision of markdown, abstract, key metrics, and optional new SVG chart
      if (!(await checkpoint("writing", "Revising white paper manuscript...", 62))) return;
      const existingAssetsList = (existing.assets || [])
        .map(a => `- ![Figure ${a.figureNumber ?? ""}: ${a.title}](assets/${a.fileName})`)
        .join("\n");

      const refinePrompt = [
        `You are a Principal Research Editor applying SURGICAL ITERATIVE REFINEMENTS to a publication-grade White Paper (${dateCtx.fullDate}).`,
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
            config: { responseMimeType: "application/json", temperature: 0.25, maxOutputTokens: 16_384 },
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

      await checkpoint("completed", "White paper refined", 100, {
        title: nextTitle,
        subtitle: nextSubtitle,
        abstract: nextAbstract,
        keyMetrics: nextKeyMetrics,
        markdown: nextMarkdown,
        sources: mergedSources,
        assets: nextAssets,
        wordCount: wc,
        estimatedReadMinutes: Math.max(1, Math.ceil(wc / 220)),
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
  console.log("whitepaper self-check ✓");
}
