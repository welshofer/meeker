// Standalone Native Slide Deck v4 Renderer & Editable OOXML (.pptx) Exporter
//   - Renders all 15 Meeker executive layouts across all 21 Visual Themes into a self-contained
//     zero-CDN, nonce-CSP 16:9 HTML5/SVG presentation player with speaker notes & grid overview
//   - Renders printable 2-up speaker-notes handout HTML for instant PDF / print export
//   - Builds valid, editable PresentationML (.pptx) OOXML archives in pure Node via zip-builder.ts
// Self-check: npx tsx src/services/slides-native.ts
import assert from "node:assert/strict";
import { fileURLToPath } from "node:url";
import zlib from "node:zlib";
import type {
  DeckStoryboard,
  SlideBullet,
  SlideSpec,
  SlideTheme,
} from "./slides-studio";
import { buildZipArchive, type ZipEntryInput } from "./zip-builder";

export const SLIDES_CSP_NONCE_TOKEN = "__MEEKER_SLIDES_NONCE__";

export interface EmbeddedSlideImage {
  mimeType: string;
  base64: string;
  data?: Buffer;
  width?: number;
  height?: number;
}

function escapeHtml(s: unknown): string {
  return String(s ?? "")
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&#39;");
}

function escapeXml(s: unknown): string {
  return String(s ?? "")
    .replace(/[\x00-\x08\x0B\x0C\x0E-\x1F]/g, " ")
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&apos;");
}

function rgbToHexStr(c: { red: number; green: number; blue: number }): string {
  const ch = (v: number) => Math.max(0, Math.min(255, Math.round(v * 255))).toString(16).padStart(2, "0").toUpperCase();
  return `#${ch(c.red)}${ch(c.green)}${ch(c.blue)}`;
}

