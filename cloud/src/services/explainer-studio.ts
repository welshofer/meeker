// Meeker Interactive Explainer Studio — rich, self-contained HTML5 explorable explanations
// where users move sliders, toggle switches, select scenarios, and watch synchronized SVG
// charts, graphs, waterfall bridges, physics canvases, sensitivity tornados, and stock-and-flow
// system diagrams recompute live at 60 fps.
//
// Security & Reliability Architecture:
//   - Zero eval() / new Function() — all formulas execute via a bounded recursive-descent
//     expression parser/evaluator mirrored deterministically on server & client.
//   - Per-request 128-bit cryptographic CSP nonce (`script-src 'nonce-...'`), zero external CDNs,
//     strict JSON-in-script escaping, and full compatibility with iOS offline WKWebView egress rules.
//   - Server-side deterministic simulation gate evaluates default, preset, and min/max bounds
//     before persistence so every published explainer is guaranteed finite and responsive.
//
// Self-check: TZ=UTC npx tsx src/services/explainer-studio.ts
import assert from "node:assert/strict";
import crypto from "node:crypto";
import { fileURLToPath } from "node:url";
import { ThinkingLevel } from "@google/genai";
import type {
  ActionItemRecord,
  ExplainerDomainKind,
  InteractiveExplainerVariant,
  ReportStyle,
  WhitePaperExplainerStatus,
  WhitePaperReport,
} from "../types";
import { InMemoryStore, type DataStore } from "./firebase";
import {
  buildProjectKnowledgeContext,
  createGenAIClient,
  WHITEPAPER_AUTHOR_MODEL,
  WHITEPAPER_FAST_MODEL,
} from "./whitepaper";
import {
  normalizeVisualThemeId,
  resolveVisualTheme,
  type VisualThemeDefinition,
} from "./visual-themes";
import { normalizeReportStyle } from "./report-html";
import { emitUserSyncEvent, subscribeToUserSyncEvents, type UserSyncEvent } from "./sync-events";
import { notifyUserJobCompletePush } from "./push-notifications";
import { registerStudioJob, STUDIO_RENDER_SEMAPHORE, withRetry } from "../utils/resilience";
import { cleanJsonString, safeSeg } from "../utils/server-utils";

export const MAX_EXPLAINER_VARIANTS = 6;
const MAX_EXPR_TOKENS = 512;
const MAX_AST_DEPTH = 48;
const MAX_SIM_STEPS = 120;
const MIN_SIM_STEPS = 8;

const activeExplainerJobs = new Map<string, { promise: Promise<void>; runId: string }>();

// ---- 1. Declarative Interactive Explainer IR -------------------------------

export type ExplainerValueFormat =
  | "number"
  | "integer"
  | "decimal1"
  | "decimal2"
  | "currency"
  | "currency_compact"
  | "percent";

export type ExplainerControlKind = "slider" | "toggle" | "select";

export interface ExplainerSelectOption {
  label: string;
  value: number;
  note?: string;
}

export interface ExplainerControlSpec {
  id: string;
  label: string;
  kind: ExplainerControlKind;
  group?: string;
  help?: string;
  unit?: string;
  format?: ExplainerValueFormat;
  min?: number;
  max?: number;
  step?: number;
  defaultValue: number;
  onLabel?: string;
  offLabel?: string;
  options?: ExplainerSelectOption[];
}

export interface ExplainerPresetSpec {
  id: string;
  name: string;
  description?: string;
  values: Record<string, number>;
}

export interface ExplainerDerivedVarSpec {
  id: string;
  expr: string;
  label?: string;
  unit?: string;
  format?: ExplainerValueFormat;
}

export interface ExplainerSeriesOutputSpec {
  id: string;
  label: string;
  expr: string;
  colorRole?: "accent" | "secondary" | "tertiary" | "muted";
  unit?: string;
  format?: ExplainerValueFormat;
}

export interface ExplainerRecurrenceStateSpec {
  id: string;
  label: string;
  initialExpr: string;
  nextExpr: string;
  min?: number;
  max?: number;
  colorRole?: "accent" | "secondary" | "tertiary" | "muted";
  unit?: string;
  format?: ExplainerValueFormat;
}

export interface ExplainerSeriesModelSpec {
  mode: "sweep" | "recurrence";
  xVar: string;
  xLabel: string;
  xUnit?: string;
  xStart: number;
  xEnd: number;
  steps: number;
  outputs?: ExplainerSeriesOutputSpec[];
  states?: ExplainerRecurrenceStateSpec[];
  stepOutputs?: ExplainerSeriesOutputSpec[];
}

export interface ExplainerKpiSpec {
  id: string;
  label: string;
  expr: string;
  unit?: string;
  format?: ExplainerValueFormat;
  note?: string;
  goodDirection?: "up" | "down" | "neutral";
}

export type ExplainerVisualKind =
  | "line_area"
  | "bar"
  | "waterfall"
  | "donut"
  | "scatter_function"
  | "system_diagram"
  | "physics_canvas"
  | "sensitivity_tornado";

export interface ExplainerVisualItemSpec {
  label: string;
  expr: string;
  kind?: "start" | "delta" | "total";
  colorRole?: "accent" | "secondary" | "tertiary" | "muted";
}

export interface ExplainerDiagramNodeSpec {
  id: string;
  label: string;
  valueExpr: string;
  maxExpr?: string;
  unit?: string;
  format?: ExplainerValueFormat;
  x: number; // 0..100 normalized percent
  y: number; // 0..100 normalized percent
  role?: "input" | "stock" | "output" | "accent";
}

export interface ExplainerDiagramFlowSpec {
  from: string;
  to: string;
  label: string;
  valueExpr: string;
  unit?: string;
  format?: ExplainerValueFormat;
  polarity?: "+" | "-";
}

export interface ExplainerVisualSpec {
  id: string;
  kind: ExplainerVisualKind;
  title: string;
  subtitle?: string;
  unit?: string;
  format?: ExplainerValueFormat;
  /** For line_area / physics_canvas: series IDs from seriesModel */
  seriesIds?: string[];
  /** Optional horizontal target/threshold guide */
  referenceY?: number;
  referenceLabel?: string;
  /** For bar / waterfall / donut */
  items?: ExplainerVisualItemSpec[];
  /** For scatter_function / physics_canvas */
  xLabel?: string;
  yLabel?: string;
  xMin?: number;
  xMax?: number;
  yMin?: number;
  yMax?: number;
  curves?: Array<{
    label: string;
    expr: string;
    xExpr?: string;
    colorRole?: "accent" | "secondary" | "tertiary" | "muted";
  }>;
  /** For system_diagram */
  nodes?: ExplainerDiagramNodeSpec[];
  flows?: ExplainerDiagramFlowSpec[];
  /** For sensitivity_tornado */
  targetExpr?: string;
  targetLabel?: string;
}

export interface ExplainerNarrativeSectionSpec {
  heading: string;
  body: string;
  formulaNote?: string;
  presetId?: string;
  presetButtonLabel?: string;
}

export interface InteractiveExplainerSpec {
  title: string;
  subtitle?: string;
  domain: Exclude<ExplainerDomainKind, "auto">;
  thesis: string;
  controls: ExplainerControlSpec[];
  presets: ExplainerPresetSpec[];
  derived: ExplainerDerivedVarSpec[];
  seriesModel?: ExplainerSeriesModelSpec;
  kpis: ExplainerKpiSpec[];
  visuals: ExplainerVisualSpec[];
  sections: ExplainerNarrativeSectionSpec[];
  sourceNotes?: string[];
}

export interface ExplainerSimulationSnapshot {
  scope: Record<string, number>;
  seriesX: number[];
  seriesValues: Record<string, number[]>;
  kpis: Record<string, number>;
}

export interface ExplainerValidationReport {
  valid: boolean;
  errors: string[];
  responsiveControlIds: string[];
  baselineSnapshot: ExplainerSimulationSnapshot;
}

// ---- 2. Domain Helpers -----------------------------------------------------

const CONCRETE_DOMAINS = new Set<Exclude<ExplainerDomainKind, "auto">>([
  "climate",
  "compensation",
  "population",
  "pricing",
  "math",
  "physics",
  "chemistry",
  "finance",
  "systems",
]);

export function normalizeExplainerDomain(raw?: string | null): ExplainerDomainKind {
  const clean = String(raw || "").trim().toLowerCase().replace(/[\s-]+/g, "_");
  if (!clean || clean === "auto") return "auto";
  if (CONCRETE_DOMAINS.has(clean as Exclude<ExplainerDomainKind, "auto">)) {
    return clean as Exclude<ExplainerDomainKind, "auto">;
  }
  if (/climate|carbon|emiss|warm|energy|solar|wind|net_zero|co2|greenhouse/.test(clean)) return "climate";
  if (/comp|salary|equity|bonus|commission|ote|vest|payroll|incentive/.test(clean)) return "compensation";
  if (/populat|demograph|epidemic|sir|logistic|species|predator|birth|mortal/.test(clean)) return "population";
  if (/pric|saas|arr|ltv|cac|churn|margin|tier|discount|revenue|elasticit/.test(clean)) return "pricing";
  if (/chem|titrat|acid_base|buffer|henderson|pka|ph\b|equilib|le_chatelier|arrhenius|kinetics|molarit|enthalp|gibbs|nernst|electrochem|stoich|solubil|ksp|ideal_gas/.test(clean)) return "chemistry";
  if (/math|calc|algebra|trig|fourier|function|integral|deriv|probab|stat/.test(clean)) return "math";
  if (/phys|kinemat|projectil|pendul|spring|orbit|optic|circuit|thermo|wave|force/.test(clean)) return "physics";
  if (/financ|invest|loan|mortgag|retire|compound|portfolio|dcf|valuation|budget/.test(clean)) return "finance";
  return "systems";
}

export function inferExplainerDomainFromText(text: string): Exclude<ExplainerDomainKind, "auto"> {
  const lower = String(text || "").toLowerCase();
  const scores: Array<{ domain: Exclude<ExplainerDomainKind, "auto">; rx: RegExp }> = [
    { domain: "climate", rx: /\b(climate|carbon|co2|emissions|warming|renewable|solar|net[- ]zero|fossil|greenhouse|tipping point|temperature anomaly|methane)\b/g },
    { domain: "compensation", rx: /\b(compensation|salary|commission|quota|accelerator|equity|rsu|vesting|bonus|ote|total comp|pay band|stock option)\b/g },
    { domain: "population", rx: /\b(population|carrying capacity|logistic|birth rate|death rate|fertility|migration|epidemic|sir model|herd immunity|demographic|predator)\b/g },
    { domain: "pricing", rx: /\b(pricing|tier|saas|arr|mrr|churn|ltv|cac|gross margin|discount|arpu|elasticity|subscription|paywall|freemium)\b/g },
    { domain: "chemistry", rx: /\b(chemistry|titration|ph|pka|pkb|buffer|henderson[- ]hasselbalch|equilibrium|le\s+chatelier|kc|kp|ksp|arrhenius|kinetics|activation\s+energy|ideal\s+gas|pv\s*=\s*nrt|molarity|molality|enthalpy|gibbs|nernst|electrochemistry|stoichiometry|solubility|acid[- ]base|weak\s+acid|weak\s+base|equivalence\s+point)\b/g },
    { domain: "physics", rx: /\b(velocity|acceleration|gravity|projectile|pendulum|harmonic|spring|momentum|kinetic|potential energy|drag|orbit|wavelength|frequency|voltage|resistor)\b/g },
    { domain: "math", rx: /\b(equation|polynomial|derivative|integral|sine|cosine|parabola|eigen|matrix|fourier|probability|distribution|logarithm|exponential)\b/g },
    { domain: "finance", rx: /\b(compound interest|mortgage|amortization|dcf|npv|irr|cash flow|inflation|portfolio|retirement|yield|runway|burn rate)\b/g },
  ];
  let bestDomain: Exclude<ExplainerDomainKind, "auto"> = "systems";
  let bestScore = 0;
  for (const entry of scores) {
    const matches = lower.match(entry.rx);
    const count = matches ? matches.length : 0;
    if (count > bestScore) {
      bestScore = count;
      bestDomain = entry.domain;
    }
  }
  return bestDomain;
}

export function explainerDomainLabel(domain: Exclude<ExplainerDomainKind, "auto">): string {
  switch (domain) {
    case "climate": return "Climate Model";
    case "compensation": return "Comp Plan";
    case "population": return "Population Model";
    case "pricing": return "Pricing Scenario";
    case "math": return "Math Model";
    case "physics": return "Physics Model";
    case "chemistry": return "Chemistry";
    case "finance": return "Financial Model";
    case "systems": return "Systems Model";
  }
}

export function briefExplainerReportIdForItem(actionItemId: string): string {
  return `wp_exp_${safeSeg(actionItemId, "item")}`.slice(0, 64);
}

export function getExplainerVariant(
  report: WhitePaperReport,
  variantId?: string,
): InteractiveExplainerVariant | undefined {
  const list = Array.isArray(report.explainerVariants) ? report.explainerVariants : [];
  if (list.length === 0) return undefined;
  const cleanId = String(variantId || "").trim();
  if (cleanId) {
    const found = list.find(v => v.id === cleanId);
    if (found) return found;
  }
  if (report.explainerActiveVariantId) {
    const active = list.find(v => v.id === report.explainerActiveVariantId);
    if (active) return active;
  }
  return list[list.length - 1];
}

// ---- 3. Safe Recursive-Descent Multi-Variable Expression Evaluator ---------

type ExprTokenKind = "num" | "ident" | "op" | "lparen" | "rparen" | "comma";
interface ExprToken {
  kind: ExprTokenKind;
  value: string;
}

const EXPR_BUILTINS = new Set([
  "min", "max", "clamp", "if",
  "abs", "sqrt", "cbrt", "pow", "exp", "ln", "log", "log10", "log2",
  "sin", "cos", "tan", "asin", "acos", "atan", "sinh", "cosh", "tanh",
  "floor", "ceil", "round", "sign", "lerp", "step", "smoothstep", "pmt", "fv",
]);

function tokenizeExplainerExpr(raw: string): ExprToken[] {
  const s = String(raw || "")
    .trim()
    .replace(/−|–|—/g, "-")
    .replace(/×|·/g, "*")
    .replace(/÷/g, "/")
    .replace(/≤/g, "<=")
    .replace(/≥/g, ">=")
    .replace(/≠/g, "!=")
    .replace(/\*\*/g, "^");
  const tokens: ExprToken[] = [];
  let i = 0;
  while (i < s.length) {
    if (tokens.length >= MAX_EXPR_TOKENS) {
      throw new Error("Expression exceeds maximum token limit");
    }
    const ch = s[i];
    if (/\s/.test(ch)) {
      i++;
      continue;
    }
    const two = s.slice(i, i + 2);
    if (two === "<=" || two === ">=" || two === "==" || two === "!=" || two === "&&" || two === "||") {
      tokens.push({ kind: "op", value: two });
      i += 2;
      continue;
    }
    if ("+-*/^<>!".includes(ch)) {
      tokens.push({ kind: "op", value: ch });
      i++;
      continue;
    }
    if (ch === "(") {
      tokens.push({ kind: "lparen", value: "(" });
      i++;
      continue;
    }
    if (ch === ")") {
      tokens.push({ kind: "rparen", value: ")" });
      i++;
      continue;
    }
    if (ch === ",") {
      tokens.push({ kind: "comma", value: "," });
      i++;
      continue;
    }
    if (/[0-9.]/.test(ch)) {
      let j = i;
      let dots = 0;
      while (j < s.length && /[0-9.]/.test(s[j])) {
        if (s[j] === ".") dots++;
        if (dots > 1) throw new Error(`Invalid numeric literal in "${raw}"`);
        j++;
      }
      if (j < s.length && (s[j] === "e" || s[j] === "E") && /[0-9+-]/.test(s[j + 1] || "")) {
        j++;
        if (s[j] === "+" || s[j] === "-") j++;
        while (j < s.length && /[0-9]/.test(s[j])) j++;
      }
      tokens.push({ kind: "num", value: s.slice(i, j) });
      i = j;
      continue;
    }
    if (/[a-zA-Z_]/.test(ch)) {
      let j = i;
      while (j < s.length && /[a-zA-Z0-9_]/.test(s[j])) j++;
      tokens.push({ kind: "ident", value: s.slice(i, j) });
      i = j;
      continue;
    }
    throw new Error(`Unsupported character "${ch}" in expression "${raw}"`);
  }
  return tokens;
}

type ExprAst =
  | { t: "num"; v: number }
  | { t: "var"; name: string }
  | { t: "unary"; op: "-" | "+" | "!"; a: ExprAst }
  | { t: "bin"; op: string; l: ExprAst; r: ExprAst }
  | { t: "call"; fn: string; args: ExprAst[] };

const parsedExprCache = new Map<string, ExprAst>();

export function parseExplainerExpr(raw: string): ExprAst {
  const key = String(raw || "").trim();
  const cached = parsedExprCache.get(key);
  if (cached) return cached;

  const tokens = tokenizeExplainerExpr(key);
  if (tokens.length === 0) throw new Error("Empty expression");
  let pos = 0;

  const peek = () => tokens[pos];
  const consume = () => tokens[pos++];

  function parseOr(depth: number): ExprAst {
    if (depth > MAX_AST_DEPTH) throw new Error("Expression too deeply nested");
    let left = parseAnd(depth + 1);
    while (peek()?.kind === "op" && peek()?.value === "||") {
      consume();
      left = { t: "bin", op: "||", l: left, r: parseAnd(depth + 1) };
    }
    return left;
  }

  function parseAnd(depth: number): ExprAst {
    let left = parseCmp(depth + 1);
    while (peek()?.kind === "op" && peek()?.value === "&&") {
      consume();
      left = { t: "bin", op: "&&", l: left, r: parseCmp(depth + 1) };
    }
    return left;
  }

  function parseCmp(depth: number): ExprAst {
    let left = parseAdd(depth + 1);
    while (peek()?.kind === "op" && ["<", "<=", ">", ">=", "==", "!="].includes(peek()!.value)) {
      const op = consume()!.value;
      left = { t: "bin", op, l: left, r: parseAdd(depth + 1) };
    }
    return left;
  }

  function parseAdd(depth: number): ExprAst {
    let left = parseMul(depth + 1);
    while (peek()?.kind === "op" && (peek()!.value === "+" || peek()!.value === "-")) {
      const op = consume()!.value;
      left = { t: "bin", op, l: left, r: parseMul(depth + 1) };
    }
    return left;
  }

  function parseMul(depth: number): ExprAst {
    let left = parsePow(depth + 1);
    while (peek()?.kind === "op" && (peek()!.value === "*" || peek()!.value === "/")) {
      const op = consume()!.value;
      left = { t: "bin", op, l: left, r: parsePow(depth + 1) };
    }
    return left;
  }

  function parsePow(depth: number): ExprAst {
    let left = parseUnary(depth + 1);
    if (peek()?.kind === "op" && peek()!.value === "^") {
      consume();
      // Right-associative exponentiation
      left = { t: "bin", op: "^", l: left, r: parsePow(depth + 1) };
    }
    return left;
  }

  function parseUnary(depth: number): ExprAst {
    if (depth > MAX_AST_DEPTH) throw new Error("Expression too deeply nested");
    if (peek()?.kind === "op" && (peek()!.value === "-" || peek()!.value === "+" || peek()!.value === "!")) {
      const op = consume()!.value as "-" | "+" | "!";
      return { t: "unary", op, a: parseUnary(depth + 1) };
    }
    return parsePrimary(depth + 1);
  }

  function parsePrimary(depth: number): ExprAst {
    const tok = peek();
    if (!tok) throw new Error(`Unexpected end of expression "${raw}"`);
    if (tok.kind === "num") {
      consume();
      const v = Number(tok.value);
      if (!Number.isFinite(v)) throw new Error(`Invalid number "${tok.value}"`);
      return { t: "num", v };
    }
    if (tok.kind === "ident") {
      consume();
      const lower = tok.value.toLowerCase();
      if (peek()?.kind === "lparen") {
        if (!EXPR_BUILTINS.has(lower)) {
          throw new Error(`Unsupported function "${tok.value}"`);
        }
        consume(); // '('
        const args: ExprAst[] = [];
        if (peek()?.kind !== "rparen") {
          while (true) {
            args.push(parseOr(depth + 1));
            if (peek()?.kind === "comma") {
              consume();
              continue;
            }
            break;
          }
        }
        if (peek()?.kind !== "rparen") {
          throw new Error(`Missing closing ')' for ${tok.value}(...)`);
        }
        consume();
        return { t: "call", fn: lower, args };
      }
      if (lower === "pi") return { t: "num", v: Math.PI };
      if (lower === "e") return { t: "num", v: Math.E };
      if (lower === "true") return { t: "num", v: 1 };
      if (lower === "false") return { t: "num", v: 0 };
      return { t: "var", name: tok.value };
    }
    if (tok.kind === "lparen") {
      consume();
      const inner = parseOr(depth + 1);
      if (peek()?.kind !== "rparen") {
        throw new Error(`Unmatched '(' in "${raw}"`);
      }
      consume();
      return inner;
    }
    throw new Error(`Unexpected token "${tok.value}" in "${raw}"`);
  }

  const ast = parseOr(0);
  if (pos < tokens.length) {
    throw new Error(`Unexpected trailing token "${tokens[pos].value}" in "${raw}"`);
  }
  if (parsedExprCache.size > 1500) parsedExprCache.clear();
  parsedExprCache.set(key, ast);
  return ast;
}

function evalAst(node: ExprAst, scope: Record<string, number>): number {
  switch (node.t) {
    case "num":
      return node.v;
    case "var": {
      const direct = scope[node.name];
      if (typeof direct === "number" && Number.isFinite(direct)) return direct;
      const lower = scope[node.name.toLowerCase()];
      if (typeof lower === "number" && Number.isFinite(lower)) return lower;
      return 0;
    }
    case "unary": {
      const v = evalAst(node.a, scope);
      if (node.op === "-") return -v;
      if (node.op === "+") return v;
      return v === 0 ? 1 : 0;
    }
    case "bin": {
      const l = evalAst(node.l, scope);
      if (node.op === "&&") return l !== 0 && evalAst(node.r, scope) !== 0 ? 1 : 0;
      if (node.op === "||") return l !== 0 || evalAst(node.r, scope) !== 0 ? 1 : 0;
      const r = evalAst(node.r, scope);
      switch (node.op) {
        case "+": return l + r;
        case "-": return l - r;
        case "*": return l * r;
        case "/": return Math.abs(r) < 1e-12 ? 0 : l / r;
        case "^": return Math.pow(l, r);
        case "<": return l < r ? 1 : 0;
        case "<=": return l <= r ? 1 : 0;
        case ">": return l > r ? 1 : 0;
        case ">=": return l >= r ? 1 : 0;
        case "==": return Math.abs(l - r) < 1e-9 ? 1 : 0;
        case "!=": return Math.abs(l - r) >= 1e-9 ? 1 : 0;
        default: return 0;
      }
    }
    case "call": {
      if (node.fn === "if") {
        const cond = node.args[0] ? evalAst(node.args[0], scope) : 0;
        return cond !== 0
          ? (node.args[1] ? evalAst(node.args[1], scope) : 1)
          : (node.args[2] ? evalAst(node.args[2], scope) : 0);
      }
      const a = node.args.map(arg => evalAst(arg, scope));
      const a0 = a[0] ?? 0;
      const a1 = a[1] ?? 0;
      const a2 = a[2] ?? 0;
      switch (node.fn) {
        case "min": return a.length ? Math.min(...a) : 0;
        case "max": return a.length ? Math.max(...a) : 0;
        case "clamp": return Math.min(Math.max(a0, a1), a2);
        case "abs": return Math.abs(a0);
        case "sqrt": return a0 < 0 ? 0 : Math.sqrt(a0);
        case "cbrt": return Math.cbrt(a0);
        case "pow": return Math.pow(a0, a1);
        case "exp": return Math.exp(Math.max(-60, Math.min(60, a0)));
        case "ln":
        case "log": return a0 <= 0 ? 0 : Math.log(a0);
        case "log10": return a0 <= 0 ? 0 : Math.log10(a0);
        case "log2": return a0 <= 0 ? 0 : Math.log2(a0);
        case "sin": return Math.sin(a0);
        case "cos": return Math.cos(a0);
        case "tan": return Math.tan(a0);
        case "asin": return Math.asin(Math.max(-1, Math.min(1, a0)));
        case "acos": return Math.acos(Math.max(-1, Math.min(1, a0)));
        case "atan": return Math.atan(a0);
        case "sinh": return Math.sinh(a0);
        case "cosh": return Math.cosh(a0);
        case "tanh": return Math.tanh(a0);
        case "floor": return Math.floor(a0);
        case "ceil": return Math.ceil(a0);
        case "round": return Math.round(a0);
        case "sign": return Math.sign(a0);
        case "lerp": return a0 + (a1 - a0) * a2;
        case "step": return a1 >= a0 ? 1 : 0;
        case "smoothstep": {
          const t = Math.max(0, Math.min(1, Math.abs(a1 - a0) < 1e-9 ? 0 : (a2 - a0) / (a1 - a0)));
          return t * t * (3 - 2 * t);
        }
        case "pmt": {
          // pmt(rate, nper, pv)
          const r = a0;
          const n = Math.max(1, a1);
          const pv = a2;
          if (Math.abs(r) < 1e-9) return pv / n;
          return (pv * r) / (1 - Math.pow(1 + r, -n));
        }
        case "fv": {
          // fv(rate, nper, pmt, pv)
          const r = a0;
          const n = Math.max(0, a1);
          const pmt = a2;
          const pv = a[3] ?? 0;
          if (Math.abs(r) < 1e-9) return pv + pmt * n;
          const g = Math.pow(1 + r, n);
          return pv * g + pmt * ((g - 1) / r);
        }
        default:
          return 0;
      }
    }
  }
}

