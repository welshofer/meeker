// Executive Google Sheets Studio — turns any data research query, White Paper, or Research Brief
// into a structured, multi-tab native Google Sheet with Brand Kit styling, frozen headers,
// zebra banding, live Google Sheets summary formulas (=SUM / =AVERAGE / =COUNTA / =HYPERLINK),
// and auto-filing into Google Drive ("Meeker Sheets").
//
// Primary path: Google Sheets API v4 (full multi-tab styled workbook, narrow drive.file scope).
// Zero-fail fallback: Google Drive API v3 HTML-to-Spreadsheet native import when sheets.googleapis.com
// is not yet enabled on the host GCP project.
import assert from "node:assert/strict";
import { fileURLToPath } from "node:url";
import { ThinkingLevel } from "@google/genai";
import { askAgent, groundedSearcher } from "../agents/agents";
import type { ActionItemRecord, BrandKit, GroundingSource, ReportStyle, WhitePaperReport } from "../types";
import { buildResearchPrompt, splitTiers, usesOnlyProjectSources } from "../utils/server-utils";
import { registerStudioJob } from "../utils/resilience";
import { createEvent, createEventActions, emitAdkEvent } from "./adk-events";
import { pickContrastingInkHex, sanitizeBrandKit } from "./brand-kit";
import { emitDecisionTelemetry, gradeResearchSourcesWithDecisions, isDecisionsApiEnabled } from "./decisions";
import { briefSheetReportIdForItem, type DataStore } from "./firebase";
import { notifyUserJobCompletePush } from "./push-notifications";
import { normalizeReportStyle } from "./report-html";
import { emitUserSyncEvent } from "./sync-events";
import { createGenAIClient, extractUniqueGroundingSources, getCurrentDateContext, resolveGroundingSources } from "./whitepaper";
import {
  gdriveCreateFolder,
  gdriveImportHtmlAsGoogleSheet,
  gdriveMoveFileToFolder,
  gsheetsBatchUpdate,
  gsheetsCreateRichSpreadsheet,
  gsheetsPrepareInPlaceUpdate,
} from "./workspace-tools";

const SHEET_ARCHITECT_MODEL = process.env.GEMINI_WHITEPAPER_AUTHOR_MODEL || process.env.WHITEPAPER_AUTHOR_MODEL || "gemini-4-neon";
const SHEET_ARCHITECT_FALLBACK = process.env.GEMINI_MODEL || "gemini-4-hydrogen";

export type SheetColumnKind = "text" | "number" | "currency" | "percent" | "date" | "url";

export interface SheetColumnSpec {
  header: string;
  kind: SheetColumnKind;
  widthPx?: number;
  summaryOp?: "sum" | "average" | "count" | "none";
}

export interface SheetTabSpec {
  title: string;
  subtitle?: string;
  columns: SheetColumnSpec[];
  rows: Array<Array<string | number | boolean | null>>;
}

export interface WorkbookSpec {
  title: string;
  subtitle: string;
  keyTakeaways: string[];
  tabs: SheetTabSpec[];
  sources: GroundingSource[];
}

export interface FallbackSheetReportInput {
  actionItemId: string;
  query: string;
  title: string;
  abstract: string;
  markdown: string;
  sources: GroundingSource[];
  style?: ReportStyle;
}

const activeSheetJobs = new Map<string, Promise<void>>();

