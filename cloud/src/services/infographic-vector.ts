// Hybrid Vector-Native Infographic Composer & 5-8 Card Swipeable Carousel Engine
//   - Composes crisp, selectable-text SVG infographics across Portrait (3:4), Landscape (16:9),
//     Print Sheet (US Letter 8.5x11), and Swipeable 4:5 Social/Executive Carousels (5-8 cards)
//   - Combines optional Nano Banana 3 transparent RGBA focal cutouts with deterministic vector
//     typography, KPI tiles, and auto-extracted horizontal comparison bar plots
//   - Enables instant (<100ms) inline section-text edits without regenerating raster pixels
// Self-check: npx tsx src/services/infographic-vector.ts
import assert from "node:assert/strict";
import { fileURLToPath } from "node:url";
import type { InfographicFormat } from "../types";
import {
  contrastRatio,
  ensureAccessibleColorOnBg,
  isValidHexColor,
  pickContrastingInkHex,
} from "./brand-kit";
import type { InfographicPalette, InfographicPlan, InfographicSection } from "./infographic-studio";
import { VISUAL_THEMES, type VisualThemeDefinition } from "./visual-themes";

function escapeXml(s: unknown): string {
  return String(s ?? "")
    .replace(/[\x00-\x08\x0B\x0C\x0E-\x1F]/g, " ")
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&apos;");
}

function escapeHtml(s: unknown): string {
  return String(s ?? "")
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&#39;");
}

function wrapTextLines(raw: string, maxChars: number, maxLines: number): string[] {
  const clean = String(raw || "").replace(/\s+/g, " ").trim();
  if (!clean) return [];
  const words = clean.split(" ");
  const lines: string[] = [];
  let current = "";
  for (const word of words) {
    const candidate = current ? `${current} ${word}` : word;
    if (candidate.length <= maxChars) {
      current = candidate;
    } else {
      if (current) lines.push(current);
      if (lines.length >= maxLines) break;
      current = word.length > maxChars ? `${word.slice(0, maxChars - 1)}…` : word;
    }
  }
  if (current && lines.length < maxLines) {
    lines.push(current);
  }
  if (lines.length === maxLines && words.join(" ").length > lines.join(" ").length + 4) {
    const last = lines[maxLines - 1];
    if (!last.endsWith("…")) {
      lines[maxLines - 1] = `${last.slice(0, Math.max(4, maxChars - 1)).replace(/[\s,.;:]+$/, "")}…`;
    }
  }
  return lines;
}

function renderWrappedSvgText(opts: {
  x: number;
  y: number;
  lines: string[];
  lineHeight: number;
  fontSize: number;
  fontFamily: string;
  fill: string;
  fontWeight?: string | number;
  letterSpacing?: number;
  textAnchor?: "start" | "middle" | "end";
}): string {
  if (opts.lines.length === 0) return "";
  const anchorAttr = opts.textAnchor ? ` text-anchor="${opts.textAnchor}"` : "";
  const weightAttr = opts.fontWeight ? ` font-weight="${opts.fontWeight}"` : "";
  const lsAttr = opts.letterSpacing ? ` letter-spacing="${opts.letterSpacing}"` : "";
  const tspans = opts.lines
    .map((line, i) => `<tspan x="${opts.x}" dy="${i === 0 ? 0 : opts.lineHeight}">${escapeXml(line)}</tspan>`)
    .join("");
  return `<text x="${opts.x}" y="${opts.y}" font-family="${escapeXml(opts.fontFamily)}" font-size="${opts.fontSize}" fill="${opts.fill}"${weightAttr}${lsAttr}${anchorAttr}>${tspans}</text>`;
}

function parseNumericStatValue(stat?: string): number | null {
  if (!stat) return null;
  const cleaned = stat.replace(/,/g, "");
  const m = cleaned.match(/-?\d+(?:\.\d+)?/);
  if (!m) return null;
  const n = Number(m[0]);
  return Number.isFinite(n) ? Math.abs(n) : null;
}

/**
 * Alpha-composites an sRGB foreground `#RRGGBB` color over an opaque `#RRGGBB` background
 * using standard SVG source-over blending (`fg * alpha + bg * (1 - alpha)`).
 */
function compositeHexOverBg(fgHex: string, bgHex: string, alpha: number): string {
  if (!isValidHexColor(fgHex) || !isValidHexColor(bgHex)) {
    return isValidHexColor(bgHex) ? bgHex.toUpperCase() : bgHex;
  }
  const a = Math.max(0, Math.min(1, alpha));
  const fg = parseInt(fgHex.trim().slice(1), 16);
  const bg = parseInt(bgHex.trim().slice(1), 16);
  const blend = (f: number, b: number) =>
    Math.max(0, Math.min(255, Math.round(f * a + b * (1 - a))))
      .toString(16)
      .padStart(2, "0")
      .toUpperCase();
  return `#${blend((fg >> 16) & 255, (bg >> 16) & 255)}${blend((fg >> 8) & 255, (bg >> 8) & 255)}${blend(fg & 255, bg & 255)}`;
}

function pickReadableInkOnBg(preferredHex: string, bgHex: string, minRatio = 4.5): string {
  if (isValidHexColor(preferredHex) && isValidHexColor(bgHex) && contrastRatio(preferredHex, bgHex) >= minRatio) {
    return preferredHex;
  }
  const picked = pickContrastingInkHex(bgHex);
  if (contrastRatio(picked, bgHex) >= minRatio) {
    return picked;
  }
  return pickContrastingInkHex(bgHex, "#FFFFFF", "#000000");
}

interface DerivedInfographicColors {
  headerAccentHex: string;
  headerBadgeInkHex: string;
  coverLeadStatAccentHex: string;
  coverLeadStatLabelInkHex: string;
  summarySourcesAccentHex: string;
  summarySourcesInkHex: string;
  cardAccentHex: string;
  cardSecondaryHex: string;
  cardAccentStatHex: string;
  cardSecondaryStatHex: string;
  cardAccentStatLabelInkHex: string;
  cardSecondaryStatLabelInkHex: string;
  cardPrimaryBarHex: string;
  canvasAccentHex: string;
  canvasSecondaryHex: string;
  canvasAccentStatHex: string;
  canvasSecondaryStatHex: string;
  canvasAccentStatLabelInkHex: string;
  canvasSecondaryStatLabelInkHex: string;
}

/**
 * Computes contrast-safe derived accent & ink colors once per SVG render, preserving
 * existing theme hues verbatim whenever they already satisfy WCAG 2.1 AA (>= 4.5:1)
 * on their actual solid or alpha-composited target surfaces.
 */
