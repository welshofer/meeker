import MeekerCore
import SwiftUI

// MARK: - Peer Format Visual Styling

private extension PeerArtifactKind {
    var creatorAccent: Color {
        switch self {
        case .whitePaper:
            return MeekerTheme.amber
        case .video:
            return VideoStudioCardView.videoAccent
        case .parallaxStory:
            return ParallaxStoryStudioCard.parallaxAccent
        case .audio:
            return Color(red: 0.86, green: 0.34, blue: 0.20)
        case .infographic:
            return Color(red: 0.48, green: 0.32, blue: 0.82)
        case .slides:
            return MeekerTheme.slidesGold
        case .googleDoc:
            return MeekerTheme.cobalt
        case .googleSheet:
            return MeekerTheme.sheetsGreen
        }
    }

    var supportsMultipleVariants: Bool {
        switch self {
        case .whitePaper, .video, .parallaxStory, .infographic, .slides, .googleDoc:
            return true
        case .audio, .googleSheet:
            return false
        }
    }

    var themePickerTitle: String {
        switch self {
        case .whitePaper: return "White Paper Visual Theme"
        case .video: return "Video Visual Theme"
        case .parallaxStory: return "2.5D Story Visual Theme"
        case .infographic: return "4K Poster Visual Theme"
        case .slides: return "Google Slides Visual Theme"
        case .googleDoc: return "Google Doc Visual Theme"
        case .audio, .googleSheet: return "Visual Theme"
        }
    }

    var themePickerSubtitle: String {
        switch self {
        case .whitePaper:
            return "Choose from 20 curated editorial palettes & typography directions for this White Paper variant."
        case .video:
            return "Choose from 20 curated art directions for your narrated video overview."
        case .parallaxStory:
            return "Sets the palette, atmospheric depth, and typography across every 2.5D parallax chapter."
        case .infographic:
            return "Choose from 20 curated art directions for your 4K infographic poster."
        case .slides:
            return "Choose from 20 curated palettes & art directions for your Google Slides deck."
        case .googleDoc:
            return "Choose from 20 curated color & typography themes for your native Google Doc."
        case .audio, .googleSheet:
            return "Choose a curated visual theme."
        }
    }
}

// MARK: - Flat Snapshot (Zero arm64 Release Stack Bloat)

private struct ArtifactCreatorSnapshot: Sendable {
    let reportId: String
    let reportStyle: ReportStyle
    let reportVoice: EditorialVoice?
    let countsByKind: [PeerArtifactKind: Int]
    let defaultThemeByKind: [PeerArtifactKind: String]
    let defaultVideoMode: VideoProductionMode
    let defaultVideoAspect: VideoAspectRatio
    let defaultVideoNarration: VideoNarrationFormat
    let defaultVideoBurnCaptions: Bool
    let defaultAudioFormat: AudioProductionFormat
    let defaultPodcastStyle: PodcastStyle
    let defaultInfographicOrientation: InfographicOrientation
    let defaultSlidesDeckMode: SlideDeckMode

    @inline(never)
    private static func resolveArtifactCounts(from report: borrowing WhitePaperReport) -> [PeerArtifactKind: Int] {
        let artifacts = report.unifiedArtifacts()
        var counts: [PeerArtifactKind: Int] = [:]
        for item in artifacts {
            counts[item.kind, default: 0] += 1
        }
        return counts
    }

    @inline(never)
    private static func resolveThemeId(_ rawId: String?, fallbackStyle: ReportStyle) -> String {
        VisualThemePreset.resolve(rawId, fallbackStyle: fallbackStyle).id
    }

    @inline(never)
    private static func resolveDefaultThemes(
        from report: borrowing WhitePaperReport,
        defaultVideoThemeId: String?,
        defaultInfographicThemeId: String?,
        defaultSlidesThemeId: String?,
        defaultDocThemeId: String?
    ) -> [PeerArtifactKind: String] {
        let fallbackStyle = report.style
        let wpThemeId = resolveThemeId(report.activeWhitePaperVariant?.visualThemeId, fallbackStyle: fallbackStyle)
        let videoThemeId = resolveThemeId(defaultVideoThemeId ?? report.videoThemeId, fallbackStyle: report.videoStyle ?? fallbackStyle)
        let parallaxThemeId = resolveThemeId(report.parallaxStoryThemeId ?? defaultInfographicThemeId ?? defaultVideoThemeId, fallbackStyle: fallbackStyle)
        let infoThemeId = resolveThemeId(defaultInfographicThemeId ?? report.infographicThemeId, fallbackStyle: report.infographicStyle ?? fallbackStyle)
        let slidesThemeId = resolveThemeId(defaultSlidesThemeId ?? report.googleSlidesThemeId, fallbackStyle: report.googleSlidesStyle ?? fallbackStyle)
        let docThemeId = resolveThemeId(defaultDocThemeId ?? report.googleDocThemeId, fallbackStyle: fallbackStyle)
        return [
            .whitePaper: wpThemeId,
            .video: videoThemeId,
            .parallaxStory: parallaxThemeId,
            .infographic: infoThemeId,
            .slides: slidesThemeId,
            .googleDoc: docThemeId,
        ]
    }

