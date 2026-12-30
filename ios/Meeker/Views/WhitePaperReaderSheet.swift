@preconcurrency import MarkdownUI
import MeekerCore
import QuickLook
import SwiftUI
import UIKit

// MARK: - Flat Reader Snapshots (Zero arm64 Release Stack Bloat)

private struct WhitePaperReaderSnapshot: Sendable {
    let reportId: String
    let reportTitle: String
    let reportSubtitle: String?
    let reportAbstract: String
    let primaryMarkdown: String
    let reportStyle: ReportStyle
    let reportVoice: EditorialVoice?
    let citationCoverage: Double?
    let qualityScore: Int?
    let updatedDateLabel: String
    let variants: [WhitePaperVariant]
    let activeReportVariantId: String?
    let defaultActiveVariantId: String?
    let keyMetrics: [WhitePaperMetric]
    let coverAsset: WhitePaperAsset?
    let assets: [WhitePaperAsset]
    let sources: [GroundingSource]

    @inline(never)
    static func from(report: borrowing WhitePaperReport) -> WhitePaperReaderSnapshot {
        let variants = report.effectiveWhitePaperVariants
        let rawDate = report.updatedAt.isEmpty ? report.createdAt : report.updatedAt
        let dateLabel = String(rawDate.prefix(10))
        let metrics = report.keyMetrics ?? []
        return WhitePaperReaderSnapshot(
            reportId: report.id,
            reportTitle: report.title,
            reportSubtitle: report.subtitle,
            reportAbstract: report.abstract,
            primaryMarkdown: report.markdown,
            reportStyle: report.style,
            reportVoice: report.editorialVoice,
            citationCoverage: report.citationCoverage,
            qualityScore: report.qualityScore,
            updatedDateLabel: dateLabel,
            variants: variants,
            activeReportVariantId: report.whitePaperActiveVariantId,
            defaultActiveVariantId: report.activeWhitePaperVariant?.id,
            keyMetrics: metrics,
            coverAsset: report.coverAsset,
            assets: report.assets,
            sources: report.sources
        )
    }

    func resolveVariant(selectedId: String?, initialId: String?) -> WhitePaperVariant? {
        if let selectedId,
           let matched = variants.first(where: { $0.id == selectedId }) {
            return matched
        }
        if let initialId,
           let matched = variants.first(where: { $0.id == initialId }) {
            return matched
        }
        if let defaultId = defaultActiveVariantId,
           let matched = variants.first(where: { $0.id == defaultId }) {
            return matched
        }
        return variants.last ?? variants.first
    }

    func canUsePrimaryMarkdownDirectly(for variant: WhitePaperVariant) -> Bool {
        let trimmedPrimary = primaryMarkdown.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPrimary.isEmpty else { return false }
        let assetId = variant.markdownAssetId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if assetId.isEmpty {
            return true
        }
        let activeId = activeReportVariantId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !activeId.isEmpty && variant.id == activeId {
            return true
        }
        if activeId.isEmpty && variant.id == "wpv_primary" {
            return true
        }
        return false
    }
}

private struct WhitePaperMarkdownParseKey: Equatable, Sendable {
    let markdown: String
    let assetSignature: [String]
}

private struct ParsedWhitePaperMarkdown: Sendable {
    let key: WhitePaperMarkdownParseKey
    let wordCount: Int
    let readMinutes: Int
    let sections: [MarkdownSectionSlice]
    let jumpSections: [MarkdownSectionSlice]
    let blocksBySectionId: [String: [WhitePaperContentBlock]]

    @inline(never)
    static func parse(
        markdown: String,
        assets: [WhitePaperAsset],
        fallbackWordCount: Int,
        fallbackReadMinutes: Int
    ) -> ParsedWhitePaperMarkdown {
        let signature = assets.map { "\($0.id)|\($0.fileName)|\($0.caption)" }
        let key = WhitePaperMarkdownParseKey(markdown: markdown, assetSignature: signature)
        let computedWords = MarkdownExporter.wordCount(markdown)
        let wordCount = computedWords > 0 ? computedWords : fallbackWordCount
        let readMinutes: Int = {
            if computedWords > 0 {
                return ResearchMarkdownHTMLConverter.estimatedReadMinutes(for: markdown)
            }
            return max(1, fallbackReadMinutes)
        }()
        let sections = ResearchMarkdownHTMLConverter.splitSections(markdown)
        let jumpSections = sections.filter { $0.heading != nil }
        var blocksBySectionId: [String: [WhitePaperContentBlock]] = [:]
        blocksBySectionId.reserveCapacity(sections.count)
        for slice in sections {
            blocksBySectionId[slice.id] = ResearchMarkdownHTMLConverter.splitSectionContentBlocks(
                slice.markdown,
                assets: assets,
                sectionId: slice.id
            )
        }
        return ParsedWhitePaperMarkdown(
            key: key,
            wordCount: wordCount,
            readMinutes: readMinutes,
            sections: sections,
            jumpSections: jumpSections,
            blocksBySectionId: blocksBySectionId
        )
    }
}

private struct WhitePaperReaderDisplayModel: Sendable {
    let activeVariant: WhitePaperVariant?
    let activeVariantId: String?
    let title: String
    let subtitle: String?
    let abstract: String
    let style: ReportStyle
    let voice: EditorialVoice?
    let theme: VisualThemePreset
    let lengthPreset: WhitePaperLengthPreset?
    let markdown: String
    let fallbackWordCount: Int
    let fallbackReadMinutes: Int
    let isLoadingVariant: Bool

    @inline(never)
    static func resolve(
        snapshot: WhitePaperReaderSnapshot,
        selectedVariantId: String?,
        initialVariantId: String?,
        loadedMarkdownByVariant: [String: String],
        loadingVariantId: String?
    ) -> WhitePaperReaderDisplayModel {
        let variant = snapshot.resolveVariant(selectedId: selectedVariantId, initialId: initialVariantId)
        let activeId = variant?.id

        let resolvedMarkdown: String
        let isLoading: Bool
        if let variant {
            if let cached = loadedMarkdownByVariant[variant.id],
               !cached.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                resolvedMarkdown = cached
                isLoading = false
            } else if snapshot.canUsePrimaryMarkdownDirectly(for: variant) {
                resolvedMarkdown = snapshot.primaryMarkdown
                isLoading = false
            } else if loadingVariantId == variant.id {
                resolvedMarkdown = ""
                isLoading = true
            } else {
                // Fallback gracefully to report.markdown if variant fetch returned empty
                resolvedMarkdown = snapshot.primaryMarkdown
                isLoading = false
            }
        } else {
            resolvedMarkdown = snapshot.primaryMarkdown
            isLoading = false
        }

