import MeekerCore
import SwiftUI

// MARK: - Peer Format Visual Styling

private extension PeerArtifactKind {
    var creatorAccent: Color {
        switch self {
        case .studyDeck: return TutorialStudioPalette.teal
        case .interactiveExplainer: return InteractiveExplainerPalette.accent
        case .knowledgeMap: return KnowledgeMapPalette.accent
        case .practiceExam: return PracticeExamPalette.accent
        case .decisionMatrix: return DecisionMatrixPalette.accent
        default: return MeekerTheme.amber
        }
    }

    var themePickerTitle: String {
        switch self {
        case .whitePaper: return "White Paper Visual Theme"
        case .tutorial: return "Tutorial Visual Theme"
        case .studyDeck: return "Study Deck Visual Theme"
        case .interactiveExplainer: return "Interactive Explainer Visual Theme"
        case .knowledgeMap: return "Knowledge Map Visual Theme"
        case .practiceExam: return "Practice Exam Visual Theme"
        case .decisionMatrix: return "Decision Matrix Visual Theme"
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
        case .studyDeck:
            return "Choose the accent palette & typography mood for your interactive Study Deck and shared student flashcards."
        case .interactiveExplainer:
            return "Choose the palette & typography mood for your interactive sliders, live SVG charts, and system diagrams."
        case .knowledgeMap:
            return "Choose the color & typography direction for your interactive node graph and vector SVG export."
        case .practiceExam:
            return "Choose the accent palette for your printable exam packet, answer key, and web exam portal."
        case .decisionMatrix:
            return "Choose the editorial theme for your 1-page Decision Memo PDF and interactive trade-off workbench."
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

private extension TutorialSubject {
    var tutorialGuidanceHint: String {
        switch self {
        case .auto:
            return "Automatically detects your discipline from attached notes, slides, worksheets, or problem sets."
        case .math:
            return "Includes SymPy-verified algebraic steps, coordinate-plane graphs & step-by-step checks."
        case .chemistry:
            return "Includes IUPAC molar-mass & sig-fig verification, Lewis/VSEPR, orbital diagrams & factor-label train tracks."
        case .stem:
            return "Includes unit-checked derivations, physics & engineering diagrams & quantitative verification."
        case .coding:
            return "Includes syntax-highlighted code traces, complexity analysis & step-by-step dry runs."
        case .emergencyCare:
            return "Includes deterministic protocol flowcharts & practical skills checkoff steps."
        case .filmMedia:
            return "Includes film dossier, mise-en-scène shot breakdown & comparative matrix."
        case .humanities:
            return "Includes thesis framing, textual evidence analysis & structured writing rubrics."
        }
    }

    var tutorialInstructionsPlaceholder: String {
        switch self {
        case .chemistry:
            return "e.g. Balance redox equations, show sig-fig rounding & Lewis/VSEPR shapes"
        case .emergencyCare:
            return "e.g. Emphasize adult/child/infant CPR ratios, AED pad placement & scene safety"
        case .filmMedia:
            return "e.g. Analyze cinematography, lighting motifs & compare narrative structure"
        case .coding:
            return "e.g. Walk through recursion trees, edge cases & Big-O time/space complexity"
        case .humanities:
            return "e.g. Focus on close-reading quotes, counterarguments & essay structure"
        default:
            return "e.g. Show every factoring step, verify vertices & include trig graphs"
        }
    }

    var studyDeckGuidanceHint: String {
        switch self {
        case .auto:
            return "Mixes active-recall Q&A, fill-in-the-blank cloze, formulas, and multiple-choice questions automatically."
        case .math:
            return "Builds LaTeX/MathML formula recall, identity derivations, theorem cloze cards & quick quizzes."
        case .chemistry:
            return "Builds \\ce{} formula cards, polyatomic ions, stoichiometry, VSEPR geometries & reaction cloze drills."
        case .stem:
            return "Builds laws, unit conversions, dimensional-analysis formulas & conceptual multiple-choice drills."
        case .coding:
            return "Builds algorithm complexity cards, API/syntax cloze prompts & trace-output quizzes."
        case .emergencyCare:
            return "Builds timed clinical scenarios, compression/ventilation ratios, protocol sequences & skills checkoffs."
        case .filmMedia:
            return "Builds film-terms flashcards, mise-en-scène & editing analysis prompts & directorial comparisons."
        case .humanities:
            return "Builds key concept definitions, historical/literary connections & evidence-recall drills."
        }
    }

    var studyDeckInstructionsPlaceholder: String {
        switch self {
        case .chemistry:
            return "Focus on polyatomic ions, solubility rules, and Chapter 4 stoichiometry"
        case .emergencyCare:
            return "Focus on AHA BLS CPR ratios, AED sequence, choking relief, and shock signs"
        case .filmMedia:
            return "Focus on mise-en-scène vocabulary, camera movements, and editing transitions"
        case .math:
            return "Focus on trig identities, derivative rules, and integration-by-parts patterns"
        case .coding:
            return "Focus on Big-O bounds, graph traversals, and Swift concurrency pitfalls"
        default:
            return "Focus on key formulas, definitions, exam weak spots, or specific chapters..."
        }
    }

    var practiceExamGuidanceHint: String {
        switch self {
        case .auto:
            return "Inherits your project’s detected subject automatically (or STEM if unset) and tailors question types accordingly."
        case .math:
            return "Mixes symbolic/numeric calculations, multi-step free-response derivations, and concept checks with tolerance grading."
        case .chemistry:
            return "Includes balanced chemical & net-ionic equation questions, sig-fig & unit-checked stoichiometry, and numeric grading."
        case .stem:
            return "Mixes quantitative derivations, unit-checked numeric problems, conceptual MCQs, and free-response prompts."
        case .coding:
            return "Focuses on code tracing, algorithmic complexity, debugging edge cases, and structured short-answer rubrics."
        case .emergencyCare:
            return "Includes timed clinical vignettes, protocol sequences, compression/ventilation ratios, and decision checkoffs."
        case .filmMedia:
            return "Focuses on mise-en-scène analysis, cinematography/editing terminology, comparative prompts, and rubric-graded responses."
        case .humanities:
            return "Focuses on textual evidence, argument evaluation, historical/literary synthesis, and rubric-graded short responses."
        }
    }

    var practiceExamInstructionsPlaceholder: String {
        switch self {
        case .chemistry:
            return "e.g. Emphasize stoichiometry, significant figures, balanced redox equations, and acid-base equilibria"
        case .math:
            return "e.g. Emphasize trig identities, derivatives, and 2 multi-step proof/derivation problems"
        case .coding:
            return "e.g. Focus on Big-O complexity, graph traversals, recursion traces, and edge cases"
        case .emergencyCare:
            return "e.g. Emphasize adult/pediatric CPR ratios, AED sequencing, airway management, and shock vignettes"
        case .filmMedia:
            return "e.g. Focus on mise-en-scène, lighting motifs, editing continuity, and comparative director analysis"
        case .humanities:
            return "e.g. Focus on primary-source evidence, counterarguments, and thematic comparisons"
        case .stem, .auto:
            return "e.g. Emphasize stoichiometry, significant figures, and 2 multi-step derivations"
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
    let defaultStudyDeckSubject: TutorialSubject
    let defaultStudyDeckProtocolStandard: String
    let defaultPracticeExamSubject: TutorialSubject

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
        let studyDeckThemeId = resolveThemeId(
            report.activeStudyDeckVariant?.visualThemeId ?? defaultTutorialThemeId ?? report.tutorialThemeId,
            fallbackStyle: .academic
        )
        let videoThemeId = resolveThemeId(defaultVideoThemeId ?? report.videoThemeId, fallbackStyle: report.videoStyle ?? fallbackStyle)
        let parallaxThemeId = resolveThemeId(report.parallaxStoryThemeId ?? defaultInfographicThemeId ?? defaultVideoThemeId, fallbackStyle: fallbackStyle)
        let infoThemeId = resolveThemeId(defaultInfographicThemeId ?? report.infographicThemeId, fallbackStyle: report.infographicStyle ?? fallbackStyle)
        let slidesThemeId = resolveThemeId(defaultSlidesThemeId ?? report.googleSlidesThemeId, fallbackStyle: report.googleSlidesStyle ?? fallbackStyle)
        let docThemeId = resolveThemeId(defaultDocThemeId ?? report.googleDocThemeId, fallbackStyle: fallbackStyle)
        return [
            .whitePaper: wpThemeId,
            .tutorial: tutorialThemeId,
            .studyDeck: studyDeckThemeId,
            .interactiveExplainer: resolveThemeId(report.explainerThemeId ?? defaultInfographicThemeId, fallbackStyle: fallbackStyle),
            .knowledgeMap: resolveThemeId(report.knowledgeMapThemeId ?? defaultTutorialThemeId, fallbackStyle: fallbackStyle),
            .practiceExam: resolveThemeId(report.practiceExamThemeId ?? defaultTutorialThemeId, fallbackStyle: .academic),
            .decisionMatrix: resolveThemeId(report.decisionMatrixThemeId ?? defaultSlidesThemeId, fallbackStyle: .consulting),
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
        let studyDeckSubject = report.activeStudyDeckVariant?.parsedSubject
            ?? report.activeTutorialVariant.flatMap { TutorialSubject(rawValue: $0.subject) }
            ?? .auto
        let studyDeckProtocolStandard = report.activeStudyDeckVariant?.protocolStandard ?? ""
        let practiceExamSubject = PracticeExamCreatorDefaults.resolveDefaultSubject(
            activeExamSubject: report.activePracticeExamVariant?.subject,
            activeStudyDeckSubject: report.activeStudyDeckVariant?.subject,
            activeTutorialSubject: report.activeTutorialVariant?.subject,
            reportTutorialSubject: report.tutorialSubject
        )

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
            defaultTutorialCoachingMode: coachingMode,
            defaultStudyDeckSubject: studyDeckSubject,
            defaultStudyDeckProtocolStandard: studyDeckProtocolStandard,
            defaultPracticeExamSubject: practiceExamSubject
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
    let infographicFormat: InfographicFormat
    let infographicRenderMode: InfographicRenderMode
    let slidesDeckMode: SlideDeckMode
    let slidesTargetCount: Int?
    let tutorialLearnerName: String?
    let tutorialSubject: TutorialSubject
    let tutorialCoachingMode: TutorialCoachingMode
    let studyDeckSubject: TutorialSubject
    let studyDeckCardCount: Int
    let studyDeckProtocolStandard: String?
    let explainerDomain: ExplainerDomainKind
    let knowledgeMapMode: KnowledgeMapMode
    let practiceExamMode: PracticeExamMode
    let practiceExamSubject: TutorialSubject
    let practiceExamQuestionCount: Int
    let practiceExamTimeLimitMinutes: Int
    let documentTemplateKind: DocumentTemplateKind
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

    @State private var selectedKind: PeerArtifactKind
    @State private var didBootstrapDefaults = false
    @State private var showThemePicker = false

    // Format-specific selections
    @State private var selectedReportStyle: ReportStyle = .editorial
    @State private var selectedEditorialVoice: EditorialVoice? = .briefer
    @State private var selectedLength: WhitePaperLengthPreset = .comprehensive
    @State private var selectedDocumentTemplate: DocumentTemplateKind = .executiveMemo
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
    @State private var selectedInfographicFormat: InfographicFormat = .portrait
    @State private var selectedInfographicRenderMode: InfographicRenderMode = .hybridVector

    @State private var selectedSlidesDeckMode: SlideDeckMode = .strategy
    @State private var selectedSlidesTargetCount: Int? = nil

    @State private var tutorialLearnerName: String = ""
    @State private var tutorialSubject: TutorialSubject = .auto
    @State private var tutorialCoachingMode: TutorialCoachingMode = .tutor

    @State private var studyDeckSubject: TutorialSubject = .auto
    @State private var studyDeckCardCount: Int = 18
    @State private var studyDeckProtocolStandard: String = ""
    @State private var explainerDomain: ExplainerDomainKind = .auto
    @State private var knowledgeMapMode: KnowledgeMapMode = .conceptPrerequisite
    @State private var practiceExamMode: PracticeExamMode = .midterm
    @State private var practiceExamSubject: TutorialSubject = .auto
    @State private var practiceExamQuestionCount: Int = 12
    @State private var practiceExamTimeLimitMinutes: Int = 45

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
                                selectedInfographicFormat: $selectedInfographicFormat,
                                selectedInfographicRenderMode: $selectedInfographicRenderMode,
                                selectedSlidesDeckMode: $selectedSlidesDeckMode,
                                selectedSlidesTargetCount: $selectedSlidesTargetCount,
                                tutorialLearnerName: $tutorialLearnerName,
                                tutorialSubject: $tutorialSubject,
                                tutorialCoachingMode: $tutorialCoachingMode,
                                studyDeckSubject: $studyDeckSubject,
                                studyDeckCardCount: $studyDeckCardCount,
                                studyDeckProtocolStandard: $studyDeckProtocolStandard,
                                explainerDomain: $explainerDomain,
                                knowledgeMapMode: $knowledgeMapMode,
                                practiceExamMode: $practiceExamMode,
                                practiceExamSubject: $practiceExamSubject,
                                practiceExamQuestionCount: $practiceExamQuestionCount,
                                practiceExamTimeLimitMinutes: $practiceExamTimeLimitMinutes,
                                documentTemplateKind: $selectedDocumentTemplate,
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
                            submitSelectedArtifact(snapshot: snapshot)
                        }
                    )
                    .disabled(model == nil || waitingForSources || directionsTooLong ||
                        (selectedKind == .googleSheet && existingCount > 0 &&
                         customInstructions.trimmingCharacters(in: .whitespacesAndNewlines).count < 3))
                }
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
        tutorialSubject = snapshot.defaultStudyDeckSubject
        studyDeckSubject = snapshot.defaultStudyDeckSubject
        studyDeckProtocolStandard = snapshot.defaultStudyDeckProtocolStandard
        practiceExamSubject = snapshot.defaultPracticeExamSubject
    }

    @inline(never)
    private func submitSelectedArtifact(snapshot: ArtifactCreatorSnapshot) {
        let trimmed = customInstructions.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveInstructions = trimmed.isEmpty ? nil : trimmed
        let chosenTheme = resolvedTheme(for: selectedKind, snapshot: snapshot)

        let trimmedLearner = tutorialLearnerName.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveLearner = trimmedLearner.isEmpty ? nil : trimmedLearner

        let trimmedProtocol = studyDeckProtocolStandard.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveProtocol = (studyDeckSubject == .emergencyCare && !trimmedProtocol.isEmpty) ? trimmedProtocol : nil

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
            infographicOrientation: selectedInfographicFormat == .landscape ? .landscape : selectedInfographicOrientation,
            infographicFormat: selectedInfographicFormat,
            infographicRenderMode: selectedInfographicRenderMode,
            slidesDeckMode: selectedSlidesDeckMode,
            slidesTargetCount: selectedSlidesTargetCount,
            tutorialLearnerName: effectiveLearner,
            tutorialSubject: tutorialSubject,
            tutorialCoachingMode: tutorialCoachingMode,
            studyDeckSubject: studyDeckSubject,
            studyDeckCardCount: studyDeckCardCount,
            studyDeckProtocolStandard: effectiveProtocol,
            explainerDomain: explainerDomain,
            knowledgeMapMode: knowledgeMapMode,
            practiceExamMode: practiceExamMode,
            practiceExamSubject: practiceExamSubject,
            practiceExamQuestionCount: practiceExamQuestionCount,
            practiceExamTimeLimitMinutes: practiceExamTimeLimitMinutes,
            documentTemplateKind: selectedDocumentTemplate,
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

            case .studyDeck:
                _ = await model.generateStudyDeck(
                    for: report.id,
                    subject: payload.studyDeckSubject,
                    cardCount: payload.studyDeckCardCount,
                    visualThemeId: payload.themeId,
                    instructions: payload.instructions,
                    protocolStandard: payload.studyDeckProtocolStandard,
                    force: true
                )

            case .interactiveExplainer:
                _ = await model.generateInteractiveExplainer(
                    for: report.id,
                    domain: payload.explainerDomain,
                    visualThemeId: payload.themeId,
                    style: resolvedTheme.baseStyle.rawValue,
                    instructions: payload.instructions,
                    sourceVariantId: nil,
                    force: true
                )

            case .knowledgeMap:
                _ = await model.generateKnowledgeMap(
                    for: report.id,
                    mode: payload.knowledgeMapMode,
                    visualThemeId: payload.themeId,
                    style: resolvedTheme.baseStyle.rawValue,
                    instructions: payload.instructions,
                    force: true
                )

            case .practiceExam:
                _ = await model.generatePracticeExam(
                    for: report.id,
                    mode: payload.practiceExamMode,
                    subject: payload.practiceExamSubject,
                    questionCount: payload.practiceExamQuestionCount,
                    timeLimitMinutes: payload.practiceExamTimeLimitMinutes,
                    visualThemeId: payload.themeId,
                    style: resolvedTheme.baseStyle.rawValue,
                    instructions: payload.instructions,
                    force: true
                )

            case .decisionMatrix:
                _ = await model.generateDecisionMatrix(
                    for: report.id,
                    visualThemeId: payload.themeId,
                    style: resolvedTheme.baseStyle.rawValue,
                    instructions: payload.instructions,
                    force: true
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
                    format: payload.infographicFormat,
                    renderMode: payload.infographicRenderMode,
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
                    visualTheme: payload.themeId,
                    templateKind: payload.documentTemplateKind,
                    instructions: payload.instructions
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
    @Binding var selectedInfographicFormat: InfographicFormat
    @Binding var selectedInfographicRenderMode: InfographicRenderMode
    @Binding var selectedSlidesDeckMode: SlideDeckMode
    @Binding var selectedSlidesTargetCount: Int?
    @Binding var tutorialLearnerName: String
    @Binding var tutorialSubject: TutorialSubject
    @Binding var tutorialCoachingMode: TutorialCoachingMode
    @Binding var studyDeckSubject: TutorialSubject
    @Binding var studyDeckCardCount: Int
    @Binding var studyDeckProtocolStandard: String
    @Binding var explainerDomain: ExplainerDomainKind
    @Binding var knowledgeMapMode: KnowledgeMapMode
    @Binding var practiceExamMode: PracticeExamMode
    @Binding var practiceExamSubject: TutorialSubject
    @Binding var practiceExamQuestionCount: Int
    @Binding var practiceExamTimeLimitMinutes: Int
    @Binding var documentTemplateKind: DocumentTemplateKind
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
        case .studyDeck:
            StudyDeckCreatorOptionsView(
                selectedSubject: $studyDeckSubject,
                cardCount: $studyDeckCardCount,
                protocolStandard: $studyDeckProtocolStandard,
                instructions: $customInstructions,
                activeTheme: activeTheme,
                onOpenThemePicker: onOpenThemePicker
            )
        case .interactiveExplainer:
            InteractiveExplainerCreatorOptionsView(
                selectedDomain: $explainerDomain,
                instructions: $customInstructions,
                activeTheme: activeTheme,
                onOpenThemePicker: onOpenThemePicker
            )
        case .knowledgeMap:
            KnowledgeMapCreatorOptionsView(
                selectedMode: $knowledgeMapMode,
                instructions: $customInstructions,
                activeTheme: activeTheme,
                onOpenThemePicker: onOpenThemePicker
            )
        case .practiceExam:
            PracticeExamCreatorOptionsView(
                selectedMode: $practiceExamMode,
                selectedSubject: $practiceExamSubject,
                questionCount: $practiceExamQuestionCount,
                timeLimitMinutes: $practiceExamTimeLimitMinutes,
                instructions: $customInstructions,
                activeTheme: activeTheme,
                onOpenThemePicker: onOpenThemePicker
            )
        case .decisionMatrix:
            DecisionMatrixCreatorOptionsView(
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
                selectedFormat: $selectedInfographicFormat,
                selectedRenderMode: $selectedInfographicRenderMode,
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
                selectedTemplate: $documentTemplateKind,
                selectedStyle: $selectedReportStyle,
                instructions: $customInstructions,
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
                HStack {
                    Text("Subject Focus")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(selectedSubject.displayName)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(accent)
                }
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
                            .accessibilityLabel(subj.displayName)
                            .accessibilityAddTraits(selected ? .isSelected : [])
                        }
                    }
                }
                Text(selectedSubject.tutorialGuidanceHint)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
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
                TextField(selectedSubject.tutorialInstructionsPlaceholder, text: $instructions, axis: .vertical)
                    .lineLimit(2...4)
                    .font(.subheadline)
                    .padding(10)
                    .background(MeekerTheme.groupedBackground, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            }
            .padding(13)
            .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 15, style: .continuous))