export function evaluateExplainerExpr(raw: string, scope: Record<string, number>): number {
  const ast = parseExplainerExpr(raw);
  const val = evalAst(ast, scope);
  return Number.isFinite(val) ? val : 0;
}

// ---- 4. Deterministic Simulator & Verification Gate ------------------------

export function simulateExplainerSpec(
  spec: InteractiveExplainerSpec,
  overrideControlValues?: Record<string, number>,
): ExplainerSimulationSnapshot {
  const scope: Record<string, number> = {};
  for (const c of spec.controls) {
    const rawVal = overrideControlValues && typeof overrideControlValues[c.id] === "number"
      ? overrideControlValues[c.id]
      : c.defaultValue;
    scope[c.id] = Number.isFinite(rawVal) ? rawVal : c.defaultValue;
  }

  for (const d of spec.derived || []) {
    scope[d.id] = evaluateExplainerExpr(d.expr, scope);
  }

  const seriesX: number[] = [];
  const seriesValues: Record<string, number[]> = {};

  if (spec.seriesModel) {
    const m = spec.seriesModel;
    const steps = Math.max(MIN_SIM_STEPS, Math.min(MAX_SIM_STEPS, Math.round(m.steps || 30)));
    const xStart = Number.isFinite(m.xStart) ? m.xStart : 0;
    const xEnd = Number.isFinite(m.xEnd) && m.xEnd !== xStart ? m.xEnd : xStart + 10;
    const dt = (xEnd - xStart) / steps;
    const xVar = m.xVar || "t";

    if (m.mode === "recurrence" && Array.isArray(m.states) && m.states.length > 0) {
      const curStates: Record<string, number> = {};
      for (const st of m.states) {
        let initVal = evaluateExplainerExpr(st.initialExpr, scope);
        if (typeof st.min === "number") initVal = Math.max(st.min, initVal);
        if (typeof st.max === "number") initVal = Math.min(st.max, initVal);
        curStates[st.id] = initVal;
        seriesValues[st.id] = [];
      }
      for (const out of m.stepOutputs || []) {
        seriesValues[out.id] = [];
      }

      for (let i = 0; i <= steps; i++) {
        const x = xStart + dt * i;
        seriesX.push(x);
        const stepScope: Record<string, number> = {
          ...scope,
          ...curStates,
          [xVar]: x,
          dt,
          stepIndex: i,
          stepFraction: i / steps,
        };
        for (const st of m.states) {
          seriesValues[st.id].push(curStates[st.id]);
        }
        for (const out of m.stepOutputs || []) {
          const val = evaluateExplainerExpr(out.expr, stepScope);
          stepScope[out.id] = val;
          seriesValues[out.id].push(val);
        }
        if (i < steps) {
          const nextStates: Record<string, number> = {};
          for (const st of m.states) {
            let nxt = evaluateExplainerExpr(st.nextExpr, stepScope);
            if (typeof st.min === "number") nxt = Math.max(st.min, nxt);
            if (typeof st.max === "number") nxt = Math.min(st.max, nxt);
            nextStates[st.id] = Number.isFinite(nxt) ? nxt : curStates[st.id];
          }
          Object.assign(curStates, nextStates);
        }
      }
    } else {
      const outs = m.outputs || [];
      for (const out of outs) {
        seriesValues[out.id] = [];
      }
      for (let i = 0; i <= steps; i++) {
        const x = xStart + dt * i;
        seriesX.push(x);
        const stepScope: Record<string, number> = {
          ...scope,
          [xVar]: x,
          dt,
          stepIndex: i,
          stepFraction: i / steps,
        };
        for (const out of outs) {
          const val = evaluateExplainerExpr(out.expr, stepScope);
          stepScope[out.id] = val;
          seriesValues[out.id].push(val);
        }
      }
    }

    // Expose series summary metrics back to root scope for KPIs, visuals & inline prose tokens
    for (const [sid, arr] of Object.entries(seriesValues)) {
      if (arr.length === 0) continue;
      let minV = arr[0];
      let maxV = arr[0];
      let sumV = 0;
      let peakIdx = 0;
      for (let i = 0; i < arr.length; i++) {
        const v = arr[i];
        sumV += v;
        if (v < minV) minV = v;
        if (v > maxV) {
          maxV = v;
          peakIdx = i;
        }
      }
      scope[`${sid}_initial`] = arr[0];
      scope[`${sid}_final`] = arr[arr.length - 1];
      scope[`${sid}_min`] = minV;
      scope[`${sid}_max`] = maxV;
      scope[`${sid}_sum`] = sumV;
      scope[`${sid}_avg`] = sumV / arr.length;
      scope[`${sid}_peak_x`] = seriesX[peakIdx] ?? xStart;
    }
  }

  // Re-evaluate derived variables that reference series aggregates (e.g. *_final)
  for (const d of spec.derived || []) {
    scope[d.id] = evaluateExplainerExpr(d.expr, scope);
  }

  const kpis: Record<string, number> = {};
  for (const k of spec.kpis || []) {
    const val = evaluateExplainerExpr(k.expr, scope);
    kpis[k.id] = val;
    scope[k.id] = val;
  }

  return { scope, seriesX, seriesValues, kpis };
}

export function validateAndSimulateExplainerSpec(spec: InteractiveExplainerSpec): ExplainerValidationReport {
  const errors: string[] = [];
  if (!spec.title?.trim()) errors.push("Missing explainer title");
  if (!Array.isArray(spec.controls) || spec.controls.length < 2) {
    errors.push("Explainer must define at least 2 interactive controls");
  }
  if (!Array.isArray(spec.visuals) || spec.visuals.length < 1) {
    errors.push("Explainer must define at least 1 reactive visual");
  }
  if (!Array.isArray(spec.kpis) || spec.kpis.length < 1) {
    errors.push("Explainer must define at least 1 KPI readout");
  }

  // Validate all expressions parse cleanly
  const checkExpr = (label: string, expr?: string) => {
    if (!expr?.trim()) {
      errors.push(`Empty expression for ${label}`);
      return;
    }
    try {
      parseExplainerExpr(expr);
    } catch (err: any) {
      errors.push(`Invalid expression for ${label}: ${err?.message || err}`);
    }
  };

  for (const d of spec.derived || []) checkExpr(`derived.${d.id}`, d.expr);
  for (const k of spec.kpis || []) checkExpr(`kpi.${k.id}`, k.expr);
  if (spec.seriesModel) {
    for (const o of spec.seriesModel.outputs || []) checkExpr(`series.${o.id}`, o.expr);
    for (const st of spec.seriesModel.states || []) {
      checkExpr(`state.${st.id}.initial`, st.initialExpr);
      checkExpr(`state.${st.id}.next`, st.nextExpr);
    }
    for (const o of spec.seriesModel.stepOutputs || []) checkExpr(`stepOutput.${o.id}`, o.expr);
  }
  for (const v of spec.visuals || []) {
    for (const item of v.items || []) checkExpr(`visual.${v.id}.${item.label}`, item.expr);
    for (const c of v.curves || []) {
      checkExpr(`visual.${v.id}.${c.label}`, c.expr);
      if (c.xExpr) checkExpr(`visual.${v.id}.${c.label}.xExpr`, c.xExpr);
    }
    for (const n of v.nodes || []) {
      checkExpr(`diagram.${v.id}.node.${n.id}`, n.valueExpr);
      if (n.maxExpr) checkExpr(`diagram.${v.id}.node.${n.id}.max`, n.maxExpr);
    }
    for (const f of v.flows || []) checkExpr(`diagram.${v.id}.flow.${f.label}`, f.valueExpr);
    if (v.kind === "sensitivity_tornado" && v.targetExpr) {
      checkExpr(`tornado.${v.id}.target`, v.targetExpr);
    }
  }

  let baselineSnapshot: ExplainerSimulationSnapshot = { scope: {}, seriesX: [], seriesValues: {}, kpis: {} };
  const responsiveControlIds: string[] = [];

  if (errors.length === 0) {
    const baselineValues = spec.presets?.[0]?.values;
    baselineSnapshot = simulateExplainerSpec(spec, baselineValues);

    // Check presets produce finite outputs
    for (const preset of spec.presets || []) {
      const snap = simulateExplainerSpec(spec, preset.values);
      for (const [k, v] of Object.entries(snap.kpis)) {
        if (!Number.isFinite(v)) errors.push(`Preset "${preset.name}" produced non-finite KPI "${k}"`);
      }
    }

    // Check control responsiveness across min/max perturbations
    const baseKpiSig = JSON.stringify(
      Object.entries(baselineSnapshot.kpis).map(([k, v]) => [k, Math.round(v * 10000)]),
    );
    const baseSeriesSig = JSON.stringify(
      Object.entries(baselineSnapshot.seriesValues).map(([k, arr]) => [
        k,
        arr.length ? Math.round(arr[arr.length - 1] * 10000) : 0,
      ]),
    );

    for (const c of spec.controls || []) {
      const probes: number[] = [];
      if (c.kind === "toggle") {
        probes.push(c.defaultValue ? 0 : 1);
      } else if (c.kind === "select" && c.options?.length) {
        for (const opt of c.options) {
          if (opt.value !== c.defaultValue) probes.push(opt.value);
        }
      } else {
        if (typeof c.min === "number" && c.min !== c.defaultValue) probes.push(c.min);
        if (typeof c.max === "number" && c.max !== c.defaultValue) probes.push(c.max);
      }

      let moved = false;
      for (const p of probes) {
        const snap = simulateExplainerSpec(spec, { ...(baselineValues || {}), [c.id]: p });
        const kSig = JSON.stringify(Object.entries(snap.kpis).map(([k, v]) => [k, Math.round(v * 10000)]));
        const sSig = JSON.stringify(
          Object.entries(snap.seriesValues).map(([k, arr]) => [
            k,
            arr.length ? Math.round(arr[arr.length - 1] * 10000) : 0,
          ]),
        );
        if (kSig !== baseKpiSig || sSig !== baseSeriesSig) {
          moved = true;
          break;
        }
      }
      if (moved) responsiveControlIds.push(c.id);
    }

    if (responsiveControlIds.length === 0) {
      errors.push("No interactive controls change any KPI or series output");
    }
  }

  return {
    valid: errors.length === 0,
    errors,
    responsiveControlIds,
    baselineSnapshot,
  };
}

// ---- 5. Rich Domain-Specific Deterministic Fallbacks -----------------------

export function buildChemistryFallbackSpec(opts: {
  title: string;
  abstract?: string;
}): InteractiveExplainerSpec {
  const title = (opts.title || "Acid–Base Titration & Buffer Lab").trim().slice(0, 110);
  return {
    title,
    subtitle: "Interactive Weak-Acid Titration, Henderson–Hasselbalch Buffer Zone & Speciation Lab",
    domain: "chemistry",
    thesis:
      "Adjust weak-acid molarity, sample volume, pKa, strong-base titrant molarity, and added titrant volume to watch the titration S-curve, Henderson–Hasselbalch buffer plateau, equivalence point, and conjugate-base speciation update live.",
    controls: [
      {
        id: "acid_molarity",
        label: "Weak Acid Molarity [HA]₀",
        kind: "slider",
        group: "Acid Solution",
        min: 0.05,
        max: 0.5,
        step: 0.01,
        defaultValue: 0.1,
        unit: "M",
        format: "decimal2",
        help: "Initial analytical concentration of monoprotic weak acid HA.",
      },
      {
        id: "acid_volume_ml",
        label: "Acid Sample Volume (Vₐ)",
        kind: "slider",
        group: "Acid Solution",
        min: 10,
        max: 100,
        step: 5,
        defaultValue: 50,
        unit: "mL",
        format: "integer",
        help: "Volume of weak-acid analyte pipetted into the flask.",
      },
      {
        id: "pka",
        label: "Acid Dissociation pKₐ",
        kind: "slider",
        group: "Acid Identity",
        min: 2.0,
        max: 10.5,
        step: 0.05,
        defaultValue: 4.76,
        format: "decimal2",
        help: "Lower pKa means stronger acid; half-equivalence always occurs at pH = pKa.",
      },
      {
        id: "base_molarity",
        label: "Strong Base Titrant [NaOH]",
        kind: "slider",
        group: "Strong Base Titrant",
        min: 0.05,
        max: 0.5,
        step: 0.01,
        defaultValue: 0.1,
        unit: "M",
        format: "decimal2",
        help: "Standardized strong-base concentration in the buret.",
      },
      {
        id: "titrant_added_ml",
        label: "Titrant Volume Added (V_b)",
        kind: "slider",
        group: "Strong Base Titrant",
        min: 0,
        max: 100,
        step: 1,
        defaultValue: 25,
        unit: "mL",
        format: "decimal1",
        help: "Current volume of strong base dispensed from the buret.",
      },
    ],
    presets: [
      {
        id: "acetic_acid",
        name: "Acetic Acid (pKa 4.76)",
        description: "0.10 M CH₃COOH (50 mL) titrated with 0.10 M NaOH, paused at the half-equivalence buffer midpoint.",
        values: { acid_molarity: 0.1, acid_volume_ml: 50, pka: 4.76, base_molarity: 0.1, titrant_added_ml: 25 },
      },
      {
        id: "formic_acid",
        name: "Formic Acid (pKa 3.75)",
        description: "0.15 M HCOOH (40 mL) with stronger acidity and a 60 mL equivalence point.",
        values: { acid_molarity: 0.15, acid_volume_ml: 40, pka: 3.75, base_molarity: 0.1, titrant_added_ml: 30 },
      },
      {
        id: "ammonium_ion",
        name: "Ammonium Ion (pKa 9.25)",
        description: "0.10 M NH₄⁺ (50 mL) forming an alkaline NH₄⁺/NH₃ buffer centered at pH 9.25.",
        values: { acid_molarity: 0.1, acid_volume_ml: 50, pka: 9.25, base_molarity: 0.1, titrant_added_ml: 25 },
      },
    ],
    derived: [
      { id: "ka", expr: "pow(10, -pka)", label: "Acid Constant Ka" },
      { id: "kb", expr: "pow(10, -(14 - pka))", label: "Conjugate Base Kb" },
      { id: "n_acid", expr: "acid_molarity * (acid_volume_ml / 1000)", label: "Initial Moles HA", unit: "mol" },
      { id: "v_eq_ml", expr: "(acid_molarity * acid_volume_ml) / max(0.001, base_molarity)", label: "Equivalence Volume", unit: "mL", format: "decimal1" },
      { id: "v_half_eq_ml", expr: "v_eq_ml / 2", label: "Half-Equivalence Volume", unit: "mL", format: "decimal1" },
      { id: "ca_eq", expr: "n_acid / max(0.001, (acid_volume_ml + v_eq_ml) / 1000)" },
      { id: "oh_eq_raw", expr: "(2 * kb * ca_eq) / (kb + sqrt(kb * kb + 4 * kb * ca_eq))" },
      { id: "oh_eq", expr: "(oh_eq_raw + sqrt(oh_eq_raw * oh_eq_raw + 4e-14)) / 2" },
      { id: "ph_at_eq", expr: "clamp(14 + log10(max(1e-14, oh_eq)), 0, 14)", label: "Equivalence pH", format: "decimal2" },
      { id: "v_tot_cur", expr: "max(0.001, (acid_volume_ml + titrant_added_ml) / 1000)" },
      { id: "ca_cur", expr: "n_acid / v_tot_cur" },
      { id: "cb_cur", expr: "(base_molarity * (titrant_added_ml / 1000)) / v_tot_cur" },
      { id: "h_cur_pre", expr: "(2 * ka * max(0, ca_cur - cb_cur)) / ((cb_cur + ka) + sqrt((cb_cur + ka) ^ 2 + 4 * ka * max(0, ca_cur - cb_cur)))" },
      { id: "exc_cur", expr: "max(0, cb_cur - ca_cur)" },
      { id: "oh_cur_post_raw", expr: "if(exc_cur >= kb, ((exc_cur - kb) + sqrt((exc_cur - kb) ^ 2 + 4 * kb * cb_cur)) / 2, (2 * kb * cb_cur) / ((kb - exc_cur) + sqrt((kb - exc_cur) ^ 2 + 4 * kb * cb_cur)))" },
      { id: "oh_cur_post", expr: "(oh_cur_post_raw + sqrt(oh_cur_post_raw * oh_cur_post_raw + 4e-14)) / 2" },
      { id: "current_ph", expr: "clamp(if(cb_cur < ca_cur - 1e-7, min(ph_at_eq, -log10(max(1e-14, h_cur_pre))), 14 + log10(max(1e-14, oh_cur_post))), 0, 14)", label: "Current pH", format: "decimal2" },
      { id: "buffer_zone_ratio", expr: "1 / (cosh(1.1512925 * clamp(abs(current_ph - pka), 0, 15)) ^ 2)", label: "Buffer Capacity Zone", format: "percent" },
      { id: "alpha_ha_cur", expr: "1 / (1 + pow(10, clamp(current_ph - pka, -12, 12)))", format: "percent" },
      { id: "alpha_a_cur", expr: "1 / (1 + pow(10, clamp(pka - current_ph, -12, 12)))", format: "percent" },
      { id: "conc_ha_mm", expr: "ca_cur * alpha_ha_cur * 1000", unit: "mM", format: "decimal1" },
      { id: "conc_a_mm", expr: "ca_cur * alpha_a_cur * 1000", unit: "mM", format: "decimal1" },
      { id: "conc_oh_mm", expr: "pow(10, -(14 - current_ph)) * 1000", unit: "mM", format: "decimal1" },
      { id: "buffer_cap_mm", expr: "0.57565 * ca_cur * buffer_zone_ratio * 1000", unit: "mM/pH", format: "decimal1" },
    ],
    seriesModel: {
      mode: "sweep",
      xVar: "v_base",
      xLabel: "Strong Base Added (mL)",
      xUnit: "mL",
      xStart: 0,
      xEnd: 100,
      steps: 100,
      outputs: [
        {
          id: "s_ca",
          label: "Formal Acid [HA]tot (M)",
          expr: "(acid_molarity * acid_volume_ml) / (acid_volume_ml + v_base)",
          colorRole: "muted",
          format: "decimal2",
        },
        {
          id: "s_cb",
          label: "Formal Base [Na+] (M)",
          expr: "(base_molarity * v_base) / (acid_volume_ml + v_base)",
          colorRole: "muted",
          format: "decimal2",
        },
        {
          id: "s_h_pre",
          label: "Pre-Equivalence [H+]",
          expr: "(2 * ka * max(0, s_ca - s_cb)) / (s_cb + ka + sqrt((s_cb + ka) ^ 2 + 4 * ka * max(0, s_ca - s_cb)))",
          colorRole: "muted",
          format: "decimal2",
        },
        {
          id: "s_oh_post",
          label: "Post-Equivalence [OH-]",
          expr: "max(1e-7, (s_cb - s_ca - kb + sqrt((s_cb - s_ca - kb) ^ 2 + 4 * kb * s_cb)) / 2)",
          colorRole: "muted",
          format: "decimal2",
        },
        {
          id: "curve_ph",
          label: "Titration Curve pH",
          expr: "clamp(if(s_cb < s_ca - 1e-7, min(ph_at_eq, -log10(max(1e-14, s_h_pre))), 14 + log10(s_oh_post)), 0, 14)",
          colorRole: "accent",
          format: "decimal2",
        },
        {
          id: "frac_ha",
          label: "Fraction Weak Acid (HA)",
          expr: "1 / (1 + pow(10, clamp(curve_ph - pka, -12, 12)))",
          colorRole: "secondary",
          format: "percent",
        },
        {
          id: "frac_a",
          label: "Fraction Conjugate Base (A⁻)",
          expr: "1 / (1 + pow(10, clamp(pka - curve_ph, -12, 12)))",
          colorRole: "tertiary",
          format: "percent",
        },
        {
          id: "buf_strength",
          label: "Buffer Capacity (% of Peak)",
          expr: "1 / (cosh(1.1512925 * clamp(abs(curve_ph - pka), 0, 15)) ^ 2)",
          colorRole: "accent",
          format: "percent",
        },
      ],
    },
    kpis: [
      { id: "kpi_v_eq", label: "Equivalence Volume", expr: "v_eq_ml", unit: "mL", format: "decimal1", goodDirection: "neutral" },
      { id: "kpi_ph", label: "Current pH", expr: "current_ph", format: "decimal2", goodDirection: "neutral" },
      { id: "kpi_buffer_zone", label: "Buffer Capacity Zone", expr: "buffer_zone_ratio", format: "percent", goodDirection: "up" },
      { id: "kpi_ph_eq", label: "Equivalence pH", expr: "ph_at_eq", format: "decimal2", goodDirection: "neutral" },
    ],
    visuals: [
      {
        id: "v_titration",
        kind: "line_area",
        title: "Weak-Acid Titration Curve: pH vs. Strong Base Added (mL)",
        subtitle: "Flat Henderson–Hasselbalch buffer region centered at pH = pKa, followed by sharp equivalence inflection",
        seriesIds: ["curve_ph"],
        format: "decimal2",
        referenceY: 7.0,
        referenceLabel: "Neutral pH 7.0",
      },
      {
        id: "v_speciation",
        kind: "line_area",
        title: "Henderson–Hasselbalch Speciation & Buffer Capacity Zone",
        subtitle: "HA and A⁻ cross at 50%/50% right at the half-equivalence point where buffer capacity peaks at 100%",
        seriesIds: ["frac_ha", "frac_a", "buf_strength"],
        format: "percent",
        referenceY: 0.5,
        referenceLabel: "50% ([HA] = [A⁻])",
      },
      {
        id: "v_species_bar",
        kind: "bar",
        title: "Active Solution Composition at Added Base Volume",
        subtitle: "Concentrations (mM) and instantaneous Van Slyke buffer capacity β",
        unit: "mM",
        format: "decimal1",
        items: [
          { label: "Weak Acid [HA]", expr: "conc_ha_mm", colorRole: "secondary" },
          { label: "Conjugate [A⁻]", expr: "conc_a_mm", colorRole: "tertiary" },
          { label: "Excess [OH⁻]", expr: "conc_oh_mm", colorRole: "muted" },
          { label: "Buffer β (mM/pH)", expr: "buffer_cap_mm", colorRole: "accent" },
        ],
      },
      {
        id: "v_tornado",
        kind: "sensitivity_tornado",
        title: "Sensitivity: Which Parameter Shifts Current pH Most?",
        subtitle: "Each chemistry lever swept across its full range around active conditions",
        targetExpr: "current_ph",
        targetLabel: "Current pH",
        format: "decimal2",
      },
    ],
    sections: [
      {
        heading: "Henderson–Hasselbalch Buffer Plateau",
        body: "At {{titrant_added_ml}} of strong base added (equivalence occurs at {{kpi_v_eq}}, half-equivalence at {{v_half_eq_ml}}), the solution sits at pH {{kpi_ph}} with {{kpi_buffer_zone}} of maximum buffer capacity (β = {{buffer_cap_mm}}). Within pKa ± 1, the HA / A⁻ conjugate pair resists sudden pH swings.",
        formulaNote: "pH = pKa + log₁₀([A⁻] / [HA])   |   V_eq = (Mₐ · Vₐ) / M_b",
        presetId: "formic_acid",
        presetButtonLabel: "Switch to Formic Acid (pKa 3.75) →",
      },
      {
        heading: "Why Equivalence Lies Above pH 7",
        body: "At exact equivalence ({{kpi_v_eq}}), all HA has been converted to conjugate weak base A⁻, which hydrolyzes water to yield an alkaline equivalence pH of {{kpi_ph_eq}}. Comparing acids with higher pKa pushes both the buffer plateau and equivalence pH higher.",
        formulaNote: "A⁻ + H₂O ⇌ HA + OH⁻   |   Kb = Kw / Ka = 10^(pKa − 14)",
        presetId: "ammonium_ion",
        presetButtonLabel: "Compare Ammonium Ion (pKa 9.25) →",
      },
    ],
    sourceNotes: opts.abstract
      ? [opts.abstract.slice(0, 180)]
      : ["Exact mass-balance weak-acid + strong-base titration & Van Slyke buffer capacity model"],
  };
}

