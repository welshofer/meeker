// Unified deletion for all 10 Meeker Project Artifact kinds:
// tutorial, study_deck, parallax_story, whitepaper, slides, google_doc, google_sheet, audio, video, infographic.
// Self-check: npx tsx src/services/artifact-delete.ts
import assert from "node:assert/strict";
import { fileURLToPath } from "node:url";
import type { ActionItemRecord, WhitePaperReport } from "../types";
import { InMemoryStore, type DataStore } from "./firebase";
import { deleteInfographicVariant } from "./infographic-studio";
import { emitUserSyncEvent } from "./sync-events";
import { getAllowedTutorialAssetIds } from "./tutorial-studio";
import { deleteVideoVariant } from "./video-studio";

export type DeletableArtifactKind =
  | "tutorial"
  | "study_deck"
  | "interactive_explainer"
  | "knowledge_map"
  | "practice_exam"
  | "decision_matrix"
  | "parallax_story"
  | "whitepaper"
  | "slides"
  | "google_doc"
  | "google_sheet"
  | "audio"
  | "video"
  | "infographic";

const DELETABLE_KINDS = new Set<string>([
  "tutorial",
  "study_deck",
  "interactive_explainer",
  "knowledge_map",
  "practice_exam",
  "decision_matrix",
  "parallax_story",
  "whitepaper",
  "slides",
  "google_doc",
  "google_sheet",
  "audio",
  "video",
  "infographic",
]);

export function normalizeDeletableArtifactKind(raw: string): DeletableArtifactKind | null {
  const clean = String(raw || "").trim().toLowerCase();
  if (DELETABLE_KINDS.has(clean)) return clean as DeletableArtifactKind;
  if (clean === "white_paper") return "whitepaper";
  if (clean === "studydeck") return "study_deck";
  if (clean === "explainer" || clean === "interactiveexplainer") return "interactive_explainer";
  if (clean === "knowledgemap" || clean === "conceptmap" || clean === "map") return "knowledge_map";
  if (clean === "practiceexam" || clean === "exam" || clean === "test") return "practice_exam";
  if (clean === "decisionmatrix" || clean === "decision" || clean === "tradeoff") return "decision_matrix";
  if (clean === "parallaxstory") return "parallax_story";
  if (clean === "googledoc") return "google_doc";
  if (clean === "googlesheet") return "google_sheet";
  return null;
}

async function deleteBlobsBestEffort(
  store: DataStore,
  userId: string,
  reportId: string,
  assetIds: Array<string | undefined | null>,
): Promise<void> {
  const unique = Array.from(
    new Set(assetIds.map(x => String(x || "").trim()).filter(Boolean)),
  );
  if (unique.length === 0) return;
  await Promise.all(
    unique.map(aid => store.deleteWhitePaperAssetBlob(userId, reportId, aid).catch(() => {})),
  );
}

function collectRetainedAssetIds(report: WhitePaperReport): Set<string> {
  const retained = new Set<string>();
  const add = (...ids: Array<string | undefined | null>) => {
    for (const raw of ids) {
      const id = String(raw || "").trim();
      if (id) retained.add(id);
    }
  };
  for (const a of report.assets || []) add(a.id);
  for (const s of report.userSources || []) add(s.blobAssetId);
  add(
    report.googleSheetSpecAssetId, report.googleSheetXlsxAssetId, report.googleSheetHtmlAssetId,
    report.infographicAssetId, report.videoAssetId, report.videoThumbnailAssetId, report.videoVttAssetId,
    report.parallaxStoryThumbnailAssetId, report.tutorialPdfAssetId, report.tutorialHtmlAssetId,
    report.tutorialTexAssetId, report.tutorialThumbnailAssetId, report.explainerThumbnailAssetId,
    report.knowledgeMapThumbnailAssetId, report.practiceExamThumbnailAssetId,
    report.decisionMatrixThumbnailAssetId, report.fullAudioAssetId,
  );
  for (const v of report.whitePaperVariants || []) add(v.markdownAssetId);
  for (const v of report.googleDocVariants || []) add(v.markdownAssetId, v.htmlAssetId, v.docxAssetId);
  for (const v of report.slidesVariants || []) add(v.storyboardAssetId, v.htmlAssetId, v.handoutAssetId, v.pptxAssetId, v.thumbnailAssetId);
  for (const v of report.sheetVariants || []) add(v.specAssetId, v.xlsxAssetId, v.htmlAssetId);
  for (const v of report.infographicVariants || []) add(v.assetId, v.svgAssetId, v.planAssetId, ...(v.carouselAssetIds || []));
  for (const v of report.videoVariants || []) add(v.assetId, v.thumbnailAssetId, v.vttAssetId);
  for (const v of report.parallaxStoryVariants || []) {
    add(v.thumbnailAssetId);
    for (const sc of v.scenes || []) add(sc.sceneAssetId, sc.midAssetId, sc.nearAssetId);
  }
  for (const v of report.tutorialVariants || []) add(...getAllowedTutorialAssetIds(v));
  for (const v of report.studyDeckVariants || []) add(v.cardsAssetId, v.htmlAssetId, v.thumbnailAssetId);
  for (const v of report.explainerVariants || []) add(v.specAssetId, v.htmlAssetId, v.thumbnailAssetId);
  for (const v of report.knowledgeMapVariants || []) add(v.specAssetId, v.svgAssetId, v.htmlAssetId, v.thumbnailAssetId);
  for (const v of report.practiceExamVariants || []) add(v.specAssetId, v.packetAssetId, v.answerKeyAssetId, v.htmlAssetId, v.thumbnailAssetId, v.attemptsAssetId);
  for (const v of report.decisionMatrixVariants || []) add(v.specAssetId, v.memoAssetId, v.htmlAssetId, v.thumbnailAssetId);
  for (const v of report.audioVariants || []) add(v.assetId, v.transcriptAssetId);
  return retained;
}

async function mirrorActionItemPatch(
  store: DataStore,
  userId: string,
  actionItemId: string | undefined,
  patch: Partial<ActionItemRecord>,
): Promise<void> {
  const id = String(actionItemId || "").trim();
  if (!id || Object.keys(patch).length === 0) return;
  const updated = await store.updateActionItem(userId, id, patch).catch(() => null);
  if (updated) {
    emitUserSyncEvent(userId, { type: "action_upsert", item: updated });
  }
}

export async function deleteReportArtifact(opts: {
  store: DataStore;
  userId: string;
  reportId: string;
  kind: DeletableArtifactKind;
  variantId?: string;
}): Promise<WhitePaperReport> {
  const { store, userId, reportId, kind } = opts;
  const cleanVariantId = String(opts.variantId || "").trim();

  // Delegate video & infographic to their dedicated handlers
  if (kind === "video") {
    if (!cleanVariantId) throw new Error("Video variant ID is required");
    return deleteVideoVariant({ store, userId, reportId, variantId: cleanVariantId });
  }
  if (kind === "infographic") {
    if (!cleanVariantId) throw new Error("Infographic variant ID is required");
    return deleteInfographicVariant({ store, userId, reportId, variantId: cleanVariantId });
  }

  let candidateBlobs: Array<string | undefined | null> = [];
  let actionPatch: Partial<ActionItemRecord> = {};
  const saved = await store.updateWhitePaperReport(userId, reportId, latest => {
    candidateBlobs = [];
    actionPatch = {};
    const res = computeArtifactDeletion(latest, kind, cleanVariantId, new Date().toISOString());
    candidateBlobs = res.candidateBlobs;
    actionPatch = res.actionPatch;
    return res.updatedReport;
  });
  if (!saved) {
    throw new Error("Report not found");
  }
  const retained = collectRetainedAssetIds(saved);
  const safeBlobs = candidateBlobs
    .map(x => String(x || "").trim())
    .filter(id => id.length > 0 && !retained.has(id));
  await deleteBlobsBestEffort(store, userId, saved.id, safeBlobs);
  emitUserSyncEvent(userId, { type: "report_update", report: saved });
  await mirrorActionItemPatch(store, userId, saved.actionItemId, actionPatch);
  return saved;
}

