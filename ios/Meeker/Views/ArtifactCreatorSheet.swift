import MeekerCore
import SwiftUI

// MARK: - Peer Format Visual Styling

private extension PeerArtifactKind {
    var creatorAccent: Color { MeekerTheme.amber }

    var themePickerTitle: String {
        switch self {
        case .whitePaper: return "White Paper Visual Theme"
        case .tutorial: return "Tutorial Visual Theme"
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
            return "Choose from 21 curated editorial palettes & typography directions for this White Paper variant."
        case .tutorial:
            return "Choose the paper accent palette for your step-by-step Tutorial PDF and interactive reader."
        case .video:
            return "Choose from 21 curated art directions for your narrated video overview."
        case .parallaxStory:
            return "Sets the palette, atmospheric depth, and typography across every 2.5D parallax chapter."
        case .infographic:
            return "Choose from 21 curated art directions for your 4K infographic poster."
        case .slides:
            return "Choose from 21 curated palettes & art directions for your Google Slides deck."
        case .googleDoc:
            return "Choose from 21 curated color & typography themes for your native Google Doc."
        case .audio, .googleSheet:
            return "Choose a curated visual theme."
        }
    }
}

// MARK: - Flat Snapshot (Zero arm64 Release Stack Bloat)

private struct ArtifactCreatorSnapshot: Sendable {
    let reportId: String
    let updatedAt: String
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
    let defaultImmersive: ImmersivePodcastSettings?
    let defaultInfographicOrientation: InfographicOrientation
    let defaultSlidesDeckMode: SlideDeckMode
    let defaultTutorialLearnerName: String
    let defaultTutorialCoachingMode: TutorialCoachingMode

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
        defaultDocThemeId: String?,
        defaultTutorialThemeId: String?
    ) -> [PeerArtifactKind: String] {
        let fallbackStyle = report.style
        let wpThemeId = resolveThemeId(report.activeWhitePaperVariant?.visualThemeId, fallbackStyle: fallbackStyle)
        let tutorialThemeId = resolveThemeId(defaultTutorialThemeId ?? report.tutorialThemeId, fallbackStyle: .academic)
        let videoThemeId = resolveThemeId(defaultVideoThemeId ?? report.videoThemeId, fallbackStyle: report.videoStyle ?? fallbackStyle)
        let parallaxThemeId = resolveThemeId(report.parallaxStoryThemeId ?? defaultInfographicThemeId ?? defaultVideoThemeId, fallbackStyle: fallbackStyle)
        let infoThemeId = resolveThemeId(defaultInfographicThemeId ?? report.infographicThemeId, fallbackStyle: report.infographicStyle ?? fallbackStyle)
        let slidesThemeId = resolveThemeId(defaultSlidesThemeId ?? report.googleSlidesThemeId, fallbackStyle: report.googleSlidesStyle ?? fallbackStyle)
        let docThemeId = resolveThemeId(defaultDocThemeId ?? report.googleDocThemeId, fallbackStyle: fallbackStyle)
        return [
            .whitePaper: wpThemeId,
            .tutorial: tutorialThemeId,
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
            defaultDocThemeId: preferences?.defaultDocThemeId,
            defaultTutorialThemeId: preferences?.defaultTutorialThemeId
        )

        let videoMode = report.videoMode ?? preferences?.defaultVideoMode ?? .explainer
        let videoAspect = report.videoAspectRatio ?? preferences?.defaultVideoAspectRatio ?? .landscape
        let videoNarration = report.videoNarrationFormat ?? (videoMode == .cinematic ? .narrator : .twoHost)
        let videoBurnCaptions = report.videoBurnCaptions ?? preferences?.defaultVideoBurnCaptions ?? false
        let audioFormat = report.fullAudioFormat ?? .audiobook
        let podcastStyle = report.fullAudioPodcastStyle ?? .conversational
        let infoOrientation = report.infographicOrientation ?? preferences?.defaultInfographicOrientation ?? .portrait
        let slidesMode = report.googleSlidesMode ?? preferences?.brandKit?.defaultDeckMode ?? .strategy
        let learnerName = report.tutorialLearnerName ?? preferences?.defaultTutorialLearnerName ?? ""
        let coachingMode = report.tutorialCoachingMode.flatMap(TutorialCoachingMode.init(rawValue:))
            ?? preferences?.defaultTutorialCoachingMode
            ?? .tutor

        return ArtifactCreatorSnapshot(
            reportId: report.id,
            updatedAt: report.updatedAt,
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
            defaultImmersive: report.fullAudioImmersive,
            defaultInfographicOrientation: infoOrientation,
            defaultSlidesDeckMode: slidesMode,
            defaultTutorialLearnerName: learnerName,
            defaultTutorialCoachingMode: coachingMode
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
    let immersive: ImmersivePodcastSettings?
    let infographicOrientation: InfographicOrientation
    let slidesDeckMode: SlideDeckMode
    let slidesTargetCount: Int?
    let tutorialLearnerName: String?
    let tutorialSubject: TutorialSubject
    let tutorialCoachingMode: TutorialCoachingMode
    let instructions: String?
}

// MARK: - Unified Artifact Creator Sheet (v2.8.0)

struct ArtifactCreatorSheet: View {
    @Environment(MeekerAppModel.self) private var model: MeekerAppModel?
    @Environment(\.dismiss) private var dismiss

    let report: WhitePaperReport
    let initialKind: PeerArtifactKind
    let onDismiss: () -> Void
    let onSubmitted: () -> Void
    @State private var confirmReplace = false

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
    @State private var immersive = ImmersivePodcastSettings()
    @State private var audioSuggestions: [ImmersiveRecommendation] = []

    @State private var selectedInfographicOrientation: InfographicOrientation = .portrait

    @State private var selectedSlidesDeckMode: SlideDeckMode = .strategy
    @State private var selectedSlidesTargetCount: Int? = nil

    @State private var tutorialLearnerName: String = ""
    @State private var tutorialSubject: TutorialSubject = .auto
    @State private var tutorialCoachingMode: TutorialCoachingMode = .tutor

    @State private var customInstructions: String = ""

    init(
        report: WhitePaperReport,
        initialKind: PeerArtifactKind = .whitePaper,
        instructions: String = "",
        onSubmitted: @escaping () -> Void = {},
        onDismiss: @escaping () -> Void = {}
    ) {
        self.report = report
        self.initialKind = initialKind
        self.onDismiss = onDismiss
        self.onSubmitted = onSubmitted
        _customInstructions = State(initialValue: instructions)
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

    private var startsFirstPaper: Bool {
        guard selectedKind == .whitePaper, let model, model.whitePaperReports.index(forKey: report.id) == nil else { return false }
        return model.actionItems.contains { $0.id == report.actionItemId && $0.whitePaperId == nil }
    }

    private var waitingForSources: Bool {
        report.effectiveOriginKind == .userSources && model?.whitePaperReports.index(forKey: report.id) == nil
    }

    private var activeVoiceName: String {
        model?.preferences.voiceName ?? "Aoede"
    }

    private var isImmersive: Bool {
        selectedKind == .audio && selectedAudioFormat == .immersive
    }

    private var directionsTooLong: Bool {
        isImmersive && (immersive.instructions?.utf16.count ?? 0) > ImmersivePodcastSettings.instructionLimit
    }

    @inline(never)
    private func refreshAudioSuggestions() {
        if let model, let idx = model.whitePaperReports.index(forKey: report.id) {
            audioSuggestions = ImmersiveRecommendation.suggestions(for: model.whitePaperReports.values[idx])
        } else {
            audioSuggestions = ImmersiveRecommendation.suggestions(for: report)
        }
    }

    @inline(never)
    private func loadPreview(style: PodcastStyle, settings: ImmersivePodcastSettings) async throws -> Data {
        guard let model else { throw MeekerAPIError.offline }
        return try await model.previewImmersivePodcast(
            report: model.whitePaperReports[report.id] ?? report,
            podcastStyle: style,
            immersive: settings
        )
    }

    var body: some View {
        let snapshot = makeSnapshot()
        let activeTheme = resolvedTheme(for: selectedKind, snapshot: snapshot)
        let existingCount = snapshot.existingCount(for: selectedKind)

        NavigationStack {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(report.title).font(.title2.bold())
                            Text(selectedKind.projectDescription).foregroundStyle(.secondary)
                            if report.effectiveOriginKind == .userSources {
                                Label("Your sources only", systemImage: "lock")
                                    .font(.subheadline.weight(.medium))
                            }
                            if existingCount > 0 {
                                Text(existingWorkNotice)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .padding(.top, 4)
                            }
                            if selectedKind == .googleSheet,
                               let url = ExternalWebURL.validated(report.googleSheetUrl) {
                                Link("Open in Google Sheets", destination: url).padding(.top, 6)
                            }
                        }
                        .padding(.horizontal, 4)

                        if waitingForSources {
                            ProgressView("Loading your sources…")
                        } else if startsFirstPaper {
                            Text("This starts web research for your first white paper. You can choose the length, theme and other directions for later editions.")
                                .font(.subheadline).foregroundStyle(.secondary)
                            CreatorReportStyleStrip(title: "Publication style", selectedStyle: syncedReportStyleBinding, accent: MeekerTheme.amber)
                            CreatorEditorialVoiceStrip(selectedVoice: $selectedEditorialVoice, accent: MeekerTheme.amber)
                        } else {
                            CreatorOptionsRouterView(
                                selectedKind: selectedKind,
                                activeTheme: activeTheme,
                                hostVoiceName: activeVoiceName,
                                selectedReportStyle: syncedReportStyleBinding,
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
                                tutorialLearnerName: $tutorialLearnerName,
                                tutorialSubject: $tutorialSubject,
                                tutorialCoachingMode: $tutorialCoachingMode,
                                customInstructions: $customInstructions,
                                onOpenThemePicker: {
                                    showThemePicker = true
                                }
                            )
                            if isImmersive {
                                ImmersivePodcastEditor(
                                    style: $selectedPodcastStyle,
                                    settings: $immersive,
                                    suggestions: audioSuggestions
                                )
                                .onChange(of: snapshot.updatedAt, initial: true) { refreshAudioSuggestions() }
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 14)
                    .padding(.bottom, 28)
                }
            }
            .background(MeekerTheme.groupedBackground)
            .navigationTitle(selectedKind.projectLabel)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Picker("Format", selection: $selectedKind) {
                            ForEach(PeerArtifactKind.allCases) { kind in
                                Label(kind.projectLabel, systemImage: kind.iconName).tag(kind)
                            }
                        }
                    } label: {
                        Image(systemName: "arrow.triangle.2.circlepath")
                    }
                    .accessibilityLabel("Change format")
                }
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        onDismiss()
                        dismiss()
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 0) {
                    if isImmersive && !waitingForSources {
                        ImmersivePreviewBar(
                            style: selectedPodcastStyle,
                            settings: immersive,
                            reportVersion: snapshot.updatedAt,
                            load: loadPreview
                        )
                        .disabled(model == nil || directionsTooLong)
                    }
                    CreatorBottomCTABar(
                        kind: selectedKind,
                        existingCount: existingCount,
                        isImmersive: isImmersive,
                        onSubmit: {
                            if selectedKind == .audio && existingCount > 0 {
                                confirmReplace = true
                            } else {
                                submitSelectedArtifact(snapshot: snapshot)
                            }
                        }
                    )
                    .disabled(model == nil || waitingForSources || directionsTooLong ||
                        (selectedKind == .googleSheet && existingCount > 0 &&
                         customInstructions.trimmingCharacters(in: .whitespacesAndNewlines).count < 3))
                }
            }
            .alert("Replace the current audio?", isPresented: $confirmReplace) {
                Button("Cancel", role: .cancel) {}
                Button("Replace audio", role: .destructive) { submitSelectedArtifact(snapshot: snapshot) }
            } message: {
                Text("This project keeps one recording. Share or save a copy first if you want to keep the current audio.")
            }
            .sheet(isPresented: $showThemePicker) {
                VisualThemePickerSheet(
                    title: selectedKind.themePickerTitle,
                    subtitle: selectedKind.themePickerSubtitle,
                    selectedThemeId: activeTheme.id
                ) { chosen in
                    selectedThemeByKind[selectedKind] = chosen.id
                    if selectedKind == .whitePaper || selectedKind == .googleDoc {
                        selectedReportStyle = chosen.baseStyle
                    }
                }
            }
            .onAppear {
                bootstrapDefaultsIfNeeded(from: snapshot)
            }
        }
    }

    private var syncedReportStyleBinding: Binding<ReportStyle> {
        Binding(
            get: { selectedReportStyle },
            set: { newStyle in
                selectedReportStyle = newStyle
                let defaultThemeId = VisualThemePreset.defaultTheme(for: newStyle).id
                if selectedKind == .whitePaper || selectedKind == .googleDoc {
                    selectedThemeByKind[selectedKind] = defaultThemeId
                }
            }
        )
    }

    private var existingWorkNotice: String {
        switch selectedKind {
        case .audio: "A new recording replaces the current audio."
        case .googleSheet: "Describe a change below to update this workbook in place."
        default: "This creates a new version. Earlier versions stay in Studio."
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
        if initialKind == .audio && customInstructions.localizedCaseInsensitiveContains("immersive") {
            selectedAudioFormat = .immersive
        } else if initialKind == .audio && customInstructions.localizedCaseInsensitiveContains("podcast") {
            selectedAudioFormat = .podcast
        } else if initialKind == .audio && customInstructions.localizedCaseInsensitiveContains("audiobook") {
            selectedAudioFormat = .audiobook
        } else {
            selectedAudioFormat = snapshot.defaultAudioFormat
        }
        selectedPodcastStyle = snapshot.defaultPodcastStyle
        if snapshot.defaultAudioFormat == .immersive, let saved = snapshot.defaultImmersive {
            immersive = saved
        } else if MeekerVoicePreset.curated.contains(where: { $0.name == activeVoiceName }) {
            // Keep the user's preferred host without assigning the same voice to both speakers.
            if immersive.cast[1].voiceName == activeVoiceName {
                immersive.cast[1].voiceName = immersive.cast[0].voiceName
            }
            immersive.cast[0].voiceName = activeVoiceName
        }
        if initialKind == .audio && !customInstructions.isEmpty {
            immersive.instructions = customInstructions
        }
        selectedInfographicOrientation = snapshot.defaultInfographicOrientation
        selectedSlidesDeckMode = snapshot.defaultSlidesDeckMode
        tutorialLearnerName = snapshot.defaultTutorialLearnerName
        tutorialCoachingMode = snapshot.defaultTutorialCoachingMode
    }

    @inline(never)
    private func submitSelectedArtifact(snapshot: ArtifactCreatorSnapshot) {
        let trimmed = customInstructions.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveInstructions = trimmed.isEmpty ? nil : trimmed
        let chosenTheme = resolvedTheme(for: selectedKind, snapshot: snapshot)

        let trimmedLearner = tutorialLearnerName.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveLearner = trimmedLearner.isEmpty ? nil : trimmedLearner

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
            immersive: isImmersive ? immersive : nil,
            infographicOrientation: selectedInfographicOrientation,
            slidesDeckMode: selectedSlidesDeckMode,
            slidesTargetCount: selectedSlidesTargetCount,
            tutorialLearnerName: effectiveLearner,
            tutorialSubject: tutorialSubject,
            tutorialCoachingMode: tutorialCoachingMode,
            instructions: effectiveInstructions
        )

        MeekerHaptics.actionApproved()

        if let activeModel = model {
            launchSubmissionTask(payload: payload, model: activeModel, reportId: snapshot.reportId)
        }

        onSubmitted()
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
        } else if payload.kind == .whitePaper,
                  let item = model.actionItems.first(where: { $0.id == fallbackReport.actionItemId }),
                  item.whitePaperId == nil {
            // A brief without a saved report has no variant endpoint yet.
            await model.upgradeToWhitePaper(item, style: payload.reportStyle, editorialVoice: payload.editorialVoice)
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

            case .tutorial:
                if payload.tutorialLearnerName != model.preferences.defaultTutorialLearnerName
                    || payload.tutorialCoachingMode != model.preferences.defaultTutorialCoachingMode {
                    model.updatePreferences { prefs in
                        prefs.defaultTutorialLearnerName = payload.tutorialLearnerName
                        prefs.defaultTutorialCoachingMode = payload.tutorialCoachingMode
                    }
                }
                await model.generateTutorial(
                    for: report.id,
                    style: ReportStyle.academic.rawValue,
                    visualThemeId: payload.themeId,
                    learnerName: payload.tutorialLearnerName,
                    subject: payload.tutorialSubject,
                    coachingMode: payload.tutorialCoachingMode,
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
                    podcastStyle: payload.audioFormat == .audiobook ? nil : payload.podcastStyle,
                    cohostVoiceName: nil,
                    immersive: payload.immersive,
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

// MARK: - Format settings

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
    @Binding var tutorialLearnerName: String
    @Binding var tutorialSubject: TutorialSubject
    @Binding var tutorialCoachingMode: TutorialCoachingMode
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
        case .tutorial:
            TutorialCreatorOptionsView(
                learnerName: $tutorialLearnerName,
                selectedSubject: $tutorialSubject,
                selectedCoachingMode: $tutorialCoachingMode,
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
                    .font(.headline)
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
                        .hoverEffect(.highlight)
                        .accessibilityLabel(
                            SelectionAccessibilityFormatter.combinedLabel(
                                title: style.displayName,
                                detail: style.tagline
                            )
                        )
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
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
                Text("Editorial voice")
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
                            .higTouchTarget(minWidth: nil)
                        }
                        .buttonStyle(.plain)
                        .hoverEffect(.highlight)
                        .accessibilityLabel(
                            SelectionAccessibilityFormatter.combinedLabel(
                                title: voice.displayName,
                                detail: voice.tagline
                            )
                        )
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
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
            Text("Length")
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
                        .higTouchTarget(minWidth: nil)
                    }
                    .buttonStyle(.plain)
                    .hoverEffect(.highlight)
                    .accessibilityLabel(
                        SelectionAccessibilityFormatter.combinedLabel(
                            title: preset.displayName,
                            detail: preset.detailLabel
                        )
                    )
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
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
                Text("Video style")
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
                        Text("Include captions")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text("Captions stay visible during playback.")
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

private struct TutorialCreatorOptionsView: View {
    @Binding var learnerName: String
    @Binding var selectedSubject: TutorialSubject
    @Binding var selectedCoachingMode: TutorialCoachingMode
    @Binding var instructions: String
    let activeTheme: VisualThemePreset
    let onOpenThemePicker: () -> Void

    private var accent: Color { TutorialStudioPalette.teal }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Student Name (Optional)")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
                TextField("e.g. Alexander", text: $learnerName)
                    .font(.subheadline)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(MeekerTheme.groupedBackground, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .stroke(Color.primary.opacity(0.1), lineWidth: 1)
                    )
                Text("Personalizes \"Ask <Name>\" coaching prompts & headers. Saved as your default.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding(13)
            .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 15, style: .continuous))

            VStack(alignment: .leading, spacing: 8) {
                Text("Coaching Style")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
                Picker("Coaching Mode", selection: $selectedCoachingMode) {
                    ForEach(TutorialCoachingMode.allCases) { mode in
                        Label(mode.displayName, systemImage: mode.iconName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                Text(selectedCoachingMode.subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding(13)
            .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 15, style: .continuous))

            VStack(alignment: .leading, spacing: 8) {
                Text("Subject Focus")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(TutorialSubject.allCases) { subj in
                            let selected = selectedSubject == subj
                            Button {
                                MeekerHaptics.lightTap()
                                selectedSubject = subj
                            } label: {
                                Label(subj.shortName, systemImage: subj.iconName)
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 11)
                                    .padding(.vertical, 7)
                                    .background(selected ? accent : MeekerTheme.groupedBackground, in: Capsule())
                                    .foregroundStyle(selected ? .white : .primary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(13)
            .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 15, style: .continuous))

            CreatorThemePickerCard(
                theme: activeTheme,
                accent: accent,
                onOpenThemePicker: onOpenThemePicker
            )

            VStack(alignment: .leading, spacing: 8) {
                Text("Focus & Instructions (Optional)")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
                TextField("e.g. Show every factoring step, verify vertices & include trig graphs", text: $instructions, axis: .vertical)
                    .lineLimit(2...4)
                    .font(.subheadline)
                    .padding(10)
                    .background(MeekerTheme.groupedBackground, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            }
            .padding(13)
            .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 15, style: .continuous))

            VStack(alignment: .leading, spacing: 8) {
                PillBadge(
                    "Pixel-first vision · SymPy verified · XeLaTeX PDF + Interactive Tutor",
                    systemImage: "graduationcap.fill",
                    color: accent
                )
                Text("Reads uploaded screenshots/PDFs directly, independently checks math & graphs, and compiles both a printable US Letter PDF and an interactive hide/reveal tutor reader.")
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

                Text("Scroll or tilt your iPhone to explore each chapter. Download the story for offline viewing.")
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

    private var formatDescription: String {
        switch selectedFormat {
        case .audiobook: "Full narration in \(hostVoiceName)’s voice, available offline."
        case .podcast: "A conversation between \(hostVoiceName) and a co-host."
        case .immersive: "Direct two or three speakers and mix in music and sound effects. Previews leave your saved audio untouched."
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Format")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)

                Picker("Audio Format", selection: $selectedFormat) {
                    ForEach(AudioProductionFormat.allCases) { format in
                        Text(format.shortName).tag(format)
                    }
                }
                .pickerStyle(.segmented)

                HStack(spacing: 6) {
                    Image(systemName: selectedFormat.iconName)
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(accent)
                    Text(formatDescription)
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
                    Text("Podcast style")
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
                                .higTouchTarget(minWidth: nil)
                            }
                            .buttonStyle(.plain)
                            .hoverEffect(.highlight)
                            .accessibilityLabel(style.displayName)
                            .accessibilityAddTraits(isSelected ? .isSelected : [])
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

// MARK: - Immersive Podcast

private struct ImmersivePodcastEditor: View {
    @Binding var style: PodcastStyle
    @Binding var settings: ImmersivePodcastSettings
    let suggestions: [ImmersiveRecommendation]

    private var voices: Set<String> { Set(settings.cast.map(\.voiceName)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if !suggestions.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Label("Suggested for your sources", systemImage: "sparkles")
                        .font(.headline)
                    ForEach(suggestions) { suggestion in
                        suggestionButton(suggestion)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Label("Show", systemImage: "waveform").font(.headline)
                LabeledContent("Podcast style") {
                    Picker("Podcast style", selection: $style) {
                        ForEach(PodcastStyle.allCases) { Text($0.displayName).tag($0) }
                    }.labelsHidden()
                }
                LabeledContent("Language") {
                    Picker("Language", selection: $settings.language) {
                        ForEach(ImmersiveLanguage.allCases) { Text($0.displayName).tag($0) }
                    }.labelsHidden()
                }
                LabeledContent("Speaking pace") {
                    Picker("Speaking pace", selection: $settings.pace) {
                        ForEach(ImmersivePace.allCases) { Text($0.displayName).tag($0) }
                    }.labelsHidden()
                }
            }
            .podcastCard()

            castEditor

            VStack(alignment: .leading, spacing: 8) {
                Label("Sound", systemImage: "music.note").font(.headline)
                LabeledContent("Music") {
                    Picker("Music", selection: $settings.music) {
                        ForEach(ImmersiveMusic.allCases) { Text($0.displayName).tag($0) }
                    }.labelsHidden()
                }
                if settings.music != .off {
                    Text("Music fades under the voices.").font(.footnote).foregroundStyle(.secondary)
                }
                Divider()
                Toggle("Sound effects", isOn: $settings.effects)
                    .accessibilityIdentifier("podcast.effects")
                Text("Add ambience and transitions between topics.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            .podcastCard()

            let count = settings.instructions?.utf16.count ?? 0
            let limit = ImmersivePodcastSettings.instructionLimit
            CreatorInstructionsCard(
                title: "Directions (optional)",
                placeholder: "Open with the biggest surprise. Explain the evidence behind it.",
                text: Binding(
                    get: { settings.instructions ?? "" },
                    set: { settings.instructions = $0.isEmpty ? nil : $0 }
                ),
                accent: MeekerTheme.amber
            )
            if count > limit {
                Text("Shorten the directions to \(limit) characters to preview or create your podcast.")
                    .font(.footnote).foregroundStyle(.red)
            }
        }
        .font(.subheadline)
        .tint(MeekerTheme.amber)
    }

    private func suggestionButton(_ suggestion: ImmersiveRecommendation) -> some View {
        let selected = style == suggestion.style && settings.music == suggestion.music && settings.pace == suggestion.pace
        return Button {
            MeekerHaptics.lightTap()
            style = suggestion.style
            settings.music = suggestion.music
            settings.pace = suggestion.pace
        } label: {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(suggestion.style.displayName).font(.body.weight(.semibold))
                    Text("\(suggestion.music.displayName) music · \(suggestion.pace.displayName) pace")
                        .font(.caption.weight(.semibold)).foregroundStyle(MeekerTheme.amber)
                    Text(suggestion.reason).font(.footnote).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.title3).foregroundStyle(selected ? MeekerTheme.amber : Color.secondary)
            }
            .multilineTextAlignment(.leading)
            .padding(14)
            .background(selected ? MeekerTheme.amber.opacity(0.08) : MeekerTheme.cardBackground,
                        in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(
                selected ? MeekerTheme.amber.opacity(0.55) : Color.primary.opacity(0.08)
            ))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint("Applies this style, music and pace.")
        .accessibilityIdentifier("podcast.suggestion.\(suggestion.style.rawValue)")
    }

    private var castEditor: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Cast", systemImage: "person.2").font(.headline)
            ForEach($settings.cast, id: \.voiceName) { $speaker in
                let role = speaker == settings.cast.first ? "Host" : (speaker == settings.cast.dropFirst().first ? "Co-host" : "Guest")
                Divider()
                LabeledContent(role) {
                    Picker("\(role) voice", selection: $speaker.voiceName) {
                        ForEach(MeekerVoicePreset.curated.filter { $0.name == speaker.voiceName || !voices.contains($0.name) }) { voice in
                            Text(voice.name).tag(voice.name)
                        }
                    }.labelsHidden()
                }
                .fontWeight(.semibold)
                LabeledContent("Personality") {
                    Picker("\(role) personality", selection: $speaker.personality) {
                        ForEach(ImmersivePersonality.allCases) { Text($0.displayName).tag($0) }
                    }.labelsHidden()
                }
                LabeledContent("Accent") {
                    Picker("\(role) accent", selection: $speaker.accent) {
                        ForEach(ImmersiveAccent.allCases) { Text($0.displayName).tag($0) }
                    }.labelsHidden()
                }
            }
            Divider()
            if settings.cast.count == 3 {
                Button("Remove guest", systemImage: "person.badge.minus") { settings.cast.removeLast() }
            } else if let unused = MeekerVoicePreset.curated.first(where: { !voices.contains($0.name) }) {
                Button("Add a guest", systemImage: "person.badge.plus") {
                    settings.cast.append(ImmersiveSpeaker(voiceName: unused.name, personality: .analytical))
                }
            }
        }
        .podcastCard()
    }
}

private extension View {
    func podcastCard() -> some View {
        padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16))
    }
}

/// A preview belongs to this sheet, report revision and exact set of directions.
/// Replaying it never re-renders the episode or writes to the full-audio cache.
private struct ImmersivePreviewBar: View {
    let style: PodcastStyle
    let settings: ImmersivePodcastSettings
    let reportVersion: String
    let load: @MainActor (PodcastStyle, ImmersivePodcastSettings) async throws -> Data

    @Environment(\.scenePhase) private var scenePhase
    @State private var audioId = UUID().uuidString
    @State private var request: UUID?
    @State private var clip: Data?
    @State private var errorMessage: String?

    private var player: AudioBriefPlayer { .shared }
    private var isActive: Bool { player.isActive(id: audioId) }
    private var isPlaying: Bool { player.isCurrentlyPlaying(id: audioId) }

    var body: some View {
        VStack(spacing: 6) {
            if let errorMessage {
                Text(errorMessage).font(.footnote).foregroundStyle(.red).lineLimit(3)
            }
            HStack(spacing: 12) {
                if request != nil {
                    ProgressView().controlSize(.small)
                    Text("Mixing preview…").foregroundStyle(.secondary)
                    Spacer()
                    Button("Cancel preview") { clear() }
                } else if let clip {
                    Button {
                        toggle(clip)
                    } label: {
                        Label(isPlaying ? "Pause" : (isActive ? "Resume" : "Replay"),
                              systemImage: isPlaying ? "pause.fill" : "play.fill")
                    }
                    ProgressView(value: isActive ? min(player.currentTime, 30) : 0, total: 30)
                        .accessibilityLabel("Preview progress")
                    Text("0:\(String(format: "%02d", isActive ? Int(player.currentTime) : 0)) / 0:30")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    if isActive {
                        Button {
                            player.seek(to: 0)
                            if !isPlaying { toggle(clip) }
                        } label: {
                            Image(systemName: "backward.end.fill").frame(minWidth: 44, minHeight: 44)
                        }
                        .accessibilityLabel("Restart preview")
                    }
                } else {
                    Button {
                        generate()
                    } label: {
                        Label("Play 30-second preview", systemImage: "play.circle.fill")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                }
            }
            .font(.subheadline.weight(.semibold))
            .frame(minHeight: 44)
        }
        .tint(MeekerTheme.amber)
        .padding(.horizontal, 16)
        .background(.ultraThinMaterial)
        .task(id: request) {
            guard let id = request else { return }
            do {
                let data = try await load(style, settings)
                guard !Task.isCancelled, id == request else { return }
                request = nil
                clip = data
                if scenePhase == .active { toggle(data) }
            } catch {
                guard !Task.isCancelled, id == request else { return }
                request = nil
                errorMessage = "Could not create the preview. \(error.localizedDescription)"
            }
        }
        .onChange(of: settings) { clear() }
        .onChange(of: style) { clear() }
        .onChange(of: reportVersion) { clear() }
        .onDisappear { clear() }
    }

    private func generate() {
        clear()
        request = UUID()
    }

    private func toggle(_ data: Data) {
        do {
            try player.togglePreview(id: audioId, data: data)
        } catch {
            clip = nil
            errorMessage = "Could not play the preview. \(error.localizedDescription)"
        }
    }

    private func clear() {
        request = nil
        if isActive { player.stop() }
        clip = nil
        errorMessage = nil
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
                    Text("Orientation")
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
                            .higTouchTarget(minWidth: nil)
                        }
                        .buttonStyle(.plain)
                        .hoverEffect(.highlight)
                        .accessibilityLabel(
                            SelectionAccessibilityFormatter.combinedLabel(
                                title: orientation.shortName,
                                detail: orientation == .landscape ? "16:9 Widescreen" : "3:4 Poster"
                            )
                        )
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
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

struct SlidesCreatorOptionsView: View {
    @Binding var selectedDeckMode: SlideDeckMode
    @Binding var selectedSlideCount: Int?
    @Binding var instructions: String
    let activeTheme: VisualThemePreset
    let onOpenThemePicker: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(spacing: 12) {
                LabeledContent("Mode") {
                    Picker("Mode", selection: $selectedDeckMode) {
                        ForEach(SlideDeckMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .labelsHidden()
                }
                Divider()
                LabeledContent("Slide count") {
                    Picker("Slide count", selection: $selectedSlideCount) {
                        Text("Auto").tag(Int?.none)
                        ForEach(5...30, id: \.self) { count in
                            Text("\(count)").tag(Optional(count))
                        }
                    }
                    .labelsHidden()
                }
                Divider()
                LabeledContent("Theme") {
                    VisualThemeSwatchChip(theme: activeTheme, action: onOpenThemePicker)
                }
            }
            .padding(16)
            .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16))

            CreatorInstructionsCard(
                title: "Directions",
                placeholder: "Who is this for? What should stand out?",
                text: $instructions,
                accent: MeekerTheme.amber
            )
            Label("Saved to your Google Drive", systemImage: "externaldrive")
                .font(.subheadline).foregroundStyle(.secondary).padding(.horizontal, 4)
        }
        .tint(MeekerTheme.amber)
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
                Text("Saved in Google Drive with the figures and style you selected.")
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

                Text("Organize figures and comparisons into a Google Sheets workbook in your Drive.")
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
                title: "Directions",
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
                Text("Theme")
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
                    .font(.headline)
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
                .meekerPaste()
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
    let isImmersive: Bool
    let onSubmit: () -> Void

    private var accent: Color { kind.creatorAccent }

    private var buttonLabel: String {
        if kind == .audio && existingCount > 0 { return "Replace audio" }
        if isImmersive { return "Create full podcast" }
        if kind == .googleSheet && existingCount > 0 { return "Update spreadsheet" }
        if kind == .googleDoc { return "Save to Google Docs" }
        return "Create \(kind.projectLabel.lowercased())"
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
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 12)
        }
        .background(.ultraThinMaterial)
    }
}
