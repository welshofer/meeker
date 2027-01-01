// Purpose-Built Document Studio — generates template-driven executive documents (Executive Memo,
// PRD / Technical RFC, Meeting Brief, Lab Report, Literature Review, or Publication Document)
// with zero Google OAuth requirement: native OOXML Word (.docx), clean Markdown, print-ready
// zero-JS HTML viewer (/r/:token/doc), and optional 1-tap themed Google Docs sync!
import assert from "node:assert/strict";
import crypto from "node:crypto";
import { fileURLToPath } from "node:url";
import { ThinkingLevel } from "@google/genai";
import type {
  BrandKit,
  DocumentTemplateKind,
  GoogleDocVariant,
  GroundingSource,
  ReportStyle,
  WhitePaperReport,
} from "../types";
import { normalizeReportStyle } from "./report-html";
import { sanitizeBrandKit } from "./brand-kit";
import { type DataStore } from "./firebase";
import { emitUserSyncEvent } from "./sync-events";
import { getVisualThemeById, normalizeVisualThemeId, resolveVisualTheme } from "./visual-themes";
import { createGenAIClient, getCurrentDateContext } from "./whitepaper";
import { gdriveEnsureFolder, gdriveImportHtmlAsGoogleDoc } from "./workspace-tools";
import { buildZipArchive } from "./zip-builder";

const DOC_AUTHOR_MODEL = process.env.GEMINI_WHITEPAPER_AUTHOR_MODEL || process.env.WHITEPAPER_AUTHOR_MODEL || "gemini-4-neon";
const DOC_FALLBACK_MODEL = process.env.GEMINI_MODEL || "gemini-4-hydrogen";
const MAX_GOOGLE_DOC_VARIANTS = 8;

export interface DocumentTemplateDescriptor {
  kind: DocumentTemplateKind;
  title: string;
  shortLabel: string;
  description: string;
  targetWords: string;
  requiredSections: string[];
}

export const DOCUMENT_TEMPLATES: Record<DocumentTemplateKind, DocumentTemplateDescriptor> = {
  executive_memo: {
    kind: "executive_memo",
    title: "Executive Memo",
    shortLabel: "Exec Memo",
    description: "1–2 page BLUF decision memo with context, evidence, risks, and clear ask.",
    targetWords: "550–900 words",
    requiredSections: [
      "Bottom Line Up Front (BLUF)",
      "Context & Strategic Stakes",
      "Key Evidence & Analysis",
      "Risks, Trade-Offs & Mitigations",
      "Recommended Decision & Next Steps",
    ],
  },
  prd_rfc: {
    kind: "prd_rfc",
    title: "PRD / Technical RFC",
    shortLabel: "PRD / RFC",
    description: "Product or engineering spec with problem statement, goals/non-goals, design, alternatives, and rollout plan.",
    targetWords: "850–1,400 words",
    requiredSections: [
      "Problem Statement & Context",
      "Goals & Non-Goals",
      "Proposed Architecture & Solution",
      "Alternatives Considered",
      "Rollout, Metrics & Verification Plan",
      "Open Questions & Risks",
    ],
  },
  meeting_brief: {
    kind: "meeting_brief",
    title: "Meeting Brief & Minutes",
    shortLabel: "Meeting Brief",
    description: "Crisp pre-read or post-meeting brief with decisions, highlights, and owner-assigned actions.",
    targetWords: "450–800 words",
    requiredSections: [
      "Purpose & Decisions Made",
      "Key Discussion Highlights",
      "Action Items & Ownership",
      "Open Risks & Next Check-In",
    ],
  },
  lab_report: {
    kind: "lab_report",
    title: "Lab / Experiment Report",
    shortLabel: "Lab Report",
    description: "Structured scientific report with abstract, hypothesis, methodology, results table, and error analysis.",
    targetWords: "750–1,300 words",
    requiredSections: [
      "Abstract",
      "Hypothesis & Experimental Design",
      "Quantitative Results & Observations",
      "Error Analysis & Limitations",
      "Conclusion & Follow-Up Experiments",
    ],
  },
  literature_review: {
    kind: "literature_review",
    title: "Literature Review",
    shortLabel: "Lit Review",
    description: "Thematic synthesis contrasting consensus, disagreements, evidence gaps, and annotated citations.",
    targetWords: "900–1,500 words",
    requiredSections: [
      "Research Scope & Guiding Question",
      "Thematic Synthesis of Evidence",
      "Points of Consensus & Contradiction",
      "Evidence Gaps & Future Directions",
      "Annotated Source Summary",
    ],
  },
  whitepaper_export: {
    kind: "whitepaper_export",
    title: "Publication Document",
    shortLabel: "Full Document",
    description: "Full publication manuscript formatted cleanly for Word (.docx), PDF, web, and Google Docs.",
    targetWords: "Full manuscript",
    requiredSections: [],
  },
};

export function normalizeDocumentTemplateKind(raw?: string | null): DocumentTemplateKind {
  const clean = String(raw || "").trim().toLowerCase().replace(/[\s-]+/g, "_");
  if (clean in DOCUMENT_TEMPLATES) return clean as DocumentTemplateKind;
  if (clean === "memo" || clean === "brief" || clean === "executive") return "executive_memo";
  if (clean === "prd" || clean === "rfc" || clean === "spec" || clean === "design_doc") return "prd_rfc";
  if (clean === "meeting" || clean === "minutes") return "meeting_brief";
  if (clean === "lab" || clean === "experiment") return "lab_report";
  if (clean === "literature" || clean === "lit_review" || clean === "review") return "literature_review";
  if (clean === "whitepaper" || clean === "publication" || clean === "full") return "whitepaper_export";
  return "executive_memo";
}

export function documentTemplateLabel(kind?: DocumentTemplateKind): string {
  return DOCUMENT_TEMPLATES[kind || "whitepaper_export"]?.title || "Document";
}

function escapeXml(s: string): string {
  return String(s ?? "")
    .replace(/[\x00-\x08\x0B\x0C\x0E-\x1F]/g, "")
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&apos;");
}

function escapeHtml(s: string): string {
  return String(s ?? "")
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&#39;");
}