    @inline(never)
    static func from(report: borrowing WhitePaperReport, preferences: UserPreferences?) -> ArtifactCreatorSnapshot {
        let counts = resolveArtifactCounts(from: report)
        let themes = resolveDefaultThemes(
            from: report,
            defaultVideoThemeId: preferences?.defaultVideoThemeId,
            defaultInfographicThemeId: preferences?.defaultInfographicThemeId,
            defaultSlidesThemeId: preferences?.defaultSlidesThemeId,
            defaultDocThemeId: preferences?.defaultDocThemeId
        )

        let videoMode = report.videoMode ?? preferences?.defaultVideoMode ?? .explainer
        let videoAspect = report.videoAspectRatio ?? preferences?.defaultVideoAspectRatio ?? .landscape
        let videoNarration = report.videoNarrationFormat ?? (videoMode == .cinematic ? .narrator : .twoHost)
        let videoBurnCaptions = report.videoBurnCaptions ?? preferences?.defaultVideoBurnCaptions ?? false
        let audioFormat = report.fullAudioFormat ?? .audiobook
        let podcastStyle = report.fullAudioPodcastStyle ?? .conversational
        let infoOrientation = report.infographicOrientation ?? preferences?.defaultInfographicOrientation ?? .portrait
        let slidesMode = report.googleSlidesMode ?? preferences?.brandKit?.defaultDeckMode ?? .strategy

        return ArtifactCreatorSnapshot(
            reportId: report.id,
            reportStyle: report.style,
            reportVoice: report.editorialVoice ?? preferences?.editorialVoice,
            countsByKind: counts,
            defaultThemeByKind: themes,
            defaultVideoMode: videoMode,
            defaultVideoAspect: videoAspect,
            defaultVideoNarration: videoNarration,
            defaultVideoBurnCaptions: videoBurnCaptions,
            defaultAudioFormat: audioFormat,
            defaultPodcastStyle: podcastStyle,
            defaultInfographicOrientation: infoOrientation,
            defaultSlidesDeckMode: slidesMode
        )
    }

    func existingCount(for kind: PeerArtifactKind) -> Int {
        countsByKind[kind] ?? 0
    }

    func defaultThemeId(for kind: PeerArtifactKind) -> String {
        defaultThemeByKind[kind] ?? VisualThemePreset.defaultTheme(for: reportStyle).id
    }
}

private struct CreatorSubmissionPayload: Sendable {
    let kind: PeerArtifactKind
    let reportStyle: ReportStyle
    let editorialVoice: EditorialVoice?
    let lengthPreset: WhitePaperLengthPreset
    let themeId: String
    let videoMode: VideoProductionMode
    let videoAspectRatio: VideoAspectRatio
    let videoNarrationFormat: VideoNarrationFormat
    let videoBurnCaptions: Bool
    let audioFormat: AudioProductionFormat
    let podcastStyle: PodcastStyle
    let infographicOrientation: InfographicOrientation
    let slidesDeckMode: SlideDeckMode
    let slidesTargetCount: Int?
    let instructions: String?
}

// MARK: - Unified Artifact Creator Sheet (v2.8.0)

struct ArtifactCreatorSheet: View {
    @Environment(MeekerAppModel.self) private var model: MeekerAppModel?
    @Environment(\.dismiss) private var dismiss

    let report: WhitePaperReport
    let initialKind: PeerArtifactKind
    let onDismiss: () -> Void

    @State private var selectedKind: PeerArtifactKind
    @State private var didBootstrapDefaults = false
    @State private var showThemePicker = false

    // Format-specific selections
    @State private var selectedReportStyle: ReportStyle = .editorial
    @State private var selectedEditorialVoice: EditorialVoice? = .briefer
    @State private var selectedLength: WhitePaperLengthPreset = .comprehensive
    @State private var selectedThemeByKind: [PeerArtifactKind: String] = [:]

    @State private var selectedVideoMode: VideoProductionMode = .explainer
    @State private var selectedVideoAspect: VideoAspectRatio = .landscape
    @State private var selectedVideoNarration: VideoNarrationFormat = .twoHost
    @State private var videoBurnCaptions: Bool = false

    @State private var selectedAudioFormat: AudioProductionFormat = .audiobook
    @State private var selectedPodcastStyle: PodcastStyle = .conversational

    @State private var selectedInfographicOrientation: InfographicOrientation = .portrait

    @State private var selectedSlidesDeckMode: SlideDeckMode = .strategy
    @State private var selectedSlidesTargetCount: Int? = nil

    @State private var customInstructions: String = ""

    init(
        report: WhitePaperReport,
        initialKind: PeerArtifactKind = .whitePaper,
        onDismiss: @escaping () -> Void = {}
    ) {
        self.report = report
        self.initialKind = initialKind
        self.onDismiss = onDismiss
        _selectedKind = State(initialValue: initialKind)
    }

    @inline(never)
    private func liveSnapshotIfPresent(prefs: UserPreferences?) -> ArtifactCreatorSnapshot? {
        guard let activeModel = model,
              let idx = activeModel.whitePaperReports.index(forKey: report.id) else {
            return nil
        }
        return ArtifactCreatorSnapshot.from(report: activeModel.whitePaperReports.values[idx], preferences: prefs)
    }

    @inline(never)
    private func makeSnapshot() -> ArtifactCreatorSnapshot {
        let prefs = model?.preferences
        if let liveSnap = liveSnapshotIfPresent(prefs: prefs) {
            return liveSnap
        }
        return ArtifactCreatorSnapshot.from(report: report, preferences: prefs)
    }

    private func resolvedTheme(for kind: PeerArtifactKind, snapshot: ArtifactCreatorSnapshot) -> VisualThemePreset {
        let rawId = selectedThemeByKind[kind] ?? snapshot.defaultThemeId(for: kind)
        return VisualThemePreset.resolve(rawId, fallbackStyle: selectedReportStyle)
    }

    private var activeVoiceName: String {
        model?.preferences.voiceName ?? "Aoede"
    }

