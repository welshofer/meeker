// Weighted Decision Matrix & Trade-Off Workbench Studio (`decision_matrix`)
//   - Synthesizes grounded multi-option comparison matrices with cited cells, dealbreakers,
//     open unknowns, and recommended next-step actions
//   - Deterministic weighted scorer + Sensitivity Flip Calculator (minimum criterion weight
//     shift that flips Rank #1 vs Rank #2)
//   - Printable 1-Page Tufte Decision Memo HTML/PDF, nonce-CSP interactive web workbench,
//     SVG cover thumbnail, and 1-tap Commit Actions to Today
// Self-check: npx tsx src/services/decision-matrix-studio.ts
import assert from "node:assert/strict";
import crypto from "node:crypto";
import { fileURLToPath } from "node:url";
import { ThinkingLevel } from "@google/genai";
import type {
  ActionItemRecord,
  DecisionCriterionDirection,
  DecisionMatrixVariant,
  ReportStyle,
  WhitePaperDecisionMatrixStatus,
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

export const MAX_DECISION_MATRIX_VARIANTS = 6;
export const DECISION_CSP_NONCE_TOKEN = "__MEEKER_DECISION_NONCE__";

export interface DecisionOption {
  id: string;
  name: string;
  tagline: string;
  summary: string;
  pros: string[];
  cons: string[];
}

export interface DecisionCriterion {
  id: string;
  name: string;
  weight: number; // 1..100
  direction: DecisionCriterionDirection;
  description?: string;
  isDealbreaker?: boolean;
}

export interface DecisionCell {
  optionId: string;
  criterionId: string;
  score: number; // normalized 0..10 (10 = best)
  displayValue: string;
  note: string;
  sourceRef?: string;
  confidence: "high" | "medium" | "low";
  passed?: boolean;
}

export interface DecisionMatrixSpec {
  title: string;
  subtitle: string;
  decisionQuestion: string;
  executiveSummary: string;
  options: DecisionOption[];
  criteria: DecisionCriterion[];
  cells: DecisionCell[];
  dealbreakers: string[];
  unknowns: string[];
  recommendedActions: string[];
}

export interface RankedDecisionOption {
  optionId: string;
  name: string;
  rank: number;
  weightedScore: number; // 0..100
  disqualified: boolean;
  disqualifiedBy: string[];
}

export interface DecisionSensitivityFlip {
  criterionId: string;
  criterionName: string;
  currentWeightPct: number;
  requiredWeightPct: number;
  deltaPct: number;
  challengerOptionId: string;
  challengerName: string;
  explanation: string;
}

export interface DecisionMatrixEvaluation {
  ranked: RankedDecisionOption[];
  winnerId: string | null;
  winnerName: string | null;
  runnerUpMargin: number;
  topFlip: DecisionSensitivityFlip | null;
}

const activeDecisionJobs = new Map<string, Promise<void>>();

function escapeHtml(s: unknown): string {
  return String(s ?? "")
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&#39;");
}

export function briefDecisionMatrixReportIdForItem(actionItemId: string): string {
  return `wp_dec_${safeSeg(actionItemId, "item")}`.slice(0, 64);
}

export function isDecisionMatrixJobInFlight(userId: string, reportId: string): boolean {
  return activeDecisionJobs.has(`${userId}::${reportId}::decision_matrix`);
}

export function getDecisionMatrixVariant(
  report: WhitePaperReport,
  requestedVariantId?: string,
): DecisionMatrixVariant | undefined {
  const variants = Array.isArray(report.decisionMatrixVariants) ? report.decisionMatrixVariants : [];
  if (variants.length === 0) return undefined;
  const clean = String(requestedVariantId || "").trim();
  if (clean) {
    const hit = variants.find(v => v.id === clean);
    if (hit) return hit;
  }
  if (report.decisionMatrixActiveVariantId) {
    const active = variants.find(v => v.id === report.decisionMatrixActiveVariantId);
    if (active) return active;
  }
  return variants[variants.length - 1];
}

export function injectDecisionMatrixNonce(html: string, nonce: string): string {
  const placeholderTag = `<script nonce="${DECISION_CSP_NONCE_TOKEN}">`;
  const idx = html.lastIndexOf(placeholderTag);
  if (idx === -1) return html;
  return `${html.slice(0, idx)}<script nonce="${escapeHtml(nonce)}">${html.slice(idx + placeholderTag.length)}`;
}

// ---- 1. Deterministic Weighted Scoring & Sensitivity Flip Calculator -------

export function evaluateDecisionMatrix(
  spec: DecisionMatrixSpec,
  weightOverrides?: Record<string, number>,
  activeDealbreakerIds?: Set<string>,
): DecisionMatrixEvaluation {
  const cellMap = new Map<string, DecisionCell>();
  for (const c of spec.cells) {
    cellMap.set(`${c.optionId}::${c.criterionId}`, c);
  }

  const weights = spec.criteria.map(c => {
    const raw = weightOverrides && typeof weightOverrides[c.id] === "number"
      ? weightOverrides[c.id]
      : c.weight;
    return Math.max(0, Math.min(100, Number.isFinite(raw) ? raw : c.weight));
  });
  const totalWeight = weights.reduce((s, w) => s + w, 0) || 1;
  const normWeights = weights.map(w => w / totalWeight);

  const dealbreakers = activeDealbreakerIds ?? new Set(spec.criteria.filter(c => c.isDealbreaker).map(c => c.id));

  const scored = spec.options.map(opt => {
    let weightedSum = 0;
    const disqualifiedBy: string[] = [];
    spec.criteria.forEach((crit, idx) => {
      const cell = cellMap.get(`${opt.id}::${crit.id}`);
      const s = cell ? Math.max(0, Math.min(10, cell.score)) : 5;
      weightedSum += (s * 10) * normWeights[idx];
      if (dealbreakers.has(crit.id)) {
        const failedPass = crit.direction === "pass_fail" && cell?.passed === false;
        const failedMin = cell ? cell.score < 4 : false;
        if (failedPass || failedMin) disqualifiedBy.push(crit.name);
      }
    });
    return {
      optionId: opt.id,
      name: opt.name,
      weightedScore: Math.round(weightedSum * 10) / 10,
      disqualified: disqualifiedBy.length > 0,
      disqualifiedBy,
    };
  });

  scored.sort((a, b) => {
    if (a.disqualified !== b.disqualified) return a.disqualified ? 1 : -1;
    if (b.weightedScore !== a.weightedScore) return b.weightedScore - a.weightedScore;
    return a.name.localeCompare(b.name);
  });

  const ranked: RankedDecisionOption[] = scored.map((r, i) => ({ ...r, rank: i + 1 }));
  const eligible = ranked.filter(r => !r.disqualified);
  const top1 = eligible[0] || ranked[0] || null;
  const top2 = eligible[1] || ranked[1] || null;
  const runnerUpMargin = top1 && top2 ? Math.round((top1.weightedScore - top2.weightedScore) * 10) / 10 : 0;

  // Sensitivity Flip Calculator: find minimum criterion weight shift that flips #1 and #2
  let topFlip: DecisionSensitivityFlip | null = null;
  if (top1 && top2 && spec.criteria.length >= 2) {
    const candidates: DecisionSensitivityFlip[] = [];
    for (let i = 0; i < spec.criteria.length; i++) {
      const crit = spec.criteria[i];
      const curPct = Math.round(normWeights[i] * 100);
      const s1 = (cellMap.get(`${top1.optionId}::${crit.id}`)?.score ?? 5) * 10;
      const s2 = (cellMap.get(`${top2.optionId}::${crit.id}`)?.score ?? 5) * 10;
      if (s2 <= s1 + 0.5) continue; // increasing this criterion cannot help runner-up overtake winner
      // Binary search weight share w in [normWeights[i], 0.95] scaling other weights proportionally
      let lo = normWeights[i];
      let hi = 0.95;
      let flippedAt: number | null = null;
      const evalDiff = (w: number): number => {
        const restScale = (1 - w) / Math.max(1e-6, 1 - normWeights[i]);
        let sc1 = 0;
        let sc2 = 0;
        for (let k = 0; k < spec.criteria.length; k++) {
          const wk = k === i ? w : normWeights[k] * restScale;
          const ck = spec.criteria[k].id;
          sc1 += ((cellMap.get(`${top1.optionId}::${ck}`)?.score ?? 5) * 10) * wk;
          sc2 += ((cellMap.get(`${top2.optionId}::${ck}`)?.score ?? 5) * 10) * wk;
        }
        return sc2 - sc1;
      };
      if (evalDiff(hi) > 0) {
        for (let step = 0; step < 18; step++) {
          const mid = (lo + hi) / 2;
          if (evalDiff(mid) > 0) {
            flippedAt = mid;
            hi = mid;
          } else {
            lo = mid;
          }
        }
      }
      if (flippedAt !== null) {
        const reqPct = Math.min(95, Math.ceil(flippedAt * 100));
        const deltaPct = Math.max(1, reqPct - curPct);
        candidates.push({
          criterionId: crit.id,
          criterionName: crit.name,
          currentWeightPct: curPct,
          requiredWeightPct: reqPct,
          deltaPct,
          challengerOptionId: top2.optionId,
          challengerName: top2.name,
          explanation: `Raising "${crit.name}" weight from ${curPct}% to ${reqPct}% (+${deltaPct} pts) flips Rank #1 from ${top1.name} to ${top2.name}.`,
        });
      }
    }
    candidates.sort((a, b) => a.deltaPct - b.deltaPct);
    topFlip = candidates[0] || null;
  }

  return {
    ranked,
    winnerId: top1?.optionId || null,
    winnerName: top1?.name || null,
    runnerUpMargin,
    topFlip,
  };
}

// ---- 2. Fallback & Normalization -------------------------------------------

export function buildFallbackDecisionMatrixSpec(
  report: Pick<WhitePaperReport, "title" | "subtitle" | "abstract" | "markdown" | "sources">,
): DecisionMatrixSpec {
  const title = report.title || "Strategic Decision Matrix";
  const srcRef = report.sources?.[0]?.title || "Project Sources";
  const options: DecisionOption[] = [
    {
      id: "opt_a",
      name: "Option A — Phased Core Rollout",
      tagline: "Balanced cost, risk & time-to-value",
      summary: "Incremental implementation grounded in proven project benchmarks.",
      pros: ["Lower upfront capital exposure", "Fastest validation loop"],
      cons: ["Moderate ceiling on peak scale"],
    },
    {
      id: "opt_b",
      name: "Option B — Full Platform Build",
      tagline: "Highest long-term capability & control",
      summary: "Comprehensive build optimizing maximum differentiation and scalability.",
      pros: ["Maximum performance headroom", "Full long-term ownership"],
      cons: ["Higher upfront cost and execution complexity"],
    },
    {
      id: "opt_c",
      name: "Option C — Managed Partner Hybrid",
      tagline: "Lowest operational burden",
      summary: "Pairs core internal workflows with managed external infrastructure.",
      pros: ["Rapid launch with small team", "Predictable SLA coverage"],
      cons: ["Ongoing vendor dependency"],
    },
  ];
  const criteria: DecisionCriterion[] = [
    { id: "c_cost", name: "Total Cost Efficiency", weight: 30, direction: "lower_better", description: "3-year TCO and capital efficiency" },
    { id: "c_speed", name: "Time to Impact", weight: 25, direction: "higher_better", description: "Speed from approval to measurable output" },
    { id: "c_perf", name: "Capability & Scale", weight: 25, direction: "higher_better", description: "Long-term ceiling and quality" },
    { id: "c_risk", name: "Operational Risk & Compliance", weight: 20, direction: "pass_fail", description: "Security, reliability, and governance readiness", isDealbreaker: true },
  ];
  const scores: Record<string, Record<string, [number, string, string]>> = {
    opt_a: {
      c_cost: [8.4, "Moderate TCO", "Staged spend aligns with milestones"],
      c_speed: [8.6, "4–6 weeks", "Immediate pilot deployment"],
      c_perf: [7.2, "Strong core", "Covers 85% of requirements cleanly"],
      c_risk: [8.5, "Low risk", "Reversible milestones reduce downside"],
    },
    opt_b: {
      c_cost: [5.5, "High upfront", "Requires full engineering investment"],
      c_speed: [5.2, "12–16 weeks", "Longer build-out before launch"],
      c_perf: [9.6, "Best-in-class", "Unconstrained customization & scale"],
      c_risk: [7.4, "Medium risk", "Execution scope requires tight governance"],
    },
    opt_c: {
      c_cost: [7.1, "OpEx heavy", "Low CapEx, recurring license spend"],
      c_speed: [9.0, "2–3 weeks", "Turnkey onboarding"],
      c_perf: [6.8, "Constrained", "Bounded by vendor roadmap"],
      c_risk: [7.8, "Managed SLA", "Standard compliance coverage"],
    },
  };
  const cells: DecisionCell[] = [];
  for (const opt of options) {
    for (const crit of criteria) {
      const [score, displayValue, note] = scores[opt.id][crit.id];
      cells.push({
        optionId: opt.id,
        criterionId: crit.id,
        score,
        displayValue,
        note,
        sourceRef: srcRef,
        confidence: "medium",
        passed: score >= 5,
      });
    }
  }
  return {
    title: `${title} — Decision Matrix`,
    subtitle: report.subtitle || "Weighted multi-criteria trade-off analysis",
    decisionQuestion: `Which path best satisfies the core goals and constraints in "${title}"?`,
    executiveSummary: report.abstract?.slice(0, 320) || "Weighted comparison evaluating cost efficiency, speed, capability ceiling, and operational risk.",
    options,
    criteria,
    cells,
    dealbreakers: ["Operational Risk & Compliance must meet baseline security and governance thresholds."],
    unknowns: ["Confirm final vendor pricing quotes and team bandwidth before locking commitment."],
    recommendedActions: [
      `Validate final cost assumptions for ${options[0].name}`,
      "Confirm compliance sign-off on dealbreaker constraints",
      "Schedule stakeholder decision review with 1-page Decision Memo",
    ],
  };
}

export function normalizeDecisionMatrixSpec(raw: unknown, fallback: DecisionMatrixSpec): DecisionMatrixSpec {
  if (!raw || typeof raw !== "object") return fallback;
  const obj = raw as Record<string, any>;
  const rawOpts = Array.isArray(obj.options) ? obj.options : [];
  const rawCrits = Array.isArray(obj.criteria) ? obj.criteria : [];
  const options: DecisionOption[] = [];
  const optIds = new Set<string>();
  for (let i = 0; i < rawOpts.length && options.length < 7; i++) {
    const o = rawOpts[i];
    if (!o || typeof o !== "object") continue;
    const name = String(o.name || "").trim();
    if (!name) continue;
    const id = String(o.id || `opt_${i + 1}`).replace(/[^A-Za-z0-9_-]/g, "").slice(0, 24) || `opt_${i + 1}`;
    if (optIds.has(id)) continue;
    optIds.add(id);
    options.push({
      id,
      name: name.slice(0, 64),
      tagline: String(o.tagline || "").trim().slice(0, 90),
      summary: String(o.summary || "").trim().slice(0, 260),
      pros: Array.isArray(o.pros) ? o.pros.map((x: unknown) => String(x || "").trim()).filter(Boolean).slice(0, 4) : [],
      cons: Array.isArray(o.cons) ? o.cons.map((x: unknown) => String(x || "").trim()).filter(Boolean).slice(0, 4) : [],
    });
  }
  const criteria: DecisionCriterion[] = [];
  const critIds = new Set<string>();
  const validDirs = new Set<DecisionCriterionDirection>(["higher_better", "lower_better", "pass_fail"]);
  for (let i = 0; i < rawCrits.length && criteria.length < 8; i++) {
    const c = rawCrits[i];
    if (!c || typeof c !== "object") continue;
    const name = String(c.name || "").trim();
    if (!name) continue;
    const id = String(c.id || `crit_${i + 1}`).replace(/[^A-Za-z0-9_-]/g, "").slice(0, 24) || `crit_${i + 1}`;
    if (critIds.has(id)) continue;
    critIds.add(id);
    const dir = validDirs.has(c.direction) ? (c.direction as DecisionCriterionDirection) : "higher_better";
    criteria.push({
      id,
      name: name.slice(0, 56),
      weight: Math.max(5, Math.min(100, Math.round(Number(c.weight) || 20))),
      direction: dir,
      description: typeof c.description === "string" ? c.description.trim().slice(0, 140) : undefined,
      isDealbreaker: Boolean(c.isDealbreaker),
    });
  }
  if (options.length < 2 || criteria.length < 2) return fallback;

  const rawCells = Array.isArray(obj.cells) ? obj.cells : [];
  const cellLookup = new Map<string, DecisionCell>();
  for (const rc of rawCells) {
    if (!rc || typeof rc !== "object") continue;
    const oid = String(rc.optionId || "").trim();
    const cid = String(rc.criterionId || "").trim();
    if (!optIds.has(oid) || !critIds.has(cid)) continue;
    const score = Math.max(0, Math.min(10, Number(rc.score) || 5));
    const conf = rc.confidence === "high" || rc.confidence === "low" ? rc.confidence : "medium";
    cellLookup.set(`${oid}::${cid}`, {
      optionId: oid,
      criterionId: cid,
      score: Math.round(score * 10) / 10,
      displayValue: String(rc.displayValue || `${score}/10`).trim().slice(0, 48),
      note: String(rc.note || "").trim().slice(0, 240),
      sourceRef: typeof rc.sourceRef === "string" && rc.sourceRef.trim() ? rc.sourceRef.trim().slice(0, 100) : undefined,
      confidence: conf,
      passed: typeof rc.passed === "boolean" ? rc.passed : score >= 4,
    });
  }

  const cells: DecisionCell[] = [];
  for (const o of options) {
    for (const c of criteria) {
      cells.push(
        cellLookup.get(`${o.id}::${c.id}`) || {
          optionId: o.id,
          criterionId: c.id,
          score: 5,
          displayValue: "5.0 / 10",
          note: "Baseline estimate from available evidence.",
          confidence: "low",
          passed: true,
        },
      );
    }
  }

  return {
    title: String(obj.title || fallback.title).trim().slice(0, 110) || fallback.title,
    subtitle: String(obj.subtitle || fallback.subtitle).trim().slice(0, 160) || fallback.subtitle,
    decisionQuestion: String(obj.decisionQuestion || fallback.decisionQuestion).trim().slice(0, 260) || fallback.decisionQuestion,
    executiveSummary: String(obj.executiveSummary || fallback.executiveSummary).trim().slice(0, 500) || fallback.executiveSummary,
    options,
    criteria,
    cells,
    dealbreakers: Array.isArray(obj.dealbreakers)
      ? obj.dealbreakers.map((x: unknown) => String(x || "").trim()).filter(Boolean).slice(0, 6)
      : fallback.dealbreakers,
    unknowns: Array.isArray(obj.unknowns)
      ? obj.unknowns.map((x: unknown) => String(x || "").trim()).filter(Boolean).slice(0, 6)
      : fallback.unknowns,
    recommendedActions: Array.isArray(obj.recommendedActions)
      ? obj.recommendedActions.map((x: unknown) => String(x || "").trim()).filter(Boolean).slice(0, 8)
      : fallback.recommendedActions,
  };
}

// ---- 3. Printable 1-Page Decision Memo, Interactive Web Workbench & Thumb --

export function renderDecisionMemoHtml(spec: DecisionMatrixSpec, evalRes: DecisionMatrixEvaluation, theme: VisualThemeDefinition): string {
  const cellMap = new Map(spec.cells.map(c => [`${c.optionId}::${c.criterionId}`, c]));
  const totalW = spec.criteria.reduce((s, c) => s + c.weight, 0) || 1;
  const rankRows = evalRes.ranked.map(r =>
    `<tr><td><strong>#${r.rank}</strong></td><td><strong>${escapeHtml(r.name)}</strong>${r.disqualified ? ` <span class="dq">DISQUALIFIED (${escapeHtml(r.disqualifiedBy.join(", "))})</span>` : ""}</td><td class="num"><strong>${r.weightedScore.toFixed(1)}</strong> / 100</td></tr>`,
  ).join("");
  const headCols = spec.options.map(o => `<th>${escapeHtml(o.name)}</th>`).join("");
  const matrixRows = spec.criteria.map(c => {
    const pct = Math.round((c.weight / totalW) * 100);
    const tds = spec.options.map(o => {
      const cell = cellMap.get(`${o.id}::${c.id}`);
      return `<td><strong>${escapeHtml(cell?.displayValue || "-")}</strong><div class="cnote">${escapeHtml(cell?.note || "")}${cell?.sourceRef ? ` <em>(${escapeHtml(cell.sourceRef)})</em>` : ""}</div></td>`;
    }).join("");
    return `<tr><td><strong>${escapeHtml(c.name)}</strong><div class="cnote">${pct}% weight${c.isDealbreaker ? " · Dealbreaker" : ""}</div></td>${tds}</tr>`;
  }).join("");

  return `<!doctype html>
<html lang="en"><head><meta charset="utf-8"><title>${escapeHtml(spec.title)} — Decision Memo</title>
<style>
@page { size: letter; margin: 14mm; }
body { font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif; color: #111827; margin: 0; line-height: 1.4; font-size: 9.5pt; }
h1 { margin: 0 0 4px; font-size: 17pt; }
.kicker { font-size: 8pt; font-weight: 800; letter-spacing: 0.08em; text-transform: uppercase; color: ${theme.accentHex}; }
.hdr { border-bottom: 2px solid ${theme.accentHex}; padding-bottom: 8px; margin-bottom: 12px; }
.call { background: #F8FAFC; border-left: 4px solid ${theme.accentHex}; padding: 10px 12px; margin-bottom: 12px; }
.flip { background: #FFFBEB; border-left: 4px solid #D97706; padding: 8px 12px; margin-bottom: 12px; font-size: 9pt; }
table { width: 100%; border-collapse: collapse; margin: 10px 0 14px; font-size: 8.6pt; }
th, td { border-bottom: 1px solid #E5E7EB; padding: 6px 8px; text-align: left; vertical-align: top; }
th { background: #F3F4F6; font-weight: 700; }
.num { text-align: right; font-variant-numeric: tabular-nums; }
.cnote { font-size: 7.8pt; color: #4B5563; margin-top: 2px; }
.dq { color: #B91C1C; font-size: 7.5pt; font-weight: 800; }
.cols { display: grid; grid-template-columns: 1fr 1fr; gap: 14px; }
ul { margin: 4px 0 0; padding-left: 16px; }
</style></head><body>
<div class="hdr">
  <div class="kicker">MEEKER EXECUTIVE DECISION MEMO</div>
  <h1>${escapeHtml(spec.title)}</h1>
  <div>${escapeHtml(spec.decisionQuestion)}</div>
</div>
<div class="call"><strong>Recommendation: ${escapeHtml(evalRes.winnerName || "Top Ranked Option")}</strong> (Lead margin: +${evalRes.runnerUpMargin.toFixed(1)} pts) — ${escapeHtml(spec.executiveSummary)}</div>
${evalRes.topFlip ? `<div class="flip"><strong>Sensitivity Flip Point:</strong> ${escapeHtml(evalRes.topFlip.explanation)}</div>` : ""}
<table><thead><tr><th>Rank</th><th>Option</th><th class="num">Weighted Score</th></tr></thead><tbody>${rankRows}</tbody></table>
<table><thead><tr><th>Criterion</th>${headCols}</tr></thead><tbody>${matrixRows}</tbody></table>
<div class="cols">
  <div><strong>Open Unknowns &amp; Risks</strong><ul>${spec.unknowns.map(u => `<li>${escapeHtml(u)}</li>`).join("")}</ul></div>
  <div><strong>Recommended Next Actions</strong><ul>${spec.recommendedActions.map(a => `<li>${escapeHtml(a)}</li>`).join("")}</ul></div>
</div>
</body></html>`;
}

export function renderDecisionMatrixInteractiveHtml(spec: DecisionMatrixSpec, theme: VisualThemeDefinition): string {
  const safeJson = JSON.stringify(spec).replace(/</g, "\\u003c").replace(/>/g, "\\u003e");
  return `<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>${escapeHtml(spec.title)}</title>
<style>
:root { --bg: ${theme.canvasBgHex}; --surface: ${theme.surfaceBgHex}; --ink: ${theme.inkHex}; --muted: ${theme.mutedInkHex}; --accent: ${theme.accentHex}; }
* { box-sizing: border-box; }
body { margin: 0; font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif; background: var(--bg); color: var(--ink); }
.wrap { max-width: 960px; margin: 0 auto; padding: 18px 16px 48px; }
.card { background: var(--surface); border: 1px solid rgba(148,163,184,0.28); border-radius: 14px; padding: 16px; margin-bottom: 14px; }
.grid { display: grid; grid-template-columns: repeat(auto-fit, minmax(260px, 1fr)); gap: 12px; }
.bar-bg { height: 10px; border-radius: 999px; background: rgba(148,163,184,0.22); overflow: hidden; margin-top: 6px; }
.bar-fg { height: 100%; background: var(--accent); border-radius: 999px; transition: width 0.18s ease; }
.sl-row { margin: 8px 0; }
.sl-row input { width: 100%; accent-color: var(--accent); }
table { width: 100%; border-collapse: collapse; font-size: 13px; }
th, td { border-bottom: 1px solid rgba(148,163,184,0.22); padding: 8px; text-align: left; vertical-align: top; }
</style></head><body>
<div class="wrap">
  <div class="card">
    <div style="font-size:11px;font-weight:800;letter-spacing:0.08em;color:var(--accent);">WEIGHTED DECISION MATRIX</div>
    <h1 style="margin:4px 0 6px;font-size:22px;">${escapeHtml(spec.title)}</h1>
    <p style="margin:0;color:var(--muted);">${escapeHtml(spec.decisionQuestion)}</p>
  </div>
  <div class="grid">
    <div class="card"><strong>Adjust Criterion Weights</strong><div id="dmSliders"></div></div>
    <div class="card"><strong>Live Option Ranking</strong><div id="dmRanks"></div></div>
  </div>
  <div class="card" style="overflow-x:auto;"><strong>Evidence &amp; Trade-Off Matrix</strong><div id="dmTable" style="margin-top:8px;"></div></div>
</div>
<script nonce="${DECISION_CSP_NONCE_TOKEN}">
(function () {
  var SPEC = ${safeJson};
  var weights = {};
  SPEC.criteria.forEach(function (c) { weights[c.id] = c.weight; });
  var cellMap = {};
  SPEC.cells.forEach(function (c) { cellMap[c.optionId + '::' + c.criterionId] = c; });

  function render() {
    var total = 0;
    SPEC.criteria.forEach(function (c) { total += weights[c.id]; });
    total = total || 1;
    var ranked = SPEC.options.map(function (o) {
      var s = 0;
      SPEC.criteria.forEach(function (c) {
        var cell = cellMap[o.id + '::' + c.id];
        s += ((cell ? cell.score : 5) * 10) * (weights[c.id] / total);
      });
      return { opt: o, score: Math.round(s * 10) / 10 };
    }).sort(function (a, b) { return b.score - a.score; });

    var rHost = document.getElementById('dmRanks');
    rHost.textContent = '';
    ranked.forEach(function (r, idx) {
      var d = document.createElement('div');
      d.style.margin = '10px 0';
      var top = document.createElement('div');
      top.style.display = 'flex';
      top.style.justifyContent = 'space-between';
      var nm = document.createElement('strong');
      nm.textContent = '#' + (idx + 1) + ' ' + r.opt.name;
      var sc = document.createElement('span');
      sc.textContent = r.score.toFixed(1) + ' / 100';
      top.appendChild(nm);
      top.appendChild(sc);
      var bg = document.createElement('div');
      bg.className = 'bar-bg';
      var fg = document.createElement('div');
      fg.className = 'bar-fg';
      fg.style.width = Math.max(4, r.score) + '%';
      bg.appendChild(fg);
      d.appendChild(top);
      d.appendChild(bg);
      rHost.appendChild(d);
    });
  }

  var sHost = document.getElementById('dmSliders');
  SPEC.criteria.forEach(function (c) {
    var row = document.createElement('div');
    row.className = 'sl-row';
    var lab = document.createElement('div');
    lab.style.display = 'flex';
    lab.style.justifyContent = 'space-between';
    var nm = document.createElement('span');
    nm.textContent = c.name;
    var val = document.createElement('strong');
    val.textContent = String(c.weight);
    lab.appendChild(nm);
    lab.appendChild(val);
    var inp = document.createElement('input');
    inp.type = 'range'; inp.min = '0'; inp.max = '100'; inp.value = String(c.weight);
    inp.addEventListener('input', function () { weights[c.id] = Number(inp.value); val.textContent = inp.value; render(); });
    row.appendChild(lab);
    row.appendChild(inp);
    sHost.appendChild(row);
  });

  var tbl = document.createElement('table');
  var thead = document.createElement('thead');
  var hr = document.createElement('tr');
  var h0 = document.createElement('th'); h0.textContent = 'Criterion'; hr.appendChild(h0);
  SPEC.options.forEach(function (o) { var th = document.createElement('th'); th.textContent = o.name; hr.appendChild(th); });
  thead.appendChild(hr); tbl.appendChild(thead);
  var tbody = document.createElement('tbody');
  SPEC.criteria.forEach(function (c) {
    var tr = document.createElement('tr');
    var td0 = document.createElement('td'); td0.textContent = c.name; tr.appendChild(td0);
    SPEC.options.forEach(function (o) {
      var td = document.createElement('td');
      var cell = cellMap[o.id + '::' + c.id];
      td.textContent = cell ? (cell.displayValue + ' — ' + cell.note) : '-';
      tr.appendChild(td);
    });
    tbody.appendChild(tr);
  });
  tbl.appendChild(tbody);
  document.getElementById('dmTable').appendChild(tbl);
  render();
})();
</script></body></html>`;
}

export function renderDecisionMatrixThumbnailSvg(
  spec: DecisionMatrixSpec,
  evalRes: DecisionMatrixEvaluation,
  theme: VisualThemeDefinition,
): string {
  const top3 = evalRes.ranked.slice(0, 3);
  const bars = top3.map((r, i) => {
    const y = 164 + i * 48;
    const w = Math.max(24, Math.round((r.weightedScore / 100) * 420));
    return `
      <text x="48" y="${y}" font-family="-apple-system,sans-serif" font-size="13" font-weight="700" fill="#F8FAFC">#${r.rank} ${escapeHtml(r.name.slice(0, 32))}</text>
      <text x="590" y="${y}" text-anchor="end" font-family="-apple-system,sans-serif" font-size="13" font-weight="800" fill="#E2E8F0">${r.weightedScore.toFixed(1)}</text>
      <rect x="48" y="${y + 8}" width="544" height="12" rx="6" fill="#FFFFFF" fill-opacity="0.14"/>
      <rect x="48" y="${y + 8}" width="${w}" height="12" rx="6" fill="${i === 0 ? theme.accentHex : "#94A3B8"}"/>`;
  }).join("");
  return `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 640 380" width="640" height="380">
  <rect width="640" height="380" rx="22" fill="${theme.darkBgHex}"/>
  <rect x="28" y="28" width="584" height="324" rx="18" fill="${theme.surfaceBgHex}" fill-opacity="0.09" stroke="${theme.accentHex}" stroke-opacity="0.45"/>
  <rect x="48" y="48" width="166" height="28" rx="14" fill="${theme.accentHex}"/>
  <text x="131" y="67" text-anchor="middle" font-family="-apple-system,sans-serif" font-size="11.5" font-weight="800" fill="#FFFFFF">DECISION MATRIX</text>
  <text x="48" y="114" font-family="-apple-system,sans-serif" font-size="22" font-weight="800" fill="#FFFFFF">${escapeHtml(spec.title.slice(0, 36))}</text>
  <text x="48" y="138" font-family="-apple-system,sans-serif" font-size="13" fill="#CBD5E1">${spec.options.length} Options · ${spec.criteria.length} Weighted Criteria · Winner: ${escapeHtml((evalRes.winnerName || "").slice(0, 26))}</text>
  ${bars}
  <text x="48" y="332" font-family="-apple-system,sans-serif" font-size="11.5" font-weight="700" fill="#94A3B8">MEEKER DECISION &amp; TRADE-OFF WORKBENCH</text>
</svg>`;
}

// ---- 4. Grounded Gemini Authoring & Async Studio Pipeline ------------------

async function authorDecisionMatrixWithGemini(
  report: WhitePaperReport,
  instructions?: string,
): Promise<DecisionMatrixSpec> {
  const fallback = buildFallbackDecisionMatrixSpec(report);
  try {
    const ai = createGenAIClient();
    const ctx = buildProjectKnowledgeContext(report);
    const corpus = [ctx.existingReportBlock, ctx.userSourcesBlock, ctx.sourceCatalogBlock]
      .filter(Boolean)
      .join("\n\n")
      .slice(0, 62_000);

    const prompt = [
      `Author a rigorous, strictly source-grounded Weighted Decision Matrix & Trade-Off Analysis from this project material.`,
      instructions ? `Decision focus / options / constraints: ${instructions}` : "",
      `Return ONLY valid JSON:`,
      `{
  "title": "Concise Decision Matrix Title",
  "subtitle": "One-sentence trade-off focus",
  "decisionQuestion": "The exact decision being made",
  "executiveSummary": "2-sentence crisp synthesis",
  "options": [{ "id": "opt_1", "name": "Option Name", "tagline": "Short summary", "summary": "1-2 sentences", "pros": ["..."], "cons": ["..."] }],
  "criteria": [{ "id": "c_1", "name": "Criterion Name", "weight": 30, "direction": "higher_better | lower_better | pass_fail", "description": "...", "isDealbreaker": false }],
  "cells": [{ "optionId": "opt_1", "criterionId": "c_1", "score": 8.5, "displayValue": "$120/mo", "note": "Grounded evidence note", "sourceRef": "Source title", "confidence": "high | medium | low", "passed": true }],
  "dealbreakers": ["Hard requirement 1"],
  "unknowns": ["Key uncertainty to verify before committing"],
  "recommendedActions": ["Actionable next step 1", "Actionable next step 2"]
}`,
      `RULES: 3 to 5 options, 4 to 6 criteria (weights sum near 100), every option×criterion pair scored 0..10 (10 = best), strictly grounded in material.`,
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
        const normalized = normalizeDecisionMatrixSpec(parsed, fallback);
        if (normalized.options.length >= 2 && normalized.criteria.length >= 2) return normalized;
      } catch (err: any) {
        console.warn(`[decision-matrix-studio] Model ${model} failed:`, String(err?.message || err).slice(0, 140));
      }
    }
  } catch (err: any) {
    console.warn("[decision-matrix-studio] Using fallback matrix:", String(err?.message || err).slice(0, 140));
  }
  return fallback;
}

