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
    @State private var isStartingFullAudio = false
    @State private var isDownloadingAudio = false
    @State private var isDownloadingBundle = false
    @State private var isRefreshing = false
    @State private var isStartingWhitePaper = false
    @State private var exportError: String?
    @State private var googleSlidesError: String?
    @State private var googleSheetError: String?
    @State private var selectedSlidesStyleOverride: ReportStyle?
    @State private var selectedSlidesDeckModeOverride: SlideDeckMode?
    @State private var selectedSlideCountOverride: Int?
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

    private var artifactSummary: ResearchArtifactSummary {
        appModel?.renderedArtifactSummary(for: liveItem) ?? ResearchArtifactSummary.resolve(
            item: liveItem,
            primaryReport: whitePaper,
            briefSlidesReport: slidesReport,
            briefSheetReport: sheetReport
        )
    }

    private var showStandaloneStudioCards: Bool {
        if isWhitePaperRunning {
            return slidesReport != nil
                || sheetReport != nil
                || liveItem.isGeneratingGoogleSlides
                || liveItem.hasCompletedGoogleSlides
                || liveItem.isGeneratingGoogleSheet
                || liveItem.hasCompletedGoogleSheet
        }
        return wordCount >= 40
            || slidesReport != nil
            || sheetReport != nil
            || liveItem.isGeneratingGoogleSlides
            || liveItem.hasCompletedGoogleSlides
            || liveItem.isGeneratingGoogleSheet
            || liveItem.hasCompletedGoogleSheet
            || liveItem.requestedArtifact == .slides
            || liveItem.requestedArtifact == .sheet
    }

    /// Composite phase token for `.task(id:)` so starting or finishing any cloud artifact
    /// immediately hydrates its report & attaches polling without re-fetching on every % tick.
    private var hydrationTaskId: String {
        let wpPhase = liveItem.isWhitePaperGenerating ? "run" : (liveItem.hasCompletedWhitePaper ? "done" : "none")
        let slidesPhase = liveItem.isGeneratingGoogleSlides ? "run" : (liveItem.hasCompletedGoogleSlides ? "done" : "none")
        let sheetPhase = liveItem.isGeneratingGoogleSheet ? "run" : (liveItem.hasCompletedGoogleSheet ? "done" : "none")
        let audioPhase = liveItem.isGeneratingFullAudio ? "run" : (liveItem.hasCompletedFullAudio ? "done" : "none")
        return "\(liveItem.id)|\(liveItem.whitePaperId ?? "")|\(wpPhase)|\(slidesPhase)|\(sheetPhase)|\(audioPhase)"
    }

    /// Touches every reactive live-progress field directly inside `body` so SwiftUI's `@Observable`
    /// tracking always invalidates `ResearchReportSheet` on every progress tick even across
    /// `DuoSplitContainer`'s `@escaping` `GeometryReader` view builders.
    private var liveObservationFingerprint: String {
        let wp = whitePaper
        let sl = slidesReport
        let sh = sheetReport
        return [
            liveItem.updatedAt,
            liveItem.status.rawValue,
            liveItem.whitePaperStatus?.rawValue ?? "",
            "\(liveItem.whitePaperProgress ?? -1)",
            liveItem.whitePaperStage ?? "",
            liveItem.googleSlidesStatus?.rawValue ?? "",
            "\(liveItem.googleSlidesProgress ?? -1)",
            liveItem.googleSlidesUrl ?? "",
            liveItem.googleSheetStatus?.rawValue ?? "",
            "\(liveItem.googleSheetProgress ?? -1)",
            liveItem.googleSheetUrl ?? "",
            liveItem.fullAudioStatus?.rawValue ?? "",
            "\(liveItem.fullAudioProgress ?? -1)",
            wp?.updatedAt ?? "",
            wp?.status.rawValue ?? "",
            "\(wp?.progressPercent ?? -1)",
            wp?.stageLabel ?? "",
            wp?.googleSlidesStatus?.rawValue ?? "",
            "\(wp?.googleSlidesProgress ?? -1)",
            wp?.googleSlidesStage ?? "",
            wp?.googleSheetStatus?.rawValue ?? "",
            "\(wp?.googleSheetProgress ?? -1)",
            wp?.googleSheetStage ?? "",
            wp?.fullAudioStatus?.rawValue ?? "",
            "\(wp?.fullAudioProgress ?? -1)",
            wp?.fullAudioStage ?? "",
            sl?.updatedAt ?? "",
            sl?.googleSlidesStatus?.rawValue ?? "",
            "\(sl?.googleSlidesProgress ?? -1)",
            sl?.googleSlidesStage ?? "",
            sh?.updatedAt ?? "",
            sh?.googleSheetStatus?.rawValue ?? "",
            "\(sh?.googleSheetProgress ?? -1)",
            sh?.googleSheetStage ?? "",
        ].joined(separator: "|")
    }

    private var activeStyle: ReportStyle {
        appModel?.preferences.reportStyle ?? .editorial
    }

    private var chosenSlidesStyle: ReportStyle {
        selectedSlidesStyleOverride ?? slidesReport?.googleSlidesStyle ?? activeStyle
    }

    private var chosenSlidesDeckMode: SlideDeckMode {
        selectedSlidesDeckModeOverride
            ?? slidesReport?.googleSlidesMode
            ?? appModel?.preferences.brandKit?.defaultDeckMode
            ?? .strategy
    }

    private var chosenSlideCount: Int? {
        if let override = selectedSlideCountOverride {
            return override > 0 ? override : nil
        }
        return liveItem.requestedSlideCount
    }

    private var isWhitePaperCompleted: Bool {
        whitePaper?.status == .completed || liveItem.hasCompletedWhitePaper
    }

    private var isWhitePaperRunning: Bool {
        isStartingWhitePaper || whitePaper?.status.isInProgress == true || liveItem.isWhitePaperGenerating
    }

    private var displayTitle: String {
        if let wpTitle = whitePaper?.title, !wpTitle.isEmpty, isWhitePaperCompleted {
            return wpTitle
        }
        return liveItem.title
    }

    private var displaySummary: String? {
        if let abs = whitePaper?.abstract, !abs.isEmpty, isWhitePaperCompleted {
            return abs
        }
        return liveItem.condensedAnswer
    }

    private var displaySources: [GroundingSource] {
        if let wpSources = whitePaper?.sources, !wpSources.isEmpty, isWhitePaperCompleted {
            return wpSources
        }
        return liveItem.sources ?? []
    }

    private var fullMarkdownBody: String {
        if let wpMd = whitePaper?.markdown.trimmingCharacters(in: .whitespacesAndNewlines), !wpMd.isEmpty, isWhitePaperCompleted {
            return wpMd
        }
        let detailed = liveItem.detailedAnswer?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !detailed.isEmpty { return detailed }
        return liveItem.condensedAnswer ?? ""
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

    private var exportableMarkdown: String {
        ResearchMarkdownHTMLConverter.formatResearchMarkdown(
            title: displayTitle,
            condensed: displaySummary,
            detailed: fullMarkdownBody,
            sources: displaySources
        )
    }

    var body: some View {
        // Subscribe `body` directly to all live action + studio report progress changes
        // before entering `DuoSplitContainer`'s escaping closures.
        let _ = liveObservationFingerprint
        NavigationStack {
            ScrollViewReader { proxy in
                DuoSplitContainer(primaryRatio: 0.38, minSplitWidth: 640) {
                    // Left Pane — Report Desk, Visual Index & Table of Contents
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            heroHeader

                            if isWhitePaperRunning {
                                whitePaperProgressCard
                            } else if !isWhitePaperCompleted {
                                upgradeToWhitePaperCard
                            }

                            if onRerunResearch != nil && !isWhitePaperRunning && !isWhitePaperCompleted {
                                depthModeStrip
                            }

                            exportActionBar

                            if let wp = whitePaper, isWhitePaperCompleted {
                                googleSlidesStudioCard(wp: slidesReport ?? wp)
                                googleSheetsStudioCard(wp: sheetReport ?? wp)
                                googleDocsCard(wp)
                                fullAudioStudioCard(wp)
                                shareableReaderCard(wp)
                            } else if showStandaloneStudioCards {
                                googleSlidesStudioCard(wp: slidesReport)
                                googleSheetsStudioCard(wp: sheetReport)
                            }

                            if let exportError {
                                exportErrorBanner(exportError)
                            }

                            if let condensed = displaySummary, !condensed.isEmpty {
                                executiveSummaryCard(condensed)
                            }

                            if let wp = whitePaper, !wp.figureAssets.isEmpty, isWhitePaperCompleted {
                                duoFiguresGalleryCard(wp, proxy: proxy)
                            }

                            if !jumpableSections.isEmpty || !displaySources.isEmpty {
                                duoContentsCard(proxy: proxy)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.leading, 16)
                        .padding(.trailing, 8)
                        .padding(.top, 8)
                        .padding(.bottom, 28)
                    }
                } secondary: {
                    // Right Pane — Illustrated Editorial Reader
                    ScrollView {
                        VStack(alignment: .leading, spacing: 18) {
                            if let wp = whitePaper, isWhitePaperCompleted {
                                whitePaperCoverBanner(wp)
                                if let metrics = wp.keyMetrics, !metrics.isEmpty {
                                    keyMetricsGrid(metrics)
                                }
                            }

                            if !sections.isEmpty {
                                reportSectionsCard(padding: 22)
                            } else if isWhitePaperRunning || liveItem.isBackgroundResearching || artifactSummary.isGeneratingSlides || artifactSummary.isGeneratingSheet {
                                duoGeneratingReaderPlaceholder
                            } else if displaySources.isEmpty {
                                ContentUnavailableView(
                                    "Research Pending",
                                    systemImage: "sparkles",
                                    description: Text("Run research with Gemini & Google Search to populate this report.")
                                )
                                .frame(maxWidth: .infinity)
                                .padding(.top, 48)
                            }

                            if !displaySources.isEmpty {
                                sourcesCard(displaySources)
                                    .id("sources-card")
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.leading, 8)
                        .padding(.trailing, 16)
                        .padding(.top, 8)
                        .padding(.bottom, 32)
                    }
                } compact: {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 18) {
                            heroHeader

                            if let wp = whitePaper, isWhitePaperCompleted {
                                whitePaperCoverBanner(wp)
                                if let metrics = wp.keyMetrics, !metrics.isEmpty {
                                    keyMetricsGrid(metrics)
                                }
                            }

                            if isWhitePaperRunning {
                                whitePaperProgressCard
                            } else if !isWhitePaperCompleted {
                                upgradeToWhitePaperCard
                            }

                            if onRerunResearch != nil && !isWhitePaperRunning && !isWhitePaperCompleted {
                                depthModeStrip
                            }

                            exportActionBar

                            if let wp = whitePaper, isWhitePaperCompleted {
                                googleSlidesStudioCard(wp: slidesReport ?? wp)
                                googleSheetsStudioCard(wp: sheetReport ?? wp)
                                googleDocsCard(wp)
                                fullAudioStudioCard(wp)
                                shareableReaderCard(wp)
                            } else if showStandaloneStudioCards {
                                googleSlidesStudioCard(wp: slidesReport)
                                googleSheetsStudioCard(wp: sheetReport)
                            }

                            if jumpableSections.count >= 2 && wordCount >= 250 {
                                contentsJumpStrip(proxy: proxy)
                            }

                            if let exportError {
                                exportErrorBanner(exportError)
                            }

                            if let condensed = displaySummary, !condensed.isEmpty {
                                executiveSummaryCard(condensed)
                            }

                            if !sections.isEmpty {
                                reportSectionsCard(padding: 18)
                            }

                            if !displaySources.isEmpty {
                                sourcesCard(displaySources)
                                    .id("sources-card")
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 8)
                        .padding(.bottom, 32)
                    }
                }
            }
            .background(MeekerTheme.groupedBackground)
            .navigationTitle(isWhitePaperCompleted ? "White Paper" : "Research Brief")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarLeading) {
                    if isWhitePaperCompleted {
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
                await appModel?.loadWhitePaperReport(for: liveItem)
                let wp = appModel?.whitePaperReport(for: liveItem)
                appModel?.prefetchResearchAudio(for: liveItem, whitePaper: wp)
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
            .sheet(item: $activeRefineTarget) { target in
                StudioRefinementSheet(target: target) { instructions in
                    try await executeStudioRefinement(target: target, instructions: instructions)
                }
                .presentationDetents([.medium, .large])
            }
            .onAppear {
                MeekerNotificationManager.shared.activeVisibleResearchItemId = liveItem.id
            }
            .onDisappear {
                if MeekerNotificationManager.shared.activeVisibleResearchItemId == liveItem.id {
                    MeekerNotificationManager.shared.activeVisibleResearchItemId = nil
                }
                if AudioBriefPlayer.shared.activeItemId == "research-\(liveItem.id)" {
                    AudioBriefPlayer.shared.stop()
                }
            }
        }
    }

    private func reportSectionsCard(padding: CGFloat) -> some View {
        let wpAssets = isWhitePaperCompleted ? (whitePaper?.assets ?? []) : []
        return VStack(alignment: .leading, spacing: 14) {
            ForEach(sections) { slice in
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
                            if let wp = whitePaper {
                                let key = "\(wp.id)::\(asset.id)"
                                WhitePaperFigureView(
                                    asset: asset,
                                    payload: appModel?.whitePaperAssetPayload(reportId: wp.id, asset: asset),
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
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                ReportStyleThumbnail(style: activeStyle, isSelected: true, size: CGSize(width: 44, height: 58))

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Label("WHITE PAPER STUDIO", systemImage: "sparkles")
                            .font(.system(size: 10, weight: .bold))
                            .tracking(0.8)
                            .foregroundStyle(MeekerTheme.amber)
                        Spacer()
                        Text(activeStyle.shortName)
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

    private var whitePaperProgressCard: some View {
        let pct = max(5, min(99, whitePaper?.progressPercent ?? liveItem.whitePaperProgress ?? 8))
        let stage = whitePaper?.stageLabel ?? liveItem.whitePaperStage ?? "Initializing White Paper Studio..."
        let currentStatus = whitePaper?.status ?? liveItem.whitePaperStatus ?? .queued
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
                Text("\(pct)%")
                    .font(.caption.monospacedDigit().weight(.bold))
                    .foregroundStyle(MeekerTheme.amber)
            }

            ProgressView(value: Double(pct), total: 100)
                .tint(MeekerTheme.amber)

            Text(stage)
                .font(.caption.weight(.medium))
                .foregroundStyle(.primary)

            HStack(spacing: 6) {
                ForEach(stages, id: \.0) { label, st in
                    let active = currentStatus == st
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
        Task {
            await appModel?.upgradeToWhitePaper(liveItem, style: activeStyle)
            isStartingWhitePaper = false
        }
    }

    private var heroHeader: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(
                    isWhitePaperCompleted ? "WHITE PAPER · \(activeStyle.badgeLabel)" : "RESEARCH BRIEF",
                    systemImage: isWhitePaperCompleted ? "book.pages.fill" : "sparkles"
                )
                    .font(.caption2.weight(.bold))
                    .tracking(1.0)
                    .foregroundStyle(MeekerTheme.warmGold)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Spacer()
                if !displaySources.isEmpty {
                    Text("\(displaySources.count) src")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(.white.opacity(0.14), in: Capsule())
                        .foregroundStyle(.white)
                }
                let audioPlayer = AudioBriefPlayer.shared
                let listenId = "research-\(liveItem.id)"
                let isSpeaking = audioPlayer.isActive(id: listenId)
                let _ = audioPlayer.cacheGeneration
                let activeVoice = appModel?.preferences.voiceName ?? SharedStore.shared.load().preferences.voiceName
                let activeWP = isWhitePaperCompleted ? whitePaper : nil
                let listenScript = AudioBriefPlayer.researchScript(for: liveItem, whitePaper: activeWP)
                let isAudioReady = audioPlayer.isAudioCached(script: listenScript, style: "research", voiceName: activeVoice)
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

            Text(displayTitle)
                .font(.title2.weight(.bold))
                .foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)

            if let subtitle = whitePaper?.subtitle, !subtitle.isEmpty, isWhitePaperCompleted {
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.86))
                    .fixedSize(horizontal: false, vertical: true)
            }

            let figSummary = isWhitePaperCompleted
                ? " · \(whitePaper?.figureAssets.count ?? liveItem.whitePaperFigureCount ?? 0) visuals"
                : ""
            Text("Grounded with Gemini & Google Search · \(String(liveItem.updatedAt.prefix(10))) · \(readMinutes) min read (\(wordCount) words)\(figSummary)")
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.76))
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MeekerTheme.heroGradient, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private func exportErrorBanner(_ message: String) -> some View {
        Label(message, systemImage: "exclamationmark.triangle.fill")
            .font(.caption.weight(.medium))
            .foregroundStyle(MeekerTheme.coral)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(MeekerTheme.coral.opacity(0.1), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func duoContentsCard(proxy: ScrollViewProxy) -> some View {
        let sourcesCount = displaySources.count
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("TABLE OF CONTENTS", systemImage: "list.bullet.indent")
                    .font(.system(size: 10, weight: .bold))
                    .tracking(1.0)
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(jumpableSections.count + (sourcesCount > 0 ? 1 : 0))")
                    .font(.caption2.monospacedDigit().weight(.bold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 2)

            VStack(spacing: 6) {
                ForEach(Array(jumpableSections.enumerated()), id: \.element.id) { idx, slice in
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
        VStack(alignment: .leading, spacing: 6) {
            Text("Jump to Section")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(jumpableSections) { slice in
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
                    if !displaySources.isEmpty {
                        Button {
                            MeekerHaptics.lightTap()
                            withAnimation(.snappy) {
                                proxy.scrollTo("sources-card", anchor: .top)
                            }
                        } label: {
                            Label("Sources (\(displaySources.count))", systemImage: "safari")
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

    private var exportActionBar: some View {
        HStack(spacing: 10) {
            Menu {
                Button {
                    exportPDF(openQuickLook: true)
                } label: {
                    Label("Preview PDF (\(activeStyle.shortName))", systemImage: "doc.text.magnifyingglass")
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
                if let wp = whitePaper, isWhitePaperCompleted {
                    Button {
                        exportToGoogleDocs(wp)
                    } label: {
                        Label("Save as Google Doc (with Visuals)", systemImage: "doc.badge.arrow.up")
                    }
                    Button {
                        downloadBundleZip(wp)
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
                    isDownloadingBundle ? "Bundling..." : (copiedBanner ? "Copied MD" : (isWhitePaperCompleted ? "MD + Assets" : "Markdown")),
                    systemImage: isDownloadingBundle ? "arrow.down.circle" : (copiedBanner ? "checkmark" : (isWhitePaperCompleted ? "doc.zipper" : "doc.text"))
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
                let resolvedWP = await appModel?.ensureWhitePaperHydratedForExport(for: liveItem)
                appModel?.prefetchResearchAudio(for: liveItem, whitePaper: resolvedWP)

                let url: URL
                if let wp = resolvedWP {
                    let assets = appModel?.cachedAssetMap(for: wp) ?? [:]
                    url = try await ResearchPDFExporter.exportWhitePaperPDF(
                        report: wp,
                        assetsByFileName: assets,
                        style: chosenStyle
                    )
                } else {
                    url = try ResearchPDFExporter.exportPDF(for: liveItem, style: chosenStyle)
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

    private var duoGeneratingReaderPlaceholder: some View {
        let isSlides = artifactSummary.isGeneratingSlides && !isWhitePaperRunning
        let isSheet = artifactSummary.isGeneratingSheet && !isWhitePaperRunning && !isSlides
        let accent: Color = isSlides ? MeekerTheme.slidesGold : (isSheet ? MeekerTheme.sheetsGreen : MeekerTheme.amber)
        let title: String = {
            if isWhitePaperRunning { return "Writing Publication White Paper" }
            if isSlides { return "Building Google Slides Deck" }
            if isSheet { return "Building Google Sheet Workbook" }
            return "Researching with Gemini & Google Search"
        }()
        let pct: Int? = {
            if isWhitePaperRunning { return whitePaper?.progressPercent ?? liveItem.whitePaperProgress }
            if isSlides { return slidesReport?.googleSlidesProgress ?? liveItem.googleSlidesProgress }
            if isSheet { return sheetReport?.googleSheetProgress ?? liveItem.googleSheetProgress }
            return nil
        }()
        let stage: String = {
            if isWhitePaperRunning {
                return whitePaper?.stageLabel ?? liveItem.whitePaperStage ?? "Authoring sections, charts & citations..."
            }
            if isSlides {
                return slidesReport?.googleSlidesStage ?? Self.fallbackSlidesStage(for: slidesReport?.googleSlidesStatus ?? liveItem.googleSlidesStatus ?? .queued)
            }
            if isSheet {
                return sheetReport?.googleSheetStage ?? Self.fallbackSheetStage(for: sheetReport?.googleSheetStatus ?? liveItem.googleSheetStatus ?? .queued)
            }
            return "Gathering verified live web sources..."
        }()
        return VStack(spacing: 14) {
            ProgressView()
                .controlSize(.large)
                .tint(accent)
            Text(title)
                .font(.headline.weight(.bold))
                .foregroundStyle(.primary)
            Text(stage)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if let pct {
                VStack(spacing: 6) {
                    ProgressView(value: Double(max(5, min(99, pct))), total: 100)
                        .tint(accent)
                        .frame(maxWidth: 280)
                    Text("\(max(5, min(99, pct)))%")
                        .font(.caption.monospacedDigit().weight(.bold))
                        .foregroundStyle(accent)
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
                .stroke(accent.opacity(0.24), lineWidth: 1)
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

    // MARK: - Google Slides Studio Card (Nano Banana Visual Deck)

    private func googleSlidesStudioCard(wp: WhitePaperReport?) -> some View {
        let slidesGold = MeekerTheme.slidesGold
        let isRunning = isStartingGoogleSlides || wp?.isGeneratingGoogleSlides == true || liveItem.isGeneratingGoogleSlides
        let hasCompleted = !isRunning && (wp?.hasCompletedGoogleSlides == true || liveItem.hasCompletedGoogleSlides)
        let slideCount = wp?.googleSlidesCount ?? liveItem.googleSlidesCount ?? chosenSlideCount ?? 10
        let visualCount = wp?.googleSlidesVisualCount ?? 0
        let currentStatus = wp?.googleSlidesStatus ?? liveItem.googleSlidesStatus ?? .queued
        let slidesURLString = wp?.googleSlidesUrl ?? liveItem.googleSlidesUrl
        let stages: [(String, WhitePaperSlidesStatus)] = [
            ("SCQA & Critic", .planning),
            ("Art & Charts", .illustrating),
            ("Slides & QA", .building),
        ]

        let visualSuffix = visualCount > 0 ? " · \(visualCount) visuals" : ""
        let styleLabel = (wp?.googleSlidesStyle ?? chosenSlidesStyle).shortName
        let modeLabel = (wp?.googleSlidesMode ?? chosenSlidesDeckMode).shortName
        let qaCount = wp?.googleSlidesQaFixes ?? 0
        let qaSuffix = qaCount > 0 ? " · Vision QA" : ""
        let subtitleText = hasCompleted
            ? "\(slideCount) slides\(visualSuffix) · \(modeLabel) · \(styleLabel)\(qaSuffix)"
            : "15 executive layouts, 2-pass SCQA critic, Nano Banana Art Bible, on-demand charts & Multimodal Vision QA."

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "play.rectangle.on.rectangle.fill")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(slidesGold)
                    .padding(.top, 2)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(hasCompleted ? "Saved to Google Slides" : "Google Slides Studio")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.primary)
                        Text("Nano Banana")
                            .font(.system(size: 9, weight: .bold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(slidesGold.opacity(0.16), in: Capsule())
                            .foregroundStyle(slidesGold)
                    }

                    Text(subtitleText)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 4)

                // Quick Deck Mode & Theme switcher pills for slides deck
                if !isRunning {
                    HStack(spacing: 5) {
                        Menu {
                            ForEach(SlideDeckMode.allCases) { mode in
                                Button {
                                    MeekerHaptics.lightTap()
                                    selectedSlidesDeckModeOverride = mode
                                } label: {
                                    if mode == chosenSlidesDeckMode {
                                        Label("\(mode.displayName) (\(mode.slideRangeLabel))", systemImage: "checkmark")
                                    } else {
                                        Text("\(mode.displayName) (\(mode.slideRangeLabel))")
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: chosenSlidesDeckMode.iconName)
                                    .font(.system(size: 9))
                                Text(chosenSlidesDeckMode.shortName)
                                    .font(.system(size: 10, weight: .semibold))
                            }
                            .padding(.horizontal, 7)
                            .padding(.vertical, 4)
                            .background(slidesGold.opacity(0.13), in: Capsule())
                            .foregroundStyle(slidesGold)
                        }
                        .accessibilityLabel("Choose Google Slides deck mode")

                        Menu {
                            Button {
                                MeekerHaptics.lightTap()
                                selectedSlideCountOverride = 0
                            } label: {
                                if chosenSlideCount == nil {
                                    Label("Auto (\(chosenSlidesDeckMode.slideRangeLabel))", systemImage: "checkmark")
                                } else {
                                    Text("Auto (\(chosenSlidesDeckMode.slideRangeLabel))")
                                }
                            }
                            ForEach([10, 15, 20, 25, 30], id: \.self) { count in
                                Button {
                                    MeekerHaptics.lightTap()
                                    selectedSlideCountOverride = count
                                } label: {
                                    if chosenSlideCount == count {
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
                                Text(chosenSlideCount.map { "\($0)p" } ?? "Auto")
                                    .font(.system(size: 10, weight: .semibold))
                            }
                            .padding(.horizontal, 7)
                            .padding(.vertical, 4)
                            .background(Color.primary.opacity(0.06), in: Capsule())
                            .foregroundStyle(.secondary)
                        }
                        .accessibilityLabel("Choose target slide count")

                        Menu {
                            ForEach(ReportStyle.allCases, id: \.self) { st in
                                Button {
                                    MeekerHaptics.lightTap()
                                    selectedSlidesStyleOverride = st
                                } label: {
                                    if st == chosenSlidesStyle {
                                        Label(st.displayName, systemImage: "checkmark")
                                    } else {
                                        Text(st.displayName)
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "paintbrush.pointed.fill")
                                    .font(.system(size: 9))
                                Text(chosenSlidesStyle.shortName)
                                    .font(.system(size: 10, weight: .semibold))
                            }
                            .padding(.horizontal, 7)
                            .padding(.vertical, 4)
                            .background(Color.primary.opacity(0.06), in: Capsule())
                            .foregroundStyle(.secondary)
                        }
                        .accessibilityLabel("Choose Google Slides theme")
                    }
                }

                if hasCompleted && !isRunning {
                    Button {
                        triggerGoogleSlidesBuild(force: true)
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Regenerate Google Slides deck")
                }
            }

            if isRunning {
                let pct = max(5, min(99, wp?.googleSlidesProgress ?? liveItem.googleSlidesProgress ?? 8))
                let stageText = wp?.googleSlidesStage ?? Self.fallbackSlidesStage(for: currentStatus)
                VStack(alignment: .leading, spacing: 7) {
                    ProgressView(value: Double(pct), total: 100)
                        .tint(slidesGold)

                    HStack {
                        Text(stageText)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                        Spacer()
                        Text("\(pct)%")
                            .font(.caption2.monospacedDigit().weight(.bold))
                            .foregroundStyle(slidesGold)
                    }

                    HStack(spacing: 6) {
                        ForEach(stages, id: \.0) { label, st in
                            let active = currentStatus == st
                            Text(label)
                                .font(.system(size: 9.5, weight: active ? .bold : .medium))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(active ? slidesGold : Color.primary.opacity(0.06), in: Capsule())
                                .foregroundStyle(active ? .white : .secondary)
                        }
                    }

                    Text("Building in the cloud (~40–70s). You can keep using Meeker — we'll notify you when your deck is ready in Google Slides.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            } else if let slidesURLString, let slidesURL = URL(string: slidesURLString), hasCompleted {
                HStack(spacing: 8) {
                    Link(destination: slidesURL) {
                        Label("Open in Google Slides", systemImage: "arrow.up.right.square.fill")
                            .font(.caption.weight(.bold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                            .background(slidesGold, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                            .foregroundStyle(.white)
                    }

                    if let wp {
                        Button {
                            activeRefineTarget = .slides(wp)
                        } label: {
                            Label("Refine", systemImage: "sparkles")
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 9)
                                .background(slidesGold.opacity(0.14), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                                .foregroundStyle(slidesGold)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Refine Google Slides deck")
                    }

                    if let folderString = wp?.googleSlidesFolderUrl, let folderURL = URL(string: folderString) {
                        Link(destination: folderURL) {
                            Image(systemName: "folder.fill")
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 11)
                                .padding(.vertical, 9)
                                .background(slidesGold.opacity(0.14), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                                .foregroundStyle(slidesGold)
                        }
                        .accessibilityLabel("Open Meeker Presentations folder in Drive")
                    }
                }
            } else {
                Button {
                    triggerGoogleSlidesBuild(force: false)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "sparkles.rectangle.stack.fill")
                        Text("Create Google Slides Deck")
                    }
                    .font(.caption.weight(.bold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9.5)
                    .background(slidesGold, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .disabled(isRunning)

                if let err = googleSlidesError ?? wp?.googleSlidesError, !err.isEmpty {
                    Text(err)
                        .font(.caption2)
                        .foregroundStyle(MeekerTheme.coral)
                        .fixedSize(horizontal: false, vertical: true)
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

    private func triggerGoogleSlidesBuild(force: Bool) {
        guard !isStartingGoogleSlides else { return }
        googleSlidesError = nil
        exportError = nil
        isStartingGoogleSlides = true
        let targetItem = liveItem
        let targetWP = isWhitePaperCompleted ? whitePaper : nil
        let style = chosenSlidesStyle
        let deckMode = chosenSlidesDeckMode
        Task {
            defer { isStartingGoogleSlides = false }
            do {
                guard let appModel else { throw ResearchPDFExporter.ExportError.renderFailed }
                try await appModel.startGoogleSlidesDeck(
                    for: targetItem,
                    report: targetWP,
                    style: style,
                    deckMode: deckMode,
                    targetSlideCount: chosenSlideCount,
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

    private func googleSheetsStudioCard(wp: WhitePaperReport?) -> some View {
        let sheetsGreen = MeekerTheme.sheetsGreen
        let isRunning = isStartingGoogleSheet || wp?.isGeneratingGoogleSheet == true || liveItem.isGeneratingGoogleSheet
        let hasCompleted = !isRunning && (wp?.hasCompletedGoogleSheet == true || liveItem.hasCompletedGoogleSheet)
        let tabCount = wp?.googleSheetTabCount ?? liveItem.googleSheetTabCount ?? 2
        let rowCount = wp?.googleSheetRowCount ?? 0
        let currentStatus = wp?.googleSheetStatus ?? liveItem.googleSheetStatus ?? .queued
        let sheetURLString = wp?.googleSheetUrl ?? liveItem.googleSheetUrl
        let stages: [(String, WhitePaperSheetStatus)] = [
            ("Data", .researching),
            ("Schema & Formulas", .structuring),
            ("Sheets", .building),
        ]

        let rowSuffix = rowCount > 0 ? " · \(rowCount) rows" : ""
        let subtitleText = hasCompleted
            ? "\(tabCount) tab\(tabCount == 1 ? "" : "s")\(rowSuffix) · live formulas & verified sources"
            : "Structured multi-tab workbook with frozen headers, zebra rows, live =SUM/=AVERAGE formulas & verified source links."

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "tablecells.fill")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(sheetsGreen)
                    .padding(.top, 2)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(hasCompleted ? "Saved to Google Sheets" : "Google Sheets Studio")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.primary)
                        Text("Formulas")
                            .font(.system(size: 9, weight: .bold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(sheetsGreen.opacity(0.16), in: Capsule())
                            .foregroundStyle(sheetsGreen)
                    }

                    Text(subtitleText)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 4)

                if hasCompleted && !isRunning {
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

            if isRunning {
                let pct = max(6, min(99, wp?.googleSheetProgress ?? liveItem.googleSheetProgress ?? 12))
                let stageText = wp?.googleSheetStage ?? Self.fallbackSheetStage(for: currentStatus)
                VStack(alignment: .leading, spacing: 7) {
                    ProgressView(value: Double(pct), total: 100)
                        .tint(sheetsGreen)

                    HStack {
                        Text(stageText)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                        Spacer()
                        Text("\(pct)%")
                            .font(.caption2.monospacedDigit().weight(.bold))
                            .foregroundStyle(sheetsGreen)
                    }

                    HStack(spacing: 6) {
                        ForEach(stages, id: \.0) { label, st in
                            let active = currentStatus == st
                            Text(label)
                                .font(.system(size: 9.5, weight: active ? .bold : .medium))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(active ? sheetsGreen : Color.primary.opacity(0.06), in: Capsule())
                                .foregroundStyle(active ? .white : .secondary)
                        }
                    }

                    Text("Building in the cloud (~15–30s). Safe to leave — we'll notify you when your workbook is saved in Meeker Sheets.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            } else if let sheetURLString, let sheetURL = URL(string: sheetURLString), hasCompleted {
                HStack(spacing: 8) {
                    Link(destination: sheetURL) {
                        Label("Open in Google Sheets", systemImage: "arrow.up.right.square.fill")
                            .font(.caption.weight(.bold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                            .background(sheetsGreen, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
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
                                .background(sheetsGreen.opacity(0.14), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                                .foregroundStyle(sheetsGreen)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Refine Google Sheet")
                    }

                    if let folderString = wp?.googleSheetFolderUrl, let folderURL = URL(string: folderString) {
                        Link(destination: folderURL) {
                            Image(systemName: "folder.fill")
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 11)
                                .padding(.vertical, 9)
                                .background(sheetsGreen.opacity(0.14), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                                .foregroundStyle(sheetsGreen)
                        }
                        .accessibilityLabel("Open Meeker Sheets folder in Drive")
                    }
                }
            } else {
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
                    .background(sheetsGreen, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .disabled(isRunning)

                if let err = googleSheetError ?? wp?.googleSheetError, !err.isEmpty {
                    Text(err)
                        .font(.caption2)
                        .foregroundStyle(MeekerTheme.coral)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(sheetsGreen.opacity(hasCompleted || isRunning ? 0.34 : 0.16), lineWidth: 1)
        )
    }

    private func triggerGoogleSheetBuild(force: Bool) {
        guard !isStartingGoogleSheet else { return }
        googleSheetError = nil
        exportError = nil
        isStartingGoogleSheet = true
        let targetItem = liveItem
        let targetWP = isWhitePaperCompleted ? whitePaper : nil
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

    // MARK: - Google Docs & Drive Export Card

    private func googleDocsCard(_ wp: WhitePaperReport) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "doc.richtext.fill")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(MeekerTheme.cobalt)
                VStack(alignment: .leading, spacing: 1) {
                    Text(wp.googleDocUrl != nil ? "Saved to Google Docs" : "Google Docs & Drive")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.primary)
                    Text(
                        wp.googleDocUrl != nil
                            ? "Full white paper with embedded charts & visuals in Drive"
                            : "Save as a native Google Doc with charts & images in Drive"
                    )
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                }
                Spacer()
                if wp.googleDocUrl != nil {
                    Button {
                        exportToGoogleDocs(wp)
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
                    .accessibilityLabel("Re-export fresh copy to Google Docs")
                }
            }

            if let docURLString = wp.googleDocUrl, let docURL = URL(string: docURLString) {
                HStack(spacing: 8) {
                    Link(destination: docURL) {
                        Label("Open in Google Docs", systemImage: "arrow.up.right.square.fill")
                            .font(.caption.weight(.bold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                            .background(MeekerTheme.cobalt, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                            .foregroundStyle(.white)
                    }

                    if let folderString = wp.googleDriveFolderUrl, let folderURL = URL(string: folderString) {
                        Link(destination: folderURL) {
                            Label("Assets", systemImage: "folder.fill")
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 9)
                                .background(MeekerTheme.cobalt.opacity(0.12), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                                .foregroundStyle(MeekerTheme.cobalt)
                        }
                    }
                }
            } else {
                Button {
                    exportToGoogleDocs(wp)
                } label: {
                    HStack(spacing: 6) {
                        if isExportingGoogleDoc {
                            ProgressView()
                                .controlSize(.small)
                                .tint(.white)
                            Text("Saving Doc & Visuals to Drive...")
                        } else {
                            Image(systemName: "doc.badge.arrow.up.fill")
                            Text("Save to Google Docs")
                        }
                    }
                    .font(.caption.weight(.bold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .background(MeekerTheme.cobalt, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .disabled(isExportingGoogleDoc)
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

    private func exportToGoogleDocs(_ wp: WhitePaperReport) {
        guard !isExportingGoogleDoc else { return }
        exportError = nil
        isExportingGoogleDoc = true
        let chosenStyle = activeStyle
        Task {
            defer { isExportingGoogleDoc = false }
            do {
                guard let appModel else { throw ResearchPDFExporter.ExportError.renderFailed }
                _ = try await appModel.exportWhitePaperToGoogleDocs(report: wp, style: chosenStyle)
            } catch {
                MeekerHaptics.warning()
                exportError = "Google Docs export: \(error.localizedDescription)"
            }
        }
    }

    // MARK: - Full White Paper Audio Studio Card

    private func fullAudioStudioCard(_ wp: WhitePaperReport) -> some View {
        let player = AudioBriefPlayer.shared
        let audioId = "full-audio-\(wp.id)"
        let isThisActive = player.isActive(id: audioId)
        let isThisPlaying = player.isCurrentlyPlaying(id: audioId)
        let voiceLabel = wp.fullAudioVoiceName ?? appModel?.preferences.voiceName ?? "Aoede"
        let estMins = max(3, Int((Double(max(wp.wordCount, wordCount)) / 160.0).rounded()))

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "headphones.circle.fill")
                    .font(.title3)
                    .foregroundStyle(MeekerTheme.amber)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Full White Paper Audio")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.primary)
                    Text(
                        wp.hasCompletedFullAudio
                            ? "\(wp.formattedFullAudioDuration ?? "~\(estMins) min") · \(voiceLabel) · M4A Audiobook"
                            : "Narrate the entire paper (~\(estMins) min) with \(voiceLabel) & save offline"
                    )
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                }
                Spacer()
                if wp.hasCompletedFullAudio && !wp.isGeneratingFullAudio {
                    Button {
                        triggerFullAudioGeneration(wp, force: true)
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

            if wp.isGeneratingFullAudio || liveItem.isGeneratingFullAudio || isStartingFullAudio {
                let pct = max(4, min(99, wp.fullAudioProgress ?? liveItem.fullAudioProgress ?? 6))
                VStack(alignment: .leading, spacing: 6) {
                    ProgressView(value: Double(pct), total: 100)
                        .tint(MeekerTheme.amber)
                    HStack {
                        Text(wp.fullAudioStage ?? "Narrating white paper chapters...")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer()
                        Text("\(pct)%")
                            .font(.caption2.monospacedDigit().weight(.bold))
                            .foregroundStyle(MeekerTheme.amber)
                    }
                }
            } else if wp.hasCompletedFullAudio || liveItem.hasCompletedFullAudio {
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
                            Text(isThisPlaying ? "Pause" : (isThisActive && player.isPaused ? "Resume" : "Play Full"))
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
                                Image(systemName: "arrow.down.circle.fill")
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
                    .accessibilityLabel("Download full white paper audio file to device")
                }
            } else {
                let inlineAudioErr = fullAudioError ?? wp.fullAudioError
                if let err = inlineAudioErr, !err.isEmpty {
                    Label(err, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(MeekerTheme.coral)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Button {
                    triggerFullAudioGeneration(wp, force: false)
                } label: {
                    Label("Render Full Paper Audio (M4A)", systemImage: "waveform.badge.plus")
                        .font(.caption.weight(.bold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(MeekerTheme.amber.opacity(0.16), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                        .foregroundStyle(MeekerTheme.amber)
                }
                .buttonStyle(.plain)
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

    private func triggerFullAudioGeneration(_ wp: WhitePaperReport, force: Bool) {
        guard !isStartingFullAudio else { return }
        exportError = nil
        fullAudioError = nil
        isStartingFullAudio = true
        Task {
            defer { isStartingFullAudio = false }
            do {
                guard let appModel else { throw ResearchPDFExporter.ExportError.renderFailed }
                try await appModel.startFullWhitePaperAudio(report: wp, force: force)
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
        switch target {
        case .slides(let report):
            googleSlidesError = nil
            try await appModel.refineGoogleSlidesDeck(
                for: liveItem,
                report: report,
                instructions: instructions,
                style: chosenSlidesStyle,
                deckMode: chosenSlidesDeckMode,
                targetSlideCount: chosenSlideCount
            )
        case .sheet(let report):
            googleSheetError = nil
            try await appModel.refineGoogleSheet(
                for: liveItem,
                report: report,
                instructions: instructions,
                style: activeStyle
            )
        case .whitePaper(let report):
            exportError = nil
            try await appModel.refineWhitePaper(
                for: liveItem,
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
    case whitePaper(WhitePaperReport)

    var id: String {
        switch self {
        case .slides(let r): return "slides-\(r.id)"
        case .sheet(let r): return "sheet-\(r.id)"
        case .whitePaper(let r): return "wp-\(r.id)"
        }
    }

    var title: String {
        switch self {
        case .slides: return "Refine Google Slides"
        case .sheet: return "Refine Google Sheet"
        case .whitePaper: return "Refine White Paper"
        }
    }

    var subtitle: String {
        switch self {
        case .slides:
            return "Describe changes to specific slides, visuals, charts, tone, or length. Meeker updates your deck in place — same Google Slides link."
        case .sheet:
            return "Ask for new columns, live formulas, forecasts, comparisons, or extra tabs. Meeker updates your spreadsheet in place — same Drive link."
        case .whitePaper:
            return "Ask to expand a section, add a quantitative chart, adjust tone, or update figures with live Google Search."
        }
    }

    var accent: Color {
        switch self {
        case .slides: return Color(red: 0.85, green: 0.54, blue: 0.06)
        case .sheet: return Color(red: 0.08, green: 0.56, blue: 0.34)
        case .whitePaper: return MeekerTheme.amber
        }
    }

    var placeholder: String {
        switch self {
        case .slides: return "e.g., Make slide 12 more visual, add a slide on nuclear fusion, and tighten bullets."
        case .sheet: return "e.g., Add a 2027 forecast column with growth formulas and a tab comparing charging networks."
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
    let onSubmit: (String) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var instructions = ""
    @State private var isSubmitting = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(target.subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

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