        let resolvedStyle: ReportStyle = {
            if let raw = variant?.style, let parsed = ReportStyle(rawValue: raw) {
                return parsed
            }
            return snapshot.reportStyle
        }()

        let resolvedVoice: EditorialVoice? = {
            if let raw = variant?.editorialVoice, let parsed = EditorialVoice(rawValue: raw) {
                return parsed
            }
            return snapshot.reportVoice
        }()

        let resolvedTheme: VisualThemePreset = {
            if let variant {
                let theme = variant.visualTheme
                if resolvedStyle == .tufte && theme.baseStyle != .tufte {
                    return VisualThemePreset.defaultTheme(for: .tufte)
                }
                return theme
            }
            return VisualThemePreset.defaultTheme(for: resolvedStyle)
        }()

        let resolvedLength: WhitePaperLengthPreset? = {
            guard let raw = variant?.lengthPreset?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !raw.isEmpty else {
                return nil
            }
            return WhitePaperLengthPreset(rawValue: raw)
        }()

        let titleText: String = {
            let vTitle = variant?.title.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !vTitle.isEmpty { return vTitle }
            return snapshot.reportTitle.isEmpty ? "White Paper" : snapshot.reportTitle
        }()

        let subtitleText: String? = {
            let vSub = variant?.subtitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !vSub.isEmpty { return vSub }
            let rSub = snapshot.reportSubtitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return rSub.isEmpty ? nil : rSub
        }()

        let abstractText: String = {
            let vAbs = variant?.abstract.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !vAbs.isEmpty { return vAbs }
            return snapshot.reportAbstract.trimmingCharacters(in: .whitespacesAndNewlines)
        }()

        return WhitePaperReaderDisplayModel(
            activeVariant: variant,
            activeVariantId: activeId,
            title: titleText,
            subtitle: subtitleText,
            abstract: abstractText,
            style: resolvedStyle,
            voice: resolvedVoice,
            theme: resolvedTheme,
            lengthPreset: resolvedLength,
            markdown: resolvedMarkdown,
            fallbackWordCount: variant?.wordCount ?? 0,
            fallbackReadMinutes: max(1, variant?.estimatedReadMinutes ?? 1),
            isLoadingVariant: isLoading
        )
    }
}

// MARK: - Dedicated Full-Screen White Paper Reader Sheet (v2.8.0)

struct WhitePaperReaderSheet: View {
    @Environment(MeekerAppModel.self) private var model: MeekerAppModel?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let report: WhitePaperReport
    let initialVariantId: String?
    let onCreateNewStyle: () -> Void
    let onShareWebReader: () -> Void

    @State private var selectedVariantId: String?
    @State private var loadedMarkdownByVariant: [String: String] = [:]
    @State private var loadingVariantId: String?
    @State private var variantFetchError: String?

    @State private var isExportingPDF = false
    @State private var pdfExportError: String?
    @State private var previewPDFURL: URL?
    @State private var shareFileURL: URL?
    @State private var showStyleChooserForPDF = false
    @State private var lightboxAsset: WhitePaperAsset?
    @State private var parsedMarkdown: ParsedWhitePaperMarkdown?

    init(
        report: WhitePaperReport,
        initialVariantId: String? = nil,
        onCreateNewStyle: @escaping () -> Void,
        onShareWebReader: @escaping () -> Void
    ) {
        self.report = report
        self.initialVariantId = initialVariantId
        self.onCreateNewStyle = onCreateNewStyle
        self.onShareWebReader = onShareWebReader
        _selectedVariantId = State(initialValue: initialVariantId)
    }

    @inline(never)
    private func liveSnapshotIfPresent() -> WhitePaperReaderSnapshot? {
        guard let activeModel = model,
              let idx = activeModel.whitePaperReports.index(forKey: report.id) else {
            return nil
        }
        return WhitePaperReaderSnapshot.from(report: activeModel.whitePaperReports.values[idx])
    }

    @inline(never)
    private func makeSnapshot() -> WhitePaperReaderSnapshot {
        if let liveSnap = liveSnapshotIfPresent() {
            return liveSnap
        }
        return WhitePaperReaderSnapshot.from(report: report)
    }

    @inline(never)
    private func preloadAssetsForLiveReport() async {
        guard let activeModel = model else { return }
        if let idx = activeModel.whitePaperReports.index(forKey: report.id) {
            let live = activeModel.whitePaperReports.values[idx]
            await activeModel.preloadWhitePaperAssets(for: live)
        } else {
            await activeModel.preloadWhitePaperAssets(for: report)
        }
    }