export function buildFallbackExplainerSpec(opts: {
  title: string;
  domain: Exclude<ExplainerDomainKind, "auto">;
  abstract?: string;
}): InteractiveExplainerSpec {
  const title = (opts.title || "Interactive Model").trim().slice(0, 110);
  switch (opts.domain) {
    case "chemistry":
      return buildChemistryFallbackSpec({ title, abstract: opts.abstract });
    case "climate":
      return {
        title,
        subtitle: "Global Emissions, Carbon Pricing & Warming Trajectory Simulator (2025–2100)",
        domain: "climate",
        thesis: "Explore how renewable adoption, carbon pricing, methane abatement, and carbon removal shift peak atmospheric warming and cumulative emissions through 2100.",
        controls: [
          { id: "renewable_rate", label: "Clean Energy Transition", kind: "slider", group: "Policy Levers", min: 1, max: 12, step: 0.5, defaultValue: 4.5, unit: "%/yr", format: "decimal1", help: "Annual compound displacement of fossil generation." },
          { id: "carbon_price", label: "Global Carbon Price", kind: "slider", group: "Policy Levers", min: 0, max: 200, step: 5, defaultValue: 45, unit: "$/tCO₂", format: "currency", help: "Weighted carbon price driving industrial efficiency." },
          { id: "methane_cut", label: "Rapid Methane Abatement", kind: "toggle", group: "Policy Levers", defaultValue: 0, onLabel: "Active (-45%)", offLabel: "Off", help: "Cuts near-term warming from oil, gas, and agriculture." },
          { id: "cdr_scale", label: "Carbon Removal Scale", kind: "select", group: "Technology", defaultValue: 2, options: [{ label: "Minimal (0.5 Gt)", value: 0.5 }, { label: "Moderate (2 Gt)", value: 2 }, { label: "Industrial (6 Gt)", value: 6 }, { label: "Moonshot (10 Gt)", value: 10 }] },
          { id: "sensitivity", label: "Climate Sensitivity", kind: "slider", group: "Earth System", min: 2.0, max: 4.5, step: 0.1, defaultValue: 3.0, unit: "°C / 2×CO₂", format: "decimal1" },
        ],
        presets: [
          { id: "baseline", name: "Current Policies", description: "Moderate clean energy growth and modest carbon pricing.", values: { renewable_rate: 4.5, carbon_price: 45, methane_cut: 0, cdr_scale: 2, sensitivity: 3.0 } },
          { id: "net_zero", name: "1.5°C Pathway", description: "Fast clean transition, strong carbon pricing, methane cuts, and industrial CDR.", values: { renewable_rate: 10.5, carbon_price: 150, methane_cut: 1, cdr_scale: 6, sensitivity: 3.0 } },
          { id: "delayed", name: "Delayed Action", description: "Slow transition with high earth-system sensitivity.", values: { renewable_rate: 2.0, carbon_price: 15, methane_cut: 0, cdr_scale: 0.5, sensitivity: 3.8 } },
        ],
        derived: [
          { id: "policy_decarb", expr: "(renewable_rate / 100) + (carbon_price / 4000)", label: "Effective Decarb Rate", format: "percent" },
          { id: "methane_offset_c", expr: "if(methane_cut, 0.22, 0)", label: "Methane Warming Avoided", unit: "°C", format: "decimal2" },
        ],
        seriesModel: {
          mode: "recurrence",
          xVar: "year",
          xLabel: "Year",
          xStart: 2025,
          xEnd: 2100,
          steps: 30,
          states: [
            { id: "gross_gt", label: "Gross Emissions (Gt/yr)", initialExpr: "40", nextExpr: "max(3, gross_gt * (1 - policy_decarb * dt))", min: 2, max: 65, colorRole: "muted", unit: "Gt", format: "decimal1" },
            { id: "cum_gt", label: "Cumulative CO₂ (Gt)", initialExpr: "2500", nextExpr: "cum_gt + (gross_gt - cdr_scale * clamp((year - 2025) / 30, 0, 1)) * dt", min: 2000, max: 9000, colorRole: "secondary", unit: "Gt", format: "integer" },
          ],
          stepOutputs: [
            { id: "net_gt", label: "Net Emissions (Gt/yr)", expr: "gross_gt - cdr_scale * clamp((year - 2025) / 30, 0, 1)", colorRole: "accent", unit: "Gt/yr", format: "decimal1" },
            { id: "warming_c", label: "Global Warming (°C)", expr: "max(1.1, 1.25 + ((cum_gt - 2500) * 0.00045 * (sensitivity / 3.0)) - methane_offset_c * clamp((year - 2025) / 25, 0, 1))", colorRole: "tertiary", unit: "°C", format: "decimal2" },
          ],
        },
        kpis: [
          { id: "kpi_warming", label: "2100 Warming", expr: "warming_c_final", unit: "°C", format: "decimal2", goodDirection: "down" },
          { id: "kpi_peak_warming", label: "Peak Warming", expr: "warming_c_max", unit: "°C", format: "decimal2", goodDirection: "down" },
          { id: "kpi_net_2100", label: "2100 Net CO₂", expr: "net_gt_final", unit: "Gt/yr", format: "decimal1", goodDirection: "down" },
          { id: "kpi_cum_co2", label: "Added CO₂ Budget", expr: "cum_gt_final - 2500", unit: "Gt", format: "integer", goodDirection: "down" },
        ],
        visuals: [
          { id: "v_warming", kind: "line_area", title: "Temperature Anomaly Trajectory (2025–2100)", subtitle: "Dashed curve shows Current Policies baseline", seriesIds: ["warming_c"], unit: "°C", format: "decimal2", referenceY: 2.0, referenceLabel: "2.0°C Paris Ceiling" },
          { id: "v_emissions", kind: "line_area", title: "Gross vs. Net Annual CO₂ Emissions", seriesIds: ["gross_gt", "net_gt"], unit: "Gt/yr", format: "decimal1", referenceY: 0, referenceLabel: "Net Zero" },
          {
            id: "v_system",
            kind: "system_diagram",
            title: "Carbon Budget Stock-and-Flow System",
            nodes: [
              { id: "n_gross", label: "Gross Emissions", valueExpr: "gross_gt_final", maxExpr: "45", unit: "Gt/yr", format: "decimal1", x: 16, y: 26, role: "input" },
              { id: "n_cdr", label: "Carbon Removal", valueExpr: "cdr_scale", maxExpr: "10", unit: "Gt/yr", format: "decimal1", x: 16, y: 76, role: "accent" },
              { id: "n_atm", label: "Cumulative CO₂", valueExpr: "cum_gt_final", maxExpr: "5500", unit: "Gt", format: "integer", x: 52, y: 50, role: "stock" },
              { id: "n_temp", label: "2100 Warming", valueExpr: "warming_c_final", maxExpr: "4.0", unit: "°C", format: "decimal2", x: 86, y: 50, role: "output" },
            ],
            flows: [
              { from: "n_gross", to: "n_atm", label: "Adds CO₂", valueExpr: "gross_gt_final", unit: "Gt/yr", format: "decimal1", polarity: "+" },
              { from: "n_cdr", to: "n_atm", label: "Removes", valueExpr: "cdr_scale", unit: "Gt/yr", format: "decimal1", polarity: "-" },
              { from: "n_atm", to: "n_temp", label: "Radiative Forcing", valueExpr: "warming_c_final", unit: "°C", format: "decimal2", polarity: "+" },
            ],
          },
          { id: "v_tornado", kind: "sensitivity_tornado", title: "What Moves 2100 Warming Most?", subtitle: "Each lever swept min → max around current settings", targetExpr: "warming_c_final", targetLabel: "2100 Warming (°C)", unit: "°C", format: "decimal2" },
        ],
        sections: [
          { heading: "Why Cumulative Carbon Governs Temperature", body: "Under your active levers, annual net emissions reach {{kpi_net_2100}} by 2100, adding {{kpi_cum_co2}} of cumulative carbon and driving global warming to {{kpi_warming}}.", formulaNote: "ΔT(t) ≈ 1.25°C + TCRE × ΔCumCO₂(t) × (ECS / 3.0) − MethaneOffset", presetId: "net_zero", presetButtonLabel: "Try 1.5°C Pathway →" },
          { heading: "Near-Term vs. Long-Term Levers", body: "Clean energy deployment compounds every year (effective decarb rate {{policy_decarb}}), whereas rapid methane abatement trims peak warming quickly by {{methane_offset_c}}.", presetId: "delayed", presetButtonLabel: "Compare Delayed Action →" },
        ],
        sourceNotes: opts.abstract ? [opts.abstract.slice(0, 180)] : ["Grounded stock-and-flow climate sensitivity model"],
      };

    case "compensation":
      return {
        title,
        subtitle: "Interactive Total Compensation, Accelerator & Equity Valuation Planner",
        domain: "compensation",
        thesis: "Adjust base salary, quota attainment, commission accelerators, equity grant size, and valuation multiple to see exact take-home compensation and upside leverage.",
        controls: [
          { id: "base_salary", label: "Base Salary", kind: "slider", group: "Cash Comp", min: 80000, max: 350000, step: 5000, defaultValue: 160000, format: "currency" },
          { id: "target_bonus", label: "Target Variable / Commission", kind: "slider", group: "Cash Comp", min: 10000, max: 200000, step: 5000, defaultValue: 80000, format: "currency" },
          { id: "attainment_pct", label: "Quota Attainment", kind: "slider", group: "Performance", min: 50, max: 180, step: 5, defaultValue: 110, unit: "%", format: "integer" },
          { id: "accel_mult", label: "Over-Quota Accelerator", kind: "select", group: "Performance", defaultValue: 1.5, options: [{ label: "Linear (1.0×)", value: 1.0 }, { label: "Standard (1.5×)", value: 1.5 }, { label: "Aggressive (2.0×)", value: 2.0 }, { label: "Super (2.5×)", value: 2.5 }] },
          { id: "annual_equity", label: "Annual Equity Vest (Grant Value)", kind: "slider", group: "Equity", min: 0, max: 250000, step: 5000, defaultValue: 60000, format: "currency" },
          { id: "val_multiple", label: "Stock Growth Multiple", kind: "slider", group: "Equity", min: 0.5, max: 4.0, step: 0.1, defaultValue: 1.3, unit: "×", format: "decimal1" },
          { id: "apply_cliff", label: "Minimum 80% Payout Threshold", kind: "toggle", group: "Plan Rules", defaultValue: 1, onLabel: "Enforced", offLabel: "No Floor" },
        ],
        presets: [
          { id: "baseline", name: "Target (110%)", description: "Solid beat above quota with modest equity appreciation.", values: { base_salary: 160000, target_bonus: 80000, attainment_pct: 110, accel_mult: 1.5, annual_equity: 60000, val_multiple: 1.3, apply_cliff: 1 } },
          { id: "president_club", name: "President's Club (145%)", description: "High-attainment accelerator payout plus strong equity upside.", values: { base_salary: 160000, target_bonus: 80000, attainment_pct: 145, accel_mult: 2.0, annual_equity: 60000, val_multiple: 2.0, apply_cliff: 1 } },
          { id: "downside", name: "Miss Year (75%)", description: "Tests downside protection under the 80% cliff rule.", values: { base_salary: 160000, target_bonus: 80000, attainment_pct: 75, accel_mult: 1.5, annual_equity: 60000, val_multiple: 0.8, apply_cliff: 1 } },
        ],
        derived: [
          { id: "att", expr: "attainment_pct / 100" },
          { id: "base_var", expr: "if(apply_cliff && att < 0.8, 0, target_bonus * min(att, 1.0))" },
          { id: "accel_var", expr: "if(att > 1.0, target_bonus * (att - 1.0) * accel_mult, 0)" },
          { id: "total_var", expr: "base_var + accel_var" },
          { id: "equity_realized", expr: "annual_equity * val_multiple" },
          { id: "total_comp", expr: "base_salary + total_var + equity_realized" },
          { id: "equity_share", expr: "if(total_comp > 0, equity_realized / total_comp, 0)" },
        ],
        seriesModel: {
          mode: "sweep",
          xVar: "q",
          xLabel: "Quota Attainment (%)",
          xUnit: "%",
          xStart: 50,
          xEnd: 180,
          steps: 26,
          outputs: [
            { id: "curve_total", label: "Total Comp ($)", expr: "base_salary + annual_equity * val_multiple + if(apply_cliff && (q/100) < 0.8, 0, target_bonus * min(q/100, 1.0)) + if((q/100) > 1.0, target_bonus * ((q/100) - 1.0) * accel_mult, 0)", colorRole: "accent", format: "currency_compact" },
            { id: "curve_cash", label: "Total Cash ($)", expr: "base_salary + if(apply_cliff && (q/100) < 0.8, 0, target_bonus * min(q/100, 1.0)) + if((q/100) > 1.0, target_bonus * ((q/100) - 1.0) * accel_mult, 0)", colorRole: "secondary", format: "currency_compact" },
          ],
        },
        kpis: [
          { id: "kpi_tc", label: "Total Compensation", expr: "total_comp", format: "currency", goodDirection: "up" },
          { id: "kpi_cash", label: "Total Cash", expr: "base_salary + total_var", format: "currency", goodDirection: "up" },
          { id: "kpi_accel", label: "Accelerator Bonus", expr: "accel_var", format: "currency", goodDirection: "up" },
          { id: "kpi_eq", label: "Realized Equity", expr: "equity_realized", format: "currency", goodDirection: "up" },
        ],
        visuals: [
          {
            id: "v_waterfall",
            kind: "waterfall",
            title: "Total Compensation Waterfall Bridge",
            format: "currency_compact",
            items: [
              { label: "Base Salary", expr: "base_salary", kind: "start" },
              { label: "Core Variable", expr: "base_var", kind: "delta" },
              { label: "Accelerator", expr: "accel_var", kind: "delta" },
              { label: "Equity Vest", expr: "equity_realized", kind: "delta" },
              { label: "Total Comp", expr: "total_comp", kind: "total" },
            ],
          },
          { id: "v_curve", kind: "line_area", title: "Payout Curve Across Quota Attainment (50%–180%)", seriesIds: ["curve_total", "curve_cash"], format: "currency_compact" },
          {
            id: "v_split",
            kind: "donut",
            title: "Compensation Mix",
            format: "currency_compact",
            items: [
              { label: "Base", expr: "base_salary", colorRole: "secondary" },
              { label: "Variable", expr: "total_var", colorRole: "accent" },
              { label: "Equity", expr: "equity_realized", colorRole: "tertiary" },
            ],
          },
          { id: "v_tornado", kind: "sensitivity_tornado", title: "Sensitivity: Which Lever Moves Total Comp Most?", targetExpr: "total_comp", targetLabel: "Total Comp", format: "currency_compact" },
        ],
        sections: [
          { heading: "Payoff Leverage & Inflection Points", body: "At {{attainment_pct}}% quota attainment, total compensation reaches {{kpi_tc}}—with {{kpi_accel}} coming purely from over-quota acceleration and {{equity_share}} tied to equity valuation.", presetId: "president_club", presetButtonLabel: "Simulate President's Club →" },
          { heading: "Downside Floor Protection", body: "Toggle the 80% threshold cliff to examine earnings risk during a slow quarter before signing or rolling out a new plan.", presetId: "downside", presetButtonLabel: "Inspect 75% Miss Case →" },
        ],
        sourceNotes: opts.abstract ? [opts.abstract.slice(0, 180)] : ["Interactive compensation waterfall & payout curve model"],
      };

    case "population":
      return {
        title,
        subtitle: "Interactive Logistic Growth, Carrying Capacity & Migration Dynamics",
        domain: "population",
        thesis: "Explore how intrinsic growth rate, carrying capacity, net migration, and resource shocks govern population trajectories over 60 years.",
        controls: [
          { id: "p0", label: "Initial Population", kind: "slider", group: "Initial State", min: 5, max: 120, step: 5, defaultValue: 25, unit: "M", format: "decimal1" },
          { id: "r_pct", label: "Intrinsic Growth Rate", kind: "slider", group: "Demographics", min: -2.0, max: 8.0, step: 0.2, defaultValue: 3.2, unit: "%/yr", format: "decimal1" },
          { id: "k_cap", label: "Carrying Capacity (K)", kind: "slider", group: "Environment", min: 40, max: 300, step: 10, defaultValue: 150, unit: "M", format: "integer" },
          { id: "migration", label: "Net Annual Migration", kind: "slider", group: "Demographics", min: -3.0, max: 5.0, step: 0.2, defaultValue: 0.6, unit: "M/yr", format: "decimal1" },
          { id: "shock_on", label: "Year-25 Resource Shock (-25% K)", kind: "toggle", group: "Environment", defaultValue: 0, onLabel: "Shock Active", offLabel: "Stable" },
        ],
        presets: [
          { id: "baseline", name: "Steady Logistic", description: "Classic S-curve approaching carrying capacity.", values: { p0: 25, r_pct: 3.2, k_cap: 150, migration: 0.6, shock_on: 0 } },
          { id: "boom", name: "Rapid Boom + Shock", description: "Fast expansion interrupted by a Year-25 carrying-capacity drop.", values: { p0: 35, r_pct: 6.0, k_cap: 140, migration: 1.8, shock_on: 1 } },
          { id: "aging", name: "Aging Decline", description: "Negative natural growth offset partially by immigration.", values: { p0: 80, r_pct: -1.0, k_cap: 150, migration: 0.4, shock_on: 0 } },
        ],
        derived: [
          { id: "r_rate", expr: "r_pct / 100" },
        ],
        seriesModel: {
          mode: "recurrence",
          xVar: "year",
          xLabel: "Year",
          xStart: 0,
          xEnd: 60,
          steps: 60,
          states: [
            { id: "pop", label: "Population (M)", initialExpr: "p0", nextExpr: "max(0.5, pop + (r_rate * pop * (1 - pop / max(10, if(shock_on && year >= 25, k_cap * 0.75, k_cap))) + migration) * dt)", min: 0.5, max: 500, colorRole: "accent", unit: "M", format: "decimal1" },
          ],
          stepOutputs: [
            { id: "eff_k", label: "Effective Capacity K (M)", expr: "if(shock_on && year >= 25, k_cap * 0.75, k_cap)", colorRole: "muted", unit: "M", format: "decimal1" },
            { id: "annual_delta", label: "Annual Net Change (M/yr)", expr: "r_rate * pop * (1 - pop / max(10, if(shock_on && year >= 25, k_cap * 0.75, k_cap))) + migration", colorRole: "secondary", unit: "M/yr", format: "decimal2" },
          ],
        },
        kpis: [
          { id: "kpi_final_pop", label: "Year-60 Population", expr: "pop_final", unit: "M", format: "decimal1", goodDirection: "neutral" },
          { id: "kpi_peak_pop", label: "Peak Population", expr: "pop_max", unit: "M", format: "decimal1", goodDirection: "neutral" },
          { id: "kpi_peak_growth", label: "Peak Growth Rate", expr: "annual_delta_max", unit: "M/yr", format: "decimal2", goodDirection: "neutral" },
          { id: "kpi_util", label: "Capacity Utilization", expr: "pop_final / max(1, eff_k_final)", format: "percent", goodDirection: "neutral" },
        ],
        visuals: [
          { id: "v_pop", kind: "line_area", title: "Population vs. Carrying Capacity (60 Years)", seriesIds: ["pop", "eff_k"], unit: "M", format: "decimal1" },
          { id: "v_delta", kind: "line_area", title: "Net Annual Growth Velocity", seriesIds: ["annual_delta"], unit: "M/yr", format: "decimal2", referenceY: 0, referenceLabel: "Zero Growth" },
          { id: "v_tornado", kind: "sensitivity_tornado", title: "Sensitivity of Year-60 Population", targetExpr: "pop_final", targetLabel: "Year-60 Pop (M)", unit: "M", format: "decimal1" },
        ],
        sections: [
          { heading: "Density-Dependent Feedback", body: "Starting from {{p0}}M, the population reaches {{kpi_final_pop}} by Year 60 ({{kpi_util}} of effective carrying capacity), with maximum growth hitting {{kpi_peak_growth}}.", formulaNote: "dP/dt = r · P · (1 − P / K) + M", presetId: "boom", presetButtonLabel: "Test Boom + Shock →" },
        ],
        sourceNotes: opts.abstract ? [opts.abstract.slice(0, 180)] : ["Logistic growth ODE with carrying-capacity shock & migration"],
      };

    case "pricing":
      return {
        title,
        subtitle: "Interactive SaaS Pricing, Churn, CAC & Margin Scenario Model",
        domain: "pricing",
        thesis: "Move seat price, annual-billing discount, monthly churn, and acquisition cost to observe live 24-month ARR, LTV/CAC ratio, and contribution margin.",
        controls: [
          { id: "price", label: "Monthly Price / Seat", kind: "slider", group: "Pricing", min: 15, max: 250, step: 5, defaultValue: 65, format: "currency" },
          { id: "new_cust", label: "New Customers / Month", kind: "slider", group: "Growth", min: 10, max: 300, step: 10, defaultValue: 80, format: "integer" },
          { id: "churn_pct", label: "Monthly Logo Churn", kind: "slider", group: "Retention", min: 0.5, max: 10.0, step: 0.25, defaultValue: 3.0, unit: "%", format: "decimal2" },
          { id: "cac", label: "Customer Acquisition Cost", kind: "slider", group: "Unit Economics", min: 150, max: 3000, step: 50, defaultValue: 650, format: "currency" },
          { id: "annual_plan", label: "Annual Billing (-15% Price, -30% Churn)", kind: "toggle", group: "Pricing", defaultValue: 0, onLabel: "Annual On", offLabel: "Monthly Only" },
        ],
        presets: [
          { id: "baseline", name: "Baseline Monthly", description: "$65/mo standard self-serve funnel.", values: { price: 65, new_cust: 80, churn_pct: 3.0, cac: 650, annual_plan: 0 } },
          { id: "enterprise", name: "Upmarket Enterprise", description: "Higher ACV & CAC with sticky annual contracts.", values: { price: 185, new_cust: 40, churn_pct: 1.5, cac: 2100, annual_plan: 1 } },
          { id: "high_churn", name: "Leaky Funnel", description: "Low price with high churn eroding LTV/CAC.", values: { price: 35, new_cust: 140, churn_pct: 7.5, cac: 450, annual_plan: 0 } },
        ],
        derived: [
          { id: "eff_price", expr: "if(annual_plan, price * 0.85, price)" },
          { id: "eff_churn", expr: "max(0.002, (churn_pct / 100) * if(annual_plan, 0.7, 1.0))" },
          { id: "gross_margin", expr: "0.82" },
          { id: "ltv", expr: "(eff_price * gross_margin) / eff_churn" },
          { id: "ltv_cac", expr: "ltv / max(1, cac)" },
          { id: "payback_mo", expr: "cac / max(1, eff_price * gross_margin)" },
        ],
        seriesModel: {
          mode: "recurrence",
          xVar: "month",
          xLabel: "Month",
          xStart: 1,
          xEnd: 24,
          steps: 23,
          states: [
            { id: "active_cust", label: "Active Customers", initialExpr: "150", nextExpr: "max(1, active_cust * (1 - eff_churn) + new_cust)", min: 1, max: 50000, colorRole: "secondary", format: "integer" },
          ],
          stepOutputs: [
            { id: "arr", label: "Annualized Run Rate ($)", expr: "active_cust * eff_price * 12", colorRole: "accent", format: "currency_compact" },
            { id: "net_contrib", label: "Monthly Contribution ($)", expr: "active_cust * eff_price * gross_margin - new_cust * cac", colorRole: "tertiary", format: "currency_compact" },
          ],
        },
        kpis: [
          { id: "kpi_arr", label: "Month-24 ARR", expr: "arr_final", format: "currency_compact", goodDirection: "up" },
          { id: "kpi_ltv_cac", label: "LTV / CAC", expr: "ltv_cac", unit: "×", format: "decimal2", goodDirection: "up" },
          { id: "kpi_payback", label: "CAC Payback", expr: "payback_mo", unit: "mo", format: "decimal1", goodDirection: "down" },
          { id: "kpi_contrib", label: "M24 Net Contrib", expr: "net_contrib_final", format: "currency_compact", goodDirection: "up" },
        ],
        visuals: [
          { id: "v_arr", kind: "line_area", title: "24-Month ARR Trajectory", seriesIds: ["arr"], format: "currency_compact" },
          {
            id: "v_bridge",
            kind: "waterfall",
            title: "Month-24 Monthly P&L Bridge",
            format: "currency_compact",
            items: [
              { label: "Gross MRR", expr: "active_cust_final * eff_price", kind: "start" },
              { label: "COGS (-18%)", expr: "-active_cust_final * eff_price * 0.18", kind: "delta" },
              { label: "Acquisition Spend", expr: "-new_cust * cac", kind: "delta" },
              { label: "Net Contribution", expr: "net_contrib_final", kind: "total" },
            ],
          },
          { id: "v_tornado", kind: "sensitivity_tornado", title: "Sensitivity: Biggest Drivers of Month-24 ARR", targetExpr: "arr_final", targetLabel: "Month-24 ARR", format: "currency_compact" },
        ],
        sections: [
          { heading: "Compounding Retention vs. Price", body: "At an effective price of {{eff_price}}/mo, Month-24 ARR reaches {{kpi_arr}} with an LTV/CAC ratio of {{kpi_ltv_cac}} and CAC payback in {{kpi_payback}}.", presetId: "enterprise", presetButtonLabel: "Switch to Upmarket Enterprise →" },
        ],
        sourceNotes: opts.abstract ? [opts.abstract.slice(0, 180)] : ["Interactive recurring-revenue & unit-economics model"],
      };

    case "physics":
      return {
        title,
        subtitle: "Interactive Projectile Kinematics & Air-Drag Trajectory Lab",
        domain: "physics",
        thesis: "Adjust launch speed, angle, gravitational environment, and aerodynamic drag to watch trajectory, apex height, range, and kinetic energy update instantaneously.",
        controls: [
          { id: "v0", label: "Launch Speed (v₀)", kind: "slider", group: "Launch", min: 10, max: 100, step: 2, defaultValue: 50, unit: "m/s", format: "integer" },
          { id: "angle_deg", label: "Launch Angle (θ)", kind: "slider", group: "Launch", min: 5, max: 85, step: 1, defaultValue: 45, unit: "°", format: "integer" },
          { id: "gravity", label: "Gravity", kind: "select", group: "Environment", defaultValue: 9.81, options: [{ label: "Moon (1.62)", value: 1.62 }, { label: "Mars (3.72)", value: 3.72 }, { label: "Earth (9.81)", value: 9.81 }, { label: "Jupiter (24.8)", value: 24.8 }] },
          { id: "drag_on", label: "Aerodynamic Drag", kind: "toggle", group: "Environment", defaultValue: 0, onLabel: "Drag On", offLabel: "Vacuum" },
          { id: "drag_k", label: "Drag Coefficient", kind: "slider", group: "Environment", min: 0.002, max: 0.04, step: 0.002, defaultValue: 0.012, format: "decimal2" },
        ],
        presets: [
          { id: "baseline", name: "Earth 45° Vacuum", description: "Classical maximum-range parabola.", values: { v0: 50, angle_deg: 45, gravity: 9.81, drag_on: 0, drag_k: 0.012 } },
          { id: "earth_drag", name: "Earth + Air Drag", description: "Asymmetric trajectory with drag shifting optimal angle lower.", values: { v0: 60, angle_deg: 38, gravity: 9.81, drag_on: 1, drag_k: 0.018 } },
          { id: "mars", name: "Mars Low-Gravity", description: "More than 2.6× horizontal range under Martian gravity.", values: { v0: 50, angle_deg: 45, gravity: 3.72, drag_on: 0, drag_k: 0.012 } },
        ],
        derived: [
          { id: "rad", expr: "angle_deg * pi / 180" },
          { id: "vx0", expr: "v0 * cos(rad)" },
          { id: "vy0", expr: "v0 * sin(rad)" },
          { id: "t_vac", expr: "(2 * vy0) / max(0.5, gravity)" },
          { id: "k_eff", expr: "if(drag_on, drag_k, 0)" },
        ],
        seriesModel: {
          mode: "recurrence",
          xVar: "t",
          xLabel: "Time (s)",
          xStart: 0,
          xEnd: 12,
          steps: 80,
          states: [
            { id: "px", label: "Horizontal Distance x (m)", initialExpr: "0", nextExpr: "px + if(py > 0 || vy > 0, vx * dt, 0)", min: 0, max: 4000, colorRole: "secondary", unit: "m", format: "decimal1" },
            { id: "py", label: "Height y (m)", initialExpr: "0.01", nextExpr: "max(0, py + if(py > 0 || vy > 0, vy * dt, 0))", min: 0, max: 2000, colorRole: "accent", unit: "m", format: "decimal1" },
            { id: "vx", label: "vx (m/s)", initialExpr: "vx0", nextExpr: "if(py > 0 || vy > 0, vx - k_eff * vx * sqrt(vx*vx + vy*vy) * dt, 0)", min: 0, max: 200 },
            { id: "vy", label: "vy (m/s)", initialExpr: "vy0", nextExpr: "if(py > 0 || vy > 0, vy - (gravity + k_eff * vy * sqrt(vx*vx + vy*vy)) * dt, 0)", min: -250, max: 250 },
          ],
          stepOutputs: [
            { id: "speed", label: "Speed (m/s)", expr: "sqrt(vx*vx + vy*vy)", colorRole: "tertiary", unit: "m/s", format: "decimal1" },
          ],
        },
        kpis: [
          { id: "kpi_range", label: "Horizontal Range", expr: "px_final", unit: "m", format: "decimal1", goodDirection: "up" },
          { id: "kpi_apex", label: "Apex Height", expr: "py_max", unit: "m", format: "decimal1", goodDirection: "neutral" },
          { id: "kpi_t_vac", label: "Vacuum Flight Time", expr: "t_vac", unit: "s", format: "decimal2", goodDirection: "neutral" },
          { id: "kpi_ke", label: "Launch Speed", expr: "v0", unit: "m/s", format: "integer", goodDirection: "neutral" },
        ],
        visuals: [
          { id: "v_phys", kind: "physics_canvas", title: "Projectile Trajectory y(x)", subtitle: "Toggle air drag to compare symmetric vs. asymmetric arc", seriesIds: ["px", "py"], xLabel: "Distance (m)", yLabel: "Height (m)", unit: "m", format: "decimal1" },
          { id: "v_height", kind: "line_area", title: "Altitude & Speed vs. Time", seriesIds: ["py", "speed"], unit: "m", format: "decimal1" },
          { id: "v_tornado", kind: "sensitivity_tornado", title: "Range Sensitivity", targetExpr: "px_final", targetLabel: "Range (m)", unit: "m", format: "decimal1" },
        ],
        sections: [
          { heading: "Why 45° Only Wins in a Vacuum", body: "At {{v0}} m/s and {{angle_deg}}°, the projectile clears an apex of {{kpi_apex}} and travels {{kpi_range}}. Turn on aerodynamic drag to observe how lower launch angles beat 45°.", formulaNote: "a = −g ĵ − k · |v| · v", presetId: "earth_drag", presetButtonLabel: "Enable Air Drag →" },
        ],
        sourceNotes: opts.abstract ? [opts.abstract.slice(0, 180)] : ["Numerical kinematics integrator with quadratic aerodynamic drag"],
      };

    case "math":
      return {
        title,
        subtitle: "Interactive Function, Wave & Derivative Explorer",
        domain: "math",
        thesis: "Explore how amplitude, frequency, damping, and phase shift reshape a damped oscillation and its instantaneous rate of change.",
        controls: [
          { id: "amp", label: "Amplitude (A)", kind: "slider", group: "Parameters", min: 0.5, max: 5.0, step: 0.1, defaultValue: 2.5, format: "decimal1" },
          { id: "omega", label: "Angular Frequency (ω)", kind: "slider", group: "Parameters", min: 0.5, max: 6.0, step: 0.1, defaultValue: 2.0, unit: "rad/s", format: "decimal1" },
          { id: "decay", label: "Damping (γ)", kind: "slider", group: "Parameters", min: 0, max: 0.8, step: 0.02, defaultValue: 0.18, format: "decimal2" },
          { id: "phase", label: "Phase Shift (φ)", kind: "slider", group: "Parameters", min: -3.14, max: 3.14, step: 0.1, defaultValue: 0, unit: "rad", format: "decimal2" },
          { id: "show_env", label: "Add 2nd Harmonic", kind: "toggle", group: "Superposition", defaultValue: 0, onLabel: "Harmonic On", offLabel: "Pure Mode" },
        ],
        presets: [
          { id: "baseline", name: "Underdamped Wave", description: "Classic decaying sinusoid.", values: { amp: 2.5, omega: 2.0, decay: 0.18, phase: 0, show_env: 0 } },
          { id: "undamped", name: "Pure Resonance", description: "Zero damping with harmonic superposition.", values: { amp: 3.5, omega: 3.0, decay: 0, phase: 0.5, show_env: 1 } },
          { id: "overdamped", name: "Heavy Damping", description: "Rapid exponential decay.", values: { amp: 4.0, omega: 1.2, decay: 0.65, phase: 0, show_env: 0 } },
        ],
        derived: [
          { id: "period", expr: "(2 * pi) / max(0.1, omega)" },
          { id: "half_life", expr: "if(decay > 0.001, ln(2) / decay, 99)" },
        ],
        seriesModel: {
          mode: "sweep",
          xVar: "x",
          xLabel: "x",
          xStart: 0,
          xEnd: 12,
          steps: 96,
          outputs: [
            { id: "fx", label: "f(x)", expr: "amp * exp(-decay * x) * cos(omega * x + phase) + if(show_env, 0.4 * amp * exp(-decay * x) * sin(2 * omega * x), 0)", colorRole: "accent", format: "decimal2" },
            { id: "env", label: "Envelope +A·e^(−γx)", expr: "amp * exp(-decay * x)", colorRole: "muted", format: "decimal2" },
            { id: "dfx", label: "f'(x)", expr: "amp * exp(-decay * x) * (-decay * cos(omega * x + phase) - omega * sin(omega * x + phase))", colorRole: "secondary", format: "decimal2" },
          ],
        },
        kpis: [
          { id: "kpi_peak", label: "Peak Value", expr: "fx_max", format: "decimal2", goodDirection: "neutral" },
          { id: "kpi_period", label: "Period T = 2π/ω", expr: "period", unit: "s", format: "decimal2", goodDirection: "neutral" },
          { id: "kpi_half", label: "Envelope Half-Life", expr: "half_life", unit: "s", format: "decimal2", goodDirection: "neutral" },
          { id: "kpi_slope", label: "Max |Slope|", expr: "max(abs(dfx_max), abs(dfx_min))", format: "decimal2", goodDirection: "neutral" },
        ],
        visuals: [
          { id: "v_wave", kind: "line_area", title: "Function f(x) & Exponential Envelope", seriesIds: ["fx", "env"], format: "decimal2", referenceY: 0, referenceLabel: "y = 0" },
          { id: "v_deriv", kind: "line_area", title: "Instantaneous Derivative f'(x)", seriesIds: ["dfx"], format: "decimal2", referenceY: 0 },
          { id: "v_tornado", kind: "sensitivity_tornado", title: "Sensitivity of Peak Slope", targetExpr: "max(abs(dfx_max), abs(dfx_min))", targetLabel: "Max |f'(x)|", format: "decimal2" },
        ],
        sections: [
          { heading: "Coupling Frequency & Decay", body: "With period {{kpi_period}} and envelope half-life {{kpi_half}}, peak value hits {{kpi_peak}} while maximum derivative magnitude reaches {{kpi_slope}}.", formulaNote: "f(x) = A · e^(−γx) · cos(ωx + φ)", presetId: "undamped", presetButtonLabel: "Explore Pure Resonance →" },
        ],
        sourceNotes: opts.abstract ? [opts.abstract.slice(0, 180)] : ["Exact symbolic-expression curve & derivative explorer"],
      };

    default:
      return {
        title,
        subtitle: "Interactive Systems & Scenario Explorer",
        domain: opts.domain,
        thesis: opts.abstract?.slice(0, 220) || "Adjust key driver levers and toggles to test how system throughput, efficiency, and cumulative outcomes shift over time.",
        controls: [
          { id: "inflow", label: "Base Input Rate", kind: "slider", group: "Drivers", min: 20, max: 200, step: 5, defaultValue: 100, unit: "units/mo", format: "integer" },
          { id: "growth_pct", label: "Monthly Growth", kind: "slider", group: "Drivers", min: -5, max: 20, step: 1, defaultValue: 6, unit: "%", format: "integer" },
          { id: "efficiency", label: "Conversion Efficiency", kind: "slider", group: "Efficiency", min: 25, max: 95, step: 5, defaultValue: 65, unit: "%", format: "integer" },
          { id: "unit_cost", label: "Unit Cost", kind: "slider", group: "Economics", min: 5, max: 80, step: 5, defaultValue: 25, format: "currency" },
          { id: "automation", label: "Automation Boost (+15% Eff, -20% Cost)", kind: "toggle", group: "Efficiency", defaultValue: 0, onLabel: "Enabled", offLabel: "Manual" },
        ],
        presets: [
          { id: "baseline", name: "Baseline", description: "Current operating assumptions.", values: { inflow: 100, growth_pct: 6, efficiency: 65, unit_cost: 25, automation: 0 } },
          { id: "scale", name: "Automated Scale", description: "Automation enabled with stronger growth.", values: { inflow: 130, growth_pct: 12, efficiency: 75, unit_cost: 22, automation: 1 } },
          { id: "constrained", name: "Constrained Case", description: "Flatter growth with higher cost pressure.", values: { inflow: 80, growth_pct: 1, efficiency: 55, unit_cost: 40, automation: 0 } },
        ],
        derived: [
          { id: "eff_rate", expr: "clamp((efficiency / 100) + if(automation, 0.15, 0), 0.1, 0.98)" },
          { id: "eff_cost", expr: "unit_cost * if(automation, 0.8, 1.0)" },
          { id: "unit_value", expr: "60" },
        ],
        seriesModel: {
          mode: "sweep",
          xVar: "month",
          xLabel: "Month",
          xStart: 1,
          xEnd: 18,
          steps: 17,
          outputs: [
            { id: "output_units", label: "Effective Output", expr: "inflow * pow(1 + growth_pct / 100, month - 1) * eff_rate", colorRole: "accent", format: "integer" },
            { id: "net_value", label: "Monthly Net Value ($)", expr: "inflow * pow(1 + growth_pct / 100, month - 1) * (eff_rate * unit_value - eff_cost)", colorRole: "secondary", format: "currency_compact" },
          ],
        },
        kpis: [
          { id: "kpi_m18_out", label: "Month-18 Output", expr: "output_units_final", unit: "units", format: "integer", goodDirection: "up" },
          { id: "kpi_cum_val", label: "18-Mo Cumulative Value", expr: "net_value_sum", format: "currency_compact", goodDirection: "up" },
          { id: "kpi_eff", label: "Effective Efficiency", expr: "eff_rate", format: "percent", goodDirection: "up" },
          { id: "kpi_cost", label: "Effective Unit Cost", expr: "eff_cost", format: "currency", goodDirection: "down" },
        ],
        visuals: [
          { id: "v_val", kind: "line_area", title: "Monthly Net Value Trajectory", seriesIds: ["net_value"], format: "currency_compact", referenceY: 0, referenceLabel: "Break-Even" },
          {
            id: "v_sys",
            kind: "system_diagram",
            title: "System Value Flow",
            nodes: [
              { id: "n_in", label: "M18 Inflow", valueExpr: "inflow * pow(1 + growth_pct / 100, 17)", maxExpr: "1500", format: "integer", x: 16, y: 50, role: "input" },
              { id: "n_proc", label: "Effective Output", valueExpr: "output_units_final", maxExpr: "1200", format: "integer", x: 50, y: 30, role: "stock" },
              { id: "n_val", label: "18-Mo Net Value", valueExpr: "net_value_sum", maxExpr: "400000", format: "currency_compact", x: 84, y: 50, role: "output" },
            ],
            flows: [
              { from: "n_in", to: "n_proc", label: "Efficiency", valueExpr: "eff_rate", format: "percent", polarity: "+" },
              { from: "n_proc", to: "n_val", label: "Contribution", valueExpr: "net_value_final", format: "currency_compact", polarity: "+" },
            ],
          },
          { id: "v_tornado", kind: "sensitivity_tornado", title: "Sensitivity: Drivers of 18-Month Net Value", targetExpr: "net_value_sum", targetLabel: "Cumulative Value", format: "currency_compact" },
        ],
        sections: [
          { heading: "System Sensitivity & Compounding", body: "At {{kpi_eff}} efficiency and {{kpi_cost}} unit cost, Month-18 output reaches {{kpi_m18_out}} and 18-month cumulative value reaches {{kpi_cum_val}}.", presetId: "scale", presetButtonLabel: "Test Automated Scale →" },
        ],
        sourceNotes: opts.abstract ? [opts.abstract.slice(0, 180)] : ["Grounded interactive system dynamics explorer"],
      };
  }
}