    var body: some View {
        let snapshot = makeSnapshot()
        let activeTheme = resolvedTheme(for: selectedKind, snapshot: snapshot)
        let existingCount = snapshot.existingCount(for: selectedKind)

        NavigationStack {
            VStack(spacing: 0) {
                CreatorFormatSwitcherStrip(
                    selectedKind: $selectedKind,
                    countsByKind: snapshot.countsByKind
                )
                .padding(.top, 8)
                .padding(.bottom, 10)
                .background(MeekerTheme.groupedBackground)

                Divider().opacity(0.45)

                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        CreatorFormatContextHeader(
                            kind: selectedKind,
                            existingCount: existingCount
                        )

                        CreatorOptionsRouterView(
                            selectedKind: selectedKind,
                            activeTheme: activeTheme,
                            hostVoiceName: activeVoiceName,
                            selectedReportStyle: $selectedReportStyle,
                            selectedEditorialVoice: $selectedEditorialVoice,
                            selectedLength: $selectedLength,
                            selectedVideoMode: $selectedVideoMode,
                            selectedVideoAspect: $selectedVideoAspect,
                            selectedVideoNarration: $selectedVideoNarration,
                            videoBurnCaptions: $videoBurnCaptions,
                            selectedAudioFormat: $selectedAudioFormat,
                            selectedPodcastStyle: $selectedPodcastStyle,
                            selectedInfographicOrientation: $selectedInfographicOrientation,
                            selectedSlidesDeckMode: $selectedSlidesDeckMode,
                            selectedSlidesTargetCount: $selectedSlidesTargetCount,
                            customInstructions: $customInstructions,
                            onOpenThemePicker: {
                                showThemePicker = true
                            }
                        )
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 14)
                    .padding(.bottom, 28)
                }
            }
            .background(MeekerTheme.groupedBackground)
            .navigationTitle("Create Artifact")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        onDismiss()
                        dismiss()
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                CreatorBottomCTABar(
                    kind: selectedKind,
                    existingCount: existingCount,
                    onSubmit: {
                        submitSelectedArtifact(snapshot: snapshot)
                    }
                )
            }
            .sheet(isPresented: $showThemePicker) {
                VisualThemePickerSheet(
                    title: selectedKind.themePickerTitle,
                    subtitle: selectedKind.themePickerSubtitle,
                    selectedThemeId: activeTheme.id
                ) { chosen in
                    selectedThemeByKind[selectedKind] = chosen.id
                }
            }
            .onAppear {
                bootstrapDefaultsIfNeeded(from: snapshot)
            }
        }
    }

    @inline(never)
    private func bootstrapDefaultsIfNeeded(from snapshot: ArtifactCreatorSnapshot) {
        guard !didBootstrapDefaults else { return }
        didBootstrapDefaults = true
        selectedReportStyle = snapshot.reportStyle
        selectedEditorialVoice = snapshot.reportVoice ?? .briefer
        selectedVideoMode = snapshot.defaultVideoMode
        selectedVideoAspect = snapshot.defaultVideoAspect
        selectedVideoNarration = snapshot.defaultVideoNarration
        videoBurnCaptions = snapshot.defaultVideoBurnCaptions
        selectedAudioFormat = snapshot.defaultAudioFormat
        selectedPodcastStyle = snapshot.defaultPodcastStyle
        selectedInfographicOrientation = snapshot.defaultInfographicOrientation
        selectedSlidesDeckMode = snapshot.defaultSlidesDeckMode
    }

    @inline(never)
    private func submitSelectedArtifact(snapshot: ArtifactCreatorSnapshot) {
        let trimmed = customInstructions.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveInstructions = trimmed.isEmpty ? nil : trimmed
        let chosenTheme = resolvedTheme(for: selectedKind, snapshot: snapshot)

        let payload = CreatorSubmissionPayload(
            kind: selectedKind,
            reportStyle: selectedReportStyle,
            editorialVoice: selectedEditorialVoice,
            lengthPreset: selectedLength,
            themeId: chosenTheme.id,
            videoMode: selectedVideoMode,
            videoAspectRatio: selectedVideoAspect,
            videoNarrationFormat: selectedVideoNarration,
            videoBurnCaptions: videoBurnCaptions,
            audioFormat: selectedAudioFormat,
            podcastStyle: selectedPodcastStyle,
            infographicOrientation: selectedInfographicOrientation,
            slidesDeckMode: selectedSlidesDeckMode,
            slidesTargetCount: selectedSlidesTargetCount,
            instructions: effectiveInstructions
        )

        MeekerHaptics.actionApproved()

        if let activeModel = model {
            launchSubmissionTask(payload: payload, model: activeModel, reportId: snapshot.reportId)
        }

        onDismiss()
        dismiss()
    }

    @inline(never)
    private func launchSubmissionTask(
        payload: CreatorSubmissionPayload,
        model activeModel: MeekerAppModel,
        reportId: String
    ) {
        let fallbackReport = report
        Task { @MainActor in
            await Self.dispatchSubmission(
                payload,
                model: activeModel,
                reportId: reportId,
                fallbackReport: fallbackReport
            )
        }
    }

    @inline(never)
    private static func findExistingActionItemIndex(
        reportId: String,
        actionItemId: String,
        in items: [ActionItem]
    ) -> Int? {
        if !actionItemId.isEmpty,
           let idx = items.firstIndex(where: { $0.id == actionItemId }) {
            return idx
        }
        return items.firstIndex(where: { $0.whitePaperId == reportId })
    }

    @inline(never)
    private static func patchWhitePaperIdIfNeeded(
        _ item: inout ActionItem,
        reportId: String,
        isReportCompleted: Bool
    ) {
        let currentWPId = item.whitePaperId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if currentWPId.isEmpty && isReportCompleted {
            item.whitePaperId = reportId
        }
    }

    @inline(never)
    private static func makeFallbackActionItem(from report: borrowing WhitePaperReport) -> ActionItem {
        ActionItem(
            id: report.actionItemId.isEmpty ? "act_\(report.id)" : report.actionItemId,
            userId: report.userId,
            sessionId: "local",
            kind: .searchQuery,
            title: report.title,
            notes: report.abstract,
            status: .completed,
            condensedAnswer: report.abstract.isEmpty ? nil : report.abstract,
            detailedAnswer: report.markdown.isEmpty ? nil : report.markdown,
            sources: report.sources.isEmpty ? nil : report.sources,
            whitePaperId: report.id,
            whitePaperStatus: report.status
        )
    }

    @inline(never)
    private static func resolveActionItem(for report: borrowing WhitePaperReport, in model: MeekerAppModel) -> ActionItem {
        if let idx = findExistingActionItemIndex(
            reportId: report.id,
            actionItemId: report.actionItemId,
            in: model.actionItems
        ) {
            var item = model.actionItems[idx]
            patchWhitePaperIdIfNeeded(&item, reportId: report.id, isReportCompleted: report.status == .completed)
            return item
        }
        return makeFallbackActionItem(from: report)
    }

    @inline(never)
    private static func dispatchSubmission(
        _ payload: CreatorSubmissionPayload,
        model: MeekerAppModel,
        reportId: String,
        fallbackReport: borrowing WhitePaperReport
    ) async {
        if let idx = model.whitePaperReports.index(forKey: reportId) {
            let live = model.whitePaperReports.values[idx]
            await dispatchSubmissionWithReport(payload, model: model, report: live)
        } else {
            await dispatchSubmissionWithReport(payload, model: model, report: fallbackReport)
        }
    }

    @inline(never)
    private static func dispatchSubmissionWithReport(
        _ payload: CreatorSubmissionPayload,
        model: MeekerAppModel,
        report: WhitePaperReport
    ) async {
        let resolvedTheme = VisualThemePreset.resolve(payload.themeId, fallbackStyle: payload.reportStyle)
        do {
            switch payload.kind {
            case .whitePaper:
                await model.generateWhitePaperVariant(
                    for: report.id,
                    style: payload.reportStyle.rawValue,
                    editorialVoice: payload.editorialVoice?.rawValue,
                    visualThemeId: payload.themeId,
                    lengthPreset: payload.lengthPreset.rawValue,
                    instructions: payload.instructions,
                    forceRegenerate: true
                )

            case .video:
                let item = resolveActionItem(for: report, in: model)
                _ = try await model.startVideo(
                    for: item,
                    mode: payload.videoMode,
                    aspectRatio: payload.videoAspectRatio,
                    narrationFormat: payload.videoNarrationFormat,
                    burnCaptions: payload.videoBurnCaptions,
                    style: resolvedTheme.baseStyle,
                    visualTheme: payload.themeId,
                    createNewVariant: true,
                    instructions: payload.instructions,
                    force: true
                )

            case .parallaxStory:
                await model.generateParallaxStory(
                    for: report.id,
                    style: report.style.rawValue,
                    visualThemeId: payload.themeId,
                    forceRegenerate: true
                )

            case .audio:
                try await model.startFullWhitePaperAudio(
                    report: report,
                    format: payload.audioFormat,
                    podcastStyle: payload.audioFormat == .podcast ? payload.podcastStyle : nil,
                    cohostVoiceName: nil,
                    force: true
                )

            case .infographic:
                let item = resolveActionItem(for: report, in: model)
                try await model.startInfographic(
                    for: item,
                    report: report,
                    orientation: payload.infographicOrientation,
                    style: resolvedTheme.baseStyle,
                    visualTheme: payload.themeId,
                    createNewVariant: true,
                    instructions: payload.instructions,
                    force: true
                )

            case .slides:
                let item = resolveActionItem(for: report, in: model)
                try await model.startGoogleSlidesDeck(
                    for: item,
                    report: report,
                    style: resolvedTheme.baseStyle,
                    visualTheme: payload.themeId,
                    createNewVariant: true,
                    deckMode: payload.slidesDeckMode,
                    targetSlideCount: payload.slidesTargetCount,
                    audience: nil,
                    instructions: payload.instructions,
                    force: true
                )

            case .googleDoc:
                _ = try await model.exportWhitePaperToGoogleDocs(
                    report: report,
                    style: payload.reportStyle,
                    visualTheme: payload.themeId
                )

            case .googleSheet:
                let item = resolveActionItem(for: report, in: model)
                if report.hasCompletedGoogleSheet,
                   let focus = payload.instructions,
                   focus.count >= 3 {
                    try await model.refineGoogleSheet(
                        for: item,
                        report: report,
                        instructions: focus,
                        style: report.style
                    )
                } else {
                    try await model.startGoogleSheet(
                        for: item,
                        report: report,
                        style: report.style,
                        freshDataQuery: payload.instructions,
                        force: true
                    )
                }
            }
        } catch {
            MeekerHaptics.warning()
            model.showToast("Could not start \(payload.kind.displayName): \(error.localizedDescription)")
        }
    }
}

