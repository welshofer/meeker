// Shareable Interactive Web Reader (/r/:token) for Meeker White Papers, Video Overviews, Audiobooks & Google Slides.
// Security-first design:
//   - 256-bit cryptographically random revocable share tokens with bounded TTL (1–90 days)
//   - Zero inline JavaScript -> strict `script-src 'none'` CSP for ironclad XSS immunity
//   - Zero exposure of owner UID, email, OAuth tokens, or private Firestore paths
//   - Native dark/light support, collapsible Table of Contents, inline SVG charts & Nano Banana visuals,
//     embedded HTML5 MP4 video overview with WebVTT captions & chapter pills (/r/:token/video),
//     embedded HTML5 M4A audiobook player (/r/:token/audio), and optional Google Slides quick-open card.
import assert from "node:assert/strict";
import crypto from "node:crypto";
import { fileURLToPath } from "node:url";
import type {
  AudioTranscriptPayload,
  BrandKit,
  ReportShareLink,
  ReportStyle,
  WhitePaperAssetBlob,
  WhitePaperReport,
} from "../types";
import type { DataStore } from "./firebase";
import { renderWhitePaperStandaloneHTML, normalizeReportStyle } from "./report-html";
import { sanitizeBrandKit } from "./brand-kit";
import { getParallaxStoryVariant } from "./parallax-studio";
import { getTutorialVariant } from "./tutorial-studio";
import { getStudyDeckVariant, studySubjectDisplayLabel } from "./study-deck-studio";
import { explainerDomainLabel, getExplainerVariant } from "./explainer-studio";
import { getKnowledgeMapVariant } from "./knowledge-map-studio";
import { getPracticeExamVariant, practiceExamModeLabel } from "./practice-exam-studio";
import { getDecisionMatrixVariant } from "./decision-matrix-studio";
import { getSheetVariant } from "./sheets-studio";
import { documentTemplateLabel, getDocumentVariant } from "./document-studio";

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

function formatTimestampMinSec(seconds: number): string {
  const total = Math.max(0, Math.floor(Number.isFinite(seconds) ? seconds : 0));
  const mins = Math.floor(total / 60);
  const rem = total % 60;
  return `${mins}:${String(rem).padStart(2, "0")}`;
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
  includeVideo?: boolean;
  includeParallaxStory?: boolean;
  includeTutorial?: boolean;
  includeStudyDeck?: boolean;
  includeExplainer?: boolean;
  includeInfographic?: boolean;
  includeKnowledgeMap?: boolean;
  includePracticeExam?: boolean;
  includeDecisionMatrix?: boolean;
  includeSheet?: boolean;
  includeDoc?: boolean;
  allowStudentSync?: boolean;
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
      const wantSlidesLink = opts.includeSlidesLink !== undefined ? Boolean(opts.includeSlidesLink) : Boolean(existing.includeSlidesLink);
      const wantAudio = opts.includeAudio !== undefined ? Boolean(opts.includeAudio) : Boolean(existing.includeAudio);
      const wantVideo = opts.includeVideo !== undefined ? Boolean(opts.includeVideo) : existing.includeVideo !== false;
      const wantParallaxStory = opts.includeParallaxStory !== undefined ? Boolean(opts.includeParallaxStory) : existing.includeParallaxStory !== false;
      const wantTutorial = opts.includeTutorial !== undefined ? Boolean(opts.includeTutorial) : existing.includeTutorial !== false;
      const wantStudyDeck = opts.includeStudyDeck !== undefined ? Boolean(opts.includeStudyDeck) : existing.includeStudyDeck !== false;
      const wantExplainer = opts.includeExplainer !== undefined ? Boolean(opts.includeExplainer) : existing.includeExplainer !== false;
      const wantInfographic = opts.includeInfographic !== undefined ? Boolean(opts.includeInfographic) : existing.includeInfographic !== false;
      const wantKnowledgeMap = opts.includeKnowledgeMap !== undefined ? Boolean(opts.includeKnowledgeMap) : existing.includeKnowledgeMap !== false;
      const wantPracticeExam = opts.includePracticeExam !== undefined ? Boolean(opts.includePracticeExam) : existing.includePracticeExam !== false;
      const wantDecisionMatrix = opts.includeDecisionMatrix !== undefined ? Boolean(opts.includeDecisionMatrix) : existing.includeDecisionMatrix !== false;
      const wantSheet = opts.includeSheet !== undefined ? Boolean(opts.includeSheet) : existing.includeSheet !== false;
      const wantDoc = opts.includeDoc !== undefined ? Boolean(opts.includeDoc) : existing.includeDoc !== false;
      const wantSync = opts.allowStudentSync !== undefined ? Boolean(opts.allowStudentSync) : Boolean(existing.allowStudentSync);
      const needsUpdate =
        wantSlidesLink !== Boolean(existing.includeSlidesLink) ||
        wantAudio !== Boolean(existing.includeAudio) ||
        wantVideo !== (existing.includeVideo !== false) ||
        wantParallaxStory !== (existing.includeParallaxStory !== false) ||
        wantTutorial !== (existing.includeTutorial !== false) ||
        wantStudyDeck !== (existing.includeStudyDeck !== false) ||
        wantExplainer !== (existing.includeExplainer !== false) ||
        wantInfographic !== (existing.includeInfographic !== false) ||
        wantKnowledgeMap !== (existing.includeKnowledgeMap !== false) ||
        wantPracticeExam !== (existing.includePracticeExam !== false) ||
        wantDecisionMatrix !== (existing.includeDecisionMatrix !== false) ||
        wantSheet !== (existing.includeSheet !== false) ||
        wantDoc !== (existing.includeDoc !== false) ||
        wantSync !== Boolean(existing.allowStudentSync);
      if (needsUpdate) {
        const updatedLink = await store.saveReportShareLink({
          ...existing,
          includeSlidesLink: wantSlidesLink,
          includeAudio: wantAudio,
          includeVideo: wantVideo,
          includeParallaxStory: wantParallaxStory,
          includeTutorial: wantTutorial,
          includeStudyDeck: wantStudyDeck,
          includeExplainer: wantExplainer,
          includeInfographic: wantInfographic,
          includeKnowledgeMap: wantKnowledgeMap,
          includePracticeExam: wantPracticeExam,
          includeDecisionMatrix: wantDecisionMatrix,
          includeSheet: wantSheet,
          includeDoc: wantDoc,
          allowStudentSync: wantSync,
          shareUrl: `${cleanBase}/r/${existing.token}`,
        });
        if (wantSync !== Boolean(existing.allowStudentSync)) {
          await store.updateWhitePaperReport(userId, reportId, cur => ({
            ...cur,
            shareAllowStudentSync: wantSync,
            updatedAt: new Date().toISOString(),
          }));
        }
        return { ...updatedLink, shareUrl: `${cleanBase}/r/${existing.token}` };
      }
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
  const allowStudentSync = Boolean(opts.allowStudentSync);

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
    includeVideo: opts.includeVideo !== false,
    includeParallaxStory: opts.includeParallaxStory ?? true,
    includeTutorial: opts.includeTutorial !== false,
    includeStudyDeck: opts.includeStudyDeck !== false,
    includeExplainer: opts.includeExplainer !== false,
    includeInfographic: opts.includeInfographic !== false,
    includeKnowledgeMap: opts.includeKnowledgeMap !== false,
    includePracticeExam: opts.includePracticeExam !== false,
    includeDecisionMatrix: opts.includeDecisionMatrix !== false,
    includeSheet: opts.includeSheet !== false,
    includeDoc: opts.includeDoc !== false,
    allowStudentSync,
    shareUrl,
  });

  await store.updateWhitePaperReport(userId, reportId, cur => ({
    ...cur,
    shareToken: token,
    shareUrl,
    shareExpiresAt: expiresAt,
    shareAllowStudentSync: allowStudentSync,
    updatedAt: now.toISOString(),
  }));

  return { ...saved, shareUrl };
}