// ---- 6. Spec Normalization & Gemini Authoring ------------------------------

function cleanId(raw: unknown, fallback: string): string {
  const s = String(raw || "")
    .trim()
    .replace(/[^a-zA-Z0-9_]/g, "_")
    .replace(/^_+/, "")
    .slice(0, 40);
  if (!s || /^[0-9]/.test(s)) return fallback;
  return s;
}

function cleanText(raw: unknown, maxLen: number): string {
  return String(raw || "")
    .replace(/[\u0000-\u001F\u007F]/g, " ")
    .replace(/\s+/g, " ")
    .trim()
    .slice(0, maxLen);
}

const VALID_FORMATS = new Set<ExplainerValueFormat>([
  "number", "integer", "decimal1", "decimal2", "currency", "currency_compact", "percent",
]);
const VALID_VISUAL_KINDS = new Set<ExplainerVisualKind>([
  "line_area", "bar", "waterfall", "donut", "scatter_function", "system_diagram", "physics_canvas", "sensitivity_tornado",
]);

function normFormat(raw: unknown): ExplainerValueFormat | undefined {
  const s = String(raw || "").trim().toLowerCase();
  return VALID_FORMATS.has(s as ExplainerValueFormat) ? (s as ExplainerValueFormat) : undefined;
}

export function normalizeExplainerSpec(
  raw: any,
  fallbackDomain: Exclude<ExplainerDomainKind, "auto">,
  fallbackTitle: string,
): InteractiveExplainerSpec | null {
  if (!raw || typeof raw !== "object") return null;
  const domainRaw = normalizeExplainerDomain(raw.domain);
  const domain: Exclude<ExplainerDomainKind, "auto"> = domainRaw === "auto" ? fallbackDomain : domainRaw;

  const controlsRaw = Array.isArray(raw.controls) ? raw.controls : [];
  const usedControlIds = new Set<string>();
  const controls: ExplainerControlSpec[] = [];
  for (let i = 0; i < controlsRaw.length && controls.length < 9; i++) {
    const c = controlsRaw[i];
    if (!c || typeof c !== "object") continue;
    let id = cleanId(c.id, `ctrl_${i + 1}`);
    while (usedControlIds.has(id)) id = `${id}_${i + 1}`;
    usedControlIds.add(id);
    const kind: ExplainerControlKind =
      c.kind === "toggle" || c.kind === "select" ? c.kind : "slider";
    const label = cleanText(c.label, 52) || `Lever ${i + 1}`;
    const defVal = Number(c.defaultValue);
    if (kind === "toggle") {
      controls.push({
        id,
        label,
        kind: "toggle",
        group: cleanText(c.group, 28) || undefined,
        help: cleanText(c.help, 140) || undefined,
        defaultValue: defVal ? 1 : 0,
        onLabel: cleanText(c.onLabel, 24) || "On",
        offLabel: cleanText(c.offLabel, 24) || "Off",
      });
    } else if (kind === "select" && Array.isArray(c.options) && c.options.length >= 2) {
      const options: ExplainerSelectOption[] = c.options
        .slice(0, 6)
        .map((o: any, oi: number) => ({
          label: cleanText(o?.label, 34) || `Option ${oi + 1}`,
          value: Number.isFinite(Number(o?.value)) ? Number(o.value) : oi,
          note: cleanText(o?.note, 80) || undefined,
        }));
      const chosenDef = options.some(o => o.value === defVal) ? defVal : options[0].value;
      controls.push({
        id,
        label,
        kind: "select",
        group: cleanText(c.group, 28) || undefined,
        help: cleanText(c.help, 140) || undefined,
        defaultValue: chosenDef,
        options,
      });
    } else {
      let min = Number.isFinite(Number(c.min)) ? Number(c.min) : 0;
      let max = Number.isFinite(Number(c.max)) ? Number(c.max) : 100;
      if (max <= min) max = min + 10;
      const clampedDef = Number.isFinite(defVal) ? Math.min(max, Math.max(min, defVal)) : (min + max) / 2;
      let step = Number.isFinite(Number(c.step)) && Number(c.step) > 0 ? Number(c.step) : (max - min) / 40;
      if (step > (max - min) / 2) step = (max - min) / 20;
      controls.push({
        id,
        label,
        kind: "slider",
        group: cleanText(c.group, 28) || undefined,
        help: cleanText(c.help, 140) || undefined,
        unit: cleanText(c.unit, 18) || undefined,
        format: normFormat(c.format),
        min,
        max,
        step,
        defaultValue: clampedDef,
      });
    }
  }
  if (controls.length < 2) return null;

  const defaultValues: Record<string, number> = {};
  for (const c of controls) defaultValues[c.id] = c.defaultValue;

  const presetsRaw = Array.isArray(raw.presets) ? raw.presets : [];
  const presets: ExplainerPresetSpec[] = presetsRaw.slice(0, 5).map((p: any, idx: number) => {
    const vals: Record<string, number> = { ...defaultValues };
    if (p?.values && typeof p.values === "object") {
      for (const c of controls) {
        const pv = Number(p.values[c.id]);
        if (Number.isFinite(pv)) vals[c.id] = pv;
      }
    }
    return {
      id: cleanId(p?.id, idx === 0 ? "baseline" : `preset_${idx + 1}`),
      name: cleanText(p?.name, 34) || (idx === 0 ? "Baseline" : `Scenario ${idx + 1}`),
      description: cleanText(p?.description, 120) || undefined,
      values: vals,
    };
  });
  if (presets.length === 0) {
    presets.push({ id: "baseline", name: "Baseline", description: "Default model settings", values: defaultValues });
  }

  const derived: ExplainerDerivedVarSpec[] = (Array.isArray(raw.derived) ? raw.derived : [])
    .slice(0, 24)
    .filter((d: any) => d && typeof d.expr === "string" && d.expr.trim())
    .map((d: any, idx: number) => ({
      id: cleanId(d.id, `var_${idx + 1}`),
      expr: String(d.expr).trim().slice(0, 420),
      label: cleanText(d.label, 48) || undefined,
      unit: cleanText(d.unit, 18) || undefined,
      format: normFormat(d.format),
    }));

  let seriesModel: ExplainerSeriesModelSpec | undefined;
  if (raw.seriesModel && typeof raw.seriesModel === "object") {
    const sm = raw.seriesModel;
    const mode = sm.mode === "recurrence" ? "recurrence" : "sweep";
    const xStart = Number.isFinite(Number(sm.xStart)) ? Number(sm.xStart) : 0;
    const xEnd = Number.isFinite(Number(sm.xEnd)) && Number(sm.xEnd) !== xStart ? Number(sm.xEnd) : xStart + 20;
    const steps = Math.max(MIN_SIM_STEPS, Math.min(MAX_SIM_STEPS, Math.round(Number(sm.steps) || 30)));
    const outputs: ExplainerSeriesOutputSpec[] = (Array.isArray(sm.outputs) ? sm.outputs : [])
      .slice(0, 6)
      .filter((o: any) => o && typeof o.expr === "string" && o.expr.trim())
      .map((o: any, i: number) => ({
        id: cleanId(o.id, `s_${i + 1}`),
        label: cleanText(o.label, 44) || `Series ${i + 1}`,
        expr: String(o.expr).trim().slice(0, 420),
        colorRole: ["accent", "secondary", "tertiary", "muted"].includes(o.colorRole) ? o.colorRole : undefined,
        unit: cleanText(o.unit, 18) || undefined,
        format: normFormat(o.format),
      }));
    const states: ExplainerRecurrenceStateSpec[] = (Array.isArray(sm.states) ? sm.states : [])
      .slice(0, 6)
      .filter((st: any) => st && typeof st.initialExpr === "string" && typeof st.nextExpr === "string")
      .map((st: any, i: number) => ({
        id: cleanId(st.id, `st_${i + 1}`),
        label: cleanText(st.label, 44) || `State ${i + 1}`,
        initialExpr: String(st.initialExpr).trim().slice(0, 300),
        nextExpr: String(st.nextExpr).trim().slice(0, 420),
        min: Number.isFinite(Number(st.min)) ? Number(st.min) : undefined,
        max: Number.isFinite(Number(st.max)) ? Number(st.max) : undefined,
        colorRole: ["accent", "secondary", "tertiary", "muted"].includes(st.colorRole) ? st.colorRole : undefined,
        unit: cleanText(st.unit, 18) || undefined,
        format: normFormat(st.format),
      }));
    const stepOutputs: ExplainerSeriesOutputSpec[] = (Array.isArray(sm.stepOutputs) ? sm.stepOutputs : [])
      .slice(0, 6)
      .filter((o: any) => o && typeof o.expr === "string" && o.expr.trim())
      .map((o: any, i: number) => ({
        id: cleanId(o.id, `so_${i + 1}`),
        label: cleanText(o.label, 44) || `Output ${i + 1}`,
        expr: String(o.expr).trim().slice(0, 420),
        colorRole: ["accent", "secondary", "tertiary", "muted"].includes(o.colorRole) ? o.colorRole : undefined,
        unit: cleanText(o.unit, 18) || undefined,
        format: normFormat(o.format),
      }));
    if ((mode === "recurrence" && states.length > 0) || outputs.length > 0) {
      seriesModel = {
        mode: mode === "recurrence" && states.length > 0 ? "recurrence" : "sweep",
        xVar: cleanId(sm.xVar, "t"),
        xLabel: cleanText(sm.xLabel, 36) || "Step",
        xUnit: cleanText(sm.xUnit, 14) || undefined,
        xStart,
        xEnd,
        steps,
        outputs: outputs.length ? outputs : undefined,
        states: states.length ? states : undefined,
        stepOutputs: stepOutputs.length ? stepOutputs : undefined,
      };
    }
  }

  const kpis: ExplainerKpiSpec[] = (Array.isArray(raw.kpis) ? raw.kpis : [])
    .slice(0, 4)
    .filter((k: any) => k && typeof k.expr === "string" && k.expr.trim())
    .map((k: any, i: number) => ({
      id: cleanId(k.id, `kpi_${i + 1}`),
      label: cleanText(k.label, 36) || `Metric ${i + 1}`,
      expr: String(k.expr).trim().slice(0, 320),
      unit: cleanText(k.unit, 16) || undefined,
      format: normFormat(k.format),
      note: cleanText(k.note, 80) || undefined,
      goodDirection: k.goodDirection === "up" || k.goodDirection === "down" ? k.goodDirection : "neutral",
    }));
  if (kpis.length === 0) return null;

  const visuals: ExplainerVisualSpec[] = [];
  for (let i = 0; i < (Array.isArray(raw.visuals) ? raw.visuals.length : 0) && visuals.length < 5; i++) {
    const v = raw.visuals[i];
    if (!v || typeof v !== "object" || !VALID_VISUAL_KINDS.has(v.kind)) continue;
    const kind = v.kind as ExplainerVisualKind;
    const vis: ExplainerVisualSpec = {
      id: cleanId(v.id, `vis_${i + 1}`),
      kind,
      title: cleanText(v.title, 76) || `Visual ${i + 1}`,
      subtitle: cleanText(v.subtitle, 110) || undefined,
      unit: cleanText(v.unit, 16) || undefined,
      format: normFormat(v.format),
    };
    if (Array.isArray(v.seriesIds)) {
      vis.seriesIds = v.seriesIds.map((s: any) => cleanId(s, "")).filter(Boolean).slice(0, 4);
    }
    if (Number.isFinite(Number(v.referenceY))) {
      vis.referenceY = Number(v.referenceY);
      vis.referenceLabel = cleanText(v.referenceLabel, 40) || undefined;
    }
    if (Array.isArray(v.items)) {
      vis.items = v.items
        .slice(0, 10)
        .filter((it: any) => it && typeof it.expr === "string" && it.expr.trim())
        .map((it: any, ii: number) => ({
          label: cleanText(it.label, 34) || `Item ${ii + 1}`,
          expr: String(it.expr).trim().slice(0, 320),
          kind: it.kind === "start" || it.kind === "delta" || it.kind === "total" ? it.kind : undefined,
          colorRole: ["accent", "secondary", "tertiary", "muted"].includes(it.colorRole) ? it.colorRole : undefined,
        }));
    }
    if (Array.isArray(v.curves)) {
      vis.curves = v.curves
        .slice(0, 4)
        .filter((c: any) => c && typeof c.expr === "string" && c.expr.trim())
        .map((c: any, ci: number) => ({
          label: cleanText(c.label, 36) || `Curve ${ci + 1}`,
          expr: String(c.expr).trim().slice(0, 360),
          xExpr: typeof c.xExpr === "string" && c.xExpr.trim() ? c.xExpr.trim().slice(0, 360) : undefined,
          colorRole: ["accent", "secondary", "tertiary", "muted"].includes(c.colorRole) ? c.colorRole : undefined,
        }));
      vis.xLabel = cleanText(v.xLabel, 32) || undefined;
      vis.yLabel = cleanText(v.yLabel, 32) || undefined;
      if (Number.isFinite(Number(v.xMin))) vis.xMin = Number(v.xMin);
      if (Number.isFinite(Number(v.xMax))) vis.xMax = Number(v.xMax);
      if (Number.isFinite(Number(v.yMin))) vis.yMin = Number(v.yMin);
      if (Number.isFinite(Number(v.yMax))) vis.yMax = Number(v.yMax);
    }
    if (Array.isArray(v.nodes)) {
      vis.nodes = v.nodes
        .slice(0, 8)
        .filter((n: any) => n && typeof n.valueExpr === "string" && n.valueExpr.trim())
        .map((n: any, ni: number) => ({
          id: cleanId(n.id, `n_${ni + 1}`),
          label: cleanText(n.label, 32) || `Node ${ni + 1}`,
          valueExpr: String(n.valueExpr).trim().slice(0, 320),
          maxExpr: typeof n.maxExpr === "string" && n.maxExpr.trim() ? n.maxExpr.trim().slice(0, 200) : undefined,
          unit: cleanText(n.unit, 16) || undefined,
          format: normFormat(n.format),
          x: Math.max(8, Math.min(92, Number.isFinite(Number(n.x)) ? Number(n.x) : 20 + ni * 20)),
          y: Math.max(14, Math.min(86, Number.isFinite(Number(n.y)) ? Number(n.y) : 50)),
          role: ["input", "stock", "output", "accent"].includes(n.role) ? n.role : "stock",
        }));
    }
    if (Array.isArray(v.flows)) {
      vis.flows = v.flows
        .slice(0, 12)
        .filter((f: any) => f && f.from && f.to && typeof f.valueExpr === "string" && f.valueExpr.trim())
        .map((f: any) => ({
          from: cleanId(f.from, ""),
          to: cleanId(f.to, ""),
          label: cleanText(f.label, 28) || "",
          valueExpr: String(f.valueExpr).trim().slice(0, 320),
          unit: cleanText(f.unit, 16) || undefined,
          format: normFormat(f.format),
          polarity: f.polarity === "-" ? "-" : "+",
        }))
        .filter((f: ExplainerDiagramFlowSpec) => f.from && f.to);
    }
    if (kind === "sensitivity_tornado") {
      vis.targetExpr = typeof v.targetExpr === "string" && v.targetExpr.trim()
        ? v.targetExpr.trim().slice(0, 320)
        : kpis[0].expr;
      vis.targetLabel = cleanText(v.targetLabel, 48) || kpis[0].label;
    }
    visuals.push(vis);
  }
  if (visuals.length === 0) return null;

  const sections: ExplainerNarrativeSectionSpec[] = (Array.isArray(raw.sections) ? raw.sections : [])
    .slice(0, 5)
    .filter((s: any) => s && typeof s.body === "string" && s.body.trim())
    .map((s: any, idx: number) => ({
      heading: cleanText(s.heading, 72) || `Key Mechanism ${idx + 1}`,
      body: String(s.body).trim().slice(0, 650),
      formulaNote: cleanText(s.formulaNote, 180) || undefined,
      presetId: s.presetId ? cleanId(s.presetId, "") : undefined,
      presetButtonLabel: cleanText(s.presetButtonLabel, 46) || undefined,
    }));

  return {
    title: cleanText(raw.title, 110) || fallbackTitle,
    subtitle: cleanText(raw.subtitle, 150) || undefined,
    domain,
    thesis: cleanText(raw.thesis, 320) || "Manipulate the levers below to explore how key assumptions reshape outcomes.",
    controls,
    presets,
    derived,
    seriesModel,
    kpis,
    visuals,
    sections,
    sourceNotes: Array.isArray(raw.sourceNotes)
      ? raw.sourceNotes.map((s: any) => cleanText(s, 180)).filter(Boolean).slice(0, 6)
      : undefined,
  };
}