function deriveAccessibleInfographicColors(palette: InfographicPalette): DerivedInfographicColors {
  // 1. Header / Cover / Summary accents on palette.primaryHex.
  // When accentHex nearly matches primaryHex (e.g. executive_summary #0F2942 on #0F2942,
  // carbon_mono #171717 on #171717), seed from secondaryHex to preserve vibrant chromatic accents.
  const accentContrastOnPrimary = contrastRatio(palette.accentHex, palette.primaryHex);
  const secondaryContrastOnPrimary = contrastRatio(palette.secondaryHex, palette.primaryHex);
  const headerAccentSeed =
    accentContrastOnPrimary < 1.5 && secondaryContrastOnPrimary > accentContrastOnPrimary
      ? palette.secondaryHex
      : palette.accentHex;
  const headerAccentHex = ensureAccessibleColorOnBg(headerAccentSeed, palette.primaryHex, 4.5);

  const headerBadgeBgHex = compositeHexOverBg(headerAccentHex, palette.primaryHex, 0.22);
  const headerBadgeInkHex = pickReadableInkOnBg(palette.headerInkHex, headerBadgeBgHex, 4.5);

  const coverLeadStatBgHex = compositeHexOverBg(headerAccentHex, palette.primaryHex, 0.18);
  const coverLeadStatAccentHex = ensureAccessibleColorOnBg(headerAccentHex, coverLeadStatBgHex, 4.5);
  const coverLeadStatLabelInkHex = pickReadableInkOnBg(palette.headerInkHex, coverLeadStatBgHex, 4.5);

  const summarySourcesBgHex = compositeHexOverBg(palette.headerInkHex, palette.primaryHex, 0.09);
  const summarySourcesAccentHex = ensureAccessibleColorOnBg(headerAccentHex, summarySourcesBgHex, 4.5);
  const summarySourcesInkHex = pickReadableInkOnBg(palette.headerInkHex, summarySourcesBgHex, 4.5);

  // 2. Content card & mini comparison chart accents on palette.cardBgHex + 0.11-opacity stat pills.
  const cardAccentHex = ensureAccessibleColorOnBg(palette.accentHex, palette.cardBgHex, 4.5);
  const cardSecondaryHex = ensureAccessibleColorOnBg(palette.secondaryHex, palette.cardBgHex, 4.5);
  const cardAccentPillBgHex = compositeHexOverBg(cardAccentHex, palette.cardBgHex, 0.11);
  const cardSecondaryPillBgHex = compositeHexOverBg(cardSecondaryHex, palette.cardBgHex, 0.11);
  const cardAccentStatHex = ensureAccessibleColorOnBg(cardAccentHex, cardAccentPillBgHex, 4.5);
  const cardSecondaryStatHex = ensureAccessibleColorOnBg(cardSecondaryHex, cardSecondaryPillBgHex, 4.5);
  const cardAccentStatLabelInkHex = ensureAccessibleColorOnBg(palette.mutedInkHex, cardAccentPillBgHex, 4.5);
  const cardSecondaryStatLabelInkHex = ensureAccessibleColorOnBg(palette.mutedInkHex, cardSecondaryPillBgHex, 4.5);
  const cardPrimaryBarHex = ensureAccessibleColorOnBg(palette.primaryHex, palette.cardBgHex, 3.0);

  // 3. Canvas accents for poster footer theme labels and carousel insight cards (on palette.canvasHex).
  const canvasAccentHex = ensureAccessibleColorOnBg(palette.accentHex, palette.canvasHex, 4.5);
  const canvasSecondaryHex = ensureAccessibleColorOnBg(palette.secondaryHex, palette.canvasHex, 4.5);
  const canvasAccentPillBgHex = compositeHexOverBg(canvasAccentHex, palette.canvasHex, 0.11);
  const canvasSecondaryPillBgHex = compositeHexOverBg(canvasSecondaryHex, palette.canvasHex, 0.11);
  const canvasAccentStatHex = ensureAccessibleColorOnBg(canvasAccentHex, canvasAccentPillBgHex, 4.5);
  const canvasSecondaryStatHex = ensureAccessibleColorOnBg(canvasSecondaryHex, canvasSecondaryPillBgHex, 4.5);
  const canvasAccentStatLabelInkHex = ensureAccessibleColorOnBg(palette.mutedInkHex, canvasAccentPillBgHex, 4.5);
  const canvasSecondaryStatLabelInkHex = ensureAccessibleColorOnBg(palette.mutedInkHex, canvasSecondaryPillBgHex, 4.5);

  return {
    headerAccentHex,
    headerBadgeInkHex,
    coverLeadStatAccentHex,
    coverLeadStatLabelInkHex,
    summarySourcesAccentHex,
    summarySourcesInkHex,
    cardAccentHex,
    cardSecondaryHex,
    cardAccentStatHex,
    cardSecondaryStatHex,
    cardAccentStatLabelInkHex,
    cardSecondaryStatLabelInkHex,
    cardPrimaryBarHex,
    canvasAccentHex,
    canvasSecondaryHex,
    canvasAccentStatHex,
    canvasSecondaryStatHex,
    canvasAccentStatLabelInkHex,
    canvasSecondaryStatLabelInkHex,
  };
}

function renderMiniComparisonChartSvg(opts: {
  x: number;
  y: number;
  width: number;
  height: number;
  items: Array<{ label: string; value: number; display: string }>;
  palette: InfographicPalette;
  colors: DerivedInfographicColors;
}): string {
  const { x, y, width, height, items, palette, colors } = opts;
  if (items.length < 2) return "";
  const maxVal = Math.max(...items.map(i => i.value), 1);
  const padX = 22;
  const padTop = 38;
  const rowGap = Math.max(26, Math.floor((height - padTop - 16) / items.length));
  const barAreaW = Math.max(120, width - padX * 2 - 210);

  const rows = items.map((item, idx) => {
    const ry = y + padTop + idx * rowGap;
    const barW = Math.max(14, Math.round((item.value / maxVal) * barAreaW));
    const fill = idx === 0 ? colors.cardAccentHex : idx % 2 === 1 ? colors.cardSecondaryHex : colors.cardPrimaryBarHex;
    return `<g>
      <text x="${x + padX}" y="${ry + 14}" font-family="${escapeXml(palette.bodyFont)}, -apple-system, sans-serif" font-size="13" font-weight="600" fill="${palette.inkHex}">${escapeXml(item.label.slice(0, 22))}</text>
      <rect x="${x + padX + 165}" y="${ry + 2}" width="${barAreaW}" height="14" rx="7" fill="${palette.inkHex}" fill-opacity="0.08" />
      <rect x="${x + padX + 165}" y="${ry + 2}" width="${barW}" height="14" rx="7" fill="${fill}" />
      <text x="${x + width - padX}" y="${ry + 14}" text-anchor="end" font-family="ui-monospace, monospace" font-size="13" font-weight="700" fill="${colors.cardAccentHex}">${escapeXml(item.display.slice(0, 14))}</text>
    </g>`;
  });

  return `<g>
    <rect x="${x}" y="${y}" width="${width}" height="${height}" rx="16" fill="${palette.cardBgHex}" stroke="${palette.inkHex}" stroke-opacity="0.12" stroke-width="1.2" />
    <text x="${x + padX}" y="${y + 24}" font-family="${escapeXml(palette.bodyFont)}, -apple-system, sans-serif" font-size="11" font-weight="800" letter-spacing="1.4" fill="${palette.mutedInkHex}">KEY QUANTITATIVE BENCHMARKS</text>
    ${rows.join("\n    ")}
  </g>`;
}

