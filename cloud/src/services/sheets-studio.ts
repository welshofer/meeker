// Executive Google Sheets Studio — turns any data research query, White Paper, or Research Brief
// into a structured, multi-tab native Google Sheet with Brand Kit styling, frozen headers,
// zebra banding, live Google Sheets summary formulas (=SUM / =AVERAGE / =COUNTA / =HYPERLINK),
// and auto-filing into Google Drive ("Meeker Sheets").
//
// Primary path: Google Sheets API v4 (full multi-tab styled workbook, narrow drive.file scope).
// Zero-fail fallback: Google Drive API v3 HTML-to-Spreadsheet native import when sheets.googleapis.com
// is not yet enabled on the host GCP project.
import assert from "node:assert/strict";
import crypto from "node:crypto";
import { fileURLToPath } from "node:url";
import zlib from "node:zlib";
import { ThinkingLevel } from "@google/genai";
import { askAgent, groundedSearcher } from "../agents/agents";
import type { ActionItemRecord, BrandKit, GroundingSource, ReportStyle, SheetVariant, WhitePaperReport } from "../types";
import { buildResearchPrompt, splitTiers, usesOnlyProjectSources } from "../utils/server-utils";
import { registerStudioJob } from "../utils/resilience";
import { createEvent, createEventActions, emitAdkEvent } from "./adk-events";
import { pickContrastingInkHex, sanitizeBrandKit } from "./brand-kit";
import { emitDecisionTelemetry, gradeResearchSourcesWithDecisions, isDecisionsApiEnabled } from "./decisions";
import { briefSheetReportIdForItem, type DataStore } from "./firebase";
import { notifyUserJobCompletePush } from "./push-notifications";
import { normalizeReportStyle } from "./report-html";
import { emitUserSyncEvent } from "./sync-events";
import { normalizeVisualThemeId, resolveVisualTheme } from "./visual-themes";
import { createGenAIClient, extractUniqueGroundingSources, getCurrentDateContext, resolveGroundingSources } from "./whitepaper";
import {
  gdriveCreateFolder,
  gdriveImportHtmlAsGoogleSheet,
  gdriveMoveFileToFolder,
  gsheetsBatchUpdate,
  gsheetsCreateRichSpreadsheet,
  gsheetsPrepareInPlaceUpdate,
} from "./workspace-tools";
import { buildZipArchive } from "./zip-builder";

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

export interface WorkbookAssumption {
  id: string;
  label: string;
  value: number;
  unit?: string;
  min: number;
  max: number;
  step: number;
  /** Optional header name of a numeric/currency/percent column scaled proportionally by `value / baseValue`. */
  appliesToColumn?: string;
  description?: string;
}

export interface WorkbookSpec {
  title: string;
  subtitle: string;
  keyTakeaways: string[];
  assumptions?: WorkbookAssumption[];
  tabs: SheetTabSpec[];
  sources: GroundingSource[];
}

const MAX_SHEET_VARIANTS = 8;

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

    // Conditional formatting gradient on the primary numeric column when >= 3 rows exist
    const firstNumericColIdx = tab.columns.findIndex(
      c => c.kind === "number" || c.kind === "currency" || c.kind === "percent",
    );
    if (firstNumericColIdx >= 0 && tab.rows.length >= 3) {
      requests.push({
        addConditionalFormatRule: {
          index: 0,
          rule: {
            ranges: [
              {
                sheetId,
                startRowIndex: 1,
                endRowIndex: tab.rows.length + 1,
                startColumnIndex: firstNumericColIdx,
                endColumnIndex: firstNumericColIdx + 1,
              },
            ],
            gradientRule: {
              minpoint: { type: "MIN", color: { red: 0.96, green: 0.98, blue: 0.99 } },
              maxpoint: { type: "MAX", color: { red: 0.81, green: 0.93, blue: 0.89 } },
            },
          },
        },
      });
    }

    // Embedded column chart on the first data tab when >= 2 rows & a numeric series exist
    if (tab === spec.tabs[0] && firstNumericColIdx > 0 && tab.rows.length >= 2) {
      const seriesColIndices = tab.columns
        .map((c, idx) => ({ c, idx }))
        .filter(({ c, idx }) => idx > 0 && (c.kind === "number" || c.kind === "currency" || c.kind === "percent"))
        .slice(0, 2);
      if (seriesColIndices.length > 0) {
        requests.push({
          addChart: {
            chart: {
              spec: {
                title: `${tab.title}: ${seriesColIndices.map(s => s.c.header).join(" vs ")}`.slice(0, 90),
                basicChart: {
                  chartType: "COLUMN",
                  legendPosition: "BOTTOM_LEGEND",
                  headerCount: 1,
                  domains: [
                    {
                      domain: {
                        sourceRange: {
                          sources: [
                            {
                              sheetId,
                              startRowIndex: 0,
                              endRowIndex: Math.min(tab.rows.length + 1, 21),
                              startColumnIndex: 0,
                              endColumnIndex: 1,
                            },
                          ],
                        },
                      },
                    },
                  ],
                  series: seriesColIndices.map(s => ({
                    series: {
                      sourceRange: {
                        sources: [
                          {
                            sheetId,
                            startRowIndex: 0,
                            endRowIndex: Math.min(tab.rows.length + 1, 21),
                            startColumnIndex: s.idx,
                            endColumnIndex: s.idx + 1,
                          },
                        ],
                      },
                    },
                    targetAxis: "LEFT_AXIS",
                  })),
                },
              },
              position: {
                overlayPosition: {
                  anchorCell: { sheetId, rowIndex: 1, columnIndex: colCount + 1 },
                  widthPixels: 520,
                  heightPixels: 320,
                },
              },
            },
          },
        });
      }
    }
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

function escapeXml(s: string): string {
  return String(s ?? "")
    .replace(/[\x00-\x08\x0B\x0C\x0E-\x1F]/g, "")
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&apos;");
}