function cleanHex6(hex: string | undefined, fallback: string): string {
  const clean = String(hex || "").replace(/^#/, "").trim().toUpperCase();
  return /^[0-9A-F]{6}$/.test(clean) ? clean : fallback;
}

function countWords(text: string): number {
  return text.trim().split(/\s+/).filter(Boolean).length;
}

interface InlineRun {
  text: string;
  bold?: boolean;
  italic?: boolean;
  code?: boolean;
}

function parseInlineMarkdownRuns(line: string): InlineRun[] {
  const runs: InlineRun[] = [];
  // Strip markdown link syntax `[label](url)` cleanly to `label` while keeping plain text intact
  const cleaned = line.replace(/\[([^\]]+)\]\((https?:\/\/[^)\s]+)\)/g, "$1");
  const tokenRe = /(\*\*[^*]+\*\*|`[^`]+`|\*[^*]+\*)/g;
  let lastIndex = 0;
  let match: RegExpExecArray | null;
  while ((match = tokenRe.exec(cleaned)) !== null) {
    if (match.index > lastIndex) {
      runs.push({ text: cleaned.slice(lastIndex, match.index) });
    }
    const tok = match[0];
    if (tok.startsWith("**") && tok.endsWith("**")) {
      runs.push({ text: tok.slice(2, -2), bold: true });
    } else if (tok.startsWith("`") && tok.endsWith("`")) {
      runs.push({ text: tok.slice(1, -1), code: true });
    } else if (tok.startsWith("*") && tok.endsWith("*")) {
      runs.push({ text: tok.slice(1, -1), italic: true });
    } else {
      runs.push({ text: tok });
    }
    lastIndex = match.index + tok.length;
  }
  if (lastIndex < cleaned.length) {
    runs.push({ text: cleaned.slice(lastIndex) });
  }
  return runs.length > 0 ? runs : [{ text: "" }];
}

function buildDocxRunsXml(text: string, baseBold = false, colorHex?: string): string {
  return parseInlineMarkdownRuns(text)
    .map(run => {
      const rPrParts: string[] = [];
      if (baseBold || run.bold) rPrParts.push("<w:b/>");
      if (run.italic) rPrParts.push("<w:i/>");
      if (run.code) rPrParts.push('<w:rFonts w:ascii="Consolas" w:hAnsi="Consolas"/>');
      if (colorHex) rPrParts.push(`<w:color w:val="${colorHex}"/>`);
      const rPr = rPrParts.length > 0 ? `<w:rPr>${rPrParts.join("")}</w:rPr>` : "";
      return `<w:r>${rPr}<w:t xml:space="preserve">${escapeXml(run.text)}</w:t></w:r>`;
    })
    .join("");
}

function buildDocxParagraph(text: string, styleId?: string, opts?: { bold?: boolean; colorHex?: string; bullet?: boolean }): string {
  const pPrParts: string[] = [];
  if (styleId) pPrParts.push(`<w:pStyle w:val="${styleId}"/>`);
  if (opts?.bullet) {
    pPrParts.push('<w:ind w:left="420" w:hanging="220"/>');
  }
  const pPr = pPrParts.length > 0 ? `<w:pPr>${pPrParts.join("")}</w:pPr>` : "";
  const prefix = opts?.bullet ? '<w:r><w:t xml:space="preserve">•  </w:t></w:r>' : "";
  return `<w:p>${pPr}${prefix}${buildDocxRunsXml(text, Boolean(opts?.bold), opts?.colorHex)}</w:p>`;
}

function buildDocxTable(headers: string[], rows: string[][], accentHex: string): string {
  const colCount = Math.max(1, headers.length);
  const colWidthTwips = Math.max(1200, Math.floor(9360 / colCount));
  const gridCols = Array.from({ length: colCount }, () => `<w:gridCol w:w="${colWidthTwips}"/>`).join("");

  const renderCell = (text: string, isHeader: boolean) => {
    const shd = isHeader
      ? `<w:shd w:val="clear" w:color="auto" w:fill="${accentHex}"/>`
      : `<w:shd w:val="clear" w:color="auto" w:fill="FFFFFF"/>`;
    return `<w:tc><w:tcPr><w:tcW w:w="${colWidthTwips}" w:type="dxa"/>${shd}<w:tcMar><w:top w:w="90" w:type="dxa"/><w:bottom w:w="90" w:type="dxa"/><w:left w:w="120" w:type="dxa"/><w:right w:w="120" w:type="dxa"/></w:tcMar></w:tcPr>${buildDocxParagraph(text, undefined, { bold: isHeader, colorHex: isHeader ? "FFFFFF" : "111827" })}</w:tc>`;
  };

  const headerRow = `<w:tr><w:trPr><w:tblHeader/></w:trPr>${headers.map(h => renderCell(h, true)).join("")}</w:tr>`;
  const bodyRows = rows
    .map(row => `<w:tr>${headers.map((_, idx) => renderCell(row[idx] || "", false)).join("")}</w:tr>`)
    .join("");

  return `<w:tbl>
    <w:tblPr>
      <w:tblW w:w="9360" w:type="dxa"/>
      <w:tblBorders>
        <w:top w:val="single" w:sz="4" w:space="0" w:color="CBD5E1"/>
        <w:bottom w:val="single" w:sz="4" w:space="0" w:color="CBD5E1"/>
        <w:insideH w:val="single" w:sz="4" w:space="0" w:color="E2E8F0"/>
        <w:left w:val="none"/><w:right w:val="none"/><w:insideV w:val="none"/>
      </w:tblBorders>
    </w:tblPr>
    <w:tblGrid>${gridCols}</w:tblGrid>
    ${headerRow}
    ${bodyRows}
  </w:tbl>`;
}

/**
 * Pure-Node OOXML WordprocessingML (.docx) generator using Node's built-in zlib via `buildZipArchive`.
 * Opens cleanly in Microsoft Word, Apple Pages, LibreOffice Writer, and Google Docs.
 */
export function buildDocumentDocxBuffer(opts: {
  title: string;
  subtitle?: string;
  templateKind: DocumentTemplateKind;
  markdown: string;
  sources?: GroundingSource[];
  style?: ReportStyle;
  visualThemeId?: string;
  brandKit?: BrandKit;
}): Buffer {
  const style = normalizeReportStyle(opts.style);
  const theme = resolveVisualTheme(opts.visualThemeId, style);
  const cleanKit = sanitizeBrandKit(opts.brandKit);
  const accentHex = cleanHex6(cleanKit?.enabled ? cleanKit.primaryHex : theme.accentHex, "1D4ED8");
  const inkHex = cleanHex6(theme.inkHex, "111827");
  const mutedHex = cleanHex6(theme.mutedInkHex, "64748B");

  const bodyBlocks: string[] = [];
  const templateLabel = documentTemplateLabel(opts.templateKind);
  const dateLabel = getCurrentDateContext().fullDate;

  bodyBlocks.push(buildDocxParagraph(`${templateLabel.toUpperCase()}  ·  ${dateLabel}`, "Subtitle", { colorHex: accentHex, bold: true }));
  bodyBlocks.push(buildDocxParagraph(opts.title, "Title", { colorHex: inkHex, bold: true }));
  if (opts.subtitle?.trim()) {
    bodyBlocks.push(buildDocxParagraph(opts.subtitle.trim(), "Subtitle", { colorHex: mutedHex }));
  }

  const lines = opts.markdown.replace(/\r\n/g, "\n").split("\n");
  let i = 0;
  let inCodeBlock = false;
  let codeLines: string[] = [];

  while (i < lines.length) {
    const line = lines[i];
    const trimmed = line.trim();

    if (trimmed.startsWith("```")) {
      if (inCodeBlock) {
        if (codeLines.length > 0) {
          bodyBlocks.push(buildDocxParagraph(codeLines.join("\n"), "Quote", { colorHex: "334155" }));
        }
        codeLines = [];
        inCodeBlock = false;
      } else {
        inCodeBlock = true;
      }
      i++;
      continue;
    }
    if (inCodeBlock) {
      codeLines.push(line);
      i++;
      continue;
    }

    if (!trimmed || /^---+$/.test(trimmed)) {
      i++;
      continue;
    }

    // Markdown table block
    if (trimmed.includes("|") && i + 1 < lines.length && /^\s*\|?\s*:?-{2,}:?\s*(\|\s*:?-{2,}:?\s*)+\|?\s*$/.test(lines[i + 1])) {
      const splitCells = (raw: string) =>
        raw.trim().replace(/^\|/, "").replace(/\|$/, "").split("|").map(s => s.trim());
      const headers = splitCells(trimmed).filter(Boolean);
      const rows: string[][] = [];
      i += 2;
      while (i < lines.length && lines[i].includes("|") && lines[i].trim().length > 2) {
        const vals = splitCells(lines[i]);
        if (vals.some(Boolean)) rows.push(headers.map((_, idx) => vals[idx] || ""));
        i++;
      }
      if (headers.length >= 2) {
        bodyBlocks.push(buildDocxTable(headers, rows, accentHex));
        continue;
      }
    }

    const h1 = trimmed.match(/^#\s+(.+)$/);
    if (h1) {
      // Skip duplicate document title if it repeats opts.title verbatim
      if (h1[1].trim().toLowerCase() !== opts.title.trim().toLowerCase()) {
        bodyBlocks.push(buildDocxParagraph(h1[1].trim(), "Heading1", { colorHex: accentHex, bold: true }));
      }
      i++;
      continue;
    }
    const h2 = trimmed.match(/^##\s+(.+)$/);
    if (h2) {
      bodyBlocks.push(buildDocxParagraph(h2[1].trim(), "Heading2", { colorHex: accentHex, bold: true }));
      i++;
      continue;
    }
    const h3 = trimmed.match(/^#{3,6}\s+(.+)$/);
    if (h3) {
      bodyBlocks.push(buildDocxParagraph(h3[1].trim(), "Heading3", { colorHex: inkHex, bold: true }));
      i++;
      continue;
    }
    const quote = trimmed.match(/^>\s*(.+)$/);
    if (quote) {
      bodyBlocks.push(buildDocxParagraph(quote[1].trim(), "Quote", { colorHex: mutedHex }));
      i++;
      continue;
    }
    const bullet = trimmed.match(/^[-*•]\s+(.+)$/);
    if (bullet) {
      bodyBlocks.push(buildDocxParagraph(bullet[1].trim(), "Normal", { bullet: true }));
      i++;
      continue;
    }
    const numbered = trimmed.match(/^(\d+\.)\s+(.+)$/);
    if (numbered) {
      bodyBlocks.push(buildDocxParagraph(`${numbered[1]} ${numbered[2].trim()}`, "Normal"));
      i++;
      continue;
    }

    // Collect contiguous paragraph lines
    const paraParts = [trimmed];
    i++;
    while (
      i < lines.length
      && lines[i].trim()
      && !/^(#{1,6}\s+|[-*•]\s+|\d+\.\s+|>\s*|```|---+$)/.test(lines[i].trim())
      && !(lines[i].includes("|") && i + 1 < lines.length && /^\s*\|?\s*:?-{2,}:?/.test(lines[i + 1]))
    ) {
      paraParts.push(lines[i].trim());
      i++;
    }
    bodyBlocks.push(buildDocxParagraph(paraParts.join(" "), "Normal"));
  }

  const sources = (opts.sources || []).slice(0, 25);
  if (sources.length > 0) {
    bodyBlocks.push(buildDocxParagraph("Verified References", "Heading2", { colorHex: accentHex, bold: true }));
    sources.forEach((s, idx) => {
      const label = s.title ? `${s.title} — ${s.uri}` : s.uri;
      bodyBlocks.push(buildDocxParagraph(`${idx + 1}. ${label}`, "Normal", { colorHex: mutedHex }));
    });
  }

  const documentXml = `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
  <w:body>
    ${bodyBlocks.join("\n    ")}
    <w:sectPr>
      <w:pgSz w:w="12240" w:h="15840"/>
      <w:pgMar w:top="1440" w:right="1440" w:bottom="1440" w:left="1440" w:header="720" w:footer="720" w:gutter="0"/>
    </w:sectPr>
  </w:body>
</w:document>`;

  const stylesXml = `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<w:styles xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
  <w:style w:type="paragraph" w:default="1" w:styleId="Normal">
    <w:name w:val="Normal"/>
    <w:pPr><w:spacing w:after="140" w:line="276" w:lineRule="auto"/></w:pPr>
    <w:rPr><w:rFonts w:ascii="Calibri" w:hAnsi="Calibri"/><w:color w:val="${inkHex}"/><w:sz w:val="22"/></w:rPr>
  </w:style>
  <w:style w:type="paragraph" w:styleId="Title">
    <w:name w:val="Title"/>
    <w:pPr><w:spacing w:before="80" w:after="120"/></w:pPr>
    <w:rPr><w:b/><w:color w:val="${inkHex}"/><w:sz w:val="44"/></w:rPr>
  </w:style>
  <w:style w:type="paragraph" w:styleId="Subtitle">
    <w:name w:val="Subtitle"/>
    <w:pPr><w:spacing w:after="180"/></w:pPr>
    <w:rPr><w:color w:val="${mutedHex}"/><w:sz w:val="22"/></w:rPr>
  </w:style>
  <w:style w:type="paragraph" w:styleId="Heading1">
    <w:name w:val="heading 1"/>
    <w:pPr><w:keepNext/><w:spacing w:before="280" w:after="120"/></w:pPr>
    <w:rPr><w:b/><w:color w:val="${accentHex}"/><w:sz w:val="32"/></w:rPr>
  </w:style>
  <w:style w:type="paragraph" w:styleId="Heading2">
    <w:name w:val="heading 2"/>
    <w:pPr><w:keepNext/><w:spacing w:before="240" w:after="100"/></w:pPr>
    <w:rPr><w:b/><w:color w:val="${accentHex}"/><w:sz w:val="28"/></w:rPr>
  </w:style>
  <w:style w:type="paragraph" w:styleId="Heading3">
    <w:name w:val="heading 3"/>
    <w:pPr><w:keepNext/><w:spacing w:before="180" w:after="80"/></w:pPr>
    <w:rPr><w:b/><w:color w:val="${inkHex}"/><w:sz w:val="24"/></w:rPr>
  </w:style>
  <w:style w:type="paragraph" w:styleId="Quote">
    <w:name w:val="Quote"/>
    <w:pPr>
      <w:pBdr><w:left w:val="single" w:sz="18" w:space="12" w:color="${accentHex}"/></w:pBdr>
      <w:ind w:left="360"/>
      <w:spacing w:before="100" w:after="140"/>
    </w:pPr>
    <w:rPr><w:i/><w:color w:val="${mutedHex}"/><w:sz w:val="21"/></w:rPr>
  </w:style>
</w:styles>`;

  const contentTypesXml = `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
  <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
  <Default Extension="xml" ContentType="application/xml"/>
  <Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>
  <Override PartName="/word/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml"/>
</Types>`;

  const rootRelsXml = `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>
</Relationships>`;

  const docRelsXml = `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>
</Relationships>`;

  return buildZipArchive([
    { name: "[Content_Types].xml", data: contentTypesXml },
    { name: "_rels/.rels", data: rootRelsXml },
    { name: "word/_rels/document.xml.rels", data: docRelsXml },
    { name: "word/styles.xml", data: stylesXml },
    { name: "word/document.xml", data: documentXml },
  ]);
}

function renderInlineMarkdownToHtml(raw: string): string {
  const escaped = escapeHtml(raw);
  return escaped
    .replace(/\[([^\]]+)\]\((https?:\/\/[^)\s&]+)\)/g, '<a href="$2" target="_blank" rel="noopener noreferrer">$1</a>')
    .replace(/\*\*([^*]+)\*\*/g, "<strong>$1</strong>")
    .replace(/`([^`]+)`/g, "<code>$1</code>")
    .replace(/\*([^*]+)\*/g, "<em>$1</em>");
}

function renderMarkdownBodyToHtml(markdown: string, titleToSkip?: string): string {
  const lines = markdown.replace(/\r\n/g, "\n").split("\n");
  const html: string[] = [];
  let i = 0;
  let inList = false;
  let inCode = false;
  let codeBuf: string[] = [];

  const closeList = () => {
    if (inList) {
      html.push("</ul>");
      inList = false;
    }
  };

  while (i < lines.length) {
    const line = lines[i];
    const trimmed = line.trim();

    if (trimmed.startsWith("```")) {
      closeList();
      if (inCode) {
        html.push(`<pre><code>${escapeHtml(codeBuf.join("\n"))}</code></pre>`);
        codeBuf = [];
        inCode = false;
      } else {
        inCode = true;
      }
      i++;
      continue;
    }
    if (inCode) {
      codeBuf.push(line);
      i++;
      continue;
    }
    if (!trimmed) {
      closeList();
      i++;
      continue;
    }
    if (/^---+$/.test(trimmed)) {
      closeList();
      html.push("<hr/>");
      i++;
      continue;
    }

    // Markdown table
    if (trimmed.includes("|") && i + 1 < lines.length && /^\s*\|?\s*:?-{2,}:?\s*(\|\s*:?-{2,}:?\s*)+\|?\s*$/.test(lines[i + 1])) {
      closeList();
      const splitCells = (raw: string) =>
        raw.trim().replace(/^\|/, "").replace(/\|$/, "").split("|").map(s => s.trim());
      const headers = splitCells(trimmed).filter(Boolean);
      const rows: string[][] = [];
      i += 2;
      while (i < lines.length && lines[i].includes("|") && lines[i].trim().length > 2) {
        const vals = splitCells(lines[i]);
        if (vals.some(Boolean)) rows.push(headers.map((_, idx) => vals[idx] || ""));
        i++;
      }
      if (headers.length >= 2) {
        html.push(
          `<table><thead><tr>${headers.map(h => `<th>${renderInlineMarkdownToHtml(h)}</th>`).join("")}</tr></thead><tbody>${rows.map(r => `<tr>${r.map(c => `<td>${renderInlineMarkdownToHtml(c)}</td>`).join("")}</tr>`).join("")}</tbody></table>`,
        );
        continue;
      }
    }

    const h1 = trimmed.match(/^#\s+(.+)$/);
    if (h1) {
      closeList();
      if (!titleToSkip || h1[1].trim().toLowerCase() !== titleToSkip.trim().toLowerCase()) {
        html.push(`<h1>${renderInlineMarkdownToHtml(h1[1].trim())}</h1>`);
      }
      i++;
      continue;
    }
    const h2 = trimmed.match(/^##\s+(.+)$/);
    if (h2) {
      closeList();
      html.push(`<h2>${renderInlineMarkdownToHtml(h2[1].trim())}</h2>`);
      i++;
      continue;
    }
    const h3 = trimmed.match(/^#{3,6}\s+(.+)$/);
    if (h3) {
      closeList();
      html.push(`<h3>${renderInlineMarkdownToHtml(h3[1].trim())}</h3>`);
      i++;
      continue;
    }
    const quote = trimmed.match(/^>\s*(.+)$/);
    if (quote) {
      closeList();
      html.push(`<blockquote>${renderInlineMarkdownToHtml(quote[1].trim())}</blockquote>`);
      i++;
      continue;
    }
    const bullet = trimmed.match(/^[-*•]\s+(.+)$/);
    if (bullet) {
      if (!inList) {
        html.push("<ul>");
        inList = true;
      }
      html.push(`<li>${renderInlineMarkdownToHtml(bullet[1].trim())}</li>`);
      i++;
      continue;
    }

    closeList();
    const para = [trimmed];
    i++;
    while (
      i < lines.length
      && lines[i].trim()
      && !/^(#{1,6}\s+|[-*•]\s+|>\s*|```|---+$)/.test(lines[i].trim())
      && !(lines[i].includes("|") && i + 1 < lines.length && /^\s*\|?\s*:?-{2,}:?/.test(lines[i + 1]))
    ) {
      para.push(lines[i].trim());
      i++;
    }
    html.push(`<p>${renderInlineMarkdownToHtml(para.join(" "))}</p>`);
  }
  closeList();
  return html.join("\n");
}

/**
 * Renders a zero-JS, print-ready standalone HTML document safe for `script-src 'none'` CSP
 * and direct Google Drive HTML-to-Google-Doc import.
 */
export function renderDocumentStandaloneHtml(opts: {
  title: string;
  subtitle?: string;
  templateKind: DocumentTemplateKind;
  markdown: string;
  sources?: GroundingSource[];
  style?: ReportStyle;
  visualThemeId?: string;
  brandKit?: BrandKit;
  googleDocUrl?: string;
}): string {
  const style = normalizeReportStyle(opts.style);
  const theme = resolveVisualTheme(opts.visualThemeId, style);
  const cleanKit = sanitizeBrandKit(opts.brandKit);
  const accentHex = cleanKit?.enabled ? cleanKit.primaryHex : theme.accentHex;
  const templateLabel = documentTemplateLabel(opts.templateKind);
  const words = countWords(opts.markdown);
  const safeGoogleUrl = opts.googleDocUrl && /^https?:\/\//i.test(opts.googleDocUrl.trim())
    ? opts.googleDocUrl.trim()
    : "";

  const sourcesHtml = (opts.sources || []).length > 0
    ? `<section class="sources"><h2>Verified References</h2><ol>${(opts.sources || [])
        .slice(0, 25)
        .map(s => {
          const uri = String(s.uri || "").trim();
          const title = escapeHtml(s.title || uri);
          if (/^https?:\/\//i.test(uri)) {
            return `<li><a href="${escapeHtml(uri)}" target="_blank" rel="noopener noreferrer">${title}</a></li>`;
          }
          return `<li>${title} (${escapeHtml(uri)})</li>`;
        })
        .join("")}</ol></section>`
    : "";

  return `<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8" />
<meta name="viewport" content="width=device-width,initial-scale=1" />
<title>${escapeHtml(opts.title)} — ${escapeHtml(templateLabel)}</title>
<style>
  :root {
    --bg: #FAF9F6;
    --page: #FFFFFF;
    --ink: #111827;
    --muted: #4B5563;
    --accent: ${escapeHtml(accentHex)};
    --border: rgba(148,163,184,0.28);
  }
  @media (prefers-color-scheme: dark) {
    :root { --bg: #0B1120; --page: #111827; --ink: #F3F4F6; --muted: #9CA3AF; --border: rgba(148,163,184,0.22); }
  }
  body { margin: 0; padding: 28px 16px 56px; background: var(--bg); color: var(--ink); font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", Georgia, serif; line-height: 1.65; }
  article { max-width: 780px; margin: 0 auto; background: var(--page); border: 1px solid var(--border); border-radius: 14px; padding: 40px 44px; box-shadow: 0 8px 30px rgba(15,23,42,0.06); }
  .eyebrow { display: flex; flex-wrap: wrap; justify-content: space-between; align-items: center; gap: 8px; margin-bottom: 14px; }
  .pill { display: inline-block; font-family: -apple-system, BlinkMacSystemFont, Inter, sans-serif; font-size: 0.72rem; font-weight: 800; letter-spacing: 0.08em; text-transform: uppercase; padding: 4px 10px; border-radius: 999px; background: rgba(29,78,216,0.1); color: var(--accent); }
  .meta { font-family: -apple-system, BlinkMacSystemFont, Inter, sans-serif; font-size: 0.82rem; color: var(--muted); }
  h1.doc-title { margin: 0 0 8px; font-size: 1.9rem; line-height: 1.2; letter-spacing: -0.02em; }
  p.doc-sub { margin: 0 0 22px; color: var(--muted); font-size: 1.02rem; }
  h1, h2, h3 { font-family: -apple-system, BlinkMacSystemFont, "SF Pro Display", Inter, sans-serif; color: var(--ink); }
  h2 { margin-top: 28px; padding-bottom: 6px; border-bottom: 2px solid var(--accent); font-size: 1.18rem; color: var(--accent); }
  h3 { margin-top: 20px; font-size: 1.02rem; }
  blockquote { margin: 16px 0; padding: 10px 16px; border-left: 4px solid var(--accent); background: rgba(148,163,184,0.08); color: var(--muted); border-radius: 0 8px 8px 0; }
  table { width: 100%; border-collapse: collapse; margin: 18px 0; font-family: -apple-system, BlinkMacSystemFont, Inter, sans-serif; font-size: 0.88rem; }
  th { background: var(--accent); color: #FFFFFF; text-align: left; padding: 9px 11px; }
  td { padding: 8px 11px; border-bottom: 1px solid var(--border); }
  code { font-family: ui-monospace, SFMono-Regular, Menlo, monospace; font-size: 0.88em; background: rgba(148,163,184,0.16); padding: 1px 5px; border-radius: 4px; }
  pre { background: rgba(15,23,42,0.06); padding: 14px; border-radius: 8px; overflow-x: auto; }
  a { color: var(--accent); }
  .doc-ext { display: inline-block; margin-top: 4px; font-family: -apple-system, Inter, sans-serif; font-size: 0.82rem; font-weight: 600; text-decoration: none; }
  .sources { margin-top: 32px; padding-top: 16px; border-top: 1px solid var(--border); font-size: 0.9rem; }
  @media (max-width: 640px) { article { padding: 24px 20px; } }
  @media print { body { background: #FFFFFF; padding: 0; } article { border: none; box-shadow: none; padding: 0; max-width: 100%; } .doc-ext { display: none; } }
</style>
</head>
<body>
<article>
  <div class="eyebrow">
    <span class="pill">${escapeHtml(templateLabel)}</span>
    <span class="meta">${words} words · ${escapeHtml(getCurrentDateContext().fullDate)}</span>
  </div>
  <h1 class="doc-title">${escapeHtml(opts.title)}</h1>
  ${opts.subtitle ? `<p class="doc-sub">${escapeHtml(opts.subtitle)}</p>` : ""}
  ${safeGoogleUrl ? `<a class="doc-ext" href="${escapeHtml(safeGoogleUrl)}" target="_blank" rel="noopener noreferrer">Open in Google Docs ↗</a>` : ""}
  <main>
    ${renderMarkdownBodyToHtml(opts.markdown, opts.title)}
  </main>
  ${sourcesHtml}
</article>
</body>
</html>`;
}

function buildFallbackTemplateMarkdown(
  report: WhitePaperReport,
  templateKind: DocumentTemplateKind,
  instructions?: string,
): string {
  const tmpl = DOCUMENT_TEMPLATES[templateKind];
  if (templateKind === "whitepaper_export" || tmpl.requiredSections.length === 0) {
    return report.markdown || `# ${report.title}\n\n${report.abstract || ""}`;
  }
  const sourceBullets = (report.userSources || [])
    .slice(0, 6)
    .map(s => `- **${s.title}:** ${s.summary || s.extractedExcerpt.slice(0, 180)}`)
    .join("\n");
  const excerpt = (report.abstract || report.markdown || "").slice(0, 2200).trim();
  const sections = tmpl.requiredSections.map((heading, idx) => {
    if (idx === 0) {
      return `## ${heading}\n\n${report.abstract || report.title}${instructions ? `\n\n> Focus: ${instructions}` : ""}`;
    }
    if (idx === 1 && sourceBullets) {
      return `## ${heading}\n\n${sourceBullets}`;
    }
    if (idx === 2) {
      return `## ${heading}\n\n${excerpt}`;
    }
    return `## ${heading}\n\n- Grounded follow-up points synthesized from **${report.title}**.`;
  });
  return sections.join("\n\n");
}

async function draftTemplateDocumentWithGemini(opts: {
  report: WhitePaperReport;
  templateKind: DocumentTemplateKind;
  style: ReportStyle;
  instructions?: string;
}): Promise<{ title: string; subtitle: string; markdown: string }> {
  const { report, templateKind, style, instructions } = opts;
  const tmpl = DOCUMENT_TEMPLATES[templateKind];
  if (templateKind === "whitepaper_export") {
    return {
      title: report.title || report.query || "Publication Document",
      subtitle: report.subtitle || report.abstract?.slice(0, 160) || "",
      markdown: report.markdown || report.abstract || report.title,
    };
  }

  const ai = createGenAIClient();
  const dateCtx = getCurrentDateContext();
  const userSourcesBlock = (report.userSources || [])
    .slice(0, 8)
    .map((s, idx) => `[Source ${idx + 1}: ${s.title}]\n${s.summary}\n${s.extractedExcerpt.slice(0, 1600)}`)
    .join("\n\n");

  const prompt = [
    `You are an executive technical writer and domain editor (${dateCtx.fullDate}).`,
    `Transform the grounded project research below into a crisp, publication-grade **${tmpl.title}** (${tmpl.targetWords}).`,
    `Editorial style: ${style}.`,
    instructions ? `Specific user direction: "${instructions}"` : "",
    "",
    "REQUIRED SECTION STRUCTURE (use exact `## Heading` sections in order):",
    ...tmpl.requiredSections.map((sec, i) => `${i + 1}. ## ${sec}`),
    "",
    "RULES:",
    "- Every claim, number, owner, and finding MUST be grounded strictly in the provided project content and attached sources.",
    "- Include at least one concise Markdown table where structured comparison, metrics, milestones, or action ownership fits naturally.",
    "- Keep prose tight, crisp, and actionable — zero generic filler.",
    "- Output ONLY valid JSON: `{ \"title\": \"...\", \"subtitle\": \"...\", \"markdown\": \"## ...\" }`",
    "",
    `PROJECT TITLE: ${report.title}`,
    report.abstract ? `EXECUTIVE ABSTRACT: ${report.abstract}` : "",
    "",
    "PROJECT RESEARCH CONTENT:",
    (report.markdown || "").slice(0, 22_000),
    userSourcesBlock ? `\nATTACHED PROJECT SOURCES:\n${userSourcesBlock}` : "",
  ].filter(Boolean).join("\n");

  for (const model of [DOC_AUTHOR_MODEL, DOC_FALLBACK_MODEL]) {
    try {
      const resp = await ai.models.generateContent({
        model,
        contents: prompt,
        config: {
          responseMimeType: "application/json",
          thinkingConfig: {
            thinkingLevel: model === DOC_FALLBACK_MODEL ? ThinkingLevel.LOW : ThinkingLevel.MEDIUM,
          },
          maxOutputTokens: 16_384,
        },
      });
      const text = resp.text?.trim() || "";
      const jsonStr = text.replace(/^```(?:json)?\s*/i, "").replace(/```$/i, "").trim();
      if (!jsonStr) continue;
      const parsed = JSON.parse(jsonStr);
      const md = String(parsed?.markdown || "").trim();
      if (md.length >= 120) {
        return {
          title: String(parsed?.title || `${report.title} — ${tmpl.shortLabel}`).trim().slice(0, 128),
          subtitle: String(parsed?.subtitle || tmpl.description).trim().slice(0, 200),
          markdown: md,
        };
      }
    } catch (err: any) {
      console.warn(`[document-studio] Draft model ${model} failed:`, err?.message || err);
    }
  }

  return {
    title: `${report.title} — ${tmpl.shortLabel}`.slice(0, 128),
    subtitle: tmpl.description,
    markdown: buildFallbackTemplateMarkdown(report, templateKind, instructions),
  };
}

export function getDocumentVariant(report: WhitePaperReport, variantId?: string): GoogleDocVariant | undefined {
  const variants = Array.isArray(report.googleDocVariants) ? report.googleDocVariants : [];
  if (variants.length > 0) {
    if (variantId) {
      const found = variants.find(v => v.id === variantId || v.docId === variantId);
      if (found) return found;
    }
    return variants[variants.length - 1];
  }
  if (report.googleDocUrl?.trim()) {
    const theme = resolveVisualTheme(report.googleDocThemeId, report.style);
    return {
      id: report.googleDocId || "doc-legacy",
      docId: report.googleDocId || "",
      docUrl: report.googleDocUrl,
      folderUrl: report.googleDriveFolderUrl,
      title: report.title,
      style: report.style,
      visualThemeId: theme.id,
      visualThemeName: theme.name,
      templateKind: "whitepaper_export",
      syncedToGoogleDocs: true,
      createdAt: report.exportedToDriveAt || report.updatedAt,
    };
  }
  return undefined;
}

function buildNextDocumentVariants(
  report: WhitePaperReport,
  next: GoogleDocVariant,
  replaceVariantId?: string,
): GoogleDocVariant[] {
  const existing: GoogleDocVariant[] = Array.isArray(report.googleDocVariants) && report.googleDocVariants.length > 0
    ? [...report.googleDocVariants]
    : report.googleDocUrl?.trim()
      ? [
          {
            id: report.googleDocId || "doc-legacy",
            docId: report.googleDocId || "",
            docUrl: report.googleDocUrl,
            folderUrl: report.googleDriveFolderUrl,
            title: report.title,
            style: report.style,
            visualThemeId: report.googleDocThemeId || resolveVisualTheme(undefined, report.style).id,
            visualThemeName: resolveVisualTheme(report.googleDocThemeId, report.style).name,
            templateKind: "whitepaper_export",
            syncedToGoogleDocs: true,
            createdAt: report.exportedToDriveAt || report.updatedAt,
          },
        ]
      : [];

  if (replaceVariantId) {
    const idx = existing.findIndex(v => v.id === replaceVariantId || v.docId === replaceVariantId);
    if (idx >= 0) {
      existing[idx] = next;
      return existing.slice(-MAX_GOOGLE_DOC_VARIANTS);
    }
  }
  const deduped = existing.filter(v => v.id !== next.id);
  deduped.push(next);
  return deduped.slice(-MAX_GOOGLE_DOC_VARIANTS);
}

/**
 * Generates a purpose-built native Document variant (.docx, Markdown, print-ready HTML) with ZERO
 * Google OAuth required, optionally syncing straight to Google Docs when `googleAccessToken` is present.
 */
export async function createNativeDocumentVariant(opts: {
  store: DataStore;
  userId: string;
  reportId: string;
  templateKind?: DocumentTemplateKind;
  style?: ReportStyle;
  visualTheme?: string;
  instructions?: string;
  googleAccessToken?: string;
}): Promise<{
  report: WhitePaperReport;
  variant: GoogleDocVariant;
  googleDocId: string;
  googleDocUrl: string;
  googleDriveFolderUrl?: string;
  visualThemeId: string;
  visualThemeName: string;
}> {
  const { store, userId, reportId } = opts;
  const report = await store.getWhitePaperReport(userId, reportId);
  if (!report) throw new Error("Research report not found");

  const templateKind = normalizeDocumentTemplateKind(opts.templateKind || "executive_memo");
  const chosenStyle = normalizeReportStyle(opts.style || report.style);
  const explicitThemeId = normalizeVisualThemeId(opts.visualTheme);
  const explicitTheme = getVisualThemeById(explicitThemeId);
  const prefs = await store.getPreferences(userId).catch(() => null);
  const visualThemeId =
    chosenStyle === "tufte" && explicitTheme && explicitTheme.baseStyle !== "tufte"
      ? "tufte_evidence"
      : explicitThemeId
        || normalizeVisualThemeId(prefs?.defaultDocThemeId)
        || resolveVisualTheme(undefined, chosenStyle).id;
  const theme = resolveVisualTheme(visualThemeId, chosenStyle);

  const drafted = await draftTemplateDocumentWithGemini({
    report,
    templateKind,
    style: chosenStyle,
    instructions: opts.instructions?.trim().slice(0, 1200) || undefined,
  });

  const variantId = `doc_${crypto.randomBytes(4).toString("hex")}`;
  const markdownAssetId = `doc-${variantId}-md`;
  const htmlAssetId = `doc-${variantId}-html`;
  const docxAssetId = `doc-${variantId}-docx`;
  const wordCount = countWords(drafted.markdown);

  let docId = "";
  let docUrl = "";
  let folderUrl: string | undefined = report.googleDriveFolderUrl;
  let syncedToGoogleDocs = false;

  const html = renderDocumentStandaloneHtml({
    title: drafted.title,
    subtitle: drafted.subtitle,
    templateKind,
    markdown: drafted.markdown,
    sources: report.sources,
    style: chosenStyle,
    visualThemeId: theme.id,
    brandKit: prefs?.brandKit,
  });
  const docxBuffer = buildDocumentDocxBuffer({
    title: drafted.title,
    subtitle: drafted.subtitle,
    templateKind,
    markdown: drafted.markdown,
    sources: report.sources,
    style: chosenStyle,
    visualThemeId: theme.id,
    brandKit: prefs?.brandKit,
  });

  const token = opts.googleAccessToken && opts.googleAccessToken !== "sandbox"
    ? opts.googleAccessToken
    : undefined;
  if (token) {
    try {
      const rootFolder = await gdriveEnsureFolder(token, "Meeker Documents");
      folderUrl = rootFolder.webViewLink;
      const imported = await gdriveImportHtmlAsGoogleDoc(token, {
        title: drafted.title,
        html,
        folderId: rootFolder.id,
      });
      docId = imported.id;
      docUrl = imported.webViewLink;
      syncedToGoogleDocs = true;
    } catch (syncErr: any) {
      console.warn("[document-studio] Optional Google Docs sync skipped (native document preserved):", syncErr?.message || syncErr);
    }
  }

  await Promise.all([
    store.saveWhitePaperAssetBlob(userId, reportId, {
      assetId: markdownAssetId,
      fileName: `${variantId}.md`,
      mimeType: "text/markdown; charset=utf-8",
      data: Buffer.from(drafted.markdown, "utf8"),
    }),
    store.saveWhitePaperAssetBlob(userId, reportId, {
      assetId: htmlAssetId,
      fileName: `${variantId}.html`,
      mimeType: "text/html; charset=utf-8",
      data: Buffer.from(html, "utf8"),
    }),
    store.saveWhitePaperAssetBlob(userId, reportId, {
      assetId: docxAssetId,
      fileName: `${variantId}.docx`,
      mimeType: "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
      data: docxBuffer,
    }),
  ]);

  const latestReport = (await store.getWhitePaperReport(userId, reportId).catch(() => null)) || report;
  const now = new Date().toISOString();
  const variant: GoogleDocVariant = {
    id: variantId,
    docId,
    docUrl,
    folderUrl,
    title: drafted.title,
    style: chosenStyle,
    visualThemeId: theme.id,
    visualThemeName: theme.name,
    templateKind,
    markdownAssetId,
    htmlAssetId,
    docxAssetId,
    wordCount,
    syncedToGoogleDocs,
    createdAt: now,
  };
  let nextVariants: GoogleDocVariant[] = [];
  const updatedReport = (await store.updateWhitePaperReport(userId, reportId, latest => {
    nextVariants = buildNextDocumentVariants(latest, variant);
    return {
      ...latest,
      googleDocId: docId || latest.googleDocId,
      googleDocUrl: docUrl || latest.googleDocUrl,
      googleDocThemeId: theme.id,
      googleDocVariants: nextVariants,
      googleDriveFolderUrl: folderUrl || latest.googleDriveFolderUrl,
      exportedToDriveAt: syncedToGoogleDocs ? now : latest.exportedToDriveAt,
      updatedAt: now,
    };
  })) || await store.upsertWhitePaperReport({
    ...latestReport,
    googleDocId: docId || latestReport.googleDocId,
    googleDocUrl: docUrl || latestReport.googleDocUrl,
    googleDocThemeId: theme.id,
    googleDocVariants: (nextVariants = buildNextDocumentVariants(latestReport, variant)),
    googleDriveFolderUrl: folderUrl || latestReport.googleDriveFolderUrl,
    exportedToDriveAt: syncedToGoogleDocs ? now : latestReport.exportedToDriveAt,
    updatedAt: now,
  });

  emitUserSyncEvent(userId, { type: "report_update", report: updatedReport });

  if (report.actionItemId) {
    const linked = await store.getActionItem(userId, report.actionItemId).catch(() => null);
    if (linked && linked.status !== "dismissed" && linked.status !== "undone") {
      const updated = await store.updateActionItem(userId, report.actionItemId, {
        ...(docUrl ? { googleDocUrl: docUrl } : {}),
        googleDocVariantCount: nextVariants.length,
      }).catch(() => null);
      if (updated) emitUserSyncEvent(userId, { type: "action_upsert", item: updated });
    }
  }

  return {
    report: updatedReport,
    variant,
    googleDocId: docId,
    googleDocUrl: docUrl,
    googleDriveFolderUrl: folderUrl,
    visualThemeId: theme.id,
    visualThemeName: theme.name,
  };
}

export async function getStoredDocumentContent(opts: {
  store: DataStore;
  userId: string;
  report: WhitePaperReport;
  variantId?: string;
  brandKit?: BrandKit;
}): Promise<{ variant: GoogleDocVariant; markdown: string; html: string } | null> {
  const variant = getDocumentVariant(opts.report, opts.variantId);
  if (!variant) return null;

  let markdown = "";
  if (variant.markdownAssetId) {
    const mdBlob = await opts.store
      .getWhitePaperAssetBlob(opts.userId, opts.report.id, variant.markdownAssetId)
      .catch(() => null);
    if (mdBlob?.data) markdown = mdBlob.data.toString("utf8");
  }
  if (!markdown.trim()) {
    markdown = opts.report.markdown || opts.report.abstract || opts.report.title;
  }

  let html = "";
  if (variant.htmlAssetId) {
    const htmlBlob = await opts.store
      .getWhitePaperAssetBlob(opts.userId, opts.report.id, variant.htmlAssetId)
      .catch(() => null);
    if (htmlBlob?.data) html = htmlBlob.data.toString("utf8");
  }
  if (!html.trim()) {
    html = renderDocumentStandaloneHtml({
      title: variant.title || opts.report.title,
      templateKind: variant.templateKind || "whitepaper_export",
      markdown,
      sources: opts.report.sources,
      style: variant.style || opts.report.style,
      visualThemeId: variant.visualThemeId,
      brandKit: opts.brandKit,
      googleDocUrl: variant.docUrl,
    });
  }

  return { variant, markdown, html };
}

export async function getStoredDocumentExport(opts: {
  store: DataStore;
  userId: string;
  report: WhitePaperReport;
  format: "docx" | "md" | "html";
  variantId?: string;
  brandKit?: BrandKit;
}): Promise<{ data: Buffer; mimeType: string; fileName: string } | null> {
  const loaded = await getStoredDocumentContent(opts);
  if (!loaded) return null;
  const slug = (loaded.variant.title || opts.report.title || "meeker-document")
    .replace(/[^A-Za-z0-9_-]+/g, "-")
    .replace(/^-+|-+$/g, "")
    .slice(0, 64) || "meeker-document";

  if (opts.format === "md") {
    return {
      data: Buffer.from(loaded.markdown, "utf8"),
      mimeType: "text/markdown; charset=utf-8",
      fileName: `${slug}.md`,
    };
  }
  if (opts.format === "html") {
    return {
      data: Buffer.from(loaded.html, "utf8"),
      mimeType: "text/html; charset=utf-8",
      fileName: `${slug}.html`,
    };
  }

  if (loaded.variant.docxAssetId) {
    const existing = await opts.store
      .getWhitePaperAssetBlob(opts.userId, opts.report.id, loaded.variant.docxAssetId)
      .catch(() => null);
    if (existing?.data && existing.data.length > 0) {
      return {
        data: existing.data,
        mimeType: "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
        fileName: `${slug}.docx`,
      };
    }
  }

  const docx = buildDocumentDocxBuffer({
    title: loaded.variant.title || opts.report.title,
    templateKind: loaded.variant.templateKind || "whitepaper_export",
    markdown: loaded.markdown,
    sources: opts.report.sources,
    style: loaded.variant.style || opts.report.style,
    visualThemeId: loaded.variant.visualThemeId,
    brandKit: opts.brandKit,
  });
  return {
    data: docx,
    mimeType: "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
    fileName: `${slug}.docx`,
  };
}

/**
 * 1-tap sync of an existing native Purpose-Built Document variant to Google Docs in Drive.
 */
export async function syncDocumentVariantToGoogleDocs(opts: {
  store: DataStore;
  userId: string;
  reportId: string;
  googleAccessToken: string;
  variantId?: string;
}): Promise<{
  report: WhitePaperReport;
  variant: GoogleDocVariant;
  googleDocId: string;
  googleDocUrl: string;
  googleDriveFolderUrl?: string;
}> {
  const { store, userId, reportId, googleAccessToken } = opts;
  const report = await store.getWhitePaperReport(userId, reportId);
  if (!report) throw new Error("Research report not found");
  const prefs = await store.getPreferences(userId).catch(() => null);
  const loaded = await getStoredDocumentContent({
    store,
    userId,
    report,
    variantId: opts.variantId,
    brandKit: prefs?.brandKit,
  });
  if (!loaded) throw new Error("Document variant not found for sync");

  const rootFolder = await gdriveEnsureFolder(googleAccessToken, "Meeker Documents");
  const imported = await gdriveImportHtmlAsGoogleDoc(googleAccessToken, {
    title: loaded.variant.title || report.title,
    html: loaded.html,
    folderId: rootFolder.id,
  });

  const latest = (await store.getWhitePaperReport(userId, reportId).catch(() => null)) || report;
  const now = new Date().toISOString();
  const updatedVariant: GoogleDocVariant = {
    ...loaded.variant,
    docId: imported.id,
    docUrl: imported.webViewLink,
    folderUrl: rootFolder.webViewLink,
    syncedToGoogleDocs: true,
  };
  let nextVariants: GoogleDocVariant[] = [];
  const updatedReport = (await store.updateWhitePaperReport(userId, reportId, cur => {
    nextVariants = buildNextDocumentVariants(cur, updatedVariant, loaded.variant.id);
    return {
      ...cur,
      googleDocId: imported.id,
      googleDocUrl: imported.webViewLink,
      googleDocThemeId: updatedVariant.visualThemeId,
      googleDocVariants: nextVariants,
      googleDriveFolderUrl: rootFolder.webViewLink,
      exportedToDriveAt: now,
      updatedAt: now,
    };
  })) || await store.upsertWhitePaperReport({
    ...latest,
    googleDocId: imported.id,
    googleDocUrl: imported.webViewLink,
    googleDocThemeId: updatedVariant.visualThemeId,
    googleDocVariants: (nextVariants = buildNextDocumentVariants(latest, updatedVariant, loaded.variant.id)),
    googleDriveFolderUrl: rootFolder.webViewLink,
    exportedToDriveAt: now,
    updatedAt: now,
  });
  emitUserSyncEvent(userId, { type: "report_update", report: updatedReport });

  if (report.actionItemId) {
    const linked = await store.getActionItem(userId, report.actionItemId).catch(() => null);
    if (linked && linked.status !== "dismissed" && linked.status !== "undone") {
      const updated = await store.updateActionItem(userId, report.actionItemId, {
        googleDocUrl: imported.webViewLink,
        googleDocVariantCount: nextVariants.length,
      }).catch(() => null);
      if (updated) emitUserSyncEvent(userId, { type: "action_upsert", item: updated });
    }
  }

  return {
    report: updatedReport,
    variant: updatedVariant,
    googleDocId: imported.id,
    googleDocUrl: imported.webViewLink,
    googleDriveFolderUrl: rootFolder.webViewLink,
  };
}

if (import.meta.url && process.argv[1] === fileURLToPath(import.meta.url)) {
  assert.equal(Object.keys(DOCUMENT_TEMPLATES).length, 6, "expected 6 purpose-built templates");
  assert.equal(normalizeDocumentTemplateKind("rfc"), "prd_rfc");
  assert.equal(normalizeDocumentTemplateKind("memo"), "executive_memo");
  assert.equal(normalizeDocumentTemplateKind("lab"), "lab_report");
  assert.equal(normalizeDocumentTemplateKind("lit_review"), "literature_review");
  assert.equal(normalizeDocumentTemplateKind("meeting"), "meeting_brief");
  assert.equal(normalizeDocumentTemplateKind("publication"), "whitepaper_export");

  const sampleMd = [
    "## Bottom Line Up Front (BLUF)",
    "Adopt **solid-state dry-electrode pilots** in Q3 to cut coat-line energy by *42%*.",
    "",
    "> Decision required by Friday to lock vendor tooling slots.",
    "",
    "## Key Evidence & Analysis",
    "| Option | Capex ($M) | Energy Savings |",
    "|---|---:|---:|",
    "| Dry Electrode | $14.2M | 42% |",
    "| Wet Slurry Upgrade | $9.8M | 11% |",
    "",
    "- Pilot line yield crossed `88.4%` in Q1 testing.",
  ].join("\n");

  const docx = buildDocumentDocxBuffer({
    title: "Q3 Battery Coating Decision Memo",
    subtitle: "Executive engineering recommendation",
    templateKind: "executive_memo",
    markdown: sampleMd,
    sources: [{ title: "DOE Pilot Report", uri: "https://energy.gov/batteries" }],
    style: "consulting",
  });
  assert.equal(docx.readUInt32LE(0), 0x04034b50, "DOCX must be a valid ZIP archive");
  const docxLatin1 = docx.toString("latin1");
  assert.ok(docxLatin1.includes("[Content_Types].xml"), "DOCX missing [Content_Types].xml");
  assert.ok(docxLatin1.includes("word/document.xml"), "DOCX missing word/document.xml");
  assert.ok(docxLatin1.includes("word/styles.xml"), "DOCX missing word/styles.xml");

  const html = renderDocumentStandaloneHtml({
    title: 'Memo <script>alert("xss")</script>',
    templateKind: "prd_rfc",
    markdown: sampleMd,
    sources: [
      { title: "Valid", uri: "https://energy.gov/batteries" },
      { title: "Bad", uri: "javascript:alert(1)" },
    ],
    style: "technical",
  });
  assert.ok(!html.includes("<script>"), "Standalone document HTML must contain zero scripts");
  assert.ok(!html.includes('href="javascript:'), "javascript: source URI must never emit href");
  assert.ok(html.includes("<table>"), "Markdown table must render as HTML table");
  assert.ok(html.includes("PRD / Technical RFC"), "Template badge must render");

  console.log(`document-studio self-check ✓ (6 templates, OOXML .docx (${docx.length} bytes), zero-JS HTML & XSS guards verified)`);
}