export function composeHybridVectorInfographicSvg(opts: {
  plan: InfographicPlan;
  palette: InfographicPalette;
  format?: InfographicFormat;
  cutoutPngBase64?: string;
}): string {
  const { plan, palette, cutoutPngBase64 } = opts;
  const colors = deriveAccessibleInfographicColors(palette);
  const format: InfographicFormat = opts.format || (plan.orientation === "landscape" ? "landscape" : "portrait");
  const isLandscape = format === "landscape";
  const isPrint = format === "print_sheet";

  const W = isLandscape ? 1600 : isPrint ? 1275 : 1200;
  const H = isLandscape ? 900 : isPrint ? 1650 : 1600;
  const pad = isLandscape ? 48 : 56;
  const innerW = W - pad * 2;
  const displayFont = `${palette.displayFont}, Georgia, -apple-system, serif`;
  const bodyFont = `${palette.bodyFont}, -apple-system, Helvetica Neue, sans-serif`;

  const hasCutout = Boolean(cutoutPngBase64 && cutoutPngBase64.length > 64);
  const titleMaxChars = isLandscape ? (hasCutout ? 44 : 58) : (hasCutout ? 30 : 40);
  const titleLines = wrapTextLines(plan.title || "Research Infographic", titleMaxChars, 2);
  const subtitleLines = wrapTextLines(plan.subtitle || "", isLandscape ? 78 : 56, 2);

  const titleY = isLandscape ? 88 : 112;
  const titleLineHeight = isLandscape ? 40 : 48;
  const subtitleLineHeight = 22;
  const subtitleY = isLandscape
    ? titleY + Math.max(1, titleLines.length) * titleLineHeight + 10
    : 196;
  const headerH = isLandscape
    ? Math.max(
        176,
        subtitleLines.length > 0
          ? subtitleY + (subtitleLines.length - 1) * subtitleLineHeight + 28
          : titleY + Math.max(0, titleLines.length - 1) * titleLineHeight + 36,
      )
    : 240;

  const sections = (plan.sections || []).slice(0, isLandscape ? 4 : 6);
  const numericChartItems = sections
    .map(sec => ({
      label: sec.statLabel || sec.heading,
      value: parseNumericStatValue(sec.stat),
      display: sec.stat || "",
    }))
    .filter((item): item is { label: string; value: number; display: string } => item.value !== null && item.value > 0)
    .slice(0, 4);

  const footerH = 54;
  const contentTop = headerH + 26;
  const contentBottom = H - footerH - 22;
  const availH = contentBottom - contentTop;

  const showChart = !isLandscape && numericChartItems.length >= 2;
  const chartH = showChart ? 184 : 0;
  const cardsAvailH = availH - (showChart ? chartH + 22 : 0);

  const cols = isLandscape ? Math.min(4, Math.max(2, sections.length)) : 2;
  const rows = Math.max(1, Math.ceil(sections.length / cols));
  const gap = 20;
  const cardW = Math.floor((innerW - gap * (cols - 1)) / cols);
  const cardH = Math.floor((cardsAvailH - gap * (rows - 1)) / rows);

  const cardsSvg = sections
    .map((sec, idx) => {
      const col = idx % cols;
      const row = Math.floor(idx / cols);
      const cx = pad + col * (cardW + gap);
      const cy = contentTop + row * (cardH + gap);
      const innerPad = 24;
      const isPrimaryCardAccent = idx % 2 === 0;
      const accentColor = isPrimaryCardAccent ? colors.cardAccentHex : colors.cardSecondaryHex;
      const statAccentColor = isPrimaryCardAccent ? colors.cardAccentStatHex : colors.cardSecondaryStatHex;
      const statLabelInkColor = isPrimaryCardAccent ? colors.cardAccentStatLabelInkHex : colors.cardSecondaryStatLabelInkHex;

      const numBadge = String(idx + 1).padStart(2, "0");
      const headingLines = wrapTextLines(sec.heading, isLandscape ? 24 : 32, 2);
      let cursorY = cy + innerPad + 16;

      const parts: string[] = [
        `<rect x="${cx}" y="${cy}" width="${cardW}" height="${cardH}" rx="18" fill="${palette.cardBgHex}" stroke="${palette.inkHex}" stroke-opacity="0.12" stroke-width="1.2" />`,
        `<rect x="${cx}" y="${cy}" width="${cardW}" height="6" rx="3" fill="${accentColor}" />`,
        `<text x="${cx + innerPad}" y="${cursorY + 6}" font-family="ui-monospace, monospace" font-size="12" font-weight="800" fill="${accentColor}">SECTION ${numBadge}</text>`,
      ];
      cursorY += 32;

      parts.push(
        renderWrappedSvgText({
          x: cx + innerPad,
          y: cursorY,
          lines: headingLines,
          lineHeight: 26,
          fontSize: isLandscape ? 19 : 21,
          fontFamily: displayFont,
          fill: palette.inkHex,
          fontWeight: 700,
        }),
      );
      cursorY += headingLines.length * 26 + 10;

      if (sec.stat) {
        parts.push(
          `<rect x="${cx + innerPad}" y="${cursorY - 4}" width="${cardW - innerPad * 2}" height="${sec.statLabel ? 72 : 52}" rx="12" fill="${accentColor}" fill-opacity="0.11" />`,
        );
        parts.push(
          `<text x="${cx + innerPad + 14}" y="${cursorY + 34}" font-family="${escapeXml(displayFont)}" font-size="${isLandscape ? 30 : 34}" font-weight="800" fill="${statAccentColor}">${escapeXml(sec.stat.slice(0, 18))}</text>`,
        );
        if (sec.statLabel) {
          parts.push(
            `<text x="${cx + innerPad + 14}" y="${cursorY + 56}" font-family="${escapeXml(bodyFont)}" font-size="13" font-weight="600" fill="${statLabelInkColor}">${escapeXml(sec.statLabel.slice(0, 38))}</text>`,
          );
        }
        cursorY += (sec.statLabel ? 84 : 64);
      }

      const maxBulletChars = isLandscape ? 34 : 46;
      const bullets = (sec.bullets || []).slice(0, isLandscape ? 3 : 4);
      for (const bullet of bullets) {
        if (cursorY > cy + cardH - 28) break;
        const bLines = wrapTextLines(bullet, maxBulletChars, 2);
        parts.push(`<circle cx="${cx + innerPad + 5}" cy="${cursorY - 4}" r="3.5" fill="${accentColor}" />`);
        parts.push(
          renderWrappedSvgText({
            x: cx + innerPad + 18,
            y: cursorY,
            lines: bLines,
            lineHeight: 20,
            fontSize: isLandscape ? 14 : 15,
            fontFamily: bodyFont,
            fill: palette.inkHex,
          }),
        );
        cursorY += bLines.length * 20 + 10;
      }

      return `<g>${parts.join("\n  ")}</g>`;
    })
    .join("\n  ");

  const chartSvg = showChart
    ? renderMiniComparisonChartSvg({
        x: pad,
        y: contentTop + cardsAvailH + 18,
        width: innerW,
        height: chartH,
        items: numericChartItems,
        palette,
        colors,
      })
    : "";

  const landscapeCutoutH = Math.min(184, Math.max(120, headerH - 32));
  const landscapeCutoutY = Math.round((headerH - 6 - landscapeCutoutH) / 2);
  const cutoutSvg = hasCutout
    ? `<image href="data:image/png;base64,${cutoutPngBase64}" x="${W - pad - (isLandscape ? 210 : 220)}" y="${isLandscape ? landscapeCutoutY : 22}" width="${isLandscape ? 196 : 210}" height="${isLandscape ? landscapeCutoutH : 196}" preserveAspectRatio="xMidYMid meet" />`
    : "";

  const badgeText = format === "print_sheet"
    ? "PRINT 1-PAGER · HYBRID VECTOR"
    : format === "landscape"
      ? "WIDESCREEN 16:9 · HYBRID VECTOR"
      : "POSTER BRIEF · HYBRID VECTOR";

  return `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ${W} ${H}" width="${W}" height="${H}">
  <rect width="${W}" height="${H}" fill="${palette.canvasHex}" />
  <rect x="0" y="0" width="${W}" height="${headerH}" fill="${palette.primaryHex}" />
  <rect x="0" y="${headerH - 6}" width="${W}" height="6" fill="${colors.headerAccentHex}" />
  <rect x="${pad}" y="${isLandscape ? 24 : 34}" width="256" height="26" rx="13" fill="${colors.headerAccentHex}" fill-opacity="0.22" />
  <text x="${pad + 14}" y="${isLandscape ? 41 : 51}" font-family="ui-monospace, monospace" font-size="11" font-weight="800" letter-spacing="1.3" fill="${colors.headerBadgeInkHex}">${escapeXml(badgeText)}</text>
  ${renderWrappedSvgText({
    x: pad,
    y: titleY,
    lines: titleLines,
    lineHeight: titleLineHeight,
    fontSize: isLandscape ? 34 : 42,
    fontFamily: displayFont,
    fill: palette.headerInkHex,
    fontWeight: 800,
  })}
  ${renderWrappedSvgText({
    x: pad,
    y: subtitleY,
    lines: subtitleLines,
    lineHeight: subtitleLineHeight,
    fontSize: isLandscape ? 15 : 17,
    fontFamily: bodyFont,
    fill: palette.headerInkHex,
  })}
  ${cutoutSvg}
  ${cardsSvg}
  ${chartSvg}
  <line x1="${pad}" y1="${H - footerH}" x2="${W - pad}" y2="${H - footerH}" stroke="${palette.inkHex}" stroke-opacity="0.16" stroke-width="1" />
  <text x="${pad}" y="${H - 22}" font-family="${escapeXml(bodyFont)}" font-size="13" font-weight="600" fill="${palette.mutedInkHex}">${escapeXml((plan.footerSourceLine || "Meeker Grounded Research").slice(0, 96))}</text>
  <text x="${W - pad}" y="${H - 22}" text-anchor="end" font-family="ui-monospace, monospace" font-size="12" font-weight="700" fill="${colors.canvasAccentHex}">${escapeXml(palette.styleName)}</text>
</svg>`;
}