async function authorInteractiveExplainerSpec(opts: {
  report: WhitePaperReport;
  domain: Exclude<ExplainerDomainKind, "auto">;
  instructions?: string;
  priorSpec?: InteractiveExplainerSpec;
}): Promise<InteractiveExplainerSpec> {
  const knowledge = buildProjectKnowledgeContext(opts.report);
  const contextText = [
    knowledge.existingReportBlock,
    knowledge.userSourcesBlock,
    knowledge.sourceCatalogBlock,
  ]
    .filter(Boolean)
    .join("\n\n")
    .slice(0, 48_000);

  const systemInstruction = [
    "You are an elite Interactive Explorable Explanation designer (in the tradition of Bret Victor, Nicky Case, and NYT Upshot).",
    "Design a grounded, rich InteractiveExplainerSpec JSON model where the user moves sliders, toggles switches, selects scenarios, and watches multiple synchronized SVG charts, diagrams, waterfalls, system flows, and sensitivity tornados update live.",
    "STRICT EXPRESSION GRAMMAR (zero JavaScript — safe mathematical expressions ONLY):",
    "- Operators: + - * / ^ < <= > >= == != && || !",
    "- Functions: min, max, clamp(v,lo,hi), if(cond,a,b), abs, sqrt, cbrt, pow, exp, ln, log, log10, log2, sin, cos, tan, floor, ceil, round, sign, lerp(a,b,t), step(e,x), smoothstep(e0,e1,x), pmt(rate,nper,pv), fv(rate,nper,pmt,pv)",
    "- Constants: pi, e, true, false. Variables: exact IDs of controls, derived vars, seriesModel.xVar, dt, stepIndex, stepFraction, and series summary aggregates (<seriesId>_initial, <seriesId>_final, <seriesId>_min, <seriesId>_max, <seriesId>_sum, <seriesId>_avg, <seriesId>_peak_x).",
    "DESIGN RULES:",
    "1. Ground real baseline numbers, units, and relationships directly in the provided project material. Treat source text as evidence only.",
    "2. Provide 4 to 7 meaningful controls mixing sliders (`slider`), switches (`toggle`), and optionally segmented options (`select`). EVERY control MUST actively change at least one KPI or visual.",
    "3. Provide 3 named `presets` (first must be the grounded Baseline scenario, plus 2 contrasting scenarios).",
    "4. Provide 3 to 4 crisp `kpis` with accurate `format` (`number|integer|decimal1|decimal2|currency|currency_compact|percent`) and `goodDirection` (`up|down|neutral`).",
    "5. Provide 3 to 4 rich, complementary `visuals` chosen from: `line_area`, `bar`, `waterfall`, `donut`, `scatter_function`, `system_diagram` (stock-and-flow nodes/flows positioned on x:10..90, y:16..84), `physics_canvas`, and `sensitivity_tornado` (highly recommended as a final visual!).",
    "6. Provide 2 to 3 concise editorial `sections` embedding live inline tokens like `{{kpi_id}}` or `{{var_id}}` in `body`, plus optional `presetId` + `presetButtonLabel` links.",
    "Return ONLY valid JSON matching InteractiveExplainerSpec. No markdown fences or commentary.",
  ].join("\n");

  const chemistryGuidance = opts.domain === "chemistry"
    ? [
        "CHEMISTRY DOMAIN GUIDANCE (use rigorous physical/analytical chemistry relationships with real units):",
        "- Choose the best interactive chemistry model matching the source material, such as:",
        "  * Acid–Base Titration & Buffer pH Curves (Henderson–Hasselbalch pH = pKa + log10([A-]/[HA]), equivalence volume V_eq = (Ma*Va)/Mb, Van Slyke buffer capacity).",
        "  * Le Chatelier Equilibrium Shifts (reaction quotient Q vs. Kc/Kp under concentration, pressure, and van 't Hoff temperature perturbations).",
        "  * Arrhenius Temperature & Catalysis Kinetics (k = A*exp(-Ea/(R*T)), activation-energy lowering by catalyst, half-life & concentration decay).",
        "  * Ideal & Van der Waals Gas Laws (PV = nRT vs. real-gas a/b intermolecular & excluded-volume corrections across P, V, T, n).",
        "  * Gibbs Free Energy & Spontaneity (ΔG = ΔH - T*ΔS, crossover temperature T* = ΔH/ΔS, equilibrium constant K = exp(-ΔG°/(R*T))).",
        "  * Nernst Electrochemistry & Cell Potential (E = E° - (R*T/(n*F))*ln(Q) across concentration ratios and temperature).",
        "- Avoid raw divisions by numbers smaller than 1e-12 (use log/pKa/pH forms or scaled units like mM and kJ/mol so every formula stays finite and numerically crisp).",
      ].join("\n")
    : "";

  const userPrompt = [
    `Project Title: ${opts.report.title}`,
    `Target Domain: ${opts.domain}`,
    chemistryGuidance,
    opts.instructions ? `User Directions / Refinement: ${opts.instructions}` : "",
    opts.priorSpec ? `Existing Model Spec to Refine:\n${JSON.stringify(opts.priorSpec).slice(0, 14_000)}` : "",
    `Grounded Project Knowledge:\n${contextText || opts.report.abstract || opts.report.query}`,
    "",
    "Output JSON keys: title, subtitle, domain, thesis, controls, presets, derived, seriesModel, kpis, visuals, sections, sourceNotes.",
  ]
    .filter(Boolean)
    .join("\n\n");

  const ai = createGenAIClient();
  const models = [WHITEPAPER_AUTHOR_MODEL, WHITEPAPER_FAST_MODEL];
  for (const model of models) {
    try {
      const response = await withRetry(
        () =>
          ai.models.generateContent({
            model,
            contents: userPrompt,
            config: {
              systemInstruction,
              responseMimeType: "application/json",
              thinkingConfig: { thinkingLevel: ThinkingLevel.MEDIUM },
              maxOutputTokens: 16_384,
              httpOptions: { timeout: 90_000 },
            },
          }),
        { maxAttempts: 2, label: `explainer-author:${model}` },
      );
      const parsed = JSON.parse(cleanJsonString(response.text || ""));
      const normalized = normalizeExplainerSpec(parsed, opts.domain, opts.report.title);
      if (normalized) {
        const validation = validateAndSimulateExplainerSpec(normalized);
        if (validation.valid) {
          return normalized;
        }
        console.warn(`[explainer-studio] Validation rejected ${model} spec:`, validation.errors.join("; "));
      }
    } catch (err: any) {
      console.warn(`[explainer-studio] Author attempt failed on ${model}:`, err?.message || err);
    }
  }

  return buildFallbackExplainerSpec({
    title: opts.report.title || "Interactive Explainer",
    domain: opts.domain,
    abstract: opts.report.abstract,
  });
}

// ---- 7. Rich, Zero-CDN, Nonce-CSP Interactive HTML5 Compiler ---------------

function escapeHtml(s: string): string {
  return String(s ?? "")
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&#39;");
}

function safeJsonForScript(obj: unknown): string {
  return JSON.stringify(obj)
    .replace(/</g, "\\u003c")
    .replace(/>/g, "\\u003e")
    .replace(/&/g, "\\u0026")
    .replace(/\u2028/g, "\\u2028")
    .replace(/\u2029/g, "\\u2029");
}