export async function startDecisionMatrixJob(opts: {
  store: DataStore;
  userId: string;
  reportId: string;
  style?: ReportStyle;
  visualTheme?: string;
  instructions?: string;
}): Promise<WhitePaperReport> {
  const { store, userId, reportId } = opts;
  const report = await store.getWhitePaperReport(userId, reportId);
  if (!report) throw new Error("Project report not found");
  const style = normalizeReportStyle(opts.style || report.style);
  const theme = resolveVisualTheme(opts.visualTheme, style);
  const instructions = opts.instructions?.trim().slice(0, 1200) || undefined;

  const jobKey = `${userId}::${reportId}::decision_matrix`;
  if (activeDecisionJobs.has(jobKey)) return report;

  const now = new Date().toISOString();
  const queued = (await store.updateWhitePaperReport(userId, reportId, latest => ({
    ...latest,
    decisionMatrixStatus: "queued",
    decisionMatrixProgress: 8,
    decisionMatrixStage: "Structuring decision options, weighted criteria & cited trade-offs…",
    decisionMatrixThemeId: theme.id,
    decisionMatrixError: undefined,
    updatedAt: now,
  }))) || report;
  emitUserSyncEvent(userId, { type: "report_update", report: queued });

  if (queued.actionItemId) {
    const updated = await store.updateActionItem(userId, queued.actionItemId, {
      decisionMatrixStatus: "queued",
      decisionMatrixProgress: 8,
    }).catch(() => null);
    if (updated) emitUserSyncEvent(userId, { type: "action_upsert", item: updated });
  }

  const job = runDecisionMatrixPipeline({ store, userId, report: queued, style, theme, instructions })
    .catch(err => console.error("[decision-matrix-studio] Uncaught job failure:", err))
    .finally(() => activeDecisionJobs.delete(jobKey));

  activeDecisionJobs.set(jobKey, job);
  return queued;
}