function xlsxHexArgb(hex: string, fallback = "FF0F2942"): string {
  const clean = hex.replace(/^#/, "").trim().toUpperCase();
  return /^[0-9A-F]{6}$/.test(clean) ? `FF${clean}` : fallback;
}

function xlsxStyleIndexForKind(kind: SheetColumnKind, isFooter = false): number {
  if (isFooter) {
    if (kind === "currency") return 7;
    if (kind === "percent") return 8;
    if (kind === "number") return 9;
    return 6;
  }
  if (kind === "currency") return 3;
  if (kind === "percent") return 4;
  if (kind === "number") return 5;
  return 0;
}

function isXlsxBlankValue(raw: string | number | boolean | null | undefined): boolean {
  if (raw === null || raw === undefined) return true;
  if (typeof raw === "boolean" || typeof raw === "number") return false;
  return escapeXml(sanitizePlainTextCell(String(raw))) === "";
}

function buildXlsxBlankCell(ref: string, styleIdx = 0): string {
  return `<c r="${ref}" s="${styleIdx}"/>`;
}

function buildXlsxInlineStringCell(ref: string, text: string, styleIdx = 0): string {
  const escaped = escapeXml(sanitizePlainTextCell(text));
  if (!escaped) return buildXlsxBlankCell(ref, styleIdx);
  return `<c r="${ref}" t="inlineStr" s="${styleIdx}"><is><t xml:space="preserve">${escaped}</t></is></c>`;
}

function buildXlsxNumberCell(ref: string, num: number, styleIdx = 5): string {
  return `<c r="${ref}" t="n" s="${styleIdx}"><v>${Number.isFinite(num) ? num : 0}</v></c>`;
}

function buildXlsxFormulaCell(ref: string, formula: string, styleIdx = 6, cachedValue?: number): string {
  const cleanFormula = formula.replace(/^=/, "");
  const cachedXml = cachedValue !== undefined && Number.isFinite(cachedValue)
    ? `<v>${cachedValue === 0 ? 0 : cachedValue}</v>`
    : "";
  return `<c r="${ref}" s="${styleIdx}"><f>${escapeXml(cleanFormula)}</f>${cachedXml}</c>`;
}

function computeXlsxColumnCountA(tab: SheetTabSpec, colIdx: number): number {
  let count = 0;
  for (const row of tab.rows) {
    if (!isXlsxBlankValue(row[colIdx])) {
      count++;
    }
  }
  return count;
}

function computeXlsxColumnAggregate(tab: SheetTabSpec, colIdx: number, op: "SUM" | "AVERAGE"): number {
  const col = tab.columns[colIdx];
  if (!col) return 0;
  let sum = 0;
  let count = 0;
  for (const row of tab.rows) {
    const raw = row[colIdx];
    if (isXlsxBlankValue(raw) || typeof raw === "boolean") continue;
    const num = parseNumericCell(raw, col.kind);
    if (num !== null && Number.isFinite(num)) {
      sum += num;
      count++;
    }
  }
  if (count === 0) return 0;
  const result = op === "SUM" ? sum : sum / count;
  if (!Number.isFinite(result)) return 0;
  return result === 0 ? 0 : result;
}

/**
 * Pure-Node OOXML SpreadsheetML (.xlsx) workbook generator using Node's built-in zlib via `buildZipArchive`.
 * Opens natively in Microsoft Excel, Apple Numbers, LibreOffice Calc, and Google Sheets with live formulas,
 * styled headers, frozen top rows, number formats, What-If assumptions, and clickable Verified Sources.
 */
export function buildWorkbookXlsxBuffer(
  spec: WorkbookSpec,
  style: ReportStyle,
  brandKit?: BrandKit,
): Buffer {
  const palette = resolveSheetPalette(style, brandKit);
  const headerBg = xlsxHexArgb(palette.headerBgHex, "FF0F2942");
  const headerFg = xlsxHexArgb(palette.headerFgHex, "FFFFFFFF");
  const footerBg = "FFEEF2F7";

  const sheetDefs: Array<{ name: string; xml: string }> = [];
  const usedXlsxNames = new Set<string>();
  const safeSheetName = (raw: string, fallback: string) => {
    const cleaned = String(raw || fallback)
      .replace(/[:\\/?*[\]']/g, " ")
      .replace(/\s+/g, " ")
      .trim()
      .slice(0, 31) || fallback;
    let candidate = cleaned;
    let n = 2;
    while (usedXlsxNames.has(candidate.toLowerCase())) {
      candidate = `${cleaned.slice(0, 27)} ${n++}`;
    }
    usedXlsxNames.add(candidate.toLowerCase());
    return candidate;
  };

  const summaryName = safeSheetName("Summary & KPIs", "Summary");
  const dataSheetNames = spec.tabs.map((tab, i) => safeSheetName(tab.title, `Data ${i + 1}`));
  const sourcesName = safeSheetName("Verified Sources", "Sources");

  // 1. Summary & KPIs sheet
  {
    const rowsXml: string[] = [];
    let r = 1;
    const pushRow = (cells: string[]) => {
      rowsXml.push(`<row r="${r}">${cells.join("")}</row>`);
      r++;
    };

    pushRow([
      buildXlsxInlineStringCell(`A${r}`, spec.title, 1),
      buildXlsxInlineStringCell(`B${r}`, "", 1),
      buildXlsxInlineStringCell(`C${r}`, "", 1),
    ]);
    pushRow([buildXlsxInlineStringCell(`A${r}`, spec.subtitle || `Generated by Meeker · ${getCurrentDateContext().fullDate}`, 0)]);
    pushRow([]);
    pushRow([
      buildXlsxInlineStringCell(`A${r}`, "Metric / Overview", 2),
      buildXlsxInlineStringCell(`B${r}`, "Value", 2),
      buildXlsxInlineStringCell(`C${r}`, "Notes", 2),
    ]);
    pushRow([
      buildXlsxInlineStringCell(`A${r}`, "Data Tabs", 6),
      buildXlsxNumberCell(`B${r}`, spec.tabs.length, 5),
      buildXlsxInlineStringCell(`C${r}`, dataSheetNames.join(", "), 0),
    ]);

    const primaryTab = spec.tabs[0];
    const primarySheetRef = primaryTab ? `'${dataSheetNames[0].replace(/'/g, "''")}'` : "";
    if (primaryTab && primaryTab.rows.length > 0) {
      pushRow([
        buildXlsxInlineStringCell(`A${r}`, `Records in ${primaryTab.title}`, 6),
        buildXlsxFormulaCell(
          `B${r}`,
          `COUNTA(${primarySheetRef}!A2:A${primaryTab.rows.length + 1})`,
          9,
          computeXlsxColumnCountA(primaryTab, 0),
        ),
        buildXlsxInlineStringCell(`C${r}`, "Live Excel formula linked to primary data tab", 0),
      ]);
      let addedKpis = 0;
      for (let c = 0; c < primaryTab.columns.length && addedKpis < 3; c++) {
        const col = primaryTab.columns[c];
        if (col.kind !== "number" && col.kind !== "currency" && col.kind !== "percent") continue;
        const colLetter = columnIndexToLetter(c);
        const op = col.summaryOp === "sum" ? "SUM" : "AVERAGE";
        pushRow([
          buildXlsxInlineStringCell(`A${r}`, `${op === "SUM" ? "Total" : "Average"} ${col.header}`, 6),
          buildXlsxFormulaCell(
            `B${r}`,
            `IFERROR(${op}(${primarySheetRef}!${colLetter}2:${colLetter}${primaryTab.rows.length + 1}),0)`,
            xlsxStyleIndexForKind(col.kind, true),
            computeXlsxColumnAggregate(primaryTab, c, op),
          ),
          buildXlsxInlineStringCell(`C${r}`, `Live ${op} formula from ${primaryTab.title}`, 0),
        ]);
        addedKpis++;
      }
    }

    pushRow([
      buildXlsxInlineStringCell(`A${r}`, "Verified Sources", 6),
      buildXlsxNumberCell(`B${r}`, spec.sources.length, 5),
      buildXlsxInlineStringCell(`C${r}`, `See ${sourcesName} tab`, 0),
    ]);

    if (spec.assumptions && spec.assumptions.length > 0) {
      pushRow([]);
      pushRow([
        buildXlsxInlineStringCell(`A${r}`, "What-If Assumption", 2),
        buildXlsxInlineStringCell(`B${r}`, "Baseline Value", 2),
        buildXlsxInlineStringCell(`C${r}`, "Range & Target Column", 2),
      ]);
      for (const a of spec.assumptions) {
        pushRow([
          buildXlsxInlineStringCell(`A${r}`, a.label, 6),
          buildXlsxNumberCell(`B${r}`, a.value, 5),
          buildXlsxInlineStringCell(`C${r}`, `${a.min}–${a.max}${a.unit ? ` ${a.unit}` : ""}${a.appliesToColumn ? ` · scales ${a.appliesToColumn}` : ""}`, 0),
        ]);
      }
    }

    if (spec.keyTakeaways.length > 0) {
      pushRow([]);
      pushRow([
        buildXlsxInlineStringCell(`A${r}`, "Key Takeaways", 2),
        buildXlsxInlineStringCell(`B${r}`, "", 2),
        buildXlsxInlineStringCell(`C${r}`, "", 2),
      ]);
      for (let i = 0; i < spec.keyTakeaways.slice(0, 6).length; i++) {
        pushRow([
          buildXlsxInlineStringCell(`A${r}`, `${i + 1}.`, 6),
          buildXlsxInlineStringCell(`B${r}`, spec.keyTakeaways[i], 0),
        ]);
      }
    }

    const xml = `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
  <cols>
    <col min="1" max="1" width="32" customWidth="1"/>
    <col min="2" max="2" width="46" customWidth="1"/>
    <col min="3" max="3" width="40" customWidth="1"/>
  </cols>
  <sheetData>${rowsXml.join("")}</sheetData>
</worksheet>`;
    sheetDefs.push({ name: summaryName, xml });
  }

  // 2. Data tabs
  spec.tabs.forEach((tab, tabIdx) => {
    const colCount = Math.max(1, tab.columns.length);
    const lastColLetter = columnIndexToLetter(colCount - 1);
    const colsXml = tab.columns
      .map((c, idx) => {
        const w = Math.max(14, Math.min(44, Math.round((c.header.length + 6) * 1.25)));
        return `<col min="${idx + 1}" max="${idx + 1}" width="${w}" customWidth="1"/>`;
      })
      .join("");
    const rowsXml: string[] = [];

    // Header row (r=1)
    const headerCells = tab.columns.map((c, idx) =>
      buildXlsxInlineStringCell(`${columnIndexToLetter(idx)}1`, c.header, 2),
    );
    rowsXml.push(`<row r="1">${headerCells.join("")}</row>`);

    // Data rows (r=2..N+1)
    tab.rows.forEach((row, rowIdx) => {
      const rNum = rowIdx + 2;
      const cells = tab.columns.map((col, colIdx) => {
        const ref = `${columnIndexToLetter(colIdx)}${rNum}`;
        const raw = row[colIdx];
        if (isXlsxBlankValue(raw)) {
          return buildXlsxBlankCell(ref, 0);
        }
        if (typeof raw === "boolean") {
          return buildXlsxInlineStringCell(ref, raw ? "Yes" : "No", 0);
        }
        const num = parseNumericCell(raw, col.kind);
        if (num !== null) {
          return buildXlsxNumberCell(ref, num, xlsxStyleIndexForKind(col.kind, false));
        }
        return buildXlsxInlineStringCell(ref, String(raw), 0);
      });
      rowsXml.push(`<row r="${rNum}">${cells.join("")}</row>`);
    });

    // Live summary footer row
    const hasNumericSummary =
      tab.rows.length >= 2 &&
      tab.columns.some(c => c.kind === "number" || c.kind === "currency" || c.kind === "percent");
    if (hasNumericSummary) {
      const footerRowNum = tab.rows.length + 2;
      const footerCells = tab.columns.map((col, idx) => {
        const colLetter = columnIndexToLetter(idx);
        const ref = `${colLetter}${footerRowNum}`;
        if (idx === 0) {
          return buildXlsxInlineStringCell(ref, "Summary / Avg", 6);
        }
        if (col.kind === "number" || col.kind === "currency" || col.kind === "percent") {
          const op = col.summaryOp === "sum" ? "SUM" : "AVERAGE";
          return buildXlsxFormulaCell(
            ref,
            `IFERROR(${op}(${colLetter}2:${colLetter}${tab.rows.length + 1}),0)`,
            xlsxStyleIndexForKind(col.kind, true),
            computeXlsxColumnAggregate(tab, idx, op),
          );
        }
        return buildXlsxBlankCell(ref, 6);
      });
      rowsXml.push(`<row r="${footerRowNum}">${footerCells.join("")}</row>`);
    }

    const xml = `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
  <sheetViews>
    <sheetView workbookViewId="0">
      <pane ySplit="1" topLeftCell="A2" activePane="bottomLeft" state="frozen"/>
    </sheetView>
  </sheetViews>
  <cols>${colsXml}</cols>
  <sheetData>${rowsXml.join("")}</sheetData>
  <autoFilter ref="A1:${lastColLetter}${Math.max(2, tab.rows.length + 1)}"/>
</worksheet>`;
    sheetDefs.push({ name: dataSheetNames[tabIdx], xml });
  });

  // 3. Verified Sources sheet
  {
    const rowsXml: string[] = [
      `<row r="1">${buildXlsxInlineStringCell("A1", "#", 2)}${buildXlsxInlineStringCell("B1", "Verified Source", 2)}${buildXlsxInlineStringCell("C1", "URL", 2)}</row>`,
    ];
    spec.sources.slice(0, 30).forEach((s, idx) => {
      const rNum = idx + 2;
      rowsXml.push(
        `<row r="${rNum}">${buildXlsxNumberCell(`A${rNum}`, idx + 1, 5)}${buildXlsxInlineStringCell(`B${rNum}`, s.title || s.uri, 0)}${buildXlsxInlineStringCell(`C${rNum}`, s.uri, 0)}</row>`,
      );
    });
    const xml = `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
  <sheetViews><sheetView workbookViewId="0"><pane ySplit="1" topLeftCell="A2" activePane="bottomLeft" state="frozen"/></sheetView></sheetViews>
  <cols>
    <col min="1" max="1" width="8" customWidth="1"/>
    <col min="2" max="2" width="42" customWidth="1"/>
    <col min="3" max="3" width="60" customWidth="1"/>
  </cols>
  <sheetData>${rowsXml.join("")}</sheetData>
</worksheet>`;
    sheetDefs.push({ name: sourcesName, xml });
  }

  const contentTypesXml = `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
  <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
  <Default Extension="xml" ContentType="application/xml"/>
  <Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>
  <Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/>
  ${sheetDefs.map((_, i) => `<Override PartName="/xl/worksheets/sheet${i + 1}.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>`).join("\n  ")}
</Types>`;

  const rootRelsXml = `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/>
</Relationships>`;

  const workbookXml = `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
  <sheets>
    ${sheetDefs.map((s, i) => `<sheet name="${escapeXml(s.name)}" sheetId="${i + 1}" r:id="rId${i + 1}"/>`).join("\n    ")}
  </sheets>
  <calcPr fullCalcOnLoad="1"/>
</workbook>`;

  const workbookRelsXml = `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  ${sheetDefs.map((_, i) => `<Relationship Id="rId${i + 1}" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet${i + 1}.xml"/>`).join("\n  ")}
  <Relationship Id="rId${sheetDefs.length + 1}" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>
</Relationships>`;

  // Cell style xf indices:
  // 0: default text | 1: title banner | 2: column header | 3: currency | 4: percent | 5: number
  // 6: bold summary text | 7: bold summary currency | 8: bold summary percent | 9: bold summary number
  const stylesXml = `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
  <numFmts count="3">
    <numFmt numFmtId="164" formatCode="$#,##0"/>
    <numFmt numFmtId="165" formatCode="0.0%"/>
    <numFmt numFmtId="166" formatCode="#,##0.##"/>
  </numFmts>
  <fonts count="4">
    <font><sz val="10"/><name val="Calibri"/></font>
    <font><b/><sz val="14"/><color rgb="${headerFg}"/><name val="Calibri"/></font>
    <font><b/><sz val="10"/><color rgb="${headerFg}"/><name val="Calibri"/></font>
    <font><b/><sz val="10"/><color rgb="FF111827"/><name val="Calibri"/></font>
  </fonts>
  <fills count="4">
    <fill><patternFill patternType="none"/></fill>
    <fill><patternFill patternType="gray125"/></fill>
    <fill><patternFill patternType="solid"><fgColor rgb="${headerBg}"/></patternFill></fill>
    <fill><patternFill patternType="solid"><fgColor rgb="${footerBg}"/></patternFill></fill>
  </fills>
  <borders count="1"><border><left/><right/><top/><bottom/><diagonal/></border></borders>
  <cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs>
  <cellXfs count="10">
    <xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/>
    <xf numFmtId="0" fontId="1" fillId="2" borderId="0" xfId="0" applyFont="1" applyFill="1"/>
    <xf numFmtId="0" fontId="2" fillId="2" borderId="0" xfId="0" applyFont="1" applyFill="1"/>
    <xf numFmtId="164" fontId="0" fillId="0" borderId="0" xfId="0" applyNumberFormat="1"/>
    <xf numFmtId="165" fontId="0" fillId="0" borderId="0" xfId="0" applyNumberFormat="1"/>
    <xf numFmtId="166" fontId="0" fillId="0" borderId="0" xfId="0" applyNumberFormat="1"/>
    <xf numFmtId="0" fontId="3" fillId="3" borderId="0" xfId="0" applyFont="1" applyFill="1"/>
    <xf numFmtId="164" fontId="3" fillId="3" borderId="0" xfId="0" applyFont="1" applyFill="1" applyNumberFormat="1"/>
    <xf numFmtId="165" fontId="3" fillId="3" borderId="0" xfId="0" applyFont="1" applyFill="1" applyNumberFormat="1"/>
    <xf numFmtId="166" fontId="3" fillId="3" borderId="0" xfId="0" applyFont="1" applyFill="1" applyNumberFormat="1"/>
  </cellXfs>
</styleSheet>`;

  return buildZipArchive([
    { name: "[Content_Types].xml", data: contentTypesXml },
    { name: "_rels/.rels", data: rootRelsXml },
    { name: "xl/workbook.xml", data: workbookXml },
    { name: "xl/_rels/workbook.xml.rels", data: workbookRelsXml },
    { name: "xl/styles.xml", data: stylesXml },
    ...sheetDefs.map((s, i) => ({ name: `xl/worksheets/sheet${i + 1}.xml`, data: s.xml })),
  ]);
}

function escapeCsvCell(raw: string | number | boolean | null | undefined): string {
  const str = raw === null || raw === undefined
    ? ""
    : typeof raw === "number" || typeof raw === "boolean"
      ? String(raw)
      : sanitizePlainTextCell(String(raw));
  if (/[",\r\n]/.test(str)) {
    return `"${str.replace(/"/g, '""')}"`;
  }
  return str;
}