/**
 * Generates a cohesive 5-8 card swipeable 4:5 (1080x1350) carousel in pure selectable vector SVG.
 */
export function composeCarouselCardSvgs(opts: {
  plan: InfographicPlan;
  palette: InfographicPalette;
  cutoutPngBase64?: string;
}): string[] {
  const { plan, palette, cutoutPngBase64 } = opts;
  const colors = deriveAccessibleInfographicColors(palette);
  const W = 1080;
  const H = 1350;
  const pad = 72;
  const displayFont = `${palette.displayFont}, Georgia, -apple-system, serif`;
  const bodyFont = `${palette.bodyFont}, -apple-system, Helvetica Neue, sans-serif`;

  // Ensure 3-6 content sections -> total 5-8 cards (Cover + Sections + Takeaways)
  const rawSections: InfographicSection[] = (plan.sections || []).slice(0, 6);
  const sections: InfographicSection[] = rawSections.length >= 3
    ? rawSections
    : [
        ...rawSections,
        ...Array.from({ length: 3 - rawSections.length }, (_, i) => ({
          heading: `Key Finding ${rawSections.length + i + 1}`,
          bullets: [plan.subtitle || "Evidence-backed highlight from project sources."],
          visualCue: "Structured card",
        })),
      ];
  const totalCards = sections.length + 2;
  const cards: string[] = [];

  // Card 1: Editorial Hero Cover
  const heroTitleLines = wrapTextLines(plan.title || "Research Brief", 22, 4);
  const heroSubLines = wrapTextLines(plan.subtitle || "", 42, 3);
  const leadStat = sections.find(s => s.stat);
  const cutoutBlock = cutoutPngBase64 && cutoutPngBase64.length > 64
    ? `<image href="data:image/png;base64,${cutoutPngBase64}" x="${W - pad - 340}" y="820" width="320" height="320" preserveAspectRatio="xMidYMid meet" />`
    : "";
  cards.push(`<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ${W} ${H}" width="${W}" height="${H}">
  <rect width="${W}" height="${H}" fill="${palette.primaryHex}" />
  <rect x="0" y="0" width="16" height="${H}" fill="${colors.headerAccentHex}" />
  <text x="${pad}" y="112" font-family="ui-monospace, monospace" font-size="18" font-weight="800" letter-spacing="2.4" fill="${colors.headerAccentHex}">01 / ${String(totalCards).padStart(2, "0")} · CAROUSEL BRIEF</text>
  ${renderWrappedSvgText({
    x: pad,
    y: 230,
    lines: heroTitleLines,
    lineHeight: 84,
    fontSize: 70,
    fontFamily: displayFont,
    fill: palette.headerInkHex,
    fontWeight: 800,
  })}
  ${renderWrappedSvgText({
    x: pad,
    y: 620,
    lines: heroSubLines,
    lineHeight: 42,
    fontSize: 30,
    fontFamily: bodyFont,
    fill: palette.headerInkHex,
  })}
  ${leadStat ? `<rect x="${pad}" y="860" width="540" height="190" rx="24" fill="${colors.headerAccentHex}" fill-opacity="0.18" stroke="${colors.headerAccentHex}" stroke-width="2" />
  <text x="${pad + 34}" y="952" font-family="${escapeXml(displayFont)}" font-size="76" font-weight="800" fill="${colors.coverLeadStatAccentHex}">${escapeXml(leadStat.stat!.slice(0, 14))}</text>
  <text x="${pad + 34}" y="1008" font-family="${escapeXml(bodyFont)}" font-size="24" font-weight="600" fill="${colors.coverLeadStatLabelInkHex}">${escapeXml((leadStat.statLabel || leadStat.heading).slice(0, 34))}</text>` : ""}
  ${cutoutBlock}
  <line x1="${pad}" y1="1210" x2="${W - pad}" y2="1210" stroke="${palette.headerInkHex}" stroke-opacity="0.22" stroke-width="1.5" />
  <text x="${pad}" y="1272" font-family="${escapeXml(bodyFont)}" font-size="22" font-weight="700" fill="${palette.headerInkHex}">Swipe to explore ${sections.length} insights →</text>
</svg>`);

  // Cards 2..N-1: Individual Section Insight Cards
  sections.forEach((sec, idx) => {
    const cardNum = idx + 2;
    const isPrimaryInsightAccent = idx % 2 === 0;
    const accent = isPrimaryInsightAccent ? colors.canvasAccentHex : colors.canvasSecondaryHex;
    const statAccent = isPrimaryInsightAccent ? colors.canvasAccentStatHex : colors.canvasSecondaryStatHex;
    const statLabelInk = isPrimaryInsightAccent ? colors.canvasAccentStatLabelInkHex : colors.canvasSecondaryStatLabelInkHex;
    const headLines = wrapTextLines(sec.heading, 24, 3);
    let yCur = 210;
    const headSvg = renderWrappedSvgText({
      x: pad,
      y: yCur,
      lines: headLines,
      lineHeight: 68,
      fontSize: 54,
      fontFamily: displayFont,
      fill: palette.inkHex,
      fontWeight: 800,
    });
    yCur += headLines.length * 68 + 36;

    const statBox = sec.stat
      ? `<rect x="${pad}" y="${yCur}" width="${W - pad * 2}" height="210" rx="26" fill="${accent}" fill-opacity="0.11" stroke="${accent}" stroke-opacity="0.35" stroke-width="2" />
         <text x="${pad + 38}" y="${yCur + 112}" font-family="${escapeXml(displayFont)}" font-size="86" font-weight="800" fill="${statAccent}">${escapeXml(sec.stat.slice(0, 16))}</text>
         <text x="${pad + 38}" y="${yCur + 166}" font-family="${escapeXml(bodyFont)}" font-size="26" font-weight="700" fill="${statLabelInk}">${escapeXml((sec.statLabel || "").slice(0, 44))}</text>`
      : "";
    if (sec.stat) yCur += 258;

    const bulletParts: string[] = [];
    for (const b of (sec.bullets || []).slice(0, 4)) {
      if (yCur > 1140) break;
      const bLines = wrapTextLines(b, 42, 3);
      bulletParts.push(`<circle cx="${pad + 12}" cy="${yCur - 10}" r="8" fill="${accent}" />`);
      bulletParts.push(
        renderWrappedSvgText({
          x: pad + 40,
          y: yCur,
          lines: bLines,
          lineHeight: 42,
          fontSize: 30,
          fontFamily: bodyFont,
          fill: palette.inkHex,
        }),
      );
      yCur += bLines.length * 42 + 28;
    }

    cards.push(`<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ${W} ${H}" width="${W}" height="${H}">
  <rect width="${W}" height="${H}" fill="${palette.canvasHex}" />
  <rect x="0" y="0" width="${W}" height="14" fill="${accent}" />
  <text x="${pad}" y="96" font-family="ui-monospace, monospace" font-size="19" font-weight="800" letter-spacing="2" fill="${accent}">${String(cardNum).padStart(2, "0")} / ${String(totalCards).padStart(2, "0")} · INSIGHT ${idx + 1}</text>
  ${headSvg}
  ${statBox}
  ${bulletParts.join("\n  ")}
  <line x1="${pad}" y1="1216" x2="${W - pad}" y2="1216" stroke="${palette.inkHex}" stroke-opacity="0.14" stroke-width="1.5" />
  <text x="${pad}" y="1276" font-family="${escapeXml(bodyFont)}" font-size="21" font-weight="600" fill="${palette.mutedInkHex}">${escapeXml((plan.title || "").slice(0, 46))}</text>
  <text x="${W - pad}" y="1276" text-anchor="end" font-family="ui-monospace, monospace" font-size="20" font-weight="700" fill="${accent}">${cardNum}/${totalCards}</text>
</svg>`);
  });

  // Final Card: Takeaways & Sources Summary
  const summaryLines = sections.slice(0, 5).map((s, i) => `${i + 1}. ${s.heading}${s.stat ? ` (${s.stat})` : ""}`);
  let sy = 310;
  const summarySvg = summaryLines
    .map(ln => {
      const wrapped = wrapTextLines(ln, 40, 2);
      const node = renderWrappedSvgText({
        x: pad + 26,
        y: sy,
        lines: wrapped,
        lineHeight: 42,
        fontSize: 30,
        fontFamily: bodyFont,
        fill: palette.headerInkHex,
        fontWeight: 600,
      });
      sy += wrapped.length * 42 + 34;
      return node;
    })
    .join("\n  ");

  cards.push(`<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ${W} ${H}" width="${W}" height="${H}">
  <rect width="${W}" height="${H}" fill="${palette.primaryHex}" />
  <rect x="0" y="${H - 16}" width="${W}" height="16" fill="${colors.headerAccentHex}" />
  <text x="${pad}" y="110" font-family="ui-monospace, monospace" font-size="19" font-weight="800" letter-spacing="2" fill="${colors.headerAccentHex}">${String(totalCards).padStart(2, "0")} / ${String(totalCards).padStart(2, "0")} · SUMMARY &amp; SOURCES</text>
  <text x="${pad}" y="206" font-family="${escapeXml(displayFont)}" font-size="60" font-weight="800" fill="${palette.headerInkHex}">Key Takeaways</text>
  ${summarySvg}
  <rect x="${pad}" y="1020" width="${W - pad * 2}" height="170" rx="22" fill="${palette.headerInkHex}" fill-opacity="0.09" />
  <text x="${pad + 32}" y="1074" font-family="ui-monospace, monospace" font-size="16" font-weight="800" letter-spacing="1.6" fill="${colors.summarySourcesAccentHex}">VERIFIED SOURCES</text>
  ${renderWrappedSvgText({
    x: pad + 32,
    y: 1118,
    lines: wrapTextLines(plan.footerSourceLine || "Meeker Grounded Research", 52, 2),
    lineHeight: 30,
    fontSize: 22,
    fontFamily: bodyFont,
    fill: colors.summarySourcesInkHex,
  })}
</svg>`);

  return cards;
}