    var body: some View {
        let snapshot = makeSnapshot()
        let display = WhitePaperReaderDisplayModel.resolve(
            snapshot: snapshot,
            selectedVariantId: selectedVariantId,
            initialVariantId: initialVariantId,
            loadedMarkdownByVariant: loadedMarkdownByVariant,
            loadingVariantId: loadingVariantId
        )
        let parseKey = WhitePaperMarkdownParseKey(
            markdown: display.markdown,
            assetSignature: snapshot.assets.map { "\($0.id)|\($0.fileName)|\($0.caption)" }
        )
        let hasCurrentParse = parsedMarkdown?.key == parseKey
        let activeParsed = hasCurrentParse ? parsedMarkdown : nil
        let activeWordCount = activeParsed?.wordCount ?? display.fallbackWordCount
        let activeReadMinutes = activeParsed?.readMinutes ?? display.fallbackReadMinutes
        let activeSections = activeParsed?.sections ?? []
        let activeJumpSections = activeParsed?.jumpSections ?? []
        let activeBlocksBySectionId = activeParsed?.blocksBySectionId ?? [:]
        let isParsingNewMarkdown = !display.isLoadingVariant && !display.markdown.isEmpty && !hasCurrentParse

        NavigationStack {
            VStack(spacing: 0) {
                if snapshot.variants.count > 1 {
                    WhitePaperVariantSwitcherStrip(
                        variants: snapshot.variants,
                        activeVariantId: display.activeVariantId,
                        loadingVariantId: loadingVariantId,
                        onSelect: { variant in
                            selectVariant(variant, snapshot: snapshot)
                        }
                    )
                    Divider().opacity(0.45)
                }

                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            if let err = pdfExportError ?? variantFetchError, !err.isEmpty {
                                WhitePaperReaderErrorBanner(message: err) {
                                    pdfExportError = nil
                                    variantFetchError = nil
                                }
                            }

                            WhitePaperReaderHeroCard(
                                title: display.title,
                                subtitle: display.subtitle,
                                abstract: display.abstract,
                                style: display.style,
                                voice: display.voice,
                                theme: display.theme,
                                lengthPreset: display.lengthPreset,
                                wordCount: activeWordCount,
                                readMinutes: activeReadMinutes,
                                updatedDateLabel: snapshot.updatedDateLabel,
                                sourcesCount: snapshot.sources.count,
                                citationCoverage: snapshot.citationCoverage,
                                qualityScore: snapshot.qualityScore
                            )

                            if let model, !display.isLoadingVariant {
                                WhitePaperListenButton(
                                    model: model, reportId: snapshot.reportId,
                                    editionId: display.activeVariantId, title: display.title,
                                    summary: display.abstract.isEmpty ? String(display.markdown.prefix(900)) : display.abstract
                                )
                            }

                            if let cover = snapshot.coverAsset {
                                WhitePaperReaderCoverBanner(
                                    reportId: snapshot.reportId,
                                    coverAsset: cover,
                                    payload: model?.whitePaperAssetPayload(reportId: snapshot.reportId, asset: cover),
                                    onTap: {
                                        MeekerHaptics.lightTap()
                                        lightboxAsset = cover
                                    }
                                )
                            }

                            if !snapshot.keyMetrics.isEmpty {
                                WhitePaperReaderMetricsGrid(metrics: snapshot.keyMetrics)
                            }

                            if !activeJumpSections.isEmpty {
                                WhitePaperReaderTOCSection(
                                    jumpSections: activeJumpSections,
                                    sourcesCount: snapshot.sources.count,
                                    onJumpToSection: { sectionId in
                                        MeekerHaptics.lightTap()
                                        withAnimation(reduceMotion ? nil : .snappy) {
                                            proxy.scrollTo(sectionId, anchor: .top)
                                        }
                                    },
                                    onJumpToSources: {
                                        MeekerHaptics.lightTap()
                                        withAnimation(reduceMotion ? nil : .snappy) {
                                            proxy.scrollTo("reader-sources-card", anchor: .top)
                                        }
                                    }
                                )
                            }

                            WhitePaperReaderBodySection(
                                reportId: snapshot.reportId,
                                sections: activeSections,
                                blocksBySectionId: activeBlocksBySectionId,
                                isLoadingVariant: display.isLoadingVariant || isParsingNewMarkdown,
                                loadingStyleName: display.style.displayName,
                                omitFigureNumbers: display.style == .tufte,
                                payloadForAsset: { asset in
                                    model?.whitePaperAssetPayload(reportId: snapshot.reportId, asset: asset)
                                },
                                isAssetLoading: { asset in
                                    model?.whitePaperLoadingAssetKeys.contains("\(snapshot.reportId)::\(asset.id)") == true
                                },
                                onTapFigure: { asset in
                                    MeekerHaptics.lightTap()
                                    lightboxAsset = asset
                                }
                            )

                            if !snapshot.sources.isEmpty {
                                WhitePaperReaderSourcesCard(sources: snapshot.sources)
                                    .id("reader-sources-card")
                            }

                            WhitePaperReaderFooterCTACard(
                                variantCount: snapshot.variants.count,
                                onCreateNewStyle: {
                                    MeekerHaptics.lightTap()
                                    onCreateNewStyle()
                                }
                            )
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 14)
                        .padding(.bottom, 36)
                    }
                }
            }
            .background(MeekerTheme.groupedBackground)
            .navigationTitle("White Paper")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") {
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }

                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        MeekerHaptics.lightTap()
                        onCreateNewStyle()
                    } label: {
                        Text("+ New Style")
                            .font(.caption.weight(.bold))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(MeekerTheme.amber.opacity(0.15), in: Capsule())
                            .foregroundStyle(MeekerTheme.amber)
                            .higTouchTarget()
                    }
                    .buttonStyle(.plain)
                    .hoverEffect(.highlight)
                    .accessibilityLabel("Create a new White Paper style")

                    Menu {
                        Button {
                            exportActiveVariantPDF(
                                display: display,
                                wordCount: activeWordCount,
                                readMinutes: activeReadMinutes,
                                openQuickLook: true,
                                styleOverride: nil
                            )
                        } label: {
                            Label("Preview PDF (\(display.style.shortName))", systemImage: "doc.text.magnifyingglass")
                        }
                        Button {
                            exportActiveVariantPDF(
                                display: display,
                                wordCount: activeWordCount,
                                readMinutes: activeReadMinutes,
                                openQuickLook: false,
                                styleOverride: nil
                            )
                        } label: {
                            Label("Share / Save PDF", systemImage: "square.and.arrow.up")
                        }
                        Divider()
                        Button {
                            showStyleChooserForPDF = true
                        } label: {
                            Label("Choose PDF Style...", systemImage: "paintbrush.pointed")
                        }
                    } label: {
                        if isExportingPDF {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: "arrow.down.doc")
                                .font(.subheadline.weight(.semibold))
                        }
                    }
                    .disabled(isExportingPDF)
                    .accessibilityLabel("Export White Paper PDF")

                    Button {
                        MeekerHaptics.lightTap()
                        onShareWebReader()
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                            .font(.subheadline.weight(.semibold))
                    }
                    .accessibilityLabel("Share Web Reader link")
                }
            }
            .task(id: snapshot.reportId) {
                await preloadAssetsForLiveReport()
            }
            .task(id: display.activeVariantId ?? "") {
                if let variant = display.activeVariant {
                    await fetchVariantMarkdownIfNeeded(variant, snapshot: snapshot)
                }
            }
            .task(id: parseKey) {
                guard parsedMarkdown?.key != parseKey else { return }
                let markdown = display.markdown
                let assets = snapshot.assets
                let fallbackWords = display.fallbackWordCount
                let fallbackMins = display.fallbackReadMinutes
                let parsed = await Task.detached(priority: .userInitiated) {
                    ParsedWhitePaperMarkdown.parse(
                        markdown: markdown,
                        assets: assets,
                        fallbackWordCount: fallbackWords,
                        fallbackReadMinutes: fallbackMins
                    )
                }.value
                guard !Task.isCancelled else { return }
                parsedMarkdown = parsed
            }
            .quickLookPreview($previewPDFURL)
            .sheet(item: Binding(
                get: { shareFileURL.map { IdentifiableURL(url: $0) } },
                set: { if $0 == nil { shareFileURL = nil } }
            )) { wrapped in
                PDFActivityShareSheet(url: wrapped.url)
                    .presentationDetents([.medium, .large])
            }
            .sheet(isPresented: $showStyleChooserForPDF) {
                ReportStyleChooserSheet(selectedStyle: display.style) { chosen in
                    exportActiveVariantPDF(
                        display: display,
                        wordCount: activeWordCount,
                        readMinutes: activeReadMinutes,
                        openQuickLook: true,
                        styleOverride: chosen
                    )
                }
                .presentationDetents([.medium, .large])
            }
            .sheet(item: $lightboxAsset) { asset in
                WhitePaperFigureLightboxSheet(
                    asset: asset,
                    payload: model?.whitePaperAssetPayload(reportId: snapshot.reportId, asset: asset),
                    isLoading: model?.whitePaperLoadingAssetKeys.contains("\(snapshot.reportId)::\(asset.id)") == true,
                    onRegenerate: { direction in
                        await model?.regenerateWhitePaperAsset(
                            reportId: snapshot.reportId,
                            asset: asset,
                            direction: direction
                        )
                    }
                )
            }
        }
    }

    @inline(never)
    private func selectVariant(_ variant: WhitePaperVariant, snapshot: WhitePaperReaderSnapshot) {
        MeekerHaptics.lightTap()
        variantFetchError = nil
        selectedVariantId = variant.id
        // `.task(id: display.activeVariantId ?? "")` owns the cancellable markdown fetch so tapping a
        // variant never fires duplicate concurrent HTTP requests.
    }

    @inline(never)
    private func fetchVariantMarkdownIfNeeded(
        _ variant: WhitePaperVariant,
        snapshot: WhitePaperReaderSnapshot
    ) async {
        if let existing = loadedMarkdownByVariant[variant.id],
           !existing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            variantFetchError = nil
            return
        }
        if snapshot.canUsePrimaryMarkdownDirectly(for: variant) {
            loadedMarkdownByVariant[variant.id] = snapshot.primaryMarkdown
            variantFetchError = nil
            return
        }
        guard loadingVariantId != variant.id else { return }
        guard let activeModel = model else { return }

        loadingVariantId = variant.id
        variantFetchError = nil
        defer {
            if loadingVariantId == variant.id {
                loadingVariantId = nil
            }
        }

        do {
            let response = try await activeModel.fetchWhitePaperVariantMarkdown(
                reportId: snapshot.reportId,
                variantId: variant.id
            )
            let trimmed = response.markdown.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                loadedMarkdownByVariant[variant.id] = response.markdown
                if !Task.isCancelled && (selectedVariantId == nil || selectedVariantId == variant.id) {
                    variantFetchError = nil
                }
                return
            }
        } catch {
            if Task.isCancelled || error is CancellationError {
                return
            }
            if !snapshot.primaryMarkdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               (variant.id == snapshot.activeReportVariantId || variant.id == "wpv_primary") {
                loadedMarkdownByVariant[variant.id] = snapshot.primaryMarkdown
                return
            }
            if selectedVariantId == nil || selectedVariantId == variant.id {
                variantFetchError = "Could not load this White Paper edition: \(error.localizedDescription)"
            }
            return
        }

        guard !Task.isCancelled else { return }
        if !snapshot.primaryMarkdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           (variant.id == snapshot.activeReportVariantId || variant.id == "wpv_primary") {
            loadedMarkdownByVariant[variant.id] = snapshot.primaryMarkdown
        } else if selectedVariantId == nil || selectedVariantId == variant.id {
            variantFetchError = "Could not load this White Paper edition. Showing available content."
        }
    }

    @inline(never)
    private static func applyDisplayOverlay(
        to target: inout WhitePaperReport,
        display: WhitePaperReaderDisplayModel,
        wordCount: Int,
        readMinutes: Int
    ) {
        target.title = display.title
        target.subtitle = display.subtitle
        if !display.abstract.isEmpty {
            target.abstract = display.abstract
        }
        if !display.markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            target.markdown = display.markdown
        }
        target.style = display.style
        if let voice = display.voice {
            target.editorialVoice = voice
        }
        if wordCount > 0 {
            target.wordCount = wordCount
            target.estimatedReadMinutes = readMinutes
        }
    }

    @inline(never)
    private static func runWhitePaperPDFExport(
        baseReport: WhitePaperReport,
        display: WhitePaperReaderDisplayModel,
        wordCount: Int,
        readMinutes: Int,
        exportStyle: ReportStyle,
        model: MeekerAppModel?
    ) async throws -> URL {
        var exportReport = baseReport
        applyDisplayOverlay(to: &exportReport, display: display, wordCount: wordCount, readMinutes: readMinutes)
        if let model {
            await model.preloadWhitePaperAssets(for: exportReport)
        }
        let assets = await model?.cachedAssetMapAsync(for: exportReport) ?? [:]
        return try await ResearchPDFExporter.exportWhitePaperPDF(
            report: exportReport,
            assetsByFileName: assets,
            style: exportStyle
        )
    }

    @inline(never)
    private func exportActiveVariantPDF(
        display: WhitePaperReaderDisplayModel,
        wordCount: Int,
        readMinutes: Int,
        openQuickLook: Bool,
        styleOverride: ReportStyle?
    ) {
        guard !isExportingPDF else { return }
        pdfExportError = nil
        isExportingPDF = true
        let exportStyle = styleOverride ?? display.style
        let activeModel = model
        let reportId = report.id
        let fallbackReport = report

        Task {
            defer { isExportingPDF = false }
            do {
                let pdfURL: URL
                if let activeModel,
                   let idx = activeModel.whitePaperReports.index(forKey: reportId) {
                    let live = activeModel.whitePaperReports.values[idx]
                    pdfURL = try await Self.runWhitePaperPDFExport(
                        baseReport: live,
                        display: display,
                        wordCount: wordCount,
                        readMinutes: readMinutes,
                        exportStyle: exportStyle,
                        model: activeModel
                    )
                } else {
                    pdfURL = try await Self.runWhitePaperPDFExport(
                        baseReport: fallbackReport,
                        display: display,
                        wordCount: wordCount,
                        readMinutes: readMinutes,
                        exportStyle: exportStyle,
                        model: activeModel
                    )
                }
                MeekerHaptics.actionApproved()
                if openQuickLook {
                    previewPDFURL = pdfURL
                } else {
                    shareFileURL = pdfURL
                }
            } catch {
                MeekerHaptics.warning()
                pdfExportError = error.localizedDescription
            }
        }
    }
}