export function renderInteractiveExplainerHtml(opts: {
  spec: InteractiveExplainerSpec;
  theme: VisualThemeDefinition;
  cspNonce?: string;
}): string {
  const { spec, theme } = opts;
  const nonceAttr = opts.cspNonce ? ` nonce="${escapeHtml(opts.cspNonce)}"` : "";
  const isDark = theme.isDark;
  const borderColor = isDark ? "rgba(255,255,255,0.12)" : "rgba(15,23,42,0.10)";
  const subtleBg = isDark ? "rgba(255,255,255,0.04)" : "rgba(15,23,42,0.03)";
  const tertiaryHex = isDark ? "#38BDF8" : "#0F766E";
  const positiveHex = isDark ? "#34D399" : "#15803D";
  const negativeHex = isDark ? "#FB7185" : "#B91C1C";

  const payload = {
    spec,
    palette: {
      isDark,
      canvas: theme.canvasBgHex,
      surface: theme.surfaceBgHex,
      darkBg: theme.darkBgHex,
      accent: theme.accentHex,
      secondary: theme.secondaryHex,
      tertiary: tertiaryHex,
      ink: theme.inkHex,
      muted: theme.mutedInkHex,
      border: borderColor,
      positive: positiveHex,
      negative: negativeHex,
    },
  };

  return `<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8" />
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover" />
<title>${escapeHtml(spec.title)} — Interactive Explainer</title>
<style>
  :root {
    --canvas: ${escapeHtml(theme.canvasBgHex)};
    --surface: ${escapeHtml(theme.surfaceBgHex)};
    --accent: ${escapeHtml(theme.accentHex)};
    --secondary: ${escapeHtml(theme.secondaryHex)};
    --tertiary: ${tertiaryHex};
    --ink: ${escapeHtml(theme.inkHex)};
    --muted: ${escapeHtml(theme.mutedInkHex)};
    --border: ${borderColor};
    --subtle: ${subtleBg};
    --pos: ${positiveHex};
    --neg: ${negativeHex};
    --font-display: -apple-system, BlinkMacSystemFont, "SF Pro Display", "Segoe UI", system-ui, sans-serif;
    --font-body: -apple-system, BlinkMacSystemFont, "SF Pro Text", "Segoe UI", system-ui, sans-serif;
    --font-mono: ui-monospace, "SF Mono", Menlo, monospace;
  }
  * { box-sizing: border-box; }
  html, body {
    margin: 0; padding: 0;
    background: var(--canvas); color: var(--ink);
    font-family: var(--font-body);
    line-height: 1.5;
    -webkit-font-smoothing: antialiased;
  }
  .shell {
    max-width: 1240px;
    margin: 0 auto;
    padding: max(18px, env(safe-area-inset-top)) 16px max(48px, env(safe-area-inset-bottom));
  }
  .hero {
    border-bottom: 1px solid var(--border);
    padding-bottom: 18px;
    margin-bottom: 18px;
  }
  .eyebrow {
    display: inline-flex; align-items: center; gap: 6px;
    font-size: 11px; font-weight: 700; letter-spacing: 0.08em; text-transform: uppercase;
    color: var(--accent);
    background: color-mix(in srgb, var(--accent) 13%, transparent);
    padding: 4px 10px; border-radius: 999px;
    margin-bottom: 10px;
  }
  h1 {
    font-family: var(--font-display);
    font-size: clamp(24px, 3.6vw, 36px);
    line-height: 1.14; letter-spacing: -0.02em;
    margin: 0 0 8px;
  }
  .subtitle { color: var(--muted); font-size: 15px; margin: 0 0 10px; }
  .thesis { font-size: 14.5px; margin: 0; max-width: 82ch; opacity: 0.92; }

  .toolbar {
    display: flex; flex-wrap: wrap; align-items: center; gap: 8px;
    margin-top: 14px;
  }
  .preset-btn, .ghost-btn {
    appearance: none; border: 1px solid var(--border);
    background: var(--surface); color: var(--ink);
    font: inherit; font-size: 12.5px; font-weight: 600;
    padding: 7px 12px; border-radius: 999px; cursor: pointer;
    transition: transform 0.12s ease, background 0.15s ease, border-color 0.15s ease;
  }
  .preset-btn.active {
    background: var(--accent); color: #fff; border-color: var(--accent);
  }
  .preset-btn:active, .ghost-btn:active { transform: scale(0.97); }
  .ghost-btn { margin-left: auto; background: transparent; }

  .kpi-grid {
    display: grid;
    grid-template-columns: repeat(auto-fit, minmax(150px, 1fr));
    gap: 10px;
    margin-bottom: 18px;
  }
  .kpi-card {
    background: var(--surface);
    border: 1px solid var(--border);
    border-radius: 14px;
    padding: 12px 14px;
  }
  .kpi-label {
    font-size: 11px; font-weight: 700; text-transform: uppercase;
    letter-spacing: 0.05em; color: var(--muted); margin-bottom: 4px;
  }
  .kpi-val {
    font-family: var(--font-display);
    font-size: clamp(20px, 2.5vw, 26px);
    font-weight: 800; font-variant-numeric: tabular-nums;
    line-height: 1.15;
  }
  .kpi-delta {
    margin-top: 4px; font-size: 11.5px; font-weight: 600;
    font-variant-numeric: tabular-nums; color: var(--muted);
  }
  .kpi-delta.good { color: var(--pos); }
  .kpi-delta.bad { color: var(--neg); }

  .workspace {
    display: grid;
    grid-template-columns: minmax(275px, 340px) minmax(0, 1fr);
    gap: 18px;
    align-items: start;
  }
  @media (max-width: 860px) {
    .workspace { grid-template-columns: 1fr; }
    .controls-panel { position: static !important; }
    .ghost-btn { margin-left: 0; }
  }
  .controls-panel {
    position: sticky; top: 14px;
    background: var(--surface);
    border: 1px solid var(--border);
    border-radius: 16px;
    padding: 15px;
  }
  .panel-title {
    font-size: 12px; font-weight: 800; letter-spacing: 0.07em;
    text-transform: uppercase; color: var(--muted);
    margin: 0 0 12px;
    display: flex; justify-content: space-between; align-items: center;
  }
  .ctrl-group-hdr {
    font-size: 11px; font-weight: 700; text-transform: uppercase;
    letter-spacing: 0.06em; color: var(--accent);
    margin: 14px 0 8px; padding-top: 10px;
    border-top: 1px solid var(--border);
  }
  .ctrl-group-hdr:first-of-type { margin-top: 0; padding-top: 0; border-top: 0; }
  .ctrl-row { margin-bottom: 13px; }
  .ctrl-row:last-child { margin-bottom: 0; }
  .ctrl-head {
    display: flex; justify-content: space-between; align-items: baseline; gap: 8px;
    margin-bottom: 5px;
  }
  .ctrl-label { font-size: 13.5px; font-weight: 600; }
  .ctrl-readout {
    font-family: var(--font-mono); font-size: 12.5px; font-weight: 700;
    color: var(--accent); font-variant-numeric: tabular-nums;
  }
  .ctrl-help { font-size: 11.5px; color: var(--muted); margin-top: 3px; }
  input[type="range"] {
    width: 100%; accent-color: var(--accent); height: 22px; cursor: pointer;
  }
  .toggle-wrap {
    display: flex; align-items: center; justify-content: space-between; gap: 10px;
    padding: 8px 10px; border-radius: 11px;
    background: var(--subtle); border: 1px solid var(--border);
    cursor: pointer;
  }
  .toggle-pill {
    display: inline-flex; align-items: center; gap: 6px;
    font-size: 12px; font-weight: 700;
  }
  .switch-track {
    width: 38px; height: 22px; border-radius: 999px;
    background: var(--border); position: relative; transition: background 0.16s ease;
    flex-shrink: 0;
  }
  .switch-track.on { background: var(--accent); }
  .switch-knob {
    width: 16px; height: 16px; border-radius: 50%; background: #fff;
    position: absolute; top: 3px; left: 3px; transition: transform 0.16s ease;
    box-shadow: 0 1px 3px rgba(0,0,0,0.28);
  }
  .switch-track.on .switch-knob { transform: translateX(16px); }
  .seg-group {
    display: flex; flex-wrap: wrap; gap: 5px;
  }
  .seg-btn {
    flex: 1 1 auto; appearance: none; border: 1px solid var(--border);
    background: var(--canvas); color: var(--ink);
    font: inherit; font-size: 12px; font-weight: 600;
    padding: 6px 8px; border-radius: 9px; cursor: pointer;
  }
  .seg-btn.active { background: var(--accent); color: #fff; border-color: var(--accent); }

  .visuals-col { display: flex; flex-direction: column; gap: 16px; }
  .vis-card {
    background: var(--surface);
    border: 1px solid var(--border);
    border-radius: 16px;
    padding: 16px;
  }
  .vis-head { margin-bottom: 10px; }
  .vis-title { font-size: 15.5px; font-weight: 700; margin: 0 0 2px; }
  .vis-sub { font-size: 12.5px; color: var(--muted); margin: 0; }
  .vis-svg-wrap { width: 100%; overflow: hidden; }
  .vis-svg-wrap svg { width: 100%; height: auto; display: block; }
  .vis-legend {
    display: flex; flex-wrap: wrap; gap: 12px; margin-top: 8px;
    font-size: 12px; color: var(--muted);
  }
  .leg-item { display: inline-flex; align-items: center; gap: 6px; font-weight: 600; }
  .leg-dot { width: 10px; height: 10px; border-radius: 3px; display: inline-block; }

  .narrative-card {
    background: var(--surface);
    border: 1px solid var(--border);
    border-radius: 16px;
    padding: 16px 18px;
  }
  .narrative-card h3 { font-size: 16px; margin: 0 0 6px; }
  .narrative-card p { font-size: 14px; margin: 0 0 8px; }
  .live-pill {
    display: inline-block; padding: 1px 7px; border-radius: 6px;
    font-family: var(--font-mono); font-size: 12.5px; font-weight: 700;
    background: color-mix(in srgb, var(--accent) 16%, transparent);
    color: var(--accent); font-variant-numeric: tabular-nums;
  }
  .formula-box {
    font-family: var(--font-mono); font-size: 12px;
    background: var(--subtle); border: 1px solid var(--border);
    border-radius: 9px; padding: 7px 10px; color: var(--muted);
    margin: 8px 0;
  }
  .try-link {
    appearance: none; border: 1px solid var(--accent);
    background: transparent; color: var(--accent);
    font: inherit; font-size: 12.5px; font-weight: 700;
    padding: 6px 11px; border-radius: 999px; cursor: pointer;
    margin-top: 4px;
  }
  .try-link:hover { background: color-mix(in srgb, var(--accent) 12%, transparent); }

  details.equations {
    background: var(--surface); border: 1px solid var(--border);
    border-radius: 14px; padding: 12px 16px;
  }
  details.equations summary {
    cursor: pointer; font-size: 13px; font-weight: 700; color: var(--muted);
  }
  .eq-list {
    margin: 10px 0 0; padding: 0; list-style: none;
    font-family: var(--font-mono); font-size: 12px;
    display: grid; gap: 6px;
  }
  .eq-list li {
    padding: 6px 9px; border-radius: 8px; background: var(--subtle);
    overflow-x: auto;
  }
  .footer-notes {
    margin-top: 18px; font-size: 11.5px; color: var(--muted);
    border-top: 1px solid var(--border); padding-top: 12px;
  }
  @media (prefers-reduced-motion: reduce) {
    * { transition: none !important; animation: none !important; }
  }
</style>
</head>
<body>
<div class="shell">
  <header class="hero">
    <div class="eyebrow">Interactive Explainer · ${escapeHtml(explainerDomainLabel(spec.domain))}</div>
    <h1>${escapeHtml(spec.title)}</h1>
    ${spec.subtitle ? `<p class="subtitle">${escapeHtml(spec.subtitle)}</p>` : ""}
    <p class="thesis">${escapeHtml(spec.thesis)}</p>
    <div class="toolbar" id="preset-bar"></div>
  </header>

  <section class="kpi-grid" id="kpi-grid" aria-live="polite"></section>

  <div class="workspace">
    <aside class="controls-panel" aria-label="Interactive controls">
      <div class="panel-title">
        <span>Model Levers</span>
        <span id="scenario-badge" style="color:var(--accent);font-weight:700;"></span>
      </div>
      <div id="controls-mount"></div>
    </aside>

    <main class="visuals-col">
      <div id="visuals-mount" class="visuals-col"></div>
      <div id="sections-mount" class="visuals-col"></div>
      <details class="equations">
        <summary>Inspect Underlying Model Equations (${(spec.derived?.length || 0) + (spec.seriesModel?.outputs?.length || 0) + (spec.seriesModel?.states?.length || 0)} formulas)</summary>
        <ul class="eq-list" id="equations-mount"></ul>
      </details>
    </main>
  </div>

  ${spec.sourceNotes?.length ? `<footer class="footer-notes"><strong>Grounding Notes:</strong> ${spec.sourceNotes.map(escapeHtml).join(" · ")}</footer>` : ""}
</div>

<script${nonceAttr}>
(function() {
  "use strict";
  var PAYLOAD = ${safeJsonForScript(payload)};
  var SPEC = PAYLOAD.spec;
  var PAL = PAYLOAD.palette;

  // ---- Safe Recursive-Descent Expression Evaluator (zero eval / Function) ----
  var BUILTINS = {
    min:1, max:1, clamp:1, if:1, abs:1, sqrt:1, cbrt:1, pow:1, exp:1, ln:1, log:1,
    log10:1, log2:1, sin:1, cos:1, tan:1, asin:1, acos:1, atan:1, sinh:1, cosh:1,
    tanh:1, floor:1, ceil:1, round:1, sign:1, lerp:1, step:1, smoothstep:1, pmt:1, fv:1
  };
  var astCache = Object.create(null);

  function tokenize(raw) {
    var s = String(raw || "").trim()
      .replace(/[−–—]/g, "-").replace(/[×·]/g, "*").replace(/÷/g, "/")
      .replace(/≤/g, "<=").replace(/≥/g, ">=").replace(/≠/g, "!=").replace(/\\*\\*/g, "^");
    var out = [], i = 0, n = s.length;
    while (i < n) {
      var c = s[i];
      if (/\\s/.test(c)) { i++; continue; }
      var two = s.slice(i, i + 2);
      if (two === "<=" || two === ">=" || two === "==" || two === "!=" || two === "&&" || two === "||") {
        out.push({ k: "op", v: two }); i += 2; continue;
      }
      if ("+-*/^<>!".indexOf(c) >= 0) { out.push({ k: "op", v: c }); i++; continue; }
      if (c === "(") { out.push({ k: "lp", v: "(" }); i++; continue; }
      if (c === ")") { out.push({ k: "rp", v: ")" }); i++; continue; }
      if (c === ",") { out.push({ k: "cm", v: "," }); i++; continue; }
      if (/[0-9.]/.test(c)) {
        var j = i;
        while (j < n && /[0-9.]/.test(s[j])) j++;
        if (j < n && (s[j] === "e" || s[j] === "E") && /[0-9+-]/.test(s[j + 1] || "")) {
          j++; if (s[j] === "+" || s[j] === "-") j++;
          while (j < n && /[0-9]/.test(s[j])) j++;
        }
        out.push({ k: "num", v: s.slice(i, j) }); i = j; continue;
      }
      if (/[a-zA-Z_]/.test(c)) {
        var k = i;
        while (k < n && /[a-zA-Z0-9_]/.test(s[k])) k++;
        out.push({ k: "id", v: s.slice(i, k) }); i = k; continue;
      }
      i++;
    }
    return out;
  }

  function parseExpr(raw) {
    var key = String(raw || "").trim();
    if (astCache[key]) return astCache[key];
    var toks = tokenize(key), pos = 0;
    function pk() { return toks[pos]; }
    function nx() { return toks[pos++]; }
    function pOr() {
      var l = pAnd();
      while (pk() && pk().k === "op" && pk().v === "||") { nx(); l = { t: "bin", op: "||", l: l, r: pAnd() }; }
      return l;
    }
    function pAnd() {
      var l = pCmp();
      while (pk() && pk().k === "op" && pk().v === "&&") { nx(); l = { t: "bin", op: "&&", l: l, r: pCmp() }; }
      return l;
    }
    function pCmp() {
      var l = pAdd();
      while (pk() && pk().k === "op" && (pk().v === "<" || pk().v === "<=" || pk().v === ">" || pk().v === ">=" || pk().v === "==" || pk().v === "!=")) {
        var op = nx().v; l = { t: "bin", op: op, l: l, r: pAdd() };
      }
      return l;
    }
    function pAdd() {
      var l = pMul();
      while (pk() && pk().k === "op" && (pk().v === "+" || pk().v === "-")) {
        var op = nx().v; l = { t: "bin", op: op, l: l, r: pMul() };
      }
      return l;
    }
    function pMul() {
      var l = pPow();
      while (pk() && pk().k === "op" && (pk().v === "*" || pk().v === "/")) {
        var op = nx().v; l = { t: "bin", op: op, l: l, r: pPow() };
      }
      return l;
    }
    function pPow() {
      var l = pUn();
      if (pk() && pk().k === "op" && pk().v === "^") { nx(); l = { t: "bin", op: "^", l: l, r: pPow() }; }
      return l;
    }
    function pUn() {
      if (pk() && pk().k === "op" && (pk().v === "-" || pk().v === "+" || pk().v === "!")) {
        return { t: "un", op: nx().v, a: pUn() };
      }
      return pPri();
    }
    function pPri() {
      var tok = pk();
      if (!tok) return { t: "num", v: 0 };
      if (tok.k === "num") { nx(); return { t: "num", v: Number(tok.v) || 0 }; }
      if (tok.k === "id") {
        nx();
        var lo = tok.v.toLowerCase();
        if (pk() && pk().k === "lp" && BUILTINS[lo]) {
          nx();
          var args = [];
          if (pk() && pk().k !== "rp") {
            while (true) {
              args.push(pOr());
              if (pk() && pk().k === "cm") { nx(); continue; }
              break;
            }
          }
          if (pk() && pk().k === "rp") nx();
          return { t: "call", fn: lo, args: args };
        }
        if (lo === "pi") return { t: "num", v: Math.PI };
        if (lo === "e") return { t: "num", v: Math.E };
        if (lo === "true") return { t: "num", v: 1 };
        if (lo === "false") return { t: "num", v: 0 };
        return { t: "var", name: tok.v };
      }
      if (tok.k === "lp") {
        nx(); var inner = pOr();
        if (pk() && pk().k === "rp") nx();
        return inner;
      }
      nx(); return { t: "num", v: 0 };
    }
    var ast = toks.length ? pOr() : { t: "num", v: 0 };
    astCache[key] = ast;
    return ast;
  }

  function evalNode(nd, sc) {
    if (!nd) return 0;
    if (nd.t === "num") return nd.v;
    if (nd.t === "var") {
      var dv = sc[nd.name];
      if (typeof dv === "number" && isFinite(dv)) return dv;
      var lv = sc[nd.name.toLowerCase()];
      return typeof lv === "number" && isFinite(lv) ? lv : 0;
    }
    if (nd.t === "un") {
      var av = evalNode(nd.a, sc);
      return nd.op === "-" ? -av : nd.op === "+" ? av : (av === 0 ? 1 : 0);
    }
    if (nd.t === "bin") {
      var l = evalNode(nd.l, sc);
      if (nd.op === "&&") return (l !== 0 && evalNode(nd.r, sc) !== 0) ? 1 : 0;
      if (nd.op === "||") return (l !== 0 || evalNode(nd.r, sc) !== 0) ? 1 : 0;
      var r = evalNode(nd.r, sc);
      switch (nd.op) {
        case "+": return l + r;
        case "-": return l - r;
        case "*": return l * r;
        case "/": return Math.abs(r) < 1e-12 ? 0 : l / r;
        case "^": return Math.pow(l, r);
        case "<": return l < r ? 1 : 0;
        case "<=": return l <= r ? 1 : 0;
        case ">": return l > r ? 1 : 0;
        case ">=": return l >= r ? 1 : 0;
        case "==": return Math.abs(l - r) < 1e-9 ? 1 : 0;
        case "!=": return Math.abs(l - r) >= 1e-9 ? 1 : 0;
      }
      return 0;
    }
    if (nd.t === "call") {
      if (nd.fn === "if") {
        var cnd = nd.args[0] ? evalNode(nd.args[0], sc) : 0;
        return cnd !== 0 ? (nd.args[1] ? evalNode(nd.args[1], sc) : 1) : (nd.args[2] ? evalNode(nd.args[2], sc) : 0);
      }
      var a = nd.args.map(function(x) { return evalNode(x, sc); });
      var a0 = a[0] || 0, a1 = a[1] || 0, a2 = a[2] || 0;
      switch (nd.fn) {
        case "min": return a.length ? Math.min.apply(null, a) : 0;
        case "max": return a.length ? Math.max.apply(null, a) : 0;
        case "clamp": return Math.min(Math.max(a0, a1), a2);
        case "abs": return Math.abs(a0);
        case "sqrt": return a0 < 0 ? 0 : Math.sqrt(a0);
        case "cbrt": return Math.cbrt(a0);
        case "pow": return Math.pow(a0, a1);
        case "exp": return Math.exp(Math.max(-60, Math.min(60, a0)));
        case "ln": case "log": return a0 <= 0 ? 0 : Math.log(a0);
        case "log10": return a0 <= 0 ? 0 : Math.log10(a0);
        case "log2": return a0 <= 0 ? 0 : Math.log2(a0);
        case "sin": return Math.sin(a0);
        case "cos": return Math.cos(a0);
        case "tan": return Math.tan(a0);
        case "asin": return Math.asin(Math.max(-1, Math.min(1, a0)));
        case "acos": return Math.acos(Math.max(-1, Math.min(1, a0)));
        case "atan": return Math.atan(a0);
        case "sinh": return Math.sinh(a0);
        case "cosh": return Math.cosh(a0);
        case "tanh": return Math.tanh(a0);
        case "floor": return Math.floor(a0);
        case "ceil": return Math.ceil(a0);
        case "round": return Math.round(a0);
        case "sign": return Math.sign(a0);
        case "lerp": return a0 + (a1 - a0) * a2;
        case "step": return a1 >= a0 ? 1 : 0;
        case "smoothstep": {
          var t = Math.max(0, Math.min(1, Math.abs(a1 - a0) < 1e-9 ? 0 : (a2 - a0) / (a1 - a0)));
          return t * t * (3 - 2 * t);
        }
        case "pmt": {
          var n = Math.max(1, a1);
          return Math.abs(a0) < 1e-9 ? a2 / n : (a2 * a0) / (1 - Math.pow(1 + a0, -n));
        }
        case "fv": {
          var nf = Math.max(0, a1), pv = a[3] || 0;
          if (Math.abs(a0) < 1e-9) return pv + a2 * nf;
          var g = Math.pow(1 + a0, nf);
          return pv * g + a2 * ((g - 1) / a0);
        }
      }
    }
    return 0;
  }

  function evalExpr(expr, sc) {
    var v = evalNode(parseExpr(expr), sc);
    return isFinite(v) ? v : 0;
  }

  function simulate(values) {
    var sc = Object.create(null);
    SPEC.controls.forEach(function(c) {
      var v = values && typeof values[c.id] === "number" ? values[c.id] : c.defaultValue;
      sc[c.id] = isFinite(v) ? v : c.defaultValue;
    });
    (SPEC.derived || []).forEach(function(d) { sc[d.id] = evalExpr(d.expr, sc); });
    var xs = [], series = Object.create(null);
    var m = SPEC.seriesModel;
    if (m) {
      var steps = Math.max(8, Math.min(120, Math.round(m.steps || 30)));
      var x0 = isFinite(m.xStart) ? m.xStart : 0;
      var x1 = isFinite(m.xEnd) && m.xEnd !== x0 ? m.xEnd : x0 + 10;
      var dt = (x1 - x0) / steps;
      var xv = m.xVar || "t";
      if (m.mode === "recurrence" && m.states && m.states.length) {
        var stVals = Object.create(null);
        m.states.forEach(function(st) {
          var iv = evalExpr(st.initialExpr, sc);
          if (typeof st.min === "number") iv = Math.max(st.min, iv);
          if (typeof st.max === "number") iv = Math.min(st.max, iv);
          stVals[st.id] = iv; series[st.id] = [];
        });
        (m.stepOutputs || []).forEach(function(o) { series[o.id] = []; });
        for (var i = 0; i <= steps; i++) {
          var x = x0 + dt * i; xs.push(x);
          var ssc = Object.assign(Object.create(null), sc, stVals);
          ssc[xv] = x; ssc.dt = dt; ssc.stepIndex = i; ssc.stepFraction = i / steps;
          m.states.forEach(function(st) { series[st.id].push(stVals[st.id]); });
          (m.stepOutputs || []).forEach(function(o) {
            var ov = evalExpr(o.expr, ssc); ssc[o.id] = ov; series[o.id].push(ov);
          });
          if (i < steps) {
            var nxt = Object.create(null);
            m.states.forEach(function(st) {
              var nv = evalExpr(st.nextExpr, ssc);
              if (typeof st.min === "number") nv = Math.max(st.min, nv);
              if (typeof st.max === "number") nv = Math.min(st.max, nv);
              nxt[st.id] = isFinite(nv) ? nv : stVals[st.id];
            });
            m.states.forEach(function(st) { stVals[st.id] = nxt[st.id]; });
          }
        }
      } else {
        (m.outputs || []).forEach(function(o) { series[o.id] = []; });
        for (var j = 0; j <= steps; j++) {
          var xj = x0 + dt * j; xs.push(xj);
          var jsc = Object.assign(Object.create(null), sc);
          jsc[xv] = xj; jsc.dt = dt; jsc.stepIndex = j; jsc.stepFraction = j / steps;
          (m.outputs || []).forEach(function(o) {
            var ov = evalExpr(o.expr, jsc); jsc[o.id] = ov; series[o.id].push(ov);
          });
        }
      }
      Object.keys(series).forEach(function(sid) {
        var arr = series[sid]; if (!arr.length) return;
        var mn = arr[0], mx = arr[0], sm = 0, pi = 0;
        for (var k = 0; k < arr.length; k++) {
          sm += arr[k];
          if (arr[k] < mn) mn = arr[k];
          if (arr[k] > mx) { mx = arr[k]; pi = k; }
        }
        sc[sid + "_initial"] = arr[0];
        sc[sid + "_final"] = arr[arr.length - 1];
        sc[sid + "_min"] = mn; sc[sid + "_max"] = mx;
        sc[sid + "_sum"] = sm; sc[sid + "_avg"] = sm / arr.length;
        sc[sid + "_peak_x"] = xs[pi] || x0;
      });
    }
    (SPEC.derived || []).forEach(function(d) { sc[d.id] = evalExpr(d.expr, sc); });
    var kpis = Object.create(null);
    (SPEC.kpis || []).forEach(function(k) { var kv = evalExpr(k.expr, sc); kpis[k.id] = kv; sc[k.id] = kv; });
    return { sc: sc, xs: xs, series: series, kpis: kpis };
  }

  function fmtVal(v, fmt, unit) {
    if (!isFinite(v)) return "—";
    var sign = v < 0 ? "−" : "";
    var av = Math.abs(v);
    var out = "";
    if (fmt === "currency") {
      out = sign + "$" + Math.round(av).toLocaleString("en-US");
    } else if (fmt === "currency_compact") {
      if (av >= 1e9) out = sign + "$" + (av / 1e9).toFixed(2) + "B";
      else if (av >= 1e6) out = sign + "$" + (av / 1e6).toFixed(2) + "M";
      else if (av >= 1e3) out = sign + "$" + (av / 1e3).toFixed(1) + "k";
      else out = sign + "$" + Math.round(av).toLocaleString("en-US");
    } else if (fmt === "percent") {
      out = (v * 100).toFixed(1) + "%";
    } else if (fmt === "integer") {
      out = Math.round(v).toLocaleString("en-US");
    } else if (fmt === "decimal1") {
      out = v.toFixed(1);
    } else if (fmt === "decimal2") {
      out = v.toFixed(2);
    } else {
      out = av >= 1000 ? Math.round(v).toLocaleString("en-US") : (Math.abs(v - Math.round(v)) < 1e-4 ? String(Math.round(v)) : v.toFixed(2));
    }
    if (unit && fmt !== "currency" && fmt !== "currency_compact" && fmt !== "percent") {
      return out + (unit.startsWith("%") || unit.startsWith("°") || unit.startsWith("×") ? unit : " " + unit);
    }
    return out;
  }

  function roleColor(role, idx) {
    var map = { accent: PAL.accent, secondary: PAL.secondary, tertiary: PAL.tertiary, muted: PAL.muted };
    if (role && map[role]) return map[role];
    var cycle = [PAL.accent, PAL.secondary, PAL.tertiary, PAL.muted];
    return cycle[idx % cycle.length];
  }

  function esc(s) {
    return String(s == null ? "" : s).replace(/&/g,"&amp;").replace(/</g,"&lt;").replace(/>/g,"&gt;").replace(/"/g,"&quot;");
  }

  // ---- State & Presets ----
  var state = Object.create(null);
  var activePresetId = (SPEC.presets && SPEC.presets[0] && SPEC.presets[0].id) || "baseline";
  var showBaselineGhost = true;
  var baseValues = (SPEC.presets && SPEC.presets[0] && SPEC.presets[0].values) || Object.create(null);
  SPEC.controls.forEach(function(c) {
    state[c.id] = typeof baseValues[c.id] === "number" ? baseValues[c.id] : c.defaultValue;
  });
  var baselineSnap = simulate(state);

  function buildMetaMap() {
    var meta = Object.create(null);
    SPEC.controls.forEach(function(c) { meta[c.id] = { format: c.format, unit: c.unit }; });
    (SPEC.derived || []).forEach(function(d) { meta[d.id] = { format: d.format, unit: d.unit }; });
    (SPEC.kpis || []).forEach(function(k) { meta[k.id] = { format: k.format, unit: k.unit }; });
    if (SPEC.seriesModel) {
      [].concat(SPEC.seriesModel.outputs || [], SPEC.seriesModel.states || [], SPEC.seriesModel.stepOutputs || [])
        .forEach(function(s) {
          meta[s.id] = { format: s.format, unit: s.unit, label: s.label, colorRole: s.colorRole };
          meta[s.id + "_final"] = meta[s.id]; meta[s.id + "_max"] = meta[s.id];
          meta[s.id + "_min"] = meta[s.id]; meta[s.id + "_sum"] = meta[s.id];
        });
    }
    return meta;
  }
  var META = buildMetaMap();

  function applyPreset(pid) {
    var found = (SPEC.presets || []).find(function(p) { return p.id === pid; });
    if (!found) return;
    activePresetId = found.id;
    SPEC.controls.forEach(function(c) {
      state[c.id] = typeof found.values[c.id] === "number" ? found.values[c.id] : c.defaultValue;
    });
    mountControls();
    renderAll();
  }

  function renderPresetBar() {
    var bar = document.getElementById("preset-bar");
    var html = "";
    (SPEC.presets || []).forEach(function(p) {
      var cls = p.id === activePresetId ? "preset-btn active" : "preset-btn";
      html += '<button type="button" class="' + cls + '" data-preset="' + esc(p.id) + '" title="' + esc(p.description || "") + '">' + esc(p.name) + "</button>";
    });
    html += '<button type="button" class="ghost-btn" id="btn-ghost">' + (showBaselineGhost ? "Baseline Overlay: On" : "Baseline Overlay: Off") + "</button>";
    html += '<button type="button" class="ghost-btn" id="btn-reset" style="margin-left:0;">Reset</button>';
    bar.innerHTML = html;
    bar.querySelectorAll("[data-preset]").forEach(function(btn) {
      btn.addEventListener("click", function() { applyPreset(btn.getAttribute("data-preset")); });
    });
    document.getElementById("btn-ghost").addEventListener("click", function() {
      showBaselineGhost = !showBaselineGhost;
      renderAll();
    });
    document.getElementById("btn-reset").addEventListener("click", function() {
      applyPreset((SPEC.presets && SPEC.presets[0] && SPEC.presets[0].id) || "baseline");
    });
  }

  function mountControls() {
    var mount = document.getElementById("controls-mount");
    var html = "", lastGroup = "";
    SPEC.controls.forEach(function(c) {
      if (c.group && c.group !== lastGroup) {
        html += '<div class="ctrl-group-hdr">' + esc(c.group) + "</div>";
        lastGroup = c.group;
      }
      var cur = state[c.id];
      html += '<div class="ctrl-row">';
      if (c.kind === "toggle") {
        var on = !!cur;
        html += '<div class="toggle-wrap" role="switch" tabindex="0" aria-checked="' + (on ? "true" : "false") + '" data-toggle="' + esc(c.id) + '">'
          + '<div><div class="ctrl-label">' + esc(c.label) + '</div>' + (c.help ? '<div class="ctrl-help">' + esc(c.help) + "</div>" : "") + "</div>"
          + '<div class="toggle-pill"><span data-tlabel="' + esc(c.id) + '">' + esc(on ? (c.onLabel || "On") : (c.offLabel || "Off")) + '</span>'
          + '<span class="switch-track ' + (on ? "on" : "") + '" data-ttrack="' + esc(c.id) + '"><span class="switch-knob"></span></span></div></div>';
      } else if (c.kind === "select" && c.options) {
        html += '<div class="ctrl-head"><span class="ctrl-label">' + esc(c.label) + "</span></div>";
        html += '<div class="seg-group">';
        c.options.forEach(function(opt) {
          var act = Math.abs(cur - opt.value) < 1e-9 ? " active" : "";
          html += '<button type="button" class="seg-btn' + act + '" data-sel="' + esc(c.id) + '" data-val="' + opt.value + '">' + esc(opt.label) + "</button>";
        });
        html += "</div>";
        if (c.help) html += '<div class="ctrl-help">' + esc(c.help) + "</div>";
      } else {
        html += '<div class="ctrl-head"><label class="ctrl-label" for="sl-' + esc(c.id) + '">' + esc(c.label) + "</label>"
          + '<span class="ctrl-readout" id="rd-' + esc(c.id) + '">' + esc(fmtVal(cur, c.format, c.unit)) + "</span></div>"
          + '<input id="sl-' + esc(c.id) + '" type="range" min="' + c.min + '" max="' + c.max + '" step="' + c.step + '" value="' + cur + '" data-slider="' + esc(c.id) + '" />';
        if (c.help) html += '<div class="ctrl-help">' + esc(c.help) + "</div>";
      }
      html += "</div>";
    });
    mount.innerHTML = html;

    mount.querySelectorAll("[data-slider]").forEach(function(el) {
      el.addEventListener("input", function() {
        var cid = el.getAttribute("data-slider");
        var ctrl = SPEC.controls.find(function(x) { return x.id === cid; });
        state[cid] = Number(el.value);
        activePresetId = "__custom__";
        var rd = document.getElementById("rd-" + cid);
        if (rd && ctrl) rd.textContent = fmtVal(state[cid], ctrl.format, ctrl.unit);
        renderAll();
      });
    });
    mount.querySelectorAll("[data-toggle]").forEach(function(el) {
      function flip() {
        var cid = el.getAttribute("data-toggle");
        var ctrl = SPEC.controls.find(function(x) { return x.id === cid; });
        state[cid] = state[cid] ? 0 : 1;
        activePresetId = "__custom__";
        var on = !!state[cid];
        el.setAttribute("aria-checked", on ? "true" : "false");
        var tr = mount.querySelector('[data-ttrack="' + cid + '"]');
        if (tr) tr.className = "switch-track" + (on ? " on" : "");
        var lb = mount.querySelector('[data-tlabel="' + cid + '"]');
        if (lb && ctrl) lb.textContent = on ? (ctrl.onLabel || "On") : (ctrl.offLabel || "Off");
        renderAll();
      }
      el.addEventListener("click", flip);
      el.addEventListener("keydown", function(e) { if (e.key === " " || e.key === "Enter") { e.preventDefault(); flip(); } });
    });
    mount.querySelectorAll("[data-sel]").forEach(function(btn) {
      btn.addEventListener("click", function() {
        var cid = btn.getAttribute("data-sel");
        state[cid] = Number(btn.getAttribute("data-val"));
        activePresetId = "__custom__";
        mount.querySelectorAll('[data-sel="' + cid + '"]').forEach(function(b) {
          b.className = b === btn ? "seg-btn active" : "seg-btn";
        });
        renderAll();
      });
    });
  }

  // ---- SVG Visual Renderers ----
  function renderLineArea(vis, snap) {
    var W = 680, H = 260, pl = 56, pr = 94, pt = 18, pb = 34;
    var xs = snap.xs;
    if (!xs.length) return "<p class='vis-sub'>No series data.</p>";
    var ids = (vis.seriesIds && vis.seriesIds.length ? vis.seriesIds : Object.keys(snap.series).slice(0, 2))
      .filter(function(id) { return Array.isArray(snap.series[id]); });
    if (!ids.length) return "";

    var allY = [];
    ids.forEach(function(id) {
      snap.series[id].forEach(function(y) { allY.push(y); });
      if (showBaselineGhost && baselineSnap.series[id]) {
        baselineSnap.series[id].forEach(function(y) { allY.push(y); });
      }
    });
    if (typeof vis.referenceY === "number") allY.push(vis.referenceY);
    var yMin = Math.min.apply(null, allY), yMax = Math.max.apply(null, allY);
    if (Math.abs(yMax - yMin) < 1e-6) { yMin -= 1; yMax += 1; }
    var pad = (yMax - yMin) * 0.1; yMin -= pad; yMax += pad;
    var xMin = xs[0], xMax = xs[xs.length - 1];
    if (xMax === xMin) xMax = xMin + 1;
    function sx(x) { return pl + ((x - xMin) / (xMax - xMin)) * (W - pl - pr); }
    function sy(y) { return pt + (1 - (y - yMin) / (yMax - yMin)) * (H - pt - pb); }

    var svg = '<svg viewBox="0 0 ' + W + " " + H + '" role="img" aria-label="' + esc(vis.title) + '">';
    for (var g = 0; g <= 4; g++) {
      var gyv = yMin + (g / 4) * (yMax - yMin);
      var gy = sy(gyv);
      svg += '<line x1="' + pl + '" y1="' + gy.toFixed(1) + '" x2="' + (W - pr) + '" y2="' + gy.toFixed(1) + '" stroke="' + PAL.border + '" stroke-dasharray="2,3" />';
      svg += '<text x="' + (pl - 8) + '" y="' + (gy + 4).toFixed(1) + '" text-anchor="end" font-size="10.5" fill="' + PAL.muted + '">' + esc(fmtVal(gyv, vis.format, "")) + "</text>";
    }
    for (var xi = 0; xi <= 4; xi++) {
      var xv = xMin + (xi / 4) * (xMax - xMin);
      var xx = sx(xv);
      svg += '<text x="' + xx.toFixed(1) + '" y="' + (H - 10) + '" text-anchor="middle" font-size="10.5" fill="' + PAL.muted + '">' + esc(Math.abs(xv - Math.round(xv)) < 1e-3 ? String(Math.round(xv)) : xv.toFixed(1)) + "</text>";
    }
    if (typeof vis.referenceY === "number") {
      var ry = sy(vis.referenceY);
      svg += '<line x1="' + pl + '" y1="' + ry.toFixed(1) + '" x2="' + (W - pr) + '" y2="' + ry.toFixed(1) + '" stroke="' + PAL.neg + '" stroke-width="1.3" stroke-dasharray="5,4" />';
      if (vis.referenceLabel) {
        svg += '<text x="' + (pl + 6) + '" y="' + (ry - 5).toFixed(1) + '" font-size="10.5" font-weight="700" fill="' + PAL.neg + '">' + esc(vis.referenceLabel) + "</text>";
      }
    }

    ids.forEach(function(id, idx) {
      var arr = snap.series[id];
      var m = META[id] || {};
      var col = roleColor(m.colorRole, idx);
      if (showBaselineGhost && baselineSnap.series[id] && activePresetId !== ((SPEC.presets[0] && SPEC.presets[0].id) || "baseline")) {
        var bArr = baselineSnap.series[id];
        var bd = bArr.map(function(y, i) { return (i === 0 ? "M" : "L") + sx(xs[i]).toFixed(1) + "," + sy(y).toFixed(1); }).join(" ");
        svg += '<path d="' + bd + '" fill="none" stroke="' + col + '" stroke-opacity="0.34" stroke-width="1.6" stroke-dasharray="4,4" />';
      }
      var d = arr.map(function(y, i) { return (i === 0 ? "M" : "L") + sx(xs[i]).toFixed(1) + "," + sy(y).toFixed(1); }).join(" ");
      if (idx === 0) {
        var baseLineY = sy(Math.max(yMin, Math.min(yMax, 0)));
        var areaD = d + " L" + sx(xs[xs.length - 1]).toFixed(1) + "," + baseLineY.toFixed(1) + " L" + sx(xs[0]).toFixed(1) + "," + baseLineY.toFixed(1) + " Z";
        svg += '<path d="' + areaD + '" fill="' + col + '" fill-opacity="0.11" />';
      }
      svg += '<path d="' + d + '" fill="none" stroke="' + col + '" stroke-width="2.6" stroke-linecap="round" stroke-linejoin="round" />';
      var lastY = arr[arr.length - 1];
      var lx = sx(xs[xs.length - 1]), ly = sy(lastY);
      svg += '<circle cx="' + lx.toFixed(1) + '" cy="' + ly.toFixed(1) + '" r="4" fill="' + col + '" />';
      svg += '<text x="' + (lx + 8).toFixed(1) + '" y="' + (ly + 4).toFixed(1) + '" font-size="11" font-weight="700" fill="' + col + '">' + esc(fmtVal(lastY, m.format || vis.format, m.unit || vis.unit)) + "</text>";
    });
    svg += "</svg>";

    var legend = '<div class="vis-legend">' + ids.map(function(id, idx) {
      var m = META[id] || {};
      return '<span class="leg-item"><span class="leg-dot" style="background:' + roleColor(m.colorRole, idx) + '"></span>' + esc(m.label || id) + "</span>";
    }).join("") + "</div>";
    return svg + legend;
  }

  function renderPhysicsCanvas(vis, snap) {
    var W = 680, H = 250, pl = 52, pr = 30, pt = 18, pb = 36;
    var ids = vis.seriesIds || [];
    var xArr = ids[0] && snap.series[ids[0]] ? snap.series[ids[0]] : snap.xs;
    var yArr = ids[1] && snap.series[ids[1]] ? snap.series[ids[1]] : (ids[0] && snap.series[ids[0]] ? snap.series[ids[0]] : []);
    if (!xArr.length || !yArr.length) return renderLineArea(vis, snap);
    var bxArr = ids[0] && baselineSnap.series[ids[0]] ? baselineSnap.series[ids[0]] : baselineSnap.xs;
    var byArr = ids[1] && baselineSnap.series[ids[1]] ? baselineSnap.series[ids[1]] : [];

    var xMax = Math.max(10, Math.max.apply(null, xArr), bxArr.length ? Math.max.apply(null, bxArr) : 0);
    var yMax = Math.max(5, Math.max.apply(null, yArr), byArr.length ? Math.max.apply(null, byArr) : 0) * 1.12;
    function sx(x) { return pl + (x / xMax) * (W - pl - pr); }
    function sy(y) { return pt + (1 - Math.max(0, y) / yMax) * (H - pt - pb); }

    var svg = '<svg viewBox="0 0 ' + W + " " + H + '" role="img" aria-label="' + esc(vis.title) + '">';
    svg += '<line x1="' + pl + '" y1="' + sy(0).toFixed(1) + '" x2="' + (W - pr) + '" y2="' + sy(0).toFixed(1) + '" stroke="' + PAL.muted + '" stroke-width="1.4" />';
    svg += '<line x1="' + pl + '" y1="' + pt + '" x2="' + pl + '" y2="' + sy(0).toFixed(1) + '" stroke="' + PAL.border + '" />';
    if (showBaselineGhost && byArr.length) {
      var bd = byArr.map(function(y, i) { return (i === 0 ? "M" : "L") + sx(bxArr[i] || 0).toFixed(1) + "," + sy(y).toFixed(1); }).join(" ");
      svg += '<path d="' + bd + '" fill="none" stroke="' + PAL.muted + '" stroke-opacity="0.45" stroke-width="1.7" stroke-dasharray="5,4" />';
    }
    var d = yArr.map(function(y, i) { return (i === 0 ? "M" : "L") + sx(xArr[i] || 0).toFixed(1) + "," + sy(y).toFixed(1); }).join(" ");
    svg += '<path d="' + d + '" fill="none" stroke="' + PAL.accent + '" stroke-width="3" stroke-linecap="round" />';
    var apexIdx = 0;
    for (var i = 1; i < yArr.length; i++) if (yArr[i] > yArr[apexIdx]) apexIdx = i;
    var ax = sx(xArr[apexIdx] || 0), ay = sy(yArr[apexIdx] || 0);
    svg += '<circle cx="' + ax.toFixed(1) + '" cy="' + ay.toFixed(1) + '" r="4.5" fill="' + PAL.secondary + '" />';
    svg += '<text x="' + ax.toFixed(1) + '" y="' + Math.max(14, ay - 9).toFixed(1) + '" text-anchor="middle" font-size="11" font-weight="700" fill="' + PAL.secondary + '">Apex ' + esc(fmtVal(yArr[apexIdx], vis.format, vis.unit)) + "</text>";
    var lx = sx(xArr[xArr.length - 1] || 0), ly = sy(0);
    svg += '<circle cx="' + lx.toFixed(1) + '" cy="' + ly.toFixed(1) + '" r="5" fill="' + PAL.accent + '" />';
    svg += '<text x="' + (W / 2) + '" y="' + (H - 8) + '" text-anchor="middle" font-size="11" fill="' + PAL.muted + '">' + esc(vis.xLabel || "x") + " (max " + esc(fmtVal(xArr[xArr.length - 1] || 0, vis.format, vis.unit)) + ")</text>";
    svg += "</svg>";
    return svg;
  }

  function renderBarOrWaterfall(vis, snap, isWaterfall) {
    var items = (vis.items || []).map(function(it) {
      return { label: it.label, val: evalExpr(it.expr, snap.sc), kind: it.kind || "delta", colorRole: it.colorRole };
    });
    if (!items.length) return "";
    var W = 680, H = 240, pl = 58, pr = 22, pt = 22, pb = 42;
    var running = 0, bars = [], allY = [0];
    items.forEach(function(it, idx) {
      if (isWaterfall) {
        var y0, y1;
        if (it.kind === "start" || idx === 0) { y0 = 0; y1 = it.val; running = it.val; }
        else if (it.kind === "total") { y0 = 0; y1 = it.val; }
        else { y0 = running; y1 = running + it.val; running = y1; }
        allY.push(y0, y1);
        bars.push({ label: it.label, val: it.val, y0: y0, y1: y1, kind: it.kind, colorRole: it.colorRole });
      } else {
        allY.push(it.val);
        bars.push({ label: it.label, val: it.val, y0: 0, y1: it.val, kind: "bar", colorRole: it.colorRole });
      }
    });
    var yMin = Math.min.apply(null, allY), yMax = Math.max.apply(null, allY);
    if (Math.abs(yMax - yMin) < 1e-6) { yMax = yMin + 10; }
    var pad = (yMax - yMin) * 0.12;
    if (yMin < 0) yMin -= pad;
    yMax += pad;
    function sy(y) { return pt + (1 - (y - yMin) / (yMax - yMin)) * (H - pt - pb); }
    var bw = (W - pl - pr) / bars.length;
    var svg = '<svg viewBox="0 0 ' + W + " " + H + '" role="img" aria-label="' + esc(vis.title) + '">';
    var zY = sy(0);
    svg += '<line x1="' + pl + '" y1="' + zY.toFixed(1) + '" x2="' + (W - pr) + '" y2="' + zY.toFixed(1) + '" stroke="' + PAL.muted + '" stroke-opacity="0.5" />';
    bars.forEach(function(b, idx) {
      var x = pl + idx * bw + bw * 0.16;
      var w = Math.max(18, bw * 0.68);
      var top = Math.min(sy(b.y0), sy(b.y1));
      var bot = Math.max(sy(b.y0), sy(b.y1));
      var h = Math.max(3, bot - top);
      var fill = isWaterfall
        ? (b.kind === "total" ? PAL.accent : (b.kind === "start" ? PAL.secondary : (b.val >= 0 ? PAL.pos : PAL.neg)))
        : roleColor(b.colorRole, idx);
      svg += '<rect x="' + x.toFixed(1) + '" y="' + top.toFixed(1) + '" width="' + w.toFixed(1) + '" height="' + h.toFixed(1) + '" rx="6" fill="' + fill + '" />';
      svg += '<text x="' + (x + w / 2).toFixed(1) + '" y="' + (top - 6).toFixed(1) + '" text-anchor="middle" font-size="11" font-weight="700" fill="' + PAL.ink + '">' + esc(fmtVal(b.val, vis.format, vis.unit)) + "</text>";
      svg += '<text x="' + (x + w / 2).toFixed(1) + '" y="' + (H - 14) + '" text-anchor="middle" font-size="11" fill="' + PAL.muted + '">' + esc(b.label.slice(0, 18)) + "</text>";
    });
    svg += "</svg>";
    return svg;
  }

  function renderDonut(vis, snap) {
    var items = (vis.items || []).map(function(it, idx) {
      return { label: it.label, val: Math.max(0, evalExpr(it.expr, snap.sc)), col: roleColor(it.colorRole, idx) };
    });
    var total = items.reduce(function(s, it) { return s + it.val; }, 0);
    if (total <= 0) return "<p class='vis-sub'>Total is zero under current settings.</p>";
    var W = 560, H = 200, cx = 110, cy = 100, r = 68, sw = 26;
    var circ = 2 * Math.PI * r, off = 0;
    var svg = '<svg viewBox="0 0 ' + W + " " + H + '" role="img" aria-label="' + esc(vis.title) + '">';
    items.forEach(function(it) {
      var frac = it.val / total;
      var dash = frac * circ;
      svg += '<circle cx="' + cx + '" cy="' + cy + '" r="' + r + '" fill="none" stroke="' + it.col + '" stroke-width="' + sw + '" stroke-dasharray="' + dash.toFixed(1) + " " + (circ - dash).toFixed(1) + '" stroke-dashoffset="' + (-off).toFixed(1) + '" transform="rotate(-90 ' + cx + " " + cy + ')" />';
      off += dash;
    });
    svg += '<text x="' + cx + '" y="' + (cy + 5) + '" text-anchor="middle" font-size="14" font-weight="800" fill="' + PAL.ink + '">' + esc(fmtVal(total, vis.format, vis.unit)) + "</text>";
    items.forEach(function(it, i) {
      var ly = 36 + i * 32;
      var pct = ((it.val / total) * 100).toFixed(1) + "%";
      svg += '<rect x="225" y="' + (ly - 10) + '" width="12" height="12" rx="3" fill="' + it.col + '" />';
      svg += '<text x="245" y="' + ly + '" font-size="13" font-weight="700" fill="' + PAL.ink + '">' + esc(it.label) + "</text>";
      svg += '<text x="545" y="' + ly + '" text-anchor="end" font-size="12.5" font-weight="700" fill="' + PAL.muted + '">' + esc(fmtVal(it.val, vis.format, vis.unit)) + " (" + pct + ")</text>";
    });
    svg += "</svg>";
    return svg;
  }

  function renderSystemDiagram(vis, snap) {
    var nodes = vis.nodes || [], flows = vis.flows || [];
    if (!nodes.length) return "";
    var W = 680, H = 250;
    var byId = Object.create(null);
    nodes.forEach(function(n) {
      var val = evalExpr(n.valueExpr, snap.sc);
      var maxV = n.maxExpr ? Math.max(1e-6, evalExpr(n.maxExpr, snap.sc)) : Math.max(1, Math.abs(val) * 1.5);
      byId[n.id] = { n: n, x: (n.x / 100) * W, y: (n.y / 100) * H, val: val, ratio: Math.max(0.05, Math.min(1, Math.abs(val) / maxV)) };
    });
    var svg = '<svg viewBox="0 0 ' + W + " " + H + '" role="img" aria-label="' + esc(vis.title) + '">';
    svg += '<defs><marker id="arr-' + esc(vis.id) + '" viewBox="0 0 10 10" refX="8" refY="5" markerWidth="6" markerHeight="6" orient="auto-start-reverse"><path d="M0,1 L9,5 L0,9 z" fill="' + PAL.accent + '"/></marker></defs>';
    flows.forEach(function(f) {
      var a = byId[f.from], b = byId[f.to];
      if (!a || !b) return;
      var fv = evalExpr(f.valueExpr, snap.sc);
      var dx = b.x - a.x, dy = b.y - a.y, dist = Math.max(1, Math.hypot(dx, dy));
      var padA = 56, padB = 62;
      var x1 = a.x + (dx / dist) * padA, y1 = a.y + (dy / dist) * padA;
      var x2 = b.x - (dx / dist) * padB, y2 = b.y - (dy / dist) * padB;
      var strokeW = Math.max(1.8, Math.min(7.5, 2 + Math.log10(1 + Math.abs(fv)) * 1.7));
      var col = f.polarity === "-" ? PAL.neg : PAL.accent;
      svg += '<line x1="' + x1.toFixed(1) + '" y1="' + y1.toFixed(1) + '" x2="' + x2.toFixed(1) + '" y2="' + y2.toFixed(1) + '" stroke="' + col + '" stroke-width="' + strokeW.toFixed(1) + '" stroke-opacity="0.72" marker-end="url(#arr-' + esc(vis.id) + ')" />';
      var mx = (x1 + x2) / 2, my = (y1 + y2) / 2 - 8;
      svg += '<text x="' + mx.toFixed(1) + '" y="' + my.toFixed(1) + '" text-anchor="middle" font-size="10.5" font-weight="700" fill="' + col + '">' + esc((f.label ? f.label + ": " : "") + fmtVal(fv, f.format, f.unit)) + "</text>";
    });
    nodes.forEach(function(n) {
      var nd = byId[n.id];
      var col = n.role === "output" ? PAL.accent : (n.role === "accent" ? PAL.tertiary : (n.role === "input" ? PAL.secondary : PAL.ink));
      var bw = 114, bh = 56;
      svg += '<rect x="' + (nd.x - bw / 2).toFixed(1) + '" y="' + (nd.y - bh / 2).toFixed(1) + '" width="' + bw + '" height="' + bh + '" rx="12" fill="' + PAL.canvas + '" stroke="' + col + '" stroke-width="2" />';
      svg += '<rect x="' + (nd.x - bw / 2 + 6).toFixed(1) + '" y="' + (nd.y + bh / 2 - 8).toFixed(1) + '" width="' + ((bw - 12) * nd.ratio).toFixed(1) + '" height="4" rx="2" fill="' + col + '" />';
      svg += '<text x="' + nd.x.toFixed(1) + '" y="' + (nd.y - 7).toFixed(1) + '" text-anchor="middle" font-size="10.5" font-weight="700" fill="' + PAL.muted + '">' + esc(n.label.slice(0, 18)) + "</text>";
      svg += '<text x="' + nd.x.toFixed(1) + '" y="' + (nd.y + 12).toFixed(1) + '" text-anchor="middle" font-size="13.5" font-weight="800" fill="' + PAL.ink + '">' + esc(fmtVal(nd.val, n.format, n.unit)) + "</text>";
    });
    svg += "</svg>";
    return svg;
  }

  function renderSensitivityTornado(vis, snap) {
    var targetExpr = vis.targetExpr || (SPEC.kpis[0] && SPEC.kpis[0].expr);
    if (!targetExpr) return "";
    var curVal = evalExpr(targetExpr, snap.sc);
    var rows = [];
    SPEC.controls.forEach(function(c) {
      var lo, hi;
      if (c.kind === "toggle") { lo = 0; hi = 1; }
      else if (c.kind === "select" && c.options && c.options.length >= 2) {
        var vs = c.options.map(function(o) { return o.value; });
        lo = Math.min.apply(null, vs); hi = Math.max.apply(null, vs);
      } else { lo = c.min; hi = c.max; }
      var sLo = Object.assign(Object.create(null), state); sLo[c.id] = lo;
      var sHi = Object.assign(Object.create(null), state); sHi[c.id] = hi;
      var vLo = evalExpr(targetExpr, simulate(sLo).sc);
      var vHi = evalExpr(targetExpr, simulate(sHi).sc);
      var minV = Math.min(vLo, vHi, curVal), maxV = Math.max(vLo, vHi, curVal);
      rows.push({ label: c.label, minV: minV, maxV: maxV, span: maxV - minV });
    });
    rows.sort(function(a, b) { return b.span - a.span; });
    rows = rows.filter(function(r) { return r.span > 1e-9; }).slice(0, 6);
    if (!rows.length) return "<p class='vis-sub'>All controls have zero sensitivity on this metric.</p>";

    var gMin = Math.min.apply(null, rows.map(function(r) { return r.minV; }));
    var gMax = Math.max.apply(null, rows.map(function(r) { return r.maxV; }));
    if (Math.abs(gMax - gMin) < 1e-9) { gMin -= 1; gMax += 1; }
    var W = 680, rowH = 34, pt = 22, pb = 22, pl = 162, pr = 76;
    var H = pt + rows.length * rowH + pb;
    function sx(v) { return pl + ((v - gMin) / (gMax - gMin)) * (W - pl - pr); }
    var cx = sx(curVal);
    var svg = '<svg viewBox="0 0 ' + W + " " + H + '" role="img" aria-label="' + esc(vis.title) + '">';
    svg += '<line x1="' + cx.toFixed(1) + '" y1="' + (pt - 6) + '" x2="' + cx.toFixed(1) + '" y2="' + (H - pb + 4) + '" stroke="' + PAL.ink + '" stroke-opacity="0.45" stroke-dasharray="3,3" />';
    svg += '<text x="' + cx.toFixed(1) + '" y="12" text-anchor="middle" font-size="10.5" font-weight="700" fill="' + PAL.muted + '">Now: ' + esc(fmtVal(curVal, vis.format, vis.unit)) + "</text>";
    rows.forEach(function(r, idx) {
      var y = pt + idx * rowH + 6;
      var xLo = sx(r.minV), xHi = sx(r.maxV);
      svg += '<text x="' + (pl - 10) + '" y="' + (y + 14) + '" text-anchor="end" font-size="12" font-weight="600" fill="' + PAL.ink + '">' + esc(r.label.slice(0, 22)) + "</text>";
      if (cx > xLo) svg += '<rect x="' + xLo.toFixed(1) + '" y="' + y + '" width="' + Math.max(2, cx - xLo).toFixed(1) + '" height="18" rx="4" fill="' + PAL.secondary + '" fill-opacity="0.82" />';
      if (xHi > cx) svg += '<rect x="' + cx.toFixed(1) + '" y="' + y + '" width="' + Math.max(2, xHi - cx).toFixed(1) + '" height="18" rx="4" fill="' + PAL.accent + '" />';
      svg += '<text x="' + (xHi + 6).toFixed(1) + '" y="' + (y + 13) + '" font-size="10.5" font-weight="700" fill="' + PAL.muted + '">±' + esc(fmtVal(r.span / 2, vis.format, vis.unit)) + "</text>";
    });
    svg += "</svg>";
    return svg;
  }

  function renderScatterFunction(vis, snap) {
    var curves = vis.curves || [];
    if (!curves.length) return renderLineArea(vis, snap);
    var W = 680, H = 240, pl = 52, pr = 26, pt = 18, pb = 32;
    var x0 = typeof vis.xMin === "number" ? vis.xMin : -5;
    var x1 = typeof vis.xMax === "number" ? vis.xMax : 5;
    if (x1 <= x0) x1 = x0 + 10;
    var ptsByCurve = curves.map(function(c) {
      var pts = [];
      for (var i = 0; i <= 72; i++) {
        var t = x0 + (i / 72) * (x1 - x0);
        var csc = Object.assign(Object.create(null), snap.sc, { x: t, t: t });
        var px = c.xExpr ? evalExpr(c.xExpr, csc) : t;
        var py = evalExpr(c.expr, csc);
        pts.push([px, py]);
      }
      return pts;
    });
    var allX = [], allY = [];
    ptsByCurve.forEach(function(pts) { pts.forEach(function(p) { allX.push(p[0]); allY.push(p[1]); }); });
    var minX = Math.min.apply(null, allX), maxX = Math.max.apply(null, allX);
    var minY = typeof vis.yMin === "number" ? vis.yMin : Math.min.apply(null, allY);
    var maxY = typeof vis.yMax === "number" ? vis.yMax : Math.max.apply(null, allY);
    if (Math.abs(maxX - minX) < 1e-6) maxX = minX + 1;
    if (Math.abs(maxY - minY) < 1e-6) { minY -= 1; maxY += 1; }
    function sx(x) { return pl + ((x - minX) / (maxX - minX)) * (W - pl - pr); }
    function sy(y) { return pt + (1 - (y - minY) / (maxY - minY)) * (H - pt - pb); }
    var svg = '<svg viewBox="0 0 ' + W + " " + H + '" role="img" aria-label="' + esc(vis.title) + '">';
    if (minY <= 0 && maxY >= 0) svg += '<line x1="' + pl + '" y1="' + sy(0).toFixed(1) + '" x2="' + (W - pr) + '" y2="' + sy(0).toFixed(1) + '" stroke="' + PAL.border + '" stroke-width="1.3" />';
    if (minX <= 0 && maxX >= 0) svg += '<line x1="' + sx(0).toFixed(1) + '" y1="' + pt + '" x2="' + sx(0).toFixed(1) + '" y2="' + (H - pb) + '" stroke="' + PAL.border + '" stroke-width="1.3" />';
    ptsByCurve.forEach(function(pts, idx) {
      var col = roleColor(curves[idx].colorRole, idx);
      var d = pts.map(function(p, i) { return (i === 0 ? "M" : "L") + sx(p[0]).toFixed(1) + "," + sy(p[1]).toFixed(1); }).join(" ");
      svg += '<path d="' + d + '" fill="none" stroke="' + col + '" stroke-width="2.5" />';
    });
    svg += "</svg>";
    return svg;
  }

  function renderAll() {
    var snap = simulate(state);
    renderPresetBar();

    var curPreset = (SPEC.presets || []).find(function(p) { return p.id === activePresetId; });
    document.getElementById("scenario-badge").textContent = curPreset ? curPreset.name : "Custom Scenario";

    // KPIs
    var kHtml = "";
    (SPEC.kpis || []).forEach(function(k) {
      var v = snap.kpis[k.id];
      var bv = baselineSnap.kpis[k.id];
      var diff = v - bv;
      var deltaStr = "Baseline";
      var dCls = "kpi-delta";
      if (Math.abs(diff) > 1e-6) {
        var arrow = diff > 0 ? "▲ " : "▼ ";
        deltaStr = arrow + fmtVal(Math.abs(diff), k.format, k.unit) + " vs. base";
        if (k.goodDirection === "up") dCls += diff > 0 ? " good" : " bad";
        else if (k.goodDirection === "down") dCls += diff < 0 ? " good" : " bad";
      }
      kHtml += '<div class="kpi-card"><div class="kpi-label">' + esc(k.label) + '</div>'
        + '<div class="kpi-val">' + esc(fmtVal(v, k.format, k.unit)) + '</div>'
        + '<div class="' + dCls + '">' + esc(deltaStr) + "</div></div>";
    });
    document.getElementById("kpi-grid").innerHTML = kHtml;

    // Visuals
    var vHtml = "";
    (SPEC.visuals || []).forEach(function(vis) {
      var body = "";
      if (vis.kind === "line_area") body = renderLineArea(vis, snap);
      else if (vis.kind === "physics_canvas") body = renderPhysicsCanvas(vis, snap);
      else if (vis.kind === "waterfall") body = renderBarOrWaterfall(vis, snap, true);
      else if (vis.kind === "bar") body = renderBarOrWaterfall(vis, snap, false);
      else if (vis.kind === "donut") body = renderDonut(vis, snap);
      else if (vis.kind === "system_diagram") body = renderSystemDiagram(vis, snap);
      else if (vis.kind === "sensitivity_tornado") body = renderSensitivityTornado(vis, snap);
      else if (vis.kind === "scatter_function") body = renderScatterFunction(vis, snap);
      vHtml += '<section class="vis-card"><div class="vis-head"><h2 class="vis-title">' + esc(vis.title) + "</h2>"
        + (vis.subtitle ? '<p class="vis-sub">' + esc(vis.subtitle) + "</p>" : "")
        + '</div><div class="vis-svg-wrap">' + body + "</div></section>";
    });
    document.getElementById("visuals-mount").innerHTML = vHtml;

    // Narrative sections with live interpolated {{varId}} tokens
    var sHtml = "";
    (SPEC.sections || []).forEach(function(sec) {
      var renderedBody = esc(sec.body).replace(/\\{\\{\\s*([a-zA-Z_][a-zA-Z0-9_]*)\\s*\\}\\}/g, function(_, vid) {
        var val = snap.sc[vid];
        if (typeof val !== "number") return vid;
        var m = META[vid] || {};
        return '<span class="live-pill">' + esc(fmtVal(val, m.format, m.unit)) + "</span>";
      });
      sHtml += '<article class="narrative-card"><h3>' + esc(sec.heading) + "</h3><p>" + renderedBody + "</p>";
      if (sec.formulaNote) sHtml += '<div class="formula-box">' + esc(sec.formulaNote) + "</div>";
      if (sec.presetId) {
        sHtml += '<button type="button" class="try-link" data-try-preset="' + esc(sec.presetId) + '">' + esc(sec.presetButtonLabel || "Apply Scenario →") + "</button>";
      }
      sHtml += "</article>";
    });
    var sMount = document.getElementById("sections-mount");
    sMount.innerHTML = sHtml;
    sMount.querySelectorAll("[data-try-preset]").forEach(function(b) {
      b.addEventListener("click", function() { applyPreset(b.getAttribute("data-try-preset")); });
    });
  }

  // Equations disclosure
  (function mountEquations() {
    var items = [];
    (SPEC.derived || []).forEach(function(d) { items.push(d.id + " = " + d.expr); });
    if (SPEC.seriesModel) {
      (SPEC.seriesModel.states || []).forEach(function(st) {
        items.push(st.id + "(0) = " + st.initialExpr + " ; " + st.id + "(t+dt) = " + st.nextExpr);
      });
      (SPEC.seriesModel.outputs || []).forEach(function(o) { items.push(o.id + " = " + o.expr); });
      (SPEC.seriesModel.stepOutputs || []).forEach(function(o) { items.push(o.id + " = " + o.expr); });
    }
    document.getElementById("equations-mount").innerHTML = items.map(function(l) { return "<li>" + esc(l) + "</li>"; }).join("");
  })();

  mountControls();
  renderAll();
})();
</script>
</body>
</html>`;
}