// MARK: - 8 Equal Peer Format Switcher Strip

private struct CreatorFormatSwitcherStrip: View {
    @Binding var selectedKind: PeerArtifactKind
    let countsByKind: [PeerArtifactKind: Int]

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(PeerArtifactKind.allCases) { kind in
                        CreatorFormatPill(
                            kind: kind,
                            count: countsByKind[kind] ?? 0,
                            isSelected: selectedKind == kind
                        ) {
                            MeekerHaptics.lightTap()
                            withAnimation(.snappy(duration: 0.22)) {
                                selectedKind = kind
                            }
                        }
                        .id(kind)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 2)
            }
            .onAppear {
                proxy.scrollTo(selectedKind, anchor: .center)
            }
            .onChange(of: selectedKind) { _, newValue in
                withAnimation(.snappy(duration: 0.22)) {
                    proxy.scrollTo(newValue, anchor: .center)
                }
            }
        }
    }
}

private struct CreatorFormatPill: View {
    let kind: PeerArtifactKind
    let count: Int
    let isSelected: Bool
    let action: () -> Void

    private var accent: Color { kind.creatorAccent }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: kind.iconName)
                    .font(.caption.weight(.bold))
                Text(kind.shortLabel)
                    .font(.caption.weight(.bold))
                    .lineLimit(1)

                if count > 0 {
                    Text("\(count)")
                        .font(.system(size: 10, weight: .bold).monospacedDigit())
                        .padding(.horizontal, 5.5)
                        .padding(.vertical, 1.5)
                        .background(
                            isSelected ? Color.white.opacity(0.24) : accent.opacity(0.16),
                            in: Capsule()
                        )
                        .foregroundStyle(isSelected ? Color.white : accent)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8.5)
            .background(
                isSelected ? accent : MeekerTheme.cardBackground,
                in: Capsule()
            )
            .foregroundStyle(isSelected ? Color.white : Color.primary)
            .overlay(
                Capsule()
                    .stroke(
                        isSelected ? accent : Color.primary.opacity(0.10),
                        lineWidth: isSelected ? 1.2 : 0.9
                    )
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(kind.displayName)\(count > 0 ? ", \(count) existing" : "")")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - Format Context Subtitle Header

private struct CreatorFormatContextHeader: View {
    let kind: PeerArtifactKind
    let existingCount: Int

    private var accent: Color { kind.creatorAccent }

    private var statusLine: String {
        if existingCount == 0 {
            return "First \(kind.displayName) for this project"
        }
        if kind.supportsMultipleVariants {
            let word = existingCount == 1 ? "variant" : "variants"
            return "\(existingCount) existing \(word) · creating another keeps all prior ones"
        }
        return "\(existingCount) existing · re-render with updated settings or focus"
    }

    var body: some View {
        HStack(alignment: .top, spacing: 11) {
            Image(systemName: kind.iconName)
                .font(.title3.weight(.bold))
                .foregroundStyle(accent)
                .frame(width: 38, height: 38)
                .background(accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 11, style: .continuous))

            VStack(alignment: .leading, spacing: 3) {
                Text(kind.displayName)
                    .font(.headline.weight(.bold))
                    .foregroundStyle(.primary)
                Text(kind.summaryDescription)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(statusLine)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(accent)
                    .padding(.top, 1)
            }

            Spacer(minLength: 0)
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(accent.opacity(0.24), lineWidth: 1)
        )
    }
}