// MARK: - Style Variant Switcher Strip

private struct WhitePaperListenButton: View {
    let model: MeekerAppModel
    let reportId: String
    let editionId: String?
    let title: String
    let summary: String

    var body: some View {
        let player = AudioBriefPlayer.shared
        let id = "paper-summary-\(reportId)-\(editionId ?? "current")"
        let active = player.isActive(id: id)
        Button {
            player.togglePlay(id: id, script: "\(title). \(summary)", style: "research",
                              voiceName: model.preferences.voiceName) { text, voice, style in
                try await model.synthesizeResearchSpeech(text: text, voiceName: voice, style: style)
            }
        } label: {
            if active && player.isLoading {
                ProgressView("Preparing audio…")
            } else {
                Label(active ? "Stop listening" : "Listen to summary",
                      systemImage: active ? "stop.fill" : "speaker.wave.2")
            }
        }
        .buttonStyle(.bordered)
        .tint(MeekerTheme.amber)
        .onChange(of: id) { previous, _ in
            if player.isActive(id: previous) { player.stop() }
        }
        .onDisappear {
            if player.isActive(id: id) { player.stop() }
        }
    }
}

private struct WhitePaperVariantSwitcherStrip: View {
    let variants: [WhitePaperVariant]
    let activeVariantId: String?
    let loadingVariantId: String?
    let onSelect: (WhitePaperVariant) -> Void

