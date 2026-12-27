// Deterministic mathematical utilities for Meeker Tutorial Studio:
// 1. Safe recursive-descent math expression parser/evaluator (zero eval / Function)
// 2. Deterministic vector SVG coordinate-plane & number-line plotter (for Interactive Reader & Web Share)
// 3. Deterministic pgfplots/TikZ LaTeX generator (for publication-grade XeLaTeX PDFs)
// 4. Server-side zero-JS LaTeX -> MathML Core compiler (for crisp equations under strict CSP)
// Self-check: tsx src/services/tutorial-math.ts
import assert from "node:assert/strict";
import { fileURLToPath } from "node:url";

// ---- 1. Structured Plot Schema ---------------------------------------------

export type PlotPointStyle = "solid" | "open";
export type PlotLineStyle = "solid" | "dashed" | "dotted";
export type PlotLabelAnchor =
  | "above"
  | "below"
  | "left"
  | "right"
  | "above_right"
  | "above_left"
  | "below_right"
  | "below_left";

export interface TutorialPlotCurve {
  /** Safe algebraic expression in variable x, e.g. "-2*(x-45)^2 + 25", "sin(2*x)", "1/(x-2)". */
  expr: string;
  label?: string;
  domainMin?: number;
  domainMax?: number;
  color?: string;
  style?: PlotLineStyle;
  /** Optional shaded area between curve and x-axis (or top/bottom of window). */
  shade?: "to_axis" | "above" | "below";
  shadeMin?: number;
  shadeMax?: number;
}

export interface TutorialPlotGuideLine {
  value: number;
  label?: string;
  style?: PlotLineStyle;
  color?: string;
}

export interface TutorialPlotPoint {
  x: number;
  y: number;
  label?: string;
  style?: PlotPointStyle;
  color?: string;
  anchor?: PlotLabelAnchor;
}

export interface TutorialNumberLineInterval {
  /** Null/undefined means -infinity. */
  from?: number | null;
  /** Null/undefined means +infinity. */
  to?: number | null;
  fromClosed?: boolean;
  toClosed?: boolean;
  label?: string;
}

export interface TutorialPlotSpec {
  id?: string;
  kind: "coordinate" | "number_line";
  title: string;
  caption?: string;
  outOfWindowNote?: string;
  xLabel?: string;
  yLabel?: string;
  xMin: number;
  xMax: number;
  yMin?: number;
  yMax?: number;
  piTicksX?: boolean;
  curves?: TutorialPlotCurve[];
  verticalLines?: TutorialPlotGuideLine[];
  horizontalLines?: TutorialPlotGuideLine[];
  points?: TutorialPlotPoint[];
  intervals?: TutorialNumberLineInterval[];
}

export interface TutorialPalette {
  inkHex: string;       // Primary dark heading ink (default #213743 AlexInk)
  accentHex: string;    // Primary teal/brand accent (default #176D73 AlexTeal)
  secondaryHex: string; // Warm contrast accent for highlights/mistakes (default #B45309)
  paleHex: string;      // Soft tint background (default #EDF4F4 AlexPale)
  borderHex: string;    // Hairline card/grid border (default #CBD5E1)
  canvasHex: string;    // Paper background (default #FFFFFF)
  mutedHex: string;     // Muted annotation ink (default #526673)
}

export const ALEX_TUTOR_PALETTE: TutorialPalette = {
  inkHex: "#213743",
  accentHex: "#176D73",
  secondaryHex: "#B45309",
  paleHex: "#EDF4F4",
  borderHex: "#C7D8D9",
  canvasHex: "#FFFFFF",
  mutedHex: "#516773",
};

// ---- 2. Safe Recursive-Descent Math Expression Parser ----------------------

type TokenKind = "number" | "ident" | "op" | "lparen" | "rparen" | "comma";
interface Token {
  kind: TokenKind;
  value: string;
}

const ALLOWED_FUNCTIONS = new Set([
  "sin", "cos", "tan", "csc", "sec", "cot",
  "asin", "acos", "atan", "sinh", "cosh", "tanh",
  "sqrt", "cbrt", "abs", "ln", "log", "log10", "log2",
  "exp", "floor", "ceil", "round", "sign",
]);

const ALLOWED_CONSTANTS: Record<string, number> = {
  pi: Math.PI,
  e: Math.E,
};

function normalizeRawMathExpression(raw: string): string {
  return String(raw || "")
    .trim()
    .replace(/−|–|—/g, "-")
    .replace(/×|·/g, "*")
    .replace(/÷/g, "/")
    .replace(/π/g, "pi")
    .replace(/\*\*/g, "^")
    .replace(/\\(?:left|right)\b/g, "")
    .replace(/\\cdot/g, "*")
    .replace(/\\times/g, "*")
    .replace(/\\pi\b/g, "pi")
    .replace(/\\(sin|cos|tan|csc|sec|cot|asin|acos|atan|ln|log|sqrt|abs|exp)\b/g, "$1")
    .replace(/\\(?:d|t)?frac\{([^{}]+)\}\{([^{}]+)\}/g, "(($1)/($2))")
    .replace(/\{([^{}]+)\}/g, "($1)")
    .replace(/^[a-zA-Z]\s*\(\s*[a-zA-Z]\s*\)\s*=\s*/, "")
    .replace(/^y\s*=\s*/i, "");
}

function tokenizeMathExpression(expr: string): Token[] {
  const s = normalizeRawMathExpression(expr);
  const tokens: Token[] = [];
  let i = 0;
  while (i < s.length) {
    const ch = s[i];
    if (/\s/.test(ch)) {
      i++;
      continue;
    }
    if (/[0-9.]/.test(ch)) {
      let j = i;
      let dots = 0;
      while (j < s.length && /[0-9.]/.test(s[j])) {
        if (s[j] === ".") dots++;
        if (dots > 1) throw new Error(`Malformed numeric literal in "${expr}"`);
        j++;
      }
      if (j < s.length && (s[j] === "e" || s[j] === "E") && /[0-9+-]/.test(s[j + 1] || "")) {
        j++;
        if (s[j] === "+" || s[j] === "-") j++;
        while (j < s.length && /[0-9]/.test(s[j])) j++;
      }
      tokens.push({ kind: "number", value: s.slice(i, j) });
      i = j;
      continue;
    }
    if (/[a-zA-Z_]/.test(ch)) {
      let j = i;
      while (j < s.length && /[a-zA-Z0-9_]/.test(s[j])) j++;
      const ident = s.slice(i, j).toLowerCase();
      tokens.push({ kind: "ident", value: ident });
      i = j;
      continue;
    }
    if ("+-*/^".includes(ch)) {
      tokens.push({ kind: "op", value: ch });
      i++;
      continue;
    }
    if (ch === "(" || ch === "[") {
      tokens.push({ kind: "lparen", value: "(" });
      i++;
      continue;
    }
    if (ch === ")" || ch === "]") {
      tokens.push({ kind: "rparen", value: ")" });
      i++;
      continue;
    }
    if (ch === ",") {
      tokens.push({ kind: "comma", value: "," });
      i++;
      continue;
    }
    if (ch === "|") {
      // Absolute value bars |...| aren't ambiguous only when nested via abs(); reject raw mismatched |
      throw new Error(`Use abs(...) instead of "|" in "${expr}"`);
    }
    throw new Error(`Unsupported character "${ch}" in math expression`);
  }

  // Insert implicit multiplication tokens where mathematically standard:
  // 2x -> 2*x, 2(x+1) -> 2*(x+1), (x+1)(x-1) -> (x+1)*(x-1), x sin(x) -> x*sin(x), pi x -> pi*x
  const withImplicit: Token[] = [];
  for (let k = 0; k < tokens.length; k++) {
    const cur = tokens[k];
    const prev = withImplicit[withImplicit.length - 1];
    if (prev) {
      const prevEndsAtom =
        prev.kind === "number"
        || prev.kind === "rparen"
        || (prev.kind === "ident" && !ALLOWED_FUNCTIONS.has(prev.value));
      const curStartsAtom =
        cur.kind === "ident"
        || cur.kind === "lparen"
        || cur.kind === "number";
      if (prevEndsAtom && curStartsAtom) {
        withImplicit.push({ kind: "op", value: "*" });
      }
    }
    withImplicit.push(cur);
  }
  return withImplicit;
}

type AstNode =
  | { type: "num"; value: number }
  | { type: "var" }
  | { type: "const"; name: "pi" | "e"; value: number }
  | { type: "unary"; op: "-" | "+"; arg: AstNode }
  | { type: "binary"; op: "+" | "-" | "*" | "/" | "^"; left: AstNode; right: AstNode }
  | { type: "call"; fn: string; arg: AstNode };

