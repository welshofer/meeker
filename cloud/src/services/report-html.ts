// Standalone publication HTML generator for all 5 Meeker White Paper styles.
// Used for /api/research/reports/:id/html and embedded inside portable .zip bundles.
import assert from "node:assert/strict";
import { fileURLToPath } from "node:url";
import type { BrandKit, ReportStyle, WhitePaperAssetBlob, WhitePaperReport } from "../types";
import {
  BRAND_FONT_PRESETS,
  contrastRatio,
  darkenHex,
  ensureAccessibleColorOnBg,
  isValidHexColor,
  mixWithWhiteHex,
  pickContrastingInkHex,
  sanitizeBrandKit,
} from "./brand-kit";
import { renderInlineSparklineSVG } from "./chart-svg";
import {
  getVisualThemeById,
  resolveVisualTheme,
  type VisualThemeDefinition,
} from "./visual-themes";

export const VALID_REPORT_STYLES: readonly ReportStyle[] = [
  "editorial",
  "consulting",
  "academic",
  "technical",
  "minimalist",
  "tufte",
] as const;

export function normalizeReportStyle(raw?: string): ReportStyle {
  const clean = String(raw || "").trim().toLowerCase();
  if (clean === "crispy") return "tufte";
  return VALID_REPORT_STYLES.includes(clean as ReportStyle) ? (clean as ReportStyle) : "editorial";
}

function escapeHtml(s: string): string {
  return String(s ?? "")
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&#39;");
}

// ---- Strict Allowlist SVG Sanitizer (SEC-3) ---------------------------------
// Neutralizes active XSS (<script>, <foreignObject>, on* handlers, javascript:/external hrefs,
// SMIL animation vectors) and CSS/link UI redressing (<style>, <a>) before storing model-returned
// SVGs or embedding them into standalone HTML / downloadable bundle.zip exports.

const SVG_CANONICAL_TAGS = new Map<string, string>(
  [
    "svg", "g", "defs", "title", "desc", "symbol", "use", "clipPath", "mask", "pattern",
    "marker", "linearGradient", "radialGradient", "stop", "filter", "feGaussianBlur",
    "feOffset", "feBlend", "feColorMatrix", "feDropShadow", "feFlood", "feComposite",
    "feMerge", "feMergeNode", "path", "rect", "circle", "ellipse", "line", "polyline",
    "polygon", "text", "tspan", "textPath", "image",
  ].map(tag => [tag.toLowerCase(), tag]),
);

const SVG_DROP_SUBTREE_TAGS = new Set<string>([
  "script", "style", "foreignobject", "iframe", "object", "embed", "applet", "audio",
  "video", "form", "input", "textarea", "button", "select", "option", "meta", "link",
  "base", "noscript", "template", "animate", "animatemotion", "animatetransform",
  "animatecolor", "set", "handler", "listener", "discard", "mpath",
]);

const SVG_CANONICAL_ATTRS = new Map<string, string>(
  [
    "id", "class", "role", "aria-label", "aria-hidden", "xmlns", "xmlns:xlink", "viewBox",
    "preserveAspectRatio", "width", "height", "x", "y", "x1", "y1", "x2", "y2", "cx", "cy",
    "r", "rx", "ry", "dx", "dy", "d", "points", "transform", "fill", "fill-opacity",
    "fill-rule", "stroke", "stroke-width", "stroke-opacity", "stroke-linecap",
    "stroke-linejoin", "stroke-dasharray", "stroke-dashoffset", "stroke-miterlimit",
    "opacity", "font-family", "font-size", "font-weight", "font-style", "letter-spacing",
    "text-anchor", "dominant-baseline", "alignment-baseline", "paint-order",
    "vector-effect", "shape-rendering", "clip-path", "clip-rule", "mask", "filter",
    "marker-start", "marker-mid", "marker-end", "markerWidth", "markerHeight",
    "markerUnits", "refX", "refY", "orient", "offset", "stop-color", "stop-opacity",
    "gradientUnits", "gradientTransform", "spreadMethod", "patternUnits",
    "patternTransform", "clipPathUnits", "fx", "fy", "fr", "stdDeviation", "flood-color",
    "flood-opacity", "in", "in2", "result", "mode", "operator", "type", "values",
    "textLength", "lengthAdjust", "startOffset", "style", "href", "xlink:href",
  ].map(attr => [attr.toLowerCase(), attr]),
);

const SVG_ALLOWED_STYLE_PROPS = new Set<string>([
  "font-family", "font-size", "font-weight", "font-style", "font-variant",
  "font-variant-numeric", "letter-spacing", "fill", "fill-opacity", "stroke",
  "stroke-width", "stroke-opacity", "stroke-dasharray", "stroke-linecap",
  "stroke-linejoin", "opacity", "text-anchor", "dominant-baseline", "paint-order",
  "mix-blend-mode", "display", "visibility", "max-width", "width", "height",
]);

