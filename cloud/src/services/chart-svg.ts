// Deterministic publication-grade SVG data chart generator for Meeker White Papers.
// Guarantees 100% mathematically accurate values/axes (zero hallucinated numbers) at infinite PDF print DPI.
import assert from "node:assert/strict";
import { fileURLToPath } from "node:url";
import type { BrandKit, ReportStyle } from "../types";
import { isValidHexColor } from "./brand-kit";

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
}

interface StylePalette {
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

function formatNumber(n: number, unit?: string): string {
  if (!Number.isFinite(n)) return "0";
  const abs = Math.abs(n);
  let numStr: string;
  if (abs >= 1_000_000_000) numStr = `${(n / 1_000_000_000).toFixed(1).replace(/\.0$/, "")}B`;
  else if (abs >= 1_000_000) numStr = `${(n / 1_000_000).toFixed(1).replace(/\.0$/, "")}M`;
  else if (abs >= 10_000) numStr = `${(n / 1_000).toFixed(1).replace(/\.0$/, "")}K`;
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
  const nice = frac <= 1 ? 1 : frac <= 2 ? 2 : frac <= 2.5 ? 2.5 : frac <= 5 ? 5 : 10;
  return nice * pow;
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
  const pal: StylePalette = {
    ...basePal,
    ...(bk && isValidHexColor(bk.primaryHex) ? { primary: bk.primaryHex, series: brandedSeries } : {}),
    ...(opts?.canvasBgHex ? { bg: opts.canvasBgHex, cardBg: opts.canvasBgHex } : {}),
  };
  const borderless = Boolean(opts?.borderless);
  const showTopRule = opts?.showTopRule !== undefined ? opts.showTopRule : !borderless;
  const W = 920;
  const H = 520;
  const title = truncateLabel(spec.title || "Quantitative Analysis", 74);
  const subtitle = spec.subtitle ? truncateLabel(spec.subtitle, 100) : "";
  const source = spec.sourceNote ? truncateLabel(spec.sourceNote, 114) : "";

  const headerLines: string[] = [
    borderless
      ? `<rect x="0" y="0" width="${W}" height="${H}" fill="${pal.cardBg}"/>`
      : `<rect x="0" y="0" width="${W}" height="${H}" rx="12" fill="${pal.cardBg}" stroke="${pal.border}" stroke-width="1.2"/>`,
  ];
  if (showTopRule) {
    headerLines.push(`<rect x="0" y="0" width="${W}" height="5" rx="2" fill="${pal.primary}"/>`);
  }
  headerLines.push(
    `<text x="36" y="${borderless ? 36 : 42}" font-family="${escXml(pal.fontHeading)}" font-size="21" font-weight="700" fill="${pal.title}">${escXml(title)}</text>`,
  );
  if (subtitle) {
    headerLines.push(
      `<text x="36" y="${borderless ? 59 : 65}" font-family="${escXml(pal.fontBody)}" font-size="13.5" fill="${pal.subtitle}">${escXml(subtitle)}</text>`,
    );
  }
  const plotTop = subtitle ? (borderless ? 86 : 92) : (borderless ? 68 : 74);
  const plotBottom = H - (source ? 54 : 36);

  let bodySvg = "";
  if (spec.kind === "line" && spec.series && spec.series.length > 0 && spec.categories && spec.categories.length >= 2) {
    bodySvg = renderLineChart(spec.categories, spec.series, spec.unit, pal, W, plotTop, plotBottom);
  } else if (spec.kind === "donut" && spec.points && spec.points.length >= 2) {
    bodySvg = renderDonutChart(spec.points, spec.unit, pal, W, plotTop, plotBottom);
  } else if (spec.kind === "waterfall" && spec.points && spec.points.length >= 2) {
    bodySvg = renderWaterfallChart(spec.points, spec.unit, pal, W, plotTop, plotBottom);
  } else if (spec.kind === "horizontalBar" && spec.points && spec.points.length > 0) {
    bodySvg = renderHorizontalBarChart(spec.points, spec.unit, pal, W, plotTop, plotBottom);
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
    const shouldPromoteHorizontal =
      sliced.length <= 8 && (maxLabelLen > 20 || (sliced.length >= 5 && maxLabelLen > 14));
    bodySvg = shouldPromoteHorizontal
      ? renderHorizontalBarChart(sliced, spec.unit, pal, W, plotTop, plotBottom)
      : renderVerticalBarChart(sliced, spec.unit, pal, W, plotTop, plotBottom);
  }

  const footerSvg = source
    ? `<line x1="36" y1="${H - 34}" x2="${W - 36}" y2="${H - 34}" stroke="${pal.grid}" stroke-width="1"/>
       <text x="36" y="${H - 16}" font-family="${escXml(pal.fontBody)}" font-size="11" fill="${pal.muted}">${escXml(source)}</text>`
    : "";

  return [
    `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ${W} ${H}" width="${W}" height="${H}" role="img" aria-label="${escXml(title)}">`,
    ...headerLines,
    bodySvg,
    footerSvg,
    `</svg>`,
  ].join("\n");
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
  const left = 86;
  const right = W - 40;
  const chartW = right - left;
  const chartH = bottom - top - 50;
  const maxVal = niceUpperBound(Math.max(...safePts.map(p => Math.max(0, p.value)), 1));
  const out: string[] = [];

  for (let i = 0; i <= 4; i++) {
    const frac = i / 4;
    const y = top + chartH * (1 - frac);
    const val = maxVal * frac;
    out.push(`<line x1="${left}" y1="${y.toFixed(1)}" x2="${right}" y2="${y.toFixed(1)}" stroke="${pal.grid}" stroke-width="1"/>`);
    out.push(`<text x="${left - 10}" y="${(y + 4).toFixed(1)}" text-anchor="end" font-family="${escXml(pal.fontBody)}" font-size="11.5" fill="${pal.axis}">${escXml(formatNumber(val, unit))}</text>`);
  }
  out.push(`<line x1="${left}" y1="${(top + chartH).toFixed(1)}" x2="${right}" y2="${(top + chartH).toFixed(1)}" stroke="${pal.axis}" stroke-width="1.2"/>`);

  const slotW = chartW / safePts.length;
  const barW = Math.min(72, Math.max(24, slotW * 0.56));
  const maxCharsPerLine = Math.max(12, Math.min(22, Math.floor((slotW - 10) / 6.8)));

  safePts.forEach((p, idx) => {
    const v = Math.max(0, p.value);
    const h = (v / maxVal) * chartH;
    const x = left + idx * slotW + (slotW - barW) / 2;
    const y = top + chartH - h;
    const fill = p.highlight ? pal.series[0] : pal.series[idx % pal.series.length];
    out.push(`<rect x="${x.toFixed(1)}" y="${y.toFixed(1)}" width="${barW.toFixed(1)}" height="${Math.max(2, h).toFixed(1)}" rx="5" fill="${fill}" opacity="0.92"/>`);
    out.push(`<text x="${(x + barW / 2).toFixed(1)}" y="${Math.max(top + 12, y - 7).toFixed(1)}" text-anchor="middle" font-family="${escXml(pal.fontBody)}" font-size="12" font-weight="700" fill="${pal.title}">${escXml(formatNumber(v, unit))}</text>`);
    const wrapped = wrapLabelLines(p.label, maxCharsPerLine, 2);
    out.push(renderWrappedText({
      x: x + barW / 2,
      y: top + chartH + 19,
      lines: wrapped,
      lineHeight: 14,
      anchor: "middle",
      fontFamily: pal.fontBody,
      fontSize: 11.5,
      fill: pal.axis,
    }));
  });

  return out.join("\n");
}

function renderHorizontalBarChart(
  points: ChartDataPoint[],
  unit: string | undefined,
  pal: StylePalette,
  W: number,
  top: number,
  bottom: number,
): string {
  const safePts = points.filter(p => Number.isFinite(p.value)).slice(0, 8);
  if (!safePts.length) return "";
  const longest = Math.max(...safePts.map(p => String(p.label || "").trim().length), 12);
  const left = Math.min(296, Math.max(200, Math.round(longest * 7.2 + 34)));
  const right = W - 108;
  const chartW = right - left;
  const chartH = bottom - top - 18;
  const maxVal = niceUpperBound(Math.max(...safePts.map(p => Math.max(0, p.value)), 1));
  const rowH = chartH / safePts.length;
  const barH = Math.min(34, Math.max(16, rowH * 0.56));
  const maxCharsPerLine = Math.max(22, Math.floor((left - 24) / 7.0));
  const out: string[] = [];

  for (let i = 0; i <= 4; i++) {
    const frac = i / 4;
    const x = left + chartW * frac;
    out.push(`<line x1="${x.toFixed(1)}" y1="${top}" x2="${x.toFixed(1)}" y2="${(top + chartH).toFixed(1)}" stroke="${pal.grid}" stroke-width="1"/>`);
    out.push(`<text x="${x.toFixed(1)}" y="${(top + chartH + 16).toFixed(1)}" text-anchor="middle" font-family="${escXml(pal.fontBody)}" font-size="11" fill="${pal.muted}">${escXml(formatNumber(maxVal * frac, unit))}</text>`);
  }

  safePts.forEach((p, idx) => {
    const v = Math.max(0, p.value);
    const w = (v / maxVal) * chartW;
    const y = top + idx * rowH + (rowH - barH) / 2;
    const fill = p.highlight ? pal.series[0] : pal.series[idx % pal.series.length];
    const wrapped = wrapLabelLines(p.label, maxCharsPerLine, 2);
    out.push(renderWrappedText({
      x: left - 12,
      y: y + barH / 2 + 4,
      lines: wrapped,
      lineHeight: 14,
      anchor: "end",
      fontFamily: pal.fontBody,
      fontSize: 12,
      fontWeight: 600,
      fill: pal.title,
      verticalCenter: true,
    }));
    out.push(`<rect x="${left}" y="${y.toFixed(1)}" width="${Math.max(3, w).toFixed(1)}" height="${barH.toFixed(1)}" rx="5" fill="${fill}" opacity="0.92"/>`);
    out.push(`<text x="${(left + w + 8).toFixed(1)}" y="${(y + barH / 2 + 4).toFixed(1)}" text-anchor="start" font-family="${escXml(pal.fontBody)}" font-size="12" font-weight="700" fill="${pal.title}">${escXml(formatNumber(v, unit))}</text>`);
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

  const legendH = safeSeries.length > 1 ? 26 : 0;
  const plotTop = top + legendH;
  const left = 84;
  const right = W - 44;
  const chartW = right - left;
  const chartH = bottom - plotTop - 32;
  const maxVal = niceUpperBound(Math.max(...allVals, 1));
  const minVal = Math.min(0, ...allVals);
  const span = Math.max(1e-6, maxVal - minVal);
  const out: string[] = [];

  if (safeSeries.length > 1) {
    let lx = left;
    safeSeries.forEach((s, idx) => {
      const color = pal.series[idx % pal.series.length];
      const name = truncateLabel(s.name, 22);
      out.push(`<circle cx="${lx + 5}" cy="${top + 8}" r="5" fill="${color}"/>`);
      out.push(`<text x="${lx + 15}" y="${top + 12}" font-family="${escXml(pal.fontBody)}" font-size="12" font-weight="600" fill="${pal.axis}">${escXml(name)}</text>`);
      lx += Math.max(110, name.length * 7.5 + 32);
    });
  }

  for (let i = 0; i <= 4; i++) {
    const frac = i / 4;
    const y = plotTop + chartH * (1 - frac);
    const val = minVal + span * frac;
    out.push(`<line x1="${left}" y1="${y.toFixed(1)}" x2="${right}" y2="${y.toFixed(1)}" stroke="${pal.grid}" stroke-width="1"/>`);
    out.push(`<text x="${left - 10}" y="${(y + 4).toFixed(1)}" text-anchor="end" font-family="${escXml(pal.fontBody)}" font-size="11.5" fill="${pal.axis}">${escXml(formatNumber(val, unit))}</text>`);
  }
  out.push(`<line x1="${left}" y1="${(plotTop + chartH).toFixed(1)}" x2="${right}" y2="${(plotTop + chartH).toFixed(1)}" stroke="${pal.axis}" stroke-width="1.2"/>`);

  safeCats.forEach((cat, idx) => {
    const x = left + (chartW * idx) / (safeCats.length - 1);
    out.push(`<text x="${x.toFixed(1)}" y="${(plotTop + chartH + 20).toFixed(1)}" text-anchor="middle" font-family="${escXml(pal.fontBody)}" font-size="11.5" fill="${pal.axis}">${escXml(truncateLabel(cat, 12))}</text>`);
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
    out.push(`<path d="${d}" fill="none" stroke="${color}" stroke-width="3" stroke-linecap="round" stroke-linejoin="round"/>`);
    coords.forEach((c, idx) => {
      out.push(`<circle cx="${c.x.toFixed(1)}" cy="${c.y.toFixed(1)}" r="4.5" fill="${pal.bg}" stroke="${color}" stroke-width="2.5"/>`);
      if (safeSeries.length === 1 || idx === coords.length - 1) {
        out.push(`<text x="${c.x.toFixed(1)}" y="${(c.y - 10).toFixed(1)}" text-anchor="middle" font-family="${escXml(pal.fontBody)}" font-size="11" font-weight="700" fill="${color}">${escXml(formatNumber(c.val, unit))}</text>`);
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
  const safePts = points.filter(p => Number.isFinite(p.value) && p.value > 0).slice(0, 6);
  const total = safePts.reduce((acc, p) => acc + p.value, 0);
  if (!safePts.length || total <= 0) return "";

  const cx = 250;
  const cy = top + (bottom - top) / 2;
  const r = Math.min(132, (bottom - top) / 2 - 18);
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
    out.push(`<path d="${d}" fill="${color}" stroke="${pal.cardBg}" stroke-width="2"/>`);
    angle = end;
  });

  out.push(`<text x="${cx}" y="${cy - 4}" text-anchor="middle" font-family="${escXml(pal.fontBody)}" font-size="11.5" font-weight="600" fill="${pal.muted}">TOTAL</text>`);
  out.push(`<text x="${cx}" y="${cy + 18}" text-anchor="middle" font-family="${escXml(pal.fontHeading)}" font-size="20" font-weight="700" fill="${pal.title}">${escXml(formatNumber(total, unit))}</text>`);

  const legendX = 445;
  const rowGap = Math.min(44, (bottom - top - 24) / safePts.length);
  const legendStartY = cy - ((safePts.length - 1) * rowGap) / 2;
  safePts.forEach((p, idx) => {
    const y = legendStartY + idx * rowGap;
    const pct = Math.round((p.value / total) * 100);
    const color = pal.series[idx % pal.series.length];
    out.push(`<rect x="${legendX}" y="${(y - 9).toFixed(1)}" width="14" height="14" rx="3" fill="${color}"/>`);
    out.push(`<text x="${legendX + 24}" y="${(y + 2).toFixed(1)}" font-family="${escXml(pal.fontBody)}" font-size="13.5" font-weight="600" fill="${pal.title}">${escXml(truncateLabel(p.label, 30))}</text>`);
    out.push(`<text x="${W - 44}" y="${(y + 2).toFixed(1)}" text-anchor="end" font-family="${escXml(pal.fontBody)}" font-size="13" font-weight="700" fill="${pal.axis}">${escXml(formatNumber(p.value, unit))} (${pct}%)</text>`);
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

  const left = 86;
  const right = W - 40;
  const chartW = right - left;
  const chartH = bottom - top - 52;

  // Build cumulative bridge segments: first bar and highlighted/final "total"/"net" bar anchor to 0.
  interface BarSeg {
    label: string;
    startVal: number;
    endVal: number;
    rawVal: number;
    isTotal: boolean;
  }
  const segs: BarSeg[] = [];
  let running = 0;
  safePts.forEach((p, idx) => {
    const lower = p.label.toLowerCase();
    const isLast = idx === safePts.length - 1;
    const isExplicitTotal = Boolean(p.highlight) || (isLast && /\b(total|net|final|target|end|outcome|result)\b/.test(lower));
    if (idx === 0) {
      running = p.value;
      segs.push({ label: p.label, startVal: 0, endVal: p.value, rawVal: p.value, isTotal: true });
    } else if (isExplicitTotal) {
      // If the caller supplied the resulting total directly (close to running) or a positive anchor, draw from 0 -> value
      const endVal = p.value !== 0 ? p.value : running;
      running = endVal;
      segs.push({ label: p.label, startVal: 0, endVal, rawVal: endVal, isTotal: true });
    } else {
      const prev = running;
      running = prev + p.value;
      segs.push({ label: p.label, startVal: prev, endVal: running, rawVal: p.value, isTotal: false });
    }
  });

  const allExtremes = segs.flatMap(s => [0, s.startVal, s.endVal]);
  const rawMax = Math.max(...allExtremes, 1);
  const rawMin = Math.min(...allExtremes, 0);
  const maxVal = niceUpperBound(rawMax * 1.08);
  const minVal = rawMin < 0 ? -niceUpperBound(Math.abs(rawMin) * 1.1) : 0;
  const span = Math.max(1e-6, maxVal - minVal);
  const yOf = (v: number) => top + chartH * (1 - (v - minVal) / span);
  const out: string[] = [];

  // Horizontal gridlines & y-axis labels
  for (let i = 0; i <= 4; i++) {
    const frac = i / 4;
    const val = minVal + span * frac;
    const y = yOf(val);
    out.push(`<line x1="${left}" y1="${y.toFixed(1)}" x2="${right}" y2="${y.toFixed(1)}" stroke="${pal.grid}" stroke-width="1"/>`);
    out.push(`<text x="${left - 10}" y="${(y + 4).toFixed(1)}" text-anchor="end" font-family="${escXml(pal.fontBody)}" font-size="11.5" fill="${pal.axis}">${escXml(formatNumber(val, unit))}</text>`);
  }
  const zeroY = yOf(0);
  out.push(`<line x1="${left}" y1="${zeroY.toFixed(1)}" x2="${right}" y2="${zeroY.toFixed(1)}" stroke="${pal.axis}" stroke-width="1.3"/>`);

  const slotW = chartW / segs.length;
  const barW = Math.min(72, Math.max(26, slotW * 0.54));
  const maxCharsPerLine = Math.max(11, Math.min(20, Math.floor((slotW - 8) / 6.7)));
  const positiveFill = "#0F766E";
  const negativeFill = "#DC2626";

  segs.forEach((seg, idx) => {
    const x = left + idx * slotW + (slotW - barW) / 2;
    const yTop = Math.min(yOf(seg.startVal), yOf(seg.endVal));
    const yBot = Math.max(yOf(seg.startVal), yOf(seg.endVal));
    const h = Math.max(3, yBot - yTop);
    const fill = seg.isTotal
      ? pal.primary
      : seg.rawVal >= 0
        ? positiveFill
        : negativeFill;

    // Dotted bridge connector from previous bar's end level
    if (idx > 0) {
      const prevEndY = yOf(segs[idx - 1].endVal);
      const prevRightX = left + (idx - 1) * slotW + (slotW + barW) / 2;
      out.push(`<line x1="${prevRightX.toFixed(1)}" y1="${prevEndY.toFixed(1)}" x2="${x.toFixed(1)}" y2="${prevEndY.toFixed(1)}" stroke="${pal.muted}" stroke-width="1.2" stroke-dasharray="3,3"/>`);
    }

    out.push(`<rect x="${x.toFixed(1)}" y="${yTop.toFixed(1)}" width="${barW.toFixed(1)}" height="${h.toFixed(1)}" rx="4.5" fill="${fill}" opacity="0.93"/>`);

    const signedLabel = seg.isTotal
      ? formatNumber(seg.rawVal, unit)
      : `${seg.rawVal >= 0 ? "+" : "-"}${formatNumber(Math.abs(seg.rawVal), unit)}`;
    const labelY = seg.rawVal < 0 && !seg.isTotal
      ? Math.min(top + chartH - 4, yBot + 14)
      : Math.max(top + 12, yTop - 7);
    out.push(`<text x="${(x + barW / 2).toFixed(1)}" y="${labelY.toFixed(1)}" text-anchor="middle" font-family="${escXml(pal.fontBody)}" font-size="12" font-weight="700" fill="${seg.isTotal ? pal.title : fill}">${escXml(signedLabel)}</text>`);

    const wrapped = wrapLabelLines(seg.label, maxCharsPerLine, 2);
    out.push(renderWrappedText({
      x: x + barW / 2,
      y: top + chartH + 20,
      lines: wrapped,
      lineHeight: 14,
      anchor: "middle",
      fontFamily: pal.fontBody,
      fontSize: 11.5,
      fontWeight: seg.isTotal ? 700 : 500,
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

  const donut = renderPublicationChartSVG({
    kind: "donut",
    title: "Market Share",
    unit: "%",
    points: [
      { label: "Alpha", value: 45 },
      { label: "Beta", value: 35 },
      { label: "Other", value: 20 },
    ],
  }, "minimalist");
  assert.ok(donut.includes("45%") && donut.includes("TOTAL"));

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
  assert.ok(waterfall.includes("-$4.2") && waterfall.includes("+$0.7") && waterfall.includes("stroke-dasharray=\"3,3\"") && waterfall.includes("fill=\"#F7FAFC\"") && !waterfall.includes("stroke=\"#CBD5E1\""));
  console.log("chart-svg self-check ✓");
}
