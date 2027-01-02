// Interactive Knowledge Map & Prerequisite Graph Studio (`knowledge_map`)
//   - Authors grounded Concept/Prerequisite Graphs & Causal/Argument Maps from project sources
//   - Deterministic Kahn topological layering + clustered radial layout engine
//   - Live Mastery Heatmap overlay combining Tutorial progress + Study Deck SM-2 lapse heat
//   - Static vector SVG export + self-contained zero-CDN nonce-CSP HTML5 pan/zoom/inspect canvas
// Self-check: npx tsx src/services/knowledge-map-studio.ts
import assert from "node:assert/strict";
import crypto from "node:crypto";
import { fileURLToPath } from "node:url";
import { ThinkingLevel } from "@google/genai";
import type {
  ActionItemRecord,
  KnowledgeMapMode,
  KnowledgeMapVariant,
  ReportStyle,
  StudyCardItem,
  TutorialProblemMasteryStatus,
  WhitePaperKnowledgeMapStatus,
  WhitePaperReport,
} from "../types";
import { cleanJsonString, safeSeg } from "../utils/server-utils";
import { registerStudioJob } from "../utils/resilience";
import { InMemoryStore, type DataStore } from "./firebase";
import { normalizeReportStyle } from "./report-html";
import { resolveVisualTheme, type VisualThemeDefinition } from "./visual-themes";
import {
  WHITEPAPER_AUTHOR_MODEL,
  WHITEPAPER_FAST_MODEL,
  buildProjectKnowledgeContext,
  createGenAIClient,
  slugifyTitle,
} from "./whitepaper";
import { notifyUserJobCompletePush } from "./push-notifications";
import { emitUserSyncEvent } from "./sync-events";

export const MAX_KNOWLEDGE_MAP_VARIANTS = 6;
export const KMAP_CSP_NONCE_TOKEN = "__MEEKER_KMAP_NONCE__";

export type KnowledgeNodeImportance = "core" | "supporting" | "evidence";
export type KnowledgeEdgeRelation = "prerequisite" | "causes" | "supports" | "contradicts" | "example_of";

export interface KnowledgeMapCluster {
  id: string;
  label: string;
  colorHex: string;
  summary?: string;
}

export interface KnowledgeMapNode {
  id: string;
  label: string;
  shortSummary: string;
  clusterId: string;
  importance: KnowledgeNodeImportance;
  sourceRefs: string[];
  excerpts: string[];
  linkedProblemIds: string[];
}

export interface KnowledgeMapEdge {
  id: string;
  from: string;
  to: string;
  relation: KnowledgeEdgeRelation;
  label?: string;
}

export interface KnowledgeMapSpec {
  title: string;
  subtitle: string;
  mode: KnowledgeMapMode;
  clusters: KnowledgeMapCluster[];
  nodes: KnowledgeMapNode[];
  edges: KnowledgeMapEdge[];
}

export interface KnowledgeMapNodeMastery {
  nodeId: string;
  status: TutorialProblemMasteryStatus;
  lapseCount: number;
  masteryScore: number; // 0..100
}

export interface PositionedKnowledgeNode extends KnowledgeMapNode {
  x: number;
  y: number;
  w: number;
  h: number;
  layer: number;
  colorHex: string;
  mastery?: KnowledgeMapNodeMastery;
}

export interface KnowledgeMapLayout {
  width: number;
  height: number;
  nodes: PositionedKnowledgeNode[];
  edges: KnowledgeMapEdge[];
  clusters: KnowledgeMapCluster[];
}

const activeKnowledgeMapJobs = new Map<string, Promise<void>>();

const CLUSTER_PALETTE = [
  "#0F766E",
  "#B45309",
  "#4338CA",
  "#0369A1",
  "#9D174D",
  "#047857",
];

function escapeHtml(s: unknown): string {
  return String(s ?? "")
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&#39;");
}

function escapeXml(s: unknown): string {
  return String(s ?? "")
    .replace(/[\x00-\x08\x0B\x0C\x0E-\x1F]/g, " ")
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&apos;");
}

export function briefKnowledgeMapReportIdForItem(actionItemId: string): string {
  return `wp_kmap_${safeSeg(actionItemId, "item")}`.slice(0, 64);
}

export function isKnowledgeMapJobInFlight(userId: string, reportId: string): boolean {
  return activeKnowledgeMapJobs.has(`${userId}::${reportId}::knowledge_map`);
}

export function normalizeKnowledgeMapMode(raw?: string | null): KnowledgeMapMode {
  const clean = String(raw || "").trim().toLowerCase();
  if (clean === "causal_argument" || clean === "causal" || clean === "argument" || clean === "research") {
    return "causal_argument";
  }
  return "concept_prerequisite";
}

export function inferKnowledgeMapMode(report: Pick<WhitePaperReport, "title" | "query" | "tutorialVariants" | "studyDeckVariants">): KnowledgeMapMode {
  if ((report.tutorialVariants && report.tutorialVariants.length > 0) || (report.studyDeckVariants && report.studyDeckVariants.length > 0)) {
    return "concept_prerequisite";
  }
  const text = `${report.title} ${report.query}`.toLowerCase();
  if (/\b(course|exam|syllabus|chapter|lecture|calculus|chemistry|physics|biology|anatomy|emt|lesson|study)\b/.test(text)) {
    return "concept_prerequisite";
  }
  return "causal_argument";
}

export function getKnowledgeMapVariant(
  report: WhitePaperReport,
  requestedVariantId?: string,
): KnowledgeMapVariant | undefined {
  const variants = Array.isArray(report.knowledgeMapVariants) ? report.knowledgeMapVariants : [];
  if (variants.length === 0) return undefined;
  const clean = String(requestedVariantId || "").trim();
  if (clean) {
    const hit = variants.find(v => v.id === clean);
    if (hit) return hit;
  }
  if (report.knowledgeMapActiveVariantId) {
    const active = variants.find(v => v.id === report.knowledgeMapActiveVariantId);
    if (active) return active;
  }
  return variants[variants.length - 1];
}

export function injectKnowledgeMapNonce(html: string, nonce: string): string {
  const placeholderTag = `<script nonce="${KMAP_CSP_NONCE_TOKEN}">`;
  const idx = html.lastIndexOf(placeholderTag);
  if (idx === -1) return html;
  return `${html.slice(0, idx)}<script nonce="${escapeHtml(nonce)}">${html.slice(idx + placeholderTag.length)}`;
}

// ---- 1. Deterministic Fallback & Normalization -----------------------------

