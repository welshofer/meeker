// Deterministic publication-grade SVG data chart generator for Meeker White Papers.
// Guarantees 100% mathematically accurate values/axes (zero hallucinated numbers) at infinite PDF print DPI.
import assert from "node:assert/strict";
import { fileURLToPath } from "node:url";
import type { BrandKit, ReportStyle } from "../types";
import { ensureAccessibleColorOnBg, isValidHexColor } from "./brand-kit";

export type ChartKind =
  | "bar"
  | "horizontalBar"
  | "line"
  | "donut"
  | "waterfall"
  | "timeline"
  | "flow"
  | "smallMultiples"
  | "slopegraph"
  | "dotPlot";

export interface ChartRenderOptions {
  /** Override outer SVG canvas background (e.g. matching a slide theme's canvasBgHex seamlessly). */
  canvasBgHex?: string;
  /** Omit outer card border & rounded frame for clean borderless slide embedding. */
  borderless?: boolean;
  /** Show top colored accent bar (default true; set false for borderless slide charts). */
  showTopRule?: boolean;
  /**
   * Subtractive editorial craft mode (inspired by Google DemoLab research-visuals):
   * 3:2 (960x640) borderless pure #FFFFFF flat canvas, tabular numerals, single restrained focal
   * accent + neutral gray supporting marks, solid ground text halos, no card chrome, no top
   * accent bar, no subtitle, and no in-canvas source footer (attribution sits in figcaption).
   */
  subtractive?: boolean;
  /** Optional active Brand Kit overriding primary & secondary series palette colors. */
  brandKit?: BrandKit;
  /** Fit the chart to a split or full-width Slides figure and omit repeated slide headings. */
  slide?: {
    title: string;
    inkHex: string;
    mutedInkHex: string;
    accentHex: string;
    wide?: boolean;
  };
}

export interface ChartDataPoint {
  label: string;
  value: number;
  highlight?: boolean;
}

export interface ChartSeries {
  name: string;
  values: number[];
}

export interface ChartMilestone {
  date: string;
  label: string;
  detail?: string;
  highlight?: boolean;
}

export interface ChartFlowNode {
  id: string;
  label: string;
  sublabel?: string;
  lane?: number;
  highlight?: boolean;
}

export interface ChartFlowEdge {
  from: string;
  to: string;
  label?: string;
}

export interface ChartSmallMultiplePanel {
  title: string;
  unit?: string;
  categories: string[];
  values: number[];
  highlightIndex?: number;
}

export interface ChartSlopeItem {
  label: string;
  startValue: number;
  endValue: number;
  highlight?: boolean;
}

export interface TufteIntegrityReport {
  passed: boolean;
  issues: string[];
  autoFixesApplied: string[];
}

export interface AnnotatedCutoutCallout {
  label: string;
  detail?: string;
  side: "left" | "right";
  /** Normalized X coordinate inside the centered subject image bounds (0..1). */
  targetX: number;
  /** Normalized Y coordinate inside the centered subject image bounds (0..1). */
  targetY: number;
  highlight?: boolean;
}

export interface AnnotatedCutoutSpec {
  /** Concise declarative heading (omit on standalone named cutaways). */
  title?: string;
  /** Transparent RGBA PNG buffer produced by Nano Banana 3. */
  imageData: Buffer;
  imageMimeType: string;
  /** 2–8 concise margin callouts pointing to exact subject parts. */
  callouts: AnnotatedCutoutCallout[];
}

export interface PublicationChartSpec {
  kind: ChartKind;
  title: string;
  subtitle?: string;
  unit?: string;
  sourceNote?: string;
  categories?: string[];
  points?: ChartDataPoint[];
  series?: ChartSeries[];
  milestones?: ChartMilestone[];
  nodes?: ChartFlowNode[];
  edges?: ChartFlowEdge[];
  panels?: ChartSmallMultiplePanel[];
  slopeItems?: ChartSlopeItem[];
  slopeColumns?: [string, string];
  /** Optional factual reference in the same units as the horizontal slide bars. */
  benchmark?: { label: string; value: number };
}

interface StylePalette {
  slide?: boolean;
  subtractive?: boolean;
  tufte?: boolean;
  bg: string;
  cardBg: string;
  border: string;
  title: string;
  subtitle: string;
  axis: string;
  grid: string;
  muted: string;
  primary: string;
  series: string[];
  fontHeading: string;
  fontBody: string;
}

export const REPORT_STYLE_PALETTES: Record<ReportStyle, StylePalette> = {
  editorial: {
    bg: "#FFFFFF",
    cardBg: "#FCFBF9",
    border: "#E7E0D6",
    title: "#1C1917",
    subtitle: "#78716C",
    axis: "#57534E",
    grid: "#EFEAE3",
    muted: "#A8A29E",
    primary: "#B45309",
    series: ["#B45309", "#2563EB", "#0F766E", "#7C3AED", "#DC2626", "#D97706"],
    fontHeading: "Georgia, 'Times New Roman', serif",
    fontBody: "-apple-system, BlinkMacSystemFont, 'Helvetica Neue', Arial, sans-serif",
  },
  consulting: {
    bg: "#FFFFFF",
    cardBg: "#F8FAFC",
    border: "#CBD5E1",
    title: "#0F2942",
    subtitle: "#475569",
    axis: "#334155",
    grid: "#E2E8F0",
    muted: "#94A3B8",
    primary: "#0F2942",
    series: ["#0F2942", "#0284C7", "#0D9488", "#D97706", "#64748B", "#1D4ED8"],
    fontHeading: "-apple-system, BlinkMacSystemFont, 'Helvetica Neue', Arial, sans-serif",
    fontBody: "-apple-system, BlinkMacSystemFont, 'Helvetica Neue', Arial, sans-serif",
  },
  academic: {
    bg: "#FFFFFF",
    cardBg: "#FFFFFF",
    border: "#D4D4D4",
    title: "#111111",
    subtitle: "#525252",
    axis: "#262626",
    grid: "#E5E5E5",
    muted: "#737373",
    primary: "#1E3A5F",
    series: ["#1E3A5F", "#8B2635", "#2E6F40", "#7C5E10", "#4A5568", "#6B46C1"],
    fontHeading: "Georgia, 'Times New Roman', Times, serif",
    fontBody: "Georgia, 'Times New Roman', Times, serif",
  },
  technical: {
    bg: "#FFFFFF",
    cardBg: "#F8FAFC",
    border: "#CBD5E1",
    title: "#0F172A",
    subtitle: "#475569",
    axis: "#334155",
    grid: "#E2E8F0",
    muted: "#64748B",
    primary: "#1D4ED8",
    series: ["#1D4ED8", "#0EA5E9", "#10B981", "#F59E0B", "#6366F1", "#EC4899"],
    fontHeading: "'SF Mono', Menlo, Consolas, monospace",
    fontBody: "-apple-system, BlinkMacSystemFont, 'Helvetica Neue', Arial, sans-serif",
  },
  minimalist: {
    bg: "#FFFFFF",
    cardBg: "#FFFFFF",
    border: "#E5E5E5",
    title: "#111111",
    subtitle: "#666666",
    axis: "#333333",
    grid: "#EFEFEF",
    muted: "#888888",
    primary: "#111111",
    series: ["#111111", "#555555", "#888888", "#2563EB", "#B45309", "#BBBBBB"],
    fontHeading: "'Helvetica Neue', Helvetica, Arial, sans-serif",
    fontBody: "'Helvetica Neue', Helvetica, Arial, sans-serif",
  },
  tufte: {
    bg: "#FFFFFF",
    cardBg: "#FFFFFF",
    border: "#D6D3C8",
    title: "#111111",
    subtitle: "#555555",
    axis: "#444444",
    grid: "#EAEAEA",
    muted: "#777777",
    primary: "#A62C2B",
    series: ["#A62C2B", "#355C7D", "#555555", "#8B6F47", "#2F6B57", "#7A4960"],
    fontHeading: "'EB Garamond', Georgia, 'Palatino Linotype', Palatino, serif",
    fontBody: "'EB Garamond', Georgia, 'Palatino Linotype', Palatino, serif",
  },
};

function escXml(s: string): string {
  return String(s ?? "")
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&apos;");
}