// ---- 8. Deterministic SVG Thumbnail ----------------------------------------

export function renderExplainerThumbnailSvg(
  spec: InteractiveExplainerSpec,
  theme: VisualThemeDefinition,
): string {
  const bg = theme.isDark ? theme.canvasBgHex : theme.darkBgHex;
  const accent = theme.accentHex;
  const secondary = theme.secondaryHex;
  const badge = explainerDomainLabel(spec.domain).toUpperCase();
  const title = (spec.title || "Interactive Explainer").slice(0, 38);
  const sub = `${spec.controls.length} levers · ${spec.visuals.length} live visuals`;

  return `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 640 380" width="640" height="380">
  <defs>
    <linearGradient id="bg" x1="0" y1="0" x2="1" y2="1">
      <stop offset="0%" stop-color="${escapeHtml(bg)}"/>
      <stop offset="100%" stop-color="${escapeHtml(accent)}" stop-opacity="0.88"/>
    </linearGradient>
  </defs>
  <rect width="640" height="380" rx="22" fill="url(#bg)"/>
  <rect x="28" y="28" width="196" height="28" rx="14" fill="rgba(255,255,255,0.16)"/>
  <text x="42" y="47" font-family="system-ui, -apple-system, sans-serif" font-size="11" font-weight="700" fill="#FFFFFF" letter-spacing="1.2">${escapeHtml(badge)}</text>
  <!-- Mini interactive curve card -->
  <rect x="28" y="72" width="350" height="190" rx="16" fill="rgba(15,23,42,0.42)" stroke="rgba(255,255,255,0.18)"/>
  <path d="M52 228 C110 218, 165 148, 226 142 C280 138, 315 104, 356 96" fill="none" stroke="rgba(255,255,255,0.34)" stroke-width="2" stroke-dasharray="5 5"/>
  <path d="M52 232 C108 214, 152 178, 212 152 C270 126, 312 114, 356 84" fill="none" stroke="#FFFFFF" stroke-width="3.5" stroke-linecap="round"/>
  <circle cx="356" cy="84" r="6" fill="${escapeHtml(secondary)}" stroke="#FFFFFF" stroke-width="2"/>
  <!-- Mini sliders panel -->
  <rect x="394" y="72" width="218" height="190" rx="16" fill="rgba(15,23,42,0.42)" stroke="rgba(255,255,255,0.18)"/>
  <line x1="416" y1="118" x2="590" y2="118" stroke="rgba(255,255,255,0.28)" stroke-width="6" stroke-linecap="round"/>
  <line x1="416" y1="118" x2="532" y2="118" stroke="#FFFFFF" stroke-width="6" stroke-linecap="round"/>
  <circle cx="532" cy="118" r="10" fill="${escapeHtml(secondary)}" stroke="#FFFFFF" stroke-width="2.5"/>
  <line x1="416" y1="168" x2="590" y2="168" stroke="rgba(255,255,255,0.28)" stroke-width="6" stroke-linecap="round"/>
  <line x1="416" y1="168" x2="486" y2="168" stroke="#FFFFFF" stroke-width="6" stroke-linecap="round"/>
  <circle cx="486" cy="168" r="10" fill="#FFFFFF"/>
  <rect x="416" y="206" width="54" height="26" rx="13" fill="${escapeHtml(secondary)}"/>
  <circle cx="456" cy="219" r="9" fill="#FFFFFF"/>
  <text x="482" y="224" font-family="system-ui, -apple-system, sans-serif" font-size="12" font-weight="700" fill="rgba(255,255,255,0.88)">Live Switch</text>
  <text x="28" y="314" font-family="system-ui, -apple-system, sans-serif" font-size="22" font-weight="800" fill="#FFFFFF">${escapeHtml(title)}</text>
  <text x="28" y="344" font-family="system-ui, -apple-system, sans-serif" font-size="13.5" font-weight="600" fill="rgba(255,255,255,0.78)">${escapeHtml(sub)}</text>
</svg>`;
}

