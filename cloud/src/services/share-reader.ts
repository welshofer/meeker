// Shareable Interactive Web Reader (/r/:token) for Meeker White Papers, Audiobooks & Google Slides.
// Security-first design:
//   - 256-bit cryptographically random revocable share tokens with bounded TTL (1–90 days)
//   - Zero inline JavaScript -> strict `script-src 'none'` CSP for ironclad XSS immunity
//   - Zero exposure of owner UID, email, OAuth tokens, or private Firestore paths
//   - Native dark/light support, collapsible Table of Contents, inline SVG charts & Nano Banana visuals,
//     embedded HTML5 M4A audiobook player (/r/:token/audio), and optional Google Slides quick-open card.
import assert from "node:assert/strict";
import crypto from "node:crypto";
import { fileURLToPath } from "node:url";
import type {
  BrandKit,
  ReportShareLink,
  ReportStyle,
  WhitePaperAssetBlob,
  WhitePaperReport,
} from "../types";
import type { DataStore } from "./firebase";
import { renderWhitePaperStandaloneHTML, normalizeReportStyle } from "./report-html";
import { sanitizeBrandKit } from "./brand-kit";

const DEFAULT_SHARE_TTL_DAYS = 14;
const MAX_SHARE_TTL_DAYS = 90;

function escapeHtml(s: string): string {
  return String(s ?? "")
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&#39;");
}

function safeExternalUrl(raw?: string): string | null {
  if (!raw) return null;
  try {
    const u = new URL(raw.trim());
    if (u.protocol === "https:" || u.protocol === "http:") return u.toString();
  } catch {}
  return null;
}