function truncateLabel(s: string, maxLen: number): string {
  const clean = String(s ?? "").replace(/\s+/g, " ").trim();
  if (clean.length <= maxLen) return clean;
  const budget = Math.max(1, maxLen - 1);
  let cutIdx = budget;
  if (clean[budget] && !/\s/.test(clean[budget])) {
    const lastSpace = clean.lastIndexOf(" ", budget);
    if (lastSpace > 0) cutIdx = lastSpace;
  }
  const head = clean.slice(0, cutIdx).replace(/[\s,;:(\[/\-–—&]+$/, "").trim();
  return `${head || clean.slice(0, budget).trimEnd()}…`;
}

function wrapLabelLines(s: string, maxCharsPerLine: number, maxLines = 2): string[] {
  const clean = String(s ?? "").replace(/\s+/g, " ").trim();
  if (!clean) return [""];
  if (clean.length <= maxCharsPerLine || maxLines <= 1) {
    return [truncateLabel(clean, maxCharsPerLine)];
  }
  const words = clean.split(" ");
  const lines: string[] = [];
  let current = "";
  for (let i = 0; i < words.length; i++) {
    const word = words[i];
    const candidate = current ? `${current} ${word}` : word;
    if (candidate.length <= maxCharsPerLine) {
      current = candidate;
    } else if (!current) {
      lines.push(truncateLabel(word, maxCharsPerLine));
      if (lines.length === maxLines) return lines;
    } else {
      lines.push(current);
      if (lines.length === maxLines - 1) {
        const rest = words.slice(i).join(" ");
        lines.push(truncateLabel(rest, maxCharsPerLine));
        return lines;
      }
      current = word;
    }
  }
  if (current) lines.push(truncateLabel(current, maxCharsPerLine));
  return lines.slice(0, maxLines);
}

function renderWrappedText(opts: {
  x: number;
  y: number;
  lines: string[];
  lineHeight: number;
  anchor: "start" | "middle" | "end";
  fontFamily: string;
  fontSize: number;
  fontWeight?: string | number;
  fill: string;
  verticalCenter?: boolean;
  haloBg?: string;
  haloWidth?: number;
}): string {
  const { x, y, lines, lineHeight, anchor, fontFamily, fontSize, fontWeight, fill, verticalCenter, haloBg, haloWidth } = opts;
  const weightAttr = fontWeight ? ` font-weight="${fontWeight}"` : "";
  const haloAttr = haloBg
    ? ` paint-order="stroke" stroke="${haloBg}" stroke-width="${haloWidth ?? 4.5}" stroke-linejoin="round"`
    : "";
  const startY = verticalCenter && lines.length > 1
    ? y - ((lines.length - 1) * lineHeight) / 2
    : y;
  if (lines.length <= 1) {
    return `<text x="${x.toFixed(1)}" y="${startY.toFixed(1)}" text-anchor="${anchor}" font-family="${escXml(fontFamily)}" font-size="${fontSize}"${weightAttr} fill="${fill}"${haloAttr}>${escXml(lines[0] || "")}</text>`;
  }
  const tspans = lines
    .map((line, idx) => `<tspan x="${x.toFixed(1)}" dy="${idx === 0 ? 0 : lineHeight}">${escXml(line)}</tspan>`)
    .join("");
  return `<text x="${x.toFixed(1)}" y="${startY.toFixed(1)}" text-anchor="${anchor}" font-family="${escXml(fontFamily)}" font-size="${fontSize}"${weightAttr} fill="${fill}"${haloAttr}>${tspans}</text>`;
}

function subtractivePalette(basePal: StylePalette, canvasBgHex?: string, brandKit?: BrandKit, style?: ReportStyle): StylePalette {
  const isTufte = style === "tufte";
  const ground = canvasBgHex && isValidHexColor(canvasBgHex)
    ? canvasBgHex
    : "#FFFFFF";
  const rawAccent = brandKit?.enabled && isValidHexColor(brandKit.primaryHex)
    ? brandKit.primaryHex
    : basePal.primary === "#111111" ? "#1D4ED8" : basePal.primary;
  const accent = ensureAccessibleColorOnBg(rawAccent, ground, 3.5);
  const rawSecond = brandKit?.enabled && isValidHexColor(brandKit.secondaryHex)
    ? brandKit.secondaryHex
    : (isTufte ? "#355C7D" : "#0F766E");
  const secondHue = ensureAccessibleColorOnBg(rawSecond, ground, 3.5);
  const font = isTufte
    ? basePal.fontBody
    : "-apple-system, BlinkMacSystemFont, 'Inter', 'Helvetica Neue', Arial, sans-serif";
  return {
    subtractive: true,
    tufte: isTufte,
    bg: ground,
    cardBg: ground,
    border: isTufte ? "#D6D3C8" : "#D8DCE0",
    title: "#111111",
    subtitle: isTufte ? "#555555" : "#575B5F",
    axis: isTufte ? "#444444" : "#575B5F",
    grid: isTufte ? "#EAEAEA" : "#E6E9ED",
    muted: isTufte ? "#777777" : "#767B82",
    primary: accent,
    // Restrained palette: focal accent first, neutral grays for supporting series, second hue only if multi-series demands it.
    series: isTufte
      ? [accent, "#555555", secondHue, "#8B6F47", "#444444", "#B8B2A3"]
      : [accent, "#6B7280", secondHue, "#9CA3AF", "#374151", "#CBD5E1"],
    fontHeading: font,
    fontBody: font,
  };
}

function subtractiveBarFill(p: ChartDataPoint, points: ChartDataPoint[], pal: StylePalette, isNegative: boolean): string {
  if (isNegative) return "#B91C1C";
  const hasExplicitHighlight = points.some(pt => pt.highlight);
  if (hasExplicitHighlight) {
    return p.highlight ? pal.primary : "#CBD5E1";
  }
  return pal.primary;
}

function tufteBarFocus(points: ChartDataPoint[]): { hasExplicit: boolean; autoFocusIdx: number } {
  const hasExplicit = points.some(pt => Boolean(pt.highlight));
  if (hasExplicit) return { hasExplicit: true, autoFocusIdx: -1 };
  let bestPosIdx = -1;
  let bestPosVal = -Infinity;
  points.forEach((pt, i) => {
    if (pt.value > 0 && pt.value > bestPosVal) {
      bestPosVal = pt.value;
      bestPosIdx = i;
    }
  });
  if (bestPosIdx >= 0) return { hasExplicit: false, autoFocusIdx: bestPosIdx };
  let bestNegIdx = 0;
  let bestNegMag = -1;
  points.forEach((pt, i) => {
    const mag = Math.abs(pt.value);
    if (mag > bestNegMag) {
      bestNegMag = mag;
      bestNegIdx = i;
    }
  });
  return { hasExplicit: false, autoFocusIdx: bestNegIdx };
}

function tufteBarStyle(
  p: ChartDataPoint,
  idx: number,
  points: ChartDataPoint[],
  pal: StylePalette,
  allNegative = false,
): { fill: string; isFocused: boolean } {
  const { hasExplicit, autoFocusIdx } = tufteBarFocus(points);
  const isFocused = hasExplicit ? Boolean(p.highlight) : idx === autoFocusIdx;
  if (p.value < 0) {
    if (allNegative) {
      return { fill: isFocused ? "#991B1B" : "#A8A69F", isFocused };
    }
    return { fill: "#991B1B", isFocused: true };
  }
  return { fill: isFocused ? pal.primary : "#A8A69F", isFocused };
}

function relaxVerticalLabels(
  items: Array<{ id: number; targetY: number }>,
  minY: number,
  maxY: number,
  minGap: number,
): Map<number, number> {
  const result = new Map<number, number>();
  if (!items.length) return result;
  const sorted = [...items].sort((a, b) => (a.targetY - b.targetY) || (a.id - b.id));
  const n = sorted.length;
  const avail = Math.max(0, maxY - minY);
  const gap = n > 1 ? Math.min(minGap, avail / (n - 1)) : 0;
  const ys = sorted.map(it => Math.max(minY, Math.min(maxY, it.targetY)));

  for (let iter = 0; iter < 30; iter++) {
    let moved = false;
    for (let i = 1; i < n; i++) {
      const diff = ys[i] - ys[i - 1];
      if (diff < gap - 1e-4) {
        const push = (gap - diff) / 2;
        ys[i - 1] -= push;
        ys[i] += push;
        moved = true;
      }
    }
    if (ys[0] < minY) {
      ys[0] = minY;
      moved = true;
    }
    if (ys[n - 1] > maxY) {
      ys[n - 1] = maxY;
      moved = true;
    }
    if (!moved) break;
  }

  // Final deterministic guarantee pass so adjacent labels always respect gap within [minY, maxY]
  ys[0] = Math.max(minY, Math.min(maxY, ys[0]));
  for (let i = 1; i < n; i++) {
    if (ys[i] < ys[i - 1] + gap) ys[i] = ys[i - 1] + gap;
  }
  if (ys[n - 1] > maxY) {
    ys[n - 1] = maxY;
    for (let i = n - 2; i >= 0; i--) {
      if (ys[i] > ys[i + 1] - gap) ys[i] = ys[i + 1] - gap;
    }
  }
  if (ys[0] < minY && n > 1) {
    const even = avail / (n - 1);
    for (let i = 0; i < n; i++) ys[i] = minY + i * even;
  }

  sorted.forEach((it, i) => result.set(it.id, ys[i]));
  return result;
}

function formatNumber(n: number, unit?: string, slide = false): string {
  if (!Number.isFinite(n)) return "0";
  if (slide && n < 0) return `-${formatNumber(-n, unit, true)}`;
  const abs = Math.abs(n);
  let numStr: string;
  if (abs >= 1_000_000_000) numStr = `${(n / 1_000_000_000).toFixed(1).replace(/\.0$/, "")}B`;
  else if (abs >= 1_000_000) numStr = `${(n / 1_000_000).toFixed(1).replace(/\.0$/, "")}M`;
  else if (abs >= 10_000) numStr = `${(n / 1_000).toFixed(1).replace(/\.0$/, "")}K`;
  else if (slide && abs > 0 && abs < 1) numStr = String(Number(n.toPrecision(3)));
  else if (Math.abs(n - Math.round(n)) < 0.005) numStr = String(Math.round(n));
  else numStr = n.toFixed(1).replace(/\.0$/, "");

  const u = (unit || "").trim();
  if (!u) return numStr;
  if (u === "$" || u === "€" || u === "£") return `${u}${numStr}`;
  if (u === "%" || u === "x") return `${numStr}${u}`;
  return `${numStr} ${u}`;
}

function niceUpperBound(maxVal: number): number {
  if (!Number.isFinite(maxVal) || maxVal <= 0) return 10;
  const exp = Math.floor(Math.log10(maxVal));
  const pow = Math.pow(10, exp);
  const frac = maxVal / pow;
  const steps = [1, 1.2, 1.5, 2, 2.5, 3, 4, 5, 6, 7.5, 8, 10];
  const nice = steps.find(s => frac <= s) ?? 10;
  return Number((nice * pow).toPrecision(10));
}

// Budget text for the sans-serif fonts in the SVG rasterizer, including wide capitals.
function labelWidth(text: string, size: number): number {
  let em = 0;
  for (const c of text) {
    if (/[ilI.,:;|!\s]/.test(c)) em += 0.36;
    else if (/[MW@%]|[^\u0000-\u024F]/.test(c)) em += 1;
    else if (/[A-Z]/.test(c)) em += 0.76;
    else em += 0.62;
  }
  return Math.ceil(em * size);
}

function fitLabelSize(labels: string[], width: number, preferred: number): number {
  const widest = Math.max(1, ...labels.map(s => labelWidth(s, 100) / 100));
  return Math.max(1, Math.min(preferred, Math.floor(width / widest)));
}

function slideChartPalette(pal: StylePalette, slide: NonNullable<ChartRenderOptions["slide"]>): StylePalette {
  const color = (hex: string, fallback: string, minRatio = 4.5) =>
    ensureAccessibleColorOnBg(isValidHexColor(hex) ? hex : fallback, pal.cardBg, minRatio);
  const ink = color(slide.inkHex, pal.title);
  const secondary = color(slide.mutedInkHex, pal.axis);
  const accent = color(slide.accentHex, pal.primary);
  const sans = "Arial, 'Liberation Sans', sans-serif";
  return {
    ...pal, slide: true, fontHeading: sans, fontBody: sans, title: ink, subtitle: secondary,
    axis: secondary, muted: secondary, primary: accent,
    series: [accent, ...[...pal.series.slice(1), "#287D96", "#A05536"].map(hex => color(hex, secondary, 3))],
  };
}

function slideChartLabels(spec: PublicationChartSpec, slideTitle: string, pal: StylePalette, width: number, height: number) {
  const normalize = (s: string) => s.toLowerCase().replace(/[^\p{L}\p{N}]+/gu, "");
  const seen = new Set([normalize(slideTitle), normalize(slideTitle.slice(0, 68))]);
  const header: string[] = [];
  let top = 0;
  for (const [text, size] of [[spec.title, 30], [spec.subtitle, 24]] as const) {
    if (!text || seen.has(normalize(text))) continue;
    seen.add(normalize(text));
    const lines = wrapLabelLines(text, Math.floor((width - 12) / (size * 0.6)), 2);
    const fontSize = fitLabelSize(lines, width - 12, size);
    header.push(renderWrappedText({
      x: 4, y: top + fontSize, anchor: "start", lines, lineHeight: fontSize + 4,
      fontFamily: pal.fontBody, fontSize, fontWeight: text === spec.title ? 700 : 400,
      fill: text === spec.title ? pal.title : pal.subtitle,
    }));
    top += lines.length * (fontSize + 4) + 6;
  }
  const source = spec.sourceNote ? wrapLabelLines(spec.sourceNote, Math.floor((width - 12) / 13.5), 2) : [];
  const footer = source.length ? renderWrappedText({
    x: 4, y: height - 8 - (source.length - 1) * 26, anchor: "start",
    lines: source, lineHeight: 26, fontFamily: pal.fontBody, fontSize: fitLabelSize(source, width - 12, 22), fill: pal.muted,
  }) : "";
  return { header, footer, top: top + 8, bottom: height - 8 - (source.length ? source.length * 26 + 12 : 0) };
}

export function renderPublicationChartSVG(
  spec: PublicationChartSpec,
  style: ReportStyle = "editorial",
  opts?: ChartRenderOptions,
): string {
  const basePal = REPORT_STYLE_PALETTES[style] || REPORT_STYLE_PALETTES.editorial;
  const bk = opts?.brandKit?.enabled ? opts.brandKit : undefined;
  const brandedSeries = bk && isValidHexColor(bk.primaryHex) && isValidHexColor(bk.secondaryHex)
    ? [bk.primaryHex, bk.secondaryHex, ...basePal.series.slice(2)]
    : basePal.series;
  const isTufte = style === "tufte";
  const reportPalette: StylePalette = {
    ...basePal,
    tufte: isTufte,
    ...(bk && isValidHexColor(bk.primaryHex) ? { primary: bk.primaryHex, series: brandedSeries } : {}),
    ...(opts?.canvasBgHex ? { bg: opts.canvasBgHex, cardBg: opts.canvasBgHex } : {}),
  };
  const slide = opts?.slide;
  const isSubtractive = Boolean(!slide && opts?.subtractive);
  const pal = slide
    ? slideChartPalette(reportPalette, slide)
    : isSubtractive
      ? subtractivePalette(basePal, opts?.canvasBgHex, opts?.brandKit, style)
      : reportPalette;
  const borderless = Boolean(slide || isSubtractive || isTufte || opts?.borderless);
  const showTopRule = !slide && !isSubtractive && !isTufte && (opts?.showTopRule ?? !borderless);
  const W = slide ? (slide.wide ? 1600 : 900) : isSubtractive ? 960 : 920;
  const H = slide ? 640 : isSubtractive ? 640 : 520;
  const title = truncateLabel(spec.title || "Quantitative Analysis", isSubtractive ? 78 : 66);
  const subtitle = !isSubtractive && spec.subtitle ? truncateLabel(spec.subtitle, 92) : "";
  const source = !isSubtractive && spec.sourceNote ? truncateLabel(spec.sourceNote, 106) : "";

  const headerLines: string[] = [
    borderless
      ? `<rect x="0" y="0" width="${W}" height="${H}" fill="${pal.cardBg}"/>`
      : `<rect x="0" y="0" width="${W}" height="${H}" rx="12" fill="${pal.cardBg}" stroke="${pal.border}" stroke-width="1.2"/>`,
  ];
  if (showTopRule) {
    headerLines.push(`<rect x="0" y="0" width="${W}" height="5" rx="2" fill="${pal.primary}"/>`);
  }
  const padX = isSubtractive ? 28 : borderless ? 20 : 32;
  const labels = slide && slideChartLabels(spec, slide.title, pal, W, H);
  if (labels) headerLines.push(...labels.header);
  else if (isSubtractive) {
    const titleLines = wrapLabelLines(title, 68, 2);
    headerLines.push(renderWrappedText({
      x: padX,
      y: 36,
      lines: titleLines,
      lineHeight: 28,
      anchor: "start",
      fontFamily: pal.fontHeading,
      fontSize: 22,
      fontWeight: 700,
      fill: pal.title,
    }));
  } else headerLines.push(
    `<text x="${padX}" y="${borderless ? 32 : 40}" font-family="${escXml(pal.fontHeading)}" font-size="24" font-weight="700" fill="${pal.title}">${escXml(title)}</text>`,
  );
  if (subtitle && !labels) {
    headerLines.push(
      `<text x="${padX}" y="${borderless ? 56 : 64}" font-family="${escXml(pal.fontBody)}" font-size="15.5" fill="${pal.subtitle}">${escXml(subtitle)}</text>`,
    );
  }
  const subTitleHeight = isSubtractive ? (wrapLabelLines(title, 68, 2).length > 1 ? 84 : 62) : 0;
  const plotTop = labels?.top ?? (isSubtractive ? subTitleHeight : subtitle ? (borderless ? 82 : 90) : (borderless ? 60 : 70));
  const plotBottom = labels?.bottom ?? (H - (isSubtractive ? 24 : source ? 48 : 26));

  let bodySvg = "";
  if (spec.kind === "timeline" && ((spec.milestones && spec.milestones.length >= 2) || (spec.points && spec.points.length >= 2))) {
    const milestones: ChartMilestone[] = spec.milestones && spec.milestones.length >= 2
      ? spec.milestones
      : (spec.points || []).map(p => ({
          date: formatNumber(p.value, spec.unit),
          label: p.label,
          highlight: p.highlight,
        }));
    bodySvg = renderTimelineChart(milestones, pal, W, plotTop, plotBottom, padX);
  } else if (spec.kind === "flow" && spec.nodes && spec.nodes.length >= 2) {
    bodySvg = renderFlowDiagram(spec.nodes, spec.edges || [], pal, W, plotTop, plotBottom, padX);
  } else if (spec.kind === "smallMultiples" && spec.panels && spec.panels.length >= 2) {
    bodySvg = renderSmallMultiplesChart(spec.panels, spec.unit, pal, W, plotTop, plotBottom, padX);
  } else if (spec.kind === "slopegraph" && (
    (spec.slopeItems && spec.slopeItems.length >= 2)
    || (spec.series && spec.series.filter(s => Array.isArray(s.values) && s.values.filter(Number.isFinite).length >= 2).length >= 2)
  )) {
    bodySvg = renderSlopegraphChart(spec, pal, W, plotTop, plotBottom, padX);
  } else if (spec.kind === "dotPlot" && (
    (spec.points && spec.points.length >= 2)
    || (spec.categories && spec.categories.length >= 2 && spec.series?.[0]?.values && spec.series[0].values.length >= 2)
  )) {
    const dotPts: ChartDataPoint[] = (spec.points && spec.points.length >= 2)
      ? spec.points
      : (spec.categories || []).map((label, idx) => ({
          label,
          value: Number(spec.series?.[0]?.values?.[idx] ?? 0),
        }));
    bodySvg = renderDotPlotChart(dotPts, spec.unit, pal, W, plotTop, plotBottom);
  } else if (spec.kind === "line" && spec.series && spec.series.length > 0 && spec.categories && spec.categories.length >= 2) {
    bodySvg = renderLineChart(spec.categories, spec.series, spec.unit, pal, W, plotTop, plotBottom);
  } else if (spec.kind === "donut" && spec.points && spec.points.length >= 2) {
    if (isTufte && !slide) {
      const posPts = spec.points
        .filter(p => Number.isFinite(p.value) && p.value > 0)
        .sort((a, b) => b.value - a.value);
      bodySvg = renderDotPlotChart(posPts, spec.unit, pal, W, plotTop, plotBottom, { showSharePct: true });
    } else {
      bodySvg = renderDonutChart(spec.points, spec.unit, pal, W, plotTop, plotBottom);
    }
  } else if (spec.kind === "waterfall" && spec.points && spec.points.length >= 2) {
    bodySvg = renderWaterfallChart(spec.points, spec.unit, pal, W, plotTop, plotBottom);
  } else if (spec.kind === "horizontalBar" && spec.points && spec.points.length > 0) {
    bodySvg = renderHorizontalBarChart(spec.points, spec.unit, pal, W, plotTop, plotBottom, spec.benchmark);
  } else {
    const pts = (spec.points && spec.points.length > 0)
      ? spec.points
      : (spec.categories || []).map((label, idx) => ({
          label,
          value: Number(spec.series?.[0]?.values?.[idx] ?? 0),
        }));
    const sliced = pts.slice(0, 10);
    const maxLabelLen = Math.max(0, ...sliced.map(p => String(p.label || "").trim().length));
    // Auto-promote vertical bar charts with long category/model names to horizontal bars
    // so multi-word labels (e.g., "Gemini 3.8 Flash (Cached)") remain 100% legible without truncation.
    const shouldPromoteHorizontal = sliced.length <= 8 && (
      maxLabelLen > 18 || (sliced.length >= 5 && maxLabelLen > 13)
      || (slide && sliced.some(p => labelWidth(p.label, 24) > W / sliced.length - 10 ||
        labelWidth(formatNumber(p.value, spec.unit, true), 26) > W / sliced.length - 10))
    );
    bodySvg = shouldPromoteHorizontal
      ? renderHorizontalBarChart(sliced, spec.unit, pal, W, plotTop, plotBottom, spec.benchmark)
      : renderVerticalBarChart(sliced, spec.unit, pal, W, plotTop, plotBottom);
  }

  const footerSvg = labels ? labels.footer : source
    ? `<line x1="${padX}" y1="${H - 32}" x2="${W - padX}" y2="${H - 32}" stroke="${pal.grid}" stroke-width="1"/>
       <text x="${padX}" y="${H - 13}" font-family="${escXml(pal.fontBody)}" font-size="12.5" fill="${pal.muted}">${escXml(source)}</text>`
    : "";

  const svgStyleAttr = (isSubtractive || isTufte) ? ` style="font-variant-numeric: tabular-nums;"` : "";
  return [
    `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ${W} ${H}" width="${W}" height="${H}" role="img" aria-label="${escXml(title)}"${svgStyleAttr}>`,
    ...headerLines,
    bodySvg,
    footerSvg,
    `</svg>`,
  ].join("\n");
}

// Stored report charts predate the slide renderer and retain only SVG, not the
// source data. Edit our own SVG vocabulary before rasterizing the slide copy.
// Keep the chart's palette, axes, connectors, labels and data positions intact.
export function reportChartForSlide(svg: string): string {
  return svg
    .replace(/<rect x="0" y="0" width="920" height="5"[^>]*\/>/, "")
    .replace(/<line x1="32" y1="488" x2="888" y2="488"[^>]*\/>/, "")
    .replace(/<rect\b[^>]*\/>/g, rect => {
      const square = rect.replace(/\sr[xy]="[^"]*"/g, "");
      return square.startsWith('<rect x="0" y="0" width="920" height="520"')
        ? square.replace(/\sstroke(?:-width)?="[^"]*"/g, "")
        : square;
    });
}

interface BarSegment {
  label: string;
  startVal: number;
  endVal: number;
  rawVal: number;
  isTotal: boolean;
}

// Both a column and a waterfall step are intervals on one shared, zero-based scale.
function renderSlideColumns(
  segments: BarSegment[], unit: string | undefined, pal: StylePalette, width: number,
  top: number, bottom: number, bars?: ChartDataPoint[],
): string {
  const slot = width / segments.length;
  const barW = Math.min(190, slot * 0.64);
  const low = Math.min(0, ...segments.map(s => s.endVal));
  const high = Math.max(0, ...segments.map(s => s.endVal));
  const values = segments.map(s => `${!s.isTotal && s.rawVal >= 0 ? "+" : ""}${formatNumber(s.rawVal, unit, true)}`);
  const valueSize = fitLabelSize(values, slot - 8, 30);
  const labelSize = Math.min(26, Math.floor(slot / 5));
  const names = segments.map(s => wrapLabelLines(s.label, Math.floor((slot - 8) / (labelSize * 0.62)), 3));
  const fontSize = fitLabelSize(names.flat(), slot - 8, labelSize);
  const labelY = bottom - 6 - (Math.max(...names.map(n => n.length)) - 1) * (fontSize + 4);
  const base = labelY - fontSize - 12;
  const plotH = base - top - valueSize - 12;
  const yOf = (n: number) => base - ((n - low) / (high - low || 1)) * plotH;
  const out: string[] = [];
  if (low < 0 && high > 0) {
    out.push(`<line x1="0" y1="${yOf(0)}" x2="${width}" y2="${yOf(0)}" stroke="${pal.axis}" stroke-width="2"/>`);
  }
  segments.forEach((s, i) => {
    const x = slot * (i + 0.5);
    const y = Math.min(yOf(s.startVal), yOf(s.endVal));
    const h = Math.abs(yOf(s.startVal) - yOf(s.endVal));
    const fill = bars ? slideBarColor(bars[i], bars, pal) : s.isTotal ? pal.primary :
      ensureAccessibleColorOnBg(s.rawVal < 0 ? "#B64330" : "#087470", pal.cardBg, 3);
    if (!bars && i > 0) {
      const prev = yOf(segments[i - 1].endVal);
      out.push(`<line x1="${x - slot + barW / 2}" y1="${prev}" x2="${x - barW / 2}" y2="${prev}" stroke="${pal.muted}" stroke-width="1.5" stroke-dasharray="4,3"/>`);
    }
    out.push(`<rect x="${x - barW / 2}" y="${y}" width="${barW}" height="${h}" fill="${fill}"/>`);
    out.push(renderWrappedText({
      x, y: y - 10, lines: [values[i]], fontFamily: pal.fontBody, fontSize: valueSize, lineHeight: valueSize,
      anchor: "middle", fontWeight: 700, fill: pal.title,
    }));
    out.push(renderWrappedText({
      x, y: labelY, lines: names[i], fontFamily: pal.fontBody, fontSize, lineHeight: fontSize + 4,
      anchor: "middle", fill: pal.title,
    }));
  });
  return out.join("\n");
}

function renderVerticalBarChart(
  points: ChartDataPoint[],
  unit: string | undefined,
  pal: StylePalette,
  W: number,
  top: number,
  bottom: number,
): string {
  const safePts = points.filter(p => Number.isFinite(p.value)).slice(0, 10);
  if (!safePts.length) return "";
  if (pal.slide) return renderSlideColumns(safePts.map(p => ({
    label: p.label, startVal: 0, endVal: p.value, rawVal: p.value, isTotal: true,
  })), unit, pal, W, top, bottom, safePts);

  if (pal.tufte) {
    const left = 36;
    const right = W - 36;
    const chartW = right - left;
    const rawMax = Math.max(...safePts.map(p => p.value), 0);
    const rawMin = Math.min(...safePts.map(p => p.value), 0);
    const hasNeg = rawMin < 0;
    const allNeg = hasNeg && rawMax <= 0;
    const maxVal = rawMax > 0 ? niceUpperBound(rawMax * 1.08) : 0;
    const minVal = hasNeg ? -niceUpperBound(Math.abs(rawMin) * 1.08) : 0;
    const span = Math.max(1e-6, maxVal - minVal);
    const bottomLabelPad = hasNeg ? 62 : 52;
    const chartH = Math.max(120, bottom - top - bottomLabelPad);
    const yOf = (v: number) => top + chartH * (1 - (v - minVal) / span);
    const zeroY = yOf(0);
    const slotW = chartW / safePts.length;
    const barW = Math.min(82, Math.max(28, slotW * 0.56));
    const maxCharsPerLine = Math.max(10, Math.min(18, Math.floor((slotW - 10) / 8.2)));
    const out: string[] = [];

    const bars = safePts.map((p, idx) => {
      const v = p.value;
      const yVal = yOf(v);
      const yTop = Math.min(zeroY, yVal);
      const yBot = Math.max(zeroY, yVal);
      const h = Math.max(3, yBot - yTop);
      const x = left + idx * slotW + (slotW - barW) / 2;
      const styleInfo = tufteBarStyle(p, idx, safePts, pal, allNeg);
      return { p, v, x, yTop, yBot, h, ...styleInfo };
    });

    // 1. Crisp square-cornered gray-first bars with selective crimson highlight
    for (const b of bars) {
      out.push(`<rect x="${b.x.toFixed(1)}" y="${b.yTop.toFixed(1)}" width="${barW.toFixed(1)}" height="${b.h.toFixed(1)}" rx="0" fill="${b.fill}"/>`);
    }

    // 2. Tufte signature subtle white hairline reference ticks slicing across bars at 25%, 50%, 75%
    const refBound = maxVal > 0 ? maxVal : minVal;
    if (Math.abs(refBound) > 1e-6) {
      const pureWhiteGround = pal.cardBg.toUpperCase() === "#FFFFFF";
      for (const frac of [0.25, 0.5, 0.75]) {
        const wy = yOf(refBound * frac);
        if (pureWhiteGround) {
          out.push(`<line x1="${left}" y1="${wy.toFixed(1)}" x2="${right}" y2="${wy.toFixed(1)}" stroke="#FFFFFF" stroke-width="1.5"/>`);
        } else {
          for (const b of bars) {
            if (wy > b.yTop + 1 && wy < b.yBot - 1) {
              out.push(`<line x1="${b.x.toFixed(1)}" y1="${wy.toFixed(1)}" x2="${(b.x + barW).toFixed(1)}" y2="${wy.toFixed(1)}" stroke="#FFFFFF" stroke-width="1.5"/>`);
            }
          }
        }
      }
    }

    // 3. Delicate zero baseline (no background gridlines, no redundant left y-axis numbers)
    out.push(`<line x1="${left}" y1="${zeroY.toFixed(1)}" x2="${right}" y2="${zeroY.toFixed(1)}" stroke="#111111" stroke-width="1"/>`);

    // 4. Direct value labels + wrapped category labels
    for (const b of bars) {
      const labelY = b.v < 0
        ? Math.min(top + chartH + 15, b.yBot + 17)
        : Math.max(top + 15, b.yTop - 8);
      const valFill = b.v < 0 ? "#991B1B" : (b.isFocused ? pal.title : pal.axis);
      out.push(`<text x="${(b.x + barW / 2).toFixed(1)}" y="${labelY.toFixed(1)}" text-anchor="middle" font-family="${escXml(pal.fontBody)}" font-size="15.5" font-weight="${b.isFocused ? 700 : 500}" fill="${valFill}">${escXml(formatNumber(b.v, unit))}</text>`);
      const wrapped = wrapLabelLines(b.p.label, maxCharsPerLine, 2);
      out.push(renderWrappedText({
        x: b.x + barW / 2,
        y: top + chartH + (hasNeg ? 32 : 22),
        lines: wrapped,
        lineHeight: 16.5,
        anchor: "middle",
        fontFamily: pal.fontBody,
        fontSize: 14,
        fontWeight: b.isFocused ? 700 : 500,
        fill: b.isFocused ? pal.title : pal.axis,
      }));
    }

    return out.join("\n");
  }

  const left = 96;
  const right = W - 28;
  const chartW = right - left;
  const rawMax = Math.max(...safePts.map(p => p.value), 0);
  const rawMin = Math.min(...safePts.map(p => p.value), 0);
  const hasNeg = rawMin < 0;
  const maxVal = rawMax > 0 ? niceUpperBound(rawMax * 1.08) : 0;
  const minVal = hasNeg ? -niceUpperBound(Math.abs(rawMin) * 1.08) : 0;
  const span = Math.max(1e-6, maxVal - minVal);
  const bottomLabelPad = hasNeg ? 62 : 54;
  const chartH = Math.max(120, bottom - top - bottomLabelPad);
  const yOf = (v: number) => top + chartH * (1 - (v - minVal) / span);
  const zeroY = yOf(0);
  const out: string[] = [];

  for (let i = 0; i <= 4; i++) {
    const frac = i / 4;
    const val = minVal + span * frac;
    const y = yOf(val);
    out.push(`<line x1="${left}" y1="${y.toFixed(1)}" x2="${right}" y2="${y.toFixed(1)}" stroke="${pal.grid}" stroke-width="1"/>`);
    out.push(`<text x="${left - 12}" y="${(y + 5).toFixed(1)}" text-anchor="end" font-family="${escXml(pal.fontBody)}" font-size="14" fill="${pal.axis}">${escXml(formatNumber(val, unit))}</text>`);
  }
  out.push(`<line x1="${left}" y1="${zeroY.toFixed(1)}" x2="${right}" y2="${zeroY.toFixed(1)}" stroke="${pal.axis}" stroke-width="1.5"/>`);

  const slotW = chartW / safePts.length;
  const barW = Math.min(80, Math.max(28, slotW * 0.56));
  const maxCharsPerLine = Math.max(10, Math.min(18, Math.floor((slotW - 10) / 8.2)));

  safePts.forEach((p, idx) => {
    const v = p.value;
    const yVal = yOf(v);
    const yTop = Math.min(zeroY, yVal);
    const yBot = Math.max(zeroY, yVal);
    const h = Math.max(3, yBot - yTop);
    const x = left + idx * slotW + (slotW - barW) / 2;
    const fill = pal.subtractive
      ? subtractiveBarFill(p, safePts, pal, v < 0)
      : (v < 0 ? "#DC2626" : p.highlight ? pal.series[0] : pal.series[idx % pal.series.length]);
    const barRx = pal.subtractive ? 2 : 6;
    out.push(`<rect x="${x.toFixed(1)}" y="${yTop.toFixed(1)}" width="${barW.toFixed(1)}" height="${h.toFixed(1)}" rx="${barRx}" fill="${fill}"${pal.subtractive ? "" : ' opacity="0.93"'}/>`);
    const labelY = v < 0
      ? Math.min(top + chartH + 15, yBot + 17)
      : Math.max(top + 15, yTop - 8);
    const valHalo = pal.subtractive ? ` paint-order="stroke" stroke="${pal.bg}" stroke-width="4.5" stroke-linejoin="round"` : "";
    const valFill = v < 0 ? "#B91C1C" : (pal.subtractive && safePts.some(pt => pt.highlight) && !p.highlight ? pal.axis : pal.title);
    out.push(`<text x="${(x + barW / 2).toFixed(1)}" y="${labelY.toFixed(1)}" text-anchor="middle" font-family="${escXml(pal.fontBody)}" font-size="15.5" font-weight="${pal.subtractive && safePts.some(pt => pt.highlight) && !p.highlight ? 600 : 700}" fill="${valFill}"${valHalo}>${escXml(formatNumber(v, unit))}</text>`);
    const wrapped = wrapLabelLines(p.label, maxCharsPerLine, 2);
    out.push(renderWrappedText({
      x: x + barW / 2,
      y: top + chartH + (hasNeg ? 32 : 22),
      lines: wrapped,
      lineHeight: 16.5,
      anchor: "middle",
      fontFamily: pal.fontBody,
      fontSize: 14,
      fontWeight: 600,
      fill: pal.axis,
    }));
  });

  return out.join("\n");
}

// A single series needs one color. Only an explicit highlight singles out a category.
function slideBarColor(p: ChartDataPoint, points: ChartDataPoint[], pal: StylePalette): string {
  return p.highlight || !points.some(pt => pt.highlight) ? pal.primary : pal.muted;
}

// Direct labels replace the grid and redundant tick scale. The values share a fixed
// right edge so even a very short bar has the same room for its number and unit.
function renderSlideRows(
  points: ChartDataPoint[], unit: string | undefined, pal: StylePalette,
  width: number, top: number, bottom: number,
  benchmark?: PublicationChartSpec["benchmark"],
): string {
  const reference = benchmark && Number.isFinite(benchmark.value) && typeof benchmark.label === "string"
    && benchmark.label.trim() ? benchmark : undefined;
  // A dedicated label row keeps the reference clear of the heading and first bar.
  const rowTop = top + (reference ? 44 : 0);
  const rowH = (bottom - rowTop) / points.length;
  const barH = Math.min(60, rowH * 0.46);
  const values = points.map(p => formatNumber(p.value, unit, true));
  const valueSize = fitLabelSize(values, width * 0.29, 30);
  const right = width - Math.max(...values.map(v => labelWidth(v, valueSize))) - 28;
  const labelSize = Math.min(28, Math.floor(rowH * 0.4));
  const labelBudget = Math.min(width * 0.39, right * 0.52);
  const names = points.map(p => labelWidth(p.label, labelSize) <= labelBudget
    ? [p.label] : wrapLabelLines(p.label, Math.floor(labelBudget / (labelSize * 0.61)), 2));
  const fontSize = fitLabelSize(names.flat(), labelBudget, labelSize);
  const left = Math.max(...names.flat().map(s => labelWidth(s, fontSize))) + 26;
  const low = Math.min(0, reference?.value ?? 0, ...points.map(p => p.value));
  const high = Math.max(0, reference?.value ?? 0, ...points.map(p => p.value));
  const xOf = (n: number) => left + ((n - low) / (high - low || 1)) * (right - left);
  const origin = xOf(0);
  const out: string[] = [];
  if (low < 0 && high > 0 && reference?.value !== 0) {
    out.push(`<line x1="${origin}" y1="${rowTop}" x2="${origin}" y2="${bottom}" stroke="${pal.axis}" stroke-width="2"/>`);
  }
  points.forEach((p, i) => {
    const cy = rowTop + rowH * (i + 0.5);
    const x = xOf(p.value);
    out.push(renderWrappedText({
      x: 4, y: cy + fontSize * 0.34, lines: names[i], verticalCenter: true, lineHeight: fontSize * 1.12,
      fontFamily: pal.fontBody, fontSize, fontWeight: p.highlight ? 700 : 400, anchor: "start", fill: pal.title,
    }));
    out.push(`<rect x="${Math.min(x, origin).toFixed(1)}" y="${(cy - barH / 2).toFixed(1)}" width="${Math.abs(x - origin).toFixed(1)}" height="${barH.toFixed(1)}" fill="${slideBarColor(p, points, pal)}"/>`);
    out.push(renderWrappedText({
      x: width - 4, y: cy + valueSize * 0.34, lines: [values[i]], lineHeight: valueSize,
      fontFamily: pal.fontBody, fontSize: valueSize, fontWeight: 700, anchor: "end", fill: pal.title,
    }));
  });
  if (reference) {
    const x = xOf(reference.value);
    const text = `${reference.label.trim()} ${formatNumber(reference.value, unit, true)}`;
    const size = fitLabelSize([text], width - 24, 27);
    const inset = labelWidth(text, size) / 2 + 10;
    out.push(renderWrappedText({
      x: Math.max(inset, Math.min(width - inset, x)), y: top + 27, lines: [text], lineHeight: size,
      fontFamily: pal.fontBody, fontSize: size, fontWeight: 700, anchor: "middle", fill: pal.title,
    }));
    // Knock out a narrow channel so the marker remains visible even on a dark bar.
    const marker = `x1="${x.toFixed(1)}" x2="${x.toFixed(1)}" y1="${rowTop - 4}" y2="${(bottom - (rowH - barH) / 4).toFixed(1)}"`;
    out.push(`<line ${marker} stroke="${pal.cardBg}" stroke-width="6"/>`);
    out.push(`<line ${marker} stroke="${pal.title}" stroke-width="2.5"/>`);
  }
  return out.join("\n");
}

function renderHorizontalBarChart(
  points: ChartDataPoint[],
  unit: string | undefined,
  pal: StylePalette,
  W: number,
  top: number,
  bottom: number,
  benchmark?: PublicationChartSpec["benchmark"],
): string {
  const safePts = points.filter(p => Number.isFinite(p.value)).slice(0, 8);
  if (!safePts.length) return "";
  if (pal.slide) return renderSlideRows(safePts, unit, pal, W, top, bottom, benchmark);
  const longest = Math.max(...safePts.map(p => String(p.label || "").trim().length), 10);
  const left = Math.min(300, Math.max(190, Math.round(longest * 8.6 + 34)));
  const right = W - 112;
  const chartW = Math.max(200, right - left);
  const chartH = Math.max(140, bottom - top - (pal.tufte ? 8 : 28));
  const rowH = chartH / safePts.length;
  const barH = Math.min(42, Math.max(20, rowH * 0.58));
  const maxCharsPerLine = Math.max(16, Math.floor((left - 24) / 8.5));

  const maxPos = Math.max(...safePts.map(p => p.value), 0);
  const minNeg = Math.min(...safePts.map(p => p.value), 0);
  const allNegative = minNeg < 0 && maxPos <= 0;
  const mixedSigned = minNeg < 0 && maxPos > 0;
  const out: string[] = [];

  if (mixedSigned) {
    // True diverging horizontal bars around a centered/proportional zero spine
    const negPad = 74;
    const plotLeft = left + negPad;
    const plotW = Math.max(160, right - plotLeft);
    const maxVal = niceUpperBound(maxPos * 1.08);
    const minVal = -niceUpperBound(Math.abs(minNeg) * 1.08);
    const span = Math.max(1e-6, maxVal - minVal);
    const xOf = (v: number) => plotLeft + ((v - minVal) / span) * plotW;
    const zeroX = xOf(0);

    if (!pal.tufte) {
      for (let i = 0; i <= 4; i++) {
        const val = minVal + span * (i / 4);
        const x = xOf(val);
        out.push(`<line x1="${x.toFixed(1)}" y1="${top}" x2="${x.toFixed(1)}" y2="${(top + chartH).toFixed(1)}" stroke="${pal.grid}" stroke-width="1"/>`);
        out.push(`<text x="${x.toFixed(1)}" y="${(top + chartH + 20).toFixed(1)}" text-anchor="middle" font-family="${escXml(pal.fontBody)}" font-size="13.5" fill="${pal.muted}">${escXml(formatNumber(val, unit))}</text>`);
      }
      out.push(`<line x1="${zeroX.toFixed(1)}" y1="${top}" x2="${zeroX.toFixed(1)}" y2="${(top + chartH).toFixed(1)}" stroke="${pal.axis}" stroke-width="1.5"/>`);
    } else {
      out.push(`<line x1="${zeroX.toFixed(1)}" y1="${top}" x2="${zeroX.toFixed(1)}" y2="${(top + chartH).toFixed(1)}" stroke="#111111" stroke-width="1"/>`);
    }

    safePts.forEach((p, idx) => {
      const y = top + idx * rowH + (rowH - barH) / 2;
      const wrapped = wrapLabelLines(p.label, maxCharsPerLine, 2);
      const tStyle = pal.tufte ? tufteBarStyle(p, idx, safePts, pal, false) : undefined;
      out.push(renderWrappedText({
        x: left - 12,
        y: y + barH / 2 + 5,
        lines: wrapped,
        lineHeight: 17,
        anchor: "end",
        fontFamily: pal.fontBody,
        fontSize: 15,
        fontWeight: tStyle ? (tStyle.isFocused ? 700 : 500) : 600,
        fill: tStyle && !tStyle.isFocused ? pal.axis : pal.title,
        verticalCenter: true,
      }));
      const xVal = xOf(p.value);
      const bx = Math.min(zeroX, xVal);
      const bw = Math.max(4, Math.abs(xVal - zeroX));
      const fill = tStyle
        ? tStyle.fill
        : pal.subtractive
          ? subtractiveBarFill(p, safePts, pal, p.value < 0)
          : (p.value < 0 ? "#DC2626" : p.highlight ? pal.series[0] : pal.series[idx % pal.series.length]);
      const barRx = pal.tufte ? 1 : (pal.subtractive ? 2 : 6);
      out.push(`<rect x="${bx.toFixed(1)}" y="${y.toFixed(1)}" width="${bw.toFixed(1)}" height="${barH.toFixed(1)}" rx="${barRx}" fill="${fill}"${(pal.subtractive || pal.tufte) ? "" : ' opacity="0.93"'}/>`);
      const labelX = p.value < 0 ? bx - 8 : bx + bw + 8;
      const anchor = p.value < 0 ? "end" : "start";
      const valHalo = pal.subtractive && !pal.tufte ? ` paint-order="stroke" stroke="${pal.bg}" stroke-width="4.5" stroke-linejoin="round"` : "";
      const valFill = p.value < 0 ? (pal.tufte ? "#991B1B" : "#B91C1C") : (tStyle && !tStyle.isFocused ? pal.axis : pal.title);
      out.push(`<text x="${labelX.toFixed(1)}" y="${(y + barH / 2 + 5).toFixed(1)}" text-anchor="${anchor}" font-family="${escXml(pal.fontBody)}" font-size="15" font-weight="${tStyle && !tStyle.isFocused ? 500 : 700}" fill="${valFill}"${valHalo}>${escXml(formatNumber(p.value, unit))}</text>`);
    });
    return out.join("\n");
  }

  // Uniform-sign horizontal bars (either all >= 0 OR all <= 0 contraction/loss magnitude)
  const maxMag = niceUpperBound(
    Math.max(...safePts.map(p => Math.abs(p.value)), 1) * 1.06,
  );
  const lossRamp = ["#B91C1C", "#DC2626", "#EA580C", "#D97706", "#991B1B", "#C2410C"];

  if (!pal.tufte) {
    for (let i = 0; i <= 4; i++) {
      const frac = i / 4;
      const x = left + chartW * frac;
      const tickVal = allNegative ? -maxMag * frac : maxMag * frac;
      out.push(`<line x1="${x.toFixed(1)}" y1="${top}" x2="${x.toFixed(1)}" y2="${(top + chartH).toFixed(1)}" stroke="${pal.grid}" stroke-width="1"/>`);
      out.push(`<text x="${x.toFixed(1)}" y="${(top + chartH + 20).toFixed(1)}" text-anchor="middle" font-family="${escXml(pal.fontBody)}" font-size="13.5" fill="${pal.muted}">${escXml(formatNumber(tickVal, unit))}</text>`);
    }
    out.push(`<line x1="${left}" y1="${top}" x2="${left}" y2="${(top + chartH).toFixed(1)}" stroke="${pal.axis}" stroke-width="1.3"/>`);
  } else {
    out.push(`<line x1="${left}" y1="${top}" x2="${left}" y2="${(top + chartH).toFixed(1)}" stroke="#111111" stroke-width="1"/>`);
  }

  safePts.forEach((p, idx) => {
    const mag = Math.abs(p.value);
    const w = (mag / maxMag) * chartW;
    const y = top + idx * rowH + (rowH - barH) / 2;
    const tStyle = pal.tufte ? tufteBarStyle(p, idx, safePts, pal, allNegative) : undefined;
    const fill = tStyle
      ? tStyle.fill
      : pal.subtractive
        ? (allNegative ? (p.highlight ? "#991B1B" : "#CBD5E1") : subtractiveBarFill(p, safePts, pal, false))
        : allNegative
          ? (p.highlight ? "#991B1B" : lossRamp[idx % lossRamp.length])
          : (p.highlight ? pal.series[0] : pal.series[idx % pal.series.length]);
    const wrapped = wrapLabelLines(p.label, maxCharsPerLine, 2);
    out.push(renderWrappedText({
      x: left - 14,
      y: y + barH / 2 + 5,
      lines: wrapped,
      lineHeight: 17,
      anchor: "end",
      fontFamily: pal.fontBody,
      fontSize: 15,
      fontWeight: tStyle
        ? (tStyle.isFocused ? 700 : 500)
        : (pal.subtractive && safePts.some(pt => pt.highlight) ? (p.highlight ? 700 : 500) : 600),
      fill: tStyle
        ? (tStyle.isFocused ? pal.title : pal.axis)
        : (pal.subtractive && safePts.some(pt => pt.highlight) && !p.highlight ? pal.axis : pal.title),
      verticalCenter: true,
    }));
    const barRx = pal.tufte ? 1 : (pal.subtractive ? 2 : 6);
    out.push(`<rect x="${left}" y="${y.toFixed(1)}" width="${Math.max(4, w).toFixed(1)}" height="${barH.toFixed(1)}" rx="${barRx}" fill="${fill}"${(pal.subtractive || pal.tufte) ? "" : ' opacity="0.93"'}/>`);
    const valHalo = pal.subtractive && !pal.tufte ? ` paint-order="stroke" stroke="${pal.bg}" stroke-width="4.5" stroke-linejoin="round"` : "";
    const valFill = allNegative
      ? "#991B1B"
      : tStyle
        ? (tStyle.isFocused ? pal.title : pal.axis)
        : (pal.subtractive && safePts.some(pt => pt.highlight) && !p.highlight ? pal.axis : pal.title);
    out.push(`<text x="${(left + Math.max(4, w) + 10).toFixed(1)}" y="${(y + barH / 2 + 5.5).toFixed(1)}" text-anchor="start" font-family="${escXml(pal.fontBody)}" font-size="15.5" font-weight="${tStyle ? (tStyle.isFocused ? 700 : 500) : (pal.subtractive && safePts.some(pt => pt.highlight) && !p.highlight ? 600 : 700)}" fill="${valFill}"${valHalo}>${escXml(formatNumber(p.value, unit))}</text>`);
  });

  return out.join("\n");
}

function renderLineChart(
  categories: string[],
  series: ChartSeries[],
  unit: string | undefined,
  pal: StylePalette,
  W: number,
  top: number,
  bottom: number,
): string {
  const safeCats = categories.slice(0, 12);
  const safeSeries = series.slice(0, 4);
  const allVals = safeSeries.flatMap(s => s.values.slice(0, safeCats.length)).filter(Number.isFinite);
  if (safeCats.length < 2 || !allVals.length) return "";

  if (pal.tufte && !pal.slide) {
    const dataMax = Math.max(...allVals);
    const dataMin = Math.min(...allVals);
    const maxVal = dataMax > 0 ? niceUpperBound(dataMax * 1.06) : (dataMin < 0 ? 0 : 1);
    const minVal = dataMin < 0 ? -niceUpperBound(Math.abs(dataMin) * 1.08) : 0;
    const span = Math.max(1e-6, maxVal - minVal);

    // Rule 1: Zero top legend box (legendH = 0), clean right margin for direct collision-relaxed labels
    const legendH = 0;
    const plotTop = top + legendH + 14;
    const chartH = Math.max(130, bottom - plotTop - 36);
    const minLbl = formatNumber(dataMin, unit);
    const maxLbl = formatNumber(dataMax, unit);
    const left = Math.max(76, Math.min(116, Math.max(labelWidth(minLbl, 13), labelWidth(maxLbl, 13)) + 28));
    const right = W - 188;
    const chartW = Math.max(160, right - left);
    const yOf = (v: number) => plotTop + chartH * (1 - (v - minVal) / span);
    const out: string[] = [];

    // Tufte Range-Frame Y-Axis spanning strictly from yOf(dataMin) to yOf(dataMax)
    const axisX = left - 10;
    const yMax = yOf(dataMax);
    const yMin = yOf(dataMin);
    out.push(`<line x1="${axisX.toFixed(1)}" y1="${yMax.toFixed(1)}" x2="${axisX.toFixed(1)}" y2="${yMin.toFixed(1)}" stroke="${pal.axis}" stroke-width="1"/>`);
    out.push(`<line x1="${(axisX - 5).toFixed(1)}" y1="${yMax.toFixed(1)}" x2="${axisX.toFixed(1)}" y2="${yMax.toFixed(1)}" stroke="${pal.axis}" stroke-width="1"/>`);
    out.push(`<text x="${(axisX - 9).toFixed(1)}" y="${(yMax + 4.5).toFixed(1)}" text-anchor="end" font-family="${escXml(pal.fontBody)}" font-size="13" fill="${pal.axis}">${escXml(maxLbl)}</text>`);
    if (Math.abs(yMin - yMax) >= 16) {
      out.push(`<line x1="${(axisX - 5).toFixed(1)}" y1="${yMin.toFixed(1)}" x2="${axisX.toFixed(1)}" y2="${yMin.toFixed(1)}" stroke="${pal.axis}" stroke-width="1"/>`);
      out.push(`<text x="${(axisX - 9).toFixed(1)}" y="${(yMin + 4.5).toFixed(1)}" text-anchor="end" font-family="${escXml(pal.fontBody)}" font-size="13" fill="${pal.axis}">${escXml(minLbl)}</text>`);
    }

    // Quiet horizontal baseline spanning from first x-coordinate to last x-coordinate
    const baseY = plotTop + chartH;
    out.push(`<line x1="${left.toFixed(1)}" y1="${baseY.toFixed(1)}" x2="${right.toFixed(1)}" y2="${baseY.toFixed(1)}" stroke="${pal.border}" stroke-width="1"/>`);
    if (minVal < 0 && maxVal > 0) {
      const zeroY = yOf(0);
      out.push(`<line x1="${left.toFixed(1)}" y1="${zeroY.toFixed(1)}" x2="${right.toFixed(1)}" y2="${zeroY.toFixed(1)}" stroke="${pal.border}" stroke-width="0.9" stroke-dasharray="2 3"/>`);
    }

    safeCats.forEach((cat, idx) => {
      const x = left + (chartW * idx) / (safeCats.length - 1);
      out.push(`<line x1="${x.toFixed(1)}" y1="${baseY.toFixed(1)}" x2="${x.toFixed(1)}" y2="${(baseY + 4).toFixed(1)}" stroke="${pal.border}" stroke-width="1"/>`);
      out.push(`<text x="${x.toFixed(1)}" y="${(baseY + 20).toFixed(1)}" text-anchor="middle" font-family="${escXml(pal.fontBody)}" font-size="13.5" font-weight="500" fill="${pal.axis}">${escXml(truncateLabel(cat, 11))}</text>`);
    });

    // Gray-First, Highlight Selectively: crimson focal series, slate secondary, refined grays
    const tufteColors = [pal.primary, "#355C7D", "#6B7280", "#9CA3AF"];
    const tufteLabelColors = [pal.primary, "#355C7D", "#4B5563", "#6B7280"];
    const tufteWidths = [2.8, 2.1, 1.8, 1.8];

    const seriesMeta = safeSeries.map((s, sIdx) => {
      const coords = safeCats.map((_, idx) => {
        const val = Number.isFinite(s.values[idx]) ? s.values[idx] : 0;
        const x = left + (chartW * idx) / (safeCats.length - 1);
        const y = yOf(val);
        return { x, y, val };
      });
      return {
        s,
        sIdx,
        color: tufteColors[sIdx % tufteColors.length],
        labelColor: tufteLabelColors[sIdx % tufteLabelColors.length],
        strokeW: tufteWidths[sIdx % tufteWidths.length],
        coords,
        first: coords[0],
        last: coords[coords.length - 1],
      };
    });

    // Draw supporting series first so series 0 (crimson) sits cleanly on top; endpoint dots only
    for (let i = seriesMeta.length - 1; i >= 0; i--) {
      const m = seriesMeta[i];
      const d = m.coords.map((c, idx) => `${idx === 0 ? "M" : "L"} ${c.x.toFixed(1)} ${c.y.toFixed(1)}`).join(" ");
      out.push(`<path d="${d}" fill="none" stroke="${m.color}" stroke-width="${m.strokeW}" stroke-linecap="round" stroke-linejoin="round"/>`);
      const dotR = m.sIdx === 0 ? 3.5 : 2.8;
      out.push(`<circle cx="${m.first.x.toFixed(1)}" cy="${m.first.y.toFixed(1)}" r="${dotR}" fill="${m.color}"/>`);
      out.push(`<circle cx="${m.last.x.toFixed(1)}" cy="${m.last.y.toFixed(1)}" r="${dotR}" fill="${m.color}"/>`);
    }

    // Collision-relaxed direct right-edge labels (minGap = 20px) + subtle leader when shifted > 4px
    const relaxed = relaxVerticalLabels(
      seriesMeta.map(m => ({ id: m.sIdx, targetY: m.last.y })),
      plotTop + 8,
      baseY - 4,
      20,
    );
    for (const m of seriesMeta) {
      const labelY = relaxed.get(m.sIdx) ?? m.last.y;
      if (Math.abs(labelY - m.last.y) > 4) {
        out.push(`<line x1="${(right + 3.5).toFixed(1)}" y1="${m.last.y.toFixed(1)}" x2="${(right + 8.5).toFixed(1)}" y2="${labelY.toFixed(1)}" stroke="${m.color}" stroke-width="0.9" opacity="0.75"/>`);
      }
      const endValStr = formatNumber(m.last.val, unit);
      const rawName = String(m.s.name || "").trim();
      const maxNameChars = Math.max(6, Math.floor((W - right - 22) / 7.2) - endValStr.length - 3);
      const displayText = rawName ? `${truncateLabel(rawName, maxNameChars)} · ${endValStr}` : endValStr;
      out.push(`<text x="${(right + 10).toFixed(1)}" y="${(labelY + 4.5).toFixed(1)}" text-anchor="start" font-family="${escXml(pal.fontBody)}" font-size="13.5" font-weight="${m.sIdx === 0 ? 700 : 500}" fill="${m.labelColor}">${escXml(displayText)}</text>`);
    }

    return out.join("\n");
  }

  const rawMax = Math.max(...allVals, 1);
  const rawMin = Math.min(...allVals);
  const maxVal = niceUpperBound(rawMax * 1.06);
  const minVal = rawMin < 0 ? -niceUpperBound(Math.abs(rawMin) * 1.08) : 0;
  const span = Math.max(1e-6, maxVal - minVal);
  const out: string[] = [];
  const legendCols = pal.slide && W < 1000 ? 2 : safeSeries.length;
  const legendH = safeSeries.length > 1 ? (pal.slide ? 36 * Math.ceil(safeSeries.length / legendCols) : 30) : 0;
  const plotTop = top + legendH + (pal.slide ? 30 : 0);
  const ticks = Array.from({ length: 5 }, (_, i) => formatNumber(minVal + span * (i / 4), unit, pal.slide));
  const left = pal.slide ? 24 + Math.max(...ticks.map(t => labelWidth(t, 22))) : 96;
  const right = W - (pal.slide ? Math.min(90, 6 + labelWidth(safeCats.at(-1)!, 22) / 2) : 36);
  const chartW = right - left;
  const chartH = Math.max(130, bottom - plotTop - (pal.slide ? 78 : 36));
  const step = chartW / (safeCats.length - 1);

  if (safeSeries.length > 1) {
    let lx = left;
    safeSeries.forEach((s, idx) => {
      const color = pal.series[idx % pal.series.length];
      if (pal.slide) {
        const x = 6 + (idx % legendCols) * (W / legendCols);
        const y = top + 22 + 36 * Math.floor(idx / legendCols);
        out.push(`<circle cx="${x + 6}" cy="${y - 7}" r="8" fill="${color}"/>`);
        out.push(renderWrappedText({
          x: x + 26, y, lines: [s.name], anchor: "start", lineHeight: 28, fontFamily: pal.fontBody,
          fontSize: fitLabelSize([s.name], W / legendCols - 42, 24),
          fill: pal.title,
        }));
        return;
      }
      const name = truncateLabel(s.name, 22);
      out.push(`<circle cx="${lx + 6}" cy="${top + 10}" r="6" fill="${color}"/>`);
      out.push(`<text x="${lx + 18}" y="${top + 15}" font-family="${escXml(pal.fontBody)}" font-size="14.5" font-weight="600" fill="${pal.axis}">${escXml(name)}</text>`);
      lx += Math.max(130, name.length * 8.6 + 38);
    });
  }

  for (let i = 0; i <= 4; i++) {
    const frac = i / 4;
    const y = plotTop + chartH * (1 - frac);
    out.push(`<line x1="${left}" y1="${y.toFixed(1)}" x2="${right}" y2="${y.toFixed(1)}" stroke="${pal.slide ? pal.axis : pal.grid}"${pal.slide ? ' opacity="0.22"' : ""} stroke-width="1"/>`);
    out.push(`<text x="${left - 12}" y="${(y + (pal.slide ? 8 : 5)).toFixed(1)}" text-anchor="end" font-family="${escXml(pal.fontBody)}" font-size="${pal.slide ? 22 : 14}" fill="${pal.axis}">${escXml(ticks[i])}</text>`);
  }
  out.push(`<line x1="${left}" y1="${(plotTop + chartH).toFixed(1)}" x2="${right}" y2="${(plotTop + chartH).toFixed(1)}" stroke="${pal.axis}" stroke-width="1.4"/>`);

  safeCats.forEach((cat, idx) => {
    const x = left + (chartW * idx) / (safeCats.length - 1);
    if (pal.slide) {
      const budget = Math.min(step - 6, 2 * Math.min(x, W - x) - 8);
      const label = truncateLabel(cat, Math.max(4, Math.floor(budget / 13)));
      out.push(renderWrappedText({
        x, y: bottom - 9, lines: [label], lineHeight: 26, fontFamily: pal.fontBody,
        fontSize: fitLabelSize([label], budget, 22),
        anchor: "middle", fill: pal.title,
      }));
      return;
    }
    out.push(`<text x="${x.toFixed(1)}" y="${(plotTop + chartH + 24).toFixed(1)}" text-anchor="middle" font-family="${escXml(pal.fontBody)}" font-size="14" font-weight="600" fill="${pal.axis}">${escXml(truncateLabel(cat, 11))}</text>`);
  });

  safeSeries.forEach((s, sIdx) => {
    const color = pal.series[sIdx % pal.series.length];
    const coords = safeCats.map((_, idx) => {
      const val = Number.isFinite(s.values[idx]) ? s.values[idx] : 0;
      const x = left + (chartW * idx) / (safeCats.length - 1);
      const y = plotTop + chartH * (1 - (val - minVal) / span);
      return { x, y, val };
    });
    const d = coords.map((c, i) => `${i === 0 ? "M" : "L"} ${c.x.toFixed(1)} ${c.y.toFixed(1)}`).join(" ");
    out.push(`<path d="${d}" fill="none" stroke="${color}" stroke-width="${pal.slide ? 5 : 3.6}" stroke-linecap="round" stroke-linejoin="round"/>`);
    coords.forEach((c, idx) => {
      out.push(`<circle cx="${c.x.toFixed(1)}" cy="${c.y.toFixed(1)}" r="5.5" fill="${pal.bg}" stroke="${color}" stroke-width="3"/>`);
      if (pal.slide) {
        // Place direct labels on the open side of a point. Sloping lines can
        // otherwise run straight through the label at either edge of the plot.
        if (safeSeries.length > 1) return;
        const text = formatNumber(c.val, unit, true);
        const anchor = idx === 0 ? "start" : idx === coords.length - 1 ? "end" : "middle";
        const size = fitLabelSize([text], step - 4, 24);
        if (size < 18 || (anchor === "middle" && (coords.length > 7 || size < 24))) return;
        const neighborY = [coords[idx - 1]?.y ?? c.y, coords[idx + 1]?.y ?? c.y];
        const below = Math.max(...neighborY) <= c.y;
        if (!below && Math.min(...neighborY) < c.y) return;
        out.push(renderWrappedText({
          x: c.x, y: below ? c.y + size + 11 : c.y - 14, anchor, lines: [text], lineHeight: size,
          fontFamily: pal.fontBody, fontSize: size, fontWeight: 700, fill: pal.title,
        }));
        return;
      }
      const showLabel = safeSeries.length === 1
        ? (coords.length <= 7 || idx === 0 || idx === coords.length - 1 || idx % 2 === 0)
        : idx === coords.length - 1;
      if (showLabel) {
        const anchor = idx === 0 ? "start" : idx === coords.length - 1 ? "end" : "middle";
        const haloAttr = pal.subtractive ? ` paint-order="stroke" stroke="${pal.bg}" stroke-width="5" stroke-linejoin="round"` : "";
        out.push(`<text x="${c.x.toFixed(1)}" y="${Math.max(plotTop + 14, c.y - 12).toFixed(1)}" text-anchor="${anchor}" font-family="${escXml(pal.fontBody)}" font-size="14" font-weight="700" fill="${color}"${haloAttr}>${escXml(formatNumber(c.val, unit))}</text>`);
      }
    });
  });

  return out.join("\n");
}

function renderDonutChart(
  points: ChartDataPoint[],
  unit: string | undefined,
  pal: StylePalette,
  W: number,
  top: number,
  bottom: number,
): string {
  const safePts = points.filter(p => Number.isFinite(p.value) && p.value > 0).slice(0, pal.slide ? 8 : 6);
  const total = safePts.reduce((acc, p) => acc + p.value, 0);
  if (!safePts.length || total <= 0) return "";

  const isPercentOf100 = (unit || "").trim() === "%" && Math.abs(total - 100) <= 3;
  const cx = pal.slide ? Math.round(W * 0.228) : 232;
  const cy = top + (bottom - top) / 2;
  const r = Math.min(pal.slide ? cx - 8 : 150, (bottom - top) / 2 - 12);
  const ir = r * 0.56;
  let angle = -Math.PI / 2;
  const out: string[] = [];

  safePts.forEach((p, idx) => {
    const frac = p.value / total;
    const sweep = frac * Math.PI * 2;
    const end = angle + sweep;
    const x1 = cx + r * Math.cos(angle), y1 = cy + r * Math.sin(angle);
    const x2 = cx + r * Math.cos(end), y2 = cy + r * Math.sin(end);
    const ix1 = cx + ir * Math.cos(end), iy1 = cy + ir * Math.sin(end);
    const ix2 = cx + ir * Math.cos(angle), iy2 = cy + ir * Math.sin(angle);
    const largeArc = sweep > Math.PI ? 1 : 0;
    const color = pal.series[idx % pal.series.length];
    const d = [
      `M ${x1.toFixed(1)} ${y1.toFixed(1)}`,
      `A ${r.toFixed(1)} ${r.toFixed(1)} 0 ${largeArc} 1 ${x2.toFixed(1)} ${y2.toFixed(1)}`,
      `L ${ix1.toFixed(1)} ${iy1.toFixed(1)}`,
      `A ${ir.toFixed(1)} ${ir.toFixed(1)} 0 ${largeArc} 0 ${ix2.toFixed(1)} ${iy2.toFixed(1)}`,
      "Z",
    ].join(" ");
    out.push(`<path d="${d}" fill="${color}" stroke="${pal.cardBg}" stroke-width="2.5"/>`);
    angle = end;
  });

  if (pal.slide) {
    const center = formatNumber(total, unit, true);
    const centerSize = fitLabelSize([center], ir * 1.8, 48);
    out.push(renderWrappedText({
      x: cx, y: cy + centerSize * 0.34, anchor: "middle", lines: [center], lineHeight: centerSize,
      fontFamily: pal.fontBody, fontSize: centerSize, fontWeight: 700, fill: pal.title,
    }));
    const legendX = Math.round(0.5 * W);
    const rowH = Math.min(80, (bottom - top) / safePts.length);
    const values = safePts.map(p => isPercentOf100 ? formatNumber(p.value, unit, true)
      : `${formatNumber(p.value, unit, true)} (${Math.round(p.value / total * 100)}%)`);
    const size = fitLabelSize(values, 0.24 * W, Math.min(26, Math.floor(rowH * 0.4)));
    const nameBudget = W - legendX - Math.max(...values.map(v => labelWidth(v, size))) - 50;
    const names = safePts.map(p => wrapLabelLines(p.label, Math.floor(nameBudget / (size * 0.62)), 2));
    const fontSize = fitLabelSize(names.flat(), nameBudget, size);
    safePts.forEach((_, i) => {
      const y = cy + (i - (safePts.length - 1) / 2) * rowH;
      out.push(`<rect x="${legendX}" y="${y - 9}" width="18" height="18" fill="${pal.series[i]}"/>`);
      out.push(renderWrappedText({
        x: legendX + 30, y: y + fontSize * 0.34, lines: names[i], lineHeight: fontSize * 1.12,
        fontSize, fontFamily: pal.fontBody, verticalCenter: true, fill: pal.title, anchor: "start",
      }));
      out.push(renderWrappedText({
        x: W - 4, y: y + size * 0.34, lines: [values[i]], lineHeight: size,
        fontSize: size, fontFamily: pal.fontBody, fontWeight: 700, fill: pal.title, anchor: "end",
      }));
    });
    return out.join("\n");
  }
  out.push(`<text x="${cx}" y="${cy - 8}" text-anchor="middle" font-family="${escXml(pal.fontBody)}" font-size="13" font-weight="700" letter-spacing="0.8" fill="${pal.muted}">TOTAL</text>`);
  out.push(`<text x="${cx}" y="${cy + 20}" text-anchor="middle" font-family="${escXml(pal.fontHeading)}" font-size="26" font-weight="700" fill="${pal.title}">${escXml(formatNumber(total, unit))}</text>`);

  const legendX = 420;
  const rowGap = Math.min(54, (bottom - top - 20) / safePts.length);
  const legendStartY = cy - ((safePts.length - 1) * rowGap) / 2;
  safePts.forEach((p, idx) => {
    const y = legendStartY + idx * rowGap;
    const pct = Math.round((p.value / total) * 100);
    const color = pal.series[idx % pal.series.length];
    const valText = isPercentOf100
      ? formatNumber(p.value, unit)
      : `${formatNumber(p.value, unit)} (${pct}%)`;
    out.push(`<rect x="${legendX}" y="${(y - 11).toFixed(1)}" width="16" height="16" rx="4" fill="${color}"/>`);
    out.push(`<text x="${legendX + 26}" y="${(y + 3).toFixed(1)}" font-family="${escXml(pal.fontBody)}" font-size="16.5" font-weight="600" fill="${pal.title}">${escXml(truncateLabel(p.label, 24))}</text>`);
    out.push(`<text x="${W - 28}" y="${(y + 3).toFixed(1)}" text-anchor="end" font-family="${escXml(pal.fontBody)}" font-size="16.5" font-weight="700" fill="${pal.axis}">${escXml(valText)}</text>`);
  });

  return out.join("\n");
}

function renderWaterfallChart(
  points: ChartDataPoint[],
  unit: string | undefined,
  pal: StylePalette,
  W: number,
  top: number,
  bottom: number,
): string {
  const safePts = points.filter(p => Number.isFinite(p.value)).slice(0, 8);
  if (safePts.length < 2) return "";

  const left = 96;
  const right = W - 28;
  const chartW = right - left;
  const chartH = Math.max(140, bottom - top - 56);

  // Build cumulative bridge segments: first bar and highlighted/final "total"/"net" bar anchor to 0.
  const segs: BarSegment[] = [];
  let running = 0;
  safePts.forEach((p, idx) => {
    const lower = p.label.toLowerCase();
    const isLast = idx === safePts.length - 1;
    const isExplicitTotal = Boolean(p.highlight) || (isLast && /\b(total|net|final|target|end|outcome|result)\b/.test(lower));
    if (idx === 0) {
      running = p.value;
      segs.push({ label: p.label, startVal: 0, endVal: p.value, rawVal: p.value, isTotal: true });
    } else if (isExplicitTotal) {
      const endVal = p.value !== 0 || Math.abs(running) < 1e-6 ? p.value : running;
      running = endVal;
      segs.push({ label: p.label, startVal: 0, endVal, rawVal: endVal, isTotal: true });
    } else {
      const prev = running;
      running = prev + p.value;
      segs.push({ label: p.label, startVal: prev, endVal: running, rawVal: p.value, isTotal: false });
    }
  });

  if (pal.slide) return renderSlideColumns(segs, unit, pal, W, top, bottom);
  const allExtremes = segs.flatMap(s => [0, s.startVal, s.endVal]);
  const rawMax = Math.max(...allExtremes, 1);
  const rawMin = Math.min(...allExtremes, 0);
  const maxVal = niceUpperBound(rawMax * 1.12);
  const minVal = rawMin < 0 ? -niceUpperBound(Math.abs(rawMin) * 1.12) : 0;
  const span = Math.max(1e-6, maxVal - minVal);
  const yOf = (v: number) => top + chartH * (1 - (v - minVal) / span);
  const out: string[] = [];

  // Horizontal gridlines & y-axis labels
  for (let i = 0; i <= 4; i++) {
    const frac = i / 4;
    const val = minVal + span * frac;
    const y = yOf(val);
    out.push(`<line x1="${left}" y1="${y.toFixed(1)}" x2="${right}" y2="${y.toFixed(1)}" stroke="${pal.grid}" stroke-width="1"/>`);
    out.push(`<text x="${left - 12}" y="${(y + 5).toFixed(1)}" text-anchor="end" font-family="${escXml(pal.fontBody)}" font-size="14" fill="${pal.axis}">${escXml(formatNumber(val, unit))}</text>`);
  }
  const zeroY = yOf(0);
  out.push(`<line x1="${left}" y1="${zeroY.toFixed(1)}" x2="${right}" y2="${zeroY.toFixed(1)}" stroke="${pal.axis}" stroke-width="1.5"/>`);

  const slotW = chartW / segs.length;
  const barW = Math.min(78, Math.max(30, slotW * 0.56));
  const maxCharsPerLine = Math.max(10, Math.min(18, Math.floor((slotW - 8) / 8.0)));
  const positiveFill = "#0F766E";
  const negativeFill = "#DC2626";

  segs.forEach((seg, idx) => {
    const x = left + idx * slotW + (slotW - barW) / 2;
    const yTop = Math.min(yOf(seg.startVal), yOf(seg.endVal));
    const yBot = Math.max(yOf(seg.startVal), yOf(seg.endVal));
    const isZeroTarget = seg.isTotal && Math.abs(seg.endVal) < 1e-6;
    const h = isZeroTarget ? 7 : Math.max(4, yBot - yTop);
    const drawY = isZeroTarget ? zeroY - h : yTop;
    const fill = seg.isTotal
      ? pal.primary
      : seg.rawVal >= 0
        ? positiveFill
        : negativeFill;

    // Dotted bridge connector from previous bar's end level
    if (idx > 0) {
      const prevEndY = yOf(segs[idx - 1].endVal);
      const prevRightX = left + (idx - 1) * slotW + (slotW + barW) / 2;
      out.push(`<line x1="${prevRightX.toFixed(1)}" y1="${prevEndY.toFixed(1)}" x2="${x.toFixed(1)}" y2="${prevEndY.toFixed(1)}" stroke="${pal.muted}" stroke-width="1.3" stroke-dasharray="4,3"/>`);
    }

    out.push(`<rect x="${x.toFixed(1)}" y="${drawY.toFixed(1)}" width="${barW.toFixed(1)}" height="${h.toFixed(1)}" rx="5" fill="${fill}" opacity="0.93"/>`);

    const signedLabel = seg.isTotal
      ? formatNumber(seg.rawVal, unit)
      : `${seg.rawVal >= 0 ? "+" : "-"}${formatNumber(Math.abs(seg.rawVal), unit)}`;
    // Never place a red label inside a red bar (e.g., when a negative step lands directly on the 0 baseline):
    // place below ONLY if clear air exists above the axis; otherwise place cleanly ABOVE yTop!
    let labelY: number;
    if (seg.rawVal < 0 && !seg.isTotal && yBot + 19 <= top + chartH - 4) {
      labelY = yBot + 16;
    } else {
      labelY = Math.max(top + 15, drawY - 8);
    }
    out.push(`<text x="${(x + barW / 2).toFixed(1)}" y="${labelY.toFixed(1)}" text-anchor="middle" font-family="${escXml(pal.fontBody)}" font-size="15" font-weight="700" fill="${seg.isTotal ? pal.title : fill}"${pal.subtractive ? ` paint-order="stroke" stroke="${pal.bg}" stroke-width="4.5" stroke-linejoin="round"` : ""}>${escXml(signedLabel)}</text>`);

    const wrapped = wrapLabelLines(seg.label, maxCharsPerLine, 2);
    out.push(renderWrappedText({
      x: x + barW / 2,
      y: top + chartH + 22,
      lines: wrapped,
      lineHeight: 16.5,
      anchor: "middle",
      fontFamily: pal.fontBody,
      fontSize: 13.5,
      fontWeight: seg.isTotal ? 700 : 600,
      fill: pal.axis,
    }));
  });

  return out.join("\n");
}

function renderTimelineChart(
  milestones: ChartMilestone[],
  pal: StylePalette,
  W: number,
  top: number,
  bottom: number,
  padX: number,
): string {
  const safe = milestones
    .filter(m => String(m?.label || "").trim().length > 0)
    .slice(0, 7);
  if (safe.length < 2) return "";

  const left = Math.max(padX + 66, 94);
  const right = W - Math.max(padX + 66, 94);
  const spanW = Math.max(200, right - left);
  const spineY = top + (bottom - top) * 0.5;
  const out: string[] = [];

  // Quiet horizontal milestone spine
  out.push(`<line x1="${left.toFixed(1)}" y1="${spineY.toFixed(1)}" x2="${right.toFixed(1)}" y2="${spineY.toFixed(1)}" stroke="${pal.border}" stroke-width="2"/>`);

  const step = spanW / (safe.length - 1);
  const colBudget = Math.max(120, Math.min(230, step * 1.55));
  const maxLabelChars = Math.max(14, Math.min(26, Math.floor(colBudget / 8.2)));
  const maxDetailChars = Math.max(16, Math.min(30, Math.floor(colBudget / 7.2)));

  safe.forEach((m, idx) => {
    const cx = left + step * idx;
    const above = idx % 2 === 0;
    const isHi = Boolean(m.highlight);
    const stemLen = 42;
    const stemEndY = above ? spineY - stemLen : spineY + stemLen;

    // Quiet vertical hairline stem
    out.push(`<line x1="${cx.toFixed(1)}" y1="${spineY.toFixed(1)}" x2="${cx.toFixed(1)}" y2="${stemEndY.toFixed(1)}" stroke="${isHi ? pal.primary : pal.border}" stroke-width="${isHi ? 1.8 : 1.25}"/>`);
    // Node marker on spine with white knockout ring
    out.push(`<circle cx="${cx.toFixed(1)}" cy="${spineY.toFixed(1)}" r="${isHi ? 9 : 7}" fill="${pal.bg}"/>`);
    out.push(`<circle cx="${cx.toFixed(1)}" cy="${spineY.toFixed(1)}" r="${isHi ? 6.5 : 4.8}" fill="${isHi ? pal.primary : pal.axis}"/>`);

    const dateText = truncateLabel(String(m.date || ""), 18);
    const labelLines = wrapLabelLines(m.label, maxLabelChars, 2);
    const detailLines = m.detail ? wrapLabelLines(m.detail, maxDetailChars, 2) : [];

    // Clamp text X cleanly so first/last items never clip canvas margins
    const halfBox = Math.min(colBudget / 2, 108);
    const textX = Math.max(padX + halfBox, Math.min(W - padX - halfBox, cx));

    if (above) {
      const detailH = detailLines.length * 15.5;
      const labelH = labelLines.length * 18.5;
      const detailY = stemEndY - 12 - (detailLines.length > 0 ? (detailLines.length - 1) * 15.5 : 0);
      const labelY = stemEndY - 12 - detailH - (detailLines.length > 0 ? 6 : 0) - (labelLines.length - 1) * 18.5;
      const dateY = labelY - 20;

      if (dateText) {
        out.push(renderWrappedText({
          x: textX,
          y: Math.max(top + 14, dateY),
          lines: [dateText],
          lineHeight: 16,
          anchor: "middle",
          fontFamily: pal.fontBody,
          fontSize: 13.5,
          fontWeight: 700,
          fill: isHi ? pal.primary : pal.axis,
          haloBg: pal.bg,
        }));
      }
      out.push(renderWrappedText({
        x: textX,
        y: Math.max(top + 34, labelY),
        lines: labelLines,
        lineHeight: 18.5,
        anchor: "middle",
        fontFamily: pal.fontBody,
        fontSize: 15,
        fontWeight: isHi ? 700 : 600,
        fill: pal.title,
        haloBg: pal.bg,
      }));
      if (detailLines.length > 0) {
        out.push(renderWrappedText({
          x: textX,
          y: Math.max(top + 34 + labelH, detailY),
          lines: detailLines,
          lineHeight: 15.5,
          anchor: "middle",
          fontFamily: pal.fontBody,
          fontSize: 12.5,
          fill: pal.subtitle,
          haloBg: pal.bg,
        }));
      }
    } else {
      let curY = stemEndY + 20;
      if (dateText) {
        out.push(renderWrappedText({
          x: textX,
          y: curY,
          lines: [dateText],
          lineHeight: 16,
          anchor: "middle",
          fontFamily: pal.fontBody,
          fontSize: 13.5,
          fontWeight: 700,
          fill: isHi ? pal.primary : pal.axis,
          haloBg: pal.bg,
        }));
        curY += 20;
      }
      out.push(renderWrappedText({
        x: textX,
        y: curY,
        lines: labelLines,
        lineHeight: 18.5,
        anchor: "middle",
        fontFamily: pal.fontBody,
        fontSize: 15,
        fontWeight: isHi ? 700 : 600,
        fill: pal.title,
        haloBg: pal.bg,
      }));
      curY += labelLines.length * 18.5 + 4;
      if (detailLines.length > 0 && curY + detailLines.length * 15.5 <= bottom + 8) {
        out.push(renderWrappedText({
          x: textX,
          y: curY,
          lines: detailLines,
          lineHeight: 15.5,
          anchor: "middle",
          fontFamily: pal.fontBody,
          fontSize: 12.5,
          fill: pal.subtitle,
          haloBg: pal.bg,
        }));
      }
    }
  });

  return out.join("\n");
}

function renderFlowDiagram(
  nodes: ChartFlowNode[],
  edges: ChartFlowEdge[],
  pal: StylePalette,
  W: number,
  top: number,
  bottom: number,
  padX: number,
): string {
  const safeNodes = nodes
    .filter(n => String(n?.id || "").trim() && String(n?.label || "").trim())
    .slice(0, 10);
  if (safeNodes.length < 2) return "";

  const nodeMap = new Map(safeNodes.map(n => [n.id, n]));
  const safeEdges = edges.filter(e => nodeMap.has(e.from) && nodeMap.has(e.to) && e.from !== e.to);

  // Compute topological column (lane) cleanly, respecting explicit numeric lanes if provided.
  const hasExplicitLanes = safeNodes.some(n => typeof n.lane === "number" && Number.isFinite(n.lane));
  const laneOf = new Map<string, number>();

  if (hasExplicitLanes) {
    const rawLanes = safeNodes.map(n => Math.max(0, Math.floor(Number(n.lane) || 0)));
    const uniqueSorted = [...new Set(rawLanes)].sort((a, b) => a - b);
    const remap = new Map(uniqueSorted.map((v, i) => [v, i]));
    safeNodes.forEach((n, idx) => laneOf.set(n.id, remap.get(rawLanes[idx]) ?? 0));
  } else {
    const incoming = new Map<string, number>(safeNodes.map(n => [n.id, 0]));
    const adj = new Map<string, string[]>(safeNodes.map(n => [n.id, []]));
    for (const e of safeEdges) {
      adj.get(e.from)!.push(e.to);
      incoming.set(e.to, (incoming.get(e.to) ?? 0) + 1);
    }
    const queue = safeNodes.filter(n => (incoming.get(n.id) ?? 0) === 0).map(n => n.id);
    if (queue.length === 0) queue.push(safeNodes[0].id);
    for (const id of queue) laneOf.set(id, 0);

    let guard = 0;
    while (queue.length > 0 && guard < safeNodes.length * 6) {
      guard++;
      const cur = queue.shift()!;
      const curLane = laneOf.get(cur) ?? 0;
      for (const nxt of adj.get(cur) || []) {
        const candidate = Math.min(4, curLane + 1);
        if ((laneOf.get(nxt) ?? -1) < candidate) {
          laneOf.set(nxt, candidate);
          queue.push(nxt);
        }
      }
    }
    safeNodes.forEach((n, idx) => {
      if (!laneOf.has(n.id)) laneOf.set(n.id, Math.min(3, idx));
    });
  }

  // Group nodes by column
  const colCount = Math.max(1, Math.max(...laneOf.values()) + 1);
  const columns: ChartFlowNode[][] = Array.from({ length: colCount }, () => []);
  for (const n of safeNodes) {
    columns[laneOf.get(n.id) ?? 0].push(n);
  }

  const usableW = W - padX * 2;
  const usableH = Math.max(180, bottom - top - 12);
  const gapX = colCount >= 4 ? 44 : 62;
  const boxW = Math.min(230, Math.max(140, (usableW - gapX * (colCount - 1)) / colCount));
  const totalGridW = colCount * boxW + (colCount - 1) * gapX;
  const startX = padX + (usableW - totalGridW) / 2;

  const pos = new Map<string, { x: number; y: number; w: number; h: number; cx: number; cy: number }>();
  columns.forEach((col, cIdx) => {
    const colX = startX + cIdx * (boxW + gapX);
    const maxRows = Math.max(1, col.length);
    const gapY = maxRows >= 4 ? 18 : 26;
    const boxH = Math.min(92, Math.max(60, (usableH - gapY * (maxRows - 1)) / maxRows));
    const colH = maxRows * boxH + (maxRows - 1) * gapY;
    const startY = top + (usableH - colH) / 2;
    col.forEach((node, rIdx) => {
      const y = startY + rIdx * (boxH + gapY);
      pos.set(node.id, {
        x: colX,
        y,
        w: boxW,
        h: boxH,
        cx: colX + boxW / 2,
        cy: y + boxH / 2,
      });
    });
  });

  const out: string[] = [
    `<defs>`,
    `  <marker id="meeker-flow-arrow" viewBox="0 0 10 10" refX="8.5" refY="5" markerWidth="7" markerHeight="7" orient="auto-start-reverse">`,
    `    <path d="M 1 1.5 L 8.5 5 L 1 8.5 z" fill="${pal.muted}"/>`,
    `  </marker>`,
    `  <marker id="meeker-flow-arrow-hi" viewBox="0 0 10 10" refX="8.5" refY="5" markerWidth="7" markerHeight="7" orient="auto-start-reverse">`,
    `    <path d="M 1 1.5 L 8.5 5 L 1 8.5 z" fill="${pal.primary}"/>`,
    `  </marker>`,
    `</defs>`,
  ];

  // Draw directed hairline connectors first (underneath nodes)
  for (const e of safeEdges) {
    const a = pos.get(e.from);
    const b = pos.get(e.to);
    if (!a || !b) continue;
    const hiEdge = Boolean(nodeMap.get(e.from)?.highlight && nodeMap.get(e.to)?.highlight);
    const stroke = hiEdge ? pal.primary : pal.muted;
    const marker = hiEdge ? "url(#meeker-flow-arrow-hi)" : "url(#meeker-flow-arrow)";

    let pathD: string;
    let midX: number;
    let midY: number;

    if (Math.abs(a.cx - b.cx) < 8) {
      // Vertical connector in same column
      const goingDown = b.cy > a.cy;
      const y1 = goingDown ? a.y + a.h : a.y;
      const y2 = goingDown ? b.y - 3 : b.y + b.h + 3;
      pathD = `M ${a.cx.toFixed(1)} ${y1.toFixed(1)} L ${b.cx.toFixed(1)} ${y2.toFixed(1)}`;
      midX = a.cx;
      midY = (y1 + y2) / 2;
    } else if (b.cx > a.cx) {
      // Forward left-to-right smooth Bézier
      const x1 = a.x + a.w;
      const y1 = a.cy;
      const x2 = b.x - 3;
      const y2 = b.cy;
      const ctrl = Math.max(22, (x2 - x1) * 0.48);
      pathD = `M ${x1.toFixed(1)} ${y1.toFixed(1)} C ${(x1 + ctrl).toFixed(1)} ${y1.toFixed(1)}, ${(x2 - ctrl).toFixed(1)} ${y2.toFixed(1)}, ${x2.toFixed(1)} ${y2.toFixed(1)}`;
      midX = (x1 + x2) / 2;
      midY = (y1 + y2) / 2 - 7;
    } else {
      // Feedback loop routing cleanly below the boxes
      const x1 = a.cx;
      const y1 = a.y + a.h;
      const x2 = b.cx;
      const y2 = b.y + b.h + 3;
      const arcY = Math.min(bottom - 14, Math.max(y1, y2) + 34);
      pathD = `M ${x1.toFixed(1)} ${y1.toFixed(1)} C ${x1.toFixed(1)} ${arcY.toFixed(1)}, ${x2.toFixed(1)} ${arcY.toFixed(1)}, ${x2.toFixed(1)} ${y2.toFixed(1)}`;
      midX = (x1 + x2) / 2;
      midY = arcY - 6;
    }

    out.push(`<path d="${pathD}" fill="none" stroke="${stroke}" stroke-width="${hiEdge ? 1.9 : 1.4}" marker-end="${marker}"/>`);
    if (e.label?.trim()) {
      out.push(renderWrappedText({
        x: midX,
        y: midY,
        lines: [truncateLabel(e.label, 18)],
        lineHeight: 14,
        anchor: "middle",
        fontFamily: pal.fontBody,
        fontSize: 11.5,
        fontWeight: 600,
        fill: hiEdge ? pal.primary : pal.axis,
        haloBg: pal.bg,
        haloWidth: 5,
      }));
    }
  }

  // Draw crisp subtractive node frames (hairline stroke, zero drop shadow, focal border only on highlight)
  const maxLabelChars = Math.max(12, Math.floor((boxW - 22) / 8.2));
  const maxSubChars = Math.max(14, Math.floor((boxW - 22) / 6.9));
  for (const n of safeNodes) {
    const p = pos.get(n.id)!;
    const isHi = Boolean(n.highlight);
    const fill = isHi ? "#F8FAFC" : pal.bg;
    const stroke = isHi ? pal.primary : pal.border;
    const strokeW = isHi ? 2 : 1.25;
    out.push(`<rect x="${p.x.toFixed(1)}" y="${p.y.toFixed(1)}" width="${p.w.toFixed(1)}" height="${p.h.toFixed(1)}" rx="4" fill="${fill}" stroke="${stroke}" stroke-width="${strokeW}"/>`);

    const labelLines = wrapLabelLines(n.label, maxLabelChars, 2);
    const subLines = n.sublabel ? wrapLabelLines(n.sublabel, maxSubChars, 2) : [];
    const hasSub = subLines.length > 0;
    const labelY = hasSub ? p.cy - (subLines.length * 6.5) - 2 : p.cy + 5;

    out.push(renderWrappedText({
      x: p.cx,
      y: labelY,
      lines: labelLines,
      lineHeight: 17,
      anchor: "middle",
      fontFamily: pal.fontBody,
      fontSize: 14,
      fontWeight: isHi ? 700 : 600,
      fill: isHi ? pal.primary : pal.title,
      verticalCenter: true,
    }));
    if (hasSub) {
      out.push(renderWrappedText({
        x: p.cx,
        y: p.cy + (labelLines.length * 8.5) + 4,
        lines: subLines,
        lineHeight: 14.5,
        anchor: "middle",
        fontFamily: pal.fontBody,
        fontSize: 11.8,
        fill: pal.subtitle,
        verticalCenter: true,
      }));
    }
  }

  return out.join("\n");
}

function renderSmallMultiplesChart(
  panels: ChartSmallMultiplePanel[],
  defaultUnit: string | undefined,
  pal: StylePalette,
  W: number,
  top: number,
  bottom: number,
  padX: number,
): string {
  const safePanels = panels
    .filter(p => Array.isArray(p?.categories) && Array.isArray(p?.values) && p.categories.length >= 2 && p.values.length >= 2)
    .slice(0, 4);
  if (safePanels.length < 2) return "";

  const normUnit = (u?: string) => String(u ?? defaultUnit ?? "").trim().toLowerCase();
  const sharedScale = new Set(safePanels.map(p => normUnit(p.unit))).size === 1;
  const panelItems = safePanels.map(panel => {
    const count = Math.min(panel.categories.length, panel.values.length, 6);
    return Array.from({ length: count }, (_, i) => ({
      label: String(panel.categories[i] ?? ""),
      value: Number.isFinite(Number(panel.values[i])) ? Number(panel.values[i]) : 0,
    }));
  });
  const globalMaxRaw = Math.max(0, ...panelItems.flatMap(items => items.map(it => Math.abs(it.value))));
  const sharedMaxMag = globalMaxRaw > 0 ? niceUpperBound(globalMaxRaw * 1.08) : 1;

  const cols = safePanels.length === 3 ? 3 : 2;
  const rows = Math.ceil(safePanels.length / cols);
  const gapX = 34;
  const gapY = 30;
  const usableW = W - padX * 2;
  const usableH = Math.max(180, bottom - top - 8);
  const cellW = (usableW - gapX * (cols - 1)) / cols;
  const cellH = (usableH - gapY * (rows - 1)) / rows;
  const out: string[] = [];

  safePanels.forEach((panel, pIdx) => {
    const col = pIdx % cols;
    const row = Math.floor(pIdx / cols);
    const x0 = padX + col * (cellW + gapX);
    const y0 = top + row * (cellH + gapY);
    const unit = panel.unit ?? defaultUnit;
    const unitClean = String(unit ?? "").trim();
    const hasUnitInTitle = unitClean ? panel.title.toLowerCase().includes(`(${unitClean.toLowerCase()})`) : false;
    const showScaleTag = !sharedScale && Boolean(unitClean) && !hasUnitInTitle;
    const scaleTagText = showScaleTag ? `(${unitClean})` : "";
    const titleBudgetW = showScaleTag ? Math.max(80, cellW - labelWidth(scaleTagText, 12) - 10) : cellW;

    // Quiet hairline top rule separating panel (no outer card box!)
    out.push(`<line x1="${x0.toFixed(1)}" y1="${y0.toFixed(1)}" x2="${(x0 + cellW).toFixed(1)}" y2="${y0.toFixed(1)}" stroke="${pal.border}" stroke-width="1"/>`);
    out.push(`<text x="${x0.toFixed(1)}" y="${(y0 + 20).toFixed(1)}" font-family="${escXml(pal.fontBody)}" font-size="14.5" font-weight="700" fill="${pal.title}">${escXml(truncateLabel(panel.title, Math.floor(titleBudgetW / 8.5)))}</text>`);
    if (showScaleTag) {
      out.push(`<text x="${(x0 + cellW).toFixed(1)}" y="${(y0 + 20).toFixed(1)}" text-anchor="end" font-family="${escXml(pal.fontBody)}" font-size="12" font-weight="500" fill="${pal.muted}">${escXml(scaleTagText)}</text>`);
    }

    const items = panelItems[pIdx];
    const localMaxRaw = Math.max(0, ...items.map(it => Math.abs(it.value)));
    const maxMag = sharedScale ? sharedMaxMag : (localMaxRaw > 0 ? niceUpperBound(localMaxRaw * 1.08) : 1);
    const hiIdx = typeof panel.highlightIndex === "number" && panel.highlightIndex >= 0 && panel.highlightIndex < items.length
      ? panel.highlightIndex
      : items.reduce((best, it, i) => (Math.abs(it.value) > Math.abs(items[best].value) ? i : best), 0);

    const pTop = y0 + 34;
    const pBot = y0 + cellH - 8;
    const rowH = Math.max(24, (pBot - pTop) / items.length);
    const barH = Math.min(24, Math.max(12, rowH * 0.54));
    const labelW = Math.min(cellW * 0.36, 128);
    const valW = Math.min(cellW * 0.24, 78);
    const barLeft = x0 + labelW + 8;
    const barMaxW = Math.max(48, cellW - labelW - valW - 14);
    const maxCatChars = Math.max(8, Math.floor(labelW / 7.5));
    const neutralFill = pal.tufte ? "#A8A69F" : "#CBD5E1";
    const hiFill = pal.tufte ? (pal.primary || "#A62C2B") : pal.primary;
    const negFill = pal.tufte ? "#991B1B" : "#B91C1C";
    const barRx = pal.tufte ? 1 : 2;

    out.push(`<line x1="${barLeft.toFixed(1)}" y1="${pTop.toFixed(1)}" x2="${barLeft.toFixed(1)}" y2="${(pTop + rowH * items.length).toFixed(1)}" stroke="${pal.border}" stroke-width="1"/>`);

    items.forEach((it, i) => {
      const cy = pTop + i * rowH + rowH / 2;
      const bw = Math.max(3, (Math.abs(it.value) / maxMag) * barMaxW);
      const isHi = i === hiIdx;
      const fill = it.value < 0 ? negFill : isHi ? hiFill : neutralFill;

      out.push(`<text x="${(barLeft - 8).toFixed(1)}" y="${(cy + 4.5).toFixed(1)}" text-anchor="end" font-family="${escXml(pal.fontBody)}" font-size="12.5" font-weight="${isHi ? 700 : 500}" fill="${isHi ? pal.title : pal.axis}">${escXml(truncateLabel(it.label, maxCatChars))}</text>`);
      out.push(`<rect x="${barLeft.toFixed(1)}" y="${(cy - barH / 2).toFixed(1)}" width="${bw.toFixed(1)}" height="${barH.toFixed(1)}" rx="${barRx}" fill="${fill}"/>`);
      out.push(`<text x="${(barLeft + bw + 7).toFixed(1)}" y="${(cy + 4.5).toFixed(1)}" text-anchor="start" font-family="${escXml(pal.fontBody)}" font-size="12.5" font-weight="${isHi ? 700 : 600}" fill="${it.value < 0 ? negFill : isHi ? pal.title : pal.axis}" paint-order="stroke" stroke="${pal.bg}" stroke-width="4" stroke-linejoin="round">${escXml(formatNumber(it.value, unit))}</text>`);
    });
  });

  return out.join("\n");
}

function renderSlopegraphChart(
  spec: PublicationChartSpec,
  pal: StylePalette,
  W: number,
  top: number,
  bottom: number,
  padX: number,
): string {
  let items: ChartSlopeItem[] = [];
  if (spec.slopeItems && spec.slopeItems.length >= 2) {
    items = spec.slopeItems.filter(
      it => String(it?.label || "").trim().length > 0 && Number.isFinite(it.startValue) && Number.isFinite(it.endValue),
    );
  } else if (spec.series && spec.series.length >= 2) {
    items = spec.series
      .map(s => {
        const finiteVals = (s.values || []).filter(Number.isFinite);
        if (finiteVals.length < 2) return null;
        return {
          label: String(s.name || "").trim(),
          startValue: finiteVals[0],
          endValue: finiteVals[finiteVals.length - 1],
        };
      })
      .filter((it): it is ChartSlopeItem => Boolean(it && it.label));
  }
  items = items.slice(0, 10);
  if (items.length < 2) return "";

  const leftColHeader = (spec.slopeColumns?.[0] || spec.categories?.[0] || "Start").trim();
  const rightColHeader = (
    spec.slopeColumns?.[1]
    || (spec.categories && spec.categories.length > 0 ? spec.categories[spec.categories.length - 1] : undefined)
    || "End"
  ).trim();

  const sideMargin = Math.max(220, Math.round(W * 0.27));
  const xLeft = sideMargin;
  const xRight = W - sideMargin;
  const headerY = top + 20;
  const plotTop = top + 40;
  const plotBottom = Math.max(plotTop + 120, bottom - 16);

  const allVals = items.flatMap(it => [it.startValue, it.endValue]);
  const minVal = Math.min(...allVals);
  const maxVal = Math.max(...allVals);
  const span = maxVal - minVal;
  const yOf = (v: number) =>
    span > 1e-9
      ? plotBottom - ((v - minVal) / span) * (plotBottom - plotTop)
      : (plotTop + plotBottom) / 2;

  const hasExplicitHi = items.some(it => Boolean(it.highlight));
  const maxDeltaIdx = hasExplicitHi
    ? -1
    : items.reduce((best, it, i) =>
        Math.abs(it.endValue - it.startValue) > Math.abs(items[best].endValue - items[best].startValue) ? i : best,
      0);

  const headerFont = pal.tufte ? pal.fontHeading : "Georgia, 'Times New Roman', serif";
  const hiColor = pal.tufte ? (pal.primary || "#A62C2B") : pal.primary;
  const baseColor = "#6B7280";
  const out: string[] = [];

  // Bold serif column headers + two crisp vertical hairlines
  out.push(`<text x="${xLeft.toFixed(1)}" y="${headerY.toFixed(1)}" text-anchor="middle" font-family="${escXml(headerFont)}" font-size="15.5" font-weight="700" fill="${pal.title}">${escXml(truncateLabel(leftColHeader, 20))}</text>`);
  out.push(`<text x="${xRight.toFixed(1)}" y="${headerY.toFixed(1)}" text-anchor="middle" font-family="${escXml(headerFont)}" font-size="15.5" font-weight="700" fill="${pal.title}">${escXml(truncateLabel(rightColHeader, 20))}</text>`);
  out.push(`<line x1="${xLeft.toFixed(1)}" y1="${(plotTop - 6).toFixed(1)}" x2="${xLeft.toFixed(1)}" y2="${(plotBottom + 6).toFixed(1)}" stroke="${pal.border}" stroke-width="1"/>`);
  out.push(`<line x1="${xRight.toFixed(1)}" y1="${(plotTop - 6).toFixed(1)}" x2="${xRight.toFixed(1)}" y2="${(plotBottom + 6).toFixed(1)}" stroke="${pal.border}" stroke-width="1"/>`);

  // Collision-relax both left and right label stacks (minGap = 20px)
  const leftRelaxed = relaxVerticalLabels(
    items.map((it, idx) => ({ id: idx, targetY: yOf(it.startValue) })),
    plotTop,
    plotBottom,
    20,
  );
  const rightRelaxed = relaxVerticalLabels(
    items.map((it, idx) => ({ id: idx, targetY: yOf(it.endValue) })),
    plotTop,
    plotBottom,
    20,
  );

  // Draw baseline lines first so highlighted crimson lines sit cleanly on top
  const drawOrder = items
    .map((it, idx) => ({ it, idx, isHi: hasExplicitHi ? Boolean(it.highlight) : idx === maxDeltaIdx }))
    .sort((a, b) => Number(a.isHi) - Number(b.isHi));

  for (const entry of drawOrder) {
    const { it, idx, isHi } = entry;
    const y1 = yOf(it.startValue);
    const y2 = yOf(it.endValue);
    const color = isHi ? hiColor : baseColor;
    const strokeW = isHi ? 2.4 : 1.4;

    out.push(`<line x1="${xLeft.toFixed(1)}" y1="${y1.toFixed(1)}" x2="${xRight.toFixed(1)}" y2="${y2.toFixed(1)}" stroke="${color}" stroke-width="${strokeW}" stroke-linecap="round"/>`);
    out.push(`<circle cx="${xLeft.toFixed(1)}" cy="${y1.toFixed(1)}" r="3.2" fill="${color}"/>`);
    out.push(`<circle cx="${xRight.toFixed(1)}" cy="${y2.toFixed(1)}" r="3.2" fill="${color}"/>`);

    const ly1 = leftRelaxed.get(idx) ?? y1;
    if (Math.abs(ly1 - y1) > 4) {
      out.push(`<line x1="${(xLeft - 3.5).toFixed(1)}" y1="${y1.toFixed(1)}" x2="${(xLeft - 9).toFixed(1)}" y2="${ly1.toFixed(1)}" stroke="${color}" stroke-width="0.85" opacity="0.65"/>`);
    }
    const startValStr = formatNumber(it.startValue, spec.unit);
    const maxLeftChars = Math.max(8, Math.floor((xLeft - padX - 20) / 7.4) - startValStr.length - 2);
    const leftText = `${truncateLabel(it.label, maxLeftChars)}  ${startValStr}`;
    out.push(`<text x="${(xLeft - 12).toFixed(1)}" y="${(ly1 + 4.5).toFixed(1)}" text-anchor="end" font-family="${escXml(pal.fontBody)}" font-size="13.5" font-weight="${isHi ? 700 : 500}" fill="${isHi ? color : pal.axis}">${escXml(leftText)}</text>`);

    const ly2 = rightRelaxed.get(idx) ?? y2;
    if (Math.abs(ly2 - y2) > 4) {
      out.push(`<line x1="${(xRight + 3.5).toFixed(1)}" y1="${y2.toFixed(1)}" x2="${(xRight + 9).toFixed(1)}" y2="${ly2.toFixed(1)}" stroke="${color}" stroke-width="0.85" opacity="0.65"/>`);
    }
    const endValStr = formatNumber(it.endValue, spec.unit);
    const maxRightChars = Math.max(8, Math.floor((W - xRight - padX - 20) / 7.4) - endValStr.length - 2);
    const rightText = `${endValStr}  ${truncateLabel(it.label, maxRightChars)}`;
    out.push(`<text x="${(xRight + 12).toFixed(1)}" y="${(ly2 + 4.5).toFixed(1)}" text-anchor="start" font-family="${escXml(pal.fontBody)}" font-size="13.5" font-weight="${isHi ? 700 : 500}" fill="${isHi ? color : pal.axis}">${escXml(rightText)}</text>`);
  }

  return out.join("\n");
}

function renderDotPlotChart(
  points: ChartDataPoint[],
  unit: string | undefined,
  pal: StylePalette,
  W: number,
  top: number,
  bottom: number,
  opts?: { showSharePct?: boolean },
): string {
  let safePts = points.filter(p => Number.isFinite(p.value)).slice(0, 12);
  if (opts?.showSharePct) {
    safePts = safePts.filter(p => p.value > 0).sort((a, b) => b.value - a.value);
  }
  if (!safePts.length) return "";

  const totalPos = safePts.reduce((acc, p) => acc + Math.max(0, p.value), 0);
  const isPercentOf100 = (unit || "").trim() === "%" && Math.abs(totalPos - 100) <= 3;
  const formatDotVal = (v: number): string => {
    if (opts?.showSharePct && totalPos > 0 && !isPercentOf100) {
      const pct = Math.round((v / totalPos) * 100);
      return `${formatNumber(v, unit)} (${pct}%)`;
    }
    return formatNumber(v, unit);
  };

  const formattedVals = safePts.map(p => formatDotVal(p.value));
  const longest = Math.max(...safePts.map(p => String(p.label || "").trim().length), 10);
  const left = Math.min(280, Math.max(176, Math.round(longest * 8.2 + 30)));
  const maxValW = Math.max(...formattedVals.map(s => labelWidth(s, 14)), 64);
  const right = W - Math.min(188, Math.max(96, maxValW + 26));
  const chartW = Math.max(180, right - left);

  const dataMin = Math.min(...safePts.map(p => p.value));
  const dataMax = Math.max(...safePts.map(p => p.value));
  const rawSpan = dataMax - dataMin;
  const scaleMin = dataMin >= 0 && dataMax > 0 && dataMin <= dataMax * 0.35
    ? 0
    : rawSpan > 1e-9
      ? dataMin - rawSpan * 0.08
      : dataMin - 1;
  const scaleMax = rawSpan > 1e-9 ? dataMax : dataMax + 1;
  const scaleSpan = Math.max(1e-6, scaleMax - scaleMin);
  const xOf = (v: number) =>
    rawSpan > 1e-9
      ? left + ((v - scaleMin) / scaleSpan) * chartW
      : left + chartW / 2;

  const axisY = bottom - 22;
  const plotH = Math.max(110, axisY - top - 12);
  const rowH = plotH / safePts.length;
  const maxCharsPerLine = Math.max(14, Math.floor((left - 24) / 8.3));

  const hasExplicitHi = safePts.some(p => Boolean(p.highlight));
  const leaderIdx = hasExplicitHi
    ? -1
    : safePts.reduce((best, p, i) => (p.value > safePts[best].value ? i : best), 0);
  const hiColor = pal.tufte ? (pal.primary || "#A62C2B") : pal.primary;
  const out: string[] = [];

  // Rows: direct category label, whisper-thin dashed leader hairline, solid dot, direct value label
  safePts.forEach((p, idx) => {
    const cy = top + 6 + idx * rowH + rowH / 2;
    const cx = xOf(p.value);
    const isHi = hasExplicitHi ? Boolean(p.highlight) : idx === leaderIdx;
    const dotColor = p.value < 0 ? "#991B1B" : isHi ? hiColor : "#374151";
    const wrapped = wrapLabelLines(p.label, maxCharsPerLine, 2);

    out.push(renderWrappedText({
      x: left - 14,
      y: cy + 5,
      lines: wrapped,
      lineHeight: 16.5,
      anchor: "end",
      fontFamily: pal.fontBody,
      fontSize: 14.5,
      fontWeight: isHi ? 700 : 500,
      fill: isHi ? pal.title : pal.axis,
      verticalCenter: true,
    }));

    if (cx > left + 7) {
      out.push(`<line x1="${left.toFixed(1)}" y1="${cy.toFixed(1)}" x2="${(cx - 7).toFixed(1)}" y2="${cy.toFixed(1)}" stroke="#E2DFD7" stroke-width="1" stroke-dasharray="2 3"/>`);
    }
    out.push(`<circle cx="${cx.toFixed(1)}" cy="${cy.toFixed(1)}" r="5.5" fill="${dotColor}"/>`);
    out.push(`<text x="${(cx + 11).toFixed(1)}" y="${(cy + 4.5).toFixed(1)}" text-anchor="start" font-family="${escXml(pal.fontBody)}" font-size="14" font-weight="${isHi ? 700 : 600}" fill="${p.value < 0 ? "#991B1B" : isHi ? pal.title : pal.axis}">${escXml(formattedVals[idx])}</text>`);
  });

  // Tufte Range-Frame X-Axis spanning strictly from min(values) to max(values)
  const xMin = xOf(dataMin);
  const xMax = xOf(dataMax);
  out.push(`<line x1="${xMin.toFixed(1)}" y1="${axisY.toFixed(1)}" x2="${xMax.toFixed(1)}" y2="${axisY.toFixed(1)}" stroke="${pal.axis}" stroke-width="1"/>`);
  out.push(`<line x1="${xMin.toFixed(1)}" y1="${axisY.toFixed(1)}" x2="${xMin.toFixed(1)}" y2="${(axisY + 5).toFixed(1)}" stroke="${pal.axis}" stroke-width="1"/>`);
  out.push(`<text x="${xMin.toFixed(1)}" y="${(axisY + 19).toFixed(1)}" text-anchor="middle" font-family="${escXml(pal.fontBody)}" font-size="12.5" fill="${pal.axis}">${escXml(formatNumber(dataMin, unit))}</text>`);
  if (Math.abs(xMax - xMin) >= 36) {
    out.push(`<line x1="${xMax.toFixed(1)}" y1="${axisY.toFixed(1)}" x2="${xMax.toFixed(1)}" y2="${(axisY + 5).toFixed(1)}" stroke="${pal.axis}" stroke-width="1"/>`);
    out.push(`<text x="${xMax.toFixed(1)}" y="${(axisY + 19).toFixed(1)}" text-anchor="middle" font-family="${escXml(pal.fontBody)}" font-size="12.5" fill="${pal.axis}">${escXml(formatNumber(dataMax, unit))}</text>`);
  }

  return out.join("\n");
}

/**
 * Renders a compact word-sized Tufte inline sparkline SVG for prose or table cells.
 * Returns empty string if fewer than 2 finite points are provided.
 */
export function renderInlineSparklineSVG(
  values: number[],
  opts?: { width?: number; height?: number; accentHex?: string; inkHex?: string; showMinMax?: boolean; label?: string },
): string {
  const pts = (Array.isArray(values) ? values : []).filter(Number.isFinite).slice(0, 60);
  if (pts.length < 2) return "";

  const w = Math.max(24, Math.min(320, Math.round(Number.isFinite(opts?.width) ? Number(opts!.width) : 72)));
  const h = Math.max(10, Math.min(80, Math.round(Number.isFinite(opts?.height) ? Number(opts!.height) : 18)));
  const accent = opts?.accentHex && isValidHexColor(opts.accentHex) ? opts.accentHex : "#A62C2B";
  const ink = opts?.inkHex && isValidHexColor(opts.inkHex) ? opts.inkHex : "#444444";
  const showMinMax = opts?.showMinMax !== false;

  const padX = 3;
  const padY = 3;
  const innerW = Math.max(4, w - padX * 2);
  const innerH = Math.max(4, h - padY * 2);

  let minVal = pts[0];
  let maxVal = pts[0];
  let minIdx = 0;
  let maxIdx = 0;
  for (let i = 1; i < pts.length; i++) {
    if (pts[i] < minVal) {
      minVal = pts[i];
      minIdx = i;
    }
    if (pts[i] > maxVal) {
      maxVal = pts[i];
      maxIdx = i;
    }
  }
  const span = maxVal - minVal;
  const coords = pts.map((v, i) => ({
    x: padX + (innerW * i) / (pts.length - 1),
    y: span > 1e-9 ? padY + innerH * (1 - (v - minVal) / span) : padY + innerH / 2,
  }));

  const polyPoints = coords.map(c => `${c.x.toFixed(1)},${c.y.toFixed(1)}`).join(" ");
  const last = coords[coords.length - 1];
  const aria = opts?.label?.trim()
    ? opts.label.trim()
    : `Sparkline trend from ${formatNumber(pts[0])} to ${formatNumber(pts[pts.length - 1])}`;

  const parts: string[] = [
    `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ${w} ${h}" width="${w}" height="${h}" class="tufte-sparkline" role="img" aria-label="${escXml(aria)}" style="display:inline-block;vertical-align:middle;overflow:visible">`,
    `<polyline points="${polyPoints}" fill="none" stroke="${ink}" stroke-width="1.25" stroke-linecap="round" stroke-linejoin="round"/>`,
  ];

  if (showMinMax && span > 1e-9) {
    if (minIdx !== pts.length - 1) {
      parts.push(`<circle cx="${coords[minIdx].x.toFixed(1)}" cy="${coords[minIdx].y.toFixed(1)}" r="1.6" fill="#666666"/>`);
    }
    if (maxIdx !== pts.length - 1 && maxIdx !== minIdx) {
      parts.push(`<circle cx="${coords[maxIdx].x.toFixed(1)}" cy="${coords[maxIdx].y.toFixed(1)}" r="1.6" fill="#666666"/>`);
    }
  }
  parts.push(`<circle cx="${last.x.toFixed(1)}" cy="${last.y.toFixed(1)}" r="2.2" fill="${accent}"/>`);
  parts.push(`</svg>`);
  return parts.join("");
}

/**
 * Automated Tufte visual integrity auditor inspecting chart specs for generic non-finding titles,
 * donut auto-promotion, palette/category overcrowding, mixed-unit Lie Factor risk, and missing/invalid data.
 */
export function auditTufteChartSpec(spec: PublicationChartSpec): TufteIntegrityReport {
  const issues: string[] = [];
  const autoFixesApplied: string[] = [];

  const title = String(spec?.title || "").trim();
  if (!title) {
    issues.push("Missing chart title; provide a declarative finding-first title.");
  } else {
    const startsGeneric = /^(?:chart|graph|figure|overview|comparison|summary)\b/i.test(title);
    const endsByDimension = /\bby\s+(?:year|month|quarter|category|region)s?\s*$/i.test(title);
    const hasNumber = /\d/.test(title);
    const hasFindingVerb = /\b(?:rose|fell|grew|surged|dropped|declined|exceeds|exceeded|outperforms|outperformed|leads|led|doubles|doubled|triples|tripled|reaches|reached|cut|cuts|drives|drove|dominates|dominated|lags|lagged|beats|beat|rises|falls|grows|shrinks|shrank|captures|captured|accounts|accounted|outpaces|outpaced|diverges|diverge|converges|converge|widens|widened|narrows|narrowed|accelerates|accelerated|slows|slowed|rivals|surpasses|surpassed)\b/i.test(title);
    if (startsGeneric || (endsByDimension && !hasNumber && !hasFindingVerb)) {
      issues.push("Generic non-finding title; rewrite as a declarative finding with a verb or concrete magnitude.");
    }
  }

  if (spec.kind === "donut") {
    autoFixesApplied.push("Donut chart auto-promoted to Cleveland dot plot under Crispy style (zero ring, zero legend box).");
    if (spec.points?.some(p => Number.isFinite(p.value) && p.value < 0)) {
      issues.push("Donut chart contains negative values; part-to-whole shares require strictly positive values.");
    }
  }

  if (spec.series && spec.series.length > 4) {
    issues.push(`Series count (${spec.series.length}) exceeds Tufte palette cap of 4; split into small multiples.`);
  }

  if (spec.points && spec.points.length > 10) {
    issues.push(`Point count (${spec.points.length}) exceeds 10 categories; consolidate tail categories or use small multiples.`);
  }

  if (spec.slopeItems && spec.slopeItems.length > 10) {
    issues.push(`Slopegraph item count (${spec.slopeItems.length}) exceeds 10; focus on key comparisons.`);
  }

  if (spec.kind === "smallMultiples" && spec.panels && spec.panels.length >= 2) {
    const normUnit = (u?: string) => String(u ?? spec.unit ?? "").trim().toLowerCase();
    const distinctUnits = new Set(spec.panels.map(p => normUnit(p.unit)));
    if (distinctUnits.size > 1) {
      issues.push(`Small multiples panels mix units (${[...distinctUnits].map(u => u || "unitless").join(", ")}); explicit per-panel scale tags are required to avoid Lie Factor distortion.`);
    }
  }

  // Validate presence of finite data points for each chart kind
  if (spec.points?.some(p => !Number.isFinite(p.value))) {
    issues.push("Chart points contain missing or non-finite numeric values.");
  }

  if (spec.kind === "line") {
    const catLen = spec.categories?.length ?? 0;
    const seriesCount = spec.series?.length ?? 0;
    if (catLen < 2 || seriesCount < 1) {
      issues.push("Line chart requires at least 2 categories and 1 data series.");
    } else if (spec.series!.some(s => (s.values || []).slice(0, catLen).filter(Number.isFinite).length < catLen)) {
      issues.push("Line chart series contains missing or non-finite data points.");
    }
  } else if (spec.kind === "slopegraph") {
    const validSlopeItems = (spec.slopeItems || []).filter(
      it => Number.isFinite(it.startValue) && Number.isFinite(it.endValue),
    ).length;
    const validSeriesFallback = (spec.series || []).filter(
      s => (s.values || []).filter(Number.isFinite).length >= 2,
    ).length;
    if (validSlopeItems < 2 && validSeriesFallback < 2) {
      issues.push("Slopegraph requires at least 2 items with finite start and end values.");
    }
  } else if (spec.kind === "smallMultiples") {
    const validPanels = (spec.panels || []).filter(
      p => Array.isArray(p.categories) && Array.isArray(p.values) && p.categories.length >= 2 && p.values.filter(Number.isFinite).length >= 2,
    ).length;
    if (validPanels < 2) {
      issues.push("Small multiples chart requires at least 2 populated panels.");
    }
  } else if (spec.kind === "timeline") {
    const validMilestones = (spec.milestones || []).filter(m => String(m?.label || "").trim().length > 0).length;
    const validPts = (spec.points || []).filter(p => Number.isFinite(p.value)).length;
    if (validMilestones < 2 && validPts < 2) {
      issues.push("Timeline chart requires at least 2 milestones.");
    }
  } else if (spec.kind === "flow") {
    const validNodes = (spec.nodes || []).filter(n => String(n?.id || "").trim() && String(n?.label || "").trim()).length;
    if (validNodes < 2) {
      issues.push("Flow diagram requires at least 2 nodes.");
    }
  } else {
    const minNeeded = (spec.kind === "donut" || spec.kind === "waterfall" || spec.kind === "dotPlot") ? 2 : 1;
    const finitePts = (spec.points || []).filter(p => Number.isFinite(p.value)).length;
    const seriesFallback = (spec.categories?.length ?? 0) >= 2 && ((spec.series?.[0]?.values || []).filter(Number.isFinite).length >= 2);
    if (finitePts < minNeeded && !seriesFallback) {
      issues.push(`Chart kind "${spec.kind}" is missing required finite data points.`);
    }
  }

  return {
    passed: issues.length === 0,
    issues,
    autoFixesApplied,
  };
}

/**
 * Composites a text-free transparent RGBA cutout from Nano Banana 3 onto a clean 960x640 (3:2)
 * borderless flat SVG canvas with quiet hairline leader lines, white-ringed focal target dots,
 * and unboxed left/right margin labels (auto-relaxed to guarantee zero text collisions).
 */
export function renderAnnotatedCutoutSVG(
  spec: AnnotatedCutoutSpec,
  style: ReportStyle = "editorial",
  opts?: { canvasBgHex?: string; brandKit?: BrandKit },
): string {
  const basePal = REPORT_STYLE_PALETTES[style] || REPORT_STYLE_PALETTES.editorial;
  const pal = subtractivePalette(basePal, opts?.canvasBgHex, opts?.brandKit);
  const W = 960;
  const H = 640;
  const padX = 24;
  const cleanTitle = spec.title?.trim() ? truncateLabel(spec.title.trim(), 74) : "";
  const subjectTop = cleanTitle ? 74 : 26;
  const subjectBottom = H - 24;

  const validCallouts = (spec.callouts || [])
    .filter(c => String(c?.label || "").trim().length > 0 && Number.isFinite(c?.targetX) && Number.isFinite(c?.targetY))
    .slice(0, 8);
  const leftCallouts = validCallouts.filter(c => c.side === "left").slice(0, 4);
  const rightCallouts = validCallouts.filter(c => c.side !== "left").slice(0, 4);

  const hasLeft = leftCallouts.length > 0;
  const hasRight = rightCallouts.length > 0;
  const leftMarginW = hasLeft ? 222 : 44;
  const rightMarginW = hasRight ? 222 : 44;
  const imgX = leftMarginW + 18;
  const imgW = Math.max(320, W - leftMarginW - rightMarginW - 36);
  const imgY = subjectTop;
  const imgH = subjectBottom - subjectTop;

  const safeMime = /^image\/(png|webp|jpeg|jpg)$/i.test(spec.imageMimeType)
    ? spec.imageMimeType.toLowerCase()
    : "image/png";
  const dataUri = `data:${safeMime};base64,${spec.imageData.toString("base64")}`;

  const clamp01 = (v: number) => Math.max(0.06, Math.min(0.94, v));

  // Distribute callout label Y positions in open margin so labels never overlap or clip canvas
  const layoutMarginSide = (
    items: AnnotatedCutoutCallout[],
  ): Array<{ callout: AnnotatedCutoutCallout; tx: number; ty: number; ly: number }> => {
    const mapped = items
      .map(callout => ({
        callout,
        tx: imgX + clamp01(callout.targetX) * imgW,
        ty: imgY + clamp01(callout.targetY) * imgH,
        ly: imgY + clamp01(callout.targetY) * imgH,
      }))
      .sort((a, b) => a.ty - b.ty);
    if (!mapped.length) return [];

    const minY = subjectTop + 34;
    const maxY = H - 46;
    const minGap = mapped.length >= 4 ? 72 : 84;

    // Forward pass: push down overlapping items
    mapped[0].ly = Math.max(minY, Math.min(maxY, mapped[0].ly));
    for (let i = 1; i < mapped.length; i++) {
      mapped[i].ly = Math.max(mapped[i].ly, mapped[i - 1].ly + minGap);
    }
    // Backward pass: pull up if last item exceeds maxY
    if (mapped[mapped.length - 1].ly > maxY) {
      mapped[mapped.length - 1].ly = maxY;
      for (let i = mapped.length - 2; i >= 0; i--) {
        mapped[i].ly = Math.min(mapped[i].ly, mapped[i + 1].ly - minGap);
      }
      if (mapped[0].ly < minY) {
        const evenGap = (maxY - minY) / Math.max(1, mapped.length - 1);
        mapped.forEach((m, i) => {
          m.ly = minY + i * evenGap;
        });
      }
    }
    return mapped;
  };

  const laidLeft = layoutMarginSide(leftCallouts);
  const laidRight = layoutMarginSide(rightCallouts);

  const out: string[] = [
    `<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" viewBox="0 0 ${W} ${H}" width="${W}" height="${H}" role="img" aria-label="${escXml(cleanTitle || "Annotated cutaway diagram")}" style="font-variant-numeric: tabular-nums;">`,
    `<rect x="0" y="0" width="${W}" height="${H}" fill="${pal.bg}"/>`,
  ];

  if (cleanTitle) {
    out.push(`<text x="${padX}" y="40" font-family="${escXml(pal.fontHeading)}" font-size="22" font-weight="700" fill="${pal.title}">${escXml(cleanTitle)}</text>`);
  }

  // Unstretched transparent RGBA cutout centered cleanly on flat ground
  out.push(`<image x="${imgX.toFixed(1)}" y="${imgY.toFixed(1)}" width="${imgW.toFixed(1)}" height="${imgH.toFixed(1)}" preserveAspectRatio="xMidYMid meet" href="${dataUri}" xlink:href="${dataUri}"/>`);

  const renderCallout = (
    item: { callout: AnnotatedCutoutCallout; tx: number; ty: number; ly: number },
    side: "left" | "right",
  ) => {
    const isHi = Boolean(item.callout.highlight);
    const stroke = isHi ? pal.primary : "#8B9096";
    const labelAnchor: "end" | "start" = side === "left" ? "end" : "start";
    const textX = side === "left" ? leftMarginW - 10 : W - rightMarginW + 10;
    const lineStartX = side === "left" ? leftMarginW - 2 : W - rightMarginW + 2;
    const elbowX = side === "left" ? imgX - 4 : imgX + imgW + 4;

    // Subtle white knockout behind leader line + quiet hairline leader
    const points = `${lineStartX.toFixed(1)},${item.ly.toFixed(1)} ${elbowX.toFixed(1)},${item.ly.toFixed(1)} ${item.tx.toFixed(1)},${item.ty.toFixed(1)}`;
    out.push(`<polyline points="${points}" fill="none" stroke="${pal.bg}" stroke-width="3.6" stroke-linejoin="round" stroke-linecap="round"/>`);
    out.push(`<polyline points="${points}" fill="none" stroke="${stroke}" stroke-width="${isHi ? 1.6 : 1.2}" stroke-linejoin="round" stroke-linecap="round"/>`);

    // Focal dot with crisp white halo ring so it remains visible over dark/bright cutouts
    out.push(`<circle cx="${item.tx.toFixed(1)}" cy="${item.ty.toFixed(1)}" r="5.4" fill="${pal.bg}"/>`);
    out.push(`<circle cx="${item.tx.toFixed(1)}" cy="${item.ty.toFixed(1)}" r="3.2" fill="${isHi ? pal.primary : pal.title}"/>`);

    const labelLines = wrapLabelLines(item.callout.label, 22, 2);
    const detailLines = item.callout.detail ? wrapLabelLines(item.callout.detail, 26, 2) : [];

    out.push(renderWrappedText({
      x: textX,
      y: detailLines.length > 0 ? item.ly - 4 : item.ly + 4,
      lines: labelLines,
      lineHeight: 16.5,
      anchor: labelAnchor,
      fontFamily: pal.fontBody,
      fontSize: 13.8,
      fontWeight: isHi ? 700 : 600,
      fill: isHi ? pal.primary : pal.title,
      verticalCenter: detailLines.length === 0,
      haloBg: pal.bg,
      haloWidth: 4,
    }));

    if (detailLines.length > 0) {
      out.push(renderWrappedText({
        x: textX,
        y: item.ly + (labelLines.length * 16.5) - 2,
        lines: detailLines,
        lineHeight: 14.5,
        anchor: labelAnchor,
        fontFamily: pal.fontBody,
        fontSize: 11.8,
        fill: pal.subtitle,
        haloBg: pal.bg,
        haloWidth: 4,
      }));
    }
  };

  laidLeft.forEach(item => renderCallout(item, "left"));
  laidRight.forEach(item => renderCallout(item, "right"));

  out.push(`</svg>`);
  return out.join("\n");
}

if (import.meta.url && process.argv[1] === fileURLToPath(import.meta.url)) {
  const bar = renderPublicationChartSVG({
    kind: "bar",
    title: "Energy Density Comparison",
    unit: "Wh/kg",
    points: [
      { label: "LFP", value: 180 },
      { label: "NMC 811", value: 280 },
      { label: "Solid-State", value: 450, highlight: true },
    ],
    sourceNote: "Source: DOE Battery Report [1]",
  }, "consulting");
  assert.ok(bar.startsWith("<svg ") && bar.includes("450 Wh/kg") && bar.includes("Solid-State"));

  const line = renderPublicationChartSVG({
    kind: "line",
    title: "Cost Curve",
    unit: "$",
    categories: ["2024", "2026", "2028", "2030"],
    series: [{ name: "Pack $/kWh", values: [115, 92, 74, 60] }],
  }, "academic");
  assert.ok(line.includes("<path d=\"M ") && line.includes("$60"));

  // Donut with "%" summing to 100 MUST NOT double-print "45% (45%)"
  const donut = renderPublicationChartSVG({
    kind: "donut",
    title: "Electricity Mix 2050",
    unit: "%",
    points: [
      { label: "Renewables", value: 60 },
      { label: "Natural Gas", value: 20 },
      { label: "Coal", value: 10 },
      { label: "Nuclear", value: 10 },
    ],
  }, "minimalist");
  assert.ok(donut.includes("60%") && donut.includes("TOTAL") && !donut.includes("60% (60%)"), "Donut % must never double-print 60% (60%)");

  // All-negative horizontal bar (e.g., GDP contraction) MUST render real signed bars, NEVER 0%
  const negHoriz = renderPublicationChartSVG({
    kind: "horizontalBar",
    title: "Projected GDP Impact by 2050",
    unit: "%",
    points: [
      { label: "ASEAN", value: -37.4, highlight: true },
      { label: "Middle East & Africa", value: -27.6 },
      { label: "Europe", value: -10.5 },
      { label: "North America", value: -9.5 },
    ],
  }, "academic");
  assert.ok(negHoriz.includes("-37.4%") && negHoriz.includes("-9.5%"), "All-negative horizontalBar must display exact negative values");
  assert.ok(!negHoriz.includes(">1%<"), "All-negative horizontalBar must not collapse X-axis to 0%-1%");

  // Mixed positive + negative horizontal bar
  const mixedHoriz = renderPublicationChartSVG({
    kind: "horizontalBar",
    title: "Net Regional Yield Change",
    unit: "%",
    points: [
      { label: "Tropics", value: -18 },
      { label: "Northern Latitudes", value: 8 },
    ],
  }, "consulting");
  assert.ok(mixedHoriz.includes("-18%") && mixedHoriz.includes("8%"));

  const longLabels = renderPublicationChartSVG({
    kind: "bar",
    title: "SWE-bench Verified Resolution Rate",
    unit: "%",
    points: [
      { label: "Gemini 3.8 Flash (Standard Loop)", value: 78 },
      { label: "Gemini 3.1 Pro (Multi-Agent)", value: 86 },
      { label: "Gemini 4 Neon (Autonomous SDLC)", value: 92, highlight: true },
    ],
  }, "consulting");
  assert.ok(longLabels.includes("Gemini 3.8 Flash") && longLabels.includes("Gemini 4 Neon") && !longLabels.includes("Gemini 3.8 Fl…"));

  const waterfall = renderPublicationChartSVG({
    kind: "waterfall",
    title: "Inference Cost Bridge ($/M tokens)",
    unit: "$",
    points: [
      { label: "Baseline", value: 12 },
      { label: "Prompt Cache", value: -4.2 },
      { label: "Flash Routing", value: -3.5 },
      { label: "Guardrails", value: 0.7 },
      { label: "Net Cost", value: 5.0, highlight: true },
    ],
  }, "consulting", { canvasBgHex: "#F7FAFC", borderless: true });
  assert.ok(waterfall.includes("-$4.2") && waterfall.includes("+$0.7") && waterfall.includes("stroke-dasharray=\"4,3\"") && waterfall.includes("fill=\"#F7FAFC\"") && !waterfall.includes("stroke=\"#CBD5E1\""));

  // Waterfall 50 Gt -> 0 Gt Net Zero: Y-axis MUST tighten to 60 Gt (never 100 Gt!) and keep -13 Gt visible
  const netZeroWaterfall = renderPublicationChartSVG({
    kind: "waterfall",
    title: "Global Emissions Reduction Pathway to 2050",
    unit: "Gt",
    points: [
      { label: "Current Baseline", value: 50 },
      { label: "Clean Electricity", value: -15 },
      { label: "Transport", value: -10 },
      { label: "Industry & Ag", value: -12 },
      { label: "Carbon Sinks", value: -13 },
      { label: "Net Zero Target", value: 0, highlight: true },
    ],
  }, "academic", { canvasBgHex: "#FCFCFA", borderless: true });
  assert.ok(netZeroWaterfall.includes("60 Gt") && !netZeroWaterfall.includes("100 Gt"), "50 Gt waterfall must scale Y-axis to 60 Gt, not 100 Gt");
  assert.ok(netZeroWaterfall.includes("-13 Gt") && netZeroWaterfall.includes("0 Gt"), "Final negative step and 0 Gt target must both be visibly labeled");

  const slide = { title: "Median home values", inkHex: "#0C182E", mutedInkHex: "#465168", accentHex: "#5542CF" };
  for (const kind of ["bar", "horizontalBar", "line", "donut", "waterfall"] as const) {
    const spec = {
      kind, title: "A & B", sourceNote: "Source: A & B",
      categories: ["A", "B"], series: [{ name: "Total", values: [60, 40] }],
      points: [{ label: "A", value: 60 }, { label: "B", value: 40 }],
    };
    const report = renderPublicationChartSVG(spec);
    const reused = reportChartForSlide(report);
    assert.match(report, /rx="12"/);
    assert.deepEqual(reused.match(/<text\b[^>]*>.*?<\/text>/g), report.match(/<text\b[^>]*>.*?<\/text>/g));
    assert.equal(reportChartForSlide(reused), reused);
    for (const chart of [reused, renderPublicationChartSVG(spec, "editorial", { slide })]) {
      assert.doesNotMatch(chart, /<rect\b[^>]*\sr[xy]=/, kind);
      assert.doesNotMatch(chart, /<rect x="0" y="0"[^>]*(?:stroke=|height="5")|<line x1="32" y1="488"/, kind);
    }
  }
  const housing: PublicationChartSpec = {
    kind: "horizontalBar", title: "Median Home Values", unit: "$",
    sourceNote: "Source: U.S. News & World Report",
    points: [
      { label: "The Woodlands, TX", value: 472800 },
      { label: "Midland, MI", value: 206176 },
      { label: "Weirton, WV", value: 124700 },
      { label: "Altoona, PA", value: 115035 },
    ],
  };
  const rows = renderPublicationChartSVG(housing, "editorial", { slide });
  assert.ok(rows.includes('viewBox="0 0 900 640"') && !rows.includes(">Median Home Values<"));
  assert.ok(!/ rx=|<line |Georgia/.test(rows), "Slide bars must have no frame, rule, rounded ends or serif header");
  assert.equal(rows.match(/fill="#5542CF"/g)?.length, 4, "One series should use a single accent");
  assert.ok(rows.includes("The Woodlands, TX") && rows.includes("$206.2K") && rows.includes("Source: U.S. News &amp; World Report"));

  // One common scale for bars and benchmark, including benchmarks above every value.
  const benchmark = { label: "U.S. median", value: 360000 };
  assert.equal(renderPublicationChartSVG({ ...housing, benchmark }), renderPublicationChartSVG(housing));
  assert.equal(renderPublicationChartSVG({ ...housing, benchmark: { ...benchmark, value: NaN } }, "editorial", { slide }), rows);
  for (const value of [360000, 600000]) {
    const chart = renderPublicationChartSVG({ ...housing, benchmark: { ...benchmark, value } },
      "editorial", { slide: { ...slide, wide: value === 600000 } });
    assert.ok(chart.includes(value === 360000 ? "U.S. median $360K" : "U.S. median $600K"));
    const [, start, length] = chart.match(/<rect x="([1-9][\d.]*)" y="[\d.]+" width="([\d.]+)"/)!;
    const [, x] = chart.match(/<line x1="([\d.]+)" x2="\1"/)!;
    assert.ok(Math.abs(Number(x) - (Number(start) + Number(length) * value / 472800)) < 0.15);
  }

  const wide = renderPublicationChartSVG({
    kind: "horizontalBar", title: "Change", unit: "$",
    points: [{ label: "Income", value: 0.001 }, { label: "Cost", value: -0.002 }, { label: "Flat", value: 0 }],
  }, "technical", { canvasBgHex: "#0E173B", slide: { ...slide, wide: true, inkHex: "#FFFFFF" } });
  assert.ok(wide.includes('viewBox="0 0 1600 640"') && wide.includes('fill="#FFFFFF"'));
  assert.ok(wide.includes("-$0.002") && wide.includes("$0.001") && wide.includes('width="0.0"'));

  // Subtractive craft mode (3:2 960x640 borderless pure #FFFFFF, tabular-nums, single accent + neutral gray, no subtitle/in-canvas source)
  const subBar = renderPublicationChartSVG({
    kind: "bar",
    title: "Solid-state cells reach 450 Wh/kg",
    subtitle: "This subtitle must be omitted in subtractive mode",
    unit: "Wh/kg",
    sourceNote: "Source: DOE 2026 [1]",
    points: [
      { label: "LFP", value: 180 },
      { label: "NMC 811", value: 280 },
      { label: "Solid-State", value: 450, highlight: true },
    ],
  }, "consulting", { subtractive: true });
  assert.ok(subBar.includes('viewBox="0 0 960 640"'), "Subtractive chart must use 3:2 960x640 canvas");
  assert.ok(subBar.includes("font-variant-numeric: tabular-nums"), "Subtractive chart must enable tabular-nums");
  assert.ok(subBar.includes('fill="#FFFFFF"'), "Subtractive chart must default to pure #FFFFFF ground");
  assert.ok(!subBar.includes('rx="12"') && !subBar.includes('height="5"'), "Subtractive chart must omit card chrome & top accent bar");
  assert.ok(!subBar.includes("This subtitle must be omitted") && !subBar.includes("Source: DOE 2026"), "Subtractive chart must omit subtitle & in-canvas source footer");
  assert.ok(subBar.includes('fill="#CBD5E1"') && subBar.includes('paint-order="stroke"'), "Subtractive chart must mute non-highlighted bars and add text halos");

  // New SVG families: timeline, flow, smallMultiples
  const timelineSvg = renderPublicationChartSVG({
    kind: "timeline",
    title: "Solid-state manufacturing milestones",
    milestones: [
      { date: "2024", label: "Pilot line", detail: "100 MWh cell sampling" },
      { date: "2026", label: "Dry cathode", detail: "400 Wh/kg automotive spec", highlight: true },
      { date: "2028", label: "Gigafactory", detail: "20 GWh commercial scale" },
    ],
  }, "technical", { subtractive: true });
  assert.ok(timelineSvg.includes("Pilot line") && timelineSvg.includes("2026") && timelineSvg.includes("Gigafactory"));

  const flowSvg = renderPublicationChartSVG({
    kind: "flow",
    title: "Verification loop catches raster defects before embed",
    nodes: [
      { id: "plan", label: "Route visual", sublabel: "SVG vs cutout vs direct", lane: 0 },
      { id: "gen", label: "Generate asset", sublabel: "Nano Banana 3 (2K)", lane: 1, highlight: true },
      { id: "qa", label: "Vision QA", sublabel: "Max 1 targeted fix", lane: 2 },
    ],
    edges: [
      { from: "plan", to: "gen", label: "brief" },
      { from: "gen", to: "qa", label: "PNG" },
    ],
  }, "consulting", { subtractive: true });
  assert.ok(flowSvg.includes("Route visual") && flowSvg.includes("meeker-flow-arrow") && flowSvg.includes("Max 1 targeted fix"));

  const smSvg = renderPublicationChartSVG({
    kind: "smallMultiples",
    title: "Latency and cost diverge across model tiers",
    panels: [
      { title: "Median Latency", unit: "ms", categories: ["Hydrogen", "Neon", "Carbon"], values: [180, 520, 1140], highlightIndex: 0 },
      { title: "Input Cost", unit: "$", categories: ["Hydrogen", "Neon", "Carbon"], values: [0.3, 1.5, 4.0], highlightIndex: 0 },
    ],
  }, "minimalist", { subtractive: true });
  assert.ok(smSvg.includes("Median Latency") && smSvg.includes("180 ms") && smSvg.includes("$0.3"));

  // Annotated transparent cutout compositor (image + code)
  const cutoutSvg = renderAnnotatedCutoutSVG({
    title: "Solid-state pouch cell cross-section",
    imageData: Buffer.from("fake-rgba-png"),
    imageMimeType: "image/png",
    callouts: [
      { label: "Lithium metal anode", detail: "20 um foil layer", side: "left", targetX: 0.3, targetY: 0.28, highlight: true },
      { label: "Sulfide electrolyte", detail: "Solid ceramic separator", side: "left", targetX: 0.48, targetY: 0.30 },
      { label: "High-Ni cathode", detail: "Dry-coated NMC 811", side: "right", targetX: 0.72, targetY: 0.55 },
      { label: "Pouch seal", detail: "Aluminum laminate", side: "right", targetX: 0.82, targetY: 0.80 },
    ],
  }, "technical");
  assert.ok(cutoutSvg.includes('viewBox="0 0 960 640"'));
  assert.ok(cutoutSvg.includes("data:image/png;base64,") && cutoutSvg.includes("xlink:href="));
  assert.ok(cutoutSvg.includes("<polyline ") && cutoutSvg.includes("Lithium metal anode") && cutoutSvg.includes("High-Ni cathode"));
  // Verify close left-side targetY (0.28 and 0.30) were relaxed apart to prevent label overlap
  const leftYs = [...new Set([...cutoutSvg.matchAll(/<polyline points="220\.0,([\d.]+)/g)].map(m => Number(m[1])))];
  assert.ok(leftYs.length === 2 && Math.abs(leftYs[1] - leftYs[0]) >= 60, `Expected relaxed callout spacing, got ${leftYs}`);

  // --- Crispy / Tufte Engine Upgrades Self-Checks ---

  // Rule 1: Crispy multi-series line chart (zero top legend, range-frame y-axis, collision-relaxed right-edge direct labels, endpoint dots only)
  const tufteLine = renderPublicationChartSVG({
    kind: "line",
    title: "AI Capex Surged to $300B While Legacy IT Flattened",
    unit: "$",
    categories: ["2023", "2024", "2025", "2026"],
    series: [
      { name: "AI Capex", values: [90_000_000_000, 150_000_000_000, 230_000_000_000, 300_000_000_000] },
      { name: "Cloud Infra", values: [180_000_000_000, 215_000_000_000, 260_000_000_000, 295_000_000_000] },
      { name: "Legacy IT", values: [275_000_000_000, 282_000_000_000, 288_000_000_000, 291_000_000_000] },
      { name: "On-Prem", values: [110_000_000_000, 98_000_000_000, 88_000_000_000, 80_000_000_000] },
    ],
  }, "tufte");
  assert.ok(tufteLine.includes("font-variant-numeric: tabular-nums"), "Tufte SVG must enable tabular-nums");
  assert.ok(!tufteLine.includes('r="6"'), "Crispy line chart must omit top legend circles");
  assert.ok(!tufteLine.includes('stroke="#EAEAEA"'), "Crispy line chart must omit full background gray gridlines");
  assert.ok(tufteLine.includes("AI Capex · $300B") && tufteLine.includes("Cloud Infra · $295B") && tufteLine.includes("On-Prem · $80B"), "Crispy line chart must render direct right-edge Series · EndValue labels");
  assert.ok(tufteLine.includes('stroke="#A62C2B" stroke-width="2.8"') && tufteLine.includes('stroke="#355C7D" stroke-width="2.1"') && tufteLine.includes('stroke="#6B7280" stroke-width="1.8"') && tufteLine.includes('stroke="#9CA3AF" stroke-width="1.8"'), "Crispy line chart must apply Gray-First + crimson/slate/gray hierarchy");
  assert.equal((tufteLine.match(/<circle /g) || []).length, 8, "Crispy 4-series line chart must draw ONLY first & last endpoint dots (8 total)");
  const rightLabelYs = [...tufteLine.matchAll(/<text x="742\.0" y="([\d.]+)" text-anchor="start"/g)].map(m => Number(m[1])).sort((a, b) => a - b);
  assert.equal(rightLabelYs.length, 4, `Expected 4 right-edge direct labels at x=742.0, got ${rightLabelYs.length}`);
  for (let i = 1; i < rightLabelYs.length; i++) {
    assert.ok(rightLabelYs[i] - rightLabelYs[i - 1] >= 19.5, `Crispy line labels collided: ${rightLabelYs}`);
  }
  assert.ok(tufteLine.includes('x1="735.5"'), "Shifted right-edge labels must emit subtle hairline leader segments");
  // Verify Tufte Range-Frame Y-Axis spans strictly [yOf(dataMax), yOf(dataMin)] (shorter than full plot height)
  const rfMatch = tufteLine.match(/<line x1="([\d.]+)" y1="([\d.]+)" x2="\1" y2="([\d.]+)" stroke="#444444" stroke-width="1"\/>/);
  assert.ok(rfMatch, "Crispy line chart must draw Tufte Range-Frame vertical Y-axis hairline");
  assert.ok(Number(rfMatch[2]) > 74 && Number(rfMatch[3]) < 458, `Range-frame Y-axis must span strictly data range, got y1=${rfMatch[2]}, y2=${rfMatch[3]}`);
  // Verify Tufte + subtractive mode preserves pal.tufte upgrades on 960x640 canvas
  const tufteSubLine = renderPublicationChartSVG({
    kind: "line",
    title: "AI Capex Surged to $300B",
    unit: "$",
    categories: ["2024", "2026"],
    series: [{ name: "AI Capex", values: [150, 300] }, { name: "Cloud", values: [215, 295] }],
  }, "tufte", { subtractive: true });
  assert.ok(tufteSubLine.includes('viewBox="0 0 960 640"') && tufteSubLine.includes('x="782.0"') && !tufteSubLine.includes('r="6"'));

  // Rule 2a: Crispy vertical bars (gray-first + auto max crimson highlight, white cutouts at 25/50/75%, zero gray gridlines, crisp rx="0")
  const tufteVertBar = renderPublicationChartSVG({
    kind: "bar",
    title: "Solid-state cells reach 450 Wh/kg",
    unit: "Wh/kg",
    points: [
      { label: "LFP", value: 180 },
      { label: "NMC 811", value: 280 },
      { label: "Solid-State", value: 450 },
    ],
  }, "tufte");
  assert.equal((tufteVertBar.match(/stroke="#FFFFFF" stroke-width="1\.5"/g) || []).length, 3, "Crispy vertical bars must draw 3 white cutout reference ticks");
  assert.ok(tufteVertBar.includes('stroke="#111111" stroke-width="1"'), "Crispy vertical bars must draw delicate #111111 zero baseline");
  assert.ok(!tufteVertBar.includes('stroke="#EAEAEA"'), "Crispy vertical bars must omit background gray gridlines");
  assert.equal((tufteVertBar.match(/fill="#A62C2B"/g) || []).length, 1, "Crispy vertical bars must highlight only single max positive bar in crimson");
  assert.equal((tufteVertBar.match(/fill="#A8A69F"/g) || []).length, 2, "Crispy vertical bars must render supporting bars in neutral gray");
  assert.ok(tufteVertBar.includes('rx="0"') && !tufteVertBar.includes('rx="6"'), "Crispy vertical bars must use crisp square corners");

  // Rule 2b: Crispy horizontal bars (gray-first + crimson highlight, zero gridlines, zero bottom tick axis, #111111 zero spine, rx="1")
  const tufteHorizBar = renderPublicationChartSVG({
    kind: "horizontalBar",
    title: "Autonomous SDLC reaches 92% resolution rate",
    unit: "%",
    points: [
      { label: "Standard Loop", value: 78 },
      { label: "Multi-Agent", value: 86 },
      { label: "Autonomous SDLC", value: 92, highlight: true },
    ],
  }, "tufte");
  assert.ok(!tufteHorizBar.includes('stroke="#EAEAEA"'), "Crispy horizontal bars must omit vertical gray gridlines");
  assert.ok(tufteHorizBar.includes('stroke="#111111" stroke-width="1"'), "Crispy horizontal bars must keep delicate #111111 zero spine");
  assert.ok(tufteHorizBar.includes('rx="1"') && tufteHorizBar.includes('fill="#A62C2B"') && tufteHorizBar.includes('fill="#A8A69F"'));
  assert.ok(!tufteHorizBar.includes('>0%<') && !tufteHorizBar.includes('>100%<'), "Crispy horizontal bars must omit redundant bottom tick axis numbers");

  // Rule 2c: Crispy negative bar uses #991B1B
  const tufteNegBar = renderPublicationChartSVG({
    kind: "bar",
    title: "Regional yield shifts diverge sharply",
    unit: "%",
    points: [
      { label: "North", value: 12 },
      { label: "Central", value: 5 },
      { label: "Tropics", value: -18 },
    ],
  }, "tufte");
  assert.ok(tufteNegBar.includes('fill="#991B1B"'), "Crispy negative bars must render in #991B1B");

  // Rule 3: Crispy auto-promotes donut to Cleveland Dot Plot (zero <path arc slices, zero legend box, sorted descending, no 60% (60%))
  const tufteDonutPct = renderPublicationChartSVG({
    kind: "donut",
    title: "Renewables capture 60% of 2050 electricity mix",
    unit: "%",
    points: [
      { label: "Coal", value: 10 },
      { label: "Renewables", value: 60 },
      { label: "Natural Gas", value: 20 },
      { label: "Nuclear", value: 10 },
    ],
  }, "tufte");
  assert.ok(!tufteDonutPct.includes("<path "), "Crispy auto-promoted donut must have ZERO <path arc slices");
  assert.ok(!tufteDonutPct.includes(">TOTAL<"), "Crispy auto-promoted donut must omit donut TOTAL center");
  assert.ok(tufteDonutPct.includes('r="5.5"') && tufteDonutPct.includes('stroke="#E2DFD7"') && tufteDonutPct.includes('fill="#A62C2B"') && tufteDonutPct.includes('fill="#374151"'), "Crispy donut must render as Cleveland Dot Plot");
  assert.ok(tufteDonutPct.includes("60%") && !tufteDonutPct.includes("60% (60%)"), "Crispy auto-promoted % donut must never double-print 60% (60%)");
  assert.ok(tufteDonutPct.indexOf("Renewables") < tufteDonutPct.indexOf("Natural Gas") && tufteDonutPct.indexOf("Natural Gas") < tufteDonutPct.indexOf("Coal"), "Crispy auto-promoted donut must sort points descending");

  const tufteDonutDollar = renderPublicationChartSVG({
    kind: "donut",
    title: "Cloud leads segment revenue at $120B",
    unit: "$",
    points: [
      { label: "Hardware", value: 80_000_000_000 },
      { label: "Cloud", value: 120_000_000_000 },
    ],
  }, "tufte");
  assert.ok(!tufteDonutDollar.includes("<path ") && tufteDonutDollar.includes("$120B (60%)") && tufteDonutDollar.includes("$80B (40%)"), "Non-% Crispy donut must include value and percentage share");

  // Slide mode donut under tufte MUST still preserve slide donut renderer
  const tufteSlideDonut = renderPublicationChartSVG({
    kind: "donut",
    title: "Mix",
    unit: "%",
    points: [{ label: "A", value: 60 }, { label: "B", value: 40 }],
  }, "tufte", { slide });
  assert.ok(tufteSlideDonut.includes("<path "), "Slide donut under tufte must preserve slide renderer");

  // Rule 4: Small Multiples shared-scale Lie Factor fix + mixed-unit header scale tags + Tufte palette
  const smShared = renderPublicationChartSVG({
    kind: "smallMultiples",
    title: "Enterprise revenue doubles SMB across quarters",
    unit: "$",
    panels: [
      { title: "SMB Tier", categories: ["Q1", "Q2"], values: [25, 50] },
      { title: "Enterprise Tier", categories: ["Q1", "Q2"], values: [50, 100] },
    ],
  }, "tufte");
  const smBarWidths = [...smShared.matchAll(/<rect x="[\d.]+" y="[\d.]+" width="([\d.]+)" height="[\d.]+" rx="1" fill="(?:#A62C2B|#A8A69F)"/g)].map(m => Number(m[1]));
  assert.equal(smBarWidths.length, 4, `Expected 4 Tufte small-multiple bars, got ${smBarWidths.length}`);
  assert.ok(Math.abs(smBarWidths[1] / smBarWidths[3] - 0.5) < 0.02, `Shared-scale small multiples violated proportionality (Lie Factor): 50 vs 100 widths = ${smBarWidths[1]} vs ${smBarWidths[3]}`);
  assert.ok(smShared.includes('fill="#A8A69F"') && smShared.includes('fill="#A62C2B"') && !smShared.includes('fill="#CBD5E1"'), "Tufte small multiples must use #A8A69F neutral and #A62C2B highlight");
  assert.ok(smSvg.includes("(ms)") && smSvg.includes("($)"), "Mixed-unit small multiples must append quiet (unit) scale tags on panel headers");

  // Rule 5a: Slopegraph with colliding values + series fallback
  const slopeSvg = renderPublicationChartSVG({
    kind: "slopegraph",
    title: "AI Inference Cost Collapsed Between 2024 and 2026",
    unit: "$",
    slopeColumns: ["2024", "2026"],
    slopeItems: [
      { label: "Frontier", startValue: 15.0, endValue: 1.5, highlight: true },
      { label: "Mid-Tier", startValue: 5.0, endValue: 1.4 },
      { label: "Mini", startValue: 4.9, endValue: 1.3 },
      { label: "Nano", startValue: 4.8, endValue: 0.4 },
    ],
  }, "tufte");
  assert.ok(slopeSvg.includes(">2024<") && slopeSvg.includes(">2026<") && slopeSvg.includes('stroke="#A62C2B" stroke-width="2.4"') && slopeSvg.includes('stroke="#6B7280" stroke-width="1.4"') && slopeSvg.includes('r="3.2"'));
  const slopeLeftYs = [...slopeSvg.matchAll(/<text x="236\.0" y="([\d.]+)" text-anchor="end"/g)].map(m => Number(m[1])).sort((a, b) => a - b);
  const slopeRightYs = [...slopeSvg.matchAll(/<text x="684\.0" y="([\d.]+)" text-anchor="start"/g)].map(m => Number(m[1])).sort((a, b) => a - b);
  assert.equal(slopeLeftYs.length, 4);
  assert.equal(slopeRightYs.length, 4);
  for (let i = 1; i < 4; i++) {
    assert.ok(slopeLeftYs[i] - slopeLeftYs[i - 1] >= 19.5, `Slopegraph left labels collided: ${slopeLeftYs}`);
    assert.ok(slopeRightYs[i] - slopeRightYs[i - 1] >= 19.5, `Slopegraph right labels collided: ${slopeRightYs}`);
  }

  const slopeFallback = renderPublicationChartSVG({
    kind: "slopegraph",
    title: "GCP share rose 12 points from 2020 to 2026",
    unit: "%",
    categories: ["2020", "2023", "2026"],
    series: [
      { name: "AWS", values: [41, 38, 34] },
      { name: "GCP", values: [9, 13, 21] },
    ],
  }, "tufte");
  assert.ok(slopeFallback.includes(">2020<") && slopeFallback.includes(">2026<") && slopeFallback.includes("GCP  9%") && slopeFallback.includes("21%  GCP"), "Slopegraph must cleanly fall back to series first/last + categories");

  // Rule 5b: Direct dotPlot with range-frame x-axis
  const dotPlotSvg = renderPublicationChartSVG({
    kind: "dotPlot",
    title: "Dry-coated cathodes lead cycle life at 2,400 cycles",
    unit: "cycles",
    points: [
      { label: "Wet Slurry", value: 1400 },
      { label: "Semi-Dry", value: 1850 },
      { label: "Dry-Coated", value: 2400, highlight: true },
    ],
  }, "tufte");
  assert.ok(dotPlotSvg.includes('r="5.5"') && dotPlotSvg.includes('stroke-dasharray="2 3"') && dotPlotSvg.includes("1400 cycles") && dotPlotSvg.includes("2400 cycles"));

  // Rule 5c: Inline Sparkline SVG
  assert.equal(renderInlineSparklineSVG([42]), "", "Sparkline with < 2 finite values must return empty string");
  assert.equal(renderInlineSparklineSVG([NaN, Infinity]), "", "Sparkline with non-finite values must return empty string");
  const spark = renderInlineSparklineSVG([12, 18, 9, 25, 22, 31], { label: "Weekly throughput" });
  assert.ok(spark.includes('class="tufte-sparkline"') && spark.includes('width="72" height="18"') && spark.includes('stroke-width="1.25"') && spark.includes('r="1.6" fill="#666666"') && spark.includes('r="2.2" fill="#A62C2B"'));
  const sparkNoMinMax = renderInlineSparklineSVG([10, 20, 15], { showMinMax: false, width: 90, height: 22 });
  assert.ok(sparkNoMinMax.includes('width="90" height="22"') && !sparkNoMinMax.includes('r="1.6"'));

  // Rule 6: Automated Tufte Integrity Auditor
  const cleanAudit = auditTufteChartSpec({
    kind: "bar",
    title: "Solid-state cells reach 450 Wh/kg",
    unit: "Wh/kg",
    points: [{ label: "LFP", value: 180 }, { label: "Solid-State", value: 450 }],
  });
  assert.equal(cleanAudit.passed, true);
  assert.equal(cleanAudit.issues.length, 0);

  const genericTitleAudit = auditTufteChartSpec({
    kind: "bar",
    title: "Revenue by Year",
    points: [{ label: "2024", value: 10 }, { label: "2025", value: 12 }],
  });
  assert.equal(genericTitleAudit.passed, false);
  assert.ok(genericTitleAudit.issues.some(i => i.toLowerCase().includes("generic")));

  const donutAudit = auditTufteChartSpec({
    kind: "donut",
    title: "Overview of Mix",
    unit: "%",
    points: [{ label: "A", value: 80 }, { label: "B", value: -20 }],
  });
  assert.equal(donutAudit.passed, false);
  assert.ok(donutAudit.autoFixesApplied.some(f => f.toLowerCase().includes("dot plot")));
  assert.ok(donutAudit.issues.some(i => i.toLowerCase().includes("negative")));
  assert.ok(donutAudit.issues.some(i => i.toLowerCase().includes("generic")));

  const crowdedAudit = auditTufteChartSpec({
    kind: "line",
    title: "Five curves diverge sharply by 2030",
    categories: ["2025", "2030"],
    series: [
      { name: "S1", values: [1, 2] },
      { name: "S2", values: [2, 3] },
      { name: "S3", values: [3, 4] },
      { name: "S4", values: [4, 5] },
      { name: "S5", values: [5, 6] },
    ],
    points: Array.from({ length: 11 }, (_, i) => ({ label: `P${i}`, value: i })),
  });
  assert.equal(crowdedAudit.passed, false);
  assert.ok(crowdedAudit.issues.some(i => i.includes("palette cap of 4")));
  assert.ok(crowdedAudit.issues.some(i => i.includes("exceeds 10 categories")));

  const mixedSmAudit = auditTufteChartSpec({
    kind: "smallMultiples",
    title: "Latency and cost diverge across tiers",
    panels: [
      { title: "Latency", unit: "ms", categories: ["A", "B"], values: [100, 200] },
      { title: "Cost", unit: "$", categories: ["A", "B"], values: [1, 2] },
    ],
  });
  assert.equal(mixedSmAudit.passed, false);
  assert.ok(mixedSmAudit.issues.some(i => i.toLowerCase().includes("mix units")));

  const missingDataAudit = auditTufteChartSpec({
    kind: "bar",
    title: "Output grew 40% in Q4",
    points: [],
  });
  assert.equal(missingDataAudit.passed, false);
  assert.ok(missingDataAudit.issues.some(i => i.toLowerCase().includes("missing")));

  console.log("chart-svg self-check ✓");
}