export function buildFallbackKnowledgeMapSpec(
  report: Pick<WhitePaperReport, "title" | "subtitle" | "abstract" | "markdown" | "sources" | "keyMetrics">,
  mode: KnowledgeMapMode,
): KnowledgeMapSpec {
  const headings: Array<{ heading: string; excerpt: string }> = [];
  const rawSections = (report.markdown || "").replace(/\r\n/g, "\n").split(/^##\s+/m).slice(1);
  for (const sec of rawSections) {
    const lines = sec.split("\n");
    const heading = (lines[0] || "").replace(/[*_`#]/g, "").trim().slice(0, 64);
    if (!heading || /^(references|sources)$/i.test(heading)) continue;
    const body = lines.slice(1).join(" ").replace(/\[[^\]]+\]\([^)]+\)/g, "").replace(/\s+/g, " ").trim();
    headings.push({ heading, excerpt: body.slice(0, 200) || `Grounded findings on ${heading}.` });
  }
  if (headings.length < 3) {
    headings.push(
      { heading: "Core Foundations", excerpt: report.abstract?.slice(0, 180) || "Foundational definitions and assumptions." },
      { heading: "Primary Drivers", excerpt: "Key quantitative mechanisms observed across project sources." },
      { heading: "Trade-Offs & Risks", excerpt: "Constraints, bottlenecks, and boundary conditions." },
      { heading: "Actionable Synthesis", excerpt: "Recommended next steps grounded in verified metrics." },
    );
  }
  const picked = headings.slice(0, 10);
  const clusters: KnowledgeMapCluster[] = [
    { id: "c_core", label: mode === "concept_prerequisite" ? "Foundations" : "Core Thesis", colorHex: CLUSTER_PALETTE[0] },
    { id: "c_mech", label: mode === "concept_prerequisite" ? "Core Mechanisms" : "Supporting Evidence", colorHex: CLUSTER_PALETTE[1] },
    { id: "c_app", label: mode === "concept_prerequisite" ? "Applications & Synthesis" : "Implications & Risks", colorHex: CLUSTER_PALETTE[2] },
  ];

  const sourceList = (report.sources || []).slice(0, 5).map(s => s.title || s.uri);
  const nodes: KnowledgeMapNode[] = [
    {
      id: "n_root",
      label: (report.title || "Central Concept").slice(0, 52),
      shortSummary: (report.abstract || report.subtitle || "Central concept anchoring this knowledge map.").slice(0, 180),
      clusterId: "c_core",
      importance: "core",
      sourceRefs: sourceList.slice(0, 2),
      excerpts: report.abstract ? [report.abstract.slice(0, 220)] : [],
      linkedProblemIds: [],
    },
  ];
  const edges: KnowledgeMapEdge[] = [];
  picked.forEach((item, idx) => {
    const id = `n_${idx + 1}`;
    const clusterId = idx < 2 ? "c_core" : idx < Math.max(4, Math.ceil(picked.length * 0.65)) ? "c_mech" : "c_app";
    nodes.push({
      id,
      label: item.heading,
      shortSummary: item.excerpt.slice(0, 170),
      clusterId,
      importance: idx < 3 ? "core" : "supporting",
      sourceRefs: sourceList.length > 0 ? [sourceList[idx % sourceList.length]] : [],
      excerpts: [item.excerpt],
      linkedProblemIds: [],
    });
    const fromId = idx === 0 ? "n_root" : idx < 3 ? "n_root" : `n_${Math.max(1, idx - 1)}`;
    edges.push({
      id: `e_${idx + 1}`,
      from: fromId,
      to: id,
      relation: mode === "concept_prerequisite" ? "prerequisite" : idx % 3 === 2 ? "supports" : "causes",
      label: mode === "concept_prerequisite" ? "builds on" : idx % 3 === 2 ? "evidences" : "drives",
    });
  });

  return {
    title: `${(report.title || "Project").slice(0, 68)} — Knowledge Map`,
    subtitle: report.subtitle || (mode === "concept_prerequisite" ? "Prerequisite concept progression & mastery graph" : "Causal & evidence argument map"),
    mode,
    clusters,
    nodes,
    edges,
  };
}

export function normalizeKnowledgeMapSpec(raw: unknown, fallback: KnowledgeMapSpec): KnowledgeMapSpec {
  if (!raw || typeof raw !== "object") return fallback;
  const obj = raw as Record<string, unknown>;
  const mode = normalizeKnowledgeMapMode(typeof obj.mode === "string" ? obj.mode : fallback.mode);
  const title = String(obj.title || fallback.title).trim().slice(0, 110) || fallback.title;
  const subtitle = String(obj.subtitle || fallback.subtitle).trim().slice(0, 200) || fallback.subtitle;

  const rawClusters = Array.isArray(obj.clusters) ? obj.clusters : [];
  const clusters: KnowledgeMapCluster[] = rawClusters
    .slice(0, 6)
    .map((c: any, idx: number) => ({
      id: safeSeg(String(c?.id || `c_${idx + 1}`), `c_${idx + 1}`),
      label: String(c?.label || `Group ${idx + 1}`).trim().slice(0, 44),
      colorHex: /^#[0-9a-fA-F]{6}$/.test(String(c?.colorHex || "")) ? String(c.colorHex) : CLUSTER_PALETTE[idx % CLUSTER_PALETTE.length],
      ...(c?.summary ? { summary: String(c.summary).trim().slice(0, 140) } : {}),
    }))
    .filter(c => c.label.length > 0);
  const finalClusters = clusters.length > 0 ? clusters : fallback.clusters;
  const clusterIds = new Set(finalClusters.map(c => c.id));
  const defaultClusterId = finalClusters[0].id;

  const rawNodes = Array.isArray(obj.nodes) ? obj.nodes : [];
  const seenNodeIds = new Set<string>();
  const nodes: KnowledgeMapNode[] = [];
  for (let i = 0; i < Math.min(28, rawNodes.length); i++) {
    const n = rawNodes[i] as any;
    const id = safeSeg(String(n?.id || `n_${i + 1}`), `n_${i + 1}`);
    if (seenNodeIds.has(id)) continue;
    const label = String(n?.label || "").trim().slice(0, 56);
    if (!label) continue;
    seenNodeIds.add(id);
    const impRaw = String(n?.importance || "supporting").toLowerCase();
    const importance: KnowledgeNodeImportance = impRaw === "core" || impRaw === "evidence" ? impRaw : "supporting";
    const cid = clusterIds.has(String(n?.clusterId || "")) ? String(n.clusterId) : defaultClusterId;
    nodes.push({
      id,
      label,
      shortSummary: String(n?.shortSummary || n?.summary || label).trim().slice(0, 220),
      clusterId: cid,
      importance,
      sourceRefs: Array.isArray(n?.sourceRefs) ? n.sourceRefs.map((x: any) => String(x).trim().slice(0, 90)).filter(Boolean).slice(0, 5) : [],
      excerpts: Array.isArray(n?.excerpts) ? n.excerpts.map((x: any) => String(x).trim().slice(0, 240)).filter(Boolean).slice(0, 4) : [],
      linkedProblemIds: Array.isArray(n?.linkedProblemIds) ? n.linkedProblemIds.map((x: any) => String(x).trim().slice(0, 64)).filter(Boolean).slice(0, 6) : [],
    });
  }
  if (nodes.length < 3) return fallback;

  const rawEdges = Array.isArray(obj.edges) ? obj.edges : [];
  const edges: KnowledgeMapEdge[] = [];
  const seenEdges = new Set<string>();
  const validRelations = new Set<KnowledgeEdgeRelation>(["prerequisite", "causes", "supports", "contradicts", "example_of"]);
  for (let i = 0; i < Math.min(54, rawEdges.length); i++) {
    const e = rawEdges[i] as any;
    const from = String(e?.from || "").trim();
    const to = String(e?.to || "").trim();
    if (!from || !to || from === to || !seenNodeIds.has(from) || !seenNodeIds.has(to)) continue;
    const pairKey = `${from}->${to}`;
    if (seenEdges.has(pairKey)) continue;
    seenEdges.add(pairKey);
    const relRaw = String(e?.relation || (mode === "concept_prerequisite" ? "prerequisite" : "causes")).toLowerCase() as KnowledgeEdgeRelation;
    edges.push({
      id: safeSeg(String(e?.id || `e_${i + 1}`), `e_${i + 1}`),
      from,
      to,
      relation: validRelations.has(relRaw) ? relRaw : (mode === "concept_prerequisite" ? "prerequisite" : "causes"),
      ...(e?.label ? { label: String(e.label).trim().slice(0, 32) } : {}),
    });
  }

  // Ensure graph connectivity if LLM omitted edges
  if (edges.length === 0 && nodes.length >= 2) {
    for (let i = 1; i < nodes.length; i++) {
      edges.push({
        id: `e_auto_${i}`,
        from: nodes[0].id,
        to: nodes[i].id,
        relation: mode === "concept_prerequisite" ? "prerequisite" : "supports",
      });
    }
  }

  return { title, subtitle, mode, clusters: finalClusters, nodes, edges };
}

// ---- 2. Deterministic Layered / Clustered Layout Engine --------------------

export function computeKnowledgeMapLayout(
  spec: KnowledgeMapSpec,
  masteryMap?: Map<string, KnowledgeMapNodeMastery>,
): KnowledgeMapLayout {
  const clusterColor = new Map<string, string>(spec.clusters.map(c => [c.id, c.colorHex]));
  const nodeIds = spec.nodes.map(n => n.id);
  const inDegree = new Map<string, number>(nodeIds.map(id => [id, 0]));
  const adj = new Map<string, string[]>(nodeIds.map(id => [id, []]));

  for (const e of spec.edges) {
    adj.get(e.from)?.push(e.to);
    inDegree.set(e.to, (inDegree.get(e.to) || 0) + 1);
  }

  const layerByNode = new Map<string, number>();
  if (spec.mode === "concept_prerequisite") {
    // Kahn topological layering with deterministic cycle breaking
    const queue = nodeIds.filter(id => (inDegree.get(id) || 0) === 0);
    for (const q of queue) layerByNode.set(q, 0);
    const visited = new Set<string>(queue);
    while (queue.length > 0) {
      const cur = queue.shift()!;
      const curLayer = layerByNode.get(cur) || 0;
      for (const nxt of adj.get(cur) || []) {
        layerByNode.set(nxt, Math.max(layerByNode.get(nxt) || 0, curLayer + 1));
        const rem = (inDegree.get(nxt) || 1) - 1;
        inDegree.set(nxt, rem);
        if (rem <= 0 && !visited.has(nxt)) {
          visited.add(nxt);
          queue.push(nxt);
        }
      }
    }
    for (const id of nodeIds) {
      if (!layerByNode.has(id)) layerByNode.set(id, 1);
    }
  } else {
    // Clustered column layout grouped by cluster order
    const clusterRank = new Map<string, number>(spec.clusters.map((c, idx) => [c.id, idx]));
    for (const n of spec.nodes) {
      layerByNode.set(n.id, clusterRank.get(n.clusterId) ?? 0);
    }
  }

  const buckets = new Map<number, KnowledgeMapNode[]>();
  for (const n of spec.nodes) {
    const l = layerByNode.get(n.id) || 0;
    const arr = buckets.get(l) || [];
    arr.push(n);
    buckets.set(l, arr);
  }

  const sortedLayers = Array.from(buckets.keys()).sort((a, b) => a - b);
  const nodeW = 228;
  const nodeH = 92;
  const colGap = 96;
  const rowGap = 34;
  const padX = 72;
  const padY = 84;

  let maxRows = 1;
  for (const l of sortedLayers) {
    maxRows = Math.max(maxRows, (buckets.get(l) || []).length);
  }
  const width = Math.max(960, padX * 2 + sortedLayers.length * nodeW + Math.max(0, sortedLayers.length - 1) * colGap);
  const height = Math.max(620, padY * 2 + maxRows * nodeH + Math.max(0, maxRows - 1) * rowGap);

  const positioned: PositionedKnowledgeNode[] = [];
  sortedLayers.forEach((layerKey, colIdx) => {
    const list = buckets.get(layerKey) || [];
    const colTotalH = list.length * nodeH + Math.max(0, list.length - 1) * rowGap;
    const startY = Math.max(padY, Math.round((height - colTotalH) / 2));
    const x = padX + colIdx * (nodeW + colGap);
    list.forEach((node, rowIdx) => {
      const y = startY + rowIdx * (nodeH + rowGap);
      positioned.push({
        ...node,
        x,
        y,
        w: nodeW,
        h: nodeH,
        layer: colIdx,
        colorHex: clusterColor.get(node.clusterId) || CLUSTER_PALETTE[0],
        ...(masteryMap?.get(node.id) ? { mastery: masteryMap.get(node.id) } : {}),
      });
    });
  });

  return { width, height, nodes: positioned, edges: spec.edges, clusters: spec.clusters };
}

// ---- 3. Live Mastery Heatmap Overlay ---------------------------------------

export async function computeKnowledgeMapMasteryOverlay(opts: {
  store: DataStore;
  userId: string;
  report: WhitePaperReport;
  spec: KnowledgeMapSpec;
}): Promise<KnowledgeMapNodeMastery[]> {
  const { store, userId, report, spec } = opts;

  // Gather Tutorial mastery map by problemId and keyword
  const problemStatusById = new Map<string, TutorialProblemMasteryStatus>();
  for (const tv of report.tutorialVariants || []) {
    for (const [pid, entry] of Object.entries(tv.problemProgress || {})) {
      problemStatusById.set(pid, entry.status);
    }
  }

  // Gather Study Deck card lapses & repetitions
  const studyCards: StudyCardItem[] = [];
  for (const dv of (report.studyDeckVariants || []).slice(-3)) {
    const blob = await store.getWhitePaperAssetBlob(userId, report.id, dv.cardsAssetId).catch(() => null);
    if (blob && blob.data.byteLength > 0) {
      try {
        const parsed = JSON.parse(blob.data.toString("utf8"));
        const list = Array.isArray(parsed) ? parsed : Array.isArray(parsed?.cards) ? parsed.cards : [];
        studyCards.push(...(list as StudyCardItem[]));
      } catch {}
    }
  }

  return spec.nodes.map(node => {
    let status: TutorialProblemMasteryStatus = "unreviewed";
    for (const pid of node.linkedProblemIds || []) {
      const st = problemStatusById.get(pid);
      if (st === "stuck") {
        status = "stuck";
        break;
      }
      if (st === "revisit") status = "revisit";
      if (st === "mastered" && status === "unreviewed") status = "mastered";
    }

    const keywords = node.label
      .toLowerCase()
      .split(/[^a-z0-9]+/)
      .filter(w => w.length >= 4);
    let lapseCount = 0;
    let masteredCards = 0;
    let matchedCards = 0;
    for (const card of studyCards) {
      const hay = `${card.front} ${card.tag || ""} ${card.back}`.toLowerCase();
      if (keywords.some(k => hay.includes(k))) {
        matchedCards++;
        lapseCount += card.progress?.lapses || 0;
        if ((card.progress?.repetitions || 0) >= 2 && (card.progress?.lapses || 0) === 0) {
          masteredCards++;
        }
      }
    }
    if (status === "unreviewed" && matchedCards > 0) {
      if (lapseCount >= 2) status = "stuck";
      else if (lapseCount === 1) status = "revisit";
      else if (masteredCards >= Math.ceil(matchedCards * 0.6)) status = "mastered";
    }
    const masteryScore = status === "mastered"
      ? 95
      : status === "revisit"
        ? 55
        : status === "stuck"
          ? 20
          : 0;
    return { nodeId: node.id, status, lapseCount, masteryScore };
  });
}

// ---- 4. Static Vector SVG Export & Interactive Nonce-CSP HTML5 Canvas ------

export function renderKnowledgeMapSvg(
  spec: KnowledgeMapSpec,
  layout: KnowledgeMapLayout,
  theme: VisualThemeDefinition,
  showMastery = false,
): string {
  const nodeById = new Map(layout.nodes.map(n => [n.id, n]));
  const edgesSvg = layout.edges
    .map(e => {
      const a = nodeById.get(e.from);
      const b = nodeById.get(e.to);
      if (!a || !b) return "";
      const x1 = a.x + a.w;
      const y1 = a.y + a.h / 2;
      const x2 = b.x;
      const y2 = b.y + b.h / 2;
      const dx = Math.max(40, Math.abs(x2 - x1) * 0.48);
      const stroke = e.relation === "contradicts" ? "#DC2626" : theme.mutedInkHex;
      const dash = e.relation === "contradicts" || e.relation === "example_of" ? ` stroke-dasharray="6 4"` : "";
      const midX = Math.round((x1 + x2) / 2);
      const midY = Math.round((y1 + y2) / 2) - 6;
      return `<g>
        <path d="M ${x1} ${y1} C ${x1 + dx} ${y1}, ${x2 - dx} ${y2}, ${x2} ${y2}" fill="none" stroke="${stroke}" stroke-width="2" stroke-opacity="0.65"${dash} marker-end="url(#kmArrow)" />
        ${e.label ? `<text x="${midX}" y="${midY}" text-anchor="middle" font-family="-apple-system, Inter, sans-serif" font-size="10.5" font-weight="600" fill="${theme.mutedInkHex}">${escapeXml(e.label)}</text>` : ""}
      </g>`;
    })
    .join("\n  ");

  const masteryRingColor = (st?: TutorialProblemMasteryStatus) => {
    if (st === "mastered") return "#16A34A";
    if (st === "revisit") return "#D97706";
    if (st === "stuck") return "#DC2626";
    return null;
  };

  const nodesSvg = layout.nodes
    .map(n => {
      const mColor = showMastery ? masteryRingColor(n.mastery?.status) : null;
      const borderCol = mColor || n.colorHex;
      const summary = n.shortSummary.slice(0, 62) + (n.shortSummary.length > 62 ? "…" : "");
      return `<g>
        <rect x="${n.x}" y="${n.y}" width="${n.w}" height="${n.h}" rx="14" fill="${theme.surfaceBgHex}" stroke="${borderCol}" stroke-width="${mColor ? 2.6 : 1.8}" />
        <rect x="${n.x}" y="${n.y}" width="7" height="${n.h}" rx="3.5" fill="${n.colorHex}" />
        <text x="${n.x + 18}" y="${n.y + 30}" font-family="-apple-system, Inter, sans-serif" font-size="13.5" font-weight="700" fill="${theme.inkHex}">${escapeXml(n.label.slice(0, 28))}</text>
        <text x="${n.x + 18}" y="${n.y + 52}" font-family="-apple-system, Inter, sans-serif" font-size="11" fill="${theme.mutedInkHex}">${escapeXml(summary.slice(0, 34))}</text>
        <text x="${n.x + 18}" y="${n.y + 70}" font-family="-apple-system, Inter, sans-serif" font-size="11" fill="${theme.mutedInkHex}">${escapeXml(summary.slice(34, 68))}</text>
      </g>`;
    })
    .join("\n  ");

  return `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ${layout.width} ${layout.height}" width="${layout.width}" height="${layout.height}">
  <defs>
    <marker id="kmArrow" viewBox="0 0 10 10" refX="8" refY="5" markerWidth="7" markerHeight="7" orient="auto-start-reverse">
      <path d="M 0 1 L 10 5 L 0 9 z" fill="${theme.mutedInkHex}" />
    </marker>
  </defs>
  <rect width="${layout.width}" height="${layout.height}" fill="${theme.canvasBgHex}" />
  <text x="36" y="42" font-family="${escapeXml(theme.displayFont)}, Georgia, serif" font-size="22" font-weight="800" fill="${theme.inkHex}">${escapeXml(spec.title)}</text>
  <text x="36" y="64" font-family="-apple-system, Inter, sans-serif" font-size="12.5" fill="${theme.mutedInkHex}">${escapeXml(spec.subtitle)}</text>
  ${edgesSvg}
  ${nodesSvg}
</svg>`;
}

export function renderKnowledgeMapThumbnailSvg(spec: KnowledgeMapSpec, theme: VisualThemeDefinition): string {
  const accent = theme.accentHex;
  const sec = theme.secondaryHex;
  const title = (spec.title || "Knowledge Map").slice(0, 38);
  return `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 640 360" width="640" height="360">
  <rect width="640" height="360" fill="${theme.canvasBgHex}" />
  <rect x="0" y="0" width="640" height="6" fill="${accent}" />
  <g opacity="0.88" stroke="${theme.mutedInkHex}" stroke-width="2" fill="none">
    <path d="M 164 166 C 224 166, 224 114, 286 114" />
    <path d="M 164 166 C 224 166, 224 220, 286 220" />
    <path d="M 412 114 C 454 114, 454 152, 488 152" />
    <path d="M 412 220 C 454 220, 454 182, 488 182" />
  </g>
  <rect x="44" y="138" width="120" height="56" rx="12" fill="${theme.surfaceBgHex}" stroke="${accent}" stroke-width="2.2" />
  <rect x="286" y="86" width="126" height="56" rx="12" fill="${theme.surfaceBgHex}" stroke="${sec}" stroke-width="2" />
  <rect x="286" y="192" width="126" height="56" rx="12" fill="${theme.surfaceBgHex}" stroke="${accent}" stroke-width="2" />
  <rect x="488" y="138" width="112" height="56" rx="12" fill="${theme.surfaceBgHex}" stroke="${sec}" stroke-width="2" />
  <text x="104" y="170" text-anchor="middle" font-family="-apple-system, Inter, sans-serif" font-size="11" font-weight="700" fill="${theme.inkHex}">Foundations</text>
  <text x="349" y="118" text-anchor="middle" font-family="-apple-system, Inter, sans-serif" font-size="11" font-weight="700" fill="${theme.inkHex}">Concepts</text>
  <text x="349" y="224" text-anchor="middle" font-family="-apple-system, Inter, sans-serif" font-size="11" font-weight="700" fill="${theme.inkHex}">Evidence</text>
  <text x="544" y="170" text-anchor="middle" font-family="-apple-system, Inter, sans-serif" font-size="11" font-weight="700" fill="${theme.inkHex}">Synthesis</text>
  <text x="44" y="48" font-family="ui-monospace, monospace" font-size="11" font-weight="800" letter-spacing="1.4" fill="${accent}">KNOWLEDGE MAP · ${spec.nodes.length} NODES</text>
  <text x="44" y="314" font-family="${escapeXml(theme.displayFont)}, Georgia, serif" font-size="22" font-weight="700" fill="${theme.inkHex}">${escapeXml(title)}</text>
  <text x="44" y="338" font-family="-apple-system, Inter, sans-serif" font-size="12" fill="${theme.mutedInkHex}">${spec.edges.length} links · ${spec.clusters.length} clusters · ${spec.mode === "concept_prerequisite" ? "Prerequisite Graph" : "Causal Map"}</text>
</svg>`;
}

export function renderKnowledgeMapHtml(opts: {
  spec: KnowledgeMapSpec;
  layout: KnowledgeMapLayout;
  theme: VisualThemeDefinition;
}): string {
  const { spec, layout, theme } = opts;
  const dataJson = JSON.stringify({
    title: spec.title,
    subtitle: spec.subtitle,
    mode: spec.mode,
    width: layout.width,
    height: layout.height,
    clusters: layout.clusters,
    nodes: layout.nodes,
    edges: layout.edges,
  }).replace(/</g, "\\u003c");

  return `<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8" />
<meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1, user-scalable=no" />
<title>${escapeHtml(spec.title)} — Knowledge Map</title>
<style>
:root {
  --bg: ${theme.canvasBgHex};
  --surf: ${theme.surfaceBgHex};
  --ink: ${theme.inkHex};
  --muted: ${theme.mutedInkHex};
  --accent: ${theme.accentHex};
  --border: ${theme.isDark ? "rgba(255,255,255,0.14)" : "rgba(15,23,42,0.12)"};
}
* { box-sizing: border-box; }
html, body { margin: 0; padding: 0; height: 100%; background: var(--bg); color: var(--ink); font-family: -apple-system, BlinkMacSystemFont, "Inter", sans-serif; overflow: hidden; }
.km-shell { display: flex; flex-direction: column; height: 100dvh; }
.km-bar { display: flex; flex-wrap: wrap; align-items: center; gap: 8px; padding: 10px 14px; background: var(--surf); border-bottom: 1px solid var(--border); z-index: 10; }
.km-title { font-weight: 800; font-size: 14px; margin-right: auto; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; max-width: 45vw; }
.km-btn { appearance: none; border: 1px solid var(--border); background: transparent; color: var(--ink); border-radius: 999px; padding: 5px 11px; font-size: 12px; font-weight: 700; cursor: pointer; }
.km-btn.active { background: var(--accent); color: #fff; border-color: var(--accent); }
.km-search { border: 1px solid var(--border); background: var(--bg); color: var(--ink); border-radius: 999px; padding: 5px 11px; font-size: 12px; width: 140px; }
.km-clusters { display: flex; gap: 6px; padding: 7px 14px; overflow-x: auto; background: var(--surf); border-bottom: 1px solid var(--border); }
.km-chip { appearance: none; border: 1px solid var(--border); background: var(--bg); color: var(--ink); border-radius: 999px; padding: 4px 10px; font-size: 11px; font-weight: 700; cursor: pointer; display: inline-flex; align-items: center; gap: 6px; flex: 0 0 auto; }
.km-chip.dim { opacity: 0.4; }
.km-dot { width: 8px; height: 8px; border-radius: 50%; display: inline-block; }
.km-stage { flex: 1 1 auto; position: relative; overflow: hidden; touch-action: none; cursor: grab; }
.km-stage:active { cursor: grabbing; }
.km-svg { width: 100%; height: 100%; display: block; }
.km-node { cursor: pointer; transition: opacity 0.16s ease; }
.km-node.dim { opacity: 0.22; }
.km-edge { transition: opacity 0.16s ease; }
.km-edge.dim { opacity: 0.12; }
.km-inspector { position: absolute; right: 14px; bottom: 14px; width: min(360px, calc(100vw - 28px)); max-height: 46dvh; overflow-y: auto; background: var(--surf); border: 1.5px solid var(--border); border-radius: 14px; padding: 14px; box-shadow: 0 18px 42px rgba(0,0,0,0.22); display: none; z-index: 20; }
.km-inspector.open { display: block; }
.km-ins-head { display: flex; justify-content: space-between; align-items: start; gap: 8px; }
.km-ins-title { margin: 0; font-size: 15px; font-weight: 800; }
.km-ins-badge { font-size: 10px; font-weight: 800; text-transform: uppercase; letter-spacing: 0.08em; padding: 2px 7px; border-radius: 999px; background: rgba(15,118,110,0.14); color: var(--accent); display: inline-block; margin-bottom: 5px; }
.km-ins-body { font-size: 13px; line-height: 1.45; color: var(--muted); margin: 8px 0; }
.km-excerpt { font-size: 12px; line-height: 1.4; padding: 8px 10px; border-left: 3px solid var(--accent); background: var(--bg); border-radius: 0 8px 8px 0; margin: 6px 0; }
.km-refs { font-size: 11px; color: var(--muted); margin-top: 6px; }
</style>
</head>
<body>
<div class="km-shell">
  <header class="km-bar">
    <div class="km-title">${escapeHtml(spec.title)}</div>
    <input class="km-search" id="kmSearch" type="search" placeholder="Filter nodes…" />
    <button type="button" class="km-btn" id="btnMastery">Mastery</button>
    <button type="button" class="km-btn" id="btnZoomOut">−</button>
    <button type="button" class="km-btn" id="btnZoomIn">+</button>
    <button type="button" class="km-btn" id="btnReset">Fit</button>
  </header>
  <div class="km-clusters" id="kmClusters"></div>
  <div class="km-stage" id="kmStage">
    <svg class="km-svg" id="kmSvg" xmlns="http://www.w3.org/2000/svg"></svg>
    <aside class="km-inspector" id="kmInspector">
      <div class="km-ins-head">
        <div>
          <span class="km-ins-badge" id="insBadge">CONCEPT</span>
          <h3 class="km-ins-title" id="insTitle"></h3>
        </div>
        <button type="button" class="km-btn" id="insClose">✕</button>
      </div>
      <p class="km-ins-body" id="insSummary"></p>
      <div id="insExcerpts"></div>
      <div class="km-refs" id="insRefs"></div>
    </aside>
  </div>
</div>
<script nonce="${KMAP_CSP_NONCE_TOKEN}">
(function () {
  var DATA = ${dataJson};
  var NS = 'http://www.w3.org/2000/svg';
  var svg = document.getElementById('kmSvg');
  var stage = document.getElementById('kmStage');
  var clustersBar = document.getElementById('kmClusters');
  var inspector = document.getElementById('kmInspector');
  var searchInput = document.getElementById('kmSearch');
  var btnMastery = document.getElementById('btnMastery');

  var hiddenClusters = {};
  var masteryMode = false;
  var selectedId = null;
  var filterTerm = '';
  var tx = 20, ty = 20, scale = 0.85;
  var dragging = false, startX = 0, startY = 0;

  var rootG = null;
  var nodeById = {};
  DATA.nodes.forEach(function (n) { nodeById[n.id] = n; });

  function el(tag, attrs, text) {
    var e = document.createElementNS(NS, tag);
    if (attrs) Object.keys(attrs).forEach(function (k) { e.setAttribute(k, String(attrs[k])); });
    if (text !== undefined) e.textContent = text;
    return e;
  }

  function applyTransform() {
    if (rootG) rootG.setAttribute('transform', 'translate(' + tx + ',' + ty + ') scale(' + scale + ')');
  }

  function fitView() {
    var rect = stage.getBoundingClientRect();
    var sx = (rect.width - 24) / Math.max(1, DATA.width);
    var sy = (rect.height - 24) / Math.max(1, DATA.height);
    scale = Math.max(0.35, Math.min(1.15, Math.min(sx, sy)));
    tx = Math.round((rect.width - DATA.width * scale) / 2);
    ty = Math.round((rect.height - DATA.height * scale) / 2);
    applyTransform();
  }

  function masteryColor(m) {
    if (!m) return null;
    if (m.status === 'mastered') return '#16A34A';
    if (m.status === 'revisit') return '#D97706';
    if (m.status === 'stuck') return '#DC2626';
    return null;
  }

  function notifyHost(node) {
    try {
      if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.meekerKnowledgeNodeSelected) {
        window.webkit.messageHandlers.meekerKnowledgeNodeSelected.postMessage({
          nodeId: node ? node.id : '',
          label: node ? node.label : '',
          summary: node ? node.shortSummary : '',
          clusterId: node ? node.clusterId : '',
          masteryStatus: node && node.mastery ? node.mastery.status : 'unreviewed'
        });
      }
    } catch (e) {}
  }

  function showInspector(node) {
    selectedId = node ? node.id : null;
    notifyHost(node);
    if (!node) {
      inspector.classList.remove('open');
      renderGraph();
      return;
    }
    document.getElementById('insBadge').textContent = (node.mastery && node.mastery.status !== 'unreviewed')
      ? (node.importance.toUpperCase() + ' · ' + node.mastery.status.toUpperCase())
      : node.importance.toUpperCase();
    document.getElementById('insTitle').textContent = node.label;
    document.getElementById('insSummary').textContent = node.shortSummary;
    var exWrap = document.getElementById('insExcerpts');
    exWrap.textContent = '';
    (node.excerpts || []).forEach(function (ex) {
      var d = document.createElement('div');
      d.className = 'km-excerpt';
      d.textContent = ex;
      exWrap.appendChild(d);
    });
    var refs = (node.sourceRefs || []);
    document.getElementById('insRefs').textContent = refs.length ? ('Sources: ' + refs.join(' · ')) : '';
    inspector.classList.add('open');
    renderGraph();
  }

  function renderClusterChips() {
    clustersBar.textContent = '';
    DATA.clusters.forEach(function (c) {
      var btn = document.createElement('button');
      btn.type = 'button';
      btn.className = 'km-chip' + (hiddenClusters[c.id] ? ' dim' : '');
      var dot = document.createElement('span');
      dot.className = 'km-dot';
      dot.style.background = c.colorHex;
      btn.appendChild(dot);
      btn.appendChild(document.createTextNode(c.label));
      btn.addEventListener('click', function () {
        hiddenClusters[c.id] = !hiddenClusters[c.id];
        renderClusterChips();
        renderGraph();
      });
      clustersBar.appendChild(btn);
    });
  }

  function renderGraph() {
    while (svg.firstChild) svg.removeChild(svg.firstChild);
    var defs = el('defs');
    var marker = el('marker', { id: 'arr', viewBox: '0 0 10 10', refX: 8, refY: 5, markerWidth: 7, markerHeight: 7, orient: 'auto-start-reverse' });
    marker.appendChild(el('path', { d: 'M 0 1 L 10 5 L 0 9 z', fill: '${theme.mutedInkHex}' }));
    defs.appendChild(marker);
    svg.appendChild(defs);

    rootG = el('g');
    svg.appendChild(rootG);

    var term = filterTerm.trim().toLowerCase();
    var connectedToSelected = {};
    if (selectedId) {
      connectedToSelected[selectedId] = true;
      DATA.edges.forEach(function (e) {
        if (e.from === selectedId || e.to === selectedId) {
          connectedToSelected[e.from] = true;
          connectedToSelected[e.to] = true;
        }
      });
    }

    DATA.edges.forEach(function (e) {
      var a = nodeById[e.from], b = nodeById[e.to];
      if (!a || !b || hiddenClusters[a.clusterId] || hiddenClusters[b.clusterId]) return;
      var x1 = a.x + a.w, y1 = a.y + a.h / 2;
      var x2 = b.x, y2 = b.y + b.h / 2;
      var dx = Math.max(40, Math.abs(x2 - x1) * 0.48);
      var dim = selectedId && !(e.from === selectedId || e.to === selectedId);
      var g = el('g', { class: 'km-edge' + (dim ? ' dim' : '') });
      g.appendChild(el('path', {
        d: 'M ' + x1 + ' ' + y1 + ' C ' + (x1 + dx) + ' ' + y1 + ', ' + (x2 - dx) + ' ' + y2 + ', ' + x2 + ' ' + y2,
        fill: 'none',
        stroke: e.relation === 'contradicts' ? '#DC2626' : '${theme.mutedInkHex}',
        'stroke-width': selectedId && !dim ? 2.6 : 1.9,
        'stroke-opacity': 0.72,
        'marker-end': 'url(#arr)'
      }));
      if (e.label) {
        g.appendChild(el('text', {
          x: Math.round((x1 + x2) / 2),
          y: Math.round((y1 + y2) / 2) - 6,
          'text-anchor': 'middle',
          'font-size': 10.5,
          'font-weight': 600,
          fill: '${theme.mutedInkHex}'
        }, e.label));
      }
      rootG.appendChild(g);
    });

    DATA.nodes.forEach(function (n) {
      if (hiddenClusters[n.clusterId]) return;
      var matchesFilter = !term || n.label.toLowerCase().indexOf(term) !== -1 || n.shortSummary.toLowerCase().indexOf(term) !== -1;
      var dim = !matchesFilter || (selectedId && !connectedToSelected[n.id]);
      var mCol = masteryMode ? masteryColor(n.mastery) : null;
      var stroke = (selectedId === n.id) ? '${theme.accentHex}' : (mCol || n.colorHex);
      var g = el('g', { class: 'km-node' + (dim ? ' dim' : '') });
      g.appendChild(el('rect', {
        x: n.x, y: n.y, width: n.w, height: n.h, rx: 14,
        fill: '${theme.surfaceBgHex}',
        stroke: stroke,
        'stroke-width': (selectedId === n.id || mCol) ? 3 : 1.8
      }));
      g.appendChild(el('rect', { x: n.x, y: n.y, width: 7, height: n.h, rx: 3.5, fill: mCol || n.colorHex }));
      g.appendChild(el('text', { x: n.x + 18, y: n.y + 30, 'font-size': 13.5, 'font-weight': 700, fill: '${theme.inkHex}' }, n.label.slice(0, 28)));
      var s1 = n.shortSummary.slice(0, 34);
      var s2 = n.shortSummary.slice(34, 68) + (n.shortSummary.length > 68 ? '…' : '');
      g.appendChild(el('text', { x: n.x + 18, y: n.y + 52, 'font-size': 11, fill: '${theme.mutedInkHex}' }, s1));
      g.appendChild(el('text', { x: n.x + 18, y: n.y + 70, 'font-size': 11, fill: '${theme.mutedInkHex}' }, s2));
      g.addEventListener('click', function (ev) { ev.stopPropagation(); showInspector(n); });
      rootG.appendChild(g);
    });
    applyTransform();
  }

  stage.addEventListener('pointerdown', function (e) { dragging = true; startX = e.clientX - tx; startY = e.clientY - ty; });
  window.addEventListener('pointermove', function (e) { if (!dragging) return; tx = e.clientX - startX; ty = e.clientY - startY; applyTransform(); });
  window.addEventListener('pointerup', function () { dragging = false; });
  stage.addEventListener('wheel', function (e) {
    e.preventDefault();
    var factor = e.deltaY < 0 ? 1.1 : 0.9;
    scale = Math.max(0.28, Math.min(2.2, scale * factor));
    applyTransform();
  }, { passive: false });
  stage.addEventListener('click', function () { if (selectedId) showInspector(null); });

  document.getElementById('btnZoomIn').addEventListener('click', function () { scale = Math.min(2.2, scale * 1.18); applyTransform(); });
  document.getElementById('btnZoomOut').addEventListener('click', function () { scale = Math.max(0.28, scale * 0.85); applyTransform(); });
  document.getElementById('btnReset').addEventListener('click', fitView);
  document.getElementById('insClose').addEventListener('click', function () { showInspector(null); });
  btnMastery.addEventListener('click', function () {
    masteryMode = !masteryMode;
    btnMastery.classList.toggle('active', masteryMode);
    renderGraph();
  });
  searchInput.addEventListener('input', function () { filterTerm = searchInput.value || ''; renderGraph(); });

  renderClusterChips();
  renderGraph();
  fitView();
})();
</script>
</body>
</html>`;
}

// ---- 5. Grounded Gemini Authoring & Async Studio Pipeline ------------------

async function authorKnowledgeMapWithGemini(
  report: WhitePaperReport,
  mode: KnowledgeMapMode,
  instructions?: string,
): Promise<KnowledgeMapSpec> {
  const fallback = buildFallbackKnowledgeMapSpec(report, mode);
  try {
    const ai = createGenAIClient();
    const ctx = buildProjectKnowledgeContext(report);
    const corpus = [ctx.existingReportBlock, ctx.userSourcesBlock, ctx.sourceCatalogBlock]
      .filter(Boolean)
      .join("\n\n")
      .slice(0, 60_000);

    const prompt = [
      `Build a strictly grounded ${mode === "concept_prerequisite" ? "Concept & Prerequisite Dependency Graph" : "Causal & Argument Evidence Map"} from this project material.`,
      instructions ? `User focus: ${instructions}` : "",
      `Return ONLY valid JSON matching:`,
      `{
  "title": "Concise Map Title",
  "subtitle": "One-sentence orientation",
  "mode": "${mode}",
  "clusters": [{ "id": "c1", "label": "Cluster Name", "colorHex": "#0F766E" }],
  "nodes": [{
    "id": "n1",
    "label": "Short Concept Title (<=45 chars)",
    "shortSummary": "Crisp 1-2 sentence synthesis grounded strictly in sources.",
    "clusterId": "c1",
    "importance": "core | supporting | evidence",
    "sourceRefs": ["Source title or domain"],
    "excerpts": ["Exact supporting quote or figure from the material"],
    "linkedProblemIds": []
  }],
  "edges": [{
    "id": "e1",
    "from": "n1",
    "to": "n2",
    "relation": "prerequisite | causes | supports | contradicts | example_of",
    "label": "2-3 word link verb"
  }]
}`,
      `RULES: 10 to 18 nodes, 3 to 5 clusters, 12 to 26 directed edges (acyclic for prerequisite graphs). Zero fabricated facts.`,
      `PROJECT MATERIAL:\n${corpus}`,
    ].filter(Boolean).join("\n\n");

    for (const model of [WHITEPAPER_AUTHOR_MODEL, WHITEPAPER_FAST_MODEL]) {
      try {
        const res = await ai.models.generateContent({
          model,
          contents: prompt,
          config: {
            responseMimeType: "application/json",
            thinkingConfig: { thinkingLevel: model === WHITEPAPER_FAST_MODEL ? ThinkingLevel.LOW : ThinkingLevel.MEDIUM },
            maxOutputTokens: 16_384,
          },
        });
        const parsed = JSON.parse(cleanJsonString(res.text || ""));
        const normalized = normalizeKnowledgeMapSpec(parsed, fallback);
        if (normalized.nodes.length >= 4) return normalized;
      } catch (err: any) {
        console.warn(`[knowledge-map-studio] Model ${model} failed:`, String(err?.message || err).slice(0, 140));
      }
    }
  } catch (err: any) {
    console.warn("[knowledge-map-studio] Falling back to deterministic graph:", String(err?.message || err).slice(0, 140));
  }
  return fallback;
}

export async function startKnowledgeMapJob(opts: {
  store: DataStore;
  userId: string;
  reportId: string;
  mode?: KnowledgeMapMode;
  style?: ReportStyle;
  visualTheme?: string;
  instructions?: string;
}): Promise<WhitePaperReport> {
  const { store, userId, reportId } = opts;
  const report = await store.getWhitePaperReport(userId, reportId);
  if (!report) throw new Error("Project report not found");
  const mode = opts.mode ? normalizeKnowledgeMapMode(opts.mode) : inferKnowledgeMapMode(report);
  const style = normalizeReportStyle(opts.style || report.style);
  const theme = resolveVisualTheme(opts.visualTheme, style);
  const instructions = opts.instructions?.trim().slice(0, 1200) || undefined;

  const jobKey = `${userId}::${reportId}::knowledge_map`;
  if (activeKnowledgeMapJobs.has(jobKey)) return report;

  const now = new Date().toISOString();
  const queued = (await store.updateWhitePaperReport(userId, reportId, latest => ({
    ...latest,
    knowledgeMapStatus: "queued",
    knowledgeMapProgress: 6,
    knowledgeMapStage: `Mapping ${mode === "concept_prerequisite" ? "prerequisite concepts" : "causal evidence"}…`,
    knowledgeMapMode: mode,
    knowledgeMapThemeId: theme.id,
    knowledgeMapError: undefined,
    updatedAt: now,
  }))) || report;
  emitUserSyncEvent(userId, { type: "report_update", report: queued });

  if (queued.actionItemId) {
    const updated = await store.updateActionItem(userId, queued.actionItemId, {
      knowledgeMapStatus: "queued",
      knowledgeMapProgress: 6,
    }).catch(() => null);
    if (updated) emitUserSyncEvent(userId, { type: "action_upsert", item: updated });
  }

  const job = runKnowledgeMapPipeline({
    store,
    userId,
    report: queued,
    mode,
    style,
    theme,
    instructions,
  })
    .catch(err => console.error("[knowledge-map-studio] Uncaught job failure:", err))
    .finally(() => activeKnowledgeMapJobs.delete(jobKey));

  activeKnowledgeMapJobs.set(jobKey, job);
  return queued;
}

async function runKnowledgeMapPipeline(opts: {
  store: DataStore;
  userId: string;
  report: WhitePaperReport;
  mode: KnowledgeMapMode;
  style: ReportStyle;
  theme: VisualThemeDefinition;
  instructions?: string;
}): Promise<void> {
  const { store, userId, mode, style, theme, instructions } = opts;
  let current = { ...opts.report };
  const reg = registerStudioJob({
    kind: "knowledge_map",
    userId,
    reportId: current.id,
    actionItemId: current.actionItemId || undefined,
    label: `Knowledge Map (${mode === "concept_prerequisite" ? "Prerequisite" : "Causal"})`,
  });

  const checkpoint = async (
    status: WhitePaperKnowledgeMapStatus,
    stage: string,
    progress: number,
    extra: Partial<WhitePaperReport> = {},
    actionExtra: Partial<ActionItemRecord> = {},
  ) => {
    reg.touch();
    const saved = await store.updateWhitePaperReport(userId, current.id, latest => ({
      ...latest,
      ...extra,
      knowledgeMapStatus: status,
      knowledgeMapStage: stage,
      knowledgeMapProgress: progress,
      updatedAt: new Date().toISOString(),
    }));
    if (saved) {
      current = saved;
    } else {
      current = await store.upsertWhitePaperReport({
        ...current,
        ...extra,
        knowledgeMapStatus: status,
        knowledgeMapStage: stage,
        knowledgeMapProgress: progress,
        updatedAt: new Date().toISOString(),
      });
    }
    emitUserSyncEvent(userId, { type: "report_update", report: current });
    if (current.actionItemId) {
      const updated = await store.updateActionItem(userId, current.actionItemId, {
        knowledgeMapStatus: status,
        knowledgeMapProgress: progress,
        ...actionExtra,
      }).catch(() => null);
      if (updated) emitUserSyncEvent(userId, { type: "action_upsert", item: updated });
    }
  };

  try {
    await checkpoint("extracting", "Extracting grounded concepts, prerequisites & citations…", 22);
    const spec = await authorKnowledgeMapWithGemini(current, mode, instructions);

    await checkpoint("layout", `Computing layout for ${spec.nodes.length} nodes & ${spec.edges.length} links…`, 56);
    const masteryList = await computeKnowledgeMapMasteryOverlay({ store, userId, report: current, spec });
    const masteryMap = new Map(masteryList.map(m => [m.nodeId, m]));
    const layout = computeKnowledgeMapLayout(spec, masteryMap);

    await checkpoint("rendering", "Rendering interactive canvas & vector SVG export…", 80);
    const variantId = `km_${crypto.randomBytes(5).toString("hex")}`;
    const specAssetId = `kmap-spec-${variantId}`;
    const svgAssetId = `kmap-svg-${variantId}`;
    const htmlAssetId = `kmap-html-${variantId}`;
    const thumbnailAssetId = `kmap-thumb-${variantId}`;
    const slug = slugifyTitle(spec.title || current.title);

    const svgText = renderKnowledgeMapSvg(spec, layout, theme, false);
    const htmlText = renderKnowledgeMapHtml({ spec, layout, theme });
    const thumbSvg = renderKnowledgeMapThumbnailSvg(spec, theme);

    await Promise.all([
      store.saveWhitePaperAssetBlob(userId, current.id, {
        assetId: specAssetId,
        fileName: `${slug}-map.json`,
        mimeType: "application/json",
        data: Buffer.from(JSON.stringify(spec), "utf8"),
      }),
      store.saveWhitePaperAssetBlob(userId, current.id, {
        assetId: svgAssetId,
        fileName: `${slug}-map.svg`,
        mimeType: "image/svg+xml",
        data: Buffer.from(svgText, "utf8"),
      }),
      store.saveWhitePaperAssetBlob(userId, current.id, {
        assetId: htmlAssetId,
        fileName: `${slug}-map.html`,
        mimeType: "text/html; charset=utf-8",
        data: Buffer.from(htmlText, "utf8"),
      }),
      store.saveWhitePaperAssetBlob(userId, current.id, {
        assetId: thumbnailAssetId,
        fileName: `${slug}-thumb.svg`,
        mimeType: "image/svg+xml",
        data: Buffer.from(thumbSvg, "utf8"),
      }),
    ]);

    const now = new Date().toISOString();
    const newVariant: KnowledgeMapVariant = {
      id: variantId,
      title: spec.title,
      subtitle: spec.subtitle,
      mode: spec.mode,
      style,
      visualThemeId: theme.id,
      visualThemeName: theme.name,
      nodeCount: spec.nodes.length,
      edgeCount: spec.edges.length,
      clusterCount: spec.clusters.length,
      specAssetId,
      svgAssetId,
      htmlAssetId,
      thumbnailAssetId,
      createdAt: now,
      updatedAt: now,
    };

    const existing = Array.isArray(current.knowledgeMapVariants) ? [...current.knowledgeMapVariants] : [];
    existing.push(newVariant);
    const evicted: KnowledgeMapVariant[] = [];
    while (existing.length > MAX_KNOWLEDGE_MAP_VARIANTS) {
      const drop = existing.shift();
      if (drop) evicted.push(drop);
    }
    if (evicted.length > 0) {
      await Promise.all(
        evicted.flatMap(v =>
          [v.specAssetId, v.svgAssetId, v.htmlAssetId, v.thumbnailAssetId]
            .filter(Boolean)
            .map(aid => store.deleteWhitePaperAssetBlob(userId, current.id, aid!).catch(() => {})),
        ),
      );
    }

    await checkpoint(
      "completed",
      `Knowledge Map ready · ${spec.nodes.length} nodes · ${spec.edges.length} links`,
      100,
      {
        knowledgeMapTitle: spec.title,
        knowledgeMapMode: spec.mode,
        knowledgeMapThemeId: theme.id,
        knowledgeMapNodeCount: spec.nodes.length,
        knowledgeMapEdgeCount: spec.edges.length,
        knowledgeMapThumbnailAssetId: thumbnailAssetId,
        knowledgeMapActiveVariantId: variantId,
        knowledgeMapVariants: existing,
        knowledgeMapError: undefined,
      },
      {
        knowledgeMapCount: existing.length,
        knowledgeMapNodeCount: spec.nodes.length,
      },
    );

    notifyUserJobCompletePush(store, userId, {
      title: "Knowledge Map Ready",
      body: `${spec.title} (${spec.nodes.length} nodes, ${spec.edges.length} links) is ready to explore.`,
      deepLink: `meeker://research?id=${encodeURIComponent(current.actionItemId || current.id)}`,
      threadId: "meeker-knowledge-map",
    }).catch(() => {});
  } catch (err: any) {
    const msg = String(err?.message || "Knowledge Map generation failed").slice(0, 260);
    console.warn(`[knowledge-map-studio] Failed for ${current.id}:`, msg);
    await checkpoint("failed", "Knowledge Map generation failed", 0, { knowledgeMapError: msg });
  } finally {
    reg.finish();
  }
}

export async function renderStoredKnowledgeMapHtml(opts: {
  store: DataStore;
  userId: string;
  report: WhitePaperReport;
  variantId?: string;
  cspNonce: string;
}): Promise<{ html: string; variant: KnowledgeMapVariant } | null> {
  const variant = getKnowledgeMapVariant(opts.report, opts.variantId);
  if (!variant) return null;
  const specBlob = await opts.store.getWhitePaperAssetBlob(opts.userId, opts.report.id, variant.specAssetId).catch(() => null);
  if (specBlob && specBlob.data.byteLength > 0) {
    try {
      const spec = JSON.parse(specBlob.data.toString("utf8")) as KnowledgeMapSpec;
      const masteryList = await computeKnowledgeMapMasteryOverlay({
        store: opts.store,
        userId: opts.userId,
        report: opts.report,
        spec,
      });
      const masteryMap = new Map(masteryList.map(m => [m.nodeId, m]));
      const layout = computeKnowledgeMapLayout(spec, masteryMap);
      const theme = resolveVisualTheme(variant.visualThemeId, variant.style);
      const html = injectKnowledgeMapNonce(renderKnowledgeMapHtml({ spec, layout, theme }), opts.cspNonce);
      return { html, variant };
    } catch {}
  }
  const htmlBlob = await opts.store.getWhitePaperAssetBlob(opts.userId, opts.report.id, variant.htmlAssetId).catch(() => null);
  if (!htmlBlob || !htmlBlob.data.byteLength) return null;
  return { html: injectKnowledgeMapNonce(htmlBlob.data.toString("utf8"), opts.cspNonce), variant };
}

export async function renderStoredKnowledgeMapSvg(opts: {
  store: DataStore;
  userId: string;
  report: WhitePaperReport;
  variantId?: string;
  includeMastery?: boolean;
}): Promise<{ svg: string; variant: KnowledgeMapVariant } | null> {
  const variant = getKnowledgeMapVariant(opts.report, opts.variantId);
  if (!variant) return null;
  if (opts.includeMastery) {
    const specBlob = await opts.store.getWhitePaperAssetBlob(opts.userId, opts.report.id, variant.specAssetId).catch(() => null);
    if (specBlob && specBlob.data.byteLength > 0) {
      try {
        const spec = JSON.parse(specBlob.data.toString("utf8")) as KnowledgeMapSpec;
        const masteryList = await computeKnowledgeMapMasteryOverlay({
          store: opts.store,
          userId: opts.userId,
          report: opts.report,
          spec,
        });
        const layout = computeKnowledgeMapLayout(spec, new Map(masteryList.map(m => [m.nodeId, m])));
        const theme = resolveVisualTheme(variant.visualThemeId, variant.style);
        return { svg: renderKnowledgeMapSvg(spec, layout, theme, true), variant };
      } catch {}
    }
  }
  const svgBlob = await opts.store.getWhitePaperAssetBlob(opts.userId, opts.report.id, variant.svgAssetId).catch(() => null);
  if (!svgBlob || !svgBlob.data.byteLength) return null;
  return { svg: svgBlob.data.toString("utf8"), variant };
}

export async function getStoredKnowledgeMapMastery(opts: {
  store: DataStore;
  userId: string;
  report: WhitePaperReport;
  variantId?: string;
}): Promise<{ variantId: string; mastery: KnowledgeMapNodeMastery[] } | null> {
  const variant = getKnowledgeMapVariant(opts.report, opts.variantId);
  if (!variant) return null;
  const specBlob = await opts.store.getWhitePaperAssetBlob(opts.userId, opts.report.id, variant.specAssetId).catch(() => null);
  if (!specBlob || !specBlob.data.byteLength) return { variantId: variant.id, mastery: [] };
  try {
    const spec = JSON.parse(specBlob.data.toString("utf8")) as KnowledgeMapSpec;
    const mastery = await computeKnowledgeMapMasteryOverlay({
      store: opts.store,
      userId: opts.userId,
      report: opts.report,
      spec,
    });
    return { variantId: variant.id, mastery };
  } catch {
    return { variantId: variant.id, mastery: [] };
  }
}

// ---- Offline Self-Check (`npx tsx src/services/knowledge-map-studio.ts`) ---

if (import.meta.url && process.argv[1] && fileURLToPath(import.meta.url) === process.argv[1]) {
  (async () => {
    const sampleReport: WhitePaperReport = {
      id: "wp_km_test",
      userId: "u_km",
      actionItemId: "act_km",
      query: "Organic Chemistry Reaction Mechanisms",
      title: "Organic Chemistry Reaction Mechanisms",
      subtitle: "Nucleophilic substitution & elimination roadmap",
      abstract: "SN1, SN2, E1, and E2 pathways depend on substrate structure, nucleophile strength, and solvent polarity.",
      markdown: "## Carbocation Stability\nTertiary carbocations stabilize SN1 and E1.\n\n## Nucleophile Strength\nStrong unhindered bases favor SN2.\n\n## Solvent Polarity\nPolar aprotic solvents accelerate SN2.\n\n## Stereochemistry\nSN2 causes Walden inversion.",
      sources: [{ title: "Clayden Organic Chemistry", uri: "https://example.org/clayden" }],
      assets: [],
      style: "editorial",
      engine: "test",
      status: "completed",
      stageLabel: "Complete",
      progressPercent: 100,
      wordCount: 60,
      estimatedReadMinutes: 1,
      tutorialVariants: [
        {
          id: "tut_1",
          title: "Orgo Drill",
          style: "editorial",
          visualThemeId: "editorial_magazine",
          visualThemeName: "Editorial",
          subject: "chemistry",
          coachingMode: "tutor",
          problemCount: 1,
          plotCount: 0,
          verifiedMath: true,
          pdfEngine: "html",
          pdfAssetId: "p",
          htmlAssetId: "h",
          jsonAssetId: "j",
          problemProgress: { prob_1: { status: "stuck", updatedAt: "2026-12-31T00:00:00Z" } },
          createdAt: "2026-12-31T00:00:00Z",
        },
      ],
      createdAt: "2026-12-31T00:00:00Z",
      updatedAt: "2026-12-31T00:00:00Z",
    };

    assert.equal(inferKnowledgeMapMode(sampleReport), "concept_prerequisite");
    const spec = buildFallbackKnowledgeMapSpec(sampleReport, "concept_prerequisite");
    spec.nodes[1].linkedProblemIds = ["prob_1"];
    assert.ok(spec.nodes.length >= 4 && spec.edges.length >= 3);

    const store = new InMemoryStore();
    await store.upsertWhitePaperReport(sampleReport);
    const mastery = await computeKnowledgeMapMasteryOverlay({ store, userId: "u_km", report: sampleReport, spec });
    assert.equal(mastery.find(m => m.nodeId === spec.nodes[1].id)?.status, "stuck");

    const layout = computeKnowledgeMapLayout(spec, new Map(mastery.map(m => [m.nodeId, m])));
    assert.ok(layout.width >= 960 && layout.height >= 620);
    assert.equal(layout.nodes.length, spec.nodes.length);

    const theme = resolveVisualTheme("editorial_magazine", "editorial");
    const svg = renderKnowledgeMapSvg(spec, layout, theme, true);
    assert.ok(svg.startsWith("<svg") && svg.includes("#DC2626"), "Mastery stuck status should highlight coral/red");

    const html = injectKnowledgeMapNonce(renderKnowledgeMapHtml({ spec, layout, theme }), "km_nonce_1");
    assert.ok(html.includes('nonce="km_nonce_1"') && !html.includes("eval("));

    // Scoped CSP nonce injection: user content containing the sentinel or fake script tag must stay untouched
    const sentinelPayload = `${KMAP_CSP_NONCE_TOKEN} <script nonce="${KMAP_CSP_NONCE_TOKEN}">`;
    const sentinelSpec: KnowledgeMapSpec = {
      ...spec,
      title: `Map ${sentinelPayload}`,
      nodes: spec.nodes.map((node, idx) =>
        idx === 0
          ? {
              ...node,
              label: `Node ${sentinelPayload}`,
              shortSummary: `Summary ${sentinelPayload}`,
              excerpts: [`Excerpt ${sentinelPayload}`],
            }
          : node,
      ),
    };
    const sentinelLayout = computeKnowledgeMapLayout(sentinelSpec);
    const sentinelRawHtml = renderKnowledgeMapHtml({ spec: sentinelSpec, layout: sentinelLayout, theme });
    const sentinelNonce = "km_live_nonce_1";
    const sentinelHtml = injectKnowledgeMapNonce(sentinelRawHtml, sentinelNonce);
    const expectedEscapedTitle = escapeHtml(sentinelSpec.title);

    assert.ok(sentinelHtml.includes(`<script nonce="${sentinelNonce}">`), "Trusted script tag should receive live nonce");
    assert.equal(sentinelHtml.split(sentinelNonce).length - 1, 1, "Live nonce must appear exactly once in rendered HTML");
    assert.equal(sentinelHtml.includes(`<script nonce="${KMAP_CSP_NONCE_TOKEN}">`), false, "Placeholder script tag must be replaced");
    assert.ok(sentinelHtml.includes(`<title>${expectedEscapedTitle} — Knowledge Map</title>`), "<title> must preserve sentinel and HTML-escape <");
    assert.ok(sentinelHtml.includes(`<div class="km-title">${expectedEscapedTitle}</div>`), "Visible DOM title must preserve sentinel and HTML-escape <");

    const dataMatch = sentinelHtml.match(/var DATA = (\{[^\r\n]*\});/);
    assert.ok(dataMatch, "Embedded DATA JSON must be present");
    assert.ok(dataMatch[1].includes(`\\u003cscript nonce=\\"${KMAP_CSP_NONCE_TOKEN}\\"`), "Embedded DATA JSON must keep < escaped as \\u003c and preserve sentinel");
    assert.ok(!dataMatch[1].includes(sentinelNonce), "Live CSP nonce must not leak into embedded DATA JSON");
    const parsedData = JSON.parse(dataMatch[1]) as { title: string; nodes: KnowledgeMapNode[] };
    assert.equal(parsedData.title, sentinelSpec.title);
    assert.equal(parsedData.nodes[0].label, sentinelSpec.nodes[0].label);
    assert.equal(parsedData.nodes[0].shortSummary, sentinelSpec.nodes[0].shortSummary);
    assert.equal(parsedData.nodes[0].excerpts[0], sentinelSpec.nodes[0].excerpts[0]);

    // Stored HTML fallback path (missing spec blob) and stored spec re-render path
    const fallbackVariant: KnowledgeMapVariant = {
      id: "km_fallback_test",
      title: sentinelSpec.title,
      subtitle: sentinelSpec.subtitle,
      mode: sentinelSpec.mode,
      style: "editorial",
      visualThemeId: theme.id,
      visualThemeName: theme.name,
      nodeCount: sentinelSpec.nodes.length,
      edgeCount: sentinelSpec.edges.length,
      clusterCount: sentinelSpec.clusters.length,
      specAssetId: "kmap-spec-fallback-test",
      svgAssetId: "kmap-svg-fallback-test",
      htmlAssetId: "kmap-html-fallback-test",
      createdAt: "2026-12-31T00:00:00Z",
      updatedAt: "2026-12-31T00:00:00Z",
    };
    const reportWithVariant: WhitePaperReport = {
      ...sampleReport,
      knowledgeMapActiveVariantId: fallbackVariant.id,
      knowledgeMapVariants: [fallbackVariant],
    };
    await store.saveWhitePaperAssetBlob("u_km", sampleReport.id, {
      assetId: fallbackVariant.htmlAssetId,
      fileName: "fallback-map.html",
      mimeType: "text/html; charset=utf-8",
      data: Buffer.from(sentinelRawHtml, "utf8"),
    });
    const storedFallback = await renderStoredKnowledgeMapHtml({
      store,
      userId: "u_km",
      report: reportWithVariant,
      cspNonce: sentinelNonce,
    });
    assert.ok(storedFallback, "Stored HTML fallback should return rendered HTML");
    assert.equal(storedFallback.html, sentinelHtml, "Stored HTML fallback must scope nonce injection identically to fresh render");

    await store.saveWhitePaperAssetBlob("u_km", sampleReport.id, {
      assetId: fallbackVariant.specAssetId,
      fileName: "spec-map.json",
      mimeType: "application/json",
      data: Buffer.from(JSON.stringify(sentinelSpec), "utf8"),
    });
    const storedFromSpec = await renderStoredKnowledgeMapHtml({
      store,
      userId: "u_km",
      report: reportWithVariant,
      cspNonce: sentinelNonce,
    });
    assert.ok(storedFromSpec, "Stored spec re-render should return rendered HTML");
    assert.ok(storedFromSpec.html.includes(`<script nonce="${sentinelNonce}">`));
    assert.equal(storedFromSpec.html.split(sentinelNonce).length - 1, 1);
    assert.ok(storedFromSpec.html.includes(`<title>${expectedEscapedTitle} — Knowledge Map</title>`));

    // Direct helper hardening: HTML attribute escaping, literal $& / $$ preservation, trailing tag targeting, placeholder-free pass-through
    const directTemplate = `<div>${KMAP_CSP_NONCE_TOKEN}</div><script nonce="${KMAP_CSP_NONCE_TOKEN}">console.log(1);</script>`;
    const escapedInjected = injectKnowledgeMapNonce(directTemplate, '" onclick="x');
    assert.equal(
      escapedInjected,
      `<div>${KMAP_CSP_NONCE_TOKEN}</div><script nonce="&quot; onclick=&quot;x">console.log(1);</script>`,
    );
    assert.ok(!escapedInjected.includes('nonce="" onclick="x"'), "Unescaped quote must not break out of nonce attribute");

    const dollarAmpInjected = injectKnowledgeMapNonce(directTemplate, "$&");
    assert.equal(
      dollarAmpInjected,
      `<div>${KMAP_CSP_NONCE_TOKEN}</div><script nonce="$&amp;">console.log(1);</script>`,
    );
    assert.equal(
      dollarAmpInjected.split(KMAP_CSP_NONCE_TOKEN).length - 1,
      1,
      "$& must not expand to the matched placeholder script tag",
    );

    const doubleDollarInjected = injectKnowledgeMapNonce(directTemplate, "$$");
    assert.equal(
      doubleDollarInjected,
      `<div>${KMAP_CSP_NONCE_TOKEN}</div><script nonce="$$">console.log(1);</script>`,
    );

    const trailingOnlyTemplate = `<script nonce="${KMAP_CSP_NONCE_TOKEN}">a</script><script nonce="${KMAP_CSP_NONCE_TOKEN}">b</script>`;
    assert.equal(
      injectKnowledgeMapNonce(trailingOnlyTemplate, "km_last"),
      `<script nonce="${KMAP_CSP_NONCE_TOKEN}">a</script><script nonce="km_last">b</script>`,
    );

    const bareSentinelHtml = `<!DOCTYPE html><html><body><p>${KMAP_CSP_NONCE_TOKEN}</p></body></html>`;
    assert.equal(injectKnowledgeMapNonce(bareSentinelHtml, "km_unused"), bareSentinelHtml);
    const plainHtml = "<!DOCTYPE html><html><body><p>No placeholder</p></body></html>";
    assert.equal(injectKnowledgeMapNonce(plainHtml, "km_unused"), plainHtml);

    const thumb = renderKnowledgeMapThumbnailSvg(spec, theme);
    assert.ok(thumb.startsWith("<svg") && thumb.includes("KNOWLEDGE MAP"));

    console.log("knowledge-map-studio self-check ✓ (topological/clustered layout, live mastery overlay, SVG export, nonce-CSP HTML5 canvas & thumbnail verified)");
  })().catch(err => {
    console.error(err);
    process.exit(1);
  });
}
