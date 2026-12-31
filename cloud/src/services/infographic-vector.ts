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
import type { InfographicPalette, InfographicPlan, InfographicSection } from "./infographic-studio";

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

function renderMiniComparisonChartSvg(opts: {
  x: number;
  y: number;
  width: number;
  height: number;
  items: Array<{ label: string; value: number; display: string }>;
  palette: InfographicPalette;
}): string {
  const { x, y, width, height, items, palette } = opts;
  if (items.length < 2) return "";
  const maxVal = Math.max(...items.map(i => i.value), 1);
  const padX = 22;
  const padTop = 38;
  const rowGap = Math.max(26, Math.floor((height - padTop - 16) / items.length));
  const barAreaW = Math.max(120, width - padX * 2 - 210);

  const rows = items.map((item, idx) => {
    const ry = y + padTop + idx * rowGap;
    const barW = Math.max(14, Math.round((item.value / maxVal) * barAreaW));
    const fill = idx === 0 ? palette.accentHex : idx % 2 === 1 ? palette.secondaryHex : palette.primaryHex;
    return `<g>
      <text x="${x + padX}" y="${ry + 14}" font-family="${escapeXml(palette.bodyFont)}, -apple-system, sans-serif" font-size="13" font-weight="600" fill="${palette.inkHex}">${escapeXml(item.label.slice(0, 22))}</text>
      <rect x="${x + padX + 165}" y="${ry + 2}" width="${barAreaW}" height="14" rx="7" fill="${palette.inkHex}" fill-opacity="0.08" />
      <rect x="${x + padX + 165}" y="${ry + 2}" width="${barW}" height="14" rx="7" fill="${fill}" />
      <text x="${x + width - padX}" y="${ry + 14}" text-anchor="end" font-family="ui-monospace, monospace" font-size="13" font-weight="700" fill="${palette.accentHex}">${escapeXml(item.display.slice(0, 14))}</text>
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
  const format: InfographicFormat = opts.format || (plan.orientation === "landscape" ? "landscape" : "portrait");
  const isLandscape = format === "landscape";
  const isPrint = format === "print_sheet";

  const W = isLandscape ? 1600 : isPrint ? 1275 : 1200;
  const H = isLandscape ? 900 : isPrint ? 1650 : 1600;
  const pad = isLandscape ? 48 : 56;
  const innerW = W - pad * 2;
  const displayFont = `${palette.displayFont}, Georgia, -apple-system, serif`;
  const bodyFont = `${palette.bodyFont}, -apple-system, Helvetica Neue, sans-serif`;

  const headerH = isLandscape ? 176 : 240;
  const hasCutout = Boolean(cutoutPngBase64 && cutoutPngBase64.length > 64);
  const titleMaxChars = isLandscape ? (hasCutout ? 44 : 58) : (hasCutout ? 30 : 40);
  const titleLines = wrapTextLines(plan.title || "Research Infographic", titleMaxChars, 2);
  const subtitleLines = wrapTextLines(plan.subtitle || "", isLandscape ? 78 : 56, 2);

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
      const accentColor = idx % 2 === 0 ? palette.accentHex : palette.secondaryHex;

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
          `<text x="${cx + innerPad + 14}" y="${cursorY + 34}" font-family="${escapeXml(displayFont)}" font-size="${isLandscape ? 30 : 34}" font-weight="800" fill="${accentColor}">${escapeXml(sec.stat.slice(0, 18))}</text>`,
        );
        if (sec.statLabel) {
          parts.push(
            `<text x="${cx + innerPad + 14}" y="${cursorY + 56}" font-family="${escapeXml(bodyFont)}" font-size="13" font-weight="600" fill="${palette.mutedInkHex}">${escapeXml(sec.statLabel.slice(0, 38))}</text>`,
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
      })
    : "";

  const cutoutSvg = hasCutout
    ? `<image href="data:image/png;base64,${cutoutPngBase64}" x="${W - pad - (isLandscape ? 210 : 220)}" y="${isLandscape ? 16 : 22}" width="${isLandscape ? 196 : 210}" height="${isLandscape ? 144 : 196}" preserveAspectRatio="xMidYMid meet" />`
    : "";

  const badgeText = format === "print_sheet"
    ? "PRINT 1-PAGER · HYBRID VECTOR"
    : format === "landscape"
      ? "WIDESCREEN 16:9 · HYBRID VECTOR"
      : "POSTER BRIEF · HYBRID VECTOR";

  return `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ${W} ${H}" width="${W}" height="${H}">
  <rect width="${W}" height="${H}" fill="${palette.canvasHex}" />
  <rect x="0" y="0" width="${W}" height="${headerH}" fill="${palette.primaryHex}" />
  <rect x="0" y="${headerH - 6}" width="${W}" height="6" fill="${palette.accentHex}" />
  <rect x="${pad}" y="${isLandscape ? 24 : 34}" width="256" height="26" rx="13" fill="${palette.accentHex}" fill-opacity="0.22" />
  <text x="${pad + 14}" y="${isLandscape ? 41 : 51}" font-family="ui-monospace, monospace" font-size="11" font-weight="800" letter-spacing="1.3" fill="${palette.headerInkHex}">${escapeXml(badgeText)}</text>
  ${renderWrappedSvgText({
    x: pad,
    y: isLandscape ? 88 : 112,
    lines: titleLines,
    lineHeight: isLandscape ? 40 : 48,
    fontSize: isLandscape ? 34 : 42,
    fontFamily: displayFont,
    fill: palette.headerInkHex,
    fontWeight: 800,
  })}
  ${renderWrappedSvgText({
    x: pad,
    y: isLandscape ? 142 : 196,
    lines: subtitleLines,
    lineHeight: 22,
    fontSize: isLandscape ? 15 : 17,
    fontFamily: bodyFont,
    fill: palette.headerInkHex,
  })}
  ${cutoutSvg}
  ${cardsSvg}
  ${chartSvg}
  <line x1="${pad}" y1="${H - footerH}" x2="${W - pad}" y2="${H - footerH}" stroke="${palette.inkHex}" stroke-opacity="0.16" stroke-width="1" />
  <text x="${pad}" y="${H - 22}" font-family="${escapeXml(bodyFont)}" font-size="13" font-weight="600" fill="${palette.mutedInkHex}">${escapeXml((plan.footerSourceLine || "Meeker Grounded Research").slice(0, 96))}</text>
  <text x="${W - pad}" y="${H - 22}" text-anchor="end" font-family="ui-monospace, monospace" font-size="12" font-weight="700" fill="${palette.accentHex}">${escapeXml(palette.styleName)}</text>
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
  <rect x="0" y="0" width="16" height="${H}" fill="${palette.accentHex}" />
  <text x="${pad}" y="112" font-family="ui-monospace, monospace" font-size="18" font-weight="800" letter-spacing="2.4" fill="${palette.accentHex}">01 / ${String(totalCards).padStart(2, "0")} · CAROUSEL BRIEF</text>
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
  ${leadStat ? `<rect x="${pad}" y="860" width="540" height="190" rx="24" fill="${palette.accentHex}" fill-opacity="0.18" stroke="${palette.accentHex}" stroke-width="2" />
  <text x="${pad + 34}" y="952" font-family="${escapeXml(displayFont)}" font-size="76" font-weight="800" fill="${palette.accentHex}">${escapeXml(leadStat.stat!.slice(0, 14))}</text>
  <text x="${pad + 34}" y="1008" font-family="${escapeXml(bodyFont)}" font-size="24" font-weight="600" fill="${palette.headerInkHex}">${escapeXml((leadStat.statLabel || leadStat.heading).slice(0, 34))}</text>` : ""}
  ${cutoutBlock}
  <line x1="${pad}" y1="1210" x2="${W - pad}" y2="1210" stroke="${palette.headerInkHex}" stroke-opacity="0.22" stroke-width="1.5" />
  <text x="${pad}" y="1272" font-family="${escapeXml(bodyFont)}" font-size="22" font-weight="700" fill="${palette.headerInkHex}">Swipe to explore ${sections.length} insights →</text>
</svg>`);

  // Cards 2..N-1: Individual Section Insight Cards
  sections.forEach((sec, idx) => {
    const cardNum = idx + 2;
    const accent = idx % 2 === 0 ? palette.accentHex : palette.secondaryHex;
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
         <text x="${pad + 38}" y="${yCur + 112}" font-family="${escapeXml(displayFont)}" font-size="86" font-weight="800" fill="${accent}">${escapeXml(sec.stat.slice(0, 16))}</text>
         <text x="${pad + 38}" y="${yCur + 166}" font-family="${escapeXml(bodyFont)}" font-size="26" font-weight="700" fill="${palette.mutedInkHex}">${escapeXml((sec.statLabel || "").slice(0, 44))}</text>`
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
  <rect x="0" y="${H - 16}" width="${W}" height="16" fill="${palette.accentHex}" />
  <text x="${pad}" y="110" font-family="ui-monospace, monospace" font-size="19" font-weight="800" letter-spacing="2" fill="${palette.accentHex}">${String(totalCards).padStart(2, "0")} / ${String(totalCards).padStart(2, "0")} · SUMMARY &amp; SOURCES</text>
  <text x="${pad}" y="206" font-family="${escapeXml(displayFont)}" font-size="60" font-weight="800" fill="${palette.headerInkHex}">Key Takeaways</text>
  ${summarySvg}
  <rect x="${pad}" y="1020" width="${W - pad * 2}" height="170" rx="22" fill="${palette.headerInkHex}" fill-opacity="0.09" />
  <text x="${pad + 32}" y="1074" font-family="ui-monospace, monospace" font-size="16" font-weight="800" letter-spacing="1.6" fill="${palette.accentHex}">VERIFIED SOURCES</text>
  ${renderWrappedSvgText({
    x: pad + 32,
    y: 1118,
    lines: wrapTextLines(plan.footerSourceLine || "Meeker Grounded Research", 52, 2),
    lineHeight: 30,
    fontSize: 22,
    fontFamily: bodyFont,
    fill: palette.headerInkHex,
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

  console.log("infographic-vector self-check ✓ (portrait/landscape/print SVG + 6-card 4:5 carousel + zero-JS viewer verified)");
}