    private var styleFrequencies: [String: Int] {
        var counts: [String: Int] = [:]
        for v in variants {
            counts[v.style.lowercased(), default: 0] += 1
        }
        return counts
    }

    var body: some View {
        let frequencies = styleFrequencies
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(variants) { variant in
                    WhitePaperVariantPill(
                        variant: variant,
                        hasDuplicateStyle: (frequencies[variant.style.lowercased()] ?? 0) > 1,
                        isSelected: variant.id == activeVariantId,
                        isLoading: variant.id == loadingVariantId,
                        onTap: { onSelect(variant) }
                    )
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
        }
        .background(MeekerTheme.groupedBackground)
    }
}

private struct WhitePaperVariantPill: View {
    let variant: WhitePaperVariant
    let hasDuplicateStyle: Bool
    let isSelected: Bool
    let isLoading: Bool
    let onTap: () -> Void

    private var primaryLabel: String {
        if let parsed = ReportStyle(rawValue: variant.style) {
            return parsed.shortName
        }
        let cleaned = variant.style.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "Edition" : cleaned.capitalized
    }

    private var secondaryTag: String? {
        guard hasDuplicateStyle else { return nil }
        if let rawPreset = variant.lengthPreset,
           let preset = WhitePaperLengthPreset(rawValue: rawPreset) {
            return preset == .brief ? "Brief" : "Full"
        }
        let themeShort = variant.visualTheme.shortName
        return themeShort.lowercased() == primaryLabel.lowercased() ? nil : themeShort
    }

    private var themeAccent: Color {
        Color(meekerHex: variant.visualTheme.accentHex)
    }

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 6) {
                if isLoading {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(isSelected ? MeekerTheme.onAccent : MeekerTheme.amber)
                } else {
                    Circle()
                        .fill(isSelected ? MeekerTheme.onAccent : themeAccent)
                        .frame(width: 7, height: 7)
                }

                Text(primaryLabel)
                    .font(.caption.weight(.bold))
                    .lineLimit(1)

                if let tag = secondaryTag {
                    Text("· \(tag)")
                        .font(.caption2.weight(.semibold))
                        .opacity(isSelected ? 0.88 : 0.72)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7.5)
            .background(
                isSelected ? MeekerTheme.amber : MeekerTheme.cardBackground,
                in: Capsule()
            )
            .foregroundStyle(isSelected ? MeekerTheme.onAccent : Color.primary)
            .overlay(
                Capsule()
                    .stroke(
                        isSelected ? MeekerTheme.amber : Color.primary.opacity(0.11),
                        lineWidth: 1
                    )
            )
            .higTouchTarget()
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityLabel("\(primaryLabel) White Paper edition")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - Editorial Cover Hero Card

private struct WhitePaperReaderHeroCard: View {
    let title: String
    let subtitle: String?
    let abstract: String
    let style: ReportStyle
    let voice: EditorialVoice?
    let theme: VisualThemePreset
    let lengthPreset: WhitePaperLengthPreset?
    let wordCount: Int
    let readMinutes: Int
    let updatedDateLabel: String
    let sourcesCount: Int
    let citationCoverage: Double?
    let qualityScore: Int?

    private var metaLine: String {
        var parts: [String] = []
        if !updatedDateLabel.isEmpty {
            parts.append(updatedDateLabel)
        }
        parts.append("\(max(1, readMinutes)) min read")
        if wordCount > 0 {
            parts.append("\(wordCount.formatted()) words")
        }
        if sourcesCount > 0 {
            parts.append("\(sourcesCount) source\(sourcesCount == 1 ? "" : "s")")
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Label("WHITE PAPER", systemImage: "doc.richtext.fill")
                    .font(.caption2.weight(.bold))
                    .tracking(0.9)
                    .foregroundStyle(MeekerTheme.warmGold)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)

                Spacer(minLength: 4)

                Text("\(max(1, readMinutes)) min")
                    .font(.caption2.weight(.bold).monospacedDigit())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background(.white.opacity(0.15), in: Capsule())
                    .foregroundStyle(.white)
            }

            Text(MathMLRenderer.prettyPlainText(for: title))
                .font(.title2.weight(.bold))
                .foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)

            if let subtitle, !subtitle.isEmpty {
                Text(MathMLRenderer.prettyPlainText(for: subtitle))
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.86))
                    .fixedSize(horizontal: false, vertical: true)
            }

            WhitePaperHeroBadgesStrip(
                style: style,
                voice: voice,
                theme: theme,
                lengthPreset: lengthPreset,
                citationCoverage: citationCoverage,
                qualityScore: qualityScore
            )

            Text(metaLine)
                .font(.caption2.weight(.medium))
                .foregroundStyle(.white.opacity(0.74))

            if !abstract.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    Text("EXECUTIVE ABSTRACT")
                        .font(.caption2.weight(.bold))
                        .tracking(0.9)
                        .foregroundStyle(MeekerTheme.warmGold)

                    Text(MathMLRenderer.prettyPlainText(for: abstract))
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.92))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(.white.opacity(0.14), lineWidth: 0.8)
                )
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MeekerTheme.heroGradient, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
}