export async function revokeReportShareLink(opts: {
  store: DataStore;
  userId: string;
  reportId: string;
}): Promise<{ revokedCount: number }> {
  const { store, userId, reportId } = opts;
  const revokedCount = await store.revokeReportShareLinks(userId, reportId);
  await store.updateWhitePaperReport(userId, reportId, cur => ({
    ...cur,
    shareToken: undefined,
    shareUrl: undefined,
    shareExpiresAt: undefined,
    shareAllowStudentSync: undefined,
    updatedAt: new Date().toISOString(),
  }));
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
  hasVideo?: boolean;
  videoUrl?: string;
  videoThumbUrl?: string;
  videoVttUrl?: string;
  audioTranscript?: AudioTranscriptPayload | null;
}): string {
  const { report, blobs, shareLink } = opts;
  const style: ReportStyle = normalizeReportStyle(report.style);
  const bk = opts.brandKit?.enabled ? sanitizeBrandKit(opts.brandKit) : undefined;

  const baseHtml = renderWhitePaperStandaloneHTML(report, blobs, style, bk);
  const headings = extractMarkdownHeadings(report.markdown);
  const anchoredHtml = annotateHeadingAnchors(baseHtml, headings);

  const safeSlidesUrl = shareLink.includeSlidesLink ? safeExternalUrl(report.googleSlidesUrl) : null;
  const nativeSlidesVariant = shareLink.includeSlidesLink
    ? (report.slidesVariants || []).slice().reverse().find(v => Boolean(v.htmlAssetId))
    : undefined;
  const hasNativeSlides = Boolean(nativeSlidesVariant?.htmlAssetId);
  const activeInfographicVariant = shareLink.includeInfographic !== false && report.infographicStatus === "completed"
    ? ((report.infographicVariants || []).slice().reverse()[0]
      || (report.infographicAssetId
        ? {
            id: "legacy-main",
            title: report.infographicTitle || report.title,
            visualThemeName: "Infographic",
            format: report.infographicOrientation === "landscape" ? "landscape" : "portrait",
            renderMode: "illustrated",
            carouselAssetIds: undefined,
          }
        : undefined))
    : undefined;
  const hasAudio = Boolean(shareLink.includeAudio && report.fullAudioStatus === "completed" && report.fullAudioAssetId);

  const activeVideoVariant =
    (report.videoVariants || []).find(v => v.assetId === report.videoAssetId)
    || (report.videoVariants && report.videoVariants.length > 0
      ? report.videoVariants[report.videoVariants.length - 1]
      : undefined);
  const inferredHasVideo = Boolean(
    shareLink.includeVideo !== false
    && report.videoStatus === "completed"
    && (report.videoAssetId || (report.videoVariants && report.videoVariants.length > 0)),
  );
  const hasVideo = opts.hasVideo !== undefined ? Boolean(opts.hasVideo) : inferredHasVideo;
  const resolvedVideoUrl = opts.videoUrl || `/r/${shareLink.token}/video`;
  const resolvedVideoThumbUrl = opts.videoThumbUrl || `/r/${shareLink.token}/video/thumb`;
  const resolvedVideoVttUrl = opts.videoVttUrl
    || (report.videoVttAssetId || activeVideoVariant?.vttAssetId
      ? `/r/${shareLink.token}/video/captions.vtt`
      : undefined);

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

  const activeParallaxStory = shareLink.includeParallaxStory !== false
    ? getParallaxStoryVariant(report)
    : undefined;
  const activeTutorial = shareLink.includeTutorial !== false
    ? getTutorialVariant(report)
    : undefined;
  const activeStudyDeck = shareLink.includeStudyDeck !== false
    ? getStudyDeckVariant(report)
    : undefined;
  const activeExplainer = shareLink.includeExplainer !== false
    ? getExplainerVariant(report)
    : undefined;
  const activeKnowledgeMap = shareLink.includeKnowledgeMap !== false
    ? getKnowledgeMapVariant(report)
    : undefined;
  const activePracticeExam = shareLink.includePracticeExam !== false
    ? getPracticeExamVariant(report)
    : undefined;
  const activeDecisionMatrix = shareLink.includeDecisionMatrix !== false
    ? getDecisionMatrixVariant(report)
    : undefined;
  const activeSheetVariant = shareLink.includeSheet !== false
    ? getSheetVariant(report)
    : undefined;
  const activeDocVariant = shareLink.includeDoc !== false
    ? getDocumentVariant(report)
    : undefined;

  const mediaBarParts: string[] = [];
  if (activeDocVariant && (activeDocVariant.markdownAssetId || activeDocVariant.htmlAssetId || activeDocVariant.docUrl)) {
    const docHref = `/r/${encodeURIComponent(shareLink.token)}/doc${activeDocVariant.id && activeDocVariant.id !== "doc-legacy" ? `?variantId=${encodeURIComponent(activeDocVariant.id)}` : ""}`;
    const safeExternalDoc = activeDocVariant.docUrl && /^https?:\/\//i.test(activeDocVariant.docUrl.trim())
      ? activeDocVariant.docUrl.trim()
      : "";
    const docMeta = [
      documentTemplateLabel(activeDocVariant.templateKind),
      activeDocVariant.wordCount ? `${activeDocVariant.wordCount} words` : "",
      activeDocVariant.visualThemeName,
    ].filter(Boolean).join(" · ");
    mediaBarParts.push(`
      <div class="share-media-card share-story-row">
        <div>
          <div class="share-pill share-pill-story" style="background:#EFF6FF;color:#1D4ED8;border-color:#BFDBFE;">${escapeHtml(documentTemplateLabel(activeDocVariant.templateKind).toUpperCase())}</div>
          <div class="share-slides-title">${escapeHtml(activeDocVariant.title || report.title)}</div>
          <div class="share-slides-sub">${escapeHtml(docMeta)}</div>
        </div>
        <div style="display:flex;gap:8px;flex-wrap:wrap;align-items:center;">
          ${(activeDocVariant.markdownAssetId || activeDocVariant.htmlAssetId) ? `<a class="share-cta share-cta-story" style="background:#1D4ED8;" href="${escapeHtml(docHref)}">Read Document →</a>` : ""}
          ${safeExternalDoc ? `<a class="share-cta" style="background:#1E40AF;" href="${escapeHtml(safeExternalDoc)}" target="_blank" rel="noopener noreferrer">Open Google Doc ↗</a>` : ""}
        </div>
      </div>`);
  }
  if (activeSheetVariant) {
    const sheetHref = `/r/${encodeURIComponent(shareLink.token)}/sheet${activeSheetVariant.id && activeSheetVariant.id !== "sheet-legacy" ? `?variantId=${encodeURIComponent(activeSheetVariant.id)}` : ""}`;
    const safeExternalSheet = activeSheetVariant.sheetUrl && /^https?:\/\//i.test(activeSheetVariant.sheetUrl.trim())
      ? activeSheetVariant.sheetUrl.trim()
      : "";
    const sheetMeta = [
      `${activeSheetVariant.tabCount || 1} tabs`,
      activeSheetVariant.rowCount ? `${activeSheetVariant.rowCount} rows` : "",
      "Interactive What-If Explorer",
    ].filter(Boolean).join(" · ");
    mediaBarParts.push(`
      <div class="share-media-card share-story-row">
        <div>
          <div class="share-pill share-pill-story" style="background:#ECFDF5;color:#065F46;border-color:#A7F3D0;">INTERACTIVE DATA WORKBOOK</div>
          <div class="share-slides-title">${escapeHtml(activeSheetVariant.title || report.googleSheetTitle || report.title)}</div>
          <div class="share-slides-sub">${escapeHtml(sheetMeta)}</div>
        </div>
        <div style="display:flex;gap:8px;flex-wrap:wrap;align-items:center;">
          ${activeSheetVariant.specAssetId ? `<a class="share-cta share-cta-story" style="background:#047857;" href="${escapeHtml(sheetHref)}">Explore Data & What-If →</a>` : ""}
          ${safeExternalSheet ? `<a class="share-cta" style="background:#065F46;" href="${escapeHtml(safeExternalSheet)}" target="_blank" rel="noopener noreferrer">Open Google Sheet ↗</a>` : ""}
        </div>
      </div>`);
  }
  if (activeDecisionMatrix) {
    const decHref = `/r/${encodeURIComponent(shareLink.token)}/decision`;
    const decMeta = [
      `${activeDecisionMatrix.optionCount} options`,
      `${activeDecisionMatrix.criterionCount} weighted criteria`,
      activeDecisionMatrix.winnerName ? `Top pick: ${activeDecisionMatrix.winnerName}` : "",
    ].filter(Boolean).join(" · ");
    mediaBarParts.push(`
      <div class="share-media-card share-story-row">
        <div>
          <div class="share-pill share-pill-story" style="background:#FFFBEB;color:#92400E;border-color:#FDE68A;">WEIGHTED DECISION MATRIX</div>
          <div class="share-slides-title">${escapeHtml(activeDecisionMatrix.title || report.decisionMatrixTitle || report.title)}</div>
          <div class="share-slides-sub">${escapeHtml(decMeta)}</div>
        </div>
        <a class="share-cta share-cta-story" style="background:#B45309;" href="${escapeHtml(decHref)}">Explore Trade-Offs →</a>
      </div>`);
  }
  if (activePracticeExam) {
    const examHref = `/r/${encodeURIComponent(shareLink.token)}/exam`;
    const examMeta = [
      practiceExamModeLabel(activePracticeExam.mode),
      `${activePracticeExam.questionCount} questions`,
      `${activePracticeExam.timeLimitMinutes} min`,
    ].join(" · ");
    mediaBarParts.push(`
      <div class="share-media-card share-story-row">
        <div>
          <div class="share-pill share-pill-story" style="background:#FEF2F2;color:#991B1B;border-color:#FECACA;">TIMED PRACTICE EXAM</div>
          <div class="share-slides-title">${escapeHtml(activePracticeExam.title || report.practiceExamTitle || report.title)}</div>
          <div class="share-slides-sub">${escapeHtml(examMeta)}</div>
        </div>
        <a class="share-cta share-cta-story" style="background:#991B1B;" href="${escapeHtml(examHref)}">Take Timed Exam →</a>
      </div>`);
  }
  if (activeKnowledgeMap) {
    const kmHref = `/r/${encodeURIComponent(shareLink.token)}/map`;
    const kmMeta = [
      activeKnowledgeMap.mode === "concept_prerequisite" ? "Prerequisite Graph" : "Causal & Argument Map",
      `${activeKnowledgeMap.nodeCount} nodes`,
      `${activeKnowledgeMap.edgeCount} links`,
    ].join(" · ");
    mediaBarParts.push(`
      <div class="share-media-card share-story-row">
        <div>
          <div class="share-pill share-pill-story" style="background:#EEF2FF;color:#3730A3;border-color:#C7D2FE;">INTERACTIVE KNOWLEDGE MAP</div>
          <div class="share-slides-title">${escapeHtml(activeKnowledgeMap.title || report.knowledgeMapTitle || report.title)}</div>
          <div class="share-slides-sub">${escapeHtml(kmMeta)}</div>
        </div>
        <a class="share-cta share-cta-story" style="background:#3730A3;" href="${escapeHtml(kmHref)}">Explore Graph →</a>
      </div>`);
  }
  if (activeExplainer) {
    const expHref = `/r/${encodeURIComponent(shareLink.token)}/explainer`;
    const expMeta = [
      explainerDomainLabel(activeExplainer.domain),
      `${activeExplainer.controlCount} levers`,
      `${activeExplainer.visualCount} live visuals`,
    ].join(" · ");
    mediaBarParts.push(`
      <div class="share-media-card share-story-row">
        <div>
          <div class="share-pill share-pill-story">INTERACTIVE EXPLAINER</div>
          <div class="share-slides-title">${escapeHtml(activeExplainer.title || report.explainerTitle || report.title)}</div>
          <div class="share-slides-sub">${escapeHtml(expMeta)}</div>
        </div>
        <a class="share-cta share-cta-story" href="${escapeHtml(expHref)}">Launch Interactive Model →</a>
      </div>`);
  }
  if (activeTutorial) {
    const tutHref = `/r/${encodeURIComponent(shareLink.token)}/tutorial`;
    const tutPdfHref = activeTutorial.pdfAssetId
      ? `/r/${encodeURIComponent(shareLink.token)}/tutorial.pdf`
      : null;
    const tutMeta = [
      `${activeTutorial.problemCount} ${activeTutorial.problemCount === 1 ? "problem" : "problems"}`,
      activeTutorial.plotCount > 0 ? `${activeTutorial.plotCount} ${activeTutorial.plotCount === 1 ? "graph" : "graphs"}` : "",
      activeTutorial.pageCount ? `${activeTutorial.pageCount}-page PDF` : "",
      activeTutorial.learnerName ? `For ${activeTutorial.learnerName}` : "",
    ].filter(Boolean).join(" · ");
    const tutTitle = activeTutorial.title || report.tutorialTitle || report.title;
    mediaBarParts.push(`
      <div class="share-media-card share-story-row">
        <div>
          <div class="share-pill share-pill-story" style="background:#EDF4F4;color:#176D73;border-color:#C7D8D9;">STEP-BY-STEP TUTORIAL GUIDE</div>
          <div class="share-story-title">${escapeHtml(tutTitle)}</div>
          <div class="share-story-sub">${escapeHtml(tutMeta || "Verified step-by-step coaching guide")}</div>
        </div>
        <div style="display:flex;gap:8px;flex-wrap:wrap;">
          <a class="share-cta share-cta-story" style="background:#176D73;" href="${escapeHtml(tutHref)}">Open Tutorial →</a>
          ${tutPdfHref ? `<a class="share-cta" style="background:#213743;color:#fff;" href="${escapeHtml(tutPdfHref)}">Download PDF</a>` : ""}
        </div>
      </div>`);
  }
  if (activeStudyDeck) {
    const deckHref = `/r/${encodeURIComponent(shareLink.token)}/deck`;
    const deckSubjectLabel = studySubjectDisplayLabel(activeStudyDeck.subject);
    const deckDueLabel = activeStudyDeck.dueCount > 0
      ? `${activeStudyDeck.dueCount} due`
      : "All caught up";
    const deckMeta = [
      `${activeStudyDeck.cardCount} ${activeStudyDeck.cardCount === 1 ? "card" : "cards"}`,
      deckDueLabel,
      activeStudyDeck.masteredCount > 0 ? `${activeStudyDeck.masteredCount} mastered` : "",
      activeStudyDeck.protocolStandard || "",
    ].filter(Boolean).join(" · ");
    const deckTitle = activeStudyDeck.title || report.studyDeckTitle || report.title;
    mediaBarParts.push(`
      <div class="share-media-card share-deck-row">
        <div>
          <div class="share-deck-badges">
            <span class="share-pill share-pill-deck">SPACED-REPETITION STUDY DECK</span>
            <span class="share-pill share-pill-deck-subject">${escapeHtml(deckSubjectLabel.toUpperCase())}</span>
          </div>
          <div class="share-story-title">${escapeHtml(deckTitle)}</div>
          <div class="share-story-sub">${escapeHtml(deckMeta || "Active-recall flashcards & quiz")}</div>
        </div>
        <a class="share-cta share-cta-deck" href="${escapeHtml(deckHref)}">Study Flashcards →</a>
      </div>`);
  }
  if (activeParallaxStory) {
    const storyHref = `/r/${encodeURIComponent(shareLink.token)}/story`;
    const sceneCount = activeParallaxStory.sceneCount || activeParallaxStory.scenes?.length || 0;
    const planeCount = activeParallaxStory.layerCount
      || (activeParallaxStory.scenes || []).reduce((sum, sc) => sum + (sc.planeCount || 1), 0);
    const storyMeta = [
      sceneCount > 0 ? `${sceneCount} scene${sceneCount === 1 ? "" : "s"}` : "",
      planeCount > 0 ? `${planeCount} depth plane${planeCount === 1 ? "" : "s"}` : "",
    ].filter(Boolean).join(" · ");
    const storyTitle = activeParallaxStory.title || report.parallaxStoryTitle || report.title;
    mediaBarParts.push(`
      <div class="share-media-card share-story-row">
        <div>
          <div class="share-pill share-pill-story">INTERACTIVE 2.5D PARALLAX STORY</div>
          <div class="share-story-title">${escapeHtml(storyTitle)}</div>
          <div class="share-story-sub">${escapeHtml(storyMeta || "Multi-plane native RGBA depth feature")}</div>
        </div>
        <a class="share-cta share-cta-story" href="${escapeHtml(storyHref)}">Open 2.5D Story →</a>
      </div>`);
  }
  if (hasVideo) {
    const videoMode = report.videoMode || activeVideoVariant?.mode || "explainer";
    const videoModeLabel = videoMode === "cinematic"
      ? "Cinematic · Veo 3.1"
      : videoMode === "parallax"
        ? "2.5D Parallax"
        : "Explainer";
    const videoAspect = report.videoAspectRatio || activeVideoVariant?.aspectRatio || "landscape";
    const videoAspectLabel = videoAspect === "portrait" ? "9:16" : "16:9";
    const videoDurationSec = report.videoDurationSeconds ?? activeVideoVariant?.durationSeconds;
    const videoDurationLabel = videoDurationSec && videoDurationSec > 0
      ? formatTimestampMinSec(videoDurationSec)
      : undefined;
    const videoChapters = (report.videoChapters && report.videoChapters.length > 0)
      ? report.videoChapters
      : (activeVideoVariant?.chapters || []);
    const videoTitle = report.videoTitle || activeVideoVariant?.title;

    const badgesHtml = [
      `<span class="share-video-badge share-video-badge-mode">${escapeHtml(videoModeLabel)}</span>`,
      ...(videoDurationLabel
        ? [`<span class="share-video-badge">${escapeHtml(videoDurationLabel)}</span>`]
        : []),
      `<span class="share-video-badge">${escapeHtml(videoAspectLabel)}</span>`,
    ].join("");

    const trackHtml = resolvedVideoVttUrl
      ? `\n          <track kind="captions" srclang="en" label="English" src="${escapeHtml(resolvedVideoVttUrl)}" />`
      : "";

    const chapterVideoBase = resolvedVideoUrl ? resolvedVideoUrl.split("#")[0] : "";
    const chaptersHtml = videoChapters.length > 0
      ? `
        <nav class="share-video-chapters" aria-label="Video chapters">
          ${videoChapters
            .map(ch => {
              const startSec = Math.max(0, Math.floor(Number(ch.startSeconds) || 0));
              const timeLabel = formatTimestampMinSec(startSec);
              const chapterAria = `Jump to ${timeLabel}: ${ch.title}`;
              if (chapterVideoBase) {
                return `<a class="share-chapter-pill" href="${escapeHtml(`${chapterVideoBase}#t=${startSec}`)}" aria-label="${escapeHtml(chapterAria)}" title="${escapeHtml(chapterAria)}"><span class="share-chapter-time">${escapeHtml(timeLabel)}</span> <span class="share-chapter-title">${escapeHtml(ch.title)}</span></a>`;
              }
              return `<span class="share-chapter-pill"><span class="share-chapter-time">${escapeHtml(timeLabel)}</span> <span class="share-chapter-title">${escapeHtml(ch.title)}</span></span>`;
            })
            .join("")}
        </nav>`
      : "";

    mediaBarParts.push(`
      <div class="share-media-card share-video-card">
        <div class="share-video-header">
          <div class="share-video-heading">
            <span class="share-pill share-pill-video">Video Overview</span>
            ${videoTitle ? `<span class="share-video-title">${escapeHtml(videoTitle)}</span>` : ""}
          </div>
          <div class="share-video-badges">${badgesHtml}</div>
        </div>
        <video controls playsinline preload="metadata" poster="${escapeHtml(resolvedVideoThumbUrl)}" style="width:100%;max-height:540px;border-radius:12px;background:#09090b;">
          <source src="${escapeHtml(resolvedVideoUrl)}" type="video/mp4" />${trackHtml}
          Your browser does not support embedded video playback.
        </video>${chaptersHtml}
      </div>`);
  }
  if (hasAudio) {
    const audioTitle = report.fullAudioFormat === "immersive" ? "IMMERSIVE PODCAST"
      : report.fullAudioFormat === "podcast" ? "2-HOST PODCAST" : "STUDIO AUDIOBOOK";
    const cast = report.fullAudioFormat === "immersive" && report.fullAudioImmersive
      ? report.fullAudioImmersive.cast.map(member => member.voiceName)
      : [report.fullAudioVoiceName, report.fullAudioCohostVoiceName].filter(Boolean);
    const activeAudioId = report.audioActiveVariantId;
    const audioQuery = activeAudioId ? `?variantId=${encodeURIComponent(activeAudioId)}` : "";
    const transcript = opts.audioTranscript;
    const audioChapters = transcript?.chapters && transcript.chapters.length > 0
      ? transcript.chapters
      : ((report.audioVariants || []).find(v => v.id === activeAudioId)?.chapters || []);
    const chapterPillsHtml = audioChapters.length > 0
      ? `<div class="share-audio-chapters">${audioChapters
          .map(ch => `<span class="share-chapter-chip"><strong>${escapeHtml(formatTimestampMinSec(Math.floor(ch.startMs / 1000)))}</strong> ${escapeHtml(ch.title)}</span>`)
          .join("")}</div>`
      : "";
    const turnsHtml = transcript && transcript.turns.length > 0
      ? `<details class="share-audio-transcript">
          <summary>Interactive Transcript (${transcript.turns.length} segments${audioChapters.length > 0 ? ` · ${audioChapters.length} chapters` : ""})</summary>
          <ol class="share-transcript-list">${transcript.turns
            .map(turn => `<li><div class="share-turn-head"><span class="share-turn-speaker">${escapeHtml(turn.speaker)}${turn.voiceName ? ` (${escapeHtml(turn.voiceName)})` : ""}</span><span class="share-turn-time">${escapeHtml(formatTimestampMinSec(Math.floor(turn.startMs / 1000)))}</span></div><p>${escapeHtml(turn.text)}</p></li>`)
            .join("")}</ol>
        </details>`
      : "";
    mediaBarParts.push(`
      <div class="share-media-card">
        <div class="share-media-meta">
          <span class="share-pill">${audioTitle}</span>
          <span>${escapeHtml([audioDur, cast.join(", ")].filter(Boolean).join(" · "))}</span>
        </div>
        <audio controls preload="metadata" src="/r/${escapeHtml(shareLink.token)}/audio${audioQuery}">
          Your browser does not support embedded audio playback.
        </audio>${chapterPillsHtml}${turnsHtml}
      </div>`);
  }
  if (hasNativeSlides || safeSlidesUrl) {
    const slideMeta = [
      (nativeSlidesVariant?.slideCount || report.googleSlidesCount)
        ? `${nativeSlidesVariant?.slideCount || report.googleSlidesCount} slides`
        : "Executive deck",
      (nativeSlidesVariant?.deckMode || report.googleSlidesMode)
        ? `${nativeSlidesVariant?.deckMode || report.googleSlidesMode} mode`
        : "",
    ].filter(Boolean).join(" · ");
    const nativeSlidesHref = `/r/${escapeHtml(shareLink.token)}/slides${nativeSlidesVariant ? `?variantId=${encodeURIComponent(nativeSlidesVariant.id)}` : ""}`;
    mediaBarParts.push(`
      <div class="share-media-card share-slides-row">
        <div>
          <div class="share-pill share-pill-gold">${hasNativeSlides ? "INTERACTIVE SLIDE DECK" : "GOOGLE SLIDES DECK"}</div>
          <div class="share-slides-title">${escapeHtml(nativeSlidesVariant?.title || report.googleSlidesTitle || report.title)}</div>
          <div class="share-slides-sub">${escapeHtml(slideMeta)}</div>
        </div>
        <div style="display:flex;gap:8px;flex-wrap:wrap;align-items:center;">
          ${hasNativeSlides ? `<a class="share-cta" href="${nativeSlidesHref}" target="_blank" rel="noopener noreferrer">Present Slides ↗</a>` : ""}
          ${safeSlidesUrl ? `<a class="share-cta" href="${escapeHtml(safeSlidesUrl)}" target="_blank" rel="noopener noreferrer">Open Slides ↗</a>` : ""}
        </div>
      </div>`);
  }
  if (activeInfographicVariant) {
    const fmtLabel = activeInfographicVariant.format === "carousel"
      ? `${activeInfographicVariant.carouselAssetIds?.length || 6}-Card Swipeable Carousel`
      : activeInfographicVariant.format === "print_sheet"
        ? "Print 1-Pager"
        : activeInfographicVariant.format === "landscape"
          ? "16:9 Widescreen"
          : "3:4 Poster";
    const modeLabel = activeInfographicVariant.renderMode === "hybrid_vector" ? "Hybrid Vector" : "4K Poster";
    const infoHref = `/r/${escapeHtml(shareLink.token)}/infographic${activeInfographicVariant.id !== "legacy-main" ? `?variantId=${encodeURIComponent(activeInfographicVariant.id)}` : ""}`;
    mediaBarParts.push(`
      <div class="share-media-card share-slides-row">
        <div>
          <div class="share-pill">${escapeHtml(modeLabel.toUpperCase())} INFOGRAPHIC</div>
          <div class="share-slides-title">${escapeHtml(activeInfographicVariant.title || report.title)}</div>
          <div class="share-slides-sub">${escapeHtml([fmtLabel, activeInfographicVariant.visualThemeName].filter(Boolean).join(" · "))}</div>
        </div>
        <a class="share-cta" href="${infoHref}" target="_blank" rel="noopener noreferrer">Open Infographic ↗</a>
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
    .share-audio-chapters {
      display: flex;
      flex-wrap: wrap;
      gap: 6px;
      margin-top: 10px;
    }
    .share-chapter-chip {
      font-size: 8pt;
      color: #334155;
      background: #FFFFFF;
      border: 1px solid #E2E8F0;
      border-radius: 999px;
      padding: 3px 9px;
    }
    .share-chapter-chip strong {
      color: #0F766E;
      margin-right: 4px;
      font-variant-numeric: tabular-nums;
    }
    .share-audio-transcript {
      margin-top: 10px;
      border-top: 1px solid #E2E8F0;
      padding-top: 8px;
    }
    .share-audio-transcript summary {
      cursor: pointer;
      font-size: 8.6pt;
      font-weight: 700;
      color: #0F766E;
      list-style: none;
    }
    .share-transcript-list {
      margin: 10px 0 0 0;
      padding: 0;
      list-style: none;
      display: grid;
      gap: 8px;
      max-height: 320px;
      overflow-y: auto;
    }
    .share-transcript-list li {
      background: #FFFFFF;
      border: 1px solid #E2E8F0;
      border-radius: 8px;
      padding: 8px 10px;
    }
    .share-turn-head {
      display: flex;
      justify-content: space-between;
      align-items: center;
      font-size: 7.8pt;
      margin-bottom: 4px;
    }
    .share-turn-speaker {
      font-weight: 700;
      color: #0F766E;
      text-transform: uppercase;
      letter-spacing: 0.05em;
    }
    .share-turn-time {
      color: #64748B;
      font-variant-numeric: tabular-nums;
    }
    .share-transcript-list p {
      margin: 0;
      font-size: 8.8pt;
      line-height: 1.45;
      color: #1E293B;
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
    .share-pill-video {
      background: rgba(79, 70, 229, 0.12);
      color: #4338CA;
      text-transform: uppercase;
    }
    .share-pill-story {
      background: rgba(2, 132, 199, 0.14);
      color: #0369A1;
      margin-bottom: 4px;
    }
    .share-story-row {
      display: flex;
      flex-wrap: wrap;
      align-items: center;
      justify-content: space-between;
      gap: 12px;
      background: linear-gradient(135deg, #F8FAFC 0%, #EFF6FF 100%);
      border-color: #BFDBFE;
    }
    .share-story-title { font-weight: 700; font-size: 10.5pt; color: #0F172A; }
    .share-story-sub { font-size: 8.8pt; color: #475569; margin-top: 2px; }
    .share-cta-story {
      background: #0284C7;
    }
    .share-deck-row {
      display: flex;
      flex-wrap: wrap;
      align-items: center;
      justify-content: space-between;
      gap: 12px;
      background: linear-gradient(135deg, #F8FAFC 0%, #ECFDF5 100%);
      border-color: #A7F3D0;
    }
    .share-deck-badges {
      display: flex;
      flex-wrap: wrap;
      align-items: center;
      gap: 6px;
      margin-bottom: 4px;
    }
    .share-pill-deck {
      background: rgba(5, 150, 105, 0.14);
      color: #047857;
    }
    .share-pill-deck-subject {
      background: rgba(15, 23, 42, 0.08);
      color: #1E293B;
    }
    .share-cta-deck {
      background: #059669;
    }
    .share-video-card {
      padding: 14px 16px;
    }
    .share-video-header {
      display: flex;
      flex-wrap: wrap;
      align-items: center;
      justify-content: space-between;
      gap: 8px 12px;
      margin-bottom: 10px;
    }
    .share-video-heading {
      display: flex;
      flex-wrap: wrap;
      align-items: center;
      gap: 8px;
      min-width: 0;
    }
    .share-video-title {
      font-weight: 700;
      font-size: 10pt;
      color: #0F172A;
    }
    .share-video-badges {
      display: flex;
      flex-wrap: wrap;
      align-items: center;
      gap: 6px;
    }
    .share-video-badge {
      display: inline-block;
      font-size: 7.8pt;
      font-weight: 600;
      padding: 2px 8px;
      border-radius: 999px;
      background: rgba(100, 116, 139, 0.12);
      color: #334155;
      font-variant-numeric: tabular-nums;
    }
    .share-video-badge-mode {
      background: rgba(15, 23, 42, 0.08);
      color: #0F172A;
    }
    .share-video-card video {
      display: block;
    }
    .share-video-chapters {
      display: flex;
      flex-wrap: wrap;
      gap: 6px;
      margin-top: 10px;
    }
    .share-chapter-pill {
      display: inline-flex;
      align-items: center;
      gap: 5px;
      font-size: 8.2pt;
      line-height: 1.3;
      padding: 4px 9px;
      border-radius: 999px;
      background: #FFFFFF;
      border: 1px solid #E2E8F0;
      color: #334155;
      text-decoration: none;
      cursor: pointer;
      transition: background-color 0.15s ease, border-color 0.15s ease, color 0.15s ease;
    }
    .share-chapter-pill:hover {
      background: #EEF2FF;
      border-color: #C7D2FE;
      color: #1E1B4B;
      text-decoration: none;
    }
    .share-chapter-pill:focus-visible {
      outline: 2px solid #4338CA;
      outline-offset: 2px;
      border-color: #4338CA;
    }
    .share-chapter-time {
      font-family: ui-monospace, SFMono-Regular, Menlo, Monaco, Consolas, monospace;
      font-weight: 700;
      font-size: 7.8pt;
      color: #4338CA;
      font-variant-numeric: tabular-nums;
    }
    .share-chapter-title {
      font-weight: 500;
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
      .share-pill-video {
        background: rgba(129, 140, 248, 0.18) !important;
        color: #A5B4FC !important;
      }
      .share-story-row {
        background: linear-gradient(135deg, #171A21 0%, #132238 100%) !important;
        border-color: #1E3A5F !important;
      }
      .share-pill-story {
        background: rgba(56, 189, 248, 0.18) !important;
        color: #7DD3FC !important;
      }
      .share-story-title { color: #F1F5F9 !important; }
      .share-story-sub { color: #94A3B8 !important; }
      .share-cta-story { background: #0284C7 !important; }
      .share-deck-row {
        background: linear-gradient(135deg, #171A21 0%, #102822 100%) !important;
        border-color: #14532D !important;
      }
      .share-pill-deck {
        background: rgba(52, 211, 153, 0.18) !important;
        color: #6EE7B7 !important;
      }
      .share-pill-deck-subject {
        background: rgba(241, 245, 249, 0.12) !important;
        color: #E2E8F0 !important;
      }
      .share-cta-deck { background: #059669 !important; }
      .share-video-title { color: #F1F5F9 !important; }
      .share-video-badge {
        background: rgba(148, 163, 184, 0.16) !important;
        color: #CBD5E1 !important;
      }
      .share-video-badge-mode {
        background: rgba(241, 245, 249, 0.12) !important;
        color: #F8FAFC !important;
      }
      .share-chapter-pill {
        background: #1F2430 !important;
        border-color: #2A303C !important;
        color: #E2E8F0 !important;
      }
      .share-chapter-pill:hover {
        background: #283044 !important;
        border-color: #4F46E5 !important;
        color: #FFFFFF !important;
      }
      .share-chapter-pill:focus-visible {
        outline-color: #A5B4FC;
        border-color: #A5B4FC !important;
      }
      .share-chapter-time { color: #A5B4FC !important; }
      td { border-color: #2A303C !important; }
      tbody tr:nth-child(even) { background: #161922 !important; }
      code { background: #1F2430 !important; color: #E2E8F0; }
    }
    @media print {
      .share-ribbon, .share-companion-bar, .share-toc { display: none !important; }
    }
  `;

  return anchoredHtml
    .replace("</style>", () => `${extraCss}\n  </style>`)
    .replace(/<body(?=[>\s])[^>]*>/, (openTag) => `${openTag}\n  ${topRibbonHtml}`)
    .replace("<main>", () => `${companionSectionHtml}\n  ${tocHtml}\n  <main>`);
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
    videoStatus: "completed",
    videoMode: "cinematic",
    videoAspectRatio: "landscape",
    videoAssetId: "video-vid_demo",
    videoThumbnailAssetId: "video-thumb-vid_demo",
    videoVttAssetId: "video-vtt-vid_demo",
    videoTitle: "Solid-State Batteries: The 2026 Inflection",
    videoDurationSeconds: 74,
    videoChapters: [
      { index: 0, title: "Executive Context", kicker: "OPENING", startSeconds: 0, endSeconds: 16 },
      { index: 1, title: "Pilot Yield Breakthrough", kicker: "DATA", startSeconds: 16, endSeconds: 42 },
      { index: 2, title: "Supply Chain <script>alert(2)</script>", kicker: "OUTLOOK", startSeconds: 42, endSeconds: 74 },
    ],
    parallaxStoryStatus: "completed",
    parallaxStoryTitle: "Solid-State Batteries in 2.5D <script>alert(3)</script>",
    parallaxStorySceneCount: 4,
    parallaxStoryLayerCount: 11,
    parallaxStoryActiveVariantId: "ps_demo_1",
    parallaxStoryVariants: [
      {
        id: "ps_demo_1",
        title: "Solid-State Batteries in 2.5D <script>alert(3)</script>",
        style: "editorial",
        visualThemeId: "editorial_magazine",
        visualThemeName: "Editorial Magazine",
        sceneCount: 4,
        layerCount: 11,
        scenes: [
          {
            id: "scene_0",
            index: 0,
            kicker: "COVER",
            title: "Solid-State Inflection",
            body: "Pilot lines cross 450 Wh/kg.",
            copyPosition: "cover-sandwiched",
            inkTone: "light",
            accentHex: "#B45309",
            sceneAssetId: "pstory-ps_demo_1-s0-scene",
            midAssetId: "pstory-ps_demo_1-s0-mid",
            nearAssetId: "pstory-ps_demo_1-s0-near",
            planeCount: 3,
          },
        ],
        thumbnailAssetId: "pstory-ps_demo_1-s0-scene",
        createdAt: "2026-12-15T00:00:00Z",
      },
    ],
    studyDeckStatus: "completed",
    studyDeckTitle: "Solid-State Electrochemistry Deck <script>alert(4)</script>",
    studyDeckCardCount: 18,
    studyDeckDueCount: 12,
    studyDeckActiveVariantId: "deck_demo_1",
    studyDeckVariants: [
      {
        id: "deck_demo_1",
        title: "Solid-State Electrochemistry Deck <script>alert(4)</script>",
        subject: "chemistry",
        visualThemeId: "editorial_magazine",
        visualThemeName: "Editorial Magazine",
        cardCount: 18,
        dueCount: 12,
        masteredCount: 4,
        cardsAssetId: "sdeck-deck_demo_1-cards",
        htmlAssetId: "sdeck-deck_demo_1-html",
        thumbnailAssetId: "sdeck-deck_demo_1-thumb",
        createdAt: "2026-12-15T00:00:00Z",
        updatedAt: "2026-12-15T00:00:00Z",
      },
    ],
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
    includeVideo: true,
    includeParallaxStory: true,
  };
  const html = renderShareableReaderHTML({ report: sampleReport, blobs: [], shareLink: link });
  assert.ok(!html.includes("<script"), "Zero <script tags permitted in shareable reader HTML");
  assert.ok(!html.includes("secret-owner-uid-999"), "Owner UID must never leak into shared HTML");
  assert.ok(html.includes("INTERACTIVE 2.5D PARALLAX STORY"), "2.5D Parallax Story card header should render");
  assert.ok(html.includes(`href="/r/${encodeURIComponent(link.token)}/story"`), "2.5D Parallax Story link should be wired");
  assert.ok(html.includes("Open 2.5D Story →"), "2.5D Parallax Story CTA label should render");
  assert.ok(html.includes("4 scenes") && html.includes("11 depth planes") && !html.includes("Editorial Magazine"), "2.5D Story metadata should render cleanly without stamping visual theme names");
  assert.ok(html.includes("<video controls"), "Native HTML5 video player should render");
  assert.ok(html.includes(`/r/${link.token}/video`), "Video stream URL should be wired");
  assert.ok(html.includes(`/r/${link.token}/video/thumb`), "Video poster thumbnail URL should be wired");
  assert.ok(html.includes('<track kind="captions"'), "WebVTT captions track should render");
  assert.ok(html.includes(`/r/${link.token}/video/captions.vtt`), "WebVTT captions URL should be wired");
  assert.ok(html.includes("Video Overview"), "Video Overview header should render");
  assert.ok(html.includes("Cinematic · Veo 3.1"), "Cinematic mode badge should render");
  assert.ok(html.includes("1:14"), "Formatted duration badge should render");
  assert.ok(html.includes("16:9"), "Aspect ratio badge should render");
  assert.ok(html.includes("share-chapter-pill"), "Chapter pill strip should render");
  assert.ok(
    html.includes(`<a class="share-chapter-pill" href="/r/${link.token}/video#t=0"`),
    "First chapter pill must be an accessible media-fragment link (#t=0)",
  );
  assert.ok(
    html.includes(`<a class="share-chapter-pill" href="/r/${link.token}/video#t=16"`),
    "Second chapter pill must link cleanly to media fragment #t=16",
  );
  assert.ok(
    html.includes(`<a class="share-chapter-pill" href="/r/${link.token}/video#t=42"`),
    "Third chapter pill must link cleanly to media fragment #t=42",
  );
  assert.ok(
    html.includes('aria-label="Jump to 0:16: Pilot Yield Breakthrough"'),
    "Chapter links must include descriptive aria-label",
  );
  assert.ok(html.includes("0:00") && html.includes("Executive Context"), "First chapter pill should render");
  assert.ok(html.includes("0:16") && html.includes("Pilot Yield Breakthrough"), "Second chapter pill should render");
  assert.ok(html.includes(`/r/${link.token}/audio`), "Audio player URL should be wired");
  const episode = renderShareableReaderHTML({
    report: {
      ...sampleReport, fullAudioFormat: "immersive",
      fullAudioImmersive: {
        language: "automatic", pace: "natural", music: "cinematic", effects: true,
        instructions: "Private show directions",
        cast: [
          { voiceName: "Aoede", personality: "warm", accent: "natural" },
          { voiceName: "Kore", personality: "analytical", accent: "natural" },
          { voiceName: "Puck", personality: "curious", accent: "british" },
        ],
      },
    },
    blobs: [], shareLink: link,
  });
  assert.match(episode, /IMMERSIVE PODCAST/);
  assert.match(episode, /Aoede, Kore, Puck/);
  assert.doesNotMatch(episode, /Private show directions|STUDIO AUDIOBOOK/);
  assert.ok(html.includes("https://docs.google.com/presentation/d/abc123/edit"), "Slides CTA should appear");
  assert.ok(html.includes("Contents (2 sections)"), "Zero-JS TOC should appear");
  assert.ok(html.includes('id="sec-1-1-executive-context"'), "Heading anchors should be injected");

  const htmlNoVideo = renderShareableReaderHTML({
    report: sampleReport,
    blobs: [],
    shareLink: { ...link, includeVideo: false },
  });
  assert.ok(!htmlNoVideo.includes("<video controls"), "Video card must omit when includeVideo is false");
  assert.ok(!htmlNoVideo.includes("<script"), "Zero <script tags when includeVideo is false");

  const htmlNoStory = renderShareableReaderHTML({
    report: sampleReport,
    blobs: [],
    shareLink: { ...link, includeParallaxStory: false },
  });
  assert.ok(!htmlNoStory.includes(`/r/${encodeURIComponent(link.token)}/story`), "2.5D Story card must omit when includeParallaxStory is false");
  assert.ok(!htmlNoStory.includes("<script"), "Zero <script tags when includeParallaxStory is false");

  assert.ok(html.includes("SPACED-REPETITION STUDY DECK"), "Study Deck card header should render by default");
  assert.ok(html.includes(`href="/r/${encodeURIComponent(link.token)}/deck"`), "Study Deck link should point to /r/:token/deck");
  assert.ok(html.includes("18 cards") && html.includes("12 due"), "Study Deck card count and due count should render");
  assert.ok(html.includes("CHEMISTRY"), "Study Deck subject badge should render");
  assert.ok(html.includes("Study Flashcards →"), "Study Deck CTA should render");

  const htmlNoDeck = renderShareableReaderHTML({
    report: sampleReport,
    blobs: [],
    shareLink: { ...link, includeStudyDeck: false },
  });
  assert.ok(!htmlNoDeck.includes(`/r/${encodeURIComponent(link.token)}/deck`), "Study Deck card must omit when includeStudyDeck is false");
  assert.ok(!htmlNoDeck.includes("SPACED-REPETITION STUDY DECK"), "Study Deck header must omit when includeStudyDeck is false");
  assert.ok(!htmlNoDeck.includes("<script"), "Zero <script tags when includeStudyDeck is false");

  // SEC-1: Editorial style keeps bare <body> immediately followed by .share-ribbon with brand and expiry
  assert.match(html, /<body>\s*<div class="share-ribbon">/, "Editorial style must emit <body> followed immediately by .share-ribbon");
  assert.equal((html.match(/<div class="share-ribbon">/g) || []).length, 1, "Editorial style must emit exactly one .share-ribbon");
  assert.ok(html.includes("<strong>Meeker Research</strong>"), "Editorial share ribbon must display default brand name");
  assert.ok(html.includes("Link expires 2026-12-27"), "Editorial share ribbon must display link expiry date");

  // SEC-1: Literal $&, $`, $', and $$ across brandName, video chapter title/aria-label, audio transcript, and Markdown headings
  const dollarReport: WhitePaperReport = {
    ...sampleReport,
    title: "<body> Pricing & Margin Study <script>alert(9)</script>",
    markdown: "## 1. Pricing $& $` $' $$ Breakdown\nPilot yield crossed 88%.\n\n## 2. Forecast & Margins\nDry-electrode coating halves energy cost.",
    videoChapters: [
      { index: 0, title: "Chapter $& $` $' $$ One", kicker: "DATA", startSeconds: 0, endSeconds: 20 },
    ],
  };
  const dollarTranscript: AudioTranscriptPayload = {
    variantId: "aud_dollar_1",
    format: "podcast",
    title: "Dollar Pattern Episode",
    durationSeconds: 185,
    chapters: [
      { index: 0, title: "Intro $& $` $' $$", startMs: 0, endMs: 15_000, turnStartIndex: 0, turnEndIndex: 0 },
    ],
    turns: [
      {
        index: 0,
        speaker: "Host",
        voiceName: "Aoede",
        text: "Transcript $& $` $' $$ verbatim line.",
        startMs: 0,
        endMs: 15_000,
        chapterIndex: 0,
        chapterTitle: "Intro $& $` $' $$",
      },
    ],
    createdAt: "2026-12-13T00:00:00Z",
  };
  const dollarHtml = renderShareableReaderHTML({
    report: dollarReport,
    blobs: [],
    shareLink: link,
    brandKit: {
      enabled: true,
      brandName: "Acme $& $` $' $$ Labs",
      primaryHex: "#0F2942",
      secondaryHex: "#0284C7",
    },
    audioTranscript: dollarTranscript,
  });
  assert.ok(!dollarHtml.includes("<script"), "Zero <script tags permitted when inputs contain $ replacement sequences");
  assert.equal((dollarHtml.match(/<!DOCTYPE html>/g) || []).length, 1, "Exactly one <!DOCTYPE html> declaration");
  assert.equal((dollarHtml.match(/<body(?=[>\s])/g) || []).length, 1, "Exactly one <body> open tag");
  assert.equal((dollarHtml.match(/<\/body>/g) || []).length, 1, "Exactly one </body> close tag");
  assert.equal((dollarHtml.match(/<main(?=[>\s])/g) || []).length, 1, "Exactly one <main> open tag");
  assert.equal((dollarHtml.match(/<\/main>/g) || []).length, 1, "Exactly one </main> close tag");
  assert.equal((dollarHtml.match(/<\/html>/g) || []).length, 1, "Exactly one </html> close tag");
  assert.equal((dollarHtml.match(/<div class="share-ribbon">/g) || []).length, 1, "Exactly one .share-ribbon element");
  assert.ok(
    dollarHtml.includes("<strong>Acme $&amp; $ $&#39; $$ Labs</strong>"),
    "brandKit.brandName must preserve $&/$'/$$ verbatim in share ribbon",
  );
  const expectedChapterEscaped = "Chapter $&amp; $` $&#39; $$ One";
  assert.ok(
    dollarHtml.includes(`aria-label="Jump to 0:00: ${expectedChapterEscaped}"`),
    "Video chapter aria-label must preserve $&/$`/$'/$$ without attribute breakout or prefix splice",
  );
  assert.ok(
    dollarHtml.includes(`title="Jump to 0:00: ${expectedChapterEscaped}"`),
    "Video chapter title attribute must preserve $&/$`/$'/$$ verbatim",
  );
  assert.ok(
    dollarHtml.includes(`<span class="share-chapter-title">${expectedChapterEscaped}</span>`),
    "Video chapter pill text must preserve $&/$`/$'/$$ verbatim",
  );
  assert.ok(
    dollarHtml.includes("<p>Transcript $&amp; $` $&#39; $$ verbatim line.</p>"),
    "Audio transcript turn text must preserve $&/$`/$'/$$ verbatim",
  );
  assert.ok(
    dollarHtml.includes("<strong>0:00</strong> Intro $&amp; $` $&#39; $$</span>"),
    "Audio chapter chip must preserve $&/$`/$'/$$ verbatim",
  );
  assert.ok(
    dollarHtml.includes('<li class="toc-l2"><a href="#sec-1-1-pricing-breakdown">1. Pricing $&amp; $ $&#39; $$ Breakdown</a></li>'),
    "TOC link must preserve $&/$'/$$ from Markdown heading verbatim",
  );
  assert.ok(!dollarHtml.includes("<main>amp;"), "$& must never expand to <main>");
  assert.ok(!dollarHtml.includes("<body>amp;"), "$& must never expand to <body>");
  assert.ok(!dollarHtml.includes("<main>#39;"), "$' (escaped as $&#39;) must never expand to <main>");
  assert.ok(!dollarHtml.includes("<body>#39;"), "$' (escaped as $&#39;) must never expand to <body>");
  const dollarHeadEnd = dollarHtml.indexOf("</head>");
  const dollarRibbonPos = dollarHtml.indexOf('<div class="share-ribbon">');
  assert.ok(dollarHeadEnd > 0 && dollarRibbonPos > dollarHeadEnd, "Share ribbon must appear after </head> even when report.title contains <body>");
  assert.match(dollarHtml, /<body>\s*<div class="share-ribbon">/, "Editorial style must place .share-ribbon immediately after <body>");

  // SEC-1: Tufte and Crispy styles preserve <body class="tufte-mode"> and render the share ribbon
  for (const styleCase of [
    { label: "tufte", style: "tufte" as ReportStyle },
    { label: "crispy", style: "crispy" as unknown as ReportStyle },
  ]) {
    const tufteHtml = renderShareableReaderHTML({
      report: {
        ...sampleReport,
        title: "<body> Tufte Evidence Study <script>alert(10)</script>",
        style: styleCase.style,
      },
      blobs: [],
      shareLink: link,
      brandKit: {
        enabled: true,
        brandName: "Northstar <Labs> $& $$",
        primaryHex: "#0F2942",
        secondaryHex: "#0284C7",
      },
    });
    assert.ok(!tufteHtml.includes("<script"), `${styleCase.label} style must emit zero <script tags`);
    assert.equal((tufteHtml.match(/<body(?=[>\s])/g) || []).length, 1, `${styleCase.label} style must contain exactly one <body> open tag`);
    assert.equal((tufteHtml.match(/<div class="share-ribbon">/g) || []).length, 1, `${styleCase.label} style must render exactly one .share-ribbon`);
    assert.match(
      tufteHtml,
      /<body class="tufte-mode">\s*<div class="share-ribbon">/,
      `${styleCase.label} style must preserve <body class="tufte-mode"> and render .share-ribbon immediately after it`,
    );
    assert.ok(
      tufteHtml.includes("<strong>Northstar Labs $&amp; $$</strong>"),
      `${styleCase.label} share ribbon must display sanitized brand name verbatim`,
    );
    assert.ok(
      tufteHtml.includes("Link expires 2026-12-27"),
      `${styleCase.label} share ribbon must display link expiration date`,
    );
    const tufteHeadEnd = tufteHtml.indexOf("</head>");
    const tufteRibbonPos = tufteHtml.indexOf('<div class="share-ribbon">');
    assert.ok(tufteHeadEnd > 0 && tufteRibbonPos > tufteHeadEnd, `${styleCase.label} share ribbon must appear after </head>`);
  }

  // FUNC-2: createOrRefreshShareLink with regenerate=false must persist updates to all 7 visibility/sync flags while keeping the token stable
  (async () => {
    const { InMemoryStore } = await import("./firebase");
    const memStore = new InMemoryStore();
    await memStore.upsertWhitePaperReport(sampleReport);
    const created = await createOrRefreshShareLink({
      store: memStore,
      userId: sampleReport.userId,
      reportId: sampleReport.id,
      publicBaseUrl: "https://meeker.example",
      includeSlidesLink: true,
      includeAudio: true,
      includeVideo: true,
      includeParallaxStory: true,
      includeTutorial: true,
      includeStudyDeck: true,
      allowStudentSync: false,
    });
    const stableToken = created.token;

    const flagUpdates: Array<Partial<Parameters<typeof createOrRefreshShareLink>[0]> & { check: (l: ReportShareLink) => boolean; label: string }> = [
      { includeSlidesLink: false, check: l => l.includeSlidesLink === false, label: "includeSlidesLink" },
      { includeAudio: false, check: l => l.includeAudio === false, label: "includeAudio" },
      { includeVideo: false, check: l => l.includeVideo === false, label: "includeVideo" },
      { includeParallaxStory: false, check: l => l.includeParallaxStory === false, label: "includeParallaxStory" },
      { includeTutorial: false, check: l => l.includeTutorial === false, label: "includeTutorial" },
      { includeStudyDeck: false, check: l => l.includeStudyDeck === false, label: "includeStudyDeck" },
      { allowStudentSync: true, check: l => l.allowStudentSync === true, label: "allowStudentSync" },
    ];
    for (const step of flagUpdates) {
      const refreshed = await createOrRefreshShareLink({
        store: memStore,
        userId: sampleReport.userId,
        reportId: sampleReport.id,
        publicBaseUrl: "https://meeker.example",
        regenerate: false,
        ...step,
      });
      assert.equal(refreshed.token, stableToken, `Token must remain stable when toggling ${step.label}`);
      const stored = await memStore.getReportShareLink(stableToken);
      assert.ok(stored && step.check(stored), `Stored share link must persist ${step.label} update`);
    }
    const finalStored = await memStore.getReportShareLink(stableToken);
    assert.ok(
      finalStored &&
        finalStored.includeSlidesLink === false &&
        finalStored.includeAudio === false &&
        finalStored.includeVideo === false &&
        finalStored.includeParallaxStory === false &&
        finalStored.includeTutorial === false &&
        finalStored.includeStudyDeck === false &&
        finalStored.allowStudentSync === true,
      "All 7 visibility/sync flags must persist cumulatively across non-regenerating refreshes",
    );
    console.log("share-reader self-check ✓ (zero-JS CSP, all 7 visibility flags, study deck link, 2.5D story link, video player, WebVTT track, chapters, audiobook, slides, TOC verified)");
  })().catch(err => {
    console.error(err);
    process.exit(1);
  });
}
