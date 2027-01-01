// Deterministic mathematical utilities for Meeker Tutorial Studio:
// 1. Safe recursive-descent math expression parser/evaluator (zero eval / Function)
// 2. Deterministic vector SVG coordinate-plane & number-line plotter (for Interactive Reader & Web Share)
// 3. Deterministic pgfplots/TikZ LaTeX generator (for publication-grade XeLaTeX PDFs)
// 4. Server-side zero-JS LaTeX -> MathML Core compiler (for crisp equations under strict CSP)
// Self-check: tsx src/services/tutorial-math.ts
import assert from "node:assert/strict";
import { fileURLToPath } from "node:url";
import {
  renderOrganicStructureSvg,
  renderOrganicStructureTex,
  type OrganicStructureSpec,
} from "./organic-chem";

export type { OrganicStructureSpec };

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

export interface TutorialParametricCurve {
  /** Safe algebraic expression in parameter t (or theta), e.g. "3*cos(t)", "t^2 - 2". */
  xExpr: string;
  yExpr: string;
  tMin: number;
  tMax: number;
  label?: string;
  color?: string;
  style?: PlotLineStyle;
}

export interface TutorialShadedRegion {
  /** Upper and lower curves y = topExpr(x) and y = bottomExpr(x) for area-between-curves shading. */
  topExpr: string;
  bottomExpr: string;
  xMin: number;
  xMax: number;
  color?: string;
  label?: string;
}

export interface TutorialUnitCircleAngle {
  /** Angle in degrees (e.g. 30, 45, 135, 210, -60). */
  deg: number;
  label?: string;
  coordLabel?: string;
  highlight?: boolean;
  showReferenceTriangle?: boolean;
}

export interface TutorialGeometrySegment {
  x1: number;
  y1: number;
  x2: number;
  y2: number;
  label?: string;
  style?: PlotLineStyle;
  arrow?: "none" | "end" | "both";
  color?: string;
}

export interface TutorialGeometryPolygon {
  vertices: Array<{ x: number; y: number }>;
  fill?: string;
  stroke?: string;
}

export interface TutorialGeometryAngle {
  vx: number;
  vy: number;
  p1x: number;
  p1y: number;
  p2x: number;
  p2y: number;
  label?: string;
  rightAngle?: boolean;
}

export interface TutorialPolarCurve {
  /** Safe algebraic expression in variable theta (or t/x), e.g. "2 + 2*cos(theta)", "3*sin(2*theta)". */
  rExpr: string;
  thetaMin?: number;
  thetaMax?: number;
  label?: string;
  color?: string;
  style?: PlotLineStyle;
}

export interface TutorialTrainTrackFactor {
  topValue: string;
  topUnit: string;
  bottomValue: string;
  bottomUnit: string;
  cancelTop?: boolean;
  cancelBottom?: boolean;
}

export interface TutorialTrainTrackSpec {
  startValue: string;
  startUnit: string;
  factors: TutorialTrainTrackFactor[];
  resultValue: string;
  resultUnit: string;
  sigFigs?: number;
}

export interface TutorialOrbitalSubshell {
  label: string;
  boxes: Array<"empty" | "up" | "down" | "pair">;
}

export interface TutorialOrbitalDiagramSpec {
  species: string;
  configSummary?: string;
  coreNotation?: string;
  subshells: TutorialOrbitalSubshell[];
}

export interface TutorialLewisLigand {
  symbol: string;
  bondOrder: 1 | 2 | 3;
  lonePairs?: number;
  formalCharge?: number;
  angleDeg?: number;
  wedge?: "plain" | "wedge" | "dash";
}

export interface TutorialLewisVseprSpec {
  formula: string;
  name?: string;
  centralAtom: string;
  centralLonePairs?: number;
  centralFormalCharge?: number;
  ligands: TutorialLewisLigand[];
  totalValenceElectrons?: number;
  stericNumber?: number;
  electronGeometry?: string;
  molecularGeometry?: string;
  bondAngle?: string;
  hybridization?: string;
  polarity?: "polar" | "nonpolar" | "ion";
}

export interface TutorialReactionEnergyState {
  label: string;
  energy: number;
  note?: string;
}

export interface TutorialReactionEnergySpec {
  mode?: "reaction_coordinate" | "heating_curve";
  xLabel?: string;
  yLabel?: string;
  states: TutorialReactionEnergyState[];
  deltaHLabel?: string;
  eaLabel?: string;
  catalyzedPeakEnergy?: number;
  endothermic?: boolean;
}

export interface TutorialProtocolFlowNode {
  id: string;
  label: string;
  kind?: "start" | "step" | "decision" | "alert" | "action";
  threshold?: string;
  yesNext?: string;
  noNext?: string;
  next?: string;
}

export interface TutorialProtocolFlowSpec {
  standard?: string;
  nodes: TutorialProtocolFlowNode[];
}

export interface TutorialPlotSpec {
  id?: string;
  kind:
    | "coordinate"
    | "number_line"
    | "unit_circle"
    | "geometry"
    | "polar"
    | "train_track"
    | "orbital_diagram"
    | "lewis_vsepr"
    | "reaction_energy"
    | "protocol_flow"
    | "organic_structure";
  title: string;
  caption?: string;
  outOfWindowNote?: string;
  xLabel?: string;
  yLabel?: string;
  xMin?: number;
  xMax?: number;
  yMin?: number;
  yMax?: number;
  piTicksX?: boolean;
  compassBearings?: boolean;
  curves?: TutorialPlotCurve[];
  parametricCurves?: TutorialParametricCurve[];
  shadedRegions?: TutorialShadedRegion[];
  verticalLines?: TutorialPlotGuideLine[];
  horizontalLines?: TutorialPlotGuideLine[];
  points?: TutorialPlotPoint[];
  intervals?: TutorialNumberLineInterval[];
  unitAngles?: TutorialUnitCircleAngle[];
  segments?: TutorialGeometrySegment[];
  polygons?: TutorialGeometryPolygon[];
  angles?: TutorialGeometryAngle[];
  polarCurves?: TutorialPolarCurve[];
  polarMaxR?: number;
  trainTrack?: TutorialTrainTrackSpec;
  orbitalDiagram?: TutorialOrbitalDiagramSpec;
  lewisVsepr?: TutorialLewisVseprSpec;
  reactionEnergy?: TutorialReactionEnergySpec;
  protocolFlow?: TutorialProtocolFlowSpec;
  organicStructure?: OrganicStructureSpec;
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
    .replace(/θ/g, "theta")
    .replace(/\*\*/g, "^")
    .replace(/\\(?:left|right)\b/g, "")
    .replace(/\\cdot/g, "*")
    .replace(/\\times/g, "*")
    .replace(/\\pi\b/g, "pi")
    .replace(/\\theta\b/g, "theta")
    .replace(/\\(sin|cos|tan|csc|sec|cot|asin|acos|atan|ln|log|sqrt|abs|exp)\b/g, "$1")
    .replace(/\\(?:d|t)?frac\{([^{}]+)\}\{([^{}]+)\}/g, "(($1)/($2))")
    .replace(/\{([^{}]+)\}/g, "($1)")
    .replace(/^[a-zA-Z]\s*\(\s*(?:[a-zA-Z]|theta)\s*\)\s*=\s*/, "")
    .replace(/^[yr]\s*=\s*/i, "");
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
      if (tok.value === "x" || tok.value === "t" || tok.value === "u" || tok.value === "n" || tok.value === "theta") {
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

function escapeTexPlainSinglePass(raw: string): string {
  return String(raw || "")
    .replace(/[\\#$%&_{}^~]/g, ch => {
      switch (ch) {
        case "\\": return "\\textbackslash{}";
        case "#": return "\\#";
        case "$": return "\\$";
        case "%": return "\\%";
        case "&": return "\\&";
        case "_": return "\\_";
        case "{": return "\\{";
        case "}": return "\\}";
        case "^": return "\\textasciicircum{}";
        case "~": return "\\textasciitilde{}";
        default: return ch;
      }
    })
    .replace(/−/g, "-")
    .replace(/–/g, "--")
    .replace(/—/g, "---")
    .replace(/“/g, "``")
    .replace(/”/g, "''")
    .replace(/‘/g, "`")
    .replace(/’/g, "'")
    .replace(/…/g, "\\ldots{}")
    .replace(/π/g, "$\\pi$")
    .replace(/θ/g, "$\\theta$")
    .replace(/Δ/g, "$\\Delta$")
    .replace(/μ/g, "$\\mu$")
    .replace(/°/g, "$^{\\circ}$")
    .replace(/→/g, "$\\rightarrow$")
    .replace(/←/g, "$\\leftarrow$")
    .replace(/⇌/g, "$\\rightleftharpoons$")
    .replace(/↑/g, "$\\uparrow$")
    .replace(/↓/g, "$\\downarrow$")
    .replace(/∞/g, "$\\infty$")
    .replace(/×/g, "$\\times$")
    .replace(/·/g, "$\\cdot$")
    .replace(/±/g, "$\\pm$")
    .replace(/≥/g, "$\\ge$")
    .replace(/≤/g, "$\\le$")
    .replace(/≠/g, "$\\ne$")
    .replace(/≈/g, "$\\approx$")
    .replace(/\boo\b/g, "$\\infty$")
    .replace(/>=/g, "$\\ge$")
    .replace(/<=/g, "$\\le$");
}

const DISALLOWED_PLOT_MATH_RE =
  /\\(?:input|include|openin|openout|read|write|immediate|special|catcode|def|edef|gdef|xdef|let|csname|endcsname|usepackage|documentclass|directlua|ShellEscape|loop|repeat|everypar|output|shipout|newwrite|newread)\b/gi;

function sanitizePlotMathSpan(raw: string): string {
  let s = String(raw || "")
    .replace(DISALLOWED_PLOT_MATH_RE, "")
    .replace(/\\dfrac(?![a-zA-Z])/g, "\\tfrac")
    .replace(/−/g, "-")
    .replace(/×/g, "\\times ")
    .replace(/·/g, "\\cdot ")
    .replace(/±/g, "\\pm ")
    .replace(/≤/g, "\\le ")
    .replace(/≥/g, "\\ge ")
    .replace(/≠/g, "\\ne ")
    .replace(/∞/g, "\\infty ")
    .replace(/π/g, "\\pi ")
    .trim();

  // Balance curly braces
  let depth = 0;
  let balanced = "";
  for (let i = 0; i < s.length; i++) {
    const ch = s[i];
    if (ch === "\\" && i + 1 < s.length) {
      balanced += ch + s[i + 1];
      i++;
      continue;
    }
    if (ch === "{") {
      depth++;
      balanced += ch;
    } else if (ch === "}") {
      if (depth > 0) {
        depth--;
        balanced += ch;
      }
    } else {
      balanced += ch;
    }
  }
  if (depth > 0) balanced += "}".repeat(depth);
  s = balanced;

  // Balance \left / \right
  const leftCount = (s.match(/\\left(?![a-zA-Z])/g) || []).length;
  const rightCount = (s.match(/\\right(?![a-zA-Z])/g) || []).length;
  if (leftCount !== rightCount) {
    s = s.replace(/\\left(?![a-zA-Z])/g, "").replace(/\\right(?![a-zA-Z])/g, "");
  }
  return s;
}

// Matches an unbraced exponent: either a trailing ionic charge (e.g. 2-, 3+, +, - before a
// boundary or chemistry phase tag) or an optional leading sign plus alphanumeric exponent
// (e.g. -x, +2, -14, x, 2) without absorbing binary +/- terms that continue an expression.
const UNBRACED_PLOT_EXPONENT_PATTERN =
  "(?:\\d*[+-](?=$|[\\s,.;:!?)\\]}>\"']|\\((?:aq|s|l|g)\\))|[+-]?[a-zA-Z0-9]+)";
const UNBRACED_PLOT_EXPONENT_RE = new RegExp(`\\^(?!\\{)(${UNBRACED_PLOT_EXPONENT_PATTERN})`, "g");

/**
 * Safely renders plot titles, legends, captions, and point labels for pgfplots/XeLaTeX.
 * Preserves explicit `$...$` / `\(...\)` math spans, upgrades bare LaTeX commands (`\times`,
 * `\dfrac`, `\log_4(x)`, `\left(...\right)^x`) and ASCII equations (`y = -x + 3`, `4^x`,
 * `log_{1/4}(x)`) into real math mode, and single-pass escapes plain text so backslashes can
 * never double-escape into literal `\{}`.
 */
export function escapeTexPlotText(raw: string, opts?: { preferFullMath?: boolean }): string {
  const input = String(raw || "").replace(/[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F]/g, " ").trim();
  if (!input) return "";

  // If this is a short legend/equation label like "y = -x + 3" or "y = 1/(x - 1) - 3" with no prose words
  if (
    opts?.preferFullMath
    && !input.includes("$")
    && /^[a-zA-Z](?:\([a-zA-Z]\))?\s*=\s*[0-9a-zA-Z\s+\-*/^().,\\{}[\]_]+$/.test(input)
    && !/\b(?:on|for|and|with|from|to|axis|shifted|graph|part|step|curve|line|point|vertex|max|min|int)\b/i.test(input)
  ) {
    const mathBody = input
      .replace(/(?<!\\)\blog_\{([^}]+)\}/g, "\\log_{$1}")
      .replace(/(?<!\\)\blog_([a-zA-Z0-9]+)/g, "\\log_{$1}")
      .replace(/(?<!\\)\bln(?=\s*\()/g, "\\ln")
      .replace(/(?<!\\)\b(sin|cos|tan|csc|sec|cot)\b/g, "\\$1")
      .replace(UNBRACED_PLOT_EXPONENT_RE, "^{$1}");
    return `$${sanitizePlotMathSpan(mathBody)}$`;
  }

  // Pass 1: preserve explicit $...$ and \(...\) math spans
  const explicitMathRe = /\\\(([\s\S]+?)\\\)|(?<!\\)\$((?:\\\$|[^$\n])+?)(?<!\\)\$/g;
  let out = "";
  let lastIndex = 0;
  let match: RegExpExecArray | null;
  while ((match = explicitMathRe.exec(input)) !== null) {
    if (match.index > lastIndex) {
      out += renderUnwrappedPlotSegmentToTex(input.slice(lastIndex, match.index));
    }
    const mathSrc = match[1] ?? match[2] ?? "";
    const clean = sanitizePlotMathSpan(mathSrc);
    if (clean) out += `$${clean}$`;
    lastIndex = explicitMathRe.lastIndex;
  }
  if (lastIndex < input.length) {
    out += renderUnwrappedPlotSegmentToTex(input.slice(lastIndex));
  }
  return out;
}

function renderUnwrappedPlotSegmentToTex(segment: string): string {
  if (!segment) return "";

  // Recognize bare LaTeX equations/commands and clean ASCII algebraic tokens that lack $...$
  const tokenRe = new RegExp(
    [
      // Full equation containing a bare LaTeX command (e.g. "y = \left(\dfrac{1}{4}\right)^x", "y = \dfrac{1}{x - 1} - 3", "y = \log_{1/4}(x)", "x = \pi/2")
      "(?:\\b[a-zA-Z](?:\\([a-zA-Z]\\))?\\s*=\\s*[^,;.\n]*\\\\(?:left|d?frac|t?frac|log|ln|sqrt|sin|cos|tan|pi)[^,;.\n]*?(?=\\s+(?:with|and|from|for|showing|where|shifted|on)\\b|[.,;]|$))",
      // Bare LaTeX fraction, log, sqrt, or \left...\right
      `(?:\\\\left\\([^\\n]*?\\\\right\\)(?:\\^\\{[^}]+\\}|\\^${UNBRACED_PLOT_EXPONENT_PATTERN})?)`,
      "(?:\\\\(?:d?frac|t?frac)\\{[^{}]+\\}\\{[^{}]+\\})",
      "(?:\\\\(?:log|ln)(?:_\\{[^}]+\\}|_[a-zA-Z0-9]+)?\\([^)]*\\))",
      "(?:\\\\sqrt\\{[^{}]+\\})",
      // Bare chemistry \ce{...} (preserve cleanly without double-escaping)
      "(?:\\\\ce\\{(?:[^{}]|\\{[^{}]*\\})*\\})",
      // Bare SI quantity \qty{...}{...} / \SI{...}{...} / \si{...}
      "(?:\\\\(?:qty|SI)\\{[^{}]+\\}\\{[^{}]+\\})",
      "(?:\\\\si\\{[^{}]+\\})",
      // Standalone LaTeX math operator / symbol (e.g. \times, \infty, \pi, \ge, \le)
      "(?:\\\\(?:times|cdot|div|pm|mp|le|leq|ge|geq|ne|neq|approx|infty|pi|theta|Delta|delta|to|rightarrow|leftarrow|rightleftharpoons|Rightarrow|cup|cap|in)\\b)",
      // Clean ASCII algebraic tokens (log_{1/4}(x), log_4(x), y = -(x + 3)^3, 4^x, (1/4)^x, x^3)
      "(?:\\blog_\\{[^}]+\\}\\([^)]*\\))",
      "(?:\\blog_[a-zA-Z0-9]+\\([^)]*\\))",
      "(?:(?:\\([^()\\s]+\\)|[a-zA-Z0-9]+)\\^\\{[^}]+\\})",
      `(?:(?:\\([^()\\s]+\\)|[a-zA-Z0-9]+)\\^${UNBRACED_PLOT_EXPONENT_PATTERN})`,
    ].join("|"),
    "g",
  );

  let out = "";
  let last = 0;
  let m: RegExpExecArray | null;
  while ((m = tokenRe.exec(segment)) !== null) {
    if (m.index > last) {
      out += escapeTexPlainSinglePass(segment.slice(last, m.index));
    }
    const tok = m[0];
    if (tok.startsWith("\\ce{")) {
      out += sanitizePlotMathSpan(tok);
      last = tokenRe.lastIndex;
      continue;
    }
    if (tok.startsWith("\\qty{") || tok.startsWith("\\SI{")) {
      const mQty = tok.match(/^\\(?:qty|SI)\{([^{}]+)\}\{([^{}]+)\}$/);
      if (mQty) {
        const prettyNum = mQty[1].trim().replace(/([+-]?\d+(?:\.\d+)?)[eE]([+-]?\d+)/, "$1 \\times 10^{$2}");
        const prettyUnit = formatSiUnitPlain(mQty[2]);
        out += `$${sanitizePlotMathSpan(prettyNum)}$\\,${escapeTexPlainSinglePass(prettyUnit)}`;
        last = tokenRe.lastIndex;
        continue;
      }
    }
    if (tok.startsWith("\\si{")) {
      const mSi = tok.match(/^\\si\{([^{}]+)\}$/);
      if (mSi) {
        out += escapeTexPlainSinglePass(formatSiUnitPlain(mSi[1]));
        last = tokenRe.lastIndex;
        continue;
      }
    }
    const mathFrag = tok
      .replace(/(?<!\\)\blog_\{([^}]+)\}/g, "\\log_{$1}")
      .replace(/(?<!\\)\blog_([a-zA-Z0-9]+)/g, "\\log_{$1}")
      .replace(UNBRACED_PLOT_EXPONENT_RE, "^{$1}");
    out += `$${sanitizePlotMathSpan(mathFrag)}$`;
    last = tokenRe.lastIndex;
  }
  if (last < segment.length) {
    out += escapeTexPlainSinglePass(segment.slice(last));
  }
  return out;
}

const SUPERSCRIPT_MAP: Record<string, string> = {
  "0": "⁰", "1": "¹", "2": "²", "3": "³", "4": "⁴",
  "5": "⁵", "6": "⁶", "7": "⁷", "8": "⁸", "9": "⁹",
  "+": "⁺", "-": "⁻", "(": "⁽", ")": "⁾",
  "x": "ˣ", "n": "ⁿ", "k": "ᵏ", "t": "ᵗ",
};

const SUBSCRIPT_MAP: Record<string, string> = {
  "0": "₀", "1": "₁", "2": "₂", "3": "₃", "4": "₄",
  "5": "₅", "6": "₆", "7": "₇", "8": "₈", "9": "₉",
  "+": "₊", "-": "₋", "(": "₍", ")": "₎",
  "a": "ₐ", "e": "ₑ", "x": "ₓ", "n": "ₙ",
};

function toUnicodeSuper(s: string): string | null {
  let out = "";
  for (const ch of s) {
    if (!(ch in SUPERSCRIPT_MAP)) return null;
    out += SUPERSCRIPT_MAP[ch];
  }
  return out;
}

function toUnicodeSub(s: string): string | null {
  let out = "";
  for (const ch of s) {
    if (!(ch in SUBSCRIPT_MAP)) return null;
    out += SUBSCRIPT_MAP[ch];
  }
  return out;
}

/** Converts plain or siunitx-command unit text into crisp Unicode text for SVG/labels. */
function formatSiUnitPlain(unitRaw: string): string {
  const unitCmds: Record<string, string> = {
    kilo: "k", milli: "m", micro: "µ", nano: "n", pico: "p", centi: "c", deci: "d", mega: "M", giga: "G",
    mol: "mol", mole: "mol", liter: "L", litre: "L", gram: "g", kilogram: "kg",
    meter: "m", metre: "m", second: "s", minute: "min", hour: "h",
    kelvin: "K", celsius: "°C", degreeCelsius: "°C", degree: "°",
    joule: "J", kilojoule: "kJ", calorie: "cal", pascal: "Pa", atm: "atm",
    bar: "bar", torr: "torr", mmHg: "mmHg", molar: "M", hertz: "Hz",
    newton: "N", watt: "W", volt: "V", ampere: "A", coulomb: "C", ohm: "Ω",
    angstrom: "Å", percent: "%",
    per: "/", squared: "²", cubed: "³", cdot: "·",
  };
  return String(unitRaw || "")
    .trim()
    .replace(/\\tothe\{([^{}]+)\}/g, (_m, exp: string) => toUnicodeSuper(exp.trim()) ?? `^${exp.trim()}`)
    .replace(/\\([a-zA-Z]+)/g, (m, cmd: string) => (cmd in unitCmds ? unitCmds[cmd] : m))
    .replace(/\s+/g, " ")
    .replace(/\s*\/\s*/g, "/")
    .replace(/\s*·\s*/g, "·")
    .trim();
}

/** Converts \ce{...} contents into crisp Unicode plain text for SVG plot titles/labels. */
function formatChemPlainText(chemRaw: string): string {
  return String(chemRaw || "")
    .trim()
    .replace(/<=>|<->/g, " ⇌ ")
    .replace(/->(?:\[[^\]]*\])*/g, " → ")
    .replace(/<-(?:\[[^\]]*\])*/g, " ← ")
    .replace(/\\Delta\b/g, "Δ")
    .replace(/\^\{([^{}]+)\}/g, (m, s: string) => toUnicodeSuper(s.trim()) ?? m)
    .replace(/\^([0-9]*[+-])/g, (m, s: string) => toUnicodeSuper(s) ?? m)
    .replace(/_\{([^{}]+)\}/g, (m, s: string) => toUnicodeSub(s.trim()) ?? m)
    .replace(/(?<=[A-Za-z0-9)])[.*](?=\d*[A-Z])/g, "·")
    .replace(/([A-Za-z)])(\d+)/g, (_m, lhs: string, digs: string) => `${lhs}${toUnicodeSub(digs) ?? digs}`)
    .replace(/([A-Za-z0-9₀-₉)])([+-])(?=$|[\s(,;])/g, (_m, lhs: string, chg: string) => `${lhs}${chg === "-" ? "⁻" : "⁺"}`)
    .replace(/\s+/g, " ")
    .trim();
}