private struct WhitePaperHeroBadgesStrip: View {
    let style: ReportStyle
    let voice: EditorialVoice?
    let theme: VisualThemePreset
    let lengthPreset: WhitePaperLengthPreset?
    let citationCoverage: Double?
    let qualityScore: Int?

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                if let voice {
                    heroPill(voice.shortName, systemImage: voice.iconName, tint: .white)
                }

                if let lengthPreset {
                    heroPill(lengthPreset.displayName, systemImage: "text.alignleft", tint: .white.opacity(0.9))
                }

                if let cov = citationCoverage {
                    let pct = max(0, min(100, Int((cov <= 1.0 ? cov * 100.0 : cov).rounded())))
                    heroPill(
                        "\(pct)% cited",
                        systemImage: "checkmark.seal.fill",
                        tint: pct >= 70 ? Color(red: 0.44, green: 0.88, blue: 0.68) : MeekerTheme.warmGold
                    )
                }

                if let score = qualityScore {
                    heroPill("Quality \(score)/100", systemImage: "star.fill", tint: .white)
                }
            }
        }
    }

    private func heroPill(_ text: String, systemImage: String, tint: Color) -> some View {
        HStack(spacing: 4) {
            Image(systemName: systemImage)
                .font(.caption2.weight(.bold))
            Text(text)
                .font(.caption2.weight(.semibold))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(.white.opacity(0.13), in: Capsule())
        .overlay(
            Capsule().stroke(tint.opacity(0.32), lineWidth: 0.8)
        )
        .foregroundStyle(tint)
    }
}

// MARK: - Cover Artwork Banner

private struct CoverPayloadFingerprint: Equatable, Hashable {
    let count: Int
    let prefix: Data
    let suffix: Data

    init?(_ data: Data?) {
        guard let data, !data.isEmpty else { return nil }
        self.count = data.count
        self.prefix = data.prefix(64)
        self.suffix = data.suffix(64)
    }
}

private struct WhitePaperReaderCoverBanner: View {
    let reportId: String
    let coverAsset: WhitePaperAsset
    let payload: WhitePaperAssetPayload?
    let onTap: () -> Void

    @State private var decodedImage: UIImage?
    @State private var decodeFailed = false

    var body: some View {
        if let payload {
            ZStack {
                if let uiImage = decodedImage {
                    Button(action: onTap) {
                        Color.clear
                            .frame(maxWidth: .infinity)
                            .frame(height: 196)
                            .overlay {
                                Image(uiImage: uiImage)
                                    .resizable()
                                    .scaledToFill()
                                    .allowsHitTesting(false)
                            }
                            .clipped()
                            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                            .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                            .overlay(alignment: .bottomTrailing) {
                                Label("Cover Art · Nano Banana", systemImage: "sparkles")
                                    .font(.caption2.weight(.bold))
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 5)
                                    .background(.ultraThinMaterial, in: Capsule())
                                    .foregroundStyle(.white)
                                    .padding(10)
                            }
                    }
                    .buttonStyle(.plain)
                    .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .accessibilityLabel("Inspect White Paper cover art")
                } else if !decodeFailed {
                    Color.clear
                        .frame(maxWidth: .infinity)
                        .frame(height: 196)
                }
            }
            .task(id: CoverPayloadFingerprint(payload.data)) {
                let data = payload.data
                guard !data.isEmpty else {
                    decodedImage = nil
                    decodeFailed = true
                    return
                }
                decodeFailed = false
                let cacheKey = "wp_cover::\(reportId)::\(coverAsset.id)::\(data.count)"
                let image = await DecodedImageCache.shared.image(
                    forKey: cacheKey,
                    data: data,
                    maxPixelDimension: 1200
                )
                guard !Task.isCancelled else { return }
                decodedImage = image
                decodeFailed = (image == nil)
            }
        }
    }
}

// MARK: - Key Metrics Strip

private struct WhitePaperReaderMetricsGrid: View {
    let metrics: [WhitePaperMetric]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("KEY METRICS")
                .font(.caption2.weight(.bold))
                .tracking(0.9)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 2)

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 10)], spacing: 10) {
                ForEach(metrics.prefix(6)) { metric in
                    let valParsed = ResearchMarkdownHTMLConverter.extractInlineSparkline(metric.value)
                    let noteParsed = ResearchMarkdownHTMLConverter.extractInlineSparkline(metric.note ?? "")
                    let sparkValues = valParsed.values ?? noteParsed.values
                    let cleanValue = valParsed.cleaned.isEmpty ? metric.value : valParsed.cleaned
                    let cleanNote = noteParsed.cleaned

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .center, spacing: 8) {
                            Text(MathMLRenderer.prettyPlainText(for: cleanValue))
                                .font(.title3.weight(.bold))
                                .monospacedDigit()
                                .foregroundStyle(MeekerTheme.amber)
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)

                            if let sparkValues, sparkValues.count >= 2 {
                                CrispyInlineSparklineView(values: sparkValues, accent: MeekerTheme.amber)
                                    .frame(width: 56, height: 16)
                                    .accessibilityHidden(true)
                            }
                        }

                        Text(MathMLRenderer.prettyPlainText(for: metric.label))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(2)

                        if !cleanNote.isEmpty {
                            Text(MathMLRenderer.prettyPlainText(for: cleanNote))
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
    }
}