async function runDecisionMatrixPipeline(opts: {
  store: DataStore;
  userId: string;
  report: WhitePaperReport;
  style: ReportStyle;
  theme: VisualThemeDefinition;
  instructions?: string;
}): Promise<void> {
  const { store, userId, style, theme, instructions } = opts;
  let current = { ...opts.report };
  const reg = registerStudioJob({
    kind: "decision_matrix",
    userId,
    reportId: current.id,
    actionItemId: current.actionItemId || undefined,
    label: "Decision Matrix",
  });

  const checkpoint = async (
    status: WhitePaperDecisionMatrixStatus,
    stage: string,
    progress: number,
    extra: Partial<WhitePaperReport> = {},
    actionExtra: Partial<ActionItemRecord> = {},
  ) => {
    reg.touch();
    const saved = await store.updateWhitePaperReport(userId, current.id, latest => ({
      ...latest,
      ...extra,
      decisionMatrixStatus: status,
      decisionMatrixStage: stage,
      decisionMatrixProgress: progress,
      updatedAt: new Date().toISOString(),
    }));
    if (saved) {
      current = saved;
    } else {
      current = await store.upsertWhitePaperReport({
        ...current,
        ...extra,
        decisionMatrixStatus: status,
        decisionMatrixStage: stage,
        decisionMatrixProgress: progress,
        updatedAt: new Date().toISOString(),
      });
    }
    emitUserSyncEvent(userId, { type: "report_update", report: current });
    if (current.actionItemId) {
      const updated = await store.updateActionItem(userId, current.actionItemId, {
        decisionMatrixStatus: status,
        decisionMatrixProgress: progress,
        ...actionExtra,
      }).catch(() => null);
      if (updated) emitUserSyncEvent(userId, { type: "action_upsert", item: updated });
    }
  };

  try {
    await checkpoint("analyzing", "Evaluating options, weighted criteria, evidence cells & dealbreakers…", 34);
    const spec = await authorDecisionMatrixWithGemini(current, instructions);
    const evaluation = evaluateDecisionMatrix(spec);

    await checkpoint("rendering", "Building sensitivity analysis, 1-page decision memo & interactive workbench…", 78);
    const variantId = `dm_${crypto.randomBytes(5).toString("hex")}`;
    const specAssetId = `dec-spec-${variantId}`;
    const memoAssetId = `dec-memo-${variantId}`;
    const htmlAssetId = `dec-html-${variantId}`;
    const thumbnailAssetId = `dec-thumb-${variantId}`;
    const slug = slugifyTitle(spec.title || current.title);

    await Promise.all([
      store.saveWhitePaperAssetBlob(userId, current.id, {
        assetId: specAssetId,
        fileName: `${slug}-decision.json`,
        mimeType: "application/json",
        data: Buffer.from(JSON.stringify(spec), "utf8"),
      }),
      store.saveWhitePaperAssetBlob(userId, current.id, {
        assetId: memoAssetId,
        fileName: `${slug}-memo.html`,
        mimeType: "text/html; charset=utf-8",
        data: Buffer.from(renderDecisionMemoHtml(spec, evaluation, theme), "utf8"),
      }),
      store.saveWhitePaperAssetBlob(userId, current.id, {
        assetId: htmlAssetId,
        fileName: `${slug}-workbench.html`,
        mimeType: "text/html; charset=utf-8",
        data: Buffer.from(renderDecisionMatrixInteractiveHtml(spec, theme), "utf8"),
      }),
      store.saveWhitePaperAssetBlob(userId, current.id, {
        assetId: thumbnailAssetId,
        fileName: `${slug}-thumb.svg`,
        mimeType: "image/svg+xml",
        data: Buffer.from(renderDecisionMatrixThumbnailSvg(spec, evaluation, theme), "utf8"),
      }),
    ]);

    const now = new Date().toISOString();
    const newVariant: DecisionMatrixVariant = {
      id: variantId,
      title: spec.title,
      subtitle: spec.subtitle,
      decisionQuestion: spec.decisionQuestion,
      style,
      visualThemeId: theme.id,
      visualThemeName: theme.name,
      optionCount: spec.options.length,
      criterionCount: spec.criteria.length,
      winnerName: evaluation.winnerName || undefined,
      specAssetId,
      memoAssetId,
      htmlAssetId,
      thumbnailAssetId,
      createdAt: now,
      updatedAt: now,
    };

    const existing = Array.isArray(current.decisionMatrixVariants) ? [...current.decisionMatrixVariants] : [];
    existing.push(newVariant);
    const evicted: DecisionMatrixVariant[] = [];
    while (existing.length > MAX_DECISION_MATRIX_VARIANTS) {
      const drop = existing.shift();
      if (drop) evicted.push(drop);
    }
    if (evicted.length > 0) {
      await Promise.all(
        evicted.flatMap(v =>
          [v.specAssetId, v.memoAssetId, v.htmlAssetId, v.thumbnailAssetId]
            .filter(Boolean)
            .map(aid => store.deleteWhitePaperAssetBlob(userId, current.id, aid!).catch(() => {})),
        ),
      );
    }

    await checkpoint(
      "completed",
      `Decision Matrix ready · ${spec.options.length} options · Winner: ${evaluation.winnerName || "Ranked"}`,
      100,
      {
        decisionMatrixTitle: spec.title,
        decisionMatrixThemeId: theme.id,
        decisionMatrixOptionCount: spec.options.length,
        decisionMatrixWinnerName: evaluation.winnerName || undefined,
        decisionMatrixThumbnailAssetId: thumbnailAssetId,
        decisionMatrixActiveVariantId: variantId,
        decisionMatrixVariants: existing,
        decisionMatrixError: undefined,
      },
      {
        decisionMatrixCount: existing.length,
        decisionMatrixOptionCount: spec.options.length,
      },
    );

    notifyUserJobCompletePush(store, userId, {
      title: "Decision Matrix Ready",
      body: `${spec.title} ranked ${spec.options.length} options — top pick: ${evaluation.winnerName || "Ready"}.`,
      deepLink: `meeker://research?id=${encodeURIComponent(current.actionItemId || current.id)}`,
      threadId: "meeker-decision-matrix",
    }).catch(() => {});
  } catch (err: any) {
    const msg = String(err?.message || "Decision Matrix generation failed").slice(0, 260);
    console.warn(`[decision-matrix-studio] Failed for ${current.id}:`, msg);
    await checkpoint("failed", "Decision Matrix generation failed", 0, { decisionMatrixError: msg });
  } finally {
    reg.finish();
  }
}