function parseMathAst(expr: string): AstNode {
  const tokens = tokenizeMathExpression(expr);
  if (tokens.length === 0) throw new Error("Empty math expression");
  let pos = 0;

  const peek = (): Token | undefined => tokens[pos];
  const consume = (): Token => tokens[pos++];

  function parseAddSub(): AstNode {
    let left = parseMulDiv();
    while (peek()?.kind === "op" && (peek()!.value === "+" || peek()!.value === "-")) {
      const op = consume().value as "+" | "-";
      const right = parseMulDiv();
      left = { type: "binary", op, left, right };
    }
    return left;
  }

  function parseMulDiv(): AstNode {
    let left = parseUnary();
    while (peek()?.kind === "op" && (peek()!.value === "*" || peek()!.value === "/")) {
      const op = consume().value as "*" | "/";
      const right = parseUnary();
      left = { type: "binary", op, left, right };
    }
    return left;
  }

  function parseUnary(): AstNode {
    if (peek()?.kind === "op" && (peek()!.value === "-" || peek()!.value === "+")) {
      const op = consume().value as "-" | "+";
      // Standard algebra: -x^2 means -(x^2), so unary binds looser than power
      const arg = parseUnary();
      return { type: "unary", op, arg };
    }
    return parsePower();
  }

  function parsePower(): AstNode {
    let base = parsePrimary();
    if (peek()?.kind === "op" && peek()!.value === "^") {
      consume();
      const exp = parseUnary();
      base = { type: "binary", op: "^", left: base, right: exp };
    }
    return base;
  }

  function parsePrimary(): AstNode {
    const tok = peek();
    if (!tok) throw new Error("Unexpected end of math expression");
    if (tok.kind === "number") {
      consume();
      const value = Number(tok.value);
      if (!Number.isFinite(value)) throw new Error(`Invalid number "${tok.value}"`);
      return { type: "num", value };
    }
    if (tok.kind === "lparen") {
      consume();
      const inner = parseAddSub();
      if (peek()?.kind !== "rparen") throw new Error("Unclosed parenthesis in math expression");
      consume();
      return inner;
    }
    if (tok.kind === "ident") {
      consume();
      if (tok.value === "x" || tok.value === "t" || tok.value === "u" || tok.value === "n") {
        return { type: "var" };
      }
      if (tok.value in ALLOWED_CONSTANTS) {
        return { type: "const", name: tok.value as "pi" | "e", value: ALLOWED_CONSTANTS[tok.value] };
      }
      if (ALLOWED_FUNCTIONS.has(tok.value)) {
        if (peek()?.kind === "lparen") {
          consume();
          const arg = parseAddSub();
          if (peek()?.kind !== "rparen") throw new Error(`Unclosed call to ${tok.value}(...)`);
          consume();
          return { type: "call", fn: tok.value, arg };
        }
        // Allow compact trig like "sin x" or "sqrt x"
        const arg = parsePrimary();
        return { type: "call", fn: tok.value, arg };
      }
      throw new Error(`Unknown identifier "${tok.value}" in math expression`);
    }
    throw new Error(`Unexpected token "${tok.value}" in math expression`);
  }

  const ast = parseAddSub();
  if (pos < tokens.length) {
    throw new Error(`Unexpected trailing token "${tokens[pos].value}"`);
  }
  return ast;
}

function evalAst(node: AstNode, x: number): number {
  switch (node.type) {
    case "num":
      return node.value;
    case "var":
      return x;
    case "const":
      return node.value;
    case "unary": {
      const v = evalAst(node.arg, x);
      return node.op === "-" ? -v : v;
    }
    case "binary": {
      const l = evalAst(node.left, x);
      const r = evalAst(node.right, x);
      switch (node.op) {
        case "+": return l + r;
        case "-": return l - r;
        case "*": return l * r;
        case "/": return Math.abs(r) < 1e-12 ? Number.NaN : l / r;
        case "^": {
          // Handle odd rational/integer roots of negative numbers cleanly (e.g. x^(1/3))
          if (l < 0 && !Number.isInteger(r)) {
            const inv = Math.round(1 / r);
            if (Math.abs(1 / inv - r) < 1e-9 && inv % 2 !== 0) {
              return -Math.pow(-l, r);
            }
          }
          return Math.pow(l, r);
        }
      }
    }
    case "call": {
      const v = evalAst(node.arg, x);
      switch (node.fn) {
        case "sin": return Math.sin(v);
        case "cos": return Math.cos(v);
        case "tan": {
          const c = Math.cos(v);
          return Math.abs(c) < 1e-6 ? Number.NaN : Math.sin(v) / c;
        }
        case "csc": {
          const s = Math.sin(v);
          return Math.abs(s) < 1e-6 ? Number.NaN : 1 / s;
        }
        case "sec": {
          const c = Math.cos(v);
          return Math.abs(c) < 1e-6 ? Number.NaN : 1 / c;
        }
        case "cot": {
          const s = Math.sin(v);
          return Math.abs(s) < 1e-6 ? Number.NaN : Math.cos(v) / s;
        }
        case "asin": return Math.asin(v);
        case "acos": return Math.acos(v);
        case "atan": return Math.atan(v);
        case "sinh": return Math.sinh(v);
        case "cosh": return Math.cosh(v);
        case "tanh": return Math.tanh(v);
        case "sqrt": return v < 0 ? Number.NaN : Math.sqrt(v);
        case "cbrt": return Math.cbrt(v);
        case "abs": return Math.abs(v);
        case "ln": return v <= 0 ? Number.NaN : Math.log(v);
        case "log":
        case "log10": return v <= 0 ? Number.NaN : Math.log10(v);
        case "log2": return v <= 0 ? Number.NaN : Math.log2(v);
        case "exp": return Math.exp(v);
        case "floor": return Math.floor(v);
        case "ceil": return Math.ceil(v);
        case "round": return Math.round(v);
        case "sign": return Math.sign(v);
        default: return Number.NaN;
      }
    }
  }
}

export function compileSafeMathFunction(expr: string): ((x: number) => number) | null {
  try {
    const ast = parseMathAst(expr);
    return (x: number) => {
      const y = evalAst(ast, x);
      return Number.isFinite(y) ? y : Number.NaN;
    };
  } catch {
    return null;
  }
}

function astToPgfExpr(node: AstNode): string {
  switch (node.type) {
    case "num":
      return Number.isInteger(node.value) ? String(node.value) : String(Number(node.value.toFixed(6)));
    case "var":
      return "x";
    case "const":
      return node.name === "pi" ? "pi" : "e";
    case "unary":
      return node.op === "-" ? `(-(${astToPgfExpr(node.arg)}))` : `(${astToPgfExpr(node.arg)})`;
    case "binary": {
      const l = astToPgfExpr(node.left);
      const r = astToPgfExpr(node.right);
      if (node.op === "^") return `((${l})^(${r}))`;
      return `((${l})${node.op}(${r}))`;
    }
    case "call": {
      const a = astToPgfExpr(node.arg);
      switch (node.fn) {
        case "sin":
        case "cos":
        case "tan":
        case "sinh":
        case "cosh":
        case "tanh":
        case "sqrt":
        case "abs":
        case "ln":
        case "log10":
        case "log2":
        case "exp":
        case "floor":
        case "ceil":
          return `${node.fn}(${a})`;
        case "log":
          return `log10(${a})`;
        case "csc":
          return `(1/sin(${a}))`;
        case "sec":
          return `(1/cos(${a}))`;
        case "cot":
          return `(cos(${a})/sin(${a}))`;
        case "asin":
        case "acos":
        case "atan":
          return `rad(${node.fn}(${a}))`;
        case "cbrt":
          return `((${a})>=0 ? ((${a})^(1/3)) : -((-(${a}))^(1/3)))`;
        case "round":
          return `round(${a})`;
        case "sign":
          return `((${a})>0 ? 1 : ((${a})<0 ? -1 : 0))`;
        default:
          return `(${a})`;
      }
    }
  }
}

export function compilePgfExpression(expr: string): string | null {
  try {
    return astToPgfExpr(parseMathAst(expr));
  } catch {
    return null;
  }
}

// ---- 3. Shared Tick, Color & Formatting Helpers ----------------------------

function escapeXml(raw: string): string {
  return String(raw || "")
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&#39;");
}