private struct CrispyInlineSparklineView: View {
    let values: [Double]
    let accent: Color

    var body: some View {
        Canvas { ctx, size in
            let finite = values.filter(\.isFinite)
            guard finite.count >= 2 else { return }
            let lo = finite.min() ?? 0
            let hi = finite.max() ?? 1
            let span = max(1e-9, hi - lo)
            let pad: CGFloat = 2.5
            let plotW = max(4, size.width - pad * 2)
            let plotH = max(4, size.height - pad * 2)
            let pts: [CGPoint] = finite.enumerated().map { idx, val in
                let x = pad + plotW * CGFloat(idx) / CGFloat(max(1, finite.count - 1))
                let y = hi == lo ? size.height / 2 : pad + plotH * CGFloat(1 - (val - lo) / span)
                return CGPoint(x: x, y: y)
            }
            var path = Path()
            path.move(to: pts[0])
            for pt in pts.dropFirst() {
                path.addLine(to: pt)
            }
            ctx.stroke(path, with: .color(.secondary.opacity(0.85)), style: StrokeStyle(lineWidth: 1.3, lineCap: .round, lineJoin: .round))
            if let last = pts.last {
                let r: CGFloat = 2.2
                ctx.fill(Path(ellipseIn: CGRect(x: last.x - r, y: last.y - r, width: r * 2, height: r * 2)), with: .color(accent))
            }
        }
    }
}

// MARK: - Collapsible & Scrollable Table of Contents

private struct WhitePaperReaderTOCSection: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let jumpSections: [MarkdownSectionSlice]
    let sourcesCount: Int
    let onJumpToSection: (String) -> Void
    let onJumpToSources: () -> Void

    @State private var isExpanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Button {
                MeekerHaptics.lightTap()
                withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) {
                    isExpanded.toggle()
                }
            } label: {
                HStack(spacing: 6) {
                    Label("Table of Contents", systemImage: "list.bullet.indent")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.secondary)
                    Text("· \(jumpSections.count) sections")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                    Spacer()
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.secondary)
                }
                .higTouchTarget(minWidth: nil, alignment: .leading)
            }
            .buttonStyle(.plain)
            .hoverEffect(.highlight)
            .accessibilityLabel("Table of Contents, \(jumpSections.count) sections")
            .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")

            if isExpanded {
                VStack(spacing: 6) {
                    ForEach(Array(jumpSections.enumerated()), id: \.element.id) { idx, slice in
                        if let heading = slice.heading {
                            Button {
                                onJumpToSection(slice.id)
                            } label: {
                                HStack(spacing: 9) {
                                    Text("\(idx + 1)")
                                        .font(.caption2.monospacedDigit().weight(.bold))
                                        .foregroundStyle(MeekerTheme.amber)
                                        .frame(width: 20, height: 20)
                                        .background(MeekerTheme.amber.opacity(0.14), in: Circle())
                                    Text(heading)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.primary)
                                        .lineLimit(2)
                                        .multilineTextAlignment(.leading)
                                    Spacer(minLength: 4)
                                    Image(systemName: "chevron.right")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.tertiary)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7.5)
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .hoverEffect(.highlight)
                        }
                    }

                    if sourcesCount > 0 {
                        Button(action: onJumpToSources) {
                            HStack(spacing: 9) {
                                Image(systemName: "safari.fill")
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(MeekerTheme.amber)
                                    .frame(width: 20, height: 20)
                                    .background(MeekerTheme.amber.opacity(0.14), in: Circle())
                                Text("Grounded Sources (\(sourcesCount))")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(MeekerTheme.amber)
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(MeekerTheme.amber.opacity(0.75))
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7.5)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .background(MeekerTheme.amber.opacity(0.09), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .hoverEffect(.highlight)
                    }
                }
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(jumpSections) { slice in
                            if let heading = slice.heading {
                                Button {
                                    onJumpToSection(slice.id)
                                } label: {
                                    Text(heading)
                                        .font(.caption2.weight(.semibold))
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .background(Color.primary.opacity(0.05), in: Capsule())
                                        .foregroundStyle(.primary)
                                        .overlay(
                                            Capsule().stroke(Color.primary.opacity(0.08), lineWidth: 0.8)
                                        )
                                        .higTouchTarget()
                                }
                                .buttonStyle(.plain)
                                .hoverEffect(.highlight)
                            }
                        }

                        if sourcesCount > 0 {
                            Button(action: onJumpToSources) {
                                Label("Sources (\(sourcesCount))", systemImage: "safari")
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(MeekerTheme.amber.opacity(0.14), in: Capsule())
                                    .foregroundStyle(MeekerTheme.amber)
                                    .higTouchTarget()
                            }
                            .buttonStyle(.plain)
                            .hoverEffect(.highlight)
                        }
                    }
                }
            }
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

// MARK: - Rich Markdown & Inline Figures Body

private struct WhitePaperReaderBodySection: View {
    let reportId: String
    let sections: [MarkdownSectionSlice]
    let blocksBySectionId: [String: [WhitePaperContentBlock]]
    let isLoadingVariant: Bool
    let loadingStyleName: String
    let omitFigureNumbers: Bool
    let payloadForAsset: (WhitePaperAsset) -> WhitePaperAssetPayload?
    let isAssetLoading: (WhitePaperAsset) -> Bool
    let onTapFigure: (WhitePaperAsset) -> Void