export async function loadDecisionMatrixPayload(opts: {
  store: DataStore;
  userId: string;
  reportId: string;
  variantId?: string;
}): Promise<{ variant: DecisionMatrixVariant; spec: DecisionMatrixSpec; evaluation: DecisionMatrixEvaluation } | null> {
  const report = await opts.store.getWhitePaperReport(opts.userId, opts.reportId);
  if (!report) return null;
  const variant = getDecisionMatrixVariant(report, opts.variantId);
  if (!variant) return null;
  const blob = await opts.store.getWhitePaperAssetBlob(opts.userId, opts.reportId, variant.specAssetId).catch(() => null);
  if (!blob || !blob.data.byteLength) return null;
  const spec = JSON.parse(blob.data.toString("utf8")) as DecisionMatrixSpec;
  const evaluation = evaluateDecisionMatrix(spec);
  return { variant, spec, evaluation };
}

export async function commitDecisionMatrixActions(opts: {
  store: DataStore;
  userId: string;
  reportId: string;
  variantId?: string;
  selectedActions?: string[];
}): Promise<{ ok: true; createdCount: number; items: ActionItemRecord[] }> {
  const loaded = await loadDecisionMatrixPayload(opts);
  if (!loaded) throw new Error("Decision matrix not found");
  const actions = (opts.selectedActions && opts.selectedActions.length > 0
    ? opts.selectedActions
    : loaded.spec.recommendedActions)
    .map(a => String(a || "").trim())
    .filter(Boolean)
    .slice(0, 10);

  const now = new Date().toISOString();
  const created: ActionItemRecord[] = [];
  for (const title of actions) {
    const item = await opts.store.upsertActionItem({
      id: `act_dec_${crypto.randomBytes(5).toString("hex")}`,
      userId: opts.userId,
      sessionId: `decision_${loaded.variant.id}`,
      kind: "task",
      title: title.slice(0, 160),
      notes: `Committed from Decision Matrix: ${loaded.spec.title}`,
      status: "created",
      uncertain: false,
      explicitCommand: true,
      priority: "high",
      tags: ["decision"],
      createdAt: now,
      updatedAt: now,
    });
    emitUserSyncEvent(opts.userId, { type: "action_upsert", item });
    created.push(item);
  }
  return { ok: true, createdCount: created.length, items: created };
}