function hexToSheetsRgb(hex: string): { red: number; green: number; blue: number } {
  const clean = hex.replace(/^#/, "").trim();
  if (!/^[0-9a-fA-F]{6}$/.test(clean)) return { red: 0.06, green: 0.16, blue: 0.26 };
  return {
    red: parseInt(clean.slice(0, 2), 16) / 255,
    green: parseInt(clean.slice(2, 4), 16) / 255,
    blue: parseInt(clean.slice(4, 6), 16) / 255,
  };
}

function resolveSheetPalette(style: ReportStyle, brandKit?: BrandKit): {
  headerBgHex: string;
  headerFgHex: string;
  accentHex: string;
  stripeHex: string;
} {
  const cleanKit = sanitizeBrandKit(brandKit);
  if (cleanKit?.enabled) {
    const headerBgHex = cleanKit.primaryHex;
    const headerFgHex = pickContrastingInkHex(headerBgHex);
    return {
      headerBgHex,
      headerFgHex,
      accentHex: cleanKit.secondaryHex,
      stripeHex: "#F5F7FA",
    };
  }
  switch (style) {
    case "consulting":
      return { headerBgHex: "#0F2942", headerFgHex: "#FFFFFF", accentHex: "#1D4ED8", stripeHex: "#F1F5F9" };
    case "academic":
      return { headerBgHex: "#1E3A5F", headerFgHex: "#FFFFFF", accentHex: "#3B82F6", stripeHex: "#F8FAFC" };
    case "technical":
      return { headerBgHex: "#111827", headerFgHex: "#FFFFFF", accentHex: "#0284C7", stripeHex: "#F3F4F6" };
    case "minimalist":
      return { headerBgHex: "#18181B", headerFgHex: "#FFFFFF", accentHex: "#52525B", stripeHex: "#FAFAFA" };
    case "tufte":
      return { headerBgHex: "#F7F7F5", headerFgHex: "#111111", accentHex: "#A62C2B", stripeHex: "#FFFFFF" };
    case "editorial":
    default:
      return { headerBgHex: "#292524", headerFgHex: "#FFFFFF", accentHex: "#B45309", stripeHex: "#FAF7F2" };
  }
}

export function columnIndexToLetter(colIdx: number): string {
  let n = Math.max(0, Math.floor(colIdx));
  let out = "";
  while (true) {
    out = String.fromCharCode(65 + (n % 26)) + out;
    n = Math.floor(n / 26) - 1;
    if (n < 0) break;
  }
  return out;
}

function sanitizeTabTitle(raw: string, fallback: string, used: Set<string>): string {
  const cleaned = String(raw || fallback)
    .replace(/[:\\/?*[\]]/g, " ")
    .replace(/\s+/g, " ")
    .trim()
    .slice(0, 42) || fallback;
  let candidate = cleaned;
  let n = 2;
  while (used.has(candidate.toLowerCase())) {
    candidate = `${cleaned.slice(0, 38)} ${n++}`;
  }
  used.add(candidate.toLowerCase());
  return candidate;
}

function parseNumericCell(val: string | number | boolean | null | undefined, kind: SheetColumnKind): number | null {
  if (typeof val === "number" && Number.isFinite(val)) return val;
  if (typeof val !== "string") return null;
  const trimmed = val.trim();
  if (!trimmed) return null;
  if (kind === "percent") {
    const m = trimmed.match(/^(-?[\d,.]+)\s*%$/);
    if (m) {
      const n = Number(m[1].replace(/,/g, ""));
      if (Number.isFinite(n)) return n / 100;
    }
  }
  if (kind === "currency") {
    const m = trimmed.match(/^(-?)\s*\$?\s*([\d,.]+)$/);
    if (m) {
      const n = Number((m[1] || "") + m[2].replace(/,/g, ""));
      if (Number.isFinite(n)) return n;
    }
  }
  if (kind === "number") {
    const cleaned = trimmed.replace(/,/g, "");
    if (/^-?\d+(?:\.\d+)?$/.test(cleaned)) {
      const n = Number(cleaned);
      if (Number.isFinite(n)) return n;
    }
  }
  return null;
}

function escapeFormulaString(s: string): string {
  return s.replace(/"/g, '""').replace(/[\r\n]+/g, " ").trim();
}

/**
 * Prevents spreadsheet formula injection (CSV/HTML/Sheets) for arbitrary text cells while keeping
 * our explicitly generated formulas intact.
 */
function sanitizePlainTextCell(raw: string): string {
  const cleaned = raw.replace(/\r\n/g, "\n").trim();
  if (/^[=+\-@\t\r]/.test(cleaned)) {
    return `'${cleaned}`;
  }
  return cleaned;
}

function buildCellData(
  raw: string | number | boolean | null | undefined,
  kind: SheetColumnKind,
  opts?: { bold?: boolean; bgHex?: string; fgHex?: string; fontSize?: number },
): Record<string, unknown> {
  const format: Record<string, unknown> = {
    wrapStrategy: "WRAP",
    verticalAlignment: "MIDDLE",
  };
  const textFormat: Record<string, unknown> = {
    fontFamily: "Inter",
    fontSize: opts?.fontSize ?? 10,
    ...(opts?.bold ? { bold: true } : {}),
    ...(opts?.fgHex ? { foregroundColor: hexToSheetsRgb(opts.fgHex) } : {}),
  };
  format.textFormat = textFormat;
  if (opts?.bgHex) {
    format.backgroundColor = hexToSheetsRgb(opts.bgHex);
  }

  if (kind === "currency") {
    format.numberFormat = { type: "CURRENCY", pattern: "$#,##0" };
    format.horizontalAlignment = "RIGHT";
  } else if (kind === "percent") {
    format.numberFormat = { type: "PERCENT", pattern: "0.0%" };
    format.horizontalAlignment = "RIGHT";
  } else if (kind === "number") {
    format.numberFormat = { type: "NUMBER", pattern: "#,##0.##" };
    format.horizontalAlignment = "RIGHT";
  }

  let userEnteredValue: Record<string, unknown>;
  if (raw === null || raw === undefined) {
    userEnteredValue = { stringValue: "" };
  } else if (typeof raw === "boolean") {
    userEnteredValue = { boolValue: raw };
  } else if (kind === "url" && typeof raw === "string" && /^https?:\/\//i.test(raw.trim())) {
    const cleanUrl = raw.trim();
    userEnteredValue = { formulaValue: `=HYPERLINK("${escapeFormulaString(cleanUrl)}","${escapeFormulaString(cleanUrl)}")` };
  } else {
    const num = parseNumericCell(raw, kind);
    if (num !== null) {
      userEnteredValue = { numberValue: num };
    } else {
      userEnteredValue = { stringValue: sanitizePlainTextCell(String(raw)) };
    }
  }

  return { userEnteredValue, userEnteredFormat: format };
}

function buildFormulaCell(
  formula: string,
  kind: SheetColumnKind,
  opts?: { bold?: boolean; bgHex?: string; fgHex?: string },
): Record<string, unknown> {
  const format: Record<string, unknown> = {
    wrapStrategy: "WRAP",
    verticalAlignment: "MIDDLE",
    textFormat: {
      fontFamily: "Inter",
      fontSize: 10,
      bold: opts?.bold ?? true,
      ...(opts?.fgHex ? { foregroundColor: hexToSheetsRgb(opts.fgHex) } : {}),
    },
    ...(opts?.bgHex ? { backgroundColor: hexToSheetsRgb(opts.bgHex) } : {}),
  };
  if (kind === "currency") {
    format.numberFormat = { type: "CURRENCY", pattern: "$#,##0" };
    format.horizontalAlignment = "RIGHT";
  } else if (kind === "percent") {
    format.numberFormat = { type: "PERCENT", pattern: "0.0%" };
    format.horizontalAlignment = "RIGHT";
  } else if (kind === "number") {
    format.numberFormat = { type: "NUMBER", pattern: "#,##0.##" };
    format.horizontalAlignment = "RIGHT";
  }
  return {
    userEnteredValue: { formulaValue: formula },
    userEnteredFormat: format,
  };
}

/**
 * Compiles a structured `WorkbookSpec` into a clean sequence of Google Sheets API v4 `batchUpdate`
 * requests: Summary & KPIs tab with cross-sheet formulas, styled primary data tabs with frozen
 * headers, zebra banding, summary totals/average footer rows, and clickable Verified Sources.
 */
export function buildSheetsApiBatchRequests(
  spec: WorkbookSpec,
  sheetIdsByTitle: Map<string, number>,
  style: ReportStyle,
  brandKit?: BrandKit,
): { requests: Array<Record<string, unknown>>; totalRows: number } {
  const palette = resolveSheetPalette(style, brandKit);
  const requests: Array<Record<string, unknown>> = [];
  let totalRows = 0;

  // 1. Summary & KPIs tab (index 0)
  const summarySheetId = sheetIdsByTitle.get("Summary & KPIs");
  if (summarySheetId !== undefined) {
    const primaryTab = spec.tabs[0];
    const safePrimaryTab = primaryTab ? `'${primaryTab.title.replace(/'/g, "''")}'` : "";
    const summaryRows: Array<{ values: Array<Record<string, unknown>> }> = [
      {
        values: [
          buildCellData(spec.title, "text", { bold: true, bgHex: palette.headerBgHex, fgHex: palette.headerFgHex, fontSize: 14 }),
          buildCellData("", "text", { bgHex: palette.headerBgHex, fgHex: palette.headerFgHex }),
          buildCellData("", "text", { bgHex: palette.headerBgHex, fgHex: palette.headerFgHex }),
        ],
      },
      {
        values: [
          buildCellData(spec.subtitle || `Generated by Meeker Sheets Studio · ${getCurrentDateContext().fullDate}`, "text", { fgHex: "#4B5563", fontSize: 10 }),
          buildCellData("", "text"),
          buildCellData("", "text"),
        ],
      },
      { values: [buildCellData("", "text"), buildCellData("", "text"), buildCellData("", "text")] },
      {
        values: [
          buildCellData("Metric / Overview", "text", { bold: true, bgHex: palette.headerBgHex, fgHex: palette.headerFgHex }),
          buildCellData("Value", "text", { bold: true, bgHex: palette.headerBgHex, fgHex: palette.headerFgHex }),
          buildCellData("Notes", "text", { bold: true, bgHex: palette.headerBgHex, fgHex: palette.headerFgHex }),
        ],
      },
      {
        values: [
          buildCellData("Data Tabs", "text", { bold: true }),
          buildCellData(spec.tabs.length, "number"),
          buildCellData(spec.tabs.map(t => t.title).join(", "), "text"),
        ],
      },
    ];

    if (primaryTab && primaryTab.rows.length > 0) {
      summaryRows.push({
        values: [
          buildCellData(`Records in ${primaryTab.title}`, "text", { bold: true }),
          buildFormulaCell(`=COUNTA(${safePrimaryTab}!A2:A${primaryTab.rows.length + 1})`, "number", { bold: true }),
          buildCellData("Live count formula linked to primary data tab", "text"),
        ],
      });
      // Add up to 3 cross-sheet numeric summary metrics automatically
      let addedFormulaKpis = 0;
      for (let c = 0; c < primaryTab.columns.length && addedFormulaKpis < 3; c++) {
        const col = primaryTab.columns[c];
        if (col.kind !== "number" && col.kind !== "currency" && col.kind !== "percent") continue;
        const colLetter = columnIndexToLetter(c);
        const rangeRef = `${safePrimaryTab}!${colLetter}2:${colLetter}${primaryTab.rows.length + 1}`;
        const op = col.summaryOp === "sum" ? "SUM" : "AVERAGE";
        const label = op === "SUM" ? `Total ${col.header}` : `Average ${col.header}`;
        summaryRows.push({
          values: [
            buildCellData(label, "text", { bold: true }),
            buildFormulaCell(`=IFERROR(${op}(${rangeRef}),"")`, col.kind, { bold: true }),
            buildCellData(`Live ${op} formula from ${primaryTab.title}`, "text"),
          ],
        });
        addedFormulaKpis++;
      }
    }

    summaryRows.push({
      values: [
        buildCellData("Verified Sources", "text", { bold: true }),
        buildCellData(spec.sources.length, "number"),
        buildCellData("See Verified Sources tab for clickable citations", "text"),
      ],
    });

    if (spec.keyTakeaways.length > 0) {
      summaryRows.push({ values: [buildCellData("", "text"), buildCellData("", "text"), buildCellData("", "text")] });
      summaryRows.push({
        values: [
          buildCellData("Key Takeaways", "text", { bold: true, bgHex: palette.headerBgHex, fgHex: palette.headerFgHex }),
          buildCellData("", "text", { bgHex: palette.headerBgHex, fgHex: palette.headerFgHex }),
          buildCellData("", "text", { bgHex: palette.headerBgHex, fgHex: palette.headerFgHex }),
        ],
      });
      for (let i = 0; i < spec.keyTakeaways.slice(0, 6).length; i++) {
        summaryRows.push({
          values: [
            buildCellData(`${i + 1}.`, "text", { bold: true }),
            buildCellData(spec.keyTakeaways[i], "text"),
            buildCellData("", "text"),
          ],
        });
      }
    }

    requests.push({
      updateCells: {
        start: { sheetId: summarySheetId, rowIndex: 0, columnIndex: 0 },
        rows: summaryRows,
        fields: "userEnteredValue,userEnteredFormat",
      },
    });
    requests.push({
      mergeCells: {
        range: { sheetId: summarySheetId, startRowIndex: 0, endRowIndex: 1, startColumnIndex: 0, endColumnIndex: 3 },
        mergeType: "MERGE_ALL",
      },
    });
    requests.push({
      mergeCells: {
        range: { sheetId: summarySheetId, startRowIndex: 1, endRowIndex: 2, startColumnIndex: 0, endColumnIndex: 3 },
        mergeType: "MERGE_ALL",
      },
    });
    requests.push({
      updateDimensionProperties: {
        range: { sheetId: summarySheetId, dimension: "COLUMNS", startIndex: 0, endIndex: 1 },
        properties: { pixelSize: 230 },
        fields: "pixelSize",
      },
    });
    requests.push({
      updateDimensionProperties: {
        range: { sheetId: summarySheetId, dimension: "COLUMNS", startIndex: 1, endIndex: 2 },
        properties: { pixelSize: 320 },
        fields: "pixelSize",
      },
    });
    requests.push({
      updateDimensionProperties: {
        range: { sheetId: summarySheetId, dimension: "COLUMNS", startIndex: 2, endIndex: 3 },
        properties: { pixelSize: 280 },
        fields: "pixelSize",
      },
    });
  }

  // 2. Structured Data Tabs
  for (const tab of spec.tabs) {
    const sheetId = sheetIdsByTitle.get(tab.title);
    if (sheetId === undefined) continue;
    const colCount = Math.max(1, tab.columns.length);
    const dataRows: Array<{ values: Array<Record<string, unknown>> }> = [];

    // Header row
    dataRows.push({
      values: tab.columns.map(col =>
        buildCellData(col.header, "text", {
          bold: true,
          bgHex: palette.headerBgHex,
          fgHex: palette.headerFgHex,
          fontSize: 10,
        }),
      ),
    });

    // Body rows
    for (const row of tab.rows) {
      dataRows.push({
        values: tab.columns.map((col, idx) => buildCellData(row[idx] ?? "", col.kind)),
      });
    }
    totalRows += tab.rows.length;

    // Live summary footer row when any numeric/currency/percent column has rows
    const hasNumericSummary =
      tab.rows.length >= 2 &&
      tab.columns.some(c => c.kind === "number" || c.kind === "currency" || c.kind === "percent");
    if (hasNumericSummary) {
      const footerCells = tab.columns.map((col, idx) => {
        if (idx === 0) {
          return buildCellData("Summary / Avg", "text", { bold: true, bgHex: "#EEF2F7" });
        }
        const colLetter = columnIndexToLetter(idx);
        const ref = `${colLetter}2:${colLetter}${tab.rows.length + 1}`;
        if (col.kind === "number" || col.kind === "currency" || col.kind === "percent") {
          const op = col.summaryOp === "sum" ? "SUM" : "AVERAGE";
          return buildFormulaCell(`=IFERROR(${op}(${ref}),"")`, col.kind, { bold: true, bgHex: "#EEF2F7" });
        }
        return buildCellData("", "text", { bgHex: "#EEF2F7" });
      });
      dataRows.push({ values: footerCells });
    }

    requests.push({
      updateCells: {
        start: { sheetId, rowIndex: 0, columnIndex: 0 },
        rows: dataRows,
        fields: "userEnteredValue,userEnteredFormat",
      },
    });
    requests.push({
      addBanding: {
        bandedRange: {
          range: {
            sheetId,
            startRowIndex: 0,
            endRowIndex: Math.max(2, tab.rows.length + 1),
            startColumnIndex: 0,
            endColumnIndex: colCount,
          },
          rowProperties: {
            headerColor: hexToSheetsRgb(palette.headerBgHex),
            firstBandColor: { red: 1, green: 1, blue: 1 },
            secondBandColor: hexToSheetsRgb(palette.stripeHex),
          },
        },
      },
    });
    requests.push({
      autoResizeDimensions: {
        dimensions: { sheetId, dimension: "COLUMNS", startIndex: 0, endIndex: colCount },
      },
    });
  }

  // 3. Verified Sources Tab
  const sourcesSheetId = sheetIdsByTitle.get("Verified Sources");
  if (sourcesSheetId !== undefined) {
    const srcRows: Array<{ values: Array<Record<string, unknown>> }> = [
      {
        values: [
          buildCellData("#", "number", { bold: true, bgHex: palette.headerBgHex, fgHex: palette.headerFgHex }),
          buildCellData("Source", "text", { bold: true, bgHex: palette.headerBgHex, fgHex: palette.headerFgHex }),
          buildCellData("Link", "text", { bold: true, bgHex: palette.headerBgHex, fgHex: palette.headerFgHex }),
        ],
      },
    ];
    for (let i = 0; i < spec.sources.slice(0, 30).length; i++) {
      const s = spec.sources[i];
      const safeTitle = escapeFormulaString(s.title || s.uri);
      const safeUri = escapeFormulaString(s.uri);
      srcRows.push({
        values: [
          buildCellData(i + 1, "number"),
          buildCellData(s.title || s.uri, "text", { bold: true }),
          /^https?:\/\//i.test(s.uri)
            ? buildFormulaCell(`=HYPERLINK("${safeUri}","${safeTitle}")`, "text", { bold: false, fgHex: palette.accentHex })
            : buildCellData(s.uri, "text"),
        ],
      });
    }
    requests.push({
      updateCells: {
        start: { sheetId: sourcesSheetId, rowIndex: 0, columnIndex: 0 },
        rows: srcRows,
        fields: "userEnteredValue,userEnteredFormat",
      },
    });
    requests.push({
      autoResizeDimensions: {
        dimensions: { sheetId: sourcesSheetId, dimension: "COLUMNS", startIndex: 0, endIndex: 3 },
      },
    });
  }

  return { requests, totalRows };
}

function escapeHtml(s: string): string {
  return s
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;");
}

/**
 * Renders a styled HTML workbook fallback for Google Drive API v3 (`mimeType: application/vnd.google-apps.spreadsheet`)
 * when `sheets.googleapis.com` is not yet enabled on the host GCP project.
 */
export function renderWorkbookFallbackHtml(spec: WorkbookSpec, style: ReportStyle, brandKit?: BrandKit): string {
  const palette = resolveSheetPalette(style, brandKit);
  const sections: string[] = [];

  sections.push(
    `<table><tr><th colspan="6" style="background:${palette.headerBgHex};color:${palette.headerFgHex};font-size:15pt;text-align:left;padding:8px;">${escapeHtml(spec.title)}</th></tr>` +
      `<tr><td colspan="6" style="color:#4B5563;">${escapeHtml(spec.subtitle)}</td></tr></table><br/>`,
  );

  for (const tab of spec.tabs) {
    const headerHtml = tab.columns
      .map(c => `<th style="background:${palette.headerBgHex};color:${palette.headerFgHex};font-weight:bold;">${escapeHtml(c.header)}</th>`)
      .join("");
    const rowsHtml = tab.rows
      .map((row, rIdx) => {
        const bg = rIdx % 2 === 1 ? ` style="background:${palette.stripeHex};"` : "";
        const cells = tab.columns
          .map((_, cIdx) => `<td>${escapeHtml(sanitizePlainTextCell(String(row[cIdx] ?? "")))}</td>`)
          .join("");
        return `<tr${bg}>${cells}</tr>`;
      })
      .join("");
    sections.push(
      `<table><tr><th colspan="${Math.max(1, tab.columns.length)}" style="background:#EEF2F7;text-align:left;font-weight:bold;">${escapeHtml(tab.title)}</th></tr>` +
        `<tr>${headerHtml}</tr>${rowsHtml}</table><br/>`,
    );
  }

  if (spec.sources.length > 0) {
    const srcRows = spec.sources
      .slice(0, 25)
      .map((s, idx) => {
        const trimmedUri = String(s.uri || "").trim();
        const safeUriCell = /^https?:\/\//i.test(trimmedUri)
          ? `<a href="${escapeHtml(trimmedUri)}">${escapeHtml(trimmedUri)}</a>`
          : escapeHtml(trimmedUri);
        return `<tr><td>${idx + 1}</td><td>${escapeHtml(s.title || trimmedUri)}</td><td>${safeUriCell}</td></tr>`;
      })
      .join("");
    sections.push(
      `<table><tr><th style="background:${palette.headerBgHex};color:${palette.headerFgHex};">#</th><th style="background:${palette.headerBgHex};color:${palette.headerFgHex};">Verified Source</th><th style="background:${palette.headerBgHex};color:${palette.headerFgHex};">URL</th></tr>${srcRows}</table>`,
    );
  }

  return `<!DOCTYPE html><html><head><meta charset="utf-8"><title>${escapeHtml(spec.title)}</title></head><body>${sections.join("\n")}</body></html>`;
}

function extractMarkdownTablesFallback(markdown: string, query: string): SheetTabSpec[] {
  const lines = markdown.split(/\r?\n/);
  const tabs: SheetTabSpec[] = [];
  const used = new Set<string>(["summary & kpis", "verified sources"]);
  let currentHeading = "Data Comparison";

  let i = 0;
  while (i < lines.length) {
    const headingMatch = lines[i].match(/^#{1,3}\s+(.+)$/);
    if (headingMatch) {
      currentHeading = headingMatch[1].replace(/[*_`]/g, "").trim();
      i++;
      continue;
    }
    if (lines[i].includes("|") && i + 1 < lines.length && /^\s*\|?\s*:?-{2,}:?\s*(\|\s*:?-{2,}:?\s*)+\|?\s*$/.test(lines[i + 1])) {
      const splitRow = (line: string) =>
        line
          .trim()
          .replace(/^\|/, "")
          .replace(/\|$/, "")
          .split("|")
          .map(s => s.replace(/[*_`]/g, "").trim());
      const headers = splitRow(lines[i]).filter(Boolean);
      const rows: Array<Array<string | number>> = [];
      i += 2;
      while (i < lines.length && lines[i].includes("|") && lines[i].trim().length > 2) {
        const vals = splitRow(lines[i]);
        if (vals.some(Boolean)) {
          rows.push(headers.map((_, idx) => vals[idx] || ""));
        }
        i++;
      }
      if (headers.length >= 2 && rows.length >= 1) {
        const columns: SheetColumnSpec[] = headers.map((header, idx) => {
          const sample = rows.map(r => String(r[idx] || "")).filter(Boolean);
          const allCurrency = sample.length > 0 && sample.every(v => /^\$[\d,.]+$/.test(v));
          const allPercent = sample.length > 0 && sample.every(v => /^-?[\d,.]+%$/.test(v));
          const allNumber = sample.length > 0 && sample.every(v => /^-?[\d,.]+$/.test(v));
          const kind: SheetColumnKind = allCurrency ? "currency" : allPercent ? "percent" : allNumber ? "number" : "text";
          return { header, kind, summaryOp: kind === "text" ? "none" : "average" };
        });
        tabs.push({
          title: sanitizeTabTitle(currentHeading, `Data ${tabs.length + 1}`, used),
          columns,
          rows,
        });
        continue;
      }
    }
    i++;
  }

  if (tabs.length === 0) {
    const bullets = lines
      .filter(l => /^\s*[-*•]\s+/.test(l))
      .map(l => l.replace(/^\s*[-*•]\s+/, "").replace(/[*_`]/g, "").trim())
      .filter(Boolean)
      .slice(0, 20);
    tabs.push({
      title: sanitizeTabTitle("Key Findings", "Key Findings", used),
      columns: [
        { header: "#", kind: "number", summaryOp: "none" },
        { header: "Finding / Data Point", kind: "text", summaryOp: "none" },
      ],
      rows: (bullets.length ? bullets : [query]).map((b, idx) => [idx + 1, b]),
    });
  }
  return tabs.slice(0, 4);
}

function sanitizeWorkbookSpec(raw: any, fallbackTitle: string, markdown: string, sources: GroundingSource[]): WorkbookSpec {
  const used = new Set<string>(["summary & kpis", "verified sources"]);
  const validKinds = new Set<SheetColumnKind>(["text", "number", "currency", "percent", "date", "url"]);
  const rawTabs = Array.isArray(raw?.tabs) ? raw.tabs : [];
  const tabs: SheetTabSpec[] = [];

  for (const t of rawTabs.slice(0, 4)) {
    const rawCols = Array.isArray(t?.columns) ? t.columns : [];
    const columns: SheetColumnSpec[] = rawCols
      .slice(0, 12)
      .map((c: any) => {
        const header = String(c?.header || c?.name || "").trim().slice(0, 60);
        if (!header) return null;
        const kind: SheetColumnKind = validKinds.has(c?.kind) ? c.kind : "text";
        const summaryOp = c?.summaryOp === "sum" || c?.summaryOp === "average" || c?.summaryOp === "count" ? c.summaryOp : (kind === "text" || kind === "date" || kind === "url" ? "none" : "average");
        return { header, kind, summaryOp };
      })
      .filter((c: SheetColumnSpec | null): c is SheetColumnSpec => Boolean(c));

    const rawRows = Array.isArray(t?.rows) ? t.rows : [];
    if (columns.length < 2 || rawRows.length < 1) continue;

    const rows = rawRows.slice(0, 60).map((r: any) => {
      const arr = Array.isArray(r) ? r : columns.map(col => r?.[col.header] ?? "");
      return columns.map((_, idx) => {
        const v = arr[idx];
        if (v === null || v === undefined) return "";
        if (typeof v === "number" || typeof v === "boolean") return v;
        return String(v).trim().slice(0, 300);
      });
    });

    tabs.push({
      title: sanitizeTabTitle(String(t?.title || `Data ${tabs.length + 1}`), `Data ${tabs.length + 1}`, used),
      subtitle: typeof t?.subtitle === "string" ? t.subtitle.trim().slice(0, 180) : undefined,
      columns,
      rows,
    });
  }

  const finalTabs = tabs.length > 0 ? tabs : extractMarkdownTablesFallback(markdown, fallbackTitle);
  const takeaways = Array.isArray(raw?.keyTakeaways)
    ? raw.keyTakeaways.map((s: any) => String(s || "").trim()).filter(Boolean).slice(0, 6)
    : [];

  return {
    title: String(raw?.title || fallbackTitle).trim().slice(0, 140) || fallbackTitle,
    subtitle: String(raw?.subtitle || `Prepared by Meeker · ${getCurrentDateContext().fullDate}`).trim().slice(0, 220),
    keyTakeaways: takeaways,
    tabs: finalTabs,
    sources: sources.slice(0, 30),
  };
}

async function planWorkbookWithGemini(opts: {
  query: string;
  title: string;
  markdown: string;
  sources: GroundingSource[];
}): Promise<WorkbookSpec> {
  const ai = createGenAIClient();
  const dateCtx = getCurrentDateContext();
  const prompt = [
    `You are an executive data analyst and financial/research spreadsheet architect (${dateCtx.fullDate}).`,
    `Turn the research content below into a crisp, genuinely useful, multi-tab Google Sheets workbook JSON.`,
    `User request / topic: "${opts.query}"`,
    `Title: "${opts.title}"`,
    "",
    "RULES:",
    "- Design 1 to 3 clean, non-redundant DATA tabs (do NOT create Summary or Sources tabs — Meeker generates those automatically with live formulas).",
    "- Keep numbers clean & pure in numeric/currency/percent columns (e.g. 42900 instead of \"$42,900 est.\" for currency, 0.145 or \"14.5%\" for percent, 320 instead of \"~320 mi\" for number — put units like '(mi)' or '($)' in the column header!).",
    "- Choose `summaryOp`: 'sum' for additive quantities (revenue, cost, headcount, budget), 'average' for rates/scores/prices/ranges, 'none' for text/IDs/years.",
    "- Include 3 to 5 crisp executive `keyTakeaways` strings.",
    "- Every single cell value MUST be grounded in the source research below — never invent bogus figures.",
    "- Output ONLY valid JSON matching this schema:",
    `{
  "title": "Concise Spreadsheet Title",
  "subtitle": "1-line scope & date subtitle",
  "keyTakeaways": ["Takeaway 1", "Takeaway 2", "Takeaway 3"],
  "tabs": [
    {
      "title": "Comparison Matrix",
      "columns": [
        { "header": "Model", "kind": "text", "summaryOp": "none" },
        { "header": "Starting Price ($)", "kind": "currency", "summaryOp": "average" },
        { "header": "EPA Range (mi)", "kind": "number", "summaryOp": "average" }
      ],
      "rows": [
        ["Rivian R1S", 75900, 330]
      ]
    }
  ]
}`,
    "",
    "GROUNDED RESEARCH CONTENT:",
    opts.markdown.slice(0, 26_000),
  ].join("\n");

  for (const model of [SHEET_ARCHITECT_MODEL, SHEET_ARCHITECT_FALLBACK]) {
    try {
      const resp = await ai.models.generateContent({
        model,
        contents: prompt,
        config: {
          responseMimeType: "application/json",
          thinkingConfig: {
            thinkingLevel: model === SHEET_ARCHITECT_FALLBACK ? ThinkingLevel.LOW : ThinkingLevel.MEDIUM,
          },
          maxOutputTokens: 32_768,
        },
      });
      const text = resp.text?.trim() || "";
      const jsonStr = text.replace(/^```(?:json)?\s*/i, "").replace(/```$/i, "").trim();
      if (!jsonStr) continue;
      const parsed = JSON.parse(jsonStr);
      return sanitizeWorkbookSpec(parsed, opts.title, opts.markdown, opts.sources);
    } catch (err: any) {
      console.warn(`[sheets-studio] Architect model ${model} failed:`, err?.message || err);
    }
  }

  return sanitizeWorkbookSpec(null, opts.title, opts.markdown, opts.sources);
}

async function mirrorSheetStateToActionItem(
  store: DataStore,
  userId: string,
  actionItemId: string,
  patch: Partial<ActionItemRecord>,
): Promise<ActionItemRecord | null> {
  if (!actionItemId) return null;
  const updated = await store.updateActionItem(userId, actionItemId, patch).catch(() => null);
  if (updated) {
    emitUserSyncEvent(userId, { type: "action_upsert", item: updated });
  }
  return updated;
}

const SHEET_WORKBOOK_BLOB_ID = "sheet-workbook-json";

async function refineWorkbookWithGemini(opts: {
  existing: WorkbookSpec;
  instructions: string;
  supplementalMarkdown?: string;
  sources: GroundingSource[];
}): Promise<WorkbookSpec> {
  const ai = createGenAIClient();
  const dateCtx = getCurrentDateContext();
  const prompt = [
    `You are an executive spreadsheet architect applying SURGICAL ITERATIVE REFINEMENTS to an existing Google Sheets workbook (${dateCtx.fullDate}).`,
    "",
    `USER REFINEMENT REQUEST (EXECUTE EVERY CHANGE ACCURATELY):`,
    `"${opts.instructions}"`,
    "",
    "RULES:",
    "- Preserve existing tabs, rows, and verified metrics the user did NOT ask to remove.",
    "- Add requested columns, forecast projections, comparisons, calculated ratios, or new data tabs cleanly (1 to 4 data tabs total; do NOT create Summary or Sources tabs — Meeker auto-generates those with live cross-sheet formulas!).",
    "- Keep numeric/currency/percent cells pure numbers (e.g. 42900 for currency, 0.145 or \"14.5%\" for percent, 320 for number) with units in headers.",
    "- Update `keyTakeaways` to reflect any newly added insights.",
    "- Output ONLY valid JSON matching the exact WorkbookSpec schema (`title`, `subtitle`, `keyTakeaways`, `tabs`).",
    "",
    "EXISTING WORKBOOK JSON:",
    JSON.stringify({
      title: opts.existing.title,
      subtitle: opts.existing.subtitle,
      keyTakeaways: opts.existing.keyTakeaways,
      tabs: opts.existing.tabs,
    }).slice(0, 26_000),
    opts.supplementalMarkdown ? `\nLATEST VERIFIED SUPPLEMENTAL DATA:\n${opts.supplementalMarkdown.slice(0, 10_000)}` : "",
  ].join("\n");

  for (const model of [SHEET_ARCHITECT_MODEL, SHEET_ARCHITECT_FALLBACK]) {
    try {
      const resp = await ai.models.generateContent({
        model,
        contents: prompt,
        config: {
          responseMimeType: "application/json",
          thinkingConfig: {
            thinkingLevel: model === SHEET_ARCHITECT_FALLBACK ? ThinkingLevel.LOW : ThinkingLevel.MEDIUM,
          },
          maxOutputTokens: 32_768,
        },
      });
      const text = resp.text?.trim() || "";
      const jsonStr = text.replace(/^```(?:json)?\s*/i, "").replace(/```$/i, "").trim();
      if (!jsonStr) continue;
      const parsed = JSON.parse(jsonStr);
      return sanitizeWorkbookSpec(parsed, opts.existing.title, opts.supplementalMarkdown || "", opts.sources);
    } catch (err: any) {
      console.warn(`[sheets-studio] Refine architect ${model} failed:`, err?.message || err);
    }
  }
  return { ...opts.existing, sources: opts.sources.slice(0, 30) };
}

export async function startGoogleSheetJob(opts: {
  store: DataStore;
  userId: string;
  reportId: string;
  googleAccessToken: string;
  style?: ReportStyle;
  force?: boolean;
  freshDataQuery?: string;
  refinementInstructions?: string;
  fallbackReport?: FallbackSheetReportInput;
  onActionUpsert?: (item: ActionItemRecord) => void;
}): Promise<WhitePaperReport> {
  const { store, userId, reportId, googleAccessToken, force } = opts;
  const refinementInstructions = opts.refinementInstructions?.trim().slice(0, 1500) || undefined;
  let existing = await store.getWhitePaperReport(userId, reportId);
  const now = new Date().toISOString();
  const prefs = await store.getPreferences(userId);
  const style = normalizeReportStyle(opts.style || existing?.style || prefs.reportStyle);

  if (!existing && opts.fallbackReport) {
    const fb = opts.fallbackReport;
    const words = fb.markdown.trim().split(/\s+/).filter(Boolean).length;
    existing = {
      id: reportId,
      userId,
      actionItemId: fb.actionItemId,
      query: fb.query,
      title: fb.title,
      abstract: fb.abstract,
      markdown: fb.markdown,
      sources: fb.sources,
      assets: [],
      style,
      engine: "research-brief-sheets",
      status: "completed",
      stageLabel: "Complete",
      progressPercent: 100,
      wordCount: words,
      estimatedReadMinutes: Math.max(1, Math.ceil(words / 220)),
      createdAt: now,
      updatedAt: now,
    };
    await store.upsertWhitePaperReport(existing);
  }

  if (!existing) {
    throw new Error("Research report not found for Google Sheet generation.");
  }

  if (!force && existing.googleSheetStatus === "completed" && existing.googleSheetUrl) {
    return existing;
  }

  const jobKey = `${userId}::sheet::${reportId}`;
  const inProgress =
    existing.googleSheetStatus === "queued" ||
    existing.googleSheetStatus === "researching" ||
    existing.googleSheetStatus === "structuring" ||
    existing.googleSheetStatus === "building";
  if (!force && inProgress && activeSheetJobs.has(jobKey)) {
    return existing;
  }

  const needsResearch = opts.freshDataQuery && !usesOnlyProjectSources(existing) && (existing.markdown || "").trim().length < 80;
  const queuedReport: WhitePaperReport = {
    ...existing,
    googleSheetStatus: refinementInstructions ? "structuring" : needsResearch ? "researching" : "queued",
    googleSheetProgress: 6,
    googleSheetStage: refinementInstructions
      ? `Refining Google Sheet: "${refinementInstructions.slice(0, 52)}"...`
      : needsResearch
        ? "Gathering verified data via Google Search..."
        : "Queued Google Sheets Studio...",
    googleSheetError: undefined,
    updatedAt: now,
  };
  await store.upsertWhitePaperReport(queuedReport);
  emitUserSyncEvent(userId, { type: "report_update", report: queuedReport });

  const mirrored = await mirrorSheetStateToActionItem(store, userId, queuedReport.actionItemId, {
    googleSheetStatus: queuedReport.googleSheetStatus,
    googleSheetProgress: queuedReport.googleSheetProgress,
  });
  if (mirrored && opts.onActionUpsert) opts.onActionUpsert(mirrored);

  const runPromise = runGoogleSheetPipeline({
    store,
    userId,
    report: queuedReport,
    googleAccessToken,
    style,
    brandKit: prefs.brandKit,
    freshDataQuery: opts.freshDataQuery,
    refinementInstructions,
    onActionUpsert: opts.onActionUpsert,
  })
    .catch(err => console.error("[sheets-studio] Uncaught job failure:", err))
    .finally(() => activeSheetJobs.delete(jobKey));
  activeSheetJobs.set(jobKey, runPromise);

  return queuedReport;
}

/**
 * Surgically refines an existing Google Sheet in-place from voice or text instructions
 * (e.g., "Add a 2027 forecast column" or "Add a second tab comparing charging networks"),
 * preserving the exact same Google Sheets URL whenever accessible!
 */
export async function refineGoogleSheetJob(opts: {
  store: DataStore;
  userId: string;
  reportId: string;
  googleAccessToken: string;
  instructions: string;
  style?: ReportStyle;
  onActionUpsert?: (item: ActionItemRecord) => void;
}): Promise<WhitePaperReport> {
  const cleanInstructions = opts.instructions.trim();
  if (cleanInstructions.length < 3) {
    throw new Error("Please specify how you want to refine the spreadsheet.");
  }
  return await startGoogleSheetJob({
    store: opts.store,
    userId: opts.userId,
    reportId: opts.reportId,
    googleAccessToken: opts.googleAccessToken,
    style: opts.style,
    refinementInstructions: cleanInstructions,
    force: true,
    onActionUpsert: opts.onActionUpsert,
  });
}

async function runGoogleSheetPipeline(opts: {
  store: DataStore;
  userId: string;
  report: WhitePaperReport;
  googleAccessToken: string;
  style: ReportStyle;
  brandKit?: BrandKit;
  freshDataQuery?: string;
  refinementInstructions?: string;
  onActionUpsert?: (item: ActionItemRecord) => void;
}): Promise<void> {
  const { store, userId, googleAccessToken, style, brandKit, refinementInstructions } = opts;
  let current = opts.report;
  const reg = registerStudioJob({
    kind: "sheet",
    userId,
    reportId: current.id,
    actionItemId: current.actionItemId || undefined,
    label: refinementInstructions
      ? `Refine Google Sheet: ${(current.title || current.query || "").slice(0, 50)}`
      : `Google Sheet: ${(current.title || current.query || "").slice(0, 50)}`,
  });

  const updateProgress = async (
    status: WhitePaperReport["googleSheetStatus"],
    progress: number,
    stage: string,
    extra?: Partial<WhitePaperReport>,
  ) => {
    reg.touch();
    current = {
      ...current,
      ...extra,
      googleSheetStatus: status,
      googleSheetProgress: progress,
      googleSheetStage: stage,
      updatedAt: new Date().toISOString(),
    };
    await store.upsertWhitePaperReport(current);
    emitUserSyncEvent(userId, { type: "report_update", report: current });
    const mirrored = await mirrorSheetStateToActionItem(store, userId, current.actionItemId, {
      googleSheetStatus: status,
      googleSheetProgress: progress,
      ...(extra?.googleSheetUrl ? { googleSheetUrl: extra.googleSheetUrl } : {}),
      ...(extra?.googleSheetTabCount !== undefined ? { googleSheetTabCount: extra.googleSheetTabCount } : {}),
    });
    if (mirrored && opts.onActionUpsert) opts.onActionUpsert(mirrored);
  };

  try {
    let workingMarkdown = current.markdown || "";
    let workingSources = current.sources || [];

    // 1. If triggered by a fresh "find me this data and make a sheet of it" prompt, run grounded Google Search first!
    if (!usesOnlyProjectSources(current) && opts.freshDataQuery && workingMarkdown.trim().length < 80) {
      await updateProgress("researching", 18, "Searching web for verified structured data...");
      const searchPrompt = [
        buildResearchPrompt(opts.freshDataQuery, "deep"),
        "IMPORTANT: Prioritize exact quantitative figures, dates, pricing, specs, and Markdown comparison tables suitable for an analytical spreadsheet.",
      ].join("\n\n");
      const response = await askAgent(groundedSearcher, searchPrompt, { userId });
      const rawSources = extractUniqueGroundingSources(response.grounding);
      let resolved = await resolveGroundingSources(rawSources, 16);
      if (isDecisionsApiEnabled() && resolved.length >= 2) {
        const graded = await gradeResearchSourcesWithDecisions(
          opts.freshDataQuery,
          resolved,
          { currentYear: getCurrentDateContext().currentYear, minKeep: 5 },
        ).catch(() => null);
        if (graded && graded.filtered.length > 0) {
          emitDecisionTelemetry(
            "sheets_source_grading",
            `Graded ${graded.ranked.length} sources for Google Sheet (kept ${graded.filtered.length}, dropped ${graded.droppedCount}) in ${graded.latencyMs}ms`,
            {
              evaluated: graded.ranked.length,
              kept: graded.filtered.length,
              dropped: graded.droppedCount,
              latencyMs: graded.latencyMs,
            },
            userId,
          );
          resolved = graded.filtered;
        }
      }
      const { condensed, inDepth } = splitTiers(response.text || "");
      workingMarkdown = inDepth || condensed || response.text || opts.freshDataQuery;
      workingSources = resolved;

      current = {
        ...current,
        abstract: condensed || current.abstract,
        markdown: workingMarkdown,
        sources: workingSources,
        wordCount: workingMarkdown.trim().split(/\s+/).filter(Boolean).length,
        updatedAt: new Date().toISOString(),
      };
      await store.upsertWhitePaperReport(current);
      if (current.actionItemId) {
        const latestAction = await store.getActionItem(userId, current.actionItemId).catch(() => null);
        if (latestAction && (latestAction.status === "dismissed" || latestAction.status === "undone")) {
          return;
        }
        await mirrorSheetStateToActionItem(store, userId, current.actionItemId, {
          status: "completed",
          condensedAnswer: condensed,
          detailedAnswer: inDepth,
          sources: workingSources,
          whitePaperStatus: undefined,
          whitePaperStage: undefined,
          whitePaperProgress: undefined,
        });
      }
    }

    // 2. Structure multi-tab spreadsheet workbook (OR surgically refine existing workbook!)
    let workbook: WorkbookSpec;
    if (refinementInstructions) {
      let supplementalMarkdown = "";
      if (!usesOnlyProjectSources(current)) {
        await updateProgress("researching", 24, "Checking verified data for your spreadsheet edits...");
        try {
          const ai = createGenAIClient();
          const dateCtx = getCurrentDateContext();
          const supRes = await ai.models.generateContent({
            model: SHEET_ARCHITECT_FALLBACK,
            contents: [
              `Existing spreadsheet topic: "${current.title || current.query}"`,
              `User refinement request: "${refinementInstructions}"`,
              `Today is ${dateCtx.fullDate}. If the refinement requests any new data, benchmarks, forecasts, or comparison rows/tabs, use Google Search to gather exact, verified numbers and concise tabular facts.`,
            ].join("\n"),
            config: {
              tools: [{ googleSearch: {} }],
              thinkingConfig: { thinkingLevel: ThinkingLevel.LOW },
            },
          });
          supplementalMarkdown = (supRes.text || "").trim();
          const supSources = await resolveGroundingSources(
            extractUniqueGroundingSources(supRes.candidates?.[0]?.groundingMetadata),
            10,
          );
          if (supSources.length > 0) {
            workingSources = Array.from(new Map([...workingSources, ...supSources].map(s => [s.uri, s])).values());
          }
          if (supplementalMarkdown.length >= 40) {
            workingMarkdown = `${workingMarkdown}\n\n---\n\n## Refinement Data (${dateCtx.fullDate})\n\n${supplementalMarkdown}`.trim();
            current = {
              ...current,
              markdown: workingMarkdown,
              sources: workingSources,
              updatedAt: new Date().toISOString(),
            };
            await store.upsertWhitePaperReport(current);
          }
        } catch (supErr: any) {
          console.warn("[sheets-studio] Refinement supplemental search skipped:", supErr?.message || supErr);
        }
      }

      await updateProgress("structuring", 52, "Applying your spreadsheet refinements & formulas...");
      let existingSpec: WorkbookSpec | null = null;
      try {
        const blob = await store.getWhitePaperAssetBlob(userId, current.id, SHEET_WORKBOOK_BLOB_ID);
        if (blob?.data) {
          const parsed = JSON.parse(blob.data.toString("utf8"));
          if (parsed && Array.isArray(parsed.tabs) && parsed.tabs.length > 0) {
            existingSpec = parsed as WorkbookSpec;
          }
        }
      } catch {
        existingSpec = null;
      }

      workbook = existingSpec
        ? await refineWorkbookWithGemini({
            existing: existingSpec,
            instructions: refinementInstructions,
            supplementalMarkdown,
            sources: workingSources,
          })
        : await planWorkbookWithGemini({
            query: `${current.query || current.title}\n\nRefinement instructions: ${refinementInstructions}`,
            title: current.title,
            markdown: workingMarkdown,
            sources: workingSources,
          });
    } else {
      await updateProgress("structuring", 48, "Structuring multi-tab spreadsheet & formulas...");
      workbook = await planWorkbookWithGemini({
        query: opts.freshDataQuery || current.query || current.title,
        title: current.title,
        markdown: workingMarkdown,
        sources: workingSources,
      });
    }

    // Persist WorkbookSpec JSON blob outside Firestore doc for fast future iterative refinements
    await store.saveWhitePaperAssetBlob(userId, current.id, {
      assetId: SHEET_WORKBOOK_BLOB_ID,
      fileName: "sheet-workbook.json",
      mimeType: "application/json",
      data: Buffer.from(JSON.stringify(workbook), "utf8"),
    }).catch(() => {});

    // 3. Build or update native Google Sheet in Google Drive ("Meeker Sheets")
    const isRefiningExisting = Boolean(refinementInstructions && current.googleSheetId);
    await updateProgress("building", 78, isRefiningExisting ? "Updating Google Sheet in place..." : "Creating styled Google Sheet in Drive...");
    const folderId = isRefiningExisting ? "" : await gdriveCreateFolder(googleAccessToken, "Meeker Sheets");
    const folderUrl = isRefiningExisting
      ? (current.googleSheetFolderUrl || undefined)
      : `https://drive.google.com/drive/folders/${folderId}`;
    const tabTitles = ["Summary & KPIs", ...workbook.tabs.map(t => t.title), "Verified Sources"];

    let spreadsheetId = "";
    let sheetUrl = "";
    let totalRows = workbook.tabs.reduce((acc, t) => acc + t.rows.length, 0);
    let tabCount = tabTitles.length;
    let usedDriveFallback = false;
    let updatedInPlace = false;

    try {
      if (isRefiningExisting && current.googleSheetId) {
        try {
          const prepared = await gsheetsPrepareInPlaceUpdate(googleAccessToken, current.googleSheetId, {
            title: workbook.title,
            sheetTitles: tabTitles,
          });
          spreadsheetId = prepared.spreadsheetId;
          sheetUrl = prepared.webViewLink;
          const batch = buildSheetsApiBatchRequests(workbook, prepared.sheetIdsByTitle, style, brandKit);
          totalRows = batch.totalRows;
          await gsheetsBatchUpdate(googleAccessToken, spreadsheetId, batch.requests);
          updatedInPlace = true;
        } catch (inPlaceErr: any) {
          console.warn("[sheets-studio] In-place Sheet update unavailable, creating revised sheet:", inPlaceErr?.message || inPlaceErr);
        }
      }

      if (!spreadsheetId) {
        const created = await gsheetsCreateRichSpreadsheet(googleAccessToken, {
          title: workbook.title,
          sheetTitles: tabTitles,
        });
        spreadsheetId = created.spreadsheetId;
        sheetUrl = created.webViewLink;
        const batch = buildSheetsApiBatchRequests(workbook, created.sheetIdsByTitle, style, brandKit);
        totalRows = batch.totalRows;
        await gsheetsBatchUpdate(googleAccessToken, spreadsheetId, batch.requests);
        const destFolderId = folderId || await gdriveCreateFolder(googleAccessToken, "Meeker Sheets");
        const moved = await gdriveMoveFileToFolder(googleAccessToken, spreadsheetId, destFolderId).catch(() => null);
        if (moved?.webViewLink && moved.webViewLink.includes("/spreadsheets/")) {
          sheetUrl = moved.webViewLink;
        }
      }
    } catch (sheetsErr: any) {
      const errText = String(sheetsErr?.message || "");
      const sheetsApiDisabled = /sheets\.googleapis\.com|has not been used|is disabled|SERVICE_DISABLED|accessNotConfigured/i.test(errText);
      if (!sheetsApiDisabled) {
        throw sheetsErr;
      }
      // Graceful zero-fail fallback: import styled HTML tables straight into a native Google Sheet via Drive API v3!
      console.warn("[sheets-studio] Google Sheets API v4 disabled on project — falling back to Drive HTML->Sheet import.");
      usedDriveFallback = true;
      const html = renderWorkbookFallbackHtml(workbook, style, brandKit);
      const destFolderId = folderId || await gdriveCreateFolder(googleAccessToken, "Meeker Sheets");
      const imported = await gdriveImportHtmlAsGoogleSheet(googleAccessToken, {
        title: workbook.title,
        html,
        folderId: destFolderId,
      });
      spreadsheetId = imported.id;
      sheetUrl = imported.webViewLink;
      tabCount = 1;
    }

    const doneAt = new Date().toISOString();
    await updateProgress(
      "completed",
      100,
      updatedInPlace
        ? "Google Sheet updated in place"
        : usedDriveFallback
          ? "Google Sheet ready (Drive import)"
          : "Google Sheet ready",
      {
        googleSheetId: spreadsheetId,
        googleSheetUrl: sheetUrl,
        googleSheetFolderUrl: folderUrl,
        googleSheetTitle: workbook.title,
        googleSheetTabCount: tabCount,
        googleSheetRowCount: totalRows,
        googleSheetError: undefined,
        exportedToSheetsAt: doneAt,
      },
    );

    emitAdkEvent(
      createEvent({
        author: "sheets_studio",
        invocationId: `sheet-${current.id}`,
        content: {
          role: "model",
          parts: [{ text: `${updatedInPlace ? "Refined" : "Created"} Google Sheet "${workbook.title}" (${tabCount} tab${tabCount === 1 ? "" : "s"}, ${totalRows} rows)` }],
        },
        actions: createEventActions({
          stateDelta: {
            reportId: current.id,
            spreadsheetId,
            tabCount,
            totalRows,
            updatedInPlace,
            usedDriveFallback,
          },
        }),
      }),
      userId,
    );

    void notifyUserJobCompletePush(store, userId, {
      title: updatedInPlace ? "Google Sheet Updated" : "Google Sheet Ready",
      subtitle: workbook.title.slice(0, 100),
      body: `${tabCount} tab${tabCount === 1 ? "" : "s"} · ${totalRows} data rows ${updatedInPlace ? "refined in place." : "saved in Meeker Sheets."}`,
      deepLink: `meeker://research?id=${encodeURIComponent(current.actionItemId || current.id)}`,
      threadId: "meeker-sheets",
      category: "MEEKER_SHEETS",
    });
  } catch (err: any) {
    const msg = String(err?.message || "Google Sheet creation failed").slice(0, 260);
    console.warn(`[sheets-studio] Failed for ${current.id}:`, msg);
    await updateProgress("failed", 0, "Sheet creation failed", {
      googleSheetError: msg,
    });
  } finally {
    reg.finish();
  }
}

export function briefSheetReportId(actionItemId: string): string {
  return briefSheetReportIdForItem(actionItemId);
}

if (import.meta.url && process.argv[1] === fileURLToPath(import.meta.url)) {
  assert.equal(columnIndexToLetter(0), "A");
  assert.equal(columnIndexToLetter(25), "Z");
  assert.equal(columnIndexToLetter(26), "AA");
  assert.equal(sanitizePlainTextCell("=SUM(A1:A5)"), "'=SUM(A1:A5)");
  assert.equal(sanitizePlainTextCell("Rivian R1S"), "Rivian R1S");

  const sampleSpec: WorkbookSpec = {
    title: "2026 Electric SUV Comparison",
    subtitle: "Verified range, pricing & cargo benchmarks",
    keyTakeaways: ["Rivian R1S leads cargo capacity", "Kia EV9 offers strongest 3-row value"],
    tabs: [
      {
        title: "Comparison Matrix",
        columns: [
          { header: "Model", kind: "text", summaryOp: "none" },
          { header: "Starting Price ($)", kind: "currency", summaryOp: "average" },
          { header: "EPA Range (mi)", kind: "number", summaryOp: "average" },
          { header: "YoY Sales Growth", kind: "percent", summaryOp: "average" },
        ],
        rows: [
          ["Rivian R1S", 75900, 330, "18.5%"],
          ["Kia EV9", 54900, 304, "24.2%"],
        ],
      },
    ],
    sources: [{ title: "EPA Range Guide", uri: "https://fueleconomy.gov/ev" }],
  };

  const sheetIds = new Map<string, number>([
    ["Summary & KPIs", 1],
    ["Comparison Matrix", 2],
    ["Verified Sources", 3],
  ]);
  const built = buildSheetsApiBatchRequests(sampleSpec, sheetIds, "consulting");
  assert.equal(built.totalRows, 2);
  assert.ok(built.requests.length >= 10, "expected rich Sheets v4 batchUpdate requests");
  assert.ok(
    JSON.stringify(built.requests).includes("=COUNTA('Comparison Matrix'!A2:A3)"),
    "expected live cross-sheet COUNTA formula",
  );
  assert.ok(
    JSON.stringify(built.requests).includes('=HYPERLINK(\\"https://fueleconomy.gov/ev\\",\\"EPA Range Guide\\")'),
    "expected clickable HYPERLINK formula",
  );

  const fallbackHtml = renderWorkbookFallbackHtml(sampleSpec, "editorial");
  assert.ok(fallbackHtml.includes("2026 Electric SUV Comparison"));
  assert.ok(fallbackHtml.includes("Rivian R1S"));
  assert.ok(fallbackHtml.includes('<a href="https://fueleconomy.gov/ev">https://fueleconomy.gov/ev</a>'));

  // Negative control: javascript: and data: source URIs must never render as clickable <a href> links
  const xssFallbackHtml = renderWorkbookFallbackHtml(
    {
      ...sampleSpec,
      sources: [
        { title: "Bad JS", uri: "javascript:alert(1)" },
        { title: "Bad Data", uri: "data:text/html,<script>alert(1)</script>" },
      ],
    },
    "editorial",
  );
  assert.ok(!xssFallbackHtml.includes('href="javascript:'), "javascript: URI must never emit href");
  assert.ok(!xssFallbackHtml.includes('href="data:'), "data: URI must never emit href");
  assert.ok(xssFallbackHtml.includes("javascript:alert(1)"), "Unsafe URI should still render as escaped plain text");

  const extracted = extractMarkdownTablesFallback(
    "## Pricing\n| Plan | Price |\n|---|---|\n| Starter | $19 |\n| Pro | $49 |",
    "Pricing",
  );
  assert.equal(extracted.length, 1);
  assert.equal(extracted[0].columns[1].kind, "currency");
  assert.equal(extracted[0].rows.length, 2);

  console.log(`sheets-studio self-check ✓ (${built.requests.length} Sheets API ops, live formulas & Drive fallback verified)`);
}