/**
 * Zero-JS strict-CSP (`script-src 'none'`) public web viewer for /r/:token/infographic
 * and on-device print-ready vector PDF export wrapper.
 */
export function renderPublicInfographicHtml(opts: {
  title: string;
  subtitle?: string;
  primarySvg?: string;
  primaryImageDataUri?: string;
  carouselSvgs?: string[];
  format?: InfographicFormat;
  themeName?: string;
}): string {
  const { title, subtitle, primarySvg, primaryImageDataUri, carouselSvgs, format, themeName } = opts;
  const hasCarousel = Array.isArray(carouselSvgs) && carouselSvgs.length > 0;
  const bodyContent = hasCarousel
    ? `<div class="carousel-strip" aria-label="Swipeable infographic carousel">${carouselSvgs!
        .map(
          (svg, idx) => `<div class="carousel-card">
            <div class="card-badge">Card ${idx + 1} of ${carouselSvgs!.length}</div>
            ${svg}
          </div>`,
        )
        .join("")}</div>`
    : primarySvg
      ? `<div class="poster-frame">${primarySvg}</div>`
      : primaryImageDataUri
        ? `<div class="poster-frame"><img src="${escapeHtml(primaryImageDataUri)}" alt="${escapeHtml(title)}" /></div>`
        : `<p class="empty">Infographic preview unavailable.</p>`;

  return `<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8" />
<meta name="viewport" content="width=device-width, initial-scale=1" />
<title>${escapeHtml(title)} — Meeker Infographic</title>
<style>
  @page { size: ${format === "landscape" ? "letter landscape" : "letter portrait"}; margin: 0.25in; }
  * { box-sizing: border-box; }
  body { margin: 0; padding: 20px; background: #0F172A; color: #F8FAFC; font-family: -apple-system, BlinkMacSystemFont, "Inter", sans-serif; }
  .wrap { max-width: 1120px; margin: 0 auto; }
  .head { display: flex; flex-wrap: wrap; justify-content: space-between; align-items: baseline; gap: 10px; margin-bottom: 18px; }
  .head h1 { margin: 0; font-size: 20px; }
  .head p { margin: 4px 0 0 0; font-size: 13px; color: #94A3B8; }
  .pill { font-size: 11px; font-weight: 700; padding: 4px 10px; border-radius: 999px; background: rgba(245, 158, 11, 0.18); color: #FBBF24; }
  .poster-frame { background: #FFFFFF; border-radius: 14px; overflow: hidden; box-shadow: 0 24px 60px rgba(0,0,0,0.45); }
  .poster-frame svg, .poster-frame img { display: block; width: 100%; height: auto; }
  .carousel-strip { display: flex; gap: 18px; overflow-x: auto; scroll-snap-type: x mandatory; padding-bottom: 16px; }
  .carousel-card { flex: 0 0 min(88vw, 480px); scroll-snap-align: center; background: #1E293B; border-radius: 16px; padding: 10px; box-shadow: 0 18px 40px rgba(0,0,0,0.4); }
  .carousel-card svg { display: block; width: 100%; height: auto; border-radius: 10px; }
  .card-badge { font-size: 11px; font-weight: 700; color: #CBD5E1; margin: 2px 4px 8px 4px; }
  @media print {
    body { background: #FFFFFF; color: #0F172A; padding: 0; }
    .head { display: none; }
    .poster-frame { box-shadow: none; border-radius: 0; }
    .carousel-strip { display: block; overflow: visible; }
    .carousel-card { page-break-after: always; box-shadow: none; background: #FFFFFF; padding: 0; margin-bottom: 16px; }
    .card-badge { display: none; }
  }
</style>
</head>
<body>
  <div class="wrap">
    <div class="head">
      <div>
        <h1>${escapeHtml(title)}</h1>
        ${subtitle ? `<p>${escapeHtml(subtitle)}</p>` : ""}
      </div>
      <span class="pill">${escapeHtml(themeName || "Hybrid Vector")} · ${escapeHtml((format || "portrait").replace("_", " ").toUpperCase())}</span>
    </div>
    ${bodyContent}
  </div>
</body>
</html>`;
}