// MARK: - Format Options Router (Decomposed Subviews)

private struct CreatorOptionsRouterView: View {
    let selectedKind: PeerArtifactKind
    let activeTheme: VisualThemePreset
    let hostVoiceName: String

    @Binding var selectedReportStyle: ReportStyle
    @Binding var selectedEditorialVoice: EditorialVoice?
    @Binding var selectedLength: WhitePaperLengthPreset
    @Binding var selectedVideoMode: VideoProductionMode
    @Binding var selectedVideoAspect: VideoAspectRatio
    @Binding var selectedVideoNarration: VideoNarrationFormat
    @Binding var videoBurnCaptions: Bool
    @Binding var selectedAudioFormat: AudioProductionFormat
    @Binding var selectedPodcastStyle: PodcastStyle
    @Binding var selectedInfographicOrientation: InfographicOrientation
    @Binding var selectedSlidesDeckMode: SlideDeckMode
    @Binding var selectedSlidesTargetCount: Int?
    @Binding var customInstructions: String

    let onOpenThemePicker: () -> Void

    var body: some View {
        switch selectedKind {
        case .whitePaper:
            WhitePaperCreatorOptionsView(
                selectedStyle: $selectedReportStyle,
                selectedVoice: $selectedEditorialVoice,
                selectedLength: $selectedLength,
                instructions: $customInstructions,
                activeTheme: activeTheme,
                onOpenThemePicker: onOpenThemePicker
            )
        case .video:
            VideoCreatorOptionsView(
                selectedMode: $selectedVideoMode,
                selectedAspect: $selectedVideoAspect,
                selectedNarration: $selectedVideoNarration,
                burnCaptions: $videoBurnCaptions,
                instructions: $customInstructions,
                activeTheme: activeTheme,
                onOpenThemePicker: onOpenThemePicker
            )
        case .parallaxStory:
            ParallaxStoryCreatorOptionsView(
                activeTheme: activeTheme,
                onOpenThemePicker: onOpenThemePicker
            )
        case .audio:
            AudioCreatorOptionsView(
                selectedFormat: $selectedAudioFormat,
                selectedPodcastStyle: $selectedPodcastStyle,
                hostVoiceName: hostVoiceName
            )
        case .infographic:
            InfographicCreatorOptionsView(
                selectedOrientation: $selectedInfographicOrientation,
                instructions: $customInstructions,
                activeTheme: activeTheme,
                onOpenThemePicker: onOpenThemePicker
            )
        case .slides:
            SlidesCreatorOptionsView(
                selectedDeckMode: $selectedSlidesDeckMode,
                selectedSlideCount: $selectedSlidesTargetCount,
                instructions: $customInstructions,
                activeTheme: activeTheme,
                onOpenThemePicker: onOpenThemePicker
            )
        case .googleDoc:
            GoogleDocCreatorOptionsView(
                selectedStyle: $selectedReportStyle,
                activeTheme: activeTheme,
                onOpenThemePicker: onOpenThemePicker
            )
        case .googleSheet:
            GoogleSheetCreatorOptionsView(
                instructions: $customInstructions
            )
        }
    }
}

// MARK: - 1. White Paper Options

private struct WhitePaperCreatorOptionsView: View {
    @Binding var selectedStyle: ReportStyle
    @Binding var selectedVoice: EditorialVoice?
    @Binding var selectedLength: WhitePaperLengthPreset
    @Binding var instructions: String
    let activeTheme: VisualThemePreset
    let onOpenThemePicker: () -> Void