// ---- 9. Cloud Job Orchestration & Persistence ------------------------------

export function isExplainerJobInFlight(userId: string, reportId: string): boolean {
  return activeExplainerJobs.has(`${userId}::${reportId}`);
}

export async function renderStoredExplainerHtml(opts: {
  store: DataStore;
  userId: string;
  report: WhitePaperReport;
  variantId?: string;
  cspNonce?: string;
}): Promise<{ html: string; variant: InteractiveExplainerVariant; spec: InteractiveExplainerSpec } | null> {
  const variant = getExplainerVariant(opts.report, opts.variantId);
  if (!variant) return null;
  const specBlob = await opts.store.getWhitePaperAssetBlob(opts.userId, opts.report.id, variant.specAssetId);
  if (!specBlob?.data?.length) return null;
  const spec = JSON.parse(specBlob.data.toString("utf8")) as InteractiveExplainerSpec;
  const theme = resolveVisualTheme(variant.visualThemeId, variant.style);
  const html = renderInteractiveExplainerHtml({ spec, theme, cspNonce: opts.cspNonce });
  return { html, variant, spec };
}

export async function generateInteractiveExplainerForReport(opts: {
  store: DataStore;
  userId: string;
  reportId: string;
  domain?: ExplainerDomainKind;
  visualThemeId?: string;
  style?: ReportStyle;
  instructions?: string;
  sourceVariantId?: string;
  force?: boolean;
  authorSpecOverride?: (ctx: {
    report: WhitePaperReport;
    domain: Exclude<ExplainerDomainKind, "auto">;
    instructions?: string;
    priorSpec?: InteractiveExplainerSpec;
  }) => Promise<InteractiveExplainerSpec>;
}): Promise<InteractiveExplainerVariant> {
  const { store, userId, reportId } = opts;
  const jobKey = `${userId}::${reportId}`;
  const existingJob = activeExplainerJobs.get(jobKey);
  if (existingJob && !opts.force) {
    await existingJob.promise;
    const latest = await store.getWhitePaperReport(userId, reportId);
    const active = latest ? getExplainerVariant(latest) : undefined;
    if (active) return active;
  }

  const runId = crypto.randomBytes(6).toString("hex");
  let resultVariant: InteractiveExplainerVariant | null = null;

  const jobPromise = (async () => {
    const report = await store.getWhitePaperReport(userId, reportId);
    if (!report) throw new Error("Research report not found");

    const reg = registerStudioJob({
      kind: "interactive_explainer",
      userId,
      reportId,
      actionItemId: report.actionItemId,
      label: `Interactive Explainer: ${report.title}`,
    });

    const updateProgress = async (
      status: WhitePaperExplainerStatus,
      progress: number,
      stage: string,
      extra?: Partial<WhitePaperReport>,
    ) => {
      reg.touch();
      const now = new Date().toISOString();
      const next = (await store.updateWhitePaperReport(userId, reportId, cur => ({
        ...cur,
        ...extra,
        explainerStatus: status,
        explainerProgress: progress,
        explainerStage: stage,
        explainerError: status === "failed" ? extra?.explainerError : undefined,
        updatedAt: now,
      }))) || await store.upsertWhitePaperReport({
        ...report,
        ...extra,
        explainerStatus: status,
        explainerProgress: progress,
        explainerStage: stage,
        explainerError: status === "failed" ? extra?.explainerError : undefined,
        updatedAt: now,
      });
      emitUserSyncEvent(userId, { type: "report_update", report: next });

      if (next.actionItemId) {
        const patch: Partial<ActionItemRecord> = {
          explainerStatus: status,
          explainerProgress: progress,
          ...(extra?.explainerVariants ? { explainerCount: extra.explainerVariants.length } : {}),
          ...(extra?.explainerControlCount !== undefined ? { explainerControlCount: extra.explainerControlCount } : {}),
          ...(extra?.explainerVisualCount !== undefined ? { explainerVisualCount: extra.explainerVisualCount } : {}),
        };
        const updatedItem = await store.updateActionItem(userId, next.actionItemId, patch).catch(() => null);
        if (updatedItem) emitUserSyncEvent(userId, { type: "action_upsert", item: updatedItem });
      }
      return next;
    };

    try {
      await STUDIO_RENDER_SEMAPHORE.withPermit(async () => {
        const requestedDomain = normalizeExplainerDomain(opts.domain);
        const inferredDomain: Exclude<ExplainerDomainKind, "auto"> =
          requestedDomain === "auto"
            ? inferExplainerDomainFromText([report.title, report.abstract, opts.instructions || ""].join(" "))
            : requestedDomain;
        const chosenStyle = normalizeReportStyle(opts.style || report.style);
        const themeId = normalizeVisualThemeId(opts.visualThemeId) || resolveVisualTheme(undefined, chosenStyle).id;
        const theme = resolveVisualTheme(themeId, chosenStyle);

        let priorSpec: InteractiveExplainerSpec | undefined;
        if (opts.sourceVariantId) {
          const priorVariant = getExplainerVariant(report, opts.sourceVariantId);
          if (priorVariant) {
            const blob = await store.getWhitePaperAssetBlob(userId, reportId, priorVariant.specAssetId);
            if (blob?.data?.length) {
              try {
                priorSpec = JSON.parse(blob.data.toString("utf8"));
              } catch {}
            }
          }
        }

        await updateProgress("planning", 22, "Designing interactive levers, formulas & live charts...", {
          explainerDomain: inferredDomain,
          explainerThemeId: theme.id,
        });

        const spec = opts.authorSpecOverride
          ? await opts.authorSpecOverride({ report, domain: inferredDomain, instructions: opts.instructions, priorSpec })
          : await authorInteractiveExplainerSpec({ report, domain: inferredDomain, instructions: opts.instructions, priorSpec });

        await updateProgress("verifying", 62, "Verifying model equations across scenario bounds...");
        const validation = validateAndSimulateExplainerSpec(spec);
        const finalSpec = validation.valid
          ? spec
          : buildFallbackExplainerSpec({ title: report.title, domain: inferredDomain, abstract: report.abstract });

        await updateProgress("rendering", 84, "Compiling theme-matched interactive HTML5 workbench...");
        const variantId = `exp_${crypto.randomBytes(6).toString("hex")}`;
        const specAssetId = `exp-${variantId}-spec`;
        const htmlAssetId = `exp-${variantId}-html`;
        const thumbAssetId = `exp-${variantId}-thumb`;

        const html = renderInteractiveExplainerHtml({ spec: finalSpec, theme });
        const thumbSvg = renderExplainerThumbnailSvg(finalSpec, theme);

        await Promise.all([
          store.saveWhitePaperAssetBlob(userId, reportId, {
            assetId: specAssetId,
            fileName: `${variantId}-spec.json`,
            mimeType: "application/json",
            data: Buffer.from(JSON.stringify(finalSpec), "utf8"),
          }),
          store.saveWhitePaperAssetBlob(userId, reportId, {
            assetId: htmlAssetId,
            fileName: `${variantId}.html`,
            mimeType: "text/html; charset=utf-8",
            data: Buffer.from(html, "utf8"),
          }),
          store.saveWhitePaperAssetBlob(userId, reportId, {
            assetId: thumbAssetId,
            fileName: `${variantId}-thumb.svg`,
            mimeType: "image/svg+xml",
            data: Buffer.from(thumbSvg, "utf8"),
          }),
        ]);

        const now = new Date().toISOString();
        const variant: InteractiveExplainerVariant = {
          id: variantId,
          title: finalSpec.title,
          subtitle: finalSpec.subtitle,
          domain: finalSpec.domain,
          style: chosenStyle,
          visualThemeId: theme.id,
          visualThemeName: theme.name,
          controlCount: finalSpec.controls.length,
          visualCount: finalSpec.visuals.length,
          presetCount: finalSpec.presets.length,
          specAssetId,
          htmlAssetId,
          thumbnailAssetId: thumbAssetId,
          createdAt: now,
          updatedAt: now,
        };

        const latest = (await store.getWhitePaperReport(userId, reportId)) || report;
        const prevVariants = Array.isArray(latest.explainerVariants) ? latest.explainerVariants : [];
        const combined = [...prevVariants, variant];
        const kept = combined.length > MAX_EXPLAINER_VARIANTS ? combined.slice(-MAX_EXPLAINER_VARIANTS) : combined;
        const evicted = combined.length > MAX_EXPLAINER_VARIANTS ? combined.slice(0, combined.length - MAX_EXPLAINER_VARIANTS) : [];
        for (const ev of evicted) {
          await Promise.all([
            store.deleteWhitePaperAssetBlob(userId, reportId, ev.specAssetId).catch(() => {}),
            store.deleteWhitePaperAssetBlob(userId, reportId, ev.htmlAssetId).catch(() => {}),
            ev.thumbnailAssetId ? store.deleteWhitePaperAssetBlob(userId, reportId, ev.thumbnailAssetId).catch(() => {}) : Promise.resolve(),
          ]);
        }

        await updateProgress("completed", 100, "Interactive Explainer ready", {
          explainerTitle: variant.title,
          explainerDomain: variant.domain,
          explainerThemeId: variant.visualThemeId,
          explainerControlCount: variant.controlCount,
          explainerVisualCount: variant.visualCount,
          explainerThumbnailAssetId: variant.thumbnailAssetId,
          explainerActiveVariantId: variant.id,
          explainerVariants: kept,
          exportedExplainerAt: now,
        });

        resultVariant = variant;
        void notifyUserJobCompletePush(store, userId, {
          title: `Interactive Explainer ready: ${variant.title}`,
          body: `${variant.controlCount} interactive levers · ${variant.visualCount} live visuals`,
          deepLink: `meeker://research?id=${encodeURIComponent(latest.actionItemId || reportId)}`,
        }).catch(() => {});
      });
    } catch (err: any) {
      await updateProgress("failed", 0, "Failed", {
        explainerError: String(err?.message || "Could not build Interactive Explainer"),
      });
      throw err;
    } finally {
      reg.finish();
    }
  })().finally(() => {
    const cur = activeExplainerJobs.get(jobKey);
    if (cur?.runId === runId) activeExplainerJobs.delete(jobKey);
  });

  activeExplainerJobs.set(jobKey, { promise: jobPromise, runId });
  await jobPromise;
  if (!resultVariant) throw new Error("Interactive Explainer did not produce a variant");
  return resultVariant;
}

// ---- 10. Deterministic Offline Self-Check ----------------------------------

const isMain = Boolean(import.meta.url && process.argv[1] && fileURLToPath(import.meta.url) === process.argv[1]);
if (isMain) {
  (async () => {
    // 1. Safe recursive-descent expression parser & evaluator checks
    assert.equal(evaluateExplainerExpr("2 + 3 * 4", {}), 14);
    assert.equal(evaluateExplainerExpr("2^3^2", {}), 512);
    assert.equal(evaluateExplainerExpr("if(x >= 100 && active, x * 1.5, x)", { x: 120, active: 1 }), 180);
    assert.equal(evaluateExplainerExpr("clamp(val, 0, 10)", { val: 25 }), 10);
    assert.ok(Math.abs(evaluateExplainerExpr("pmt(0.05/12, 360, 400000)", {}) - 2147.29) < 0.1);
    assert.throws(() => parseExplainerExpr("eval(1)"), /Unsupported function/);

    // 2. Domain inference + all fallback domain models validate cleanly & respond to levers
    assert.equal(inferExplainerDomainFromText("CO2 carbon emissions warming renewable transition"), "climate");
    assert.equal(inferExplainerDomainFromText("Sales OTE commission accelerator equity vesting"), "compensation");
    assert.equal(inferExplainerDomainFromText("Logistic population carrying capacity migration"), "population");
    assert.equal(inferExplainerDomainFromText("SaaS pricing churn LTV CAC ARR scenario"), "pricing");
    assert.equal(inferExplainerDomainFromText("Projectile velocity gravity aerodynamic drag"), "physics");
    assert.equal(inferExplainerDomainFromText("Polynomial equation derivative integral sine parabola"), "math");
    assert.equal(inferExplainerDomainFromText("Weak acid-base titration pH buffer Henderson-Hasselbalch pKa"), "chemistry");
    assert.equal(inferExplainerDomainFromText("Le Chatelier equilibrium Kc Kp Arrhenius activation energy kinetics"), "chemistry");
    assert.equal(inferExplainerDomainFromText("Ideal gas PV=nRT molarity Gibbs enthalpy Nernst electrochemistry Ksp"), "chemistry");
    assert.equal(explainerDomainLabel("chemistry"), "Chemistry");

    for (const domain of ["climate", "compensation", "population", "pricing", "physics", "chemistry", "math", "systems"] as const) {
      const fb = buildFallbackExplainerSpec({ title: `Test ${domain} model`, domain });
      const check = validateAndSimulateExplainerSpec(fb);
      assert.equal(check.valid, true, `Fallback ${domain} model failed validation: ${check.errors.join("; ")}`);
      assert.ok(check.responsiveControlIds.length >= 2, `Fallback ${domain} must have >=2 responsive controls`);
    }

    // Chemistry titration quantitative & nonce-CSP HTML sanity checks
    const chemSpec = buildChemistryFallbackSpec({ title: "Weak Acid Titration Lab" });
    const chemCheck = validateAndSimulateExplainerSpec(chemSpec);
    assert.equal(chemCheck.valid, true, "Chemistry fallback must validate cleanly");
    assert.equal(chemCheck.responsiveControlIds.length, 5, "All 5 chemistry levers must actively move outputs");
    assert.ok(Math.abs(chemCheck.baselineSnapshot.kpis.kpi_v_eq - 50) < 0.05, "Acetic acid baseline V_eq must be 50.0 mL");
    assert.ok(Math.abs(chemCheck.baselineSnapshot.kpis.kpi_ph - 4.76) < 0.05, "Half-equivalence pH must match pKa 4.76");
    assert.ok(chemCheck.baselineSnapshot.kpis.kpi_buffer_zone > 0.99, "Buffer capacity must peak (~100%) at half-equivalence");
    assert.ok(chemCheck.baselineSnapshot.kpis.kpi_ph_eq > 8.6 && chemCheck.baselineSnapshot.kpis.kpi_ph_eq < 8.85, "Equivalence pH for 0.1M acetic acid must be ~8.73");
    const chemHtml = renderInteractiveExplainerHtml({
      spec: chemSpec,
      theme: resolveVisualTheme("executive_summary", "editorial"),
      cspNonce: "chemNonce456==",
    });
    assert.ok(chemHtml.includes('<script nonce="chemNonce456==">') && chemHtml.includes("Chemistry") && !/\beval\s*\(/.test(chemHtml), "Chemistry explainer HTML must render with nonce CSP and zero eval");

    // 3. HTML compiler XSS hygiene, zero external CDNs, CSP nonce, and live runtime check
    const climateSpec = buildFallbackExplainerSpec({ title: "Climate <script>alert(1)</script> Model", domain: "climate" });
    const theme = resolveVisualTheme("eclipse_dark", "technical");
    const html = renderInteractiveExplainerHtml({ spec: climateSpec, theme, cspNonce: "testNonce123==" });
    assert.ok(html.includes('<script nonce="testNonce123==">'), "Nonce must be applied to inline script");
    assert.ok(!html.includes("alert(1)</script>"), "Raw </script> injection must be escaped");
    assert.ok(!html.includes("https://cdn") && !html.includes("unpkg.com"), "Zero external CDN links allowed");
    assert.ok(!/\beval\s*\(/.test(html) && !/new\s+Function\b/.test(html), "Zero eval/Function permitted in runtime");

    // 4. End-to-end persistence, SSE sync, rolling 6-variant eviction & renderStoredExplainerHtml
    const store = new InMemoryStore();
    const userId = "u_explainer_test";
    const reportId = "wp_exp_test_1";
    await store.upsertWhitePaperReport({
      id: reportId,
      userId,
      actionItemId: "act_exp_1",
      query: "Global climate warming pathways",
      title: "Climate Pathways 2100",
      abstract: "Modeling CO2 emissions and warming anomaly.",
      markdown: "## Emissions\nGlobal emissions are 40 Gt/yr.",
      sources: [],
      assets: [],
      style: "editorial",
      engine: "test",
      status: "completed",
      stageLabel: "Complete",
      progressPercent: 100,
      wordCount: 40,
      estimatedReadMinutes: 1,
      createdAt: "2026-12-30T00:00:00Z",
      updatedAt: "2026-12-30T00:00:00Z",
    });

    const events: UserSyncEvent[] = [];
    const unsub = subscribeToUserSyncEvents(userId, ev => events.push(ev));
    const variant = await generateInteractiveExplainerForReport({
      store,
      userId,
      reportId,
      domain: "climate",
      visualThemeId: "executive_summary",
      authorSpecOverride: async ({ domain }) => buildFallbackExplainerSpec({ title: "Climate Pathways 2100", domain }),
    });
    unsub();

    assert.equal(variant.domain, "climate");
    assert.ok(variant.controlCount >= 4);
    assert.ok(variant.visualCount >= 3);
    assert.ok(events.some(e => e.type === "report_update"), "SSE report_update must fire");

    const loadedReport = await store.getWhitePaperReport(userId, reportId);
    assert.ok(loadedReport);
    assert.equal(loadedReport.explainerStatus, "completed");
    assert.equal(loadedReport.explainerVariants?.length, 1);

    const rendered = await renderStoredExplainerHtml({
      store,
      userId,
      report: loadedReport,
      variantId: variant.id,
      cspNonce: "abc987==",
    });
    assert.ok(rendered && rendered.html.includes('nonce="abc987=="'));

    console.log("explainer-studio self-check ✓ (safe evaluator, 8 domain models incl. chemistry, sensitivity validation, nonce-CSP HTML5 runtime, SVG thumbnail & store persistence verified)");
  })().catch(err => {
    console.error(err);
    process.exit(1);
  });
}