            VStack(alignment: .leading, spacing: 8) {
                PillBadge(
                    tutorialSummaryBadge,
                    systemImage: selectedSubject == .auto ? "graduationcap.fill" : selectedSubject.iconName,
                    color: accent
                )
                Text(tutorialSummaryDescription)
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

    private var tutorialSummaryBadge: String {
        switch selectedSubject {
        case .chemistry:
            return "IUPAC Molar-Mass & Sig-Fig Verified · Lewis/VSEPR · XeLaTeX PDF"
        case .emergencyCare:
            return "Protocol Flowcharts · Skills Checkoff Steps · Printable Guide"
        case .filmMedia:
            return "Film Dossier · Mise-en-Scène Breakdown · Comparative Matrix"
        default:
            return "Pixel-first vision · SymPy verified · XeLaTeX PDF + Interactive Tutor"
        }
    }

    private var tutorialSummaryDescription: String {
        switch selectedSubject {
        case .chemistry:
            return "Reads lab notes and problem sets directly, verifies stoichiometry, molar masses, and sig figs, and typesets factor-label train tracks, Lewis/VSEPR structures, and orbital diagrams."
        case .emergencyCare:
            return "Extracts clinical algorithms from your training materials into deterministic protocol flowcharts, ratio tables, and practical skills checkoff sheets."
        case .filmMedia:
            return "Organizes your screenings and readings into a film dossier, frame-by-frame mise-en-scène shot breakdown, and comparative analytical matrix."
        default:
            return "Reads uploaded screenshots/PDFs directly, independently checks math & graphs, and compiles both a printable US Letter PDF and an interactive hide/reveal tutor reader."
        }
    }
}

// MARK: - 3b. Spaced-Repetition Study Deck Options

private struct StudyDeckCreatorOptionsView: View {
    @Binding var selectedSubject: TutorialSubject
    @Binding var cardCount: Int
    @Binding var protocolStandard: String
    @Binding var instructions: String
    let activeTheme: VisualThemePreset
    let onOpenThemePicker: () -> Void