    private var accent: Color { PeerArtifactKind.whitePaper.creatorAccent }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            CreatorReportStyleStrip(
                title: "Publication Style",
                selectedStyle: $selectedStyle,
                accent: accent
            )

            CreatorEditorialVoiceStrip(
                selectedVoice: $selectedVoice,
                accent: accent
            )

            CreatorWhitePaperLengthCard(
                selectedLength: $selectedLength,
                accent: accent
            )

            CreatorThemePickerCard(
                theme: activeTheme,
                accent: accent,
                onOpenThemePicker: onOpenThemePicker
            )

            CreatorInstructionsCard(
                title: "Custom Instructions (Optional)",
                placeholder: "Focus on executive takeaways or board Q&A...",
                text: $instructions,
                accent: accent
            )
        }
    }
}

private struct CreatorReportStyleStrip: View {
    let title: String
    @Binding var selectedStyle: ReportStyle
    let accent: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text(title)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(selectedStyle.displayName)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(accent)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(ReportStyle.allCases) { style in
                        let isSelected = selectedStyle == style
                        Button {
                            MeekerHaptics.lightTap()
                            selectedStyle = style
                        } label: {
                            VStack(spacing: 6) {
                                ReportStyleThumbnail(
                                    style: style,
                                    isSelected: isSelected,
                                    size: CGSize(width: 44, height: 58)
                                )
                                Text(style.shortName)
                                    .font(.caption2.weight(isSelected ? .bold : .semibold))
                                    .foregroundStyle(isSelected ? accent : .primary)
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(
                                isSelected ? accent.opacity(0.11) : Color.primary.opacity(0.03),
                                in: RoundedRectangle(cornerRadius: 13, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 13, style: .continuous)
                                    .stroke(isSelected ? accent.opacity(0.55) : Color.primary.opacity(0.08), lineWidth: isSelected ? 1.4 : 1)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Text(selectedStyle.tagline)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

private struct CreatorEditorialVoiceStrip: View {
    @Binding var selectedVoice: EditorialVoice?
    let accent: Color

    private var activeVoice: EditorialVoice {
        selectedVoice ?? .briefer
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("Editorial Voice")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(activeVoice.displayName)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(accent)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(EditorialVoice.allCases) { voice in
                        let isSelected = activeVoice == voice
                        Button {
                            MeekerHaptics.lightTap()
                            selectedVoice = voice
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: voice.iconName)
                                    .font(.caption2.weight(.bold))
                                Text(voice.shortName)
                                    .font(.caption.weight(.semibold))
                            }
                            .padding(.horizontal, 11)
                            .padding(.vertical, 7.5)
                            .background(
                                isSelected ? accent.opacity(0.16) : Color.primary.opacity(0.04),
                                in: Capsule()
                            )
                            .overlay(
                                Capsule()
                                    .stroke(isSelected ? accent.opacity(0.50) : Color.primary.opacity(0.08), lineWidth: 1)
                            )
                            .foregroundStyle(isSelected ? accent : .primary)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Text(activeVoice.tagline)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

private struct CreatorWhitePaperLengthCard: View {
    @Binding var selectedLength: WhitePaperLengthPreset
    let accent: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Target Depth & Length")
                .font(.caption.weight(.bold))
                .foregroundStyle(.secondary)

            HStack(spacing: 10) {
                ForEach(WhitePaperLengthPreset.allCases) { preset in
                    let isSelected = selectedLength == preset
                    Button {
                        MeekerHaptics.lightTap()
                        selectedLength = preset
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(preset.displayName)
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(isSelected ? accent : .primary)
                                Spacer(minLength: 4)
                                if isSelected {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.caption)
                                        .foregroundStyle(accent)
                                }
                            }
                            Text(preset.detailLabel)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        .padding(11)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            isSelected ? accent.opacity(0.12) : Color.primary.opacity(0.035),
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(isSelected ? accent.opacity(0.48) : Color.primary.opacity(0.08), lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

// MARK: - 2. Video Options

private struct VideoCreatorOptionsView: View {
    @Binding var selectedMode: VideoProductionMode
    @Binding var selectedAspect: VideoAspectRatio
    @Binding var selectedNarration: VideoNarrationFormat
    @Binding var burnCaptions: Bool
    @Binding var instructions: String
    let activeTheme: VisualThemePreset
    let onOpenThemePicker: () -> Void

    private var accent: Color { PeerArtifactKind.video.creatorAccent }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 9) {
                Text("Production Mode")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)

                Picker("Production Mode", selection: $selectedMode) {
                    ForEach(VideoProductionMode.allCases) { mode in
                        Text(mode.shortName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)

                HStack(spacing: 6) {
                    Image(systemName: selectedMode.iconName)
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(accent)
                    Text(selectedMode.tagline)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(13)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))

            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 7) {
                    Text("Aspect Ratio")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.secondary)

                    Picker("Aspect Ratio", selection: $selectedAspect) {
                        ForEach(VideoAspectRatio.allCases) { ratio in
                            Text(ratio.displayName).tag(ratio)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                VStack(alignment: .leading, spacing: 7) {
                    Text("Narration Format")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.secondary)

                    Picker("Narration Format", selection: $selectedNarration) {
                        ForEach(VideoNarrationFormat.allCases) { format in
                            Text(format.displayName).tag(format)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                Divider().opacity(0.4)

                Toggle(isOn: $burnCaptions) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Burn-in Captions")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text("Embed clean kinetic subtitles directly into video frames")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .tint(accent)
            }
            .padding(13)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))

            CreatorThemePickerCard(
                theme: activeTheme,
                accent: accent,
                onOpenThemePicker: onOpenThemePicker
            )

            CreatorInstructionsCard(
                title: "Creative Direction (Optional)",
                placeholder: "e.g. Fast-paced executive briefing, highlight key metrics and risks...",
                text: $instructions,
                accent: accent
            )
        }
    }
}

// MARK: - 3. 2.5D Parallax Story Options

private struct ParallaxStoryCreatorOptionsView: View {
    let activeTheme: VisualThemePreset
    let onOpenThemePicker: () -> Void

    private var accent: Color { PeerArtifactKind.parallaxStory.creatorAccent }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            CreatorThemePickerCard(
                theme: activeTheme,
                accent: accent,
                onOpenThemePicker: onOpenThemePicker
            )

            VStack(alignment: .leading, spacing: 10) {
                PillBadge(
                    "4 chapters · 3-plane Vertex Nano Banana 3 RGBA · 60 Hz Gyro",
                    systemImage: "square.3.layers.3d.top.filled",
                    color: accent
                )

                Text("Each chapter composes foreground, midground, and atmospheric backdrop PNGs with true alpha cutouts for smooth scroll & gyroscope depth playback offline or via Web Reader.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(13)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(accent.opacity(0.24), lineWidth: 1)
            )
        }
    }
}

// MARK: - 4. Audio Options

private struct AudioCreatorOptionsView: View {
    @Binding var selectedFormat: AudioProductionFormat
    @Binding var selectedPodcastStyle: PodcastStyle
    let hostVoiceName: String

    private var accent: Color { PeerArtifactKind.audio.creatorAccent }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Audio Format")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)

                Picker("Audio Format", selection: $selectedFormat) {
                    ForEach(AudioProductionFormat.allCases) { format in
                        Text(format.displayName).tag(format)
                    }
                }
                .pickerStyle(.segmented)

                HStack(spacing: 6) {
                    Image(systemName: selectedFormat.iconName)
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(accent)
                    Text(
                        selectedFormat == .podcast
                            ? "Lively two-host deep-dive conversation featuring \(hostVoiceName) & co-host."
                            : "Studio-quality full narration in \(hostVoiceName)'s voice, cached offline."
                    )
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(13)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))

            if selectedFormat == .podcast {
                VStack(alignment: .leading, spacing: 9) {
                    Text("Podcast Conversation Style")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.secondary)

                    LazyVGrid(
                        columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)],
                        spacing: 8
                    ) {
                        ForEach(PodcastStyle.allCases) { style in
                            let isSelected = selectedPodcastStyle == style
                            Button {
                                MeekerHaptics.lightTap()
                                selectedPodcastStyle = style
                            } label: {
                                HStack(spacing: 6) {
                                    Text(style.displayName)
                                        .font(.caption.weight(.semibold))
                                        .lineLimit(1)
                                    Spacer(minLength: 2)
                                    if isSelected {
                                        Image(systemName: "checkmark.circle.fill")
                                            .font(.caption2)
                                    }
                                }
                                .padding(.horizontal, 11)
                                .padding(.vertical, 9)
                                .frame(maxWidth: .infinity)
                                .background(
                                    isSelected ? accent.opacity(0.15) : Color.primary.opacity(0.035),
                                    in: RoundedRectangle(cornerRadius: 11, style: .continuous)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                                        .stroke(isSelected ? accent.opacity(0.5) : Color.primary.opacity(0.08), lineWidth: 1)
                                )
                                .foregroundStyle(isSelected ? accent : .primary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(13)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
        }
    }
}

// MARK: - 5. 4K Infographic Poster Options

private struct InfographicCreatorOptionsView: View {
    @Binding var selectedOrientation: InfographicOrientation
    @Binding var instructions: String
    let activeTheme: VisualThemePreset
    let onOpenThemePicker: () -> Void

    private var accent: Color { PeerArtifactKind.infographic.creatorAccent }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Poster Orientation")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    PillBadge("Native 4K RGBA/PNG", systemImage: "sparkles", color: accent)
                }

                HStack(spacing: 10) {
                    ForEach(InfographicOrientation.allCases) { orientation in
                        let isSelected = selectedOrientation == orientation
                        Button {
                            MeekerHaptics.lightTap()
                            selectedOrientation = orientation
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: orientation.iconName)
                                    .font(.subheadline.weight(.bold))
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(orientation.shortName)
                                        .font(.caption.weight(.bold))
                                    Text(orientation == .landscape ? "16:9 Widescreen" : "3:4 Poster")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(11)
                            .frame(maxWidth: .infinity)
                            .background(
                                isSelected ? accent.opacity(0.14) : Color.primary.opacity(0.035),
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .stroke(isSelected ? accent.opacity(0.5) : Color.primary.opacity(0.08), lineWidth: 1)
                            )
                            .foregroundStyle(isSelected ? accent : .primary)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(13)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))

            CreatorThemePickerCard(
                theme: activeTheme,
                accent: accent,
                onOpenThemePicker: onOpenThemePicker
            )

            CreatorInstructionsCard(
                title: "Poster Focus (Optional)",
                placeholder: "e.g. Emphasize top 4 KPIs, timeline milestones, and side-by-side comparison...",
                text: $instructions,
                accent: accent
            )
        }
    }
}

// MARK: - 6. Google Slides Options

private struct SlidesCreatorOptionsView: View {
    @Binding var selectedDeckMode: SlideDeckMode
    @Binding var selectedSlideCount: Int?
    @Binding var instructions: String
    let activeTheme: VisualThemePreset
    let onOpenThemePicker: () -> Void

    private var accent: Color { PeerArtifactKind.slides.creatorAccent }
    private let slideCountChoices: [Int?] = [nil, 6, 8, 10, 12, 15]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Text("Deck Mode")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(selectedDeckMode.slideRangeLabel)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(accent)
                }

                LazyVGrid(
                    columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)],
                    spacing: 8
                ) {
                    ForEach(SlideDeckMode.allCases) { mode in
                        let isSelected = selectedDeckMode == mode
                        Button {
                            MeekerHaptics.lightTap()
                            selectedDeckMode = mode
                        } label: {
                            HStack(spacing: 7) {
                                Image(systemName: mode.iconName)
                                    .font(.caption.weight(.bold))
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(mode.shortName)
                                        .font(.caption.weight(.bold))
                                        .lineLimit(1)
                                    Text(mode.displayName)
                                        .font(.system(size: 10))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 9)
                            .frame(maxWidth: .infinity)
                            .background(
                                isSelected ? accent.opacity(0.15) : Color.primary.opacity(0.035),
                                in: RoundedRectangle(cornerRadius: 11, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 11, style: .continuous)
                                    .stroke(isSelected ? accent.opacity(0.5) : Color.primary.opacity(0.08), lineWidth: 1)
                            )
                            .foregroundStyle(isSelected ? accent : .primary)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(13)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))

            CreatorThemePickerCard(
                theme: activeTheme,
                accent: accent,
                onOpenThemePicker: onOpenThemePicker
            )

            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Text("Target Slide Count")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(selectedSlideCount.map { "\($0) slides" } ?? "Auto")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(accent)
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(slideCountChoices, id: \.self) { count in
                            let isSelected = selectedSlideCount == count
                            Button {
                                MeekerHaptics.lightTap()
                                selectedSlideCount = count
                            } label: {
                                Text(count.map { "\($0)" } ?? "Auto")
                                    .font(.caption.weight(.bold).monospacedDigit())
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 7)
                                    .background(
                                        isSelected ? accent.opacity(0.16) : Color.primary.opacity(0.04),
                                        in: Capsule()
                                    )
                                    .overlay(
                                        Capsule()
                                            .stroke(isSelected ? accent.opacity(0.5) : Color.primary.opacity(0.08), lineWidth: 1)
                                    )
                                    .foregroundStyle(isSelected ? accent : .primary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                PillBadge(
                    "Native transparent cutouts + SVG charts · 100% editable",
                    systemImage: "rectangle.stack.fill",
                    color: accent
                )
            }
            .padding(13)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))

            CreatorInstructionsCard(
                title: "Deck Instructions (Optional)",
                placeholder: "e.g. Tailor for C-suite board review, add competitive matrix slide...",
                text: $instructions,
                accent: accent
            )
        }
    }
}