/**
 * Exports a single data tab (default: tab 0) as RFC 4180 CSV with spreadsheet formula-injection protection.
 */
export function exportWorkbookCsv(spec: WorkbookSpec, tabIndex = 0): { csv: string; tabTitle: string } {
  const safeIdx = Math.max(0, Math.min(Math.max(0, spec.tabs.length - 1), Math.floor(tabIndex || 0)));
  const tab = spec.tabs[safeIdx];
  if (!tab) {
    return { csv: "", tabTitle: spec.title || "Workbook" };
  }
  const lines: string[] = [];
  lines.push(tab.columns.map(c => escapeCsvCell(c.header)).join(","));
  for (const row of tab.rows) {
    lines.push(tab.columns.map((_, idx) => escapeCsvCell(row[idx])).join(","));
  }
  return { csv: `${lines.join("\r\n")}\r\n`, tabTitle: tab.title };
}

function safeJsonForHtmlScript(value: unknown): string {
  return JSON.stringify(value)
    .replace(/</g, "\\u003c")
    .replace(/>/g, "\\u003e")
    .replace(/&/g, "\\u0026")
    .replace(/\u2028/g, "\\u2028")
    .replace(/\u2029/g, "\\u2029");
}

/**
 * Renders a self-contained, zero-CDN, nonce-CSP interactive HTML Data Workbook Explorer
 * with multi-tab switching, live search & column sorting, inline sparkline bars, and
 * real-time What-If sensitivity sliders (pure arithmetic — zero `eval` / `new Function`).
 */