    private static let cardCountOptions: [Int] = [12, 18, 24, 30]
    private static let protocolPresets: [String] = [
        "AHA BLS (2025)",
        "Red Cross First Aid/CPR/AED",
        "NREMT EMT",
    ]

    private var accent: Color { PeerArtifactKind.studyDeck.creatorAccent }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Subject")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(selectedSubject.displayName)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(accent)
                }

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
                            .accessibilityLabel(subj.displayName)
                            .accessibilityAddTraits(selected ? .isSelected : [])
                        }
                    }
                }

                Text(selectedSubject.studyDeckGuidanceHint)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(13)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 15, style: .continuous))

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Deck Size")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(cardCount) cards")
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(accent)
                }

                Picker("Card Count", selection: $cardCount) {
                    ForEach(Self.cardCountOptions, id: \.self) { count in
                        Text("\(count)").tag(count)
                    }
                }
                .pickerStyle(.segmented)

                Text("Balances Q&A, fill-in-the-blank cloze, formulas, scenarios, and multiple-choice recall.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding(13)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 15, style: .continuous))

            if selectedSubject == .emergencyCare {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Protocol Standard (Optional)")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.secondary)

                    TextField("e.g. AHA BLS (2025) or Red Cross First Aid/CPR/AED", text: $protocolStandard)
                        .font(.subheadline)
                        .meekerPaste()
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .background(MeekerTheme.groupedBackground, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .stroke(Color.primary.opacity(0.1), lineWidth: 1)
                        )

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(Self.protocolPresets, id: \.self) { preset in
                                let isChosen = protocolStandard.trimmingCharacters(in: .whitespacesAndNewlines) == preset
                                Button {
                                    MeekerHaptics.lightTap()
                                    protocolStandard = preset
                                } label: {
                                    Text(preset)
                                        .font(.caption2.weight(.semibold))
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .background(
                                            isChosen ? accent.opacity(0.18) : MeekerTheme.groupedBackground,
                                            in: Capsule()
                                        )
                                        .foregroundStyle(isChosen ? accent : .secondary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    Text("Tags clinical scenario cards and aligns CPR/AED ratios to your certifying guideline.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .padding(13)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
            }

            CreatorThemePickerCard(
                theme: activeTheme,
                accent: accent,
                onOpenThemePicker: onOpenThemePicker
            )

            CreatorInstructionsCard(
                title: "Custom Focus Instructions (Optional)",
                placeholder: selectedSubject.studyDeckInstructionsPlaceholder,
                text: $instructions,
                accent: accent
            )

            VStack(alignment: .leading, spacing: 8) {
                PillBadge(
                    "SM-2 Spaced Repetition · MathML & Chemistry · Student Share Link",
                    systemImage: "rectangle.on.rectangle.angled",
                    color: accent
                )
                Text("Tracks ease factor, intervals, and mastery across iPhone, iPad, Mac, and your shareable Student Study Portal.")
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
    @Binding var selectedFormat: InfographicFormat
    @Binding var selectedRenderMode: InfographicRenderMode
    @Binding var instructions: String
    let activeTheme: VisualThemePreset
    let onOpenThemePicker: () -> Void

    private var accent: Color { PeerArtifactKind.infographic.creatorAccent }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Render Engine")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    PillBadge(
                        selectedRenderMode == .hybridVector ? "Vector Text + Edit Copy" : "Native 4K RGBA/PNG",
                        systemImage: selectedRenderMode == .hybridVector ? "square.on.square.squareshape.controlhandles" : "sparkles",
                        color: accent
                    )
                }

                HStack(spacing: 10) {
                    ForEach(InfographicRenderMode.allCases) { mode in
                        let isSelected = selectedRenderMode == mode
                        Button {
                            MeekerHaptics.lightTap()
                            selectedRenderMode = mode
                            if mode == .illustrated && (selectedFormat == .carousel || selectedFormat == .printSheet) {
                                selectedFormat = selectedOrientation == .landscape ? .landscape : .portrait
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(mode.displayName)
                                    .font(.caption.weight(.bold))
                                Text(mode.tagline)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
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

            VStack(alignment: .leading, spacing: 10) {
                Text("Format")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)

                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                    ForEach(InfographicFormat.allCases) { fmt in
                        let isSelected = selectedFormat == fmt
                        Button {
                            MeekerHaptics.lightTap()
                            selectedFormat = fmt
                            selectedOrientation = fmt == .landscape ? .landscape : .portrait
                            if fmt == .carousel || fmt == .printSheet {
                                selectedRenderMode = .hybridVector
                            }
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: fmt.iconName)
                                    .font(.subheadline.weight(.bold))
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(fmt.displayName)
                                        .font(.caption.weight(.bold))
                                    Text(fmt.ratioLabel)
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
                                title: fmt.displayName,
                                detail: fmt.ratioLabel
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

// MARK: - 7. Purpose-Built Document Options

private struct GoogleDocCreatorOptionsView: View {
    @Binding var selectedTemplate: DocumentTemplateKind
    @Binding var selectedStyle: ReportStyle
    @Binding var instructions: String
    let activeTheme: VisualThemePreset
    let onOpenThemePicker: () -> Void

    private var accent: Color { PeerArtifactKind.googleDoc.creatorAccent }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                Text("DOCUMENT TEMPLATE")
                    .font(.caption2.weight(.bold))
                    .tracking(0.8)
                    .foregroundStyle(.secondary)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 145), spacing: 8)], spacing: 8) {
                    ForEach(DocumentTemplateKind.allCases) { tmpl in
                        let isSelected = selectedTemplate == tmpl
                        Button {
                            selectedTemplate = tmpl
                            MeekerHaptics.lightTap()
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Label(tmpl.shortName, systemImage: tmpl.systemImage)
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(isSelected ? .white : .primary)
                                Text(tmpl.tagline)
                                    .font(.caption2)
                                    .foregroundStyle(isSelected ? .white.opacity(0.88) : .secondary)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                            }
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(isSelected ? accent : accent.opacity(0.07))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .stroke(isSelected ? accent : accent.opacity(0.22), lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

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

            CreatorInstructionsCard(
                title: "Directions (optional)",
                placeholder: "e.g. Audience is the CFO; focus on Q3 CapEx trade-offs and key milestones",
                text: $instructions,
                accent: accent
            )

            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "doc.text.fill")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(accent)
                    .padding(.top, 2)
                Text("Generates a native Word (.docx), PDF, and Markdown document with zero sign-in required — plus 1-tap sync to Google Docs.")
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

// MARK: - Interactive Explainer Options

private struct InteractiveExplainerCreatorOptionsView: View {
    @Binding var selectedDomain: ExplainerDomainKind
    @Binding var instructions: String
    let activeTheme: VisualThemePreset
    let onOpenThemePicker: () -> Void

    private var accent: Color { InteractiveExplainerPalette.accent }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Model Domain")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(selectedDomain.displayName)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(accent)
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(ExplainerDomainKind.allCases) { domain in
                            let selected = selectedDomain == domain
                            Button {
                                MeekerHaptics.lightTap()
                                selectedDomain = domain
                            } label: {
                                Text(domain.shortName)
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
                Text("Generates interactive sliders, toggle switches, scenario presets, live SVG charts, system flow diagrams, and sensitivity tornados.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding(13)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 15, style: .continuous))

            CreatorThemePickerCard(
                theme: activeTheme,
                accent: accent,
                onOpenThemePicker: onOpenThemePicker
            )

            CreatorInstructionsCard(
                title: "Custom Levers & Scenarios (Optional)",
                placeholder: "e.g. Add sliders for carbon price & renewable speed, a methane toggle, and 1.5°C vs Baseline presets",
                text: $instructions,
                accent: accent
            )
        }
    }
}

// MARK: - Knowledge Map Options

private struct KnowledgeMapCreatorOptionsView: View {
    @Binding var selectedMode: KnowledgeMapMode
    @Binding var instructions: String
    let activeTheme: VisualThemePreset
    let onOpenThemePicker: () -> Void

    private var accent: Color { KnowledgeMapPalette.accent }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Graph Mode")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(selectedMode.displayName)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(accent)
                }
                HStack(spacing: 8) {
                    ForEach(KnowledgeMapMode.allCases) { mode in
                        let selected = selectedMode == mode
                        Button {
                            MeekerHaptics.lightTap()
                            selectedMode = mode
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(mode.shortName)
                                    .font(.caption.weight(.bold))
                                Text(mode.subtitle)
                                    .font(.caption2)
                                    .lineLimit(2)
                                    .opacity(selected ? 0.92 : 0.72)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                            .background(selected ? accent : MeekerTheme.groupedBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .foregroundStyle(selected ? .white : .primary)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(13)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 15, style: .continuous))

            CreatorThemePickerCard(
                theme: activeTheme,
                accent: accent,
                onOpenThemePicker: onOpenThemePicker
            )

            CreatorInstructionsCard(
                title: "Focus Concepts or Chapters (Optional)",
                placeholder: "e.g. Map Chapters 4–6 reaction mechanisms and highlight exam prerequisites",
                text: $instructions,
                accent: accent
            )
        }
    }
}

// MARK: - Practice Exam Options

private struct PracticeExamCreatorOptionsView: View {
    @Binding var selectedMode: PracticeExamMode
    @Binding var selectedSubject: TutorialSubject
    @Binding var questionCount: Int
    @Binding var timeLimitMinutes: Int
    @Binding var instructions: String
    let activeTheme: VisualThemePreset
    let onOpenThemePicker: () -> Void

    private var accent: Color { PracticeExamPalette.accent }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Exam Format")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(questionCount) questions · \(timeLimitMinutes) min")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(accent)
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(PracticeExamMode.allCases) { mode in
                            let selected = selectedMode == mode
                            Button {
                                MeekerHaptics.lightTap()
                                selectedMode = mode
                                questionCount = mode.defaultQuestionCount
                                timeLimitMinutes = mode.defaultMinutes
                            } label: {
                                Text(mode.displayName)
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 8)
                                    .background(selected ? accent : MeekerTheme.groupedBackground, in: Capsule())
                                    .foregroundStyle(selected ? .white : .primary)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(mode.displayName)
                            .accessibilityAddTraits(selected ? .isSelected : [])
                        }
                    }
                }
                Stepper("Questions: \(questionCount)", value: $questionCount, in: 4...25)
                    .font(.caption.weight(.semibold))
                Stepper("Time limit: \(timeLimitMinutes) min", value: $timeLimitMinutes, in: 5...180, step: 5)
                    .font(.caption.weight(.semibold))
            }
            .padding(13)
            .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 15, style: .continuous))

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Subject Focus")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(selectedSubject.displayName)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(accent)
                }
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
                            .accessibilityLabel(subj.displayName)
                            .accessibilityAddTraits(selected ? .isSelected : [])
                        }
                    }
                }
                Text(selectedSubject.practiceExamGuidanceHint)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(13)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 15, style: .continuous))

            CreatorThemePickerCard(
                theme: activeTheme,
                accent: accent,
                onOpenThemePicker: onOpenThemePicker
            )

            CreatorInstructionsCard(
                title: "Exam Scope & Focus (Optional)",
                placeholder: selectedSubject.practiceExamInstructionsPlaceholder,
                text: $instructions,
                accent: accent
            )
        }
    }
}

// MARK: - Decision Matrix Options

private struct DecisionMatrixCreatorOptionsView: View {
    @Binding var instructions: String
    let activeTheme: VisualThemePreset
    let onOpenThemePicker: () -> Void

    private var accent: Color { DecisionMatrixPalette.accent }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Weighted Trade-Off Analysis")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(accent)
                Text("Compares 3–5 options across weighted criteria with cited evidence cells, dealbreaker toggles, live sensitivity flip detection, a 1-page Decision Memo PDF, and 1-tap Commit Actions to Today.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding(13)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 15, style: .continuous))

            CreatorThemePickerCard(
                theme: activeTheme,
                accent: accent,
                onOpenThemePicker: onOpenThemePicker
            )

            CreatorInstructionsCard(
                title: "Options, Criteria & Dealbreakers (Optional)",
                placeholder: "e.g. Compare Vendor A, B, and C on TCO (35%), Latency (30%), SOC2 compliance (dealbreaker), and migration effort",
                text: $instructions,
                accent: accent
            )
        }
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
        if kind == .googleDoc { return "Generate Document" }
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