export async function renderStoredDecisionMatrixHtml(opts: {
  store: DataStore;
  userId: string;
  report: WhitePaperReport;
  variantId?: string;
  kind: "interactive" | "memo";
  cspNonce?: string;
}): Promise<{ html: string; variant: DecisionMatrixVariant } | null> {
  const variant = getDecisionMatrixVariant(opts.report, opts.variantId);
  if (!variant) return null;
  const assetId = opts.kind === "memo" ? variant.memoAssetId : variant.htmlAssetId;
  const blob = await opts.store.getWhitePaperAssetBlob(opts.userId, opts.report.id, assetId).catch(() => null);
  if (!blob || !blob.data.byteLength) return null;
  const raw = blob.data.toString("utf8");
  return {
    html: opts.kind === "interactive" && opts.cspNonce ? injectDecisionMatrixNonce(raw, opts.cspNonce) : raw,
    variant,
  };
}

// ---- Offline Self-Check (`npx tsx src/services/decision-matrix-studio.ts`) -

if (import.meta.url && process.argv[1] && fileURLToPath(import.meta.url) === process.argv[1]) {
  (async () => {
    const fallback = buildFallbackDecisionMatrixSpec({
      title: "Cloud Database Architecture",
      subtitle: "Firestore vs Cloud SQL vs Spanner",
      abstract: "Comparing latency, TCO, scaling ceiling, and operational compliance.",
      markdown: "## Trade-Offs\nFirestore offers low ops overhead; Spanner maximizes global scale.",
      sources: [{ title: "GCP Architecture Guide", uri: "https://cloud.google.com" }],
    });
    const evalRes = evaluateDecisionMatrix(fallback);
    assert.equal(evalRes.ranked.length, 3);
    assert.equal(evalRes.winnerId, "opt_a");
    assert.ok(evalRes.topFlip !== null, "Sensitivity flip point must identify the weight shift that flips #1 vs #2");

    // Verify raising Capability & Scale weight flips winner to Option B
    const flipped = evaluateDecisionMatrix(fallback, { c_cost: 5, c_speed: 5, c_perf: 85, c_risk: 5 });
    assert.equal(flipped.winnerId, "opt_b");

    const theme = resolveVisualTheme("executive_summary", "consulting");
    const memo = renderDecisionMemoHtml(fallback, evalRes, theme);
    const interactive = injectDecisionMatrixNonce(renderDecisionMatrixInteractiveHtml(fallback, theme), "dm_n1");
    const thumb = renderDecisionMatrixThumbnailSvg(fallback, evalRes, theme);
    assert.ok(memo.includes("EXECUTIVE DECISION MEMO") && memo.includes("Sensitivity Flip Point"));
    assert.ok(interactive.includes('nonce="dm_n1"') && !interactive.includes("eval("));
    assert.ok(thumb.startsWith("<svg") && thumb.includes("DECISION MATRIX"));

    const store = new InMemoryStore();
    assert.ok(store);

    // Scoped CSP nonce injection: user content containing the sentinel or fake script tag must stay untouched
    const sentinelPayload = `${DECISION_CSP_NONCE_TOKEN} <script nonce="${DECISION_CSP_NONCE_TOKEN}">`;
    const sentinelSpec: DecisionMatrixSpec = {
      ...fallback,
      title: `Decision ${sentinelPayload}`,
      decisionQuestion: `Question ${sentinelPayload}`,
      options: fallback.options.map((opt, idx) =>
        idx === 0 ? { ...opt, name: `Option ${sentinelPayload}` } : opt,
      ),
      cells: fallback.cells.map((cell, idx) =>
        idx === 0 ? { ...cell, note: `Note ${sentinelPayload}` } : cell,
      ),
    };
    const sentinelRawHtml = renderDecisionMatrixInteractiveHtml(sentinelSpec, theme);
    const sentinelNonce = "dm_live_nonce_1";
    const sentinelHtml = injectDecisionMatrixNonce(sentinelRawHtml, sentinelNonce);
    const expectedEscapedTitle = escapeHtml(sentinelSpec.title);
    const expectedEscapedQuestion = escapeHtml(sentinelSpec.decisionQuestion);

    assert.ok(sentinelHtml.includes(`<script nonce="${sentinelNonce}">`), "Trusted script tag should receive live nonce");
    assert.equal(sentinelHtml.split(sentinelNonce).length - 1, 1, "Live nonce must appear exactly once in rendered HTML");
    assert.equal(sentinelHtml.includes(`<script nonce="${DECISION_CSP_NONCE_TOKEN}">`), false, "Placeholder script tag must be replaced");
    assert.ok(sentinelHtml.includes(`<title>${expectedEscapedTitle}</title>`), "<title> must preserve sentinel and HTML-escape <");
    assert.ok(sentinelHtml.includes(`<h1 style="margin:4px 0 6px;font-size:22px;">${expectedEscapedTitle}</h1>`), "Visible DOM heading must preserve sentinel and HTML-escape <");
    assert.ok(sentinelHtml.includes(`<p style="margin:0;color:var(--muted);">${expectedEscapedQuestion}</p>`), "Visible DOM decision question must preserve sentinel and HTML-escape <");

    const specMatch = sentinelHtml.match(/var SPEC = (\{[^\r\n]*\});/);
    assert.ok(specMatch, "Embedded SPEC JSON must be present");
    assert.ok(specMatch[1].includes(`\\u003cscript nonce=\\"${DECISION_CSP_NONCE_TOKEN}\\"\\u003e`), "Embedded SPEC JSON must keep < and > escaped and preserve sentinel");
    assert.ok(!specMatch[1].includes(sentinelNonce), "Live CSP nonce must not leak into embedded SPEC JSON");
    const parsedSpec = JSON.parse(specMatch[1]) as DecisionMatrixSpec;
    assert.equal(parsedSpec.title, sentinelSpec.title);
    assert.equal(parsedSpec.decisionQuestion, sentinelSpec.decisionQuestion);
    assert.equal(parsedSpec.options[0].name, sentinelSpec.options[0].name);
    assert.equal(parsedSpec.cells[0].note, sentinelSpec.cells[0].note);

    // Stored HTML path via renderStoredDecisionMatrixHtml
    const storedVariant: DecisionMatrixVariant = {
      id: "dm_stored_test",
      title: sentinelSpec.title,
      subtitle: sentinelSpec.subtitle,
      decisionQuestion: sentinelSpec.decisionQuestion,
      style: "consulting",
      visualThemeId: theme.id,
      visualThemeName: theme.name,
      optionCount: sentinelSpec.options.length,
      criterionCount: sentinelSpec.criteria.length,
      winnerName: evalRes.winnerName || undefined,
      specAssetId: "dec-spec-stored",
      memoAssetId: "dec-memo-stored",
      htmlAssetId: "dec-html-stored",
      createdAt: "2026-12-31T00:00:00Z",
      updatedAt: "2026-12-31T00:00:00Z",
    };
    const storedReport: WhitePaperReport = {
      id: "wp_dm_test",
      userId: "u_dm",
      actionItemId: "act_dm",
      query: sentinelSpec.title,
      title: sentinelSpec.title,
      subtitle: sentinelSpec.subtitle,
      abstract: sentinelSpec.executiveSummary,
      markdown: "## Decision\nComparison",
      sources: [],
      assets: [],
      style: "consulting",
      engine: "test",
      status: "completed",
      stageLabel: "Complete",
      progressPercent: 100,
      wordCount: 10,
      estimatedReadMinutes: 1,
      decisionMatrixActiveVariantId: storedVariant.id,
      decisionMatrixVariants: [storedVariant],
      createdAt: "2026-12-31T00:00:00Z",
      updatedAt: "2026-12-31T00:00:00Z",
    };
    await store.saveWhitePaperAssetBlob("u_dm", storedReport.id, {
      assetId: storedVariant.htmlAssetId,
      fileName: "stored-workbench.html",
      mimeType: "text/html; charset=utf-8",
      data: Buffer.from(sentinelRawHtml, "utf8"),
    });
    const storedInteractive = await renderStoredDecisionMatrixHtml({
      store,
      userId: "u_dm",
      report: storedReport,
      kind: "interactive",
      cspNonce: sentinelNonce,
    });
    assert.ok(storedInteractive, "Stored interactive decision matrix HTML should render");
    assert.equal(storedInteractive.html, sentinelHtml, "Stored HTML path must scope nonce injection identically to fresh render");

    // Direct helper hardening: HTML attribute escaping, literal $& / $$ preservation, trailing tag targeting, placeholder-free pass-through
    const directTemplate = `<div>${DECISION_CSP_NONCE_TOKEN}</div><script nonce="${DECISION_CSP_NONCE_TOKEN}">console.log(1);</script>`;
    const escapedInjected = injectDecisionMatrixNonce(directTemplate, '" onclick="x');
    assert.equal(
      escapedInjected,
      `<div>${DECISION_CSP_NONCE_TOKEN}</div><script nonce="&quot; onclick=&quot;x">console.log(1);</script>`,
    );
    assert.ok(!escapedInjected.includes('nonce="" onclick="x"'), "Unescaped quote must not break out of nonce attribute");

    const dollarAmpInjected = injectDecisionMatrixNonce(directTemplate, "$&");
    assert.equal(
      dollarAmpInjected,
      `<div>${DECISION_CSP_NONCE_TOKEN}</div><script nonce="$&amp;">console.log(1);</script>`,
    );
    assert.equal(
      dollarAmpInjected.split(DECISION_CSP_NONCE_TOKEN).length - 1,
      1,
      "$& must not expand to the matched placeholder script tag",
    );

    const doubleDollarInjected = injectDecisionMatrixNonce(directTemplate, "$$");
    assert.equal(
      doubleDollarInjected,
      `<div>${DECISION_CSP_NONCE_TOKEN}</div><script nonce="$$">console.log(1);</script>`,
    );

    const trailingOnlyTemplate = `<script nonce="${DECISION_CSP_NONCE_TOKEN}">a</script><script nonce="${DECISION_CSP_NONCE_TOKEN}">b</script>`;
    assert.equal(
      injectDecisionMatrixNonce(trailingOnlyTemplate, "dm_last"),
      `<script nonce="${DECISION_CSP_NONCE_TOKEN}">a</script><script nonce="dm_last">b</script>`,
    );

    const bareSentinelHtml = `<!doctype html><html><body><p>${DECISION_CSP_NONCE_TOKEN}</p></body></html>`;
    assert.equal(injectDecisionMatrixNonce(bareSentinelHtml, "dm_unused"), bareSentinelHtml);
    const plainHtml = "<!doctype html><html><body><p>No placeholder</p></body></html>";
    assert.equal(injectDecisionMatrixNonce(plainHtml, "dm_unused"), plainHtml);
    console.log("decision-matrix-studio self-check ✓ (weighted scorer, dealbreaker filter, sensitivity flip calculator, 1-page memo, nonce-CSP workbench & SVG thumb verified)");
  })().catch(err => {
    console.error(err);
    process.exit(1);
  });
}