export function renderWorkbookInteractiveHtml(
  spec: WorkbookSpec,
  opts: {
    style: ReportStyle;
    brandKit?: BrandKit;
    visualThemeId?: string;
    cspNonce: string;
    googleSheetUrl?: string;
  },
): string {
  const palette = resolveSheetPalette(opts.style, opts.brandKit);
  const theme = resolveVisualTheme(opts.visualThemeId, opts.style);
  const accentHex = opts.brandKit?.enabled ? palette.accentHex : theme.accentHex;
  const headerBg = palette.headerBgHex;
  const headerFg = palette.headerFgHex;
  const safeSheetHref = opts.googleSheetUrl && /^https?:\/\//i.test(opts.googleSheetUrl.trim())
    ? opts.googleSheetUrl.trim()
    : "";

  const payload = {
    title: spec.title,
    subtitle: spec.subtitle,
    keyTakeaways: spec.keyTakeaways,
    assumptions: spec.assumptions || [],
    tabs: spec.tabs,
    sources: spec.sources.map(s => ({
      title: s.title || s.uri,
      uri: /^https?:\/\//i.test(String(s.uri || "").trim()) ? String(s.uri).trim() : "",
    })),
  };

  return `<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8" />
<meta name="viewport" content="width=device-width,initial-scale=1" />
<title>${escapeHtml(spec.title)} — Meeker Data Workbook</title>
<style>
  :root {
    --bg: #F8FAFC;
    --card: #FFFFFF;
    --ink: #0F172A;
    --muted: #64748B;
    --border: rgba(148,163,184,0.28);
    --accent: ${escapeHtml(accentHex)};
    --header-bg: ${escapeHtml(headerBg)};
    --header-fg: ${escapeHtml(headerFg)};
    --stripe: ${escapeHtml(palette.stripeHex)};
  }
  @media (prefers-color-scheme: dark) {
    :root {
      --bg: #0B1120;
      --card: #111827;
      --ink: #F1F5F9;
      --muted: #94A3B8;
      --border: rgba(148,163,184,0.22);
      --stripe: rgba(30,41,59,0.55);
    }
  }
  * { box-sizing: border-box; }
  body { margin: 0; font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", Inter, system-ui, sans-serif; background: var(--bg); color: var(--ink); line-height: 1.45; }
  .wrap { max-width: 1120px; margin: 0 auto; padding: 24px 18px 56px; }
  .hero { background: var(--header-bg); color: var(--header-fg); border-radius: 16px; padding: 22px 24px; margin-bottom: 18px; display: flex; flex-wrap: wrap; justify-content: space-between; align-items: flex-start; gap: 12px; }
  .hero h1 { margin: 0 0 6px; font-size: 1.45rem; letter-spacing: -0.02em; }
  .hero p { margin: 0; opacity: 0.85; font-size: 0.92rem; }
  .hero-actions { display: flex; gap: 8px; flex-wrap: wrap; }
  .btn { display: inline-flex; align-items: center; gap: 6px; padding: 8px 13px; border-radius: 9px; font-size: 0.84rem; font-weight: 600; text-decoration: none; border: 1px solid rgba(255,255,255,0.25); background: rgba(255,255,255,0.14); color: var(--header-fg); cursor: pointer; }
  .btn:hover { background: rgba(255,255,255,0.22); }
  .kpis { display: grid; grid-template-columns: repeat(auto-fit, minmax(180px, 1fr)); gap: 12px; margin-bottom: 18px; }
  .kpi { background: var(--card); border: 1px solid var(--border); border-radius: 12px; padding: 13px 15px; }
  .kpi-label { font-size: 0.74rem; text-transform: uppercase; letter-spacing: 0.06em; color: var(--muted); font-weight: 700; }
  .kpi-val { font-size: 1.32rem; font-weight: 800; margin-top: 4px; font-variant-numeric: tabular-nums; color: var(--ink); }
  .card { background: var(--card); border: 1px solid var(--border); border-radius: 14px; padding: 16px 18px; margin-bottom: 16px; }
  .whatif-grid { display: grid; grid-template-columns: repeat(auto-fit, minmax(240px, 1fr)); gap: 14px; margin-top: 10px; }
  .slider-box { padding: 10px 12px; border-radius: 10px; border: 1px solid var(--border); background: var(--bg); }
  .slider-head { display: flex; justify-content: space-between; font-size: 0.84rem; font-weight: 600; margin-bottom: 6px; }
  .slider-box input[type="range"] { width: 100%; accent-color: var(--accent); }
  .slider-desc { font-size: 0.76rem; color: var(--muted); margin-top: 4px; }
  .toolbar { display: flex; flex-wrap: wrap; justify-content: space-between; align-items: center; gap: 10px; margin-bottom: 12px; }
  .tabs { display: flex; flex-wrap: wrap; gap: 6px; }
  .tab-btn { padding: 7px 13px; border-radius: 999px; border: 1px solid var(--border); background: var(--card); color: var(--ink); font-size: 0.84rem; font-weight: 600; cursor: pointer; }
  .tab-btn.active { background: var(--accent); border-color: var(--accent); color: #FFFFFF; }
  .search { padding: 8px 12px; border-radius: 10px; border: 1px solid var(--border); background: var(--bg); color: var(--ink); min-width: 220px; font-size: 0.86rem; }
  .table-wrap { overflow-x: auto; border: 1px solid var(--border); border-radius: 12px; }
  table { width: 100%; border-collapse: collapse; font-size: 0.86rem; }
  th { background: var(--header-bg); color: var(--header-fg); text-align: left; padding: 10px 12px; font-weight: 700; white-space: nowrap; cursor: pointer; user-select: none; }
  th.num, td.num { text-align: right; font-variant-numeric: tabular-nums; }
  td { padding: 9px 12px; border-top: 1px solid var(--border); vertical-align: middle; }
  tbody tr:nth-child(even) { background: var(--stripe); }
  tfoot td { font-weight: 700; background: var(--bg); border-top: 2px solid var(--border); }
  .bar-cell { display: inline-flex; align-items: center; gap: 8px; justify-content: flex-end; width: 100%; }
  .bar-track { width: 54px; height: 6px; border-radius: 999px; background: var(--border); overflow: hidden; flex-shrink: 0; }
  .bar-fill { height: 100%; border-radius: 999px; background: var(--accent); }
  .takeaways { margin: 8px 0 0; padding-left: 18px; }
  .takeaways li { margin-bottom: 5px; font-size: 0.9rem; }
  .section-title { font-size: 0.8rem; font-weight: 800; letter-spacing: 0.06em; text-transform: uppercase; color: var(--muted); margin: 0 0 8px; }
  .reset-link { background: none; border: none; color: var(--accent); font-size: 0.8rem; font-weight: 600; cursor: pointer; padding: 0; }
  @media print { .hero-actions, .toolbar, .whatif-card { display: none !important; } body { background: #FFFFFF; color: #000000; } }
</style>
</head>
<body>
<div class="wrap">
  <header class="hero">
    <div>
      <h1>${escapeHtml(spec.title)}</h1>
      <p>${escapeHtml(spec.subtitle)}</p>
    </div>
    <div class="hero-actions">
      ${safeSheetHref ? `<a class="btn" href="${escapeHtml(safeSheetHref)}" target="_blank" rel="noopener noreferrer">Open in Google Sheets ↗</a>` : ""}
      <button type="button" class="btn" id="btn-print">Print / PDF</button>
    </div>
  </header>

  <section class="kpis" id="kpi-grid"></section>

  <section class="card whatif-card" id="whatif-card" hidden>
    <div style="display:flex;justify-content:space-between;align-items:center;">
      <h2 class="section-title" style="margin:0;">What-If Sensitivity Model</h2>
      <button type="button" class="reset-link" id="btn-reset-whatif">Reset Baseline</button>
    </div>
    <div class="whatif-grid" id="whatif-grid"></div>
  </section>

  <section class="card">
    <div class="toolbar">
      <div class="tabs" id="tab-bar"></div>
      <input class="search" id="search-input" type="search" placeholder="Filter rows..." aria-label="Filter table rows" />
    </div>
    <div class="table-wrap" id="table-container"></div>
  </section>

  ${spec.keyTakeaways.length > 0 ? `<section class="card"><h2 class="section-title">Key Takeaways</h2><ul class="takeaways">${spec.keyTakeaways.map(t => `<li>${escapeHtml(t)}</li>`).join("")}</ul></section>` : ""}
</div>

<script nonce="${escapeHtml(opts.cspNonce)}">
(function() {
  const DATA = ${safeJsonForHtmlScript(payload)};
  const state = {
    activeTab: 0,
    search: "",
    sortCol: -1,
    sortAsc: true,
    assumptions: Object.fromEntries((DATA.assumptions || []).map(a => [a.id, Number(a.value) || 0])),
  };

  function parseNum(raw, kind) {
    if (typeof raw === "number" && Number.isFinite(raw)) return raw;
    if (typeof raw !== "string") return null;
    const t = raw.trim();
    if (!t) return null;
    if (kind === "percent") {
      const m = t.match(/^(-?[\\d,.]+)\\s*%$/);
      if (m) { const n = Number(m[1].replace(/,/g, "")); if (Number.isFinite(n)) return n / 100; }
    }
    const cleaned = t.replace(/[$,\\s]/g, "");
    if (/^-?\\d+(?:\\.\\d+)?$/.test(cleaned)) {
      const n = Number(cleaned);
      if (Number.isFinite(n)) return n;
    }
    return null;
  }

  function formatVal(val, kind) {
    if (typeof val !== "number" || !Number.isFinite(val)) return String(val ?? "");
    if (kind === "currency") return new Intl.NumberFormat(undefined, { style: "currency", currency: "USD", maximumFractionDigits: 0 }).format(val);
    if (kind === "percent") return (val * 100).toFixed(1) + "%";
    return new Intl.NumberFormat(undefined, { maximumFractionDigits: 2 }).format(val);
  }

  function scaleFactorForColumn(header) {
    let factor = 1;
    const norm = String(header || "").toLowerCase();
    for (const a of (DATA.assumptions || [])) {
      if (!a.appliesToColumn) continue;
      if (norm.includes(String(a.appliesToColumn).toLowerCase()) || String(a.appliesToColumn).toLowerCase().includes(norm)) {
        const base = Number(a.value);
        const cur = Number(state.assumptions[a.id]);
        if (Number.isFinite(base) && base !== 0 && Number.isFinite(cur)) {
          factor *= cur / base;
        }
      }
    }
    return factor;
  }

  function computeRows(tab) {
    return (tab.rows || []).map(row => tab.columns.map((col, idx) => {
      const raw = row[idx];
      if (col.kind === "number" || col.kind === "currency" || col.kind === "percent") {
        const n = parseNum(raw, col.kind);
        if (n !== null) return n * scaleFactorForColumn(col.header);
      }
      return raw ?? "";
    }));
  }

  function renderKpis() {
    const grid = document.getElementById("kpi-grid");
    grid.textContent = "";
    const primary = DATA.tabs[0];
    const items = [{ label: "Data Tabs", val: String(DATA.tabs.length) }];
    if (primary) {
      const rows = computeRows(primary);
      items.push({ label: primary.title + " Rows", val: String(rows.length) });
      let added = 0;
      for (let c = 0; c < primary.columns.length && added < 3; c++) {
        const col = primary.columns[c];
        if (col.kind !== "number" && col.kind !== "currency" && col.kind !== "percent") continue;
        const nums = rows.map(r => r[c]).filter(v => typeof v === "number" && Number.isFinite(v));
        if (!nums.length) continue;
        const sum = nums.reduce((a, b) => a + b, 0);
        const metric = col.summaryOp === "sum" ? sum : sum / nums.length;
        items.push({
          label: (col.summaryOp === "sum" ? "Total " : "Avg ") + col.header,
          val: formatVal(metric, col.kind),
        });
        added++;
      }
    }
    for (const item of items) {
      const div = document.createElement("div");
      div.className = "kpi";
      const lbl = document.createElement("div");
      lbl.className = "kpi-label";
      lbl.textContent = item.label;
      const val = document.createElement("div");
      val.className = "kpi-val";
      val.textContent = item.val;
      div.appendChild(lbl);
      div.appendChild(val);
      grid.appendChild(div);
    }
  }

  function renderWhatIf() {
    const card = document.getElementById("whatif-card");
    const grid = document.getElementById("whatif-grid");
    if (!DATA.assumptions || !DATA.assumptions.length) { card.hidden = true; return; }
    card.hidden = false;
    grid.textContent = "";
    for (const a of DATA.assumptions) {
      const box = document.createElement("div");
      box.className = "slider-box";
      const head = document.createElement("div");
      head.className = "slider-head";
      const nameSpan = document.createElement("span");
      nameSpan.textContent = a.label;
      const valSpan = document.createElement("span");
      valSpan.textContent = String(state.assumptions[a.id]) + (a.unit ? " " + a.unit : "");
      head.appendChild(nameSpan);
      head.appendChild(valSpan);
      const input = document.createElement("input");
      input.type = "range";
      input.min = String(a.min);
      input.max = String(a.max);
      input.step = String(a.step || 1);
      input.value = String(state.assumptions[a.id]);
      input.addEventListener("input", () => {
        state.assumptions[a.id] = Number(input.value);
        valSpan.textContent = String(state.assumptions[a.id]) + (a.unit ? " " + a.unit : "");
        renderKpis();
        renderTable();
      });
      box.appendChild(head);
      box.appendChild(input);
      if (a.description || a.appliesToColumn) {
        const desc = document.createElement("div");
        desc.className = "slider-desc";
        desc.textContent = a.description || ("Scales " + a.appliesToColumn);
        box.appendChild(desc);
      }
      grid.appendChild(box);
    }
  }

  function renderTabs() {
    const bar = document.getElementById("tab-bar");
    bar.textContent = "";
    const labels = [...DATA.tabs.map(t => t.title), "Verified Sources (" + DATA.sources.length + ")"];
    labels.forEach((label, idx) => {
      const btn = document.createElement("button");
      btn.type = "button";
      btn.className = "tab-btn" + (state.activeTab === idx ? " active" : "");
      btn.textContent = label;
      btn.addEventListener("click", () => {
        state.activeTab = idx;
        state.sortCol = -1;
        renderTabs();
        renderTable();
      });
      bar.appendChild(btn);
    });
  }

  function renderTable() {
    const container = document.getElementById("table-container");
    container.textContent = "";
    const table = document.createElement("table");
    const thead = document.createElement("thead");
    const tbody = document.createElement("tbody");

    if (state.activeTab >= DATA.tabs.length) {
      const tr = document.createElement("tr");
      ["#", "Source", "Link"].forEach(h => { const th = document.createElement("th"); th.textContent = h; tr.appendChild(th); });
      thead.appendChild(tr);
      const q = state.search.toLowerCase();
      DATA.sources.forEach((s, i) => {
        if (q && !(s.title + " " + s.uri).toLowerCase().includes(q)) return;
        const r = document.createElement("tr");
        const c1 = document.createElement("td"); c1.textContent = String(i + 1);
        const c2 = document.createElement("td"); c2.textContent = s.title;
        const c3 = document.createElement("td");
        if (s.uri) {
          const a = document.createElement("a");
          a.href = s.uri; a.target = "_blank"; a.rel = "noopener noreferrer"; a.textContent = s.uri;
          c3.appendChild(a);
        } else { c3.textContent = "—"; }
        r.appendChild(c1); r.appendChild(c2); r.appendChild(c3);
        tbody.appendChild(r);
      });
      table.appendChild(thead); table.appendChild(tbody); container.appendChild(table);
      return;
    }

    const tab = DATA.tabs[state.activeTab];
    if (!tab) return;
    let rows = computeRows(tab);
    const q = state.search.toLowerCase();
    if (q) {
      rows = rows.filter(r => r.some(cell => String(cell ?? "").toLowerCase().includes(q)));
    }
    if (state.sortCol >= 0 && state.sortCol < tab.columns.length) {
      const col = state.sortCol;
      const dir = state.sortAsc ? 1 : -1;
      rows = rows.slice().sort((a, b) => {
        const va = a[col]; const vb = b[col];
        if (typeof va === "number" && typeof vb === "number") return (va - vb) * dir;
        return String(va ?? "").localeCompare(String(vb ?? "")) * dir;
      });
    }

    const maxByCol = tab.columns.map((col, idx) => {
      if (col.kind !== "number" && col.kind !== "currency" && col.kind !== "percent") return 0;
      return rows.reduce((m, r) => typeof r[idx] === "number" ? Math.max(m, Math.abs(r[idx])) : m, 0);
    });

    const htr = document.createElement("tr");
    tab.columns.forEach((col, idx) => {
      const th = document.createElement("th");
      const isNum = col.kind === "number" || col.kind === "currency" || col.kind === "percent";
      if (isNum) th.className = "num";
      const arrow = state.sortCol === idx ? (state.sortAsc ? " ↑" : " ↓") : "";
      th.textContent = col.header + arrow;
      th.addEventListener("click", () => {
        if (state.sortCol === idx) state.sortAsc = !state.sortAsc;
        else { state.sortCol = idx; state.sortAsc = true; }
        renderTable();
      });
      htr.appendChild(th);
    });
    thead.appendChild(htr);

    rows.forEach(r => {
      const tr = document.createElement("tr");
      tab.columns.forEach((col, idx) => {
        const td = document.createElement("td");
        const val = r[idx];
        const isNum = col.kind === "number" || col.kind === "currency" || col.kind === "percent";
        if (isNum && typeof val === "number") {
          td.className = "num";
          const wrap = document.createElement("div");
          wrap.className = "bar-cell";
          const span = document.createElement("span");
          span.textContent = formatVal(val, col.kind);
          wrap.appendChild(span);
          if (maxByCol[idx] > 0) {
            const track = document.createElement("span");
            track.className = "bar-track";
            const fill = document.createElement("span");
            fill.className = "bar-fill";
            fill.style.width = Math.max(4, Math.min(100, Math.round((Math.abs(val) / maxByCol[idx]) * 100))) + "%";
            track.appendChild(fill);
            wrap.appendChild(track);
          }
          td.appendChild(wrap);
        } else {
          td.textContent = String(val ?? "");
        }
        tr.appendChild(td);
      });
      tbody.appendChild(tr);
    });

    table.appendChild(thead);
    table.appendChild(tbody);

    if (rows.length >= 2 && tab.columns.some(c => c.kind === "number" || c.kind === "currency" || c.kind === "percent")) {
      const tfoot = document.createElement("tfoot");
      const ftr = document.createElement("tr");
      tab.columns.forEach((col, idx) => {
        const td = document.createElement("td");
        if (idx === 0) { td.textContent = "Summary / Avg"; }
        else if (col.kind === "number" || col.kind === "currency" || col.kind === "percent") {
          td.className = "num";
          const nums = rows.map(r => r[idx]).filter(v => typeof v === "number" && Number.isFinite(v));
          if (nums.length) {
            const total = nums.reduce((a, b) => a + b, 0);
            td.textContent = formatVal(col.summaryOp === "sum" ? total : total / nums.length, col.kind);
          }
        }
        ftr.appendChild(td);
      });
      tfoot.appendChild(ftr);
      table.appendChild(tfoot);
    }

    container.appendChild(table);
  }

  document.getElementById("search-input").addEventListener("input", e => {
    state.search = e.target.value || "";
    renderTable();
  });
  document.getElementById("btn-reset-whatif").addEventListener("click", () => {
    for (const a of (DATA.assumptions || [])) state.assumptions[a.id] = Number(a.value) || 0;
    renderWhatIf(); renderKpis(); renderTable();
  });
  document.getElementById("btn-print").addEventListener("click", () => window.print());

  renderWhatIf();
  renderKpis();
  renderTabs();
  renderTable();
})();
</script>
</body>
</html>`;
}