// MARK: - 7. Google Doc Options

private struct GoogleDocCreatorOptionsView: View {
    @Binding var selectedStyle: ReportStyle
    let activeTheme: VisualThemePreset
    let onOpenThemePicker: () -> Void

    private var accent: Color { PeerArtifactKind.googleDoc.creatorAccent }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            CreatorThemePickerCard(
                theme: activeTheme,
                accent: accent,
                onOpenThemePicker: onOpenThemePicker
            )

            CreatorReportStyleStrip(
                title: "Document Style",
                selectedStyle: $selectedStyle,
                accent: accent
            )

            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "doc.text.fill")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(accent)
                    .padding(.top, 2)
                Text("Exports a styled native Google Doc directly to your Google Drive with embedded vector charts and visuals.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(13)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(accent.opacity(0.22), lineWidth: 1)
            )
        }
    }
}

// MARK: - 8. Google Sheet Options

private struct GoogleSheetCreatorOptionsView: View {
    @Binding var instructions: String

    private var accent: Color { PeerArtifactKind.googleSheet.creatorAccent }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 9) {
                PillBadge(
                    "Multi-tab workbook with live formulas",
                    systemImage: "tablecells.fill",
                    color: accent
                )

                Text("Structures verified figures, comparisons, and KPI models into clean multi-tab Google Sheets with live SUM/AVERAGE/growth formulas in your Drive.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(13)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(accent.opacity(0.24), lineWidth: 1)
            )

            CreatorInstructionsCard(
                title: "Focus Instructions (Optional)",
                placeholder: "e.g. Compare unit economics across top 5 vendors with 2027 forecast tab...",
                text: $instructions,
                accent: accent
            )
        }
    }
}