/** Formats plain ASCII or inline LaTeX math strings cleanly for SVG plot titles, legends, and point callouts. */
export function formatPrettyPlotText(raw: string): string {
  return String(raw || "")
    .replace(/\\ce\{((?:[^{}]|\{[^{}]*\})*)\}/g, (_m, inner: string) => formatChemPlainText(inner))
    .replace(/\\(?:qty|SI)\{([^{}]+)\}\{([^{}]+)\}/g, (_m, num: string, unit: string) => {
      const fmtNum = num.trim().replace(/([+-]?\d+(?:\.\d+)?)[eE]([+-]?\d+)/, (_e, mant: string, exp: string) => {
        const sup = toUnicodeSuper(exp.replace(/^\+/, "")) ?? `^${exp}`;
        return `${mant} × 10${sup}`;
      });
      return `${fmtNum} ${formatSiUnitPlain(unit)}`.trim();
    })
    .replace(/\\(?:si|unit)\{([^{}]+)\}/g, (_m, unit: string) => formatSiUnitPlain(unit))
    .replace(/\$/g, "")
    .replace(/\\(?:left|right)\b/g, "")
    .replace(/\\(?:d|t)?frac\{([^{}]+)\}\{([^{}]+)\}/g, (_m, n: string, d: string) => {
      const num = n.trim();
      const den = d.trim();
      const wrapN = /[+\-\s]/.test(num) ? `(${num})` : num;
      const wrapD = /[+\-\s]/.test(den) ? `(${den})` : den;
      return `${wrapN}/${wrapD}`;
    })
    .replace(/\\infty\b/g, "∞")
    .replace(/\\pi\b/g, "π")
    .replace(/\\theta\b/g, "θ")
    .replace(/\\Delta\b/g, "Δ")
    .replace(/\\rightleftharpoons\b/g, "⇌")
    .replace(/\\(?:to|rightarrow)\b/g, "→")
    .replace(/\\leftarrow\b/g, "←")
    .replace(/\\ge\b|\\geq\b/g, "≥")
    .replace(/\\le\b|\\leq\b/g, "≤")
    .replace(/\\ne\b|\\neq\b/g, "≠")
    .replace(/\\approx\b/g, "≈")
    .replace(/\\pm\b/g, "±")
    .replace(/\\times\b/g, "×")
    .replace(/\\cdot\b/g, "·")
    .replace(/\\log\b/g, "log")
    .replace(/\\ln\b/g, "ln")
    .replace(/-oo\b/g, "−∞")
    .replace(/\boo\b/g, "∞")
    .replace(/>=/g, "≥")
    .replace(/<=/g, "≤")
    .replace(/!=/g, "≠")
    .replace(/\blog_\{([^}]+)\}/g, (_m, base: string) => {
      const sub = toUnicodeSub(base.trim());
      return sub ? `log${sub}` : `log_(${base.trim()})`;
    })
    .replace(/\blog_([0-9a-zA-Z]+)/g, (_m, base: string) => {
      const sub = toUnicodeSub(base);
      return sub ? `log${sub}` : `log_${base}`;
    })
    .replace(/\^\{([^}]+)\}/g, (m, exp: string) => toUnicodeSuper(exp.trim()) ?? m)
    .replace(/\^(\(-?[0-9a-zA-Z]+\)|-?[0-9]+|[xntk])\b/g, (m, exp: string) => toUnicodeSuper(exp) ?? m)
    .replace(/(\s)-(\s)/g, "$1−$2")
    .replace(/\(-/g, "(−")
    .replace(/,\s*-/g, ", −")
    .replace(/^-/g, "−");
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
  let xMin = typeof spec.xMin === "number" && Number.isFinite(spec.xMin) ? spec.xMin : -6;
  let xMax = typeof spec.xMax === "number" && Number.isFinite(spec.xMax) ? spec.xMax : 6;
  if (xMax <= xMin) {
    xMin = -6;
    xMax = 6;
  }

  if (spec.kind === "number_line") {
    return { xMin, xMax, yMin: -1, yMax: 1 };
  }
  if (spec.kind === "unit_circle") {
    return { xMin: -1.45, xMax: 1.45, yMin: -1.45, yMax: 1.45 };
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
    for (const seg of spec.segments || []) {
      if (Number.isFinite(seg.y1)) { lo = Math.min(lo, seg.y1); hi = Math.max(hi, seg.y1); }
      if (Number.isFinite(seg.y2)) { lo = Math.min(lo, seg.y2); hi = Math.max(hi, seg.y2); }
    }
    for (const poly of spec.polygons || []) {
      for (const v of poly.vertices || []) {
        if (Number.isFinite(v.y)) { lo = Math.min(lo, v.y); hi = Math.max(hi, v.y); }
      }
    }
    for (const pc of spec.parametricCurves || []) {
      const fy = compileSafeMathFunction(pc.yExpr);
      if (!fy || !Number.isFinite(pc.tMin) || !Number.isFinite(pc.tMax) || pc.tMax <= pc.tMin) continue;
      for (let i = 0; i <= 80; i++) {
        const y = fy(pc.tMin + ((pc.tMax - pc.tMin) * i) / 80);
        if (Number.isFinite(y) && Math.abs(y) < 1e6) {
          lo = Math.min(lo, y);
          hi = Math.max(hi, y);
        }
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

function sampleParametricSegments(
  fx: (t: number) => number,
  fy: (t: number) => number,
  tMin: number,
  tMax: number,
  xMin: number,
  xMax: number,
  yMin: number,
  yMax: number,
  samples = 240,
): Array<Array<{ x: number; y: number }>> {
  const xSpan = Math.max(1e-6, xMax - xMin);
  const ySpan = Math.max(1e-6, yMax - yMin);
  const xLo = xMin - xSpan * 0.65;
  const xHi = xMax + xSpan * 0.65;
  const yLo = yMin - ySpan * 0.65;
  const yHi = yMax + ySpan * 0.65;
  const maxStep = Math.hypot(xSpan, ySpan) * 0.65;

  const segments: Array<Array<{ x: number; y: number }>> = [];
  let current: Array<{ x: number; y: number }> = [];
  for (let i = 0; i <= samples; i++) {
    const t = tMin + ((tMax - tMin) * i) / samples;
    const x = fx(t);
    const y = fy(t);
    if (!Number.isFinite(x) || !Number.isFinite(y) || x < xLo || x > xHi || y < yLo || y > yHi) {
      if (current.length >= 2) segments.push(current);
      current = [];
      continue;
    }
    if (current.length > 0) {
      const prev = current[current.length - 1];
      if (Math.hypot(x - prev.x, y - prev.y) > maxStep) {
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

function sampleShadedBetweenPolygon(
  topFn: (x: number) => number,
  bottomFn: (x: number) => number,
  xMin: number,
  xMax: number,
  yMin: number,
  yMax: number,
  samples = 110,
): Array<{ x: number; y: number }> {
  const clampY = (y: number) => Math.max(yMin, Math.min(yMax, y));
  const topPts: Array<{ x: number; y: number }> = [];
  const botPts: Array<{ x: number; y: number }> = [];
  for (let i = 0; i <= samples; i++) {
    const x = xMin + ((xMax - xMin) * i) / samples;
    const yt = topFn(x);
    const yb = bottomFn(x);
    if (!Number.isFinite(yt) || !Number.isFinite(yb)) continue;
    topPts.push({ x, y: clampY(yt) });
    botPts.push({ x, y: clampY(yb) });
  }
  if (topPts.length < 2) return [];
  return [...topPts, ...botPts.reverse()];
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
  if (spec.kind === "polar") {
    return renderPolarSvg(spec, palette);
  }
  if (spec.kind === "train_track") {
    return renderTrainTrackSvg(spec, palette);
  }
  if (spec.kind === "orbital_diagram") {
    return renderOrbitalDiagramSvg(spec, palette);
  }
  if (spec.kind === "lewis_vsepr") {
    return renderLewisVseprSvg(spec, palette);
  }
  if (spec.kind === "reaction_energy") {
    return renderReactionEnergySvg(spec, palette);
  }
  if (spec.kind === "protocol_flow") {
    return renderProtocolFlowSvg(spec, palette);
  }
  if (spec.kind === "organic_structure") {
    const orgSpec: OrganicStructureSpec = {
      ...(spec.organicStructure || {}),
      title: spec.organicStructure?.title ?? spec.title,
      caption: spec.organicStructure?.caption ?? spec.caption,
    };
    return renderOrganicStructureSvg(orgSpec, {
      theme: "light",
      accentHex: palette.accentHex,
    });
  }
  const bounds = resolvePlotBounds(spec);
  if (spec.kind === "number_line") {
    return renderNumberLineSvg(spec, bounds.xMin, bounds.xMax, palette);
  }
  if (spec.kind === "unit_circle") {
    return renderUnitCircleSvg(spec, palette);
  }
  if (spec.kind === "geometry") {
    return renderGeometrySvg(spec, bounds, palette);
  }

  const width = 640;
  const padL = 62;
  const padR = 26;
  const plotW = width - padL - padR;
  const plotH = 304;
  const padB = 50;
  const curveColors = [palette.accentHex, palette.secondaryHex, "#4F46E5", "#0F766E", "#BE123C"];

  // Pre-compute wrapped legend rows ABOVE the plot frame (below the title) so title and legend NEVER collide!
  const rawLegendEntries: Array<{ label: string; color: string }> = [];
  (spec.curves || []).forEach((curve, idx) => {
    if (!compileSafeMathFunction(curve.expr)) return;
    if (curve.label) {
      rawLegendEntries.push({
        label: formatPrettyPlotText(curve.label),
        color: safeHex(curve.color, curveColors[idx % curveColors.length]),
      });
    }
  });
  (spec.parametricCurves || []).forEach((pc, idx) => {
    if (!compileSafeMathFunction(pc.xExpr) || !compileSafeMathFunction(pc.yExpr)) return;
    if (pc.label) {
      const colIdx = (spec.curves?.length || 0) + idx;
      rawLegendEntries.push({
        label: formatPrettyPlotText(pc.label),
        color: safeHex(pc.color, curveColors[colIdx % curveColors.length]),
      });
    }
  });

  const legendRows: Array<Array<{ label: string; color: string; x: number; width: number }>> = [];
  if (rawLegendEntries.length > 0) {
    let currentRow: Array<{ label: string; color: string; x: number; width: number }> = [];
    let cursorX = padL;
    for (const entry of rawLegendEntries) {
      const displayLabel = entry.label.length > 34 ? `${entry.label.slice(0, 33)}…` : entry.label;
      const itemWidth = Math.ceil(displayLabel.length * 6.4 + 28);
      if (currentRow.length > 0 && cursorX + itemWidth > padL + plotW) {
        legendRows.push(currentRow);
        currentRow = [];
        cursorX = padL;
      }
      currentRow.push({ label: displayLabel, color: entry.color, x: cursorX, width: itemWidth });
      cursorX += itemWidth + 12;
    }
    if (currentRow.length > 0) legendRows.push(currentRow);
  }

  const padT = legendRows.length === 0 ? 40 : 42 + legendRows.length * 19;
  const height = padT + plotH + padB;
  const clipId = `plot-clip-${Math.abs(hashString(`${spec.title}:${bounds.xMin}:${bounds.xMax}:${padT}`)).toString(36)}`;

  const toX = (x: number) => padL + ((x - bounds.xMin) / (bounds.xMax - bounds.xMin)) * plotW;
  const toY = (y: number) => padT + ((bounds.yMax - y) / (bounds.yMax - bounds.yMin)) * plotH;

  const xTicks = buildTicks(bounds.xMin, bounds.xMax, Boolean(spec.piTicksX));
  const yTicks = buildTicks(bounds.yMin, bounds.yMax, false);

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
  const hasZeroXAxis = bounds.yMin <= 0 && bounds.yMax >= 0;
  const hasZeroYAxis = bounds.xMin <= 0 && bounds.xMax >= 0;
  const axisXZero = hasZeroXAxis ? toY(0) : padT + plotH;
  const axisYZero = hasZeroYAxis ? toX(0) : padL;
  parts.push(`<line x1="${padL}" y1="${axisXZero.toFixed(1)}" x2="${padL + plotW}" y2="${axisXZero.toFixed(1)}" stroke="${palette.inkHex}" stroke-width="1.5"/>`);
  parts.push(`<line x1="${axisYZero.toFixed(1)}" y1="${padT}" x2="${axisYZero.toFixed(1)}" y2="${padT + plotH}" stroke="${palette.inkHex}" stroke-width="1.5"/>`);
  parts.push(`<rect x="${padL}" y="${padT}" width="${plotW}" height="${plotH}" fill="none" stroke="${palette.borderHex}" stroke-width="1"/>`);

  // Clipped data layer
  const sampledPixelPoints: Array<{ x: number; y: number }> = [];
  const placedBoxes: Array<{ x1: number; y1: number; x2: number; y2: number }> = [];
  parts.push(`<g clip-path="url(#${clipId})">`);

  // Guide lines (axes of symmetry & asymptotes)
  for (const vl of spec.verticalLines || []) {
    if (!Number.isFinite(vl.value)) continue;
    const px = toX(vl.value);
    const col = safeHex(vl.color, palette.mutedHex);
    parts.push(`<line x1="${px.toFixed(1)}" y1="${padT}" x2="${px.toFixed(1)}" y2="${padT + plotH}" stroke="${col}" stroke-width="1.4"${strokeDashArray(vl.style || "dashed")}/>`);
    if (vl.label) {
      const text = formatPrettyPlotText(vl.label);
      const tw = Math.ceil(text.length * 6.3 + 8);
      const placeLeft = px + 6 + tw > padL + plotW - 4;
      const bx = placeLeft ? Math.max(padL + 4, px - 6 - tw) : px + 5;
      const by = padT + 6;
      placedBoxes.push({ x1: bx, y1: by, x2: bx + tw, y2: by + 16 });
      parts.push(`<rect x="${bx.toFixed(1)}" y="${by.toFixed(1)}" width="${tw}" height="16" rx="3" fill="${palette.canvasHex}" fill-opacity="0.9"/>`);
      parts.push(`<text x="${(bx + 4).toFixed(1)}" y="${(by + 12).toFixed(1)}" font-size="10.5" font-weight="650" fill="${col}">${escapeXml(text)}</text>`);
    }
  }
  for (const hl of spec.horizontalLines || []) {
    if (!Number.isFinite(hl.value)) continue;
    const py = toY(hl.value);
    const col = safeHex(hl.color, palette.mutedHex);
    parts.push(`<line x1="${padL}" y1="${py.toFixed(1)}" x2="${padL + plotW}" y2="${py.toFixed(1)}" stroke="${col}" stroke-width="1.4"${strokeDashArray(hl.style || "dashed")}/>`);
    if (hl.label) {
      const text = formatPrettyPlotText(hl.label);
      const tw = Math.ceil(text.length * 6.3 + 8);
      const bx = padL + 6;
      const by = py - 20 >= padT + 4 ? py - 20 : Math.min(padT + plotH - 20, py + 4);
      placedBoxes.push({ x1: bx, y1: by, x2: bx + tw, y2: by + 16 });
      parts.push(`<rect x="${bx.toFixed(1)}" y="${by.toFixed(1)}" width="${tw}" height="16" rx="3" fill="${palette.canvasHex}" fill-opacity="0.9"/>`);
      parts.push(`<text x="${(bx + 4).toFixed(1)}" y="${(by + 12).toFixed(1)}" font-size="10.5" font-weight="650" fill="${col}">${escapeXml(text)}</text>`);
    }
  }

  // Shaded regions between two curves (rendered behind curves so strokes remain sharp)
  (spec.shadedRegions || []).forEach((reg, idx) => {
    const topFn = compileSafeMathFunction(reg.topExpr);
    const botFn = compileSafeMathFunction(reg.bottomExpr);
    if (!topFn || !botFn || !Number.isFinite(reg.xMin) || !Number.isFinite(reg.xMax) || reg.xMax <= reg.xMin) return;
    const poly = sampleShadedBetweenPolygon(
      topFn,
      botFn,
      Math.max(bounds.xMin, reg.xMin),
      Math.min(bounds.xMax, reg.xMax),
      bounds.yMin,
      bounds.yMax,
      140,
    );
    if (poly.length < 3) return;
    const fillCol = safeHex(reg.color, curveColors[idx % curveColors.length]);
    const pts = poly.map(p => `${toX(p.x).toFixed(1)},${toY(p.y).toFixed(1)}`).join(" ");
    parts.push(`<polygon points="${pts}" fill="${fillCol}" fill-opacity="0.18"/>`);
    if (reg.label) {
      const midX = (Math.max(bounds.xMin, reg.xMin) + Math.min(bounds.xMax, reg.xMax)) / 2;
      const yt = topFn(midX);
      const yb = botFn(midX);
      if (Number.isFinite(yt) && Number.isFinite(yb)) {
        const ly = toY((yt + yb) / 2);
        const lx = toX(midX);
        const text = formatPrettyPlotText(reg.label);
        const tw = Math.ceil(text.length * 6.2 + 10);
        parts.push(`<rect x="${(lx - tw / 2).toFixed(1)}" y="${(ly - 8).toFixed(1)}" width="${tw}" height="16" rx="4" fill="${palette.canvasHex}" fill-opacity="0.88"/>`);
        parts.push(`<text x="${lx.toFixed(1)}" y="${(ly + 3.5).toFixed(1)}" text-anchor="middle" font-size="10.5" font-weight="700" fill="${fillCol}">${escapeXml(text)}</text>`);
      }
    }
  });

  // Curves + optional shading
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
        .map((p, k) => {
          const sx = toX(p.x);
          const sy = toY(p.y);
          if (k % 4 === 0 && sy >= padT && sy <= padT + plotH) {
            sampledPixelPoints.push({ x: sx, y: sy });
          }
          return `${k === 0 ? "M" : "L"}${sx.toFixed(1)},${sy.toFixed(1)}`;
        })
        .join(" ");
      parts.push(`<path d="${d}" fill="none" stroke="${color}" stroke-width="2.5" stroke-linecap="round" stroke-linejoin="round"${strokeDashArray(curve.style)}/>`);
    }
  });

  // Parametric / Conic curves (x(t), y(t))
  (spec.parametricCurves || []).forEach((pc, idx) => {
    const fx = compileSafeMathFunction(pc.xExpr);
    const fy = compileSafeMathFunction(pc.yExpr);
    if (!fx || !fy || !Number.isFinite(pc.tMin) || !Number.isFinite(pc.tMax) || pc.tMax <= pc.tMin) return;
    const colIdx = (spec.curves?.length || 0) + idx;
    const color = safeHex(pc.color, curveColors[colIdx % curveColors.length]);
    const segments = sampleParametricSegments(fx, fy, pc.tMin, pc.tMax, bounds.xMin, bounds.xMax, bounds.yMin, bounds.yMax, 260);
    for (const seg of segments) {
      const d = seg
        .map((p, k) => {
          const sx = toX(p.x);
          const sy = toY(p.y);
          if (k % 4 === 0 && sx >= padL && sx <= padL + plotW && sy >= padT && sy <= padT + plotH) {
            sampledPixelPoints.push({ x: sx, y: sy });
          }
          return `${k === 0 ? "M" : "L"}${sx.toFixed(1)},${sy.toFixed(1)}`;
        })
        .join(" ");
      parts.push(`<path d="${d}" fill="none" stroke="${color}" stroke-width="2.5" stroke-linecap="round" stroke-linejoin="round"${strokeDashArray(pc.style)}/>`);
    }
  });

  parts.push(`</g>`);

  // Collect all visible key points first so labels avoid colliding with any dot
  const visiblePoints = (spec.points || [])
    .filter(pt =>
      Number.isFinite(pt.x) && Number.isFinite(pt.y)
      && pt.x >= bounds.xMin - 1e-6 && pt.x <= bounds.xMax + 1e-6
      && pt.y >= bounds.yMin - 1e-6 && pt.y <= bounds.yMax + 1e-6,
    )
    .map(pt => ({ pt, px: toX(pt.x), py: toY(pt.y) }));

  // Draw dots first, then collision-avoidant pill-backed labels on top
  for (const { pt, px, py } of visiblePoints) {
    const col = safeHex(pt.color, palette.inkHex);
    if (pt.style === "open") {
      parts.push(`<circle cx="${px.toFixed(1)}" cy="${py.toFixed(1)}" r="4.8" fill="${palette.canvasHex}" stroke="${col}" stroke-width="2.2"/>`);
    } else {
      parts.push(`<circle cx="${px.toFixed(1)}" cy="${py.toFixed(1)}" r="4.6" fill="${col}" stroke="${palette.canvasHex}" stroke-width="1.5"/>`);
    }
  }

  const allAnchors: PlotLabelAnchor[] = [
    "above_right", "above_left", "below_right", "below_left",
    "above", "below", "right", "left",
  ];
  for (const { pt, px, py } of visiblePoints) {
    if (!pt.label) continue;
    const text = formatPrettyPlotText(pt.label);
    const boxW = Math.max(26, Math.ceil(text.length * 6.7 + 10));
    const boxH = 17;

    const orderedAnchors = pt.anchor
      ? [pt.anchor, ...allAnchors.filter(a => a !== pt.anchor)]
      : allAnchors;

    let bestChoice = { bx: px + 8, by: py - boxH - 6, score: Number.POSITIVE_INFINITY };
    for (let rank = 0; rank < orderedAnchors.length; rank++) {
      const anchor = orderedAnchors[rank];
      const { bx, by } = computeLabelBoxForAnchor(anchor, px, py, boxW, boxH);
      const box = { x1: bx, y1: by, x2: bx + boxW, y2: by + boxH };

      let score = rank * 1.2; // mild preference for preferred anchor
      // Penalize clipping outside plot bounds heavily
      if (box.x1 < padL + 4) score += 200 + (padL + 4 - box.x1) * 4;
      if (box.x2 > padL + plotW - 4) score += 200 + (box.x2 - (padL + plotW - 4)) * 4;
      if (box.y1 < padT + 4) score += 200 + (padT + 4 - box.y1) * 4;
      if (box.y2 > padT + plotH - 4) score += 200 + (box.y2 - (padT + plotH - 4)) * 4;

      // Penalize overlap with already-placed labels heavily
      for (const prev of placedBoxes) {
        const ox = Math.max(0, Math.min(box.x2 + 3, prev.x2 + 3) - Math.max(box.x1 - 3, prev.x1 - 3));
        const oy = Math.max(0, Math.min(box.y2 + 2, prev.y2 + 2) - Math.max(box.y1 - 2, prev.y1 - 2));
        if (ox > 0 && oy > 0) score += 160 + ox * oy * 0.25;
      }

      // Penalize covering any plotted point dot
      for (const other of visiblePoints) {
        if (other.px >= box.x1 - 7 && other.px <= box.x2 + 7 && other.py >= box.y1 - 7 && other.py <= box.y2 + 7) {
          score += 90;
        }
      }

      // Penalize crossing primary axes or sampled curve points
      if (hasZeroXAxis && axisXZero >= box.y1 - 2 && axisXZero <= box.y2 + 2) score += 18;
      if (hasZeroYAxis && axisYZero >= box.x1 - 2 && axisYZero <= box.x2 + 2) score += 18;
      let curveHits = 0;
      for (const sp of sampledPixelPoints) {
        if (sp.x >= box.x1 - 2 && sp.x <= box.x2 + 2 && sp.y >= box.y1 - 2 && sp.y <= box.y2 + 2) {
          curveHits++;
          if (curveHits >= 6) break;
        }
      }
      score += curveHits * 14;

      if (score < bestChoice.score) {
        bestChoice = { bx, by, score };
      }
    }

    const clampedBx = Math.max(padL + 3, Math.min(padL + plotW - boxW - 3, bestChoice.bx));
    const clampedBy = Math.max(padT + 3, Math.min(padT + plotH - boxH - 3, bestChoice.by));
    placedBoxes.push({ x1: clampedBx, y1: clampedBy, x2: clampedBx + boxW, y2: clampedBy + boxH });

    parts.push(
      `<rect x="${clampedBx.toFixed(1)}" y="${clampedBy.toFixed(1)}" width="${boxW}" height="${boxH}" rx="4" fill="${palette.canvasHex}" fill-opacity="0.92" stroke="${palette.borderHex}" stroke-opacity="0.55" stroke-width="0.6"/>`,
    );
    parts.push(
      `<text x="${(clampedBx + boxW / 2).toFixed(1)}" y="${(clampedBy + 12.2).toFixed(1)}" text-anchor="middle" font-size="11" font-weight="700" fill="${palette.inkHex}">${escapeXml(text)}</text>`,
    );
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

  // Title (Row 1) — dedicated row, never overlaps legend!
  const prettyTitle = formatPrettyPlotText(spec.title);
  parts.push(`<text x="${padL}" y="24" font-size="13" font-weight="750" fill="${palette.inkHex}">${escapeXml(prettyTitle)}</text>`);

  // Legend (Rows 2+) — left-aligned below title, multi-row wrapped with zero overlap or right-edge clip
  legendRows.forEach((row, rowIdx) => {
    const ly = 44 + rowIdx * 19;
    for (const item of row) {
      parts.push(`<line x1="${item.x.toFixed(1)}" y1="${(ly - 3.5).toFixed(1)}" x2="${(item.x + 15).toFixed(1)}" y2="${(ly - 3.5).toFixed(1)}" stroke="${item.color}" stroke-width="2.6" stroke-linecap="round"/>`);
      parts.push(`<text x="${(item.x + 20).toFixed(1)}" y="${ly.toFixed(1)}" font-size="10.5" font-weight="600" fill="${palette.inkHex}">${escapeXml(item.label)}</text>`);
    }
  });

  if (spec.xLabel) {
    parts.push(`<text x="${(padL + plotW / 2).toFixed(1)}" y="${height - 10}" text-anchor="middle" font-size="11.5" font-weight="600" fill="${palette.inkHex}">${escapeXml(formatPrettyPlotText(spec.xLabel))}</text>`);
  }
  if (spec.yLabel) {
    parts.push(`<text x="16" y="${(padT + plotH / 2).toFixed(1)}" text-anchor="middle" font-size="11.5" font-weight="600" fill="${palette.inkHex}" transform="rotate(-90 16 ${(padT + plotH / 2).toFixed(1)})">${escapeXml(formatPrettyPlotText(spec.yLabel))}</text>`);
  }

  parts.push(`</svg>`);
  return parts.join("");
}

function computeLabelBoxForAnchor(
  anchor: PlotLabelAnchor,
  px: number,
  py: number,
  boxW: number,
  boxH: number,
): { bx: number; by: number } {
  const gap = 9;
  switch (anchor) {
    case "above": return { bx: px - boxW / 2, by: py - boxH - gap };
    case "below": return { bx: px - boxW / 2, by: py + gap };
    case "left": return { bx: px - boxW - gap, by: py - boxH / 2 };
    case "right": return { bx: px + gap, by: py - boxH / 2 };
    case "above_left": return { bx: px - boxW - 7, by: py - boxH - 7 };
    case "below_left": return { bx: px - boxW - 7, by: py + 7 };
    case "below_right": return { bx: px + 7, by: py + 7 };
    case "above_right":
    default:
      return { bx: px + 7, by: py - boxH - 7 };
  }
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

function renderUnitCircleSvg(spec: TutorialPlotSpec, palette: TutorialPalette): string {
  const size = 420;
  const cx = 210;
  const cy = 224;
  const r = 132;
  const parts: string[] = [
    `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ${size} ${size + 28}" width="100%" role="img" aria-label="${escapeXml(spec.title)}" style="display:block;max-width:440px;margin:0 auto;font-family:-apple-system,BlinkMacSystemFont,'SF Pro Text','Inter',sans-serif;">`,
    `<rect x="0" y="0" width="${size}" height="${size + 28}" rx="10" fill="${palette.canvasHex}" stroke="${palette.borderHex}" stroke-width="1"/>`,
    `<text x="${cx}" y="26" text-anchor="middle" font-size="13" font-weight="750" fill="${palette.inkHex}">${escapeXml(formatPrettyPlotText(spec.title))}</text>`,
    `<line x1="${cx - r - 38}" y1="${cy}" x2="${cx + r + 38}" y2="${cy}" stroke="${palette.inkHex}" stroke-width="1.3"/>`,
    `<line x1="${cx}" y1="${cy - r - 38}" x2="${cx}" y2="${cy + r + 38}" stroke="${palette.inkHex}" stroke-width="1.3"/>`,
    `<circle cx="${cx}" cy="${cy}" r="${r}" fill="#FAFCFC" stroke="${palette.accentHex}" stroke-width="2.2"/>`,
    `<text x="${cx + r + 42}" y="${cy + 4}" font-size="11" font-weight="700" fill="${palette.inkHex}">x</text>`,
    `<text x="${cx + 6}" y="${cy - r - 32}" font-size="11" font-weight="700" fill="${palette.inkHex}">y</text>`,
  ];

  const angles = (spec.unitAngles && spec.unitAngles.length > 0)
    ? spec.unitAngles
    : [
        { deg: 0, label: "0", coordLabel: "(1, 0)" },
        { deg: 90, label: "π/2", coordLabel: "(0, 1)" },
        { deg: 180, label: "π", coordLabel: "(-1, 0)" },
        { deg: 270, label: "3π/2", coordLabel: "(0, -1)" },
      ];

  for (const ang of angles) {
    const rad = (ang.deg * Math.PI) / 180;
    const px = cx + r * Math.cos(rad);
    const py = cy - r * Math.sin(rad);
    const col = ang.highlight ? palette.secondaryHex : palette.accentHex;

    if (ang.showReferenceTriangle) {
      parts.push(`<polygon points="${cx},${cy} ${px.toFixed(1)},${cy} ${px.toFixed(1)},${py.toFixed(1)}" fill="${col}" fill-opacity="0.14" stroke="${col}" stroke-width="1.3" stroke-dasharray="4,3"/>`);
    }
    parts.push(`<line x1="${cx}" y1="${cy}" x2="${px.toFixed(1)}" y2="${py.toFixed(1)}" stroke="${col}" stroke-width="${ang.highlight ? "2.4" : "1.5"}"/>`);
    parts.push(`<circle cx="${px.toFixed(1)}" cy="${py.toFixed(1)}" r="4.6" fill="${col}" stroke="${palette.canvasHex}" stroke-width="1.4"/>`);

    const labelDist = r + 24;
    const lx = cx + labelDist * Math.cos(rad);
    const ly = cy - labelDist * Math.sin(rad);
    const textAnchor = Math.cos(rad) > 0.25 ? "start" : Math.cos(rad) < -0.25 ? "end" : "middle";
    const text = [ang.label, ang.coordLabel].filter(Boolean).map(t => formatPrettyPlotText(t!)).join(" ");
    if (text) {
      parts.push(`<text x="${lx.toFixed(1)}" y="${(ly + 3.5).toFixed(1)}" text-anchor="${textAnchor}" font-size="10.5" font-weight="700" fill="${ang.highlight ? palette.secondaryHex : palette.inkHex}">${escapeXml(text)}</text>`);
    }
  }

  parts.push(`</svg>`);
  return parts.join("");
}

function renderGeometrySvg(
  spec: TutorialPlotSpec,
  bounds: { xMin: number; xMax: number; yMin: number; yMax: number },
  palette: TutorialPalette,
): string {
  const width = 560;
  const height = 340;
  const padL = 44;
  const padR = 44;
  const padT = 44;
  const padB = 34;
  const plotW = width - padL - padR;
  const plotH = height - padT - padB;
  const spanX = Math.max(1e-6, bounds.xMax - bounds.xMin);
  const spanY = Math.max(1e-6, bounds.yMax - bounds.yMin);
  const scale = Math.min(plotW / spanX, plotH / spanY);
  const offX = padL + (plotW - spanX * scale) / 2;
  const offY = padT + (plotH - spanY * scale) / 2;
  const toX = (x: number) => offX + (x - bounds.xMin) * scale;
  const toY = (y: number) => offY + (bounds.yMax - y) * scale;
  const arrowId = `geo-arrow-${Math.abs(hashString(spec.title)).toString(36)}`;

  const parts: string[] = [
    `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ${width} ${height}" width="100%" role="img" aria-label="${escapeXml(spec.title)}" style="display:block;max-width:560px;margin:0 auto;font-family:-apple-system,BlinkMacSystemFont,'SF Pro Text','Inter',sans-serif;">`,
    `<defs><marker id="${arrowId}" viewBox="0 0 10 10" refX="8.5" refY="5" markerWidth="6.5" markerHeight="6.5" orient="auto-start-reverse"><path d="M 0 1.5 L 10 5 L 0 8.5 z" fill="${palette.accentHex}"/></marker></defs>`,
    `<rect x="0" y="0" width="${width}" height="${height}" rx="10" fill="${palette.canvasHex}" stroke="${palette.borderHex}" stroke-width="1"/>`,
    `<text x="${width / 2}" y="25" text-anchor="middle" font-size="13" font-weight="750" fill="${palette.inkHex}">${escapeXml(formatPrettyPlotText(spec.title))}</text>`,
  ];

  // Polygons (filled triangles / shapes)
  for (const poly of spec.polygons || []) {
    if (!poly.vertices || poly.vertices.length < 3) continue;
    const pts = poly.vertices.map(v => `${toX(v.x).toFixed(1)},${toY(v.y).toFixed(1)}`).join(" ");
    const fill = safeHex(poly.fill, palette.paleHex);
    const stroke = safeHex(poly.stroke, palette.inkHex);
    parts.push(`<polygon points="${pts}" fill="${fill}" fill-opacity="0.55" stroke="${stroke}" stroke-width="2" stroke-linejoin="round"/>`);
  }

  // Angle arcs & right-angle squares
  for (const a of spec.angles || []) {
    const vx = toX(a.vx);
    const vy = toY(a.vy);
    const u1x = toX(a.p1x) - vx;
    const u1y = toY(a.p1y) - vy;
    const u2x = toX(a.p2x) - vx;
    const u2y = toY(a.p2y) - vy;
    const len1 = Math.hypot(u1x, u1y) || 1;
    const len2 = Math.hypot(u2x, u2y) || 1;
    const n1x = u1x / len1;
    const n1y = u1y / len1;
    const n2x = u2x / len2;
    const n2y = u2y / len2;
    if (a.rightAngle) {
      const s = 12;
      const c1x = vx + n1x * s;
      const c1y = vy + n1y * s;
      const c2x = vx + (n1x + n2x) * s;
      const c2y = vy + (n1y + n2y) * s;
      const c3x = vx + n2x * s;
      const c3y = vy + n2y * s;
      parts.push(`<polyline points="${c1x.toFixed(1)},${c1y.toFixed(1)} ${c2x.toFixed(1)},${c2y.toFixed(1)} ${c3x.toFixed(1)},${c3y.toFixed(1)}" fill="none" stroke="${palette.secondaryHex}" stroke-width="1.6"/>`);
    } else {
      const rArc = 20;
      const sx = vx + n1x * rArc;
      const sy = vy + n1y * rArc;
      const ex = vx + n2x * rArc;
      const ey = vy + n2y * rArc;
      const cross = n1x * n2y - n1y * n2x;
      const sweep = cross >= 0 ? 1 : 0;
      parts.push(`<path d="M ${sx.toFixed(1)} ${sy.toFixed(1)} A ${rArc} ${rArc} 0 0 ${sweep} ${ex.toFixed(1)} ${ey.toFixed(1)}" fill="none" stroke="${palette.secondaryHex}" stroke-width="1.8"/>`);
    }
    if (a.label) {
      const bx = n1x + n2x;
      const by = n1y + n2y;
      const bLen = Math.hypot(bx, by) || 1;
      const lx = vx + (bx / bLen) * 31;
      const ly = vy + (by / bLen) * 31;
      parts.push(`<text x="${lx.toFixed(1)}" y="${(ly + 3.5).toFixed(1)}" text-anchor="middle" font-size="11" font-weight="700" fill="${palette.secondaryHex}">${escapeXml(formatPrettyPlotText(a.label))}</text>`);
    }
  }

  // Segments and vectors
  for (const seg of spec.segments || []) {
    const x1 = toX(seg.x1);
    const y1 = toY(seg.y1);
    const x2 = toX(seg.x2);
    const y2 = toY(seg.y2);
    const col = safeHex(seg.color, seg.arrow && seg.arrow !== "none" ? palette.accentHex : palette.inkHex);
    const markerEnd = seg.arrow === "end" || seg.arrow === "both" ? ` marker-end="url(#${arrowId})"` : "";
    const markerStart = seg.arrow === "both" ? ` marker-start="url(#${arrowId})"` : "";
    parts.push(`<line x1="${x1.toFixed(1)}" y1="${y1.toFixed(1)}" x2="${x2.toFixed(1)}" y2="${y2.toFixed(1)}" stroke="${col}" stroke-width="2.3"${strokeDashArray(seg.style)}${markerStart}${markerEnd}/>`);
    if (seg.label) {
      const mx = (x1 + x2) / 2;
      const my = (y1 + y2) / 2;
      const dx = x2 - x1;
      const dy = y2 - y1;
      const len = Math.hypot(dx, dy) || 1;
      const nx = -dy / len;
      const ny = dx / len;
      const lx = mx + nx * 13;
      const ly = my + ny * 13;
      const txt = formatPrettyPlotText(seg.label);
      const tw = Math.ceil(txt.length * 6.4 + 10);
      parts.push(`<rect x="${(lx - tw / 2).toFixed(1)}" y="${(ly - 8.5).toFixed(1)}" width="${tw}" height="17" rx="4" fill="${palette.canvasHex}" fill-opacity="0.9"/>`);
      parts.push(`<text x="${lx.toFixed(1)}" y="${(ly + 3.5).toFixed(1)}" text-anchor="middle" font-size="11" font-weight="700" fill="${col}">${escapeXml(txt)}</text>`);
    }
  }

  // Labeled vertices / points
  for (const pt of spec.points || []) {
    const px = toX(pt.x);
    const py = toY(pt.y);
    const col = safeHex(pt.color, palette.inkHex);
    parts.push(`<circle cx="${px.toFixed(1)}" cy="${py.toFixed(1)}" r="4.2" fill="${col}" stroke="${palette.canvasHex}" stroke-width="1.3"/>`);
    if (pt.label) {
      const { bx, by } = computeLabelBoxForAnchor(pt.anchor || "above_right", px, py, 24, 15);
      parts.push(`<text x="${(bx + 12).toFixed(1)}" y="${(by + 11).toFixed(1)}" text-anchor="middle" font-size="11" font-weight="750" fill="${col}">${escapeXml(formatPrettyPlotText(pt.label))}</text>`);
    }
  }

  // Optional N/E/S/W compass bearing rose in top-right corner (MATH 26 bearings & navigation)
  if (spec.compassBearings) {
    const cx = width - 44;
    const cy = 62;
    const cr = 18;
    parts.push(`<circle cx="${cx}" cy="${cy}" r="${cr}" fill="${palette.canvasHex}" fill-opacity="0.92" stroke="${palette.borderHex}" stroke-width="1.1"/>`);
    parts.push(`<line x1="${cx}" y1="${cy - cr + 3}" x2="${cx}" y2="${cy + cr - 3}" stroke="${palette.mutedHex}" stroke-width="1"/>`);
    parts.push(`<line x1="${cx - cr + 3}" y1="${cy}" x2="${cx + cr - 3}" y2="${cy}" stroke="${palette.mutedHex}" stroke-width="1"/>`);
    parts.push(`<polygon points="${cx},${cy - cr + 2} ${cx - 3.6},${cy - 2} ${cx + 3.6},${cy - 2}" fill="${palette.accentHex}"/>`);
    parts.push(`<text x="${cx}" y="${cy - cr - 3}" text-anchor="middle" font-size="8.5" font-weight="750" fill="${palette.accentHex}">N</text>`);
    parts.push(`<text x="${cx}" y="${cy + cr + 9.5}" text-anchor="middle" font-size="8" font-weight="650" fill="${palette.mutedHex}">S</text>`);
    parts.push(`<text x="${cx + cr + 6.5}" y="${cy + 3}" text-anchor="middle" font-size="8" font-weight="650" fill="${palette.mutedHex}">E</text>`);
    parts.push(`<text x="${cx - cr - 7}" y="${cy + 3}" text-anchor="middle" font-size="8" font-weight="650" fill="${palette.mutedHex}">W</text>`);
  }

  parts.push(`</svg>`);
  return parts.join("");
}

// ---- 4b. Shared Helpers & SVG Renderers for Polar, Chem & Clinical Visuals -

const POLAR_ANGLE_SPOKES: ReadonlyArray<{ deg: number; svgLabel: string; texLabel: string; major?: boolean }> = [
  { deg: 0, svgLabel: "0", texLabel: "$0$", major: true },
  { deg: 30, svgLabel: "π/6", texLabel: "$\\frac{\\pi}{6}$" },
  { deg: 45, svgLabel: "π/4", texLabel: "$\\frac{\\pi}{4}$" },
  { deg: 60, svgLabel: "π/3", texLabel: "$\\frac{\\pi}{3}$" },
  { deg: 90, svgLabel: "π/2", texLabel: "$\\frac{\\pi}{2}$", major: true },
  { deg: 120, svgLabel: "2π/3", texLabel: "$\\frac{2\\pi}{3}$" },
  { deg: 135, svgLabel: "3π/4", texLabel: "$\\frac{3\\pi}{4}$" },
  { deg: 150, svgLabel: "5π/6", texLabel: "$\\frac{5\\pi}{6}$" },
  { deg: 180, svgLabel: "π", texLabel: "$\\pi$", major: true },
  { deg: 210, svgLabel: "7π/6", texLabel: "$\\frac{7\\pi}{6}$" },
  { deg: 225, svgLabel: "5π/4", texLabel: "$\\frac{5\\pi}{4}$" },
  { deg: 240, svgLabel: "4π/3", texLabel: "$\\frac{4\\pi}{3}$" },
  { deg: 270, svgLabel: "3π/2", texLabel: "$\\frac{3\\pi}{2}$", major: true },
  { deg: 300, svgLabel: "5π/3", texLabel: "$\\frac{5\\pi}{3}$" },
  { deg: 315, svgLabel: "7π/4", texLabel: "$\\frac{7\\pi}{4}$" },
  { deg: 330, svgLabel: "11π/6", texLabel: "$\\frac{11\\pi}{6}$" },
];

function resolvePolarMaxR(spec: TutorialPlotSpec): number {
  if (typeof spec.polarMaxR === "number" && Number.isFinite(spec.polarMaxR) && spec.polarMaxR > 0) {
    return spec.polarMaxR;
  }
  let maxSeen = 0;
  for (const curve of spec.polarCurves || []) {
    const fn = compileSafeMathFunction(curve.rExpr);
    if (!fn) continue;
    const tMin = typeof curve.thetaMin === "number" && Number.isFinite(curve.thetaMin) ? curve.thetaMin : 0;
    const tMax = typeof curve.thetaMax === "number" && Number.isFinite(curve.thetaMax) ? curve.thetaMax : 2 * Math.PI;
    for (let i = 0; i <= 180; i++) {
      const th = tMin + ((tMax - tMin) * i) / 180;
      const r = fn(th);
      if (Number.isFinite(r) && Math.abs(r) < 1e4) {
        maxSeen = Math.max(maxSeen, Math.abs(r));
      }
    }
  }
  for (const pt of spec.points || []) {
    if (Number.isFinite(pt.x)) maxSeen = Math.max(maxSeen, Math.abs(pt.x));
  }
  if (maxSeen <= 0.1) return 4;
  return Math.max(1, Math.ceil(maxSeen));
}

function buildPolarRings(maxR: number): number[] {
  const step = maxR <= 5 ? 1 : maxR <= 10 ? 2 : niceTickStep(0, maxR, 4);
  const rings: number[] = [];
  for (let r = step; r <= maxR + step * 1e-6 && rings.length < 8; r += step) {
    rings.push(Number(r.toFixed(4)));
  }
  if (rings.length === 0 || rings[rings.length - 1] < maxR - 1e-6) {
    rings.push(Number(maxR.toFixed(4)));
  }
  return rings;
}

function samplePolarCurveCartesian(
  fn: (theta: number) => number,
  thetaMin: number,
  thetaMax: number,
  maxR: number,
  samples = 360,
): Array<Array<{ x: number; y: number }>> {
  const limit = maxR * 1.35;
  const maxStep = maxR * 0.75;
  const segments: Array<Array<{ x: number; y: number }>> = [];
  let current: Array<{ x: number; y: number }> = [];
  for (let i = 0; i <= samples; i++) {
    const th = thetaMin + ((thetaMax - thetaMin) * i) / samples;
    const r = fn(th);
    if (!Number.isFinite(r) || Math.abs(r) > limit) {
      if (current.length >= 2) segments.push(current);
      current = [];
      continue;
    }
    const x = r * Math.cos(th);
    const y = r * Math.sin(th);
    if (current.length > 0) {
      const prev = current[current.length - 1];
      if (Math.hypot(x - prev.x, y - prev.y) > maxStep) {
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

function renderPolarSvg(spec: TutorialPlotSpec, palette: TutorialPalette): string {
  const maxR = resolvePolarMaxR(spec);
  const rings = buildPolarRings(maxR);
  const curveColors = [palette.accentHex, palette.secondaryHex, "#4F46E5", "#0F766E", "#BE123C"];
  const width = 480;
  const legendEntries: Array<{ label: string; color: string }> = [];
  (spec.polarCurves || []).forEach((c, idx) => {
    if (!compileSafeMathFunction(c.rExpr)) return;
    if (c.label) {
      legendEntries.push({
        label: formatPrettyPlotText(c.label),
        color: safeHex(c.color, curveColors[idx % curveColors.length]),
      });
    }
  });
  const hasLegend = legendEntries.length > 0;
  const topOffset = hasLegend ? 58 : 40;
  const cx = width / 2;
  const radiusPx = 152;
  const cy = topOffset + radiusPx + 28;
  const height = cy + radiusPx + 36;
  const clipId = `polar-clip-${Math.abs(hashString(`${spec.title}:${maxR}`)).toString(36)}`;
  const toPxX = (x: number) => cx + (x / maxR) * radiusPx;
  const toPxY = (y: number) => cy - (y / maxR) * radiusPx;

  const parts: string[] = [
    `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ${width} ${height}" width="100%" role="img" aria-label="${escapeXml(spec.title)}" style="display:block;max-width:480px;margin:0 auto;font-family:-apple-system,BlinkMacSystemFont,'SF Pro Text','Inter',sans-serif;">`,
    `<defs><clipPath id="${clipId}"><circle cx="${cx}" cy="${cy}" r="${radiusPx + 8}"/></clipPath></defs>`,
    `<rect x="0" y="0" width="${width}" height="${height}" rx="10" fill="${palette.canvasHex}" stroke="${palette.borderHex}" stroke-width="1"/>`,
    `<text x="${cx}" y="25" text-anchor="middle" font-size="13" font-weight="750" fill="${palette.inkHex}">${escapeXml(formatPrettyPlotText(spec.title))}</text>`,
  ];

  // Compact centered legend strip below title
  if (hasLegend) {
    const itemWidths = legendEntries.map(e => Math.ceil(e.label.length * 6.3 + 26));
    const totalW = itemWidths.reduce((a, b) => a + b, 0) + Math.max(0, legendEntries.length - 1) * 14;
    let lx = Math.max(18, (width - totalW) / 2);
    legendEntries.forEach((entry, idx) => {
      parts.push(`<line x1="${lx.toFixed(1)}" y1="43" x2="${(lx + 14).toFixed(1)}" y2="43" stroke="${entry.color}" stroke-width="2.6" stroke-linecap="round"/>`);
      parts.push(`<text x="${(lx + 19).toFixed(1)}" y="46.5" font-size="10.5" font-weight="650" fill="${palette.inkHex}">${escapeXml(entry.label)}</text>`);
      lx += itemWidths[idx] + 14;
    });
  }

  // Concentric radius rings
  parts.push(`<circle cx="${cx}" cy="${cy}" r="${radiusPx}" fill="#FAFCFC" stroke="none"/>`);
  for (const rVal of rings) {
    const rPx = (rVal / maxR) * radiusPx;
    const isOuter = Math.abs(rVal - maxR) < 1e-4;
    parts.push(`<circle cx="${cx}" cy="${cy}" r="${rPx.toFixed(1)}" fill="none" stroke="${isOuter ? palette.borderHex : "#DCE8E8"}" stroke-width="${isOuter ? "1.3" : "1"}"/>`);
  }

  // Radial angle spokes & perimeter angle labels
  for (const sp of POLAR_ANGLE_SPOKES) {
    const rad = (sp.deg * Math.PI) / 180;
    const ex = cx + radiusPx * Math.cos(rad);
    const ey = cy - radiusPx * Math.sin(rad);
    parts.push(`<line x1="${cx}" y1="${cy}" x2="${ex.toFixed(1)}" y2="${ey.toFixed(1)}" stroke="${sp.major ? palette.inkHex : "#D9E6E6"}" stroke-opacity="${sp.major ? "0.45" : "1"}" stroke-width="${sp.major ? "1.2" : "0.9"}"/>`);
    const lx = cx + (radiusPx + 17) * Math.cos(rad);
    const ly = cy - (radiusPx + 17) * Math.sin(rad);
    const anchor = Math.cos(rad) > 0.2 ? "start" : Math.cos(rad) < -0.2 ? "end" : "middle";
    const dy = Math.sin(rad) > 0.85 ? -1 : Math.sin(rad) < -0.85 ? 8 : 3.5;
    parts.push(`<text x="${lx.toFixed(1)}" y="${(ly + dy).toFixed(1)}" text-anchor="${anchor}" font-size="9.8" font-weight="${sp.major ? "700" : "550"}" fill="${sp.major ? palette.inkHex : palette.mutedHex}">${escapeXml(sp.svgLabel)}</text>`);
  }

  // Concentric radius numeric labels along positive polar axis
  for (const rVal of rings) {
    const rx = cx + (rVal / maxR) * radiusPx;
    const lbl = formatAxisNumber(rVal);
    parts.push(`<rect x="${(rx - 8).toFixed(1)}" y="${(cy + 3).toFixed(1)}" width="16" height="12" rx="2.5" fill="${palette.canvasHex}" fill-opacity="0.88"/>`);
    parts.push(`<text x="${rx.toFixed(1)}" y="${(cy + 12.2).toFixed(1)}" text-anchor="middle" font-size="9.2" font-weight="600" fill="${palette.mutedHex}">${escapeXml(lbl)}</text>`);
  }

  // Polar curves
  parts.push(`<g clip-path="url(#${clipId})">`);
  (spec.polarCurves || []).forEach((curve, idx) => {
    const fn = compileSafeMathFunction(curve.rExpr);
    if (!fn) return;
    const tMin = typeof curve.thetaMin === "number" && Number.isFinite(curve.thetaMin) ? curve.thetaMin : 0;
    const tMax = typeof curve.thetaMax === "number" && Number.isFinite(curve.thetaMax) ? curve.thetaMax : 2 * Math.PI;
    if (tMax <= tMin) return;
    const col = safeHex(curve.color, curveColors[idx % curveColors.length]);
    const segs = samplePolarCurveCartesian(fn, tMin, tMax, maxR, 360);
    for (const seg of segs) {
      const d = seg.map((p, k) => `${k === 0 ? "M" : "L"}${toPxX(p.x).toFixed(1)},${toPxY(p.y).toFixed(1)}`).join(" ");
      parts.push(`<path d="${d}" fill="none" stroke="${col}" stroke-width="2.5" stroke-linecap="round" stroke-linejoin="round"${strokeDashArray(curve.style)}/>`);
    }
  });
  parts.push(`</g>`);

  // Pole dot
  parts.push(`<circle cx="${cx}" cy="${cy}" r="2.6" fill="${palette.inkHex}"/>`);

  // Optional polar points (x = r, y = theta in radians)
  for (const pt of spec.points || []) {
    if (!Number.isFinite(pt.x) || !Number.isFinite(pt.y)) continue;
    const px = toPxX(pt.x * Math.cos(pt.y));
    const py = toPxY(pt.x * Math.sin(pt.y));
    const col = safeHex(pt.color, palette.secondaryHex);
    parts.push(
      pt.style === "open"
        ? `<circle cx="${px.toFixed(1)}" cy="${py.toFixed(1)}" r="4.6" fill="${palette.canvasHex}" stroke="${col}" stroke-width="2.2"/>`
        : `<circle cx="${px.toFixed(1)}" cy="${py.toFixed(1)}" r="4.4" fill="${col}" stroke="${palette.canvasHex}" stroke-width="1.4"/>`,
    );
    if (pt.label) {
      const txt = formatPrettyPlotText(pt.label);
      const tw = Math.max(28, Math.ceil(txt.length * 6.4 + 10));
      const { bx, by } = computeLabelBoxForAnchor(pt.anchor || "above_right", px, py, tw, 17);
      const cbx = Math.max(8, Math.min(width - tw - 8, bx));
      const cby = Math.max(topOffset, Math.min(height - 24, by));
      parts.push(`<rect x="${cbx.toFixed(1)}" y="${cby.toFixed(1)}" width="${tw}" height="17" rx="4" fill="${palette.canvasHex}" fill-opacity="0.93" stroke="${palette.borderHex}" stroke-width="0.6"/>`);
      parts.push(`<text x="${(cbx + tw / 2).toFixed(1)}" y="${(cby + 12.2).toFixed(1)}" text-anchor="middle" font-size="10.5" font-weight="700" fill="${palette.inkHex}">${escapeXml(txt)}</text>`);
    }
  }

  parts.push(`</svg>`);
  return parts.join("");
}

function normalizeUnitKey(u: string): string {
  return formatPrettyPlotText(u)
    .trim()
    .replace(/\s+/g, " ")
    .toLowerCase();
}

function splitCompoundStartUnit(unitRaw: string): { numUnit: string; denUnit: string } | null {
  const s = String(unitRaw || "").trim();
  if (!s || s.includes("(") || s.includes(")")) return null;
  const parts = s.split("/");
  if (parts.length !== 2) return null;
  const numUnit = parts[0].trim();
  const denUnit = parts[1].trim();
  if (!numUnit || !denUnit) return null;
  return { numUnit, denUnit };
}

function resolveTrainTrackCancellations(tt: TutorialTrainTrackSpec): {
  startTopUnit: string;
  startBottomValue: string;
  startBottomUnit: string;
  startTopCancelled: boolean;
  startBottomCancelled: boolean;
  startCancelled: boolean;
  factors: Array<{ cancelTop: boolean; cancelBottom: boolean }>;
} {
  const factors = tt.factors || [];
  const res = factors.map(f => ({
    cancelTop: typeof f.cancelTop === "boolean" ? f.cancelTop : false,
    cancelBottom: typeof f.cancelBottom === "boolean" ? f.cancelBottom : false,
  }));

  // If the starting unit is a simple rate like "g/cm^3" or "mol/L" and a factor cancels the denominator
  // unit on top, split it into textbook factor-label form (startValue + numUnit on top, 1 + denUnit on bottom).
  const compound = splitCompoundStartUnit(tt.startUnit);
  const compoundDenMatchesTop = Boolean(
    compound
    && factors.some(f => normalizeUnitKey(f.topUnit) === normalizeUnitKey(compound.denUnit)),
  );
  const startTopUnit = compound && compoundDenMatchesTop ? compound.numUnit : tt.startUnit;
  const startBottomValue = compound && compoundDenMatchesTop ? "1" : "1";
  const startBottomUnit = compound && compoundDenMatchesTop ? compound.denUnit : "";

  // Auto-detect matching units when explicit cancelTop/cancelBottom flags are omitted
  const availableTops: Array<{ idx: number; key: string; used: boolean }> = [];
  const startTopKey = normalizeUnitKey(startTopUnit);
  if (startTopKey) availableTops.push({ idx: -1, key: startTopKey, used: false });
  factors.forEach((f, idx) => {
    const key = normalizeUnitKey(f.topUnit);
    if (key && f.cancelTop !== false) {
      availableTops.push({ idx, key, used: false });
    }
  });

  const availableBottoms: Array<{ idx: number; key: string; used: boolean }> = [];
  const startBotKey = normalizeUnitKey(startBottomUnit);
  if (startBotKey) availableBottoms.push({ idx: -1, key: startBotKey, used: false });
  factors.forEach((f, idx) => {
    const key = normalizeUnitKey(f.bottomUnit);
    if (key && f.cancelBottom !== false) {
      availableBottoms.push({ idx, key, used: false });
    }
  });

  let startTopCancelled = false;
  let startBottomCancelled = false;

  for (const bot of availableBottoms) {
    const match = availableTops.find(t => !t.used && t.idx !== bot.idx && t.key === bot.key);
    if (match) {
      match.used = true;
      bot.used = true;
      if (bot.idx === -1) {
        startBottomCancelled = true;
      } else if (typeof factors[bot.idx].cancelBottom !== "boolean") {
        res[bot.idx].cancelBottom = true;
      }
      if (match.idx === -1) {
        startTopCancelled = true;
      } else if (typeof factors[match.idx].cancelTop !== "boolean") {
        res[match.idx].cancelTop = true;
      }
    }
  }

  // Respect explicit cancellation flags when matching start units
  if (!startTopCancelled && startTopKey && factors.some((f, idx) => res[idx].cancelBottom && normalizeUnitKey(f.bottomUnit) === startTopKey)) {
    startTopCancelled = true;
  }
  if (!startBottomCancelled && startBotKey && factors.some((f, idx) => res[idx].cancelTop && normalizeUnitKey(f.topUnit) === startBotKey)) {
    startBottomCancelled = true;
  }

  return {
    startTopUnit,
    startBottomValue,
    startBottomUnit,
    startTopCancelled,
    startBottomCancelled,
    startCancelled: startTopCancelled,
    factors: res,
  };
}

function renderTrainTrackSvg(spec: TutorialPlotSpec, palette: TutorialPalette): string {
  const tt: TutorialTrainTrackSpec = spec.trainTrack || {
    startValue: "1",
    startUnit: "mol",
    factors: [],
    resultValue: "1",
    resultUnit: "mol",
  };
  const cancels = resolveTrainTrackCancellations(tt);
  const startVal = formatPrettyPlotText(tt.startValue);
  const startTopUnit = formatPrettyPlotText(cancels.startTopUnit);
  const startBotVal = cancels.startBottomValue;
  const startBotUnit = formatPrettyPlotText(cancels.startBottomUnit);
  const resVal = formatPrettyPlotText(tt.resultValue);
  const resUnit = formatPrettyPlotText(tt.resultUnit);

  const cellWidthFor = (val: string, unit: string) =>
    Math.max(88, Math.ceil((val.length + unit.length + 1) * 7.1 + 26));

  const startW = Math.max(cellWidthFor(startVal, startTopUnit), cellWidthFor(startBotVal, startBotUnit));
  const factorCols = (tt.factors || []).map((f, idx) => {
    const topV = formatPrettyPlotText(f.topValue);
    const topU = formatPrettyPlotText(f.topUnit);
    const botV = formatPrettyPlotText(f.bottomValue);
    const botU = formatPrettyPlotText(f.bottomUnit);
    const w = Math.max(cellWidthFor(topV, topU), cellWidthFor(botV, botU));
    return {
      topV, topU, botV, botU, w,
      cancelTop: cancels.factors[idx].cancelTop,
      cancelBottom: cancels.factors[idx].cancelBottom,
    };
  });
  const resultW = Math.max(112, Math.ceil((resVal.length + resUnit.length + 1) * 7.4 + 34));
  const padX = 24;
  const eqGap = 34;
  const railW = startW + factorCols.reduce((sum, c) => sum + c.w, 0);
  const width = Math.max(540, padX * 2 + railW + eqGap + resultW);
  const height = 166;
  const railY = 98;
  const topY = railY - 18;
  const botY = railY + 25;
  const startX = Math.max(padX, (width - (railW + eqGap + resultW)) / 2);

  const parts: string[] = [
    `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ${width} ${height}" width="100%" role="img" aria-label="${escapeXml(spec.title)}" style="display:block;max-width:720px;margin:0 auto;font-family:-apple-system,BlinkMacSystemFont,'SF Pro Text','Inter',sans-serif;">`,
    `<rect x="0" y="0" width="${width}" height="${height}" rx="10" fill="${palette.canvasHex}" stroke="${palette.borderHex}" stroke-width="1"/>`,
    `<text x="20" y="26" font-size="13" font-weight="750" fill="${palette.inkHex}">${escapeXml(formatPrettyPlotText(spec.title))}</text>`,
  ];

  if (typeof tt.sigFigs === "number" && Number.isFinite(tt.sigFigs) && tt.sigFigs > 0) {
    const sfTxt = `${tt.sigFigs} sig figs`;
    const sfW = Math.ceil(sfTxt.length * 6.5 + 18);
    parts.push(`<rect x="${(width - sfW - 16).toFixed(1)}" y="11" width="${sfW}" height="21" rx="10.5" fill="${palette.paleHex}" stroke="${palette.accentHex}" stroke-width="1"/>`);
    parts.push(`<text x="${(width - sfW / 2 - 16).toFixed(1)}" y="25" text-anchor="middle" font-size="10.5" font-weight="700" fill="${palette.accentHex}">${escapeXml(sfTxt)}</text>`);
  }

  // Subtle shaded track band
  parts.push(`<rect x="${startX.toFixed(1)}" y="${(railY - 40).toFixed(1)}" width="${railW.toFixed(1)}" height="80" rx="6" fill="#FAFCFC" stroke="${palette.borderHex}" stroke-width="0.9"/>`);
  // Main horizontal rail
  parts.push(`<line x1="${startX.toFixed(1)}" y1="${railY}" x2="${(startX + railW).toFixed(1)}" y2="${railY}" stroke="${palette.inkHex}" stroke-width="2.2"/>`);

  const drawEntry = (cx: number, y: number, val: string, unit: string, cancelled: boolean) => {
    const valW = val.length * 7.2;
    const unitW = unit.length * 6.7;
    const gap = val && unit ? 5 : 0;
    const totalW = valW + gap + unitW;
    const x0 = cx - totalW / 2;
    if (val) {
      parts.push(`<text x="${x0.toFixed(1)}" y="${y}" font-size="12.5" font-weight="750" fill="${palette.inkHex}">${escapeXml(val)}</text>`);
    }
    if (unit) {
      const ux = x0 + valW + gap;
      parts.push(`<text x="${ux.toFixed(1)}" y="${y}" font-size="12" font-weight="600" fill="${cancelled ? palette.mutedHex : palette.accentHex}">${escapeXml(unit)}</text>`);
      if (cancelled) {
        parts.push(`<line x1="${(ux - 2).toFixed(1)}" y1="${(y + 3).toFixed(1)}" x2="${(ux + unitW + 2).toFixed(1)}" y2="${(y - 12).toFixed(1)}" stroke="${palette.secondaryHex}" stroke-width="1.8" stroke-linecap="round"/>`);
      }
    }
  };

  // Starting cell
  drawEntry(startX + startW / 2, topY, startVal, startTopUnit, cancels.startTopCancelled);
  if (startBotUnit) {
    drawEntry(startX + startW / 2, botY, startBotVal, startBotUnit, cancels.startBottomCancelled);
  } else {
    parts.push(`<text x="${(startX + startW / 2).toFixed(1)}" y="${botY}" text-anchor="middle" font-size="11.5" font-weight="600" fill="${palette.mutedHex}">1</text>`);
  }

  // Factor cells & vertical dividers
  let curX = startX + startW;
  for (const fc of factorCols) {
    parts.push(`<line x1="${curX.toFixed(1)}" y1="${(railY - 40).toFixed(1)}" x2="${curX.toFixed(1)}" y2="${(railY + 40).toFixed(1)}" stroke="${palette.inkHex}" stroke-width="1.8"/>`);
    const cellCx = curX + fc.w / 2;
    drawEntry(cellCx, topY, fc.topV, fc.topU, fc.cancelTop);
    drawEntry(cellCx, botY, fc.botV, fc.botU, fc.cancelBottom);
    curX += fc.w;
  }

  // Equals sign + highlighted answer pill
  const eqX = curX + eqGap / 2;
  parts.push(`<text x="${eqX.toFixed(1)}" y="${(railY + 6).toFixed(1)}" text-anchor="middle" font-size="18" font-weight="750" fill="${palette.inkHex}">=</text>`);
  const resX = curX + eqGap;
  parts.push(`<rect x="${resX.toFixed(1)}" y="${(railY - 23).toFixed(1)}" width="${resultW}" height="46" rx="9" fill="${palette.paleHex}" stroke="${palette.accentHex}" stroke-width="1.8"/>`);
  const resFull = [resVal, resUnit].filter(Boolean).join(" ");
  parts.push(`<text x="${(resX + resultW / 2).toFixed(1)}" y="${(railY + 5).toFixed(1)}" text-anchor="middle" font-size="13.5" font-weight="750" fill="${palette.inkHex}">${escapeXml(resFull)}</text>`);

  parts.push(`</svg>`);
  return parts.join("");
}

function renderOrbitalDiagramSvg(spec: TutorialPlotSpec, palette: TutorialPalette): string {
  const od: TutorialOrbitalDiagramSpec = spec.orbitalDiagram || {
    species: "Atom",
    subshells: [],
  };
  const subshells = od.subshells || [];
  const boxSize = 30;
  const groupGap = 18;
  const maxBoxesPerRow = 14;
  const coreTxt = od.coreNotation ? formatPrettyPlotText(od.coreNotation) : "";
  const coreW = coreTxt ? Math.max(46, Math.ceil(coreTxt.length * 8.2 + 20)) : 0;

  // Partition subshells cleanly into rows
  const rows: TutorialOrbitalSubshell[][] = [];
  let curRow: TutorialOrbitalSubshell[] = [];
  let curCount = coreTxt ? 2 : 0;
  for (const sub of subshells) {
    const cnt = Math.max(1, sub.boxes.length);
    if (curRow.length > 0 && curCount + cnt > maxBoxesPerRow) {
      rows.push(curRow);
      curRow = [sub];
      curCount = cnt;
    } else {
      curRow.push(sub);
      curCount += cnt;
    }
  }
  if (curRow.length > 0) rows.push(curRow);
  if (rows.length === 0) rows.push([]);

  const rowWidths = rows.map((row, rIdx) => {
    const base = rIdx === 0 && coreW > 0 ? coreW + groupGap : 0;
    const subW = row.reduce((sum, s) => sum + Math.max(1, s.boxes.length) * boxSize, 0);
    const gaps = Math.max(0, row.length - 1) * groupGap;
    return base + subW + gaps;
  });

  const width = Math.max(540, Math.max(...rowWidths, 280) + 56);
  const rowStepY = 66;
  const startY = 58;
  const footerH = od.configSummary ? 38 : 16;
  const height = startY + rows.length * rowStepY + footerH;

  const parts: string[] = [
    `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ${width} ${height}" width="100%" role="img" aria-label="${escapeXml(spec.title)}" style="display:block;max-width:680px;margin:0 auto;font-family:-apple-system,BlinkMacSystemFont,'SF Pro Text','Inter',sans-serif;">`,
    `<rect x="0" y="0" width="${width}" height="${height}" rx="10" fill="${palette.canvasHex}" stroke="${palette.borderHex}" stroke-width="1"/>`,
    `<text x="20" y="26" font-size="13" font-weight="750" fill="${palette.inkHex}">${escapeXml(formatPrettyPlotText(spec.title))}</text>`,
  ];

  // Species pill badge in top-right
  if (od.species) {
    const spTxt = formatPrettyPlotText(od.species);
    const spW = Math.max(44, Math.ceil(spTxt.length * 7.6 + 22));
    parts.push(`<rect x="${(width - spW - 18).toFixed(1)}" y="11" width="${spW}" height="22" rx="11" fill="${palette.inkHex}"/>`);
    parts.push(`<text x="${(width - spW / 2 - 18).toFixed(1)}" y="25.5" text-anchor="middle" font-size="11.5" font-weight="750" fill="#FFFFFF">${escapeXml(spTxt)}</text>`);
  }

  const drawSpinArrow = (x: number, yTop: number, yBot: number, dir: "up" | "down") => {
    if (dir === "up") {
      parts.push(`<path d="M ${x.toFixed(1)} ${yBot.toFixed(1)} L ${x.toFixed(1)} ${yTop.toFixed(1)} L ${(x + 4.4).toFixed(1)} ${(yTop + 5.6).toFixed(1)}" fill="none" stroke="${palette.accentHex}" stroke-width="1.9" stroke-linecap="round" stroke-linejoin="round"/>`);
    } else {
      parts.push(`<path d="M ${x.toFixed(1)} ${yTop.toFixed(1)} L ${x.toFixed(1)} ${yBot.toFixed(1)} L ${(x - 4.4).toFixed(1)} ${(yBot - 5.6).toFixed(1)}" fill="none" stroke="${palette.secondaryHex}" stroke-width="1.9" stroke-linecap="round" stroke-linejoin="round"/>`);
    }
  };

  rows.forEach((row, rIdx) => {
    const rw = rowWidths[rIdx];
    let x = Math.max(24, (width - rw) / 2);
    const y = startY + rIdx * rowStepY;

    if (rIdx === 0 && coreTxt) {
      parts.push(`<rect x="${x.toFixed(1)}" y="${y.toFixed(1)}" width="${coreW}" height="${boxSize}" rx="6" fill="${palette.paleHex}" stroke="${palette.accentHex}" stroke-width="1.4"/>`);
      parts.push(`<text x="${(x + coreW / 2).toFixed(1)}" y="${(y + 19.5).toFixed(1)}" text-anchor="middle" font-size="12.5" font-weight="750" fill="${palette.accentHex}">${escapeXml(coreTxt)}</text>`);
      parts.push(`<text x="${(x + coreW / 2).toFixed(1)}" y="${(y + boxSize + 15).toFixed(1)}" text-anchor="middle" font-size="10" font-weight="600" fill="${palette.mutedHex}">core</text>`);
      x += coreW + groupGap;
    }

    for (const sub of row) {
      const boxes = sub.boxes.length > 0 ? sub.boxes : (["empty"] as const);
      const grpW = boxes.length * boxSize;
      parts.push(`<rect x="${x.toFixed(1)}" y="${y.toFixed(1)}" width="${grpW}" height="${boxSize}" rx="3" fill="#FAFCFC" stroke="${palette.inkHex}" stroke-width="1.6"/>`);
      boxes.forEach((state, bIdx) => {
        const bx = x + bIdx * boxSize;
        if (bIdx > 0) {
          parts.push(`<line x1="${bx.toFixed(1)}" y1="${y.toFixed(1)}" x2="${bx.toFixed(1)}" y2="${(y + boxSize).toFixed(1)}" stroke="${palette.inkHex}" stroke-width="1.3"/>`);
        }
        const cx = bx + boxSize / 2;
        const yTop = y + 5.5;
        const yBot = y + boxSize - 5.5;
        if (state === "up") {
          drawSpinArrow(cx, yTop, yBot, "up");
        } else if (state === "down") {
          drawSpinArrow(cx, yTop, yBot, "down");
        } else if (state === "pair") {
          drawSpinArrow(cx - 4.8, yTop, yBot, "up");
          drawSpinArrow(cx + 4.8, yTop, yBot, "down");
        }
      });
      parts.push(`<text x="${(x + grpW / 2).toFixed(1)}" y="${(y + boxSize + 16).toFixed(1)}" text-anchor="middle" font-size="11.5" font-weight="700" fill="${palette.inkHex}">${escapeXml(formatPrettyPlotText(sub.label))}</text>`);
      x += grpW + groupGap;
    }
  });

  if (od.configSummary) {
    const cfgY = height - 28;
    const cfgTxt = formatPrettyPlotText(od.configSummary);
    parts.push(`<rect x="20" y="${cfgY - 12}" width="${width - 40}" height="26" rx="6" fill="${palette.paleHex}" stroke="${palette.borderHex}" stroke-width="0.9"/>`);
    parts.push(`<text x="${width / 2}" y="${cfgY + 5}" text-anchor="middle" font-size="12" font-weight="700" fill="${palette.inkHex}">${escapeXml(cfgTxt)}</text>`);
  }

  parts.push(`</svg>`);
  return parts.join("");
}

function defaultLewisLigandAngles(n: number, centralLP: number, molGeom?: string): number[] {
  const g = String(molGeom || "").toLowerCase();
  if (n <= 0) return [];
  if (n === 1) return [0];
  if (n === 2) {
    if (g.includes("bent") || centralLP > 0) return [215, 325];
    return [180, 0];
  }
  if (n === 3) {
    if (g.includes("t-shape") || g.includes("t shape") || centralLP >= 2) return [90, 0, 270];
    if (g.includes("pyramidal") || centralLP === 1) return [215, 270, 325];
    return [90, 210, 330];
  }
  if (n === 4) {
    if (g.includes("square planar") || centralLP >= 2) return [45, 135, 225, 315];
    if (g.includes("seesaw") || centralLP === 1) return [90, 270, 210, 330];
    return [90, 210, 305, 348];
  }
  if (n === 5) {
    if (g.includes("square pyramidal") || centralLP >= 1) return [90, 200, 245, 295, 340];
    return [90, 270, 180, 325, 25];
  }
  if (n === 6) return [90, 270, 32, 148, 212, 328];
  return Array.from({ length: n }, (_, k) => (90 + (360 * k) / n) % 360);
}

function computeLewisCentralLonePairAngles(ligandAnglesDeg: number[], count: number): number[] {
  if (count <= 0) return [];
  if (ligandAnglesDeg.length === 0) {
    return Array.from({ length: count }, (_, k) => (90 + (360 * k) / count) % 360);
  }
  const sorted = [...ligandAnglesDeg].map(a => ((a % 360) + 360) % 360).sort((a, b) => a - b);
  let bestStart = 0;
  let bestGap = -1;
  for (let i = 0; i < sorted.length; i++) {
    const a1 = sorted[i];
    const a2 = i + 1 < sorted.length ? sorted[i + 1] : sorted[0] + 360;
    const gap = a2 - a1;
    if (gap > bestGap) {
      bestGap = gap;
      bestStart = a1;
    }
  }
  const out: number[] = [];
  for (let k = 1; k <= count; k++) {
    out.push((bestStart + (bestGap * k) / (count + 1)) % 360);
  }
  return out;
}

function formatFormalChargeLabel(fc: number): string {
  if (fc === 1) return "+";
  if (fc === -1) return "−";
  return fc > 0 ? `+${fc}` : `−${Math.abs(fc)}`;
}

function renderLewisVseprSvg(spec: TutorialPlotSpec, palette: TutorialPalette): string {
  const lv: TutorialLewisVseprSpec = spec.lewisVsepr || {
    formula: "H2O",
    centralAtom: "O",
    ligands: [],
  };
  const ligands = lv.ligands || [];
  const centralLP = Math.max(0, Math.min(4, lv.centralLonePairs ?? 0));
  const defaultAngles = defaultLewisLigandAngles(ligands.length, centralLP, lv.molecularGeometry);
  const resolvedLigands = ligands.map((lig, idx) => ({
    ...lig,
    angleDeg: typeof lig.angleDeg === "number" && Number.isFinite(lig.angleDeg) ? lig.angleDeg : defaultAngles[idx],
  }));
  const centralLpAngles = computeLewisCentralLonePairAngles(
    resolvedLigands.map(l => l.angleDeg),
    centralLP,
  );

  // Build metadata footer items
  const metaItems: Array<{ k: string; v: string }> = [];
  if (typeof lv.totalValenceElectrons === "number") metaItems.push({ k: "Valence e⁻", v: String(lv.totalValenceElectrons) });
  if (typeof lv.stericNumber === "number") metaItems.push({ k: "Steric #", v: String(lv.stericNumber) });
  if (lv.electronGeometry) metaItems.push({ k: "e⁻ Geom.", v: lv.electronGeometry });
  if (lv.molecularGeometry) metaItems.push({ k: "Mol. Geom.", v: lv.molecularGeometry });
  if (lv.bondAngle) metaItems.push({ k: "Bond Angle", v: formatPrettyPlotText(lv.bondAngle) });
  if (lv.hybridization) metaItems.push({ k: "Hybrid.", v: formatPrettyPlotText(lv.hybridization) });
  if (lv.polarity) {
    const polText = lv.polarity === "polar" ? "Polar" : lv.polarity === "nonpolar" ? "Nonpolar" : "Ion";
    metaItems.push({ k: "Polarity", v: polText });
  }

  const width = 560;
  const cx = width / 2;
  const cy = 164;
  const bondLen = 84;
  const footerRows = metaItems.length > 4 ? 2 : metaItems.length > 0 ? 1 : 0;
  const footerH = footerRows === 0 ? 12 : footerRows * 28 + 20;
  const height = 294 + footerH;

  const parts: string[] = [
    `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ${width} ${height}" width="100%" role="img" aria-label="${escapeXml(spec.title)}" style="display:block;max-width:580px;margin:0 auto;font-family:-apple-system,BlinkMacSystemFont,'SF Pro Text','Inter',sans-serif;">`,
    `<rect x="0" y="0" width="${width}" height="${height}" rx="10" fill="${palette.canvasHex}" stroke="${palette.borderHex}" stroke-width="1"/>`,
    `<text x="20" y="25" font-size="13" font-weight="750" fill="${palette.inkHex}">${escapeXml(formatPrettyPlotText(spec.title))}</text>`,
  ];

  const badgeTxt = [formatPrettyPlotText(lv.formula), lv.name ? formatPrettyPlotText(lv.name) : ""].filter(Boolean).join(" · ");
  if (badgeTxt) {
    const bw = Math.min(240, Math.ceil(badgeTxt.length * 6.4 + 20));
    parts.push(`<rect x="${(width - bw - 16).toFixed(1)}" y="10" width="${bw}" height="22" rx="11" fill="${palette.paleHex}" stroke="${palette.borderHex}" stroke-width="1"/>`);
    parts.push(`<text x="${(width - bw / 2 - 16).toFixed(1)}" y="24.5" text-anchor="middle" font-size="10.8" font-weight="700" fill="${palette.accentHex}">${escapeXml(badgeTxt)}</text>`);
  }

  // Subtle backdrop plate for molecular structure
  parts.push(`<rect x="18" y="39" width="${width - 36}" height="246" rx="8" fill="#FAFCFC" stroke="${palette.borderHex}" stroke-opacity="0.55" stroke-width="0.9"/>`);

  // Central lone-pair lobes + dot pairs
  for (const deg of centralLpAngles) {
    const rad = (deg * Math.PI) / 180;
    const ux = Math.cos(rad);
    const uy = -Math.sin(rad);
    const px = -uy;
    const py = ux;
    const lobeDist = 33;
    const lx = cx + ux * lobeDist;
    const ly = cy + uy * lobeDist;
    const rotDeg = (-deg).toFixed(1);
    parts.push(`<ellipse cx="${lx.toFixed(1)}" cy="${ly.toFixed(1)}" rx="15" ry="9.5" transform="rotate(${rotDeg} ${lx.toFixed(1)} ${ly.toFixed(1)})" fill="${palette.paleHex}" stroke="${palette.accentHex}" stroke-opacity="0.45" stroke-width="1"/>`);
    const dotDist = 35;
    const d1x = cx + ux * dotDist + px * 4.2;
    const d1y = cy + uy * dotDist + py * 4.2;
    const d2x = cx + ux * dotDist - px * 4.2;
    const d2y = cy + uy * dotDist - py * 4.2;
    parts.push(`<circle cx="${d1x.toFixed(1)}" cy="${d1y.toFixed(1)}" r="2.7" fill="${palette.accentHex}"/>`);
    parts.push(`<circle cx="${d2x.toFixed(1)}" cy="${d2y.toFixed(1)}" r="2.7" fill="${palette.accentHex}"/>`);
  }

  // Bonds (drawn behind atom symbols)
  for (const lig of resolvedLigands) {
    const rad = (lig.angleDeg * Math.PI) / 180;
    const ux = Math.cos(rad);
    const uy = -Math.sin(rad);
    const px = -uy;
    const py = ux;
    const startDist = 18;
    const endDist = bondLen - 17;
    const x1 = cx + ux * startDist;
    const y1 = cy + uy * startDist;
    const x2 = cx + ux * endDist;
    const y2 = cy + uy * endDist;

    if (lig.wedge === "wedge" && lig.bondOrder === 1) {
      const halfW = 6.2;
      const p1 = `${(x1 + px * 1.1).toFixed(1)},${(y1 + py * 1.1).toFixed(1)}`;
      const p2 = `${(x2 + px * halfW).toFixed(1)},${(y2 + py * halfW).toFixed(1)}`;
      const p3 = `${(x2 - px * halfW).toFixed(1)},${(y2 - py * halfW).toFixed(1)}`;
      const p4 = `${(x1 - px * 1.1).toFixed(1)},${(y1 - py * 1.1).toFixed(1)}`;
      parts.push(`<polygon points="${p1} ${p2} ${p3} ${p4}" fill="${palette.inkHex}"/>`);
    } else if (lig.wedge === "dash" && lig.bondOrder === 1) {
      const steps = 6;
      for (let s = 1; s <= steps; s++) {
        const f = s / (steps + 0.5);
        const mx = x1 + (x2 - x1) * f;
        const my = y1 + (y2 - y1) * f;
        const hw = 1.6 + f * 4.8;
        parts.push(`<line x1="${(mx - px * hw).toFixed(1)}" y1="${(my - py * hw).toFixed(1)}" x2="${(mx + px * hw).toFixed(1)}" y2="${(my + py * hw).toFixed(1)}" stroke="${palette.inkHex}" stroke-width="1.8" stroke-linecap="round"/>`);
      }
    } else {
      const offsets = lig.bondOrder === 3 ? [-5.2, 0, 5.2] : lig.bondOrder === 2 ? [-3.4, 3.4] : [0];
      for (const off of offsets) {
        parts.push(`<line x1="${(x1 + px * off).toFixed(1)}" y1="${(y1 + py * off).toFixed(1)}" x2="${(x2 + px * off).toFixed(1)}" y2="${(y2 + py * off).toFixed(1)}" stroke="${palette.inkHex}" stroke-width="${lig.bondOrder === 1 ? "2.4" : "2"}" stroke-linecap="round"/>`);
      }
    }
  }

  const drawFormalCharge = (ax: number, ay: number, fc?: number) => {
    if (typeof fc !== "number" || !Number.isFinite(fc) || fc === 0) return;
    const fx = ax + 14;
    const fy = ay - 13;
    parts.push(`<circle cx="${fx.toFixed(1)}" cy="${fy.toFixed(1)}" r="7.8" fill="#FFFBEB" stroke="${palette.secondaryHex}" stroke-width="1.2"/>`);
    parts.push(`<text x="${fx.toFixed(1)}" y="${(fy + 3.4).toFixed(1)}" text-anchor="middle" font-size="9.5" font-weight="750" fill="${palette.secondaryHex}">${escapeXml(formatFormalChargeLabel(fc))}</text>`);
  };

  // Central atom
  parts.push(`<circle cx="${cx}" cy="${cy}" r="16" fill="#FAFCFC"/>`);
  parts.push(`<text x="${cx}" y="${cy + 6}" text-anchor="middle" font-size="18" font-weight="750" fill="${palette.inkHex}">${escapeXml(formatPrettyPlotText(lv.centralAtom))}</text>`);
  drawFormalCharge(cx, cy, lv.centralFormalCharge);

  // Ligand atoms + ligand lone pairs + ligand formal charges
  for (const lig of resolvedLigands) {
    const rad = (lig.angleDeg * Math.PI) / 180;
    const lx = cx + bondLen * Math.cos(rad);
    const ly = cy - bondLen * Math.sin(rad);
    parts.push(`<circle cx="${lx.toFixed(1)}" cy="${ly.toFixed(1)}" r="14" fill="#FAFCFC"/>`);
    parts.push(`<text x="${lx.toFixed(1)}" y="${(ly + 5.5).toFixed(1)}" text-anchor="middle" font-size="16" font-weight="750" fill="${palette.inkHex}">${escapeXml(formatPrettyPlotText(lig.symbol))}</text>`);
    drawFormalCharge(lx, ly, lig.formalCharge);

    const lpCount = Math.max(0, Math.min(3, lig.lonePairs ?? 0));
    if (lpCount > 0) {
      const lpOffsetsDeg = lpCount === 1 ? [0] : lpCount === 2 ? [-62, 62] : [-88, 0, 88];
      for (const offDeg of lpOffsetsDeg) {
        const a = ((lig.angleDeg + offDeg) * Math.PI) / 180;
        const ux = Math.cos(a);
        const uy = -Math.sin(a);
        const px = -uy;
        const py = ux;
        const dist = 19.5;
        const d1x = lx + ux * dist + px * 3.5;
        const d1y = ly + uy * dist + py * 3.5;
        const d2x = lx + ux * dist - px * 3.5;
        const d2y = ly + uy * dist - py * 3.5;
        parts.push(`<circle cx="${d1x.toFixed(1)}" cy="${d1y.toFixed(1)}" r="2.3" fill="${palette.accentHex}"/>`);
        parts.push(`<circle cx="${d2x.toFixed(1)}" cy="${d2y.toFixed(1)}" r="2.3" fill="${palette.accentHex}"/>`);
      }
    }
  }

  // Metadata footer strip
  if (metaItems.length > 0) {
    const fy = 294;
    const fh = footerRows * 28 + 10;
    parts.push(`<rect x="18" y="${fy}" width="${width - 36}" height="${fh}" rx="8" fill="${palette.paleHex}" stroke="${palette.borderHex}" stroke-width="0.9"/>`);
    const perRow = footerRows === 2 ? Math.ceil(metaItems.length / 2) : metaItems.length;
    const cellW = (width - 48) / Math.max(1, perRow);
    metaItems.forEach((item, idx) => {
      const r = Math.floor(idx / perRow);
      const c = idx % perRow;
      const mx = 24 + c * cellW + cellW / 2;
      const my = fy + 18 + r * 28;
      parts.push(`<text x="${mx.toFixed(1)}" y="${my.toFixed(1)}" text-anchor="middle" font-size="10.2" fill="${palette.mutedHex}"><tspan font-weight="650">${escapeXml(item.k)}: </tspan><tspan font-weight="750" fill="${palette.inkHex}">${escapeXml(item.v)}</tspan></text>`);
    });
  }

  parts.push(`</svg>`);
  return parts.join("");
}

function renderReactionEnergySvg(spec: TutorialPlotSpec, palette: TutorialPalette): string {
  const re: TutorialReactionEnergySpec = spec.reactionEnergy || {
    mode: "reaction_coordinate",
    states: [
      { label: "Reactants", energy: 40 },
      { label: "Transition State", energy: 100 },
      { label: "Products", energy: 15 },
    ],
  };
  const mode = re.mode === "heating_curve" ? "heating_curve" : "reaction_coordinate";
  const states = re.states && re.states.length >= 2
    ? re.states
    : [
        { label: "Reactants", energy: 40 },
        { label: "Transition State", energy: 100 },
        { label: "Products", energy: 15 },
      ];

  const width = 620;
  const height = 356;
  const padL = 62;
  const padR = 30;
  const padT = 48;
  const padB = 50;
  const plotW = width - padL - padR;
  const plotH = height - padT - padB;

  const allE = states.map(s => s.energy).filter(Number.isFinite);
  if (typeof re.catalyzedPeakEnergy === "number" && Number.isFinite(re.catalyzedPeakEnergy)) {
    allE.push(re.catalyzedPeakEnergy);
  }
  const minE = Math.min(...allE, 0);
  const maxE = Math.max(...allE, 10);
  const eSpan = Math.max(1e-3, maxE - minE);
  const yLo = minE - eSpan * 0.16;
  const yHi = maxE + eSpan * 0.18;
  const toY = (e: number) => padT + ((yHi - e) / (yHi - yLo)) * plotH;

  const arrowId = `re-arr-${Math.abs(hashString(spec.title)).toString(36)}`;
  const arrowSecId = `re-arr-sec-${Math.abs(hashString(spec.title)).toString(36)}`;

  const parts: string[] = [
    `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ${width} ${height}" width="100%" role="img" aria-label="${escapeXml(spec.title)}" style="display:block;max-width:640px;margin:0 auto;font-family:-apple-system,BlinkMacSystemFont,'SF Pro Text','Inter',sans-serif;">`,
    `<defs>`,
    `<marker id="${arrowId}" viewBox="0 0 10 10" refX="8" refY="5" markerWidth="6" markerHeight="6" orient="auto-start-reverse"><path d="M 0 1.5 L 10 5 L 0 8.5 z" fill="${palette.accentHex}"/></marker>`,
    `<marker id="${arrowSecId}" viewBox="0 0 10 10" refX="8" refY="5" markerWidth="6" markerHeight="6" orient="auto-start-reverse"><path d="M 0 1.5 L 10 5 L 0 8.5 z" fill="${palette.secondaryHex}"/></marker>`,
    `</defs>`,
    `<rect x="0" y="0" width="${width}" height="${height}" rx="10" fill="${palette.canvasHex}" stroke="${palette.borderHex}" stroke-width="1"/>`,
    `<rect x="${padL}" y="${padT}" width="${plotW}" height="${plotH}" fill="#FAFCFC"/>`,
    `<text x="${padL}" y="26" font-size="13" font-weight="750" fill="${palette.inkHex}">${escapeXml(formatPrettyPlotText(spec.title))}</text>`,
    // Axes
    `<line x1="${padL}" y1="${padT + plotH}" x2="${padL + plotW}" y2="${padT + plotH}" stroke="${palette.inkHex}" stroke-width="1.6"/>`,
    `<line x1="${padL}" y1="${padT + plotH}" x2="${padL}" y2="${padT}" stroke="${palette.inkHex}" stroke-width="1.6"/>`,
    `<polygon points="${padL + plotW + 6},${padT + plotH} ${padL + plotW - 2},${padT + plotH - 4} ${padL + plotW - 2},${padT + plotH + 4}" fill="${palette.inkHex}"/>`,
    `<polygon points="${padL},${padT - 6} ${padL - 4},${padT + 2} ${padL + 4},${padT + 2}" fill="${palette.inkHex}"/>`,
  ];

  const xAxisTitle = formatPrettyPlotText(re.xLabel || (mode === "heating_curve" ? "Heat Added (q)" : "Reaction Coordinate"));
  const yAxisTitle = formatPrettyPlotText(re.yLabel || (mode === "heating_curve" ? "Temperature (°C)" : "Potential Energy"));
  parts.push(`<text x="${(padL + plotW / 2).toFixed(1)}" y="${height - 14}" text-anchor="middle" font-size="11.5" font-weight="650" fill="${palette.inkHex}">${escapeXml(xAxisTitle)}</text>`);
  parts.push(`<text x="20" y="${(padT + plotH / 2).toFixed(1)}" text-anchor="middle" font-size="11.5" font-weight="650" fill="${palette.inkHex}" transform="rotate(-90 20 ${(padT + plotH / 2).toFixed(1)})">${escapeXml(yAxisTitle)}</text>`);

  if (mode === "heating_curve") {
    const n = states.length;
    const pts = states.map((s, idx) => ({
      x: padL + 22 + ((plotW - 44) * idx) / Math.max(1, n - 1),
      y: toY(s.energy),
      state: s,
    }));

    // Subtle horizontal temp dashed lines for plateaus
    for (let i = 0; i < pts.length - 1; i++) {
      const p1 = pts[i];
      const p2 = pts[i + 1];
      const isPlateau = Math.abs(p2.state.energy - p1.state.energy) <= eSpan * 0.015;
      if (isPlateau) {
        parts.push(`<line x1="${padL}" y1="${p1.y.toFixed(1)}" x2="${p1.x.toFixed(1)}" y2="${p1.y.toFixed(1)}" stroke="${palette.borderHex}" stroke-width="1" stroke-dasharray="4,3"/>`);
        parts.push(`<text x="${padL - 6}" y="${(p1.y + 3.5).toFixed(1)}" text-anchor="end" font-size="10" font-weight="650" fill="${palette.mutedHex}">${escapeXml(formatAxisNumber(p1.state.energy))}</text>`);
      }
      const segCol = isPlateau ? palette.secondaryHex : palette.accentHex;
      parts.push(`<line x1="${p1.x.toFixed(1)}" y1="${p1.y.toFixed(1)}" x2="${p2.x.toFixed(1)}" y2="${p2.y.toFixed(1)}" stroke="${segCol}" stroke-width="3" stroke-linecap="round"/>`);
      const mx = (p1.x + p2.x) / 2;
      const my = (p1.y + p2.y) / 2;
      const segLabel = p1.state.note || (isPlateau ? p1.state.label : "");
      if (segLabel) {
        const txt = formatPrettyPlotText(segLabel);
        const ly = isPlateau ? my - 10 : my - 12;
        parts.push(`<text x="${mx.toFixed(1)}" y="${ly.toFixed(1)}" text-anchor="middle" font-size="10.2" font-weight="700" fill="${segCol}">${escapeXml(txt)}</text>`);
      }
    }
    for (const p of pts) {
      parts.push(`<circle cx="${p.x.toFixed(1)}" cy="${p.y.toFixed(1)}" r="3.8" fill="${palette.inkHex}" stroke="${palette.canvasHex}" stroke-width="1.2"/>`);
      const txt = formatPrettyPlotText(p.state.label);
      if (txt) {
        parts.push(`<text x="${p.x.toFixed(1)}" y="${Math.min(padT + plotH - 6, p.y + 16).toFixed(1)}" text-anchor="middle" font-size="9.6" font-weight="650" fill="${palette.inkHex}">${escapeXml(txt)}</text>`);
      }
    }
  } else {
    // Reaction coordinate pathway
    const rState = states[0];
    const pState = states[states.length - 1];
    const isEndo = typeof re.endothermic === "boolean" ? re.endothermic : pState.energy > rState.energy;

    // Badge pill top-right
    const badgeTxt = isEndo ? "Endothermic (ΔH > 0)" : "Exothermic (ΔH < 0)";
    const badgeCol = isEndo ? palette.secondaryHex : palette.accentHex;
    const badgeBg = isEndo ? "#FFFBEB" : palette.paleHex;
    const bw = Math.ceil(badgeTxt.length * 6.4 + 18);
    parts.push(`<rect x="${(width - bw - 20).toFixed(1)}" y="11" width="${bw}" height="22" rx="11" fill="${badgeBg}" stroke="${badgeCol}" stroke-width="1.1"/>`);
    parts.push(`<text x="${(width - bw / 2 - 20).toFixed(1)}" y="25.5" text-anchor="middle" font-size="10.5" font-weight="700" fill="${badgeCol}">${escapeXml(badgeTxt)}</text>`);

    // Build control nodes across x
    const xStart = padL + 22;
    const xEnd = padL + plotW - 22;
    const platW = Math.min(82, plotW * 0.16);
    const anchors: Array<{ x: number; y: number; label: string; note?: string; energy: number }> = [];
    const inner = states.slice(1, states.length - 1);
    const leftEdge = xStart + platW;
    const rightEdge = xEnd - platW;

    anchors.push({ x: xStart, y: toY(rState.energy), label: rState.label, note: rState.note, energy: rState.energy });
    anchors.push({ x: leftEdge, y: toY(rState.energy), label: "", energy: rState.energy });
    inner.forEach((st, idx) => {
      const fx = leftEdge + ((rightEdge - leftEdge) * (idx + 1)) / (inner.length + 1);
      anchors.push({ x: fx, y: toY(st.energy), label: st.label, note: st.note, energy: st.energy });
    });
    anchors.push({ x: rightEdge, y: toY(pState.energy), label: "", energy: pState.energy });
    anchors.push({ x: xEnd, y: toY(pState.energy), label: pState.label, note: pState.note, energy: pState.energy });

    // Reference dashed lines for Reactants and Products levels
    const yR = toY(rState.energy);
    const yP = toY(pState.energy);
    parts.push(`<line x1="${leftEdge.toFixed(1)}" y1="${yR.toFixed(1)}" x2="${xEnd.toFixed(1)}" y2="${yR.toFixed(1)}" stroke="${palette.mutedHex}" stroke-width="1" stroke-dasharray="5,4"/>`);

    // Smooth cubic Bezier path
    const pathCmds: string[] = [`M ${anchors[0].x.toFixed(1)},${anchors[0].y.toFixed(1)}`, `L ${anchors[1].x.toFixed(1)},${anchors[1].y.toFixed(1)}`];
    for (let i = 1; i < anchors.length - 2; i++) {
      const a = anchors[i];
      const b = anchors[i + 1];
      const midX = (a.x + b.x) / 2;
      pathCmds.push(`C ${midX.toFixed(1)},${a.y.toFixed(1)} ${midX.toFixed(1)},${b.y.toFixed(1)} ${b.x.toFixed(1)},${b.y.toFixed(1)}`);
    }
    pathCmds.push(`L ${anchors[anchors.length - 1].x.toFixed(1)},${anchors[anchors.length - 1].y.toFixed(1)}`);

    // Optional catalyzed pathway
    if (typeof re.catalyzedPeakEnergy === "number" && Number.isFinite(re.catalyzedPeakEnergy)) {
      const catX = (leftEdge + rightEdge) / 2;
      const catY = toY(re.catalyzedPeakEnergy);
      const m1 = (leftEdge + catX) / 2;
      const m2 = (catX + rightEdge) / 2;
      parts.push(`<path d="M ${leftEdge.toFixed(1)},${yR.toFixed(1)} C ${m1.toFixed(1)},${yR.toFixed(1)} ${m1.toFixed(1)},${catY.toFixed(1)} ${catX.toFixed(1)},${catY.toFixed(1)} C ${m2.toFixed(1)},${catY.toFixed(1)} ${m2.toFixed(1)},${yP.toFixed(1)} ${rightEdge.toFixed(1)},${yP.toFixed(1)}" fill="none" stroke="${palette.secondaryHex}" stroke-width="2.2" stroke-dasharray="6,4"/>`);
      parts.push(`<text x="${(catX + 12).toFixed(1)}" y="${(catY + 14).toFixed(1)}" font-size="10" font-weight="700" fill="${palette.secondaryHex}">Catalyzed</text>`);
    }

    parts.push(`<path d="${pathCmds.join(" ")}" fill="none" stroke="${palette.accentHex}" stroke-width="3" stroke-linecap="round" stroke-linejoin="round"/>`);

    // Primary peak (highest inner state) for Ea arrow
    let peakAnchor = anchors[2];
    for (let i = 2; i < anchors.length - 2; i++) {
      if (anchors[i].energy > peakAnchor.energy) peakAnchor = anchors[i];
    }
    if (peakAnchor && peakAnchor.energy > rState.energy) {
      const eaX = peakAnchor.x;
      parts.push(`<line x1="${eaX.toFixed(1)}" y1="${(yR - 2).toFixed(1)}" x2="${eaX.toFixed(1)}" y2="${(peakAnchor.y + 4).toFixed(1)}" stroke="${palette.accentHex}" stroke-width="1.6" marker-start="url(#${arrowId})" marker-end="url(#${arrowId})"/>`);
      const eaTxt = formatPrettyPlotText(re.eaLabel || "Ea");
      const eaMidY = (yR + peakAnchor.y) / 2;
      const tw = Math.ceil(eaTxt.length * 6.5 + 12);
      parts.push(`<rect x="${(eaX + 6).toFixed(1)}" y="${(eaMidY - 9).toFixed(1)}" width="${tw}" height="18" rx="4" fill="${palette.canvasHex}" fill-opacity="0.93" stroke="${palette.borderHex}" stroke-width="0.6"/>`);
      parts.push(`<text x="${(eaX + 6 + tw / 2).toFixed(1)}" y="${(eaMidY + 3.5).toFixed(1)}" text-anchor="middle" font-size="10.5" font-weight="750" fill="${palette.accentHex}">${escapeXml(eaTxt)}</text>`);
    }

    // Delta H arrow between Reactants line and Products plateau
    if (Math.abs(yP - yR) > 10) {
      const dhX = rightEdge + platW * 0.48;
      parts.push(`<line x1="${dhX.toFixed(1)}" y1="${yR.toFixed(1)}" x2="${dhX.toFixed(1)}" y2="${yP.toFixed(1)}" stroke="${palette.secondaryHex}" stroke-width="1.8" marker-end="url(#${arrowSecId})"/>`);
      const dhTxt = formatPrettyPlotText(re.deltaHLabel || "ΔH");
      const dhMidY = (yR + yP) / 2;
      const tw = Math.ceil(dhTxt.length * 6.4 + 12);
      const bx = Math.min(padL + plotW - tw - 4, dhX - tw / 2);
      parts.push(`<rect x="${bx.toFixed(1)}" y="${(dhMidY - 9).toFixed(1)}" width="${tw}" height="18" rx="4" fill="${palette.canvasHex}" fill-opacity="0.94" stroke="${palette.borderHex}" stroke-width="0.6"/>`);
      parts.push(`<text x="${(bx + tw / 2).toFixed(1)}" y="${(dhMidY + 3.5).toFixed(1)}" text-anchor="middle" font-size="10.5" font-weight="750" fill="${palette.secondaryHex}">${escapeXml(dhTxt)}</text>`);
    }

    // State labels
    parts.push(`<text x="${(xStart + platW / 2).toFixed(1)}" y="${(yR - 9).toFixed(1)}" text-anchor="middle" font-size="11" font-weight="750" fill="${palette.inkHex}">${escapeXml(formatPrettyPlotText(rState.label))}</text>`);
    const pLabelY = isEndo ? yP - 10 : Math.min(padT + plotH - 8, yP + 16);
    parts.push(`<text x="${(rightEdge + platW / 2).toFixed(1)}" y="${pLabelY.toFixed(1)}" text-anchor="middle" font-size="11" font-weight="750" fill="${palette.inkHex}">${escapeXml(formatPrettyPlotText(pState.label))}</text>`);
    for (let i = 2; i < anchors.length - 2; i++) {
      const a = anchors[i];
      if (!a.label) continue;
      const isPeak = a.energy >= anchors[i - 1].energy && a.energy >= anchors[i + 1].energy;
      const ly = isPeak ? Math.max(padT + 14, a.y - 10) : Math.min(padT + plotH - 8, a.y + 16);
      parts.push(`<text x="${a.x.toFixed(1)}" y="${ly.toFixed(1)}" text-anchor="middle" font-size="10.5" font-weight="700" fill="${palette.inkHex}">${escapeXml(formatPrettyPlotText(a.label))}</text>`);
    }
  }

  parts.push(`</svg>`);
  return parts.join("");
}

function wrapVisualLines(raw: string, maxChars = 22, maxLines = 3): string[] {
  const words = formatPrettyPlotText(raw).trim().split(/\s+/).filter(Boolean);
  if (words.length === 0) return [""];
  const lines: string[] = [];
  let cur = "";
  for (const w of words) {
    if (!cur) {
      cur = w;
    } else if (cur.length + 1 + w.length <= maxChars) {
      cur += ` ${w}`;
    } else {
      lines.push(cur);
      cur = w;
      if (lines.length >= maxLines - 1) break;
    }
  }
  if (cur && lines.length < maxLines) lines.push(cur);
  // If words remain, append cleanly to last line with truncation guard
  const usedWords = lines.join(" ").split(/\s+/).length;
  if (usedWords < words.length && lines.length > 0) {
    const rest = words.slice(usedWords).join(" ");
    const combined = `${lines[lines.length - 1]} ${rest}`;
    lines[lines.length - 1] = combined.length > maxChars + 4 ? `${combined.slice(0, maxChars + 2)}…` : combined;
  }
  return lines;
}

interface PlacedProtocolNode {
  node: TutorialProtocolFlowNode;
  col: number;
  row: number;
}

interface ProtocolFlowEdge {
  fromId: string;
  toId: string;
  branch: "next" | "yes" | "no";
}

function layoutProtocolFlow(nodes: TutorialProtocolFlowNode[]): {
  placed: PlacedProtocolNode[];
  edges: ProtocolFlowEdge[];
  colCount: number;
  rowCount: number;
} {
  if (!nodes || nodes.length === 0) {
    return { placed: [], edges: [], colCount: 1, rowCount: 1 };
  }
  const byId = new Map<string, TutorialProtocolFlowNode>(nodes.map(n => [n.id, n]));
  const placedMap = new Map<string, PlacedProtocolNode>();
  const occupied = new Set<string>();

  const claimCell = (desiredCol: number, desiredRow: number): { col: number; row: number } => {
    let row = Math.max(0, desiredRow);
    let col = Math.max(0, Math.min(2, desiredCol));
    while (occupied.has(`${col}:${row}`)) {
      if (!occupied.has(`${Math.min(2, col + 1)}:${row}`)) {
        col = Math.min(2, col + 1);
        break;
      }
      row++;
    }
    occupied.add(`${col}:${row}`);
    return { col, row };
  };

  const startNode = nodes.find(n => n.kind === "start") || nodes[0];
  const queue: Array<{ id: string; col: number; row: number }> = [{ id: startNode.id, col: 0, row: 0 }];

  while (queue.length > 0) {
    const item = queue.shift()!;
    if (placedMap.has(item.id)) continue;
    const node = byId.get(item.id);
    if (!node) continue;
    const cell = claimCell(item.col, item.row);
    placedMap.set(node.id, { node, col: cell.col, row: cell.row });

    if (node.yesNext && byId.has(node.yesNext) && !placedMap.has(node.yesNext)) {
      queue.push({ id: node.yesNext, col: cell.col, row: cell.row + 1 });
    }
    if (node.noNext && byId.has(node.noNext) && !placedMap.has(node.noNext)) {
      const noCol = node.yesNext ? Math.min(2, cell.col + 1) : cell.col;
      queue.push({ id: node.noNext, col: noCol, row: cell.row + 1 });
    }
    if (node.next && byId.has(node.next) && !placedMap.has(node.next)) {
      queue.push({ id: node.next, col: cell.col, row: cell.row + 1 });
    }
  }

  // Place any remaining unvisited nodes cleanly below
  let maxRow = 0;
  for (const p of placedMap.values()) maxRow = Math.max(maxRow, p.row);
  for (const n of nodes) {
    if (placedMap.has(n.id)) continue;
    maxRow++;
    const cell = claimCell(0, maxRow);
    placedMap.set(n.id, { node: n, col: cell.col, row: cell.row });
  }

  const placed = Array.from(placedMap.values());
  let maxCol = 0;
  maxRow = 0;
  for (const p of placed) {
    maxCol = Math.max(maxCol, p.col);
    maxRow = Math.max(maxRow, p.row);
  }

  const edges: ProtocolFlowEdge[] = [];
  for (const p of placed) {
    if (p.node.next && placedMap.has(p.node.next)) edges.push({ fromId: p.node.id, toId: p.node.next, branch: "next" });
    if (p.node.yesNext && placedMap.has(p.node.yesNext)) edges.push({ fromId: p.node.id, toId: p.node.yesNext, branch: "yes" });
    if (p.node.noNext && placedMap.has(p.node.noNext)) edges.push({ fromId: p.node.id, toId: p.node.noNext, branch: "no" });
  }

  return { placed, edges, colCount: maxCol + 1, rowCount: maxRow + 1 };
}

function renderProtocolFlowSvg(spec: TutorialPlotSpec, palette: TutorialPalette): string {
  const pf: TutorialProtocolFlowSpec = spec.protocolFlow || { nodes: [] };
  const layout = layoutProtocolFlow(pf.nodes || []);
  const colW = layout.colCount === 1 ? 300 : layout.colCount === 2 ? 256 : 194;
  const colGap = layout.colCount >= 3 ? 22 : 44;
  const boxW = layout.colCount >= 3 ? 174 : 216;
  const boxH = 54;
  const diamondW = layout.colCount >= 3 ? 186 : 228;
  const diamondH = 66;
  const rowStep = 100;
  const headerH = 52;
  const padX = 28;
  const gridW = layout.colCount * colW + Math.max(0, layout.colCount - 1) * colGap;
  const width = Math.max(540, gridW + padX * 2);
  const offsetX = (width - gridW) / 2;
  const height = headerH + layout.rowCount * rowStep + 20;
  const arrId = `pf-arr-${Math.abs(hashString(spec.title)).toString(36)}`;

  const centerOf = (p: PlacedProtocolNode) => ({
    x: offsetX + p.col * (colW + colGap) + colW / 2,
    y: headerH + 34 + p.row * rowStep,
    hw: (p.node.kind === "decision" ? diamondW : boxW) / 2,
    hh: (p.node.kind === "decision" ? diamondH : boxH) / 2,
  });
  const byId = new Map<string, PlacedProtocolNode>(layout.placed.map(p => [p.node.id, p]));

  const parts: string[] = [
    `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ${width} ${height}" width="100%" role="img" aria-label="${escapeXml(spec.title)}" style="display:block;max-width:680px;margin:0 auto;font-family:-apple-system,BlinkMacSystemFont,'SF Pro Text','Inter',sans-serif;">`,
    `<defs><marker id="${arrId}" viewBox="0 0 10 10" refX="8.5" refY="5" markerWidth="6.5" markerHeight="6.5" orient="auto"><path d="M 0 1.5 L 10 5 L 0 8.5 z" fill="${palette.inkHex}"/></marker></defs>`,
    `<rect x="0" y="0" width="${width}" height="${height}" rx="10" fill="${palette.canvasHex}" stroke="${palette.borderHex}" stroke-width="1"/>`,
    `<text x="20" y="27" font-size="13" font-weight="750" fill="${palette.inkHex}">${escapeXml(formatPrettyPlotText(spec.title))}</text>`,
  ];

  if (pf.standard) {
    const stdTxt = formatPrettyPlotText(pf.standard);
    const sw = Math.max(64, Math.ceil(stdTxt.length * 6.8 + 20));
    parts.push(`<rect x="${(width - sw - 18).toFixed(1)}" y="11" width="${sw}" height="22" rx="11" fill="${palette.accentHex}"/>`);
    parts.push(`<text x="${(width - sw / 2 - 18).toFixed(1)}" y="25.5" text-anchor="middle" font-size="10.5" font-weight="750" fill="#FFFFFF">${escapeXml(stdTxt)}</text>`);
  }

  // Edges drawn behind nodes
  for (const edge of layout.edges) {
    const fromP = byId.get(edge.fromId);
    const toP = byId.get(edge.toId);
    if (!fromP || !toP) continue;
    const a = centerOf(fromP);
    const b = centerOf(toP);
    const edgeCol = edge.branch === "no" ? "#DC2626" : edge.branch === "yes" ? palette.accentHex : palette.inkHex;

    let labelX = (a.x + b.x) / 2;
    let labelY = (a.y + b.y) / 2;

    if (Math.abs(a.x - b.x) < 1 && b.y > a.y) {
      const y1 = a.y + a.hh;
      const y2 = b.y - b.hh - 2;
      parts.push(`<line x1="${a.x.toFixed(1)}" y1="${y1.toFixed(1)}" x2="${b.x.toFixed(1)}" y2="${y2.toFixed(1)}" stroke="${edgeCol}" stroke-width="1.8" marker-end="url(#${arrId})"/>`);
      labelX = a.x;
      labelY = (y1 + y2) / 2;
    } else if (b.y > a.y) {
      const sx = b.x > a.x ? a.x + a.hw : a.x - a.hw;
      const sy = a.y;
      const ex = b.x;
      const ey = b.y - b.hh - 2;
      parts.push(`<path d="M ${sx.toFixed(1)},${sy.toFixed(1)} L ${ex.toFixed(1)},${sy.toFixed(1)} L ${ex.toFixed(1)},${ey.toFixed(1)}" fill="none" stroke="${edgeCol}" stroke-width="1.8" stroke-linejoin="round" marker-end="url(#${arrId})"/>`);
      labelX = (sx + ex) / 2;
      labelY = sy;
    } else {
      // Back-edge or same-row connector
      const sx = b.x >= a.x ? a.x + a.hw : a.x - a.hw;
      const ex = b.x >= a.x ? b.x - b.hw - 2 : b.x + b.hw + 2;
      parts.push(`<line x1="${sx.toFixed(1)}" y1="${a.y.toFixed(1)}" x2="${ex.toFixed(1)}" y2="${b.y.toFixed(1)}" stroke="${edgeCol}" stroke-width="1.8" marker-end="url(#${arrId})"/>`);
      labelX = (sx + ex) / 2;
      labelY = (a.y + b.y) / 2;
    }

    if (edge.branch === "yes" || edge.branch === "no") {
      const bTxt = edge.branch === "yes" ? "YES" : "NO";
      const bg = edge.branch === "yes" ? palette.paleHex : "#FEF2F2";
      parts.push(`<rect x="${(labelX - 18).toFixed(1)}" y="${(labelY - 8.5).toFixed(1)}" width="36" height="17" rx="8.5" fill="${bg}" stroke="${edgeCol}" stroke-width="1"/>`);
      parts.push(`<text x="${labelX.toFixed(1)}" y="${(labelY + 3.5).toFixed(1)}" text-anchor="middle" font-size="9.5" font-weight="750" fill="${edgeCol}">${bTxt}</text>`);
    }
  }

  // Nodes
  for (const p of layout.placed) {
    const c = centerOf(p);
    const kind = p.node.kind || "step";
    const lines = wrapVisualLines(p.node.label, kind === "decision" ? 20 : 25, 3);

    let fill = "#FFFFFF";
    let stroke = palette.inkHex;
    let textCol = palette.inkHex;
    let rx = 8;

    if (kind === "start") {
      fill = palette.inkHex;
      stroke = palette.inkHex;
      textCol = "#FFFFFF";
      rx = 22;
    } else if (kind === "decision") {
      fill = palette.paleHex;
      stroke = palette.accentHex;
      textCol = palette.inkHex;
    } else if (kind === "action") {
      fill = palette.paleHex;
      stroke = palette.accentHex;
      textCol = palette.inkHex;
    } else if (kind === "alert") {
      fill = "#FEF2F2";
      stroke = "#DC2626";
      textCol = "#991B1B";
    }

    if (kind === "decision") {
      const pts = `${c.x.toFixed(1)},${(c.y - c.hh).toFixed(1)} ${(c.x + c.hw).toFixed(1)},${c.y.toFixed(1)} ${c.x.toFixed(1)},${(c.y + c.hh).toFixed(1)} ${(c.x - c.hw).toFixed(1)},${c.y.toFixed(1)}`;
      parts.push(`<polygon points="${pts}" fill="${fill}" stroke="${stroke}" stroke-width="2" stroke-linejoin="round"/>`);
    } else {
      parts.push(`<rect x="${(c.x - c.hw).toFixed(1)}" y="${(c.y - c.hh).toFixed(1)}" width="${(c.hw * 2).toFixed(1)}" height="${(c.hh * 2).toFixed(1)}" rx="${rx}" fill="${fill}" stroke="${stroke}" stroke-width="${kind === "alert" ? "2.1" : "1.7"}"/>`);
    }

    const lineHeight = 13.5;
    const textStartY = c.y - ((lines.length - 1) * lineHeight) / 2 + 4;
    lines.forEach((ln, lIdx) => {
      parts.push(`<text x="${c.x.toFixed(1)}" y="${(textStartY + lIdx * lineHeight).toFixed(1)}" text-anchor="middle" font-size="11" font-weight="${kind === "start" || kind === "alert" ? "750" : "650"}" fill="${textCol}">${escapeXml(ln)}</text>`);
    });

    // High-contrast threshold pill badge
    if (p.node.threshold) {
      const tTxt = formatPrettyPlotText(p.node.threshold);
      const tw = Math.max(46, Math.ceil(tTxt.length * 6.3 + 14));
      const tx = Math.min(width - tw - 6, c.x + c.hw - tw + 10);
      const ty = c.y - c.hh - 9;
      const pillFill = kind === "alert" ? "#DC2626" : "#FEF3C7";
      const pillStroke = kind === "alert" ? "#991B1B" : "#D97706";
      const pillText = kind === "alert" ? "#FFFFFF" : "#92400E";
      parts.push(`<rect x="${tx.toFixed(1)}" y="${ty.toFixed(1)}" width="${tw}" height="18" rx="9" fill="${pillFill}" stroke="${pillStroke}" stroke-width="1.1"/>`);
      parts.push(`<text x="${(tx + tw / 2).toFixed(1)}" y="${(ty + 12.2).toFixed(1)}" text-anchor="middle" font-size="9.5" font-weight="750" fill="${pillText}">${escapeXml(tTxt)}</text>`);
    }
  }

  parts.push(`</svg>`);
  return parts.join("");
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

export function renderPlotToPgfplotsTex(
  spec: TutorialPlotSpec,
  opts?: { compactHeight?: boolean },
): string {
  if (spec.kind === "polar") {
    return renderPolarPgfTex(spec);
  }
  if (spec.kind === "train_track") {
    return renderTrainTrackPgfTex(spec);
  }
  if (spec.kind === "orbital_diagram") {
    return renderOrbitalDiagramPgfTex(spec);
  }
  if (spec.kind === "lewis_vsepr") {
    return renderLewisVseprPgfTex(spec);
  }
  if (spec.kind === "reaction_energy") {
    return renderReactionEnergyPgfTex(spec);
  }
  if (spec.kind === "protocol_flow") {
    return renderProtocolFlowPgfTex(spec);
  }
  if (spec.kind === "organic_structure") {
    const orgSpec: OrganicStructureSpec = {
      ...(spec.organicStructure || {}),
      title: spec.organicStructure?.title ?? spec.title,
      caption: spec.organicStructure?.caption ?? spec.caption,
    };
    return renderOrganicStructureTex(orgSpec);
  }
  const bounds = resolvePlotBounds(spec);
  if (spec.kind === "number_line") {
    return renderNumberLinePgfTex(spec, bounds.xMin, bounds.xMax);
  }
  if (spec.kind === "unit_circle") {
    return renderUnitCirclePgfTex(spec);
  }
  if (spec.kind === "geometry") {
    return renderGeometryPgfTex(spec, bounds);
  }

  const xTicks = buildTicks(bounds.xMin, bounds.xMax, Boolean(spec.piTicksX));
  const yTicks = buildTicks(bounds.yMin, bounds.yMax, false);
  const labeledCurves = [
    ...(spec.curves || []).filter(c => Boolean(c.label && compileSafeMathFunction(c.expr))),
    ...(spec.parametricCurves || []).filter(pc => Boolean(pc.label && compileSafeMathFunction(pc.xExpr) && compileSafeMathFunction(pc.yExpr))),
  ];
  const legendBelow = labeledCurves.length >= 2 || labeledCurves.some(c => (c.label || "").length > 18);
  const axisHeight = opts?.compactHeight ? "4.8cm" : "5.6cm";
  const lines: string[] = [];

  lines.push("\\begin{center}");
  lines.push("\\begin{minipage}{\\linewidth}\\centering");
  lines.push("\\begin{tikzpicture}");
  lines.push("\\begin{axis}[");
  lines.push("  width=0.86\\linewidth,");
  lines.push(`  height=${axisHeight},`);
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
  lines.push("  title style={font=\\small, text=TutInk, yshift=2pt},");
  if (legendBelow) {
    lines.push("  legend style={at={(0.5,-0.24)}, anchor=north, legend columns=2, column sep=8pt, font=\\scriptsize, fill=white, draw=TutBorder},");
  } else {
    lines.push("  legend pos=north east,");
    lines.push("  legend style={font=\\scriptsize, fill=white, fill opacity=0.92, draw=TutBorder},");
  }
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

  // Guide lines (axes of symmetry / asymptotes) with offset opaque pill labels so they never sit on lines
  const xSpan = Math.max(1e-6, bounds.xMax - bounds.xMin);
  const ySpan = Math.max(1e-6, bounds.yMax - bounds.yMin);
  for (const vl of spec.verticalLines || []) {
    if (!Number.isFinite(vl.value)) continue;
    const style = vl.style === "solid" ? "" : vl.style === "dotted" ? ", dotted" : ", dashed";
    lines.push(`\\draw[TutMuted, line width=0.8pt${style}] (axis cs:${vl.value},${bounds.yMin}) -- (axis cs:${vl.value},${bounds.yMax});`);
    if (vl.label) {
      const nearRight = (bounds.xMax - vl.value) / xSpan < 0.24;
      const anchorOpt = nearRight ? "anchor=east, xshift=-4pt" : "anchor=west, xshift=4pt";
      const labelY = bounds.yMax - ySpan * 0.11;
      lines.push(`\\node[${anchorOpt}, font=\\scriptsize\\bfseries, text=TutMuted, fill=white, fill opacity=0.95, text opacity=1, inner sep=1.8pt, rounded corners=1.5pt] at (axis cs:${vl.value},${labelY.toFixed(4)}) {${escapeTexPlotText(vl.label)}};`);
    }
  }
  for (const hl of spec.horizontalLines || []) {
    if (!Number.isFinite(hl.value)) continue;
    const style = hl.style === "solid" ? "" : hl.style === "dotted" ? ", dotted" : ", dashed";
    lines.push(`\\draw[TutMuted, line width=0.8pt${style}] (axis cs:${bounds.xMin},${hl.value}) -- (axis cs:${bounds.xMax},${hl.value});`);
    if (hl.label) {
      const nearTop = (bounds.yMax - hl.value) / ySpan < 0.18;
      const anchorOpt = nearTop ? "anchor=north west, yshift=-3pt" : "anchor=south west, yshift=3pt";
      const labelX = bounds.xMin + xSpan * 0.04;
      lines.push(`\\node[${anchorOpt}, font=\\scriptsize\\bfseries, text=TutMuted, fill=white, fill opacity=0.95, text opacity=1, inner sep=1.8pt, rounded corners=1.5pt] at (axis cs:${labelX.toFixed(4)},${hl.value}) {${escapeTexPlotText(hl.label)}};`);
    }
  }

  // Area-between-two-curves shaded regions (drawn behind curves using pure closed coordinate polygons)
  (spec.shadedRegions || []).forEach((reg, idx) => {
    const topFn = compileSafeMathFunction(reg.topExpr);
    const botFn = compileSafeMathFunction(reg.bottomExpr);
    if (!topFn || !botFn || !Number.isFinite(reg.xMin) || !Number.isFinite(reg.xMax) || reg.xMax <= reg.xMin) return;
    const poly = sampleShadedBetweenPolygon(
      topFn,
      botFn,
      Math.max(bounds.xMin, reg.xMin),
      Math.min(bounds.xMax, reg.xMax),
      bounds.yMin,
      bounds.yMax,
      90,
    );
    if (poly.length < 3) return;
    const col = pgfColorName(idx);
    const coords = poly.map(p => `(${p.x.toFixed(4)},${p.y.toFixed(4)})`).join(" ");
    lines.push(`\\addplot[draw=none, fill=${col}, fill opacity=0.16, forget plot] coordinates { ${coords} } \\closedcycle;`);
    if (reg.label) {
      const midX = (Math.max(bounds.xMin, reg.xMin) + Math.min(bounds.xMax, reg.xMax)) / 2;
      const yt = topFn(midX);
      const yb = botFn(midX);
      if (Number.isFinite(yt) && Number.isFinite(yb)) {
        lines.push(`\\node[font=\\scriptsize\\bfseries, text=${col}, fill=white, fill opacity=0.9, text opacity=1, inner sep=1.6pt, rounded corners=1.5pt] at (axis cs:${midX.toFixed(4)},${((yt + yb) / 2).toFixed(4)}) {${escapeTexPlotText(reg.label)}};`);
      }
    }
  });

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
        lines.push(`\\addlegendentry{${escapeTexPlotText(curve.label, { preferFullMath: true })}}`);
      }
    });
  });

  // Parametric / Conic curves sampled safely to coordinates
  (spec.parametricCurves || []).forEach((pc, idx) => {
    const fx = compileSafeMathFunction(pc.xExpr);
    const fy = compileSafeMathFunction(pc.yExpr);
    if (!fx || !fy || !Number.isFinite(pc.tMin) || !Number.isFinite(pc.tMax) || pc.tMax <= pc.tMin) return;
    const col = pgfColorName((spec.curves?.length || 0) + idx);
    const dashOpt = pc.style === "dashed" ? ", dashed" : pc.style === "dotted" ? ", dotted" : "";
    const segments = sampleParametricSegments(fx, fy, pc.tMin, pc.tMax, bounds.xMin, bounds.xMax, bounds.yMin, bounds.yMax, 180);
    segments.forEach((seg, segIdx) => {
      const coords = seg.map(p => `(${p.x.toFixed(4)},${p.y.toFixed(4)})`).join(" ");
      const forget = segIdx > 0 || !pc.label ? ", forget plot" : "";
      lines.push(`\\addplot[${col}, line width=1.45pt${dashOpt}${forget}] coordinates { ${coords} };`);
      if (segIdx === 0 && pc.label) {
        lines.push(`\\addlegendentry{${escapeTexPlotText(pc.label, { preferFullMath: true })}}`);
      }
    });
  });

  // Key labeled points with edge- and asymptote-aware anchor nudging so labels stay crisp and inside bounds
  const verticalAsymptotes = (spec.verticalLines || []).map(v => v.value).filter(Number.isFinite);
  for (const pt of spec.points || []) {
    if (!Number.isFinite(pt.x) || !Number.isFinite(pt.y)) continue;
    if (pt.x < bounds.xMin || pt.x > bounds.xMax || pt.y < bounds.yMin || pt.y > bounds.yMax) continue;
    const markOpts =
      pt.style === "open"
        ? "only marks, mark=*, mark size=2.3pt, mark options={fill=white, draw=TutInk, line width=0.9pt}"
        : "only marks, mark=*, mark size=2.2pt, mark options={fill=TutInk, draw=white, line width=0.6pt}";
    lines.push(`\\addplot[${markOpts}, forget plot] coordinates { (${pt.x.toFixed(4)},${pt.y.toFixed(4)}) };`);
    if (pt.label) {
      const resolvedAnchor = resolvePgfPointAnchor(pt, bounds, xSpan, ySpan, verticalAsymptotes);
      lines.push(
        `\\node[${pgfAnchor(resolvedAnchor)}, font=\\scriptsize\\bfseries, text=TutInk, fill=white, fill opacity=0.93, text opacity=1, inner sep=1.6pt, rounded corners=1.5pt] at (axis cs:${pt.x.toFixed(4)},${pt.y.toFixed(4)}) {${escapeTexPlotText(pt.label)}};`,
      );
    }
  }

  lines.push("\\end{axis}");
  lines.push("\\end{tikzpicture}");
  if (spec.caption || spec.outOfWindowNote) {
    const captionBits = [spec.caption, spec.outOfWindowNote].filter(Boolean).join(" ");
    lines.push(`\\par\\vspace{3pt}{\\footnotesize\\color{TutMuted}${escapeTexPlotText(captionBits)}}`);
  }
  lines.push("\\end{minipage}");
  lines.push("\\end{center}");
  return lines.join("\n");
}

function resolvePgfPointAnchor(
  pt: TutorialPlotPoint,
  bounds: { xMin: number; xMax: number; yMin: number; yMax: number },
  xSpan: number,
  ySpan: number,
  verticalAsymptotes: number[],
): PlotLabelAnchor {
  let anchor: PlotLabelAnchor = pt.anchor || "above_right";
  const relX = (pt.x - bounds.xMin) / xSpan;
  const relY = (pt.y - bounds.yMin) / ySpan;

  // Flip away from plot frame edges so labels never crowd or clip against axes
  if (relY < 0.16 && anchor.includes("below")) {
    anchor = anchor.replace("below", "above") as PlotLabelAnchor;
  } else if (relY > 0.86 && anchor.includes("above")) {
    anchor = anchor.replace("above", "below") as PlotLabelAnchor;
  }
  if (relX > 0.82 && anchor.includes("right")) {
    anchor = anchor.replace("right", "left") as PlotLabelAnchor;
  } else if (relX < 0.18 && anchor.includes("left")) {
    anchor = anchor.replace("left", "right") as PlotLabelAnchor;
  }

  // Nudge away from an immediately adjacent vertical asymptote (e.g. (4/3, 0) right of VA x = 1)
  for (const va of verticalAsymptotes) {
    const dx = (pt.x - va) / xSpan;
    if (dx > 0 && dx < 0.10 && (anchor === "left" || anchor === "above_left" || anchor === "below_left" || anchor === "above")) {
      anchor = relY > 0.7 ? "below_right" : "above_right";
    } else if (dx < 0 && dx > -0.10 && (anchor === "right" || anchor === "above_right" || anchor === "below_right" || anchor === "above")) {
      anchor = relY > 0.7 ? "below_left" : "above_left";
    }
  }
  return anchor;
}

function renderNumberLinePgfTex(spec: TutorialPlotSpec, xMin: number, xMax: number): string {
  const ticks = buildTicks(xMin, xMax, Boolean(spec.piTicksX));
  const scale = 11.5 / Math.max(1e-6, xMax - xMin);
  const mapX = (x: number) => Number(((x - xMin) * scale).toFixed(3));
  const lines: string[] = [
    "\\begin{center}",
    "\\begin{minipage}{\\linewidth}\\centering",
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
    lines.push(`\\par\\vspace{3pt}{\\footnotesize\\color{TutMuted}${escapeTexPlotText(spec.caption)}}`);
  }
  lines.push("\\end{minipage}");
  lines.push("\\end{center}");
  return lines.join("\n");
}

function renderUnitCirclePgfTex(spec: TutorialPlotSpec): string {
  const r = 2.25;
  const lines: string[] = [
    "\\begin{center}",
    "\\begin{minipage}{\\linewidth}\\centering",
    `{\\small\\bfseries\\color{TutInk}${escapeTexPlotText(spec.title)}}\\par\\vspace{4pt}`,
    "\\begin{tikzpicture}",
    `\\draw[->, TutInk!80, line width=0.8pt] (${(-r - 0.7).toFixed(2)},0) -- (${(r + 0.7).toFixed(2)},0) node[right, font=\\scriptsize\\bfseries] {$x$};`,
    `\\draw[->, TutInk!80, line width=0.8pt] (0,${(-r - 0.7).toFixed(2)}) -- (0,${(r + 0.7).toFixed(2)}) node[above, font=\\scriptsize\\bfseries] {$y$};`,
    `\\draw[TutAccent, line width=1.35pt] (0,0) circle (${r}cm);`,
  ];

  const angles = (spec.unitAngles && spec.unitAngles.length > 0)
    ? spec.unitAngles
    : [
        { deg: 0, label: "$0$", coordLabel: "$(1,0)$" },
        { deg: 90, label: "$\\frac{\\pi}{2}$", coordLabel: "$(0,1)$" },
        { deg: 180, label: "$\\pi$", coordLabel: "$(-1,0)$" },
        { deg: 270, label: "$\\frac{3\\pi}{2}$", coordLabel: "$(0,-1)$" },
      ];

  for (const ang of angles) {
    const rad = (ang.deg * Math.PI) / 180;
    const px = Number((r * Math.cos(rad)).toFixed(3));
    const py = Number((r * Math.sin(rad)).toFixed(3));
    const col = ang.highlight ? "TutSecondary" : "TutAccent";
    if (ang.showReferenceTriangle) {
      lines.push(`\\filldraw[fill=${col}!14, draw=${col}, dashed, line width=0.8pt] (0,0) -- (${px},0) -- (${px},${py}) -- cycle;`);
    }
    lines.push(`\\draw[${col}, line width=${ang.highlight ? "1.45pt" : "0.95pt"}] (0,0) -- (${px},${py});`);
    lines.push(`\\filldraw[fill=${col}, draw=white, line width=0.6pt] (${px},${py}) circle (2.2pt);`);
    const labelText = [ang.label, ang.coordLabel].filter(Boolean).map(t => escapeTexPlotText(t!)).join(" ");
    if (labelText) {
      const lx = Number(((r + 0.42) * Math.cos(rad)).toFixed(3));
      const ly = Number(((r + 0.42) * Math.sin(rad)).toFixed(3));
      const anchor = Math.cos(rad) > 0.25 ? "west" : Math.cos(rad) < -0.25 ? "east" : (Math.sin(rad) >= 0 ? "south" : "north");
      lines.push(`\\node[anchor=${anchor}, font=\\scriptsize\\bfseries, text=${ang.highlight ? "TutSecondary" : "TutInk"}] at (${lx},${ly}) {${labelText}};`);
    }
  }

  lines.push("\\end{tikzpicture}");
  if (spec.caption) {
    lines.push(`\\par\\vspace{3pt}{\\footnotesize\\color{TutMuted}${escapeTexPlotText(spec.caption)}}`);
  }
  lines.push("\\end{minipage}");
  lines.push("\\end{center}");
  return lines.join("\n");
}

function renderGeometryPgfTex(
  spec: TutorialPlotSpec,
  bounds: { xMin: number; xMax: number; yMin: number; yMax: number },
): string {
  const spanX = Math.max(1e-6, bounds.xMax - bounds.xMin);
  const spanY = Math.max(1e-6, bounds.yMax - bounds.yMin);
  const scale = Math.min(8.2 / spanX, 4.8 / spanY);
  const mx = (x: number) => Number(((x - bounds.xMin) * scale).toFixed(3));
  const my = (y: number) => Number(((y - bounds.yMin) * scale).toFixed(3));

  const lines: string[] = [
    "\\begin{center}",
    "\\begin{minipage}{\\linewidth}\\centering",
    `{\\small\\bfseries\\color{TutInk}${escapeTexPlotText(spec.title)}}\\par\\vspace{4pt}`,
    "\\begin{tikzpicture}",
  ];

  for (const poly of spec.polygons || []) {
    if (!poly.vertices || poly.vertices.length < 3) continue;
    const pts = poly.vertices.map(v => `(${mx(v.x)},${my(v.y)})`).join(" -- ");
    lines.push(`\\filldraw[fill=TutPale!85, draw=TutInk, line width=1.1pt, line join=round] ${pts} -- cycle;`);
  }

  for (const a of spec.angles || []) {
    const vx = mx(a.vx);
    const vy = my(a.vy);
    const dx1 = mx(a.p1x) - vx;
    const dy1 = my(a.p1y) - vy;
    const dx2 = mx(a.p2x) - vx;
    const dy2 = my(a.p2y) - vy;
    const l1 = Math.hypot(dx1, dy1) || 1;
    const l2 = Math.hypot(dx2, dy2) || 1;
    const n1x = dx1 / l1;
    const n1y = dy1 / l1;
    const n2x = dx2 / l2;
    const n2y = dy2 / l2;
    if (a.rightAngle) {
      const s = 0.28;
      lines.push(
        `\\draw[TutSecondary, line width=0.9pt] (${(vx + n1x * s).toFixed(3)},${(vy + n1y * s).toFixed(3)}) -- (${(vx + (n1x + n2x) * s).toFixed(3)},${(vy + (n1y + n2y) * s).toFixed(3)}) -- (${(vx + n2x * s).toFixed(3)},${(vy + n2y * s).toFixed(3)});`,
      );
    } else {
      const a1 = (Math.atan2(dy1, dx1) * 180) / Math.PI;
      let a2 = (Math.atan2(dy2, dx2) * 180) / Math.PI;
      let diff = a2 - a1;
      while (diff > 180) diff -= 360;
      while (diff < -180) diff += 360;
      a2 = a1 + diff;
      const rArc = 0.45;
      lines.push(`\\draw[TutSecondary, line width=0.95pt] (${(vx + n1x * rArc).toFixed(3)},${(vy + n1y * rArc).toFixed(3)}) arc[start angle=${a1.toFixed(1)}, end angle=${a2.toFixed(1)}, radius=${rArc}];`);
    }
    if (a.label) {
      const bx = n1x + n2x;
      const by = n1y + n2y;
      const bl = Math.hypot(bx, by) || 1;
      lines.push(`\\node[font=\\scriptsize\\bfseries, text=TutSecondary] at (${(vx + (bx / bl) * 0.72).toFixed(3)},${(vy + (by / bl) * 0.72).toFixed(3)}) {${escapeTexPlotText(a.label)}};`);
    }
  }

  for (const seg of spec.segments || []) {
    const x1 = mx(seg.x1);
    const y1 = my(seg.y1);
    const x2 = mx(seg.x2);
    const y2 = my(seg.y2);
    const col = seg.arrow && seg.arrow !== "none" ? "TutAccent" : "TutInk";
    const dash = seg.style === "dashed" ? ", dashed" : seg.style === "dotted" ? ", dotted" : "";
    const arrow = seg.arrow === "end" ? "->, " : seg.arrow === "both" ? "<->, " : "";
    lines.push(`\\draw[${arrow}${col}, line width=1.25pt${dash}] (${x1},${y1}) -- (${x2},${y2});`);
    if (seg.label) {
      const midX = (x1 + x2) / 2;
      const midY = (y1 + y2) / 2;
      const dx = x2 - x1;
      const dy = y2 - y1;
      const len = Math.hypot(dx, dy) || 1;
      const lx = Number((midX - (dy / len) * 0.34).toFixed(3));
      const ly = Number((midY + (dx / len) * 0.34).toFixed(3));
      lines.push(`\\node[font=\\scriptsize\\bfseries, text=${col}, fill=white, fill opacity=0.92, text opacity=1, inner sep=1.4pt, rounded corners=1.5pt] at (${lx},${ly}) {${escapeTexPlotText(seg.label)}};`);
    }
  }

  for (const pt of spec.points || []) {
    const px = mx(pt.x);
    const py = my(pt.y);
    lines.push(`\\filldraw[fill=TutInk, draw=white, line width=0.5pt] (${px},${py}) circle (1.9pt);`);
    if (pt.label) {
      lines.push(`\\node[${pgfAnchor(pt.anchor || "above_right")}, font=\\scriptsize\\bfseries, text=TutInk] at (${px},${py}) {${escapeTexPlotText(pt.label)}};`);
    }
  }

  if (spec.compassBearings) {
    const cx = Number((spanX * scale + 0.65).toFixed(3));
    const cy = Number((spanY * scale - 0.1).toFixed(3));
    const cr = 0.42;
    lines.push(`\\filldraw[fill=white, draw=TutBorder, line width=0.6pt] (${cx},${cy}) circle (${cr}cm);`);
    lines.push(`\\draw[TutMuted, line width=0.55pt] (${cx},${(cy - cr + 0.08).toFixed(3)}) -- (${cx},${(cy + cr - 0.08).toFixed(3)});`);
    lines.push(`\\draw[TutMuted, line width=0.55pt] (${(cx - cr + 0.08).toFixed(3)},${cy}) -- (${(cx + cr - 0.08).toFixed(3)},${cy});`);
    lines.push(`\\fill[TutAccent] (${cx},${(cy + cr - 0.06).toFixed(3)}) -- (${(cx - 0.09).toFixed(3)},${(cy + 0.04).toFixed(3)}) -- (${(cx + 0.09).toFixed(3)},${(cy + 0.04).toFixed(3)}) -- cycle;`);
    lines.push(`\\node[font=\\tiny\\bfseries, text=TutAccent] at (${cx},${(cy + cr + 0.16).toFixed(3)}) {N};`);
    lines.push(`\\node[font=\\tiny, text=TutMuted] at (${cx},${(cy - cr - 0.16).toFixed(3)}) {S};`);
    lines.push(`\\node[font=\\tiny, text=TutMuted] at (${(cx + cr + 0.16).toFixed(3)},${cy}) {E};`);
    lines.push(`\\node[font=\\tiny, text=TutMuted] at (${(cx - cr - 0.16).toFixed(3)},${cy}) {W};`);
  }

  lines.push("\\end{tikzpicture}");
  if (spec.caption) {
    lines.push(`\\par\\vspace{3pt}{\\footnotesize\\color{TutMuted}${escapeTexPlotText(spec.caption)}}`);
  }
  lines.push("\\end{minipage}");
  lines.push("\\end{center}");
  return lines.join("\n");
}

// ---- 5b. Pure-TikZ Renderers for Polar, Chemistry & Clinical Visuals -------

function renderPolarPgfTex(spec: TutorialPlotSpec): string {
  const maxR = resolvePolarMaxR(spec);
  const rings = buildPolarRings(maxR);
  const R = 2.65;
  const toCm = (v: number) => Number(((v / maxR) * R).toFixed(3));
  const lines: string[] = [
    "\\begin{center}",
    "\\begin{minipage}{\\linewidth}\\centering",
    `{\\small\\bfseries\\color{TutInk}${escapeTexPlotText(spec.title)}}\\par\\vspace{4pt}`,
    "\\begin{tikzpicture}",
  ];

  // Concentric radius circles
  for (const rv of rings) {
    const rCm = toCm(rv);
    const isOuter = Math.abs(rv - maxR) < 1e-4;
    lines.push(`\\draw[${isOuter ? "TutBorder" : "TutBorder!55"}, line width=${isOuter ? "0.75pt" : "0.45pt"}] (0,0) circle (${rCm}cm);`);
  }

  // 16 radial angle spokes & labels
  for (const sp of POLAR_ANGLE_SPOKES) {
    const rad = (sp.deg * Math.PI) / 180;
    const ex = Number((R * Math.cos(rad)).toFixed(3));
    const ey = Number((R * Math.sin(rad)).toFixed(3));
    lines.push(`\\draw[${sp.major ? "TutInk!55" : "TutBorder!60"}, line width=${sp.major ? "0.7pt" : "0.4pt"}] (0,0) -- (${ex},${ey});`);
    const lx = Number(((R + 0.38) * Math.cos(rad)).toFixed(3));
    const ly = Number(((R + 0.38) * Math.sin(rad)).toFixed(3));
    lines.push(`\\node[font=\\tiny${sp.major ? "\\bfseries" : ""}, text=${sp.major ? "TutInk" : "TutMuted"}] at (${lx},${ly}) {${sp.texLabel}};`);
  }

  // Radius tick labels along positive polar axis
  for (const rv of rings) {
    const rx = toCm(rv);
    lines.push(`\\node[below=1.5pt, font=\\tiny, text=TutMuted, fill=white, fill opacity=0.88, text opacity=1, inner sep=0.8pt] at (${rx},0) {${formatAxisNumber(rv)}};`);
  }

  // Clipped polar curves sampled to pure Cartesian coordinates
  const legendItems: Array<{ col: string; label: string; dash: string }> = [];
  lines.push("\\begin{scope}");
  lines.push(`\\clip (0,0) circle (${(R + 0.12).toFixed(2)}cm);`);
  (spec.polarCurves || []).forEach((curve, idx) => {
    const fn = compileSafeMathFunction(curve.rExpr);
    if (!fn) return;
    const tMin = typeof curve.thetaMin === "number" && Number.isFinite(curve.thetaMin) ? curve.thetaMin : 0;
    const tMax = typeof curve.thetaMax === "number" && Number.isFinite(curve.thetaMax) ? curve.thetaMax : 2 * Math.PI;
    if (tMax <= tMin) return;
    const col = pgfColorName(idx);
    const dash = curve.style === "dashed" ? ", dashed" : curve.style === "dotted" ? ", dotted" : "";
    const segs = samplePolarCurveCartesian(fn, tMin, tMax, maxR, 220);
    for (const seg of segs) {
      const coords = seg.map(p => `(${toCm(p.x)},${toCm(p.y)})`).join(" ");
      lines.push(`\\draw[${col}, line width=1.45pt${dash}] plot coordinates { ${coords} };`);
    }
    if (curve.label) {
      legendItems.push({ col, label: escapeTexPlotText(curve.label, { preferFullMath: true }), dash });
    }
  });
  lines.push("\\end{scope}");

  // Pole dot & optional polar points (x = r, y = theta rad)
  lines.push("\\fill[TutInk] (0,0) circle (1.4pt);");
  for (const pt of spec.points || []) {
    if (!Number.isFinite(pt.x) || !Number.isFinite(pt.y)) continue;
    const px = toCm(pt.x * Math.cos(pt.y));
    const py = toCm(pt.x * Math.sin(pt.y));
    lines.push(
      pt.style === "open"
        ? `\\filldraw[fill=white, draw=TutSecondary, line width=1pt] (${px},${py}) circle (2.2pt);`
        : `\\filldraw[fill=TutSecondary, draw=white, line width=0.6pt] (${px},${py}) circle (2.2pt);`,
    );
    if (pt.label) {
      lines.push(`\\node[${pgfAnchor(pt.anchor || "above_right")}, font=\\scriptsize\\bfseries, text=TutInk, fill=white, fill opacity=0.92, text opacity=1, inner sep=1.4pt, rounded corners=1.5pt] at (${px},${py}) {${escapeTexPlotText(pt.label)}};`);
    }
  }

  lines.push("\\end{tikzpicture}");
  if (legendItems.length > 0) {
    const legBits = legendItems.map(
      item => `{\\color{${item.col}}\\rule[0.5ex]{1.2em}{1.5pt}}\\,{\\scriptsize ${item.label}}`,
    );
    lines.push(`\\par\\vspace{2pt}${legBits.join("\\quad ")}`);
  }
  if (spec.caption) {
    lines.push(`\\par\\vspace{3pt}{\\footnotesize\\color{TutMuted}${escapeTexPlotText(spec.caption)}}`);
  }
  lines.push("\\end{minipage}");
  lines.push("\\end{center}");
  return lines.join("\n");
}

function renderTrainTrackPgfTex(spec: TutorialPlotSpec): string {
  const tt: TutorialTrainTrackSpec = spec.trainTrack || {
    startValue: "1",
    startUnit: "mol",
    factors: [],
    resultValue: "1",
    resultUnit: "mol",
  };
  const cancels = resolveTrainTrackCancellations(tt);
  const factors = tt.factors || [];
  const colWidths = [
    Math.max(
      2.1,
      Math.min(
        3.6,
        Math.max(
          tt.startValue.length + cancels.startTopUnit.length,
          cancels.startBottomValue.length + cancels.startBottomUnit.length,
        ) * 0.14 + 0.75,
      ),
    ),
    ...factors.map(f => {
      const topLen = f.topValue.length + f.topUnit.length;
      const botLen = f.bottomValue.length + f.bottomUnit.length;
      return Math.max(2.2, Math.min(3.6, Math.max(topLen, botLen) * 0.14 + 0.75));
    }),
  ];
  const resW = Math.max(2.3, Math.min(3.8, (tt.resultValue.length + tt.resultUnit.length) * 0.14 + 0.9));
  const totalCm = colWidths.reduce((a, b) => a + b, 0) + 0.85 + resW;
  const scale = totalCm > 14.5 ? Number((14.5 / totalCm).toFixed(3)) : 1;

  const lines: string[] = [
    "\\begin{center}",
    "\\begin{minipage}{\\linewidth}\\centering",
    `{\\small\\bfseries\\color{TutInk}${escapeTexPlotText(spec.title)}}${typeof tt.sigFigs === "number" && tt.sigFigs > 0 ? ` \\quad {\\scriptsize\\color{TutAccent}[${tt.sigFigs} sig figs]}` : ""}\\par\\vspace{5pt}`,
    `\\begin{tikzpicture}[scale=${scale}, transform shape]`,
  ];

  const railW = colWidths.reduce((a, b) => a + b, 0);
  lines.push(`\\filldraw[fill=TutPale!40, draw=TutBorder, rounded corners=3pt, line width=0.5pt] (0,-0.82) rectangle (${railW.toFixed(3)},0.82);`);
  lines.push(`\\draw[TutInk, line width=1.15pt] (0,0) -- (${railW.toFixed(3)},0);`);

  const emitCellNode = (nodeId: string, cx: number, cy: number, val: string, unit: string, cancelled: boolean) => {
    const valTex = val ? `\\textbf{${escapeTexPlotText(val)}}` : "";
    const unitBody = unit ? `{\\color{${cancelled ? "TutMuted" : "TutAccent"}}${escapeTexPlotText(unit)}}` : "";
    // Slash ONLY the cancelled unit via \TutCancel (never strike through the numeric value like 1000 or 10^6!)
    const unitTex = unitBody ? (cancelled ? `\\TutCancel{${unitBody}}` : unitBody) : "";
    const content = [valTex, unitTex].filter(Boolean).join("\\,");
    lines.push(`\\node[font=\\scriptsize, text=TutInk, inner sep=1.5pt] (${nodeId}) at (${cx.toFixed(3)},${cy.toFixed(3)}) {${content}};`);
  };

  // Starting cell
  emitCellNode("tt_start_t", colWidths[0] / 2, 0.38, tt.startValue, cancels.startTopUnit, cancels.startTopCancelled);
  if (cancels.startBottomUnit) {
    emitCellNode("tt_start_b", colWidths[0] / 2, -0.38, cancels.startBottomValue, cancels.startBottomUnit, cancels.startBottomCancelled);
  } else {
    lines.push(`\\node[font=\\scriptsize, text=TutMuted] at (${(colWidths[0] / 2).toFixed(3)},-0.38) {1};`);
  }

  // Factor columns
  let curX = colWidths[0];
  factors.forEach((f, idx) => {
    const w = colWidths[idx + 1];
    lines.push(`\\draw[TutInk, line width=0.95pt] (${curX.toFixed(3)},-0.82) -- (${curX.toFixed(3)},0.82);`);
    const cx = curX + w / 2;
    emitCellNode(`tt_t${idx}`, cx, 0.38, f.topValue, f.topUnit, cancels.factors[idx].cancelTop);
    emitCellNode(`tt_b${idx}`, cx, -0.38, f.bottomValue, f.bottomUnit, cancels.factors[idx].cancelBottom);
    curX += w;
  });

  // Equals + Result box
  lines.push(`\\node[font=\\normalsize\\bfseries, text=TutInk] at (${(curX + 0.42).toFixed(3)},0) {$=$};`);
  const resStart = curX + 0.85;
  lines.push(`\\filldraw[fill=TutPale, draw=TutAccent, rounded corners=4pt, line width=1pt] (${resStart.toFixed(3)},-0.52) rectangle (${(resStart + resW).toFixed(3)},0.52);`);
  lines.push(`\\node[font=\\footnotesize\\bfseries, text=TutInk] at (${(resStart + resW / 2).toFixed(3)},0) {${escapeTexPlotText(`${tt.resultValue} ${tt.resultUnit}`.trim())}};`);

  lines.push("\\end{tikzpicture}");
  if (spec.caption) {
    lines.push(`\\par\\vspace{3pt}{\\footnotesize\\color{TutMuted}${escapeTexPlotText(spec.caption)}}`);
  }
  lines.push("\\end{minipage}");
  lines.push("\\end{center}");
  return lines.join("\n");
}

function renderOrbitalDiagramPgfTex(spec: TutorialPlotSpec): string {
  const od: TutorialOrbitalDiagramSpec = spec.orbitalDiagram || {
    species: "Atom",
    subshells: [],
  };
  const subshells = od.subshells || [];
  const boxCm = 0.62;
  const gapCm = 0.42;
  const maxBoxesPerRow = 13;
  const coreW = od.coreNotation ? 1.1 : 0;

  const rows: TutorialOrbitalSubshell[][] = [];
  let curRow: TutorialOrbitalSubshell[] = [];
  let curCount = od.coreNotation ? 2 : 0;
  for (const sub of subshells) {
    const cnt = Math.max(1, sub.boxes.length);
    if (curRow.length > 0 && curCount + cnt > maxBoxesPerRow) {
      rows.push(curRow);
      curRow = [sub];
      curCount = cnt;
    } else {
      curRow.push(sub);
      curCount += cnt;
    }
  }
  if (curRow.length > 0) rows.push(curRow);
  if (rows.length === 0) rows.push([]);

  const lines: string[] = [
    "\\begin{center}",
    "\\begin{minipage}{\\linewidth}\\centering",
    `{\\small\\bfseries\\color{TutInk}${escapeTexPlotText(spec.title)}}${od.species ? ` \\quad {\\footnotesize\\bfseries\\color{TutAccent}(${escapeTexPlotText(od.species)})}` : ""}\\par\\vspace{5pt}`,
    "\\begin{tikzpicture}",
  ];

  const drawSpinTex = (cx: number, yBot: number, yTop: number, dir: "up" | "down") => {
    if (dir === "up") {
      lines.push(`\\draw[TutAccent, line width=0.95pt, line cap=round] (${cx.toFixed(3)},${yBot.toFixed(3)}) -- (${cx.toFixed(3)},${yTop.toFixed(3)}) -- (${(cx + 0.09).toFixed(3)},${(yTop - 0.11).toFixed(3)});`);
    } else {
      lines.push(`\\draw[TutSecondary, line width=0.95pt, line cap=round] (${cx.toFixed(3)},${yTop.toFixed(3)}) -- (${cx.toFixed(3)},${yBot.toFixed(3)}) -- (${(cx - 0.09).toFixed(3)},${(yBot + 0.11).toFixed(3)});`);
    }
  };

  rows.forEach((row, rIdx) => {
    let x = 0;
    const y = -rIdx * 1.45;
    if (rIdx === 0 && od.coreNotation) {
      lines.push(`\\filldraw[fill=TutPale, draw=TutAccent, rounded corners=2.5pt, line width=0.75pt] (${x.toFixed(3)},${y.toFixed(3)}) rectangle (${(x + coreW).toFixed(3)},${(y + boxCm).toFixed(3)});`);
      lines.push(`\\node[font=\\scriptsize\\bfseries, text=TutAccent] at (${(x + coreW / 2).toFixed(3)},${(y + boxCm / 2).toFixed(3)}) {${escapeTexPlotText(od.coreNotation)}};`);
      lines.push(`\\node[font=\\tiny, text=TutMuted] at (${(x + coreW / 2).toFixed(3)},${(y - 0.24).toFixed(3)}) {core};`);
      x += coreW + gapCm;
    }

    for (const sub of row) {
      const boxes = sub.boxes.length > 0 ? sub.boxes : (["empty"] as const);
      const grpW = boxes.length * boxCm;
      lines.push(`\\filldraw[fill=TutPale!25, draw=TutInk, line width=0.8pt] (${x.toFixed(3)},${y.toFixed(3)}) rectangle (${(x + grpW).toFixed(3)},${(y + boxCm).toFixed(3)});`);
      boxes.forEach((state, bIdx) => {
        const bx = x + bIdx * boxCm;
        if (bIdx > 0) {
          lines.push(`\\draw[TutInk, line width=0.65pt] (${bx.toFixed(3)},${y.toFixed(3)}) -- (${bx.toFixed(3)},${(y + boxCm).toFixed(3)});`);
        }
        const cx = bx + boxCm / 2;
        const yBot = y + 0.11;
        const yTop = y + boxCm - 0.11;
        if (state === "up") drawSpinTex(cx, yBot, yTop, "up");
        else if (state === "down") drawSpinTex(cx, yBot, yTop, "down");
        else if (state === "pair") {
          drawSpinTex(cx - 0.1, yBot, yTop, "up");
          drawSpinTex(cx + 0.1, yBot, yTop, "down");
        }
      });
      lines.push(`\\node[font=\\scriptsize\\bfseries, text=TutInk] at (${(x + grpW / 2).toFixed(3)},${(y - 0.25).toFixed(3)}) {${escapeTexPlotText(sub.label)}};`);
      x += grpW + gapCm;
    }
  });

  lines.push("\\end{tikzpicture}");
  if (od.configSummary) {
    lines.push(`\\par\\vspace{3pt}{\\footnotesize\\bfseries\\color{TutInk}${escapeTexPlotText(od.configSummary)}}`);
  }
  if (spec.caption) {
    lines.push(`\\par\\vspace{2pt}{\\footnotesize\\color{TutMuted}${escapeTexPlotText(spec.caption)}}`);
  }
  lines.push("\\end{minipage}");
  lines.push("\\end{center}");
  return lines.join("\n");
}

function renderLewisVseprPgfTex(spec: TutorialPlotSpec): string {
  const lv: TutorialLewisVseprSpec = spec.lewisVsepr || {
    formula: "H2O",
    centralAtom: "O",
    ligands: [],
  };
  const ligands = lv.ligands || [];
  const centralLP = Math.max(0, Math.min(4, lv.centralLonePairs ?? 0));
  const defaultAngles = defaultLewisLigandAngles(ligands.length, centralLP, lv.molecularGeometry);
  const resolvedLigands = ligands.map((lig, idx) => ({
    ...lig,
    angleDeg: typeof lig.angleDeg === "number" && Number.isFinite(lig.angleDeg) ? lig.angleDeg : defaultAngles[idx],
  }));
  const centralLpAngles = computeLewisCentralLonePairAngles(
    resolvedLigands.map(l => l.angleDeg),
    centralLP,
  );
  const bondLen = 1.95;

  const lines: string[] = [
    "\\begin{center}",
    "\\begin{minipage}{\\linewidth}\\centering",
    `{\\small\\bfseries\\color{TutInk}${escapeTexPlotText(spec.title)}}${lv.formula ? ` \\quad {\\footnotesize\\bfseries\\color{TutAccent}(${escapeTexPlotText([lv.formula, lv.name].filter(Boolean).join(" -- "))})}` : ""}\\par\\vspace{4pt}`,
    "\\begin{tikzpicture}",
  ];

  // Central lone-pair lobes & dots
  for (const deg of centralLpAngles) {
    const rad = (deg * Math.PI) / 180;
    const ux = Math.cos(rad);
    const uy = Math.sin(rad);
    const px = -uy;
    const py = ux;
    const lx = Number((ux * 0.78).toFixed(3));
    const ly = Number((uy * 0.78).toFixed(3));
    lines.push(`\\filldraw[rotate around={${deg.toFixed(1)}:(${lx},${ly})}, fill=TutPale, draw=TutAccent!50, line width=0.55pt] (${lx},${ly}) ellipse (0.34cm and 0.21cm);`);
    const d1x = Number((ux * 0.82 + px * 0.095).toFixed(3));
    const d1y = Number((uy * 0.82 + py * 0.095).toFixed(3));
    const d2x = Number((ux * 0.82 - px * 0.095).toFixed(3));
    const d2y = Number((uy * 0.82 - py * 0.095).toFixed(3));
    lines.push(`\\fill[TutAccent] (${d1x},${d1y}) circle (1.5pt);`);
    lines.push(`\\fill[TutAccent] (${d2x},${d2y}) circle (1.5pt);`);
  }

  // Bonds (plain / double / triple / solid wedge / dashed wedge)
  for (const lig of resolvedLigands) {
    const rad = (lig.angleDeg * Math.PI) / 180;
    const ux = Math.cos(rad);
    const uy = Math.sin(rad);
    const px = -uy;
    const py = ux;
    const x1 = ux * 0.42;
    const y1 = uy * 0.42;
    const x2 = ux * (bondLen - 0.38);
    const y2 = uy * (bondLen - 0.38);

    if (lig.wedge === "wedge" && lig.bondOrder === 1) {
      const hw = 0.14;
      lines.push(
        `\\fill[TutInk] (${(x1 + px * 0.025).toFixed(3)},${(y1 + py * 0.025).toFixed(3)}) -- (${(x2 + px * hw).toFixed(3)},${(y2 + py * hw).toFixed(3)}) -- (${(x2 - px * hw).toFixed(3)},${(y2 - py * hw).toFixed(3)}) -- (${(x1 - px * 0.025).toFixed(3)},${(y1 - py * 0.025).toFixed(3)}) -- cycle;`,
      );
    } else if (lig.wedge === "dash" && lig.bondOrder === 1) {
      const steps = 6;
      for (let s = 1; s <= steps; s++) {
        const f = s / (steps + 0.5);
        const mx = x1 + (x2 - x1) * f;
        const my = y1 + (y2 - y1) * f;
        const hw = 0.035 + f * 0.11;
        lines.push(`\\draw[TutInk, line width=0.9pt, line cap=round] (${(mx - px * hw).toFixed(3)},${(my - py * hw).toFixed(3)}) -- (${(mx + px * hw).toFixed(3)},${(my + py * hw).toFixed(3)});`);
      }
    } else {
      const offsets = lig.bondOrder === 3 ? [-0.12, 0, 0.12] : lig.bondOrder === 2 ? [-0.08, 0.08] : [0];
      for (const off of offsets) {
        lines.push(`\\draw[TutInk, line width=${lig.bondOrder === 1 ? "1.2pt" : "0.95pt"}] (${(x1 + px * off).toFixed(3)},${(y1 + py * off).toFixed(3)}) -- (${(x2 + px * off).toFixed(3)},${(y2 + py * off).toFixed(3)});`);
      }
    }
  }

  const emitFormalChargeTex = (ax: number, ay: number, fc?: number) => {
    if (typeof fc !== "number" || !Number.isFinite(fc) || fc === 0) return;
    const fx = Number((ax + 0.34).toFixed(3));
    const fy = Number((ay + 0.30).toFixed(3));
    const chgTex = fc === 1 ? "$+$" : fc === -1 ? "$-$" : fc > 0 ? `$+${fc}$` : `$-${Math.abs(fc)}$`;
    lines.push(`\\filldraw[fill=orange!12, draw=TutSecondary, line width=0.6pt] (${fx},${fy}) circle (0.17cm);`);
    lines.push(`\\node[font=\\tiny\\bfseries, text=TutSecondary, inner sep=0pt] at (${fx},${fy}) {${chgTex}};`);
  };

  // Central atom
  lines.push(`\\node[font=\\normalsize\\bfseries, text=TutInk, fill=white, inner sep=2pt] at (0,0) {${escapeTexPlotText(lv.centralAtom)}};`);
  emitFormalChargeTex(0, 0, lv.centralFormalCharge);

  // Ligands + lone pairs + formal charges
  for (const lig of resolvedLigands) {
    const rad = (lig.angleDeg * Math.PI) / 180;
    const lx = Number((bondLen * Math.cos(rad)).toFixed(3));
    const ly = Number((bondLen * Math.sin(rad)).toFixed(3));
    lines.push(`\\node[font=\\small\\bfseries, text=TutInk, fill=white, inner sep=2pt] at (${lx},${ly}) {${escapeTexPlotText(lig.symbol)}};`);
    emitFormalChargeTex(lx, ly, lig.formalCharge);

    const lpCount = Math.max(0, Math.min(3, lig.lonePairs ?? 0));
    if (lpCount > 0) {
      const lpOffsets = lpCount === 1 ? [0] : lpCount === 2 ? [-62, 62] : [-88, 0, 88];
      for (const offDeg of lpOffsets) {
        const a = ((lig.angleDeg + offDeg) * Math.PI) / 180;
        const ux = Math.cos(a);
        const uy = Math.sin(a);
        const px = -uy;
        const py = ux;
        const dist = 0.44;
        const d1x = Number((lx + ux * dist + px * 0.08).toFixed(3));
        const d1y = Number((ly + uy * dist + py * 0.08).toFixed(3));
        const d2x = Number((lx + ux * dist - px * 0.08).toFixed(3));
        const d2y = Number((ly + uy * dist - py * 0.08).toFixed(3));
        lines.push(`\\fill[TutAccent] (${d1x},${d1y}) circle (1.35pt);`);
        lines.push(`\\fill[TutAccent] (${d2x},${d2y}) circle (1.35pt);`);
      }
    }
  }

  lines.push("\\end{tikzpicture}");

  // Structured metadata footer strip
  const metaBits: string[] = [];
  if (typeof lv.totalValenceElectrons === "number") metaBits.push(`\\textbf{Valence $e^-$:} ${lv.totalValenceElectrons}`);
  if (typeof lv.stericNumber === "number") metaBits.push(`\\textbf{SN:} ${lv.stericNumber}`);
  if (lv.electronGeometry) metaBits.push(`\\textbf{$e^-$ Geom:} ${escapeTexPlotText(lv.electronGeometry)}`);
  if (lv.molecularGeometry) metaBits.push(`\\textbf{Mol. Geom:} ${escapeTexPlotText(lv.molecularGeometry)}`);
  if (lv.bondAngle) metaBits.push(`\\textbf{Angle:} ${escapeTexPlotText(lv.bondAngle)}`);
  if (lv.hybridization) metaBits.push(`\\textbf{Hyb:} ${escapeTexPlotText(lv.hybridization)}`);
  if (lv.polarity) metaBits.push(`\\textbf{Polarity:} ${lv.polarity === "polar" ? "Polar" : lv.polarity === "nonpolar" ? "Nonpolar" : "Ion"}`);
  if (metaBits.length > 0) {
    lines.push(`\\par\\vspace{4pt}{\\scriptsize\\color{TutInk}${metaBits.join(" \\quad\\textperiodcentered\\quad ")}}`);
  }
  if (spec.caption) {
    lines.push(`\\par\\vspace{2pt}{\\footnotesize\\color{TutMuted}${escapeTexPlotText(spec.caption)}}`);
  }
  lines.push("\\end{minipage}");
  lines.push("\\end{center}");
  return lines.join("\n");
}

function renderReactionEnergyPgfTex(spec: TutorialPlotSpec): string {
  const re: TutorialReactionEnergySpec = spec.reactionEnergy || {
    mode: "reaction_coordinate",
    states: [
      { label: "Reactants", energy: 40 },
      { label: "Transition State", energy: 100 },
      { label: "Products", energy: 15 },
    ],
  };
  const mode = re.mode === "heating_curve" ? "heating_curve" : "reaction_coordinate";
  const states = re.states && re.states.length >= 2
    ? re.states
    : [
        { label: "Reactants", energy: 40 },
        { label: "Transition State", energy: 100 },
        { label: "Products", energy: 15 },
      ];

  const allE = states.map(s => s.energy).filter(Number.isFinite);
  if (typeof re.catalyzedPeakEnergy === "number" && Number.isFinite(re.catalyzedPeakEnergy)) {
    allE.push(re.catalyzedPeakEnergy);
  }
  const minE = Math.min(...allE, 0);
  const maxE = Math.max(...allE, 10);
  const eSpan = Math.max(1e-3, maxE - minE);
  const yLo = minE - eSpan * 0.16;
  const yHi = maxE + eSpan * 0.18;
  const W = 9.4;
  const H = 4.8;
  const toY = (e: number) => Number((((e - yLo) / (yHi - yLo)) * H).toFixed(3));

  const xAxisTitle = escapeTexPlotText(re.xLabel || (mode === "heating_curve" ? "Heat Added (q)" : "Reaction Coordinate"));
  const yAxisTitle = escapeTexPlotText(re.yLabel || (mode === "heating_curve" ? "Temperature (°C)" : "Potential Energy"));

  const lines: string[] = [
    "\\begin{center}",
    "\\begin{minipage}{\\linewidth}\\centering",
    `{\\small\\bfseries\\color{TutInk}${escapeTexPlotText(spec.title)}}\\par\\vspace{4pt}`,
    "\\begin{tikzpicture}",
    `\\draw[->, TutInk, line width=0.9pt] (0,0) -- (${W},0) node[below=6pt, pos=0.5, font=\\footnotesize\\bfseries, text=TutInk] {${xAxisTitle}};`,
    `\\draw[->, TutInk, line width=0.9pt] (0,0) -- (0,${H}) node[above=8pt, pos=0.5, rotate=90, font=\\footnotesize\\bfseries, text=TutInk] {${yAxisTitle}};`,
  ];

  if (mode === "heating_curve") {
    const n = states.length;
    const pts = states.map((s, idx) => ({
      x: Number((0.45 + ((W - 0.9) * idx) / Math.max(1, n - 1)).toFixed(3)),
      y: toY(s.energy),
      state: s,
    }));
    for (let i = 0; i < pts.length - 1; i++) {
      const p1 = pts[i];
      const p2 = pts[i + 1];
      const isPlateau = Math.abs(p2.state.energy - p1.state.energy) <= eSpan * 0.015;
      const col = isPlateau ? "TutSecondary" : "TutAccent";
      if (isPlateau) {
        lines.push(`\\draw[TutBorder, dashed, line width=0.55pt] (0,${p1.y}) -- (${p1.x},${p1.y});`);
        lines.push(`\\node[left=2pt, font=\\tiny\\bfseries, text=TutMuted] at (0,${p1.y}) {${formatAxisNumber(p1.state.energy)}};`);
      }
      lines.push(`\\draw[${col}, line width=1.6pt, line cap=round] (${p1.x},${p1.y}) -- (${p2.x},${p2.y});`);
      const mx = Number(((p1.x + p2.x) / 2).toFixed(3));
      const my = Number(((p1.y + p2.y) / 2).toFixed(3));
      const segLabel = p1.state.note || (isPlateau ? p1.state.label : "");
      if (segLabel) {
        lines.push(`\\node[above=4pt, font=\\scriptsize\\bfseries, text=${col}] at (${mx},${my}) {${escapeTexPlotText(segLabel)}};`);
      }
    }
    for (const p of pts) {
      lines.push(`\\filldraw[fill=TutInk, draw=white, line width=0.5pt] (${p.x},${p.y}) circle (1.9pt);`);
      if (p.state.label) {
        lines.push(`\\node[below=3pt, font=\\tiny\\bfseries, text=TutInk] at (${p.x},${p.y}) {${escapeTexPlotText(p.state.label)}};`);
      }
    }
  } else {
    const rState = states[0];
    const pState = states[states.length - 1];
    const isEndo = typeof re.endothermic === "boolean" ? re.endothermic : pState.energy > rState.energy;
    const badgeCol = isEndo ? "TutSecondary" : "TutAccent";
    lines.push(`\\node[anchor=north east, font=\\scriptsize\\bfseries, text=${badgeCol}, fill=TutPale, draw=${badgeCol}, rounded corners=6pt, inner sep=3pt] at (${(W - 0.1).toFixed(2)},${(H - 0.05).toFixed(2)}) {${isEndo ? "Endothermic ($\\Delta H > 0$)" : "Exothermic ($\\Delta H < 0$)"}};`);

    const xStart = 0.45;
    const xEnd = W - 0.45;
    const platW = 1.45;
    const leftEdge = xStart + platW;
    const rightEdge = xEnd - platW;
    const inner = states.slice(1, states.length - 1);
    const anchors: Array<{ x: number; y: number; label: string; energy: number }> = [
      { x: xStart, y: toY(rState.energy), label: rState.label, energy: rState.energy },
      { x: leftEdge, y: toY(rState.energy), label: "", energy: rState.energy },
      ...inner.map((st, idx) => ({
        x: Number((leftEdge + ((rightEdge - leftEdge) * (idx + 1)) / (inner.length + 1)).toFixed(3)),
        y: toY(st.energy),
        label: st.label,
        energy: st.energy,
      })),
      { x: rightEdge, y: toY(pState.energy), label: "", energy: pState.energy },
      { x: xEnd, y: toY(pState.energy), label: pState.label, energy: pState.energy },
    ];

    const yR = toY(rState.energy);
    const yP = toY(pState.energy);
    lines.push(`\\draw[TutMuted, dashed, line width=0.6pt] (${leftEdge.toFixed(3)},${yR}) -- (${xEnd.toFixed(3)},${yR});`);

    // Optional catalyzed pathway
    if (typeof re.catalyzedPeakEnergy === "number" && Number.isFinite(re.catalyzedPeakEnergy)) {
      const catX = Number(((leftEdge + rightEdge) / 2).toFixed(3));
      const catY = toY(re.catalyzedPeakEnergy);
      const m1 = Number(((leftEdge + catX) / 2).toFixed(3));
      const m2 = Number(((catX + rightEdge) / 2).toFixed(3));
      lines.push(`\\draw[TutSecondary, dashed, line width=1.15pt] (${leftEdge.toFixed(3)},${yR}) .. controls (${m1},${yR}) and (${m1},${catY}) .. (${catX},${catY}) .. controls (${m2},${catY}) and (${m2},${yP}) .. (${rightEdge.toFixed(3)},${yP});`);
      lines.push(`\\node[below right=2pt, font=\\tiny\\bfseries, text=TutSecondary] at (${catX},${catY}) {Catalyzed};`);
    }

    // Main uncatalyzed pathway
    const segs: string[] = [`(${anchors[0].x},${anchors[0].y}) -- (${anchors[1].x},${anchors[1].y})`];
    for (let i = 1; i < anchors.length - 2; i++) {
      const a = anchors[i];
      const b = anchors[i + 1];
      const midX = Number(((a.x + b.x) / 2).toFixed(3));
      segs.push(`.. controls (${midX},${a.y}) and (${midX},${b.y}) .. (${b.x},${b.y})`);
    }
    segs.push(`-- (${anchors[anchors.length - 1].x},${anchors[anchors.length - 1].y})`);
    lines.push(`\\draw[TutAccent, line width=1.65pt] ${segs.join(" ")};`);

    // Ea vertical double arrow
    let peakAnchor = anchors[2];
    for (let i = 2; i < anchors.length - 2; i++) {
      if (anchors[i].energy > peakAnchor.energy) peakAnchor = anchors[i];
    }
    if (peakAnchor && peakAnchor.energy > rState.energy) {
      lines.push(`\\draw[<->, TutAccent, line width=0.95pt] (${peakAnchor.x},${yR}) -- (${peakAnchor.x},${peakAnchor.y});`);
      lines.push(`\\node[right=3pt, font=\\scriptsize\\bfseries, text=TutAccent, fill=white, fill opacity=0.92, text opacity=1, inner sep=1.5pt] at (${peakAnchor.x},${Number(((yR + peakAnchor.y) / 2).toFixed(3))}) {${escapeTexPlotText(re.eaLabel || "$E_a$")}};`);
    }

    // Delta H vertical arrow
    if (Math.abs(yP - yR) > 0.25) {
      const dhX = Number((rightEdge + platW * 0.45).toFixed(3));
      lines.push(`\\draw[->, TutSecondary, line width=1.05pt] (${dhX},${yR}) -- (${dhX},${yP});`);
      lines.push(`\\node[font=\\scriptsize\\bfseries, text=TutSecondary, fill=white, fill opacity=0.94, text opacity=1, inner sep=1.5pt] at (${dhX},${Number(((yR + yP) / 2).toFixed(3))}) {${escapeTexPlotText(re.deltaHLabel || "$\\Delta H$")}};`);
    }

    // State labels
    lines.push(`\\node[above=3pt, font=\\scriptsize\\bfseries, text=TutInk] at (${Number((xStart + platW / 2).toFixed(3))},${yR}) {${escapeTexPlotText(rState.label)}};`);
    lines.push(`\\node[${isEndo ? "above=3pt" : "below=3pt"}, font=\\scriptsize\\bfseries, text=TutInk] at (${Number((rightEdge + platW / 2).toFixed(3))},${yP}) {${escapeTexPlotText(pState.label)}};`);
    for (let i = 2; i < anchors.length - 2; i++) {
      const a = anchors[i];
      if (!a.label) continue;
      const isPeak = a.energy >= anchors[i - 1].energy && a.energy >= anchors[i + 1].energy;
      lines.push(`\\node[${isPeak ? "above=3pt" : "below=3pt"}, font=\\scriptsize\\bfseries, text=TutInk] at (${a.x},${a.y}) {${escapeTexPlotText(a.label)}};`);
    }
  }

  lines.push("\\end{tikzpicture}");
  if (spec.caption) {
    lines.push(`\\par\\vspace{3pt}{\\footnotesize\\color{TutMuted}${escapeTexPlotText(spec.caption)}}`);
  }
  lines.push("\\end{minipage}");
  lines.push("\\end{center}");
  return lines.join("\n");
}

function renderProtocolFlowPgfTex(spec: TutorialPlotSpec): string {
  const pf: TutorialProtocolFlowSpec = spec.protocolFlow || { nodes: [] };
  const layout = layoutProtocolFlow(pf.nodes || []);
  const colStep = layout.colCount >= 3 ? 4.4 : 5.2;
  const rowStep = 2.05;
  const hwBox = layout.colCount >= 3 ? 1.85 : 2.1;
  const hhBox = 0.56;
  const hwDia = layout.colCount >= 3 ? 1.95 : 2.25;
  const hhDia = 0.72;
  const totalW = (layout.colCount - 1) * colStep + hwDia * 2 + 0.6;
  const scale = totalW > 14.2 ? Number((14.2 / totalW).toFixed(3)) : 1;

  const centerOf = (p: PlacedProtocolNode) => ({
    x: Number((p.col * colStep).toFixed(3)),
    y: Number((-p.row * rowStep).toFixed(3)),
    hw: p.node.kind === "decision" ? hwDia : hwBox,
    hh: p.node.kind === "decision" ? hhDia : hhBox,
  });
  const byId = new Map<string, PlacedProtocolNode>(layout.placed.map(p => [p.node.id, p]));

  const lines: string[] = [
    "\\begin{center}",
    "\\begin{minipage}{\\linewidth}\\centering",
    `{\\small\\bfseries\\color{TutInk}${escapeTexPlotText(spec.title)}}${pf.standard ? ` \\quad {\\scriptsize\\bfseries\\color{TutAccent}[${escapeTexPlotText(pf.standard)}]}` : ""}\\par\\vspace{5pt}`,
    `\\begin{tikzpicture}[scale=${scale}, transform shape]`,
  ];

  // Edges
  for (const edge of layout.edges) {
    const fromP = byId.get(edge.fromId);
    const toP = byId.get(edge.toId);
    if (!fromP || !toP) continue;
    const a = centerOf(fromP);
    const b = centerOf(toP);
    const col = edge.branch === "no" ? "red!75!black" : edge.branch === "yes" ? "TutAccent" : "TutInk";

    let lx = (a.x + b.x) / 2;
    let ly = (a.y + b.y) / 2;

    if (Math.abs(a.x - b.x) < 0.05 && b.y < a.y) {
      const y1 = Number((a.y - a.hh).toFixed(3));
      const y2 = Number((b.y + b.hh).toFixed(3));
      lines.push(`\\draw[->, ${col}, line width=0.95pt] (${a.x},${y1}) -- (${b.x},${y2});`);
      lx = a.x;
      ly = (y1 + y2) / 2;
    } else if (b.y < a.y) {
      const sx = Number((b.x > a.x ? a.x + a.hw : a.x - a.hw).toFixed(3));
      const ey = Number((b.y + b.hh).toFixed(3));
      lines.push(`\\draw[->, ${col}, line width=0.95pt] (${sx},${a.y}) -- (${b.x},${a.y}) -- (${b.x},${ey});`);
      lx = (sx + b.x) / 2;
      ly = a.y;
    } else {
      const sx = Number((b.x >= a.x ? a.x + a.hw : a.x - a.hw).toFixed(3));
      const ex = Number((b.x >= a.x ? b.x - b.hw : b.x + b.hw).toFixed(3));
      lines.push(`\\draw[->, ${col}, line width=0.95pt] (${sx},${a.y}) -- (${ex},${b.y});`);
      lx = (sx + ex) / 2;
      ly = (a.y + b.y) / 2;
    }

    if (edge.branch === "yes" || edge.branch === "no") {
      const bTxt = edge.branch === "yes" ? "YES" : "NO";
      const bg = edge.branch === "yes" ? "TutPale" : "red!8";
      lines.push(`\\node[font=\\tiny\\bfseries, text=${col}, fill=${bg}, draw=${col}, rounded corners=4pt, inner sep=1.8pt] at (${lx.toFixed(3)},${ly.toFixed(3)}) {${bTxt}};`);
    }
  }

  // Nodes (drawn using pure core TikZ paths & nodes — zero TikZ libraries required)
  for (const p of layout.placed) {
    const c = centerOf(p);
    const kind = p.node.kind || "step";
    const textW = kind === "decision" ? `${(c.hw * 1.32).toFixed(2)}cm` : `${(c.hw * 1.78).toFixed(2)}cm`;
    const lblTex = escapeTexPlotText(p.node.label);

    if (kind === "decision") {
      lines.push(`\\filldraw[fill=TutPale, draw=TutAccent, line width=1pt] (${c.x},${(c.y + c.hh).toFixed(3)}) -- (${(c.x + c.hw).toFixed(3)},${c.y}) -- (${c.x},${(c.y - c.hh).toFixed(3)}) -- (${(c.x - c.hw).toFixed(3)},${c.y}) -- cycle;`);
      lines.push(`\\node[font=\\scriptsize\\bfseries, text=TutInk, align=center, text width=${textW}] at (${c.x},${c.y}) {${lblTex}};`);
    } else {
      const fill = kind === "start" ? "TutInk" : kind === "alert" ? "red!8" : kind === "action" ? "TutPale" : "white";
      const draw = kind === "start" ? "TutInk" : kind === "alert" ? "red!75!black" : kind === "action" ? "TutAccent" : "TutInk";
      const textCol = kind === "start" ? "white" : kind === "alert" ? "red!75!black" : "TutInk";
      const rc = kind === "start" ? "10pt" : "4pt";
      lines.push(`\\filldraw[fill=${fill}, draw=${draw}, rounded corners=${rc}, line width=${kind === "alert" ? "1.1pt" : "0.9pt"}] (${(c.x - c.hw).toFixed(3)},${(c.y - c.hh).toFixed(3)}) rectangle (${(c.x + c.hw).toFixed(3)},${(c.y + c.hh).toFixed(3)});`);
      lines.push(`\\node[font=\\scriptsize${kind === "start" || kind === "alert" ? "\\bfseries" : ""}, text=${textCol}, align=center, text width=${textW}] at (${c.x},${c.y}) {${lblTex}};`);
    }

    if (p.node.threshold) {
      const pFill = kind === "alert" ? "red!75!black" : "orange!15";
      const pDraw = kind === "alert" ? "red!75!black" : "orange!75!black";
      const pText = kind === "alert" ? "white" : "orange!60!black";
      lines.push(`\\node[anchor=east, font=\\tiny\\bfseries, text=${pText}, fill=${pFill}, draw=${pDraw}, rounded corners=5pt, inner sep=2pt] at (${(c.x + c.hw + 0.1).toFixed(3)},${(c.y + c.hh).toFixed(3)}) {${escapeTexPlotText(p.node.threshold)}};`);
    }
  }

  lines.push("\\end{tikzpicture}");
  if (spec.caption) {
    lines.push(`\\par\\vspace{3pt}{\\footnotesize\\color{TutMuted}${escapeTexPlotText(spec.caption)}}`);
  }
  lines.push("\\end{minipage}");
  lines.push("\\end{center}");
  return lines.join("\n");
}

/**
 * Renders a clean, spoiler-free blank grid, blank number line, or blank unit circle for the paired
 * Student Worksheet PDF so the learner can plot/sketch directly using the exact window & ticks.
 */
export function renderBlankWorksheetPlotToPgfTex(spec: TutorialPlotSpec): string {
  const bounds = resolvePlotBounds(spec);
  if (spec.kind === "number_line") {
    const ticks = buildTicks(bounds.xMin, bounds.xMax, Boolean(spec.piTicksX));
    const scale = 11.2 / Math.max(1e-6, bounds.xMax - bounds.xMin);
    const mapX = (x: number) => Number(((x - bounds.xMin) * scale).toFixed(3));
    const lines = [
      "\\begin{center}",
      "\\begin{minipage}{\\linewidth}\\centering",
      `{\\footnotesize\\sffamily\\bfseries\\color{TutMuted}Graph your solution on the number line below:}\\par\\vspace{6pt}`,
      "\\begin{tikzpicture}",
      "\\draw[<->, TutInk, line width=0.9pt] (-0.45,0) -- (11.65,0);",
      ...ticks.flatMap(t => {
        const px = mapX(t.value);
        return [
          `\\draw[TutInk, line width=0.65pt] (${px},-0.12) -- (${px},0.12);`,
          `\\node[below=3pt, font=\\scriptsize, text=TutMuted] at (${px},-0.12) {${t.texLabel}};`,
        ];
      }),
      "\\end{tikzpicture}",
      "\\end{minipage}",
      "\\end{center}",
    ];
    return lines.join("\n");
  }

  if (spec.kind === "unit_circle") {
    const r = 2.05;
    return [
      "\\begin{center}",
      "\\begin{minipage}{\\linewidth}\\centering",
      "{\\footnotesize\\sffamily\\bfseries\\color{TutMuted}Label the angle, reference triangle, and coordinates on the unit circle:}\\par\\vspace{4pt}",
      "\\begin{tikzpicture}",
      `\\draw[->, TutInk!75, line width=0.8pt] (${(-r - 0.55).toFixed(2)},0) -- (${(r + 0.55).toFixed(2)},0) node[right, font=\\scriptsize] {$x$};`,
      `\\draw[->, TutInk!75, line width=0.8pt] (0,${(-r - 0.55).toFixed(2)}) -- (0,${(r + 0.55).toFixed(2)}) node[above, font=\\scriptsize] {$y$};`,
      `\\draw[TutBorder, line width=1.1pt] (0,0) circle (${r}cm);`,
      "\\end{tikzpicture}",
      "\\end{minipage}",
      "\\end{center}",
    ].join("\n");
  }

  if (spec.kind === "polar") {
    const maxR = resolvePolarMaxR(spec);
    const rings = buildPolarRings(maxR);
    const R = 2.45;
    const toCm = (v: number) => Number(((v / maxR) * R).toFixed(3));
    const lines = [
      "\\begin{center}",
      "\\begin{minipage}{\\linewidth}\\centering",
      "{\\footnotesize\\sffamily\\bfseries\\color{TutMuted}Sketch the polar curve on the polar grid below:}\\par\\vspace{4pt}",
      "\\begin{tikzpicture}",
    ];
    for (const rv of rings) {
      const rCm = toCm(rv);
      const isOuter = Math.abs(rv - maxR) < 1e-4;
      lines.push(`\\draw[${isOuter ? "TutBorder" : "TutBorder!55"}, line width=${isOuter ? "0.75pt" : "0.45pt"}] (0,0) circle (${rCm}cm);`);
    }
    for (const sp of POLAR_ANGLE_SPOKES) {
      const rad = (sp.deg * Math.PI) / 180;
      const ex = Number((R * Math.cos(rad)).toFixed(3));
      const ey = Number((R * Math.sin(rad)).toFixed(3));
      lines.push(`\\draw[${sp.major ? "TutInk!55" : "TutBorder!60"}, line width=${sp.major ? "0.7pt" : "0.4pt"}] (0,0) -- (${ex},${ey});`);
      const lx = Number(((R + 0.36) * Math.cos(rad)).toFixed(3));
      const ly = Number(((R + 0.36) * Math.sin(rad)).toFixed(3));
      lines.push(`\\node[font=\\tiny${sp.major ? "\\bfseries" : ""}, text=${sp.major ? "TutInk" : "TutMuted"}] at (${lx},${ly}) {${sp.texLabel}};`);
    }
    for (const rv of rings) {
      const rx = toCm(rv);
      lines.push(`\\node[below=1.5pt, font=\\tiny, text=TutMuted, fill=white, fill opacity=0.88, text opacity=1, inner sep=0.8pt] at (${rx},0) {${formatAxisNumber(rv)}};`);
    }
    lines.push("\\fill[TutInk] (0,0) circle (1.3pt);");
    lines.push("\\end{tikzpicture}");
    lines.push("\\end{minipage}");
    lines.push("\\end{center}");
    return lines.join("\n");
  }

  if (spec.kind === "reaction_energy") {
    const mode = spec.reactionEnergy?.mode === "heating_curve" ? "heating_curve" : "reaction_coordinate";
    const xLbl = escapeTexPlotText(spec.reactionEnergy?.xLabel || (mode === "heating_curve" ? "Heat Added (q)" : "Reaction Coordinate"));
    const yLbl = escapeTexPlotText(spec.reactionEnergy?.yLabel || (mode === "heating_curve" ? "Temperature (°C)" : "Potential Energy"));
    return [
      "\\begin{center}",
      "\\begin{minipage}{\\linewidth}\\centering",
      `{\\footnotesize\\sffamily\\bfseries\\color{TutMuted}Sketch and label the ${mode === "heating_curve" ? "heating curve" : "reaction energy diagram ($E_a$, $\\Delta H$, reactants, products)"} below:}\\par\\vspace{4pt}`,
      "\\begin{tikzpicture}",
      `\\draw[->, TutInk!80, line width=0.85pt] (0,0) -- (8.8,0) node[below=5pt, pos=0.5, font=\\scriptsize\\bfseries, text=TutInk] {${xLbl}};`,
      `\\draw[->, TutInk!80, line width=0.85pt] (0,0) -- (0,4.0) node[above=7pt, pos=0.5, rotate=90, font=\\scriptsize\\bfseries, text=TutInk] {${yLbl}};`,
      "\\end{tikzpicture}",
      "\\end{minipage}",
      "\\end{center}",
    ].join("\n");
  }

  if (
    spec.kind === "train_track"
    || spec.kind === "orbital_diagram"
    || spec.kind === "lewis_vsepr"
    || spec.kind === "protocol_flow"
    || spec.kind === "organic_structure"
  ) {
    const promptByKind: Record<string, string> = {
      train_track: "Set up your dimensional-analysis train track, cancel units, and round to proper sig figs:",
      orbital_diagram: "Draw the orbital box diagram with spin arrows and write the electron configuration:",
      lewis_vsepr: "Draw the Lewis structure (with lone pairs and formal charges) and state the VSEPR geometry:",
      protocol_flow: "Outline the decision steps and critical thresholds in the workspace below:",
      organic_structure: "Draw the skeletal bond-line structure (with stereochemistry wedges/dashes) or curved-arrow mechanism:",
    };
    return [
      "\\begin{center}",
      "\\begin{minipage}{\\linewidth}\\centering",
      `{\\footnotesize\\sffamily\\bfseries\\color{TutMuted}${promptByKind[spec.kind]}}\\par\\vspace{4pt}`,
      "\\begin{tikzpicture}",
      "\\draw[TutBorder, dashed, rounded corners=4pt, line width=0.7pt] (0,0) rectangle (11.5,3.2);",
      "\\end{tikzpicture}",
      "\\end{minipage}",
      "\\end{center}",
    ].join("\n");
  }

  // Blank coordinate grid (used for coordinate & geometry sketching)
  const xTicks = buildTicks(bounds.xMin, bounds.xMax, Boolean(spec.piTicksX));
  const yTicks = buildTicks(bounds.yMin, bounds.yMax, false);
  const lines = [
    "\\begin{center}",
    "\\begin{minipage}{\\linewidth}\\centering",
    "\\begin{tikzpicture}",
    "\\begin{axis}[",
    "  width=0.76\\linewidth,",
    "  height=4.7cm,",
    `  xmin=${bounds.xMin}, xmax=${bounds.xMax},`,
    `  ymin=${bounds.yMin}, ymax=${bounds.yMax},`,
    `  xlabel={${escapeTexPlotText(spec.xLabel || "x")}},`,
    `  ylabel={${escapeTexPlotText(spec.yLabel || "y")}},`,
    "  grid=both,",
    "  grid style={line width=0.35pt, draw=TutBorder!75},",
    "  axis lines=box,",
    "  axis line style={draw=TutInk!65},",
    "  tick label style={font=\\scriptsize, text=TutMuted},",
    "  label style={font=\\footnotesize\\bfseries, text=TutInk},",
  ];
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
  if (bounds.yMin < 0 && bounds.yMax > 0) {
    lines.push(`\\draw[TutInk!75, line width=0.8pt] (axis cs:${bounds.xMin},0) -- (axis cs:${bounds.xMax},0);`);
  }
  if (bounds.xMin < 0 && bounds.xMax > 0) {
    lines.push(`\\draw[TutInk!75, line width=0.8pt] (axis cs:0,${bounds.yMin}) -- (axis cs:0,${bounds.yMax});`);
  }
  lines.push("\\end{axis}");
  lines.push("\\end{tikzpicture}");
  lines.push("\\end{minipage}");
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
  pm: "±", mp: "∓", times: "×", cdot: "·", div: "÷", ast: "∗", star: "⋆", bullet: "•",
  le: "≤", leq: "≤", ge: "≥", geq: "≥", nleq: "≰", ngeq: "≱", ne: "≠", neq: "≠", approx: "≈", equiv: "≡", sim: "∼", simeq: "≃", cong: "≅",
  propto: "∝", infty: "∞", partial: "∂", nabla: "∇", forall: "∀", exists: "∃",
  in: "∈", notin: "∉", subset: "⊂", subseteq: "⊆", supset: "⊃", supseteq: "⊇",
  cup: "∪", cap: "∩", setminus: "∖", emptyset: "∅", varnothing: "∅",
  mid: "∣", parallel: "∥", perp: "⊥", angle: "∠", triangle: "△",
  lvert: "|", rvert: "|", lVert: "‖", rVert: "‖", vert: "|", Vert: "‖",
  lfloor: "⌊", rfloor: "⌋", lceil: "⌈", rceil: "⌉", langle: "⟨", rangle: "⟩",
  neg: "¬", land: "∧", lor: "∨", oplus: "⊕", otimes: "⊗", bmod: "mod", checkmark: "✓",
  to: "→", rightarrow: "→", leftarrow: "←", uparrow: "↑", downarrow: "↓", longrightarrow: "⟶", longleftarrow: "⟵",
  rightleftharpoons: "⇌", leftrightharpoons: "⇋",
  Rightarrow: "⇒", Leftarrow: "⇐", implies: "⇒", impliedby: "⇐",
  Longrightarrow: "⟹", Longleftarrow: "⟸", iff: "⇔", Leftrightarrow: "⇔", Longleftrightarrow: "⟺",
  mapsto: "↦", longmapsto: "⟼", therefore: "∴", because: "∵", deg: "°", circ: "∘",
  ell: "ℓ", hbar: "ℏ", Re: "ℜ", Im: "ℑ", aleph: "ℵ", prime: "′", colon: ":",
  ldots: "…", cdots: "⋯", dots: "…", dotsb: "⋯", dotsc: "…", dotsi: "⋯", vdots: "⋮", ddots: "⋱",
  quad: "\u2001", qquad: "\u2001\u2001", enspace: "\u2002", thinspace: "\u2009", medspace: "\u2005", thickspace: "\u2004",
  ",": "\u2009", ":": "\u2005", ";": "\u2004", "!": "", " ": "\u00A0",
  "{": "{", "}": "}", "%": "%", "$": "$", "&": "&", "#": "#", "_": "_",
};

const WIDE_ARROW_COMMANDS = new Set([
  "implies", "impliedby", "iff", "Rightarrow", "Leftarrow", "Leftrightarrow",
  "Longrightarrow", "Longleftarrow", "Longleftrightarrow", "rightleftharpoons", "leftrightharpoons",
]);

const DELIMITER_SIZE_COMMANDS: Record<string, string> = {
  big: "1.2em", bigl: "1.2em", bigr: "1.2em", bigm: "1.2em",
  Big: "1.5em", Bigl: "1.5em", Bigr: "1.5em", Bigm: "1.5em",
  bigg: "1.85em", biggl: "1.85em", biggr: "1.85em", biggm: "1.85em",
  Bigg: "2.25em", Biggl: "2.25em", Biggr: "2.25em", Biggm: "2.25em",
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

function readDelimiterToken(s: string, pos: number): { sym: string; next: number } {
  while (pos < s.length && /\s/.test(s[pos])) pos++;
  if (pos >= s.length) return { sym: "", next: pos };
  if (s[pos] === ".") return { sym: "", next: pos + 1 };
  if (s[pos] === "\\") {
    const delim = readBracedArg(s, pos);
    const map: Record<string, string> = {
      "\\{": "{", "\\}": "}", "\\|": "‖", "\\langle": "⟨", "\\rangle": "⟩",
      "\\lfloor": "⌊", "\\rfloor": "⌋", "\\lceil": "⌈", "\\rceil": "⌉",
      "\\lvert": "|", "\\rvert": "|", "\\lVert": "‖", "\\rVert": "‖",
      "\\vert": "|", "\\Vert": "‖",
    };
    return { sym: map[delim.content] ?? delim.content.replace(/^\\/, ""), next: delim.next };
  }
  return { sym: s[pos], next: pos + 1 };
}

function renderLatexTextContentToMathML(rawText: string, bold = false): string {
  const unescaped = rawText.replace(/\\([%$&#_{}])/g, "$1");
  // Handle occasional inline $...$ nested inside \text{...}
  if (/(?<!\\)\$[^$\n]+\$/.test(unescaped)) {
    const parts = unescaped.split(/(?<!\\)\$([^$\n]+)(?<!\\)\$/g);
    const out: string[] = [];
    parts.forEach((p, idx) => {
      if (!p) return;
      if (idx % 2 === 1) {
        out.push(`<mrow>${renderLatexInnerToMathML(p)}</mrow>`);
      } else {
        const preserved = p.replace(/^ +| +$/g, m => "\u00A0".repeat(m.length));
        out.push(`<mtext${bold ? ' mathvariant="bold"' : ""}>${escapeXml(preserved)}</mtext>`);
      }
    });
    return `<mrow>${out.join("")}</mrow>`;
  }
  const preserved = unescaped.replace(/^ +| +$/g, m => "\u00A0".repeat(m.length));
  return `<mtext${bold ? ' mathvariant="bold"' : ""}>${escapeXml(preserved)}</mtext>`;
}

function renderChemChargeToMathML(chargeRaw: string): string {
  const s = chargeRaw.trim();
  if (!s) return "";
  const m = s.match(/^(\d*)([+-])$/);
  if (m) {
    const sign = m[2] === "-" ? "<mo>−</mo>" : "<mo>+</mo>";
    return m[1] ? `<mrow><mn>${escapeXml(m[1])}</mn>${sign}</mrow>` : sign;
  }
  const mRev = s.match(/^([+-])(\d+)$/);
  if (mRev) {
    const sign = mRev[1] === "-" ? "<mo>−</mo>" : "<mo>+</mo>";
    return `<mrow><mn>${escapeXml(mRev[2])}</mn>${sign}</mrow>`;
  }
  return `<mrow>${renderLatexInnerToMathML(s)}</mrow>`;
}

function renderChemArrowAnnotationToMathML(raw: string): string {
  const t = raw.trim();
  if (!t) return "";
  if (t.startsWith("$") && t.endsWith("$") && t.length >= 2) {
    return `<mrow>${renderLatexInnerToMathML(t.slice(1, -1))}</mrow>`;
  }
  if (/[\\^_]/.test(t)) {
    return `<mrow>${renderLatexInnerToMathML(t)}</mrow>`;
  }
  if (/^[A-Z][a-z]?(?:\d|[A-Z])/.test(t) || /^[A-Z][a-z]?$/.test(t)) {
    return `<mrow>${renderChemExprToMathML(t)}</mrow>`;
  }
  return `<mtext>${escapeXml(t)}</mtext>`;
}

/**
 * Compiles mhchem `\ce{...}` expressions into semantic MathML Core:
 * upright element symbols, subscripts, ionic charges (`Fe^3+`, `SO4^2-`, `OH^-`, `NH4^+`, `Ca^{2+}`),
 * phases (`(g)`, `(l)`, `(s)`, `(aq)`), isotopes (`^{14}_{6}C`), hydrate dots (`CuSO4.5H2O`),
 * and reaction arrows (`->`, `<=>`, `<-`, `->[heat]`, `->[\Delta]`).
 */
function renderChemExprToMathML(chemRaw: string): string {
  const s = chemRaw.trim();
  const out: string[] = [];
  let i = 0;
  let atSpeciesStart = true;

  const readChemChargeAfterCaret = (pos: number): { ml: string; next: number } => {
    if (pos >= s.length) return { ml: "", next: pos };
    if (s[pos] === "{") {
      const arg = readBracedArg(s, pos);
      return { ml: renderChemChargeToMathML(arg.content), next: arg.next };
    }
    // Match 2-, 3+, +, -, or single token
    const m = s.slice(pos).match(/^(\d+[+-]|[+-]\d+|[+-])/);
    if (m) {
      return { ml: renderChemChargeToMathML(m[1]), next: pos + m[1].length };
    }
    const arg = readBracedArg(s, pos);
    return { ml: renderChemChargeToMathML(arg.content), next: arg.next };
  };

  const attachTrailingSubSup = (baseMl: string): string => {
    let subMl = "";
    let supMl = "";

    // Optional explicit subscript digits directly following atom/group (e.g. H2, SO4, (NO3)2)
    if (i < s.length && /[0-9]/.test(s[i])) {
      let j = i;
      while (j < s.length && /[0-9]/.test(s[j])) j++;
      subMl = `<mn>${escapeXml(s.slice(i, j))}</mn>`;
      i = j;
    } else if (i < s.length && s[i] === "_") {
      const subArg = readBracedArg(s, i + 1);
      subMl = `<mrow>${renderLatexInnerToMathML(subArg.content)}</mrow>`;
      i = subArg.next;
    }

    // Optional explicit caret charge/superscript (^2-, ^3+, ^+, ^-, ^{2+})
    if (i < s.length && s[i] === "^") {
      const chg = readChemChargeAfterCaret(i + 1);
      supMl = chg.ml;
      i = chg.next;
    } else if (
      i < s.length
      && (s[i] === "+" || s[i] === "-")
      && (
        i + 1 >= s.length
        || /[\s,;)\]]/.test(s[i + 1])
        || /^\((?:aq|s|l|g)\)/i.test(s.slice(i + 1))
      )
    ) {
      // Implicit attached unit charge (e.g. NH4+, OH-, H+(aq), CH3COO-(aq), e-)
      supMl = s[i] === "-" ? "<mo>−</mo>" : "<mo>+</mo>";
      i++;
    }

    if (subMl && supMl) return `<msubsup>${baseMl}${subMl}${supMl}</msubsup>`;
    if (subMl) return `<msub>${baseMl}${subMl}</msub>`;
    if (supMl) return `<msup>${baseMl}${supMl}</msup>`;
    return baseMl;
  };

  while (i < s.length) {
    const ch = s[i];
    if (/\s/.test(ch)) {
      i++;
      continue;
    }

    // Reaction arrows: <=>, <->, <<=>, <=>>, ->, <-
    const arrowMatch = s.slice(i).match(/^(<<=>|<=>>|<=>|<->|->|<-)/);
    if (arrowMatch) {
      const rawArr = arrowMatch[1];
      i += rawArr.length;
      const sym = rawArr === "->" ? "→" : rawArr === "<-" ? "←" : "⇌";
      const aboveOpt = readOptionalBracketArg(s, i);
      let belowOpt: { content: string; next: number } | null = null;
      if (aboveOpt) {
        i = aboveOpt.next;
        belowOpt = readOptionalBracketArg(s, i);
        if (belowOpt) i = belowOpt.next;
      }
      const arrowMo = `<mo lspace="0.38em" rspace="0.38em">${sym}</mo>`;
      if (aboveOpt && belowOpt) {
        out.push(`<munderover>${arrowMo}${renderChemArrowAnnotationToMathML(belowOpt.content)}${renderChemArrowAnnotationToMathML(aboveOpt.content)}</munderover>`);
      } else if (aboveOpt) {
        out.push(`<mover>${arrowMo}${renderChemArrowAnnotationToMathML(aboveOpt.content)}</mover>`);
      } else {
        out.push(arrowMo);
      }
      atSpeciesStart = true;
      continue;
    }

    // Isotope pre-scripts at start of a species: ^{14}_{6}C, _{6}^{14}C, ^{14}C
    if (atSpeciesStart && (ch === "^" || ch === "_")) {
      let preSup = "";
      let preSub = "";
      while (i < s.length && (s[i] === "^" || s[i] === "_")) {
        const kind = s[i];
        const arg = readBracedArg(s, i + 1);
        i = arg.next;
        if (kind === "^") preSup = `<mrow>${renderLatexInnerToMathML(arg.content)}</mrow>`;
        else preSub = `<mrow>${renderLatexInnerToMathML(arg.content)}</mrow>`;
        while (i < s.length && /\s/.test(s[i])) i++;
      }
      // Read the following element symbol (e.g. C, U, He)
      let baseMl = "<mrow></mrow>";
      if (i < s.length && /[A-Z]/.test(s[i])) {
        let sym = s[i++];
        if (i < s.length && /[a-z]/.test(s[i])) sym += s[i++];
        baseMl = `<mi mathvariant="normal">${escapeXml(sym)}</mi>`;
      } else if (i < s.length && /[a-z]/.test(s[i])) {
        baseMl = `<mi mathvariant="normal">${escapeXml(s[i++])}</mi>`;
      }
      const postSub = i < s.length && /[0-9]/.test(s[i])
        ? (() => {
            let j = i;
            while (j < s.length && /[0-9]/.test(s[j])) j++;
            const d = s.slice(i, j);
            i = j;
            return `<mn>${escapeXml(d)}</mn>`;
          })()
        : "";
      const postSup = i < s.length && s[i] === "^"
        ? (() => {
            const c = readChemChargeAfterCaret(i + 1);
            i = c.next;
            return c.ml;
          })()
        : "";
      const postPart = postSub || postSup ? `${postSub || "<none/>"}${postSup || "<none/>"}` : "";
      out.push(`<mmultiscripts>${baseMl}${postPart}<mprescripts/>${preSub || "<none/>"}${preSup || "<none/>"}</mmultiscripts>`);
      atSpeciesStart = false;
      continue;
    }

    // Leading stoichiometric coefficient (e.g. 2H2, 5H2O, 1/2 O2, 0.5 O2)
    if (atSpeciesStart && /[0-9]/.test(ch)) {
      let j = i;
      while (j < s.length && /[0-9.]/.test(s[j])) j++;
      if (j < s.length && s[j] === "/" && j + 1 < s.length && /[0-9]/.test(s[j + 1])) {
        const num = s.slice(i, j);
        let k = j + 1;
        while (k < s.length && /[0-9]/.test(s[k])) k++;
        const den = s.slice(j + 1, k);
        out.push(`<mfrac><mn>${escapeXml(num)}</mn><mn>${escapeXml(den)}</mn></mfrac><mspace width="0.14em"/>`);
        i = k;
      } else {
        out.push(`<mn>${escapeXml(s.slice(i, j))}</mn>`);
        i = j;
      }
      atSpeciesStart = false;
      continue;
    }

    // Reaction plus operator (separated by space or at species start)
    if (ch === "+" && (atSpeciesStart || (i > 0 && /\s/.test(s[i - 1])))) {
      out.push(`<mo lspace="0.32em" rspace="0.32em">+</mo>`);
      i++;
      atSpeciesStart = true;
      continue;
    }

    // Hydrate dot (CuSO4.5H2O or CuSO4*5H2O)
    if (!atSpeciesStart && (ch === "." || ch === "*" || ch === "·")) {
      out.push(`<mo lspace="0.14em" rspace="0.14em">·</mo>`);
      i++;
      atSpeciesStart = true;
      continue;
    }

    // Phase annotation (g), (l), (s), (aq) rendered upright
    const phaseMatch = s.slice(i).match(/^\((aq|g|l|s)\)/);
    if (phaseMatch) {
      if (out.length > 0) out.push(`<mspace width="0.1em"/>`);
      out.push(`<mrow><mo stretchy="false">(</mo><mi mathvariant="normal">${phaseMatch[1]}</mi><mo stretchy="false">)</mo></mrow>`);
      i += phaseMatch[0].length;
      atSpeciesStart = false;
      continue;
    }

    // Parenthesized / bracketed chemical groups: Ca(NO3)2, [Fe(CN)6]^4-
    if (ch === "(" || ch === "[") {
      const closeCh = ch === "(" ? ")" : "]";
      let depth = 0;
      let endIdx = -1;
      for (let k = i; k < s.length; k++) {
        if (s[k] === ch) depth++;
        else if (s[k] === closeCh) {
          depth--;
          if (depth === 0) {
            endIdx = k;
            break;
          }
        }
      }
      if (endIdx > i) {
        const inner = s.slice(i + 1, endIdx);
        i = endIdx + 1;
        const grpMl = `<mrow><mo stretchy="false">${escapeXml(ch)}</mo>${renderChemExprToMathML(inner)}<mo stretchy="false">${escapeXml(closeCh)}</mo></mrow>`;
        out.push(attachTrailingSubSup(grpMl));
        atSpeciesStart = false;
        continue;
      }
    }

    // Inline math inside \ce{...}: $...$
    if (ch === "$") {
      const endDollar = s.indexOf("$", i + 1);
      if (endDollar > i) {
        out.push(`<mrow>${renderLatexInnerToMathML(s.slice(i + 1, endDollar))}</mrow>`);
        i = endDollar + 1;
        atSpeciesStart = false;
        continue;
      }
    }

    // LaTeX command inside \ce{...} (e.g. \Delta, \alpha, \gamma)
    if (ch === "\\") {
      let j = i + 1;
      if (j < s.length && /[a-zA-Z]/.test(s[j])) {
        while (j < s.length && /[a-zA-Z]/.test(s[j])) j++;
      } else if (j < s.length) {
        j++;
      }
      const cmdTok = s.slice(i, j);
      i = j;
      out.push(`<mrow>${renderLatexInnerToMathML(cmdTok)}</mrow>`);
      atSpeciesStart = false;
      continue;
    }

    // Element symbol (Uppercase + optional lowercase) or electron/neutron (e^-, n, p^+)
    if (/[A-Z]/.test(ch)) {
      let sym = ch;
      i++;
      if (i < s.length && /[a-z]/.test(s[i])) {
        sym += s[i++];
      }
      out.push(attachTrailingSubSup(`<mi mathvariant="normal">${escapeXml(sym)}</mi>`));
      atSpeciesStart = false;
      continue;
    }

    if (ch === "e" && (s[i + 1] === "^" || s[i + 1] === "-")) {
      i++;
      out.push(attachTrailingSubSup(`<mi mathvariant="normal">e</mi>`));
      atSpeciesStart = false;
      continue;
    }

    // Chemical bond symbols: = (double), # (triple), - (single bond between atoms)
    if (ch === "=") {
      out.push(`<mo>=</mo>`);
      i++;
      atSpeciesStart = false;
      continue;
    }
    if (ch === "#") {
      out.push(`<mo>≡</mo>`);
      i++;
      atSpeciesStart = false;
      continue;
    }
    if (ch === "-") {
      out.push(`<mo>−</mo>`);
      i++;
      atSpeciesStart = false;
      continue;
    }

    // Lowercase text tokens inside \ce{...} (e.g. "heat", "aq")
    if (/[a-z]/.test(ch)) {
      let j = i;
      while (j < s.length && /[a-z]/.test(s[j])) j++;
      const word = s.slice(i, j);
      i = j;
      out.push(attachTrailingSubSup(`<mi mathvariant="normal">${escapeXml(word)}</mi>`));
      atSpeciesStart = false;
      continue;
    }

    out.push(`<mo>${escapeXml(ch)}</mo>`);
    i++;
    atSpeciesStart = false;
  }

  return `<mrow>${out.join("")}</mrow>`;
}

const SI_PREFIX_MAP: Record<string, string> = {
  kilo: "k", milli: "m", micro: "µ", nano: "n", pico: "p",
  centi: "c", deci: "d", mega: "M", giga: "G", tera: "T", femto: "f",
};

const SI_UNIT_MAP: Record<string, string> = {
  mol: "mol", mole: "mol", liter: "L", litre: "L",
  gram: "g", kilogram: "kg", meter: "m", metre: "m",
  second: "s", minute: "min", hour: "h", day: "d",
  kelvin: "K", celsius: "°C", degreeCelsius: "°C", degree: "°",
  joule: "J", kilojoule: "kJ", calorie: "cal",
  pascal: "Pa", atm: "atm", bar: "bar", torr: "torr", mmHg: "mmHg",
  molar: "M", hertz: "Hz", newton: "N", watt: "W",
  volt: "V", ampere: "A", coulomb: "C", ohm: "Ω",
  angstrom: "Å", percent: "%",
};

function renderSiNumberToMathML(raw: string): string {
  const s = raw.trim();
  const sci = s.match(/^([+-]?)(\d+(?:\.\d+)?)[eE]([+-]?\d+)$/);
  if (sci) {
    const signMl = sci[1] === "-" ? "<mo>−</mo>" : "";
    const expVal = sci[3].replace(/^\+/, "");
    const expMl = expVal.startsWith("-")
      ? `<mrow><mo>−</mo><mn>${escapeXml(expVal.slice(1))}</mn></mrow>`
      : `<mn>${escapeXml(expVal)}</mn>`;
    return `<mrow>${signMl}<mn>${escapeXml(sci[2])}</mn><mo lspace="0.16em" rspace="0.16em">×</mo><msup><mn>10</mn>${expMl}</msup></mrow>`;
  }
  const plain = s.match(/^([+-]?)(\d+(?:\.\d+)?)$/);
  if (plain) {
    const signMl = plain[1] === "-" ? "<mo>−</mo>" : "";
    return plain[1] === "-"
      ? `<mrow>${signMl}<mn>${escapeXml(plain[2])}</mn></mrow>`
      : `<mn>${escapeXml(plain[2])}</mn>`;
  }
  return `<mrow>${renderLatexInnerToMathML(s)}</mrow>`;
}

function renderSiUnitToMathML(unitRaw: string): string {
  const s = unitRaw.trim();
  const nodes: string[] = [];
  let pendingPrefix = "";
  let i = 0;

  while (i < s.length) {
    const ch = s[i];
    if (/\s/.test(ch)) {
      i++;
      continue;
    }
    if (ch === "\\") {
      let j = i + 1;
      if (j < s.length && /[a-zA-Z]/.test(s[j])) {
        while (j < s.length && /[a-zA-Z]/.test(s[j])) j++;
      } else if (j < s.length) {
        j++;
      }
      const cmd = s.slice(i + 1, j);
      i = j;

      if (cmd in SI_PREFIX_MAP) {
        pendingPrefix += SI_PREFIX_MAP[cmd];
        continue;
      }
      if (cmd in SI_UNIT_MAP) {
        const txt = `${pendingPrefix}${SI_UNIT_MAP[cmd]}`;
        pendingPrefix = "";
        nodes.push(`<mi mathvariant="normal">${escapeXml(txt)}</mi>`);
        continue;
      }
      if (cmd === "per") {
        if (pendingPrefix) {
          nodes.push(`<mi mathvariant="normal">${escapeXml(pendingPrefix)}</mi>`);
          pendingPrefix = "";
        }
        nodes.push(`<mo lspace="0.06em" rspace="0.06em">/</mo>`);
        continue;
      }
      if (cmd === "squared" || cmd === "cubed") {
        const base = nodes.pop() || "<mrow></mrow>";
        nodes.push(`<msup>${base}<mn>${cmd === "squared" ? "2" : "3"}</mn></msup>`);
        continue;
      }
      if (cmd === "tothe") {
        const arg = readBracedArg(s, i);
        i = arg.next;
        const base = nodes.pop() || "<mrow></mrow>";
        nodes.push(`<msup>${base}<mrow>${renderLatexInnerToMathML(arg.content)}</mrow></msup>`);
        continue;
      }
      if (cmd === "frac" || cmd === "dfrac" || cmd === "tfrac") {
        const num = readBracedArg(s, i);
        const den = readBracedArg(s, num.next);
        i = den.next;
        nodes.push(`<mfrac>${renderSiUnitToMathML(num.content)}${renderSiUnitToMathML(den.content)}</mfrac>`);
        continue;
      }
      if (cmd === "text" || cmd === "textrm" || cmd === "mathrm") {
        const arg = readBracedArg(s, i);
        i = arg.next;
        nodes.push(renderSiUnitToMathML(arg.content));
        continue;
      }
      if (cmd === "circ") {
        nodes.push(`<mo>°</mo>`);
        continue;
      }
      if (cmd === "%") {
        nodes.push(`<mo>%</mo>`);
        continue;
      }
      if (cmd === "cdot") {
        nodes.push(`<mo lspace="0.12em" rspace="0.12em">·</mo>`);
        continue;
      }
      // Fallback command inside \si
      nodes.push(`<mi mathvariant="normal">${escapeXml(`${pendingPrefix}${cmd}`)}</mi>`);
      pendingPrefix = "";
      continue;
    }

    if (ch === "^") {
      const arg = readBracedArg(s, i + 1);
      i = arg.next;
      const base = nodes.pop() || "<mrow></mrow>";
      nodes.push(`<msup>${base}<mrow>${renderLatexInnerToMathML(arg.content)}</mrow></msup>`);
      continue;
    }
    if (ch === "." || ch === "·") {
      nodes.push(`<mo lspace="0.12em" rspace="0.12em">·</mo>`);
      i++;
      continue;
    }
    if (ch === "/") {
      nodes.push(`<mo lspace="0.06em" rspace="0.06em">/</mo>`);
      i++;
      continue;
    }
    if (ch === "(" || ch === ")") {
      nodes.push(`<mo stretchy="false">${ch}</mo>`);
      i++;
      continue;
    }
    if (/[a-zA-Z°µΩÅ%]/.test(ch)) {
      let j = i;
      while (j < s.length && /[a-zA-Z°µΩÅ%]/.test(s[j])) j++;
      const word = `${pendingPrefix}${s.slice(i, j)}`;
      pendingPrefix = "";
      nodes.push(`<mi mathvariant="normal">${escapeXml(word)}</mi>`);
      i = j;
      continue;
    }
    if (/[0-9]/.test(ch)) {
      let j = i;
      while (j < s.length && /[0-9]/.test(s[j])) j++;
      nodes.push(`<mn>${escapeXml(s.slice(i, j))}</mn>`);
      i = j;
      continue;
    }
    nodes.push(`<mo>${escapeXml(ch)}</mo>`);
    i++;
  }
  if (pendingPrefix) {
    nodes.push(`<mi mathvariant="normal">${escapeXml(pendingPrefix)}</mi>`);
  }
  return `<mrow>${nodes.join("")}</mrow>`;
}

function renderLatexInnerToMathML(raw: string): string {
  const s = raw.trim();
  const stack: Array<{ openSym?: string; nodes: string[]; kinds: string[] }> = [{ nodes: [], kinds: [] }];
  const current = () => stack[stack.length - 1];

  const pushNode = (html: string, kind: "atom" | "text" | "op" | "open" | "close" | "punct" | "space") => {
    const frame = current();
    const prevKind = frame.kinds[frame.kinds.length - 1];
    // Prevent glued text+math like "ifu >= 0", "ory = 6x-1", "Domain:[-4,-1)", "(a)5", "37ln(5)minutes"
    if (
      (prevKind === "text" && (kind === "atom" || kind === "open" || kind === "op"))
      || ((prevKind === "atom" || prevKind === "close") && kind === "text")
    ) {
      const prevHtml = frame.nodes[frame.nodes.length - 1] || "";
      const hasTrailingNbsp = prevKind === "text" && prevHtml.includes("\u00A0</mtext>");
      const hasLeadingNbsp = kind === "text" && html.includes(">\u00A0");
      if (!hasTrailingNbsp && !hasLeadingNbsp) {
        frame.nodes.push(`<mspace width="0.26em"/>`);
        frame.kinds.push("space");
      }
    }
    frame.nodes.push(html);
    frame.kinds.push(kind);
  };

  const popLastNode = (): string => {
    const frame = current();
    frame.kinds.pop();
    return frame.nodes.pop() || "<mrow></mrow>";
  };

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
      pushNode(`<mrow>${renderLatexInnerToMathML(grp.content)}</mrow>`, "atom");
      i = grp.next;
      continue;
    }

    // Superscript / subscript attached to previous atom
    if (ch === "^" || ch === "_") {
      const base = popLastNode();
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
        pushNode(`<msubsup>${base}<mrow>${renderLatexInnerToMathML(subContent)}</mrow><mrow>${renderLatexInnerToMathML(supContent)}</mrow></msubsup>`, "atom");
        i = secondArg.next;
      } else if (firstKind === "^") {
        pushNode(`<msup>${base}<mrow>${renderLatexInnerToMathML(firstArg.content)}</mrow></msup>`, "atom");
        i = firstArg.next;
      } else {
        pushNode(`<msub>${base}<mrow>${renderLatexInnerToMathML(firstArg.content)}</mrow></msub>`, "atom");
        i = firstArg.next;
      }
      continue;
    }

    // LaTeX command
    if (ch === "\\") {
      if (s[i + 1] === "\\") {
        pushNode(`<mspace linebreak="newline"/>`, "space");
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

      if (cmd === "ce") {
        const arg = readBracedArg(s, i);
        i = arg.next;
        pushNode(renderChemExprToMathML(arg.content), "atom");
        continue;
      }
      if (cmd === "qty" || cmd === "SI") {
        const numArg = readBracedArg(s, i);
        const unitArg = readBracedArg(s, numArg.next);
        i = unitArg.next;
        pushNode(
          `<mrow>${renderSiNumberToMathML(numArg.content)}<mspace width="0.22em"/>${renderSiUnitToMathML(unitArg.content)}</mrow>`,
          "atom",
        );
        continue;
      }
      if (cmd === "si" || cmd === "unit") {
        const unitArg = readBracedArg(s, i);
        i = unitArg.next;
        pushNode(renderSiUnitToMathML(unitArg.content), "atom");
        continue;
      }
      if (cmd === "xrightarrow" || cmd === "xleftarrow") {
        const belowOpt = readOptionalBracketArg(s, i);
        if (belowOpt) i = belowOpt.next;
        const aboveArg = readBracedArg(s, i);
        i = aboveArg.next;
        const arrowMo = `<mo lspace="0.36em" rspace="0.36em">${cmd === "xleftarrow" ? "⟵" : "⟶"}</mo>`;
        const aboveMl = aboveArg.content.trim() ? `<mrow>${renderLatexInnerToMathML(aboveArg.content)}</mrow>` : "";
        const belowMl = belowOpt && belowOpt.content.trim() ? `<mrow>${renderLatexInnerToMathML(belowOpt.content)}</mrow>` : "";
        if (aboveMl && belowMl) {
          pushNode(`<munderover>${arrowMo}${belowMl}${aboveMl}</munderover>`, "op");
        } else if (aboveMl) {
          pushNode(`<mover>${arrowMo}${aboveMl}</mover>`, "op");
        } else if (belowMl) {
          pushNode(`<munder>${arrowMo}${belowMl}</munder>`, "op");
        } else {
          pushNode(arrowMo, "op");
        }
        continue;
      }
      if (cmd === "begin") {
        const envArg = readBracedArg(s, i);
        i = envArg.next;
        const endMarker = `\\end{${envArg.content}}`;
        const endIdx = s.indexOf(endMarker, i);
        const body = endIdx >= 0 ? s.slice(i, endIdx) : s.slice(i);
        i = endIdx >= 0 ? endIdx + endMarker.length : s.length;
        pushNode(renderLatexEnvironmentToMathML(envArg.content, body), "atom");
        continue;
      }
      if (cmd === "frac" || cmd === "dfrac" || cmd === "tfrac") {
        const num = readBracedArg(s, i);
        const den = readBracedArg(s, num.next);
        i = den.next;
        pushNode(`<mfrac><mrow>${renderLatexInnerToMathML(num.content)}</mrow><mrow>${renderLatexInnerToMathML(den.content)}</mrow></mfrac>`, "atom");
        continue;
      }
      if (cmd === "sqrt") {
        const opt = readOptionalBracketArg(s, i);
        if (opt) {
          const rad = readBracedArg(s, opt.next);
          i = rad.next;
          pushNode(`<mroot><mrow>${renderLatexInnerToMathML(rad.content)}</mrow><mrow>${renderLatexInnerToMathML(opt.content)}</mrow></mroot>`, "atom");
        } else {
          const rad = readBracedArg(s, i);
          i = rad.next;
          pushNode(`<msqrt><mrow>${renderLatexInnerToMathML(rad.content)}</mrow></msqrt>`, "atom");
        }
        continue;
      }
      if (cmd === "text" || cmd === "textrm" || cmd === "mathrm" || cmd === "operatorname" || cmd === "textbf" || cmd === "textit") {
        const arg = readBracedArg(s, i);
        i = arg.next;
        const isOpName = cmd === "operatorname" || cmd === "mathrm";
        if (isOpName) {
          const clean = arg.content.replace(/\\([%$&#_{}])/g, "$1");
          pushNode(`<mi mathvariant="normal">${escapeXml(clean)}</mi>`, "atom");
        } else {
          pushNode(renderLatexTextContentToMathML(arg.content, cmd === "textbf"), "text");
        }
        continue;
      }
      if (cmd === "mathbf" || cmd === "boldsymbol" || cmd === "mathbb" || cmd === "mathcal") {
        const arg = readBracedArg(s, i);
        i = arg.next;
        if (cmd === "mathbb") {
          const bbMap: Record<string, string> = { R: "ℝ", Z: "ℤ", N: "ℕ", Q: "ℚ", C: "ℂ" };
          const mapped = bbMap[arg.content.trim()] || arg.content;
          pushNode(`<mi mathvariant="normal">${escapeXml(mapped)}</mi>`, "atom");
        } else {
          pushNode(`<mrow mathvariant="bold">${renderLatexInnerToMathML(arg.content)}</mrow>`, "atom");
        }
        continue;
      }
      if (cmd === "boxed") {
        const arg = readBracedArg(s, i);
        i = arg.next;
        pushNode(`<mrow style="border:1.5px solid currentColor;padding:2px 6px;border-radius:4px;">${renderLatexInnerToMathML(arg.content)}</mrow>`, "atom");
        continue;
      }
      if (cmd === "overline" || cmd === "bar") {
        const arg = readBracedArg(s, i);
        i = arg.next;
        pushNode(`<mover accent="true"><mrow>${renderLatexInnerToMathML(arg.content)}</mrow><mo>‾</mo></mover>`, "atom");
        continue;
      }
      if (cmd === "vec") {
        const arg = readBracedArg(s, i);
        i = arg.next;
        pushNode(`<mover accent="true"><mrow>${renderLatexInnerToMathML(arg.content)}</mrow><mo>→</mo></mover>`, "atom");
        continue;
      }
      if (cmd === "hat" || cmd === "widehat") {
        const arg = readBracedArg(s, i);
        i = arg.next;
        pushNode(`<mover accent="true"><mrow>${renderLatexInnerToMathML(arg.content)}</mrow><mo>^</mo></mover>`, "atom");
        continue;
      }
      if (cmd === "tilde" || cmd === "widetilde") {
        const arg = readBracedArg(s, i);
        i = arg.next;
        pushNode(`<mover accent="true"><mrow>${renderLatexInnerToMathML(arg.content)}</mrow><mo>~</mo></mover>`, "atom");
        continue;
      }
      if (cmd === "dot" || cmd === "ddot") {
        const arg = readBracedArg(s, i);
        i = arg.next;
        pushNode(`<mover accent="true"><mrow>${renderLatexInnerToMathML(arg.content)}</mrow><mo>${cmd === "ddot" ? "¨" : "˙"}</mo></mover>`, "atom");
        continue;
      }
      if (cmd === "binom" || cmd === "dbinom" || cmd === "tbinom") {
        const top = readBracedArg(s, i);
        const bot = readBracedArg(s, top.next);
        i = bot.next;
        pushNode(`<mrow><mo stretchy="true">(</mo><mfrac linethickness="0"><mrow>${renderLatexInnerToMathML(top.content)}</mrow><mrow>${renderLatexInnerToMathML(bot.content)}</mrow></mfrac><mo stretchy="true">)</mo></mrow>`, "atom");
        continue;
      }
      if (cmd === "pmod") {
        const arg = readBracedArg(s, i);
        i = arg.next;
        pushNode(`<mrow><mspace width="0.4em"/><mo stretchy="false">(</mo><mi mathvariant="normal">mod</mi><mspace width="0.25em"/>${renderLatexInnerToMathML(arg.content)}<mo stretchy="false">)</mo></mrow>`, "atom");
        continue;
      }
      // Scoped \left ... \right wrapped in its own <mrow> so delimiters NEVER stretch to sibling cases/matrices!
      if (cmd === "left") {
        const delim = readDelimiterToken(s, i);
        i = delim.next;
        stack.push({ openSym: delim.sym, nodes: [], kinds: [] });
        continue;
      }
      if (cmd === "right") {
        const delim = readDelimiterToken(s, i);
        i = delim.next;
        if (stack.length > 1) {
          const closed = stack.pop()!;
          const openTag = closed.openSym ? `<mo stretchy="true" form="prefix">${escapeXml(closed.openSym)}</mo>` : "";
          const closeTag = delim.sym ? `<mo stretchy="true" form="postfix">${escapeXml(delim.sym)}</mo>` : "";
          pushNode(`<mrow>${openTag}${closed.nodes.join("")}${closeTag}</mrow>`, "atom");
        } else if (delim.sym) {
          pushNode(`<mo stretchy="false">${escapeXml(delim.sym)}</mo>`, "close");
        }
        continue;
      }
      if (cmd === "middle") {
        const delim = readDelimiterToken(s, i);
        i = delim.next;
        if (delim.sym) {
          pushNode(`<mo stretchy="true">${escapeXml(delim.sym)}</mo>`, "op");
        }
        continue;
      }
      if (cmd in DELIMITER_SIZE_COMMANDS) {
        const delim = readDelimiterToken(s, i);
        i = delim.next;
        if (delim.sym) {
          const sz = DELIMITER_SIZE_COMMANDS[cmd];
          const isOpen = "([{⟨⌊⌈".includes(delim.sym);
          const isClose = ")]}⟩⌋⌉".includes(delim.sym);
          pushNode(
            `<mo stretchy="true" minsize="${sz}" maxsize="${sz}">${escapeXml(delim.sym)}</mo>`,
            isOpen ? "open" : isClose ? "close" : "op",
          );
        }
        continue;
      }
      if (cmd === "sum" || cmd === "prod" || cmd === "int" || cmd === "iint" || cmd === "iiint" || cmd === "oint") {
        const opMap: Record<string, string> = {
          sum: "∑", prod: "∏", int: "∫", iint: "∬", iiint: "∭", oint: "∮",
        };
        pushNode(`<mo largeop="true">${opMap[cmd]}</mo>`, "op");
        continue;
      }
      if (LATEX_OPERATORS.has(cmd)) {
        pushNode(`<mi mathvariant="normal">${cmd}</mi><mo>\u2061</mo>`, "atom");
        continue;
      }
      if (cmd in LATEX_SYMBOLS) {
        const sym = LATEX_SYMBOLS[cmd];
        if (sym) {
          const isGreek = /^[α-ωΑ-Ω]$/.test(sym);
          const isSpace = /^\s+$/.test(sym);
          if (isSpace) {
            pushNode(`<mspace width="${cmd === "qquad" ? "2em" : cmd === "quad" ? "1em" : "0.22em"}"/>`, "space");
          } else if (WIDE_ARROW_COMMANDS.has(cmd)) {
            pushNode(`<mo lspace="0.38em" rspace="0.38em">${escapeXml(sym)}</mo>`, "op");
          } else if (isGreek) {
            pushNode(`<mi>${sym}</mi>`, "atom");
          } else {
            const isDelim = "{}|".includes(sym);
            pushNode(
              `<mo${isDelim ? ' stretchy="false"' : ""}>${escapeXml(sym)}</mo>`,
              sym === "{" ? "open" : sym === "}" ? "close" : "op",
            );
          }
        }
        continue;
      }
      if (cmd === "displaystyle" || cmd === "textstyle" || cmd === "scriptstyle" || cmd === "nolimits" || cmd === "limits" || cmd === "phantom") {
        if (cmd === "phantom") {
          const arg = readBracedArg(s, i);
          i = arg.next;
        }
        continue;
      }
      if (cmd === "hspace" || cmd === "vspace") {
        const arg = readBracedArg(s, i);
        i = arg.next;
        pushNode(`<mspace width="0.5em"/>`, "space");
        continue;
      }
      // Safe fallback for unknown command
      pushNode(`<mtext>${escapeXml(cmd)}</mtext>`, "text");
      continue;
    }

    // Numbers
    if (/[0-9]/.test(ch)) {
      let j = i;
      while (j < s.length && /[0-9.]/.test(s[j])) j++;
      pushNode(`<mn>${escapeXml(s.slice(i, j))}</mn>`, "atom");
      i = j;
      continue;
    }

    // Variables
    if (/[a-zA-Z]/.test(ch)) {
      pushNode(`<mi>${ch}</mi>`, "atom");
      i++;
      continue;
    }

    // Operators, delimiters & punctuation — bare delimiters get stretchy="false" so they NEVER blow up next to cases!
    if (ch === "-") {
      pushNode("<mo>−</mo>", "op");
      i++;
      continue;
    }
    if (ch === "'") {
      pushNode("<mo>ʹ</mo>", "atom");
      i++;
      continue;
    }
    if (ch === "&") {
      i++;
      continue;
    }
    if ("([".includes(ch)) {
      pushNode(`<mo stretchy="false">${escapeXml(ch)}</mo>`, "open");
      i++;
      continue;
    }
    if (")]".includes(ch)) {
      pushNode(`<mo stretchy="false">${escapeXml(ch)}</mo>`, "close");
      i++;
      continue;
    }
    if (ch === "|") {
      pushNode(`<mo stretchy="false">|</mo>`, "op");
      i++;
      continue;
    }
    if (",;.:!".includes(ch)) {
      pushNode(`<mo>${escapeXml(ch)}</mo>`, "punct");
      i++;
      continue;
    }
    pushNode(`<mo>${escapeXml(ch)}</mo>`, "op");
    i++;
  }

  // Unwind any unclosed \left cleanly
  while (stack.length > 1) {
    const unclosed = stack.pop()!;
    const openTag = unclosed.openSym ? `<mo stretchy="false">${escapeXml(unclosed.openSym)}</mo>` : "";
    current().nodes.push(`<mrow>${openTag}${unclosed.nodes.join("")}</mrow>`);
  }

  return stack[0].nodes.join("");
}

/**
 * Splits overly wide single-line multi-part answers like "(a) ...; (b) ...; (c) ...; (d) ..."
 * into clean lines so neither MathML boxes nor XeLaTeX equations ever overflow horizontally.
 */
export function splitWideMultiPartLatex(latex: string, maxSingleLineChars = 76): string[] | null {
  const trimmed = String(latex || "").trim();
  if (trimmed.length <= maxSingleLineChars) return null;
  if (/\\begin\{|\\\\/.test(trimmed)) return null;

  // Split at semicolon/quad boundaries immediately preceding subpart labels (a)-(h)
  const splitRe = /(?:;\s*(?:\\q?quad\s*)?|\\q?quad\s+)(?=(?:\\text\{)?\([a-h]\))/g;
  const parts = trimmed.split(splitRe).map(p => p.trim()).filter(Boolean);
  if (parts.length < 2) return null;

  // Group into balanced lines of <= ~68 raw chars each
  const lines: string[] = [];
  let cur = "";
  for (const part of parts) {
    const candidate = cur ? `${cur}; \\quad ${part}` : part;
    if (cur && candidate.length > maxSingleLineChars) {
      lines.push(cur);
      cur = part;
    } else {
      cur = candidate;
    }
  }
  if (cur) lines.push(cur);
  return lines.length >= 2 ? lines : null;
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

  const wrappedLines = splitWideMultiPartLatex(trimmed, display ? 74 : 62);
  if (wrappedLines) {
    const mtrRows = wrappedLines
      .map(line => `<mtr><mtd style="text-align:left;">${renderLatexInnerToMathML(line)}</mtd></mtr>`)
      .join("");
    const displayAttr = display ? ' display="block"' : "";
    return `<math xmlns="http://www.w3.org/1998/Math/MathML"${displayAttr}><mtable>${mtrRows}</mtable></math>`;
  }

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
      out += renderProseWithBareChemAndSi(input.slice(lastIndex, match.index));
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
    out += renderProseWithBareChemAndSi(input.slice(lastIndex));
  }
  return out;
}

/**
 * Scans plain prose (outside `$...$` and inline backtick code spans) for bare `\ce{...}`,
 * `\qty{...}{...}`, `\SI{...}{...}`, `\si{...}`, and `\unit{...}` commands with balanced braces,
 * rendering them natively as inline MathML so chemistry prose renders crisply even without `$...$`.
 */
function renderProseWithBareChemAndSi(text: string): string {
  if (!/\\(?:ce|qty|SI|si|unit)\s*\{/.test(text)) {
    return formatSafeProseFragment(text);
  }
  // Preserve inline code spans verbatim
  const codeSegments = text.split(/(`[^`\n]+`)/g);
  return codeSegments
    .map((seg, idx) => {
      if (idx % 2 === 1 && seg.startsWith("`") && seg.endsWith("`")) {
        return `<code class="tut-code">${escapeXml(seg.slice(1, -1))}</code>`;
      }
      let out = "";
      let i = 0;
      let plainStart = 0;
      while (i < seg.length) {
        if (seg[i] === "\\") {
          const cmdMatch = seg.slice(i).match(/^\\(ce|qty|SI|si|unit)(?=\s*\{)/);
          if (cmdMatch) {
            const cmdName = cmdMatch[1];
            const arg1 = readBracedArg(seg, i + 1 + cmdName.length);
            let endPos = arg1.next;
            if (cmdName === "qty" || cmdName === "SI") {
              const arg2 = readBracedArg(seg, arg1.next);
              endPos = arg2.next;
            }
            if (i > plainStart) {
              out += formatSafeProseFragment(seg.slice(plainStart, i));
            }
            const rawCmd = seg.slice(i, endPos);
            out += `<span class="tut-math-inline">${renderLatexToMathML(rawCmd, false)}</span>`;
            i = endPos;
            plainStart = endPos;
            continue;
          }
        }
        i++;
      }
      if (plainStart < seg.length) {
        out += formatSafeProseFragment(seg.slice(plainStart));
      }
      return out;
    })
    .join("");
}

function formatSafeProseFragment(text: string): string {
  // Split around inline code spans first so asterisks/operators inside code stay literal
  const segments = text.replace(/\\\$/g, "$").split(/(`[^`\n]+`)/g);
  return segments
    .map((seg, idx) => {
      if (idx % 2 === 1 && seg.startsWith("`") && seg.endsWith("`")) {
        return `<code class="tut-code">${escapeXml(seg.slice(1, -1))}</code>`;
      }
      let escaped = escapeXml(seg);
      // Bold **...**
      escaped = escaped.replace(/\*\*([^*\n]+)\*\*/g, "<strong>$1</strong>");
      // Italic *...* (only word/phrase emphasis, never bare multiplication like 6 * x)
      escaped = escaped.replace(/(^|[\s([{"'—–-])\*([^\s*](?:[^*\n]*?[^\s*])?)\*(?=$|[\s.,;:!?)\]}"'—–-])/g, "$1<em>$2</em>");
      // Clean ASCII math punctuation in non-code prose/tables
      escaped = escaped
        .replace(/(-)?\boo\b/g, (_m, neg) => (neg ? "−∞" : "∞"))
        .replace(/&gt;=/g, "≥")
        .replace(/&lt;=/g, "≤")
        .replace(/\b(\d)x(\d)\b/g, "$1 × $2")
        .replace(/\blog_\{([^}]+)\}/g, (_m, base: string) => {
          const sub = toUnicodeSub(base.trim());
          return sub ? `log${sub}` : `log_(${base.trim()})`;
        })
        .replace(/\blog_([0-9a-zA-Z]+)/g, (_m, base: string) => {
          const sub = toUnicodeSub(base);
          return sub ? `log${sub}` : `log_${base}`;
        })
        .replace(/([a-zA-Z0-9)])\^\{([^}]+)\}/g, (m, lhs: string, exp: string) => {
          const sup = toUnicodeSuper(exp.trim());
          return sup ? `${lhs}${sup}` : m;
        })
        .replace(/([a-zA-Z0-9)])\^(-?[0-9]+|[xntk])\b/g, (m, lhs: string, exp: string) => {
          const sup = toUnicodeSuper(exp);
          return sup ? `${lhs}${sup}` : m;
        });
      // Line breaks
      escaped = escaped.replace(/\n/g, "<br/>");
      return escaped;
    })
    .join("");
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
  const prose = renderMathProseToHtml("Since $x \\ge 0$ and *decays* with `a*b` and $$f(x) = \\frac{1}{x-2}$$ <script>alert(1)</script>");
  assert.ok(prose.includes("<math") && !prose.includes("<script>"), "XSS tags must be escaped");
  assert.ok(prose.includes("<em>decays</em>") && prose.includes('<code class="tut-code">a*b</code>'), "Italic markdown must render without touching code spans");

  // Regression tests from real 17-problem Math 22 exam QA:
  const impliesMl = renderLatexToMathML("x - 5 = 10 \\implies x = 15 \\iff x - 15 = 0", true);
  assert.ok(impliesMl.includes("⇒") && impliesMl.includes("⇔") && !impliesMl.includes(">implies<"), "\\implies and \\iff must render as arrows, never literal words");

  const bigDelimsMl = renderLatexToMathML("\\frac{1}{2}\\Big(\\log_7(x+49) - \\log_7(y)\\Big) + x\\big(\\ln(2)\\big)", true);
  assert.ok(!bigDelimsMl.includes(">Big<") && !bigDelimsMl.includes(">big<"), "\\Big and \\big must render as sized delimiters, never literal text");

  const piecewiseMl = renderLatexToMathML("f(x) = \\begin{cases} 2x+9 & \\text{if } x \\le -2 \\\\ -x+3 & \\text{if } x > -2 \\end{cases}", true);
  assert.ok(piecewiseMl.includes('<mo stretchy="false">(</mo>') && piecewiseMl.includes("if\u00A0</mtext>"), "Bare parens next to cases must not stretch and \\text trailing spaces must be preserved");

  const absCasesMl = renderLatexToMathML("\\sqrt{u^2} = |u| = \\begin{cases} u & \\text{if } u \\ge 0 \\\\ -u & \\text{if } u < 0 \\end{cases}", true);
  assert.ok(absCasesMl.includes('<mo stretchy="false">|</mo>'), "Bare abs bars next to cases must not stretch to cases height");

  const multiPartAnswer = renderLatexToMathML("\\text{(a) } 5; \\quad \\text{(b) } [-4,-1)\\cup(-1,3); \\quad \\text{(c) } (-3,-1)\\cup[1,5]; \\quad \\text{(d) } (0,-\\frac{5}{2}); \\quad \\text{(e) } (-4,-2),(-1,3); \\quad \\text{(f) } (-2,5)", true);
  assert.ok(multiPartAnswer.includes("<mtable>") && multiPartAnswer.includes("(f)"), "Wide multi-part answers must auto-wrap into multi-row mtable");

  const piecewiseSvg = renderPlotToSvg({
    kind: "coordinate",
    title: "Problem 2: Graph of Piecewise Function y = f(x)",
    xMin: -5,
    xMax: 5,
    yMin: -4,
    yMax: 6,
    curves: [
      { expr: "2*x + 9", label: "f(x) = 2x + 9 on [-4, -2]", domainMin: -4, domainMax: -2 },
      { expr: "-x + 3", label: "f(x) = -x + 3 on (-2, -1)", domainMin: -2, domainMax: -1 },
      { expr: "0.5*x - 2.5", label: "f(x) = 0.5x - 2.5 on (-1, 3)", domainMin: -1, domainMax: 3 },
    ],
    points: [
      { x: -1, y: 0.25, label: "(-1, 1/4)" },
      { x: 0, y: 1, label: "(0, 1)" },
    ],
  });
  assert.ok(piecewiseSvg.includes('y="24"') && piecewiseSvg.includes('y="44.0"'), "SVG title row and legend rows must occupy distinct y coordinates");

  // Regression tests from 33-page XeLaTeX PDF QA:
  const escapedPlotTex = renderPlotToPgfplotsTex({
    kind: "coordinate",
    title: "Part (b): $y = \\left(\\dfrac{1}{4}\\right)^x$",
    caption: "Hyperbola shifted from y = \\dfrac{1}{x} on [-3, 3] \\times [-1, 6].",
    outOfWindowNote: "Point (16, 2) lies outside $[-1, 6] \\times [-3, 3]$.",
    xMin: -3,
    xMax: 3,
    yMin: -1,
    yMax: 6,
    curves: [{ expr: "(1/4)^x", label: "y = (1/4)^x" }, { expr: "-x + 3", label: "y = -x + 3" }],
    verticalLines: [{ value: 1, label: "VA x = 1", style: "dashed" }],
    points: [
      { x: 1.3333, y: 0, label: "(4/3, 0)", anchor: "above" },
      { x: -1, y: -0.9, label: "(-1, -0.9)", anchor: "below" },
    ],
  });
  assert.ok(!escapedPlotTex.includes("\\textbackslash\\{"), "Plot TeX must never double-escape backslashes into \\textbackslash\\{");
  assert.ok(!escapedPlotTex.includes("\\{}times") && !escapedPlotTex.includes("\\{}dfrac"), "Bare LaTeX commands in plot titles/captions must render as math, never \\{} literals");
  assert.ok(escapedPlotTex.includes("\\begin{minipage}{\\linewidth}\\centering") && escapedPlotTex.includes("\\end{minipage}"), "PGFPlots figure and caption must stay atomic inside a minipage");
  assert.ok(escapedPlotTex.includes("\\addlegendentry{$y = -x + 3$}"), "Curve equation legends must render in math mode for proper minus signs");
  assert.ok(escapedPlotTex.includes("xshift=4pt"), "Vertical asymptote label must offset away from the dashed line");

  const bareLogPlotTex = escapeTexPlotText("Part (c): y = \\log_{1/4}(x) on [-1, 6] \\times [-3, 3]");
  assert.ok(bareLogPlotTex.includes("$y = \\log_{1/4}(x)$") && bareLogPlotTex.includes("$\\times$") && !bareLogPlotTex.includes("\\textbackslash"), "Bare \\log and \\times in plot text must convert cleanly to math mode");

  // Regression tests for unbraced exponent escaping in pgfplots text (compact equations vs ionic charges):
  assert.equal(escapeTexPlotText("y = x^2-4", { preferFullMath: true }), "$y = x^{2}-4$");
  assert.equal(escapeTexPlotText("y = 2^x+1", { preferFullMath: true }), "$y = 2^{x}+1$");
  assert.equal(escapeTexPlotText("y = e^-x+2", { preferFullMath: true }), "$y = e^{-x}+2$");
  assert.equal(escapeTexPlotText("f(x) = -x^3+3x", { preferFullMath: true }), "$f(x) = -x^{3}+3x$");
  assert.equal(escapeTexPlotText("y = 3x^2-6x+1", { preferFullMath: true }), "$y = 3x^{2}-6x+1$");
  assert.equal(escapeTexPlotText("y = \\dfrac{1}{2}x^2-4"), "$y = \\tfrac{1}{2}x^{2}-4$");
  assert.equal(escapeTexPlotText("Graph of y = 2^x+1"), "Graph of y = $2^{x}$+1");
  assert.equal(escapeTexPlotText("\\left(\\dfrac{1}{4}\\right)^x+1"), "$\\left(\\tfrac{1}{4}\\right)^{x}$+1");
  const compactLegendTex = renderPlotToPgfplotsTex({
    kind: "coordinate",
    title: "Graph of y = 2^x+1",
    xMin: -4,
    xMax: 4,
    yMin: -6,
    yMax: 10,
    curves: [{ expr: "x^2 - 4", label: "y = x^2-4" }],
  });
  assert.ok(compactLegendTex.includes("\\addlegendentry{$y = x^{2}-4$}"), "Compact equation legend must keep binary minus outside superscript braces");
  assert.ok(!compactLegendTex.includes("x^{2-4}") && !compactLegendTex.includes("2^{x+1}"), "Compact plot title/legend must never absorb binary +/- terms into superscripts");

  // Preserve braced exponents, signed exponents, spaced operators, parenthesized terms, and unbraced ionic charges:
  assert.equal(escapeTexPlotText("y = 2^{x+1}", { preferFullMath: true }), "$y = 2^{x+1}$");
  assert.equal(escapeTexPlotText("y = x^{2}-4", { preferFullMath: true }), "$y = x^{2}-4$");
  assert.equal(escapeTexPlotText("y = 10^-14", { preferFullMath: true }), "$y = 10^{-14}$");
  assert.equal(escapeTexPlotText("y = 2^x - 3", { preferFullMath: true }), "$y = 2^{x} - 3$");
  assert.equal(escapeTexPlotText("y = x^2+(x-1)", { preferFullMath: true }), "$y = x^{2}+(x-1)$");
  assert.equal(escapeTexPlotText("SO4^2-"), "$SO4^{2-}$");
  assert.equal(escapeTexPlotText("SO4^2-(aq)"), "$SO4^{2-}$(aq)");
  assert.equal(escapeTexPlotText("SO4^2-(s), H^+(g), Na^+(l)"), "$SO4^{2-}$(s), $H^{+}$(g), $Na^{+}$(l)");
  assert.equal(escapeTexPlotText("Ca^2+ + CO3^2-"), "$Ca^{2+}$ + $CO3^{2-}$");
  assert.equal(escapeTexPlotText("NH4^+"), "$NH4^{+}$");
  assert.equal(escapeTexPlotText("OH^-"), "$OH^{-}$");
  assert.equal(escapeTexPlotText("Fe^3+ + e^-"), "$Fe^{3+}$ + $e^{-}$");
  assert.equal(escapeTexPlotText("[Fe^3+] and (SO4^2-)"), "[$Fe^{3+}$] and ($SO4^{2-}$)");

  // Multi-subject MathML & Trig/Calculus/Physics/CS stress assertions:
  const calcMl = renderLatexToMathML("\\int_{0}^{\\pi} \\sin(x)\\,dx = 2, \\quad \\lim_{x \\to 0} \\frac{\\sin x}{x} = 1, \\quad \\oint_C \\vec{F} \\cdot d\\vec{r}", true);
  assert.ok(calcMl.includes("∫") && calcMl.includes("∮") && calcMl.includes("→"), "Calculus & Physics integrals/vectors must render cleanly in MathML");
  const physCsMl = renderLatexToMathML("\\vec{a} = \\ddot{x}\\hat{i}, \\quad \\lfloor n/2 \\rfloor + \\lceil \\log_2 n \\rceil + \\binom{n}{k} + \\lvert -5 - 5\\rvert", true);
  assert.ok(physCsMl.includes("¨") && physCsMl.includes("^") && physCsMl.includes("⌊") && physCsMl.includes("⌈") && physCsMl.includes('linethickness="0"') && !physCsMl.includes(">lvert<"), "Physics hats/ddots and CS floor/ceil/binom/lvert must render natively in MathML");
  const trigAsymptoteTex = escapeTexPlotText("VA x = \\pi/2");
  assert.ok(trigAsymptoteTex.includes("$x = \\pi/2$"), "Trig asymptote label with \\pi must render as clean math");

  // Expanded STEM visual assertions: parametric conic, area between two curves, unit circle, geometry/vectors, blank worksheet grid
  const conicAndAreaPlot: TutorialPlotSpec = {
    kind: "coordinate",
    title: "Ellipse & Area Between Curves",
    xMin: -4,
    xMax: 4,
    yMin: -3,
    yMax: 3,
    parametricCurves: [{ xExpr: "3*cos(t)", yExpr: "2*sin(t)", tMin: 0, tMax: 2 * Math.PI, label: "x^2/9 + y^2/4 = 1" }],
    shadedRegions: [{ topExpr: "2 - 0.5*x^2", bottomExpr: "0.5*x - 1", xMin: -2, xMax: 1.5, label: "Area R" }],
  };
  const conicSvg = renderPlotToSvg(conicAndAreaPlot);
  const conicPgf = renderPlotToPgfplotsTex(conicAndAreaPlot);
  assert.ok(conicSvg.includes("<path") && conicSvg.includes("<polygon") && conicSvg.includes("Area R"), "Parametric conic and shaded region must render in SVG");
  assert.ok(conicPgf.includes("\\closedcycle") && conicPgf.includes("\\addlegendentry"), "Parametric conic and between-curves shading must render in PGFPlots");
  const blankGridTex = renderBlankWorksheetPlotToPgfTex(conicAndAreaPlot);
  assert.ok(blankGridTex.includes("\\begin{axis}") && !blankGridTex.includes("Area R") && !blankGridTex.includes("\\addplot"), "Blank worksheet grid must omit solution curves and labels");

  const unitCircleSpec: TutorialPlotSpec = {
    kind: "unit_circle",
    title: "Unit Circle Reference Angle 2π/3",
    xMin: -1.5,
    xMax: 1.5,
    unitAngles: [{ deg: 120, label: "2π/3", coordLabel: "(-1/2, √3/2)", highlight: true, showReferenceTriangle: true }],
  };
  assert.ok(renderPlotToSvg(unitCircleSpec).includes("<circle") && renderPlotToPgfplotsTex(unitCircleSpec).includes("circle (2.25cm)"), "Unit circle must render in SVG and TikZ");
  assert.ok(renderBlankWorksheetPlotToPgfTex(unitCircleSpec).includes("unit circle"), "Blank unit circle worksheet prompt should emit");

  const geoSpec: TutorialPlotSpec = {
    kind: "geometry",
    title: "Right Triangle & Force Vector",
    xMin: -1,
    xMax: 5,
    yMin: -1,
    yMax: 4,
    compassBearings: true,
    polygons: [{ vertices: [{ x: 0, y: 0 }, { x: 4, y: 0 }, { x: 4, y: 3 }] }],
    segments: [
      { x1: 0, y1: 0, x2: 4, y2: 3, label: "c = 5", arrow: "end" },
      { x1: 0, y1: 0, x2: 4, y2: 0, label: "a = 4" },
      { x1: 4, y1: 0, x2: 4, y2: 3, label: "b = 3" },
    ],
    angles: [
      { vx: 4, vy: 0, p1x: 0, p1y: 0, p2x: 4, p2y: 3, rightAngle: true },
      { vx: 0, vy: 0, p1x: 4, p1y: 0, p2x: 4, p2y: 3, label: "θ" },
    ],
    points: [{ x: 0, y: 0, label: "A", anchor: "below_left" }, { x: 4, y: 3, label: "C", anchor: "above_right" }],
  };
  const geoSvg = renderPlotToSvg(geoSpec);
  const geoTex = renderPlotToPgfplotsTex(geoSpec);
  assert.ok(geoSvg.includes("marker-end") && geoSvg.includes(">N<") && geoTex.includes("arc[start angle=") && geoTex.includes("{N}"), "Geometry triangles, right-angle markers, compass bearings, and vectors must render in SVG and TikZ");

  // 4. Chemistry MathML (\ce, \qty, \SI, \si, \rightleftharpoons, \xrightarrow, bare prose detection)
  const chemCombustion = renderLatexToMathML("\\ce{2H2(g) + O2(g) -> 2H2O(l)}", true);
  assert.ok(
    chemCombustion.includes('<mi mathvariant="normal">H</mi>')
      && chemCombustion.includes("<msub>")
      && chemCombustion.includes('<mi mathvariant="normal">g</mi>')
      && chemCombustion.includes("→")
      && !chemCombustion.includes(">ce<"),
    "Combustion reaction \\ce{...} must render upright elements, subscripts, phases, and reaction arrow",
  );

  const chemEquil = renderLatexToMathML("\\ce{CH3COOH(aq) <=> CH3COO^-(aq) + H^+(aq)}", true);
  assert.ok(
    chemEquil.includes("⇌")
      && chemEquil.includes('<mi mathvariant="normal">aq</mi>')
      && chemEquil.includes("<msup>")
      && chemEquil.includes("<mo>−</mo>")
      && chemEquil.includes("<mo>+</mo>"),
    "Equilibrium acid dissociation \\ce{...} must render ⇌, upright (aq), and ionic charges",
  );

  const chemIsotope = renderLatexToMathML("\\ce{^{14}_{6}C}", false);
  assert.ok(
    chemIsotope.includes("<mmultiscripts>")
      && chemIsotope.includes("<mprescripts/>")
      && chemIsotope.includes("<mn>14</mn>")
      && chemIsotope.includes("<mn>6</mn>")
      && chemIsotope.includes('<mi mathvariant="normal">C</mi>'),
    "Isotope \\ce{^{14}_{6}C} must render pre-scripted mmultiscripts",
  );

  const chemHydrateAndIons = renderLatexToMathML("\\ce{CuSO4.5H2O} \\quad \\ce{Ca(NO3)2} \\quad \\ce{Fe^3+} \\quad \\ce{SO4^2-} \\quad \\ce{CaCO3(s) ->[\\Delta] CaO(s) + CO2(g)}", true);
  assert.ok(
    chemHydrateAndIons.includes("·")
      && chemHydrateAndIons.includes("<msubsup>")
      && chemHydrateAndIons.includes("<mover>")
      && chemHydrateAndIons.includes("Δ"),
    "Hydrate dot, multi-charge ions, and annotated reaction arrows must render cleanly",
  );

  const qtyMl = renderLatexToMathML("\\qty{2.45e-3}{\\mol\\per\\liter}", false);
  assert.ok(
    qtyMl.includes("<mn>2.45</mn>")
      && qtyMl.includes("×")
      && qtyMl.includes("<mn>10</mn>")
      && qtyMl.includes('<mi mathvariant="normal">mol</mi>')
      && qtyMl.includes('<mi mathvariant="normal">L</mi>'),
    "\\qty{2.45e-3}{\\mol\\per\\liter} must render scientific notation + upright SI units",
  );

  const qtyDfracMl = renderLatexToMathML("\\qty{7.865517}{\\dfrac{g}{cm^3}} \\times \\dfrac{\\qty{10^6}{cm^3}}{\\qty{1}{m^3}}", true);
  assert.ok(
    qtyDfracMl.includes("<mfrac>")
      && !qtyDfracMl.includes(">dfrac<")
      && qtyDfracMl.includes("7.865517")
      && qtyDfracMl.includes("<msup>"),
    "\\qty with nested \\dfrac unit and 10^6 value must render cleanly in MathML without raw macro tokens",
  );

  const arrowCmdsMl = renderLatexToMathML("A \\rightleftharpoons B \\xrightarrow{\\text{heat}} C \\xleftarrow[\\text{cool}]{\\text{rev}} D", true);
  assert.ok(arrowCmdsMl.includes("⇌") && arrowCmdsMl.includes("<mover>") && arrowCmdsMl.includes("<munderover>"), "\\rightleftharpoons, \\xrightarrow, and \\xleftarrow must render natively");

  const bareChemProse = renderMathProseToHtml("Dissolve \\ce{Ca(NO3)2(s)} to make \\qty{2.45e-3}{\\mol\\per\\liter} solution of \\ce{^{14}_{6}C} (keep `\\ce{raw}` literal).");
  assert.ok(
    bareChemProse.includes('<span class="tut-math-inline"><math')
      && bareChemProse.includes("<mmultiscripts>")
      && bareChemProse.includes("2.45")
      && bareChemProse.includes('<code class="tut-code">\\ce{raw}</code>'),
    "Bare \\ce{...} and \\qty{...}{...} outside $...$ must render as inline MathML while preserving code spans",
  );

  // 5. All 6 New Deterministic Vector Visuals (SVG + pure-TikZ + blank polar worksheet)
  const polarSpec: TutorialPlotSpec = {
    kind: "polar",
    title: "Cardioid r = 2 + 2 cos(θ)",
    polarMaxR: 4,
    polarCurves: [{ rExpr: "2 + 2*cos(theta)", thetaMin: 0, thetaMax: 2 * Math.PI, label: "r = 2 + 2cos(theta)" }],
    points: [{ x: 4, y: 0, label: "(4, 0)" }, { x: 2, y: Math.PI / 2, label: "(2, π/2)" }],
  };
  const polarSvg = renderPlotToSvg(polarSpec);
  const polarTex = renderPlotToPgfplotsTex(polarSpec);
  const polarBlankTex = renderBlankWorksheetPlotToPgfTex(polarSpec);
  assert.ok(polarSvg.startsWith("<svg") && polarSvg.includes("π/6") && polarSvg.includes("<path"), "Polar SVG must render concentric grid, spokes, and curve");
  assert.ok(polarTex.includes("\\begin{minipage}{\\linewidth}\\centering") && polarTex.includes("plot coordinates") && !polarTex.includes("\\usetikzlibrary"), "Polar TikZ must render cleanly without external libraries");
  assert.ok(polarBlankTex.includes("polar grid") && !polarBlankTex.includes("plot coordinates"), "Blank polar worksheet must emit spoiler-free polar grid");

  const trainSpec: TutorialPlotSpec = {
    kind: "train_track",
    title: "Stoichiometry Mass-to-Moles Conversion",
    trainTrack: {
      startValue: "25.0",
      startUnit: "g H2O",
      factors: [
        { topValue: "1", topUnit: "mol H2O", bottomValue: "18.015", bottomUnit: "g H2O" },
        { topValue: "6.022e23", topUnit: "molecules", bottomValue: "1", bottomUnit: "mol H2O" },
      ],
      resultValue: "8.36e23",
      resultUnit: "molecules",
      sigFigs: 3,
    },
  };
  const trainSvg = renderPlotToSvg(trainSpec);
  const trainTex = renderPlotToPgfplotsTex(trainSpec);
  assert.ok(trainSvg.startsWith("<svg") && trainSvg.includes("3 sig figs") && trainSvg.includes("8.36e23"), "Train track SVG must render conversion rail, cancellations, and sig figs badge");
  assert.ok(trainTex.includes("\\begin{minipage}{\\linewidth}\\centering") && trainTex.includes("\\TutCancel{") && !trainTex.includes("tt_start.south west") && !trainTex.includes("\\usetikzlibrary"), "Train track TikZ must render pure-TikZ rail and unit-only \\TutCancel slashes (never crossing out numbers)");

  const densityTrainSpec: TutorialPlotSpec = {
    kind: "train_track",
    title: "Dimensional Analysis Train-Track: g/cm^3 to kg/m^3",
    trainTrack: {
      startValue: "7.8655",
      startUnit: "g/cm^3",
      factors: [
        { topValue: "1", topUnit: "kg", bottomValue: "1000", bottomUnit: "g", cancelBottom: true },
        { topValue: "10^6", topUnit: "cm^3", bottomValue: "1", bottomUnit: "m^3", cancelTop: true },
      ],
      resultValue: "7.9 \\times 10^3",
      resultUnit: "kg/m^3",
      sigFigs: 2,
    },
  };
  const densityTrainTex = renderPlotToPgfplotsTex(densityTrainSpec);
  const densityTrainSvg = renderPlotToSvg(densityTrainSpec);
  assert.ok(densityTrainTex.includes("\\textbf{7.8655}\\,\\TutCancel{") && densityTrainTex.includes("\\textbf{1}\\,\\TutCancel{"), "Compound startUnit g/cm^3 must split into top g and bottom 1 cm^3 with unit-only cancellations");
  assert.ok(densityTrainTex.includes("\\textbf{1000}\\,\\TutCancel{") && densityTrainTex.includes("\\textbf{$10^{6}$}\\,\\TutCancel{"), "Train track must keep numeric values 1000 and 10^6 outside \\TutCancel");
  assert.ok(densityTrainSvg.includes("7.8655") && densityTrainSvg.includes("cm³"), "Compound train track SVG must render split start rate cleanly");

  const orbitalSpec: TutorialPlotSpec = {
    kind: "orbital_diagram",
    title: "Ground-State Orbital Box Diagram for Oxygen",
    orbitalDiagram: {
      species: "O (Z = 8)",
      coreNotation: "[He]",
      configSummary: "1s^2 2s^2 2p^4",
      subshells: [
        { label: "2s", boxes: ["pair"] },
        { label: "2p", boxes: ["pair", "up", "up"] },
      ],
    },
  };
  const orbitalSvg = renderPlotToSvg(orbitalSpec);
  const orbitalTex = renderPlotToPgfplotsTex(orbitalSpec);
  assert.ok(orbitalSvg.startsWith("<svg") && orbitalSvg.includes("[He]") && orbitalSvg.includes("2p") && orbitalSvg.includes("<path"), "Orbital diagram SVG must render core badge, boxes, and vector spin arrows");
  assert.ok(orbitalTex.includes("\\begin{minipage}{\\linewidth}\\centering") && orbitalTex.includes("[He]") && !orbitalTex.includes("\\usetikzlibrary"), "Orbital diagram TikZ must compile with pure TikZ");

  const lewisSpec: TutorialPlotSpec = {
    kind: "lewis_vsepr",
    title: "Ammonia (NH3) 3D VSEPR Geometry",
    lewisVsepr: {
      formula: "NH3",
      name: "Ammonia",
      centralAtom: "N",
      centralLonePairs: 1,
      centralFormalCharge: 0,
      ligands: [
        { symbol: "H", bondOrder: 1, angleDeg: 215, wedge: "plain" },
        { symbol: "H", bondOrder: 1, angleDeg: 270, wedge: "wedge" },
        { symbol: "H", bondOrder: 1, angleDeg: 325, wedge: "dash" },
      ],
      totalValenceElectrons: 8,
      stericNumber: 4,
      electronGeometry: "Tetrahedral",
      molecularGeometry: "Trigonal Pyramidal",
      bondAngle: "~107°",
      hybridization: "sp^3",
      polarity: "polar",
    },
  };
  const lewisSvg = renderPlotToSvg(lewisSpec);
  const lewisTex = renderPlotToPgfplotsTex(lewisSpec);
  assert.ok(lewisSvg.startsWith("<svg") && lewisSvg.includes("Trigonal Pyramidal") && lewisSvg.includes("<polygon"), "Lewis/VSEPR SVG must render wedges, dashes, lone pairs, and metadata footer");
  assert.ok(lewisTex.includes("\\begin{minipage}{\\linewidth}\\centering") && lewisTex.includes("Trigonal Pyramidal") && !lewisTex.includes("\\usetikzlibrary"), "Lewis/VSEPR TikZ must render cleanly with pure TikZ");

  const rxnSpec: TutorialPlotSpec = {
    kind: "reaction_energy",
    title: "Exothermic Reaction Coordinate Diagram",
    reactionEnergy: {
      mode: "reaction_coordinate",
      states: [
        { label: "Reactants", energy: 45 },
        { label: "Transition State", energy: 105 },
        { label: "Products", energy: 15 },
      ],
      eaLabel: "Ea = 60 kJ/mol",
      deltaHLabel: "ΔH = -30 kJ/mol",
      catalyzedPeakEnergy: 78,
      endothermic: false,
    },
  };
  const rxnSvg = renderPlotToSvg(rxnSpec);
  const rxnTex = renderPlotToPgfplotsTex(rxnSpec);
  assert.ok(rxnSvg.startsWith("<svg") && rxnSvg.includes("Exothermic") && rxnSvg.includes("Catalyzed"), "Reaction coordinate SVG must render curve, Ea, Delta H, and catalyzed path");
  assert.ok(rxnTex.includes("\\begin{minipage}{\\linewidth}\\centering") && rxnTex.includes("controls") && rxnTex.includes("Catalyzed"), "Reaction coordinate TikZ must render smooth Bezier curves");

  const heatSpec: TutorialPlotSpec = {
    kind: "reaction_energy",
    title: "Heating Curve of Water",
    reactionEnergy: {
      mode: "heating_curve",
      states: [
        { label: "Ice (-20°C)", energy: -20, note: "q = mcΔT" },
        { label: "0°C solid", energy: 0, note: "Melt: q = nΔH_fus" },
        { label: "0°C liquid", energy: 0, note: "q = mcΔT" },
        { label: "100°C liquid", energy: 100, note: "Boil: q = nΔH_vap" },
        { label: "100°C steam", energy: 100, note: "q = mcΔT" },
        { label: "Steam (120°C)", energy: 120 },
      ],
    },
  };
  assert.ok(renderPlotToSvg(heatSpec).includes("Temperature") && renderPlotToPgfplotsTex(heatSpec).includes("Melt"), "Heating curve mode must render in SVG and TikZ");

  const flowSpec: TutorialPlotSpec = {
    kind: "protocol_flow",
    title: "Adult Basic Life Support Initial Assessment",
    protocolFlow: {
      standard: "AHA BLS",
      nodes: [
        { id: "start", label: "Scene Safe & Check Responsiveness", kind: "start", next: "assess" },
        { id: "assess", label: "Normal Breathing & Pulse?", kind: "decision", threshold: "≤ 10 sec", yesNext: "monitor", noNext: "cpr" },
        { id: "monitor", label: "Monitor & Activate EMS if Needed", kind: "action" },
        { id: "cpr", label: "Start High-Quality CPR Immediately", kind: "alert", threshold: "30:2 · 100–120/min" },
      ],
    },
  };
  const flowSvg = renderPlotToSvg(flowSpec);
  const flowTex = renderPlotToPgfplotsTex(flowSpec);
  assert.ok(flowSvg.startsWith("<svg") && flowSvg.includes("AHA BLS") && flowSvg.includes("YES") && flowSvg.includes("NO") && flowSvg.includes("≤ 10 sec") && flowSvg.includes("<polygon"), "Protocol flow SVG must render standard badge, diamond decision, YES/NO branches, alert card, and threshold pills");
  assert.ok(flowTex.includes("\\begin{minipage}{\\linewidth}\\centering") && flowTex.includes("AHA BLS") && flowTex.includes("YES") && flowTex.includes("NO") && !flowTex.includes("\\usetikzlibrary"), "Protocol flow TikZ must render cleanly with pure core TikZ");

  // 6. Organic Chemistry Vector Structure (SMILES stereochemistry, SVG + TikZ + blank worksheet)
  const organicSpec: TutorialPlotSpec = {
    kind: "organic_structure",
    title: "(R)-1-Chloroethanol Skeletal Structure",
    caption: "Chiral center with wedge OH substituent",
    organicStructure: {
      smiles: "C[C@H](O)Cl",
    },
  };
  const organicSvg = renderPlotToSvg(organicSpec);
  const organicTex = renderPlotToPgfplotsTex(organicSpec);
  const organicBlankTex = renderBlankWorksheetPlotToPgfTex(organicSpec);
  assert.ok(organicSvg.startsWith("<svg") && organicSvg.includes("<polygon") && organicSvg.includes("Cl"), "Organic structure SVG must render wedges and heteroatoms cleanly");
  assert.ok(organicTex.includes("\\begin{tikzpicture}") && organicTex.includes("\\fill[") && !organicTex.includes("\\usetikzlibrary"), "Organic structure TikZ must render pure core-TikZ markup");
  assert.ok(organicBlankTex.includes("skeletal bond-line structure"), "Blank organic worksheet prompt must emit cleanly");

  console.log("tutorial-math self-check ✓");
}