    var body: some View {
        if isLoadingVariant {
            VStack(spacing: 12) {
                ProgressView()
                    .controlSize(.regular)
                    .tint(MeekerTheme.amber)
                Text("Loading \(loadingStyleName) edition...")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 48)
            .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        } else if sections.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "doc.richtext")
                    .font(.title2)
                    .foregroundStyle(.secondary)
                Text("White paper manuscript is not available yet.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 40)
            .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        } else {
            LazyVStack(alignment: .leading, spacing: 14) {
                ForEach(sections) { slice in
                    WhitePaperReaderSectionSliceView(
                        blocks: blocksBySectionId[slice.id] ?? [],
                        omitFigureNumbers: omitFigureNumbers,
                        payloadForAsset: payloadForAsset,
                        isAssetLoading: isAssetLoading,
                        onTapFigure: onTapFigure
                    )
                    .id(slice.id)
                }
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
    }
}

private struct WhitePaperReaderSectionSliceView: View {
    let blocks: [WhitePaperContentBlock]
    let omitFigureNumbers: Bool
    let payloadForAsset: (WhitePaperAsset) -> WhitePaperAssetPayload?
    let isAssetLoading: (WhitePaperAsset) -> Bool
    let onTapFigure: (WhitePaperAsset) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(blocks) { block in
                switch block {
                case let .markdown(_, text):
                    let formattedText = ResearchMarkdownHTMLConverter.formatSparklineUnicode(text)
                    if MathMLRenderer.containsRenderableMath(formattedText) {
                        MarkdownOutlineView(markdown: formattedText)
                    } else {
                        Markdown(formattedText)
                            .markdownTheme(.meekerEditorial)
                            .textSelection(.enabled)
                    }
                case let .figure(_, asset, captionOverride):
                    WhitePaperFigureView(
                        asset: asset,
                        payload: payloadForAsset(asset),
                        captionOverride: captionOverride,
                        omitFigureNumber: omitFigureNumbers,
                        isLoading: isAssetLoading(asset),
                        onTap: { onTapFigure(asset) }
                    )
                    .id("fig-\(asset.id)")
                }
            }
        }
    }
}

// MARK: - Grounded Sources Card

private struct WhitePaperReaderSourcesCard: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let sources: [GroundingSource]
    @State private var copiedSources = false
    @State private var copyResetTask: Task<Void, Never>?
    @State private var showAllSources = false

    private static let collapsedLimit = 12

    private var visibleSources: [(offset: Int, element: GroundingSource)] {
        let all = Array(sources.enumerated())
        if showAllSources || all.count <= Self.collapsedLimit {
            return all
        }
        return Array(all.prefix(Self.collapsedLimit))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Grounded Sources (\(sources.count))", systemImage: "safari.fill")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    MeekerHaptics.lightTap()
                    let citations = sources.enumerated()
                        .map { idx, s in "\(idx + 1). [\(s.title)](\(s.uri))" }
                        .joined(separator: "\n")
                    UIPasteboard.general.string = citations
                    copiedSources = true
                    copyResetTask?.cancel()
                    copyResetTask = Task {
                        try? await Task.sleep(for: .seconds(2))
                        guard !Task.isCancelled else { return }
                        copiedSources = false
                    }
                } label: {
                    Label(copiedSources ? "Copied" : "Copy All", systemImage: copiedSources ? "checkmark" : "doc.on.doc")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(copiedSources ? MeekerTheme.sage : MeekerTheme.amber)
                        .higTouchTarget()
                }
                .buttonStyle(.plain)
                .hoverEffect(.highlight)
                .accessibilityLabel(copiedSources ? "All sources copied" : "Copy all \(sources.count) source citations")
            }

            ForEach(visibleSources, id: \.element.id) { idx, src in
                if let url = ExternalWebURL.validated(src.uri) {
                    Link(destination: url) {
                        HStack(spacing: 10) {
                            Text("\(idx + 1)")
                                .font(.caption2.monospacedDigit().weight(.bold))
                                .foregroundStyle(MeekerTheme.amber)
                                .frame(width: 24, height: 22)
                                .background(MeekerTheme.amber.opacity(0.14), in: Capsule())

                            VStack(alignment: .leading, spacing: 2) {
                                Text(src.title.isEmpty ? src.uri : src.title)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)

                                if let host = url.host,
                                   !host.lowercased().contains("vertexaisearch.cloud.google.com") {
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

            if sources.count > Self.collapsedLimit {
                Button {
                    MeekerHaptics.lightTap()
                    withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) {
                        showAllSources.toggle()
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text(showAllSources ? "Show fewer sources" : "Show all \(sources.count) sources")
                            .font(.caption.weight(.bold))
                        Image(systemName: showAllSources ? "chevron.up" : "chevron.down")
                            .font(.caption2.weight(.bold))
                    }
                    .foregroundStyle(MeekerTheme.amber)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .background(MeekerTheme.amber.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .onDisappear {
            copyResetTask?.cancel()
            copyResetTask = nil
            copiedSources = false
        }
    }
}

// MARK: - Bottom CTA Card

private struct WhitePaperReaderFooterCTACard: View {
    let variantCount: Int
    let onCreateNewStyle: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(MeekerTheme.amber)
                Text("Want this paper in another voice or style?")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Text(
                variantCount > 1
                    ? "You currently have \(variantCount) editions saved. Render an Executive Brief, Consulting Memo, Academic Paper, or Technical Spec while keeping all prior editions."
                    : "Render an Executive Brief, Consulting Memo, Academic Paper, or Technical Spec from this project's knowledge base while keeping this edition intact."
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

            Button(action: onCreateNewStyle) {
                Label("+ Render New White Paper Style", systemImage: "doc.richtext.fill")
                    .font(.caption.weight(.bold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(MeekerTheme.amber, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .foregroundStyle(MeekerTheme.onAccent)
            }
            .buttonStyle(.plain)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MeekerTheme.amber.opacity(0.08), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(MeekerTheme.amber.opacity(0.28), lineWidth: 1)
        )
    }
}

// MARK: - Inline Error Banner

private struct WhitePaperReaderErrorBanner: View {
    let message: String
    let onDismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.caption.weight(.bold))
                .foregroundStyle(MeekerTheme.coral)
                .padding(.top, 1)
            Text(message)
                .font(.caption.weight(.medium))
                .foregroundStyle(MeekerTheme.coral)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(MeekerTheme.coral)
                    .higTouchTarget()
            }
            .buttonStyle(.plain)
            .hoverEffect(.highlight)
            .accessibilityLabel("Dismiss error")
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MeekerTheme.coral.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}