function escapeTexPlotText(raw: string): string {
  return String(raw || "")
    .replace(/\\/g, "\\textbackslash{}")
    .replace(/([#$%&_{}])/g, "\\$1")
    .replace(/\^/g, "\\textasciicircum{}")
    .replace(/~/g, "\\textasciitilde{}")
    .replace(/−|–|—/g, "-")
    .replace(/π/g, "$\\pi$");
}

function safeHex(hex: string | undefined, fallback: string): string {
  const clean = String(hex || "").trim();
  return /^#[0-9a-fA-F]{6}$/.test(clean) ? clean : fallback;
}

function niceTickStep(min: number, max: number, targetCount = 7): number {
  const span = Math.abs(max - min);
  if (!Number.isFinite(span) || span <= 1e-9) return 1;
  const raw = span / Math.max(2, targetCount);
  const mag = Math.pow(10, Math.floor(Math.log10(raw)));
  const norm = raw / mag;
  if (norm <= 1.2) return 1 * mag;
  if (norm <= 2.4) return 2 * mag;
  if (norm <= 3.5) return 2.5 * mag;
  if (norm <= 6.5) return 5 * mag;
  return 10 * mag;
}

function formatAxisNumber(v: number): string {
  if (Math.abs(v) < 1e-9) return "0";
  const rounded = Math.round(v * 1000) / 1000;
  if (Math.abs(rounded) >= 10_000) {
    return rounded.toLocaleString("en-US", { maximumFractionDigits: 1 });
  }
  return Number.isInteger(rounded) ? String(rounded) : String(rounded);
}

function buildTicks(min: number, max: number, piMode = false): Array<{ value: number; label: string; texLabel: string }> {
  if (piMode) {
    const span = max - min;
    const step = span <= 3.5 * Math.PI ? Math.PI / 2 : Math.PI;
    const startIdx = Math.ceil((min - 1e-9) / step);
    const endIdx = Math.floor((max + 1e-9) / step);
    const ticks: Array<{ value: number; label: string; texLabel: string }> = [];
    for (let k = startIdx; k <= endIdx && ticks.length < 18; k++) {
      const value = k * step;
      if (k === 0) {
        ticks.push({ value: 0, label: "0", texLabel: "$0$" });
        continue;
      }
      if (step === Math.PI / 2) {
        if (k % 2 === 0) {
          const m = k / 2;
          const label = m === 1 ? "π" : m === -1 ? "−π" : `${m}π`;
          const texLabel = m === 1 ? "$\\pi$" : m === -1 ? "$-\\pi$" : `$${m}\\pi$`;
          ticks.push({ value, label, texLabel });
        } else {
          const sign = k < 0 ? "−" : "";
          const texSign = k < 0 ? "-" : "";
          const absK = Math.abs(k);
          const label = absK === 1 ? `${sign}π/2` : `${sign}${absK}π/2`;
          const texLabel = absK === 1 ? `$${texSign}\\frac{\\pi}{2}$` : `$${texSign}\\frac{${absK}\\pi}{2}$`;
          ticks.push({ value, label, texLabel });
        }
      } else {
        const label = k === 1 ? "π" : k === -1 ? "−π" : `${k}π`;
        const texLabel = k === 1 ? "$\\pi$" : k === -1 ? "$-\\pi$" : `$${k}\\pi$`;
        ticks.push({ value, label, texLabel });
      }
    }
    if (ticks.length >= 2) return ticks;
  }

  const step = niceTickStep(min, max, 6);
  const start = Math.ceil((min - 1e-9) / step) * step;
  const out: Array<{ value: number; label: string; texLabel: string }> = [];
  for (let v = start; v <= max + step * 1e-6 && out.length < 18; v += step) {
    const cleanV = Math.abs(v) < 1e-9 ? 0 : v;
    const txt = formatAxisNumber(cleanV);
    out.push({ value: cleanV, label: txt, texLabel: txt });
  }
  return out;
}

function sampleCurveSegments(
  fn: (x: number) => number,
  xMin: number,
  xMax: number,
  yMin: number,
  yMax: number,
  samples = 360,
): Array<Array<{ x: number; y: number }>> {
  const ySpan = Math.max(1e-6, yMax - yMin);
  const clipLo = yMin - ySpan * 0.65;
  const clipHi = yMax + ySpan * 0.65;
  const jumpThreshold = ySpan * 2.2;

  const segments: Array<Array<{ x: number; y: number }>> = [];
  let current: Array<{ x: number; y: number }> = [];

  for (let i = 0; i <= samples; i++) {
    const x = xMin + ((xMax - xMin) * i) / samples;
    const y = fn(x);
    if (!Number.isFinite(y) || y < clipLo || y > clipHi) {
      if (current.length >= 2) segments.push(current);
      current = [];
      continue;
    }
    if (current.length > 0) {
      const prev = current[current.length - 1];
      if (Math.abs(y - prev.y) > jumpThreshold) {
        if (current.length >= 2) segments.push(current);
        current = [{ x, y }];
        continue;
      }
    }
    current.push({ x, y });
  }
  if (current.length >= 2) segments.push(current);
  return segments;
}

function resolvePlotBounds(spec: TutorialPlotSpec): { xMin: number; xMax: number; yMin: number; yMax: number } {
  let xMin = Number.isFinite(spec.xMin) ? spec.xMin : -6;
  let xMax = Number.isFinite(spec.xMax) ? spec.xMax : 6;
  if (xMax <= xMin) {
    xMin = -6;
    xMax = 6;
  }

  if (spec.kind === "number_line") {
    return { xMin, xMax, yMin: -1, yMax: 1 };
  }

  let yMin = typeof spec.yMin === "number" && Number.isFinite(spec.yMin) ? spec.yMin : Number.NaN;
  let yMax = typeof spec.yMax === "number" && Number.isFinite(spec.yMax) ? spec.yMax : Number.NaN;

  if (!Number.isFinite(yMin) || !Number.isFinite(yMax) || yMax <= yMin) {
    let lo = Number.POSITIVE_INFINITY;
    let hi = Number.NEGATIVE_INFINITY;
    for (const pt of spec.points || []) {
      if (Number.isFinite(pt.y)) {
        lo = Math.min(lo, pt.y);
        hi = Math.max(hi, pt.y);
      }
    }
    for (const curve of spec.curves || []) {
      const fn = compileSafeMathFunction(curve.expr);
      if (!fn) continue;
      const dMin = Math.max(xMin, curve.domainMin ?? xMin);
      const dMax = Math.min(xMax, curve.domainMax ?? xMax);
      for (let i = 0; i <= 80; i++) {
        const y = fn(dMin + ((dMax - dMin) * i) / 80);
        if (Number.isFinite(y) && Math.abs(y) < 1e6) {
          lo = Math.min(lo, y);
          hi = Math.max(hi, y);
        }
      }
    }
    if (!Number.isFinite(lo) || !Number.isFinite(hi) || hi - lo < 1e-6) {
      yMin = -6;
      yMax = 6;
    } else {
      const pad = Math.max(1, (hi - lo) * 0.16);
      yMin = Math.floor(lo - pad);
      yMax = Math.ceil(hi + pad);
    }
  }
  return { xMin, xMax, yMin, yMax };
}

function strokeDashArray(style?: PlotLineStyle): string {
  if (style === "dashed") return ' stroke-dasharray="6,4"';
  if (style === "dotted") return ' stroke-dasharray="2.5,3.5"';
  return "";
}

// ---- 4. Deterministic Vector SVG Plot Renderer -----------------------------

export function renderPlotToSvg(
  spec: TutorialPlotSpec,
  palette: TutorialPalette = ALEX_TUTOR_PALETTE,
): string {
  const bounds = resolvePlotBounds(spec);
  if (spec.kind === "number_line") {
    return renderNumberLineSvg(spec, bounds.xMin, bounds.xMax, palette);
  }

  const width = 640;
  const height = 400;
  const padL = 62;
  const padR = 28;
  const padT = 36;
  const padB = 52;
  const plotW = width - padL - padR;
  const plotH = height - padT - padB;
  const clipId = `plot-clip-${Math.abs(hashString(`${spec.title}:${bounds.xMin}:${bounds.xMax}`)).toString(36)}`;

  const toX = (x: number) => padL + ((x - bounds.xMin) / (bounds.xMax - bounds.xMin)) * plotW;
  const toY = (y: number) => padT + ((bounds.yMax - y) / (bounds.yMax - bounds.yMin)) * plotH;

  const xTicks = buildTicks(bounds.xMin, bounds.xMax, Boolean(spec.piTicksX));
  const yTicks = buildTicks(bounds.yMin, bounds.yMax, false);
  const curveColors = [palette.accentHex, palette.secondaryHex, "#4F46E5", "#0F766E", "#BE123C"];

  const parts: string[] = [
    `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ${width} ${height}" width="100%" role="img" aria-label="${escapeXml(spec.title)}" style="display:block;max-width:640px;margin:0 auto;font-family:-apple-system,BlinkMacSystemFont,'SF Pro Text','Inter',sans-serif;">`,
    `<defs><clipPath id="${clipId}"><rect x="${padL}" y="${padT}" width="${plotW}" height="${plotH}"/></clipPath></defs>`,
    `<rect x="0" y="0" width="${width}" height="${height}" rx="10" fill="${palette.canvasHex}" stroke="${palette.borderHex}" stroke-width="1"/>`,
    `<rect x="${padL}" y="${padT}" width="${plotW}" height="${plotH}" fill="#FAFCFC"/>`,
  ];

  // Gridlines
  for (const t of xTicks) {
    const px = toX(t.value);
    if (px < padL - 1 || px > padL + plotW + 1) continue;
    parts.push(`<line x1="${px.toFixed(1)}" y1="${padT}" x2="${px.toFixed(1)}" y2="${padT + plotH}" stroke="#E2ECEC" stroke-width="1"/>`);
  }
  for (const t of yTicks) {
    const py = toY(t.value);
    if (py < padT - 1 || py > padT + plotH + 1) continue;
    parts.push(`<line x1="${padL}" y1="${py.toFixed(1)}" x2="${padL + plotW}" y2="${py.toFixed(1)}" stroke="#E2ECEC" stroke-width="1"/>`);
  }

  // Primary axes (x=0, y=0 when inside frame, else frame border)
  const axisXZero = bounds.yMin <= 0 && bounds.yMax >= 0 ? toY(0) : padT + plotH;
  const axisYZero = bounds.xMin <= 0 && bounds.xMax >= 0 ? toX(0) : padL;
  parts.push(`<line x1="${padL}" y1="${axisXZero.toFixed(1)}" x2="${padL + plotW}" y2="${axisXZero.toFixed(1)}" stroke="${palette.inkHex}" stroke-width="1.5"/>`);
  parts.push(`<line x1="${axisYZero.toFixed(1)}" y1="${padT}" x2="${axisYZero.toFixed(1)}" y2="${padT + plotH}" stroke="${palette.inkHex}" stroke-width="1.5"/>`);
  // Outer plot border
  parts.push(`<rect x="${padL}" y="${padT}" width="${plotW}" height="${plotH}" fill="none" stroke="${palette.borderHex}" stroke-width="1"/>`);

  // Clipped data layer
  parts.push(`<g clip-path="url(#${clipId})">`);

  // Guide lines (axes of symmetry & asymptotes)
  for (const vl of spec.verticalLines || []) {
    if (!Number.isFinite(vl.value)) continue;
    const px = toX(vl.value);
    const col = safeHex(vl.color, palette.mutedHex);
    parts.push(`<line x1="${px.toFixed(1)}" y1="${padT}" x2="${px.toFixed(1)}" y2="${padT + plotH}" stroke="${col}" stroke-width="1.4"${strokeDashArray(vl.style || "dashed")}/>`);
    if (vl.label) {
      parts.push(`<text x="${Math.min(padL + plotW - 6, px + 5).toFixed(1)}" y="${padT + 15}" font-size="11" font-weight="600" fill="${col}">${escapeXml(vl.label)}</text>`);
    }
  }
  for (const hl of spec.horizontalLines || []) {
    if (!Number.isFinite(hl.value)) continue;
    const py = toY(hl.value);
    const col = safeHex(hl.color, palette.mutedHex);
    parts.push(`<line x1="${padL}" y1="${py.toFixed(1)}" x2="${padL + plotW}" y2="${py.toFixed(1)}" stroke="${col}" stroke-width="1.4"${strokeDashArray(hl.style || "dashed")}/>`);
    if (hl.label) {
      parts.push(`<text x="${padL + 8}" y="${Math.max(padT + 14, py - 6).toFixed(1)}" font-size="11" font-weight="600" fill="${col}">${escapeXml(hl.label)}</text>`);
    }
  }

  // Curves + optional shading
  const legendEntries: Array<{ label: string; color: string }> = [];
  (spec.curves || []).forEach((curve, idx) => {
    const fn = compileSafeMathFunction(curve.expr);
    if (!fn) return;
    const color = safeHex(curve.color, curveColors[idx % curveColors.length]);
    const dMin = Math.max(bounds.xMin, curve.domainMin ?? bounds.xMin);
    const dMax = Math.min(bounds.xMax, curve.domainMax ?? bounds.xMax);
    if (dMax <= dMin) return;

    const segments = sampleCurveSegments(fn, dMin, dMax, bounds.yMin, bounds.yMax);
    if (curve.shade) {
      const sMin = Math.max(dMin, curve.shadeMin ?? dMin);
      const sMax = Math.min(dMax, curve.shadeMax ?? dMax);
      const shadeSegs = sampleCurveSegments(fn, sMin, sMax, bounds.yMin, bounds.yMax, 180);
      const baseY =
        curve.shade === "above"
          ? padT
          : curve.shade === "below"
            ? padT + plotH
            : Math.max(padT, Math.min(padT + plotH, toY(0)));
      for (const seg of shadeSegs) {
        if (seg.length < 2) continue;
        const pts = seg.map(p => `${toX(p.x).toFixed(1)},${toY(p.y).toFixed(1)}`).join(" ");
        const xEnd = toX(seg[seg.length - 1].x).toFixed(1);
        const xStart = toX(seg[0].x).toFixed(1);
        parts.push(`<polygon points="${pts} ${xEnd},${baseY.toFixed(1)} ${xStart},${baseY.toFixed(1)}" fill="${color}" fill-opacity="0.14"/>`);
      }
    }

    for (const seg of segments) {
      const d = seg
        .map((p, k) => `${k === 0 ? "M" : "L"}${toX(p.x).toFixed(1)},${toY(p.y).toFixed(1)}`)
        .join(" ");
      parts.push(`<path d="${d}" fill="none" stroke="${color}" stroke-width="2.5" stroke-linecap="round" stroke-linejoin="round"${strokeDashArray(curve.style)}/>`);
    }

    if (curve.label) {
      legendEntries.push({ label: curve.label, color });
    }
  });

  parts.push(`</g>`);

  // Highlighted key points (vertices, intercepts, open holes) rendered above clip border for clear callouts
  for (const pt of spec.points || []) {
    if (!Number.isFinite(pt.x) || !Number.isFinite(pt.y)) continue;
    if (pt.x < bounds.xMin - 1e-6 || pt.x > bounds.xMax + 1e-6 || pt.y < bounds.yMin - 1e-6 || pt.y > bounds.yMax + 1e-6) {
      continue;
    }
    const px = toX(pt.x);
    const py = toY(pt.y);
    const col = safeHex(pt.color, palette.inkHex);
    if (pt.style === "open") {
      parts.push(`<circle cx="${px.toFixed(1)}" cy="${py.toFixed(1)}" r="4.8" fill="${palette.canvasHex}" stroke="${col}" stroke-width="2.2"/>`);
    } else {
      parts.push(`<circle cx="${px.toFixed(1)}" cy="${py.toFixed(1)}" r="4.6" fill="${col}" stroke="${palette.canvasHex}" stroke-width="1.5"/>`);
    }
    if (pt.label) {
      const { dx, dy, textAnchor } = resolvePointLabelOffset(pt.anchor, px, py, padL, padL + plotW, padT, padT + plotH);
      const lx = Math.max(padL + 4, Math.min(padL + plotW - 4, px + dx));
      const ly = Math.max(padT + 13, Math.min(padT + plotH - 4, py + dy));
      parts.push(
        `<text x="${lx.toFixed(1)}" y="${ly.toFixed(1)}" text-anchor="${textAnchor}" font-size="11.5" font-weight="700" fill="${palette.inkHex}" stroke="${palette.canvasHex}" stroke-width="3.2" paint-order="stroke">${escapeXml(pt.label)}</text>`,
      );
    }
  }

  // Axis tick labels
  for (const t of xTicks) {
    const px = toX(t.value);
    if (px < padL - 1 || px > padL + plotW + 1) continue;
    parts.push(`<line x1="${px.toFixed(1)}" y1="${padT + plotH}" x2="${px.toFixed(1)}" y2="${padT + plotH + 4}" stroke="${palette.inkHex}" stroke-width="1"/>`);
    parts.push(`<text x="${px.toFixed(1)}" y="${padT + plotH + 17}" text-anchor="middle" font-size="10.5" fill="${palette.mutedHex}">${escapeXml(t.label)}</text>`);
  }
  for (const t of yTicks) {
    const py = toY(t.value);
    if (py < padT - 1 || py > padT + plotH + 1) continue;
    parts.push(`<line x1="${padL - 4}" y1="${py.toFixed(1)}" x2="${padL}" y2="${py.toFixed(1)}" stroke="${palette.inkHex}" stroke-width="1"/>`);
    parts.push(`<text x="${padL - 8}" y="${(py + 3.5).toFixed(1)}" text-anchor="end" font-size="10.5" fill="${palette.mutedHex}">${escapeXml(t.label)}</text>`);
  }

  // Title, axis labels & compact legend
  parts.push(`<text x="${padL}" y="22" font-size="13" font-weight="700" fill="${palette.inkHex}">${escapeXml(spec.title)}</text>`);
  if (spec.xLabel) {
    parts.push(`<text x="${(padL + plotW / 2).toFixed(1)}" y="${height - 10}" text-anchor="middle" font-size="11.5" font-weight="600" fill="${palette.inkHex}">${escapeXml(spec.xLabel)}</text>`);
  }
  if (spec.yLabel) {
    parts.push(`<text x="16" y="${(padT + plotH / 2).toFixed(1)}" text-anchor="middle" font-size="11.5" font-weight="600" fill="${palette.inkHex}" transform="rotate(-90 16 ${(padT + plotH / 2).toFixed(1)})">${escapeXml(spec.yLabel)}</text>`);
  }
  if (legendEntries.length > 0) {
    let lx = padL + plotW;
    for (let i = legendEntries.length - 1; i >= 0; i--) {
      const entry = legendEntries[i];
      const estW = Math.min(180, entry.label.length * 6.5 + 24);
      lx -= estW;
      parts.push(`<line x1="${lx.toFixed(1)}" y1="18" x2="${(lx + 14).toFixed(1)}" y2="18" stroke="${entry.color}" stroke-width="2.6"/>`);
      parts.push(`<text x="${(lx + 18).toFixed(1)}" y="21.5" font-size="10.5" font-weight="600" fill="${palette.inkHex}">${escapeXml(entry.label.slice(0, 26))}</text>`);
      lx -= 10;
    }
  }

  parts.push(`</svg>`);
  return parts.join("");
}

function renderNumberLineSvg(
  spec: TutorialPlotSpec,
  xMin: number,
  xMax: number,
  palette: TutorialPalette,
): string {
  const width = 640;
  const height = 132;
  const padL = 44;
  const padR = 44;
  const axisY = 74;
  const plotW = width - padL - padR;
  const toX = (x: number) => padL + ((x - xMin) / (xMax - xMin)) * plotW;
  const ticks = buildTicks(xMin, xMax, Boolean(spec.piTicksX));

  const parts: string[] = [
    `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ${width} ${height}" width="100%" role="img" aria-label="${escapeXml(spec.title)}" style="display:block;max-width:640px;margin:0 auto;font-family:-apple-system,BlinkMacSystemFont,'SF Pro Text','Inter',sans-serif;">`,
    `<rect x="0" y="0" width="${width}" height="${height}" rx="10" fill="${palette.canvasHex}" stroke="${palette.borderHex}" stroke-width="1"/>`,
    `<text x="${padL}" y="24" font-size="13" font-weight="700" fill="${palette.inkHex}">${escapeXml(spec.title)}</text>`,
    // Base number line with arrows
    `<line x1="${padL - 12}" y1="${axisY}" x2="${padL + plotW + 12}" y2="${axisY}" stroke="${palette.inkHex}" stroke-width="1.8"/>`,
    `<polygon points="${padL - 16},${axisY} ${padL - 8},${axisY - 4.5} ${padL - 8},${axisY + 4.5}" fill="${palette.inkHex}"/>`,
    `<polygon points="${padL + plotW + 16},${axisY} ${padL + plotW + 8},${axisY - 4.5} ${padL + plotW + 8},${axisY + 4.5}" fill="${palette.inkHex}"/>`,
  ];

  for (const t of ticks) {
    const px = toX(t.value);
    parts.push(`<line x1="${px.toFixed(1)}" y1="${axisY - 5}" x2="${px.toFixed(1)}" y2="${axisY + 5}" stroke="${palette.inkHex}" stroke-width="1.2"/>`);
    parts.push(`<text x="${px.toFixed(1)}" y="${axisY + 22}" text-anchor="middle" font-size="11" fill="${palette.mutedHex}">${escapeXml(t.label)}</text>`);
  }

  for (const iv of spec.intervals || []) {
    const leftInf = iv.from === null || iv.from === undefined || !Number.isFinite(iv.from);
    const rightInf = iv.to === null || iv.to === undefined || !Number.isFinite(iv.to);
    const x1 = leftInf ? padL - 12 : Math.max(padL, Math.min(padL + plotW, toX(iv.from!)));
    const x2 = rightInf ? padL + plotW + 12 : Math.max(padL, Math.min(padL + plotW, toX(iv.to!)));

    parts.push(`<line x1="${x1.toFixed(1)}" y1="${axisY}" x2="${x2.toFixed(1)}" y2="${axisY}" stroke="${palette.accentHex}" stroke-width="5.5" stroke-linecap="round"/>`);
    if (leftInf) {
      parts.push(`<polygon points="${padL - 18},${axisY} ${padL - 7},${axisY - 6} ${padL - 7},${axisY + 6}" fill="${palette.accentHex}"/>`);
    } else {
      parts.push(
        iv.fromClosed
          ? `<circle cx="${x1.toFixed(1)}" cy="${axisY}" r="5.5" fill="${palette.accentHex}" stroke="${palette.canvasHex}" stroke-width="1.5"/>`
          : `<circle cx="${x1.toFixed(1)}" cy="${axisY}" r="5.5" fill="${palette.canvasHex}" stroke="${palette.accentHex}" stroke-width="2.4"/>`,
      );
    }
    if (rightInf) {
      parts.push(`<polygon points="${padL + plotW + 18},${axisY} ${padL + plotW + 7},${axisY - 6} ${padL + plotW + 7},${axisY + 6}" fill="${palette.accentHex}"/>`);
    } else {
      parts.push(
        iv.toClosed
          ? `<circle cx="${x2.toFixed(1)}" cy="${axisY}" r="5.5" fill="${palette.accentHex}" stroke="${palette.canvasHex}" stroke-width="1.5"/>`
          : `<circle cx="${x2.toFixed(1)}" cy="${axisY}" r="5.5" fill="${palette.canvasHex}" stroke="${palette.accentHex}" stroke-width="2.4"/>`,
      );
    }
    if (iv.label) {
      const midX = (x1 + x2) / 2;
      parts.push(`<text x="${midX.toFixed(1)}" y="${axisY - 14}" text-anchor="middle" font-size="11.5" font-weight="700" fill="${palette.accentHex}">${escapeXml(iv.label)}</text>`);
    }
  }

  for (const pt of spec.points || []) {
    if (!Number.isFinite(pt.x)) continue;
    const px = Math.max(padL, Math.min(padL + plotW, toX(pt.x)));
    const col = safeHex(pt.color, palette.secondaryHex);
    parts.push(
      pt.style === "open"
        ? `<circle cx="${px.toFixed(1)}" cy="${axisY}" r="5.5" fill="${palette.canvasHex}" stroke="${col}" stroke-width="2.4"/>`
        : `<circle cx="${px.toFixed(1)}" cy="${axisY}" r="5.5" fill="${col}" stroke="${palette.canvasHex}" stroke-width="1.5"/>`,
    );
    if (pt.label) {
      parts.push(`<text x="${px.toFixed(1)}" y="${axisY - 14}" text-anchor="middle" font-size="11" font-weight="700" fill="${col}">${escapeXml(pt.label)}</text>`);
    }
  }

  parts.push(`</svg>`);
  return parts.join("");
}

function resolvePointLabelOffset(
  anchor: PlotLabelAnchor | undefined,
  px: number,
  py: number,
  _left: number,
  right: number,
  top: number,
  _bottom: number,
): { dx: number; dy: number; textAnchor: "start" | "middle" | "end" } {
  const effective: PlotLabelAnchor = anchor || (
    py < top + 34
      ? (px > right - 95 ? "below_left" : "below_right")
      : (px > right - 95 ? "above_left" : "above_right")
  );
  switch (effective) {
    case "above": return { dx: 0, dy: -11, textAnchor: "middle" };
    case "below": return { dx: 0, dy: 18, textAnchor: "middle" };
    case "left": return { dx: -9, dy: 4, textAnchor: "end" };
    case "right": return { dx: 9, dy: 4, textAnchor: "start" };
    case "above_left": return { dx: -8, dy: -10, textAnchor: "end" };
    case "below_left": return { dx: -8, dy: 17, textAnchor: "end" };
    case "below_right": return { dx: 8, dy: 17, textAnchor: "start" };
    case "above_right":
    default:
      return { dx: 8, dy: -10, textAnchor: "start" };
  }
}

function hashString(input: string): number {
  let h = 0;
  for (let i = 0; i < input.length; i++) {
    h = ((h << 5) - h + input.charCodeAt(i)) | 0;
  }
  return h;
}

// ---- 5. Deterministic pgfplots / TikZ LaTeX Generator ----------------------

function pgfColorName(idx: number): string {
  const names = ["TutAccent", "TutSecondary", "TutCurveThree", "TutInk"];
  return names[idx % names.length];
}

function pgfAnchor(anchor?: PlotLabelAnchor): string {
  switch (anchor) {
    case "above": return "above";
    case "below": return "below";
    case "left": return "left";
    case "right": return "right";
    case "above_left": return "above left";
    case "below_left": return "below left";
    case "below_right": return "below right";
    case "above_right":
    default: return "above right";
  }
}

export function renderPlotToPgfplotsTex(spec: TutorialPlotSpec): string {
  const bounds = resolvePlotBounds(spec);
  if (spec.kind === "number_line") {
    return renderNumberLinePgfTex(spec, bounds.xMin, bounds.xMax);
  }

  const xTicks = buildTicks(bounds.xMin, bounds.xMax, Boolean(spec.piTicksX));
  const yTicks = buildTicks(bounds.yMin, bounds.yMax, false);
  const lines: string[] = [];

  lines.push("\\begin{center}");
  lines.push("\\begin{tikzpicture}");
  lines.push("\\begin{axis}[");
  lines.push("  width=0.88\\linewidth,");
  lines.push("  height=6.2cm,");
  lines.push(`  title={\\textbf{${escapeTexPlotText(spec.title)}}},`);
  lines.push(`  xmin=${bounds.xMin}, xmax=${bounds.xMax},`);
  lines.push(`  ymin=${bounds.yMin}, ymax=${bounds.yMax},`);
  lines.push(`  xlabel={${escapeTexPlotText(spec.xLabel || "x")}},`);
  lines.push(`  ylabel={${escapeTexPlotText(spec.yLabel || "y")}},`);
  lines.push("  grid=both,");
  lines.push("  grid style={line width=0.35pt, draw=TutBorder!60},");
  lines.push("  axis lines=box,");
  lines.push("  axis line style={draw=TutInk!70},");
  lines.push("  tick label style={font=\\scriptsize, text=TutMuted},");
  lines.push("  label style={font=\\footnotesize\\bfseries, text=TutInk},");
  lines.push("  title style={font=\\small, text=TutInk},");
  lines.push("  legend pos=north east,");
  lines.push("  legend style={font=\\scriptsize, fill=white, fill opacity=0.9, draw=TutBorder},");
  lines.push("  trig format plots=rad,");
  lines.push("  clip=true,");
  if (spec.piTicksX && xTicks.length >= 2) {
    lines.push(`  xtick={${xTicks.map(t => t.value.toFixed(4)).join(",")}},`);
    lines.push(`  xticklabels={${xTicks.map(t => `{${t.texLabel}}`).join(",")}},`);
  } else if (xTicks.length >= 2) {
    lines.push(`  xtick={${xTicks.map(t => Number(t.value.toFixed(4))).join(",")}},`);
  }
  if (yTicks.length >= 2) {
    lines.push(`  ytick={${yTicks.map(t => Number(t.value.toFixed(4))).join(",")}},`);
  }
  lines.push("]");

  // Draw zero axes clearly when inside window
  if (bounds.yMin < 0 && bounds.yMax > 0) {
    lines.push(`\\draw[TutInk!75, line width=0.8pt] (axis cs:${bounds.xMin},0) -- (axis cs:${bounds.xMax},0);`);
  }
  if (bounds.xMin < 0 && bounds.xMax > 0) {
    lines.push(`\\draw[TutInk!75, line width=0.8pt] (axis cs:0,${bounds.yMin}) -- (axis cs:0,${bounds.yMax});`);
  }

  // Guide lines (axes of symmetry / asymptotes)
  for (const vl of spec.verticalLines || []) {
    if (!Number.isFinite(vl.value)) continue;
    const style = vl.style === "solid" ? "" : vl.style === "dotted" ? ", dotted" : ", dashed";
    lines.push(`\\draw[TutMuted, line width=0.8pt${style}] (axis cs:${vl.value},${bounds.yMin}) -- (axis cs:${vl.value},${bounds.yMax});`);
    if (vl.label) {
      const labelY = bounds.yMax - (bounds.yMax - bounds.yMin) * 0.08;
      lines.push(`\\node[anchor=west, font=\\scriptsize\\bfseries, text=TutMuted, fill=white, fill opacity=0.85, text opacity=1, inner sep=1.5pt] at (axis cs:${vl.value},${labelY.toFixed(4)}) {${escapeTexPlotText(vl.label)}};`);
    }
  }
  for (const hl of spec.horizontalLines || []) {
    if (!Number.isFinite(hl.value)) continue;
    const style = hl.style === "solid" ? "" : hl.style === "dotted" ? ", dotted" : ", dashed";
    lines.push(`\\draw[TutMuted, line width=0.8pt${style}] (axis cs:${bounds.xMin},${hl.value}) -- (axis cs:${bounds.xMax},${hl.value});`);
    if (hl.label) {
      const labelX = bounds.xMin + (bounds.xMax - bounds.xMin) * 0.04;
      lines.push(`\\node[anchor=south west, font=\\scriptsize\\bfseries, text=TutMuted, fill=white, fill opacity=0.85, text opacity=1, inner sep=1.5pt] at (axis cs:${labelX.toFixed(4)},${hl.value}) {${escapeTexPlotText(hl.label)}};`);
    }
  }

  // Curves plotted from pre-sampled safe coordinates so asymptotes/domain breaks NEVER crash pgfplots!
  (spec.curves || []).forEach((curve, idx) => {
    const fn = compileSafeMathFunction(curve.expr);
    if (!fn) return;
    const col = pgfColorName(idx);
    const dMin = Math.max(bounds.xMin, curve.domainMin ?? bounds.xMin);
    const dMax = Math.min(bounds.xMax, curve.domainMax ?? bounds.xMax);
    if (dMax <= dMin) return;

    const segments = sampleCurveSegments(fn, dMin, dMax, bounds.yMin, bounds.yMax, 180);
    const dashOpt = curve.style === "dashed" ? ", dashed" : curve.style === "dotted" ? ", dotted" : "";

    if (curve.shade) {
      const sMin = Math.max(dMin, curve.shadeMin ?? dMin);
      const sMax = Math.min(dMax, curve.shadeMax ?? dMax);
      const shadeSegs = sampleCurveSegments(fn, sMin, sMax, bounds.yMin, bounds.yMax, 90);
      const baseY = curve.shade === "above" ? bounds.yMax : curve.shade === "below" ? bounds.yMin : Math.max(bounds.yMin, Math.min(bounds.yMax, 0));
      for (const seg of shadeSegs) {
        if (seg.length < 2) continue;
        const coords = [
          ...seg.map(p => `(${p.x.toFixed(4)},${p.y.toFixed(4)})`),
          `(${seg[seg.length - 1].x.toFixed(4)},${baseY.toFixed(4)})`,
          `(${seg[0].x.toFixed(4)},${baseY.toFixed(4)})`,
        ].join(" ");
        lines.push(`\\addplot[draw=none, fill=${col}, fill opacity=0.14, forget plot] coordinates { ${coords} } \\closedcycle;`);
      }
    }

    segments.forEach((seg, segIdx) => {
      const coords = seg.map(p => `(${p.x.toFixed(4)},${p.y.toFixed(4)})`).join(" ");
      const forget = segIdx > 0 || !curve.label ? ", forget plot" : "";
      lines.push(`\\addplot[${col}, line width=1.45pt${dashOpt}${forget}] coordinates { ${coords} };`);
      if (segIdx === 0 && curve.label) {
        lines.push(`\\addlegendentry{${escapeTexPlotText(curve.label)}}`);
      }
    });
  });

  // Key labeled points
  for (const pt of spec.points || []) {
    if (!Number.isFinite(pt.x) || !Number.isFinite(pt.y)) continue;
    if (pt.x < bounds.xMin || pt.x > bounds.xMax || pt.y < bounds.yMin || pt.y > bounds.yMax) continue;
    const markOpts =
      pt.style === "open"
        ? "only marks, mark=*, mark size=2.3pt, mark options={fill=white, draw=TutInk, line width=0.9pt}"
        : "only marks, mark=*, mark size=2.2pt, mark options={fill=TutInk, draw=white, line width=0.6pt}";
    lines.push(`\\addplot[${markOpts}, forget plot] coordinates { (${pt.x.toFixed(4)},${pt.y.toFixed(4)}) };`);
    if (pt.label) {
      lines.push(
        `\\node[${pgfAnchor(pt.anchor)}, font=\\scriptsize\\bfseries, text=TutInk, fill=white, fill opacity=0.88, text opacity=1, inner sep=1.5pt] at (axis cs:${pt.x.toFixed(4)},${pt.y.toFixed(4)}) {${escapeTexPlotText(pt.label)}};`,
      );
    }
  }

  lines.push("\\end{axis}");
  lines.push("\\end{tikzpicture}");
  if (spec.caption || spec.outOfWindowNote) {
    const captionBits = [spec.caption, spec.outOfWindowNote].filter(Boolean).join(" ");
    lines.push(`\\par\\vspace{2pt}{\\footnotesize\\color{TutMuted}${escapeTexPlotText(captionBits)}}`);
  }
  lines.push("\\end{center}");
  return lines.join("\n");
}

function renderNumberLinePgfTex(spec: TutorialPlotSpec, xMin: number, xMax: number): string {
  const ticks = buildTicks(xMin, xMax, Boolean(spec.piTicksX));
  const scale = 11.5 / Math.max(1e-6, xMax - xMin);
  const mapX = (x: number) => Number(((x - xMin) * scale).toFixed(3));
  const lines: string[] = [
    "\\begin{center}",
    `{\\small\\bfseries\\color{TutInk}${escapeTexPlotText(spec.title)}}\\par\\vspace{4pt}`,
    "\\begin{tikzpicture}",
    `\\draw[<->, TutInk, line width=0.9pt] (-0.45,0) -- (11.95,0);`,
  ];

  for (const t of ticks) {
    const px = mapX(t.value);
    lines.push(`\\draw[TutInk, line width=0.65pt] (${px},-0.12) -- (${px},0.12);`);
    lines.push(`\\node[below=3pt, font=\\scriptsize, text=TutMuted] at (${px},-0.12) {${t.texLabel}};`);
  }

  for (const iv of spec.intervals || []) {
    const leftInf = iv.from === null || iv.from === undefined || !Number.isFinite(iv.from);
    const rightInf = iv.to === null || iv.to === undefined || !Number.isFinite(iv.to);
    const x1 = leftInf ? -0.4 : mapX(Math.max(xMin, Math.min(xMax, iv.from!)));
    const x2 = rightInf ? 11.9 : mapX(Math.max(xMin, Math.min(xMax, iv.to!)));
    const arrow = leftInf && rightInf ? "<->" : leftInf ? "<-" : rightInf ? "->" : "";
    lines.push(`\\draw[${arrow ? `${arrow}, ` : ""}TutAccent, line width=2.8pt] (${x1},0) -- (${x2},0);`);
    if (!leftInf) {
      lines.push(
        iv.fromClosed
          ? `\\filldraw[fill=TutAccent, draw=white, line width=0.7pt] (${x1},0) circle (2.6pt);`
          : `\\filldraw[fill=white, draw=TutAccent, line width=1.1pt] (${x1},0) circle (2.6pt);`,
      );
    }
    if (!rightInf) {
      lines.push(
        iv.toClosed
          ? `\\filldraw[fill=TutAccent, draw=white, line width=0.7pt] (${x2},0) circle (2.6pt);`
          : `\\filldraw[fill=white, draw=TutAccent, line width=1.1pt] (${x2},0) circle (2.6pt);`,
      );
    }
    if (iv.label) {
      lines.push(`\\node[above=6pt, font=\\scriptsize\\bfseries, text=TutAccent] at (${((x1 + x2) / 2).toFixed(3)},0) {${escapeTexPlotText(iv.label)}};`);
    }
  }

  lines.push("\\end{tikzpicture}");
  if (spec.caption) {
    lines.push(`\\par\\vspace{2pt}{\\footnotesize\\color{TutMuted}${escapeTexPlotText(spec.caption)}}`);
  }
  lines.push("\\end{center}");
  return lines.join("\n");
}

// ---- 6. Zero-JS Server-Side LaTeX -> MathML Core Compiler ------------------

const LATEX_SYMBOLS: Record<string, string> = {
  alpha: "α", beta: "β", gamma: "γ", delta: "δ", epsilon: "ε", varepsilon: "ε",
  zeta: "ζ", eta: "η", theta: "θ", vartheta: "ϑ", iota: "ι", kappa: "κ",
  lambda: "λ", mu: "μ", nu: "ν", xi: "ξ", pi: "π", varpi: "ϖ", rho: "ρ",
  sigma: "σ", tau: "τ", upsilon: "υ", phi: "φ", varphi: "φ", chi: "χ", psi: "ψ", omega: "ω",
  Gamma: "Γ", Delta: "Δ", Theta: "Θ", Lambda: "Λ", Xi: "Ξ", Pi: "Π", Sigma: "Σ", Phi: "Φ", Psi: "Ψ", Omega: "Ω",
  pm: "±", mp: "∓", times: "×", cdot: "·", div: "÷", ast: "∗", star: "⋆",
  le: "≤", leq: "≤", ge: "≥", geq: "≥", ne: "≠", neq: "≠", approx: "≈", equiv: "≡", sim: "∼",
  propto: "∝", infty: "∞", partial: "∂", nabla: "∇", forall: "∀", exists: "∃",
  in: "∈", notin: "∉", subset: "⊂", subseteq: "⊆", supset: "⊃", supseteq: "⊇",
  cup: "∪", cap: "∩", emptyset: "∅", varnothing: "∅",
  to: "→", rightarrow: "→", leftarrow: "←", Rightarrow: "⇒", Leftarrow: "⇐", iff: "⇔", Leftrightarrow: "⇔",
  mapsto: "↦", therefore: "∴", because: "∵", deg: "°", circ: "∘",
  ldots: "…", cdots: "⋯", vdots: "⋮", ddots: "⋱",
  quad: "\u2001", qquad: "\u2001\u2001", ",": "\u2009", ";": "\u2005", "!": "", " ": "\u00A0",
  "{": "{", "}": "}", "%": "%", "$": "$", "&": "&", "#": "#", "_": "_",
};

const LATEX_OPERATORS = new Set([
  "sin", "cos", "tan", "csc", "sec", "cot", "arcsin", "arccos", "arctan",
  "sinh", "cosh", "tanh", "ln", "log", "exp", "lim", "min", "max", "sup", "inf", "det", "gcd", "deg",
]);

function readBracedArg(s: string, pos: number): { content: string; next: number } {
  while (pos < s.length && /\s/.test(s[pos])) pos++;
  if (pos >= s.length) return { content: "", next: pos };
  if (s[pos] === "{") {
    let depth = 0;
    const start = pos + 1;
    for (let i = pos; i < s.length; i++) {
      if (s[i] === "\\" && i + 1 < s.length) {
        i++;
        continue;
      }
      if (s[i] === "{") depth++;
      else if (s[i] === "}") {
        depth--;
        if (depth === 0) return { content: s.slice(start, i), next: i + 1 };
      }
    }
    return { content: s.slice(start), next: s.length };
  }
  if (s[pos] === "\\") {
    let j = pos + 1;
    if (j < s.length && /[a-zA-Z]/.test(s[j])) {
      while (j < s.length && /[a-zA-Z]/.test(s[j])) j++;
    } else if (j < s.length) {
      j++;
    }
    return { content: s.slice(pos, j), next: j };
  }
  return { content: s[pos], next: pos + 1 };
}

function readOptionalBracketArg(s: string, pos: number): { content: string; next: number } | null {
  while (pos < s.length && /\s/.test(s[pos])) pos++;
  if (s[pos] !== "[") return null;
  let depth = 0;
  const start = pos + 1;
  for (let i = pos; i < s.length; i++) {
    if (s[i] === "[") depth++;
    else if (s[i] === "]") {
      depth--;
      if (depth === 0) return { content: s.slice(start, i), next: i + 1 };
    }
  }
  return null;
}

function renderLatexInnerToMathML(raw: string): string {
  const s = raw.trim();
  const nodes: string[] = [];
  let i = 0;

  while (i < s.length) {
    const ch = s[i];
    if (/\s/.test(ch)) {
      i++;
      continue;
    }

    // Group { ... }
    if (ch === "{") {
      const grp = readBracedArg(s, i);
      nodes.push(`<mrow>${renderLatexInnerToMathML(grp.content)}</mrow>`);
      i = grp.next;
      continue;
    }

    // Superscript / subscript attached to previous atom
    if (ch === "^" || ch === "_") {
      const base = nodes.pop() || "<mrow></mrow>";
      const firstKind = ch;
      const firstArg = readBracedArg(s, i + 1);
      let nextPos = firstArg.next;
      while (nextPos < s.length && /\s/.test(s[nextPos])) nextPos++;
      const secondKind = nextPos < s.length && (s[nextPos] === "^" || s[nextPos] === "_") && s[nextPos] !== firstKind
        ? s[nextPos]
        : null;

      if (secondKind) {
        const secondArg = readBracedArg(s, nextPos + 1);
        const subContent = firstKind === "_" ? firstArg.content : secondArg.content;
        const supContent = firstKind === "^" ? firstArg.content : secondArg.content;
        nodes.push(`<msubsup>${base}<mrow>${renderLatexInnerToMathML(subContent)}</mrow><mrow>${renderLatexInnerToMathML(supContent)}</mrow></msubsup>`);
        i = secondArg.next;
      } else if (firstKind === "^") {
        nodes.push(`<msup>${base}<mrow>${renderLatexInnerToMathML(firstArg.content)}</mrow></msup>`);
        i = firstArg.next;
      } else {
        nodes.push(`<msub>${base}<mrow>${renderLatexInnerToMathML(firstArg.content)}</mrow></msub>`);
        i = firstArg.next;
      }
      continue;
    }

    // LaTeX command
    if (ch === "\\") {
      if (s[i + 1] === "\\") {
        // Row break inside align/cases when not handled by env splitter
        nodes.push(`<mspace linebreak="newline"/>`);
        i += 2;
        continue;
      }
      let j = i + 1;
      if (j < s.length && /[a-zA-Z]/.test(s[j])) {
        while (j < s.length && /[a-zA-Z]/.test(s[j])) j++;
      } else if (j < s.length) {
        j++;
      }
      const cmd = s.slice(i + 1, j);
      i = j;

      if (cmd === "begin") {
        const envArg = readBracedArg(s, i);
        i = envArg.next;
        const endMarker = `\\end{${envArg.content}}`;
        const endIdx = s.indexOf(endMarker, i);
        const body = endIdx >= 0 ? s.slice(i, endIdx) : s.slice(i);
        i = endIdx >= 0 ? endIdx + endMarker.length : s.length;
        nodes.push(renderLatexEnvironmentToMathML(envArg.content, body));
        continue;
      }
      if (cmd === "frac" || cmd === "dfrac" || cmd === "tfrac") {
        const num = readBracedArg(s, i);
        const den = readBracedArg(s, num.next);
        i = den.next;
        nodes.push(`<mfrac><mrow>${renderLatexInnerToMathML(num.content)}</mrow><mrow>${renderLatexInnerToMathML(den.content)}</mrow></mfrac>`);
        continue;
      }
      if (cmd === "sqrt") {
        const opt = readOptionalBracketArg(s, i);
        if (opt) {
          const rad = readBracedArg(s, opt.next);
          i = rad.next;
          nodes.push(`<mroot><mrow>${renderLatexInnerToMathML(rad.content)}</mrow><mrow>${renderLatexInnerToMathML(opt.content)}</mrow></mroot>`);
        } else {
          const rad = readBracedArg(s, i);
          i = rad.next;
          nodes.push(`<msqrt><mrow>${renderLatexInnerToMathML(rad.content)}</mrow></msqrt>`);
        }
        continue;
      }
      if (cmd === "text" || cmd === "textrm" || cmd === "mathrm" || cmd === "operatorname" || cmd === "textbf") {
        const arg = readBracedArg(s, i);
        i = arg.next;
        const cleanText = arg.content.replace(/\\([%$&#_{}])/g, "$1");
        nodes.push(`<mtext>${escapeXml(cleanText)}</mtext>`);
        continue;
      }
      if (cmd === "mathbf" || cmd === "boldsymbol" || cmd === "mathbb" || cmd === "mathcal") {
        const arg = readBracedArg(s, i);
        i = arg.next;
        if (cmd === "mathbb") {
          const bbMap: Record<string, string> = { R: "ℝ", Z: "ℤ", N: "ℕ", Q: "ℚ", C: "ℂ" };
          const mapped = bbMap[arg.content.trim()] || arg.content;
          nodes.push(`<mi mathvariant="normal">${escapeXml(mapped)}</mi>`);
        } else {
          nodes.push(`<mrow mathvariant="bold">${renderLatexInnerToMathML(arg.content)}</mrow>`);
        }
        continue;
      }
      if (cmd === "boxed") {
        const arg = readBracedArg(s, i);
        i = arg.next;
        nodes.push(`<mrow style="border:1.5px solid currentColor;padding:2px 6px;border-radius:4px;">${renderLatexInnerToMathML(arg.content)}</mrow>`);
        continue;
      }
      if (cmd === "overline" || cmd === "bar") {
        const arg = readBracedArg(s, i);
        i = arg.next;
        nodes.push(`<mover accent="true"><mrow>${renderLatexInnerToMathML(arg.content)}</mrow><mo>‾</mo></mover>`);
        continue;
      }
      if (cmd === "vec") {
        const arg = readBracedArg(s, i);
        i = arg.next;
        nodes.push(`<mover accent="true"><mrow>${renderLatexInnerToMathML(arg.content)}</mrow><mo>→</mo></mover>`);
        continue;
      }
      if (cmd === "left" || cmd === "right") {
        while (i < s.length && /\s/.test(s[i])) i++;
        if (s[i] === ".") {
          i++;
        } else if (s[i] === "\\") {
          const delim = readBracedArg(s, i);
          i = delim.next;
          const sym = delim.content === "\\{" ? "{" : delim.content === "\\}" ? "}" : delim.content === "\\|" ? "‖" : delim.content.replace(/^\\/, "");
          nodes.push(`<mo stretchy="true">${escapeXml(sym)}</mo>`);
        } else if (i < s.length) {
          nodes.push(`<mo stretchy="true">${escapeXml(s[i])}</mo>`);
          i++;
        }
        continue;
      }
      if (cmd === "sum" || cmd === "prod" || cmd === "int") {
        const opChar = cmd === "sum" ? "∑" : cmd === "prod" ? "∏" : "∫";
        nodes.push(`<mo largeop="true">${opChar}</mo>`);
        continue;
      }
      if (LATEX_OPERATORS.has(cmd)) {
        nodes.push(`<mi mathvariant="normal">${cmd}</mi><mo>\u2061</mo>`);
        continue;
      }
      if (cmd in LATEX_SYMBOLS) {
        const sym = LATEX_SYMBOLS[cmd];
        if (sym) {
          const isGreek = /^[α-ωΑ-Ω]$/.test(sym);
          nodes.push(isGreek ? `<mi>${sym}</mi>` : `<mo>${escapeXml(sym)}</mo>`);
        }
        continue;
      }
      if (cmd === "displaystyle" || cmd === "textstyle" || cmd === "scriptstyle" || cmd === "nolimits" || cmd === "limits") {
        continue;
      }
      // Safe fallback for unknown command
      nodes.push(`<mtext>${escapeXml(cmd)}</mtext>`);
      continue;
    }

    // Numbers
    if (/[0-9]/.test(ch)) {
      let j = i;
      while (j < s.length && /[0-9.]/.test(s[j])) j++;
      nodes.push(`<mn>${escapeXml(s.slice(i, j))}</mn>`);
      i = j;
      continue;
    }

    // Variables
    if (/[a-zA-Z]/.test(ch)) {
      nodes.push(`<mi>${ch}</mi>`);
      i++;
      continue;
    }

    // Operators & punctuation
    if (ch === "-") {
      nodes.push("<mo>−</mo>");
      i++;
      continue;
    }
    if (ch === "'") {
      nodes.push("<mo>ʹ</mo>");
      i++;
      continue;
    }
    if (ch === "&") {
      i++;
      continue;
    }
    nodes.push(`<mo>${escapeXml(ch)}</mo>`);
    i++;
  }

  return nodes.join("");
}

function renderLatexEnvironmentToMathML(env: string, body: string): string {
  const cleanEnv = env.replace(/\*$/, "").trim();
  const rows = body
    .split(/\\\\/)
    .map(r => r.trim())
    .filter(Boolean);

  const mtrRows = rows
    .map(row => {
      const cells = row.split("&").map(c => `<mtd>${renderLatexInnerToMathML(c)}</mtd>`).join("");
      return `<mtr>${cells}</mtr>`;
    })
    .join("");

  if (cleanEnv === "cases") {
    return `<mrow><mo stretchy="true">{</mo><mtable>${mtrRows}</mtable></mrow>`;
  }
  if (cleanEnv === "pmatrix") {
    return `<mrow><mo stretchy="true">(</mo><mtable>${mtrRows}</mtable><mo stretchy="true">)</mo></mrow>`;
  }
  if (cleanEnv === "bmatrix") {
    return `<mrow><mo stretchy="true">[</mo><mtable>${mtrRows}</mtable><mo stretchy="true">]</mo></mrow>`;
  }
  if (cleanEnv === "vmatrix") {
    return `<mrow><mo stretchy="true">|</mo><mtable>${mtrRows}</mtable><mo stretchy="true">|</mo></mrow>`;
  }
  return `<mtable>${mtrRows}</mtable>`;
}

export function renderLatexToMathML(latex: string, display = false): string {
  const trimmed = String(latex || "").trim();
  if (!trimmed) return "";
  const inner = renderLatexInnerToMathML(trimmed);
  const displayAttr = display ? ' display="block"' : "";
  return `<math xmlns="http://www.w3.org/1998/Math/MathML"${displayAttr}><mrow>${inner}</mrow></math>`;
}

/**
 * Converts mixed prose + inline/display LaTeX ($...$, $$...$$, \(...\), \[...\]) + lightweight
 * bold/code markdown into clean, XSS-safe HTML with native MathML Core equations.
 */
export function renderMathProseToHtml(raw: string): string {
  const input = String(raw || "");
  if (!input.trim()) return "";

  // Tokenize display math, inline math (allowing escaped \$ currency inside math), and plain prose safely
  const pattern = /\$\$([\s\S]+?)\$\$|\\\[([\s\S]+?)\\\]|\\\(([\s\S]+?)\\\)|(?<!\\)\$((?:\\\$|[^$\n])+?)(?<!\\)\$/g;
  let out = "";
  let lastIndex = 0;
  let match: RegExpExecArray | null;

  while ((match = pattern.exec(input)) !== null) {
    if (match.index > lastIndex) {
      out += formatSafeProseFragment(input.slice(lastIndex, match.index));
    }
    const displayTex = match[1] ?? match[2];
    const inlineTex = match[3] ?? match[4];
    if (displayTex !== undefined) {
      out += `<div class="tut-math-block">${renderLatexToMathML(displayTex, true)}</div>`;
    } else if (inlineTex !== undefined) {
      out += `<span class="tut-math-inline">${renderLatexToMathML(inlineTex, false)}</span>`;
    }
    lastIndex = pattern.lastIndex;
  }

  if (lastIndex < input.length) {
    out += formatSafeProseFragment(input.slice(lastIndex));
  }
  return out;
}

function formatSafeProseFragment(text: string): string {
  let escaped = escapeXml(text.replace(/\\\$/g, "$"));
  // Inline code `...`
  escaped = escaped.replace(/`([^`\n]+)`/g, '<code class="tut-code">$1</code>');
  // Bold **...**
  escaped = escaped.replace(/\*\*([^*\n]+)\*\*/g, "<strong>$1</strong>");
  // Line breaks
  escaped = escaped.replace(/\n/g, "<br/>");
  return escaped;
}

// ---- 7. Offline Self-Check -------------------------------------------------

if (import.meta.url && process.argv[1] === fileURLToPath(import.meta.url)) {
  // 1. Safe math evaluator tests (quadratic, trig, rational asymptote, implicit mult, injection rejection)
  const quad = compileSafeMathFunction("-2(x - 45)^2 + 25");
  assert.ok(quad, "Quadratic should compile");
  assert.equal(quad(45), 25);
  assert.equal(quad(44), 23);
  assert.equal(quad(46), 23);

  const trig = compileSafeMathFunction("3sin(2x) - 1");
  assert.ok(trig, "Trig expression should compile");
  assert.ok(Math.abs(trig(Math.PI / 4) - 2) < 1e-9);

  const rational = compileSafeMathFunction("1/(x - 2)");
  assert.ok(rational);
  assert.ok(Number.isNaN(rational(2)), "Division by zero must return NaN cleanly");
  assert.equal(rational(3), 1);

  assert.equal(compileSafeMathFunction("process.exit(1)"), null, "Arbitrary JS must be rejected");
  assert.equal(compileSafeMathFunction("constructor.constructor('return 1')()"), null, "Prototype escape must be rejected");

  // 2. SVG + pgfplots generation on quadratic, rational asymptote, trig pi-ticks, and number line
  const profitPlot: TutorialPlotSpec = {
    kind: "coordinate",
    title: "Weekly Profit Model P(x) = -2(x - 45)^2 + 25",
    xLabel: "Units sold (x)",
    yLabel: "Profit ($ thousands)",
    xMin: 35,
    xMax: 55,
    yMin: -40,
    yMax: 40,
    curves: [{ expr: "-2*(x-45)^2 + 25", label: "P(x)", shade: "to_axis", shadeMin: 41.464, shadeMax: 48.536 }],
    verticalLines: [{ value: 45, label: "x = 45", style: "dashed" }],
    points: [
      { x: 45, y: 25, label: "Vertex (45, 25)", style: "solid", anchor: "above" },
      { x: 41.464, y: 0, label: "(41.46, 0)", style: "open", anchor: "below_left" },
    ],
    outOfWindowNote: "Vertical intercept (0, -4025) lies below this zoomed window.",
  };
  const svg = renderPlotToSvg(profitPlot);
  assert.ok(svg.startsWith("<svg") && svg.endsWith("</svg>"));
  assert.ok(svg.includes("Vertex (45, 25)"));
  assert.ok(svg.includes("<polygon"), "Shaded interval polygon should render");

  const pgf = renderPlotToPgfplotsTex(profitPlot);
  assert.ok(pgf.includes("\\begin{axis}") && pgf.includes("\\end{axis}"));
  assert.ok(pgf.includes("Vertex (45, 25)"));
  assert.ok(pgf.includes("Vertical intercept (0, -4025)"));

  const trigPlot: TutorialPlotSpec = {
    kind: "coordinate",
    title: "Sine Wave y = 2sin(x)",
    xMin: -Math.PI,
    xMax: 2 * Math.PI,
    yMin: -3,
    yMax: 3,
    piTicksX: true,
    curves: [{ expr: "2*sin(x)", label: "2 sin(x)" }],
  };
  const trigSvg = renderPlotToSvg(trigPlot);
  assert.ok(trigSvg.includes("π/2"), "Trig plot should emit pi/2 ticks");
  const trigPgf = renderPlotToPgfplotsTex(trigPlot);
  assert.ok(trigPgf.includes("\\frac{\\pi}{2}"));

  const numLine: TutorialPlotSpec = {
    kind: "number_line",
    title: "Solution Set (-∞, -2] ∪ (3, ∞)",
    xMin: -6,
    xMax: 6,
    intervals: [
      { from: null, to: -2, toClosed: true, label: "x ≤ -2" },
      { from: 3, to: null, fromClosed: false, label: "x > 3" },
    ],
  };
  assert.ok(renderPlotToSvg(numLine).includes("<svg"));
  assert.ok(renderPlotToPgfplotsTex(numLine).includes("\\begin{tikzpicture}"));

  // 3. Zero-JS LaTeX -> MathML Core compiler tests
  const quadFormula = renderLatexToMathML("x = \\dfrac{-b \\pm \\sqrt{b^2 - 4ac}}{2a}", true);
  assert.ok(quadFormula.includes("<mfrac>") && quadFormula.includes("<msqrt>") && quadFormula.includes("±"));
  const prose = renderMathProseToHtml("Since $x \\ge 0$ and $$f(x) = \\frac{1}{x-2}$$ <script>alert(1)</script>");
  assert.ok(prose.includes("<math") && !prose.includes("<script>"), "XSS tags must be escaped");

  console.log("tutorial-math self-check ✓");
}