export function getSheetVariant(report: WhitePaperReport, variantId?: string): SheetVariant | undefined {
  const variants = Array.isArray(report.sheetVariants) ? report.sheetVariants : [];
  if (variants.length > 0) {
    if (variantId) {
      const found = variants.find(v => v.id === variantId || v.sheetId === variantId);
      if (found) return found;
    }
    return variants[variants.length - 1];
  }
  if (report.googleSheetUrl || report.googleSheetSpecAssetId) {
    return {
      id: report.googleSheetId || "sheet-legacy",
      sheetId: report.googleSheetId,
      sheetUrl: report.googleSheetUrl,
      folderUrl: report.googleSheetFolderUrl,
      title: report.googleSheetTitle || report.title,
      style: report.style,
      visualThemeId: report.googleSheetThemeId,
      tabCount: report.googleSheetTabCount || 1,
      rowCount: report.googleSheetRowCount || 0,
      specAssetId: report.googleSheetSpecAssetId || SHEET_WORKBOOK_BLOB_ID,
      xlsxAssetId: report.googleSheetXlsxAssetId,
      htmlAssetId: report.googleSheetHtmlAssetId,
      syncedToGoogleSheets: Boolean(report.googleSheetUrl),
      createdAt: report.exportedToSheetsAt || report.updatedAt,
    };
  }
  return undefined;
}

function buildNextSheetVariants(
  report: WhitePaperReport,
  next: SheetVariant,
  replaceVariantId?: string,
): SheetVariant[] {
  const existing: SheetVariant[] = Array.isArray(report.sheetVariants) && report.sheetVariants.length > 0
    ? [...report.sheetVariants]
    : report.googleSheetUrl
      ? [
          {
            id: report.googleSheetId || "sheet-legacy",
            sheetId: report.googleSheetId,
            sheetUrl: report.googleSheetUrl,
            folderUrl: report.googleSheetFolderUrl,
            title: report.googleSheetTitle || report.title,
            style: report.style,
            visualThemeId: report.googleSheetThemeId,
            tabCount: report.googleSheetTabCount || 1,
            rowCount: report.googleSheetRowCount || 0,
            specAssetId: report.googleSheetSpecAssetId || SHEET_WORKBOOK_BLOB_ID,
            xlsxAssetId: report.googleSheetXlsxAssetId,
            htmlAssetId: report.googleSheetHtmlAssetId,
            syncedToGoogleSheets: true,
            createdAt: report.exportedToSheetsAt || report.updatedAt,
          },
        ]
      : [];

  if (replaceVariantId) {
    const idx = existing.findIndex(v => v.id === replaceVariantId || v.sheetId === replaceVariantId);
    if (idx >= 0) {
      existing[idx] = next;
      return existing.slice(-MAX_SHEET_VARIANTS);
    }
  }
  const deduped = existing.filter(v => v.id !== next.id);
  deduped.push(next);
  return deduped.slice(-MAX_SHEET_VARIANTS);
}

export async function getStoredWorkbookSpec(opts: {
  store: DataStore;
  userId: string;
  report: WhitePaperReport;
  variantId?: string;
}): Promise<{ variant: SheetVariant; spec: WorkbookSpec } | null> {
  const variant = getSheetVariant(opts.report, opts.variantId);
  if (!variant) return null;
  const candidateIds = [variant.specAssetId, opts.report.googleSheetSpecAssetId, SHEET_WORKBOOK_BLOB_ID]
    .filter((id): id is string => Boolean(id && id.trim()));
  for (const blobId of candidateIds) {
    const blob = await opts.store.getWhitePaperAssetBlob(opts.userId, opts.report.id, blobId).catch(() => null);
    if (!blob?.data) continue;
    try {
      const parsed = JSON.parse(blob.data.toString("utf8"));
      if (parsed && Array.isArray(parsed.tabs) && parsed.tabs.length > 0) {
        return { variant, spec: parsed as WorkbookSpec };
      }
    } catch {
      // try next fallback blob
    }
  }
  return null;
}

export async function getStoredWorkbookExport(opts: {
  store: DataStore;
  userId: string;
  report: WhitePaperReport;
  format: "xlsx" | "csv";
  variantId?: string;
  tabIndex?: number;
  brandKit?: BrandKit;
}): Promise<{ data: Buffer; mimeType: string; fileName: string } | null> {
  const loaded = await getStoredWorkbookSpec({
    store: opts.store,
    userId: opts.userId,
    report: opts.report,
    variantId: opts.variantId,
  });
  if (!loaded) return null;
  const baseSlug = (loaded.spec.title || opts.report.title || "meeker-workbook")
    .replace(/[^A-Za-z0-9_-]+/g, "-")
    .replace(/^-+|-+$/g, "")
    .slice(0, 64) || "meeker-workbook";

  if (opts.format === "csv") {
    const { csv } = exportWorkbookCsv(loaded.spec, opts.tabIndex ?? 0);
    return {
      data: Buffer.from(csv, "utf8"),
      mimeType: "text/csv; charset=utf-8",
      fileName: `${baseSlug}.csv`,
    };
  }

  if (loaded.variant.xlsxAssetId) {
    const existingBlob = await opts.store
      .getWhitePaperAssetBlob(opts.userId, opts.report.id, loaded.variant.xlsxAssetId)
      .catch(() => null);
    if (existingBlob?.data && existingBlob.data.length > 0) {
      return {
        data: existingBlob.data,
        mimeType: "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
        fileName: `${baseSlug}.xlsx`,
      };
    }
  }

  const xlsxBuf = buildWorkbookXlsxBuffer(loaded.spec, loaded.variant.style || opts.report.style, opts.brandKit);
  return {
    data: xlsxBuf,
    mimeType: "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
    fileName: `${baseSlug}.xlsx`,
  };
}