// ---- Offline Self-Check (`npx tsx src/services/infographic-vector.ts`) -----

if (import.meta.url && process.argv[1] && fileURLToPath(import.meta.url) === process.argv[1]) {
  const samplePalette: InfographicPalette = {
    styleName: "Editorial Magazine",
    visualThemeId: "editorial_magazine",
    isDark: false,
    primaryHex: "#1A1614",
    secondaryHex: "#0F766E",
    accentHex: "#B45309",
    canvasHex: "#FAF7F2",
    cardBgHex: "#FFFFFF",
    darkBgHex: "#1A1614",
    inkHex: "#1C1917",
    mutedInkHex: "#57534E",
    headerInkHex: "#FAF7F2",
    displayFont: "Playfair Display",
    bodyFont: "DM Sans",
    aestheticNotes: "Editorial grid",
  };
  const samplePlan: InfographicPlan = {
    title: "Global Solar & Storage Inflection 2026",
    subtitle: "Utility-scale LCOE drops below legacy gas peakers across 78% of global markets.",
    orientation: "portrait",
    visualTheme: "Editorial Magazine",
    sections: [
      { heading: "Pack Cost Decline", stat: "$89/kWh", statLabel: "LFP turnkey pack", bullets: ["Down 38% over 24 months", "Driven by gigafactory scale"], visualCue: "Battery chart" },
      { heading: "Solar Capacity", stat: "440 GW", statLabel: "Annual installs", bullets: ["44% YoY global growth", "Leads all new grid additions"], visualCue: "Solar bar" },
      { heading: "Storage Duration", stat: "4.2 hr", statLabel: "Median project", bullets: ["Captures evening ramp peaks", "Cuts curtailment by 62%"], visualCue: "Duration gauge" },
      { heading: "Grid Queue", stat: "1,250 GW", statLabel: "Active queue", bullets: ["Fast-track reforms underway", "Co-location cuts wait 50%"], visualCue: "Flow arrow" },
    ],
    footerSourceLine: "Sources: IEA 2026, BloombergNEF, Lazard LCOE",
    imagePrompt: "",
  };

  const portraitSvg = composeHybridVectorInfographicSvg({ plan: samplePlan, palette: samplePalette, format: "portrait" });
  assert.ok(portraitSvg.startsWith("<svg") && portraitSvg.includes("viewBox=\"0 0 1200 1600\""));
  assert.ok(portraitSvg.includes("$89/kWh") && portraitSvg.includes("KEY QUANTITATIVE BENCHMARKS"));

  const landscapeSvg = composeHybridVectorInfographicSvg({ plan: samplePlan, palette: samplePalette, format: "landscape" });
  assert.ok(landscapeSvg.includes("viewBox=\"0 0 1600 900\""));

  const printSvg = composeHybridVectorInfographicSvg({ plan: samplePlan, palette: samplePalette, format: "print_sheet" });
  assert.ok(printSvg.includes("viewBox=\"0 0 1275 1650\""));

  const carousel = composeCarouselCardSvgs({ plan: samplePlan, palette: samplePalette });
  assert.equal(carousel.length, 6, "4 sections -> 6 swipeable 4:5 cards (cover + 4 insights + summary)");
  assert.ok(carousel.every(c => c.includes("viewBox=\"0 0 1080 1350\"")));

  const pubHtml = renderPublicInfographicHtml({
    title: samplePlan.title,
    subtitle: samplePlan.subtitle,
    carouselSvgs: carousel,
    format: "carousel",
    themeName: samplePalette.styleName,
  });
  assert.ok(!pubHtml.includes("<script"), "Public infographic HTML must have zero inline script");
  assert.ok(pubHtml.includes("Card 1 of 6"));

  // Verify portrait & print_sheet preserve baseline header geometry (headerH=240, title y=112, subtitle y=196)
  for (const [label, svg, width] of [
    ["portrait", portraitSvg, 1200],
    ["print_sheet", printSvg, 1275],
  ] as const) {
    assert.ok(svg.includes(`<rect x="0" y="0" width="${width}" height="240"`), `${label} must preserve headerH=240`);
    assert.ok(svg.includes(`x="56" y="112"`), `${label} must preserve title y=112`);
    assert.ok(svg.includes(`x="56" y="196"`), `${label} must preserve subtitle y=196`);
  }

  // ---- WCAG 2.1 AA Accent Contrast Verification Across All 21 Visual Themes ----
  const buildThemePalette = (theme: VisualThemeDefinition): InfographicPalette => {
    const headerInkHex = pickContrastingInkHex(
      theme.darkBgHex,
      theme.isDark ? theme.inkHex : "#FFFFFF",
      "#0F172A",
    );
    return {
      styleName: theme.name,
      visualThemeId: theme.id,
      isDark: theme.isDark,
      primaryHex: theme.darkBgHex,
      secondaryHex: theme.secondaryHex,
      accentHex: theme.accentHex,
      canvasHex: theme.canvasBgHex,
      cardBgHex: theme.surfaceBgHex,
      darkBgHex: theme.darkBgHex,
      inkHex: theme.inkHex,
      mutedInkHex: theme.mutedInkHex,
      headerInkHex,
      displayFont: theme.displayFont,
      bodyFont: theme.bodyFont,
      aestheticNotes: theme.infographicDirection,
    };
  };

  const assertWcagAA = (fg: string, bg: string, ctx: string) => {
    const ratio = contrastRatio(fg, bg);
    assert.ok(
      ratio >= 4.5,
      `${ctx}: expected >= 4.5:1 WCAG AA contrast, got ${ratio.toFixed(2)}:1 (${fg} on ${bg})`,
    );
  };

  assert.equal(VISUAL_THEMES.length, 21, "expected all 21 VISUAL_THEMES in catalog");

  for (const theme of VISUAL_THEMES) {
    const themePalette = buildThemePalette(theme);
    const formats: Array<{ fmt: InfographicFormat; width: number; expectChart: boolean }> = [
      { fmt: "portrait", width: 1200, expectChart: true },
      { fmt: "landscape", width: 1600, expectChart: false },
      { fmt: "print_sheet", width: 1275, expectChart: true },
    ];

    for (const { fmt, width, expectChart } of formats) {
      const svg = composeHybridVectorInfographicSvg({ plan: samplePlan, palette: themePalette, format: fmt });

      // Header accent bar on primaryHex
      const accentBarMatch = svg.match(new RegExp(`<rect x="0" y="\\d+" width="${width}" height="6" fill="(#[0-9A-Fa-f]{6})" />`));
      assert.ok(accentBarMatch, `${theme.id}/${fmt}: missing header accent bar`);
      assertWcagAA(accentBarMatch[1], themePalette.primaryHex, `${theme.id}/${fmt} header accent bar`);

      // Header badge text over 0.22-opacity headerAccentHex pill
      const badgePillMatch = svg.match(/<rect x="\d+" y="\d+" width="256" height="26" rx="13" fill="(#[0-9A-Fa-f]{6})" fill-opacity="0\.22" \/>\s*<text[^>]+fill="(#[0-9A-Fa-f]{6})">[^<]*HYBRID VECTOR<\/text>/);
      assert.ok(badgePillMatch, `${theme.id}/${fmt}: missing header badge pill/text`);
      const badgeBgHex = compositeHexOverBg(badgePillMatch[1], themePalette.primaryHex, 0.22);
      assertWcagAA(badgePillMatch[2], badgeBgHex, `${theme.id}/${fmt} header badge text`);

      // Footer theme label on canvasHex
      const escapedStyleName = escapeXml(themePalette.styleName).replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
      const footerThemeMatch = svg.match(new RegExp(`<text[^>]+text-anchor="end"[^>]+fill="(#[0-9A-Fa-f]{6})">${escapedStyleName}</text>`));
      assert.ok(footerThemeMatch, `${theme.id}/${fmt}: missing footer theme label`);
      assertWcagAA(footerThemeMatch[1], themePalette.canvasHex, `${theme.id}/${fmt} footer theme label`);

      // Content card eyebrows (SECTION 01..04) on cardBgHex
      const eyebrowMatches = [...svg.matchAll(/<text[^>]+fill="(#[0-9A-Fa-f]{6})">SECTION 0\d<\/text>/g)];
      assert.equal(eyebrowMatches.length, 4, `${theme.id}/${fmt}: expected 4 section eyebrows`);
      for (const [i, m] of eyebrowMatches.entries()) {
        assertWcagAA(m[1], themePalette.cardBgHex, `${theme.id}/${fmt} card ${i + 1} eyebrow`);
      }

      // Content card stat pills (0.11-opacity over cardBgHex) + stat value + stat label
      const statPillMatches = [
        ...svg.matchAll(
          /<rect[^>]+rx="12" fill="(#[0-9A-Fa-f]{6})" fill-opacity="0\.11" \/>\s*<text[^>]+fill="(#[0-9A-Fa-f]{6})">[^<]+<\/text>\s*<text[^>]+fill="(#[0-9A-Fa-f]{6})">[^<]+<\/text>/g,
        ),
      ];
      assert.equal(statPillMatches.length, 4, `${theme.id}/${fmt}: expected 4 content card stat pills`);
      for (const [i, m] of statPillMatches.entries()) {
        const pillBgHex = compositeHexOverBg(m[1], themePalette.cardBgHex, 0.11);
        assertWcagAA(m[2], pillBgHex, `${theme.id}/${fmt} card ${i + 1} stat value`);
        assertWcagAA(m[3], pillBgHex, `${theme.id}/${fmt} card ${i + 1} stat label`);
      }

      // Mini comparison chart value labels on cardBgHex (portrait & print_sheet)
      if (expectChart) {
        const chartValMatches = [
          ...svg.matchAll(
            /<text[^>]+text-anchor="end" font-family="ui-monospace, monospace" font-size="13" font-weight="700" fill="(#[0-9A-Fa-f]{6})">[^<]+<\/text>/g,
          ),
        ];
        assert.equal(chartValMatches.length, 4, `${theme.id}/${fmt}: expected 4 mini-chart value labels`);
        for (const [i, m] of chartValMatches.entries()) {
          assertWcagAA(m[1], themePalette.cardBgHex, `${theme.id}/${fmt} mini-chart row ${i + 1} value`);
        }
      }
    }

    // Carousel cards: Cover (0), Insight cards (1..4), Summary (5)
    const themeCarousel = composeCarouselCardSvgs({ plan: samplePlan, palette: themePalette });
    assert.equal(themeCarousel.length, 6, `${theme.id}: expected 6 carousel cards`);

    // Cover card
    const coverSvg = themeCarousel[0];
    const coverEyebrow = coverSvg.match(/<text[^>]+fill="(#[0-9A-Fa-f]{6})">01 \/ 06 · CAROUSEL BRIEF<\/text>/);
    assert.ok(coverEyebrow, `${theme.id}: missing carousel cover eyebrow`);
    assertWcagAA(coverEyebrow[1], themePalette.primaryHex, `${theme.id} cover eyebrow`);

    // Verbatim preservation when raw accentHex already meets >= 4.5:1 on primaryHex
    if (contrastRatio(themePalette.accentHex, themePalette.primaryHex) >= 4.5) {
      assert.equal(
        coverEyebrow[1],
        themePalette.accentHex.toUpperCase(),
        `${theme.id}: raw accentHex already satisfies WCAG AA on primaryHex and must be preserved verbatim`,
      );
    }

    // Flagship consulting/mono themes must use a visible chromatic blue accent (not invisible primaryHex or flat gray)
    if (theme.id === "executive_summary" || theme.id === "carbon_mono") {
      assert.notEqual(coverEyebrow[1], themePalette.primaryHex.toUpperCase(), `${theme.id}: cover accent must not match primaryHex`);
      const rgb = parseInt(coverEyebrow[1].slice(1), 16);
      const r = (rgb >> 16) & 255;
      const b = rgb & 255;
      assert.ok(b > r + 40, `${theme.id}: expected vibrant blue accent seeded from secondaryHex, got ${coverEyebrow[1]}`);
    }

    const coverLeadStat = coverSvg.match(
      /<rect[^>]+rx="24" fill="(#[0-9A-Fa-f]{6})" fill-opacity="0\.18" stroke="(#[0-9A-Fa-f]{6})" stroke-width="2" \/>\s*<text[^>]+font-size="76"[^>]+fill="(#[0-9A-Fa-f]{6})">[^<]+<\/text>\s*<text[^>]+font-size="24"[^>]+fill="(#[0-9A-Fa-f]{6})">[^<]+<\/text>/,
    );
    assert.ok(coverLeadStat, `${theme.id}: missing carousel cover leadStat box`);
    const coverLeadBgHex = compositeHexOverBg(coverLeadStat[1], themePalette.primaryHex, 0.18);
    assertWcagAA(coverLeadStat[3], coverLeadBgHex, `${theme.id} cover 76px hero stat`);
    assertWcagAA(coverLeadStat[4], coverLeadBgHex, `${theme.id} cover hero stat label`);

    // Insight cards (1..4)
    for (let i = 1; i <= 4; i++) {
      const insightSvg = themeCarousel[i];
      const insightEyebrow = insightSvg.match(/<text[^>]+fill="(#[0-9A-Fa-f]{6})">0\d \/ 06 · INSIGHT \d<\/text>/);
      assert.ok(insightEyebrow, `${theme.id}: missing insight card ${i} eyebrow`);
      assertWcagAA(insightEyebrow[1], themePalette.canvasHex, `${theme.id} insight ${i} eyebrow`);

      const insightStat = insightSvg.match(
        /<rect[^>]+rx="26" fill="(#[0-9A-Fa-f]{6})" fill-opacity="0\.11"[^>]+>\s*<text[^>]+font-size="86"[^>]+fill="(#[0-9A-Fa-f]{6})">[^<]+<\/text>\s*<text[^>]+font-size="26"[^>]+fill="(#[0-9A-Fa-f]{6})">[^<]+<\/text>/,
      );
      assert.ok(insightStat, `${theme.id}: missing insight card ${i} stat box`);
      const insightPillBgHex = compositeHexOverBg(insightStat[1], themePalette.canvasHex, 0.11);
      assertWcagAA(insightStat[2], insightPillBgHex, `${theme.id} insight ${i} 86px stat`);
      assertWcagAA(insightStat[3], insightPillBgHex, `${theme.id} insight ${i} stat label`);

      const pageCounter = insightSvg.match(new RegExp(`<text[^>]+text-anchor="end"[^>]+fill="(#[0-9A-Fa-f]{6})">${i + 1}/6</text>`));
      assert.ok(pageCounter, `${theme.id}: missing insight card ${i} page counter`);
      assertWcagAA(pageCounter[1], themePalette.canvasHex, `${theme.id} insight ${i} page counter`);
    }

    // Summary card (5)
    const summarySvg = themeCarousel[5];
    const summaryEyebrow = summarySvg.match(/<text[^>]+fill="(#[0-9A-Fa-f]{6})">06 \/ 06 · SUMMARY &amp; SOURCES<\/text>/);
    assert.ok(summaryEyebrow, `${theme.id}: missing summary card eyebrow`);
    assertWcagAA(summaryEyebrow[1], themePalette.primaryHex, `${theme.id} summary eyebrow`);

    const summarySources = summarySvg.match(
      /<rect[^>]+rx="22" fill="(#[0-9A-Fa-f]{6})" fill-opacity="0\.09" \/>\s*<text[^>]+fill="(#[0-9A-Fa-f]{6})">VERIFIED SOURCES<\/text>/,
    );
    assert.ok(summarySources, `${theme.id}: missing summary VERIFIED SOURCES box`);
    const summarySourcesBgHex = compositeHexOverBg(summarySources[1], themePalette.primaryHex, 0.09);
    assertWcagAA(summarySources[2], summarySourcesBgHex, `${theme.id} summary VERIFIED SOURCES label`);
  }

  // ---- Dynamic Landscape Header & Cutout Geometry (2-line title + 2-line subtitle) ----
  const longLandscapePlan: InfographicPlan = {
    ...samplePlan,
    orientation: "landscape",
    title: "Global Utility-Scale Solar, Grid Storage, and Industrial Electrification Inflection",
    subtitle: "Utility-scale solar plus four-hour LFP storage now undercuts legacy combined-cycle gas peakers across 78% of major global electricity markets.",
  };
  const dummyCutoutBase64 = "A".repeat(128);
  for (const [variantName, cutout] of [
    ["without cutout", undefined],
    ["with cutout", dummyCutoutBase64],
  ] as const) {
    const svg = composeHybridVectorInfographicSvg({
      plan: longLandscapePlan,
      palette: samplePalette,
      format: "landscape",
      cutoutPngBase64: cutout,
    });
    assert.ok(svg.includes('viewBox="0 0 1600 900"'), `landscape (${variantName}): must keep 1600x900 viewBox`);

    const headerRect = svg.match(/<rect x="0" y="0" width="1600" height="(\d+)" fill="[^"]+" \/>/);
    const accentBar = svg.match(/<rect x="0" y="(\d+)" width="1600" height="6" fill="[^"]+" \/>/);
    const titleEl = svg.match(/<text x="48" y="(\d+)"[^>]+font-size="34"[^>]*>(.*?)<\/text>/);
    const subtitleEl = svg.match(/<text x="48" y="(\d+)"[^>]+font-size="15"[^>]*>(.*?)<\/text>/);

    assert.ok(headerRect && accentBar && titleEl && subtitleEl, `landscape (${variantName}): missing header elements`);
    const headerH = Number(headerRect[1]);
    const accentBarY = Number(accentBar[1]);
    const titleY = Number(titleEl[1]);
    const subtitleY = Number(subtitleEl[1]);
    const titleTspanCount = (titleEl[2].match(/<tspan\b/g) || []).length;
    const subtitleTspanCount = (subtitleEl[2].match(/<tspan\b/g) || []).length;

    assert.equal(titleTspanCount, 2, `landscape (${variantName}): fixture title must wrap to 2 lines`);
    assert.equal(subtitleTspanCount, 2, `landscape (${variantName}): fixture subtitle must wrap to 2 lines`);
    assert.equal(accentBarY, headerH - 6, `landscape (${variantName}): accent bar must align to headerH - 6`);
    assert.ok(subtitleY >= titleY + 40 + 18 && subtitleY >= 178, `landscape (${variantName}): subtitleY=${subtitleY} must clear 2-line title at titleY=${titleY}`);
    assert.ok(accentBarY > subtitleY + 22 + 12, `landscape (${variantName}): accentBarY=${accentBarY} must clear 2-line subtitle at subtitleY=${subtitleY}`);
    assert.ok(headerH > 176, `landscape (${variantName}): headerH=${headerH} must expand dynamically past 176`);

    if (cutout) {
      const imgMatch = svg.match(/<image href="data:image\/png;base64,[^"]+" x="(\d+)" y="(\d+)" width="(\d+)" height="(\d+)"/);
      assert.ok(imgMatch, "landscape (with cutout): missing cutout <image>");
      const cutoutY = Number(imgMatch[2]);
      const cutoutH = Number(imgMatch[4]);
      assert.ok(cutoutY > 0 && cutoutY + cutoutH < accentBarY, `landscape cutout [${cutoutY}, ${cutoutY + cutoutH}] must stay strictly inside header above accent bar y=${accentBarY}`);
      assert.ok(
        Math.abs(cutoutY - (accentBarY - (cutoutY + cutoutH))) <= 1,
        `landscape cutout must be vertically centered above accent bar (top=${cutoutY}, bottomGap=${accentBarY - (cutoutY + cutoutH)})`,
      );
    }

    const cardRects = [...svg.matchAll(/<rect x="(\d+)" y="(\d+)" width="(\d+)" height="(\d+)" rx="18" fill="[^"]+" stroke=/g)];
    assert.equal(cardRects.length, 4, `landscape (${variantName}): expected 4 content cards`);
    for (const [i, m] of cardRects.entries()) {
      const cardY = Number(m[2]);
      const cardH = Number(m[4]);
      assert.equal(cardY, headerH + 26, `landscape (${variantName}) card ${i + 1}: must start at contentTop = headerH + 26`);
      assert.ok(cardY + cardH <= 900 - 54, `landscape (${variantName}) card ${i + 1}: bottom ${cardY + cardH} must not overflow footer/H=900`);
    }
  }

  console.log(
    `infographic-vector self-check ✓ (portrait/landscape/print SVG + 6-card 4:5 carousel + zero-JS viewer + all ${VISUAL_THEMES.length} themes WCAG AA contrast + dynamic 2-line landscape header verified)`,
  );
}
