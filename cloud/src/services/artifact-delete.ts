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

  const report = await store.getWhitePaperReport(userId, reportId);
  if (!report) {
    throw new Error("Report not found");
  }

  const now = new Date().toISOString();
  let updatedReport: WhitePaperReport = { ...report, updatedAt: now };
  let actionPatch: Partial<ActionItemRecord> = {};

  switch (kind) {
    case "tutorial": {
      const variants = Array.isArray(report.tutorialVariants) ? report.tutorialVariants : [];
      const targetIdx = cleanVariantId
        ? variants.findIndex(v => v.id === cleanVariantId)
        : variants.length - 1;
      if (targetIdx === -1) {
        if (!report.tutorialStatus && variants.length === 0) {
          throw new Error("Tutorial variant not found");
        }
        // Clear orphan legacy tutorial fields
        await deleteBlobsBestEffort(store, userId, reportId, [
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
      await deleteBlobsBestEffort(store, userId, reportId, getAllowedTutorialAssetIds(target));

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
      await deleteBlobsBestEffort(store, userId, reportId, [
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
      await deleteBlobsBestEffort(store, userId, reportId, [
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
      await deleteBlobsBestEffort(store, userId, reportId, [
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
      await deleteBlobsBestEffort(store, userId, reportId, [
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
      await deleteBlobsBestEffort(store, userId, reportId, [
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
      await deleteBlobsBestEffort(store, userId, reportId, [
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
        await deleteBlobsBestEffort(store, userId, reportId, [target.markdownAssetId]);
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
        await deleteBlobsBestEffort(store, userId, reportId, [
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
        await deleteBlobsBestEffort(store, userId, reportId, [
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
        await deleteBlobsBestEffort(store, userId, reportId, [
          target.specAssetId,
          target.xlsxAssetId,
          target.htmlAssetId,
        ]);
        const remaining = variants.filter((_, idx) => idx !== targetIdx);
        if (remaining.length === 0) {
          await deleteBlobsBestEffort(store, userId, reportId, [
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
        await deleteBlobsBestEffort(store, userId, reportId, [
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
        await deleteBlobsBestEffort(store, userId, reportId, [target.assetId, target.transcriptAssetId]);
        const remaining = variants.filter((_, idx) => idx !== targetIdx);
        if (remaining.length === 0) {
          await deleteBlobsBestEffort(store, userId, reportId, [report.fullAudioAssetId]);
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
        await deleteBlobsBestEffort(store, userId, reportId, [report.fullAudioAssetId]);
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
  }

  const reportDelta: Partial<WhitePaperReport> = { updatedAt: now };
  for (const key of Object.keys(updatedReport) as Array<keyof WhitePaperReport>) {
    if (updatedReport[key] !== report[key]) {
      (reportDelta as Record<string, unknown>)[key] = updatedReport[key];
    }
  }
  const saved = (await store.updateWhitePaperReport(userId, reportId, latest => ({
    ...latest,
    ...reportDelta,
    updatedAt: now,
  }))) || await store.upsertWhitePaperReport(updatedReport);
  emitUserSyncEvent(userId, { type: "report_update", report: saved });
  await mirrorActionItemPatch(store, userId, saved.actionItemId, actionPatch);
  return saved;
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

    console.log("artifact-delete self-check ✓");
  })().catch(err => {
    console.error(err);
    process.exit(1);
  });
}