export async function renderStoredWorkbookHtml(opts: {
  store: DataStore;
  userId: string;
  report: WhitePaperReport;
  variantId?: string;
  cspNonce: string;
  brandKit?: BrandKit;
}): Promise<{ html: string; variant: SheetVariant } | null> {
  const loaded = await getStoredWorkbookSpec({
    store: opts.store,
    userId: opts.userId,
    report: opts.report,
    variantId: opts.variantId,
  });
  if (!loaded) return null;
  const html = renderWorkbookInteractiveHtml(loaded.spec, {
    style: loaded.variant.style || opts.report.style,
    brandKit: opts.brandKit,
    visualThemeId: loaded.variant.visualThemeId,
    cspNonce: opts.cspNonce,
    googleSheetUrl: loaded.variant.sheetUrl,
  });
  return { html, variant: loaded.variant };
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

  const rawAssumptions = Array.isArray(raw?.assumptions) ? raw.assumptions : [];
  const assumptions: WorkbookAssumption[] = [];
  for (let i = 0; i < Math.min(4, rawAssumptions.length); i++) {
    const a = rawAssumptions[i];
    const label = String(a?.label || "").trim().slice(0, 64);
    const value = Number(a?.value);
    if (!label || !Number.isFinite(value)) continue;
    const rawMin = Number(a?.min);
    const rawMax = Number(a?.max);
    const min = Number.isFinite(rawMin) ? Math.min(rawMin, value) : Math.min(0, value * 0.5);
    const max = Number.isFinite(rawMax) ? Math.max(rawMax, value) : (value > 0 ? value * 2 : value + 100);
    if (max <= min) continue;
    const rawStep = Number(a?.step);
    const step = Number.isFinite(rawStep) && rawStep > 0 ? rawStep : Number(((max - min) / 20).toPrecision(2)) || 1;
    assumptions.push({
      id: String(a?.id || `a_${i + 1}`).replace(/[^A-Za-z0-9_-]/g, "_").slice(0, 32) || `a_${i + 1}`,
      label,
      value,
      unit: typeof a?.unit === "string" && a.unit.trim() ? a.unit.trim().slice(0, 20) : undefined,
      min,
      max,
      step,
      appliesToColumn: typeof a?.appliesToColumn === "string" && a.appliesToColumn.trim()
        ? a.appliesToColumn.trim().slice(0, 60)
        : undefined,
      description: typeof a?.description === "string" && a.description.trim()
        ? a.description.trim().slice(0, 140)
        : undefined,
    });
  }

  return {
    title: String(raw?.title || fallbackTitle).trim().slice(0, 140) || fallbackTitle,
    subtitle: String(raw?.subtitle || `Prepared by Meeker · ${getCurrentDateContext().fullDate}`).trim().slice(0, 220),
    keyTakeaways: takeaways,
    ...(assumptions.length > 0 ? { assumptions } : {}),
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
    "- When numeric/currency/percent metrics are present, include 1 to 3 realistic What-If sensitivity `assumptions` (each with `id`, `label`, `value`, `unit`, `min`, `max`, `step`, `appliesToColumn` matching a primary tab numeric column header, and a short `description`).",
    "- Every single cell value MUST be grounded in the source research below — never invent bogus figures.",
    "- Output ONLY valid JSON matching this schema:",
    `{
  "title": "Concise Spreadsheet Title",
  "subtitle": "1-line scope & date subtitle",
  "keyTakeaways": ["Takeaway 1", "Takeaway 2", "Takeaway 3"],
  "assumptions": [
    { "id": "price_multiplier", "label": "Fleet Discount / Pricing Index", "value": 100, "unit": "%", "min": 70, "max": 130, "step": 5, "appliesToColumn": "Starting Price ($)", "description": "Adjusts pricing baseline across all models" }
  ],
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
  googleAccessToken?: string;
  style?: ReportStyle;
  visualTheme?: string;
  force?: boolean;
  freshDataQuery?: string;
  refinementInstructions?: string;
  fallbackReport?: FallbackSheetReportInput;
  onActionUpsert?: (item: ActionItemRecord) => void;
}): Promise<WhitePaperReport> {
  const { store, userId, reportId, force } = opts;
  const googleAccessToken = opts.googleAccessToken && opts.googleAccessToken !== "sandbox"
    ? opts.googleAccessToken
    : undefined;
  const refinementInstructions = opts.refinementInstructions?.trim().slice(0, 1500) || undefined;
  let existing = await store.getWhitePaperReport(userId, reportId);
  const now = new Date().toISOString();
  const prefs = await store.getPreferences(userId);
  const style = normalizeReportStyle(opts.style || existing?.style || prefs.reportStyle);
  const visualThemeId = normalizeVisualThemeId(opts.visualTheme) || resolveVisualTheme(existing?.googleSheetThemeId, style).id;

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
    throw new Error("Research report not found for Data Workbook generation.");
  }

  const hasCompletedWorkbook = Boolean(
    existing.googleSheetStatus === "completed"
    && (existing.googleSheetUrl || existing.googleSheetSpecAssetId || (existing.sheetVariants && existing.sheetVariants.length > 0)),
  );
  if (!force && hasCompletedWorkbook) {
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
  const queuedStatus = refinementInstructions ? "structuring" : needsResearch ? "researching" : "queued";
  const queuedStage = refinementInstructions
    ? `Refining Data Workbook: "${refinementInstructions.slice(0, 52)}"...`
    : needsResearch
      ? "Gathering verified data via Google Search..."
      : "Queued Native Data Workbook Studio...";
  const queuedReport = (await store.updateWhitePaperReport(userId, reportId, cur => ({
    ...cur,
    googleSheetStatus: queuedStatus,
    googleSheetProgress: 6,
    googleSheetStage: queuedStage,
    googleSheetError: undefined,
    updatedAt: now,
  }))) || await store.upsertWhitePaperReport({
    ...existing,
    googleSheetStatus: queuedStatus,
    googleSheetProgress: 6,
    googleSheetStage: queuedStage,
    googleSheetError: undefined,
    updatedAt: now,
  });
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
    visualThemeId,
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
 * Surgically refines an existing Native Data Workbook / Google Sheet in-place from voice or text
 * instructions (e.g., "Add a 2027 forecast column"), updating native .xlsx/HTML and syncing to
 * Google Sheets in-place when Google Drive is connected.
 */
export async function refineGoogleSheetJob(opts: {
  store: DataStore;
  userId: string;
  reportId: string;
  googleAccessToken?: string;
  instructions: string;
  style?: ReportStyle;
  visualTheme?: string;
  onActionUpsert?: (item: ActionItemRecord) => void;
}): Promise<WhitePaperReport> {
  const cleanInstructions = opts.instructions.trim();
  if (cleanInstructions.length < 3) {
    throw new Error("Please specify how you want to refine the data workbook.");
  }
  return await startGoogleSheetJob({
    store: opts.store,
    userId: opts.userId,
    reportId: opts.reportId,
    googleAccessToken: opts.googleAccessToken,
    style: opts.style,
    visualTheme: opts.visualTheme,
    refinementInstructions: cleanInstructions,
    force: true,
    onActionUpsert: opts.onActionUpsert,
  });
}

async function uploadWorkbookToGoogleSheets(opts: {
  workbook: WorkbookSpec;
  googleAccessToken: string;
  style: ReportStyle;
  brandKit?: BrandKit;
  existingSheetId?: string;
  existingFolderUrl?: string;
}): Promise<{
  spreadsheetId: string;
  sheetUrl: string;
  folderUrl?: string;
  tabCount: number;
  totalRows: number;
  usedDriveFallback: boolean;
  updatedInPlace: boolean;
}> {
  const { workbook, googleAccessToken, style, brandKit } = opts;
  const isUpdating = Boolean(opts.existingSheetId);
  const folderId = isUpdating ? "" : await gdriveCreateFolder(googleAccessToken, "Meeker Sheets");
  const folderUrl = isUpdating
    ? (opts.existingFolderUrl || undefined)
    : `https://drive.google.com/drive/folders/${folderId}`;
  const tabTitles = ["Summary & KPIs", ...workbook.tabs.map(t => t.title), "Verified Sources"];

  let spreadsheetId = "";
  let sheetUrl = "";
  let totalRows = workbook.tabs.reduce((acc, t) => acc + t.rows.length, 0);
  let tabCount = tabTitles.length;
  let usedDriveFallback = false;
  let updatedInPlace = false;

  try {
    if (isUpdating && opts.existingSheetId) {
      try {
        const prepared = await gsheetsPrepareInPlaceUpdate(googleAccessToken, opts.existingSheetId, {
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

  return { spreadsheetId, sheetUrl, folderUrl, tabCount, totalRows, usedDriveFallback, updatedInPlace };
}

/**
 * 1-tap sync of an existing Native Data Workbook variant directly to Google Sheets in Drive.
 */
export async function syncWorkbookToGoogleSheets(opts: {
  store: DataStore;
  userId: string;
  reportId: string;
  googleAccessToken: string;
  variantId?: string;
  onActionUpsert?: (item: ActionItemRecord) => void;
}): Promise<{
  report: WhitePaperReport;
  variant: SheetVariant;
  googleSheetId: string;
  googleSheetUrl: string;
  googleSheetFolderUrl?: string;
}> {
  const { store, userId, reportId, googleAccessToken } = opts;
  const report = await store.getWhitePaperReport(userId, reportId);
  if (!report) throw new Error("Research report not found");
  const loaded = await getStoredWorkbookSpec({ store, userId, report, variantId: opts.variantId });
  if (!loaded) throw new Error("Native data workbook spec not found for this report.");
  const prefs = await store.getPreferences(userId).catch(() => null);
  const style = loaded.variant.style || report.style;
  const synced = await uploadWorkbookToGoogleSheets({
    workbook: loaded.spec,
    googleAccessToken,
    style,
    brandKit: prefs?.brandKit,
    existingSheetId: loaded.variant.sheetId,
    existingFolderUrl: loaded.variant.folderUrl,
  });

  const now = new Date().toISOString();
  const updatedVariant: SheetVariant = {
    ...loaded.variant,
    sheetId: synced.spreadsheetId,
    sheetUrl: synced.sheetUrl,
    folderUrl: synced.folderUrl,
    tabCount: synced.tabCount,
    rowCount: synced.totalRows,
    syncedToGoogleSheets: true,
  };
  let nextVariants: SheetVariant[] = [];
  const updatedReport = (await store.updateWhitePaperReport(userId, reportId, latest => {
    nextVariants = buildNextSheetVariants(latest, updatedVariant, loaded.variant.id);
    return {
      ...latest,
      googleSheetId: synced.spreadsheetId,
      googleSheetUrl: synced.sheetUrl,
      googleSheetFolderUrl: synced.folderUrl,
      googleSheetTitle: loaded.spec.title,
      googleSheetTabCount: synced.tabCount,
      googleSheetRowCount: synced.totalRows,
      googleSheetStatus: "completed",
      googleSheetProgress: 100,
      googleSheetStage: "Synced to Google Sheets",
      sheetVariants: nextVariants,
      exportedToSheetsAt: now,
      updatedAt: now,
    };
  })) || (() => {
    nextVariants = buildNextSheetVariants(report, updatedVariant, loaded.variant.id);
    return store.upsertWhitePaperReport({
      ...report,
      googleSheetId: synced.spreadsheetId,
      googleSheetUrl: synced.sheetUrl,
      googleSheetFolderUrl: synced.folderUrl,
      googleSheetTitle: loaded.spec.title,
      googleSheetTabCount: synced.tabCount,
      googleSheetRowCount: synced.totalRows,
      googleSheetStatus: "completed",
      googleSheetProgress: 100,
      googleSheetStage: "Synced to Google Sheets",
      sheetVariants: nextVariants,
      exportedToSheetsAt: now,
      updatedAt: now,
    });
  })();
  const resolvedUpdatedReport = await updatedReport;
  emitUserSyncEvent(userId, { type: "report_update", report: resolvedUpdatedReport });
  const mirrored = await mirrorSheetStateToActionItem(store, userId, resolvedUpdatedReport.actionItemId, {
    googleSheetUrl: synced.sheetUrl,
    googleSheetStatus: "completed",
    googleSheetProgress: 100,
    googleSheetTabCount: synced.tabCount,
    googleSheetVariantCount: nextVariants.length,
  });
  if (mirrored && opts.onActionUpsert) opts.onActionUpsert(mirrored);

  return {
    report: resolvedUpdatedReport,
    variant: updatedVariant,
    googleSheetId: synced.spreadsheetId,
    googleSheetUrl: synced.sheetUrl,
    googleSheetFolderUrl: synced.folderUrl,
  };
}

async function runGoogleSheetPipeline(opts: {
  store: DataStore;
  userId: string;
  report: WhitePaperReport;
  googleAccessToken?: string;
  style: ReportStyle;
  visualThemeId: string;
  brandKit?: BrandKit;
  freshDataQuery?: string;
  refinementInstructions?: string;
  onActionUpsert?: (item: ActionItemRecord) => void;
}): Promise<void> {
  const { store, userId, googleAccessToken, style, visualThemeId, brandKit, refinementInstructions } = opts;
  const theme = resolveVisualTheme(visualThemeId, style);
  let current = opts.report;
  const reg = registerStudioJob({
    kind: "sheet",
    userId,
    reportId: current.id,
    actionItemId: current.actionItemId || undefined,
    label: refinementInstructions
      ? `Refine Data Workbook: ${(current.title || current.query || "").slice(0, 50)}`
      : `Data Workbook: ${(current.title || current.query || "").slice(0, 50)}`,
  });

  const updateProgress = async (
    status: WhitePaperReport["googleSheetStatus"],
    progress: number,
    stage: string,
    extra?: Partial<WhitePaperReport>,
  ) => {
    reg.touch();
    const saved = await store.updateWhitePaperReport(userId, current.id, latest => ({
      ...latest,
      ...extra,
      googleSheetStatus: status,
      googleSheetProgress: progress,
      googleSheetStage: stage,
      updatedAt: new Date().toISOString(),
    }));
    if (!saved) return;
    current = saved;
    emitUserSyncEvent(userId, { type: "report_update", report: current });
    const mirrored = await mirrorSheetStateToActionItem(store, userId, current.actionItemId, {
      googleSheetStatus: status,
      googleSheetProgress: progress,
      ...(extra?.googleSheetUrl ? { googleSheetUrl: extra.googleSheetUrl } : {}),
      ...(extra?.googleSheetTabCount !== undefined ? { googleSheetTabCount: extra.googleSheetTabCount } : {}),
      ...(Array.isArray(extra?.sheetVariants) ? { googleSheetVariantCount: extra.sheetVariants.length } : {}),
    });
    if (mirrored && opts.onActionUpsert) opts.onActionUpsert(mirrored);
  };

  try {
    let workingMarkdown = current.markdown || "";
    let workingSources = current.sources || [];

    // 1. If triggered by a fresh "find me this data and make a workbook of it" prompt, run grounded Google Search first!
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
            `Graded ${graded.ranked.length} sources for Data Workbook (kept ${graded.filtered.length}, dropped ${graded.droppedCount}) in ${graded.latencyMs}ms`,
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

      const savedResearch = await store.updateWhitePaperReport(userId, current.id, latest => ({
        ...latest,
        abstract: condensed || latest.abstract,
        markdown: workingMarkdown,
        sources: workingSources,
        wordCount: workingMarkdown.trim().split(/\s+/).filter(Boolean).length,
        updatedAt: new Date().toISOString(),
      }));
      if (savedResearch) current = savedResearch;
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

    // 2. Structure multi-tab workbook + What-If model (OR surgically refine existing workbook!)
    let workbook: WorkbookSpec;
    if (refinementInstructions) {
      let supplementalMarkdown = "";
      if (!usesOnlyProjectSources(current)) {
        await updateProgress("researching", 24, "Checking verified data for your workbook edits...");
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
            const savedSup = await store.updateWhitePaperReport(userId, current.id, latest => {
              const mergedSupSources = Array.from(
                new Map([...(latest.sources || []), ...workingSources].map(s => [s.uri, s])).values(),
              );
              return {
                ...latest,
                markdown: workingMarkdown,
                sources: mergedSupSources,
                updatedAt: new Date().toISOString(),
              };
            });
            if (savedSup) current = savedSup;
          }
        } catch (supErr: any) {
          console.warn("[sheets-studio] Refinement supplemental search skipped:", supErr?.message || supErr);
        }
      }

      await updateProgress("structuring", 52, "Applying your workbook refinements & formulas...");
      const existingLoaded = await getStoredWorkbookSpec({ store, userId, report: current }).catch(() => null);
      workbook = existingLoaded?.spec
        ? await refineWorkbookWithGemini({
            existing: existingLoaded.spec,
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
      await updateProgress("structuring", 48, "Structuring multi-tab workbook, formulas & What-If model...");
      workbook = await planWorkbookWithGemini({
        query: opts.freshDataQuery || current.query || current.title,
        title: current.title,
        markdown: workingMarkdown,
        sources: workingSources,
      });
    }

    // 3. Always build & persist native workbook artifacts (.json spec, OOXML .xlsx, interactive HTML explorer) — zero Google OAuth required!
    await updateProgress("building", 70, "Compiling native Excel (.xlsx) & interactive workbook...");
    const activeExistingVariant = refinementInstructions ? getSheetVariant(current) : undefined;
    const variantId = activeExistingVariant?.id || `sht_${crypto.randomBytes(4).toString("hex")}`;
    const specAssetId = `sheet-${variantId}-spec`;
    const xlsxAssetId = `sheet-${variantId}-xlsx`;
    const htmlAssetId = `sheet-${variantId}-html`;

    const xlsxBuffer = buildWorkbookXlsxBuffer(workbook, style, brandKit);
    const storedHtml = renderWorkbookInteractiveHtml(workbook, {
      style,
      brandKit,
      visualThemeId: theme.id,
      cspNonce: "meeker-offline-workbook",
      googleSheetUrl: activeExistingVariant?.sheetUrl,
    });

    await Promise.all([
      store.saveWhitePaperAssetBlob(userId, current.id, {
        assetId: specAssetId,
        fileName: `${variantId}.json`,
        mimeType: "application/json",
        data: Buffer.from(JSON.stringify(workbook), "utf8"),
      }),
      store.saveWhitePaperAssetBlob(userId, current.id, {
        assetId: SHEET_WORKBOOK_BLOB_ID,
        fileName: "sheet-workbook.json",
        mimeType: "application/json",
        data: Buffer.from(JSON.stringify(workbook), "utf8"),
      }),
      store.saveWhitePaperAssetBlob(userId, current.id, {
        assetId: xlsxAssetId,
        fileName: `${variantId}.xlsx`,
        mimeType: "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
        data: xlsxBuffer,
      }),
      store.saveWhitePaperAssetBlob(userId, current.id, {
        assetId: htmlAssetId,
        fileName: `${variantId}.html`,
        mimeType: "text/html; charset=utf-8",
        data: Buffer.from(storedHtml, "utf8"),
      }),
    ]);

    let spreadsheetId = activeExistingVariant?.sheetId || "";
    let sheetUrl = activeExistingVariant?.sheetUrl || "";
    let folderUrl = activeExistingVariant?.folderUrl || current.googleSheetFolderUrl;
    let totalRows = workbook.tabs.reduce((acc, t) => acc + t.rows.length, 0);
    let tabCount = workbook.tabs.length + 2; // Summary & KPIs + data tabs + Verified Sources
    let usedDriveFallback = false;
    let updatedInPlace = false;
    let syncedToGoogleSheets = Boolean(sheetUrl);

    // 4. Optional Google Sheets sync when user has connected Google Drive
    if (googleAccessToken) {
      const isRefiningExisting = Boolean(refinementInstructions && (activeExistingVariant?.sheetId || current.googleSheetId));
      await updateProgress("building", 84, isRefiningExisting ? "Syncing workbook to Google Sheets in place..." : "Syncing styled workbook to Google Sheets...");
      try {
        const synced = await uploadWorkbookToGoogleSheets({
          workbook,
          googleAccessToken,
          style,
          brandKit,
          existingSheetId: isRefiningExisting ? (activeExistingVariant?.sheetId || current.googleSheetId) : undefined,
          existingFolderUrl: folderUrl,
        });
        spreadsheetId = synced.spreadsheetId;
        sheetUrl = synced.sheetUrl;
        folderUrl = synced.folderUrl;
        totalRows = synced.totalRows;
        tabCount = synced.tabCount;
        usedDriveFallback = synced.usedDriveFallback;
        updatedInPlace = synced.updatedInPlace;
        syncedToGoogleSheets = true;
      } catch (syncErr: any) {
        // Keep the completed native workbook even if optional Drive sync hits an auth/quota error!
        console.warn("[sheets-studio] Optional Google Sheets sync skipped (native workbook preserved):", syncErr?.message || syncErr);
      }
    }

    const doneAt = new Date().toISOString();
    const latestBeforeFinalize = (await store.getWhitePaperReport(userId, current.id).catch(() => null)) || current;
    const nextVariant: SheetVariant = {
      id: variantId,
      sheetId: spreadsheetId || undefined,
      sheetUrl: sheetUrl || undefined,
      folderUrl: folderUrl || undefined,
      title: workbook.title,
      style,
      visualThemeId: theme.id,
      visualThemeName: theme.name,
      tabCount,
      rowCount: totalRows,
      specAssetId,
      xlsxAssetId,
      htmlAssetId,
      syncedToGoogleSheets,
      createdAt: activeExistingVariant?.createdAt || doneAt,
    };
    const nextVariants = buildNextSheetVariants(
      latestBeforeFinalize,
      nextVariant,
      activeExistingVariant?.id,
    );

    const stageSummary = syncedToGoogleSheets
      ? updatedInPlace
        ? "Data Workbook & Google Sheet updated"
        : usedDriveFallback
          ? "Data Workbook & Google Sheet ready (Drive import)"
          : "Data Workbook & Google Sheet ready"
      : refinementInstructions
        ? "Native Data Workbook updated (.xlsx ready)"
        : "Native Data Workbook ready (.xlsx & What-If)";

    await updateProgress("completed", 100, stageSummary, {
      googleSheetId: spreadsheetId || undefined,
      googleSheetUrl: sheetUrl || undefined,
      googleSheetFolderUrl: folderUrl,
      googleSheetTitle: workbook.title,
      googleSheetTabCount: tabCount,
      googleSheetRowCount: totalRows,
      googleSheetThemeId: theme.id,
      googleSheetSpecAssetId: specAssetId,
      googleSheetXlsxAssetId: xlsxAssetId,
      googleSheetHtmlAssetId: htmlAssetId,
      sheetVariants: nextVariants,
      googleSheetError: undefined,
      exportedToSheetsAt: doneAt,
    });

    emitAdkEvent(
      createEvent({
        author: "sheets_studio",
        invocationId: `sheet-${current.id}`,
        content: {
          role: "model",
          parts: [{ text: `${updatedInPlace ? "Refined" : "Created"} Data Workbook "${workbook.title}" (${tabCount} tab${tabCount === 1 ? "" : "s"}, ${totalRows} rows${syncedToGoogleSheets ? ", synced to Google Sheets" : ", native .xlsx"})` }],
        },
        actions: createEventActions({
          stateDelta: {
            reportId: current.id,
            variantId,
            spreadsheetId: spreadsheetId || undefined,
            syncedToGoogleSheets,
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
      title: updatedInPlace ? "Data Workbook Updated" : "Data Workbook Ready",
      subtitle: workbook.title.slice(0, 100),
      body: `${tabCount} tab${tabCount === 1 ? "" : "s"} · ${totalRows} data rows · Excel (.xlsx) & What-If explorer ready.`,
      deepLink: `meeker://research?id=${encodeURIComponent(current.actionItemId || current.id)}`,
      threadId: "meeker-sheets",
      category: "MEEKER_SHEETS",
    });
  } catch (err: any) {
    const msg = String(err?.message || "Data Workbook creation failed").slice(0, 260);
    console.warn(`[sheets-studio] Failed for ${current.id}:`, msg);
    await updateProgress("failed", 0, "Workbook creation failed", {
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
    assumptions: [
      {
        id: "price_idx",
        label: "Pricing Index",
        value: 100,
        unit: "%",
        min: 80,
        max: 120,
        step: 5,
        appliesToColumn: "Starting Price ($)",
        description: "Simulates federal incentive or tariff shifts",
      },
    ],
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
          ["Volvo EX90", 79995, 310, "15.0%"],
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
  assert.equal(built.totalRows, 3);
  assert.ok(built.requests.length >= 12, "expected rich Sheets v4 batchUpdate requests");
  const builtJson = JSON.stringify(built.requests);
  assert.ok(builtJson.includes("=COUNTA('Comparison Matrix'!A2:A4)"), "expected live cross-sheet COUNTA formula");
  assert.ok(builtJson.includes('=HYPERLINK(\\"https://fueleconomy.gov/ev\\",\\"EPA Range Guide\\")'), "expected clickable HYPERLINK formula");
  assert.ok(builtJson.includes("addConditionalFormatRule"), "expected gradient conditional formatting rule");
  assert.ok(builtJson.includes("addChart"), "expected embedded Sheets v4 column chart");

  // Pure-Node OOXML .xlsx verification (including ZIP inflation, calcPr, cached <v> values, and blank cells)
  const extractZipTextEntries = (zipBuf: Buffer): Map<string, string> => {
    const entries = new Map<string, string>();
    let offset = 0;
    while (offset + 30 <= zipBuf.length && zipBuf.readUInt32LE(offset) === 0x04034b50) {
      const method = zipBuf.readUInt16LE(offset + 8);
      const compressedSize = zipBuf.readUInt32LE(offset + 18);
      const uncompressedSize = zipBuf.readUInt32LE(offset + 22);
      const nameLen = zipBuf.readUInt16LE(offset + 26);
      const extraLen = zipBuf.readUInt16LE(offset + 28);
      const nameStart = offset + 30;
      const name = zipBuf.subarray(nameStart, nameStart + nameLen).toString("utf8");
      const dataStart = nameStart + nameLen + extraLen;
      const compressed = zipBuf.subarray(dataStart, dataStart + compressedSize);
      const raw = method === 8 ? zlib.inflateRawSync(compressed) : method === 0 ? compressed : null;
      assert.ok(raw !== null, `Unsupported ZIP compression method ${method} for ${name}`);
      assert.equal(raw.length, uncompressedSize, `ZIP uncompressed size mismatch for ${name}`);
      entries.set(name, raw.toString("utf8"));
      offset = dataStart + compressedSize;
    }
    return entries;
  };

  const extractCachedFormulaCells = (sheetXml: string, sheetLabel: string) => {
    const rawCells = sheetXml.match(/<c\b[^>]*[^/]>[\s\S]*?<\/c>/g) || [];
    const formulaCells: Array<{ ref: string; formula: string; cachedRaw: string; cachedValue: number }> = [];
    for (const cellXml of rawCells) {
      if (!cellXml.includes("<f")) continue;
      const match = cellXml.match(/^<c\s+r="([A-Z]+\d+)"[^>]*><f>([^<]+)<\/f><v>([^<]+)<\/v><\/c>$/);
      assert.ok(
        match,
        `${sheetLabel}: formula cell must place <v> immediately after <f> per ECMA-376 CT_Cell: ${cellXml}`,
      );
      const cachedRaw = match[3];
      const cachedValue = Number(cachedRaw);
      assert.ok(
        !/NaN|Infinity/i.test(cachedRaw) && Number.isFinite(cachedValue),
        `${sheetLabel} ${match[1]}: cached <v> must be a finite number, got "${cachedRaw}"`,
      );
      formulaCells.push({ ref: match[1], formula: match[2], cachedRaw, cachedValue });
    }
    const totalFormulaTags = (sheetXml.match(/<f\b/g) || []).length;
    assert.equal(
      formulaCells.length,
      totalFormulaTags,
      `${sheetLabel}: every <f> element must belong to a valid cached formula cell`,
    );
    assert.ok(!/<v>[^<]*(?:NaN|Infinity)[^<]*<\/v>/i.test(sheetXml), `${sheetLabel} must contain zero NaN/Infinity <v> values`);
    return formulaCells;
  };

  const assertApproxEqual = (actual: number, expected: number, label: string, tol = 1e-9) => {
    assert.ok(
      Math.abs(actual - expected) <= tol,
      `${label}: expected ${expected} (±${tol}), got ${actual}`,
    );
  };

  assert.equal(
    buildXlsxFormulaCell("B2", "=SUM(A1:A3)", 7),
    '<c r="B2" s="7"><f>SUM(A1:A3)</f></c>',
    "buildXlsxFormulaCell without cachedValue keeps optional <v> omitted",
  );
  assert.equal(
    buildXlsxFormulaCell("B2", "=SUM(A1:A3)", 7, 42.5),
    '<c r="B2" s="7"><f>SUM(A1:A3)</f><v>42.5</v></c>',
    "buildXlsxFormulaCell emits <v> immediately after <f>",
  );
  assert.equal(
    buildXlsxFormulaCell("B2", "AVERAGE(A1:A3)", 7, Number.NaN),
    '<c r="B2" s="7"><f>AVERAGE(A1:A3)</f></c>',
    "buildXlsxFormulaCell never emits NaN in <v>",
  );
  assert.equal(
    buildXlsxFormulaCell("B2", "AVERAGE(A1:A3)", 7, Number.POSITIVE_INFINITY),
    '<c r="B2" s="7"><f>AVERAGE(A1:A3)</f></c>',
    "buildXlsxFormulaCell never emits Infinity in <v>",
  );
  assert.equal(
    buildXlsxFormulaCell("B2", "SUM(A1:A3)", 7, -0),
    '<c r="B2" s="7"><f>SUM(A1:A3)</f><v>0</v></c>',
    "buildXlsxFormulaCell normalizes -0 to 0 in <v>",
  );

  const xlsx = buildWorkbookXlsxBuffer(sampleSpec, "consulting");
  assert.equal(xlsx.readUInt32LE(0), 0x04034b50, "XLSX must be a valid ZIP archive");
  const xlsxEntries = extractZipTextEntries(xlsx);
  assert.ok(xlsxEntries.has("[Content_Types].xml"), "XLSX missing [Content_Types].xml");
  assert.ok(xlsxEntries.has("xl/workbook.xml"), "XLSX missing xl/workbook.xml");
  assert.ok(xlsxEntries.has("xl/styles.xml"), "XLSX missing xl/styles.xml");
  assert.ok(xlsxEntries.has("xl/worksheets/sheet1.xml"), "XLSX missing Summary sheet");
  assert.ok(xlsxEntries.has("xl/worksheets/sheet2.xml"), "XLSX missing Data sheet");
  assert.ok(xlsxEntries.has("xl/worksheets/sheet3.xml"), "XLSX missing Sources sheet");

  const sampleWorkbookXml = xlsxEntries.get("xl/workbook.xml")!;
  const sheetsCloseIdx = sampleWorkbookXml.indexOf("</sheets>");
  const calcPrIdx = sampleWorkbookXml.indexOf('<calcPr fullCalcOnLoad="1"/>');
  assert.ok(sheetsCloseIdx > 0, "xl/workbook.xml missing </sheets>");
  assert.ok(calcPrIdx > sheetsCloseIdx, 'xl/workbook.xml must place <calcPr fullCalcOnLoad="1"/> after </sheets>');

  const sampleSheet1Xml = xlsxEntries.get("xl/worksheets/sheet1.xml")!;
  const sampleSheet2Xml = xlsxEntries.get("xl/worksheets/sheet2.xml")!;
  const sampleSheet1Formulas = extractCachedFormulaCells(sampleSheet1Xml, "sample sheet1.xml");
  assert.equal(sampleSheet1Formulas.length, 4, "sample sheet1.xml should contain COUNTA + 3 KPI formulas");
  assert.equal(sampleSheet1Formulas[0].formula, "COUNTA(&apos;Comparison Matrix&apos;!A2:A4)");
  assert.equal(sampleSheet1Formulas[0].cachedValue, 3);
  assert.equal(sampleSheet1Formulas[1].formula, "IFERROR(AVERAGE(&apos;Comparison Matrix&apos;!B2:B4),0)");
  assertApproxEqual(sampleSheet1Formulas[1].cachedValue, 70265, "sheet1 average price");
  assert.equal(sampleSheet1Formulas[2].formula, "IFERROR(AVERAGE(&apos;Comparison Matrix&apos;!C2:C4),0)");
  assertApproxEqual(sampleSheet1Formulas[2].cachedValue, 314.6666666666667, "sheet1 average range");
  assert.equal(sampleSheet1Formulas[3].formula, "IFERROR(AVERAGE(&apos;Comparison Matrix&apos;!D2:D4),0)");
  assertApproxEqual(sampleSheet1Formulas[3].cachedValue, 0.19233333333333333, "sheet1 average growth");

  const sampleSheet2Formulas = extractCachedFormulaCells(sampleSheet2Xml, "sample sheet2.xml");
  assert.equal(sampleSheet2Formulas.length, 3, "sample sheet2.xml should contain 3 footer formulas");
  assert.equal(sampleSheet2Formulas[0].formula, "IFERROR(AVERAGE(B2:B4),0)");
  assertApproxEqual(sampleSheet2Formulas[0].cachedValue, 70265, "sheet2 footer average price");
  assert.equal(sampleSheet2Formulas[1].formula, "IFERROR(AVERAGE(C2:C4),0)");
  assertApproxEqual(sampleSheet2Formulas[1].cachedValue, 314.6666666666667, "sheet2 footer average range");
  assert.equal(sampleSheet2Formulas[2].formula, "IFERROR(AVERAGE(D2:D4),0)");
  assertApproxEqual(sampleSheet2Formulas[2].cachedValue, 0.19233333333333333, "sheet2 footer average growth");
  assert.ok(sampleSheet2Xml.includes('state="frozen"'), "sheet2.xml must preserve frozen header pane");
  assert.ok(sampleSheet2Xml.includes('<autoFilter ref="A1:D4"/>'), "sheet2.xml must preserve autoFilter range");

  // Edge-case fixture: blank column-A cells (null, empty string, whitespace, undefined) + non-numeric-only numeric columns
  const edgeSpec: WorkbookSpec = {
    title: "Sparse & Non-Numeric Formula Cache Check",
    subtitle: "Verifies blank cell encoding, COUNTA accuracy, and IFERROR 0 fallback caching",
    keyTakeaways: [],
    tabs: [
      {
        title: "Sparse Metrics",
        columns: [
          { header: "Item", kind: "text", summaryOp: "none" },
          { header: "Notes", kind: "text", summaryOp: "none" },
          { header: "Estimate ($)", kind: "currency", summaryOp: "average" },
          { header: "Total Spend ($)", kind: "currency", summaryOp: "sum" },
          { header: "Committed ($)", kind: "currency", summaryOp: "sum" },
        ],
        rows: [
          ["Alpha", "Primary", "TBD", "N/A", "$1,250"],
          [null, "", "Pending", "Unknown", 750],
          ["", null, "Call for quote", "", "N/A"],
          ["   ", "   ", "Unlisted", null, null],
          [],
          ["Beta", "Secondary", "Est. later", "Pending", "$500"],
        ],
      },
    ],
    sources: [],
  };
  const edgeXlsx = buildWorkbookXlsxBuffer(edgeSpec, "consulting");
  const edgeEntries = extractZipTextEntries(edgeXlsx);
  const edgeWorkbookXml = edgeEntries.get("xl/workbook.xml")!;
  assert.ok(
    edgeWorkbookXml.indexOf('<calcPr fullCalcOnLoad="1"/>') > edgeWorkbookXml.indexOf("</sheets>"),
    "edge xl/workbook.xml must place <calcPr fullCalcOnLoad=\"1\"/> after </sheets>",
  );
  const edgeSheet1Xml = edgeEntries.get("xl/worksheets/sheet1.xml")!;
  const edgeSheet2Xml = edgeEntries.get("xl/worksheets/sheet2.xml")!;
  assert.ok(edgeSheet2Xml.includes('<c r="A3" s="0"/>'), "null column-A cell must emit blank <c r=\"A3\" s=\"0\"/>");
  assert.ok(edgeSheet2Xml.includes('<c r="A4" s="0"/>'), "empty-string column-A cell must emit blank <c r=\"A4\" s=\"0\"/>");
  assert.ok(edgeSheet2Xml.includes('<c r="A5" s="0"/>'), "whitespace-only column-A cell must emit blank <c r=\"A5\" s=\"0\"/>");
  assert.ok(edgeSheet2Xml.includes('<c r="A6" s="0"/>'), "undefined column-A cell must emit blank <c r=\"A6\" s=\"0\"/>");
  assert.ok(edgeSheet2Xml.includes('<c r="B8" s="6"/>'), "non-numeric footer cell must emit styled blank <c r=\"B8\" s=\"6\"/>");
  assert.ok(!/<is><t[^>]*><\/t><\/is>/.test(edgeSheet2Xml), "sheet2.xml must not emit empty <is><t> payloads");
  assert.ok(!/<is><t[^>]*><\/t><\/is>/.test(edgeSheet1Xml), "sheet1.xml must not emit empty <is><t> payloads");

  const edgeSheet1Formulas = extractCachedFormulaCells(edgeSheet1Xml, "edge sheet1.xml");
  assert.equal(edgeSheet1Formulas.length, 4, "edge sheet1.xml should have COUNTA + 3 KPI formulas");
  assert.equal(edgeSheet1Formulas[0].formula, "COUNTA(&apos;Sparse Metrics&apos;!A2:A7)");
  assert.equal(edgeSheet1Formulas[0].cachedValue, 2, "cached COUNTA must count only non-empty column-A cells");
  assert.equal(edgeSheet1Formulas[1].formula, "IFERROR(AVERAGE(&apos;Sparse Metrics&apos;!C2:C7),0)");
  assert.equal(edgeSheet1Formulas[1].cachedValue, 0, "non-numeric-only AVERAGE must cache 0 (IFERROR fallback)");
  assert.equal(edgeSheet1Formulas[2].formula, "IFERROR(SUM(&apos;Sparse Metrics&apos;!D2:D7),0)");
  assert.equal(edgeSheet1Formulas[2].cachedValue, 0, "non-numeric-only SUM must cache 0 (IFERROR fallback)");
  assert.equal(edgeSheet1Formulas[3].formula, "IFERROR(SUM(&apos;Sparse Metrics&apos;!E2:E7),0)");
  assert.equal(edgeSheet1Formulas[3].cachedValue, 2500, "mixed currency SUM must cache 2500");

  const edgeSheet2Formulas = extractCachedFormulaCells(edgeSheet2Xml, "edge sheet2.xml");
  assert.equal(edgeSheet2Formulas.length, 3, "edge sheet2.xml should have 3 footer formulas");
  assert.equal(edgeSheet2Formulas[0].formula, "IFERROR(AVERAGE(C2:C7),0)");
  assert.equal(edgeSheet2Formulas[0].cachedValue, 0, "footer non-numeric-only AVERAGE must cache 0");
  assert.equal(edgeSheet2Formulas[1].formula, "IFERROR(SUM(D2:D7),0)");
  assert.equal(edgeSheet2Formulas[1].cachedValue, 0, "footer non-numeric-only SUM must cache 0");
  assert.equal(edgeSheet2Formulas[2].formula, "IFERROR(SUM(E2:E7),0)");
  assert.equal(edgeSheet2Formulas[2].cachedValue, 2500, "footer mixed currency SUM must cache 2500");

  // RFC 4180 CSV + formula-injection protection verification
  const csvOut = exportWorkbookCsv({
    ...sampleSpec,
    tabs: [
      {
        title: "Inject Check",
        columns: [
          { header: "Item", kind: "text", summaryOp: "none" },
          { header: "Note", kind: "text", summaryOp: "none" },
        ],
        rows: [["=CMD|' /C calc'!A0", 'Quote, "comma" test']],
      },
    ],
  });
  assert.ok(csvOut.csv.includes("'=CMD"), "CSV must neutralize leading '=' formula injection");
  assert.ok(csvOut.csv.includes('"Quote, ""comma"" test"'), "CSV must escape quotes & commas per RFC 4180");

  // Nonce-CSP interactive HTML Workbook Explorer verification
  const interactive = renderWorkbookInteractiveHtml(
    { ...sampleSpec, title: 'EV <script>alert("xss")</script>' },
    { style: "consulting", cspNonce: "nonce-test-999" },
  );
  assert.ok(interactive.includes('<script nonce="nonce-test-999">'), "interactive HTML must carry per-request CSP nonce");
  assert.ok(!interactive.includes('<script>alert("xss")</script>'), "XSS payload must be escaped in title/data");
  assert.ok(!/\beval\s*\(|new\s+Function\s*\(/.test(interactive), "interactive HTML must never use eval or new Function");
  assert.ok(interactive.includes("What-If Sensitivity Model"), "interactive HTML must include What-If model UI");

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

  console.log(`sheets-studio self-check ✓ (${built.requests.length} Sheets API ops, OOXML .xlsx, RFC 4180 .csv, What-If HTML & Drive fallback verified)`);
}
