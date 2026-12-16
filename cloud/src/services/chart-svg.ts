// Deterministic publication-grade SVG data chart generator for Meeker White Papers.
// Guarantees 100% mathematically accurate values/axes (zero hallucinated numbers) at infinite PDF print DPI.
import assert from "node:assert/strict";
import { fileURLToPath } from "node:url";
import type { BrandKit, ReportStyle } from "../types";
import { ensureAccessibleColorOnBg, isValidHexColor } from "./brand-kit";

export type ChartKind = "bar" | "horizontalBar" | "line" | "donut" | "waterfall";

export interface ChartRenderOptions {
  /** Override outer SVG canvas background (e.g. matching a slide theme's canvasBgHex seamlessly). */
  canvasBgHex?: string;
  /** Omit outer card border & rounded frame for clean borderless slide embedding. */
  borderless?: boolean;
  /** Show top colored accent bar (default true; set false for borderless slide charts). */
  showTopRule?: boolean;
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

export interface PublicationChartSpec {
  kind: ChartKind;
  title: string;
  subtitle?: string;
  unit?: string;
  sourceNote?: string;
  categories?: string[];
  points?: ChartDataPoint[];
  series?: ChartSeries[];
  /** Optional factual reference in the same units as the horizontal slide bars. */
  benchmark?: { label: string; value: number };
}

interface StylePalette {
  slide?: boolean;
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
  return clean.length <= maxLen ? clean : `${clean.slice(0, maxLen - 1).trimEnd()}…`;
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
}): string {
  const { x, y, lines, lineHeight, anchor, fontFamily, fontSize, fontWeight, fill, verticalCenter } = opts;
  const weightAttr = fontWeight ? ` font-weight="${fontWeight}"` : "";
  const startY = verticalCenter && lines.length > 1
    ? y - ((lines.length - 1) * lineHeight) / 2
    : y;
  if (lines.length <= 1) {
    return `<text x="${x.toFixed(1)}" y="${startY.toFixed(1)}" text-anchor="${anchor}" font-family="${escXml(fontFamily)}" font-size="${fontSize}"${weightAttr} fill="${fill}">${escXml(lines[0] || "")}</text>`;
  }
  const tspans = lines
    .map((line, idx) => `<tspan x="${x.toFixed(1)}" dy="${idx === 0 ? 0 : lineHeight}">${escXml(line)}</tspan>`)
    .join("");
  return `<text x="${x.toFixed(1)}" y="${startY.toFixed(1)}" text-anchor="${anchor}" font-family="${escXml(fontFamily)}" font-size="${fontSize}"${weightAttr} fill="${fill}">${tspans}</text>`;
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
  const reportPalette: StylePalette = {
    ...basePal,
    ...(bk && isValidHexColor(bk.primaryHex) ? { primary: bk.primaryHex, series: brandedSeries } : {}),
    ...(opts?.canvasBgHex ? { bg: opts.canvasBgHex, cardBg: opts.canvasBgHex } : {}),
  };
  const slide = opts?.slide;
  const pal = slide ? slideChartPalette(reportPalette, slide) : reportPalette;
  const borderless = Boolean(slide || opts?.borderless);
  const showTopRule = !slide && (opts?.showTopRule ?? !borderless);
  const W = slide ? (slide.wide ? 1600 : 900) : 920;
  const H = slide ? 640 : 520;
  const title = truncateLabel(spec.title || "Quantitative Analysis", 66);
  const subtitle = spec.subtitle ? truncateLabel(spec.subtitle, 92) : "";
  const source = spec.sourceNote ? truncateLabel(spec.sourceNote, 106) : "";

  const headerLines: string[] = [
    borderless
      ? `<rect x="0" y="0" width="${W}" height="${H}" fill="${pal.cardBg}"/>`
      : `<rect x="0" y="0" width="${W}" height="${H}" rx="12" fill="${pal.cardBg}" stroke="${pal.border}" stroke-width="1.2"/>`,
  ];
  if (showTopRule) {
    headerLines.push(`<rect x="0" y="0" width="${W}" height="5" rx="2" fill="${pal.primary}"/>`);
  }
  const padX = borderless ? 20 : 32;
  const labels = slide && slideChartLabels(spec, slide.title, pal, W, H);
  if (labels) headerLines.push(...labels.header);
  else headerLines.push(
    `<text x="${padX}" y="${borderless ? 32 : 40}" font-family="${escXml(pal.fontHeading)}" font-size="24" font-weight="700" fill="${pal.title}">${escXml(title)}</text>`,
  );
  if (subtitle && !labels) {
    headerLines.push(
      `<text x="${padX}" y="${borderless ? 56 : 64}" font-family="${escXml(pal.fontBody)}" font-size="15.5" fill="${pal.subtitle}">${escXml(subtitle)}</text>`,
    );
  }
  const plotTop = labels?.top ?? (subtitle ? (borderless ? 82 : 90) : (borderless ? 60 : 70));
  const plotBottom = labels?.bottom ?? (H - (source ? 48 : 26));

  let bodySvg = "";
  if (spec.kind === "line" && spec.series && spec.series.length > 0 && spec.categories && spec.categories.length >= 2) {
    bodySvg = renderLineChart(spec.categories, spec.series, spec.unit, pal, W, plotTop, plotBottom);
  } else if (spec.kind === "donut" && spec.points && spec.points.length >= 2) {
    bodySvg = renderDonutChart(spec.points, spec.unit, pal, W, plotTop, plotBottom);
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

  return [
    `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ${W} ${H}" width="${W}" height="${H}" role="img" aria-label="${escXml(title)}">`,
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
    const fill = v < 0 ? "#DC2626" : p.highlight ? pal.series[0] : pal.series[idx % pal.series.length];
    out.push(`<rect x="${x.toFixed(1)}" y="${yTop.toFixed(1)}" width="${barW.toFixed(1)}" height="${h.toFixed(1)}" rx="6" fill="${fill}" opacity="0.93"/>`);
    const labelY = v < 0
      ? Math.min(top + chartH + 15, yBot + 17)
      : Math.max(top + 15, yTop - 8);
    out.push(`<text x="${(x + barW / 2).toFixed(1)}" y="${labelY.toFixed(1)}" text-anchor="middle" font-family="${escXml(pal.fontBody)}" font-size="15.5" font-weight="700" fill="${v < 0 ? "#B91C1C" : pal.title}">${escXml(formatNumber(v, unit))}</text>`);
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
  const chartH = Math.max(140, bottom - top - 28);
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

    for (let i = 0; i <= 4; i++) {
      const val = minVal + span * (i / 4);
      const x = xOf(val);
      out.push(`<line x1="${x.toFixed(1)}" y1="${top}" x2="${x.toFixed(1)}" y2="${(top + chartH).toFixed(1)}" stroke="${pal.grid}" stroke-width="1"/>`);
      out.push(`<text x="${x.toFixed(1)}" y="${(top + chartH + 20).toFixed(1)}" text-anchor="middle" font-family="${escXml(pal.fontBody)}" font-size="13.5" fill="${pal.muted}">${escXml(formatNumber(val, unit))}</text>`);
    }
    out.push(`<line x1="${zeroX.toFixed(1)}" y1="${top}" x2="${zeroX.toFixed(1)}" y2="${(top + chartH).toFixed(1)}" stroke="${pal.axis}" stroke-width="1.5"/>`);

    safePts.forEach((p, idx) => {
      const y = top + idx * rowH + (rowH - barH) / 2;
      const wrapped = wrapLabelLines(p.label, maxCharsPerLine, 2);
      out.push(renderWrappedText({
        x: left - 12,
        y: y + barH / 2 + 5,
        lines: wrapped,
        lineHeight: 17,
        anchor: "end",
        fontFamily: pal.fontBody,
        fontSize: 15,
        fontWeight: 600,
        fill: pal.title,
        verticalCenter: true,
      }));
      const xVal = xOf(p.value);
      const bx = Math.min(zeroX, xVal);
      const bw = Math.max(4, Math.abs(xVal - zeroX));
      const fill = p.value < 0 ? "#DC2626" : p.highlight ? pal.series[0] : pal.series[idx % pal.series.length];
      out.push(`<rect x="${bx.toFixed(1)}" y="${y.toFixed(1)}" width="${bw.toFixed(1)}" height="${barH.toFixed(1)}" rx="6" fill="${fill}" opacity="0.93"/>`);
      const labelX = p.value < 0 ? bx - 8 : bx + bw + 8;
      const anchor = p.value < 0 ? "end" : "start";
      out.push(`<text x="${labelX.toFixed(1)}" y="${(y + barH / 2 + 5).toFixed(1)}" text-anchor="${anchor}" font-family="${escXml(pal.fontBody)}" font-size="15" font-weight="700" fill="${p.value < 0 ? "#B91C1C" : pal.title}">${escXml(formatNumber(p.value, unit))}</text>`);
    });
    return out.join("\n");
  }

  // Uniform-sign horizontal bars (either all >= 0 OR all <= 0 contraction/loss magnitude)
  const maxMag = niceUpperBound(
    Math.max(...safePts.map(p => Math.abs(p.value)), 1) * 1.06,
  );
  const lossRamp = ["#B91C1C", "#DC2626", "#EA580C", "#D97706", "#991B1B", "#C2410C"];

  for (let i = 0; i <= 4; i++) {
    const frac = i / 4;
    const x = left + chartW * frac;
    const tickVal = allNegative ? -maxMag * frac : maxMag * frac;
    out.push(`<line x1="${x.toFixed(1)}" y1="${top}" x2="${x.toFixed(1)}" y2="${(top + chartH).toFixed(1)}" stroke="${pal.grid}" stroke-width="1"/>`);
    out.push(`<text x="${x.toFixed(1)}" y="${(top + chartH + 20).toFixed(1)}" text-anchor="middle" font-family="${escXml(pal.fontBody)}" font-size="13.5" fill="${pal.muted}">${escXml(formatNumber(tickVal, unit))}</text>`);
  }
  out.push(`<line x1="${left}" y1="${top}" x2="${left}" y2="${(top + chartH).toFixed(1)}" stroke="${pal.axis}" stroke-width="1.3"/>`);

  safePts.forEach((p, idx) => {
    const mag = Math.abs(p.value);
    const w = (mag / maxMag) * chartW;
    const y = top + idx * rowH + (rowH - barH) / 2;
    const fill = allNegative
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
      fontWeight: 600,
      fill: pal.title,
      verticalCenter: true,
    }));
    out.push(`<rect x="${left}" y="${y.toFixed(1)}" width="${Math.max(4, w).toFixed(1)}" height="${barH.toFixed(1)}" rx="6" fill="${fill}" opacity="0.93"/>`);
    out.push(`<text x="${(left + Math.max(4, w) + 10).toFixed(1)}" y="${(y + barH / 2 + 5.5).toFixed(1)}" text-anchor="start" font-family="${escXml(pal.fontBody)}" font-size="15.5" font-weight="700" fill="${allNegative ? "#991B1B" : pal.title}">${escXml(formatNumber(p.value, unit))}</text>`);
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
        out.push(`<text x="${c.x.toFixed(1)}" y="${Math.max(plotTop + 14, c.y - 12).toFixed(1)}" text-anchor="${anchor}" font-family="${escXml(pal.fontBody)}" font-size="14" font-weight="700" fill="${color}">${escXml(formatNumber(c.val, unit))}</text>`);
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
    out.push(`<text x="${(x + barW / 2).toFixed(1)}" y="${labelY.toFixed(1)}" text-anchor="middle" font-family="${escXml(pal.fontBody)}" font-size="15" font-weight="700" fill="${seg.isTotal ? pal.title : fill}">${escXml(signedLabel)}</text>`);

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

  console.log("chart-svg self-check ✓");
}
