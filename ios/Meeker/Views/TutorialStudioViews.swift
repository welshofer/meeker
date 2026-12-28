import MeekerCore
import PDFKit
import PencilKit
import SwiftUI
import UIKit
import WebKit

// MARK: - Presentation & Visual Identity

struct TutorialPlayerPresentation: Identifiable, Sendable, Hashable {
    let id: String
    let reportId: String
    let variant: TutorialVariant
}

enum TutorialStudioPalette {
    /// Signature AlexTutor academic teal (#176D73) & deep ink (#213743).
    static let teal = Color(red: 0.09, green: 0.43, blue: 0.45)
    static let ink = Color(red: 0.13, green: 0.22, blue: 0.26)
}

// MARK: - Tri-Mode Tutorial Reader (Interactive Tutor <-> Tutor PDF <-> Student Worksheet)

enum TutorialReaderMode: String, CaseIterable, Identifiable {
    case interactive
    case pdf
    case worksheet

    var id: String { rawValue }

    var label: String {
        switch self {
        case .interactive: return "Interactive"
        case .pdf: return "Tutor PDF"
        case .worksheet: return "Worksheet"
        }
    }

    var iconName: String {
        switch self {
        case .interactive: return "graduationcap.fill"
        case .pdf: return "doc.richtext.fill"
        case .worksheet: return "pencil.and.list.clipboard"
        }
    }

    var isPDFMode: Bool {
        self == .pdf || self == .worksheet
    }

    var documentKind: TutorialDocumentKind {
        self == .worksheet ? .worksheet : .tutor
    }
}

/// Imperative bridge driving jump-to-problem, full-text search, and ink clearing inside `TutorialPDFKitView`.
@MainActor
final class TutorialPDFController: ObservableObject {
    weak var pdfView: PDFView?
    var clearPageHandler: ((Int) -> Void)?
    var clearAllHandler: (() -> Void)?

    @Published var searchResults: [PDFSelection] = []
    @Published var currentSearchIndex: Int = 0

    func jumpToProblem(numberLabel: String, problemIndex: Int) {
        guard let pdfView, let doc = pdfView.document else { return }
        // 1. Prefer exact PDF outline bookmark match emitted by XeLaTeX hyperref
        if let root = doc.outlineRoot, let targetDest = findOutlineDestination(in: root, matching: numberLabel) {
            pdfView.go(to: targetDest)
            return
        }
        // 2. Fallback: exact text search for "Problem N"
        let matches = doc.findString(numberLabel, withOptions: [.caseInsensitive])
        if let first = matches.first, let page = first.pages.first {
            pdfView.go(to: page)
            return
        }
        // 3. Last resort: proportional page estimate
        if doc.pageCount > 1 {
            let approx = min(doc.pageCount - 1, max(0, problemIndex + 1))
            if let page = doc.page(at: approx) {
                pdfView.go(to: page)
            }
        }
    }

    private func findOutlineDestination(in node: PDFOutline, matching query: String) -> PDFDestination? {
        let target = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for idx in 0..<node.numberOfChildren {
            guard let child = node.child(at: idx) else { continue }
            if let label = child.label?.lowercased(),
               (label.hasPrefix(target) || label.contains(target)),
               let dest = child.destination {
                return dest
            }
            if let nested = findOutlineDestination(in: child, matching: query) {
                return nested
            }
        }
        return nil
    }

    func performSearch(_ rawQuery: String) {
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let pdfView, let doc = pdfView.document, !query.isEmpty else {
            clearSearch()
            return
        }
        let matches = doc.findString(query, withOptions: [.caseInsensitive])
        searchResults = matches
        currentSearchIndex = 0
        pdfView.highlightedSelections = matches
        if let first = matches.first {
            pdfView.setCurrentSelection(first, animate: true)
            pdfView.go(to: first)
        }
    }

    func stepSearch(delta: Int) {
        guard let pdfView, !searchResults.isEmpty else { return }
        let count = searchResults.count
        currentSearchIndex = ((currentSearchIndex + delta) % count + count) % count
        let selection = searchResults[currentSearchIndex]
        pdfView.setCurrentSelection(selection, animate: true)
        pdfView.go(to: selection)
    }

    func clearSearch() {
        searchResults = []
        currentSearchIndex = 0
        pdfView?.highlightedSelections = nil
        pdfView?.clearSelection()
    }
}

struct TutorialReaderSheet: View {
    @Environment(MeekerAppModel.self) private var appModel: MeekerAppModel?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    let reportId: String
    let variant: TutorialVariant
    let onShareLink: (() -> Void)?

    @StateObject private var pdfController = TutorialPDFController()
    @State private var activeVariant: TutorialVariant
    @State private var mode: TutorialReaderMode
    @State private var htmlURL: URL?
    @State private var htmlString: String?
    @State private var pdfURL: URL?
    @State private var worksheetPDFURL: URL?
    @State private var pdfReloadToken: Int = 0
    @State private var worksheetReloadToken: Int = 0
    @State private var htmlReloadToken: Int = 0
    @State private var pendingWebAnchor: String?
    @State private var webJumpNonce: Int = 0

    @State private var isLoadingHTML = false
    @State private var isLoadingPDF = false
    @State private var isLoadingWorksheet = false
    @State private var isRetypesetting = false
    @State private var isExportingDrive = false
    @State private var driveUrlString: String?
    @State private var worksheetDriveUrlString: String?
    @State private var errorMessage: String?
    @State private var shareFileURL: URL?

    // Modals & Interactive Tooling (Features #2, #3, #5, #7)
    @State private var outline: TutorialGuideOutline?
    @State private var isLoadingOutline = false
    @State private var outlineError: String?
    @State private var showNavigator = false
    @State private var showPracticeSheet = false
    @State private var practiceInitialProblemIds: [String] = []
    @State private var showDrillSheet = false
    @State private var showQualitySheet = false
    @State private var showCoachSheet = false
    @State private var coachInitialProblemId: String?
    @State private var coachInitialImageData: Data?
    @State private var liveTutorContext: LiveTutorialContext?
    @State private var isLoadingAudioWalkthrough = false
    @State private var showRetypesetSheet = false
    @State private var draftCoachingMode: TutorialCoachingMode
    @State private var draftLearnerName: String

    // Search & Markup State
    @State private var showSearchBar = false
    @State private var searchQuery = ""
    @State private var isMarkupActive = false
    @State private var hasInkOnActiveDoc = false
    @State private var currentPDFPage: Int = 1
    @State private var totalPDFPages: Int = 0

    init(
        reportId: String,
        variant: TutorialVariant,
        initialMode: TutorialReaderMode? = nil,
        onShareLink: (() -> Void)? = nil
    ) {
        self.reportId = reportId
        self.variant = variant
        self.onShareLink = onShareLink
        _activeVariant = State(initialValue: variant)
        let resolvedInitial: TutorialReaderMode = initialMode ?? (variant.hasCompiledPDF ? .pdf : .interactive)
        _mode = State(initialValue: resolvedInitial)
        _driveUrlString = State(initialValue: variant.driveUrl)
        _worksheetDriveUrlString = State(initialValue: variant.worksheetDriveUrl)
        _draftCoachingMode = State(initialValue: TutorialCoachingMode(rawValue: variant.coachingMode) ?? .tutor)
        _draftLearnerName = State(initialValue: variant.learnerName ?? "")
    }