function computeArtifactDeletion(
  report: WhitePaperReport,
  kind: Exclude<DeletableArtifactKind, "video" | "infographic">,
  cleanVariantId: string,
  now: string,
): { updatedReport: WhitePaperReport; actionPatch: Partial<ActionItemRecord>; candidateBlobs: Array<string | undefined | null> } {
  const candidateBlobs: Array<string | undefined | null> = [];
  const queueBlobs = (ids: Array<string | undefined | null>) => {
    candidateBlobs.push(...ids);
  };
  let updatedReport: WhitePaperReport = { ...report, updatedAt: now };
  let actionPatch: Partial<ActionItemRecord> = {};

  switch (kind) {
    case "tutorial": {
      const variants = Array.isArray(report.tutorialVariants) ? report.tutorialVariants : [];
      const targetIdx = cleanVariantId
        ? variants.findIndex(v => v.id === cleanVariantId)
        : variants.length - 1;
      if (targetIdx === -1) {
        if (variants.length > 0 || !report.tutorialStatus) {
          throw new Error("Tutorial variant not found");
        }
        // Clear orphan legacy tutorial fields
        queueBlobs([
          report.tutorialPdfAssetId,
          report.tutorialHtmlAssetId,
          report.tutorialTexAssetId,
          report.tutorialThumbnailAssetId,
        ]);
        updatedReport = {
          ...updatedReport,
          tutorialVariants: [],
          tutorialStatus: undefined,
          tutorialProgress: undefined,
          tutorialStage: undefined,
          tutorialStyle: undefined,
          tutorialThemeId: undefined,
          tutorialTitle: undefined,
          tutorialLearnerName: undefined,
          tutorialSubject: undefined,
          tutorialCoachingMode: undefined,
          tutorialProblemCount: undefined,
          tutorialPageCount: undefined,
          tutorialPdfAssetId: undefined,
          tutorialHtmlAssetId: undefined,
          tutorialTexAssetId: undefined,
          tutorialThumbnailAssetId: undefined,
          tutorialDriveUrl: undefined,
          tutorialActiveVariantId: undefined,
          tutorialError: undefined,
          exportedTutorialAt: undefined,
        };
        actionPatch = {
          tutorialStatus: undefined,
          tutorialProgress: undefined,
          tutorialCount: 0,
          tutorialProblemCount: undefined,
          tutorialDriveUrl: undefined,
        };
        break;
      }

      const target = variants[targetIdx];
      queueBlobs(getAllowedTutorialAssetIds(target));

      const remaining = variants.filter((_, idx) => idx !== targetIdx);
      if (remaining.length === 0) {
        updatedReport = {
          ...updatedReport,
          tutorialVariants: [],
          tutorialStatus: undefined,
          tutorialProgress: undefined,
          tutorialStage: undefined,
          tutorialStyle: undefined,
          tutorialThemeId: undefined,
          tutorialTitle: undefined,
          tutorialLearnerName: undefined,
          tutorialSubject: undefined,
          tutorialCoachingMode: undefined,
          tutorialProblemCount: undefined,
          tutorialPageCount: undefined,
          tutorialPdfAssetId: undefined,
          tutorialHtmlAssetId: undefined,
          tutorialTexAssetId: undefined,
          tutorialThumbnailAssetId: undefined,
          tutorialDriveUrl: undefined,
          tutorialActiveVariantId: undefined,
          tutorialError: undefined,
          exportedTutorialAt: undefined,
        };
        actionPatch = {
          tutorialStatus: undefined,
          tutorialProgress: undefined,
          tutorialCount: 0,
          tutorialProblemCount: undefined,
          tutorialDriveUrl: undefined,
        };
      } else {
        const nextActive = remaining.find(v => v.id === report.tutorialActiveVariantId) || remaining[remaining.length - 1];
        updatedReport = {
          ...updatedReport,
          tutorialVariants: remaining,
          tutorialActiveVariantId: nextActive.id,
          tutorialTitle: nextActive.title,
          tutorialStyle: nextActive.style,
          tutorialThemeId: nextActive.visualThemeId,
          tutorialLearnerName: nextActive.learnerName,
          tutorialSubject: nextActive.subject,
          tutorialCoachingMode: nextActive.coachingMode,
          tutorialProblemCount: nextActive.problemCount,
          tutorialPageCount: nextActive.pageCount,
          tutorialPdfAssetId: nextActive.pdfAssetId,
          tutorialHtmlAssetId: nextActive.htmlAssetId,
          tutorialTexAssetId: nextActive.texAssetId,
          tutorialThumbnailAssetId: nextActive.thumbnailAssetId,
          tutorialDriveUrl: nextActive.driveUrl,
        };
        actionPatch = {
          tutorialCount: remaining.length,
          tutorialProblemCount: nextActive.problemCount,
          tutorialDriveUrl: nextActive.driveUrl,
        };
      }
      break;
    }

    case "study_deck": {
      const variants = Array.isArray(report.studyDeckVariants) ? report.studyDeckVariants : [];
      const targetIdx = cleanVariantId
        ? variants.findIndex(v => v.id === cleanVariantId)
        : variants.length - 1;
      if (targetIdx === -1) {
        throw new Error("Study deck variant not found");
      }
      const target = variants[targetIdx];
      queueBlobs([
        target.cardsAssetId,
        target.htmlAssetId,
        target.thumbnailAssetId,
      ]);
      const remaining = variants.filter((_, idx) => idx !== targetIdx);
      if (remaining.length === 0) {
        updatedReport = {
          ...updatedReport,
          studyDeckVariants: [],
          studyDeckStatus: undefined,
          studyDeckProgress: undefined,
          studyDeckStage: undefined,
          studyDeckTitle: undefined,
          studyDeckCardCount: undefined,
          studyDeckDueCount: undefined,
          studyDeckActiveVariantId: undefined,
          studyDeckError: undefined,
        };
        actionPatch = {
          studyDeckStatus: undefined,
          studyDeckProgress: undefined,
          studyDeckCount: 0,
          studyDeckCardCount: undefined,
          studyDeckDueCount: undefined,
        };
      } else {
        const nextActive = remaining.find(v => v.id === report.studyDeckActiveVariantId) || remaining[remaining.length - 1];
        const totalCards = remaining.reduce((sum, v) => sum + (v.cardCount || 0), 0);
        const totalDue = remaining.reduce((sum, v) => sum + (v.dueCount || 0), 0);
        updatedReport = {
          ...updatedReport,
          studyDeckVariants: remaining,
          studyDeckActiveVariantId: nextActive.id,
          studyDeckTitle: nextActive.title,
          studyDeckCardCount: totalCards,
          studyDeckDueCount: totalDue,
        };
        actionPatch = {
          studyDeckCount: remaining.length,
          studyDeckCardCount: totalCards,
          studyDeckDueCount: totalDue,
        };
      }
      break;
    }

    case "interactive_explainer": {
      const variants = Array.isArray(report.explainerVariants) ? report.explainerVariants : [];
      const targetIdx = cleanVariantId
        ? variants.findIndex(v => v.id === cleanVariantId)
        : variants.length - 1;
      if (targetIdx === -1) {
        throw new Error("Interactive explainer variant not found");
      }
      const target = variants[targetIdx];
      queueBlobs([
        target.specAssetId,
        target.htmlAssetId,
        target.thumbnailAssetId,
      ]);
      const remaining = variants.filter((_, idx) => idx !== targetIdx);
      if (remaining.length === 0) {
        updatedReport = {
          ...updatedReport,
          explainerVariants: [],
          explainerStatus: undefined,
          explainerProgress: undefined,
          explainerStage: undefined,
          explainerTitle: undefined,
          explainerDomain: undefined,
          explainerThemeId: undefined,
          explainerControlCount: undefined,
          explainerVisualCount: undefined,
          explainerThumbnailAssetId: undefined,
          explainerActiveVariantId: undefined,
          explainerError: undefined,
          exportedExplainerAt: undefined,
        };
        actionPatch = {
          explainerStatus: undefined,
          explainerProgress: undefined,
          explainerCount: 0,
          explainerControlCount: undefined,
          explainerVisualCount: undefined,
        };
      } else {
        const nextActive = remaining.find(v => v.id === report.explainerActiveVariantId) || remaining[remaining.length - 1];
        updatedReport = {
          ...updatedReport,
          explainerVariants: remaining,
          explainerActiveVariantId: nextActive.id,
          explainerTitle: nextActive.title,
          explainerDomain: nextActive.domain,
          explainerThemeId: nextActive.visualThemeId,
          explainerControlCount: nextActive.controlCount,
          explainerVisualCount: nextActive.visualCount,
          explainerThumbnailAssetId: nextActive.thumbnailAssetId,
        };
        actionPatch = {
          explainerCount: remaining.length,
          explainerControlCount: nextActive.controlCount,
          explainerVisualCount: nextActive.visualCount,
        };
      }
      break;
    }

    case "knowledge_map": {
      const variants = Array.isArray(report.knowledgeMapVariants) ? report.knowledgeMapVariants : [];
      const targetIdx = cleanVariantId
        ? variants.findIndex(v => v.id === cleanVariantId)
        : variants.length - 1;
      if (targetIdx === -1) {
        throw new Error("Knowledge map variant not found");
      }
      const target = variants[targetIdx];
      queueBlobs([
        target.specAssetId,
        target.svgAssetId,
        target.htmlAssetId,
        target.thumbnailAssetId,
      ]);
      const remaining = variants.filter((_, idx) => idx !== targetIdx);
      if (remaining.length === 0) {
        updatedReport = {
          ...updatedReport,
          knowledgeMapVariants: [],
          knowledgeMapStatus: undefined,
          knowledgeMapProgress: undefined,
          knowledgeMapStage: undefined,
          knowledgeMapTitle: undefined,
          knowledgeMapMode: undefined,
          knowledgeMapThemeId: undefined,
          knowledgeMapNodeCount: undefined,
          knowledgeMapEdgeCount: undefined,
          knowledgeMapThumbnailAssetId: undefined,
          knowledgeMapActiveVariantId: undefined,
          knowledgeMapError: undefined,
        };
        actionPatch = {
          knowledgeMapStatus: undefined,
          knowledgeMapProgress: undefined,
          knowledgeMapCount: 0,
          knowledgeMapNodeCount: undefined,
        };
      } else {
        const nextActive = remaining.find(v => v.id === report.knowledgeMapActiveVariantId) || remaining[remaining.length - 1];
        updatedReport = {
          ...updatedReport,
          knowledgeMapVariants: remaining,
          knowledgeMapActiveVariantId: nextActive.id,
          knowledgeMapTitle: nextActive.title,
          knowledgeMapMode: nextActive.mode,
          knowledgeMapThemeId: nextActive.visualThemeId,
          knowledgeMapNodeCount: nextActive.nodeCount,
          knowledgeMapEdgeCount: nextActive.edgeCount,
          knowledgeMapThumbnailAssetId: nextActive.thumbnailAssetId,
        };
        actionPatch = {
          knowledgeMapCount: remaining.length,
          knowledgeMapNodeCount: nextActive.nodeCount,
        };
      }
      break;
    }

    case "practice_exam": {
      const variants = Array.isArray(report.practiceExamVariants) ? report.practiceExamVariants : [];
      const targetIdx = cleanVariantId
        ? variants.findIndex(v => v.id === cleanVariantId)
        : variants.length - 1;
      if (targetIdx === -1) {
        throw new Error("Practice exam variant not found");
      }
      const target = variants[targetIdx];
      queueBlobs([
        target.specAssetId,
        target.packetAssetId,
        target.answerKeyAssetId,
        target.htmlAssetId,
        target.thumbnailAssetId,
        target.attemptsAssetId,
      ]);
      const remaining = variants.filter((_, idx) => idx !== targetIdx);
      if (remaining.length === 0) {
        updatedReport = {
          ...updatedReport,
          practiceExamVariants: [],
          practiceExamStatus: undefined,
          practiceExamProgress: undefined,
          practiceExamStage: undefined,
          practiceExamTitle: undefined,
          practiceExamMode: undefined,
          practiceExamThemeId: undefined,
          practiceExamQuestionCount: undefined,
          practiceExamLastScorePercent: undefined,
          practiceExamThumbnailAssetId: undefined,
          practiceExamActiveVariantId: undefined,
          practiceExamError: undefined,
        };
        actionPatch = {
          practiceExamStatus: undefined,
          practiceExamProgress: undefined,
          practiceExamCount: 0,
          practiceExamQuestionCount: undefined,
        };
      } else {
        const nextActive = remaining.find(v => v.id === report.practiceExamActiveVariantId) || remaining[remaining.length - 1];
        updatedReport = {
          ...updatedReport,
          practiceExamVariants: remaining,
          practiceExamActiveVariantId: nextActive.id,
          practiceExamTitle: nextActive.title,
          practiceExamMode: nextActive.mode,
          practiceExamThemeId: nextActive.visualThemeId,
          practiceExamQuestionCount: nextActive.questionCount,
          practiceExamLastScorePercent: nextActive.lastScorePercent,
          practiceExamThumbnailAssetId: nextActive.thumbnailAssetId,
        };
        actionPatch = {
          practiceExamCount: remaining.length,
          practiceExamQuestionCount: nextActive.questionCount,
        };
      }
      break;
    }

    case "decision_matrix": {
      const variants = Array.isArray(report.decisionMatrixVariants) ? report.decisionMatrixVariants : [];
      const targetIdx = cleanVariantId
        ? variants.findIndex(v => v.id === cleanVariantId)
        : variants.length - 1;
      if (targetIdx === -1) {
        throw new Error("Decision matrix variant not found");
      }
      const target = variants[targetIdx];
      queueBlobs([
        target.specAssetId,
        target.memoAssetId,
        target.htmlAssetId,
        target.thumbnailAssetId,
      ]);
      const remaining = variants.filter((_, idx) => idx !== targetIdx);
      if (remaining.length === 0) {
        updatedReport = {
          ...updatedReport,
          decisionMatrixVariants: [],
          decisionMatrixStatus: undefined,
          decisionMatrixProgress: undefined,
          decisionMatrixStage: undefined,
          decisionMatrixTitle: undefined,
          decisionMatrixThemeId: undefined,
          decisionMatrixOptionCount: undefined,
          decisionMatrixWinnerName: undefined,
          decisionMatrixThumbnailAssetId: undefined,
          decisionMatrixActiveVariantId: undefined,
          decisionMatrixError: undefined,
        };
        actionPatch = {
          decisionMatrixStatus: undefined,
          decisionMatrixProgress: undefined,
          decisionMatrixCount: 0,
          decisionMatrixOptionCount: undefined,
        };
      } else {
        const nextActive = remaining.find(v => v.id === report.decisionMatrixActiveVariantId) || remaining[remaining.length - 1];
        updatedReport = {
          ...updatedReport,
          decisionMatrixVariants: remaining,
          decisionMatrixActiveVariantId: nextActive.id,
          decisionMatrixTitle: nextActive.title,
          decisionMatrixThemeId: nextActive.visualThemeId,
          decisionMatrixOptionCount: nextActive.optionCount,
          decisionMatrixWinnerName: nextActive.winnerName,
          decisionMatrixThumbnailAssetId: nextActive.thumbnailAssetId,
        };
        actionPatch = {
          decisionMatrixCount: remaining.length,
          decisionMatrixOptionCount: nextActive.optionCount,
        };
      }
      break;
    }

    case "parallax_story": {
      const variants = Array.isArray(report.parallaxStoryVariants) ? report.parallaxStoryVariants : [];
      const targetIdx = cleanVariantId
        ? variants.findIndex(v => v.id === cleanVariantId)
        : variants.length - 1;
      if (targetIdx === -1) {
        throw new Error("Parallax story variant not found");
      }
      const target = variants[targetIdx];
      const sceneBlobs: string[] = [];
      for (const sc of target.scenes || []) {
        if (sc.sceneAssetId) sceneBlobs.push(sc.sceneAssetId);
        if (sc.midAssetId) sceneBlobs.push(sc.midAssetId);
        if (sc.nearAssetId) sceneBlobs.push(sc.nearAssetId);
      }
      queueBlobs([
        target.thumbnailAssetId,
        ...sceneBlobs,
      ]);
      const remaining = variants.filter((_, idx) => idx !== targetIdx);
      if (remaining.length === 0) {
        updatedReport = {
          ...updatedReport,
          parallaxStoryVariants: [],
          parallaxStoryStatus: undefined,
          parallaxStoryProgress: undefined,
          parallaxStoryStage: undefined,
          parallaxStoryStyle: undefined,
          parallaxStoryThemeId: undefined,
          parallaxStoryTitle: undefined,
          parallaxStorySceneCount: undefined,
          parallaxStoryLayerCount: undefined,
          parallaxStoryThumbnailAssetId: undefined,
          parallaxStoryActiveVariantId: undefined,
          parallaxStoryError: undefined,
          exportedParallaxStoryAt: undefined,
        };
        actionPatch = {
          parallaxStoryStatus: undefined,
          parallaxStoryCount: 0,
        };
      } else {
        const nextActive = remaining.find(v => v.id === report.parallaxStoryActiveVariantId) || remaining[remaining.length - 1];
        updatedReport = {
          ...updatedReport,
          parallaxStoryVariants: remaining,
          parallaxStoryActiveVariantId: nextActive.id,
          parallaxStoryTitle: nextActive.title,
          parallaxStoryStyle: nextActive.style,
          parallaxStoryThemeId: nextActive.visualThemeId,
          parallaxStorySceneCount: nextActive.sceneCount,
          parallaxStoryLayerCount: nextActive.layerCount,
          parallaxStoryThumbnailAssetId: nextActive.thumbnailAssetId,
        };
        actionPatch = {
          parallaxStoryCount: remaining.length,
        };
      }
      break;
    }

    case "whitepaper": {
      const variants = Array.isArray(report.whitePaperVariants) ? report.whitePaperVariants : [];
      if (variants.length > 0) {
        const targetIdx = cleanVariantId
          ? variants.findIndex(v => v.id === cleanVariantId)
          : variants.length - 1;
        if (targetIdx === -1) {
          throw new Error("White paper variant not found");
        }
        const target = variants[targetIdx];
        queueBlobs([target.markdownAssetId]);
        const remaining = variants.filter((_, idx) => idx !== targetIdx);
        if (remaining.length === 0) {
          updatedReport = {
            ...updatedReport,
            whitePaperVariants: [],
            whitePaperActiveVariantId: undefined,
            whitePaperVariantStatus: undefined,
            whitePaperVariantProgress: undefined,
            whitePaperVariantStage: undefined,
            whitePaperVariantError: undefined,
            // Clear legacy primary white paper body so effectiveWhitePaperVariants becomes empty while preserving project/sources
            markdown: "",
            wordCount: 0,
            estimatedReadMinutes: 0,
          };
          actionPatch = {
            whitePaperWordCount: 0,
          };
        } else {
          const nextActive = remaining.find(v => v.id === report.whitePaperActiveVariantId) || remaining[remaining.length - 1];
          updatedReport = {
            ...updatedReport,
            whitePaperVariants: remaining,
            whitePaperActiveVariantId: nextActive.id,
            wordCount: nextActive.wordCount,
            estimatedReadMinutes: nextActive.estimatedReadMinutes,
          };
          actionPatch = {
            whitePaperWordCount: nextActive.wordCount,
          };
        }
      } else {
        // Legacy single primary white paper without explicit whitePaperVariants array
        updatedReport = {
          ...updatedReport,
          whitePaperVariants: [],
          whitePaperActiveVariantId: undefined,
          markdown: "",
          wordCount: 0,
          estimatedReadMinutes: 0,
        };
        actionPatch = {
          whitePaperWordCount: 0,
        };
      }
      break;
    }

    case "slides": {
      const variants = Array.isArray(report.slidesVariants) ? report.slidesVariants : [];
      if (variants.length > 0) {
        const targetIdx = cleanVariantId
          ? variants.findIndex(v => v.id === cleanVariantId || v.slidesId === cleanVariantId)
          : variants.length - 1;
        if (targetIdx === -1) {
          throw new Error("Slides variant not found");
        }
        const target = variants[targetIdx];
        queueBlobs([
          target.storyboardAssetId,
          target.htmlAssetId,
          target.handoutAssetId,
          target.pptxAssetId,
          target.thumbnailAssetId,
        ]);
        const remaining = variants.filter((_, idx) => idx !== targetIdx);
        if (remaining.length === 0) {
          updatedReport = {
            ...updatedReport,
            slidesVariants: [],
            googleSlidesId: undefined,
            googleSlidesUrl: undefined,
            googleSlidesFolderUrl: undefined,
            googleSlidesTitle: undefined,
            googleSlidesStyle: undefined,
            googleSlidesThemeId: undefined,
            googleSlidesMode: undefined,
            googleSlidesCount: undefined,
            googleSlidesVisualCount: undefined,
            googleSlidesQaFixes: undefined,
            googleSlidesStatus: undefined,
            googleSlidesProgress: undefined,
            googleSlidesStage: undefined,
            googleSlidesError: undefined,
            exportedToSlidesAt: undefined,
          };
          actionPatch = {
            googleSlidesUrl: undefined,
            googleSlidesStatus: undefined,
            googleSlidesProgress: undefined,
            googleSlidesCount: undefined,
            slidesVariantCount: 0,
          };
        } else {
          const fallback = remaining[remaining.length - 1];
          updatedReport = {
            ...updatedReport,
            slidesVariants: remaining,
            googleSlidesId: fallback.slidesId,
            googleSlidesUrl: fallback.slidesUrl,
            googleSlidesTitle: fallback.title,
            googleSlidesStyle: fallback.style,
            googleSlidesThemeId: fallback.visualThemeId,
            googleSlidesMode: fallback.deckMode,
            googleSlidesCount: fallback.slideCount,
          };
          actionPatch = {
            googleSlidesUrl: fallback.slidesUrl,
            googleSlidesCount: fallback.slideCount,
            slidesVariantCount: remaining.length,
          };
        }
      } else {
        updatedReport = {
          ...updatedReport,
          slidesVariants: [],
          googleSlidesId: undefined,
          googleSlidesUrl: undefined,
          googleSlidesFolderUrl: undefined,
          googleSlidesTitle: undefined,
          googleSlidesCount: undefined,
          googleSlidesStatus: undefined,
          googleSlidesProgress: undefined,
          googleSlidesStage: undefined,
          googleSlidesError: undefined,
          exportedToSlidesAt: undefined,
        };
        actionPatch = {
          googleSlidesUrl: undefined,
          googleSlidesStatus: undefined,
          googleSlidesProgress: undefined,
          googleSlidesCount: undefined,
          slidesVariantCount: 0,
        };
      }
      break;
    }

    case "google_doc": {
      const variants = Array.isArray(report.googleDocVariants) ? report.googleDocVariants : [];
      if (variants.length > 0) {
        const targetIdx = cleanVariantId
          ? variants.findIndex(v => v.id === cleanVariantId || v.docId === cleanVariantId)
          : variants.length - 1;
        if (targetIdx === -1) {
          throw new Error("Google Doc variant not found");
        }
        const target = variants[targetIdx];
        queueBlobs([
          target.markdownAssetId,
          target.htmlAssetId,
          target.docxAssetId,
        ]);
        const remaining = variants.filter((_, idx) => idx !== targetIdx);
        if (remaining.length === 0) {
          updatedReport = {
            ...updatedReport,
            googleDocVariants: [],
            googleDocId: undefined,
            googleDocUrl: undefined,
            googleDocThemeId: undefined,
            exportedToDriveAt: undefined,
          };
          actionPatch = {
            googleDocUrl: undefined,
            googleDocVariantCount: 0,
          };
        } else {
          const fallback = remaining[remaining.length - 1];
          updatedReport = {
            ...updatedReport,
            googleDocVariants: remaining,
            googleDocId: fallback.docId,
            googleDocUrl: fallback.docUrl,
            googleDocThemeId: fallback.visualThemeId,
          };
          actionPatch = {
            googleDocUrl: fallback.docUrl,
            googleDocVariantCount: remaining.length,
          };
        }
      } else {
        updatedReport = {
          ...updatedReport,
          googleDocVariants: [],
          googleDocId: undefined,
          googleDocUrl: undefined,
          googleDocThemeId: undefined,
          exportedToDriveAt: undefined,
        };
        actionPatch = {
          googleDocUrl: undefined,
          googleDocVariantCount: 0,
        };
      }
      break;
    }

    case "google_sheet": {
      const variants = Array.isArray(report.sheetVariants) ? report.sheetVariants : [];
      if (variants.length > 0) {
        const targetIdx = cleanVariantId
          ? variants.findIndex(v => v.id === cleanVariantId || v.sheetId === cleanVariantId)
          : variants.length - 1;
        if (targetIdx === -1) {
          throw new Error("Data workbook variant not found");
        }
        const target = variants[targetIdx];
        queueBlobs([
          target.specAssetId,
          target.xlsxAssetId,
          target.htmlAssetId,
        ]);
        const remaining = variants.filter((_, idx) => idx !== targetIdx);
        if (remaining.length === 0) {
          queueBlobs([
            "sheet-workbook-json",
            report.googleSheetSpecAssetId,
            report.googleSheetXlsxAssetId,
            report.googleSheetHtmlAssetId,
          ]);
          updatedReport = {
            ...updatedReport,
            sheetVariants: [],
            googleSheetId: undefined,
            googleSheetUrl: undefined,
            googleSheetFolderUrl: undefined,
            googleSheetTitle: undefined,
            googleSheetTabCount: undefined,
            googleSheetRowCount: undefined,
            googleSheetStatus: undefined,
            googleSheetProgress: undefined,
            googleSheetStage: undefined,
            googleSheetError: undefined,
            googleSheetThemeId: undefined,
            googleSheetSpecAssetId: undefined,
            googleSheetXlsxAssetId: undefined,
            googleSheetHtmlAssetId: undefined,
            exportedToSheetsAt: undefined,
          };
          actionPatch = {
            googleSheetUrl: undefined,
            googleSheetStatus: undefined,
            googleSheetProgress: undefined,
            googleSheetTabCount: undefined,
            googleSheetVariantCount: 0,
          };
        } else {
          const fallback = remaining[remaining.length - 1];
          updatedReport = {
            ...updatedReport,
            sheetVariants: remaining,
            googleSheetId: fallback.sheetId,
            googleSheetUrl: fallback.sheetUrl,
            googleSheetFolderUrl: fallback.folderUrl,
            googleSheetTitle: fallback.title,
            googleSheetTabCount: fallback.tabCount,
            googleSheetRowCount: fallback.rowCount,
            googleSheetThemeId: fallback.visualThemeId,
            googleSheetSpecAssetId: fallback.specAssetId,
            googleSheetXlsxAssetId: fallback.xlsxAssetId,
            googleSheetHtmlAssetId: fallback.htmlAssetId,
            googleSheetStatus: "completed",
          };
          actionPatch = {
            googleSheetUrl: fallback.sheetUrl,
            googleSheetStatus: "completed",
            googleSheetTabCount: fallback.tabCount,
            googleSheetVariantCount: remaining.length,
          };
        }
      } else {
        queueBlobs([
          "sheet-workbook-json",
          report.googleSheetSpecAssetId,
          report.googleSheetXlsxAssetId,
          report.googleSheetHtmlAssetId,
        ]);
        updatedReport = {
          ...updatedReport,
          sheetVariants: [],
          googleSheetId: undefined,
          googleSheetUrl: undefined,
          googleSheetFolderUrl: undefined,
          googleSheetTitle: undefined,
          googleSheetTabCount: undefined,
          googleSheetRowCount: undefined,
          googleSheetStatus: undefined,
          googleSheetProgress: undefined,
          googleSheetStage: undefined,
          googleSheetError: undefined,
          googleSheetThemeId: undefined,
          googleSheetSpecAssetId: undefined,
          googleSheetXlsxAssetId: undefined,
          googleSheetHtmlAssetId: undefined,
          exportedToSheetsAt: undefined,
        };
        actionPatch = {
          googleSheetUrl: undefined,
          googleSheetStatus: undefined,
          googleSheetProgress: undefined,
          googleSheetTabCount: undefined,
          googleSheetVariantCount: 0,
        };
      }
      break;
    }

    case "audio": {
      const variants = Array.isArray(report.audioVariants) ? report.audioVariants : [];
      if (variants.length > 0) {
        const targetIdx = cleanVariantId
          ? variants.findIndex(v => v.id === cleanVariantId || v.assetId === cleanVariantId)
          : variants.length - 1;
        if (targetIdx === -1) {
          throw new Error("Audio edition not found");
        }
        const target = variants[targetIdx];
        queueBlobs([target.assetId, target.transcriptAssetId]);
        const remaining = variants.filter((_, idx) => idx !== targetIdx);
        if (remaining.length === 0) {
          queueBlobs([report.fullAudioAssetId]);
          updatedReport = {
            ...updatedReport,
            audioVariants: [],
            audioActiveVariantId: undefined,
            fullAudioStatus: undefined,
            fullAudioProgress: undefined,
            fullAudioStage: undefined,
            fullAudioAssetId: undefined,
            fullAudioFileName: undefined,
            fullAudioMimeType: undefined,
            fullAudioDurationSeconds: undefined,
            fullAudioByteSize: undefined,
            fullAudioVoiceName: undefined,
            fullAudioFormat: undefined,
            fullAudioPodcastStyle: undefined,
            fullAudioImmersive: undefined,
            fullAudioSourceHash: undefined,
            fullAudioRunId: undefined,
            fullAudioCohostVoiceName: undefined,
            fullAudioError: undefined,
          };
          actionPatch = {
            fullAudioStatus: undefined,
            fullAudioProgress: undefined,
            fullAudioDurationSeconds: undefined,
            fullAudioFormat: undefined,
            audioVariantCount: 0,
          };
        } else {
          const nextActive = remaining.find(v => v.id === report.audioActiveVariantId) || remaining[remaining.length - 1];
          updatedReport = {
            ...updatedReport,
            audioVariants: remaining,
            audioActiveVariantId: nextActive.id,
            fullAudioStatus: "completed",
            fullAudioProgress: 100,
            fullAudioAssetId: nextActive.assetId,
            fullAudioFileName: nextActive.fileName,
            fullAudioMimeType: nextActive.mimeType,
            fullAudioDurationSeconds: nextActive.durationSeconds,
            fullAudioByteSize: nextActive.byteSize,
            fullAudioVoiceName: nextActive.voiceName,
            fullAudioFormat: nextActive.format,
            fullAudioPodcastStyle: nextActive.podcastStyle,
            fullAudioCohostVoiceName: nextActive.cohostVoiceName,
            fullAudioImmersive: nextActive.immersive,
            fullAudioError: undefined,
          };
          actionPatch = {
            fullAudioStatus: "completed",
            fullAudioProgress: 100,
            fullAudioDurationSeconds: nextActive.durationSeconds,
            fullAudioFormat: nextActive.format,
            audioVariantCount: remaining.length,
          };
        }
      } else {
        queueBlobs([report.fullAudioAssetId]);
        updatedReport = {
          ...updatedReport,
          audioVariants: [],
          audioActiveVariantId: undefined,
          fullAudioStatus: undefined,
          fullAudioProgress: undefined,
          fullAudioStage: undefined,
          fullAudioAssetId: undefined,
          fullAudioFileName: undefined,
          fullAudioMimeType: undefined,
          fullAudioDurationSeconds: undefined,
          fullAudioByteSize: undefined,
          fullAudioVoiceName: undefined,
          fullAudioFormat: undefined,
          fullAudioPodcastStyle: undefined,
          fullAudioImmersive: undefined,
          fullAudioSourceHash: undefined,
          fullAudioRunId: undefined,
          fullAudioCohostVoiceName: undefined,
          fullAudioError: undefined,
        };
        actionPatch = {
          fullAudioStatus: undefined,
          fullAudioProgress: undefined,
          fullAudioDurationSeconds: undefined,
          fullAudioFormat: undefined,
          audioVariantCount: 0,
        };
      }
      break;
    }

    default: {
      const _exhaustive: never = kind;
      throw new Error(`Invalid artifact kind: ${String(_exhaustive)}`);
    }
  }
  return { updatedReport, actionPatch, candidateBlobs };
}

