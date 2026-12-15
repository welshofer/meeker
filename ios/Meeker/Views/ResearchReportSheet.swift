@preconcurrency import MarkdownUI
import MeekerCore
import QuickLook
import SwiftUI
import UIKit

// MARK: - Bespoke Warm Editorial MarkdownUI Themes

extension MarkdownUI.Theme {
    /// Rich editorial theme for full-screen Research Briefs: crisp typography, amber H2 accents,
    /// warm tinted blockquotes, bordered GFM tables, and monospaced code cards.
    @MainActor
    static let meekerEditorial = Theme()
        .text {
            ForegroundColor(.primary)
            FontSize(15.5)
        }
        .strong {
            FontWeight(.semibold)
            ForegroundColor(.primary)
        }
        .emphasis {
            FontStyle(.italic)
        }
        .code {
            FontFamilyVariant(.monospaced)
            FontSize(.em(0.88))
            ForegroundColor(MeekerTheme.amber)
            BackgroundColor(MeekerTheme.amber.opacity(0.11))
        }
        .link {
            ForegroundColor(MeekerTheme.amber)
            UnderlineStyle(.single)
        }
        .heading1 { configuration in
            configuration.label
                .markdownMargin(top: 18, bottom: 10)
                .markdownTextStyle {
                    FontWeight(.bold)
                    FontSize(22)
                    ForegroundColor(.primary)
                }
        }
        .heading2 { configuration in
            VStack(alignment: .leading, spacing: 6) {
                configuration.label
                    .markdownTextStyle {
                        FontWeight(.bold)
                        FontSize(17.5)
                        ForegroundColor(MeekerTheme.amber)
                    }
                Divider()
                    .overlay(MeekerTheme.amber.opacity(0.25))
            }
            .markdownMargin(top: 20, bottom: 10)
        }
        .heading3 { configuration in
            configuration.label
                .markdownMargin(top: 14, bottom: 6)
                .markdownTextStyle {
                    FontWeight(.semibold)
                    FontSize(15.5)
                    ForegroundColor(.primary)
                }
        }
        .paragraph { configuration in
            configuration.label
                .fixedSize(horizontal: false, vertical: true)
                .relativeLineSpacing(.em(0.28))
                .markdownMargin(top: 0, bottom: 12)
        }
        .blockquote { configuration in
            HStack(spacing: 0) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(MeekerTheme.amber)
                    .frame(width: 4)
                configuration.label
                    .markdownTextStyle {
                        ForegroundColor(.secondary)
                        FontSize(14.5)
                    }
                    .padding(.vertical, 10)
                    .padding(.horizontal, 12)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(MeekerTheme.amber.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .markdownMargin(top: 6, bottom: 14)
        }
        .codeBlock { configuration in
            ScrollView(.horizontal, showsIndicators: false) {
                configuration.label
                    .fixedSize(horizontal: false, vertical: true)
                    .relativeLineSpacing(.em(0.22))
                    .markdownTextStyle {
                        FontFamilyVariant(.monospaced)
                        FontSize(13)
                    }
                    .padding(12)
            }
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(Color.primary.opacity(0.08), lineWidth: 1)
            )
            .markdownMargin(top: 4, bottom: 14)
        }
        .table { configuration in
            configuration.label
                .fixedSize(horizontal: false, vertical: true)
                .markdownTableBorderStyle(.init(color: Color.primary.opacity(0.12)))
                .markdownTableBackgroundStyle(
                    .alternatingRows(
                        Color.clear,
                        MeekerTheme.amber.opacity(0.05),
                        header: MeekerTheme.amber.opacity(0.14)
                    )
                )
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(Color.primary.opacity(0.12), lineWidth: 1)
                )
                .markdownMargin(top: 6, bottom: 14)
        }
        .tableCell { configuration in
            configuration.label
                .markdownTextStyle {
                    if configuration.row == 0 {
                        FontWeight(.semibold)
                        ForegroundColor(MeekerTheme.amber)
                    }
                    FontSize(13.5)
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 7)
                .padding(.horizontal, 10)
        }
        .listItem { configuration in
            configuration.label
                .markdownMargin(top: .em(0.25))
        }
        .thematicBreak {
            Divider()
                .markdownMargin(top: 16, bottom: 16)
        }

    /// Compact Markdown theme for inline ActionItemCard previews.
    @MainActor
    static let meekerCompact = Theme()
        .text {
            ForegroundColor(.primary)
            FontSize(13)
        }
        .strong {
            FontWeight(.semibold)
        }
        .code {
            FontFamilyVariant(.monospaced)
            FontSize(.em(0.88))
            ForegroundColor(MeekerTheme.amber)
            BackgroundColor(MeekerTheme.amber.opacity(0.1))
        }
        .link {
            ForegroundColor(MeekerTheme.amber)
        }
        .heading2 { configuration in
            configuration.label
                .markdownMargin(top: 8, bottom: 4)
                .markdownTextStyle {
                    FontWeight(.bold)
                    FontSize(14)
                    ForegroundColor(MeekerTheme.amber)
                }
        }
        .heading3 { configuration in
            configuration.label
                .markdownMargin(top: 6, bottom: 3)
                .markdownTextStyle {
                    FontWeight(.semibold)
                    FontSize(13.5)
                }
        }
        .paragraph { configuration in
            configuration.label
                .fixedSize(horizontal: false, vertical: true)
                .relativeLineSpacing(.em(0.2))
                .markdownMargin(top: 0, bottom: 6)
        }
        .blockquote { configuration in
            HStack(spacing: 0) {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(MeekerTheme.amber)
                    .frame(width: 3)
                configuration.label
                    .markdownTextStyle {
                        ForegroundColor(.secondary)
                        FontSize(12.5)
                    }
                    .padding(.vertical, 6)
                    .padding(.horizontal, 8)
            }
            .background(MeekerTheme.amber.opacity(0.07), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .markdownMargin(top: 4, bottom: 8)
        }
        .table { configuration in
            configuration.label
                .fixedSize(horizontal: false, vertical: true)
                .markdownTableBorderStyle(.init(color: Color.primary.opacity(0.12)))
                .markdownTableBackgroundStyle(
                    .alternatingRows(Color.clear, MeekerTheme.amber.opacity(0.05), header: MeekerTheme.amber.opacity(0.12))
                )
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .markdownMargin(top: 4, bottom: 8)
        }
        .tableCell { configuration in
            configuration.label
                .markdownTextStyle {
                    if configuration.row == 0 {
                        FontWeight(.semibold)
                    }
                    FontSize(12)
                }
                .padding(.vertical, 5)
                .padding(.horizontal, 7)
        }
}

// MARK: - Full-Screen Research Report Sheet with PDF Export & Quick Look

private struct _IsolatedSection<Content: View>: View {
    @ViewBuilder let build: () -> Content
    var body: some View { build() }
}