    private var activeAnnotationDocKey: String {
        "\(activeVariant.id)-\(mode == .worksheet ? "worksheet" : "tutor")"
    }

    private var weakSpotCount: Int {
        if let summary = outline?.summary {
            return summary.revisit + summary.stuck
        }
        return activeVariant.problemProgress?.values.filter { $0.status.needsPractice }.count ?? 0
    }

    private var effectiveWeakPool: TutorialWeakSpotPoolSummary {
        if let pool = outline?.weakSpotPool {
            return pool
        }
        let stuck = activeVariant.problemProgress?.values.filter { $0.status == .stuck }.count ?? 0
        let revisit = activeVariant.problemProgress?.values.filter { $0.status == .revisit }.count ?? 0
        let total = stuck + revisit
        return TutorialWeakSpotPoolSummary(
            variantWeakCount: total,
            projectWeakCount: total,
            subjectWeakCount: total,
            stuckCount: stuck,
            revisitCount: revisit
        )
    }

    private var totalPoolWeakSpots: Int {
        max(effectiveWeakPool.variantWeakCount, max(effectiveWeakPool.projectWeakCount, effectiveWeakPool.subjectWeakCount))
    }

    private var effectiveVisualQa: VisualQaSummary? {
        outline?.visualQa ?? activeVariant.visualQa
    }

    private var effectiveMathQa: TutorialMathVerificationSummary? {
        outline?.mathQa ?? activeVariant.mathQa
    }

    private var subtitleMeta: String {
        var bits: [String] = []
        if activeVariant.isCramSheet == true {
            bits.append("Exam Cram Sheet")
        } else if activeVariant.isWeakSpotDrill == true {
            bits.append("Weak-Spot Drill")
        } else if activeVariant.isPracticeSet == true {
            bits.append("Practice Set")
        }
        if let learner = activeVariant.learnerName?.trimmingCharacters(in: .whitespacesAndNewlines), !learner.isEmpty {
            bits.append("For \(learner)")
        }
        bits.append(activeVariant.parsedSubject.shortName)
        if activeVariant.problemCount > 0 {
            bits.append("\(activeVariant.problemCount) \(activeVariant.problemCount == 1 ? "problem" : "problems")")
        }
        if activeVariant.plotCount > 0 {
            bits.append("\(activeVariant.plotCount) \(activeVariant.plotCount == 1 ? "graph" : "graphs")")
        }
        if mode == .worksheet, let wsPages = activeVariant.worksheetPageCount, wsPages > 0 {
            bits.append("\(wsPages)p Worksheet")
        } else if let pages = activeVariant.pageCount, pages > 0 {
            bits.append("\(pages)p PDF")
        }
        return bits.joined(separator: " · ")
    }

