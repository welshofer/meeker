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
    .replace(/∞/g, "$\\infty$")
    .replace(/×/g, "$\\times$")
    .replace(/·/g, "$\\cdot$")
    .replace(/±/g, "$\\pm$")
    .replace(/≥/g, "$\\ge$")
    .replace(/≤/g, "$\\le$")
    .replace(/≠/g, "$\\ne$")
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
      .replace(/\^([a-zA-Z0-9+-]+)(?![{])/g, "^{$1}");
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
      "(?:\\\\left\\([^\\n]*?\\\\right\\)(?:\\^\\{[^}]+\\}|\\^[a-zA-Z0-9+-]+)?)",
      "(?:\\\\(?:d?frac|t?frac)\\{[^{}]+\\}\\{[^{}]+\\})",
      "(?:\\\\(?:log|ln)(?:_\\{[^}]+\\}|_[a-zA-Z0-9]+)?\\([^)]*\\))",
      "(?:\\\\sqrt\\{[^{}]+\\})",
      // Standalone LaTeX math operator / symbol (e.g. \times, \infty, \pi, \ge, \le)
      "(?:\\\\(?:times|cdot|div|pm|mp|le|leq|ge|geq|ne|neq|approx|infty|pi|theta|to|rightarrow|Rightarrow|cup|cap|in)\\b)",
      // Clean ASCII algebraic tokens (log_{1/4}(x), log_4(x), y = -(x + 3)^3, 4^x, (1/4)^x, x^3)
      "(?:\\blog_\\{[^}]+\\}\\([^)]*\\))",
      "(?:\\blog_[a-zA-Z0-9]+\\([^)]*\\))",
      "(?:(?:\\([^()\\s]+\\)|[a-zA-Z0-9]+)\\^\\{[^}]+\\})",
      "(?:(?:\\([^()\\s]+\\)|[a-zA-Z0-9]+)\\^[a-zA-Z0-9+-]+)",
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
    const mathFrag = tok
      .replace(/(?<!\\)\blog_\{([^}]+)\}/g, "\\log_{$1}")
      .replace(/(?<!\\)\blog_([a-zA-Z0-9]+)/g, "\\log_{$1}")
      .replace(/\^([a-zA-Z0-9+-]+)(?![{])/g, "^{$1}");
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

/** Formats plain ASCII or inline LaTeX math strings cleanly for SVG plot titles, legends, and point callouts. */
export function formatPrettyPlotText(raw: string): string {
  return String(raw || "")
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
  const bounds = resolvePlotBounds(spec);
  if (spec.kind === "number_line") {
    return renderNumberLinePgfTex(spec, bounds.xMin, bounds.xMax);
  }

  const xTicks = buildTicks(bounds.xMin, bounds.xMax, Boolean(spec.piTicksX));
  const yTicks = buildTicks(bounds.yMin, bounds.yMax, false);
  const labeledCurves = (spec.curves || []).filter(c => Boolean(c.label && compileSafeMathFunction(c.expr)));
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
  "Longrightarrow", "Longleftarrow", "Longleftrightarrow",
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

  // Multi-subject MathML & Trig/Calculus/Physics/CS stress assertions:
  const calcMl = renderLatexToMathML("\\int_{0}^{\\pi} \\sin(x)\\,dx = 2, \\quad \\lim_{x \\to 0} \\frac{\\sin x}{x} = 1, \\quad \\oint_C \\vec{F} \\cdot d\\vec{r}", true);
  assert.ok(calcMl.includes("∫") && calcMl.includes("∮") && calcMl.includes("→"), "Calculus & Physics integrals/vectors must render cleanly in MathML");
  const physCsMl = renderLatexToMathML("\\vec{a} = \\ddot{x}\\hat{i}, \\quad \\lfloor n/2 \\rfloor + \\lceil \\log_2 n \\rceil + \\binom{n}{k} + \\lvert -5 - 5\\rvert", true);
  assert.ok(physCsMl.includes("¨") && physCsMl.includes("^") && physCsMl.includes("⌊") && physCsMl.includes("⌈") && physCsMl.includes('linethickness="0"') && !physCsMl.includes(">lvert<"), "Physics hats/ddots and CS floor/ceil/binom/lvert must render natively in MathML");
  const trigAsymptoteTex = escapeTexPlotText("VA x = \\pi/2");
  assert.ok(trigAsymptoteTex.includes("$x = \\pi/2$"), "Trig asymptote label with \\pi must render as clean math");

  console.log("tutorial-math self-check ✓");
}