const SVG_URL_REF_ATTRS = new Set<string>(["fill", "stroke", "clip-path", "mask", "filter", "marker-start", "marker-mid", "marker-end"]);
const SVG_LOCAL_HREF_TAGS = new Set<string>(["use", "textpath", "lineargradient", "radialgradient", "pattern", "filter"]);
const SVG_DROP_VOID_TAGS = new Set<string>(["input", "meta", "link", "embed", "base"]);
const SVG_TEXT_ONLY_TAGS = new Set<string>(["title", "desc"]);
const SAFE_RASTER_MIMES = new Set<string>(["image/png", "image/jpeg", "image/jpg", "image/webp", "image/gif"]);
const SAFE_DATA_RASTER_RE = /^data:image\/(?:png|jpeg|jpg|webp|gif);base64,[A-Za-z0-9+/=\s]+$/i;
const SAFE_FRAGMENT_REF_RE = /^#[A-Za-z_][A-Za-z0-9_.:-]*$/;
const SAFE_LOCAL_URL_CALL_RE = /^url\(\s*['"]?(#[A-Za-z_][A-Za-z0-9_.:-]*)['"]?\s*\)$/i;

const XML_PREDEFINED_ENTITIES = new Map<string, string>([
  ["amp", "&"], ["lt", "<"], ["gt", ">"], ["quot", "\""], ["apos", "'"],
]);

const COMMON_HTML_NAMED_ENTITIES = new Map<string, string>([
  ["nbsp", "\u00A0"], ["mdash", "\u2014"], ["ndash", "\u2013"], ["deg", "\u00B0"],
  ["times", "\u00D7"], ["minus", "\u2212"], ["plusmn", "\u00B1"], ["copy", "\u00A9"],
  ["reg", "\u00AE"], ["trade", "\u2122"], ["hellip", "\u2026"], ["middot", "\u00B7"],
  ["bull", "\u2022"], ["lsquo", "\u2018"], ["rsquo", "\u2019"], ["ldquo", "\u201C"],
  ["rdquo", "\u201D"], ["rarr", "\u2192"], ["larr", "\u2190"], ["le", "\u2264"],
  ["ge", "\u2265"], ["ne", "\u2260"], ["approx", "\u2248"], ["micro", "\u00B5"],
  ["alpha", "\u03B1"], ["beta", "\u03B2"], ["gamma", "\u03B3"], ["delta", "\u03B4"],
  ["Delta", "\u0394"], ["pi", "\u03C0"], ["sigma", "\u03C3"], ["Sigma", "\u03A3"],
  ["Omega", "\u03A9"],
]);

export function normalizeSafeRasterMime(mimeType?: string): string | null {
  const base = String(mimeType ?? "").split(";")[0].trim().toLowerCase();
  if (!SAFE_RASTER_MIMES.has(base)) return null;
  return base === "image/jpg" ? "image/jpeg" : base;
}

function skipMarkupDeclaration(src: string, start: number): number {
  const n = src.length;
  let j = start + 2;
  let bracketDepth = 0;
  let quote: string | null = null;
  while (j < n) {
    const c = src[j];
    if (quote) {
      if (c === quote) quote = null;
    } else if (c === "\"" || c === "'") {
      quote = c;
    } else if (c === "[") {
      bracketDepth++;
    } else if (c === "]" && bracketDepth > 0) {
      bracketDepth--;
    } else if (c === ">" && bracketDepth === 0) {
      return j + 1;
    }
    j++;
  }
  return n;
}

function startsWithSvgPreamble(raw: string): boolean {
  const src = raw.startsWith("\uFEFF") ? raw.slice(1) : raw;
  const n = src.length;
  let i = 0;
  while (i < n) {
    while (i < n && /\s/.test(src[i])) i++;
    if (i >= n) return false;
    if (src.startsWith("<?", i)) {
      const end = src.indexOf("?>", i + 2);
      if (end === -1) return false;
      i = end + 2;
      continue;
    }
    if (src.startsWith("<!--", i)) {
      const end = src.indexOf("-->", i + 4);
      if (end === -1) return false;
      i = end + 3;
      continue;
    }
    if (src.slice(i, i + 9).toUpperCase() === "<!DOCTYPE") {
      const next = skipMarkupDeclaration(src, i);
      if (next >= n && src[n - 1] !== ">") return false;
      i = next;
      continue;
    }
    return /^<svg(?=[\s/>])/i.test(src.slice(i, i + 6));
  }
  return false;
}

export function isSvgAssetBlob(mimeType?: string, fileName?: string, data?: Buffer): boolean {
  const baseMime = String(mimeType ?? "").split(";")[0].trim().toLowerCase();
  if (baseMime === "image/svg+xml" || /\.svg$/i.test(String(fileName ?? "").trim())) return true;
  if (data && data.byteLength > 0) {
    const head = data.subarray(0, 2048).toString("utf8");
    if (startsWithSvgPreamble(head)) return true;
  }
  return false;
}

function isValidXml10CodePoint(code: number): boolean {
  return (
    code === 0x09 || code === 0x0a || code === 0x0d ||
    (code >= 0x20 && code <= 0xd7ff) ||
    (code >= 0xe000 && code <= 0xfffd) ||
    (code >= 0x10000 && code <= 0x10ffff)
  );
}

function stripIllegalXml10Chars(input: string): string {
  let out = "";
  for (let i = 0; i < input.length; i++) {
    const code = input.charCodeAt(i);
    if (code >= 0xd800 && code <= 0xdbff) {
      const next = i + 1 < input.length ? input.charCodeAt(i + 1) : 0;
      if (next >= 0xdc00 && next <= 0xdfff) {
        out += input[i] + input[i + 1];
        i++;
      }
      continue;
    }
    if (code >= 0xdc00 && code <= 0xdfff) continue;
    if (isValidXml10CodePoint(code)) {
      out += input[i];
    }
  }
  return out;
}

function decodeHtmlEntitiesBasic(input: string): string {
  const decoded = input
    .replace(/&#x([0-9a-f]+);?/gi, (_, hex: string) => {
      const code = Number.parseInt(hex, 16);
      return Number.isFinite(code) && code <= 0x10ffff && isValidXml10CodePoint(code) ? String.fromCodePoint(code) : "";
    })
    .replace(/&#([0-9]+);?/g, (_, dec: string) => {
      const code = Number.parseInt(dec, 10);
      return Number.isFinite(code) && code <= 0x10ffff && isValidXml10CodePoint(code) ? String.fromCodePoint(code) : "";
    })
    .replace(/&colon;?/gi, ":")
    .replace(/&tab;?/gi, "\t")
    .replace(/&newline;?/gi, "\n")
    .replace(/&quot;/gi, "\"")
    .replace(/&apos;|&#39;/gi, "'")
    .replace(/&lt;/gi, "<")
    .replace(/&gt;/gi, ">")
    .replace(/&amp;/gi, "&");
  return stripIllegalXml10Chars(decoded);
}

function escapeXmlAttr(value: string): string {
  return stripIllegalXml10Chars(value)
    .replace(/&/g, "&amp;")
    .replace(/"/g, "&quot;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;");
}

function escapeXmlText(value: string): string {
  // Single-pass entity decode followed by unconditional XML escaping prevents any
  // deleted invalid numeric reference (e.g. "&#&#0;0;") from reassembling an entity.
  const decoded = stripIllegalXml10Chars(value).replace(
    /&(?:#x([0-9a-fA-F]+)|#([0-9]+)|([A-Za-z][A-Za-z0-9]{1,20}));/g,
    (full, hex?: string, dec?: string, name?: string) => {
      if (hex !== undefined) {
        const code = Number.parseInt(hex, 16);
        return Number.isFinite(code) && code <= 0x10ffff && isValidXml10CodePoint(code) ? String.fromCodePoint(code) : "";
      }
      if (dec !== undefined) {
        const code = Number.parseInt(dec, 10);
        return Number.isFinite(code) && code <= 0x10ffff && isValidXml10CodePoint(code) ? String.fromCodePoint(code) : "";
      }
      if (name !== undefined) {
        const pre = XML_PREDEFINED_ENTITIES.get(name);
        if (pre !== undefined) return pre;
        const htmlNamed = COMMON_HTML_NAMED_ENTITIES.get(name);
        if (htmlNamed !== undefined) return htmlNamed;
      }
      return full;
    },
  );
  return decoded
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;");
}

function hasUnsafeCssFunction(compactLower: string): boolean {
  return (
    compactLower.includes("url(") ||
    compactLower.includes("image-set(") ||
    compactLower.includes("-webkit-image-set(") ||
    compactLower.includes("src(") ||
    compactLower.includes("expression(") ||
    compactLower.includes("javascript:") ||
    compactLower.includes("vbscript:") ||
    compactLower.includes("@import") ||
    compactLower.includes("behavior:") ||
    compactLower.includes("-moz-binding")
  );
}

function sanitizeSvgStyleAttr(rawValue: string): string | null {
  const decoded = decodeHtmlEntitiesBasic(rawValue);
  if (/[\\<>]|\/\*/.test(decoded)) return null;
  const kept: string[] = [];
  for (const decl of decoded.split(";")) {
    const colon = decl.indexOf(":");
    if (colon <= 0) continue;
    const prop = decl.slice(0, colon).trim().toLowerCase();
    const val = decl.slice(colon + 1).trim();
    if (!SVG_ALLOWED_STYLE_PROPS.has(prop) || !val) continue;
    const compact = val.replace(/[\u0000-\u0020]+/g, "").toLowerCase();
    if (hasUnsafeCssFunction(compact)) continue;
    kept.push(`${prop}:${val}`);
  }
  return kept.length > 0 ? kept.join(";") : null;
}

function sanitizeSvgAttribute(tagLower: string, rawName: string, rawValue: string): [string, string] | null {
  const nameLower = rawName.trim().toLowerCase();
  if (!nameLower || nameLower.startsWith("on")) return null;
  const canonical = SVG_CANONICAL_ATTRS.get(nameLower);
  if (!canonical) return null;

  const decoded = decodeHtmlEntitiesBasic(rawValue);
  const compact = decoded.replace(/[\u0000-\u0020]+/g, "").toLowerCase();
  if (
    compact.includes("javascript:") ||
    compact.includes("vbscript:") ||
    compact.includes("data:text/html") ||
    compact.includes("data:image/svg") ||
    compact.includes("expression(") ||
    compact.includes("image-set(") ||
    compact.includes("-webkit-image-set(")
  ) {
    return null;
  }

  if (nameLower === "xmlns") {
    return decoded.trim() === "http://www.w3.org/2000/svg"
      ? [canonical, "http://www.w3.org/2000/svg"]
      : null;
  }
  if (nameLower === "xmlns:xlink") {
    return decoded.trim() === "http://www.w3.org/1999/xlink"
      ? [canonical, "http://www.w3.org/1999/xlink"]
      : null;
  }
  if (nameLower === "href" || nameLower === "xlink:href") {
    const trimmed = decoded.trim();
    if (tagLower === "image") {
      return SAFE_DATA_RASTER_RE.test(trimmed) ? [canonical, trimmed.replace(/\s+/g, "")] : null;
    }
    if (SVG_LOCAL_HREF_TAGS.has(tagLower) && SAFE_FRAGMENT_REF_RE.test(trimmed)) {
      return [canonical, trimmed];
    }
    return null;
  }
  if (nameLower === "style") {
    const cleanStyle = sanitizeSvgStyleAttr(rawValue);
    return cleanStyle ? [canonical, cleanStyle] : null;
  }
  if (SVG_URL_REF_ATTRS.has(nameLower)) {
    if (/[\\]|\/\*/.test(decoded)) return null;
    if (/url\s*\(/i.test(decoded)) {
      const match = decoded.trim().match(SAFE_LOCAL_URL_CALL_RE);
      return match ? [canonical, `url(${match[1]})`] : null;
    }
    if (/(?:image-set|src)\s*\(/i.test(decoded)) return null;
    return [canonical, decoded];
  }
  if (/[\\]|\/\*|(?:url|image-set|src)\s*\(/i.test(decoded)) {
    return null;
  }
  return [canonical, decoded];
}

function parseSvgTagAttributes(
  tagLower: string,
  attrSource: string,
): Array<[string, string]> {
  const out: Array<[string, string]> = [];
  const seen = new Set<string>();
  let i = 0;
  const n = attrSource.length;
  while (i < n) {
    const iterStart = i;
    while (i < n && /[\s/>]/.test(attrSource[i])) i++;
    if (i >= n) break;
    const nameStart = i;
    while (i < n && !/[\s=/>]/.test(attrSource[i])) i++;
    const rawName = attrSource.slice(nameStart, i);
    while (i < n && /\s/.test(attrSource[i])) i++;
    let rawValue = "";
    if (i < n && attrSource[i] === "=") {
      i++;
      while (i < n && /\s/.test(attrSource[i])) i++;
      if (i < n && (attrSource[i] === "\"" || attrSource[i] === "'")) {
        const quote = attrSource[i++];
        const valStart = i;
        while (i < n && attrSource[i] !== quote) i++;
        rawValue = attrSource.slice(valStart, i);
        if (i < n && attrSource[i] === quote) i++;
      } else {
        const valStart = i;
        while (i < n && !/[\s>]/.test(attrSource[i])) i++;
        rawValue = attrSource.slice(valStart, i);
      }
    }
    if (rawName) {
      const sanitized = sanitizeSvgAttribute(tagLower, rawName, rawValue);
      if (sanitized) {
        const dedupeKey = sanitized[0].toLowerCase();
        if (!seen.has(dedupeKey)) {
          seen.add(dedupeKey);
          out.push(sanitized);
        }
      }
    }
    if (i === iterStart) i++;
  }
  return out;
}

function findTagEndRespectingQuotedAttrs(src: string, tagOpenIdx: number): number {
  const n = src.length;
  let j = tagOpenIdx + 1;
  let expectingAttrValue = false;
  let inUnquotedValue = false;
  let inQuote: string | null = null;
  while (j < n) {
    const c = src[j];
    if (inQuote) {
      if (c === inQuote) inQuote = null;
    } else if (c === ">") {
      return j;
    } else if (expectingAttrValue) {
      if (/\s/.test(c)) {
        // remain expecting value
      } else if (c === "\"" || c === "'") {
        inQuote = c;
        expectingAttrValue = false;
      } else {
        inUnquotedValue = true;
        expectingAttrValue = false;
      }
    } else if (inUnquotedValue) {
      if (/\s/.test(c)) inUnquotedValue = false;
    } else if (c === "=") {
      expectingAttrValue = true;
    }
    j++;
  }
  return n;
}

function findRootSvgStartIndex(input: string): number {
  const n = input.length;
  let i = 0;
  while (i < n) {
    const lt = input.indexOf("<", i);
    if (lt === -1) return -1;
    if (input.startsWith("<!--", lt)) {
      const end = input.indexOf("-->", lt + 4);
      i = end === -1 ? n : end + 3;
      continue;
    }
    if (input.startsWith("<![CDATA[", lt)) {
      const end = input.indexOf("]]>", lt + 9);
      i = end === -1 ? n : end + 3;
      continue;
    }
    if (input.startsWith("<?", lt)) {
      const end = input.indexOf("?>", lt + 2);
      i = end === -1 ? n : end + 2;
      continue;
    }
    if (input.startsWith("<!", lt)) {
      i = skipMarkupDeclaration(input, lt);
      continue;
    }
    if (/^<svg(?=[\s/>])/i.test(input.slice(lt, lt + 6))) {
      return lt;
    }
    i = lt + 1;
  }
  return -1;
}

/**
 * Sanitizes untrusted or model-generated SVG markup using a strict tag/attribute/URI allowlist.
 * Returns empty string if no valid root `<svg>` element can be extracted.
 */
export function sanitizeSvgMarkup(rawSvg: string): string {
  const input = String(rawSvg ?? "");
  const rootStart = findRootSvgStartIndex(input);
  if (rootStart === -1) return "";

  const src = input.slice(rootStart);
  const n = src.length;
  let i = 0;
  let bodyOut = "";
  let sawRootSvg = false;
  let rootSelfClosing = false;
  let rootAttrs: Array<[string, string]> = [];
  let usedXlinkAttr = false;
  let closedRootSvg = false;
  const dropStack: string[] = [];
  const openAllowedStack: string[] = [];

  while (i < n && !closedRootSvg) {
    const ch = src[i];
    if (ch !== "<") {
      const nextLt = src.indexOf("<", i);
      const text = nextLt === -1 ? src.slice(i) : src.slice(i, nextLt);
      if (sawRootSvg && dropStack.length === 0 && openAllowedStack.length > 0) {
        bodyOut += escapeXmlText(text);
      }
      i = nextLt === -1 ? n : nextLt;
      continue;
    }

    if (src.startsWith("<!--", i)) {
      const end = src.indexOf("-->", i + 4);
      i = end === -1 ? n : end + 3;
      continue;
    }
    if (src.startsWith("<![CDATA[", i)) {
      const end = src.indexOf("]]>", i + 9);
      i = end === -1 ? n : end + 3;
      continue;
    }
    if (src.startsWith("<?", i)) {
      const end = src.indexOf("?>", i + 2);
      i = end === -1 ? n : end + 2;
      continue;
    }
    if (src.startsWith("<!", i)) {
      i = skipMarkupDeclaration(src, i);
      continue;
    }

    const j = findTagEndRespectingQuotedAttrs(src, i);
    if (j >= n) break;

    const rawTagInner = src.slice(i + 1, j).trim();
    i = j + 1;
    if (!rawTagInner) continue;

    const isClosing = rawTagInner.startsWith("/");
    const isSelfClosing = !isClosing && rawTagInner.endsWith("/");
    const body = (isClosing ? rawTagInner.slice(1) : isSelfClosing ? rawTagInner.slice(0, -1) : rawTagInner).trim();
    const nameMatch = body.match(/^([A-Za-z][A-Za-z0-9:_-]*)/);
    if (!nameMatch) continue;

    const rawTagName = nameMatch[1];
    const tagLower = rawTagName.toLowerCase();
    const localName = tagLower.includes(":") ? tagLower.slice(tagLower.indexOf(":") + 1) : tagLower;
    const isNamespaced = tagLower.includes(":");
    const isDropSubtree = SVG_DROP_SUBTREE_TAGS.has(tagLower) || SVG_DROP_SUBTREE_TAGS.has(localName) || isNamespaced;
    const insideTextOnly = openAllowedStack.some(t => SVG_TEXT_ONLY_TAGS.has(t));

    if (isClosing) {
      if (dropStack.length > 0) {
        const matchIdx = dropStack.lastIndexOf(tagLower);
        if (matchIdx !== -1) dropStack.length = matchIdx;
        continue;
      }
      const canonical = SVG_CANONICAL_TAGS.get(tagLower);
      if (!canonical) continue;
      if (insideTextOnly && !SVG_TEXT_ONLY_TAGS.has(tagLower)) continue;
      const topIdx = openAllowedStack.lastIndexOf(canonical);
      if (topIdx === -1) continue;
      while (openAllowedStack.length > topIdx) {
        const popped = openAllowedStack.pop()!;
        bodyOut += `</${popped}>`;
        if (popped === "svg" && openAllowedStack.length === 0) {
          closedRootSvg = true;
          break;
        }
      }
      continue;
    }

    if (dropStack.length > 0) {
      if (isDropSubtree && !isSelfClosing && !SVG_DROP_VOID_TAGS.has(localName)) {
        dropStack.push(tagLower);
      }
      continue;
    }

    if (isDropSubtree) {
      if (!isSelfClosing && !SVG_DROP_VOID_TAGS.has(localName)) {
        dropStack.push(tagLower);
      }
      continue;
    }

    // HTML5 foreign-content integration points (<title>, <desc>): forbid nested elements so
    // HTML5 text/html parsing cannot switch into HTML body/RCDATA mode (e.g. <desc><title/></desc>).
    if (insideTextOnly) continue;

    const canonical = SVG_CANONICAL_TAGS.get(tagLower);
    if (!canonical) continue;

    const attrPart = body.slice(rawTagName.length);
    const safeAttrs = parseSvgTagAttributes(tagLower, attrPart);
    if (safeAttrs.some(([k]) => k === "xlink:href")) {
      usedXlinkAttr = true;
    }

    if (!sawRootSvg) {
      if (canonical !== "svg") return "";
      sawRootSvg = true;
      rootAttrs = safeAttrs;
      if (isSelfClosing) {
        rootSelfClosing = true;
        closedRootSvg = true;
      } else {
        openAllowedStack.push("svg");
      }
      continue;
    }

    const attrStr = safeAttrs.map(([k, v]) => ` ${k}="${escapeXmlAttr(v)}"`).join("");
    if (isSelfClosing) {
      bodyOut += SVG_TEXT_ONLY_TAGS.has(tagLower)
        ? `<${canonical}${attrStr}></${canonical}>`
        : `<${canonical}${attrStr}/>`;
    } else {
      bodyOut += `<${canonical}${attrStr}>`;
      openAllowedStack.push(canonical);
    }
  }

  if (!sawRootSvg) return "";
  while (openAllowedStack.length > 0) {
    bodyOut += `</${openAllowedStack.pop()!}>`;
  }

  // Ensure root <svg> always declares SVG namespace (and XLink namespace whenever xlink:href is used).
  const hasXmlns = rootAttrs.some(([k]) => k === "xmlns");
  const hasXmlnsXlink = rootAttrs.some(([k]) => k === "xmlns:xlink");
  const finalRootAttrs: Array<[string, string]> = hasXmlns
    ? [...rootAttrs]
    : [["xmlns", "http://www.w3.org/2000/svg"], ...rootAttrs];
  if (usedXlinkAttr && !hasXmlnsXlink) {
    finalRootAttrs.push(["xmlns:xlink", "http://www.w3.org/1999/xlink"]);
  }
  const rootAttrStr = finalRootAttrs.map(([k, v]) => ` ${k}="${escapeXmlAttr(v)}"`).join("");
  return rootSelfClosing ? `<svg${rootAttrStr}/>` : `<svg${rootAttrStr}>${bodyOut}`;
}

function sanitizeHref(raw: string): string | null {
  const t = raw.trim();
  if (/^https?:\/\/\S+$/i.test(t) || /^mailto:\S+$/i.test(t)) return t;
  return null;
}

const INLINE_SPARKLINE_TOKEN_RE = /\bspark\s*(?:\(\s*([^)]+)\s*\)|:\s*\[\s*([^\]]+)\s*\])/gi;
const SPARK_NUM_RE = /^[+-]?(?:\d+(?:\.\d+)?|\.\d+)$/;

function parseSparklineSeries(rawList: string): number[] | null {
  const parts = rawList.split(",").map(p => p.trim());
  if (parts.length < 3 || parts.length > 40) return null;
  const nums: number[] = [];
  for (const part of parts) {
    if (!SPARK_NUM_RE.test(part)) return null;
    const n = Number(part);
    if (!Number.isFinite(n)) return null;
    nums.push(n);
  }
  return nums;
}

function parseNumericArray(raw: unknown): number[] | null {
  if (!Array.isArray(raw) || raw.length < 3 || raw.length > 40) return null;
  const nums: number[] = [];
  for (const item of raw) {
    const n = typeof item === "number" ? item : Number.NaN;
    if (!Number.isFinite(n)) return null;
    nums.push(n);
  }
  return nums;
}

function formatSparkNumber(n: number): string {
  if (Number.isInteger(n)) return String(n);
  return String(Number(n.toFixed(2)));
}

function formatSparklineTrendText(values: number[]): string {
  if (values.length < 2) return "";
  return `${formatSparkNumber(values[0])} → ${formatSparkNumber(values[values.length - 1])}`;
}

export function extractInlineSparkline(raw: string): { cleaned: string; values: number[] | null } {
  const input = String(raw ?? "");
  let found: number[] | null = null;
  const replaced = input.replace(INLINE_SPARKLINE_TOKEN_RE, (fullMatch, parenBody?: string, bracketBody?: string) => {
    const parsed = parseSparklineSeries(parenBody ?? bracketBody ?? "");
    if (!parsed) return fullMatch;
    if (!found) found = parsed;
    return "";
  });
  if (!found) return { cleaned: input.trim(), values: null };
  const cleaned = replaced
    .replace(/\(\s*\)/g, "")
    .replace(/\s+([,.;:!?])/g, "$1")
    .replace(/\s{2,}/g, " ")
    .replace(/^\s*[·•—–]\s*|\s*[·•—–]\s*$/g, "")
    .trim();
  return { cleaned, values: found };
}

const NEUTRAL_TABLE_CELL_RE = /^(?:—|–|-+|n\/a|na|tbd|none|\.{3}|…)$/i;
const NUMERIC_UNIT_PATTERN =
  String.raw`(?:%|bps|pp|pts?|x|×|[kKmMbBtT]\+?|bn|mn|mm|kW|MW|GW|TW|Wh\/kg|kWh|MWh|GWh|ms|µs|us|ns|s|Hz|kHz|MHz|GHz|KB|MB|GB|TB|PB|Mbps|Gbps|Tbps|nm|cm|m|km|kg|g|lb|oz|°C|°F|K|yr|yrs|mo|mos|d|h|hr|hrs|\+)(?:\/(?:yr|mo|wk|day|hr|kg|kWh|MWh|GWh|unit|user|seat|token|M|B))?`;
const UNSIGNED_NUMERIC_CORE =
  String.raw`[+-]?\s*(?:[$€£¥₹₩]|(?:USD|EUR|GBP|JPY|CHF|CAD|AUD)\s+)?(?:(?:\d{1,3}(?:,\d{3})+|\d+)(?:\.\d+)?|\.\d+)(?:\s*${NUMERIC_UNIT_PATTERN})?`;
const SINGLE_NUMERIC_DATUM_PATTERN =
  String.raw`(?:[~≈<>≤≥±]|>=|<=)?\s*(?:${UNSIGNED_NUMERIC_CORE}|\(\s*${UNSIGNED_NUMERIC_CORE}\s*\))`;
const NUMERIC_TABLE_CELL_RE = new RegExp(
  `^${SINGLE_NUMERIC_DATUM_PATTERN}(?:\\s*(?:→|->|–|—|-|/|to)\\s*${SINGLE_NUMERIC_DATUM_PATTERN})?(?:\\s*\\(\\s*${SINGLE_NUMERIC_DATUM_PATTERN}\\s*\\))?$`,
);

function stripMarkdownForNumericCheck(raw: string): string {
  let s = String(raw ?? "").trim();
  s = s.replace(/\[([^\]]+)\]\([^)\s]+\)/g, "$1");
  s = s.replace(/[`*_~]+/g, "");
  s = s.replace(/(?:\s*\[\d{1,2}\])+\s*$/g, "");
  return s.trim();
}

function isNumericTableCell(raw: string): boolean {
  const stripped = stripMarkdownForNumericCheck(raw);
  if (!stripped || stripped.length > 96) return false;
  const spark = extractInlineSparkline(stripped);
  if (spark.values) {
    if (!spark.cleaned) return true;
    return spark.cleaned.length <= 96 && NUMERIC_TABLE_CELL_RE.test(spark.cleaned);
  }
  return NUMERIC_TABLE_CELL_RE.test(stripped);
}

function detectNumericTableColumns(
  headers: string[],
  rows: string[][],
  separatorLine: string,
): boolean[] {
  const sepCells = separatorLine.trim().replace(/^\||\|$/g, "").split("|").map(c => c.trim());
  return headers.map((_, colIdx) => {
    const sep = sepCells[colIdx] || "";
    if (/^-{3,}:$/.test(sep)) return true;
    if (/^:-{3,}:$/.test(sep)) return false;

    let substantive = 0;
    let numeric = 0;
    for (const row of rows) {
      const rawCell = row[colIdx] ?? "";
      const stripped = stripMarkdownForNumericCheck(rawCell);
      if (!stripped || NEUTRAL_TABLE_CELL_RE.test(stripped)) continue;
      substantive++;
      if (isNumericTableCell(rawCell)) numeric++;
    }
    return substantive > 0 && numeric * 10 >= substantive * 7;
  });
}

interface InlineSparklineRenderOpts {
  mode: "svg" | "text";
  width?: number;
  height?: number;
  accentHex?: string;
  inkHex?: string;
}

function renderInline(
  raw: string,
  sidenoteCtx?: { sources: WhitePaperReport["sources"]; emitted: Set<number> },
  sparkOpts?: InlineSparklineRenderOpts,
): string {
  const placeholders: string[] = [];
  let s = raw.replace(/`([^`]+)`/g, (_m, inner) => {
    const tok = `@@INLINE${placeholders.length}@@`;
    placeholders.push(`<code>${escapeHtml(inner)}</code>`);
    return tok;
  });
  if (sparkOpts) {
    s = s.replace(INLINE_SPARKLINE_TOKEN_RE, (fullMatch, parenBody?: string, bracketBody?: string) => {
      const values = parseSparklineSeries(parenBody ?? bracketBody ?? "");
      if (!values) return fullMatch;
      if (sparkOpts.mode === "svg") {
        const svg = renderInlineSparklineSVG(values, {
          width: sparkOpts.width ?? 68,
          height: sparkOpts.height ?? 16,
          accentHex: sparkOpts.accentHex ?? "#A62C2B",
          inkHex: sparkOpts.inkHex ?? "#444444",
        });
        if (!svg) return "";
        const tok = `@@INLINE${placeholders.length}@@`;
        placeholders.push(`<span class="tufte-spark-wrap">${svg}</span>`);
        return tok;
      }
      return formatSparklineTrendText(values);
    });
  }
  s = escapeHtml(s);
  s = s.replace(/\[([^\]]+)\]\(([^)\s]+)\)/g, (_m, label, url) => {
    const unesc = String(url).replace(/&amp;/g, "&");
    const safe = sanitizeHref(unesc);
    return safe ? `<a href="${escapeHtml(safe)}">${label}</a>` : label;
  });
  s = s.replace(/\*\*\*(.+?)\*\*\*/g, "<strong><em>$1</em></strong>");
  s = s.replace(/\*\*(.+?)\*\*/g, "<strong>$1</strong>");
  s = s.replace(/__(.+?)__/g, "<strong>$1</strong>");
  s = s.replace(/(?<!\*)\*(?!\s)(.+?)(?<!\s)\*(?!\*)/g, "<em>$1</em>");
  s = s.replace(/~~(.+?)~~/g, "<del>$1</del>");
  // Styled superscript citations like [1] or [2][4] (with aligned Tufte sidenotes on first reference)
  s = s.replace(/\[(\d{1,2})\]/g, (_m, numStr) => {
    const idx = Number(numStr);
    if (sidenoteCtx && idx >= 1 && idx <= sidenoteCtx.sources.length) {
      if (!sidenoteCtx.emitted.has(idx)) {
        sidenoteCtx.emitted.add(idx);
        const src = sidenoteCtx.sources[idx - 1];
        const safe = sanitizeHref(src.uri);
        const host = formatSourceDisplayUrl(src.uri);
        const titleHtml = safe
          ? `<a href="${escapeHtml(safe)}">${escapeHtml(src.title)}</a>`
          : escapeHtml(src.title);
        const urlHtml = host ? `<span class="sn-url">${escapeHtml(host)}</span>` : "";
        return `<sup class="cite">${idx}</sup><span class="tufte-sidenote"><sup class="sn-num">${idx}</sup> ${titleHtml}${urlHtml}</span>`;
      }
      return `<sup class="cite">${idx}</sup>`;
    }
    return `<sup class="cite">[${numStr}]</sup>`;
  });
  s = s.replace(/@@INLINE(\d+)@@/g, (_m, idxStr) => placeholders[Number(idxStr)] ?? "");
  return s;
}

function sanitizeCaptionText(raw: string, sourceNote?: string): string {
  let s = String(raw || "").trim();
  s = s.replace(/^\*+|\*+$/g, "").trim();
  s = s.replace(/^figure\s+\d+\s*[:.—–-]\s*/i, "").trim();
  if (sourceNote) {
    const esc = sourceNote.trim().replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
    s = s.replace(new RegExp(`\\s*\\(${esc}\\)\\s*$`, "i"), "").trim();
    const bare = sourceNote.trim().replace(/^source:\s*/i, "");
    if (bare) {
      const escBare = bare.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
      s = s.replace(new RegExp(`\\s*\\((?:source:\\s*)?${escBare}\\)\\s*$`, "i"), "").trim();
    }
  }
  s = s.replace(/\s*\(source:\s*[^)]+\)\s*$/i, "").trim();
  return s;
}

function formatSourceDisplayUrl(uri: string): string {
  try {
    const u = new URL(uri);
    const host = u.hostname.replace(/^www\./i, "");
    if (/vertexaisearch\.cloud\.google\.com/i.test(host)) return "";
    const path = u.pathname === "/" ? "" : u.pathname;
    const compact = `${host}${path}`;
    return compact.length > 96 ? `${compact.slice(0, 93)}…` : compact;
  } catch {
    return uri.length > 96 ? `${uri.slice(0, 93)}…` : uri;
  }
}

function renderMarkdownWithAssets(
  markdown: string,
  report: WhitePaperReport,
  assetDataUris: Map<string, { uri: string; svgMarkup?: string }>,
  opts: {
    googleDocsMode?: boolean;
    omitFigureNumbers?: boolean;
    tufteSidenotes?: boolean;
    enableSparklines?: boolean;
    sparklineAccentHex?: string;
    sparklineInkHex?: string;
  } = {},
): string {
  const googleDocsMode = Boolean(opts.googleDocsMode);
  const omitFigureNumbers = Boolean(opts.omitFigureNumbers);
  const enableSparklines = opts.enableSparklines ?? !googleDocsMode;
  const tableSparkOpts: InlineSparklineRenderOpts = enableSparklines
    ? {
        mode: "svg",
        width: 68,
        height: 16,
        accentHex: opts.sparklineAccentHex || "#A62C2B",
        inkHex: opts.sparklineInkHex || "#444444",
      }
    : { mode: "text" };
  const sidenoteCtx = opts.tufteSidenotes && report.sources.length > 0
    ? { sources: report.sources, emitted: new Set<number>() }
    : undefined;
  const lines = markdown.replace(/\r\n/g, "\n").split("\n");
  const out: string[] = [];
  let i = 0;

  const isTableSep = (line: string) => {
    const t = line.trim();
    if (!t.includes("-") || !t.includes("|")) return false;
    const cells = t.replace(/^\||\|$/g, "").split("|").map(c => c.trim());
    return cells.length > 0 && cells.every(c => /^:?-{3,}:?$/.test(c));
  };
  const splitRow = (line: string) =>
    line.trim().replace(/^\||\|$/g, "").split("|").map(c => c.trim());

  while (i < lines.length) {
    const trimmed = lines[i].trim();
    if (!trimmed) { i++; continue; }

    // Fenced code block
    if (trimmed.startsWith("```")) {
      const codeLines: string[] = [];
      i++;
      while (i < lines.length && !lines[i].trim().startsWith("```")) {
        codeLines.push(escapeHtml(lines[i]));
        i++;
      }
      if (i < lines.length) i++;
      out.push(`<pre><code>${codeLines.join("\n")}</code></pre>`);
      continue;
    }

    // Standalone Markdown image: ![Alt](assets/filename)
    const imgMatch = trimmed.match(/^!\[([^\]]*)\]\(([^)\s]+)\)$/);
    if (imgMatch) {
      const alt = imgMatch[1];
      const srcPath = imgMatch[2];
      const fileName = srcPath.replace(/^assets\//, "");
      const meta = report.assets.find(a => a.fileName === fileName || a.id === fileName);
      const blob = assetDataUris.get(fileName) || (meta ? assetDataUris.get(meta.id) : undefined);

      // Consume optional immediately following italic caption line (*Figure N: ...*)
      let captionText = meta?.caption || alt;
      const sourceNote = meta?.sourceNote || "";
      if (i + 1 < lines.length && /^\*[^*].*\*$/.test(lines[i + 1].trim())) {
        captionText = lines[i + 1].trim().replace(/^\*|\*$/g, "");
        i++;
      }
      captionText = sanitizeCaptionText(captionText, sourceNote) || meta?.title || alt;

      const figPrefix = omitFigureNumbers ? "" : (meta?.figureNumber ? `Figure ${meta.figureNumber}` : "Figure");
      if (googleDocsMode) {
        const imgTag = blob?.uri && !blob.uri.startsWith("data:image/svg")
          ? `<p style="margin:14px 0 6px 0;"><img src="${escapeHtml(blob.uri)}" alt="${escapeHtml(alt)}" width="620" style="max-width:100%;height:auto;" /></p>`
          : "";
        const capLabel = figPrefix ? `<strong>${escapeHtml(figPrefix)}:</strong> ` : "";
        const capHtml = `<p style="margin:0 0 14px 0;font-size:9.5pt;color:#475569;${omitFigureNumbers ? "font-style:italic;" : ""}">${capLabel}${renderInline(captionText)}${sourceNote ? `<br/><span style="font-size:8.5pt;color:#64748b;">${escapeHtml(sourceNote)}</span>` : ""}</p>`;
        if (imgTag) out.push(imgTag + "\n" + capHtml);
        i++;
        continue;
      }

      const visualHtml = blob?.svgMarkup
        ? `<div class="svg-frame">${blob.svgMarkup}</div>`
        : blob?.uri
          ? `<img src="${escapeHtml(blob.uri)}" alt="${escapeHtml(alt)}" />`
          : `<img src="${escapeHtml(srcPath)}" alt="${escapeHtml(alt)}" />`;

      out.push(`
        <figure class="wp-figure">
          ${visualHtml}
          <figcaption>
            ${figPrefix ? `<span class="fig-tag">${escapeHtml(figPrefix)}</span>` : ""}
            <span class="fig-cap">${renderInline(captionText)}</span>
            ${sourceNote ? `<div class="fig-src">${escapeHtml(sourceNote)}</div>` : ""}
          </figcaption>
        </figure>
      `);
      i++;
      continue;
    }

    // Standalone single HTML comment marker (e.g. <!-- meeker-source:src_123 -->);
    // rejects lines with visible prose between two comments like `<!-- a --> text <!-- b -->`.
    if (/^<!--(?:(?!-->)[\s\S])*-->$/.test(trimmed)) {
      i++;
      continue;
    }

    // Horizontal rule
    if (/^(-{3,}|\*{3,}|_{3,})$/.test(trimmed)) {
      out.push("<hr />");
      i++;
      continue;
    }

    // Headings
    const hMatch = trimmed.match(/^(#{1,4})\s+(.+)$/);
    if (hMatch) {
      const level = hMatch[1].length;
      out.push(`<h${level}>${renderInline(hMatch[2].trim())}</h${level}>`);
      i++;
      continue;
    }

    // Pipe table
    if (i + 1 < lines.length && trimmed.includes("|") && isTableSep(lines[i + 1])) {
      const headers = splitRow(trimmed);
      const separatorLine = lines[i + 1];
      i += 2;
      const rows: string[][] = [];
      while (i < lines.length && lines[i].trim() && lines[i].includes("|")) {
        rows.push(splitRow(lines[i]));
        i++;
      }
      const numericCols = detectNumericTableColumns(headers, rows, separatorLine);
      const ths = headers
        .map((h, idx) => {
          const attrs = numericCols[idx]
            ? ` class="num"${googleDocsMode ? ` style="text-align:right;"` : ""}`
            : "";
          return `<th${attrs}>${renderInline(h, undefined, tableSparkOpts)}</th>`;
        })
        .join("");
      const trs = rows
        .map(
          r =>
            `<tr>${headers
              .map((_, idx) => {
                const attrs = numericCols[idx]
                  ? ` class="num"${googleDocsMode ? ` style="text-align:right;"` : ""}`
                  : "";
                return `<td${attrs}>${renderInline(r[idx] || "", undefined, tableSparkOpts)}</td>`;
              })
              .join("")}</tr>`,
        )
        .join("\n");
      const tableClass = rows.length <= 8 ? ` class="compact-table"` : "";
      out.push(`<table${tableClass}><thead><tr>${ths}</tr></thead><tbody>${trs}</tbody></table>`);
      continue;
    }

    // Blockquote
    if (trimmed.startsWith(">")) {
      const q: string[] = [];
      while (i < lines.length && lines[i].trim().startsWith(">")) {
        q.push(lines[i].trim().replace(/^>\s?/, ""));
        i++;
      }
      out.push(`<blockquote>${q.filter(Boolean).map(l => `<p>${renderInline(l, undefined, tableSparkOpts)}</p>`).join("")}</blockquote>`);
      continue;
    }

    // Unordered list
    if (/^[-*•]\s+/.test(trimmed)) {
      const items: string[] = [];
      while (i < lines.length && /^[-*•]\s+/.test(lines[i].trim())) {
        items.push(`<li>${renderInline(lines[i].trim().replace(/^[-*•]\s+/, ""), undefined, tableSparkOpts)}</li>`);
        i++;
      }
      out.push(`<ul>${items.join("")}</ul>`);
      continue;
    }

    // Ordered list (supports nested sub-bullets inside numbered items and explicit start="N")
    const olStartMatch = trimmed.match(/^(\d+)\.\s+/);
    if (olStartMatch) {
      const startNum = Number(olStartMatch[1]) || 1;
      const items: string[] = [];
      while (i < lines.length) {
        const curTrim = lines[i].trim();
        if (/^\d+\.\s+/.test(curTrim)) {
          let itemHtml = renderInline(curTrim.replace(/^\d+\.\s+/, ""), undefined, tableSparkOpts);
          i++;
          const subBullets: string[] = [];
          while (i < lines.length) {
            const subRaw = lines[i];
            const subTrim = subRaw.trim();
            if (!subTrim) {
              // Peek ahead to see if another nested bullet or next numbered item continues this list
              if (i + 1 < lines.length && (/^\s+[-*•]\s+/.test(lines[i + 1]) || /^\d+\.\s+/.test(lines[i + 1].trim()))) {
                i++;
                continue;
              }
              break;
            }
            if (/^[-*•]\s+/.test(subTrim) && (/^\s{2,}/.test(subRaw) || /^\t/.test(subRaw))) {
              subBullets.push(`<li>${renderInline(subTrim.replace(/^[-*•]\s+/, ""), undefined, tableSparkOpts)}</li>`);
              i++;
              continue;
            }
            break;
          }
          if (subBullets.length) {
            itemHtml += `<ul class="nested-list">${subBullets.join("")}</ul>`;
          }
          items.push(`<li>${itemHtml}</li>`);
        } else {
          break;
        }
      }
      const startAttr = startNum !== 1 ? ` start="${startNum}"` : "";
      out.push(`<ol${startAttr}>${items.join("")}</ol>`);
      continue;
    }

    // Paragraph
    const para: string[] = [];
    while (
      i < lines.length
      && lines[i].trim()
      && !lines[i].trim().startsWith("```")
      && !lines[i].trim().startsWith(">")
      && !/^<!--(?:(?!-->)[\s\S])*-->$/.test(lines[i].trim())
      && !/^!\[/.test(lines[i].trim())
      && !/^#{1,4}\s+/.test(lines[i].trim())
      && !/^[-*•]\s+/.test(lines[i].trim())
      && !/^\d+\.\s+/.test(lines[i].trim())
      && !(i + 1 < lines.length && lines[i].includes("|") && isTableSep(lines[i + 1]))
    ) {
      para.push(lines[i].trim());
      i++;
    }
    if (para.length) out.push(`<p>${renderInline(para.join(" "), sidenoteCtx, tableSparkOpts)}</p>`);
    else i++;
  }

  return out.join("\n");
}

function resolveBannerAccent(
  theme: VisualThemeDefinition,
  bannerBg: string,
  minRatio: number,
): string {
  const candidate =
    theme.accentHex.toUpperCase() === bannerBg.toUpperCase()
      ? theme.secondaryHex
      : theme.accentHex;
  return ensureAccessibleColorOnBg(candidate, bannerBg, minRatio);
}

function cssForStyle(
  style: ReportStyle,
  brandKit?: BrandKit,
  visualTheme?: VisualThemeDefinition,
): string {
  const palettes: Record<ReportStyle, {
    accent: string; accentSoft: string; accentBorder: string; ink: string; muted: string;
    headingFont: string; bodyFont: string; headerBg: string; headerInk: string; tableHeaderBg: string; tableHeaderInk: string;
    coverAlign: string; h2Border: string;
  }> = {
    editorial: {
      accent: "#B45309", accentSoft: "#FFFBEB", accentBorder: "#FDE68A", ink: "#1C1917", muted: "#78716C",
      headingFont: "Georgia, 'Times New Roman', serif",
      bodyFont: "-apple-system, BlinkMacSystemFont, 'SF Pro Text', 'Helvetica Neue', Arial, sans-serif",
      headerBg: "linear-gradient(135deg, #1C1917 0%, #292524 100%)", headerInk: "#FFFFFF",
      tableHeaderBg: "#F5EFE6", tableHeaderInk: "#78350F",
      coverAlign: "left", h2Border: "1.5px solid #E7E0D6",
    },
    consulting: {
      accent: "#0F2942", accentSoft: "#F0F6FC", accentBorder: "#BFDBFE", ink: "#0F172A", muted: "#475569",
      headingFont: "-apple-system, BlinkMacSystemFont, 'SF Pro Display', 'Helvetica Neue', Arial, sans-serif",
      bodyFont: "-apple-system, BlinkMacSystemFont, 'SF Pro Text', 'Helvetica Neue', Arial, sans-serif",
      headerBg: "#0F2942", headerInk: "#FFFFFF",
      tableHeaderBg: "#0F2942", tableHeaderInk: "#FFFFFF",
      coverAlign: "left", h2Border: "2px solid #0F2942",
    },
    academic: {
      accent: "#1E3A5F", accentSoft: "#F9FAFB", accentBorder: "#D1D5DB", ink: "#111111", muted: "#525252",
      headingFont: "Georgia, 'Times New Roman', Times, serif",
      bodyFont: "Georgia, 'Times New Roman', Times, serif",
      headerBg: "#FFFFFF", headerInk: "#111111",
      tableHeaderBg: "#F3F4F6", tableHeaderInk: "#111111",
      coverAlign: "center", h2Border: "1px solid #111111",
    },
    technical: {
      accent: "#1D4ED8", accentSoft: "#EFF6FF", accentBorder: "#BFDBFE", ink: "#0F172A", muted: "#475569",
      headingFont: "'SF Mono', Menlo, Consolas, monospace",
      bodyFont: "-apple-system, BlinkMacSystemFont, 'SF Pro Text', 'Helvetica Neue', Arial, sans-serif",
      headerBg: "#0F172A", headerInk: "#F8FAFC",
      tableHeaderBg: "#E2E8F0", tableHeaderInk: "#0F172A",
      coverAlign: "left", h2Border: "1.5px solid #1D4ED8",
    },
    minimalist: {
      accent: "#111111", accentSoft: "#F5F5F5", accentBorder: "#E5E5E5", ink: "#111111", muted: "#666666",
      headingFont: "'Helvetica Neue', Helvetica, Arial, sans-serif",
      bodyFont: "'Helvetica Neue', Helvetica, Arial, sans-serif",
      headerBg: "#FFFFFF", headerInk: "#111111",
      tableHeaderBg: "#111111", tableHeaderInk: "#FFFFFF",
      coverAlign: "left", h2Border: "1px solid #111111",
    },
    tufte: {
      accent: "#A62C2B", accentSoft: "#F7F7F5", accentBorder: "#E2E0DA", ink: "#111111", muted: "#555555",
      headingFont: "'ET Book', 'EB Garamond', 'Palatino Linotype', Palatino, 'Book Antiqua', Georgia, serif",
      bodyFont: "'ET Book', 'EB Garamond', 'Palatino Linotype', Palatino, 'Book Antiqua', Georgia, serif",
      headerBg: "#FFFFFF", headerInk: "#111111",
      tableHeaderBg: "transparent", tableHeaderInk: "#111111",
      coverAlign: "left", h2Border: "none",
    },
  };
  const baseP = palettes[style];
  const bk = brandKit?.enabled ? sanitizeBrandKit(brandKit) : undefined;
  const fontOverride = bk?.fontPreset ? BRAND_FONT_PRESETS[bk.fontPreset] : undefined;
  const isTufte = style === "tufte" || visualTheme?.id === "tufte_evidence";
  const isLightHeader = isTufte || (!visualTheme && (style === "academic" || style === "minimalist"));

  const styledP = bk && isValidHexColor(bk.primaryHex)
    ? {
        ...baseP,
        accent: bk.primaryHex,
        accentSoft: mixWithWhiteHex(bk.primaryHex, 0.08),
        accentBorder: mixWithWhiteHex(bk.primaryHex, 0.28),
        headerBg: isLightHeader ? baseP.headerBg : darkenHex(bk.primaryHex, 0.34),
        tableHeaderBg: isLightHeader ? mixWithWhiteHex(bk.primaryHex, 0.12) : bk.primaryHex,
        tableHeaderInk: isLightHeader ? "#111111" : "#FFFFFF",
        h2Border: `1.5px solid ${bk.primaryHex}`,
        ...(fontOverride ? { headingFont: fontOverride.cssDisplay, bodyFont: fontOverride.cssBody } : {}),
      }
    : baseP;

  let p = {
    ...styledP,
    canvasBg: "#FFFFFF",
    kickerInk: isLightHeader ? styledP.accent : "rgba(255,255,255,0.75)",
    headerBorderBottom: isTufte ? "1px solid #D6D3C8" : (isLightHeader ? `2.5px solid ${styledP.accent}` : "none"),
    cellBorder: isTufte ? "#D6D3C8" : "#E5E7EB",
    tableRowAltBg: isTufte ? "transparent" : "#FAFAFA",
    figureBg: "#FFFFFF",
    codeBg: isTufte ? "#F7F7F5" : "#F1F5F9",
    preBg: isTufte ? "#F7F7F5" : "#F8FAFC",
    preBorder: isTufte ? "#E2E0DA" : "#E2E8F0",
    monoFont: "'IBM Plex Mono', 'SF Mono', Menlo, monospace",
    sourceUrlInk: isTufte ? "#666666" : "#94A3B8",
  };

  if (visualTheme && !isTufte) {
    const canvasBg = visualTheme.canvasBgHex;
    const accessibleAccent = ensureAccessibleColorOnBg(visualTheme.accentHex, canvasBg, 4.5);
    const bannerBg = visualTheme.darkBgHex;
    const bannerInk = pickContrastingInkHex(bannerBg);
    const accentOnBanner = resolveBannerAccent(visualTheme, bannerBg, 3.0);
    const kickerOnBanner = resolveBannerAccent(visualTheme, bannerBg, 4.5);
    const surfaceDiffers = visualTheme.surfaceBgHex.toUpperCase() !== canvasBg.toUpperCase();
    const accentSoft = visualTheme.isDark
      ? visualTheme.surfaceBgHex
      : (surfaceDiffers ? visualTheme.surfaceBgHex : mixWithWhiteHex(accessibleAccent, 0.08));
    const accentBorder = visualTheme.isDark
      ? "rgba(255,255,255,0.18)"
      : mixWithWhiteHex(accessibleAccent, 0.28);

    p = {
      ...p,
      accent: accessibleAccent,
      accentSoft,
      accentBorder,
      ink: visualTheme.inkHex,
      muted: visualTheme.mutedInkHex,
      headingFont: `'${visualTheme.displayFont}', ${visualTheme.docsFontFamily}`,
      bodyFont: `'${visualTheme.bodyFont}', -apple-system, BlinkMacSystemFont, ${visualTheme.docsFontFamily}`,
      monoFont: `'${visualTheme.monoFont}', 'SF Mono', Menlo, monospace`,
      headerBg: bannerBg,
      headerInk: bannerInk,
      kickerInk: kickerOnBanner,
      headerBorderBottom: `3px solid ${accentOnBanner}`,
      tableHeaderBg: bannerBg,
      tableHeaderInk: bannerInk,
      h2Border: `1.5px solid ${accessibleAccent}`,
      canvasBg,
      cellBorder: visualTheme.isDark ? "rgba(255,255,255,0.14)" : "#E5E7EB",
      tableRowAltBg: visualTheme.isDark ? visualTheme.surfaceBgHex : "#FAFAFA",
      figureBg: visualTheme.isDark ? visualTheme.surfaceBgHex : "#FFFFFF",
      codeBg: visualTheme.isDark ? visualTheme.surfaceBgHex : "#F1F5F9",
      preBg: visualTheme.isDark ? visualTheme.darkBgHex : "#F8FAFC",
      preBorder: visualTheme.isDark ? "rgba(255,255,255,0.16)" : "#E2E8F0",
      sourceUrlInk: visualTheme.isDark ? visualTheme.mutedInkHex : "#94A3B8",
    };
  }

  const isSeamlessLightFigure = !visualTheme?.isDark && p.canvasBg.toUpperCase() === p.figureBg.toUpperCase();

  return `
    :root {
      --wp-accent: ${p.accent};
      --wp-accent-soft: ${p.accentSoft};
      --wp-accent-border: ${p.accentBorder};
      --wp-header-bg: ${p.headerBg};
      --wp-header-ink: ${p.headerInk};
      --wp-canvas-bg: ${p.canvasBg};
      --wp-ink: ${p.ink};
      --wp-muted: ${p.muted};
    }
    * {
      box-sizing: border-box;
      -webkit-print-color-adjust: exact !important;
      print-color-adjust: exact !important;
    }
    body {
      font-family: ${p.bodyFont};
      color: var(--wp-ink);
      background: var(--wp-canvas-bg);
      font-size: 11pt;
      line-height: 1.62;
      margin: 0 auto;
      max-width: 820px;
      padding: 28px 32px 48px 32px;
    }
    @media print {
      body { max-width: none; padding: 0; }
    }
    .cover-band {
      background: var(--wp-header-bg);
      color: var(--wp-header-ink);
      padding: ${isLightHeader ? "16px 0 20px 0" : "28px 28px 24px 28px"};
      border-radius: ${isLightHeader ? "0" : "14px"};
      border-bottom: ${p.headerBorderBottom};
      text-align: ${p.coverAlign};
      margin-bottom: 22px;
    }
    .brand-logo-hdr {
      max-height: 30px;
      max-width: 140px;
      object-fit: contain;
      display: inline-block;
      margin-bottom: 10px;
      border-radius: 4px;
    }
    .kicker {
      font-size: 8.5pt;
      font-weight: 700;
      letter-spacing: 0.14em;
      text-transform: uppercase;
      color: ${p.kickerInk};
      margin-bottom: 8px;
    }
    .doc-title {
      font-family: ${p.headingFont};
      font-size: 22pt;
      font-weight: 700;
      line-height: 1.2;
      margin: 0 0 8px 0;
      color: var(--wp-header-ink);
    }
    .doc-subtitle {
      font-size: 11.5pt;
      opacity: 0.85;
      margin: 0 0 12px 0;
    }
    .doc-meta {
      font-size: 8.8pt;
      opacity: 0.72;
    }
    .cover-hero {
      width: 100%;
      max-height: 320px;
      object-fit: cover;
      border-radius: 12px;
      margin: 0 0 22px 0;
      border: 1px solid var(--wp-accent-border);
      display: block;
    }
    .metrics-grid {
      display: grid;
      grid-template-columns: repeat(auto-fit, minmax(150px, 1fr));
      gap: 10px;
      margin: 0 0 20px 0;
      break-inside: avoid;
    }
    .metric-card {
      background: var(--wp-accent-soft);
      border: 1px solid var(--wp-accent-border);
      border-top: 3px solid var(--wp-accent);
      border-radius: 8px;
      padding: 10px 12px;
    }
    .metric-val {
      font-family: ${p.headingFont};
      font-size: 15pt;
      font-weight: 700;
      font-variant-numeric: tabular-nums;
      color: var(--wp-accent);
      line-height: 1.2;
    }
    .metric-label {
      font-size: 8.5pt;
      font-weight: 600;
      color: var(--wp-ink);
      margin-top: 3px;
    }
    .metric-note { font-size: 8pt; color: var(--wp-muted); margin-top: 2px; }
    .abstract-box {
      background: var(--wp-accent-soft);
      border: 1px solid var(--wp-accent-border);
      border-left: 4px solid var(--wp-accent);
      border-radius: 8px;
      padding: 14px 16px;
      margin: 0 0 24px 0;
      break-inside: avoid;
    }
    .abstract-label {
      font-size: 8pt;
      font-weight: 800;
      letter-spacing: 0.12em;
      text-transform: uppercase;
      color: var(--wp-accent);
      margin-bottom: 5px;
    }
    h1, h2, h3, h4 {
      font-family: ${p.headingFont};
      color: var(--wp-ink);
      break-after: avoid;
    }
    h2 {
      font-size: 14pt;
      color: var(--wp-accent);
      margin: 26px 0 10px 0;
      padding-bottom: 5px;
      border-bottom: ${p.h2Border};
    }
    h3 { font-size: 11.8pt; margin: 16px 0 6px 0; }
    p { margin: 0 0 11px 0; text-align: ${style === "academic" ? "justify" : "left"}; }
    ul, ol { margin: 0 0 12px 0; padding-left: 22px; }
    ul.nested-list { margin: 6px 0 4px 0; padding-left: 18px; }
    li { margin-bottom: 5px; }
    blockquote {
      margin: 16px 0;
      padding: 11px 15px;
      background: var(--wp-accent-soft);
      border-left: 3.5px solid var(--wp-accent);
      border-radius: 0 8px 8px 0;
      break-inside: avoid;
      page-break-inside: avoid;
    }
    blockquote p:last-child { margin-bottom: 0; }
    table {
      width: 100%;
      border-collapse: collapse;
      margin: 16px 0 20px 0;
      font-size: 9.6pt;
      font-variant-numeric: tabular-nums;
    }
    table.compact-table {
      break-inside: avoid;
      page-break-inside: avoid;
    }
    thead { display: table-header-group; }
    tr { break-inside: avoid; page-break-inside: avoid; }
    th {
      background: ${p.tableHeaderBg};
      color: ${p.tableHeaderInk};
      font-weight: 700;
      text-align: left;
      padding: 8px 10px;
      border: 1px solid var(--wp-accent-border);
    }
    td {
      padding: 7px 10px;
      border: 1px solid ${p.cellBorder};
      vertical-align: top;
    }
    tbody tr:nth-child(even) { background: ${p.tableRowAltBg}; }
    th.num, td.num {
      text-align: right;
      font-variant-numeric: tabular-nums lining-nums;
    }
    .tufte-spark-wrap {
      display: inline-flex;
      align-items: center;
      gap: 6px;
      vertical-align: middle;
    }
    .tufte-sparkline,
    .tufte-spark-wrap svg {
      display: inline-block;
      vertical-align: middle;
    }
    .wp-figure {
      margin: 24px 0 26px 0;
      padding: ${isSeamlessLightFigure ? "0" : "12px"};
      background: ${isSeamlessLightFigure ? "transparent" : p.figureBg};
      border: ${isSeamlessLightFigure ? "none" : `1px solid ${p.cellBorder}`};
      border-radius: ${isSeamlessLightFigure ? "0" : "10px"};
      font-variant-numeric: tabular-nums;
      break-inside: avoid;
    }
    .wp-figure img, .wp-figure .svg-frame svg {
      width: 100%;
      height: auto;
      border-radius: ${isSeamlessLightFigure ? "0" : "6px"};
      display: block;
    }
    .wp-figure figcaption {
      margin-top: 10px;
      font-size: 9.2pt;
      color: var(--wp-muted);
      line-height: 1.45;
    }
    .fig-tag {
      display: inline-block;
      font-weight: 700;
      color: var(--wp-accent);
      margin-right: 6px;
      text-transform: uppercase;
      font-size: 8.2pt;
      letter-spacing: 0.06em;
    }
    .fig-src { font-size: 8.2pt; font-style: italic; color: var(--wp-muted); margin-top: 4px; }
    sup.cite { color: var(--wp-accent); font-weight: 600; font-size: 7.5pt; }
    code { font-family: ${p.monoFont}; font-size: 9.2pt; background: ${p.codeBg}; padding: 1px 4px; border-radius: 4px; }
    pre { background: ${p.preBg}; border: 1px solid ${p.preBorder}; border-radius: 8px; padding: 12px; overflow-x: auto; break-inside: avoid; }
    pre code { background: transparent; padding: 0; }
    a { color: var(--wp-accent); }
    .sources { margin-top: 28px; padding-top: 14px; border-top: 1.5px solid ${p.cellBorder}; }
    .sources h2 { break-after: avoid; page-break-after: avoid; }
    .sources ol { padding-left: 20px; font-size: 9pt; color: var(--wp-muted); }
    .sources li { margin-bottom: 6px; break-inside: avoid; page-break-inside: avoid; overflow-wrap: anywhere; }
    .source-url { display: block; font-size: 7.8pt; color: ${p.sourceUrlInk}; margin-top: 1px; }
    ${isTufte ? `
    /* Edward Tufte Homage Layout (Crispy): clean pure white paper, Bembo/Garamond serif, asymmetric sidenote margin, booktabs tables, zero chartjunk */
    body.tufte-mode {
      max-width: 1040px;
      padding: 36px 40px 56px 40px;
      font-size: 11.5pt;
      line-height: 1.68;
      background: #FFFFFF;
      color: #111111;
    }
    body.tufte-mode .cover-band {
      background: transparent;
      color: #111111;
      padding: 8px 0 18px 0;
      border-radius: 0;
      border-bottom: 0.75pt solid #D6D3C8;
      margin-bottom: 24px;
    }
    body.tufte-mode .kicker {
      font-size: 8pt;
      font-weight: 400;
      letter-spacing: 0.16em;
      color: #555555;
      margin-bottom: 6px;
    }
    body.tufte-mode .doc-title {
      font-size: 25pt;
      font-weight: 400;
      line-height: 1.16;
      letter-spacing: -0.01em;
      color: #111111;
    }
    body.tufte-mode .doc-subtitle {
      font-style: italic;
      font-size: 12.5pt;
      color: #444444;
      opacity: 1;
      margin: 4px 0 12px 0;
    }
    body.tufte-mode .doc-meta {
      font-size: 8.8pt;
      color: #666666;
      opacity: 1;
    }
    body.tufte-mode .cover-hero {
      border: none;
      border-radius: 0;
      margin: 0 0 24px 0;
    }
    body.tufte-mode .metrics-grid {
      border-top: 1.2px solid #111111;
      border-bottom: 1.2px solid #111111;
      padding: 12px 0;
      gap: 18px;
      margin: 0 0 24px 0;
      font-variant-numeric: tabular-nums lining-nums;
    }
    body.tufte-mode .metric-card {
      background: transparent;
      border: none;
      border-radius: 0;
      padding: 0;
    }
    body.tufte-mode .metric-val {
      font-size: 16pt;
      font-weight: 400;
      color: #A62C2B;
      font-variant-numeric: tabular-nums lining-nums;
    }
    body.tufte-mode .metric-label {
      font-size: 9pt;
      font-weight: 600;
      color: #111111;
    }
    body.tufte-mode .abstract-box {
      background: transparent;
      border: none;
      border-radius: 0;
      padding: 4px 0 8px 0;
      margin: 0 0 24px 0;
      font-style: italic;
      color: #2B2B2B;
    }
    body.tufte-mode .abstract-label {
      font-style: normal;
      font-size: 8.5pt;
      font-weight: 400;
      font-variant: small-caps;
      text-transform: none;
      letter-spacing: 0.08em;
      color: #555555;
      margin-bottom: 4px;
    }
    body.tufte-mode h2 {
      font-size: 15pt;
      font-weight: 400;
      font-style: italic;
      color: #111111;
      border-bottom: none;
      padding-bottom: 0;
      margin: 30px 0 10px 0;
    }
    body.tufte-mode h3 {
      font-size: 12pt;
      font-weight: 400;
      font-style: italic;
      color: #222222;
      margin: 20px 0 6px 0;
    }
    body.tufte-mode blockquote {
      background: transparent;
      border-left: 1.5px solid #D6D3C8;
      border-radius: 0;
      padding: 4px 0 4px 16px;
      font-style: italic;
      color: #333333;
    }
    body.tufte-mode table {
      border-top: 1.25px solid #111111;
      border-bottom: 1.25px solid #111111;
      margin: 18px 0 22px 0;
      font-size: 9.8pt;
      font-variant-numeric: tabular-nums lining-nums;
    }
    body.tufte-mode th {
      background: transparent;
      color: #111111;
      font-weight: 600;
      border: none;
      border-bottom: 0.75px solid #111111;
      padding: 7px 10px 6px 2px;
    }
    body.tufte-mode td {
      border: none;
      border-bottom: 0.4px solid #E5E1D4;
      padding: 6px 10px 6px 2px;
    }
    body.tufte-mode td.num,
    body.tufte-mode th.num {
      text-align: right;
      font-variant-numeric: tabular-nums lining-nums;
      padding-left: 10px;
      padding-right: 4px;
    }
    body.tufte-mode td.num:last-child,
    body.tufte-mode th.num:last-child {
      padding-right: 0;
    }
    body.tufte-mode .tufte-spark-wrap {
      display: inline-flex;
      align-items: center;
      gap: 6px;
      vertical-align: middle;
    }
    body.tufte-mode .tufte-sparkline {
      display: inline-block;
      vertical-align: middle;
    }
    body.tufte-mode tbody tr:last-child td { border-bottom: none; }
    body.tufte-mode tbody tr:nth-child(even) { background: transparent; }
    body.tufte-mode .wp-figure {
      background: transparent;
      border: none;
      border-radius: 0;
      padding: 0;
      margin: 26px 0 28px 0;
    }
    body.tufte-mode .wp-figure img,
    body.tufte-mode .wp-figure .svg-frame svg {
      border-radius: 0;
    }
    body.tufte-mode .wp-figure figcaption {
      font-style: italic;
      font-size: 9.2pt;
      color: #555555;
      margin-top: 8px;
    }
    body.tufte-mode sup.cite {
      color: #A62C2B;
      font-weight: 400;
      font-size: 7.5pt;
      margin-left: 1px;
    }
    body.tufte-mode .tufte-sidenote {
      display: block;
      font-size: 8.6pt;
      line-height: 1.42;
      color: #555555;
      margin: 6px 0 10px 14px;
      padding-left: 10px;
      border-left: 1px solid #D6D3C8;
    }
    body.tufte-mode .tufte-sidenote .sn-num {
      color: #A62C2B;
      font-size: 7.2pt;
      margin-right: 3px;
    }
    body.tufte-mode .tufte-sidenote .sn-url {
      display: block;
      font-size: 7.6pt;
      color: #777777;
      margin-top: 1px;
      overflow-wrap: anywhere;
    }
    @media (min-width: 820px), print {
      body.tufte-mode main > p,
      body.tufte-mode main > ul,
      body.tufte-mode main > ol,
      body.tufte-mode main > blockquote,
      body.tufte-mode main > table,
      body.tufte-mode main > pre,
      body.tufte-mode main > h2,
      body.tufte-mode main > h3,
      body.tufte-mode main > h4,
      body.tufte-mode .abstract-box,
      body.tufte-mode .metrics-grid,
      body.tufte-mode .sources {
        max-width: 62%;
      }
      body.tufte-mode .tufte-sidenote {
        float: right;
        clear: right;
        width: 52%;
        margin: 0.15rem -59% 0.85rem 0;
        padding-left: 0;
        border-left: none;
        vertical-align: baseline;
        position: relative;
      }
    }
    ` : ""}
  `;
}

const STYLE_SPARKLINE_COLORS: Record<ReportStyle, { accentHex: string; inkHex: string }> = {
  editorial: { accentHex: "#B45309", inkHex: "#57534E" },
  consulting: { accentHex: "#0F2942", inkHex: "#475569" },
  academic: { accentHex: "#1E3A5F", inkHex: "#525252" },
  technical: { accentHex: "#1D4ED8", inkHex: "#475569" },
  minimalist: { accentHex: "#111111", inkHex: "#555555" },
  tufte: { accentHex: "#A62C2B", inkHex: "#444444" },
};

function resolveMetricWithSparkline(
  m: NonNullable<WhitePaperReport["keyMetrics"]>[number],
): { label: string; value: string; note: string; sparklineValues: number[] | null } {
  const explicitSpark = parseNumericArray((m as { sparkline?: unknown }).sparkline);
  const valExt = extractInlineSparkline(m.value || "");
  const noteExt = extractInlineSparkline(m.note || "");
  return {
    label: String(m.label || ""),
    value: valExt.cleaned,
    note: noteExt.cleaned,
    sparklineValues: explicitSpark || valExt.values || noteExt.values,
  };
}

export function renderWhitePaperStandaloneHTML(
  report: WhitePaperReport,
  blobs: WhitePaperAssetBlob[],
  styleOverride?: ReportStyle,
  brandKit?: BrandKit,
  visualThemeId?: string,
): string {
  const style = normalizeReportStyle(styleOverride || report.style);
  const bk = brandKit?.enabled ? sanitizeBrandKit(brandKit) : undefined;
  const explicitTheme = visualThemeId ? getVisualThemeById(visualThemeId) : undefined;
  const isTufte = style === "tufte" || explicitTheme?.id === "tufte_evidence";
  const sparkColors = isTufte
    ? { accentHex: "#A62C2B", inkHex: "#444444" }
    : explicitTheme
      ? {
          accentHex: ensureAccessibleColorOnBg(explicitTheme.accentHex, explicitTheme.canvasBgHex, 4.5),
          inkHex: explicitTheme.mutedInkHex,
        }
      : bk && isValidHexColor(bk.primaryHex)
        ? { accentHex: bk.primaryHex, inkHex: "#475569" }
        : STYLE_SPARKLINE_COLORS[style];
  const blobMap = new Map<string, { uri: string; svgMarkup?: string }>();

  for (const b of blobs) {
    if (isSvgAssetBlob(b.mimeType, b.fileName, b.data)) {
      const safeSvg = sanitizeSvgMarkup(b.data.toString("utf8"));
      if (!safeSvg) continue;
      const entry = {
        uri: `data:image/svg+xml;base64,${Buffer.from(safeSvg, "utf8").toString("base64")}`,
        svgMarkup: safeSvg,
      };
      blobMap.set(b.assetId, entry);
      blobMap.set(b.fileName, entry);
    } else {
      const safeRasterMime = normalizeSafeRasterMime(b.mimeType);
      if (!safeRasterMime) continue;
      const entry = { uri: `data:${safeRasterMime};base64,${b.data.toString("base64")}` };
      blobMap.set(b.assetId, entry);
      blobMap.set(b.fileName, entry);
    }
  }

  const coverAsset = report.assets.find(a => a.kind === "cover");
  const coverBlob = coverAsset ? (blobMap.get(coverAsset.id) || blobMap.get(coverAsset.fileName)) : undefined;
  const coverHtml = coverBlob
    ? `<img class="cover-hero" src="${escapeHtml(coverBlob.uri)}" alt="${escapeHtml(coverAsset?.title || report.title)}" />`
    : "";

  const metricsHtml = report.keyMetrics && report.keyMetrics.length > 0
    ? `<section class="metrics-grid">${report.keyMetrics.slice(0, 4).map(m => {
        const resolved = resolveMetricWithSparkline(m);
        const sparkSvg = resolved.sparklineValues
          ? renderInlineSparklineSVG(resolved.sparklineValues, {
              width: 76,
              height: 18,
              accentHex: sparkColors.accentHex,
              inkHex: sparkColors.inkHex,
              label: resolved.label,
            })
          : "";
        const valHtml = sparkSvg
          ? `<span class="tufte-spark-wrap">${resolved.value ? `<span>${escapeHtml(resolved.value)}</span>` : ""}${sparkSvg}</span>`
          : escapeHtml(resolved.value);
        return `
        <div class="metric-card">
          <div class="metric-val">${valHtml}</div>
          <div class="metric-label">${escapeHtml(resolved.label)}</div>
          ${resolved.note ? `<div class="metric-note">${escapeHtml(resolved.note)}</div>` : ""}
        </div>`;
      }).join("")}</section>`
    : "";

  const bodyHtml = renderMarkdownWithAssets(report.markdown, report, blobMap, {
    googleDocsMode: false,
    omitFigureNumbers: isTufte,
    tufteSidenotes: isTufte,
    enableSparklines: true,
    sparklineAccentHex: sparkColors.accentHex,
    sparklineInkHex: sparkColors.inkHex,
  });
  const dateLabel = (report.updatedAt || report.createdAt).slice(0, 10);
  const figCount = report.assets.filter(a => a.kind !== "cover").length;
  const sourcesHtml = report.sources.length > 0
    ? `<section class="sources"><h2>References &amp; Grounded Sources</h2><ol>${report.sources.map(s => {
        const safe = sanitizeHref(s.uri) || "#";
        const displayUrl = formatSourceDisplayUrl(s.uri);
        return `<li><a href="${escapeHtml(safe)}">${escapeHtml(s.title)}</a>${displayUrl ? `<span class="source-url">${escapeHtml(displayUrl)}</span>` : ""}</li>`;
      }).join("")}</ol></section>`
    : "";

  const mastheadName = bk?.brandName ? bk.brandName.toUpperCase() : "MEEKER RESEARCH WHITE PAPER";
  const brandLogoHtml = bk?.logoDataUrl
    ? `<img class="brand-logo-hdr" src="${bk.logoDataUrl}" alt="${escapeHtml(bk.brandName)}" />`
    : "";

  return `<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1.0" />
  <title>${escapeHtml(report.title)}</title>
  <style>${cssForStyle(style, bk, explicitTheme)}</style>
</head>
<body${isTufte ? ` class="tufte-mode"` : ""}>
  <header class="cover-band">
    ${brandLogoHtml}
    <div class="kicker">${escapeHtml(mastheadName)}</div>
    <h1 class="doc-title">${escapeHtml(report.title)}</h1>
    ${report.subtitle ? `<p class="doc-subtitle">${escapeHtml(report.subtitle)}</p>` : ""}
    <div class="doc-meta">${escapeHtml(dateLabel)} · ${report.wordCount} words · ${report.estimatedReadMinutes} min read · ${figCount} ${isTufte ? "visuals" : "visual figures"} · ${report.sources.length} verified sources</div>
  </header>
  ${coverHtml}
  ${metricsHtml}
  ${report.abstract ? `<section class="abstract-box"><div class="abstract-label">Executive Abstract</div><p>${renderInline(report.abstract, undefined, { mode: "svg", width: 68, height: 16, accentHex: sparkColors.accentHex, inkHex: sparkColors.inkHex })}</p></section>` : ""}
  <main>${bodyHtml}</main>
  ${sourcesHtml}
</body>
</html>`;
}

/**
 * Generates clean, Google-Docs-importer-optimized HTML with inline rasterized PNG/JPEG images
 * (no raw SVG or CSS grid/flexbox that Google Docs strips during HTML->Docs conversion).
 * Supports all 20 curated Visual Themes while keeping the reading surface crisp white paper
 * (#FFFFFF with #0F172A ink) and showcasing each theme's rich signature colors in the
 * masthead banner, KPI metric strip, abstract callout box, H2 borders, and table headers.
 */
export function renderWhitePaperGoogleDocsHTML(
  report: WhitePaperReport,
  rasterizedBlobs: WhitePaperAssetBlob[],
  styleOverride?: ReportStyle,
  visualThemeId?: string,
): string {
  const style = normalizeReportStyle(styleOverride || report.style);
  const explicitTheme = visualThemeId ? getVisualThemeById(visualThemeId) : undefined;
  const theme: VisualThemeDefinition = explicitTheme || resolveVisualTheme(undefined, style);
  const isTufte = style === "tufte" || theme.id === "tufte_evidence";

  const accessibleAccent = ensureAccessibleColorOnBg(theme.accentHex, "#FFFFFF", 4.5);
  const softSurface = mixWithWhiteHex(accessibleAccent, 0.08);
  const softBorder = mixWithWhiteHex(accessibleAccent, 0.28);
  const bannerBg = theme.darkBgHex;
  const bannerInk = pickContrastingInkHex(bannerBg);
  const accentOnBanner = resolveBannerAccent(theme, bannerBg, 3.0);
  const kickerOnBanner = resolveBannerAccent(theme, bannerBg, 4.5);
  const bannerSubInk = bannerInk === "#FFFFFF" ? "#E2E8F0" : "#334155";
  const bannerMetaInk = bannerInk === "#FFFFFF" ? "#CBD5E1" : "#475569";
  const tableHeaderBg = theme.darkBgHex;
  const tableHeaderInk = pickContrastingInkHex(tableHeaderBg);
  const bodyFont = theme.docsFontFamily;

  const blobMap = new Map<string, { uri: string }>();
  for (const b of rasterizedBlobs) {
    if (isSvgAssetBlob(b.mimeType, b.fileName, b.data)) continue; // Google Docs cannot import SVG
    const safeRasterMime = normalizeSafeRasterMime(b.mimeType);
    if (!safeRasterMime) continue;
    const entry = { uri: `data:${safeRasterMime};base64,${b.data.toString("base64")}` };
    blobMap.set(b.assetId, entry);
    blobMap.set(b.fileName, entry);
    // Also map original asset filename when an SVG was rasterized to PNG
    const origAsset = report.assets.find(a => a.id === b.assetId);
    if (origAsset) blobMap.set(origAsset.fileName, entry);
  }

  const coverAsset = report.assets.find(a => a.kind === "cover");
  const coverBlob = coverAsset ? (blobMap.get(coverAsset.id) || blobMap.get(coverAsset.fileName)) : undefined;
  const coverHtml = coverBlob
    ? `<p style="margin:12px 0 18px 0;"><img src="${escapeHtml(coverBlob.uri)}" alt="${escapeHtml(coverAsset?.title || report.title)}" width="620" style="max-width:100%;height:auto;" /></p>`
    : "";

  const metricsHtml = report.keyMetrics && report.keyMetrics.length > 0
    ? `<table style="width:100%;border-collapse:collapse;margin:14px 0 18px 0;"><tr>${report.keyMetrics.slice(0, 4).map(m => {
        const resolved = resolveMetricWithSparkline(m);
        const trend = resolved.sparklineValues ? formatSparklineTrendText(resolved.sparklineValues) : "";
        const displayVal = resolved.value || trend;
        const displayNote = resolved.value && trend
          ? (resolved.note ? `${resolved.note} · ${trend}` : trend)
          : resolved.note;
        return `<td style="border:1px solid ${softBorder};border-top:3px solid ${accessibleAccent};background:${softSurface};padding:10px;vertical-align:top;width:${Math.floor(100 / Math.min(4, report.keyMetrics!.length))}%;">` +
        `<div style="font-size:15pt;font-weight:bold;color:${accessibleAccent};">${escapeHtml(displayVal)}</div>` +
        `<div style="font-size:9.5pt;font-weight:bold;color:#0F172A;margin-top:3px;">${escapeHtml(resolved.label)}</div>` +
        (displayNote ? `<div style="font-size:8.5pt;color:#475569;margin-top:2px;">${escapeHtml(displayNote)}</div>` : "") +
        `</td>`;
      }).join("")}</tr></table>`
    : "";

  const abstractHtml = report.abstract
    ? `<table style="width:100%;border-collapse:collapse;margin:12px 0 20px 0;"><tr><td style="border:1px solid ${softBorder};border-left:4px solid ${accessibleAccent};background:${softSurface};padding:12px 14px;">` +
      `<p style="margin:0 0 4px 0;font-size:8.5pt;font-weight:bold;color:${accessibleAccent};text-transform:uppercase;letter-spacing:1px;">EXECUTIVE ABSTRACT</p>` +
      `<p style="margin:0;font-size:10.5pt;color:#1E293B;">${renderInline(report.abstract, undefined, { mode: "text" })}</p></td></tr></table>`
    : "";

  const bodyHtml = renderMarkdownWithAssets(report.markdown, report, blobMap, {
    googleDocsMode: true,
    omitFigureNumbers: isTufte,
    enableSparklines: false,
  });
  const dateLabel = (report.updatedAt || report.createdAt).slice(0, 10);
  const figCount = report.assets.filter(a => a.kind !== "cover").length;
  const mastheadHtml = isTufte
    ? `<div style="margin:0 0 16px 0;padding:4px 0 12px 0;border-bottom:1px solid #D6D3C8;">` +
      `<p style="font-size:8.5pt;color:#555555;letter-spacing:1.4px;text-transform:uppercase;margin:0 0 6px 0;">MEEKER RESEARCH WHITE PAPER</p>` +
      `<h1 style="font-size:23pt;font-weight:normal;color:#111111;margin:0 0 6px 0;line-height:1.18;">${escapeHtml(report.title)}</h1>` +
      (report.subtitle ? `<p style="font-size:12pt;color:#444444;margin:0 0 8px 0;"><em>${escapeHtml(report.subtitle)}</em></p>` : "") +
      `<p style="font-size:9pt;color:#666666;margin:0;">${escapeHtml(dateLabel)} · ${report.wordCount} words · ${report.estimatedReadMinutes} min read · ${figCount} visuals · ${report.sources.length} verified sources</p>` +
      `</div>`
    : `<table style="width:100%;border-collapse:collapse;margin:0 0 14px 0;"><tr>` +
      `<td style="background:${bannerBg};color:${bannerInk};padding:16px 18px;border-bottom:4px solid ${accentOnBanner};border-top:none;border-left:none;border-right:none;">` +
      `<p style="font-size:8.5pt;font-weight:bold;color:${kickerOnBanner};letter-spacing:1.2px;text-transform:uppercase;margin:0 0 6px 0;">MEEKER RESEARCH WHITE PAPER</p>` +
      `<h1 style="font-size:21pt;color:${bannerInk};margin:0 0 6px 0;line-height:1.2;">${escapeHtml(report.title)}</h1>` +
      (report.subtitle ? `<p style="font-size:12pt;color:${bannerSubInk};margin:0 0 8px 0;"><em>${escapeHtml(report.subtitle)}</em></p>` : "") +
      `<p style="font-size:9pt;color:${bannerMetaInk};margin:0;">${escapeHtml(dateLabel)} · ${report.wordCount} words · ${report.estimatedReadMinutes} min read · ${figCount} visual figures · ${report.sources.length} verified sources</p>` +
      `</td></tr></table>`;

  const sourcesHtml = report.sources.length > 0
    ? `<h2 style="color:${accessibleAccent};border-bottom:2px solid ${accessibleAccent};padding-bottom:4px;margin-top:24px;">References &amp; Grounded Sources</h2><ol>${report.sources.map(s => {
        const safe = sanitizeHref(s.uri) || "#";
        const displayUrl = formatSourceDisplayUrl(s.uri);
        return `<li style="margin-bottom:5px;font-size:9.5pt;"><a href="${escapeHtml(safe)}" style="color:${accessibleAccent};">${escapeHtml(s.title)}</a>${displayUrl ? ` <span style="color:#64748B;">(${escapeHtml(displayUrl)})</span>` : ""}</li>`;
      }).join("")}</ol>`
    : "";

  return `<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="utf-8" />
  <title>${escapeHtml(report.title)}</title>
  <style>
    body { font-family: ${bodyFont}; color: #0F172A; background: #FFFFFF; font-size: 10.5pt; line-height: 1.55; }
    h1 { font-size: 21pt; color: ${accessibleAccent}; margin: 0 0 6px 0; }
    h2 { font-size: 14pt; color: ${accessibleAccent}; margin: 20px 0 8px 0; border-bottom: 2px solid ${accessibleAccent}; padding-bottom: 3px; }
    h3 { font-size: 11.5pt; color: #0F172A; margin: 14px 0 6px 0; }
    p { margin: 0 0 10px 0; }
    blockquote { border-left: 3px solid ${accessibleAccent}; background: ${softSurface}; padding: 8px 12px; margin: 12px 0; }
    table { width: 100%; border-collapse: collapse; margin: 12px 0 16px 0; font-size: 9.5pt; }
    th { background: ${tableHeaderBg}; color: ${tableHeaderInk}; font-weight: bold; text-align: left; padding: 7px 9px; border: 1px solid ${softBorder}; }
    td { padding: 6px 9px; border: 1px solid #E2E8F0; vertical-align: top; }
    th.num, td.num { text-align: right; }
    a { color: ${accessibleAccent}; }
    sup.cite { color: ${accessibleAccent}; font-weight: bold; font-size: 7.5pt; }
  </style>
</head>
<body>
  ${mastheadHtml}
  ${coverHtml}
  ${metricsHtml}
  ${abstractHtml}
  ${bodyHtml}
  ${sourcesHtml}
</body>
</html>`;
}

export function buildWhitePaperExportMarkdown(report: WhitePaperReport): string {
  const parts: string[] = [];
  parts.push(`# ${report.title}`);
  if (report.subtitle) parts.push(`*${report.subtitle}*`);
  const dateLabel = (report.updatedAt || report.createdAt).slice(0, 10);
  parts.push(`*Meeker Research White Paper · ${dateLabel} · ${report.wordCount} words · ${report.sources.length} sources*`);

  const cover = report.assets.find(a => a.kind === "cover");
  if (cover) {
    parts.push(`![${cover.title}](assets/${cover.fileName})`);
  }
  if (report.abstract) {
    parts.push(`> **Executive Abstract:** ${report.abstract}`);
  }
  if (report.keyMetrics && report.keyMetrics.length > 0) {
    const metricRows = report.keyMetrics.map(m => `| **${m.label}** | **${m.value}** | ${m.note || "—"} |`).join("\n");
    parts.push(`## Key Figures at a Glance\n\n| Metric | Value | Context |\n| --- | --- | --- |\n${metricRows}`);
  }
  parts.push(report.markdown.trim());
  if (report.sources.length > 0) {
    const srcLines = report.sources.map((s, idx) => `${idx + 1}. [${s.title}](${s.uri})`).join("\n");
    parts.push(`## References & Grounded Sources\n\n${srcLines}`);
  }
  return parts.join("\n\n") + "\n";
}

if (import.meta.url && process.argv[1] === fileURLToPath(import.meta.url)) {
  const sample: WhitePaperReport = {
    id: "wp_test",
    userId: "u1",
    actionItemId: "act_1",
    query: "Solid-state batteries",
    title: "Solid-State Batteries 2026",
    subtitle: "Industrial scale-up analysis",
    abstract: "Solid-state cells reach 450 Wh/kg.",
    keyMetrics: [{ label: "Density", value: "450 Wh/kg", note: "Lab prototype" }],
    markdown: "## 1. Findings\n\nEnergy density rose sharply [1].\n\n![Figure 1: Density](assets/fig-1.svg)\n*Figure 1: Cell comparison.*",
    sources: [{ uri: "https://example.com/1", title: "DOE Report" }],
    assets: [{
      id: "fig-1",
      kind: "chart",
      figureNumber: 1,
      title: "Density",
      caption: "Cell comparison.",
      fileName: "fig-1.svg",
      mimeType: "image/svg+xml",
      createdAt: "2026-12-13T00:00:00Z",
    }],
    style: "consulting",
    engine: "vertex-adk-multi-agent",
    status: "completed",
    stageLabel: "Complete",
    progressPercent: 100,
    wordCount: 500,
    estimatedReadMinutes: 3,
    createdAt: "2026-12-13T00:00:00Z",
    updatedAt: "2026-12-13T00:00:00Z",
  };
  for (const st of VALID_REPORT_STYLES) {
    const html = renderWhitePaperStandaloneHTML(sample, [{ assetId: "fig-1", fileName: "fig-1.svg", mimeType: "image/svg+xml", data: Buffer.from("<svg id=\"ok\"><image href=\"data:image/png;base64,QUJD\"/></svg>") }], st);
    assert.ok(html.includes(`<svg xmlns="http://www.w3.org/2000/svg" id="ok"><image href="data:image/png;base64,QUJD"/></svg>`) && html.includes("450 Wh/kg"));
    assert.ok(html.includes("font-variant-numeric: tabular-nums"), `${st} should enable tabular-nums`);
    assert.ok(html.includes("border: none;") && html.includes("background: transparent;"), `${st} light canvas should render borderless subtractive figures`);
  }

  // Standalone HTML with explicit visualThemeId (dark + light themes) — visual styling applied without stamping theme names!
  const standaloneDark = renderWhitePaperStandaloneHTML(sample, [], "technical", undefined, "eclipse_dark");
  assert.ok(standaloneDark.includes("--wp-canvas-bg: #090A0D"), "dark standalone theme should apply obsidian canvas");
  assert.ok(standaloneDark.includes("--wp-header-bg: #010102"), "dark standalone theme should apply dark header bg");
  assert.ok(!standaloneDark.includes("ECLIPSE BRIEF") && !standaloneDark.includes("Eclipse Dark"), "standalone theme must NOT stamp theme/style names on the publication header");
  assert.ok(standaloneDark.includes("border: 1px solid rgba(255,255,255,0.14);"), "dark theme should retain clean surface framing around figures");
  const standaloneSwiss = renderWhitePaperStandaloneHTML(sample, [], "minimalist", undefined, "swiss_modernism");
  assert.ok(standaloneSwiss.includes("--wp-accent: #DC2626"), "swiss standalone theme should apply primary red accent");
  assert.ok(!standaloneSwiss.includes("SWISS GRID") && !standaloneSwiss.includes("Swiss Modernism"), "swiss standalone theme must NOT stamp style/theme names");

  // Google Docs HTML backward compatibility (omitted visualThemeId -> resolves default theme for style)
  const docsDefault = renderWhitePaperGoogleDocsHTML(sample, []);
  assert.ok(docsDefault.includes("background: #FFFFFF;"), "Google Docs body must stay clean white");
  assert.ok(docsDefault.includes(">MEEKER RESEARCH WHITE PAPER</p>"));
  assert.ok(!docsDefault.includes("EXECUTIVE BRIEF"), "Google Docs header must NOT stamp style labels");
  assert.ok(docsDefault.includes("background:#0F2942;color:#FFFFFF;padding:16px 18px;border-bottom:4px solid "));

  // Google Docs HTML across distinct curated themes (light + dark)
  const docThemes = ["swiss_modernism", "eclipse_dark", "vesper_luxe", "vintage_blueprint"] as const;
  const renderedDocs = new Map<string, string>();
  for (const themeId of docThemes) {
    const theme = getVisualThemeById(themeId)!;
    assert.ok(theme, `theme ${themeId} must exist`);
    const html = renderWhitePaperGoogleDocsHTML(sample, [], sample.style, themeId);
    renderedDocs.set(themeId, html);

    const expectedAccent = ensureAccessibleColorOnBg(theme.accentHex, "#FFFFFF", 4.5);
    assert.ok(
      contrastRatio(expectedAccent, "#FFFFFF") >= 4.5,
      `${themeId} accessible accent ${expectedAccent} must pass WCAG AA on white paper`,
    );
    assert.ok(
      html.includes(`font-family: ${theme.docsFontFamily};`),
      `${themeId} must apply theme docsFontFamily`,
    );
    assert.ok(
      html.includes("color: #0F172A; background: #FFFFFF;"),
      `${themeId} must keep clean white Google Docs body even for dark themes`,
    );
    assert.ok(
      html.includes(">MEEKER RESEARCH WHITE PAPER</p>") && !html.includes(theme.docsStyleLabel.toUpperCase()) && !html.includes(theme.name),
      `${themeId} must render clean masthead without stamping theme/style names`,
    );
    assert.ok(
      html.includes(`background:${theme.darkBgHex};color:${pickContrastingInkHex(theme.darkBgHex)};padding:16px 18px;border-bottom:4px solid `),
      `${themeId} must render themed masthead banner table`,
    );
    assert.ok(
      html.includes(`h2 { font-size: 14pt; color: ${expectedAccent};`),
      `${themeId} must apply accessible accent to H2`,
    );
    assert.ok(
      html.includes(`th { background: ${theme.darkBgHex}; color: ${pickContrastingInkHex(theme.darkBgHex)};`),
      `${themeId} must style table headers with theme darkBgHex`,
    );
    assert.ok(
      html.includes(`background:${mixWithWhiteHex(expectedAccent, 0.08)};`),
      `${themeId} must tint soft callout surfaces from accessible accent`,
    );
  }
  // Ensure every tested theme yields distinct masthead/styling output
  assert.equal(new Set(renderedDocs.values()).size, docThemes.length, "each theme must emit distinct Google Docs HTML");

  // Verify Tufte (Crispy) standalone & Google Docs output: crisp white paper, sidenotes, zero figure numbers, no dark masthead banner
  const standaloneTufte = renderWhitePaperStandaloneHTML(sample, [], "tufte");
  assert.ok(standaloneTufte.includes(`class="tufte-mode"`), "tufte standalone HTML should activate tufte-mode");
  assert.ok(standaloneTufte.includes("background: #FFFFFF;"), "tufte standalone HTML should use clean pure white canvas");
  assert.ok(!standaloneTufte.includes("#FFFFF8"), "tufte standalone HTML must NOT use tinted cream background behind text");
  assert.ok(standaloneTufte.includes(`class="tufte-sidenote"`), "tufte standalone HTML should emit right-margin sidenotes for citations");
  assert.ok(!standaloneTufte.includes(`class="fig-tag"`), "tufte standalone HTML must omit Figure N tags");
  const docsTufte = renderWhitePaperGoogleDocsHTML(sample, [], "tufte", "tufte_evidence");
  assert.ok(!docsTufte.includes("<strong>Figure 1:</strong>"), "tufte Google Docs HTML must omit Figure N labels");
  assert.ok(docsTufte.includes("border-bottom:1px solid #D6D3C8;"), "tufte Google Docs HTML should render clean archival masthead without dark banner");

  const md = buildWhitePaperExportMarkdown(sample);
  assert.ok(md.includes("## References & Grounded Sources") && md.includes("assets/fig-1.svg"));

  // REL-2: Standalone HTML comment markers stay hidden while fenced comments and multi-comment prose lines stay intact
  const withSourceMarker: WhitePaperReport = {
    ...sample,
    markdown: [
      "## Attached Source: Notes",
      "<!-- meeker-source:src_hidden_1 -->",
      "",
      "Visible attached content.",
      "",
      "<!-- a --> Preserved inline prose <!-- b -->",
      "",
      "```html",
      "<!-- preserved-fenced-comment -->",
      "```",
    ].join("\n"),
  };
  const markedStandalone = renderWhitePaperStandaloneHTML(withSourceMarker, [], "editorial");
  assert.ok(markedStandalone.includes("Visible attached content."));
  assert.ok(!markedStandalone.includes("meeker-source:src_hidden_1"), "Standalone source markers must not render in HTML");
  assert.ok(markedStandalone.includes("Preserved inline prose"), "Prose between two inline comments must not be dropped");
  assert.ok(markedStandalone.includes("preserved-fenced-comment"), "Comments inside fenced code blocks must be preserved");
  const markedDocs = renderWhitePaperGoogleDocsHTML(withSourceMarker, [], "editorial");
  assert.ok(markedDocs.includes("Visible attached content."));
  assert.ok(!markedDocs.includes("meeker-source:src_hidden_1"), "Standalone source markers must not render in Google Docs HTML");
  assert.ok(markedDocs.includes("Preserved inline prose"));
  assert.ok(markedDocs.includes("preserved-fenced-comment"));

  // Crispy (Tufte) Sparklines, Tabular Numerals & Booktabs Right-Aligned Numeric Columns
  const crispySparkSample: WhitePaperReport = {
    ...sample,
    style: "tufte",
    keyMetrics: [
      { label: "Cell Density", value: "450 Wh/kg", note: "4-yr trajectory spark:[12, 18, 25, 31]" },
      {
        label: "Pack Cost",
        value: "$72/kWh",
        note: "Industry average",
        ...({ sparkline: [132, 115, 94, 72] } as Record<string, unknown>),
      } as WhitePaperReport["keyMetrics"] extends Array<infer T> | undefined ? T : never,
    ],
    markdown: [
      "## 1. Benchmark Comparison",
      "",
      "Energy density improved steadily across tiers [1].",
      "",
      "| Manufacturer | Revenue | YoY Growth | Multiple | 5-Yr Trend |",
      "| --- | --- | --- | --- | --- |",
      "| QuantumCell | $300B | +23.4% | 4.2x | spark(10, 14, 19, 27, 35) |",
      "| SolidCore | $142B | +18.1% | -1.4x | $35B spark:[12, 18, 24, 35] |",
      "| VoltGrid | $89B | +9.5% | 2.8x | 12 → 42 |",
      "| NovaPack | 1,420 | — | 3.1x | spark(5, 8, 12, 20) |",
      "",
      "Literal code token `spark(1, 2, 3, 4)` stays verbatim.",
    ].join("\n"),
  };

  const crispyHtml = renderWhitePaperStandaloneHTML(crispySparkSample, [], "tufte");
  assert.ok(crispyHtml.includes("font-variant-numeric: tabular-nums lining-nums;"), "tufte-mode must include tabular-nums lining-nums");
  assert.ok(!crispyHtml.includes("<script"), "standalone Crispy HTML must contain zero <script> tags");
  assert.ok(crispyHtml.includes(`class="tufte-spark-wrap"`), "Crispy HTML must wrap inline sparklines in tufte-spark-wrap");
  assert.ok(crispyHtml.includes("<svg"), "Crispy HTML must render inline <svg> sparklines for table cells and KPI metrics");
  assert.ok(!crispyHtml.includes("spark:["), "KPI metric and table cells must not leak raw spark:[ tokens");
  assert.ok(!crispyHtml.includes("spark(10, 14, 19, 27, 35)"), "table cell must not leak raw spark(...) token");
  assert.ok(crispyHtml.includes("<code>spark(1, 2, 3, 4)</code>"), "inline code spans containing spark(...) must remain untouched");
  assert.ok(crispyHtml.includes("<th>Manufacturer</th>"), "text label column must stay left-aligned without class=\"num\"");
  assert.ok(crispyHtml.includes(`<th class="num">Revenue</th>`), "currency column header must receive class=\"num\"");
  assert.ok(crispyHtml.includes(`<td class="num">$300B</td>`), "currency column cells must receive class=\"num\"");
  assert.ok(crispyHtml.includes(`<th class="num">YoY Growth</th>`), "percentage column header must receive class=\"num\"");
  assert.ok(crispyHtml.includes(`<td class="num">+23.4%</td>`), "percentage column cells must receive class=\"num\"");
  assert.ok(crispyHtml.includes(`<th class="num">Multiple</th>`), "multiplier column header must receive class=\"num\"");
  assert.ok(crispyHtml.includes(`<th class="num">5-Yr Trend</th>`), "sparkline/trend column header must receive class=\"num\"");

  // Non-Tufte standalone HTML must also cleanly handle sparkline tokens without leaking raw syntax
  const consultingSparkHtml = renderWhitePaperStandaloneHTML(crispySparkSample, [], "consulting");
  assert.ok(!consultingSparkHtml.includes("spark:["), "non-Tufte standalone HTML must not leak raw spark:[ tokens");
  assert.ok(!consultingSparkHtml.includes("spark(10, 14, 19, 27, 35)"), "non-Tufte standalone HTML must not leak raw spark(...) tokens");
  assert.ok(consultingSparkHtml.includes("<svg"), "non-Tufte standalone HTML renders clean inline <svg> sparklines");

  // Google Docs HTML must replace spark(...) with clean Unicode arrow trend summary and zero inline <svg>
  const crispyDocsHtml = renderWhitePaperGoogleDocsHTML(crispySparkSample, [], "tufte", "tufte_evidence");
  assert.ok(!crispyDocsHtml.includes("<svg"), "Google Docs HTML must not emit inline <svg>");
  assert.ok(!crispyDocsHtml.includes("spark(10, 14, 19, 27, 35)") && !crispyDocsHtml.includes("spark:["), "Google Docs HTML must not leak raw spark tokens outside inline code");
  assert.ok(crispyDocsHtml.includes("<code>spark(1, 2, 3, 4)</code>"), "Google Docs HTML must preserve literal spark(...) inside inline code spans");
  assert.ok(crispyDocsHtml.includes("10 → 35"), "Google Docs HTML must replace spark(10, 14, 19, 27, 35) with clean 10 → 35 text");
  assert.ok(crispyDocsHtml.includes("12 → 31"), "Google Docs HTML must convert KPI metric spark:[12, 18, 25, 31] to 12 → 31");
  assert.ok(crispyDocsHtml.includes(`<th class="num" style="text-align:right;">Revenue</th>`), "Google Docs numeric columns receive class=\"num\" right alignment");

  // Unit check extractInlineSparkline edge cases (negative numbers, decimals, invalid <3 items)
  const negSpark = extractInlineSparkline("-4.2% spark(-1.2, -2.5, -4.2)");
  assert.equal(negSpark.cleaned, "-4.2%", "extractInlineSparkline must preserve leading negative signs");
  assert.deepEqual(negSpark.values, [-1.2, -2.5, -4.2]);
  const invalidSpark = extractInlineSparkline("only two spark(1, 2) values");
  assert.equal(invalidSpark.values, null, "sparklines require at least 3 finite values");
  assert.equal(invalidSpark.cleaned, "only two spark(1, 2) values");

  // SEC-3: Strict SVG sanitization against XSS, redressing, ReDoS, prototype collision & XML 1.0 edge cases
  const hostileSvg = [
    `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 200 100" onload="alert(1)">`,
    `<script>alert('xss')</script><svg:script>alert('ns')</svg:script>`,
    `<style>body{display:none!important}</style>`,
    `<foreignObject width="100" height="100"><div onclick="alert(2)">spoof</div></foreignObject>`,
    `<a href="javascript:alert(3)"><rect x="2" y="2" width="40" height="20" fill="#176D73" onclick="alert(4)"/></a>`,
    `<image href="https://evil.example/tracker.png" width="10" height="10"/>`,
    `<image href="data:image/svg+xml;base64,PHN2Zz48L3N2Zz4=" width="10" height="10"/>`,
    `<image href="data:image/png;base64,QUJD" width="10" height="10"/>`,
    `<path d="M0 0 L10 10" stroke="url(#grad1)" style="font-size:12px;background:url(https://evil.example/x);position:fixed"/>`,
    `<text x="8" y="28">Safe Label</text></svg>`,
  ].join("");
  const sanitizedSvg = sanitizeSvgMarkup(hostileSvg);
  assert.ok(sanitizedSvg.startsWith(`<svg xmlns="http://www.w3.org/2000/svg"`) && sanitizedSvg.endsWith("</svg>"));
  assert.ok(!/<script/i.test(sanitizedSvg) && !/alert\(/i.test(sanitizedSvg) && !/<style/i.test(sanitizedSvg) && !/<foreignObject/i.test(sanitizedSvg));
  assert.ok(!/<a\b/i.test(sanitizedSvg) && !/javascript:/i.test(sanitizedSvg) && !/\bon[a-z]+\s*=/i.test(sanitizedSvg));
  assert.ok(!sanitizedSvg.includes("evil.example") && !sanitizedSvg.includes("data:image/svg+xml"));
  assert.ok(sanitizedSvg.includes(`href="data:image/png;base64,QUJD"`) && sanitizedSvg.includes(`stroke="url(#grad1)"`) && sanitizedSvg.includes(`style="font-size:12px"`));
  assert.ok(sanitizedSvg.includes(`<rect x="2" y="2" width="40" height="20" fill="#176D73"/>`) && sanitizedSvg.includes("Safe Label"));
  const hostileHtml = renderWhitePaperStandaloneHTML(sample, [{ assetId: "fig-1", fileName: "fig-1.svg", mimeType: "image/svg+xml", data: Buffer.from(hostileSvg, "utf8") }], "editorial");
  assert.ok(!/<script/i.test(hostileHtml) && !/onload=/i.test(hostileHtml) && hostileHtml.includes("Safe Label") && hostileHtml.includes(`href="data:image/png;base64,QUJD"`));

  // Adversarial regressions: B1 (ReDoS/DOCTYPE), B2 (Object.prototype), B3 (XML 1.0 + lone surrogates + xmlns:xlink), HTML5 RCDATA, CSS escapes
  const redosStart = Date.now();
  assert.equal(isSvgAssetBlob("application/octet-stream", "x.bin", Buffer.from("<!---->".repeat(250) + "not-svg", "utf8")), false);
  assert.ok(Date.now() - redosStart < 250, "isSvgAssetBlob preamble scanner must run in linear time");
  assert.equal(isSvgAssetBlob("application/octet-stream", "x.bin", Buffer.from(`<?xml version="1.0"?><!DOCTYPE svg [<!ENTITY a "b">]><svg/>`, "utf8")), true);
  const protoSafe = sanitizeSvgMarkup(`<svg constructor="1" toString="2" __proto__="3"><constructor/><toString>ok</toString></svg>`);
  assert.equal(protoSafe, `<svg xmlns="http://www.w3.org/2000/svg">ok</svg>`, "Object.prototype tag/attr names must never crash or emit functions");
  const xml10Safe = sanitizeSvgMarkup(`<!-- <svg> --><!DOCTYPE svg [<!ENTITY x "<svg>">]><svg><foreignObject><input><script>bad()</script></foreignObject><desc><title/></desc><title/><use xlink:href="#g1"/><text>A &mdash; B &foo; &#&#0;0; &#x&#0;d800; \uD800\uDC00 \uD800 \uDC00 \u{1F4C8}</text></svg>`);
  assert.ok(xml10Safe.includes(`xmlns="http://www.w3.org/2000/svg"`) && xml10Safe.includes(`xmlns:xlink="http://www.w3.org/1999/xlink"`), "Root <svg> must guarantee xmlns and xmlns:xlink when xlink:href is used");
  assert.ok(xml10Safe.includes(`<desc></desc><title></title>`), "HTML5 <desc><title/></desc> breakout and self-closing <title/> must be neutralized");
  assert.ok(xml10Safe.includes("A — B &amp;foo; &amp;#0; &amp;#xd800;"), "Single-pass entity escaping must prevent numeric ref reassembly");
  assert.ok(xml10Safe.includes("\u{1F4C8}") && !/[\uD800-\uDBFF](?![\uDC00-\uDFFF])|(?<![\uD800-\uDBFF])[\uDC00-\uDFFF]/.test(xml10Safe), "Lone UTF-16 surrogates must be stripped while valid surrogate pairs stay intact");
  const unquotedQuoteSvg = sanitizeSvgMarkup(`<svg><rect id=a">"></svg>`);
  assert.ok(unquotedQuoteSvg.startsWith(`<svg xmlns="http://www.w3.org/2000/svg">`) && unquotedQuoteSvg.endsWith("</svg>"));
  const cssEscapeSvg = sanitizeSvgMarkup(`<svg><rect filter="u\\72l(https://evil.example/x.svg#f)" style="fill:image-set('https://evil.example/a.png' 1x);opacity:0.8;color:url/**/(https://evil.example/b)"/></svg>`);
  assert.ok(!cssEscapeSvg.includes("evil.example") && !cssEscapeSvg.includes("filter="));
  const nestedSvg = sanitizeSvgMarkup(`prose <svg id="outer"><svg id="inner"><rect width="5" height="5"/></svg></svg> trailing`);
  assert.equal(nestedSvg, `<svg xmlns="http://www.w3.org/2000/svg" id="outer"><svg id="inner"><rect width="5" height="5"/></svg></svg>`);
  const paramMimeHtml = renderWhitePaperStandaloneHTML(sample, [
    { assetId: "fig-1", fileName: "fig-1.svg", mimeType: "image/svg+xml; charset=utf-8", data: Buffer.from(`<svg onload="alert(1)"><text>Param</text></svg>`, "utf8") },
    { assetId: "cover", fileName: "cover.png", mimeType: `image/png" onerror="alert(9)`, data: Buffer.from("PNG") },
  ], "editorial");
  assert.ok(!/onload=/i.test(paramMimeHtml) && !/onerror=/i.test(paramMimeHtml) && paramMimeHtml.includes("Param"));

  console.log("report-html self-check ✓ (6 base styles + curated Google Docs/HTML themes + Crispy sparklines, booktabs & SVG sanitization verified)");
}