// ---- Offline Self-Check (`npx tsx src/services/artifact-delete.ts`) --------

if (import.meta.url && process.argv[1] && fileURLToPath(import.meta.url) === process.argv[1]) {
  (async () => {
    const store = new InMemoryStore();
    const userId = "u_del";
    const now = new Date().toISOString();
    const item = await store.upsertActionItem({
      id: "act_del_1",
      userId,
      sessionId: "sess_1",
      kind: "searchQuery",
      title: "CHEM 110",
      notes: "",
      status: "completed",
      uncertain: false,
      explicitCommand: false,
      whitePaperId: "wp_del_1",
      tutorialStatus: "completed",
      tutorialCount: 2,
      studyDeckStatus: "completed",
      studyDeckCount: 1,
      parallaxStoryStatus: "completed",
      parallaxStoryCount: 1,
      googleSlidesStatus: "completed",
      slidesVariantCount: 1,
      googleDocUrl: "https://docs.google.com/doc1",
      googleDocVariantCount: 1,
      googleSheetStatus: "completed",
      googleSheetUrl: "https://docs.google.com/sheet1",
      fullAudioStatus: "completed",
      createdAt: now,
      updatedAt: now,
    });

    await store.saveWhitePaperAssetBlob(userId, "wp_del_1", {
      assetId: "tut_1_pdf",
      fileName: "tut.pdf",
      mimeType: "application/pdf",
      data: Buffer.from("%PDF-1.7"),
    });
    await store.saveWhitePaperAssetBlob(userId, "wp_del_1", {
      assetId: "deck_1_json",
      fileName: "deck.json",
      mimeType: "application/json",
      data: Buffer.from("{}"),
    });
    await store.saveWhitePaperAssetBlob(userId, "wp_del_1", {
      assetId: "audio_1",
      fileName: "audio.mp3",
      mimeType: "audio/mpeg",
      data: Buffer.from("ID3"),
    });

    await store.upsertWhitePaperReport({
      id: "wp_del_1",
      userId,
      actionItemId: item.id,
      query: "CHEM 110",
      title: "CHEM 110",
      abstract: "Abstract",
      markdown: "# Long paper\n" + "word ".repeat(150),
      sources: [],
      assets: [],
      style: "tufte",
      engine: "deep-research",
      status: "completed",
      stageLabel: "Complete",
      progressPercent: 100,
      wordCount: 150,
      estimatedReadMinutes: 1,
      tutorialStatus: "completed",
      tutorialActiveVariantId: "tut_1",
      tutorialPdfAssetId: "tut_1_pdf",
      tutorialVariants: [
        {
          id: "tut_1",
          title: "Broken Chem 110 Tutorial",
          subtitle: "Sub",
          subject: "chemistry",
          coachingMode: "tutor",
          style: "tufte",
          visualThemeId: "alex_tutor",
          visualThemeName: "AlexTutor",
          problemCount: 6,
          plotCount: 8,
          pdfEngine: "xelatex",
          pdfAssetId: "tut_1_pdf",
          htmlAssetId: "tut_1_html",
          verifiedMath: true,
          createdAt: now,
        },
        {
          id: "tut_2",
          title: "CHEM 110 Exam Cram Sheet",
          subtitle: "Sub",
          subject: "chemistry",
          coachingMode: "tutor",
          style: "tufte",
          visualThemeId: "alex_tutor",
          visualThemeName: "AlexTutor",
          problemCount: 6,
          plotCount: 0,
          pdfEngine: "xelatex",
          htmlAssetId: "tut_2_html",
          verifiedMath: true,
          isCramSheet: true,
          createdAt: now,
        },
      ],
      studyDeckStatus: "completed",
      studyDeckActiveVariantId: "deck_1",
      studyDeckVariants: [
        {
          id: "deck_1",
          title: "CHEM 110 Ions",
          subject: "chemistry",
          visualThemeId: "alex_tutor",
          visualThemeName: "AlexTutor",
          cardCount: 15,
          dueCount: 15,
          masteredCount: 0,
          cardsAssetId: "deck_1_json",
          createdAt: now,
          updatedAt: now,
        },
      ],
      parallaxStoryStatus: "completed",
      parallaxStoryActiveVariantId: "ps_1",
      parallaxStoryVariants: [
        {
          id: "ps_1",
          title: "Story",
          subtitle: "Sub",
          style: "tufte",
          visualThemeId: "tufte",
          visualThemeName: "Crispy",
          sceneCount: 1,
          layerCount: 3,
          scenes: [],
          createdAt: now,
        },
      ],
      googleSlidesStatus: "completed",
      googleSlidesUrl: "https://docs.google.com/slides1",
      slidesVariants: [
        {
          id: "sl_1",
          slidesId: "sl_id_1",
          slidesUrl: "https://docs.google.com/slides1",
          title: "Deck",
          style: "tufte",
          visualThemeId: "tufte",
          visualThemeName: "Crispy",
          deckMode: "executive",
          createdAt: now,
        },
      ],
      googleDocUrl: "https://docs.google.com/doc1",
      googleDocVariants: [
        {
          id: "gd_1",
          docId: "gd_id_1",
          docUrl: "https://docs.google.com/doc1",
          title: "Doc",
          style: "tufte",
          visualThemeId: "tufte",
          visualThemeName: "Crispy",
          createdAt: now,
        },
      ],
      googleSheetStatus: "completed",
      googleSheetUrl: "https://docs.google.com/sheet1",
      googleSheetId: "sh_1",
      fullAudioStatus: "completed",
      fullAudioAssetId: "audio_1",
      createdAt: now,
      updatedAt: now,
    });

    // 1. Delete first tutorial variant -> second stays active, blob deleted
    const r1 = await deleteReportArtifact({ store, userId, reportId: "wp_del_1", kind: "tutorial", variantId: "tut_1" });
    assert.equal(r1.tutorialVariants?.length, 1);
    assert.equal(r1.tutorialActiveVariantId, "tut_2");
    assert.equal(await store.getWhitePaperAssetBlob(userId, "wp_del_1", "tut_1_pdf"), null);
    assert.equal((await store.getActionItem(userId, item.id))?.tutorialCount, 1);

    // 2. Delete last tutorial variant -> clears tutorialStatus & count
    const r2 = await deleteReportArtifact({ store, userId, reportId: "wp_del_1", kind: "tutorial", variantId: "tut_2" });
    assert.equal(r2.tutorialVariants?.length, 0);
    assert.equal(r2.tutorialStatus, undefined);
    assert.equal((await store.getActionItem(userId, item.id))?.tutorialCount, 0);

    // 3. Delete study deck, parallax, slides, google_doc, google_sheet, audio, whitepaper
    const r3 = await deleteReportArtifact({ store, userId, reportId: "wp_del_1", kind: "study_deck", variantId: "deck_1" });
    assert.equal(r3.studyDeckVariants?.length, 0);
    assert.equal(r3.studyDeckStatus, undefined);
    assert.equal(await store.getWhitePaperAssetBlob(userId, "wp_del_1", "deck_1_json"), null);

    const r4 = await deleteReportArtifact({ store, userId, reportId: "wp_del_1", kind: "parallax_story", variantId: "ps_1" });
    assert.equal(r4.parallaxStoryVariants?.length, 0);
    assert.equal(r4.parallaxStoryStatus, undefined);

    const r5 = await deleteReportArtifact({ store, userId, reportId: "wp_del_1", kind: "slides", variantId: "sl_1" });
    assert.equal(r5.slidesVariants?.length, 0);
    assert.equal(r5.googleSlidesUrl, undefined);

    const r6 = await deleteReportArtifact({ store, userId, reportId: "wp_del_1", kind: "google_doc", variantId: "gd_1" });
    assert.equal(r6.googleDocVariants?.length, 0);
    assert.equal(r6.googleDocUrl, undefined);

    const r7 = await deleteReportArtifact({ store, userId, reportId: "wp_del_1", kind: "google_sheet", variantId: "sh_1" });
    assert.equal(r7.googleSheetUrl, undefined);
    assert.equal(r7.googleSheetStatus, undefined);

    const r8 = await deleteReportArtifact({ store, userId, reportId: "wp_del_1", kind: "audio", variantId: "audio_1" });
    assert.equal(r8.fullAudioAssetId, undefined);
    assert.equal(await store.getWhitePaperAssetBlob(userId, "wp_del_1", "audio_1"), null);

    const r9 = await deleteReportArtifact({ store, userId, reportId: "wp_del_1", kind: "whitepaper", variantId: "wpv_primary" });
    assert.equal(r9.wordCount, 0);
    assert.equal(r9.markdown, "");

    const wrapStore = (ov: Partial<Pick<DataStore, "updateWhitePaperReport" | "upsertWhitePaperReport" | "deleteWhitePaperAssetBlob">>): DataStore =>
      new Proxy(store, { get: (t, p, r) => (p in ov ? ov[p as keyof typeof ov] : typeof Reflect.get(t, p, r) === "function" ? Reflect.get(t, p, r).bind(t) : Reflect.get(t, p, r)) });
    const seedBlobs = (rid: string, ids: string[]) => Promise.all(ids.map(assetId =>
      store.saveWhitePaperAssetBlob(userId, rid, { assetId, fileName: `${assetId}.bin`, mimeType: "application/octet-stream", data: Buffer.from(assetId) }),
    ));
    const hasBlobs = (rid: string, ids: string[]) => Promise.all(ids.map(async id => (await store.getWhitePaperAssetBlob(userId, rid, id)) !== null));
    const mkReport = (id: string, actionItemId: string, over: Partial<WhitePaperReport>): WhitePaperReport => ({
      id, userId, actionItemId, query: id, title: id, abstract: "A", markdown: "# R", sources: [], assets: [],
      style: "tufte", engine: "deep-research", status: "completed", stageLabel: "Complete", progressPercent: 100,
      wordCount: 50, estimatedReadMinutes: 1, createdAt: now, updatedAt: now, ...over,
    });
    const mkAction = (id: string, whitePaperId: string, over: Partial<ActionItemRecord>): ActionItemRecord => ({
      id, userId, sessionId: `s_${id}`, kind: "searchQuery", title: id, notes: "", status: "completed",
      uncertain: false, explicitCommand: false, whitePaperId, createdAt: now, updatedAt: now, ...over,
    });
    const mkTut = (id: string, problemCount: number, pdfAssetId?: string, htmlAssetId = `${id}_html`) => ({
      id, title: id, subject: "chemistry" as const, coachingMode: "tutor" as const, style: "tufte" as const,
      visualThemeId: "alex_tutor", visualThemeName: "AlexTutor", problemCount, plotCount: 1,
      pdfEngine: "xelatex" as const, pdfAssetId, htmlAssetId, verifiedMath: true, createdAt: now,
    });
    const mkDeck = (id: string, cardsAssetId: string) => ({
      id, title: id, subject: "chemistry" as const, visualThemeId: "alex_tutor", visualThemeName: "AlexTutor",
      cardCount: 10, dueCount: 5, masteredCount: 5, cardsAssetId, createdAt: now, updatedAt: now,
    });

    // 10. Concurrent variant append + sibling delete + sibling status/runId update preservation
    await store.upsertActionItem(mkAction("act_conc", "wp_conc", { tutorialStatus: "completed", tutorialCount: 2, tutorialProblemCount: 6 }));
    await seedBlobs("wp_conc", ["c_t1_pdf", "c_t1_html", "c_t2_pdf", "c_t2_html"]);
    await store.upsertWhitePaperReport(mkReport("wp_conc", "act_conc", {
      tutorialStatus: "completed", tutorialActiveVariantId: "tut_1", tutorialPdfAssetId: "c_t1_pdf",
      tutorialVariants: [mkTut("tut_1", 6, "c_t1_pdf", "c_t1_html"), mkTut("tut_other", 3)],
      fullAudioStatus: "synthesizing", fullAudioRunId: "run_old",
    }));
    let injected = false;
    const concStore = wrapStore({
      async updateWhitePaperReport(uid, rid, mutator) {
        if (!injected && rid === "wp_conc") {
          injected = true;
          await store.updateWhitePaperReport(uid, rid, cur => ({
            ...cur,
            tutorialVariants: [...(cur.tutorialVariants || []).filter(v => v.id !== "tut_other"), mkTut("tut_2", 9, "c_t2_pdf", "c_t2_html")],
            fullAudioStatus: "completed", fullAudioRunId: "run_new", studyDeckStatus: "generating",
          }));
        }
        return store.updateWhitePaperReport(uid, rid, mutator);
      },
    });
    const rConc = await deleteReportArtifact({ store: concStore, userId, reportId: "wp_conc", kind: "tutorial", variantId: "tut_1" });
    assert.deepEqual(rConc.tutorialVariants?.map(v => v.id), ["tut_2"]);
    assert.deepEqual([rConc.tutorialActiveVariantId, rConc.fullAudioStatus, rConc.fullAudioRunId, rConc.studyDeckStatus], ["tut_2", "completed", "run_new", "generating"]);
    const actConc = await store.getActionItem(userId, "act_conc");
    assert.deepEqual([actConc?.tutorialCount, actConc?.tutorialProblemCount], [1, 9]);
    assert.deepEqual(await hasBlobs("wp_conc", ["c_t1_pdf", "c_t1_html", "c_t2_pdf", "c_t2_html"]), [false, false, true, true]);

    // 11. Failed/aborted commit preserves blobs, report, and action item
    await store.upsertActionItem(mkAction("act_fail", "wp_fail", { studyDeckStatus: "completed", studyDeckCount: 1 }));
    await seedBlobs("wp_fail", ["deck_fail_cards"]);
    await store.upsertWhitePaperReport(mkReport("wp_fail", "act_fail", {
      studyDeckStatus: "completed", studyDeckActiveVariantId: "deck_fail", studyDeckVariants: [mkDeck("deck_fail", "deck_fail_cards")],
    }));
    const failDeletes: string[] = [];
    const failingStore = wrapStore({
      async updateWhitePaperReport(uid, rid, mutator) { const cur = await store.getWhitePaperReport(uid, rid); if (cur) mutator(cur); throw new Error("ABORTED: transient tx error"); },
      async deleteWhitePaperAssetBlob(uid, rid, aid) { failDeletes.push(aid); return store.deleteWhitePaperAssetBlob(uid, rid, aid); },
    });
    await assert.rejects(() => deleteReportArtifact({ store: failingStore, userId, reportId: "wp_fail", kind: "study_deck", variantId: "deck_fail" }), /ABORTED: transient tx error/);
    assert.deepEqual(failDeletes, []);
    assert.deepEqual(await hasBlobs("wp_fail", ["deck_fail_cards"]), [true]);
    assert.equal((await store.getWhitePaperReport(userId, "wp_fail"))?.studyDeckVariants?.length, 1);
    assert.equal((await store.getActionItem(userId, "act_fail"))?.studyDeckCount, 1);

    // 12. Concurrently deleted report (null commit) throws 'Report not found', never resurrects, never deletes blobs
    await seedBlobs("wp_deleted", ["orphan_del_blob"]);
    await seedBlobs("wp_deleted_mid", ["deck_mid_cards"]);
    await store.upsertWhitePaperReport(mkReport("wp_deleted_mid", "", { studyDeckStatus: "completed", studyDeckActiveVariantId: "deck_mid", studyDeckVariants: [mkDeck("deck_mid", "deck_mid_cards")] }));
    let upsertCalls = 0;
    const nullDeletes: string[] = [];
    const nullStore = wrapStore({
      async updateWhitePaperReport(uid, rid, mutator) { const cur = await store.getWhitePaperReport(uid, rid); if (cur) mutator(cur); return null; },
      async upsertWhitePaperReport(rep) { upsertCalls += 1; return store.upsertWhitePaperReport(rep); },
      async deleteWhitePaperAssetBlob(uid, rid, aid) { nullDeletes.push(aid); return store.deleteWhitePaperAssetBlob(uid, rid, aid); },
    });
    await assert.rejects(() => deleteReportArtifact({ store: nullStore, userId, reportId: "wp_deleted", kind: "study_deck", variantId: "deck_1" }), /Report not found/);
    await assert.rejects(() => deleteReportArtifact({ store: nullStore, userId, reportId: "wp_deleted_mid", kind: "study_deck", variantId: "deck_mid" }), /Report not found/);
    assert.deepEqual([upsertCalls, nullDeletes.length, await store.getWhitePaperReport(userId, "wp_deleted")], [0, 0, null]);
    assert.deepEqual([...await hasBlobs("wp_deleted", ["orphan_del_blob"]), ...await hasBlobs("wp_deleted_mid", ["deck_mid_cards"])], [true, true]);

    // 13. Shared blob ID retention across variants, legacy sheet IDs, and saved.assets
    await seedBlobs("wp_shared", ["aud_1_mp3", "aud_2_mp3", "shared-meta", "sheet-workbook-json", "sh_1_xlsx", "sh_2_xlsx", "dm_1_spec", "dm_1_memo", "dm_1_html", "shared_fig_thumb"]);
    await store.upsertWhitePaperReport(mkReport("wp_shared", "", {
      assets: [{ id: "shared_fig_thumb", kind: "chart", title: "Fig", caption: "Cap", fileName: "fig.png", mimeType: "image/png", createdAt: now }],
      fullAudioStatus: "completed", audioActiveVariantId: "aud_1", fullAudioAssetId: "aud_1_mp3",
      audioVariants: [
        { id: "aud_1", title: "A1", format: "podcast", assetId: "aud_1_mp3", transcriptAssetId: "shared-meta", durationSeconds: 120, createdAt: now, updatedAt: now },
        { id: "aud_2", title: "A2", format: "audiobook", assetId: "aud_2_mp3", transcriptAssetId: "shared-meta", durationSeconds: 180, createdAt: now, updatedAt: now },
      ],
      googleSheetStatus: "completed", googleSheetSpecAssetId: "sheet-workbook-json", googleSheetXlsxAssetId: "sh_1_xlsx",
      sheetVariants: [
        { id: "sh_1", title: "W1", style: "tufte", tabCount: 2, rowCount: 20, specAssetId: "sheet-workbook-json", xlsxAssetId: "sh_1_xlsx", createdAt: now },
        { id: "sh_2", title: "W2", style: "tufte", tabCount: 3, rowCount: 30, specAssetId: "sheet-workbook-json", xlsxAssetId: "sh_2_xlsx", createdAt: now },
      ],
      decisionMatrixStatus: "completed", decisionMatrixActiveVariantId: "dm_1", decisionMatrixThumbnailAssetId: "shared_fig_thumb",
      decisionMatrixVariants: [{ id: "dm_1", title: "M1", decisionQuestion: "Q?", style: "tufte", visualThemeId: "tufte", visualThemeName: "Crispy", optionCount: 3, criterionCount: 4, specAssetId: "dm_1_spec", memoAssetId: "dm_1_memo", htmlAssetId: "dm_1_html", thumbnailAssetId: "shared_fig_thumb", createdAt: now, updatedAt: now }],
    }));
    await deleteReportArtifact({ store, userId, reportId: "wp_shared", kind: "audio", variantId: "aud_1" });
    assert.deepEqual(await hasBlobs("wp_shared", ["aud_1_mp3", "shared-meta", "aud_2_mp3"]), [false, true, true]);
    await deleteReportArtifact({ store, userId, reportId: "wp_shared", kind: "google_sheet", variantId: "sh_1" });
    assert.deepEqual(await hasBlobs("wp_shared", ["sh_1_xlsx", "sheet-workbook-json"]), [false, true]);
    await deleteReportArtifact({ store, userId, reportId: "wp_shared", kind: "google_sheet", variantId: "sh_2" });
    assert.deepEqual(await hasBlobs("wp_shared", ["sh_2_xlsx", "sheet-workbook-json"]), [false, false]);
    await deleteReportArtifact({ store, userId, reportId: "wp_shared", kind: "decision_matrix", variantId: "dm_1" });
    assert.deepEqual(await hasBlobs("wp_shared", ["dm_1_spec", "dm_1_memo", "dm_1_html", "shared_fig_thumb"]), [false, false, false, true]);

    // 14. Stale tutorial variantId rejected without wiping remaining variants/blobs; orphan legacy still cleans up
    await seedBlobs("wp_stale_tut", ["stale_t1_pdf", "stale_t1_html", "stale_t2_html"]);
    await store.upsertWhitePaperReport(mkReport("wp_stale_tut", "", {
      tutorialStatus: "completed", tutorialActiveVariantId: "tut_1", tutorialPdfAssetId: "stale_t1_pdf",
      tutorialVariants: [mkTut("tut_1", 5, "stale_t1_pdf", "stale_t1_html"), mkTut("tut_2", 8, undefined, "stale_t2_html")],
    }));
    await assert.rejects(() => deleteReportArtifact({ store, userId, reportId: "wp_stale_tut", kind: "tutorial", variantId: "tut_missing" }), /Tutorial variant not found/);
    const afterStale = await store.getWhitePaperReport(userId, "wp_stale_tut");
    assert.deepEqual(afterStale?.tutorialVariants?.map(v => v.id), ["tut_1", "tut_2"]);
    assert.equal(afterStale?.tutorialStatus, "completed");
    assert.deepEqual(await hasBlobs("wp_stale_tut", ["stale_t1_pdf", "stale_t2_html"]), [true, true]);
    await seedBlobs("wp_orphan_tut", ["orphan_tut_pdf"]);
    await store.upsertWhitePaperReport(mkReport("wp_orphan_tut", "", { tutorialStatus: "completed", tutorialPdfAssetId: "orphan_tut_pdf", tutorialVariants: [] }));
    const rOrphan = await deleteReportArtifact({ store, userId, reportId: "wp_orphan_tut", kind: "tutorial" });
    assert.deepEqual([rOrphan.tutorialStatus, ...(await hasBlobs("wp_orphan_tut", ["orphan_tut_pdf"]))], [undefined, false]);
    await assert.rejects(() => deleteReportArtifact({ store, userId, reportId: "wp_orphan_tut", kind: "tutorial" }), /Tutorial variant not found/);

    // 15. Simulated 2-attempt Firestore transaction retry resets candidateBlobs & actionPatch
    await store.upsertActionItem(mkAction("act_retry", "wp_retry", { tutorialStatus: "completed", tutorialProgress: 100, tutorialCount: 1, tutorialProblemCount: 4 }));
    await seedBlobs("wp_retry", ["r_a_pdf", "r_a_html", "r_b_pdf", "r_b_html", "r_c_pdf", "r_c_html"]);
    await store.upsertWhitePaperReport(mkReport("wp_retry", "act_retry", {
      tutorialStatus: "completed", tutorialProgress: 100, tutorialActiveVariantId: "tut_a",
      tutorialPdfAssetId: "r_a_pdf", tutorialVariants: [mkTut("tut_a", 4, "r_a_pdf", "r_a_html")],
    }));
    const retryDeleted: string[] = [];
    const retryStore = wrapStore({
      async updateWhitePaperReport(uid, rid, mutator) {
        const snap1 = await store.getWhitePaperReport(uid, rid);
        assert.ok(snap1);
        mutator(snap1); // aborted attempt 1 sees [tut_a] (last-variant clear)
        await store.updateWhitePaperReport(uid, rid, cur => ({ ...cur, tutorialActiveVariantId: "tut_b", tutorialVariants: [mkTut("tut_b", 7, "r_b_pdf", "r_b_html"), mkTut("tut_c", 11, "r_c_pdf", "r_c_html")] }));
        return store.updateWhitePaperReport(uid, rid, mutator); // attempt 2 deletes tut_c, keeps tut_b
      },
      async deleteWhitePaperAssetBlob(uid, rid, aid) { retryDeleted.push(aid); return store.deleteWhitePaperAssetBlob(uid, rid, aid); },
    });
    const rRetry = await deleteReportArtifact({ store: retryStore, userId, reportId: "wp_retry", kind: "tutorial" });
    assert.deepEqual(rRetry.tutorialVariants?.map(v => v.id), ["tut_b"]);
    assert.equal(rRetry.tutorialActiveVariantId, "tut_b");
    assert.deepEqual([...retryDeleted].sort(), ["r_c_html", "r_c_pdf"]);
    assert.deepEqual(await hasBlobs("wp_retry", ["r_c_pdf", "r_b_pdf", "r_a_pdf"]), [false, true, true]);
    const retryAction = await store.getActionItem(userId, "act_retry");
    assert.deepEqual([retryAction?.tutorialStatus, retryAction?.tutorialProgress, retryAction?.tutorialCount, retryAction?.tutorialProblemCount], ["completed", 100, 1, 7]);

    console.log("artifact-delete self-check ✓");
  })().catch(err => {
    console.error(err);
    process.exit(1);
  });
}
