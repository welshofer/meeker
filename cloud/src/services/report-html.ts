// Standalone publication HTML generator for all 5 Meeker White Paper styles.
// Used for /api/research/reports/:id/html and embedded inside portable .zip bundles.
import assert from "node:assert/strict";
import { fileURLToPath } from "node:url";
import type { BrandKit, ReportStyle, WhitePaperAssetBlob, WhitePaperReport } from "../types";
import { BRAND_FONT_PRESETS, darkenHex, isValidHexColor, mixWithWhiteHex, sanitizeBrandKit } from "./brand-kit";

export const VALID_REPORT_STYLES: readonly ReportStyle[] = [
  "editorial",
  "consulting",
  "academic",
  "technical",
  "minimalist",
] as const;

export function normalizeReportStyle(raw?: string): ReportStyle {
  return VALID_REPORT_STYLES.includes(raw as ReportStyle) ? (raw as ReportStyle) : "editorial";
}

function escapeHtml(s: string): string {
  return String(s ?? "")
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&#39;");
}

function sanitizeHref(raw: string): string | null {
  const t = raw.trim();
  if (/^https?:\/\/\S+$/i.test(t) || /^mailto:\S+$/i.test(t)) return t;
  return null;
}

function renderInline(raw: string): string {
  const codes: string[] = [];
  let s = raw.replace(/`([^`]+)`/g, (_m, inner) => {
    const tok = `@@CODE${codes.length}@@`;
    codes.push(`<code>${escapeHtml(inner)}</code>`);
    return tok;
  });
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
  // Styled superscript citations like [1] or [2][4]
  s = s.replace(/\[(\d{1,2})\]/g, `<sup class="cite">[$1]</sup>`);
  codes.forEach((c, idx) => {
    s = s.replace(`@@CODE${idx}@@`, c);
  });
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
  googleDocsMode = false,
): string {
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

      const figPrefix = meta?.figureNumber ? `Figure ${meta.figureNumber}` : "Figure";
      if (googleDocsMode) {
        const imgTag = blob?.uri && !blob.uri.startsWith("data:image/svg")
          ? `<p style="margin:14px 0 6px 0;"><img src="${blob.uri}" alt="${escapeHtml(alt)}" width="620" style="max-width:100%;height:auto;" /></p>`
          : "";
        const capHtml = `<p style="margin:0 0 14px 0;font-size:9.5pt;color:#475569;"><strong>${escapeHtml(figPrefix)}:</strong> ${renderInline(captionText)}${sourceNote ? `<br/><span style="font-size:8.5pt;color:#64748b;">${escapeHtml(sourceNote)}</span>` : ""}</p>`;
        if (imgTag) out.push(imgTag + "\n" + capHtml);
        i++;
        continue;
      }

      const visualHtml = blob?.svgMarkup
        ? `<div class="svg-frame">${blob.svgMarkup}</div>`
        : blob?.uri
          ? `<img src="${blob.uri}" alt="${escapeHtml(alt)}" />`
          : `<img src="${escapeHtml(srcPath)}" alt="${escapeHtml(alt)}" />`;

      out.push(`
        <figure class="wp-figure">
          ${visualHtml}
          <figcaption>
            <span class="fig-tag">${escapeHtml(figPrefix)}</span>
            <span class="fig-cap">${renderInline(captionText)}</span>
            ${sourceNote ? `<div class="fig-src">${escapeHtml(sourceNote)}</div>` : ""}
          </figcaption>
        </figure>
      `);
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
      i += 2;
      const rows: string[][] = [];
      while (i < lines.length && lines[i].trim() && lines[i].includes("|")) {
        rows.push(splitRow(lines[i]));
        i++;
      }
      const ths = headers.map(h => `<th>${renderInline(h)}</th>`).join("");
      const trs = rows.map(r => `<tr>${headers.map((_, idx) => `<td>${renderInline(r[idx] || "")}</td>`).join("")}</tr>`).join("\n");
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
      out.push(`<blockquote>${q.filter(Boolean).map(l => `<p>${renderInline(l)}</p>`).join("")}</blockquote>`);
      continue;
    }

    // Unordered list
    if (/^[-*•]\s+/.test(trimmed)) {
      const items: string[] = [];
      while (i < lines.length && /^[-*•]\s+/.test(lines[i].trim())) {
        items.push(`<li>${renderInline(lines[i].trim().replace(/^[-*•]\s+/, ""))}</li>`);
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
          let itemHtml = renderInline(curTrim.replace(/^\d+\.\s+/, ""));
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
              subBullets.push(`<li>${renderInline(subTrim.replace(/^[-*•]\s+/, ""))}</li>`);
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
      && !/^!\[/.test(lines[i].trim())
      && !/^#{1,4}\s+/.test(lines[i].trim())
      && !/^[-*•]\s+/.test(lines[i].trim())
      && !/^\d+\.\s+/.test(lines[i].trim())
      && !(i + 1 < lines.length && lines[i].includes("|") && isTableSep(lines[i + 1]))
    ) {
      para.push(lines[i].trim());
      i++;
    }
    if (para.length) out.push(`<p>${renderInline(para.join(" "))}</p>`);
    else i++;
  }

  return out.join("\n");
}

function cssForStyle(style: ReportStyle, brandKit?: BrandKit): string {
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
  };
  const baseP = palettes[style];
  const bk = brandKit?.enabled ? sanitizeBrandKit(brandKit) : undefined;
  const fontOverride = bk?.fontPreset ? BRAND_FONT_PRESETS[bk.fontPreset] : undefined;
  const isLightHeader = style === "academic" || style === "minimalist";
  const p = bk && isValidHexColor(bk.primaryHex)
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

  return `
    * {
      box-sizing: border-box;
      -webkit-print-color-adjust: exact !important;
      print-color-adjust: exact !important;
    }
    body {
      font-family: ${p.bodyFont};
      color: ${p.ink};
      background: #FFFFFF;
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
      background: ${p.headerBg};
      color: ${p.headerInk};
      padding: ${isLightHeader ? "16px 0 20px 0" : "28px 28px 24px 28px"};
      border-radius: ${isLightHeader ? "0" : "14px"};
      border-bottom: ${isLightHeader ? `2.5px solid ${p.accent}` : "none"};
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
      color: ${isLightHeader ? p.accent : "rgba(255,255,255,0.75)"};
      margin-bottom: 8px;
    }
    .doc-title {
      font-family: ${p.headingFont};
      font-size: 22pt;
      font-weight: 700;
      line-height: 1.2;
      margin: 0 0 8px 0;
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
      border: 1px solid ${p.accentBorder};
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
      background: ${p.accentSoft};
      border: 1px solid ${p.accentBorder};
      border-top: 3px solid ${p.accent};
      border-radius: 8px;
      padding: 10px 12px;
    }
    .metric-val {
      font-family: ${p.headingFont};
      font-size: 15pt;
      font-weight: 700;
      color: ${p.accent};
      line-height: 1.2;
    }
    .metric-label {
      font-size: 8.5pt;
      font-weight: 600;
      color: ${p.ink};
      margin-top: 3px;
    }
    .metric-note { font-size: 8pt; color: ${p.muted}; margin-top: 2px; }
    .abstract-box {
      background: ${p.accentSoft};
      border: 1px solid ${p.accentBorder};
      border-left: 4px solid ${p.accent};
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
      color: ${p.accent};
      margin-bottom: 5px;
    }
    h1, h2, h3, h4 {
      font-family: ${p.headingFont};
      color: ${p.ink};
      break-after: avoid;
    }
    h2 {
      font-size: 14pt;
      color: ${p.accent};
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
      background: ${p.accentSoft};
      border-left: 3.5px solid ${p.accent};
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
      border: 1px solid ${p.accentBorder};
    }
    td {
      padding: 7px 10px;
      border: 1px solid #E5E7EB;
      vertical-align: top;
    }
    tbody tr:nth-child(even) { background: #FAFAFA; }
    .wp-figure {
      margin: 20px 0 22px 0;
      padding: 12px;
      background: #FFFFFF;
      border: 1px solid #E5E7EB;
      border-radius: 10px;
      break-inside: avoid;
    }
    .wp-figure img, .wp-figure .svg-frame svg {
      width: 100%;
      height: auto;
      border-radius: 6px;
      display: block;
    }
    .wp-figure figcaption {
      margin-top: 9px;
      font-size: 9.2pt;
      color: ${p.muted};
      line-height: 1.45;
    }
    .fig-tag {
      display: inline-block;
      font-weight: 700;
      color: ${p.accent};
      margin-right: 6px;
      text-transform: uppercase;
      font-size: 8.2pt;
      letter-spacing: 0.06em;
    }
    .fig-src { font-size: 8pt; color: ${p.muted}; margin-top: 3px; }
    sup.cite { color: ${p.accent}; font-weight: 600; font-size: 7.5pt; }
    code { font-family: 'SF Mono', Menlo, monospace; font-size: 9.2pt; background: #F1F5F9; padding: 1px 4px; border-radius: 4px; }
    pre { background: #F8FAFC; border: 1px solid #E2E8F0; border-radius: 8px; padding: 12px; overflow-x: auto; break-inside: avoid; }
    pre code { background: transparent; padding: 0; }
    a { color: ${p.accent}; }
    .sources { margin-top: 28px; padding-top: 14px; border-top: 1.5px solid #E5E7EB; }
    .sources h2 { break-after: avoid; page-break-after: avoid; }
    .sources ol { padding-left: 20px; font-size: 9pt; color: ${p.muted}; }
    .sources li { margin-bottom: 6px; break-inside: avoid; page-break-inside: avoid; overflow-wrap: anywhere; }
    .source-url { display: block; font-size: 7.8pt; color: #94A3B8; margin-top: 1px; }
  `;
}

export function renderWhitePaperStandaloneHTML(
  report: WhitePaperReport,
  blobs: WhitePaperAssetBlob[],
  styleOverride?: ReportStyle,
  brandKit?: BrandKit,
): string {
  const style = normalizeReportStyle(styleOverride || report.style);
  const bk = brandKit?.enabled ? sanitizeBrandKit(brandKit) : undefined;
  const blobMap = new Map<string, { uri: string; svgMarkup?: string }>();

  for (const b of blobs) {
    if (b.mimeType === "image/svg+xml") {
      const svgText = b.data.toString("utf8");
      const entry = { uri: `data:image/svg+xml;base64,${b.data.toString("base64")}`, svgMarkup: svgText };
      blobMap.set(b.assetId, entry);
      blobMap.set(b.fileName, entry);
    } else {
      const entry = { uri: `data:${b.mimeType};base64,${b.data.toString("base64")}` };
      blobMap.set(b.assetId, entry);
      blobMap.set(b.fileName, entry);
    }
  }

  const coverAsset = report.assets.find(a => a.kind === "cover");
  const coverBlob = coverAsset ? (blobMap.get(coverAsset.id) || blobMap.get(coverAsset.fileName)) : undefined;
  const coverHtml = coverBlob
    ? `<img class="cover-hero" src="${coverBlob.uri}" alt="${escapeHtml(coverAsset?.title || report.title)}" />`
    : "";

  const metricsHtml = report.keyMetrics && report.keyMetrics.length > 0
    ? `<section class="metrics-grid">${report.keyMetrics.slice(0, 4).map(m => `
        <div class="metric-card">
          <div class="metric-val">${escapeHtml(m.value)}</div>
          <div class="metric-label">${escapeHtml(m.label)}</div>
          ${m.note ? `<div class="metric-note">${escapeHtml(m.note)}</div>` : ""}
        </div>`).join("")}</section>`
    : "";

  const bodyHtml = renderMarkdownWithAssets(report.markdown, report, blobMap);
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
  <style>${cssForStyle(style, bk)}</style>
</head>
<body>
  <header class="cover-band">
    ${brandLogoHtml}
    <div class="kicker">${escapeHtml(mastheadName)} · ${escapeHtml(style.toUpperCase())}</div>
    <h1 class="doc-title">${escapeHtml(report.title)}</h1>
    ${report.subtitle ? `<p class="doc-subtitle">${escapeHtml(report.subtitle)}</p>` : ""}
    <div class="doc-meta">${escapeHtml(dateLabel)} · ${report.wordCount} words · ${report.estimatedReadMinutes} min read · ${figCount} visual figures · ${report.sources.length} verified sources</div>
  </header>
  ${coverHtml}
  ${metricsHtml}
  ${report.abstract ? `<section class="abstract-box"><div class="abstract-label">Executive Abstract</div><p>${renderInline(report.abstract)}</p></section>` : ""}
  <main>${bodyHtml}</main>
  ${sourcesHtml}
</body>
</html>`;
}

/**
 * Generates clean, Google-Docs-importer-optimized HTML with inline rasterized PNG/JPEG images
 * (no raw SVG or CSS grid/flexbox that Google Docs strips during HTML->Docs conversion).
 */
export function renderWhitePaperGoogleDocsHTML(
  report: WhitePaperReport,
  rasterizedBlobs: WhitePaperAssetBlob[],
  styleOverride?: ReportStyle,
): string {
  const style = normalizeReportStyle(styleOverride || report.style);
  const accentMap: Record<ReportStyle, { accent: string; soft: string; headerBg: string; headerInk: string }> = {
    editorial: { accent: "#B45309", soft: "#FFFBEB", headerBg: "#F5EFE6", headerInk: "#78350F" },
    consulting: { accent: "#0F2942", soft: "#F0F6FC", headerBg: "#0F2942", headerInk: "#FFFFFF" },
    academic: { accent: "#1E3A5F", soft: "#F9FAFB", headerBg: "#F3F4F6", headerInk: "#111111" },
    technical: { accent: "#1D4ED8", soft: "#EFF6FF", headerBg: "#E2E8F0", headerInk: "#0F172A" },
    minimalist: { accent: "#111111", soft: "#F5F5F5", headerBg: "#111111", headerInk: "#FFFFFF" },
  };
  const pal = accentMap[style];

  const blobMap = new Map<string, { uri: string }>();
  for (const b of rasterizedBlobs) {
    if (b.mimeType === "image/svg+xml") continue; // Google Docs cannot import SVG
    const entry = { uri: `data:${b.mimeType};base64,${b.data.toString("base64")}` };
    blobMap.set(b.assetId, entry);
    blobMap.set(b.fileName, entry);
    // Also map original asset filename when an SVG was rasterized to PNG
    const origAsset = report.assets.find(a => a.id === b.assetId);
    if (origAsset) blobMap.set(origAsset.fileName, entry);
  }

  const coverAsset = report.assets.find(a => a.kind === "cover");
  const coverBlob = coverAsset ? (blobMap.get(coverAsset.id) || blobMap.get(coverAsset.fileName)) : undefined;
  const coverHtml = coverBlob
    ? `<p style="margin:12px 0 18px 0;"><img src="${coverBlob.uri}" alt="${escapeHtml(coverAsset?.title || report.title)}" width="620" style="max-width:100%;height:auto;" /></p>`
    : "";

  const metricsHtml = report.keyMetrics && report.keyMetrics.length > 0
    ? `<table style="width:100%;border-collapse:collapse;margin:14px 0 18px 0;"><tr>${report.keyMetrics.slice(0, 4).map(m =>
        `<td style="border:1px solid #CBD5E1;background:${pal.soft};padding:10px;vertical-align:top;width:${Math.floor(100 / Math.min(4, report.keyMetrics!.length))}%;">` +
        `<div style="font-size:15pt;font-weight:bold;color:${pal.accent};">${escapeHtml(m.value)}</div>` +
        `<div style="font-size:9.5pt;font-weight:bold;color:#0F172A;margin-top:3px;">${escapeHtml(m.label)}</div>` +
        (m.note ? `<div style="font-size:8.5pt;color:#475569;margin-top:2px;">${escapeHtml(m.note)}</div>` : "") +
        `</td>`,
      ).join("")}</tr></table>`
    : "";

  const abstractHtml = report.abstract
    ? `<table style="width:100%;border-collapse:collapse;margin:12px 0 20px 0;"><tr><td style="border-left:4px solid ${pal.accent};background:${pal.soft};padding:12px 14px;">` +
      `<p style="margin:0 0 4px 0;font-size:8.5pt;font-weight:bold;color:${pal.accent};text-transform:uppercase;letter-spacing:1px;">EXECUTIVE ABSTRACT</p>` +
      `<p style="margin:0;font-size:10.5pt;color:#1E293B;">${renderInline(report.abstract)}</p></td></tr></table>`
    : "";

  const bodyHtml = renderMarkdownWithAssets(report.markdown, report, blobMap, true);
  const dateLabel = (report.updatedAt || report.createdAt).slice(0, 10);
  const figCount = report.assets.filter(a => a.kind !== "cover").length;
  const sourcesHtml = report.sources.length > 0
    ? `<h2 style="color:${pal.accent};border-bottom:1px solid #CBD5E1;padding-bottom:4px;margin-top:24px;">References &amp; Grounded Sources</h2><ol>${report.sources.map(s => {
        const safe = sanitizeHref(s.uri) || "#";
        const displayUrl = formatSourceDisplayUrl(s.uri);
        return `<li style="margin-bottom:5px;font-size:9.5pt;"><a href="${escapeHtml(safe)}" style="color:${pal.accent};">${escapeHtml(s.title)}</a>${displayUrl ? ` <span style="color:#64748B;">(${escapeHtml(displayUrl)})</span>` : ""}</li>`;
      }).join("")}</ol>`
    : "";

  return `<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="utf-8" />
  <title>${escapeHtml(report.title)}</title>
  <style>
    body { font-family: Arial, Helvetica, sans-serif; color: #0F172A; font-size: 10.5pt; line-height: 1.55; }
    h1 { font-size: 21pt; color: ${pal.accent}; margin: 0 0 6px 0; }
    h2 { font-size: 14pt; color: ${pal.accent}; margin: 20px 0 8px 0; border-bottom: 1px solid #CBD5E1; padding-bottom: 3px; }
    h3 { font-size: 11.5pt; color: #0F172A; margin: 14px 0 6px 0; }
    p { margin: 0 0 10px 0; }
    blockquote { border-left: 3px solid ${pal.accent}; background: ${pal.soft}; padding: 8px 12px; margin: 12px 0; }
    table { width: 100%; border-collapse: collapse; margin: 12px 0 16px 0; font-size: 9.5pt; }
    th { background: ${pal.headerBg}; color: ${pal.headerInk}; font-weight: bold; text-align: left; padding: 7px 9px; border: 1px solid #CBD5E1; }
    td { padding: 6px 9px; border: 1px solid #E2E8F0; vertical-align: top; }
    a { color: ${pal.accent}; }
    sup.cite { color: ${pal.accent}; font-weight: bold; font-size: 7.5pt; }
  </style>
</head>
<body>
  <p style="font-size:8.5pt;font-weight:bold;color:${pal.accent};letter-spacing:1.2px;text-transform:uppercase;margin:0 0 4px 0;">MEEKER RESEARCH WHITE PAPER · ${escapeHtml(style.toUpperCase())}</p>
  <h1>${escapeHtml(report.title)}</h1>
  ${report.subtitle ? `<p style="font-size:12pt;color:#475569;margin:0 0 6px 0;"><em>${escapeHtml(report.subtitle)}</em></p>` : ""}
  <p style="font-size:9pt;color:#64748B;margin:0 0 14px 0;">${escapeHtml(dateLabel)} · ${report.wordCount} words · ${report.estimatedReadMinutes} min read · ${figCount} visual figures · ${report.sources.length} verified sources</p>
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
    const html = renderWhitePaperStandaloneHTML(sample, [{ assetId: "fig-1", fileName: "fig-1.svg", mimeType: "image/svg+xml", data: Buffer.from("<svg id=\"ok\"></svg>") }], st);
    assert.ok(html.includes(`<svg id="ok"></svg>`) && html.includes("450 Wh/kg"));
  }
  const md = buildWhitePaperExportMarkdown(sample);
  assert.ok(md.includes("## References & Grounded Sources") && md.includes("assets/fig-1.svg"));
  console.log("report-html self-check ✓");
}