struct ResearchReportSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(MeekerAppModel.self) private var appModel: MeekerAppModel?
    let item: ActionItem
    var onRerunResearch: ((ResearchDepth) async -> Void)? = nil

    @State private var selectedDepth: ResearchDepth = .brief
    @State private var previewPDFURL: URL?
    @State private var shareFileURL: URL?
    @State private var isExportingPDF = false
    @State private var isExportingGoogleDoc = false
    @State private var isStartingGoogleSlides = false
    @State private var isStartingGoogleSheet = false
    @State private var isStartingInfographic = false
    @State private var isStartingVideo = false
    @State private var isStartingFullAudio = false
    @State private var isDownloadingAudio = false
    @State private var isDownloadingBundle = false
    @State private var isRefreshing = false
    @State private var isStartingWhitePaper = false
    @State private var exportError: String?
    @State private var googleSlidesError: String?
    @State private var googleSheetError: String?
    @State private var infographicError: String?
    @State private var videoError: String?
    @State private var selectedSlidesDeckModeOverride: SlideDeckMode?
    @State private var selectedSlideCountOverride: Int?
    @State private var selectedInfographicOrientationOverride: InfographicOrientation?
    @State private var selectedInfographicThemeId: String?
    @State private var selectedSlidesThemeId: String?
    @State private var selectedDocThemeId: String?
    @State private var activeInfographicVariantId: String?
    @State private var selectedVideoModeOverride: VideoProductionMode?
    @State private var selectedVideoAspectOverride: VideoAspectRatio?
    @State private var selectedVideoNarrationOverride: VideoNarrationFormat?
    @State private var selectedVideoBurnCaptionsOverride: Bool?
    @State private var selectedVideoThemeId: String?
    @State private var activeVideoVariantId: String?
    @State private var videoPlayerPresentation: VideoPlayerPresentation?
    @State private var selectedParallaxThemeId: String = ""
    @State private var showParallaxThemePicker = false
    @State private var presentingParallaxStory: ParallaxStoryVariant? = nil
    @State private var presentingParallaxReportId: String? = nil
    @State private var parallaxPlayerShareURL: URL? = nil
    @State private var showAttachSourceSheet = false
    @State private var showRefineVideoSheet = false
    @State private var activeThemePickerTarget: StudioThemePickerTarget?
    @State private var showMultiVariantLightbox = false
    @State private var activeRefineInfographicVariantId: String?
    @State private var selectedEditorialVoiceOverride: EditorialVoice?
    @State private var selectedAudioFormatOverride: AudioProductionFormat?
    @State private var selectedPodcastStyleOverride: PodcastStyle?
    @State private var isCreatingShareLink = false
    @State private var isRevokingShareLink = false
    @State private var copiedShareLink = false
    @State private var shareLinkError: String?
    @State private var fullAudioError: String?
    @State private var copiedBanner = false
    @State private var copiedSummary = false
    @State private var copiedSources = false
    @State private var showStyleChooser = false
    @State private var styleChooserTriggersExport = false
    @State private var pendingStyleExportQuickLook = true
    @State private var lightboxAsset: WhitePaperAsset?
    @State private var activeRefineTarget: StudioRefineTarget?
    @State private var refineInitialInstructions: String = ""
    @State private var isRunningSlideCritique = false
    @State private var runningCritiquePreset: SlideCritiquePreset?
    @State private var activeSlideCritique: SlideCritiqueContext?
    @State private var slideCritiqueError: String?

    fileprivate nonisolated static let infographicAccent = Color(red: 0.48, green: 0.32, blue: 0.82)

    private var liveItem: ActionItem {
        appModel?.actionItems.first(where: { $0.id == item.id }) ?? item
    }

    private var whitePaper: WhitePaperReport? {
        appModel?.whitePaperReport(for: liveItem)
    }

    private var slidesReport: WhitePaperReport? {
        appModel?.googleSlidesReport(for: liveItem)
    }

    private var sheetReport: WhitePaperReport? {
        appModel?.googleSheetReport(for: liveItem)
    }

    private var liveInfographicReport: WhitePaperReport? {
        appModel?.infographicReport(for: liveItem)
    }

    private func resolvedSlidesReport(includePrimary: Bool) -> WhitePaperReport? {
        let current = liveItem
        if let sl = appModel?.googleSlidesReport(for: current) {
            return sl
        }
        return includePrimary ? appModel?.whitePaperReport(for: current) : nil
    }

    private func resolvedSheetReport(includePrimary: Bool) -> WhitePaperReport? {
        let current = liveItem
        if let sh = appModel?.googleSheetReport(for: current) {
            return sh
        }
        return includePrimary ? appModel?.whitePaperReport(for: current) : nil
    }

    private func resolvedInfographicReport(includePrimary: Bool) -> WhitePaperReport? {
        let current = liveItem
        if let inf = appModel?.infographicReport(for: current) {
            return inf
        }
        return includePrimary ? appModel?.whitePaperReport(for: current) : nil
    }

    @inline(never)
    private func resolveArtifactSummary(for current: ActionItem) -> ResearchArtifactSummary {
        if let appModel {
            return appModel.renderedArtifactSummary(for: current)
        }
        return ResearchArtifactSummary.resolve(
            item: current,
            primaryReport: nil,
            briefSlidesReport: nil,
            briefSheetReport: nil,
            briefInfographicReport: nil
        )
    }

    private var artifactSummary: ResearchArtifactSummary {
        let current = liveItem
        return resolveArtifactSummary(for: current)
    }

    @inline(never)
    private func hasSlidesReport(for current: ActionItem) -> Bool {
        if case .some = appModel?.googleSlidesReport(for: current) { return true }
        return false
    }

    @inline(never)
    private func hasSheetReport(for current: ActionItem) -> Bool {
        if case .some = appModel?.googleSheetReport(for: current) { return true }
        return false
    }

    @inline(never)
    private func hasInfographicReport(for current: ActionItem) -> Bool {
        if case .some = appModel?.infographicReport(for: current) { return true }
        return false
    }

    @inline(never)
    private func hasVideoReport(for current: ActionItem) -> Bool {
        if case .some = appModel?.videoReport(for: current) { return true }
        return false
    }

    @inline(never)
    private func hasParallaxStoryReport(for current: ActionItem) -> Bool {
        if case .some = appModel?.parallaxStoryReport(for: current) { return true }
        return false
    }

    @inline(never)
    private func hasAnyStudioReport(for current: ActionItem) -> Bool {
        if hasSlidesReport(for: current) { return true }
        if hasSheetReport(for: current) { return true }
        if hasInfographicReport(for: current) { return true }
        if hasVideoReport(for: current) { return true }
        if hasParallaxStoryReport(for: current) { return true }
        return false
    }

    private func computeShowStandaloneStudioCards(
        current: ActionItem,
        wpRunning: Bool,
        words: Int
    ) -> Bool {
        if current.isGeneratingGoogleSlides || current.hasCompletedGoogleSlides { return true }
        if current.isGeneratingGoogleSheet || current.hasCompletedGoogleSheet { return true }
        if current.isGeneratingInfographic || current.hasCompletedInfographic { return true }
        if current.isGeneratingVideo || current.hasCompletedVideo { return true }
        if current.isGeneratingParallaxStory || current.hasCompletedParallaxStory { return true }
        if hasAnyStudioReport(for: current) { return true }
        if wpRunning { return false }
        if words >= 40 { return true }
        if current.requestedArtifact == .slides
            || current.requestedArtifact == .sheet
            || current.requestedArtifact == .infographic
            || current.requestedArtifact == .video {
            return true
        }
        return false
    }

    private var showStandaloneStudioCards: Bool {
        let current = liveItem
        if current.isGeneratingGoogleSlides || current.hasCompletedGoogleSlides { return true }
        if current.isGeneratingGoogleSheet || current.hasCompletedGoogleSheet { return true }
        if current.isGeneratingInfographic || current.hasCompletedInfographic { return true }
        if current.isGeneratingVideo || current.hasCompletedVideo { return true }
        if current.isGeneratingParallaxStory || current.hasCompletedParallaxStory { return true }
        if hasAnyStudioReport(for: current) { return true }
        let wpRunning: Bool
        let bodyMd: String
        if let wp = appModel?.whitePaperReport(for: current) {
            wpRunning = isStartingWhitePaper || wp.status.isInProgress || current.isWhitePaperGenerating
            bodyMd = resolveFullMarkdownBody(current: current, wp: wp)
        } else {
            wpRunning = isStartingWhitePaper || current.isWhitePaperGenerating
            bodyMd = fallbackMarkdownBody(for: current)
        }
        if wpRunning { return false }
        if current.requestedArtifact == .slides
            || current.requestedArtifact == .sheet
            || current.requestedArtifact == .infographic
            || current.requestedArtifact == .video {
            return true
        }
        return MarkdownExporter.wordCount(bodyMd) >= 40
    }

    /// Composite phase token for `.task(id:)` so starting or finishing any cloud artifact
    /// immediately hydrates its report & attaches polling without re-fetching on every % tick.
    private var hydrationTaskId: String {
        let current = liveItem
        let wpPhase = current.isWhitePaperGenerating ? "run" : (current.hasCompletedWhitePaper ? "done" : "none")
        let slidesPhase = current.isGeneratingGoogleSlides ? "run" : (current.hasCompletedGoogleSlides ? "done" : "none")
        let sheetPhase = current.isGeneratingGoogleSheet ? "run" : (current.hasCompletedGoogleSheet ? "done" : "none")
        let infoPhase = current.isGeneratingInfographic ? "run" : (current.hasCompletedInfographic ? "done" : "none")
        let videoPhase = current.isGeneratingVideo ? "run" : (current.hasCompletedVideo ? "done" : "none")
        let storyPhase = current.isGeneratingParallaxStory ? "run" : (current.hasCompletedParallaxStory ? "done" : "none")
        let audioPhase = current.isGeneratingFullAudio ? "run" : (current.hasCompletedFullAudio ? "done" : "none")
        return "\(current.id)|\(current.whitePaperId ?? "")|\(wpPhase)|\(slidesPhase)|\(sheetPhase)|\(infoPhase)|\(videoPhase)|\(storyPhase)|\(audioPhase)"
    }

    @inline(never)
    private func combineWhitePaperObservation(for current: ActionItem, into hasher: inout Hasher) -> Int? {
        guard let wp = appModel?.whitePaperReport(for: current) else { return nil }
        hasher.combine(wp.updatedAt)
        hasher.combine(wp.status.rawValue)
        hasher.combine(wp.progressPercent)
        hasher.combine(wp.stageLabel)
        hasher.combine(wp.editorialVoice?.rawValue)
        hasher.combine(wp.qualityScore)
        hasher.combine(wp.narrativeArcName)
        hasher.combine(wp.googleDocUrl)
        hasher.combine(wp.googleDocThemeId)
        hasher.combine(wp.googleDocVariants?.count ?? 0)
        hasher.combine(wp.googleDocVariants?.last?.id)
        hasher.combine(wp.googleSlidesStatus?.rawValue)
        hasher.combine(wp.googleSlidesProgress)
        hasher.combine(wp.googleSlidesStage)
        hasher.combine(wp.googleSlidesThemeId)
        hasher.combine(wp.slidesVariants?.count ?? 0)
        hasher.combine(wp.slidesVariants?.last?.id)
        hasher.combine(wp.googleSheetStatus?.rawValue)
        hasher.combine(wp.googleSheetProgress)
        hasher.combine(wp.googleSheetStage)
        hasher.combine(wp.infographicStatus?.rawValue)
        hasher.combine(wp.infographicProgress)
        hasher.combine(wp.infographicStage)
        hasher.combine(wp.infographicAssetId)
        hasher.combine(wp.infographicThemeId)
        hasher.combine(wp.infographicVariants?.count ?? 0)
        hasher.combine(wp.infographicVariants?.last?.id)
        hasher.combine(wp.videoStatus?.rawValue)
        hasher.combine(wp.videoProgress)
        hasher.combine(wp.videoStage)
        hasher.combine(wp.videoMode?.rawValue)
        hasher.combine(wp.videoAspectRatio?.rawValue)
        hasher.combine(wp.videoNarrationFormat?.rawValue)
        hasher.combine(wp.videoBurnCaptions)
        hasher.combine(wp.videoAssetId)
        hasher.combine(wp.videoThumbnailAssetId)
        hasher.combine(wp.videoThemeId)
        hasher.combine(wp.videoVariants?.count ?? 0)
        hasher.combine(wp.videoVariants?.last?.id)
        hasher.combine(wp.videoChapters?.count ?? 0)
        hasher.combine(wp.parallaxStoryStatus)
        hasher.combine(wp.parallaxStoryProgress)
        hasher.combine(wp.parallaxStoryStage)
        hasher.combine(wp.parallaxStoryThemeId)
        hasher.combine(wp.parallaxStoryActiveVariantId)
        hasher.combine(wp.parallaxStoryVariants?.count ?? 0)
        hasher.combine(wp.parallaxStoryVariants?.last?.id)
        hasher.combine(wp.userSources?.count ?? 0)
        hasher.combine(wp.userSources?.last?.id)
        hasher.combine(wp.fullAudioStatus?.rawValue)
        hasher.combine(wp.fullAudioProgress)
        hasher.combine(wp.fullAudioStage)
        hasher.combine(wp.fullAudioFormat?.rawValue)
        hasher.combine(wp.fullAudioPodcastStyle?.rawValue)
        let cacheKey = MeekerAppModel.infographicCacheKey(reportId: wp.id, assetId: wp.infographicAssetId)
        return appModel?.infographicImageCache[cacheKey]?.count
            ?? appModel?.infographicImageCache[wp.id]?.count
    }

    @inline(never)
    private func combineSlidesObservation(for current: ActionItem, into hasher: inout Hasher) {
        guard let sl = appModel?.googleSlidesReport(for: current) else { return }
        hasher.combine(sl.updatedAt)
        hasher.combine(sl.googleSlidesStatus?.rawValue)
        hasher.combine(sl.googleSlidesProgress)
        hasher.combine(sl.googleSlidesStage)
        hasher.combine(sl.googleSlidesThemeId)
        hasher.combine(sl.slidesVariants?.count ?? 0)
        hasher.combine(sl.slidesVariants?.last?.id)
        hasher.combine(sl.narrativeArcName)
    }

    @inline(never)
    private func combineSheetObservation(for current: ActionItem, into hasher: inout Hasher) {
        guard let sh = appModel?.googleSheetReport(for: current) else { return }
        hasher.combine(sh.updatedAt)
        hasher.combine(sh.googleSheetStatus?.rawValue)
        hasher.combine(sh.googleSheetProgress)
        hasher.combine(sh.googleSheetStage)
    }

    @inline(never)
    private func combineInfographicObservation(for current: ActionItem, into hasher: inout Hasher) -> Int? {
        guard let inf = appModel?.infographicReport(for: current) else { return nil }
        hasher.combine(inf.updatedAt)
        hasher.combine(inf.infographicStatus?.rawValue)
        hasher.combine(inf.infographicProgress)
        hasher.combine(inf.infographicStage)
        hasher.combine(inf.infographicAssetId)
        hasher.combine(inf.infographicThemeId)
        hasher.combine(inf.infographicVariants?.count ?? 0)
        hasher.combine(inf.infographicVariants?.last?.id)
        let cacheKey = MeekerAppModel.infographicCacheKey(reportId: inf.id, assetId: inf.infographicAssetId)
        return appModel?.infographicImageCache[cacheKey]?.count
            ?? appModel?.infographicImageCache[inf.id]?.count
    }

    @inline(never)
    private func combineVideoObservation(for current: ActionItem, into hasher: inout Hasher) -> Int? {
        guard let vid = appModel?.videoReport(for: current) else { return nil }
        hasher.combine(vid.updatedAt)
        hasher.combine(vid.videoStatus?.rawValue)
        hasher.combine(vid.videoProgress)
        hasher.combine(vid.videoStage)
        hasher.combine(vid.videoMode?.rawValue)
        hasher.combine(vid.videoAspectRatio?.rawValue)
        hasher.combine(vid.videoNarrationFormat?.rawValue)
        hasher.combine(vid.videoBurnCaptions)
        hasher.combine(vid.videoAssetId)
        hasher.combine(vid.videoThumbnailAssetId)
        hasher.combine(vid.videoThemeId)
        hasher.combine(vid.videoDurationSeconds)
        hasher.combine(vid.videoVariants?.count ?? 0)
        hasher.combine(vid.videoVariants?.last?.id)
        hasher.combine(vid.videoChapters?.count ?? 0)
        let thumbAssetId = vid.videoThumbnailAssetId ?? vid.videoAssetId
        let cacheKey = MeekerAppModel.videoCacheKey(reportId: vid.id, assetId: thumbAssetId)
        return appModel?.videoThumbnailCache[cacheKey]?.count
            ?? appModel?.videoThumbnailCache[vid.id]?.count
    }

    @inline(never)
    private func combineParallaxStoryObservation(for current: ActionItem, into hasher: inout Hasher) {
        guard let storyReport = appModel?.parallaxStoryReport(for: current) else { return }
        hasher.combine(storyReport.id)
        hasher.combine(storyReport.updatedAt)
        hasher.combine(storyReport.parallaxStoryStatus)
        hasher.combine(storyReport.parallaxStoryProgress)
        hasher.combine(storyReport.parallaxStoryStage)
        hasher.combine(storyReport.parallaxStoryThemeId)
        hasher.combine(storyReport.parallaxStoryActiveVariantId)
        hasher.combine(storyReport.parallaxStoryError)
        hasher.combine(storyReport.parallaxStoryVariants?.count ?? 0)
        hasher.combine(storyReport.parallaxStoryVariants?.last?.id)
    }

    /// Touches every reactive live-progress field directly inside `body` so SwiftUI's `@Observable`
    /// tracking always invalidates `ResearchReportSheet` on every progress tick even across
    /// `DuoSplitContainer`'s `@escaping` `GeometryReader` view builders.
    @inline(never)
    private var liveObservationFingerprint: Int {
        let current = liveItem
        var hasher = Hasher()
        hasher.combine(current.updatedAt)
        hasher.combine(current.status.rawValue)
        hasher.combine(current.whitePaperStatus?.rawValue)
        hasher.combine(current.whitePaperProgress)
        hasher.combine(current.whitePaperStage)
        hasher.combine(current.googleDocUrl)
        hasher.combine(current.googleDocVariantCount)
        hasher.combine(current.googleSlidesStatus?.rawValue)
        hasher.combine(current.googleSlidesProgress)
        hasher.combine(current.googleSlidesUrl)
        hasher.combine(current.slidesVariantCount)
        hasher.combine(current.googleSheetStatus?.rawValue)
        hasher.combine(current.googleSheetProgress)
        hasher.combine(current.googleSheetUrl)
        hasher.combine(current.infographicStatus?.rawValue)
        hasher.combine(current.infographicProgress)
        hasher.combine(current.infographicOrientation?.rawValue)
        hasher.combine(current.infographicDriveUrl)
        hasher.combine(current.infographicVariantCount)
        hasher.combine(current.videoStatus?.rawValue)
        hasher.combine(current.videoProgress)
        hasher.combine(current.videoMode?.rawValue)
        hasher.combine(current.videoDurationSeconds)
        hasher.combine(current.videoDriveUrl)
        hasher.combine(current.videoVariantCount)
        hasher.combine(current.parallaxStoryStatus)
        hasher.combine(current.parallaxStoryCount)
        hasher.combine(current.userSourceCount)
        hasher.combine(current.fullAudioStatus?.rawValue)
        hasher.combine(current.fullAudioProgress)
        hasher.combine(current.fullAudioFormat?.rawValue)

        let wpCacheBytes = combineWhitePaperObservation(for: current, into: &hasher)
        combineSlidesObservation(for: current, into: &hasher)
        combineSheetObservation(for: current, into: &hasher)
        let infCacheBytes = combineInfographicObservation(for: current, into: &hasher)
        let vidCacheBytes = combineVideoObservation(for: current, into: &hasher)
        combineParallaxStoryObservation(for: current, into: &hasher)
        hasher.combine(appModel?.infographicImageCache.count ?? 0)
        hasher.combine(infCacheBytes ?? wpCacheBytes ?? -1)
        hasher.combine(appModel?.videoThumbnailCache.count ?? 0)
        hasher.combine(vidCacheBytes ?? -1)
        return hasher.finalize()
    }

    private var activeStyle: ReportStyle {
        appModel?.preferences.reportStyle ?? .editorial
    }

    private var chosenEditorialVoice: EditorialVoice {
        if let override = selectedEditorialVoiceOverride { return override }
        if let wpVoice = whitePaper?.editorialVoice { return wpVoice }
        if let prefVoice = appModel?.preferences.editorialVoice { return prefVoice }
        return .briefer
    }

    @inline(never)
    private func infographicReportOrientation(for current: ActionItem) -> InfographicOrientation? {
        guard let inf = appModel?.infographicReport(for: current) else { return nil }
        return inf.infographicOrientation
    }

    @inline(never)
    private func whitePaperOrientation(for current: ActionItem) -> InfographicOrientation? {
        guard let wp = appModel?.whitePaperReport(for: current) else { return nil }
        return wp.infographicOrientation
    }

    @inline(never)
    private func resolveInfographicOrientation(for current: ActionItem) -> InfographicOrientation {
        if let override = selectedInfographicOrientationOverride { return override }
        if let orient = infographicReportOrientation(for: current) { return orient }
        if let orient = whitePaperOrientation(for: current) { return orient }
        if let orient = current.infographicOrientation { return orient }
        if let orient = current.requestedInfographicOrientation { return orient }
        if let orient = appModel?.preferences.defaultInfographicOrientation { return orient }
        return .portrait
    }

    private var chosenInfographicOrientation: InfographicOrientation {
        if let override = selectedInfographicOrientationOverride { return override }
        let current = liveItem
        return resolveInfographicOrientation(for: current)
    }

    private var chosenSlideCount: Int? {
        if let override = selectedSlideCountOverride {
            return override > 0 ? override : nil
        }
        return liveItem.requestedSlideCount
    }

    @inline(never)
    private func resolveInfographicTheme(reportThemeId: String?, reportStyle: ReportStyle?) -> VisualThemePreset {
        if let override = selectedInfographicThemeId, let preset = VisualThemePreset.find(override) {
            return preset
        }
        if let pref = appModel?.preferences.defaultInfographicThemeId, let preset = VisualThemePreset.find(pref) {
            return preset
        }
        if let rTheme = reportThemeId, let preset = VisualThemePreset.find(rTheme) {
            return preset
        }
        return VisualThemePreset.defaultTheme(for: reportStyle ?? activeStyle)
    }

    @inline(never)
    private func resolveSlidesTheme(reportThemeId: String?, reportStyle: ReportStyle?) -> VisualThemePreset {
        if let override = selectedSlidesThemeId, let preset = VisualThemePreset.find(override) {
            return preset
        }
        if let pref = appModel?.preferences.defaultSlidesThemeId, let preset = VisualThemePreset.find(pref) {
            return preset
        }
        if let rTheme = reportThemeId, let preset = VisualThemePreset.find(rTheme) {
            return preset
        }
        return VisualThemePreset.defaultTheme(for: reportStyle ?? activeStyle)
    }

    @inline(never)
    private func resolveDocTheme(reportThemeId: String?, reportStyle: ReportStyle?) -> VisualThemePreset {
        if let override = selectedDocThemeId, let preset = VisualThemePreset.find(override) {
            return preset
        }
        if let pref = appModel?.preferences.defaultDocThemeId, let preset = VisualThemePreset.find(pref) {
            return preset
        }
        if let rTheme = reportThemeId, let preset = VisualThemePreset.find(rTheme) {
            return preset
        }
        return VisualThemePreset.defaultTheme(for: reportStyle ?? activeStyle)
    }

    @inline(never)
    private func briefInfographicThemeMeta(for current: ActionItem) -> (themeId: String?, style: ReportStyle?)? {
        guard let inf = appModel?.infographicReport(for: current) else { return nil }
        return (inf.infographicThemeId, inf.infographicStyle ?? inf.style)
    }

    @inline(never)
    private func primaryInfographicThemeMeta(for current: ActionItem) -> (themeId: String?, style: ReportStyle?)? {
        guard let wp = appModel?.whitePaperReport(for: current) else { return nil }
        return (wp.infographicThemeId, wp.infographicStyle ?? wp.style)
    }

    @inline(never)
    private func reportInfographicThemeMeta(for current: ActionItem) -> (themeId: String?, style: ReportStyle?) {
        if let meta = briefInfographicThemeMeta(for: current) { return meta }
        if let meta = primaryInfographicThemeMeta(for: current) { return meta }
        return (nil, nil)
    }

    @inline(never)
    private func briefSlidesThemeMeta(for current: ActionItem) -> (themeId: String?, style: ReportStyle?)? {
        guard let sl = appModel?.googleSlidesReport(for: current) else { return nil }
        return (sl.googleSlidesThemeId, sl.googleSlidesStyle ?? sl.style)
    }

    @inline(never)
    private func primarySlidesThemeMeta(for current: ActionItem) -> (themeId: String?, style: ReportStyle?)? {
        guard let wp = appModel?.whitePaperReport(for: current) else { return nil }
        return (wp.googleSlidesThemeId, wp.googleSlidesStyle ?? wp.style)
    }

    @inline(never)
    private func reportSlidesThemeMeta(for current: ActionItem) -> (themeId: String?, style: ReportStyle?) {
        if let meta = briefSlidesThemeMeta(for: current) { return meta }
        if let meta = primarySlidesThemeMeta(for: current) { return meta }
        return (nil, nil)
    }

    @inline(never)
    private func resolveVideoTheme(reportThemeId: String?, reportStyle: ReportStyle?) -> VisualThemePreset {
        if let override = selectedVideoThemeId, let preset = VisualThemePreset.find(override) {
            return preset
        }
        if let pref = appModel?.preferences.defaultVideoThemeId, let preset = VisualThemePreset.find(pref) {
            return preset
        }
        if let rTheme = reportThemeId, let preset = VisualThemePreset.find(rTheme) {
            return preset
        }
        return VisualThemePreset.defaultTheme(for: reportStyle ?? activeStyle)
    }

    @inline(never)
    private func reportVideoThemeMeta(for current: ActionItem) -> (themeId: String?, style: ReportStyle?) {
        if let vid = appModel?.videoReport(for: current) {
            return (vid.videoThemeId, vid.videoStyle ?? vid.style)
        }
        return (nil, nil)
    }

    @inline(never)
    private func reportDocThemeMeta(for current: ActionItem) -> (themeId: String?, style: ReportStyle?) {
        if let wp = appModel?.whitePaperReport(for: current) {
            return (wp.googleDocThemeId, wp.style)
        }
        return (nil, nil)
    }

    @inline(never)
    private func resolvePickerSelectedThemeId(for target: StudioThemePickerTarget) -> String {
        let current = liveItem
        switch target {
        case .infographic:
            let meta = reportInfographicThemeMeta(for: current)
            return resolveInfographicTheme(reportThemeId: meta.themeId, reportStyle: meta.style).id
        case .slides:
            let meta = reportSlidesThemeMeta(for: current)
            return resolveSlidesTheme(reportThemeId: meta.themeId, reportStyle: meta.style).id
        case .video:
            let meta = reportVideoThemeMeta(for: current)
            return resolveVideoTheme(reportThemeId: meta.themeId, reportStyle: meta.style).id
        case .docs:
            let meta = reportDocThemeMeta(for: current)
            return resolveDocTheme(reportThemeId: meta.themeId, reportStyle: meta.style).id
        }
    }

    private struct InfographicLightboxPayload {
        let reportId: String
        let variants: [InfographicVariant]
        let fallbackDriveUrl: String?
    }

    @inline(never)
    private func briefInfographicLightboxPayload(for current: ActionItem) -> InfographicLightboxPayload? {
        guard let inf = appModel?.infographicReport(for: current) else { return nil }
        let variants = inf.resolvedInfographicVariants
        guard !variants.isEmpty else { return nil }
        return InfographicLightboxPayload(
            reportId: inf.id,
            variants: variants,
            fallbackDriveUrl: inf.infographicDriveUrl ?? current.infographicDriveUrl
        )
    }

    @inline(never)
    private func primaryInfographicLightboxPayload(for current: ActionItem) -> InfographicLightboxPayload? {
        guard let wp = appModel?.whitePaperReport(for: current) else { return nil }
        let variants = wp.resolvedInfographicVariants
        guard !variants.isEmpty else { return nil }
        return InfographicLightboxPayload(
            reportId: wp.id,
            variants: variants,
            fallbackDriveUrl: wp.infographicDriveUrl ?? current.infographicDriveUrl
        )
    }

    @inline(never)
    private func resolveInfographicLightboxPayload() -> InfographicLightboxPayload? {
        let current = liveItem
        if let payload = briefInfographicLightboxPayload(for: current) { return payload }
        return primaryInfographicLightboxPayload(for: current)
    }

    private func handleVisualThemeSelected(_ theme: VisualThemePreset, for target: StudioThemePickerTarget) {
        switch target {
        case .infographic(let renderImmediately):
            selectedInfographicThemeId = theme.id
            if renderImmediately {
                triggerInfographicBuild(
                    force: true,
                    visualThemeId: theme.id,
                    orientationOverride: chosenInfographicOrientation,
                    createNewVariant: true
                )
            }
        case .slides(let renderImmediately):
            selectedSlidesThemeId = theme.id
            if renderImmediately {
                triggerGoogleSlidesBuild(
                    force: true,
                    visualThemeId: theme.id,
                    createNewVariant: true
                )
            }
        case .video(let renderImmediately):
            selectedVideoThemeId = theme.id
            if renderImmediately {
                triggerVideoBuild(
                    force: true,
                    visualThemeId: theme.id,
                    createNewVariant: true
                )
            }
        case .docs:
            selectedDocThemeId = theme.id
        }
    }

    private var isWhitePaperCompleted: Bool {
        let current = liveItem
        if current.hasCompletedWhitePaper { return true }
        if let wp = appModel?.whitePaperReport(for: current) {
            return wp.status == .completed
        }
        return false
    }

    private var isWhitePaperRunning: Bool {
        if isStartingWhitePaper { return true }
        let current = liveItem
        if current.isWhitePaperGenerating { return true }
        if let wp = appModel?.whitePaperReport(for: current) {
            return wp.status.isInProgress
        }
        return false
    }

    private var displayTitle: String {
        let current = liveItem
        if let wp = appModel?.whitePaperReport(for: current),
           (wp.status == .completed || current.hasCompletedWhitePaper),
           !wp.title.isEmpty {
            return wp.title
        }
        return current.title
    }

    private var displaySummary: String? {
        let current = liveItem
        if let wp = appModel?.whitePaperReport(for: current),
           (wp.status == .completed || current.hasCompletedWhitePaper),
           !wp.abstract.isEmpty {
            return wp.abstract
        }
        return current.condensedAnswer
    }

    private var displaySources: [GroundingSource] {
        let current = liveItem
        if let wp = appModel?.whitePaperReport(for: current),
           (wp.status == .completed || current.hasCompletedWhitePaper),
           !wp.sources.isEmpty {
            return wp.sources
        }
        return current.sources ?? []
    }

    private func fallbackMarkdownBody(for current: ActionItem) -> String {
        let detailed = current.detailedAnswer?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !detailed.isEmpty { return detailed }
        return current.condensedAnswer ?? ""
    }

    private func resolveFullMarkdownBody(current: ActionItem, wp: WhitePaperReport) -> String {
        if wp.status == .completed || current.hasCompletedWhitePaper {
            let wpMd = wp.markdown.trimmingCharacters(in: .whitespacesAndNewlines)
            if !wpMd.isEmpty { return wpMd }
        }
        return fallbackMarkdownBody(for: current)
    }

    private var fullMarkdownBody: String {
        let current = liveItem
        if let wp = appModel?.whitePaperReport(for: current) {
            return resolveFullMarkdownBody(current: current, wp: wp)
        }
        return fallbackMarkdownBody(for: current)
    }

    private var sections: [MarkdownSectionSlice] {
        ResearchMarkdownHTMLConverter.splitSections(fullMarkdownBody)
    }

    private var jumpableSections: [MarkdownSectionSlice] {
        sections.filter { $0.heading != nil }
    }

    private var wordCount: Int {
        MarkdownExporter.wordCount(fullMarkdownBody)
    }

    private var readMinutes: Int {
        ResearchMarkdownHTMLConverter.estimatedReadMinutes(for: fullMarkdownBody)
    }

    @inline(never)
    private var exportableMarkdown: String {
        let current = liveItem
        let title: String
        let summary: String?
        let bodyMd: String
        let sources: [GroundingSource]
        if let wp = appModel?.whitePaperReport(for: current),
           (wp.status == .completed || current.hasCompletedWhitePaper) {
            title = wp.title.isEmpty ? current.title : wp.title
            summary = wp.abstract.isEmpty ? current.condensedAnswer : wp.abstract
            bodyMd = resolveFullMarkdownBody(current: current, wp: wp)
            sources = wp.sources.isEmpty ? (current.sources ?? []) : wp.sources
        } else {
            title = current.title
            summary = current.condensedAnswer
            bodyMd = fallbackMarkdownBody(for: current)
            sources = current.sources ?? []
        }
        return ResearchMarkdownHTMLConverter.formatResearchMarkdown(
            title: title,
            condensed: summary,
            detailed: bodyMd,
            sources: sources
        )
    }

    private struct PaneFlags {
        let isWhitePaperCompleted: Bool
        let isWhitePaperRunning: Bool
        let hasCompletedWhitePaper: Bool
        let hasCoverAsset: Bool
        let hasKeyMetrics: Bool
        let hasFigures: Bool
        let showStandaloneStudioCards: Bool
        let isAnyArtifactGenerating: Bool
        let hasSummary: Bool
        let hasSections: Bool
        let hasJumpableSections: Bool
        let showCompactJumpStrip: Bool
        let hasSources: Bool
    }

    @inline(never)
    private func resolvePaneFlags() -> PaneFlags {
        let current = liveItem
        let wpCompleted: Bool
        let wpRunning: Bool
        let hasCompletedWP: Bool
        let hasCover: Bool
        let hasMetrics: Bool
        let hasFigures: Bool
        let hasSummary: Bool
        let hasSources: Bool
        let bodyMd: String

        if let wp = appModel?.whitePaperReport(for: current) {
            wpCompleted = wp.status == .completed || current.hasCompletedWhitePaper
            wpRunning = isStartingWhitePaper || wp.status.isInProgress || current.isWhitePaperGenerating
            hasCompletedWP = wpCompleted
            hasCover = wpCompleted && (wp.coverAsset != nil)
            hasMetrics = wpCompleted && (wp.keyMetrics?.isEmpty == false)
            hasFigures = wpCompleted && !wp.figureAssets.isEmpty
            hasSummary = (wpCompleted && !wp.abstract.isEmpty) || (current.condensedAnswer?.isEmpty == false)
            hasSources = (wpCompleted && !wp.sources.isEmpty) || (current.sources?.isEmpty == false)
            bodyMd = resolveFullMarkdownBody(current: current, wp: wp)
        } else {
            wpCompleted = current.hasCompletedWhitePaper
            wpRunning = isStartingWhitePaper || current.isWhitePaperGenerating
            hasCompletedWP = false
            hasCover = false
            hasMetrics = false
            hasFigures = false
            hasSummary = current.condensedAnswer?.isEmpty == false
            hasSources = current.sources?.isEmpty == false
            bodyMd = fallbackMarkdownBody(for: current)
        }

        let splitSections = ResearchMarkdownHTMLConverter.splitSections(bodyMd)
        let hasSections = !splitSections.isEmpty
        let jumpCount = splitSections.reduce(0) { $0 + ($1.heading != nil ? 1 : 0) }
        let words = MarkdownExporter.wordCount(bodyMd)

        let showStandalone = hasCompletedWP
            ? false
            : computeShowStandaloneStudioCards(current: current, wpRunning: wpRunning, words: words)

        let isAnyGenerating: Bool
        if wpRunning || current.isBackgroundResearching {
            isAnyGenerating = true
        } else {
            let summary = resolveArtifactSummary(for: current)
            isAnyGenerating = summary.isGeneratingSlides
                || summary.isGeneratingSheet
                || summary.isGeneratingInfographic
                || summary.isGeneratingVideo
                || summary.isGeneratingParallaxStory
        }

        return PaneFlags(
            isWhitePaperCompleted: wpCompleted,
            isWhitePaperRunning: wpRunning,
            hasCompletedWhitePaper: hasCompletedWP,
            hasCoverAsset: hasCover,
            hasKeyMetrics: hasMetrics,
            hasFigures: hasFigures,
            showStandaloneStudioCards: showStandalone,
            isAnyArtifactGenerating: isAnyGenerating,
            hasSummary: hasSummary,
            hasSections: hasSections,
            hasJumpableSections: jumpCount > 0,
            showCompactJumpStrip: jumpCount >= 2 && words >= 250,
            hasSources: hasSources
        )
    }

    var body: some View {
        // Subscribe `body` directly to all live action + studio report progress changes
        // before entering `DuoSplitContainer`'s escaping closures.
        let _ = liveObservationFingerprint
        let isCompleted = isWhitePaperCompleted
        NavigationStack {
            ScrollViewReader { proxy in
                DuoSplitContainer(primaryRatio: 0.38, minSplitWidth: 640) {
                    primaryPane(proxy: proxy)
                } secondary: {
                    secondaryPane
                } compact: {
                    compactPane(proxy: proxy)
                }
            }
            .background(MeekerTheme.groupedBackground)
            .navigationTitle(isCompleted ? "White Paper" : "Research Brief")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarLeading) {
                    if isCompleted {
                        Menu {
                            if let wp = whitePaper {
                                Button {
                                    activeRefineTarget = .whitePaper(wp)
                                } label: {
                                    Label("Refine with Instructions...", systemImage: "sparkles")
                                }
                            }
                            Button {
                                guard !isWhitePaperRunning else { return }
                                triggerWhitePaperUpgrade()
                            } label: {
                                Label("Regenerate Full White Paper", systemImage: "arrow.clockwise")
                            }
                        } label: {
                            Image(systemName: "wand.and.stars")
                        }
                        .accessibilityLabel("Refine or regenerate white paper")
                    } else if let onRerunResearch {
                        Button {
                            guard !isRefreshing else { return }
                            isRefreshing = true
                            Task {
                                await onRerunResearch(selectedDepth)
                                isRefreshing = false
                            }
                        } label: {
                            if isRefreshing {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: "arrow.clockwise")
                            }
                        }
                        .accessibilityLabel("Re-run research with live Google Search")
                    }
                }

                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
            .task(id: hydrationTaskId) {
                let current = liveItem
                await appModel?.loadWhitePaperReport(for: current)
                let refreshed = liveItem
                let wp = appModel?.whitePaperReport(for: refreshed)
                appModel?.prefetchResearchAudio(for: refreshed, whitePaper: wp)
            }
            .quickLookPreview($previewPDFURL)
            .sheet(item: Binding(
                get: { shareFileURL.map { IdentifiableURL(url: $0) } },
                set: { if $0 == nil { shareFileURL = nil } }
            )) { wrapped in
                PDFActivityShareSheet(url: wrapped.url)
                    .presentationDetents([.medium, .large])
            }
            .sheet(isPresented: $showStyleChooser) {
                ReportStyleChooserSheet(selectedStyle: activeStyle) { chosen in
                    appModel?.updatePreferences { $0.reportStyle = chosen }
                    if styleChooserTriggersExport {
                        exportPDF(openQuickLook: pendingStyleExportQuickLook, styleOverride: chosen)
                    }
                }
                .presentationDetents([.medium, .large])
            }
            .sheet(item: $lightboxAsset) { asset in
                if let wp = whitePaper {
                    WhitePaperFigureLightboxSheet(
                        asset: asset,
                        payload: appModel?.whitePaperAssetPayload(reportId: wp.id, asset: asset),
                        onRegenerate: { direction in
                            await appModel?.regenerateWhitePaperAsset(reportId: wp.id, asset: asset, direction: direction)
                        }
                    )
                }
            }
            .fullScreenCover(isPresented: $showMultiVariantLightbox) {
                if let payload = resolveInfographicLightboxPayload() {
                    MultiVariantInfographicLightbox(
                        reportId: payload.reportId,
                        variants: payload.variants,
                        initialVariantId: activeInfographicVariantId,
                        fallbackDriveUrl: payload.fallbackDriveUrl,
                        accent: Self.infographicAccent,
                        onRenderAnotherStyle: {
                            activeThemePickerTarget = .infographic(renderImmediately: true)
                        },
                        onDeleteVariant: { variant in
                            await performDeleteInfographicVariant(reportId: payload.reportId, variant: variant)
                        }
                    )
                }
            }
            .fullScreenCover(item: $videoPlayerPresentation) { presentation in
                MeekerVideoPlayerSheet(presentation: presentation)
            }
            .fullScreenCover(item: $presentingParallaxStory) { variant in
                parallaxStoryPlayerCover(variant: variant)
            }
            .sheet(isPresented: $showParallaxThemePicker) {
                parallaxThemePickerSheet
            }
            .sheet(isPresented: $showAttachSourceSheet) {
                attachSourceSheetContent
            }
            .sheet(isPresented: $showRefineVideoSheet) {
                refineVideoSheetContent
            }
            .sheet(item: $activeThemePickerTarget) { target in
                VisualThemePickerSheet(
                    title: target.title,
                    subtitle: target.subtitle,
                    selectedThemeId: resolvePickerSelectedThemeId(for: target)
                ) { chosen in
                    handleVisualThemeSelected(chosen, for: target)
                }
            }
            .sheet(item: $activeSlideCritique) { ctx in
                SlideCritiqueResultSheet(
                    context: ctx,
                    onApplyFixes: { prompt in
                        try await executeStudioRefinement(target: .slides(ctx.report), instructions: prompt)
                    },
                    onCustomizeFixes: { prompt in
                        activeSlideCritique = nil
                        Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(260))
                            refineInitialInstructions = prompt
                            activeRefineTarget = .slides(ctx.report)
                        }
                    }
                )
                .presentationDetents([.medium, .large])
            }
            .sheet(item: $activeRefineTarget, onDismiss: {
                refineInitialInstructions = ""
                activeRefineInfographicVariantId = nil
            }) { target in
                StudioRefinementSheet(
                    target: target,
                    initialInstructions: refineInitialInstructions,
                    infographicOrientation: {
                        if case .infographic = target {
                            return Binding(
                                get: { chosenInfographicOrientation },
                                set: { selectedInfographicOrientationOverride = $0 }
                            )
                        }
                        return nil
                    }()
                ) { instructions in
                    try await executeStudioRefinement(target: target, instructions: instructions)
                }
                .presentationDetents([.medium, .large])
            }
            .onAppear {
                MeekerNotificationManager.shared.activeVisibleResearchItemId = item.id
                if selectedParallaxThemeId.isEmpty {
                    selectedParallaxThemeId = initialParallaxThemeId()
                }
            }
            .onDisappear {
                if MeekerNotificationManager.shared.activeVisibleResearchItemId == item.id {
                    MeekerNotificationManager.shared.activeVisibleResearchItemId = nil
                }
                if AudioBriefPlayer.shared.activeItemId == "research-\(item.id)" {
                    AudioBriefPlayer.shared.stop()
                }
            }
        }
    }

    // Left Pane — Report Desk, Visual Index & Table of Contents
    private func primaryPane(proxy: ScrollViewProxy) -> some View {
        let flags = resolvePaneFlags()
        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                _IsolatedSection { heroHeader }

                if flags.isWhitePaperRunning {
                    _IsolatedSection { whitePaperProgressCard }
                } else if !flags.isWhitePaperCompleted {
                    _IsolatedSection { upgradeToWhitePaperCard }
                }

                if onRerunResearch != nil && !flags.isWhitePaperRunning && !flags.isWhitePaperCompleted {
                    _IsolatedSection { depthModeStrip }
                }

                _IsolatedSection { exportActionBar }

                _IsolatedSection { attachedSourcesSection }

                if flags.hasCompletedWhitePaper {
                    _IsolatedSection { googleSlidesStudioCard(wp: resolvedSlidesReport(includePrimary: true)) }
                    _IsolatedSection { googleSheetsStudioCard(wp: resolvedSheetReport(includePrimary: true)) }
                    _IsolatedSection { infographicStudioCard(wp: resolvedInfographicReport(includePrimary: true)) }
                    _IsolatedSection { videoStudioSection }
                    _IsolatedSection { parallaxStoryStudioSection }
                    _IsolatedSection {
                        if let wp = whitePaper {
                            googleDocsCard(wp)
                        }
                    }
                    _IsolatedSection {
                        if let wp = whitePaper {
                            fullAudioStudioCard(wp)
                        }
                    }
                    _IsolatedSection {
                        if let wp = whitePaper {
                            shareableReaderCard(wp)
                        }
                    }
                } else if flags.showStandaloneStudioCards {
                    _IsolatedSection { googleSlidesStudioCard(wp: slidesReport) }
                    _IsolatedSection { googleSheetsStudioCard(wp: sheetReport) }
                    _IsolatedSection { infographicStudioCard(wp: liveInfographicReport) }
                    _IsolatedSection { videoStudioSection }
                    _IsolatedSection { parallaxStoryStudioSection }
                }

                if let exportError {
                    _IsolatedSection { exportErrorBanner(exportError) }
                }

                if flags.hasSummary {
                    _IsolatedSection {
                        if let condensed = displaySummary, !condensed.isEmpty {
                            executiveSummaryCard(condensed)
                        }
                    }
                }

                if flags.hasFigures {
                    _IsolatedSection {
                        if let wp = whitePaper, !wp.figureAssets.isEmpty, isWhitePaperCompleted {
                            duoFiguresGalleryCard(wp, proxy: proxy)
                        }
                    }
                }

                if flags.hasJumpableSections || flags.hasSources {
                    _IsolatedSection { duoContentsCard(proxy: proxy) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 16)
            .padding(.trailing, 8)
            .padding(.top, 8)
            .padding(.bottom, 28)
        }
    }

    // Right Pane — Illustrated Editorial Reader
    private var secondaryPane: some View {
        let flags = resolvePaneFlags()
        return ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if flags.hasCoverAsset {
                    _IsolatedSection {
                        if let wp = whitePaper {
                            whitePaperCoverBanner(wp)
                        }
                    }
                }

                if flags.hasKeyMetrics {
                    _IsolatedSection {
                        if let metrics = whitePaper?.keyMetrics, !metrics.isEmpty {
                            keyMetricsGrid(metrics)
                        }
                    }
                }

                if flags.hasSections {
                    _IsolatedSection { reportSectionsCard(padding: 22) }
                } else if flags.isAnyArtifactGenerating {
                    _IsolatedSection { duoGeneratingReaderPlaceholder }
                } else if !flags.hasSources {
                    _IsolatedSection {
                        ContentUnavailableView(
                            "Research Pending",
                            systemImage: "sparkles",
                            description: Text("Run research with Gemini & Google Search to populate this report.")
                        )
                        .frame(maxWidth: .infinity)
                        .padding(.top, 48)
                    }
                }

                if flags.hasSources {
                    _IsolatedSection { sourcesCard(displaySources) }
                        .id("sources-card")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 8)
            .padding(.trailing, 16)
            .padding(.top, 8)
            .padding(.bottom, 32)
        }
    }

    // Compact Single-Column Pane
    private func compactPane(proxy: ScrollViewProxy) -> some View {
        let flags = resolvePaneFlags()
        return ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                _IsolatedSection { heroHeader }

                if flags.hasCoverAsset {
                    _IsolatedSection {
                        if let wp = whitePaper {
                            whitePaperCoverBanner(wp)
                        }
                    }
                }

                if flags.hasKeyMetrics {
                    _IsolatedSection {
                        if let metrics = whitePaper?.keyMetrics, !metrics.isEmpty {
                            keyMetricsGrid(metrics)
                        }
                    }
                }

                if flags.isWhitePaperRunning {
                    _IsolatedSection { whitePaperProgressCard }
                } else if !flags.isWhitePaperCompleted {
                    _IsolatedSection { upgradeToWhitePaperCard }
                }

                if onRerunResearch != nil && !flags.isWhitePaperRunning && !flags.isWhitePaperCompleted {
                    _IsolatedSection { depthModeStrip }
                }

                _IsolatedSection { exportActionBar }

                _IsolatedSection { attachedSourcesSection }

                if flags.hasCompletedWhitePaper {
                    _IsolatedSection { googleSlidesStudioCard(wp: resolvedSlidesReport(includePrimary: true)) }
                    _IsolatedSection { googleSheetsStudioCard(wp: resolvedSheetReport(includePrimary: true)) }
                    _IsolatedSection { infographicStudioCard(wp: resolvedInfographicReport(includePrimary: true)) }
                    _IsolatedSection { videoStudioSection }
                    _IsolatedSection { parallaxStoryStudioSection }
                    _IsolatedSection {
                        if let wp = whitePaper {
                            googleDocsCard(wp)
                        }
                    }
                    _IsolatedSection {
                        if let wp = whitePaper {
                            fullAudioStudioCard(wp)
                        }
                    }
                    _IsolatedSection {
                        if let wp = whitePaper {
                            shareableReaderCard(wp)
                        }
                    }
                } else if flags.showStandaloneStudioCards {
                    _IsolatedSection { googleSlidesStudioCard(wp: slidesReport) }
                    _IsolatedSection { googleSheetsStudioCard(wp: sheetReport) }
                    _IsolatedSection { infographicStudioCard(wp: liveInfographicReport) }
                    _IsolatedSection { videoStudioSection }
                    _IsolatedSection { parallaxStoryStudioSection }
                }

                if flags.showCompactJumpStrip {
                    _IsolatedSection { contentsJumpStrip(proxy: proxy) }
                }

                if let exportError {
                    _IsolatedSection { exportErrorBanner(exportError) }
                }

                if flags.hasSummary {
                    _IsolatedSection {
                        if let condensed = displaySummary, !condensed.isEmpty {
                            executiveSummaryCard(condensed)
                        }
                    }
                }

                if flags.hasSections {
                    _IsolatedSection { reportSectionsCard(padding: 18) }
                }

                if flags.hasSources {
                    _IsolatedSection { sourcesCard(displaySources) }
                        .id("sources-card")
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 32)
        }
    }

    @inline(never)
    private func resolveReportSectionsData() -> (wpId: String?, wpAssets: [WhitePaperAsset], sections: [MarkdownSectionSlice]) {
        let current = liveItem
        if let wp = appModel?.whitePaperReport(for: current) {
            let completed = wp.status == .completed || current.hasCompletedWhitePaper
            let wpAssets = completed ? wp.assets : []
            let sectionList = ResearchMarkdownHTMLConverter.splitSections(resolveFullMarkdownBody(current: current, wp: wp))
            return (wp.id, wpAssets, sectionList)
        }
        let sectionList = ResearchMarkdownHTMLConverter.splitSections(fallbackMarkdownBody(for: current))
        return (nil, [], sectionList)
    }

    private func reportSectionsCard(padding: CGFloat) -> some View {
        let data = resolveReportSectionsData()
        let wpAssets = data.wpAssets
        let wpId = data.wpId
        return VStack(alignment: .leading, spacing: 14) {
            ForEach(data.sections) { slice in
                let blocks = ResearchMarkdownHTMLConverter.splitSectionContentBlocks(
                    slice.markdown,
                    assets: wpAssets,
                    sectionId: slice.id
                )
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(blocks) { block in
                        switch block {
                        case let .markdown(_, text):
                            Markdown(text)
                                .markdownTheme(.meekerEditorial)
                                .textSelection(.enabled)
                        case let .figure(_, asset, captionOverride):
                            if let wpId {
                                let key = "\(wpId)::\(asset.id)"
                                WhitePaperFigureView(
                                    asset: asset,
                                    payload: appModel?.whitePaperAssetPayload(reportId: wpId, asset: asset),
                                    captionOverride: captionOverride,
                                    isLoading: appModel?.whitePaperLoadingAssetKeys.contains(key) == true
                                ) {
                                    MeekerHaptics.lightTap()
                                    lightboxAsset = asset
                                }
                                .id("fig-\(asset.id)")
                            }
                        }
                    }
                }
                .id(slice.id)
            }
        }
        .padding(padding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    @ViewBuilder
    private func whitePaperCoverBanner(_ wp: WhitePaperReport) -> some View {
        if let cover = wp.coverAsset {
            let payload = appModel?.whitePaperAssetPayload(reportId: wp.id, asset: cover)
            if let payload, let img = UIImage(data: payload.data) {
                Button {
                    MeekerHaptics.lightTap()
                    lightboxAsset = cover
                } label: {
                    Image(uiImage: img)
                        .resizable()
                        .scaledToFill()
                        .frame(maxWidth: .infinity)
                        .frame(height: 195)
                        .clipped()
                        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                        .overlay(alignment: .bottomTrailing) {
                            Label("Cover Art · Nano Banana", systemImage: "sparkles")
                                .font(.system(size: 10, weight: .bold))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .background(.ultraThinMaterial, in: Capsule())
                                .foregroundStyle(.white)
                                .padding(10)
                        }
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func keyMetricsGrid(_ metrics: [WhitePaperMetric]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 10)], spacing: 10) {
            ForEach(metrics.prefix(4)) { metric in
                VStack(alignment: .leading, spacing: 4) {
                    Text(metric.value)
                        .font(.title3.weight(.bold))
                        .foregroundStyle(MeekerTheme.amber)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                    Text(metric.label)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                    if let note = metric.note, !note.isEmpty {
                        Text(note)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(MeekerTheme.amber.opacity(0.22), lineWidth: 1)
                )
            }
        }
    }

    private var upgradeToWhitePaperCard: some View {
        let style = activeStyle
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                ReportStyleThumbnail(style: style, isSelected: true, size: CGSize(width: 44, height: 58))

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Label("WHITE PAPER STUDIO", systemImage: "sparkles")
                            .font(.system(size: 10, weight: .bold))
                            .tracking(0.8)
                            .foregroundStyle(MeekerTheme.amber)
                        Spacer()
                        Text(style.shortName)
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(MeekerTheme.amber.opacity(0.14), in: Capsule())
                            .foregroundStyle(MeekerTheme.amber)
                    }

                    Text("Upgrade to Full White Paper")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.primary)

                    Text("Multi-source deep research, exact SVG charts, Nano Banana diagrams & infographics, publication PDF, and Markdown + Assets bundle.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            _IsolatedSection { editorialVoicePickerRow }

            HStack(spacing: 8) {
                Button {
                    triggerWhitePaperUpgrade()
                } label: {
                    Label("Write White Paper", systemImage: "book.pages.fill")
                        .font(.caption.weight(.bold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(MeekerTheme.heroGradient, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)

                Button {
                    styleChooserTriggersExport = false
                    showStyleChooser = true
                } label: {
                    Label("Style", systemImage: "paintbrush.pointed.fill")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .foregroundStyle(.primary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(MeekerTheme.amber.opacity(0.32), lineWidth: 1.2)
        )
    }

    private var editorialVoicePickerRow: some View {
        let selectedVoice = chosenEditorialVoice
        return Menu {
            ForEach(EditorialVoice.allCases) { voice in
                Button {
                    MeekerHaptics.lightTap()
                    selectedEditorialVoiceOverride = voice
                } label: {
                    Label {
                        Text(voice.displayName)
                        Text(voice.tagline)
                    } icon: {
                        Image(systemName: voice == selectedVoice ? "checkmark" : voice.iconName)
                    }
                }
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: selectedVoice.iconName)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(MeekerTheme.amber)
                    .frame(width: 24, height: 24)
                    .background(MeekerTheme.amber.opacity(0.14), in: RoundedRectangle(cornerRadius: 7, style: .continuous))

                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 4) {
                        Text("Editorial Voice:")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                        Text(selectedVoice.displayName)
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                    }
                    Text(selectedVoice.tagline)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(MeekerTheme.amber)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .stroke(MeekerTheme.amber.opacity(0.22), lineWidth: 1)
            )
        }
        .accessibilityLabel("Choose White Paper editorial voice")
    }

    @inline(never)
    private func resolveWhitePaperProgressState() -> (pct: Int, stage: String, status: WhitePaperJobStatus) {
        let current = liveItem
        if let wp = appModel?.whitePaperReport(for: current) {
            let pct = max(5, min(99, wp.progressPercent ?? current.whitePaperProgress ?? 8))
            let stage = wp.stageLabel ?? current.whitePaperStage ?? "Initializing White Paper Studio..."
            return (pct, stage, wp.status)
        }
        let pct = max(5, min(99, current.whitePaperProgress ?? 8))
        let stage = current.whitePaperStage ?? "Initializing White Paper Studio..."
        let status = current.whitePaperStatus ?? .queued
        return (pct, stage, status)
    }

    private var whitePaperProgressCard: some View {
        let state = resolveWhitePaperProgressState()
        let stages: [(String, WhitePaperJobStatus)] = [
            ("Plan", .planning),
            ("Research", .researching),
            ("Write", .writing),
            ("Visuals", .illustrating),
            ("Package", .packaging),
        ]

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                ProgressView()
                    .controlSize(.small)
                    .tint(MeekerTheme.amber)
                Text("Writing Publication White Paper")
                    .font(.subheadline.weight(.bold))
                Spacer()
                Text("\(state.pct)%")
                    .font(.caption.monospacedDigit().weight(.bold))
                    .foregroundStyle(MeekerTheme.amber)
            }

            ProgressView(value: Double(state.pct), total: 100)
                .tint(MeekerTheme.amber)

            Text(state.stage)
                .font(.caption.weight(.medium))
                .foregroundStyle(.primary)

            HStack(spacing: 6) {
                ForEach(stages, id: \.0) { label, st in
                    let active = state.status == st
                    Text(label)
                        .font(.system(size: 10, weight: active ? .bold : .medium))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(active ? MeekerTheme.amber : Color.primary.opacity(0.06), in: Capsule())
                        .foregroundStyle(active ? .white : .secondary)
                }
            }

            Text("Generating in the cloud (~90–150s). You can close this sheet and keep using Meeker while it finishes.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MeekerTheme.amber.opacity(0.09), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(MeekerTheme.amber.opacity(0.32), lineWidth: 1)
        )
    }

    private func duoFiguresGalleryCard(_ wp: WhitePaperReport, proxy: ScrollViewProxy) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("VISUAL EXHIBITS", systemImage: "photo.stack.fill")
                    .font(.system(size: 10, weight: .bold))
                    .tracking(1.0)
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(wp.figureAssets.count)")
                    .font(.caption2.monospacedDigit().weight(.bold))
                    .foregroundStyle(.tertiary)
            }

            ForEach(wp.figureAssets) { fig in
                Button {
                    MeekerHaptics.lightTap()
                    withAnimation(reduceMotion ? nil : .snappy) {
                        proxy.scrollTo("fig-\(fig.id)", anchor: .top)
                    }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: fig.kind.iconName)
                            .font(.caption.weight(.bold))
                            .foregroundStyle(MeekerTheme.amber)
                            .frame(width: 24, height: 24)
                            .background(MeekerTheme.amber.opacity(0.14), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        VStack(alignment: .leading, spacing: 1) {
                            Text(fig.figureNumber.map { "Figure \($0) · \(fig.kind.displayName)" } ?? fig.kind.displayName)
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(MeekerTheme.amber)
                            Text(fig.title)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(8)
                    .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func triggerWhitePaperUpgrade() {
        guard !isWhitePaperRunning else { return }
        isStartingWhitePaper = true
        exportError = nil
        let targetItem = liveItem
        let voice = chosenEditorialVoice
        let style = activeStyle
        Task {
            await appModel?.upgradeToWhitePaper(targetItem, style: style, editorialVoice: voice)
            isStartingWhitePaper = false
        }
    }

    private struct HeroHeaderModel {
        let isCompleted: Bool
        let styleBadge: String
        let sourcesCount: Int
        let titleText: String
        let subtitleText: String?
        let listenId: String
        let listenScript: String
        let metaLine: String
        let editorialVoice: EditorialVoice?
        let citationCoverage: Double?
        let qualityScore: Int?
    }

    @inline(never)
    private func makeListenScript(for current: ActionItem, wp: WhitePaperReport) -> String {
        AudioBriefPlayer.researchScript(for: current, whitePaper: wp)
    }

    @inline(never)
    private func makeFallbackListenScript(for current: ActionItem) -> String {
        AudioBriefPlayer.researchScript(for: current, whitePaper: nil)
    }

    @inline(never)
    private func buildHeroHeaderModel() -> HeroHeaderModel {
        let current = liveItem
        let isCompleted: Bool
        let sourcesCount: Int
        let titleText: String
        let subtitleText: String?
        let bodyMd: String
        let figSummary: String
        let listenScript: String
        let editorialVoice: EditorialVoice?
        let citationCoverage: Double?
        let qualityScore: Int?

        if let wp = appModel?.whitePaperReport(for: current) {
            let completed = wp.status == .completed || current.hasCompletedWhitePaper
            isCompleted = completed
            if completed {
                sourcesCount = wp.sources.isEmpty ? (current.sources?.count ?? 0) : wp.sources.count
                titleText = wp.title.isEmpty ? current.title : wp.title
                subtitleText = (wp.subtitle?.isEmpty == false) ? wp.subtitle : nil
                figSummary = " · \(wp.figureAssets.count) visuals"
                listenScript = makeListenScript(for: current, wp: wp)
                editorialVoice = wp.editorialVoice
                citationCoverage = wp.citationCoverage
                qualityScore = wp.qualityScore
            } else {
                sourcesCount = current.sources?.count ?? 0
                titleText = current.title
                subtitleText = nil
                figSummary = ""
                listenScript = makeFallbackListenScript(for: current)
                editorialVoice = nil
                citationCoverage = nil
                qualityScore = nil
            }
            bodyMd = resolveFullMarkdownBody(current: current, wp: wp)
        } else {
            isCompleted = current.hasCompletedWhitePaper
            sourcesCount = current.sources?.count ?? 0
            titleText = current.title
            subtitleText = nil
            bodyMd = fallbackMarkdownBody(for: current)
            figSummary = isCompleted ? " · \(current.whitePaperFigureCount ?? 0) visuals" : ""
            listenScript = makeFallbackListenScript(for: current)
            editorialVoice = nil
            citationCoverage = nil
            qualityScore = nil
        }

        let words = MarkdownExporter.wordCount(bodyMd)
        let minutes = ResearchMarkdownHTMLConverter.estimatedReadMinutes(for: bodyMd)
        let metaLine = "Grounded with Gemini & Google Search · \(String(current.updatedAt.prefix(10))) · \(minutes) min read (\(words) words)\(figSummary)"
        return HeroHeaderModel(
            isCompleted: isCompleted,
            styleBadge: activeStyle.badgeLabel,
            sourcesCount: sourcesCount,
            titleText: titleText,
            subtitleText: subtitleText,
            listenId: "research-\(current.id)",
            listenScript: listenScript,
            metaLine: metaLine,
            editorialVoice: editorialVoice,
            citationCoverage: citationCoverage,
            qualityScore: qualityScore
        )
    }

    private var heroHeader: some View {
        let meta = buildHeroHeaderModel()
        return VStack(alignment: .leading, spacing: 10) {
            _IsolatedSection {
                heroTopBar(
                    isCompleted: meta.isCompleted,
                    styleBadge: meta.styleBadge,
                    sourcesCount: meta.sourcesCount,
                    listenId: meta.listenId,
                    listenScript: meta.listenScript
                )
            }

            Text(meta.titleText)
                .font(.title2.weight(.bold))
                .foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)

            if let subtitle = meta.subtitleText {
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.86))
                    .fixedSize(horizontal: false, vertical: true)
            }

            if meta.isCompleted {
                _IsolatedSection {
                    whitePaperQualityBadges(
                        voice: meta.editorialVoice,
                        coverage: meta.citationCoverage,
                        score: meta.qualityScore
                    )
                }
            }

            Text(meta.metaLine)
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.76))
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MeekerTheme.heroGradient, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    @inline(never)
    private func heroTopBar(
        isCompleted: Bool,
        styleBadge: String,
        sourcesCount: Int,
        listenId: String,
        listenScript: String
    ) -> some View {
        let audioPlayer = AudioBriefPlayer.shared
        let isSpeaking = audioPlayer.isActive(id: listenId)
        let _ = audioPlayer.cacheGeneration
        let activeVoice = appModel?.preferences.voiceName ?? SharedStore.shared.load().preferences.voiceName
        let isAudioReady = audioPlayer.isAudioCached(script: listenScript, style: "research", voiceName: activeVoice)

        return HStack {
            Label(
                isCompleted ? "WHITE PAPER · \(styleBadge)" : "RESEARCH BRIEF",
                systemImage: isCompleted ? "book.pages.fill" : "sparkles"
            )
            .font(.caption2.weight(.bold))
            .tracking(1.0)
            .foregroundStyle(MeekerTheme.warmGold)
            .lineLimit(1)
            .minimumScaleFactor(0.75)

            Spacer()

            if sourcesCount > 0 {
                Text("\(sourcesCount) src")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(.white.opacity(0.14), in: Capsule())
                    .foregroundStyle(.white)
            }

            Button {
                MeekerHaptics.lightTap()
                let settings = appModel?.cloudSettings ?? SharedStore.shared.load().cloudSettings
                let modelRef = appModel
                audioPlayer.togglePlay(
                    id: listenId,
                    script: listenScript,
                    style: "research",
                    voiceName: activeVoice
                ) { text, voiceName, style in
                    if let modelRef {
                        return try await modelRef.synthesizeResearchSpeech(text: text, voiceName: voiceName, style: style)
                    }
                    let client = MeekerAPIClient(settings: settings)
                    return try await client.synthesizeSpeech(text: text, voiceName: voiceName, style: style)
                }
            } label: {
                HStack(spacing: 4) {
                    if isSpeaking && audioPlayer.isLoading {
                        ProgressView()
                            .controlSize(.mini)
                            .tint(.white)
                    } else {
                        Image(systemName: isSpeaking ? "stop.fill" : (isAudioReady ? "play.fill" : "speaker.wave.2.fill"))
                            .font(.caption2.weight(.bold))
                    }
                    Text(isSpeaking ? "Stop" : "Listen")
                        .font(.caption2.weight(.bold))
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(isSpeaking ? MeekerTheme.amber : .white.opacity(0.16), in: Capsule())
                .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isSpeaking ? "Stop reading research brief" : "Listen to executive audio summary")
        }
    }

    @ViewBuilder
    private func whitePaperQualityBadges(
        voice: EditorialVoice?,
        coverage: Double?,
        score: Int?
    ) -> some View {
        if voice != nil || coverage != nil || score != nil {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    if let voice {
                        heroMetaBadge(
                            voice.shortName,
                            systemImage: voice.iconName,
                            tint: MeekerTheme.warmGold
                        )
                    }
                    if let cov = coverage {
                        let pct = max(0, min(100, Int((cov <= 1.0 ? cov * 100.0 : cov).rounded())))
                        heroMetaBadge(
                            "\(pct)% cited",
                            systemImage: "checkmark.seal.fill",
                            tint: pct >= 70 ? Color(red: 0.44, green: 0.88, blue: 0.68) : MeekerTheme.warmGold
                        )
                    }
                    if let score {
                        heroMetaBadge(
                            "Quality \(score)/100",
                            systemImage: "star.fill",
                            tint: .white
                        )
                    }
                }
            }
        }
    }

    private func heroMetaBadge(_ text: String, systemImage: String, tint: Color) -> some View {
        HStack(spacing: 4) {
            Image(systemName: systemImage)
                .font(.system(size: 9.5, weight: .bold))
            Text(text)
                .font(.system(size: 10.5, weight: .semibold))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(.white.opacity(0.13), in: Capsule())
        .overlay(
            Capsule().stroke(tint.opacity(0.35), lineWidth: 0.8)
        )
        .foregroundStyle(tint)
    }

    private func exportErrorBanner(_ message: String) -> some View {
        Label(message, systemImage: "exclamationmark.triangle.fill")
            .font(.caption.weight(.medium))
            .foregroundStyle(MeekerTheme.coral)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(MeekerTheme.coral.opacity(0.1), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    @inline(never)
    private func resolveJumpAndSourceMeta() -> (jumpSections: [MarkdownSectionSlice], sourcesCount: Int) {
        let current = liveItem
        let sourcesCount: Int
        let bodyMd: String
        if let wp = appModel?.whitePaperReport(for: current) {
            let completed = wp.status == .completed || current.hasCompletedWhitePaper
            sourcesCount = (completed && !wp.sources.isEmpty) ? wp.sources.count : (current.sources?.count ?? 0)
            bodyMd = resolveFullMarkdownBody(current: current, wp: wp)
        } else {
            sourcesCount = current.sources?.count ?? 0
            bodyMd = fallbackMarkdownBody(for: current)
        }
        let jump = ResearchMarkdownHTMLConverter.splitSections(bodyMd).filter { $0.heading != nil }
        return (jump, sourcesCount)
    }

    private func duoContentsCard(proxy: ScrollViewProxy) -> some View {
        let meta = resolveJumpAndSourceMeta()
        let jumpSections = meta.jumpSections
        let sourcesCount = meta.sourcesCount
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("TABLE OF CONTENTS", systemImage: "list.bullet.indent")
                    .font(.system(size: 10, weight: .bold))
                    .tracking(1.0)
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(jumpSections.count + (sourcesCount > 0 ? 1 : 0))")
                    .font(.caption2.monospacedDigit().weight(.bold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 2)

            VStack(spacing: 6) {
                ForEach(Array(jumpSections.enumerated()), id: \.element.id) { idx, slice in
                    if let heading = slice.heading {
                        Button {
                            MeekerHaptics.lightTap()
                            withAnimation(reduceMotion ? nil : .snappy) {
                                proxy.scrollTo(slice.id, anchor: .top)
                            }
                        } label: {
                            HStack(spacing: 10) {
                                Text("\(idx + 1)")
                                    .font(.caption2.monospacedDigit().weight(.bold))
                                    .foregroundStyle(MeekerTheme.amber)
                                    .frame(width: 20, height: 20)
                                    .background(MeekerTheme.amber.opacity(0.13), in: Circle())
                                Text(heading)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                                Spacer(minLength: 4)
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                            .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Jump to section \(heading)")
                    }
                }

                if sourcesCount > 0 {
                    Button {
                        MeekerHaptics.lightTap()
                        withAnimation(reduceMotion ? nil : .snappy) {
                            proxy.scrollTo("sources-card", anchor: .top)
                        }
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "safari.fill")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(MeekerTheme.amber)
                                .frame(width: 20, height: 20)
                                .background(MeekerTheme.amber.opacity(0.16), in: Circle())
                            Text("Grounded Sources (\(sourcesCount))")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(MeekerTheme.amber)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(MeekerTheme.amber.opacity(0.75))
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(MeekerTheme.amber.opacity(0.10), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                        .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Jump to Grounded Sources, \(sourcesCount) source\(sourcesCount == 1 ? "" : "s")")
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func contentsJumpStrip(proxy: ScrollViewProxy) -> some View {
        let meta = resolveJumpAndSourceMeta()
        return VStack(alignment: .leading, spacing: 6) {
            Text("Jump to Section")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(meta.jumpSections) { slice in
                        if let heading = slice.heading {
                            Button {
                                MeekerHaptics.lightTap()
                                withAnimation(.snappy) {
                                    proxy.scrollTo(slice.id, anchor: .top)
                                }
                            } label: {
                                Text(heading)
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(MeekerTheme.cardBackground, in: Capsule())
                                    .foregroundStyle(.primary)
                                    .overlay(
                                        Capsule().stroke(Color.primary.opacity(0.08), lineWidth: 1)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    if meta.sourcesCount > 0 {
                        Button {
                            MeekerHaptics.lightTap()
                            withAnimation(.snappy) {
                                proxy.scrollTo("sources-card", anchor: .top)
                            }
                        } label: {
                            Label("Sources (\(meta.sourcesCount))", systemImage: "safari")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(MeekerTheme.amber.opacity(0.14), in: Capsule())
                                .foregroundStyle(MeekerTheme.amber)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private var depthModeStrip: some View {
        HStack(spacing: 8) {
            ForEach(ResearchDepth.allCases) { depth in
                let isSelected = selectedDepth == depth
                let isRunningThis = isRefreshing && isSelected
                Button {
                    guard !isRefreshing else { return }
                    MeekerHaptics.lightTap()
                    selectedDepth = depth
                    if let onRerunResearch {
                        isRefreshing = true
                        Task {
                            await onRerunResearch(depth)
                            isRefreshing = false
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        if isRunningThis {
                            ProgressView()
                                .controlSize(.mini)
                                .tint(MeekerTheme.amber)
                        } else {
                            Image(systemName: depth.iconName)
                        }
                        Text(isRunningThis ? "Running..." : depth.displayName)
                    }
                        .font(.caption2.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(isSelected ? MeekerTheme.amber.opacity(0.18) : MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                        .foregroundStyle(isSelected ? MeekerTheme.amber : .secondary)
                        .overlay(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .stroke(isSelected ? MeekerTheme.amber.opacity(0.45) : Color.clear, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
                .disabled(isRefreshing)
            }
        }
    }

    @inline(never)
    private func resolveExportActionState() -> (isCompleted: Bool, hasCompletedWP: Bool) {
        let current = liveItem
        if let wp = appModel?.whitePaperReport(for: current) {
            let completed = wp.status == .completed || current.hasCompletedWhitePaper
            return (completed, completed)
        }
        return (current.hasCompletedWhitePaper, false)
    }

    private var exportActionBar: some View {
        let style = activeStyle
        let exportState = resolveExportActionState()
        let isCompleted = exportState.isCompleted
        let hasCompletedWP = exportState.hasCompletedWP
        return HStack(spacing: 10) {
            Menu {
                Button {
                    exportPDF(openQuickLook: true)
                } label: {
                    Label("Preview PDF (\(style.shortName))", systemImage: "doc.text.magnifyingglass")
                }
                Button {
                    exportPDF(openQuickLook: false)
                } label: {
                    Label("Share / Save PDF", systemImage: "square.and.arrow.up")
                }
                Divider()
                Button {
                    styleChooserTriggersExport = true
                    pendingStyleExportQuickLook = true
                    showStyleChooser = true
                } label: {
                    Label("Choose Publication Style...", systemImage: "paintbrush.pointed")
                }
            } label: {
                Label(isExportingPDF ? "Typesetting PDF..." : "Export PDF", systemImage: "arrow.down.doc.fill")
                    .font(.caption.weight(.bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .background(MeekerTheme.amber, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                    .foregroundStyle(.white)
            }
            .disabled(isExportingPDF)
            .accessibilityLabel("Export or preview research report PDF")

            Menu {
                if hasCompletedWP {
                    Button {
                        if let wp = whitePaper {
                            let docTheme = resolveDocTheme(reportThemeId: wp.googleDocThemeId, reportStyle: wp.style)
                            exportToGoogleDocs(reportId: wp.id, visualThemeId: docTheme.id)
                        }
                    } label: {
                        Label("Save as Google Doc (with Visuals)", systemImage: "doc.badge.arrow.up")
                    }
                    Button {
                        if let wp = whitePaper {
                            downloadBundleZip(wp)
                        }
                    } label: {
                        Label("Markdown + Assets Bundle (.zip)", systemImage: "doc.zipper")
                    }
                    Divider()
                }

                Button {
                    MeekerHaptics.lightTap()
                    UIPasteboard.general.string = exportableMarkdown
                    copiedBanner = true
                    Task {
                        try? await Task.sleep(for: .seconds(2))
                        copiedBanner = false
                    }
                } label: {
                    Label("Copy Full Markdown", systemImage: "doc.on.doc")
                }

                ShareLink(item: exportableMarkdown) {
                    Label("Share Markdown", systemImage: "square.and.arrow.up")
                }
            } label: {
                Label(
                    isDownloadingBundle ? "Bundling..." : (copiedBanner ? "Copied MD" : (isCompleted ? "MD + Assets" : "Markdown")),
                    systemImage: isDownloadingBundle ? "arrow.down.circle" : (copiedBanner ? "checkmark" : (isCompleted ? "doc.zipper" : "doc.text"))
                )
                    .font(.caption.weight(.bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)
                    .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                    .foregroundStyle(copiedBanner ? MeekerTheme.sage : .primary)
            }
            .disabled(isDownloadingBundle)
            .accessibilityLabel("Export Markdown and visual assets")
        }
    }

    private func executiveSummaryCard(_ summary: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("Executive Summary", systemImage: "text.quote")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(MeekerTheme.amber)
                Spacer()
                Button {
                    MeekerHaptics.lightTap()
                    UIPasteboard.general.string = summary
                    copiedSummary = true
                    Task {
                        try? await Task.sleep(for: .seconds(2))
                        copiedSummary = false
                    }
                } label: {
                    Label(copiedSummary ? "Copied" : "Copy", systemImage: copiedSummary ? "checkmark" : "doc.on.doc")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(copiedSummary ? MeekerTheme.sage : MeekerTheme.amber)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Copy executive summary")
            }
            Markdown(summary)
                .markdownTheme(.meekerCompact)
                .textSelection(.enabled)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MeekerTheme.amber.opacity(0.09), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(MeekerTheme.amber.opacity(0.28), lineWidth: 1)
        )
    }

    private func sourcesCard(_ sources: [GroundingSource]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Grounded Sources (\(sources.count))", systemImage: "safari.fill")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    MeekerHaptics.lightTap()
                    let citations = sources.enumerated().map { idx, s in "\(idx + 1). [\(s.title)](\(s.uri))" }.joined(separator: "\n")
                    UIPasteboard.general.string = citations
                    copiedSources = true
                    Task {
                        try? await Task.sleep(for: .seconds(2))
                        copiedSources = false
                    }
                } label: {
                    Label(copiedSources ? "Copied" : "Copy All", systemImage: copiedSources ? "checkmark" : "doc.on.doc")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(copiedSources ? MeekerTheme.sage : MeekerTheme.amber)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Copy all grounded sources")
            }

            ForEach(Array(sources.enumerated()), id: \.element.id) { idx, src in
                if let url = URL(string: src.uri) {
                    Link(destination: url) {
                        HStack(spacing: 10) {
                            Text("\(idx + 1)")
                                .font(.caption2.monospacedDigit().weight(.bold))
                                .foregroundStyle(MeekerTheme.amber)
                                .frame(width: 22, height: 22)
                                .background(MeekerTheme.amber.opacity(0.14), in: Circle())

                            VStack(alignment: .leading, spacing: 2) {
                                Text(src.title.isEmpty ? src.uri : src.title)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                                if let host = url.host, !host.lowercased().contains("vertexaisearch.cloud.google.com") {
                                    Text(host.hasPrefix("www.") ? String(host.dropFirst(4)) : host)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }

                            Spacer()

                            Image(systemName: "arrow.up.right")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(MeekerTheme.amber)
                        }
                        .padding(10)
                        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func exportPDF(openQuickLook: Bool, styleOverride: ReportStyle? = nil) {
        exportError = nil
        isExportingPDF = true
        let chosenStyle = styleOverride ?? activeStyle
        Task {
            defer { isExportingPDF = false }
            do {
                let current = liveItem
                let resolvedWP = await appModel?.ensureWhitePaperHydratedForExport(for: current)
                appModel?.prefetchResearchAudio(for: current, whitePaper: resolvedWP)

                let url: URL
                if let wp = resolvedWP {
                    let assets = appModel?.cachedAssetMap(for: wp) ?? [:]
                    url = try await ResearchPDFExporter.exportWhitePaperPDF(
                        report: wp,
                        assetsByFileName: assets,
                        style: chosenStyle
                    )
                } else {
                    url = try ResearchPDFExporter.exportPDF(for: current, style: chosenStyle)
                }
                MeekerHaptics.actionApproved()
                if openQuickLook {
                    previewPDFURL = url
                } else {
                    shareFileURL = url
                }
            } catch {
                MeekerHaptics.warning()
                exportError = error.localizedDescription
            }
        }
    }

    private func downloadBundleZip(_ wp: WhitePaperReport) {
        exportError = nil
        isDownloadingBundle = true
        let chosenStyle = activeStyle
        Task {
            defer { isDownloadingBundle = false }
            do {
                guard let appModel else { throw ResearchPDFExporter.ExportError.renderFailed }
                let url = try await appModel.downloadWhitePaperBundleZip(report: wp, style: chosenStyle)
                MeekerHaptics.actionApproved()
                shareFileURL = url
            } catch {
                MeekerHaptics.warning()
                exportError = "Could not build asset bundle: \(error.localizedDescription)"
            }
        }
    }

    private struct GeneratingPlaceholderModel {
        let accent: Color
        let title: String
        let pct: Int?
        let stage: String
    }

    @inline(never)
    private func resolveWhitePaperPlaceholder(for current: ActionItem) -> GeneratingPlaceholderModel? {
        if let wp = appModel?.whitePaperReport(for: current) {
            let running = isStartingWhitePaper || wp.status.isInProgress || current.isWhitePaperGenerating
            guard running else { return nil }
            return GeneratingPlaceholderModel(
                accent: MeekerTheme.amber,
                title: "Writing Publication White Paper",
                pct: wp.progressPercent ?? current.whitePaperProgress,
                stage: wp.stageLabel ?? current.whitePaperStage ?? "Authoring sections, charts & citations..."
            )
        }
        guard isStartingWhitePaper || current.isWhitePaperGenerating else { return nil }
        return GeneratingPlaceholderModel(
            accent: MeekerTheme.amber,
            title: "Writing Publication White Paper",
            pct: current.whitePaperProgress,
            stage: current.whitePaperStage ?? "Authoring sections, charts & citations..."
        )
    }

    @inline(never)
    private func resolveSlidesPlaceholder(for current: ActionItem) -> GeneratingPlaceholderModel {
        if let sl = appModel?.googleSlidesReport(for: current) {
            let status = sl.googleSlidesStatus ?? current.googleSlidesStatus ?? .queued
            return GeneratingPlaceholderModel(
                accent: MeekerTheme.slidesGold,
                title: "Building Google Slides Deck",
                pct: sl.googleSlidesProgress ?? current.googleSlidesProgress,
                stage: sl.googleSlidesStage ?? Self.fallbackSlidesStage(for: status)
            )
        }
        let status = current.googleSlidesStatus ?? .queued
        return GeneratingPlaceholderModel(
            accent: MeekerTheme.slidesGold,
            title: "Building Google Slides Deck",
            pct: current.googleSlidesProgress,
            stage: Self.fallbackSlidesStage(for: status)
        )
    }

    @inline(never)
    private func resolveSheetPlaceholder(for current: ActionItem) -> GeneratingPlaceholderModel {
        if let sh = appModel?.googleSheetReport(for: current) {
            let status = sh.googleSheetStatus ?? current.googleSheetStatus ?? .queued
            return GeneratingPlaceholderModel(
                accent: MeekerTheme.sheetsGreen,
                title: "Building Google Sheet Workbook",
                pct: sh.googleSheetProgress ?? current.googleSheetProgress,
                stage: sh.googleSheetStage ?? Self.fallbackSheetStage(for: status)
            )
        }
        let status = current.googleSheetStatus ?? .queued
        return GeneratingPlaceholderModel(
            accent: MeekerTheme.sheetsGreen,
            title: "Building Google Sheet Workbook",
            pct: current.googleSheetProgress,
            stage: Self.fallbackSheetStage(for: status)
        )
    }

    @inline(never)
    private func resolveInfographicPlaceholder(for current: ActionItem) -> GeneratingPlaceholderModel {
        if let inf = appModel?.infographicReport(for: current) {
            let status = inf.infographicStatus ?? current.infographicStatus ?? .queued
            return GeneratingPlaceholderModel(
                accent: Self.infographicAccent,
                title: "Designing Publication Infographic",
                pct: inf.infographicProgress ?? current.infographicProgress,
                stage: inf.infographicStage ?? Self.fallbackInfographicStage(for: status)
            )
        }
        let status = current.infographicStatus ?? .queued
        return GeneratingPlaceholderModel(
            accent: Self.infographicAccent,
            title: "Designing Publication Infographic",
            pct: current.infographicProgress,
            stage: Self.fallbackInfographicStage(for: status)
        )
    }

    @inline(never)
    private func resolveVideoPlaceholder(for current: ActionItem) -> GeneratingPlaceholderModel {
        if let vid = appModel?.videoReport(for: current) {
            let status = vid.videoStatus ?? current.videoStatus ?? .queued
            return GeneratingPlaceholderModel(
                accent: VideoStudioCardView.videoAccent,
                title: "Producing Video Overview",
                pct: vid.videoProgress ?? current.videoProgress,
                stage: vid.videoStage ?? VideoStudioCardView.fallbackStage(for: status)
            )
        }
        let status = current.videoStatus ?? .queued
        return GeneratingPlaceholderModel(
            accent: VideoStudioCardView.videoAccent,
            title: "Producing Video Overview",
            pct: current.videoProgress,
            stage: VideoStudioCardView.fallbackStage(for: status)
        )
    }

    @inline(never)
    private func resolveParallaxStoryPlaceholder(for current: ActionItem) -> GeneratingPlaceholderModel {
        if let story = appModel?.parallaxStoryReport(for: current) {
            return GeneratingPlaceholderModel(
                accent: ParallaxStoryStudioCard.parallaxAccent,
                title: "Building 2.5D Parallax Story",
                pct: story.parallaxStoryProgress,
                stage: story.parallaxStoryStage ?? "Rendering multi-plane depth scenes..."
            )
        }
        return GeneratingPlaceholderModel(
            accent: ParallaxStoryStudioCard.parallaxAccent,
            title: "Building 2.5D Parallax Story",
            pct: nil,
            stage: "Rendering multi-plane depth scenes..."
        )
    }

    @inline(never)
    private func resolveGeneratingPlaceholderModel() -> GeneratingPlaceholderModel {
        let current = liveItem
        if let wpModel = resolveWhitePaperPlaceholder(for: current) {
            return wpModel
        }
        let summary = resolveArtifactSummary(for: current)
        if summary.isGeneratingSlides {
            return resolveSlidesPlaceholder(for: current)
        }
        if summary.isGeneratingSheet {
            return resolveSheetPlaceholder(for: current)
        }
        if summary.isGeneratingInfographic {
            return resolveInfographicPlaceholder(for: current)
        }
        if summary.isGeneratingVideo {
            return resolveVideoPlaceholder(for: current)
        }
        if summary.isGeneratingParallaxStory {
            return resolveParallaxStoryPlaceholder(for: current)
        }
        return GeneratingPlaceholderModel(
            accent: MeekerTheme.amber,
            title: "Researching with Gemini & Google Search",
            pct: nil,
            stage: "Gathering verified live web sources..."
        )
    }

    private var duoGeneratingReaderPlaceholder: some View {
        let meta = resolveGeneratingPlaceholderModel()
        return VStack(spacing: 14) {
            ProgressView()
                .controlSize(.large)
                .tint(meta.accent)
            Text(meta.title)
                .font(.headline.weight(.bold))
                .foregroundStyle(.primary)
            Text(meta.stage)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if let pct = meta.pct {
                VStack(spacing: 6) {
                    ProgressView(value: Double(max(5, min(99, pct))), total: 100)
                        .tint(meta.accent)
                        .frame(maxWidth: 280)
                    Text("\(max(5, min(99, pct)))%")
                        .font(.caption.monospacedDigit().weight(.bold))
                        .foregroundStyle(meta.accent)
                }
            }
            Text("Updating live in the cloud — safe to browse or close while it completes.")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
        }
        .padding(28)
        .frame(maxWidth: .infinity)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(meta.accent.opacity(0.24), lineWidth: 1)
        )
    }

    private static func fallbackSlidesStage(for status: WhitePaperSlidesStatus) -> String {
        switch status {
        case .queued: return "Starting Google Slides Studio..."
        case .planning: return "Planning SCQA storyboard & layout arc..."
        case .illustrating: return "Generating Nano Banana artwork & charts..."
        case .building: return "Assembling Google Slides & running Vision QA..."
        case .completed: return "Google Slides deck ready"
        case .failed: return "Google Slides generation failed"
        }
    }

    private static func fallbackSheetStage(for status: WhitePaperSheetStatus) -> String {
        switch status {
        case .queued: return "Starting Google Sheets Studio..."
        case .researching: return "Gathering verified data via Google Search..."
        case .structuring: return "Designing multi-tab schema & live formulas..."
        case .building: return "Writing formatted workbook to Google Sheets..."
        case .completed: return "Google Sheet ready"
        case .failed: return "Google Sheet generation failed"
        }
    }

    private static func fallbackInfographicStage(for status: WhitePaperInfographicStatus) -> String {
        switch status {
        case .queued: return "Starting Infographic Studio..."
        case .researching: return "Synthesizing key metrics & visual hierarchy..."
        case .planning: return "Composing editorial poster grid & callouts..."
        case .rendering: return "Rendering high-resolution Nano Banana artwork..."
        case .completed: return "Infographic ready"
        case .failed: return "Infographic generation failed"
        }
    }

    // MARK: - Google Slides Studio Card (Nano Banana Visual Deck)

    private struct SlidesCardState {
        let isRunning: Bool
        let hasCompleted: Bool
        let subtitleText: String
        let currentStatus: WhitePaperSlidesStatus
        let pct: Int
        let stageText: String
        let slidesURL: URL?
        let folderURL: URL?
        let chosenDeckMode: SlideDeckMode
        let chosenCount: Int?
        let chosenTheme: VisualThemePreset
        let variants: [SlidesVariant]
        let errorText: String?
        let arcName: String
        let scoreSummary: String
    }

    @inline(never)
    private func resolveSlidesCardState(wp: WhitePaperReport?) -> SlidesCardState {
        let current = liveItem
        let chosenCount: Int? = {
            if let override = selectedSlideCountOverride {
                return override > 0 ? override : nil
            }
            return current.requestedSlideCount
        }()
        let defaultDeckMode = appModel?.preferences.brandKit?.defaultDeckMode ?? .strategy
        let fallbackStyle = activeStyle

        let isRunning: Bool
        let hasCompleted: Bool
        let chosenDeckMode: SlideDeckMode
        let chosenTheme: VisualThemePreset
        let variants: [SlidesVariant]
        let slideCount: Int
        let visualCount: Int
        let currentStatus: WhitePaperSlidesStatus
        let slidesURL: URL?
        let folderURL: URL?
        let pct: Int
        let stageText: String
        let themeLabel: String
        let modeLabel: String
        let qaCount: Int
        let errorText: String?
        let arcName: String
        let scoreSummary: String

        if let wp {
            isRunning = isStartingGoogleSlides || wp.isGeneratingGoogleSlides || current.isGeneratingGoogleSlides
            hasCompleted = !isRunning && (wp.hasCompletedGoogleSlides || current.hasCompletedGoogleSlides)
            chosenDeckMode = selectedSlidesDeckModeOverride ?? wp.googleSlidesMode ?? defaultDeckMode
            chosenTheme = resolveSlidesTheme(reportThemeId: wp.googleSlidesThemeId, reportStyle: wp.googleSlidesStyle ?? wp.style)
            variants = wp.resolvedSlidesVariants
            slideCount = wp.googleSlidesCount ?? current.googleSlidesCount ?? chosenCount ?? 10
            visualCount = wp.googleSlidesVisualCount ?? 0
            currentStatus = wp.googleSlidesStatus ?? current.googleSlidesStatus ?? .queued
            slidesURL = (wp.googleSlidesUrl ?? current.googleSlidesUrl).flatMap(URL.init(string:))
            folderURL = wp.googleSlidesFolderUrl.flatMap(URL.init(string:))
            pct = max(5, min(99, wp.googleSlidesProgress ?? current.googleSlidesProgress ?? 8))
            stageText = wp.googleSlidesStage ?? Self.fallbackSlidesStage(for: currentStatus)
            themeLabel = variants.last?.visualTheme.shortName ?? chosenTheme.shortName
            modeLabel = (wp.googleSlidesMode ?? chosenDeckMode).shortName
            qaCount = wp.googleSlidesQaFixes ?? 0
            errorText = googleSlidesError ?? wp.googleSlidesError
            arcName = wp.narrativeArcName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            scoreSummary = wp.editorialScoreSummary?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        } else {
            isRunning = isStartingGoogleSlides || current.isGeneratingGoogleSlides
            hasCompleted = !isRunning && current.hasCompletedGoogleSlides
            chosenDeckMode = selectedSlidesDeckModeOverride ?? defaultDeckMode
            chosenTheme = resolveSlidesTheme(reportThemeId: nil, reportStyle: fallbackStyle)
            variants = []
            slideCount = current.googleSlidesCount ?? chosenCount ?? 10
            visualCount = 0
            currentStatus = current.googleSlidesStatus ?? .queued
            slidesURL = current.googleSlidesUrl.flatMap(URL.init(string:))
            folderURL = nil
            pct = max(5, min(99, current.googleSlidesProgress ?? 8))
            stageText = Self.fallbackSlidesStage(for: currentStatus)
            themeLabel = chosenTheme.shortName
            modeLabel = chosenDeckMode.shortName
            qaCount = 0
            errorText = googleSlidesError
            arcName = ""
            scoreSummary = ""
        }

        let visualSuffix = visualCount > 0 ? " · \(visualCount) visuals" : ""
        let variantSuffix = variants.count > 1 ? " · \(variants.count) styles" : ""
        let qaSuffix = qaCount > 0 ? " · Vision QA" : ""
        let subtitleText = hasCompleted
            ? "\(slideCount) slides\(visualSuffix) · \(modeLabel) · \(themeLabel)\(variantSuffix)\(qaSuffix)"
            : "15 executive layouts, 20 visual themes, 2-pass SCQA critic, Nano Banana Art Bible & Vision QA."

        return SlidesCardState(
            isRunning: isRunning,
            hasCompleted: hasCompleted,
            subtitleText: subtitleText,
            currentStatus: currentStatus,
            pct: pct,
            stageText: stageText,
            slidesURL: slidesURL,
            folderURL: folderURL,
            chosenDeckMode: chosenDeckMode,
            chosenCount: chosenCount,
            chosenTheme: chosenTheme,
            variants: variants,
            errorText: errorText,
            arcName: arcName,
            scoreSummary: scoreSummary
        )
    }

    private func googleSlidesStudioCard(wp: WhitePaperReport?) -> some View {
        let slidesGold = MeekerTheme.slidesGold
        let state = resolveSlidesCardState(wp: wp)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "play.rectangle.on.rectangle.fill")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(slidesGold)
                    .padding(.top, 2)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(state.hasCompleted ? "Saved to Google Slides" : "Google Slides Studio")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.primary)
                        Text("Nano Banana")
                            .font(.system(size: 9, weight: .bold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(slidesGold.opacity(0.16), in: Capsule())
                            .foregroundStyle(slidesGold)
                    }

                    Text(state.subtitleText)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 4)

                // Quick Deck Mode & Slide Count switcher pills for slides deck
                if !state.isRunning {
                    _IsolatedSection {
                        slidesHeaderOptionsMenus(
                            deckMode: state.chosenDeckMode,
                            slideCount: state.chosenCount,
                            accent: slidesGold
                        )
                    }
                }

                if state.hasCompleted && !state.isRunning {
                    Button {
                        triggerGoogleSlidesBuild(force: true, visualThemeId: state.chosenTheme.id, createNewVariant: false)
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Regenerate Google Slides deck")
                }
            }

            if state.hasCompleted && (!state.arcName.isEmpty || !state.scoreSummary.isEmpty) {
                slidesNarrativeMetadataStrip(arcName: state.arcName, scoreSummary: state.scoreSummary, accent: slidesGold)
            }

            if state.isRunning {
                _IsolatedSection {
                    slidesGeneratingBody(
                        pct: state.pct,
                        stageText: state.stageText,
                        currentStatus: state.currentStatus,
                        accent: slidesGold
                    )
                }
            } else if let slidesURL = state.slidesURL, state.hasCompleted {
                _IsolatedSection {
                    slidesCompletedBody(
                        wp: wp,
                        slidesURL: slidesURL,
                        folderURL: state.folderURL,
                        accent: slidesGold
                    )
                }
                Divider()
                    .opacity(0.4)
                _IsolatedSection {
                    SlidesThemeAndVariantsBar(
                        selectedTheme: state.chosenTheme,
                        variants: state.variants,
                        isGenerating: state.isRunning,
                        accent: slidesGold,
                        onOpenThemePicker: {
                            activeThemePickerTarget = .slides(renderImmediately: false)
                        },
                        onRenderNewStyledDeck: { themeId in
                            triggerGoogleSlidesBuild(force: true, visualThemeId: themeId, createNewVariant: true)
                        }
                    )
                }
            } else {
                _IsolatedSection {
                    SlidesThemeAndVariantsBar(
                        selectedTheme: state.chosenTheme,
                        variants: [],
                        isGenerating: state.isRunning,
                        accent: slidesGold,
                        onOpenThemePicker: {
                            activeThemePickerTarget = .slides(renderImmediately: false)
                        },
                        onRenderNewStyledDeck: { themeId in
                            triggerGoogleSlidesBuild(force: false, visualThemeId: themeId, createNewVariant: false)
                        }
                    )
                }
                _IsolatedSection {
                    slidesIdleBody(
                        isRunning: state.isRunning,
                        chosenTheme: state.chosenTheme,
                        errorText: state.errorText,
                        accent: slidesGold
                    )
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(slidesGold.opacity(0.32), lineWidth: 1.1)
        )
    }

    @inline(never)
    private func slidesHeaderOptionsMenus(
        deckMode: SlideDeckMode,
        slideCount: Int?,
        accent: Color
    ) -> some View {
        HStack(spacing: 5) {
            Menu {
                ForEach(SlideDeckMode.allCases) { mode in
                    Button {
                        MeekerHaptics.lightTap()
                        selectedSlidesDeckModeOverride = mode
                    } label: {
                        if mode == deckMode {
                            Label("\(mode.displayName) (\(mode.slideRangeLabel))", systemImage: "checkmark")
                        } else {
                            Text("\(mode.displayName) (\(mode.slideRangeLabel))")
                        }
                    }
                }
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: deckMode.iconName)
                        .font(.system(size: 9))
                    Text(deckMode.shortName)
                        .font(.system(size: 10, weight: .semibold))
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .background(accent.opacity(0.13), in: Capsule())
                .foregroundStyle(accent)
            }
            .accessibilityLabel("Choose Google Slides deck mode")

            Menu {
                Button {
                    MeekerHaptics.lightTap()
                    selectedSlideCountOverride = 0
                } label: {
                    if slideCount == nil {
                        Label("Auto (\(deckMode.slideRangeLabel))", systemImage: "checkmark")
                    } else {
                        Text("Auto (\(deckMode.slideRangeLabel))")
                    }
                }
                ForEach([10, 15, 20, 25, 30], id: \.self) { count in
                    Button {
                        MeekerHaptics.lightTap()
                        selectedSlideCountOverride = count
                    } label: {
                        if slideCount == count {
                            Label("\(count) Slides", systemImage: "checkmark")
                        } else {
                            Text("\(count) Slides")
                        }
                    }
                }
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "rectangle.stack")
                        .font(.system(size: 9))
                    Text(slideCount.map { "\($0)p" } ?? "Auto")
                        .font(.system(size: 10, weight: .semibold))
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .background(Color.primary.opacity(0.06), in: Capsule())
                .foregroundStyle(.secondary)
            }
            .accessibilityLabel("Choose target slide count")
        }
    }

    @inline(never)
    private func slidesGeneratingBody(
        pct: Int,
        stageText: String,
        currentStatus: WhitePaperSlidesStatus,
        accent: Color
    ) -> some View {
        let stages: [(String, WhitePaperSlidesStatus)] = [
            ("SCQA & Critic", .planning),
            ("Art & Charts", .illustrating),
            ("Slides & QA", .building),
        ]
        return VStack(alignment: .leading, spacing: 7) {
            ProgressView(value: Double(pct), total: 100)
                .tint(accent)

            HStack {
                Text(stageText)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                Spacer()
                Text("\(pct)%")
                    .font(.caption2.monospacedDigit().weight(.bold))
                    .foregroundStyle(accent)
            }

            HStack(spacing: 6) {
                ForEach(stages, id: \.0) { label, st in
                    let active = currentStatus == st
                    Text(label)
                        .font(.system(size: 9.5, weight: active ? .bold : .medium))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(active ? accent : Color.primary.opacity(0.06), in: Capsule())
                        .foregroundStyle(active ? .white : .secondary)
                }
            }

            Text("Building in the cloud (~40–70s). You can keep using Meeker — we'll notify you when your deck is ready in Google Slides.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    @inline(never)
    private func slidesCompletedBody(
        wp: WhitePaperReport?,
        slidesURL: URL,
        folderURL: URL?,
        accent: Color
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Link(destination: slidesURL) {
                    Label("Open in Google Slides", systemImage: "arrow.up.right.square.fill")
                        .font(.caption.weight(.bold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(accent, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                        .foregroundStyle(.white)
                }

                if let folderURL {
                    Link(destination: folderURL) {
                        Image(systemName: "folder.fill")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 11)
                            .padding(.vertical, 9)
                            .background(accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                            .foregroundStyle(accent)
                    }
                    .accessibilityLabel("Open Meeker Presentations folder in Drive")
                }
            }

            if let wp {
                HStack(spacing: 8) {
                    Menu {
                        ForEach(SlideCritiquePreset.allCases) { preset in
                            Button {
                                runSlideCritique(report: wp, preset: preset)
                            } label: {
                                Label(preset.displayName, systemImage: preset.iconName)
                            }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            if isRunningSlideCritique {
                                ProgressView()
                                    .controlSize(.mini)
                                    .tint(accent)
                                Text(runningCritiquePreset?.displayName ?? "Critiquing...")
                                    .lineLimit(1)
                            } else {
                                Image(systemName: "checkmark.bubble.fill")
                                Text("Critique")
                            }
                        }
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                        .foregroundStyle(accent)
                    }
                    .disabled(isRunningSlideCritique)
                    .accessibilityLabel("Run narrative critique on Google Slides deck")

                    Button {
                        refineInitialInstructions = ""
                        activeRefineTarget = .slides(wp)
                    } label: {
                        Label("Refine", systemImage: "sparkles")
                            .font(.caption.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                            .background(accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                            .foregroundStyle(accent)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Refine Google Slides deck")
                }
            }

            if let slideCritiqueError, !slideCritiqueError.isEmpty {
                Text(slideCritiqueError)
                    .font(.caption2)
                    .foregroundStyle(MeekerTheme.coral)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @inline(never)
    private func slidesIdleBody(
        isRunning: Bool,
        chosenTheme: VisualThemePreset,
        errorText: String?,
        accent: Color
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                triggerGoogleSlidesBuild(force: false, visualThemeId: chosenTheme.id, createNewVariant: false)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "sparkles.rectangle.stack.fill")
                    Text("Create \(chosenTheme.shortName) Slides Deck")
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
                .font(.caption.weight(.bold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 9.5)
                .background(accent, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
            .disabled(isRunning)

            if let err = errorText, !err.isEmpty {
                Text(err)
                    .font(.caption2)
                    .foregroundStyle(MeekerTheme.coral)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private func slidesNarrativeMetadataStrip(arcName: String, scoreSummary: String, accent: Color) -> some View {
        if !arcName.isEmpty || !scoreSummary.isEmpty {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    if !arcName.isEmpty {
                        PillBadge(
                            "Arc: \(arcName)",
                            systemImage: "point.topleft.down.to.point.bottomright.curvepath.fill",
                            color: accent
                        )
                    }
                    if !scoreSummary.isEmpty && scoreSummary.count <= 34 {
                        PillBadge(scoreSummary, systemImage: "checkmark.seal.fill", color: MeekerTheme.sage)
                    }
                }
                if !scoreSummary.isEmpty && scoreSummary.count > 34 {
                    Text(scoreSummary)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func runSlideCritique(report: WhitePaperReport, preset: SlideCritiquePreset) {
        guard !isRunningSlideCritique else { return }
        slideCritiqueError = nil
        isRunningSlideCritique = true
        runningCritiquePreset = preset
        MeekerHaptics.lightTap()
        let targetItem = liveItem
        Task {
            defer {
                isRunningSlideCritique = false
                runningCritiquePreset = nil
            }
            do {
                guard let appModel else { throw ResearchPDFExporter.ExportError.renderFailed }
                let response = try await appModel.critiqueGoogleSlides(
                    for: targetItem,
                    report: report,
                    preset: preset
                )
                MeekerHaptics.actionApproved()
                activeSlideCritique = SlideCritiqueContext(report: report, response: response)
            } catch {
                MeekerHaptics.warning()
                slideCritiqueError = "Critique failed: \(error.localizedDescription)"
            }
        }
    }

    private func shareableReaderCard(_ wp: WhitePaperReport) -> some View {
        let activeURL = wp.shareUrl.flatMap(URL.init(string:))
        let expiryLabel = wp.shareExpiresAt.map { String($0.prefix(10)) }
        let teal = MeekerTheme.sage

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "link.circle.fill")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(teal)
                    .padding(.top, 2)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(activeURL != nil ? "Shareable Web Reader Active" : "Shareable Web Reader Link")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.primary)
                        Text("Zero-JS · CSP")
                            .font(.system(size: 9, weight: .bold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(teal.opacity(0.14), in: Capsule())
                            .foregroundStyle(teal)
                    }
                    Text(
                        activeURL != nil
                            ? "Private 256-bit link with interactive TOC, charts, audio player & Slides CTA\(expiryLabel.map { " · Expires \($0)" } ?? "")."
                            : "Create an opt-in private reader link with inline SVG charts, audio player, dark mode & instant revocation."
                    )
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 4)

                if activeURL != nil {
                    Button {
                        revokeShareLink(wp)
                    } label: {
                        if isRevokingShareLink {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "xmark.shield.fill")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(MeekerTheme.coral)
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(isRevokingShareLink)
                    .accessibilityLabel("Revoke shareable web link")
                }
            }

            if let activeURL {
                HStack(spacing: 8) {
                    ShareLink(item: activeURL, subject: Text(wp.title)) {
                        Label("Share Link", systemImage: "square.and.arrow.up")
                            .font(.caption.weight(.bold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                            .background(teal, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                            .foregroundStyle(.white)
                    }

                    Button {
                        UIPasteboard.general.string = activeURL.absoluteString
                        MeekerHaptics.lightTap()
                        copiedShareLink = true
                        Task {
                            try? await Task.sleep(nanoseconds: 1_800_000_000)
                            copiedShareLink = false
                        }
                    } label: {
                        Label(copiedShareLink ? "Copied" : "Copy", systemImage: copiedShareLink ? "checkmark" : "doc.on.doc")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            .background(teal.opacity(0.14), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                            .foregroundStyle(teal)
                    }
                    .buttonStyle(.plain)

                    Link(destination: activeURL) {
                        Image(systemName: "safari.fill")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 9)
                            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                            .foregroundStyle(.primary)
                    }
                    .accessibilityLabel("Open shared reader in Safari")
                }
            } else {
                Button {
                    createShareLink(wp)
                } label: {
                    HStack(spacing: 6) {
                        if isCreatingShareLink { ProgressView().tint(.white).controlSize(.mini) }
                        Image(systemName: "globe")
                        Text(isCreatingShareLink ? "Generating 256-bit Link…" : "Create Shareable Web Link")
                    }
                    .font(.caption.weight(.bold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9.5)
                    .background(teal, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .disabled(isCreatingShareLink)
            }

            if let shareLinkError {
                Text(shareLinkError)
                    .font(.caption2)
                    .foregroundStyle(MeekerTheme.coral)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(teal.opacity(0.28), lineWidth: 1)
        )
    }

    private func createShareLink(_ wp: WhitePaperReport) {
        guard !isCreatingShareLink else { return }
        shareLinkError = nil
        isCreatingShareLink = true
        Task {
            defer { isCreatingShareLink = false }
            do {
                guard let appModel else { return }
                let link = try await appModel.createShareLink(for: wp, ttlDays: 14)
                if let urlStr = link.shareUrl {
                    UIPasteboard.general.string = urlStr
                }
                MeekerHaptics.actionApproved()
                appModel.showToast("Shareable link copied to clipboard!")
            } catch {
                MeekerHaptics.warning()
                shareLinkError = error.localizedDescription
            }
        }
    }

    private func revokeShareLink(_ wp: WhitePaperReport) {
        guard !isRevokingShareLink else { return }
        shareLinkError = nil
        isRevokingShareLink = true
        Task {
            defer { isRevokingShareLink = false }
            do {
                guard let appModel else { return }
                try await appModel.revokeShareLink(for: wp)
                MeekerHaptics.lightTap()
                appModel.showToast("Shareable link revoked.")
            } catch {
                MeekerHaptics.warning()
                shareLinkError = error.localizedDescription
            }
        }
    }

    @inline(never)
    private func resolveSlidesDeckMode(for current: ActionItem) -> SlideDeckMode {
        let defaultDeckMode = appModel?.preferences.brandKit?.defaultDeckMode ?? .strategy
        if let sl = appModel?.googleSlidesReport(for: current) {
            return selectedSlidesDeckModeOverride ?? sl.googleSlidesMode ?? defaultDeckMode
        }
        return selectedSlidesDeckModeOverride ?? defaultDeckMode
    }

    @inline(never)
    private func resolveCompletedWhitePaper(for current: ActionItem) -> WhitePaperReport? {
        guard let wp = appModel?.whitePaperReport(for: current) else { return nil }
        return (wp.status == .completed || current.hasCompletedWhitePaper) ? wp : nil
    }

    private func triggerGoogleSlidesBuild(
        force: Bool,
        visualThemeId: String? = nil,
        createNewVariant: Bool? = nil
    ) {
        guard !isStartingGoogleSlides else { return }
        googleSlidesError = nil
        exportError = nil
        isStartingGoogleSlides = true
        let targetItem = liveItem
        let targetWP = resolveCompletedWhitePaper(for: targetItem)
        let deckMode = resolveSlidesDeckMode(for: targetItem)
        let resolvedTheme: VisualThemePreset = {
            if let visualThemeId, let found = VisualThemePreset.find(visualThemeId) { return found }
            let meta = reportSlidesThemeMeta(for: targetItem)
            return resolveSlidesTheme(reportThemeId: meta.themeId, reportStyle: meta.style)
        }()
        let targetCount: Int? = {
            if let override = selectedSlideCountOverride {
                return override > 0 ? override : nil
            }
            return targetItem.requestedSlideCount
        }()
        Task {
            defer { isStartingGoogleSlides = false }
            do {
                guard let appModel else { throw ResearchPDFExporter.ExportError.renderFailed }
                try await appModel.startGoogleSlidesDeck(
                    for: targetItem,
                    report: targetWP,
                    style: resolvedTheme.baseStyle,
                    visualTheme: resolvedTheme.id,
                    createNewVariant: createNewVariant,
                    deckMode: deckMode,
                    targetSlideCount: targetCount,
                    audience: targetItem.deliverableAudience,
                    instructions: targetItem.deliverableInstructions,
                    force: force
                )
            } catch {
                MeekerHaptics.warning()
                googleSlidesError = error.localizedDescription
            }
        }
    }

    // MARK: - Google Sheets Studio Card (Multi-Tab Data & Formulas)

    private struct SheetsCardState {
        let isRunning: Bool
        let hasCompleted: Bool
        let subtitleText: String
        let currentStatus: WhitePaperSheetStatus
        let pct: Int
        let stageText: String
        let sheetURL: URL?
        let folderURL: URL?
        let errorText: String?
    }

    @inline(never)
    private func resolveSheetsCardState(wp: WhitePaperReport?) -> SheetsCardState {
        let current = liveItem
        let isRunning: Bool
        let hasCompleted: Bool
        let tabCount: Int
        let rowCount: Int
        let currentStatus: WhitePaperSheetStatus
        let sheetURL: URL?
        let folderURL: URL?
        let pct: Int
        let stageText: String
        let errorText: String?

        if let wp {
            isRunning = isStartingGoogleSheet || wp.isGeneratingGoogleSheet || current.isGeneratingGoogleSheet
            hasCompleted = !isRunning && (wp.hasCompletedGoogleSheet || current.hasCompletedGoogleSheet)
            tabCount = wp.googleSheetTabCount ?? current.googleSheetTabCount ?? 2
            rowCount = wp.googleSheetRowCount ?? 0
            currentStatus = wp.googleSheetStatus ?? current.googleSheetStatus ?? .queued
            sheetURL = (wp.googleSheetUrl ?? current.googleSheetUrl).flatMap(URL.init(string:))
            folderURL = wp.googleSheetFolderUrl.flatMap(URL.init(string:))
            pct = max(6, min(99, wp.googleSheetProgress ?? current.googleSheetProgress ?? 12))
            stageText = wp.googleSheetStage ?? Self.fallbackSheetStage(for: currentStatus)
            errorText = googleSheetError ?? wp.googleSheetError
        } else {
            isRunning = isStartingGoogleSheet || current.isGeneratingGoogleSheet
            hasCompleted = !isRunning && current.hasCompletedGoogleSheet
            tabCount = current.googleSheetTabCount ?? 2
            rowCount = 0
            currentStatus = current.googleSheetStatus ?? .queued
            sheetURL = current.googleSheetUrl.flatMap(URL.init(string:))
            folderURL = nil
            pct = max(6, min(99, current.googleSheetProgress ?? 12))
            stageText = Self.fallbackSheetStage(for: currentStatus)
            errorText = googleSheetError
        }

        let rowSuffix = rowCount > 0 ? " · \(rowCount) rows" : ""
        let subtitleText = hasCompleted
            ? "\(tabCount) tab\(tabCount == 1 ? "" : "s")\(rowSuffix) · live formulas & verified sources"
            : "Structured multi-tab workbook with frozen headers, zebra rows, live =SUM/=AVERAGE formulas & verified source links."

        return SheetsCardState(
            isRunning: isRunning,
            hasCompleted: hasCompleted,
            subtitleText: subtitleText,
            currentStatus: currentStatus,
            pct: pct,
            stageText: stageText,
            sheetURL: sheetURL,
            folderURL: folderURL,
            errorText: errorText
        )
    }

    private func googleSheetsStudioCard(wp: WhitePaperReport?) -> some View {
        let sheetsGreen = MeekerTheme.sheetsGreen
        let state = resolveSheetsCardState(wp: wp)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "tablecells.fill")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(sheetsGreen)
                    .padding(.top, 2)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(state.hasCompleted ? "Saved to Google Sheets" : "Google Sheets Studio")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.primary)
                        Text("Formulas")
                            .font(.system(size: 9, weight: .bold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(sheetsGreen.opacity(0.16), in: Capsule())
                            .foregroundStyle(sheetsGreen)
                    }

                    Text(state.subtitleText)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 4)

                if state.hasCompleted && !state.isRunning {
                    Button {
                        triggerGoogleSheetBuild(force: true)
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Regenerate Google Sheet")
                }
            }

            if state.isRunning {
                _IsolatedSection {
                    sheetsGeneratingBody(
                        pct: state.pct,
                        stageText: state.stageText,
                        currentStatus: state.currentStatus,
                        accent: sheetsGreen
                    )
                }
            } else if let sheetURL = state.sheetURL, state.hasCompleted {
                _IsolatedSection {
                    sheetsCompletedBody(
                        wp: wp,
                        sheetURL: sheetURL,
                        folderURL: state.folderURL,
                        accent: sheetsGreen
                    )
                }
            } else {
                _IsolatedSection {
                    sheetsIdleBody(
                        isRunning: state.isRunning,
                        errorText: state.errorText,
                        accent: sheetsGreen
                    )
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(sheetsGreen.opacity(state.hasCompleted || state.isRunning ? 0.34 : 0.16), lineWidth: 1)
        )
    }

    @inline(never)
    private func sheetsGeneratingBody(
        pct: Int,
        stageText: String,
        currentStatus: WhitePaperSheetStatus,
        accent: Color
    ) -> some View {
        let stages: [(String, WhitePaperSheetStatus)] = [
            ("Data", .researching),
            ("Schema & Formulas", .structuring),
            ("Sheets", .building),
        ]
        return VStack(alignment: .leading, spacing: 7) {
            ProgressView(value: Double(pct), total: 100)
                .tint(accent)

            HStack {
                Text(stageText)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                Spacer()
                Text("\(pct)%")
                    .font(.caption2.monospacedDigit().weight(.bold))
                    .foregroundStyle(accent)
            }

            HStack(spacing: 6) {
                ForEach(stages, id: \.0) { label, st in
                    let active = currentStatus == st
                    Text(label)
                        .font(.system(size: 9.5, weight: active ? .bold : .medium))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(active ? accent : Color.primary.opacity(0.06), in: Capsule())
                        .foregroundStyle(active ? .white : .secondary)
                }
            }

            Text("Building in the cloud (~15–30s). Safe to leave — we'll notify you when your workbook is saved in Meeker Sheets.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    @inline(never)
    private func sheetsCompletedBody(
        wp: WhitePaperReport?,
        sheetURL: URL,
        folderURL: URL?,
        accent: Color
    ) -> some View {
        HStack(spacing: 8) {
            Link(destination: sheetURL) {
                Label("Open in Google Sheets", systemImage: "arrow.up.right.square.fill")
                    .font(.caption.weight(.bold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .background(accent, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .foregroundStyle(.white)
            }

            if let wp {
                Button {
                    activeRefineTarget = .sheet(wp)
                } label: {
                    Label("Refine", systemImage: "sparkles")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                        .foregroundStyle(accent)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Refine Google Sheet")
            }

            if let folderURL {
                Link(destination: folderURL) {
                    Image(systemName: "folder.fill")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 11)
                        .padding(.vertical, 9)
                        .background(accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                        .foregroundStyle(accent)
                }
                .accessibilityLabel("Open Meeker Sheets folder in Drive")
            }
        }
    }

    @inline(never)
    private func sheetsIdleBody(
        isRunning: Bool,
        errorText: String?,
        accent: Color
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                triggerGoogleSheetBuild(force: false)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "tablecells.badge.ellipsis")
                    Text("Create Google Sheet")
                }
                .font(.caption.weight(.bold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 9.5)
                .background(accent, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
            .disabled(isRunning)

            if let err = errorText, !err.isEmpty {
                Text(err)
                    .font(.caption2)
                    .foregroundStyle(MeekerTheme.coral)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func triggerGoogleSheetBuild(force: Bool) {
        guard !isStartingGoogleSheet else { return }
        googleSheetError = nil
        exportError = nil
        isStartingGoogleSheet = true
        let targetItem = liveItem
        let targetWP = resolveCompletedWhitePaper(for: targetItem)
        let style = activeStyle
        Task {
            defer { isStartingGoogleSheet = false }
            do {
                guard let appModel else { throw ResearchPDFExporter.ExportError.renderFailed }
                try await appModel.startGoogleSheet(
                    for: targetItem,
                    report: targetWP,
                    style: style,
                    force: force
                )
            } catch {
                MeekerHaptics.warning()
                googleSheetError = error.localizedDescription
            }
        }
    }

    // MARK: - Infographic Studio Card (Portrait 3:4 & Landscape 16:9 · Multi-Style Gallery)

    private struct InfographicCardState {
        let reportId: String?
        let currentAssetId: String?
        let isRunning: Bool
        let hasCompleted: Bool
        let subtitleText: String
        let currentStatus: WhitePaperInfographicStatus
        let renderedOrientation: InfographicOrientation
        let chosenOrientation: InfographicOrientation
        let activeOrientation: InfographicOrientation
        let chosenTheme: VisualThemePreset
        let variants: [InfographicVariant]
        let driveURLString: String?
        let pct: Int
        let stageText: String
        let errorText: String?
    }

    @inline(never)
    private func resolveInfographicCardState(wp: WhitePaperReport?) -> InfographicCardState {
        let current = liveItem
        let chosenOrientation = resolveInfographicOrientation(for: current)
        let reportId: String?
        let currentAssetId: String?
        let isRunning: Bool
        let hasCompleted: Bool
        let currentStatus: WhitePaperInfographicStatus
        let renderedOrientation: InfographicOrientation
        let chosenTheme: VisualThemePreset
        let variants: [InfographicVariant]
        let driveURLString: String?
        let pct: Int
        let stageText: String
        let captionText: String?
        let errorText: String?

        if let wp {
            reportId = wp.id
            currentAssetId = wp.infographicAssetId
            isRunning = isStartingInfographic || wp.isGeneratingInfographic || current.isGeneratingInfographic
            hasCompleted = !isRunning && (wp.hasCompletedInfographic || current.hasCompletedInfographic)
            currentStatus = wp.infographicStatus ?? current.infographicStatus ?? .queued
            renderedOrientation = wp.infographicOrientation ?? current.infographicOrientation ?? chosenOrientation
            chosenTheme = resolveInfographicTheme(reportThemeId: wp.infographicThemeId, reportStyle: wp.infographicStyle ?? wp.style)
            variants = wp.resolvedInfographicVariants
            driveURLString = wp.infographicDriveUrl ?? current.infographicDriveUrl
            pct = max(6, min(99, wp.infographicProgress ?? current.infographicProgress ?? 10))
            stageText = wp.infographicStage ?? Self.fallbackInfographicStage(for: currentStatus)
            let rawCap = wp.infographicCaption?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            captionText = rawCap.isEmpty ? nil : rawCap
            errorText = infographicError ?? wp.infographicError
        } else {
            reportId = nil
            currentAssetId = nil
            isRunning = isStartingInfographic || current.isGeneratingInfographic
            hasCompleted = !isRunning && current.hasCompletedInfographic
            currentStatus = current.infographicStatus ?? .queued
            renderedOrientation = current.infographicOrientation ?? chosenOrientation
            chosenTheme = resolveInfographicTheme(reportThemeId: nil, reportStyle: nil)
            variants = []
            driveURLString = current.infographicDriveUrl
            pct = max(6, min(99, current.infographicProgress ?? 10))
            stageText = Self.fallbackInfographicStage(for: currentStatus)
            captionText = nil
            errorText = infographicError
        }

        let activeOrientation = isRunning ? renderedOrientation : chosenOrientation
        let subtitleText: String = {
            if hasCompleted {
                if variants.count > 1 {
                    return "\(variants.count) styled posters · flip themes, zoom fullscreen, or render another style"
                }
                if let captionText { return captionText }
                return "\(renderedOrientation.displayName) · \(chosenTheme.shortName) · tap to zoom or add more styles"
            }
            return "Publication-grade Nano Banana infographic in 20 curated visual styles — Portrait (3:4) or Landscape (16:9)."
        }()

        return InfographicCardState(
            reportId: reportId,
            currentAssetId: currentAssetId,
            isRunning: isRunning,
            hasCompleted: hasCompleted,
            subtitleText: subtitleText,
            currentStatus: currentStatus,
            renderedOrientation: renderedOrientation,
            chosenOrientation: chosenOrientation,
            activeOrientation: activeOrientation,
            chosenTheme: chosenTheme,
            variants: variants,
            driveURLString: driveURLString,
            pct: pct,
            stageText: stageText,
            errorText: errorText
        )
    }

    private func infographicStudioCard(wp: WhitePaperReport?) -> some View {
        let accent = Self.infographicAccent
        let state = resolveInfographicCardState(wp: wp)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "rectangle.3.group.fill")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(accent)
                    .padding(.top, 2)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(
                            state.hasCompleted
                                ? (state.variants.count > 1 ? "Infographic Gallery (\(state.variants.count))" : "Infographic Ready")
                                : "Infographic Studio"
                        )
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.primary)
                        Text("Nano Banana")
                            .font(.system(size: 9, weight: .bold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(accent.opacity(0.15), in: Capsule())
                            .foregroundStyle(accent)
                    }

                    Text(state.subtitleText)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 4)

                if state.hasCompleted && !state.isRunning {
                    Button {
                        triggerInfographicBuild(
                            force: true,
                            visualThemeId: state.chosenTheme.id,
                            orientationOverride: state.chosenOrientation,
                            createNewVariant: true
                        )
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Render fresh infographic in \(state.chosenTheme.name)")
                }
            }

            if state.isRunning {
                _IsolatedSection {
                    infographicGeneratingBody(
                        pct: state.pct,
                        stageText: state.stageText,
                        activeOrientation: state.activeOrientation,
                        chosenTheme: state.chosenTheme,
                        currentStatus: state.currentStatus,
                        accent: accent
                    )
                }
            } else if state.hasCompleted, let reportId = state.reportId, !state.variants.isEmpty {
                _IsolatedSection {
                    infographicGallerySection(
                        reportId: reportId,
                        variants: state.variants,
                        currentAssetId: state.currentAssetId,
                        driveURLString: state.driveURLString,
                        chosenTheme: state.chosenTheme,
                        isRunning: state.isRunning,
                        accent: accent
                    )
                }
            } else {
                _IsolatedSection {
                    infographicIdleBody(
                        isRunning: state.isRunning,
                        chosenOrientation: state.chosenOrientation,
                        chosenTheme: state.chosenTheme,
                        errorText: state.errorText,
                        accent: accent
                    )
                }
            }

            if state.hasCompleted, let err = state.errorText, !err.isEmpty {
                Text(err)
                    .font(.caption2)
                    .foregroundStyle(MeekerTheme.coral)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(accent.opacity(state.hasCompleted || state.isRunning ? 0.34 : 0.18), lineWidth: 1)
        )
    }

    @inline(never)
    private func infographicGeneratingBody(
        pct: Int,
        stageText: String,
        activeOrientation: InfographicOrientation,
        chosenTheme: VisualThemePreset,
        currentStatus: WhitePaperInfographicStatus,
        accent: Color
    ) -> some View {
        let stages: [(String, WhitePaperInfographicStatus)] = [
            ("Data", .researching),
            ("Layout", .planning),
            ("Render", .rendering),
        ]
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                PillBadge(activeOrientation.displayName, systemImage: activeOrientation.iconName, color: accent)
                PillBadge(chosenTheme.shortName, systemImage: "paintpalette.fill", color: Color(meekerHex: chosenTheme.accentHex))
                Spacer()
                Text("\(pct)%")
                    .font(.caption2.monospacedDigit().weight(.bold))
                    .foregroundStyle(accent)
            }

            ProgressView(value: Double(pct), total: 100)
                .tint(accent)

            Text(stageText)
                .font(.caption2.weight(.medium))
                .foregroundStyle(.primary)
                .lineLimit(2)

            HStack(spacing: 6) {
                ForEach(stages, id: \.0) { label, st in
                    let active = currentStatus == st
                    Text(label)
                        .font(.system(size: 9.5, weight: active ? .bold : .medium))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(active ? accent : Color.primary.opacity(0.06), in: Capsule())
                        .foregroundStyle(active ? .white : .secondary)
                }
            }

            Text("Rendering in the cloud (~20–45s). Safe to leave — we'll notify you when your infographic is ready.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    @inline(never)
    private func infographicGallerySection(
        reportId: String,
        variants: [InfographicVariant],
        currentAssetId: String?,
        driveURLString: String?,
        chosenTheme: VisualThemePreset,
        isRunning: Bool,
        accent: Color
    ) -> some View {
        let orientationBinding = Binding<InfographicOrientation>(
            get: { chosenInfographicOrientation },
            set: { selectedInfographicOrientationOverride = $0 }
        )

        return InfographicVariantGalleryView(
            reportId: reportId,
            variants: variants,
            activeVariantId: $activeInfographicVariantId,
            currentAssetId: currentAssetId,
            fallbackDriveUrl: driveURLString,
            nextTheme: chosenTheme,
            selectedOrientation: orientationBinding,
            isGenerating: isRunning,
            accent: accent,
            onOpenThemePicker: { renderImmediately in
                activeThemePickerTarget = .infographic(renderImmediately: renderImmediately)
            },
            onRenderVariant: { themeId, orientation in
                selectedInfographicThemeId = themeId
                selectedInfographicOrientationOverride = orientation
                triggerInfographicBuild(
                    force: true,
                    visualThemeId: themeId,
                    orientationOverride: orientation,
                    createNewVariant: true
                )
            },
            onOpenLightbox: { variantId in
                activeInfographicVariantId = variantId
                showMultiVariantLightbox = true
            },
            onRefine: { variant in
                openInfographicRefine(for: variant)
            },
            onShare: { variant, cachedData in
                shareInfographicVariant(reportId: reportId, variant: variant, cachedData: cachedData)
            },
            onDeleteVariant: { variant in
                await performDeleteInfographicVariant(reportId: reportId, variant: variant)
            }
        )
    }

    @inline(never)
    private func infographicIdleBody(
        isRunning: Bool,
        chosenOrientation: InfographicOrientation,
        chosenTheme: VisualThemePreset,
        errorText: String?,
        accent: Color
    ) -> some View {
        let orientationBinding = Binding<InfographicOrientation>(
            get: { chosenInfographicOrientation },
            set: { newValue in
                MeekerHaptics.lightTap()
                selectedInfographicOrientationOverride = newValue
            }
        )

        return VStack(alignment: .leading, spacing: 9) {
            VisualThemeSwatchChip(
                theme: chosenTheme,
                labelPrefix: "Theme",
                compact: false
            ) {
                activeThemePickerTarget = .infographic(renderImmediately: false)
            }

            Picker("Infographic Orientation", selection: orientationBinding) {
                ForEach(InfographicOrientation.allCases) { orientation in
                    Text(orientation.displayName).tag(orientation)
                }
            }
            .pickerStyle(.segmented)
            .accessibilityLabel("Choose infographic orientation")

            Button {
                triggerInfographicBuild(
                    force: false,
                    visualThemeId: chosenTheme.id,
                    orientationOverride: chosenOrientation,
                    createNewVariant: false
                )
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: chosenOrientation.iconName)
                    Text("Create \(chosenTheme.shortName) Infographic")
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
                .font(.caption.weight(.bold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 9.5)
                .background(accent, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
            .disabled(isRunning)

            if let err = errorText, !err.isEmpty {
                Text(err)
                    .font(.caption2)
                    .foregroundStyle(MeekerTheme.coral)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @inline(never)
    private func setInfographicRefineFromBrief(for current: ActionItem) -> Bool {
        guard let inf = appModel?.infographicReport(for: current) else { return false }
        activeRefineTarget = .infographic(inf)
        return true
    }

    @inline(never)
    private func setInfographicRefineFromPrimary(for current: ActionItem) -> Bool {
        guard let wp = appModel?.whitePaperReport(for: current) else { return false }
        activeRefineTarget = .infographic(wp)
        return true
    }

    @inline(never)
    private func openInfographicRefine(for variant: InfographicVariant) {
        let current = liveItem
        selectedInfographicOrientationOverride = variant.orientation
        selectedInfographicThemeId = variant.visualThemeId
        activeRefineInfographicVariantId = variant.id
        refineInitialInstructions = ""
        if !setInfographicRefineFromBrief(for: current) {
            _ = setInfographicRefineFromPrimary(for: current)
        }
    }

    private func triggerInfographicBuild(
        force: Bool,
        visualThemeId: String? = nil,
        orientationOverride: InfographicOrientation? = nil,
        createNewVariant: Bool? = nil
    ) {
        guard !isStartingInfographic else { return }
        infographicError = nil
        exportError = nil
        isStartingInfographic = true
        let targetItem = liveItem
        let targetWP = resolveCompletedWhitePaper(for: targetItem)
        let orientation = orientationOverride ?? resolveInfographicOrientation(for: targetItem)
        let resolvedTheme: VisualThemePreset = {
            if let visualThemeId, let found = VisualThemePreset.find(visualThemeId) { return found }
            let meta = reportInfographicThemeMeta(for: targetItem)
            return resolveInfographicTheme(reportThemeId: meta.themeId, reportStyle: meta.style)
        }()
        Task {
            defer { isStartingInfographic = false }
            do {
                guard let appModel else { throw ResearchPDFExporter.ExportError.renderFailed }
                try await appModel.startInfographic(
                    for: targetItem,
                    report: targetWP,
                    orientation: orientation,
                    style: resolvedTheme.baseStyle,
                    visualTheme: resolvedTheme.id,
                    createNewVariant: createNewVariant,
                    instructions: targetItem.deliverableInstructions,
                    force: force
                )
            } catch {
                MeekerHaptics.warning()
                infographicError = error.localizedDescription
            }
        }
    }

    private func shareInfographicVariant(reportId: String, variant: InfographicVariant, cachedData: Data?) {
        infographicError = nil
        if let cachedData,
           !cachedData.isEmpty,
           let url = InfographicPhotoSaver.writeTempFile(
               data: cachedData,
               title: variant.title,
               themeShortName: variant.visualTheme.shortName
           ) {
            MeekerHaptics.lightTap()
            shareFileURL = url
            return
        }
        Task {
            do {
                guard let appModel else { throw ResearchPDFExporter.ExportError.renderFailed }
                let data = try await appModel.loadInfographicImageData(
                    reportId: reportId,
                    assetId: variant.assetId,
                    forceRefresh: false
                )
                if let url = InfographicPhotoSaver.writeTempFile(
                    data: data,
                    title: variant.title,
                    themeShortName: variant.visualTheme.shortName
                ) {
                    MeekerHaptics.actionApproved()
                    shareFileURL = url
                }
            } catch {
                MeekerHaptics.warning()
                infographicError = "Could not export infographic: \(error.localizedDescription)"
            }
        }
    }

    private func performDeleteInfographicVariant(reportId: String, variant: InfographicVariant) async {
        guard let appModel else { return }
        let targetItem = liveItem
        await appModel.deleteInfographicVariant(for: targetItem, reportId: reportId, variantId: variant.id)
        if activeInfographicVariantId == variant.id {
            activeInfographicVariantId = nil
        }
    }

    // MARK: - Video Studio Card (Explainer & Hybrid Veo 3.1 · Multi-Variant Gallery)

    @inline(never)
    private func resolveVideoCardState(for current: ActionItem) -> VideoStudioCardState {
        let defaultMode = appModel?.preferences.defaultVideoMode ?? .explainer
        let defaultAspect = appModel?.preferences.defaultVideoAspectRatio ?? .landscape
        let defaultBurnCaptions = appModel?.preferences.defaultVideoBurnCaptions ?? false

        let reportId: String?
        let status: WhitePaperVideoStatus?
        let progress: Int
        let stage: String?
        let errorText: String?
        let activeMode: VideoProductionMode
        let activeAspectRatio: VideoAspectRatio
        let activeNarrationFormat: VideoNarrationFormat
        let burnCaptions: Bool
        let activeTheme: VisualThemePreset
        let variants: [VideoVariant]
        let chapters: [VideoChapter]
        let hasCompleted: Bool
        let isGenerating: Bool
        let durationSeconds: Int?
        let driveUrl: String?
        let title: String

        if let vid = appModel?.videoReport(for: current) {
            reportId = vid.id
            status = vid.videoStatus ?? current.videoStatus
            isGenerating = isStartingVideo || vid.isGeneratingVideo || current.isGeneratingVideo
            hasCompleted = !isGenerating && (vid.hasCompletedVideo || current.hasCompletedVideo)
            progress = max(4, min(99, vid.videoProgress ?? current.videoProgress ?? 6))
            stage = vid.videoStage
            errorText = videoError ?? vid.videoError
            activeMode = selectedVideoModeOverride ?? vid.videoMode ?? current.videoMode ?? defaultMode
            activeAspectRatio = selectedVideoAspectOverride ?? vid.videoAspectRatio ?? defaultAspect
            let fallbackNarration: VideoNarrationFormat = activeMode == .cinematic ? .narrator : .twoHost
            activeNarrationFormat = selectedVideoNarrationOverride ?? vid.videoNarrationFormat ?? fallbackNarration
            burnCaptions = selectedVideoBurnCaptionsOverride ?? defaultBurnCaptions
            activeTheme = resolveVideoTheme(reportThemeId: vid.videoThemeId, reportStyle: vid.videoStyle ?? vid.style)
            variants = vid.resolvedVideoVariants
            chapters = vid.videoChapters ?? []
            durationSeconds = vid.videoDurationSeconds ?? current.videoDurationSeconds
            driveUrl = vid.videoDriveUrl ?? current.videoDriveUrl
            let rawTitle = vid.videoTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            title = rawTitle.isEmpty ? (vid.title.isEmpty ? current.title : vid.title) : rawTitle
        } else {
            reportId = nil
            status = current.videoStatus
            isGenerating = isStartingVideo || current.isGeneratingVideo
            hasCompleted = !isGenerating && current.hasCompletedVideo
            progress = max(4, min(99, current.videoProgress ?? 6))
            stage = nil
            errorText = videoError
            activeMode = selectedVideoModeOverride ?? current.videoMode ?? defaultMode
            activeAspectRatio = selectedVideoAspectOverride ?? defaultAspect
            let fallbackNarration: VideoNarrationFormat = activeMode == .cinematic ? .narrator : .twoHost
            activeNarrationFormat = selectedVideoNarrationOverride ?? fallbackNarration
            burnCaptions = selectedVideoBurnCaptionsOverride ?? defaultBurnCaptions
            activeTheme = resolveVideoTheme(reportThemeId: nil, reportStyle: nil)
            variants = []
            chapters = []
            durationSeconds = current.videoDurationSeconds
            driveUrl = current.videoDriveUrl
            title = current.title
        }

        return VideoStudioCardState(
            reportId: reportId,
            status: status,
            progress: progress,
            stage: stage,
            error: errorText,
            activeMode: activeMode,
            activeAspectRatio: activeAspectRatio,
            activeNarrationFormat: activeNarrationFormat,
            burnCaptions: burnCaptions,
            activeThemeId: activeTheme.id,
            variants: variants,
            chapters: chapters,
            selectedVariantId: activeVideoVariantId,
            hasCompletedVideo: hasCompleted,
            isGenerating: isGenerating,
            durationSeconds: durationSeconds,
            driveUrl: driveUrl,
            isStarting: isStartingVideo,
            title: title
        )
    }

    @inline(never)
    private var videoStudioSection: some View {
        let current = liveItem
        let state = resolveVideoCardState(for: current)
        return VideoStudioCardView(
            state: state,
            onSelectMode: { mode in
                selectedVideoModeOverride = mode
            },
            onSelectAspectRatio: { ratio in
                selectedVideoAspectOverride = ratio
            },
            onSelectNarrationFormat: { format in
                selectedVideoNarrationOverride = format
            },
            onToggleBurnCaptions: { burn in
                selectedVideoBurnCaptionsOverride = burn
            },
            onOpenThemePicker: { renderImmediately in
                activeThemePickerTarget = .video(renderImmediately: renderImmediately)
            },
            onSelectVariant: { variantId in
                activeVideoVariantId = variantId
            },
            onStartVideo: { createNewVariant, force in
                triggerVideoBuild(
                    force: force,
                    visualThemeId: state.activeThemeId,
                    createNewVariant: createNewVariant
                )
            },
            onDeleteVariant: { reportId, variantId in
                await performDeleteVideoVariant(reportId: reportId, variantId: variantId)
            },
            onWatchVideo: { presentation in
                if presentation.chapters.isEmpty && !state.activeChapters.isEmpty {
                    videoPlayerPresentation = VideoPlayerPresentation(
                        id: presentation.id,
                        url: presentation.url,
                        title: presentation.title,
                        subtitle: presentation.subtitle,
                        driveUrl: presentation.driveUrl,
                        chapters: state.activeChapters
                    )
                } else {
                    videoPlayerPresentation = presentation
                }
            },
            onShareVideo: { fileURL in
                shareFileURL = fileURL
            },
            onRefineVideo: { variant in
                if let variantId = variant?.id {
                    activeVideoVariantId = variantId
                }
                showRefineVideoSheet = true
            }
        )
    }

    @inline(never)
    @ViewBuilder
    private var refineVideoSheetContent: some View {
        let current = liveItem
        let state = resolveVideoCardState(for: current)
        if let reportId = state.reportId {
            let activeVariant = state.activeVariant
            RefineVideoSheet(
                videoTitle: activeVariant?.title ?? state.title,
                currentMode: activeVariant?.mode ?? state.activeMode,
                currentTheme: activeVariant?.visualTheme ?? state.activeTheme,
                currentAspectRatio: activeVariant?.aspectRatio ?? state.activeAspectRatio
            ) { request in
                try await performVideoRefinement(
                    for: current,
                    reportId: reportId,
                    sourceVariantId: activeVariant?.id,
                    request: request
                )
            }
            .presentationDetents([.medium, .large])
        }
    }

    @inline(never)
    private func performVideoRefinement(
        for targetItem: ActionItem,
        reportId: String,
        sourceVariantId: String?,
        request: VideoRefinementRequest
    ) async throws {
        guard let appModel else { throw ResearchPDFExporter.ExportError.renderFailed }
        videoError = nil
        _ = try await appModel.refineVideo(
            for: targetItem,
            reportId: reportId,
            instructions: request.instructions,
            mode: request.mode,
            aspectRatio: nil,
            narrationFormat: request.narrationFormat,
            burnCaptions: request.burnCaptions,
            style: nil,
            visualTheme: nil,
            sourceVariantId: sourceVariantId,
            createNewVariant: request.createNewVariant
        )
    }

    // MARK: - 2.5D Parallax Story Studio (v2.7.0)

    @inline(never)
    private func resolvedParallaxThemeId(for report: WhitePaperReport) -> String {
        if !selectedParallaxThemeId.isEmpty, let preset = VisualThemePreset.find(selectedParallaxThemeId) {
            return preset.id
        }
        if let reportTheme = report.parallaxStoryThemeId, let preset = VisualThemePreset.find(reportTheme) {
            return preset.id
        }
        if let prefTheme = appModel?.preferences.defaultInfographicThemeId,
           let preset = VisualThemePreset.find(prefTheme) {
            return preset.id
        }
        if let prefVideoTheme = appModel?.preferences.defaultVideoThemeId,
           let preset = VisualThemePreset.find(prefVideoTheme) {
            return preset.id
        }
        return VisualThemePreset.defaultTheme(for: report.style).id
    }

    @inline(never)
    private func initialParallaxThemeId() -> String {
        if let report = appModel?.parallaxStoryReport(for: liveItem) {
            return resolvedParallaxThemeId(for: report)
        }
        if let prefTheme = appModel?.preferences.defaultInfographicThemeId,
           let preset = VisualThemePreset.find(prefTheme) {
            return preset.id
        }
        if let prefVideoTheme = appModel?.preferences.defaultVideoThemeId,
           let preset = VisualThemePreset.find(prefVideoTheme) {
            return preset.id
        }
        return VisualThemePreset.defaultTheme(for: activeStyle).id
    }

    @inline(never)
    @ViewBuilder
    private var parallaxStoryStudioSection: some View {
        let current = liveItem
        if let model = appModel, let report = model.parallaxStoryReport(for: current) {
            let reportId = report.id
            let reportStyleRaw = report.style.rawValue
            let themeId = resolvedParallaxThemeId(for: report)
            ParallaxStoryStudioCard(
                report: report,
                selectedThemeId: themeId,
                onOpenThemePicker: { showParallaxThemePicker = true },
                onGenerate: { chosenThemeId, force in
                    selectedParallaxThemeId = chosenThemeId
                    Task {
                        await model.generateParallaxStory(
                            for: reportId,
                            style: reportStyleRaw,
                            visualThemeId: chosenThemeId,
                            forceRegenerate: force
                        )
                    }
                },
                onOpenStory: { variant in
                    presentingParallaxReportId = reportId
                    presentingParallaxStory = variant
                },
                onShareStory: {
                    shareParallaxStory(reportId: reportId, insidePlayer: false)
                },
                loadThumbnail: { assetId in
                    await model.loadParallaxStoryThumbnail(reportId: reportId, assetId: assetId)
                }
            )
        }
    }

    @inline(never)
    private var parallaxThemePickerSheet: some View {
        let currentThemeId = selectedParallaxThemeId.isEmpty
            ? initialParallaxThemeId()
            : selectedParallaxThemeId
        return VisualThemePickerSheet(
            title: "2.5D Story Visual Theme",
            subtitle: "Sets the editorial palette, atmospheric depth, and typography across every parallax scene.",
            selectedThemeId: currentThemeId
        ) { chosen in
            selectedParallaxThemeId = chosen.id
        }
    }

    @inline(never)
    private func resolvePresentingParallaxReportId(model: MeekerAppModel) -> String? {
        if let id = presentingParallaxReportId, !id.isEmpty {
            return id
        }
        return model.parallaxStoryReport(for: liveItem)?.id
    }

    @inline(never)
    @ViewBuilder
    private func parallaxStoryPlayerCover(variant: ParallaxStoryVariant) -> some View {
        if let model = appModel,
           let reportId = resolvePresentingParallaxReportId(model: model) {
            ParallaxStoryPlayerSheet(
                reportId: reportId,
                variant: variant,
                prepareBundle: {
                    try await model.prepareLocalParallaxStoryBundle(reportId: reportId, variant: variant)
                },
                onShare: {
                    shareParallaxStory(reportId: reportId, insidePlayer: true)
                }
            )
            .sheet(item: Binding(
                get: { parallaxPlayerShareURL.map { IdentifiableURL(url: $0) } },
                set: { if $0 == nil { parallaxPlayerShareURL = nil } }
            )) { wrapped in
                PDFActivityShareSheet(url: wrapped.url)
                    .presentationDetents([.medium, .large])
            }
        }
    }

    private static func storyShareURL(from baseShareUrl: String) -> URL? {
        let trimmed = baseShareUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let normalized = trimmed.hasSuffix("/") ? String(trimmed.dropLast()) : trimmed
        let storyString = normalized.hasSuffix("/story") ? normalized : "\(normalized)/story"
        return URL(string: storyString)
    }

    @inline(never)
    private func lookupReportForStoryShare(reportId: String, model: MeekerAppModel) -> WhitePaperReport? {
        if let direct = model.whitePaperReports[reportId] { return direct }
        return model.parallaxStoryReport(for: liveItem)
    }

    @inline(never)
    private func shareParallaxStory(reportId: String, insidePlayer: Bool) {
        guard let appModel,
              let report = lookupReportForStoryShare(reportId: reportId, model: appModel) else {
            return
        }
        if let existing = report.shareUrl, let storyURL = Self.storyShareURL(from: existing) {
            UIPasteboard.general.string = storyURL.absoluteString
            MeekerHaptics.actionApproved()
            appModel.showToast("2.5D Story link copied to clipboard!")
            if insidePlayer {
                parallaxPlayerShareURL = storyURL
            } else {
                shareFileURL = storyURL
            }
            return
        }
        guard !isCreatingShareLink else { return }
        shareLinkError = nil
        isCreatingShareLink = true
        Task {
            defer { isCreatingShareLink = false }
            do {
                let link = try await appModel.createShareLink(
                    for: report,
                    ttlDays: 14,
                    includeVideo: true,
                    includeParallaxStory: true
                )
                if let baseUrl = link.shareUrl, let storyURL = Self.storyShareURL(from: baseUrl) {
                    UIPasteboard.general.string = storyURL.absoluteString
                    MeekerHaptics.actionApproved()
                    appModel.showToast("2.5D Story link copied to clipboard!")
                    if insidePlayer {
                        parallaxPlayerShareURL = storyURL
                    } else {
                        shareFileURL = storyURL
                    }
                } else {
                    MeekerHaptics.actionApproved()
                    appModel.showToast("Shareable link created!")
                }
            } catch {
                MeekerHaptics.warning()
                shareLinkError = error.localizedDescription
                appModel.showToast("Could not create share link: \(error.localizedDescription)")
            }
        }
    }

    // MARK: - Attached User Sources Strip (BYOS v2.6.0)

    @inline(never)
    private func resolveAttachedSources(for current: ActionItem) -> (reportId: String?, sources: [UserSourceAttachment]) {
        if let wp = appModel?.whitePaperReport(for: current) {
            return (wp.id, wp.userSources ?? [])
        }
        if let rawId = current.whitePaperId?.trimmingCharacters(in: .whitespacesAndNewlines), !rawId.isEmpty {
            return (rawId, [])
        }
        return (nil, [])
    }

    @inline(never)
    private var attachedSourcesSection: some View {
        let current = liveItem
        let resolved = resolveAttachedSources(for: current)
        return AttachedSourcesStripView(
            sources: resolved.sources,
            canAddMore: resolved.sources.count < 10,
            onAddSource: {
                MeekerHaptics.lightTap()
                showAttachSourceSheet = true
            },
            onDeleteSource: { sourceId in
                guard let reportId = resolved.reportId, let appModel else { return }
                Task {
                    await appModel.deleteUserSource(for: current, reportId: reportId, sourceId: sourceId)
                }
            }
        )
    }

    @inline(never)
    @ViewBuilder
    private var attachSourceSheetContent: some View {
        if let appModel {
            let current = liveItem
            let resolved = resolveAttachedSources(for: current)
            ImportSourceSheet(
                model: appModel,
                targetItem: current,
                targetReportId: resolved.reportId
            )
        }
    }

    @inline(never)
    private func triggerVideoBuild(
        force: Bool,
        visualThemeId: String? = nil,
        createNewVariant: Bool? = nil
    ) {
        guard !isStartingVideo else { return }
        videoError = nil
        exportError = nil
        isStartingVideo = true
        let targetItem = liveItem
        let state = resolveVideoCardState(for: targetItem)
        let resolvedTheme: VisualThemePreset = {
            if let visualThemeId, let found = VisualThemePreset.find(visualThemeId) {
                return found
            }
            return state.activeTheme
        }()
        let mode = state.activeMode
        let aspectRatio = state.activeAspectRatio
        let narrationFormat = state.activeNarrationFormat
        let burnCaptions = state.burnCaptions
        let instructions = targetItem.deliverableInstructions

        Task {
            defer { isStartingVideo = false }
            do {
                guard let appModel else { throw ResearchPDFExporter.ExportError.renderFailed }
                _ = try await appModel.startVideo(
                    for: targetItem,
                    mode: mode,
                    aspectRatio: aspectRatio,
                    narrationFormat: narrationFormat,
                    burnCaptions: burnCaptions,
                    style: resolvedTheme.baseStyle,
                    visualTheme: resolvedTheme.id,
                    createNewVariant: createNewVariant,
                    instructions: instructions,
                    force: force
                )
            } catch {
                MeekerHaptics.warning()
                videoError = error.localizedDescription
            }
        }
    }

    private func performDeleteVideoVariant(reportId: String, variantId: String) async {
        guard let appModel else { return }
        let targetItem = liveItem
        await appModel.deleteVideoVariant(for: targetItem, reportId: reportId, variantId: variantId)
        if activeVideoVariantId == variantId {
            activeVideoVariantId = nil
        }
    }

    // MARK: - Google Docs & Drive Export Card

    private struct GoogleDocsCardState {
        let reportId: String
        let variants: [GoogleDocVariant]
        let latestDocURL: URL?
        let folderURL: URL?
        let chosenTheme: VisualThemePreset
    }

    @inline(never)
    private func resolveGoogleDocsCardState(wp: WhitePaperReport) -> GoogleDocsCardState {
        GoogleDocsCardState(
            reportId: wp.id,
            variants: wp.resolvedGoogleDocVariants,
            latestDocURL: wp.googleDocUrl.flatMap(URL.init(string:)),
            folderURL: wp.googleDriveFolderUrl.flatMap(URL.init(string:)),
            chosenTheme: resolveDocTheme(reportThemeId: wp.googleDocThemeId, reportStyle: wp.style)
        )
    }

    private func googleDocsCard(_ wp: WhitePaperReport) -> some View {
        let state = resolveGoogleDocsCardState(wp: wp)
        let hasDocs = !state.variants.isEmpty || state.latestDocURL != nil
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "doc.richtext.fill")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(MeekerTheme.cobalt)
                VStack(alignment: .leading, spacing: 1) {
                    Text(hasDocs ? "Saved to Google Docs" : "Google Docs & Drive")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.primary)
                    Text(
                        state.variants.count > 1
                            ? "\(state.variants.count) styled Google Docs with embedded charts & visuals in Drive"
                            : (hasDocs
                                ? "Full white paper with embedded charts & visuals in Drive"
                                : "Save as a native Google Doc in any of 20 curated visual themes")
                    )
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                }
                Spacer()
                if hasDocs {
                    Button {
                        exportToGoogleDocs(reportId: state.reportId, visualThemeId: state.chosenTheme.id)
                    } label: {
                        if isExportingGoogleDoc {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(isExportingGoogleDoc)
                    .accessibilityLabel("Export fresh styled copy to Google Docs")
                }
            }

            _IsolatedSection {
                GoogleDocsThemeAndVariantsSection(
                    selectedTheme: state.chosenTheme,
                    variants: state.variants,
                    latestDocURL: state.latestDocURL,
                    folderURL: state.folderURL,
                    isExporting: isExportingGoogleDoc,
                    accent: MeekerTheme.cobalt,
                    onOpenThemePicker: {
                        activeThemePickerTarget = .docs
                    },
                    onExportDoc: { themeId in
                        exportToGoogleDocs(reportId: state.reportId, visualThemeId: themeId)
                    }
                )
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(MeekerTheme.cobalt.opacity(0.24), lineWidth: 1)
        )
    }

    private func exportToGoogleDocs(reportId: String, visualThemeId: String? = nil) {
        guard !isExportingGoogleDoc else { return }
        exportError = nil
        isExportingGoogleDoc = true
        let targetItem = liveItem
        let resolvedTheme: VisualThemePreset = {
            if let visualThemeId, let found = VisualThemePreset.find(visualThemeId) { return found }
            let meta = reportDocThemeMeta(for: targetItem)
            return resolveDocTheme(reportThemeId: meta.themeId, reportStyle: meta.style)
        }()
        Task {
            defer { isExportingGoogleDoc = false }
            guard let appModel else {
                MeekerHaptics.warning()
                exportError = "Google Docs export unavailable."
                return
            }
            await appModel.exportWhitePaperToGoogleDocs(
                for: targetItem,
                reportId: reportId,
                style: resolvedTheme.baseStyle,
                visualTheme: resolvedTheme.id
            )
        }
    }

    // MARK: - Full White Paper Audio Studio Card (Audiobook & 2-Host Podcast)

    private struct FullAudioCardState {
        let audioId: String
        let renderedFormat: AudioProductionFormat
        let selectedAudioFormat: AudioProductionFormat
        let selectedPodcastStyle: PodcastStyle
        let isGenerating: Bool
        let hasCompleted: Bool
        let prefVoice: String
        let cohostVoice: String
        let isPodcastSwitch: Bool
        let subtitleText: String
        let pct: Int
        let activeGenFormat: AudioProductionFormat
        let stageText: String
        let inlineAudioErr: String?
    }

    @inline(never)
    private func resolveFullAudioCardState(wp: WhitePaperReport) -> FullAudioCardState {
        let current = liveItem
        let renderedFormat = wp.fullAudioFormat ?? current.fullAudioFormat ?? .audiobook
        let selectedAudioFormat = selectedAudioFormatOverride ?? renderedFormat
        let selectedPodcastStyle = selectedPodcastStyleOverride ?? wp.fullAudioPodcastStyle ?? .conversational
        let isGenerating = wp.isGeneratingFullAudio || current.isGeneratingFullAudio || isStartingFullAudio
        let hasCompleted = !isGenerating && (wp.hasCompletedFullAudio || current.hasCompletedFullAudio)
        let prefVoice = appModel?.preferences.voiceName ?? "Aoede"
        let hostVoice = wp.fullAudioVoiceName ?? prefVoice
        let cohostVoice = wp.fullAudioCohostVoiceName ?? "Cohost"
        let fallbackWords = MarkdownExporter.wordCount(resolveFullMarkdownBody(current: current, wp: wp))
        let estMins = max(3, Int((Double(max(wp.wordCount, fallbackWords)) / 160.0).rounded()))
        let isPodcastSwitch = hasCompleted && (
            selectedAudioFormat != renderedFormat
            || (selectedAudioFormat == .podcast && wp.fullAudioPodcastStyle != nil && selectedPodcastStyle != wp.fullAudioPodcastStyle)
        )

        let subtitleText: String = {
            if hasCompleted {
                let dur = wp.formattedFullAudioDuration ?? "~\(estMins) min"
                if renderedFormat == .podcast {
                    let styleSuffix = wp.fullAudioPodcastStyle.map { " · \($0.displayName)" } ?? ""
                    return "\(dur) · \(hostVoice) & \(cohostVoice)\(styleSuffix)"
                }
                return "\(dur) · \(hostVoice) · M4A Audiobook"
            }
            if selectedAudioFormat == .podcast {
                return "2-host \(selectedPodcastStyle.displayName.lowercased()) podcast (~\(estMins) min) with \(prefVoice) & \(cohostVoice)"
            }
            return "Narrate the entire paper (~\(estMins) min) with \(prefVoice) & save offline"
        }()

        let pct = max(4, min(99, wp.fullAudioProgress ?? current.fullAudioProgress ?? 6))
        let activeGenFormat = wp.fullAudioFormat ?? selectedAudioFormat
        let defaultStage = activeGenFormat == .podcast
            ? "Producing 2-host podcast conversation..."
            : "Narrating white paper chapters..."

        return FullAudioCardState(
            audioId: "full-audio-\(wp.id)",
            renderedFormat: renderedFormat,
            selectedAudioFormat: selectedAudioFormat,
            selectedPodcastStyle: selectedPodcastStyle,
            isGenerating: isGenerating,
            hasCompleted: hasCompleted,
            prefVoice: prefVoice,
            cohostVoice: cohostVoice,
            isPodcastSwitch: isPodcastSwitch,
            subtitleText: subtitleText,
            pct: pct,
            activeGenFormat: activeGenFormat,
            stageText: wp.fullAudioStage ?? defaultStage,
            inlineAudioErr: fullAudioError ?? wp.fullAudioError
        )
    }

    private func fullAudioStudioCard(_ wp: WhitePaperReport) -> some View {
        let state = resolveFullAudioCardState(wp: wp)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: (state.hasCompleted ? state.renderedFormat : state.selectedAudioFormat) == .podcast ? "person.2.wave.2.fill" : "headphones.circle.fill")
                    .font(.title3)
                    .foregroundStyle(MeekerTheme.amber)
                    .padding(.top, 1)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("Full White Paper Audio")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.primary)
                        if state.hasCompleted {
                            Text(state.renderedFormat.displayName)
                                .font(.system(size: 9, weight: .bold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(MeekerTheme.amber.opacity(0.16), in: Capsule())
                                .foregroundStyle(MeekerTheme.amber)
                        }
                    }

                    Text(state.subtitleText)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 4)

                if state.hasCompleted && !state.isGenerating {
                    Button {
                        triggerFullAudioGeneration(
                            wp,
                            format: state.selectedAudioFormat,
                            podcastStyle: state.selectedAudioFormat == .podcast ? state.selectedPodcastStyle : nil,
                            force: true
                        )
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .disabled(isStartingFullAudio)
                    .accessibilityLabel("Re-render full paper audio")
                }
            }

            if !state.isGenerating {
                _IsolatedSection {
                    fullAudioFormatControls(
                        selectedAudioFormat: state.selectedAudioFormat,
                        selectedPodcastStyle: state.selectedPodcastStyle,
                        prefVoice: state.prefVoice,
                        cohostVoice: state.cohostVoice
                    )
                }
            }

            if state.isGenerating {
                _IsolatedSection {
                    fullAudioGeneratingBody(
                        pct: state.pct,
                        activeGenFormat: state.activeGenFormat,
                        stageText: state.stageText
                    )
                }
            } else if state.hasCompleted {
                _IsolatedSection {
                    fullAudioCompletedBody(
                        wp: wp,
                        audioId: state.audioId,
                        renderedFormat: state.renderedFormat,
                        selectedAudioFormat: state.selectedAudioFormat,
                        selectedPodcastStyle: state.selectedPodcastStyle,
                        isPodcastSwitch: state.isPodcastSwitch
                    )
                }
            } else {
                _IsolatedSection {
                    fullAudioIdleBody(
                        wp: wp,
                        selectedAudioFormat: state.selectedAudioFormat,
                        selectedPodcastStyle: state.selectedPodcastStyle,
                        inlineAudioErr: state.inlineAudioErr
                    )
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(MeekerTheme.amber.opacity(0.24), lineWidth: 1)
        )
    }

    @inline(never)
    private func fullAudioFormatControls(
        selectedAudioFormat: AudioProductionFormat,
        selectedPodcastStyle: PodcastStyle,
        prefVoice: String,
        cohostVoice: String
    ) -> some View {
        let formatBinding = Binding<AudioProductionFormat>(
            get: { selectedAudioFormat },
            set: { newValue in
                MeekerHaptics.lightTap()
                selectedAudioFormatOverride = newValue
            }
        )
        return VStack(alignment: .leading, spacing: 10) {
            Picker("Audio Format", selection: formatBinding) {
                ForEach(AudioProductionFormat.allCases) { fmt in
                    Text(fmt.displayName).tag(fmt)
                }
            }
            .pickerStyle(.segmented)
            .accessibilityLabel("Choose audio production format")

            if selectedAudioFormat == .podcast {
                HStack(spacing: 8) {
                    Menu {
                        ForEach(PodcastStyle.allCases) { style in
                            Button {
                                MeekerHaptics.lightTap()
                                selectedPodcastStyleOverride = style
                            } label: {
                                if style == selectedPodcastStyle {
                                    Label(style.displayName, systemImage: "checkmark")
                                } else {
                                    Text(style.displayName)
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "mic.2.fill")
                                .font(.system(size: 9.5, weight: .bold))
                            Text("Style: \(selectedPodcastStyle.displayName)")
                                .font(.caption2.weight(.semibold))
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.system(size: 8.5, weight: .bold))
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(MeekerTheme.amber.opacity(0.13), in: Capsule())
                        .foregroundStyle(MeekerTheme.amber)
                    }
                    .accessibilityLabel("Choose 2-Host Podcast style")

                    Spacer(minLength: 4)

                    Label("\(prefVoice) & \(cohostVoice)", systemImage: "person.2.wave.2.fill")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
    }

    @inline(never)
    private func fullAudioGeneratingBody(
        pct: Int,
        activeGenFormat: AudioProductionFormat,
        stageText: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                PillBadge(activeGenFormat.displayName, systemImage: activeGenFormat.iconName, color: MeekerTheme.amber)
                Spacer()
                Text("\(pct)%")
                    .font(.caption2.monospacedDigit().weight(.bold))
                    .foregroundStyle(MeekerTheme.amber)
            }
            ProgressView(value: Double(pct), total: 100)
                .tint(MeekerTheme.amber)
            Text(stageText)
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
    }

    @inline(never)
    private func fullAudioCompletedBody(
        wp: WhitePaperReport,
        audioId: String,
        renderedFormat: AudioProductionFormat,
        selectedAudioFormat: AudioProductionFormat,
        selectedPodcastStyle: PodcastStyle,
        isPodcastSwitch: Bool
    ) -> some View {
        let player = AudioBriefPlayer.shared
        let isThisActive = player.isActive(id: audioId)
        let isThisPlaying = player.isCurrentlyPlaying(id: audioId)

        return VStack(alignment: .leading, spacing: 10) {
            if isThisActive && player.duration > 0 {
                VStack(spacing: 4) {
                    Slider(
                        value: Binding(
                            get: { player.currentTime },
                            set: { player.seek(to: $0) }
                        ),
                        in: 0...max(1, player.duration)
                    )
                    .tint(MeekerTheme.amber)

                    HStack {
                        Text(formatAudioTime(player.currentTime))
                        Spacer()
                        Text(formatAudioTime(player.duration))
                    }
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 8) {
                Button {
                    MeekerHaptics.lightTap()
                    let modelRef = appModel
                    player.togglePlayFile(id: audioId) {
                        guard let modelRef else { throw ResearchPDFExporter.ExportError.renderFailed }
                        return try await modelRef.downloadFullWhitePaperAudioFile(report: wp)
                    }
                } label: {
                    HStack(spacing: 5) {
                        if isThisActive && player.isLoading {
                            ProgressView().controlSize(.mini).tint(.white)
                        } else {
                            Image(systemName: isThisPlaying ? "pause.fill" : "play.fill")
                        }
                        Text(isThisPlaying ? "Pause" : (isThisActive && player.isPaused ? "Resume" : (renderedFormat == .podcast ? "Listen" : "Play Full")))
                    }
                    .font(.caption.weight(.bold))
                    .padding(.horizontal, 13)
                    .padding(.vertical, 9)
                    .background(MeekerTheme.amber, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .foregroundStyle(.white)
                }
                .buttonStyle(.plain)

                if isThisActive {
                    Button {
                        player.skip(by: -15)
                    } label: {
                        Image(systemName: "gobackward.15")
                            .font(.caption.weight(.bold))
                            .padding(8)
                            .background(Color.primary.opacity(0.06), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Rewind 15 seconds")

                    Button {
                        player.skip(by: 15)
                    } label: {
                        Image(systemName: "goforward.15")
                            .font(.caption.weight(.bold))
                            .padding(8)
                            .background(Color.primary.opacity(0.06), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Forward 15 seconds")

                    Button {
                        player.cyclePlaybackRate()
                    } label: {
                        Text(formatRate(player.playbackRate))
                            .font(.caption2.monospacedDigit().weight(.bold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .background(Color.primary.opacity(0.06), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Playback speed")
                }

                Spacer()

                Button {
                    downloadAndShareFullAudio(wp)
                } label: {
                    HStack(spacing: 5) {
                        if isDownloadingAudio {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "square.and.arrow.up")
                        }
                        Text(isDownloadingAudio ? "Saving..." : "Download")
                    }
                    .font(.caption.weight(.bold))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .foregroundStyle(.primary)
                }
                .buttonStyle(.plain)
                .disabled(isDownloadingAudio)
                .accessibilityLabel("Download or share full white paper audio file")
            }

            if isPodcastSwitch {
                Button {
                    triggerFullAudioGeneration(
                        wp,
                        format: selectedAudioFormat,
                        podcastStyle: selectedAudioFormat == .podcast ? selectedPodcastStyle : nil,
                        force: true
                    )
                } label: {
                    Label(
                        selectedAudioFormat == .podcast
                            ? "Render 2-Host Podcast (\(selectedPodcastStyle.displayName))"
                            : "Render Full Audiobook",
                        systemImage: selectedAudioFormat.iconName
                    )
                    .font(.caption.weight(.bold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .background(MeekerTheme.amber.opacity(0.16), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .foregroundStyle(MeekerTheme.amber)
                }
                .buttonStyle(.plain)
            }
        }
    }

    @inline(never)
    private func fullAudioIdleBody(
        wp: WhitePaperReport,
        selectedAudioFormat: AudioProductionFormat,
        selectedPodcastStyle: PodcastStyle,
        inlineAudioErr: String?
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let err = inlineAudioErr, !err.isEmpty {
                Label(err, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(MeekerTheme.coral)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Button {
                triggerFullAudioGeneration(
                    wp,
                    format: selectedAudioFormat,
                    podcastStyle: selectedAudioFormat == .podcast ? selectedPodcastStyle : nil,
                    force: false
                )
            } label: {
                Label(
                    selectedAudioFormat == .podcast ? "Render 2-Host Podcast" : "Render Full Audiobook",
                    systemImage: selectedAudioFormat.iconName
                )
                .font(.caption.weight(.bold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 9.5)
                .background(MeekerTheme.amber.opacity(0.16), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .foregroundStyle(MeekerTheme.amber)
            }
            .buttonStyle(.plain)
        }
    }

    private func triggerFullAudioGeneration(
        _ wp: WhitePaperReport,
        format: AudioProductionFormat,
        podcastStyle: PodcastStyle?,
        force: Bool
    ) {
        guard !isStartingFullAudio else { return }
        exportError = nil
        fullAudioError = nil
        isStartingFullAudio = true
        Task {
            defer { isStartingFullAudio = false }
            do {
                guard let appModel else { throw ResearchPDFExporter.ExportError.renderFailed }
                try await appModel.startFullWhitePaperAudio(
                    report: wp,
                    format: format,
                    podcastStyle: format == .podcast ? podcastStyle : nil,
                    cohostVoiceName: nil,
                    force: force
                )
            } catch {
                let msg = "Full audio failed: \(error.localizedDescription)"
                fullAudioError = msg
                exportError = msg
            }
        }
    }

    private func downloadAndShareFullAudio(_ wp: WhitePaperReport) {
        guard !isDownloadingAudio else { return }
        exportError = nil
        isDownloadingAudio = true
        Task {
            defer { isDownloadingAudio = false }
            do {
                guard let appModel else { throw ResearchPDFExporter.ExportError.renderFailed }
                let fileURL = try await appModel.downloadFullWhitePaperAudioFile(report: wp)
                MeekerHaptics.actionApproved()
                shareFileURL = fileURL
            } catch {
                MeekerHaptics.warning()
                exportError = "Audio download failed: \(error.localizedDescription)"
            }
        }
    }

    private func executeStudioRefinement(target: StudioRefineTarget, instructions: String) async throws {
        guard let appModel else { return }
        let current = liveItem
        switch target {
        case .slides(let report):
            googleSlidesError = nil
            let deckMode = resolveSlidesDeckMode(for: current)
            let slidesTheme = resolveSlidesTheme(
                reportThemeId: report.googleSlidesThemeId,
                reportStyle: report.googleSlidesStyle ?? report.style
            )
            let targetCount: Int? = {
                if let override = selectedSlideCountOverride {
                    return override > 0 ? override : nil
                }
                return current.requestedSlideCount
            }()
            try await appModel.refineGoogleSlidesDeck(
                for: current,
                report: report,
                instructions: instructions,
                style: slidesTheme.baseStyle,
                visualTheme: slidesTheme.id,
                createNewVariant: false,
                deckMode: deckMode,
                targetSlideCount: targetCount
            )
        case .sheet(let report):
            googleSheetError = nil
            try await appModel.refineGoogleSheet(
                for: current,
                report: report,
                instructions: instructions,
                style: activeStyle
            )
        case .infographic(let report):
            infographicError = nil
            let lower = instructions.lowercased()
            let targetOrientation: InfographicOrientation = {
                if lower.contains("landscape") || lower.contains("16:9") || lower.contains("widescreen") {
                    return .landscape
                }
                if lower.contains("portrait") || lower.contains("3:4") || lower.contains("vertical") {
                    return .portrait
                }
                return resolveInfographicOrientation(for: current)
            }()
            selectedInfographicOrientationOverride = targetOrientation
            let infoTheme = resolveInfographicTheme(
                reportThemeId: report.infographicThemeId,
                reportStyle: report.infographicStyle ?? report.style
            )
            try await appModel.refineInfographic(
                for: current,
                report: report,
                instructions: instructions,
                orientation: targetOrientation,
                style: infoTheme.baseStyle,
                visualTheme: infoTheme.id,
                sourceVariantId: activeRefineInfographicVariantId,
                createNewVariant: false
            )
        case .whitePaper(let report):
            exportError = nil
            try await appModel.refineWhitePaper(
                for: current,
                report: report,
                instructions: instructions,
                style: activeStyle
            )
        }
    }

    private func formatAudioTime(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        let mins = total / 60
        let secs = total % 60
        return String(format: "%d:%02d", mins, secs)
    }

    private func formatRate(_ rate: Float) -> String {
        if abs(rate - Float(Int(rate))) < 0.05 {
            return "\(Int(rate))×"
        }
        return String(format: "%.2g×", rate)
    }
}

struct IdentifiableURL: Identifiable {
    let url: URL
    var id: String { url.absoluteString }
}

struct PDFActivityShareSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

enum StudioRefineTarget: Identifiable {
    case slides(WhitePaperReport)
    case sheet(WhitePaperReport)
    case infographic(WhitePaperReport)
    case whitePaper(WhitePaperReport)

    var id: String {
        switch self {
        case .slides(let r): return "slides-\(r.id)"
        case .sheet(let r): return "sheet-\(r.id)"
        case .infographic(let r): return "infographic-\(r.id)"
        case .whitePaper(let r): return "wp-\(r.id)"
        }
    }

    var title: String {
        switch self {
        case .slides: return "Refine Google Slides"
        case .sheet: return "Refine Google Sheet"
        case .infographic: return "Refine Infographic"
        case .whitePaper: return "Refine White Paper"
        }
    }

    var subtitle: String {
        switch self {
        case .slides:
            return "Describe changes to specific slides, visuals, charts, tone, or length. Meeker updates your deck in place — same Google Slides link."
        case .sheet:
            return "Ask for new columns, live formulas, forecasts, comparisons, or extra tabs. Meeker updates your spreadsheet in place — same Drive link."
        case .infographic:
            return "Adjust visual hierarchy, emphasize different KPIs, refine color mood, or switch cleanly between Portrait (3:4) and Landscape (16:9)."
        case .whitePaper:
            return "Ask to expand a section, add a quantitative chart, adjust tone, or update figures with live Google Search."
        }
    }

    var accent: Color {
        switch self {
        case .slides: return Color(red: 0.85, green: 0.54, blue: 0.06)
        case .sheet: return Color(red: 0.08, green: 0.56, blue: 0.34)
        case .infographic: return ResearchReportSheet.infographicAccent
        case .whitePaper: return MeekerTheme.amber
        }
    }

    var placeholder: String {
        switch self {
        case .slides: return "e.g., Make slide 12 more visual, add a slide on nuclear fusion, and tighten bullets."
        case .sheet: return "e.g., Add a 2027 forecast column with growth formulas and a tab comparing charging networks."
        case .infographic: return "e.g., Make the top KPI banner bolder, highlight 2026 cost comparisons, and switch to Landscape 16:9."
        case .whitePaper: return "e.g., Add a deeper section on solid-state batteries with a comparison chart."
        }
    }

    var suggestions: [String] {
        switch self {
        case .slides:
            return [
                "Make dense slides more visual with charts",
                "Simplify language & tighten speaker notes",
                "Add a quantitative comparison table slide",
                "Strengthen closing takeaways with concrete data",
            ]
        case .sheet:
            return [
                "Add a 2027 forecast column with growth %",
                "Add a second tab comparing top 5 options",
                "Add min/max/average summary formulas",
                "Include pricing & ROI breakdown columns",
            ]
        case .infographic:
            return [
                "Make headline metrics bolder & more scannable",
                "Switch to Landscape (16:9) widescreen layout",
                "Switch to Portrait (3:4) vertical poster layout",
                "Add clearer side-by-side comparison callouts",
            ]
        case .whitePaper:
            return [
                "Add a quantitative comparison chart",
                "Tighten executive abstract & key metrics",
                "Expand risks, trade-offs & mitigations",
                "Update with the latest 2026 benchmarks",
            ]
        }
    }
}

private struct StudioRefinementSheet: View {
    let target: StudioRefineTarget
    let infographicOrientation: Binding<InfographicOrientation>?
    let onSubmit: (String) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var instructions: String
    @State private var isSubmitting = false
    @State private var errorMessage: String?

    init(
        target: StudioRefineTarget,
        initialInstructions: String = "",
        infographicOrientation: Binding<InfographicOrientation>? = nil,
        onSubmit: @escaping (String) async throws -> Void
    ) {
        self.target = target
        self.infographicOrientation = infographicOrientation
        self.onSubmit = onSubmit
        _instructions = State(initialValue: initialInstructions)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(target.subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    if case .infographic = target, let orientationBinding = infographicOrientation {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Target Orientation")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Picker("Target Orientation", selection: orientationBinding) {
                                ForEach(InfographicOrientation.allCases) { orient in
                                    Text(orient.displayName).tag(orient)
                                }
                            }
                            .pickerStyle(.segmented)
                        }
                    }

                    if case .slides = target {
                        slideCritiquePresetChips
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("Quick refinements")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 8)], alignment: .leading, spacing: 8) {
                            ForEach(target.suggestions, id: \.self) { chip in
                                Button {
                                    if instructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                        instructions = chip
                                    } else {
                                        instructions += "; \(chip.lowercased())"
                                    }
                                    MeekerHaptics.lightTap()
                                } label: {
                                    Text(chip)
                                        .font(.caption.weight(.medium))
                                        .multilineTextAlignment(.leading)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 8)
                                        .background(target.accent.opacity(0.11), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                        .foregroundStyle(target.accent)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("Your instructions (type or use keyboard dictation)")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)

                        ZStack(alignment: .topLeading) {
                            if instructions.isEmpty {
                                Text(target.placeholder)
                                    .font(.subheadline)
                                    .foregroundStyle(.tertiary)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 12)
                            }
                            TextEditor(text: $instructions)
                                .font(.subheadline)
                                .frame(minHeight: 110)
                                .padding(6)
                                .scrollContentBackground(.hidden)
                        }
                        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(target.accent.opacity(0.3), lineWidth: 1)
                        )
                    }

                    if let errorMessage {
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundStyle(MeekerTheme.coral)
                    }

                    Button {
                        submit()
                    } label: {
                        HStack(spacing: 8) {
                            if isSubmitting {
                                ProgressView().tint(.white)
                            } else {
                                Image(systemName: "sparkles")
                            }
                            Text(isSubmitting ? "Applying Refinements..." : "Apply Refinements")
                        }
                        .font(.subheadline.weight(.bold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(
                            canSubmit ? target.accent : Color.secondary.opacity(0.35),
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                        )
                        .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                    .disabled(!canSubmit || isSubmitting)
                }
                .padding(16)
            }
            .background(MeekerTheme.groupedBackground)
            .navigationTitle(target.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }

    private var slideCritiquePresetChips: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Narrative critique presets")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(SlideCritiquePreset.allCases) { preset in
                        Button {
                            let existing = instructions.trimmingCharacters(in: .whitespacesAndNewlines)
                            if existing.isEmpty {
                                instructions = preset.refinementPrompt
                            } else if !existing.contains(preset.refinementPrompt) {
                                instructions = "\(existing)\n\n\(preset.refinementPrompt)"
                            }
                            MeekerHaptics.lightTap()
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: preset.iconName)
                                    .font(.caption2.weight(.bold))
                                Text(preset.displayName)
                                    .font(.caption.weight(.semibold))
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(target.accent.opacity(0.14), in: Capsule())
                            .overlay(
                                Capsule().stroke(target.accent.opacity(0.3), lineWidth: 1)
                            )
                            .foregroundStyle(target.accent)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private var canSubmit: Bool {
        instructions.trimmingCharacters(in: .whitespacesAndNewlines).count >= 3
    }

    private func submit() {
        let clean = instructions.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.count >= 3, !isSubmitting else { return }
        isSubmitting = true
        errorMessage = nil
        Task {
            do {
                try await onSubmit(clean)
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
                isSubmitting = false
            }
        }
    }
}

// MARK: - Narrative Slide Critique Sheet

private struct SlideCritiqueContext: Identifiable {
    let id = UUID()
    let report: WhitePaperReport
    let response: SlideCritiqueResponse
}

private struct SlideCritiqueResultSheet: View {
    let context: SlideCritiqueContext
    let onApplyFixes: (String) async throws -> Void
    let onCustomizeFixes: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var isApplying = false
    @State private var applyError: String?

    private var response: SlideCritiqueResponse { context.response }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    summaryCard

                    findingsSection

                    refinementPromptCard

                    if let applyError, !applyError.isEmpty {
                        Text(applyError)
                            .font(.caption)
                            .foregroundStyle(MeekerTheme.coral)
                    }

                    actionButtons
                }
                .padding(16)
            }
            .background(MeekerTheme.groupedBackground)
            .navigationTitle("Narrative Critique")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
        }
    }

    private var summaryCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    PillBadge(
                        response.preset.displayName,
                        systemImage: response.preset.iconName,
                        color: MeekerTheme.slidesGold
                    )
                    if let mins = response.estimatedMinutes, mins > 0 {
                        let formatted = abs(mins - mins.rounded()) < 0.05
                            ? "~\(Int(mins.rounded())) min"
                            : String(format: "~%.1f min", mins)
                        PillBadge(formatted, systemImage: "stopwatch.fill", color: MeekerTheme.cobalt)
                    }
                    if let arc = response.narrativeArcName?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !arc.isEmpty {
                        PillBadge(
                            "Arc: \(arc)",
                            systemImage: "point.topleft.down.to.point.bottomright.curvepath.fill",
                            color: MeekerTheme.amber
                        )
                    }
                }
            }

            Text(response.headline)
                .font(.headline.weight(.bold))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)

            Text(response.summary)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(MeekerTheme.slidesGold.opacity(0.28), lineWidth: 1)
        )
    }

    private var findingsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Critique Findings (\(response.findings.count))")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
                Spacer()
            }

            if response.findings.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.seal.fill")
                        .foregroundStyle(MeekerTheme.sage)
                    Text("No major weaknesses flagged on this dimension.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            } else {
                ForEach(response.findings) { finding in
                    findingCard(finding)
                }
            }
        }
    }

    private func findingCard(_ finding: SlideCritiqueFinding) -> some View {
        let severityColor = Self.severityColor(for: finding.severity)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                if let num = finding.slideNumber, num > 0 {
                    Text("Slide \(num)")
                        .font(.system(size: 10, weight: .bold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(MeekerTheme.slidesGold.opacity(0.15), in: Capsule())
                        .foregroundStyle(MeekerTheme.slidesGold)
                }

                Text(finding.dimension)
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Spacer(minLength: 4)

                Text(finding.severity.uppercased())
                    .font(.system(size: 9.5, weight: .bold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(severityColor.opacity(0.15), in: Capsule())
                    .foregroundStyle(severityColor)
            }

            Text(finding.issue)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "sparkles")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(MeekerTheme.slidesGold)
                    .padding(.top, 2)
                Text(finding.suggestion)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(severityColor.opacity(0.24), lineWidth: 1)
        )
    }

    private var refinementPromptCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Suggested Refinement Plan", systemImage: "wand.and.stars")
                .font(.caption.weight(.bold))
                .foregroundStyle(MeekerTheme.slidesGold)

            Text(response.suggestedRefinementPrompt)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MeekerTheme.slidesGold.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(MeekerTheme.slidesGold.opacity(0.24), lineWidth: 1)
        )
    }

    private var actionButtons: some View {
        VStack(spacing: 8) {
            Button {
                applyCritiqueFixes()
            } label: {
                HStack(spacing: 8) {
                    if isApplying {
                        ProgressView().tint(.white)
                    } else {
                        Image(systemName: "sparkles")
                    }
                    Text(isApplying ? "Applying Fixes to Slides..." : "Apply Critique Fixes to Slides")
                }
                .font(.subheadline.weight(.bold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(MeekerTheme.slidesGold, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
            .disabled(isApplying)

            Button {
                onCustomizeFixes(response.suggestedRefinementPrompt)
            } label: {
                Label("Edit Instructions Before Applying...", systemImage: "slider.horizontal.3")
                    .font(.caption.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .foregroundStyle(.primary)
            }
            .buttonStyle(.plain)
            .disabled(isApplying)
        }
    }

    private func applyCritiqueFixes() {
        let prompt = response.suggestedRefinementPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty, !isApplying else { return }
        isApplying = true
        applyError = nil
        Task {
            do {
                try await onApplyFixes(prompt)
                MeekerHaptics.actionApproved()
                dismiss()
            } catch {
                MeekerHaptics.warning()
                applyError = error.localizedDescription
                isApplying = false
            }
        }
    }

    private static func severityColor(for severity: String) -> Color {
        switch severity.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "critical", "high", "major", "error", "blocker":
            return MeekerTheme.coral
        case "medium", "moderate", "warn", "warning":
            return MeekerTheme.amber
        case "low", "minor", "info", "tip", "suggestion", "positive":
            return MeekerTheme.cobalt
        default:
            return MeekerTheme.slidesGold
        }
    }
}