export function extractMarkdownHeadings(markdown: string): Array<{ id: string; level: number; text: string }> {
  const headings: Array<{ id: string; level: number; text: string }> = [];
  let inFence = false;
  for (const rawLine of (markdown || "").replace(/\r\n/g, "\n").split("\n")) {
    const trimmed = rawLine.trim();
    if (trimmed.startsWith("```")) {
      inFence = !inFence;
      continue;
    }
    if (inFence) continue;
    const m = trimmed.match(/^(#{2,3})\s+(.+)$/);
    if (!m) continue;
    const text = m[2].replace(/[*_`]/g, "").trim();
    if (!text) continue;
    const slug = text
      .toLowerCase()
      .replace(/[^a-z0-9]+/g, "-")
      .replace(/^-+|-+$/g, "")
      .slice(0, 48) || `sec-${headings.length + 1}`;
    headings.push({ id: `sec-${headings.length + 1}-${slug}`, level: m[1].length, text });
  }
  return headings;
}

/**
 * Injects deterministic heading `id` attributes into rendered standalone HTML so the
 * zero-JS Table of Contents jumps cleanly to every section.
 */
function annotateHeadingAnchors(html: string, headings: Array<{ id: string; text: string }>): string {
  let cursor = 0;
  return html.replace(/<(h[23])>([\s\S]*?)<\/\1>/g, (full, tag, inner) => {
    const h = headings[cursor];
    if (!h) return full;
    cursor++;
    return `<${tag} id="${escapeHtml(h.id)}">${inner}</${tag}>`;
  });
}

export async function createOrRefreshShareLink(opts: {
  store: DataStore;
  userId: string;
  reportId: string;
  publicBaseUrl: string;
  ttlDays?: number;
  includeSlidesLink?: boolean;
  includeAudio?: boolean;
  regenerate?: boolean;
}): Promise<ReportShareLink> {
  const { store, userId, reportId, publicBaseUrl } = opts;
  const report = await store.getWhitePaperReport(userId, reportId);
  if (!report) throw new Error("Research report not found");
  if (report.status !== "completed") {
    throw new Error("Wait until the research report finishes before creating a share link.");
  }

  const cleanBase = publicBaseUrl.replace(/\/+$/, "");
  if (!opts.regenerate) {
    const existing = await store.getActiveShareLinkForReport(userId, reportId);
    if (existing) {
      return { ...existing, shareUrl: `${cleanBase}/r/${existing.token}` };
    }
  } else {
    await store.revokeReportShareLinks(userId, reportId);
  }

  const ttlDays = Math.max(1, Math.min(MAX_SHARE_TTL_DAYS, Math.round(opts.ttlDays || DEFAULT_SHARE_TTL_DAYS)));
  const now = new Date();
  const expiresAt = new Date(now.getTime() + ttlDays * 24 * 3_600_000).toISOString();
  const token = crypto.randomBytes(32).toString("hex"); // 256-bit cryptographically random opaque token
  const shareUrl = `${cleanBase}/r/${token}`;

  const saved = await store.saveReportShareLink({
    token,
    userId,
    reportId,
    createdAt: now.toISOString(),
    expiresAt,
    revoked: false,
    viewCount: 0,
    includeSlidesLink: opts.includeSlidesLink !== false,
    includeAudio: opts.includeAudio !== false,
    shareUrl,
  });

  await store.upsertWhitePaperReport({
    ...report,
    shareToken: token,
    shareUrl,
    shareExpiresAt: expiresAt,
    updatedAt: now.toISOString(),
  });

  return { ...saved, shareUrl };
}

export async function revokeReportShareLink(opts: {
  store: DataStore;
  userId: string;
  reportId: string;
}): Promise<{ revokedCount: number }> {
  const { store, userId, reportId } = opts;
  const revokedCount = await store.revokeReportShareLinks(userId, reportId);
  const report = await store.getWhitePaperReport(userId, reportId);
  if (report) {
    await store.upsertWhitePaperReport({
      ...report,
      shareToken: undefined,
      shareUrl: undefined,
      shareExpiresAt: undefined,
      updatedAt: new Date().toISOString(),
    });
  }
  return { revokedCount };
}

/**
 * Renders an interactive, zero-JavaScript, CSP-locked standalone web reader for a shared report.
 */
export function renderShareableReaderHTML(opts: {
  report: WhitePaperReport;
  blobs: WhitePaperAssetBlob[];
  shareLink: ReportShareLink;
  brandKit?: BrandKit;
}): string {
  const { report, blobs, shareLink } = opts;
  const style: ReportStyle = normalizeReportStyle(report.style);
  const bk = opts.brandKit?.enabled ? sanitizeBrandKit(opts.brandKit) : undefined;

  const baseHtml = renderWhitePaperStandaloneHTML(report, blobs, style, bk);
  const headings = extractMarkdownHeadings(report.markdown);
  const anchoredHtml = annotateHeadingAnchors(baseHtml, headings);

  const safeSlidesUrl = shareLink.includeSlidesLink ? safeExternalUrl(report.googleSlidesUrl) : null;
  const hasAudio = Boolean(shareLink.includeAudio && report.fullAudioStatus === "completed" && report.fullAudioAssetId);
  const expiresLabel = shareLink.expiresAt.slice(0, 10);
  const audioDur = report.fullAudioDurationSeconds
    ? `${Math.floor(report.fullAudioDurationSeconds / 60)}m ${String(report.fullAudioDurationSeconds % 60).padStart(2, "0")}s`
    : "Full Narration";

  const tocHtml = headings.length >= 2
    ? `<details class="share-toc" open>
        <summary>Contents (${headings.length} sections)</summary>
        <nav aria-label="Table of contents">
          <ul>${headings
            .map(h => `<li class="toc-l${h.level}"><a href="#${escapeHtml(h.id)}">${escapeHtml(h.text)}</a></li>`)
            .join("")}</ul>
        </nav>
      </details>`
    : "";

  const mediaBarParts: string[] = [];
  if (hasAudio) {
    mediaBarParts.push(`
      <div class="share-media-card">
        <div class="share-media-meta">
          <span class="share-pill">STUDIO AUDIOBOOK</span>
          <span>${escapeHtml(audioDur)}${report.fullAudioVoiceName ? ` · Narrated by ${escapeHtml(report.fullAudioVoiceName)}` : ""}</span>
        </div>
        <audio controls preload="metadata" src="/r/${escapeHtml(shareLink.token)}/audio">
          Your browser does not support embedded audio playback.
        </audio>
      </div>`);
  }
  if (safeSlidesUrl) {
    const slideMeta = [
      report.googleSlidesCount ? `${report.googleSlidesCount} slides` : "Executive deck",
      report.googleSlidesMode ? `${report.googleSlidesMode} mode` : "",
    ].filter(Boolean).join(" · ");
    mediaBarParts.push(`
      <div class="share-media-card share-slides-row">
        <div>
          <div class="share-pill share-pill-gold">GOOGLE SLIDES DECK</div>
          <div class="share-slides-title">${escapeHtml(report.googleSlidesTitle || report.title)}</div>
          <div class="share-slides-sub">${escapeHtml(slideMeta)}</div>
        </div>
        <a class="share-cta" href="${escapeHtml(safeSlidesUrl)}" target="_blank" rel="noopener noreferrer">Open Slides ↗</a>
      </div>`);
  }

  const topRibbonHtml = `
    <div class="share-ribbon">
      <span><strong>${escapeHtml(bk?.brandName || "Meeker Research")}</strong> · Shared Reader</span>
      <span>Link expires ${escapeHtml(expiresLabel)} · Print / Save PDF via browser</span>
    </div>`;

  const companionSectionHtml = mediaBarParts.length > 0
    ? `<section class="share-companion-bar">${mediaBarParts.join("")}</section>`
    : "";

  const extraCss = `
    html { scroll-behavior: smooth; }
    .share-ribbon {
      display: flex;
      flex-wrap: wrap;
      justify-content: space-between;
      gap: 8px;
      font-size: 8.6pt;
      color: #64748B;
      padding-bottom: 12px;
      margin-bottom: 16px;
      border-bottom: 1px solid rgba(148, 163, 184, 0.25);
    }
    .share-companion-bar {
      display: grid;
      gap: 12px;
      margin: 0 0 20px 0;
    }
    .share-media-card {
      background: #F8FAFC;
      border: 1px solid #E2E8F0;
      border-radius: 12px;
      padding: 12px 14px;
    }
    .share-media-card audio {
      width: 100%;
      margin-top: 8px;
      height: 36px;
    }
    .share-media-meta {
      display: flex;
      flex-wrap: wrap;
      align-items: center;
      gap: 8px;
      font-size: 9pt;
      color: #475569;
    }
    .share-pill {
      display: inline-block;
      font-size: 7.5pt;
      font-weight: 700;
      letter-spacing: 0.08em;
      padding: 3px 8px;
      border-radius: 999px;
      background: rgba(15, 118, 110, 0.12);
      color: #0F766E;
    }
    .share-pill-gold {
      background: rgba(180, 83, 9, 0.14);
      color: #B45309;
      margin-bottom: 4px;
    }
    .share-slides-row {
      display: flex;
      flex-wrap: wrap;
      align-items: center;
      justify-content: space-between;
      gap: 12px;
    }
    .share-slides-title { font-weight: 700; font-size: 10.5pt; }
    .share-slides-sub { font-size: 8.8pt; color: #64748B; margin-top: 2px; }
    .share-cta {
      display: inline-block;
      background: #B45309;
      color: #FFFFFF !important;
      text-decoration: none;
      font-weight: 700;
      font-size: 9.2pt;
      padding: 8px 14px;
      border-radius: 9px;
      white-space: nowrap;
    }
    .share-toc {
      background: #F8FAFC;
      border: 1px solid #E2E8F0;
      border-radius: 10px;
      padding: 10px 14px;
      margin: 0 0 22px 0;
    }
    .share-toc summary {
      cursor: pointer;
      font-weight: 700;
      font-size: 9.5pt;
      letter-spacing: 0.04em;
      text-transform: uppercase;
      color: #475569;
    }
    .share-toc ul { list-style: none; padding: 8px 0 0 0; margin: 0; columns: 2; column-gap: 20px; }
    .share-toc li { margin-bottom: 5px; font-size: 9.4pt; break-inside: avoid; }
    .share-toc li.toc-l3 { padding-left: 12px; font-size: 8.8pt; opacity: 0.85; }
    .share-toc a { text-decoration: none; }
    .share-toc a:hover { text-decoration: underline; }
    @media (max-width: 640px) {
      body { padding: 18px 16px 36px 16px; }
      .share-toc ul { columns: 1; }
    }
    @media (prefers-color-scheme: dark) {
      body { background: #0F1115; color: #E5E7EB; }
      .share-media-card, .share-toc, .wp-figure, .abstract-box, .metric-card, pre {
        background: #171A21 !important;
        border-color: #2A303C !important;
        color: #E5E7EB;
      }
      .share-ribbon, .share-slides-sub, .share-media-meta, .share-toc summary, .doc-meta, figcaption {
        color: #9CA3AF !important;
      }
      td { border-color: #2A303C !important; }
      tbody tr:nth-child(even) { background: #161922 !important; }
      code { background: #1F2430 !important; color: #E2E8F0; }
    }
    @media print {
      .share-ribbon, .share-companion-bar, .share-toc { display: none !important; }
    }
  `;

  return anchoredHtml
    .replace("</style>", `${extraCss}\n  </style>`)
    .replace("<body>", `<body>\n  ${topRibbonHtml}`)
    .replace("<main>", `${companionSectionHtml}\n  ${tocHtml}\n  <main>`);
}

if (import.meta.url && process.argv[1] === fileURLToPath(import.meta.url)) {
  const sampleReport: WhitePaperReport = {
    id: "wp_share_test",
    userId: "secret-owner-uid-999",
    actionItemId: "act_1",
    query: "Solid-state batteries",
    title: "Solid-State Batteries 2026 <script>alert(1)</script>",
    subtitle: "Industrial scale-up economics",
    abstract: "Solid-state cells cross 450 Wh/kg in pilot lines.",
    keyMetrics: [{ label: "Density", value: "450 Wh/kg" }],
    markdown: "## 1. Executive Context\nPilot yield crossed 88%.\n\n## 2. Supply Chain\nDry-electrode coating halves energy cost.",
    sources: [{ uri: "https://example.com/report", title: "DOE Report" }],
    assets: [],
    style: "editorial",
    engine: "adk",
    status: "completed",
    stageLabel: "Complete",
    progressPercent: 100,
    wordCount: 950,
    estimatedReadMinutes: 5,
    googleSlidesUrl: "https://docs.google.com/presentation/d/abc123/edit",
    googleSlidesCount: 11,
    googleSlidesMode: "executive",
    fullAudioStatus: "completed",
    fullAudioAssetId: "audio-full",
    fullAudioDurationSeconds: 185,
    fullAudioVoiceName: "Aoede",
    createdAt: "2026-12-13T00:00:00Z",
    updatedAt: "2026-12-13T00:00:00Z",
  };
  const link: ReportShareLink = {
    token: "ab".repeat(32),
    userId: sampleReport.userId,
    reportId: sampleReport.id,
    createdAt: "2026-12-13T00:00:00Z",
    expiresAt: "2026-12-27T00:00:00Z",
    revoked: false,
    viewCount: 0,
    includeSlidesLink: true,
    includeAudio: true,
  };
  const html = renderShareableReaderHTML({ report: sampleReport, blobs: [], shareLink: link });
  assert.ok(!html.includes("<script>alert(1)</script>"), "XSS payload must be escaped");
  assert.ok(!html.includes("secret-owner-uid-999"), "Owner UID must never leak into shared HTML");
  assert.ok(html.includes(`/r/${link.token}/audio`), "Audio player URL should be wired");
  assert.ok(html.includes("https://docs.google.com/presentation/d/abc123/edit"), "Slides CTA should appear");
  assert.ok(html.includes("Contents (2 sections)"), "Zero-JS TOC should appear");
  assert.ok(html.includes('id="sec-1-1-executive-context"'), "Heading anchors should be injected");
  console.log("share-reader self-check ✓");
}