    private var activeDriveURL: String? {
        mode == .worksheet ? worksheetDriveUrlString : driveUrlString
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                topModeStrip

                if showSearchBar && mode.isPDFMode {
                    Divider()
                    pdfSearchBar
                }

                if isMarkupActive && mode.isPDFMode {
                    Divider()
                    markupStatusBar
                }

                Divider()

                ZStack {
                    switch mode {
                    case .interactive:
                        interactiveContent
                    case .pdf:
                        pdfContent
                    case .worksheet:
                        worksheetContent
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(MeekerTheme.groupedBackground)
            .navigationTitle(activeVariant.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    // Feature #2: Problem Navigator & Mastery Drawer
                    Button {
                        MeekerHaptics.lightTap()
                        showNavigator = true
                        if outline == nil {
                            Task { await loadOutline(force: false) }
                        }
                    } label: {
                        ZStack(alignment: .topTrailing) {
                            Image(systemName: "list.bullet.rectangle")
                            if weakSpotCount > 0 {
                                Circle()
                                    .fill(Color.orange)
                                    .frame(width: 8, height: 8)
                                    .offset(x: 3, y: -2)
                            }
                        }
                    }
                    .accessibilityLabel("Problems and Mastery Tracker")

                    // Wave 3 (#1): Live Camera + Voice Socratic Tutor
                    if activeVariant.jsonAssetId != nil && activeVariant.isCramSheet != true {
                        Button {
                            MeekerHaptics.lightTap()
                            openLiveTutor(problem: outline?.problems.first)
                        } label: {
                            Image(systemName: "video.bubble.fill")
                                .foregroundStyle(TutorialStudioPalette.teal)
                        }
                        .accessibilityLabel("Start Live Camera and Voice Socratic Tutor")
                    }

                    // Feature #5: Live Tutor Coach / Check Scratch Work
                    Button {
                        MeekerHaptics.lightTap()
                        coachInitialProblemId = outline?.problems.first?.id
                        showCoachSheet = true
                        if outline == nil {
                            Task { await loadOutline(force: false) }
                        }
                    } label: {
                        Image(systemName: "sparkles")
                    }
                    .accessibilityLabel("Live Tutor Coach and Check Scratch Work")

                    // Feature #7: Apple Pencil / Finger Markup Mode (on PDF & Worksheet)
                    if mode.isPDFMode {
                        Button {
                            MeekerHaptics.lightTap()
                            isMarkupActive.toggle()
                            if isMarkupActive {
                                showSearchBar = false
                                pdfController.clearSearch()
                            }
                        } label: {
                            Image(systemName: isMarkupActive ? "pencil.tip.crop.circle.fill" : "pencil.tip.crop.circle")
                                .foregroundStyle(isMarkupActive ? TutorialStudioPalette.teal : .primary)
                        }
                        .accessibilityLabel(isMarkupActive ? "Finish PDF Markup" : "Annotate PDF with Pencil")

                        // Feature #2: Full-Text PDF Search
                        Button {
                            MeekerHaptics.lightTap()
                            showSearchBar.toggle()
                            if showSearchBar {
                                isMarkupActive = false
                            } else {
                                searchQuery = ""
                                pdfController.clearSearch()
                            }
                        } label: {
                            Image(systemName: showSearchBar ? "magnifyingglass.circle.fill" : "magnifyingglass")
                                .foregroundStyle(showSearchBar ? TutorialStudioPalette.teal : .primary)
                        }
                        .accessibilityLabel("Search PDF")
                    }

                    Button {
                        Task { await shareActivePDF() }
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .disabled(isLoadingPDF || isLoadingWorksheet || isRetypesetting)
                    .accessibilityLabel("Share PDF")

                    Menu {
                        Button {
                            Task { await printActivePDF() }
                        } label: {
                            Label(
                                mode == .worksheet ? "Print Student Worksheet" : "Print Tutor PDF",
                                systemImage: "printer"
                            )
                        }
                        .disabled(isLoadingPDF || isLoadingWorksheet || isRetypesetting)

                        if activeVariant.jsonAssetId != nil {
                            Button {
                                openLiveTutor(problem: outline?.problems.first)
                            } label: {
                                Label("Live Camera + Voice Tutor", systemImage: "video.bubble.fill")
                            }

                            Button {
                                Task { await toggleCommuteAudioReview() }
                            } label: {
                                let audioId = "tut-audio-\(activeVariant.id)"
                                let playing = AudioBriefPlayer.shared.isCurrentlyPlaying(id: audioId)
                                Label(
                                    isLoadingAudioWalkthrough
                                        ? "Preparing Commute Audio…"
                                        : (playing ? "Pause Commute Audio" : "Listen: Commute Audio Review"),
                                    systemImage: playing ? "pause.circle.fill" : "headphones"
                                )
                            }
                            .disabled(isLoadingAudioWalkthrough)

                            Divider()

                            Button {
                                showDrillSheet = true
                                if outline == nil {
                                    Task { await loadOutline(force: false) }
                                }
                            } label: {
                                Label(
                                    totalPoolWeakSpots > 0
                                        ? "Drill Weak Spots (\(totalPoolWeakSpots) Ready)"
                                        : "Drill Weak Spots (Spaced Repetition)…",
                                    systemImage: "flame.fill"
                                )
                            }

                            Button {
                                Task { await launchExamCramSheet() }
                            } label: {
                                Label("Build Exam Cram Sheet (2-Col PDF)", systemImage: "doc.plaintext.fill")
                            }

                            Button {
                                practiceInitialProblemIds = outline?.problems.filter { $0.status.needsPractice }.map(\.id) ?? []
                                showPracticeSheet = true
                                if outline == nil {
                                    Task { await loadOutline(force: false) }
                                }
                            } label: {
                                Label(
                                    weakSpotCount > 0 ? "Generate Practice Set (\(weakSpotCount) Weak Spots)" : "Generate Practice Exam Twin…",
                                    systemImage: "doc.on.doc.fill"
                                )
                            }

                            Button {
                                showQualitySheet = true
                                if outline == nil {
                                    Task { await loadOutline(force: false) }
                                }
                            } label: {
                                Label("Verification & Quality Report…", systemImage: "checkmark.seal.fill")
                            }

                            Divider()

                            Button {
                                Task { await retypesetTutorial(coachingMode: nil, learnerName: nil) }
                            } label: {
                                Label(
                                    isRetypesetting ? "Re-typesetting…" : "Re-typeset PDFs (Latest Layout)",
                                    systemImage: "arrow.triangle.2.circlepath.doc.on.clipboard"
                                )
                            }
                            .disabled(isRetypesetting)

                            Button {
                                draftCoachingMode = TutorialCoachingMode(rawValue: activeVariant.coachingMode) ?? .tutor
                                draftLearnerName = activeVariant.learnerName ?? ""
                                showRetypesetSheet = true
                            } label: {
                                Label("Switch Mode / Learner Name…", systemImage: "slider.horizontal.3")
                            }
                            .disabled(isRetypesetting)

                            Divider()
                        }

                        if !hasInkOnActiveDoc, let existingDrive = activeDriveURL, let url = URL(string: existingDrive) {
                            Button {
                                openURL(url)
                            } label: {
                                Label(
                                    mode == .worksheet ? "Open Worksheet in Drive" : "Open in Google Drive",
                                    systemImage: "arrow.up.right.square"
                                )
                            }
                        } else {
                            Button {
                                Task { await exportToGoogleDrive() }
                            } label: {
                                Label(
                                    isExportingDrive
                                        ? "Saving to Drive…"
                                        : (hasInkOnActiveDoc
                                            ? "Save Annotated PDF to Drive"
                                            : (mode == .worksheet ? "Save Worksheet PDF to Drive" : "Save Tutor PDF to Drive")),
                                    systemImage: "icloud.and.arrow.up"
                                )
                            }
                            .disabled(isExportingDrive || isRetypesetting)
                        }

                        if let onShareLink {
                            Button {
                                onShareLink()
                            } label: {
                                Label("Share Web Link", systemImage: "link")
                            }
                        }

                        Button {
                            Task { await copyStudentStudyPortalLink() }
                        } label: {
                            Label("Copy Student Study Link (Spoiler-Free)", systemImage: "person.badge.shield.checkmark.fill")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("More tutorial actions")
                }
            }
            .overlay {
                if isRetypesetting {
                    VStack(spacing: 12) {
                        ProgressView()
                            .tint(TutorialStudioPalette.teal)
                            .scaleEffect(1.15)
                        Text("Re-typesetting Tutor & Worksheet PDFs…")
                            .font(.subheadline.weight(.semibold))
                        Text("Compiling XeLaTeX from verified solutions (~3s)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(22)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .shadow(color: .black.opacity(0.14), radius: 18, y: 6)
                }
            }
            .sheet(isPresented: $showNavigator) {
                TutorialProblemNavigatorSheet(
                    outline: outline,
                    isLoading: isLoadingOutline,
                    errorMessage: outlineError,
                    onReload: { Task { await loadOutline(force: true) } },
                    onJumpToProblem: { prob in
                        jumpToProblem(prob)
                    },
                    onUpdateStatus: { prob, status, note in
                        Task { await updateMasteryStatus(for: prob, status: status, note: note) }
                    },
                    onOpenCoach: { prob in
                        coachInitialProblemId = prob.id
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                            showCoachSheet = true
                        }
                    },
                    onOpenPracticeGenerator: { weakIds in
                        practiceInitialProblemIds = weakIds
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                            showPracticeSheet = true
                        }
                    },
                    onOpenWeakSpotDrill: {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                            showDrillSheet = true
                        }
                    },
                    onOpenLiveTutor: { prob in
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                            openLiveTutor(problem: prob)
                        }
                    }
                )
            }
            .fullScreenCover(item: Binding(
                get: { liveTutorContext.map { IdentifiableLiveTutorContext(context: $0) } },
                set: { if $0 == nil { liveTutorContext = nil } }
            )) { wrapped in
                if let appModel {
                    LiveCompanionSheet(model: appModel, tutorialContext: wrapped.context)
                }
            }
            .sheet(isPresented: $showDrillSheet) {
                TutorialWeakSpotDrillSheet(
                    subjectName: activeVariant.parsedSubject.shortName,
                    pool: effectiveWeakPool,
                    defaultLearnerName: activeVariant.learnerName,
                    defaultCoachingMode: TutorialCoachingMode(rawValue: activeVariant.coachingMode) ?? .tutor
                ) { scope, maxProblems, difficulty, learner, coaching in
                    await launchWeakSpotDrill(
                        scope: scope,
                        maxProblems: maxProblems,
                        difficulty: difficulty,
                        learnerName: learner,
                        coachingMode: coaching
                    )
                }
            }
            .sheet(isPresented: $showQualitySheet) {
                TutorialQualityInspectorSheet(
                    variant: activeVariant,
                    outline: outline
                ) { diagram, direction in
                    try await regenerateConceptualDiagram(diagram: diagram, direction: direction)
                }
            }
            .sheet(isPresented: $showPracticeSheet) {
                TutorialPracticeGeneratorSheet(
                    outline: outline,
                    defaultLearnerName: activeVariant.learnerName,
                    defaultCoachingMode: TutorialCoachingMode(rawValue: activeVariant.coachingMode) ?? .tutor,
                    initialSelectedProblemIds: practiceInitialProblemIds
                ) { ids, difficulty, learner, coaching in
                    await launchPracticeTwin(
                        problemIds: ids,
                        difficulty: difficulty,
                        learnerName: learner,
                        coachingMode: coaching
                    )
                }
            }
            .sheet(isPresented: $showCoachSheet, onDismiss: {
                coachInitialImageData = nil
            }) {
                TutorialCoachSheet(
                    reportId: reportId,
                    variantId: activeVariant.id,
                    outline: outline,
                    initialProblemId: coachInitialProblemId,
                    initialImageData: coachInitialImageData,
                    onCoach: { problemId, stepNumber, coachMode, question, imageData, mime in
                        guard let appModel else { throw URLError(.unknown) }
                        return try await appModel.coachTutorialProblem(
                            reportId: reportId,
                            variantId: activeVariant.id,
                            problemId: problemId,
                            stepNumber: stepNumber,
                            mode: coachMode,
                            question: question,
                            imageData: imageData,
                            imageMimeType: mime
                        )
                    },
                    onOpenLiveTutor: { prob in
                        Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(250))
                            liveTutorContext = LiveTutorialContext(
                                reportId: reportId,
                                variantId: activeVariant.id,
                                problemId: prob?.id,
                                tutorialTitle: activeVariant.title,
                                problemLabel: prob?.numberLabel,
                                problemTitle: prob?.shortTitle,
                                autoStartCamera: true
                            )
                        }
                    }
                )
            }
            .sheet(isPresented: $showRetypesetSheet) {
                retypesetOptionsSheet
            }
            .sheet(item: Binding(
                get: { shareFileURL.map { IdentifiableURL(url: $0) } },
                set: { if $0 == nil { shareFileURL = nil } }
            )) { wrapped in
                PDFActivityShareSheet(url: wrapped.url)
                    .presentationDetents([.medium, .large])
            }
            .task(id: mode) {
                if !mode.isPDFMode {
                    isMarkupActive = false
                    showSearchBar = false
                    pdfController.clearSearch()
                }
                refreshInkIndicator()
                await ensureLoaded(for: mode)
            }
            .task {
                if activeVariant.jsonAssetId != nil && outline == nil {
                    await loadOutline(force: false)
                }
            }
        }
    }

    // MARK: - Subviews

    private var pdfSearchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.caption)
                .foregroundStyle(.secondary)
            TextField("Search formulas, terms, Problem 5…", text: $searchQuery)
                .font(.subheadline)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .onSubmit {
                    pdfController.performSearch(searchQuery)
                }
                .onChange(of: searchQuery) { _, newValue in
                    if newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        pdfController.clearSearch()
                    }
                }

            if !pdfController.searchResults.isEmpty {
                Text("\(pdfController.currentSearchIndex + 1)/\(pdfController.searchResults.count)")
                    .font(.caption2.monospacedDigit().weight(.semibold))
                    .foregroundStyle(TutorialStudioPalette.teal)
                Button { pdfController.stepSearch(delta: -1) } label: {
                    Image(systemName: "chevron.up")
                }
                .buttonStyle(.borderless)
                Button { pdfController.stepSearch(delta: 1) } label: {
                    Image(systemName: "chevron.down")
                }
                .buttonStyle(.borderless)
            } else if !searchQuery.isEmpty {
                Button("Find") {
                    pdfController.performSearch(searchQuery)
                }
                .font(.caption.weight(.semibold))
                .tint(TutorialStudioPalette.teal)
            }

            Button {
                searchQuery = ""
                pdfController.clearSearch()
                showSearchBar = false
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(MeekerTheme.cardBackground)
    }

    private var markupStatusBar: some View {
        HStack(spacing: 10) {
            Label(
                mode == .worksheet ? "Worksheet Pencil Markup" : "PDF Pencil Markup",
                systemImage: "pencil.tip"
            )
            .font(.caption.weight(.semibold))
            .foregroundStyle(TutorialStudioPalette.teal)

            Spacer()

            Button {
                MeekerHaptics.lightTap()
                let targetPDF = (mode == .worksheet ? worksheetPDFURL : pdfURL)
                let pageIdx = max(0, currentPDFPage - 1)
                if let targetPDF,
                   let inkJPEG = TutorialAnnotationStore.shared.annotatedPageJPEG(
                       sourcePDFURL: targetPDF,
                       reportId: reportId,
                       docKey: activeAnnotationDocKey,
                       pageIndex: pageIdx
                   ) {
                    coachInitialImageData = inkJPEG
                    coachInitialProblemId = outline?.problems.first?.id
                    isMarkupActive = false
                    showCoachSheet = true
                    if outline == nil {
                        Task { await loadOutline(force: false) }
                    }
                } else {
                    appModel?.showToast("Draw your work on the page first to grade it.")
                }
            } label: {
                Label("Check Ink", systemImage: "checkmark.seal.fill")
                    .font(.caption.weight(.bold))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(MeekerTheme.sage.opacity(0.16), in: Capsule())
                    .foregroundStyle(MeekerTheme.sage)
            }
            .buttonStyle(.plain)

            Button("Clear Page") {
                MeekerHaptics.lightTap()
                pdfController.clearPageHandler?(max(0, currentPDFPage - 1))
                refreshInkIndicator()
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.orange)

            Button("Clear All", role: .destructive) {
                MeekerHaptics.warning()
                pdfController.clearAllHandler?()
                refreshInkIndicator()
            }
            .font(.caption.weight(.semibold))

            Button("Done") {
                isMarkupActive = false
                refreshInkIndicator()
            }
            .font(.caption.weight(.bold))
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(TutorialStudioPalette.teal, in: Capsule())
            .foregroundStyle(.white)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(TutorialStudioPalette.teal.opacity(0.08))
    }

    private var retypesetOptionsSheet: some View {
        NavigationStack {
            Form {
                Section("Coaching Mode") {
                    Picker("Mode", selection: $draftCoachingMode) {
                        ForEach(TutorialCoachingMode.allCases) { item in
                            Label(item.displayName, systemImage: item.iconName).tag(item)
                        }
                    }
                    .pickerStyle(.inline)
                    Text(draftCoachingMode.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section("Learner Name (Optional)") {
                    TextField("e.g. Alexander (leave blank for generic)", text: $draftLearnerName)
                        .textInputAutocapitalization(.words)
                        .autocorrectionDisabled()
                }

                Section {
                    Button {
                        showRetypesetSheet = false
                        Task {
                            await retypesetTutorial(
                                coachingMode: draftCoachingMode,
                                learnerName: draftLearnerName
                            )
                        }
                    } label: {
                        HStack {
                            Spacer()
                            Label("Re-typeset Tutor & Worksheet PDFs (~3s)", systemImage: "sparkles")
                                .font(.headline)
                            Spacer()
                        }
                    }
                    .tint(TutorialStudioPalette.teal)
                } footer: {
                    Text("Recompiles both the worked Tutor PDF and clean Student Worksheet PDF directly from your verified solutions without re-running AI authoring.")
                }
            }
            .navigationTitle("Re-typeset Tutorial")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { showRetypesetSheet = false }
                }
            }
        }
        .presentationDetents([.medium])
    }

    private var topModeStrip: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Picker("View Mode", selection: $mode) {
                    ForEach(TutorialReaderMode.allCases) { item in
                        Label(item.label, systemImage: item.iconName).tag(item)
                    }
                }
                .pickerStyle(.segmented)
            }

            HStack(spacing: 6) {
                MathVerificationPillBadge(
                    mathQa: effectiveMathQa,
                    verifiedFallback: activeVariant.verifiedMath
                ) {
                    showQualitySheet = true
                    if outline == nil {
                        Task { await loadOutline(force: false) }
                    }
                }
                if let visualQa = effectiveVisualQa {
                    VisualQaPillBadge(qa: visualQa, compact: true) {
                        showQualitySheet = true
                        if outline == nil {
                            Task { await loadOutline(force: false) }
                        }
                    }
                }
                if totalPoolWeakSpots > 0 {
                    Button {
                        MeekerHaptics.lightTap()
                        showDrillSheet = true
                        if outline == nil {
                            Task { await loadOutline(force: false) }
                        }
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "flame.fill")
                                .font(.caption2.weight(.bold))
                            Text("Drill \(totalPoolWeakSpots)")
                                .font(.caption2.monospacedDigit().weight(.bold))
                        }
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.orange.opacity(0.13), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Drill \(totalPoolWeakSpots) weak spots")
                }
                if hasInkOnActiveDoc && mode.isPDFMode {
                    Label("Annotated", systemImage: "pencil.line")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.orange.opacity(0.12), in: Capsule())
                }
                Text(subtitleMeta)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if mode.isPDFMode, totalPDFPages > 0 {
                    Text("Page \(currentPDFPage) / \(totalPDFPages)")
                        .font(.caption2.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(MeekerTheme.cardBackground)
    }

    @ViewBuilder
    private var interactiveContent: some View {
        if let htmlURL {
            TutorialInteractiveWebView(
                fileURL: htmlURL,
                reloadToken: htmlReloadToken,
                jumpAnchor: pendingWebAnchor,
                jumpNonce: webJumpNonce
            )
        } else if isLoadingHTML {
            ProgressView("Loading interactive tutorial…")
                .tint(TutorialStudioPalette.teal)
        } else if let errorMessage {
            errorStateView(message: errorMessage) {
                Task { await loadInteractiveHTML(force: true) }
            }
        } else {
            ProgressView("Preparing interactive tutorial…")
                .tint(TutorialStudioPalette.teal)
        }
    }

    @ViewBuilder
    private var pdfContent: some View {
        if let pdfURL {
            TutorialPDFKitView(
                url: pdfURL,
                reloadToken: pdfReloadToken,
                reportId: reportId,
                annotationDocKey: "\(activeVariant.id)-tutor",
                isMarkupActive: isMarkupActive,
                controller: pdfController,
                currentPage: $currentPDFPage,
                totalPages: $totalPDFPages,
                onInkChanged: { refreshInkIndicator() }
            )
        } else if isLoadingPDF {
            VStack(spacing: 10) {
                ProgressView()
                    .tint(TutorialStudioPalette.teal)
                Text(activeVariant.hasCompiledPDF ? "Loading publication PDF…" : "Rendering US Letter PDF…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        } else if let errorMessage {
            errorStateView(message: errorMessage) {
                Task { await loadOrRenderPDF(force: true) }
            }
        } else {
            ProgressView("Preparing PDF…")
                .tint(TutorialStudioPalette.teal)
        }
    }

    @ViewBuilder
    private var worksheetContent: some View {
        if let worksheetPDFURL {
            TutorialPDFKitView(
                url: worksheetPDFURL,
                reloadToken: worksheetReloadToken,
                reportId: reportId,
                annotationDocKey: "\(activeVariant.id)-worksheet",
                isMarkupActive: isMarkupActive,
                controller: pdfController,
                currentPage: $currentPDFPage,
                totalPages: $totalPDFPages,
                onInkChanged: { refreshInkIndicator() }
            )
        } else if isLoadingWorksheet {
            VStack(spacing: 10) {
                ProgressView()
                    .tint(TutorialStudioPalette.teal)
                Text("Compiling spoiler-free Student Worksheet PDF…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Text("Blank coordinate grids, formula reference & writing space (~3s)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } else if let errorMessage {
            errorStateView(message: errorMessage) {
                Task { await loadWorksheetPDF(force: true) }
            }
        } else {
            ProgressView("Preparing Student Worksheet…")
                .tint(TutorialStudioPalette.teal)
        }
    }

    private func errorStateView(message: String, retry: @escaping () -> Void) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.largeTitle)
                .foregroundStyle(MeekerTheme.amber)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
            Button("Try Again", action: retry)
                .buttonStyle(.borderedProminent)
                .tint(TutorialStudioPalette.teal)
        }
    }

    // MARK: - Data Loading & Actions

    private func refreshInkIndicator() {
        hasInkOnActiveDoc = TutorialAnnotationStore.shared.hasAnnotations(
            reportId: reportId,
            docKey: activeAnnotationDocKey
        )
    }

    private func ensureLoaded(for targetMode: TutorialReaderMode) async {
        errorMessage = nil
        switch targetMode {
        case .interactive:
            if htmlURL == nil {
                await loadInteractiveHTML(force: false)
            }
        case .pdf:
            if pdfURL == nil {
                await loadOrRenderPDF(force: false)
            }
        case .worksheet:
            if worksheetPDFURL == nil {
                await loadWorksheetPDF(force: false)
            }
        }
    }

    private func loadOutline(force: Bool) async {
        guard let appModel, !isLoadingOutline else { return }
        if !force, outline != nil { return }
        isLoadingOutline = true
        outlineError = nil
        defer { isLoadingOutline = false }
        do {
            outline = try await appModel.fetchTutorialGuideOutline(
                reportId: reportId,
                variantId: activeVariant.id
            )
        } catch {
            outlineError = error.localizedDescription
        }
    }

    private func updateMasteryStatus(
        for problem: TutorialGuideProblemOutline,
        status: TutorialProblemMasteryStatus,
        note: String?
    ) async {
        guard let appModel else { return }
        // Optimistic UI update inside outline
        if var cur = outline, let idx = cur.problems.firstIndex(where: { $0.id == problem.id }) {
            cur.problems[idx].status = status
            cur.problems[idx].note = (note?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false) ? note : nil
            let mastered = cur.problems.filter { $0.status == .mastered }.count
            let revisit = cur.problems.filter { $0.status == .revisit }.count
            let stuck = cur.problems.filter { $0.status == .stuck }.count
            let unreviewed = cur.problems.count - mastered - revisit - stuck
            cur.summary = TutorialGuideProgressSummary(
                total: cur.problems.count,
                mastered: mastered,
                revisit: revisit,
                stuck: stuck,
                unreviewed: unreviewed
            )
            outline = cur
        }
        do {
            let updatedVariant = try await appModel.updateTutorialProblemProgress(
                reportId: reportId,
                variantId: activeVariant.id,
                problemId: problem.id,
                status: status,
                note: note
            )
            activeVariant = updatedVariant
        } catch {
            appModel.showToast("Could not save progress: \(error.localizedDescription)")
        }
    }

    private func jumpToProblem(_ prob: TutorialGuideProblemOutline) {
        let index = outline?.problems.firstIndex(where: { $0.id == prob.id }) ?? 0
        if mode.isPDFMode {
            pdfController.jumpToProblem(numberLabel: prob.numberLabel, problemIndex: index)
        } else {
            let safeId = prob.id.replacingOccurrences(of: #"[^A-Za-z0-9_-]"#, with: "", options: .regularExpression)
            pendingWebAnchor = "prob-\(safeId.isEmpty ? "p" : safeId)"
            webJumpNonce &+= 1
        }
    }

    private func launchPracticeTwin(
        problemIds: [String]?,
        difficulty: TutorialPracticeDifficulty,
        learnerName: String?,
        coachingMode: TutorialCoachingMode
    ) async {
        guard let appModel else { return }
        do {
            _ = try await appModel.generateTutorialPracticeSet(
                reportId: reportId,
                variantId: activeVariant.id,
                problemIds: problemIds,
                difficulty: difficulty,
                learnerName: learnerName,
                coachingMode: coachingMode
            )
            MeekerHaptics.actionApproved()
        } catch {
            MeekerHaptics.warning()
            appModel.showToast("Practice set failed: \(error.localizedDescription)")
        }
    }

    private func launchWeakSpotDrill(
        scope: TutorialWeakSpotDrillScope,
        maxProblems: Int,
        difficulty: TutorialPracticeDifficulty,
        learnerName: String?,
        coachingMode: TutorialCoachingMode
    ) async {
        guard let appModel else { return }
        do {
            _ = try await appModel.generateTutorialWeakSpotsDrill(
                reportId: reportId,
                variantId: activeVariant.id,
                scope: scope,
                maxProblems: maxProblems,
                difficulty: difficulty,
                learnerName: learnerName,
                coachingMode: coachingMode
            )
            MeekerHaptics.actionApproved()
        } catch {
            MeekerHaptics.warning()
            appModel.showToast("Weak-spot drill failed: \(error.localizedDescription)")
        }
    }

    private func regenerateConceptualDiagram(
        diagram: TutorialDiagramQaEntry,
        direction: String?
    ) async throws {
        guard let appModel else { throw URLError(.unknown) }
        let res = try await appModel.regenerateTutorialDiagram(
            reportId: reportId,
            variantId: activeVariant.id,
            diagramId: diagram.diagramId,
            direction: direction
        )
        activeVariant = res.variant
        driveUrlString = res.variant.driveUrl
        htmlURL = nil
        htmlString = nil
        pdfURL = nil
        await loadOutline(force: true)
        await ensureLoaded(for: mode)
        MeekerHaptics.actionApproved()
    }

    private func openLiveTutor(problem: TutorialGuideProblemOutline?) {
        liveTutorContext = LiveTutorialContext(
            reportId: reportId,
            variantId: activeVariant.id,
            problemId: problem?.id,
            tutorialTitle: activeVariant.title,
            problemLabel: problem?.numberLabel,
            problemTitle: problem?.shortTitle,
            autoStartCamera: true
        )
    }

    private func launchExamCramSheet() async {
        guard let appModel else { return }
        do {
            _ = try await appModel.generateTutorialExamCramSheet(
                reportId: reportId,
                scope: "project",
                learnerName: activeVariant.learnerName,
                visualThemeId: activeVariant.visualThemeId
            )
            MeekerHaptics.actionApproved()
        } catch {
            MeekerHaptics.warning()
            appModel.showToast("Cram sheet failed: \(error.localizedDescription)")
        }
    }

    private func toggleCommuteAudioReview() async {
        guard let appModel else { return }
        let audioId = "tut-audio-\(activeVariant.id)"
        let player = AudioBriefPlayer.shared
        if player.isActive(id: audioId) {
            player.togglePlayFile(id: audioId) {
                try await appModel.prepareLocalTutorialAudioWalkthrough(reportId: reportId, variant: activeVariant)
            }
            return
        }
        isLoadingAudioWalkthrough = true
        defer { isLoadingAudioWalkthrough = false }
        let targetReportId = reportId
        let targetVariant = activeVariant
        player.togglePlayFile(id: audioId) {
            try await appModel.prepareLocalTutorialAudioWalkthrough(
                reportId: targetReportId,
                variant: targetVariant,
                focusWeakSpots: true
            )
        }
        appModel.showToast("Playing Commute Audio Review…")
    }

    private func copyStudentStudyPortalLink() async {
        guard let appModel else { return }
        do {
            let url = try await appModel.ensureStudentStudyPortalURL(reportId: reportId)
            UIPasteboard.general.string = url.absoluteString
            MeekerHaptics.actionApproved()
            appModel.showToast("Spoiler-Free Student Study Link copied!")
        } catch {
            MeekerHaptics.warning()
            appModel.showToast("Could not create student link: \(error.localizedDescription)")
        }
    }

    private func loadInteractiveHTML(force: Bool) async {
        guard let appModel, !isLoadingHTML else { return }
        isLoadingHTML = true
        defer { isLoadingHTML = false }
        do {
            let localURL = try await appModel.prepareLocalTutorialHTML(
                reportId: reportId,
                variant: activeVariant,
                forceRefresh: force
            )
            htmlURL = localURL
            htmlString = try? String(contentsOf: localURL, encoding: .utf8)
            htmlReloadToken &+= 1
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func loadOrRenderPDF(force: Bool) async {
        guard let appModel, !isLoadingPDF else { return }
        isLoadingPDF = true
        defer { isLoadingPDF = false }
        do {
            if activeVariant.hasCompiledPDF {
                let localPDF = try await appModel.prepareLocalTutorialPDF(
                    reportId: reportId,
                    variant: activeVariant,
                    forceRefresh: force
                )
                pdfURL = localPDF
                pdfReloadToken &+= 1
                return
            }
            let localHTML: URL
            if let existingHTML = htmlURL, !force {
                localHTML = existingHTML
            } else {
                localHTML = try await appModel.prepareLocalTutorialHTML(
                    reportId: reportId,
                    variant: activeVariant,
                    forceRefresh: force
                )
                htmlURL = localHTML
                htmlReloadToken &+= 1
            }
            let rawHTML = try String(contentsOf: localHTML, encoding: .utf8)
            htmlString = rawHTML
            let exported = try await ResearchPDFExporter.exportRawHTMLToPDF(
                html: rawHTML,
                documentTitle: activeVariant.title,
                headerLabel: "Meeker Tutorial Guide"
            )
            pdfURL = exported
            pdfReloadToken &+= 1
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func loadWorksheetPDF(force: Bool) async {
        guard let appModel, !isLoadingWorksheet else { return }
        isLoadingWorksheet = true
        defer { isLoadingWorksheet = false }
        do {
            let localWS = try await appModel.prepareLocalTutorialWorksheetPDF(
                reportId: reportId,
                variant: activeVariant,
                forceRefresh: force
            )
            worksheetPDFURL = localWS
            worksheetReloadToken &+= 1
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func retypesetTutorial(
        coachingMode: TutorialCoachingMode?,
        learnerName: String?
    ) async {
        guard let appModel, !isRetypesetting else { return }
        isRetypesetting = true
        errorMessage = nil
        defer { isRetypesetting = false }
        do {
            let updated = try await appModel.retypesetTutorial(
                reportId: reportId,
                variantId: activeVariant.id,
                learnerName: learnerName,
                coachingMode: coachingMode
            )
            activeVariant = updated
            driveUrlString = updated.driveUrl
            worksheetDriveUrlString = updated.worksheetDriveUrl
            MeekerHaptics.actionApproved()
            switch mode {
            case .pdf:
                htmlURL = nil
                htmlString = nil
                worksheetPDFURL = nil
                await loadOrRenderPDF(force: true)
            case .worksheet:
                htmlURL = nil
                htmlString = nil
                pdfURL = nil
                await loadWorksheetPDF(force: true)
            case .interactive:
                pdfURL = nil
                worksheetPDFURL = nil
                await loadInteractiveHTML(force: true)
            }
        } catch {
            MeekerHaptics.warning()
            appModel.showToast("Re-typeset failed: \(error.localizedDescription)")
        }
    }

    private func resolveActiveExportPDFURL() async -> URL? {
        let baseURL: URL?
        if mode == .worksheet {
            if worksheetPDFURL == nil {
                await loadWorksheetPDF(force: false)
            }
            baseURL = worksheetPDFURL
        } else {
            if pdfURL == nil {
                await loadOrRenderPDF(force: false)
            }
            baseURL = pdfURL
        }
        guard let baseURL else { return nil }
        // Automatically burn Apple Pencil annotations onto the PDF when present!
        if let annotated = TutorialAnnotationStore.shared.flattenedAnnotatedPDFURL(
            sourcePDFURL: baseURL,
            reportId: reportId,
            docKey: activeAnnotationDocKey
        ) {
            return annotated
        }
        return baseURL
    }

    private func shareActivePDF() async {
        guard let url = await resolveActiveExportPDFURL() else {
            MeekerHaptics.warning()
            return
        }
        MeekerHaptics.lightTap()
        shareFileURL = url
    }

    private func printActivePDF() async {
        guard let url = await resolveActiveExportPDFURL(),
              let data = try? Data(contentsOf: url),
              UIPrintInteractionController.canPrint(data) else {
            MeekerHaptics.warning()
            return
        }
        let controller = UIPrintInteractionController.shared
        let info = UIPrintInfo(dictionary: nil)
        info.outputType = .general
        info.jobName = mode == .worksheet ? "\(activeVariant.title) — Student Worksheet" : activeVariant.title
        controller.printInfo = info
        controller.printingItem = data
        controller.present(animated: true)
    }

    private func exportToGoogleDrive() async {
        guard let appModel, !isExportingDrive else { return }
        isExportingDrive = true
        defer { isExportingDrive = false }
        do {
            var annotatedData: Data?
            if hasInkOnActiveDoc, let base = (mode == .worksheet ? worksheetPDFURL : pdfURL),
               let flattened = TutorialAnnotationStore.shared.flattenedAnnotatedPDFURL(
                   sourcePDFURL: base,
                   reportId: reportId,
                   docKey: activeAnnotationDocKey
               ) {
                annotatedData = try? Data(contentsOf: flattened)
            }
            let link = try await appModel.exportTutorialToGoogleDrive(
                reportId: reportId,
                variantId: activeVariant.id,
                documentKind: mode.documentKind,
                annotatedPdfData: annotatedData
            )
            if mode == .worksheet {
                worksheetDriveUrlString = link
            } else {
                driveUrlString = link
            }
            MeekerHaptics.actionApproved()
        } catch {
            MeekerHaptics.warning()
            appModel.showToast("Drive export failed: \(error.localizedDescription)")
        }
    }
}

// MARK: - Native PDFKit View with Live Apple Pencil Overlay & Search (Features #2 & #7)

private struct TutorialPDFKitView: UIViewRepresentable {
    let url: URL
    let reloadToken: Int
    let reportId: String
    let annotationDocKey: String
    let isMarkupActive: Bool
    let controller: TutorialPDFController
    @Binding var currentPage: Int
    @Binding var totalPages: Int
    let onInkChanged: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            reportId: reportId,
            annotationDocKey: annotationDocKey,
            currentPage: $currentPage,
            totalPages: $totalPages,
            onInkChanged: onInkChanged
        )
    }

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.displaysPageBreaks = true
        view.pageBreakMargins = UIEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        view.backgroundColor = UIColor.secondarySystemBackground
        view.pageOverlayViewProvider = context.coordinator
        view.isInMarkupMode = isMarkupActive

        context.coordinator.pdfView = view
        context.coordinator.observe(view)
        context.coordinator.lastLoadedURL = url
        context.coordinator.lastReloadToken = reloadToken
        context.coordinator.isMarkupActive = isMarkupActive

        controller.pdfView = view
        controller.clearPageHandler = { [weak coordinator = context.coordinator] idx in
            coordinator?.clearDrawing(at: idx)
        }
        controller.clearAllHandler = { [weak coordinator = context.coordinator] in
            coordinator?.clearAllDrawings()
        }

        loadDocument(into: view, coordinator: context.coordinator)
        return view
    }

    func updateUIView(_ uiView: PDFView, context: Context) {
        let coord = context.coordinator
        coord.reportId = reportId
        coord.annotationDocKey = annotationDocKey
        controller.pdfView = uiView

        if coord.lastLoadedURL != url || coord.lastReloadToken != reloadToken {
            coord.lastLoadedURL = url
            coord.lastReloadToken = reloadToken
            coord.resetCanvases()
            loadDocument(into: uiView, coordinator: coord)
        }

        if coord.isMarkupActive != isMarkupActive {
            coord.setMarkupActive(isMarkupActive, on: uiView)
        }
    }

    private func loadDocument(into view: PDFView, coordinator: Coordinator) {
        if let doc = PDFDocument(url: url) {
            view.document = doc
            let count = doc.pageCount
            DispatchQueue.main.async {
                coordinator.totalPages.wrappedValue = count
                coordinator.currentPage.wrappedValue = count > 0 ? 1 : 0
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, PDFPageOverlayViewProvider, PKCanvasViewDelegate {
        var reportId: String
        var annotationDocKey: String
        let currentPage: Binding<Int>
        let totalPages: Binding<Int>
        let onInkChanged: () -> Void

        weak var pdfView: PDFView?
        var lastLoadedURL: URL?
        var lastReloadToken: Int = -1
        var isMarkupActive: Bool = false

        private let toolPicker = PKToolPicker()
        private var canvasesByPageIndex: [Int: PKCanvasView] = [:]
        private var pageIndexByCanvas: [ObjectIdentifier: Int] = [:]
        nonisolated(unsafe) private var observer: NSObjectProtocol?

        init(
            reportId: String,
            annotationDocKey: String,
            currentPage: Binding<Int>,
            totalPages: Binding<Int>,
            onInkChanged: @escaping () -> Void
        ) {
            self.reportId = reportId
            self.annotationDocKey = annotationDocKey
            self.currentPage = currentPage
            self.totalPages = totalPages
            self.onInkChanged = onInkChanged
        }

        func observe(_ pdfView: PDFView) {
            observer = NotificationCenter.default.addObserver(
                forName: .PDFViewPageChanged,
                object: pdfView,
                queue: .main
            ) { [weak pdfView, currentPage] _ in
                MainActor.assumeIsolated {
                    guard let pdfView,
                          let page = pdfView.currentPage,
                          let doc = pdfView.document else { return }
                    let idx = doc.index(for: page)
                    if idx != NSNotFound {
                        currentPage.wrappedValue = idx + 1
                    }
                }
            }
        }

        func resetCanvases() {
            for canvas in canvasesByPageIndex.values {
                toolPicker.removeObserver(canvas)
                canvas.resignFirstResponder()
            }
            canvasesByPageIndex.removeAll()
            pageIndexByCanvas.removeAll()
        }

        func setMarkupActive(_ active: Bool, on pdfView: PDFView) {
            isMarkupActive = active
            pdfView.isInMarkupMode = active
            for canvas in canvasesByPageIndex.values {
                canvas.isUserInteractionEnabled = active
                canvas.drawingPolicy = .anyInput
                toolPicker.setVisible(active, forFirstResponder: canvas)
            }
            if active {
                let targetIdx = max(0, currentPage.wrappedValue - 1)
                if let activeCanvas = canvasesByPageIndex[targetIdx] ?? canvasesByPageIndex.values.first {
                    toolPicker.setVisible(true, forFirstResponder: activeCanvas)
                    activeCanvas.becomeFirstResponder()
                }
            } else {
                for canvas in canvasesByPageIndex.values {
                    canvas.resignFirstResponder()
                }
            }
        }

        func clearDrawing(at pageIndex: Int) {
            if let canvas = canvasesByPageIndex[pageIndex] {
                canvas.drawing = PKDrawing()
            }
            TutorialAnnotationStore.shared.saveDrawing(
                PKDrawing(),
                reportId: reportId,
                docKey: annotationDocKey,
                pageIndex: pageIndex
            )
            onInkChanged()
        }

        func clearAllDrawings() {
            for canvas in canvasesByPageIndex.values {
                canvas.drawing = PKDrawing()
            }
            TutorialAnnotationStore.shared.clearAllAnnotations(
                reportId: reportId,
                docKey: annotationDocKey
            )
            onInkChanged()
        }

        // MARK: PDFPageOverlayViewProvider

        nonisolated func pdfView(_ view: PDFView, overlayViewFor page: PDFPage) -> UIView? {
            nonisolated(unsafe) let targetPage = page
            return MainActor.assumeIsolated {
                guard let doc = view.document else { return nil }
                let idx = doc.index(for: targetPage)
                guard idx != NSNotFound else { return nil }

                if let existing = canvasesByPageIndex[idx] {
                    existing.isUserInteractionEnabled = isMarkupActive
                    return existing
                }

                let canvas = PKCanvasView()
                canvas.backgroundColor = .clear
                canvas.isOpaque = false
                canvas.drawingPolicy = .anyInput
                canvas.isUserInteractionEnabled = isMarkupActive
                canvas.overrideUserInterfaceStyle = .light
                canvas.delegate = self
                canvas.drawing = TutorialAnnotationStore.shared.loadDrawing(
                    reportId: reportId,
                    docKey: annotationDocKey,
                    pageIndex: idx
                )
                toolPicker.addObserver(canvas)
                if isMarkupActive {
                    toolPicker.setVisible(true, forFirstResponder: canvas)
                }
                canvasesByPageIndex[idx] = canvas
                pageIndexByCanvas[ObjectIdentifier(canvas)] = idx
                return canvas
            }
        }

        nonisolated func pdfView(_ pdfView: PDFView, willDisplayOverlayView overlayView: UIView, for page: PDFPage) {
            MainActor.assumeIsolated {
                if let canvas = overlayView as? PKCanvasView {
                    canvas.isUserInteractionEnabled = isMarkupActive
                    if isMarkupActive {
                        toolPicker.setVisible(true, forFirstResponder: canvas)
                        if !canvas.isFirstResponder {
                            canvas.becomeFirstResponder()
                        }
                    }
                }
            }
        }

        nonisolated func pdfView(_ pdfView: PDFView, willEndDisplayingOverlayView overlayView: UIView, for page: PDFPage) {
            MainActor.assumeIsolated {
                if let canvas = overlayView as? PKCanvasView,
                   let idx = pageIndexByCanvas[ObjectIdentifier(canvas)] {
                    TutorialAnnotationStore.shared.saveDrawing(
                        canvas.drawing,
                        reportId: reportId,
                        docKey: annotationDocKey,
                        pageIndex: idx
                    )
                }
            }
        }

        // MARK: PKCanvasViewDelegate

        nonisolated func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
            MainActor.assumeIsolated {
                guard let idx = pageIndexByCanvas[ObjectIdentifier(canvasView)] else { return }
                TutorialAnnotationStore.shared.saveDrawing(
                    canvasView.drawing,
                    reportId: reportId,
                    docKey: annotationDocKey,
                    pageIndex: idx
                )
                onInkChanged()
            }
        }

        deinit {
            if let observer {
                NotificationCenter.default.removeObserver(observer)
            }
        }
    }
}

// MARK: - Hardened Offline Interactive WKWebView (MathML Core + Vector SVG + Coaching Toggles)

private struct TutorialInteractiveWebView: UIViewRepresentable {
    let fileURL: URL
    let reloadToken: Int
    let jumpAnchor: String?
    let jumpNonce: Int

    func makeCoordinator() -> Coordinator {
        Coordinator(allowedFileURL: fileURL, lastReloadToken: reloadToken)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.loadFileURL(fileURL, allowingReadAccessTo: fileURL.deletingLastPathComponent())
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        if context.coordinator.allowedFileURL != fileURL || context.coordinator.lastReloadToken != reloadToken {
            context.coordinator.allowedFileURL = fileURL
            context.coordinator.lastReloadToken = reloadToken
            uiView.loadFileURL(fileURL, allowingReadAccessTo: fileURL.deletingLastPathComponent())
        }
        if let anchor = jumpAnchor, context.coordinator.lastJumpNonce != jumpNonce {
            context.coordinator.lastJumpNonce = jumpNonce
            let safeAnchor = anchor.replacingOccurrences(of: #"[^A-Za-z0-9_-]"#, with: "", options: .regularExpression)
            if !safeAnchor.isEmpty {
                uiView.evaluateJavaScript("document.getElementById('\(safeAnchor)')?.scrollIntoView({behavior:'smooth',block:'start'});")
            }
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var allowedFileURL: URL
        var lastReloadToken: Int
        var lastJumpNonce: Int = 0

        init(allowedFileURL: URL, lastReloadToken: Int) {
            self.allowedFileURL = allowedFileURL
            self.lastReloadToken = lastReloadToken
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
        ) {
            guard let target = navigationAction.request.url else {
                decisionHandler(.cancel)
                return
            }
            if target.isFileURL,
               target.standardizedFileURL.path == allowedFileURL.standardizedFileURL.path {
                decisionHandler(.allow)
                return
            }
            decisionHandler(.cancel)
        }
    }
}