function hexNoHash(hex: string, fallback = "1E293B"): string {
  const clean = String(hex || "").replace(/^#/, "").trim().toUpperCase();
  if (/^[0-9A-F]{6}$/.test(clean)) return clean;
  if (/^[0-9A-F]{3}$/.test(clean)) return clean.split("").map(x => x + x).join("");
  return fallback;
}

export function injectSlidesCspNonce(html: string, nonce: string): string {
  return html.split(SLIDES_CSP_NONCE_TOKEN).join(nonce);
}

function renderBulletsHtml(bullets: SlideBullet[] | undefined, maxCount = 5): string {
  const list = (bullets || []).slice(0, maxCount);
  if (list.length === 0) return "";
  return `<ul class="sl-bullets">${list
    .map(
      b =>
        `<li><span class="sl-bullet-dot"></span><div>${
          b.lead ? `<strong>${escapeHtml(b.lead)}</strong> ` : ""
        }<span>${escapeHtml(b.body)}</span></div></li>`,
    )
    .join("")}</ul>`;
}

function renderSlideVisualFigure(
  img: EmbeddedSlideImage | undefined,
  caption?: string,
  sourceNote?: string,
  extraClass = "",
): string {
  if (!img) {
    return `<div class="sl-visual-placeholder ${extraClass}"><div class="sl-visual-placeholder-inner">${escapeHtml(caption || "Visual evidence")}</div></div>`;
  }
  const safeMime = /^image\/(png|jpeg|jpg|webp|svg\+xml)$/i.test(img.mimeType) ? img.mimeType : "image/png";
  const src = `data:${safeMime};base64,${img.base64}`;
  return `<figure class="sl-visual ${extraClass}">
    <img src="${src}" alt="${escapeHtml(caption || "Slide visual")}" loading="eager" />
    ${caption || sourceNote ? `<figcaption>${escapeHtml(caption || "")}${caption && sourceNote ? " · " : ""}${sourceNote ? `<span class="sl-src">${escapeHtml(sourceNote)}</span>` : ""}</figcaption>` : ""}
  </figure>`;
}

function renderSlideBodyHtml(
  slide: SlideSpec,
  index: number,
  total: number,
  deckTitle: string,
  img?: EmbeddedSlideImage,
): string {
  const isDarkSlide = slide.layout === "cover" || slide.layout === "section_divider" || slide.layout === "quote_insight";
  const eyebrowHtml = slide.eyebrow ? `<div class="sl-eyebrow">${escapeHtml(slide.eyebrow)}</div>` : "";
  const titleHtml = `<h2 class="sl-title">${escapeHtml(slide.title)}</h2>`;
  const subtitleHtml = slide.subtitle ? `<p class="sl-subtitle">${escapeHtml(slide.subtitle)}</p>` : "";
  const calloutHtml = slide.callout ? `<div class="sl-callout">${escapeHtml(slide.callout)}</div>` : "";
  const footerHtml = slide.layout === "cover"
    ? ""
    : `<footer class="sl-footer"><span>${escapeHtml(deckTitle)}</span><span>${index + 1} / ${total}</span></footer>`;

  let inner = "";
  switch (slide.layout) {
    case "cover": {
      inner = `<div class="sl-cover-grid">
        <div class="sl-cover-copy">
          ${eyebrowHtml || `<div class="sl-eyebrow">EXECUTIVE BRIEFING</div>`}
          <h1 class="sl-cover-title">${escapeHtml(slide.title)}</h1>
          ${subtitleHtml}
          <div class="sl-cover-meta">${total} slides · Native Presentation</div>
        </div>
        ${img ? `<div class="sl-cover-art">${renderSlideVisualFigure(img, slide.visual?.caption, undefined, "sl-visual-cover")}</div>` : ""}
      </div>`;
      break;
    }

    case "section_divider": {
      inner = `<div class="sl-divider-wrap">
        <div class="sl-divider-num">${escapeHtml(slide.sectionNumber || String(index + 1).padStart(2, "0"))}</div>
        ${eyebrowHtml}
        <h2 class="sl-divider-title">${escapeHtml(slide.title)}</h2>
        ${subtitleHtml}
      </div>`;
      break;
    }

    case "executive_summary": {
      const metricsHtml = (slide.metrics || []).slice(0, 4).length > 0
        ? `<div class="sl-kpi-row">${(slide.metrics || [])
            .slice(0, 4)
            .map(
              m => `<div class="sl-kpi-card">
                <div class="sl-kpi-val">${escapeHtml(m.value)}</div>
                <div class="sl-kpi-label">${escapeHtml(m.label)}</div>
                ${m.note ? `<div class="sl-kpi-note">${escapeHtml(m.note)}</div>` : ""}
              </div>`,
            )
            .join("")}</div>`
        : "";
      inner = `<div class="sl-header">${eyebrowHtml}${titleHtml}${subtitleHtml}</div>
        <div class="sl-body sl-exec-body">
          ${metricsHtml}
          <div class="sl-exec-lower">
            <div class="sl-exec-points">${calloutHtml}${renderBulletsHtml(slide.bullets, 4)}</div>
            ${img ? `<div class="sl-exec-art">${renderSlideVisualFigure(img, slide.visual?.caption, slide.visual?.sourceNote)}</div>` : ""}
          </div>
        </div>`;
      break;
    }

    case "split_visual_right":
    case "split_visual_left": {
      const visualCol = `<div class="sl-split-visual">${renderSlideVisualFigure(img, slide.visual?.caption, slide.visual?.sourceNote)}</div>`;
      const textCol = `<div class="sl-split-copy">${calloutHtml}${renderBulletsHtml(slide.bullets, 5)}${
        (slide.metrics || []).length > 0
          ? `<div class="sl-mini-kpis">${(slide.metrics || [])
              .slice(0, 2)
              .map(m => `<div class="sl-mini-kpi"><strong>${escapeHtml(m.value)}</strong><span>${escapeHtml(m.label)}</span></div>`)
              .join("")}</div>`
          : ""
      }</div>`;
      inner = `<div class="sl-header">${eyebrowHtml}${titleHtml}${subtitleHtml}</div>
        <div class="sl-body sl-split-grid">${slide.layout === "split_visual_left" ? visualCol + textCol : textCol + visualCol}</div>`;
      break;
    }

    case "full_visual_showcase": {
      inner = `<div class="sl-header">${eyebrowHtml}${titleHtml}</div>
        <div class="sl-body sl-showcase-body">
          ${renderSlideVisualFigure(img, slide.visual?.caption || slide.subtitle, slide.visual?.sourceNote, "sl-visual-full")}
          ${calloutHtml}
        </div>`;
      break;
    }

    case "three_pillars": {
      const pillars = (slide.pillars || []).slice(0, 4);
      const cardsHtml = pillars.length > 0
        ? `<div class="sl-pillars-grid" style="grid-template-columns:repeat(${Math.max(1, pillars.length)},minmax(0,1fr))">${pillars
            .map(
              (p, i) => `<div class="sl-pillar-card">
                <div class="sl-pillar-top">
                  <span class="sl-pillar-num">${escapeHtml(p.number || `0${i + 1}`)}</span>
                  ${p.tag ? `<span class="sl-tag">${escapeHtml(p.tag)}</span>` : ""}
                </div>
                <h3>${escapeHtml(p.title)}</h3>
                <p>${escapeHtml(p.body)}</p>
              </div>`,
            )
            .join("")}</div>`
        : renderBulletsHtml(slide.bullets, 5);
      inner = `<div class="sl-header">${eyebrowHtml}${titleHtml}${subtitleHtml}</div>
        <div class="sl-body">${cardsHtml}${calloutHtml}</div>`;
      break;
    }

    case "comparison_table": {
      const tbl = slide.table;
      const hi = typeof tbl?.highlightColumn === "number" ? tbl.highlightColumn : -1;
      const tableHtml = tbl && tbl.headers.length > 0
        ? `<div class="sl-table-wrap"><table class="sl-table">
            <thead><tr>${tbl.headers
              .map((h, ci) => `<th class="${ci === hi ? "sl-col-hi" : ""}">${escapeHtml(h)}</th>`)
              .join("")}</tr></thead>
            <tbody>${tbl.rows
              .slice(0, 7)
              .map(
                row =>
                  `<tr>${row
                    .map((cell, ci) => `<td class="${ci === hi ? "sl-col-hi" : ""}">${escapeHtml(cell)}</td>`)
                    .join("")}</tr>`,
              )
              .join("")}</tbody>
          </table></div>`
        : renderBulletsHtml(slide.bullets, 5);
      inner = `<div class="sl-header">${eyebrowHtml}${titleHtml}${subtitleHtml}</div>
        <div class="sl-body">${tableHtml}${calloutHtml}</div>`;
      break;
    }

    case "recommendations_roadmap": {
      const steps = (slide.roadmap || []).slice(0, 4);
      const roadmapHtml = steps.length > 0
        ? `<div class="sl-roadmap-grid" style="grid-template-columns:repeat(${Math.max(1, steps.length)},minmax(0,1fr))">${steps
            .map(
              st => `<div class="sl-roadmap-card">
                <div class="sl-roadmap-head">
                  <span class="sl-roadmap-phase">${escapeHtml(st.phase)}</span>
                  <span class="sl-roadmap-horizon">${escapeHtml(st.horizon)}</span>
                </div>
                <h3>${escapeHtml(st.title)}</h3>
                <ul>${(st.actions || []).slice(0, 4).map(a => `<li>${escapeHtml(a)}</li>`).join("")}</ul>
                ${st.impact ? `<div class="sl-roadmap-impact">${escapeHtml(st.impact)}</div>` : ""}
              </div>`,
            )
            .join("")}</div>`
        : renderBulletsHtml(slide.bullets, 5);
      inner = `<div class="sl-header">${eyebrowHtml}${titleHtml}${subtitleHtml}</div>
        <div class="sl-body">${roadmapHtml}</div>`;
      break;
    }

    case "big_stat_spotlight": {
      const primary = slide.metrics?.[0];
      const secondary = (slide.metrics || []).slice(1, 4);
      inner = `<div class="sl-header">${eyebrowHtml}${titleHtml}</div>
        <div class="sl-body sl-stat-grid">
          <div class="sl-stat-hero">
            <div class="sl-stat-giant">${escapeHtml(primary?.value || "100%")}</div>
            <div class="sl-stat-label">${escapeHtml(primary?.label || slide.subtitle || "")}</div>
            ${primary?.note ? `<div class="sl-stat-note">${escapeHtml(primary.note)}</div>` : ""}
          </div>
          <div class="sl-stat-context">
            ${calloutHtml}
            ${renderBulletsHtml(slide.bullets, 4)}
            ${secondary.length > 0 ? `<div class="sl-mini-kpis">${secondary.map(m => `<div class="sl-mini-kpi"><strong>${escapeHtml(m.value)}</strong><span>${escapeHtml(m.label)}</span></div>`).join("")}</div>` : ""}
          </div>
        </div>`;
      break;
    }

    case "two_column_contrast": {
      const c = slide.contrast;
      const colsHtml = c
        ? `<div class="sl-contrast-grid">
            <div class="sl-contrast-card">
              <div class="sl-contrast-head"><h3>${escapeHtml(c.leftTitle)}</h3>${c.leftTag ? `<span class="sl-tag">${escapeHtml(c.leftTag)}</span>` : ""}</div>
              ${renderBulletsHtml(c.leftPoints, 5)}
            </div>
            <div class="sl-contrast-card sl-contrast-right">
              <div class="sl-contrast-head"><h3>${escapeHtml(c.rightTitle)}</h3>${c.rightTag ? `<span class="sl-tag sl-tag-accent">${escapeHtml(c.rightTag)}</span>` : ""}</div>
              ${renderBulletsHtml(c.rightPoints, 5)}
            </div>
          </div>`
        : renderBulletsHtml(slide.bullets, 5);
      inner = `<div class="sl-header">${eyebrowHtml}${titleHtml}${subtitleHtml}</div>
        <div class="sl-body">${colsHtml}${calloutHtml}</div>`;
      break;
    }

    case "quote_insight": {
      const q = slide.quote;
      const quoteText = q?.quote || slide.callout || slide.subtitle || slide.title;
      const openQ = q?.isVerbatimQuote ? "“" : "";
      const closeQ = q?.isVerbatimQuote ? "”" : "";
      inner = `<div class="sl-quote-wrap">
        ${eyebrowHtml || `<div class="sl-eyebrow">${q?.isVerbatimQuote ? "KEY QUOTE" : "CORE INSIGHT"}</div>`}
        <blockquote class="sl-quote-text">${openQ}${escapeHtml(quoteText)}${closeQ}</blockquote>
        ${q?.attribution ? `<div class="sl-quote-attr">— ${escapeHtml(q.attribution)}${q.role ? `, ${escapeHtml(q.role)}` : ""}</div>` : ""}
        ${q?.context ? `<div class="sl-quote-ctx">${escapeHtml(q.context)}</div>` : ""}
      </div>`;
      break;
    }

    case "two_by_two_matrix": {
      const mx = slide.matrix;
      const hi = typeof mx?.highlightIndex === "number" ? mx.highlightIndex : 1;
      const matrixHtml = mx && mx.quadrants.length >= 4
        ? `<div class="sl-matrix-outer">
            <div class="sl-matrix-y"><span>${escapeHtml(mx.yHighLabel)}</span><strong>${escapeHtml(mx.yAxisLabel)}</strong><span>${escapeHtml(mx.yLowLabel)}</span></div>
            <div class="sl-matrix-main">
              <div class="sl-matrix-grid">${mx.quadrants
                .slice(0, 4)
                .map(
                  (q, qi) => `<div class="sl-matrix-cell ${qi === hi ? "sl-matrix-hi" : ""}">
                    <div class="sl-matrix-cell-head"><h4>${escapeHtml(q.title)}</h4>${q.tag ? `<span class="sl-tag">${escapeHtml(q.tag)}</span>` : ""}</div>
                    <p>${escapeHtml(q.body)}</p>
                  </div>`,
                )
                .join("")}</div>
              <div class="sl-matrix-x"><span>${escapeHtml(mx.xLowLabel)}</span><strong>${escapeHtml(mx.xAxisLabel)}</strong><span>${escapeHtml(mx.xHighLabel)}</span></div>
            </div>
          </div>`
        : renderBulletsHtml(slide.bullets, 5);
      inner = `<div class="sl-header">${eyebrowHtml}${titleHtml}</div><div class="sl-body">${matrixHtml}</div>`;
      break;
    }

    case "process_chevron_flow": {
      const steps = (slide.processSteps || []).slice(0, 5);
      const flowHtml = steps.length > 0
        ? `<div class="sl-process-row" style="grid-template-columns:repeat(${Math.max(1, steps.length)},minmax(0,1fr))">${steps
            .map(
              (st, si) => `<div class="sl-process-step">
                <div class="sl-process-badge">${escapeHtml(st.step || `Step ${si + 1}`)}</div>
                <h3>${escapeHtml(st.title)}</h3>
                <p>${escapeHtml(st.body)}</p>
                ${st.metric ? `<div class="sl-process-metric">${escapeHtml(st.metric)}</div>` : ""}
              </div>`,
            )
            .join("")}</div>`
        : renderBulletsHtml(slide.bullets, 5);
      inner = `<div class="sl-header">${eyebrowHtml}${titleHtml}${subtitleHtml}</div>
        <div class="sl-body">${flowHtml}${calloutHtml}</div>`;
      break;
    }

    case "closing_takeaways":
    default: {
      const pillars = (slide.pillars || []).slice(0, 3);
      inner = `<div class="sl-header">${eyebrowHtml}${titleHtml}${subtitleHtml}</div>
        <div class="sl-body sl-closing-body">
          ${calloutHtml}
          ${pillars.length > 0
            ? `<div class="sl-pillars-grid" style="grid-template-columns:repeat(${pillars.length},minmax(0,1fr))">${pillars
                .map(
                  (p, i) => `<div class="sl-pillar-card"><span class="sl-pillar-num">${escapeHtml(p.number || `0${i + 1}`)}</span><h3>${escapeHtml(p.title)}</h3><p>${escapeHtml(p.body)}</p></div>`,
                )
                .join("")}</div>`
            : renderBulletsHtml(slide.bullets, 5)}
        </div>`;
      break;
    }
  }

  return `<section class="sl-slide ${isDarkSlide ? "sl-dark" : "sl-light"}" data-index="${index}" data-layout="${escapeHtml(slide.layout)}" aria-label="Slide ${index + 1}: ${escapeHtml(slide.title)}">
    <div class="sl-canvas">${inner}${footerHtml}</div>
  </section>`;
}

function buildSharedSlideCss(theme: SlideTheme): string {
  const bg = theme.canvasBgHex || rgbToHexStr(theme.canvasBg);
  const darkBg = theme.darkBgHex || rgbToHexStr(theme.darkBg);
  const darkSurf = rgbToHexStr(theme.darkSurface);
  const cardBg = rgbToHexStr(theme.cardBg);
  const cardBorder = rgbToHexStr(theme.cardBorder);
  const accent = theme.accentHex || rgbToHexStr(theme.accent);
  const accent2 = rgbToHexStr(theme.accentSecondary);
  const accentOnDark = rgbToHexStr(theme.accentOnDark);
  const accentSoft = rgbToHexStr(theme.accentSoft);
  const ink = rgbToHexStr(theme.ink);
  const inkMuted = rgbToHexStr(theme.inkMuted);
  const inkOnDark = rgbToHexStr(theme.inkOnDark);
  const inkMutedOnDark = rgbToHexStr(theme.inkMutedOnDark);
  const tableHdrBg = rgbToHexStr(theme.tableHeaderBg);
  const tableHdrInk = rgbToHexStr(theme.tableHeaderInk);
  const tableStripe = rgbToHexStr(theme.tableStripeBg);

  return `
:root {
  --sl-bg: ${bg};
  --sl-dark-bg: ${darkBg};
  --sl-dark-surf: ${darkSurf};
  --sl-card: ${cardBg};
  --sl-border: ${cardBorder};
  --sl-accent: ${accent};
  --sl-accent-2: ${accent2};
  --sl-accent-dark: ${accentOnDark};
  --sl-accent-soft: ${accentSoft};
  --sl-ink: ${ink};
  --sl-ink-muted: ${inkMuted};
  --sl-ink-dark: ${inkOnDark};
  --sl-ink-dark-muted: ${inkMutedOnDark};
  --sl-tbl-hdr: ${tableHdrBg};
  --sl-tbl-hdr-ink: ${tableHdrInk};
  --sl-tbl-stripe: ${tableStripe};
  --sl-font-display: -apple-system, BlinkMacSystemFont, "${theme.displayFont}", Georgia, serif;
  --sl-font-body: -apple-system, BlinkMacSystemFont, "${theme.bodyFont}", "Helvetica Neue", sans-serif;
  --sl-font-mono: ui-monospace, SFMono-Regular, Menlo, monospace;
}
* { box-sizing: border-box; }
.sl-canvas {
  width: 100%;
  aspect-ratio: 16 / 9;
  position: relative;
  display: flex;
  flex-direction: column;
  padding: 4.5% 5%;
  overflow: hidden;
  font-family: var(--sl-font-body);
  border-radius: 12px;
  box-shadow: 0 18px 48px rgba(0,0,0,0.28);
}
.sl-light .sl-canvas { background: var(--sl-bg); color: var(--sl-ink); }
.sl-dark .sl-canvas { background: linear-gradient(135deg, var(--sl-dark-bg) 0%, var(--sl-dark-surf) 100%); color: var(--sl-ink-dark); }
.sl-eyebrow {
  font-size: clamp(9px, 1.05vw, 13px);
  font-weight: 800;
  letter-spacing: 0.14em;
  text-transform: uppercase;
  color: var(--sl-accent);
  margin-bottom: 6px;
}
.sl-dark .sl-eyebrow { color: var(--sl-accent-dark); }
.sl-title {
  margin: 0;
  font-family: var(--sl-font-display);
  font-size: clamp(16px, 2.35vw, 31px);
  line-height: 1.15;
  font-weight: 700;
}
.sl-subtitle {
  margin: 6px 0 0 0;
  font-size: clamp(11px, 1.25vw, 16px);
  color: var(--sl-ink-muted);
  line-height: 1.38;
}
.sl-dark .sl-subtitle { color: var(--sl-ink-dark-muted); }
.sl-header { margin-bottom: 14px; flex: 0 0 auto; }
.sl-body { flex: 1 1 auto; display: flex; flex-direction: column; justify-content: center; gap: 12px; min-height: 0; }
.sl-footer {
  margin-top: auto;
  padding-top: 8px;
  display: flex;
  justify-content: space-between;
  font-size: clamp(9px, 0.9vw, 11px);
  color: var(--sl-ink-muted);
  border-top: 1px solid var(--sl-border);
  opacity: 0.85;
}
.sl-dark .sl-footer { color: var(--sl-ink-dark-muted); border-top-color: rgba(255,255,255,0.14); }
.sl-callout {
  background: var(--sl-accent-soft);
  border-left: 3.5px solid var(--sl-accent);
  padding: 9px 13px;
  border-radius: 0 8px 8px 0;
  font-size: clamp(11px, 1.2vw, 15px);
  font-weight: 600;
  line-height: 1.36;
}
.sl-bullets { list-style: none; margin: 0; padding: 0; display: grid; gap: 9px; }
.sl-bullets li { display: flex; gap: 9px; align-items: flex-start; font-size: clamp(11px, 1.2vw, 15.5px); line-height: 1.38; }
.sl-bullet-dot {
  width: 7px; height: 7px; border-radius: 50%; background: var(--sl-accent);
  margin-top: 0.45em; flex: 0 0 auto;
}
.sl-cover-grid { height: 100%; display: grid; grid-template-columns: 1.15fr 0.85fr; gap: 24px; align-items: center; }
.sl-cover-grid:not(:has(.sl-cover-art)) { grid-template-columns: 1fr; }
.sl-cover-title { margin: 0; font-family: var(--sl-font-display); font-size: clamp(22px, 3.6vw, 46px); line-height: 1.08; }
.sl-cover-meta { margin-top: 20px; font-size: clamp(10px, 1.05vw, 13px); opacity: 0.72; letter-spacing: 0.06em; text-transform: uppercase; }
.sl-divider-wrap { margin: auto 0; max-width: 82%; }
.sl-divider-num { font-family: var(--sl-font-mono); font-size: clamp(26px, 4.4vw, 56px); font-weight: 800; color: var(--sl-accent-dark); line-height: 1; margin-bottom: 10px; }
.sl-divider-title { margin: 0; font-family: var(--sl-font-display); font-size: clamp(22px, 3.4vw, 44px); line-height: 1.12; }
.sl-kpi-row { display: grid; grid-template-columns: repeat(auto-fit, minmax(120px, 1fr)); gap: 10px; }
.sl-kpi-card { background: var(--sl-card); border: 1px solid var(--sl-border); border-radius: 10px; padding: 11px 13px; }
.sl-kpi-val { font-family: var(--sl-font-display); font-size: clamp(18px, 2.5vw, 32px); font-weight: 800; color: var(--sl-accent); line-height: 1.08; }
.sl-kpi-label { font-size: clamp(10px, 1.05vw, 13px); font-weight: 700; margin-top: 3px; }
.sl-kpi-note { font-size: clamp(9px, 0.92vw, 11.5px); color: var(--sl-ink-muted); margin-top: 2px; }
.sl-exec-lower { display: grid; grid-template-columns: 1fr; gap: 12px; align-items: center; min-height: 0; }
.sl-exec-lower:has(.sl-exec-art) { grid-template-columns: 1.15fr 0.85fr; }
.sl-split-grid { display: grid; grid-template-columns: 1fr 1fr; gap: 20px; align-items: center; min-height: 0; }
.sl-visual { margin: 0; display: flex; flex-direction: column; align-items: center; justify-content: center; height: 100%; min-height: 0; }
.sl-visual img { max-width: 100%; max-height: 100%; width: auto; height: auto; object-fit: contain; border-radius: 8px; }
.sl-visual figcaption { font-size: clamp(9px, 0.9vw, 11px); color: var(--sl-ink-muted); margin-top: 6px; text-align: center; }
.sl-visual-placeholder { width: 100%; min-height: 140px; border: 1.5px dashed var(--sl-border); border-radius: 10px; display: flex; align-items: center; justify-content: center; color: var(--sl-ink-muted); font-size: 12px; padding: 12px; text-align: center; }
.sl-mini-kpis { display: flex; gap: 10px; margin-top: 10px; flex-wrap: wrap; }
.sl-mini-kpi { background: var(--sl-card); border: 1px solid var(--sl-border); border-radius: 8px; padding: 7px 11px; display: flex; flex-direction: column; }
.sl-mini-kpi strong { font-size: clamp(14px, 1.8vw, 22px); color: var(--sl-accent); }
.sl-mini-kpi span { font-size: clamp(9px, 0.95vw, 11.5px); color: var(--sl-ink-muted); }
.sl-pillars-grid, .sl-roadmap-grid, .sl-process-row { display: grid; gap: 12px; align-items: stretch; }
.sl-pillar-card, .sl-roadmap-card, .sl-process-step, .sl-contrast-card {
  background: var(--sl-card); border: 1px solid var(--sl-border); border-radius: 10px; padding: 12px 14px; display: flex; flex-direction: column; gap: 6px;
}
.sl-pillar-top, .sl-roadmap-head, .sl-contrast-head, .sl-matrix-cell-head { display: flex; justify-content: space-between; align-items: center; gap: 6px; }
.sl-pillar-num, .sl-process-badge, .sl-roadmap-phase { font-family: var(--sl-font-mono); font-size: clamp(10px, 1vw, 12px); font-weight: 800; color: var(--sl-accent); }
.sl-roadmap-horizon { font-size: clamp(9px, 0.92vw, 11px); color: var(--sl-ink-muted); font-weight: 600; }
.sl-pillar-card h3, .sl-roadmap-card h3, .sl-process-step h3, .sl-contrast-head h3 { margin: 0; font-size: clamp(12px, 1.35vw, 17px); line-height: 1.2; }
.sl-pillar-card p, .sl-process-step p { margin: 0; font-size: clamp(10.5px, 1.1vw, 14px); color: var(--sl-ink-muted); line-height: 1.36; }
.sl-roadmap-card ul { margin: 2px 0 0 16px; padding: 0; font-size: clamp(10px, 1.05vw, 13px); line-height: 1.35; display: grid; gap: 4px; }
.sl-roadmap-impact, .sl-process-metric { margin-top: auto; padding-top: 6px; border-top: 1px solid var(--sl-border); font-size: clamp(10px, 1vw, 12.5px); font-weight: 700; color: var(--sl-accent); }
.sl-tag { font-size: clamp(8.5px, 0.85vw, 10.5px); font-weight: 700; padding: 2px 7px; border-radius: 999px; background: var(--sl-accent-soft); color: var(--sl-accent); }
.sl-tag-accent { background: var(--sl-accent); color: #fff; }
.sl-table-wrap { overflow: hidden; border-radius: 10px; border: 1px solid var(--sl-border); }
.sl-table { width: 100%; border-collapse: collapse; font-size: clamp(10px, 1.08vw, 13.5px); }
.sl-table th { background: var(--sl-tbl-hdr); color: var(--sl-tbl-hdr-ink); text-align: left; padding: 8px 10px; font-weight: 700; }
.sl-table td { padding: 7px 10px; border-top: 1px solid var(--sl-border); }
.sl-table tbody tr:nth-child(even) { background: var(--sl-tbl-stripe); }
.sl-col-hi { background: var(--sl-accent-soft) !important; color: var(--sl-ink) !important; font-weight: 700; }
.sl-stat-grid { display: grid; grid-template-columns: 0.9fr 1.1fr; gap: 22px; align-items: center; }
.sl-stat-hero { background: var(--sl-accent-soft); border: 1px solid var(--sl-border); border-radius: 12px; padding: 18px; text-align: center; }
.sl-stat-giant { font-family: var(--sl-font-display); font-size: clamp(28px, 5vw, 64px); font-weight: 800; color: var(--sl-accent); line-height: 1.05; }
.sl-stat-label { font-size: clamp(12px, 1.35vw, 17px); font-weight: 700; margin-top: 6px; }
.sl-stat-note { font-size: clamp(10px, 1vw, 12.5px); color: var(--sl-ink-muted); margin-top: 4px; }
.sl-contrast-grid { display: grid; grid-template-columns: 1fr 1fr; gap: 14px; }
.sl-contrast-right { border-color: var(--sl-accent); }
.sl-quote-wrap { margin: auto; max-width: 84%; text-align: center; }
.sl-quote-text { margin: 10px 0 14px 0; font-family: var(--sl-font-display); font-size: clamp(17px, 2.5vw, 32px); line-height: 1.28; font-weight: 600; }
.sl-quote-attr { font-size: clamp(11px, 1.2vw, 15px); font-weight: 700; color: var(--sl-accent-dark); }
.sl-quote-ctx { font-size: clamp(10px, 1vw, 13px); color: var(--sl-ink-dark-muted); margin-top: 4px; }
.sl-matrix-outer { display: grid; grid-template-columns: auto 1fr; gap: 10px; align-items: stretch; }
.sl-matrix-y { writing-mode: vertical-rl; transform: rotate(180deg); display: flex; justify-content: space-between; font-size: clamp(9px, 0.92vw, 11px); color: var(--sl-ink-muted); }
.sl-matrix-grid { display: grid; grid-template-columns: 1fr 1fr; gap: 10px; }
.sl-matrix-cell { background: var(--sl-card); border: 1px solid var(--sl-border); border-radius: 9px; padding: 10px 12px; }
.sl-matrix-hi { border: 2px solid var(--sl-accent); background: var(--sl-accent-soft); }
.sl-matrix-cell h4 { margin: 0 0 4px 0; font-size: clamp(11px, 1.2vw, 15px); }
.sl-matrix-cell p { margin: 0; font-size: clamp(10px, 1vw, 12.5px); color: var(--sl-ink-muted); line-height: 1.32; }
.sl-matrix-x { display: flex; justify-content: space-between; font-size: clamp(9px, 0.92vw, 11px); color: var(--sl-ink-muted); margin-top: 6px; }
`;
}

export function renderNativeSlideDeckHtml(opts: {
  storyboard: DeckStoryboard;
  theme: SlideTheme;
  imagesBySlideId: Map<string, EmbeddedSlideImage>;
  googleSlidesUrl?: string;
}): string {
  const { storyboard, theme, imagesBySlideId, googleSlidesUrl } = opts;
  const total = storyboard.slides.length;
  const slidesHtml = storyboard.slides
    .map((s, idx) => renderSlideBodyHtml(s, idx, total, storyboard.deckTitle, imagesBySlideId.get(s.id)))
    .join("\n");

  const metaJson = JSON.stringify(
    storyboard.slides.map((s, idx) => ({
      index: idx,
      id: s.id,
      title: s.title,
      layout: s.layout,
      speakerNotes: s.speakerNotes || "",
      bullets: (s.bullets || []).map(b => `${b.lead ? b.lead + ": " : ""}${b.body}`),
    })),
  ).replace(/</g, "\\u003c");

  const safeGoogleUrl = googleSlidesUrl && /^https:\/\//i.test(googleSlidesUrl) ? googleSlidesUrl : "";

  return `<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8" />
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover" />
<title>${escapeHtml(storyboard.deckTitle)} — Meeker Native Slides</title>
<style>
${buildSharedSlideCss(theme)}
html, body {
  margin: 0;
  padding: 0;
  background: #0B0D12;
  color: #F8FAFC;
  height: 100%;
  font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "Inter", sans-serif;
  overflow: hidden;
}
.deck-shell {
  display: flex;
  flex-direction: column;
  height: 100dvh;
  width: 100%;
}
.deck-topbar {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 10px;
  padding: 10px 14px;
  background: rgba(17, 20, 28, 0.92);
  border-bottom: 1px solid rgba(255,255,255,0.09);
  font-size: 13px;
}
.deck-brand { display: flex; align-items: center; gap: 8px; min-width: 0; }
.deck-pill {
  font-size: 10px; font-weight: 800; letter-spacing: 0.08em; text-transform: uppercase;
  padding: 3px 8px; border-radius: 999px; background: rgba(245, 158, 11, 0.18); color: #FBBF24;
  flex: 0 0 auto;
}
.deck-name { font-weight: 700; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
.deck-tools { display: flex; align-items: center; gap: 6px; flex: 0 0 auto; }
.deck-btn {
  appearance: none; border: 1px solid rgba(255,255,255,0.16); background: rgba(255,255,255,0.07);
  color: #F8FAFC; border-radius: 8px; padding: 6px 10px; font-size: 12px; font-weight: 600;
  cursor: pointer; text-decoration: none;
}
.deck-btn:hover { background: rgba(255,255,255,0.15); }
.deck-btn.active { background: #F59E0B; color: #111827; border-color: #F59E0B; }
.deck-stage-wrap {
  flex: 1 1 auto;
  display: flex;
  align-items: center;
  justify-content: center;
  padding: 16px;
  min-height: 0;
  position: relative;
}
.deck-stage {
  width: min(100%, calc((100dvh - 170px) * 16 / 9));
  max-width: 1120px;
}
.sl-slide { display: none; }
.sl-slide.active { display: block; animation: slFade 0.18s ease-out; }
@keyframes slFade { from { opacity: 0.4; transform: translateY(4px); } to { opacity: 1; transform: none; } }
.deck-notes {
  display: none;
  background: #141822;
  border-top: 1px solid rgba(255,255,255,0.1);
  padding: 12px 18px;
  max-height: 26dvh;
  overflow-y: auto;
}
.deck-notes.open { display: block; }
.deck-notes-head { font-size: 11px; font-weight: 800; letter-spacing: 0.08em; text-transform: uppercase; color: #FBBF24; margin-bottom: 5px; }
.deck-notes-text { margin: 0; font-size: 13.5px; line-height: 1.5; color: #E2E8F0; white-space: pre-wrap; }
.deck-bottombar {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 12px;
  padding: 10px 16px;
  background: rgba(17, 20, 28, 0.96);
  border-top: 1px solid rgba(255,255,255,0.09);
}
.deck-progress { flex: 1 1 auto; height: 5px; border-radius: 999px; background: rgba(255,255,255,0.12); overflow: hidden; }
.deck-progress-fill { height: 100%; background: #F59E0B; transition: width 0.2s ease; }
.deck-counter { font-variant-numeric: tabular-nums; font-size: 12px; font-weight: 700; color: #CBD5E1; min-width: 56px; text-align: center; }
.deck-grid-overlay {
  display: none;
  position: fixed;
  inset: 0;
  background: rgba(9, 11, 16, 0.96);
  z-index: 40;
  padding: 20px;
  overflow-y: auto;
}
.deck-grid-overlay.open { display: block; }
.deck-grid-head { display: flex; justify-content: space-between; align-items: center; margin-bottom: 14px; }
.deck-grid-items { display: grid; grid-template-columns: repeat(auto-fill, minmax(220px, 1fr)); gap: 12px; }
.deck-grid-card {
  background: #171B26; border: 1.5px solid rgba(255,255,255,0.1); border-radius: 10px;
  padding: 12px; text-align: left; color: #F8FAFC; cursor: pointer;
}
.deck-grid-card.active { border-color: #F59E0B; background: rgba(245, 158, 11, 0.12); }
.deck-grid-num { font-size: 11px; font-weight: 800; color: #FBBF24; margin-bottom: 4px; }
.deck-grid-title { font-size: 13px; font-weight: 700; line-height: 1.3; }
@media (max-width: 640px) {
  .deck-stage-wrap { padding: 8px; }
  .sl-split-grid, .sl-contrast-grid, .sl-stat-grid { grid-template-columns: 1fr; }
}
</style>
</head>
<body>
<div class="deck-shell">
  <header class="deck-topbar">
    <div class="deck-brand">
      <span class="deck-pill">${escapeHtml(storyboard.deckMode.toUpperCase())}</span>
      <span class="deck-name">${escapeHtml(storyboard.deckTitle)}</span>
    </div>
    <div class="deck-tools">
      <button type="button" class="deck-btn" id="btnNotes">Notes</button>
      <button type="button" class="deck-btn" id="btnGrid">Overview</button>
      ${safeGoogleUrl ? `<a class="deck-btn" href="${escapeHtml(safeGoogleUrl)}" target="_blank" rel="noopener noreferrer">Google Slides ↗</a>` : ""}
    </div>
  </header>
  <main class="deck-stage-wrap" id="stageWrap">
    <div class="deck-stage" id="deckStage">
      ${slidesHtml}
    </div>
  </main>
  <aside class="deck-notes" id="notesDrawer">
    <div class="deck-notes-head">Speaker Notes</div>
    <p class="deck-notes-text" id="notesText"></p>
  </aside>
  <footer class="deck-bottombar">
    <button type="button" class="deck-btn" id="btnPrev">← Prev</button>
    <div class="deck-progress"><div class="deck-progress-fill" id="progressFill"></div></div>
    <div class="deck-counter" id="slideCounter">1 / ${total}</div>
    <button type="button" class="deck-btn" id="btnNext">Next →</button>
  </footer>
</div>
<div class="deck-grid-overlay" id="gridOverlay">
  <div class="deck-grid-head">
    <strong>Slide Overview (${total} slides)</strong>
    <button type="button" class="deck-btn" id="btnCloseGrid">Close</button>
  </div>
  <div class="deck-grid-items" id="gridItems"></div>
</div>
<script nonce="${SLIDES_CSP_NONCE_TOKEN}">
(function () {
  var META = ${metaJson};
  var slides = Array.prototype.slice.call(document.querySelectorAll('.sl-slide'));
  var total = slides.length;
  var current = 0;
  var notesOpen = false;
  var notesDrawer = document.getElementById('notesDrawer');
  var notesText = document.getElementById('notesText');
  var counter = document.getElementById('slideCounter');
  var progressFill = document.getElementById('progressFill');
  var btnNotes = document.getElementById('btnNotes');
  var btnGrid = document.getElementById('btnGrid');
  var gridOverlay = document.getElementById('gridOverlay');
  var gridItems = document.getElementById('gridItems');

  function notifyHost() {
    var m = META[current] || {};
    window.meekerSlides = {
      activeIndex: current,
      total: total,
      slide: m,
      goTo: goTo
    };
    try {
      if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.meekerSlideChanged) {
        window.webkit.messageHandlers.meekerSlideChanged.postMessage({
          index: current,
          total: total,
          title: m.title || '',
          speakerNotes: m.speakerNotes || '',
          bullets: m.bullets || []
        });
      }
    } catch (e) {}
  }

  function renderGrid() {
    gridItems.textContent = '';
    for (var i = 0; i < META.length; i++) {
      (function (idx) {
        var card = document.createElement('button');
        card.type = 'button';
        card.className = 'deck-grid-card' + (idx === current ? ' active' : '');
        var num = document.createElement('div');
        num.className = 'deck-grid-num';
        num.textContent = 'SLIDE ' + (idx + 1);
        var ttl = document.createElement('div');
        ttl.className = 'deck-grid-title';
        ttl.textContent = META[idx].title || ('Slide ' + (idx + 1));
        card.appendChild(num);
        card.appendChild(ttl);
        card.addEventListener('click', function () {
          gridOverlay.classList.remove('open');
          goTo(idx);
        });
        gridItems.appendChild(card);
      })(i);
    }
  }

  function goTo(idx) {
    if (total === 0) return;
    current = Math.max(0, Math.min(total - 1, idx));
    for (var i = 0; i < total; i++) {
      if (i === current) slides[i].classList.add('active');
      else slides[i].classList.remove('active');
    }
    var m = META[current] || {};
    notesText.textContent = m.speakerNotes || 'No speaker notes for this slide.';
    counter.textContent = (current + 1) + ' / ' + total;
    progressFill.style.width = (((current + 1) / Math.max(1, total)) * 100) + '%';
    notifyHost();
  }

  document.getElementById('btnPrev').addEventListener('click', function () { goTo(current - 1); });
  document.getElementById('btnNext').addEventListener('click', function () { goTo(current + 1); });
  btnNotes.addEventListener('click', function () {
    notesOpen = !notesOpen;
    notesDrawer.classList.toggle('open', notesOpen);
    btnNotes.classList.toggle('active', notesOpen);
  });
  btnGrid.addEventListener('click', function () {
    renderGrid();
    gridOverlay.classList.add('open');
  });
  document.getElementById('btnCloseGrid').addEventListener('click', function () {
    gridOverlay.classList.remove('open');
  });

  document.addEventListener('keydown', function (e) {
    if (e.key === 'ArrowRight' || e.key === ' ' || e.key === 'PageDown') { e.preventDefault(); goTo(current + 1); }
    else if (e.key === 'ArrowLeft' || e.key === 'PageUp') { e.preventDefault(); goTo(current - 1); }
    else if (e.key === 'Home') { e.preventDefault(); goTo(0); }
    else if (e.key === 'End') { e.preventDefault(); goTo(total - 1); }
    else if (e.key === 'n' || e.key === 'N') { btnNotes.click(); }
    else if (e.key === 'g' || e.key === 'G') {
      if (gridOverlay.classList.contains('open')) gridOverlay.classList.remove('open');
      else btnGrid.click();
    }
  });

  var touchStartX = null;
  var stageWrap = document.getElementById('stageWrap');
  stageWrap.addEventListener('touchstart', function (e) {
    if (e.touches && e.touches.length === 1) touchStartX = e.touches[0].clientX;
  }, { passive: true });
  stageWrap.addEventListener('touchend', function (e) {
    if (touchStartX === null || !e.changedTouches || !e.changedTouches.length) return;
    var dx = e.changedTouches[0].clientX - touchStartX;
    touchStartX = null;
    if (dx < -45) goTo(current + 1);
    else if (dx > 45) goTo(current - 1);
  }, { passive: true });

  goTo(0);
})();
</script>
</body>
</html>`;
}

/**
 * Renders a crisp printable 2-up Slide + Speaker Notes Handout HTML document (zero JS).
 */
export function renderSlidesHandoutHtml(opts: {
  storyboard: DeckStoryboard;
  theme: SlideTheme;
  imagesBySlideId: Map<string, EmbeddedSlideImage>;
}): string {
  const { storyboard, theme, imagesBySlideId } = opts;
  const total = storyboard.slides.length;
  const pagesHtml: string[] = [];
  for (let i = 0; i < total; i += 2) {
    const pair = storyboard.slides.slice(i, i + 2);
    const rows = pair
      .map((slide, offset) => {
        const idx = i + offset;
        const slideHtml = renderSlideBodyHtml(slide, idx, total, storyboard.deckTitle, imagesBySlideId.get(slide.id));
        const notes = slide.speakerNotes?.trim() || "No speaker notes.";
        return `<div class="handout-row">
          <div class="handout-slide">${slideHtml}</div>
          <div class="handout-notes">
            <div class="handout-notes-label">Slide ${idx + 1} · Speaker Notes</div>
            <p>${escapeHtml(notes)}</p>
          </div>
        </div>`;
      })
      .join("\n");
    pagesHtml.push(`<div class="handout-page">${rows}</div>`);
  }

  return `<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8" />
<title>${escapeHtml(storyboard.deckTitle)} — Speaker Notes Handout</title>
<style>
${buildSharedSlideCss(theme)}
@page { size: letter portrait; margin: 0.45in; }
body { margin: 0; padding: 20px; background: #F1F5F9; color: #0F172A; font-family: -apple-system, BlinkMacSystemFont, "Inter", sans-serif; }
.handout-banner { max-width: 820px; margin: 0 auto 18px auto; display: flex; justify-content: space-between; align-items: baseline; border-bottom: 2px solid #CBD5E1; padding-bottom: 8px; }
.handout-banner h1 { margin: 0; font-size: 18px; }
.handout-banner span { font-size: 12px; color: #475569; }
.handout-page { max-width: 820px; margin: 0 auto 22px auto; display: grid; gap: 18px; page-break-after: always; }
.handout-row { background: #FFFFFF; border: 1px solid #CBD5E1; border-radius: 12px; padding: 14px; display: grid; grid-template-columns: 1.35fr 0.65fr; gap: 14px; align-items: start; }
.handout-slide .sl-canvas { box-shadow: none; border: 1px solid rgba(15,23,42,0.12); border-radius: 8px; }
.handout-notes-label { font-size: 10px; font-weight: 800; letter-spacing: 0.08em; text-transform: uppercase; color: #B45309; margin-bottom: 6px; }
.handout-notes p { margin: 0; font-size: 11px; line-height: 1.48; color: #334155; white-space: pre-wrap; }
@media print {
  body { background: #FFFFFF; padding: 0; }
  .handout-page { margin: 0; }
  .handout-row { break-inside: avoid; }
}
</style>
</head>
<body>
  <div class="handout-banner">
    <h1>${escapeHtml(storyboard.deckTitle)}</h1>
    <span>2-Up Speaker Notes Handout · ${total} slides</span>
  </div>
  ${pagesHtml.join("\n")}
</body>
</html>`;
}

/**
 * Deterministic 16:9 SVG thumbnail card (640x360) for Artifact Gallery cards.
 */
export function renderSlideDeckCoverSvg(storyboard: DeckStoryboard, theme: SlideTheme): string {
  const darkBg = theme.darkBgHex || rgbToHexStr(theme.darkBg);
  const darkSurf = rgbToHexStr(theme.darkSurface);
  const accent = rgbToHexStr(theme.accentOnDark);
  const ink = rgbToHexStr(theme.inkOnDark);
  const muted = rgbToHexStr(theme.inkMutedOnDark);
  const title = (storyboard.deckTitle || "Presentation Deck").trim();
  const words = title.split(/\s+/);
  const lines: string[] = [];
  let cur = "";
  for (const w of words) {
    if ((cur + " " + w).trim().length > 28 && lines.length < 2) {
      if (cur) lines.push(cur);
      cur = w;
    } else {
      cur = (cur + " " + w).trim();
    }
  }
  if (cur && lines.length < 3) lines.push(cur.slice(0, 32));
  const subtitle = (storyboard.deckSubtitle || `${storyboard.slides.length} slides`).slice(0, 68);
  const count = storyboard.slides.length;

  return `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 640 360" width="640" height="360">
  <defs>
    <linearGradient id="gBg" x1="0" y1="0" x2="1" y2="1">
      <stop offset="0%" stop-color="${darkBg}" />
      <stop offset="100%" stop-color="${darkSurf}" />
    </linearGradient>
  </defs>
  <rect width="640" height="360" fill="url(#gBg)" />
  <rect x="0" y="0" width="8" height="360" fill="${accent}" />
  <rect x="44" y="42" width="128" height="24" rx="12" fill="${accent}" fill-opacity="0.2" />
  <text x="58" y="58" fill="${accent}" font-family="-apple-system, Inter, sans-serif" font-size="11" font-weight="700" letter-spacing="1.4">${escapeXml(storyboard.deckMode.toUpperCase())} DECK</text>
  ${lines
    .map(
      (ln, idx) =>
        `<text x="44" y="${116 + idx * 42}" fill="${ink}" font-family="-apple-system, Georgia, serif" font-size="34" font-weight="700">${escapeXml(ln)}</text>`,
    )
    .join("\n  ")}
  <text x="44" y="250" fill="${muted}" font-family="-apple-system, Inter, sans-serif" font-size="15">${escapeXml(subtitle)}</text>
  <line x1="44" y1="298" x2="596" y2="298" stroke="${ink}" stroke-opacity="0.16" stroke-width="1" />
  <text x="44" y="328" fill="${muted}" font-family="-apple-system, Inter, sans-serif" font-size="13" font-weight="600">${count} Slides · Native + PPTX</text>
  <text x="596" y="328" text-anchor="end" fill="${accent}" font-family="ui-monospace, monospace" font-size="12" font-weight="700">${escapeXml(theme.name)}</text>
</svg>`;
}

// ---- Pure-Node Editable PresentationML (.pptx) OOXML Builder ---------------

const EMU_PER_INCH = 914400;
const PPTX_W = 10 * EMU_PER_INCH; // 9144000 (16:9 widescreen 10 x 5.625 in)
const PPTX_H = 5143500;           // 5.625 in

interface PptxBoxEmu {
  x: number;
  y: number;
  cx: number;
  cy: number;
}

interface RasterDimensions {
  width: number;
  height: number;
}

const PPTX_VISUAL_SLOT: PptxBoxEmu = {
  x: 5029200,
  y: 1371600,
  cx: 3657600,
  cy: 3017520,
};

function isValidPositiveDimension(value: unknown): value is number {
  return typeof value === "number" && Number.isFinite(value) && value > 0;
}

function parsePngDimensions(buf: Buffer): RasterDimensions | null {
  if (
    buf.length < 24
    || buf[0] !== 0x89
    || buf[1] !== 0x50
    || buf[2] !== 0x4e
    || buf[3] !== 0x47
    || buf[4] !== 0x0d
    || buf[5] !== 0x0a
    || buf[6] !== 0x1a
    || buf[7] !== 0x0a
    || buf.readUInt32BE(8) !== 13
    || buf[12] !== 0x49 // 'I'
    || buf[13] !== 0x48 // 'H'
    || buf[14] !== 0x44 // 'D'
    || buf[15] !== 0x52 // 'R'
  ) {
    return null;
  }
  const width = buf.readUInt32BE(16);
  const height = buf.readUInt32BE(20);
  if (width > 0 && height > 0 && width <= 0x7fffffff && height <= 0x7fffffff) {
    return { width, height };
  }
  return null;
}

function parseJpegDimensions(buf: Buffer): RasterDimensions | null {
  if (buf.length < 4 || buf[0] !== 0xff || buf[1] !== 0xd8) {
    return null;
  }
  let offset = 2;
  while (offset + 1 < buf.length) {
    if (buf[offset] !== 0xff) {
      break;
    }
    while (offset < buf.length && buf[offset] === 0xff) {
      offset++;
    }
    if (offset >= buf.length) break;
    const marker = buf[offset++];
    // Standalone markers without length payload (TEM, RST0..RST7, SOI)
    if (marker === 0x01 || (marker >= 0xd0 && marker <= 0xd8)) {
      continue;
    }
    // Stuffed zero, EOI, or SOS (SOF must precede entropy-coded scan data)
    if (marker === 0x00 || marker === 0xd9 || marker === 0xda) {
      break;
    }
    if (offset + 2 > buf.length) break;
    const segLen = buf.readUInt16BE(offset);
    if (segLen < 2) break;
    // Start of Frame markers (excludes 0xC4 DHT, 0xC8 JPG, 0xCC DAC)
    const isSof =
      (marker >= 0xc0 && marker <= 0xc3)
      || (marker >= 0xc5 && marker <= 0xc7)
      || (marker >= 0xc9 && marker <= 0xcb)
      || (marker >= 0xcd && marker <= 0xcf);
    if (isSof) {
      if (segLen >= 7 && offset + 7 <= buf.length) {
        const height = buf.readUInt16BE(offset + 3);
        const width = buf.readUInt16BE(offset + 5);
        if (width > 0 && height > 0) {
          return { width, height };
        }
      }
      break;
    }
    if (offset + segLen > buf.length) break;
    offset += segLen;
  }
  return null;
}

function resolveEmbeddedRasterDimensions(
  rawImg: EmbeddedSlideImage,
  imgBuf: Buffer,
): RasterDimensions | null {
  if (isValidPositiveDimension(rawImg.width) && isValidPositiveDimension(rawImg.height)) {
    return { width: rawImg.width, height: rawImg.height };
  }
  return parsePngDimensions(imgBuf) ?? parseJpegDimensions(imgBuf);
}

function fitPptxPictureBox(
  slot: PptxBoxEmu,
  dims: RasterDimensions | null,
): PptxBoxEmu {
  if (!dims || !isValidPositiveDimension(dims.width) || !isValidPositiveDimension(dims.height)) {
    return { ...slot };
  }
  const imgRatio = dims.width / dims.height;
  if (!Number.isFinite(imgRatio) || imgRatio <= 0) {
    return { ...slot };
  }
  const slotRatio = slot.cx / slot.cy;
  let cx: number;
  let cy: number;
  if (imgRatio > slotRatio) {
    cx = slot.cx;
    cy = Math.max(1, Math.min(slot.cy, Math.round(slot.cx / imgRatio)));
  } else {
    cy = slot.cy;
    cx = Math.max(1, Math.min(slot.cx, Math.round(slot.cy * imgRatio)));
  }
  const x = slot.x + Math.round((slot.cx - cx) / 2);
  const y = slot.y + Math.round((slot.cy - cy) / 2);
  if (
    !Number.isSafeInteger(x)
    || !Number.isSafeInteger(y)
    || !Number.isSafeInteger(cx)
    || !Number.isSafeInteger(cy)
    || cx < 1
    || cy < 1
    || x < slot.x
    || y < slot.y
    || x + cx > slot.x + slot.cx
    || y + cy > slot.y + slot.cy
  ) {
    return { ...slot };
  }
  return { x, y, cx, cy };
}

function slideBodyLinesForPptx(slide: SlideSpec): string[] {
  const out: string[] = [];
  if (slide.subtitle) out.push(slide.subtitle);
  if (slide.callout) out.push(`Key Takeaway: ${slide.callout}`);
  for (const m of (slide.metrics || []).slice(0, 4)) {
    out.push(`${m.value} — ${m.label}${m.note ? ` (${m.note})` : ""}`);
  }
  for (const b of (slide.bullets || []).slice(0, 6)) {
    out.push(b.lead ? `${b.lead}: ${b.body}` : b.body);
  }
  for (const p of (slide.pillars || []).slice(0, 4)) {
    out.push(`${p.number ? p.number + " " : ""}${p.title} — ${p.body}`);
  }
  if (slide.contrast) {
    out.push(`[${slide.contrast.leftTitle}]`);
    for (const pt of slide.contrast.leftPoints.slice(0, 3)) {
      out.push(`• ${pt.lead ? pt.lead + ": " : ""}${pt.body}`);
    }
    out.push(`[${slide.contrast.rightTitle}]`);
    for (const pt of slide.contrast.rightPoints.slice(0, 3)) {
      out.push(`• ${pt.lead ? pt.lead + ": " : ""}${pt.body}`);
    }
  }
  for (const st of (slide.roadmap || []).slice(0, 4)) {
    out.push(`${st.phase} (${st.horizon}): ${st.title} — ${(st.actions || []).slice(0, 2).join("; ")}`);
  }
  if (slide.quote?.quote) {
    out.push(`"${slide.quote.quote}" — ${slide.quote.attribution}`);
  }
  if (slide.matrix?.quadrants?.length) {
    for (const q of slide.matrix.quadrants.slice(0, 4)) {
      out.push(`${q.title}: ${q.body}`);
    }
  }
  for (const ps of (slide.processSteps || []).slice(0, 5)) {
    out.push(`${ps.step ? ps.step + " · " : ""}${ps.title}: ${ps.body}`);
  }
  if (slide.table?.headers?.length) {
    out.push(slide.table.headers.join(" | "));
    for (const row of (slide.table.rows || []).slice(0, 5)) {
      out.push(row.join(" | "));
    }
  }
  return out.filter(Boolean).slice(0, 12);
}

function makeTextBoxXml(opts: {
  id: number;
  name: string;
  x: number;
  y: number;
  cx: number;
  cy: number;
  paragraphs: Array<{ text: string; sizePt: number; bold?: boolean; colorHex: string; bullet?: boolean }>;
}): string {
  const paras = opts.paragraphs
    .map(p => {
      const sz = Math.round(p.sizePt * 100);
      const bu = p.bullet ? `<a:buChar char="•"/>` : `<a:buNone/>`;
      return `<a:p><a:pPr${p.bullet ? ' marL="228600" indent="-171450"' : ""}><a:spcAft><a:spcPts val="600"/></a:spcAft>${bu}</a:pPr><a:r><a:rPr lang="en-US" sz="${sz}"${p.bold ? ' b="1"' : ""} dirty="0"><a:solidFill><a:srgbClr val="${hexNoHash(p.colorHex)}"/></a:solidFill></a:rPr><a:t>${escapeXml(p.text)}</a:t></a:r></a:p>`;
    })
    .join("");
  return `<p:sp>
    <p:nvSpPr><p:cNvPr id="${opts.id}" name="${escapeXml(opts.name)}"/><p:cNvSpPr txBox="1"/><p:nvPr/></p:nvSpPr>
    <p:spPr>
      <a:xfrm><a:off x="${opts.x}" y="${opts.y}"/><a:ext cx="${opts.cx}" cy="${opts.cy}"/></a:xfrm>
      <a:prstGeom prst="rect"><a:avLst/></a:prstGeom>
      <a:noFill/>
    </p:spPr>
    <p:txBody><a:bodyPr wrap="square" rtlCol="0"/><a:lstStyle/>${paras}</p:txBody>
  </p:sp>`;
}

export function buildEditablePptxBuffer(opts: {
  storyboard: DeckStoryboard;
  theme: SlideTheme;
  imagesBySlideId?: Map<string, EmbeddedSlideImage>;
}): Buffer {
  const { storyboard, theme, imagesBySlideId } = opts;
  const slides = storyboard.slides;
  const entries: ZipEntryInput[] = [];

  const lightBgHex = hexNoHash(theme.canvasBgHex || rgbToHexStr(theme.canvasBg), "FFFFFF");
  const darkBgHex = hexNoHash(theme.darkBgHex || rgbToHexStr(theme.darkBg), "18181B");
  const accentHex = hexNoHash(theme.accentHex || rgbToHexStr(theme.accent), "B45309");
  const accentDarkHex = hexNoHash(rgbToHexStr(theme.accentOnDark), "F59E0B");
  const inkHex = hexNoHash(rgbToHexStr(theme.ink), "111827");
  const inkMutedHex = hexNoHash(rgbToHexStr(theme.inkMuted), "475569");
  const inkOnDarkHex = hexNoHash(rgbToHexStr(theme.inkOnDark), "F8FAFC");

  const slideContentTypes: string[] = [];
  const notesContentTypes: string[] = [];
  const mediaExtensions = new Set<string>();
  const presRelEntries: string[] = [
    `<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideMaster" Target="slideMasters/slideMaster1.xml"/>`,
    `<Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/notesMaster" Target="notesMasters/notesMaster1.xml"/>`,
  ];
  const sldIdLst: string[] = [];
  let mediaCounter = 0;

  slides.forEach((slide, idx) => {
    const slideNum = idx + 1;
    const relId = `rId${slideNum + 2}`;
    sldIdLst.push(`<p:sldId id="${256 + idx}" r:id="${relId}"/>`);
    presRelEntries.push(
      `<Relationship Id="${relId}" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slide" Target="slides/slide${slideNum}.xml"/>`,
    );
    slideContentTypes.push(
      `<Override PartName="/ppt/slides/slide${slideNum}.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.slide+xml"/>`,
    );
    notesContentTypes.push(
      `<Override PartName="/ppt/notesSlides/notesSlide${slideNum}.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.notesSlide+xml"/>`,
    );

    const isDark = slide.layout === "cover" || slide.layout === "section_divider" || slide.layout === "quote_insight";
    const bgColor = isDark ? darkBgHex : lightBgHex;
    const titleColor = isDark ? inkOnDarkHex : inkHex;
    const bodyColor = isDark ? inkOnDarkHex : inkMutedHex;
    const eyColor = isDark ? accentDarkHex : accentHex;

    // Optional embedded raster image (PNG/JPEG)
    const rawImg = imagesBySlideId?.get(slide.id);
    let imageRelXml = "";
    let picXml = "";
    if (rawImg && /^image\/(png|jpeg|jpg)$/i.test(rawImg.mimeType)) {
      const imgBuf = rawImg.data || Buffer.from(rawImg.base64, "base64");
      if (imgBuf.byteLength > 32) {
        mediaCounter++;
        const ext = rawImg.mimeType.toLowerCase().includes("png") ? "png" : "jpeg";
        mediaExtensions.add(ext);
        const mediaName = `image${mediaCounter}.${ext}`;
        entries.push({ name: `ppt/media/${mediaName}`, data: imgBuf });
        imageRelXml = `<Relationship Id="rId3" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/image" Target="../media/${mediaName}"/>`;
        const picBox = fitPptxPictureBox(
          PPTX_VISUAL_SLOT,
          resolveEmbeddedRasterDimensions(rawImg, imgBuf),
        );
        picXml = `<p:pic>
          <p:nvPicPr><p:cNvPr id="10" name="Visual ${slideNum}"/><p:cNvPicPr><a:picLocks noChangeAspect="1"/></p:cNvPicPr><p:nvPr/></p:nvPicPr>
          <p:blipFill><a:blip r:embed="rId3"/><a:stretch><a:fillRect/></a:stretch></p:blipFill>
          <p:spPr><a:xfrm><a:off x="${picBox.x}" y="${picBox.y}"/><a:ext cx="${picBox.cx}" cy="${picBox.cy}"/></a:xfrm><a:prstGeom prst="rect"><a:avLst/></a:prstGeom></p:spPr>
        </p:pic>`;
      }
    }

    const shapes: string[] = [];
    if (slide.eyebrow) {
      shapes.push(
        makeTextBoxXml({
          id: 2,
          name: "Eyebrow",
          x: 457200,
          y: 274320,
          cx: 8229600,
          cy: 320000,
          paragraphs: [{ text: slide.eyebrow.toUpperCase(), sizePt: 10, bold: true, colorHex: eyColor }],
        }),
      );
    }
    shapes.push(
      makeTextBoxXml({
        id: 3,
        name: "Title",
        x: 457200,
        y: isDark && slide.layout === "cover" ? 1371600 : 548640,
        cx: picXml ? 4389120 : 8229600,
        cy: 914400,
        paragraphs: [
          {
            text: slide.title,
            sizePt: slide.layout === "cover" ? 32 : 22,
            bold: true,
            colorHex: titleColor,
          },
        ],
      }),
    );

    const bodyLines = slideBodyLinesForPptx(slide);
    if (bodyLines.length > 0) {
      shapes.push(
        makeTextBoxXml({
          id: 4,
          name: "Content",
          x: 457200,
          y: isDark && slide.layout === "cover" ? 2468880 : 1463040,
          cx: picXml ? 4389120 : 8229600,
          cy: 3200400,
          paragraphs: bodyLines.map((ln, lineIdx) => ({
            text: ln,
            sizePt: lineIdx === 0 && slide.subtitle === ln ? 14 : 12.5,
            bold: lineIdx === 0 && slide.subtitle === ln,
            colorHex: bodyColor,
            bullet: !(lineIdx === 0 && slide.subtitle === ln),
          })),
        }),
      );
    }

    const slideXml = `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<p:sld xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main">
  <p:cSld>
    <p:bg><p:bgPr><a:solidFill><a:srgbClr val="${bgColor}"/></a:solidFill><a:effectLst/></p:bgPr></p:bg>
    <p:spTree>
      <p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr>
      <p:grpSpPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="0" cy="0"/><a:chOff x="0" y="0"/><a:chExt cx="0" cy="0"/></a:xfrm></p:grpSpPr>
      ${shapes.join("\n      ")}
      ${picXml}
    </p:spTree>
  </p:cSld>
  <p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr>
</p:sld>`;

    entries.push({ name: `ppt/slides/slide${slideNum}.xml`, data: slideXml });
    entries.push({
      name: `ppt/slides/_rels/slide${slideNum}.xml.rels`,
      data: `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideLayout" Target="../slideLayouts/slideLayout1.xml"/>
  <Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/notesSlide" Target="../notesSlides/notesSlide${slideNum}.xml"/>
  ${imageRelXml}
</Relationships>`,
    });

    const notesText = slide.speakerNotes?.trim() || "";
    entries.push({
      name: `ppt/notesSlides/notesSlide${slideNum}.xml`,
      data: `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<p:notes xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main">
  <p:cSld><p:spTree>
    <p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr>
    <p:grpSpPr/>
    <p:sp>
      <p:nvSpPr><p:cNvPr id="2" name="Notes Placeholder"/><p:cNvSpPr><a:spLocks noGrp="1"/></p:cNvSpPr><p:nvPr><p:ph type="body" idx="1"/></p:nvPr></p:nvSpPr>
      <p:spPr/>
      <p:txBody><a:bodyPr/><a:lstStyle/><a:p><a:r><a:rPr lang="en-US" dirty="0"/><a:t>${escapeXml(notesText)}</a:t></a:r></a:p></p:txBody>
    </p:sp>
  </p:spTree></p:cSld>
</p:notes>`,
    });
    entries.push({
      name: `ppt/notesSlides/_rels/notesSlide${slideNum}.xml.rels`,
      data: `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/notesMaster" Target="../notesMasters/notesMaster1.xml"/>
  <Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slide" Target="../slides/slide${slideNum}.xml"/>
</Relationships>`,
    });
  });

  const mediaTypeDefaults = [
    mediaExtensions.has("png") ? `<Default Extension="png" ContentType="image/png"/>` : "",
    mediaExtensions.has("jpeg") ? `<Default Extension="jpeg" ContentType="image/jpeg"/>` : "",
  ].filter(Boolean).join("\n  ");

  entries.unshift(
    {
      name: "[Content_Types].xml",
      data: `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
  <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
  <Default Extension="xml" ContentType="application/xml"/>
  ${mediaTypeDefaults}
  <Override PartName="/ppt/presentation.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.presentation.main+xml"/>
  <Override PartName="/ppt/slideMasters/slideMaster1.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.slideMaster+xml"/>
  <Override PartName="/ppt/slideLayouts/slideLayout1.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.slideLayout+xml"/>
  <Override PartName="/ppt/notesMasters/notesMaster1.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.notesMaster+xml"/>
  <Override PartName="/ppt/theme/theme1.xml" ContentType="application/vnd.openxmlformats-officedocument.theme+xml"/>
  ${slideContentTypes.join("\n  ")}
  ${notesContentTypes.join("\n  ")}
</Types>`,
    },
    {
      name: "_rels/.rels",
      data: `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="ppt/presentation.xml"/>
</Relationships>`,
    },
    {
      name: "ppt/presentation.xml",
      data: `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<p:presentation xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main">
  <p:sldMasterIdLst><p:sldMasterId id="2147483648" r:id="rId1"/></p:sldMasterIdLst>
  <p:notesMasterIdLst><p:notesMasterId r:id="rId2"/></p:notesMasterIdLst>
  <p:sldIdLst>${sldIdLst.join("")}</p:sldIdLst>
  <p:sldSz cx="${PPTX_W}" cy="${PPTX_H}" type="screen16x9"/>
  <p:notesSz cx="6858000" cy="9144000"/>
</p:presentation>`,
    },
    {
      name: "ppt/_rels/presentation.xml.rels",
      data: `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  ${presRelEntries.join("\n  ")}
</Relationships>`,
    },
    {
      name: "ppt/slideMasters/slideMaster1.xml",
      data: `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<p:sldMaster xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main">
  <p:cSld><p:spTree><p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr/></p:spTree></p:cSld>
  <p:clrMap bg1="lt1" tx1="dk1" bg2="lt2" tx2="dk2" accent1="accent1" accent2="accent2" accent3="accent3" accent4="accent4" accent5="accent5" accent6="accent6" hlink="hlink" folHlink="folHlink"/>
  <p:sldLayoutIdLst><p:sldLayoutId id="2147483649" r:id="rId1"/></p:sldLayoutIdLst>
</p:sldMaster>`,
    },
    {
      name: "ppt/slideMasters/_rels/slideMaster1.xml.rels",
      data: `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideLayout" Target="../slideLayouts/slideLayout1.xml"/>
  <Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/theme" Target="../theme/theme1.xml"/>
</Relationships>`,
    },
    {
      name: "ppt/slideLayouts/slideLayout1.xml",
      data: `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<p:sldLayout xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main" type="blank">
  <p:cSld name="Blank"><p:spTree><p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr/></p:spTree></p:cSld>
</p:sldLayout>`,
    },
    {
      name: "ppt/slideLayouts/_rels/slideLayout1.xml.rels",
      data: `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideMaster" Target="../slideMasters/slideMaster1.xml"/>
</Relationships>`,
    },
    {
      name: "ppt/notesMasters/notesMaster1.xml",
      data: `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<p:notesMaster xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main">
  <p:cSld><p:spTree><p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr/></p:spTree></p:cSld>
</p:notesMaster>`,
    },
    {
      name: "ppt/theme/theme1.xml",
      data: `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<a:theme xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" name="MeekerTheme">
  <a:themeElements>
    <a:clrScheme name="Meeker">
      <a:dk1><a:srgbClr val="${inkHex}"/></a:dk1>
      <a:lt1><a:srgbClr val="${lightBgHex}"/></a:lt1>
      <a:dk2><a:srgbClr val="${darkBgHex}"/></a:dk2>
      <a:lt2><a:srgbClr val="${lightBgHex}"/></a:lt2>
      <a:accent1><a:srgbClr val="${accentHex}"/></a:accent1>
      <a:accent2><a:srgbClr val="${hexNoHash(rgbToHexStr(theme.accentSecondary), "0F766E")}"/></a:accent2>
      <a:accent3><a:srgbClr val="${accentDarkHex}"/></a:accent3>
      <a:accent4><a:srgbClr val="3B82F6"/></a:accent4>
      <a:accent5><a:srgbClr val="8B5CF6"/></a:accent5>
      <a:accent6><a:srgbClr val="10B981"/></a:accent6>
      <a:hlink><a:srgbClr val="${accentHex}"/></a:hlink>
      <a:folHlink><a:srgbClr val="${inkMutedHex}"/></a:folHlink>
    </a:clrScheme>
    <a:fontScheme name="MeekerFonts">
      <a:majorFont><a:latin typeface="${escapeXml(theme.displayFont || "Georgia")}"/><a:ea typeface=""/><a:cs typeface=""/></a:majorFont>
      <a:minorFont><a:latin typeface="${escapeXml(theme.bodyFont || "Helvetica Neue")}"/><a:ea typeface=""/><a:cs typeface=""/></a:minorFont>
    </a:fontScheme>
    <a:fmtScheme name="MeekerFmt"><a:fillStyleLst><a:solidFill><a:schemeClr val="phClr"/></a:solidFill></a:fillStyleLst><a:lnStyleLst><a:ln w="9525"><a:solidFill><a:schemeClr val="phClr"/></a:solidFill></a:ln></a:lnStyleLst><a:effectStyleLst><a:effectStyle><a:effectLst/></a:effectStyle></a:effectStyleLst><a:bgFillStyleLst><a:solidFill><a:schemeClr val="phClr"/></a:solidFill></a:bgFillStyleLst></a:fmtScheme>
  </a:themeElements>
</a:theme>`,
    },
  );

  return buildZipArchive(entries);
}

// ---- Offline Self-Check (`npx tsx src/services/slides-native.ts`) ----------

if (import.meta.url && process.argv[1] && fileURLToPath(import.meta.url) === process.argv[1]) {
  const sampleTheme: SlideTheme = {
    style: "editorial",
    name: "Editorial Magazine",
    canvasBgHex: "#FAF7F2",
    darkBgHex: "#1A1614",
    accentHex: "#B45309",
    canvasBg: { red: 0.98, green: 0.97, blue: 0.95 },
    darkBg: { red: 0.1, green: 0.09, blue: 0.08 },
    darkSurface: { red: 0.16, green: 0.14, blue: 0.13 },
    cardBg: { red: 1, green: 1, blue: 1 },
    cardShadow: { red: 0.92, green: 0.88, blue: 0.83 },
    cardBorder: { red: 0.9, green: 0.87, blue: 0.82 },
    accent: { red: 0.71, green: 0.33, blue: 0.04 },
    accentSecondary: { red: 0.06, green: 0.46, blue: 0.43 },
    accentOnDark: { red: 0.96, green: 0.62, blue: 0.04 },
    accentSoft: { red: 1, green: 0.95, blue: 0.78 },
    ink: { red: 0.11, green: 0.1, blue: 0.09 },
    inkMuted: { red: 0.34, green: 0.33, blue: 0.31 },
    inkOnDark: { red: 0.98, green: 0.97, blue: 0.95 },
    inkMutedOnDark: { red: 0.84, green: 0.81, blue: 0.78 },
    inkOnAccent: { red: 1, green: 1, blue: 1 },
    tableHeaderBg: { red: 0.16, green: 0.14, blue: 0.13 },
    tableHeaderInk: { red: 0.98, green: 0.97, blue: 0.95 },
    tableStripeBg: { red: 0.96, green: 0.94, blue: 0.9 },
    displayFont: "Playfair Display",
    bodyFont: "DM Sans",
    monoFont: "IBM Plex Mono",
  };

  const sampleStoryboard: DeckStoryboard = {
    deckTitle: "Grid Storage 2026 Strategy",
    deckSubtitle: "Utility-scale battery economics & interconnection roadmap",
    deckMode: "strategy",
    visualArtBible: "Editorial architectural palette",
    narrativeArcName: "SCQA Executive Pyramid",
    slides: [
      { id: "s01", layout: "cover", title: "Grid Storage 2026 Strategy", subtitle: "Utility-scale economics", speakerNotes: "Open with headline LCOE drop." },
      { id: "s02", layout: "executive_summary", title: "Battery costs fell 38% in 24 months", metrics: [{ value: "$89/kWh", label: "Pack cost" }, { value: "440 GW", label: "New capacity" }], bullets: [{ lead: "Margin expansion", body: "Arbitrage spreads widen." }], speakerNotes: "Highlight the 2 key metrics." },
      { id: "s03", layout: "section_divider", sectionNumber: "01", title: "Regional Interconnection Bottlenecks", speakerNotes: "Transition to infrastructure." },
      { id: "s04", layout: "comparison_table", title: "Chemistry Benchmark", table: { headers: ["Metric", "LFP", "Sodium-Ion"], rows: [["Cycle life", "6,000", "4,000"], ["Cost", "Low", "Lowest"]], highlightColumn: 1 }, speakerNotes: "Compare LFP vs Sodium-Ion." },
      { id: "s05", layout: "two_by_two_matrix", title: "Market Positioning", matrix: { xAxisLabel: "Duration", xLowLabel: "2h", xHighLabel: "8h+", yAxisLabel: "Scale", yLowLabel: "C&I", yHighLabel: "Utility", quadrants: [{ title: "Peaker", body: "Short burst" }, { title: "Core Grid", body: "Best IRR", tag: "Target" }, { title: "Backup", body: "Low duty" }, { title: "Microgrid", body: "Islanded" }], highlightIndex: 1 }, speakerNotes: "Focus on Core Grid." },
      { id: "s06", layout: "closing_takeaways", title: "Next 90-Day Decision Gate", pillars: [{ number: "01", title: "Lock LFP Supply", body: "Sign Q2 volume floor" }, { number: "02", title: "Queue Fast-Track", body: "Co-locate at retired coal buses" }], speakerNotes: "Close on clear owners." },
    ],
  };

  const tinyPng = Buffer.from(
    "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO7+f3wAAAAASUVORK5CYII=",
    "base64",
  );
  const imgMap = new Map<string, EmbeddedSlideImage>([
    ["s01", { mimeType: "image/png", base64: tinyPng.toString("base64"), data: tinyPng }],
  ]);

  const rawHtml = renderNativeSlideDeckHtml({ storyboard: sampleStoryboard, theme: sampleTheme, imagesBySlideId: imgMap });
  assert.ok(rawHtml.includes(SLIDES_CSP_NONCE_TOKEN), "HTML must contain CSP nonce placeholder");
  assert.ok(!rawHtml.includes("eval(") && !rawHtml.includes("new Function"), "zero eval/Function");
  const stampedHtml = injectSlidesCspNonce(rawHtml, "nonce123456");
  assert.ok(stampedHtml.includes('nonce="nonce123456"'));
  assert.ok(stampedHtml.includes("Grid Storage 2026 Strategy"));
  assert.ok(stampedHtml.includes("Battery costs fell 38%"));

  const handout = renderSlidesHandoutHtml({ storyboard: sampleStoryboard, theme: sampleTheme, imagesBySlideId: imgMap });
  assert.ok(handout.includes("2-Up Speaker Notes Handout"));
  assert.ok(handout.includes("Open with headline LCOE drop."));

  const thumbSvg = renderSlideDeckCoverSvg(sampleStoryboard, sampleTheme);
  assert.ok(thumbSvg.startsWith("<svg") && thumbSvg.includes("STRATEGY DECK"));

  const pptx = buildEditablePptxBuffer({ storyboard: sampleStoryboard, theme: sampleTheme, imagesBySlideId: imgMap });
  assert.equal(pptx[0], 0x50); // 'P'
  assert.equal(pptx[1], 0x4b); // 'K'
  assert.ok(pptx.includes(Buffer.from("[Content_Types].xml")));
  assert.ok(pptx.includes(Buffer.from("ppt/slides/slide6.xml")));
  assert.ok(pptx.includes(Buffer.from("ppt/notesSlides/notesSlide1.xml")));
  assert.ok(pptx.includes(Buffer.from("ppt/media/image1.png")));

  // Parse ZIP entries out of generated .pptx buffers and verify aspect-ratio preservation
  const readZipEntries = (zipBuf: Buffer): Map<string, Buffer> => {
    const out = new Map<string, Buffer>();
    let eocdOffset = -1;
    for (let i = zipBuf.length - 22; i >= Math.max(0, zipBuf.length - 65557); i--) {
      if (zipBuf.readUInt32LE(i) === 0x06054b50) {
        eocdOffset = i;
        break;
      }
    }
    assert.ok(eocdOffset >= 0, "ZIP EOCD signature not found");
    const totalEntries = zipBuf.readUInt16LE(eocdOffset + 10);
    const cdOffset = zipBuf.readUInt32LE(eocdOffset + 16);
    let cursor = cdOffset;
    for (let i = 0; i < totalEntries; i++) {
      assert.equal(zipBuf.readUInt32LE(cursor), 0x02014b50, "ZIP central directory header signature");
      const method = zipBuf.readUInt16LE(cursor + 10);
      const compSize = zipBuf.readUInt32LE(cursor + 20);
      const uncompSize = zipBuf.readUInt32LE(cursor + 24);
      const nameLen = zipBuf.readUInt16LE(cursor + 28);
      const extraLen = zipBuf.readUInt16LE(cursor + 30);
      const commentLen = zipBuf.readUInt16LE(cursor + 32);
      const localOffset = zipBuf.readUInt32LE(cursor + 42);
      const name = zipBuf.toString("utf8", cursor + 46, cursor + 46 + nameLen);
      cursor += 46 + nameLen + extraLen + commentLen;

      assert.equal(zipBuf.readUInt32LE(localOffset), 0x04034b50, "ZIP local file header signature");
      const localNameLen = zipBuf.readUInt16LE(localOffset + 26);
      const localExtraLen = zipBuf.readUInt16LE(localOffset + 28);
      const dataStart = localOffset + 30 + localNameLen + localExtraLen;
      const raw = zipBuf.subarray(dataStart, dataStart + compSize);
      const data = method === 8 ? zlib.inflateRawSync(raw) : Buffer.from(raw);
      assert.equal(data.length, uncompSize, `ZIP entry ${name} inflated length mismatch`);
      out.set(name, data);
    }
    return out;
  };

  const parseSlidePicTransform = (slideXml: string): { x: number; y: number; cx: number; cy: number } => {
    const picMatch = slideXml.match(/<p:pic>[\s\S]*?<\/p:pic>/);
    assert.ok(picMatch, "slide XML must contain a <p:pic> element");
    const picBlock = picMatch[0];
    assert.ok(picBlock.includes('r:embed="rId3"'), "pic must reference rId3");
    assert.ok(picBlock.includes('noChangeAspect="1"'), "pic must preserve noChangeAspect=1");
    const xfrmMatch = picBlock.match(
      /<a:xfrm><a:off x="([^"]+)" y="([^"]+)"\/><a:ext cx="([^"]+)" cy="([^"]+)"\/><\/a:xfrm>/,
    );
    assert.ok(xfrmMatch, "pic must contain <a:xfrm> with <a:off> and <a:ext>");
    const [, rawX, rawY, rawCx, rawCy] = xfrmMatch;
    for (const [label, rawVal] of [["x", rawX], ["y", rawY], ["cx", rawCx], ["cy", rawCy]] as const) {
      assert.match(rawVal, /^\d+$/, `${label} must be a non-negative integer EMU string, got "${rawVal}"`);
    }
    const box = {
      x: Number(rawX),
      y: Number(rawY),
      cx: Number(rawCx),
      cy: Number(rawCy),
    };
    assert.ok(box.cx > 0 && box.cy > 0, "picture extents must be strictly positive EMUs");
    assert.ok(box.x >= 5029200 && box.x + box.cx <= 5029200 + 3657600, "picture x/cx must fit inside visual slot");
    assert.ok(box.y >= 1371600 && box.y + box.cy <= 1371600 + 3017520, "picture y/cy must fit inside visual slot");
    assert.ok(box.x + box.cx <= PPTX_W && box.y + box.cy <= PPTX_H, "picture must stay inside PPTX canvas");
    return box;
  };

  const makePngStub = (width: number, height: number): Buffer => {
    const buf = Buffer.alloc(48, 0);
    Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]).copy(buf, 0);
    buf.writeUInt32BE(13, 8);
    buf.write("IHDR", 12, "ascii");
    buf.writeUInt32BE(width, 16);
    buf.writeUInt32BE(height, 20);
    buf[24] = 8;
    buf[25] = 6;
    return buf;
  };

  const makeJpegStub = (width: number, height: number, sofMarker = 0xc0): Buffer => {
    const app0 = Buffer.alloc(18, 0);
    app0[0] = 0xff;
    app0[1] = 0xe0;
    app0.writeUInt16BE(16, 2);
    app0.write("JFIF\0", 4, "ascii");
    app0[9] = 1;
    app0[10] = 1;

    const dht = Buffer.alloc(10, 0);
    dht[0] = 0xff;
    dht[1] = 0xc4; // DHT marker (must be skipped, not misread as SOF)
    dht.writeUInt16BE(8, 2);

    const sof = Buffer.alloc(20, 0);
    sof[0] = 0xff;
    sof[1] = 0xff; // JPEG fill byte before marker
    sof[2] = sofMarker;
    sof.writeUInt16BE(17, 3);
    sof[5] = 8;
    sof.writeUInt16BE(height, 6);
    sof.writeUInt16BE(width, 8);
    sof[10] = 3;

    return Buffer.concat([
      Buffer.from([0xff, 0xd8]),
      app0,
      dht,
      sof,
      Buffer.from([0xff, 0xd9]),
    ]);
  };

  // Existing sampleStoryboard slide 1 embeds 1x1 tinyPng (omitted dimensions -> PNG IHDR 1:1 square)
  const sampleEntries = readZipEntries(pptx);
  const sampleSlide1Xml = sampleEntries.get("ppt/slides/slide1.xml")?.toString("utf8") || "";
  assert.deepEqual(parseSlidePicTransform(sampleSlide1Xml), {
    x: 5349240,
    y: 1371600,
    cx: 3017520,
    cy: 3017520,
  });

  // Aspect-ratio preservation matrix: explicit 16:9, explicit 3:4, omitted PNG IHDR, omitted JPEG SOF0,
  // invalid+unparseable fallback, NaN/Infinity+JPEG SOF2 fallback, and extreme aspect positive-EMU clamp.
  const png16x9 = makePngStub(1600, 900);
  const png3x4 = makePngStub(1200, 1600);
  const jpeg3x4Sof0 = makeJpegStub(1200, 1600, 0xc0);
  const jpeg16x9Sof2 = makeJpegStub(1600, 900, 0xc2);
  const unparseableBytes = Buffer.alloc(64, 0x42);

  const aspectStoryboard: DeckStoryboard = {
    deckTitle: "PPTX Aspect Ratio Verification",
    deckSubtitle: "Exact EMU contain-fit checks",
    deckMode: "strategy",
    visualArtBible: "Clean test palette",
    narrativeArcName: "Verification",
    slides: [
      { id: "a1", layout: "split_visual_right", title: "16:9 Explicit PNG", speakerNotes: "16:9 chart" },
      { id: "a2", layout: "cover", title: "3:4 Explicit PNG", speakerNotes: "3:4 artwork" },
      { id: "a3", layout: "split_visual_right", title: "16:9 PNG IHDR Omitted Dims", speakerNotes: "PNG header fallback" },
      { id: "a4", layout: "section_divider", title: "3:4 JPEG SOF0 Omitted Dims", speakerNotes: "JPEG SOF0 fallback" },
      { id: "a5", layout: "split_visual_right", title: "Invalid Dims & Unparseable Bytes", speakerNotes: "Slot fallback" },
      { id: "a6", layout: "split_visual_right", title: "Non-Finite Dims with JPEG SOF2", speakerNotes: "JPEG SOF2 fallback" },
      { id: "a7", layout: "split_visual_right", title: "Extreme Aspect Clamp", speakerNotes: "Positive EMU clamp" },
    ],
  };

  const aspectImages = new Map<string, EmbeddedSlideImage>([
    ["a1", { mimeType: "image/png", base64: png16x9.toString("base64"), data: png16x9, width: 1600, height: 900 }],
    ["a2", { mimeType: "image/png", base64: png3x4.toString("base64"), data: png3x4, width: 1200, height: 1600 }],
    ["a3", { mimeType: "image/png", base64: png16x9.toString("base64"), data: png16x9 }],
    ["a4", { mimeType: "image/jpeg", base64: jpeg3x4Sof0.toString("base64"), data: jpeg3x4Sof0 }],
    ["a5", { mimeType: "image/png", base64: unparseableBytes.toString("base64"), data: unparseableBytes, width: 0, height: -5 }],
    ["a6", { mimeType: "image/jpg", base64: jpeg16x9Sof2.toString("base64"), width: Number.NaN, height: Number.POSITIVE_INFINITY }],
    ["a7", { mimeType: "image/png", base64: tinyPng.toString("base64"), data: tinyPng, width: 10_000_000, height: 1 }],
  ]);

  const aspectPptx = buildEditablePptxBuffer({
    storyboard: aspectStoryboard,
    theme: sampleTheme,
    imagesBySlideId: aspectImages,
  });
  const aspectEntries = readZipEntries(aspectPptx);
  const getSlideBox = (slideNum: number) => {
    const xml = aspectEntries.get(`ppt/slides/slide${slideNum}.xml`)?.toString("utf8");
    assert.ok(xml, `missing ppt/slides/slide${slideNum}.xml`);
    return parseSlidePicTransform(xml);
  };

  // Slide 1: 16:9 explicit PNG -> exact centered vertical contain fit
  const s1Box = getSlideBox(1);
  assert.deepEqual(s1Box, { x: 5029200, y: 1851660, cx: 3657600, cy: 2057400 });
  assert.ok(Math.abs(s1Box.cx / s1Box.cy - 16 / 9) < 0.01, "16:9 explicit PNG ratio within 0.01");

  // Slide 2: 3:4 explicit PNG -> exact centered horizontal contain fit
  const s2Box = getSlideBox(2);
  assert.deepEqual(s2Box, { x: 5726430, y: 1371600, cx: 2263140, cy: 3017520 });
  assert.ok(Math.abs(s2Box.cx / s2Box.cy - 0.75) < 0.01, "3:4 explicit PNG ratio within 0.01");

  // Slide 3: omitted-dimension PNG IHDR 1600x900
  const s3Box = getSlideBox(3);
  assert.deepEqual(s3Box, { x: 5029200, y: 1851660, cx: 3657600, cy: 2057400 });
  assert.ok(Math.abs(s3Box.cx / s3Box.cy - 16 / 9) < 0.01, "16:9 PNG IHDR ratio within 0.01");

  // Slide 4: omitted-dimension JPEG SOF0 1200x1600
  const s4Box = getSlideBox(4);
  assert.deepEqual(s4Box, { x: 5726430, y: 1371600, cx: 2263140, cy: 3017520 });
  assert.ok(Math.abs(s4Box.cx / s4Box.cy - 0.75) < 0.01, "3:4 JPEG SOF0 ratio within 0.01");

  // Slide 5: invalid explicit dimensions (width=0, height=-5) + unparseable bytes -> slot fallback unchanged
  const s5Box = getSlideBox(5);
  assert.deepEqual(s5Box, { x: 5029200, y: 1371600, cx: 3657600, cy: 3017520 });

  // Slide 6: NaN/Infinity explicit dims fall back to JPEG SOF2 header 1600x900
  const s6Box = getSlideBox(6);
  assert.deepEqual(s6Box, { x: 5029200, y: 1851660, cx: 3657600, cy: 2057400 });

  // Slide 7: extreme aspect ratio clamps cy >= 1 (strictly positive integer EMU)
  const s7Box = getSlideBox(7);
  assert.equal(s7Box.cx, 3657600);
  assert.equal(s7Box.cy, 1);
  assert.equal(s7Box.x, 5029200);

  console.log(`slides-native self-check ✓ (HTML5 16:9 player, 2-up handout, SVG cover & ${pptx.length}-byte editable .pptx + aspect-ratio EMU checks verified)`);
}