// MARK: - Shared Modular Cards

private struct CreatorThemePickerCard: View {
    let theme: VisualThemePreset
    let accent: Color
    let onOpenThemePicker: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Visual Theme")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
                Spacer()
                VisualThemeSwatchChip(theme: theme, action: onOpenThemePicker)
            }

            Text(theme.tagline)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(accent.opacity(0.14), lineWidth: 1)
        )
    }
}

private struct CreatorInstructionsCard: View {
    let title: String
    let placeholder: String
    @Binding var text: String
    let accent: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
                Spacer()
                if !text.isEmpty {
                    Button("Clear") {
                        text = ""
                    }
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(accent)
                    .buttonStyle(.plain)
                }
            }

            TextField(placeholder, text: $text, axis: .vertical)
                .font(.subheadline)
                .lineLimit(2...4)
                .padding(10)
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .stroke(Color.primary.opacity(0.08), lineWidth: 1)
                )
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

// MARK: - Sticky Bottom CTA Bar

private struct CreatorBottomCTABar: View {
    let kind: PeerArtifactKind
    let existingCount: Int
    let onSubmit: () -> Void

    private var accent: Color { kind.creatorAccent }

    private var buttonLabel: String {
        if existingCount > 0 || kind.supportsMultipleVariants {
            return "Render \(kind.displayName) Variant →"
        }
        return "Render \(kind.displayName) →"
    }

    var body: some View {
        VStack(spacing: 0) {
            Divider().opacity(0.5)
            Button(action: onSubmit) {
                HStack(spacing: 8) {
                    Image(systemName: kind.iconName)
                        .font(.subheadline.weight(.bold))
                    Text(buttonLabel)
                        .font(.subheadline.weight(.bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .background(accent, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .foregroundStyle(.white)
                .shadow(color: accent.opacity(0.28), radius: 8, y: 3)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 12)
        }
        .background(.ultraThinMaterial)
    }
}
