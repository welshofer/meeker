import MeekerCore
import PDFKit
import PencilKit
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import WebKit

private struct TutorialExportPDFDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.pdf] }
    let data: Data

    init(data: Data) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        self.data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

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
    @State private var isPreparingExport = false
    @State private var exportFileDocument: TutorialExportPDFDocument?
    @State private var exportSuggestedFilename: String = "Meeker-Tutorial.pdf"
    @State private var showFileExporter = false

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
    @State private var showChemistryReference = false
    @State private var isGeneratingStudyDeck = false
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

    private var pdfExportPolicy: TutorialPDFExportPolicy {
        TutorialPDFExportPolicy(
            documentKind: mode.documentKind,
            hasAnnotations: hasInkOnActiveDoc
        )
    }

    @ViewBuilder
    private var driveExportMenuButton: some View {
        let presentation = pdfExportPolicy.driveMenuPresentation(
            existingDriveURLString: activeDriveURL,
            isExportingDrive: isExportingDrive,
            isRetypesetting: isRetypesetting
        )
        switch presentation.action {
        case .openExisting(let url):
            Button {
                openURL(url)
            } label: {
                Label(presentation.label, systemImage: presentation.systemImage)
            }
            .disabled(presentation.isDisabled)
        case .upload:
            Button {
                Task { await exportToGoogleDrive() }
            } label: {
                Label(presentation.label, systemImage: presentation.systemImage)
            }
            .disabled(presentation.isDisabled)
        }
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
                    // Keep trailing toolbar concise (max 4 items) so iPhone/iPad Liquid Glass never overflows or drops Share/Export PDF!
                    // 1. Problem Navigator & Mastery Drawer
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

                    // 2. Contextual quick tool (Apple Pencil Markup on PDF/Worksheet, or Chemistry Reference on Interactive)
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
                    } else if activeVariant.parsedSubject == .chemistry || activeVariant.parsedSubject == .stem {
                        Button {
                            MeekerHaptics.lightTap()
                            showChemistryReference = true
                        } label: {
                            Image(systemName: "flask.fill")
                                .foregroundStyle(TutorialStudioPalette.teal)
                        }
                        .accessibilityLabel("Chemistry Quick Reference")
                    }

                    // 3. Direct Share / Export PDF button (always visible, never clipped)
                    Button {
                        Task { await shareActivePDF() }
                    } label: {
                        if isPreparingExport {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: "square.and.arrow.up")
                        }
                    }
                    .disabled(isLoadingPDF || isLoadingWorksheet || isRetypesetting || isPreparingExport)
                    .accessibilityLabel("Share or Export PDF")

                    // 4. Overflow Menu with Export/Save/Print at the very top
                    Menu {
                        Section("Export & Print PDF") {
                            Button {
                                Task { await shareActivePDF() }
                            } label: {
                                Label(
                                    mode == .worksheet ? "Share Worksheet PDF…" : "Share / Export Tutor PDF…",
                                    systemImage: "square.and.arrow.up"
                                )
                            }
                            .disabled(isLoadingPDF || isLoadingWorksheet || isRetypesetting || isPreparingExport)

                            Button {
                                Task { await saveActivePDFToFiles() }
                            } label: {
                                Label(
                                    mode == .worksheet ? "Save Worksheet PDF to Files…" : "Save Tutor PDF to Files…",
                                    systemImage: "folder.badge.plus"
                                )
                            }
                            .disabled(isLoadingPDF || isLoadingWorksheet || isRetypesetting || isPreparingExport)

                            Button {
                                Task { await printActivePDF() }
                            } label: {
                                Label(
                                    mode == .worksheet ? "Print Student Worksheet" : "Print Tutor PDF",
                                    systemImage: "printer"
                                )
                            }
                            .disabled(isLoadingPDF || isLoadingWorksheet || isRetypesetting || isPreparingExport)

                            driveExportMenuButton
                        }

                        if mode.isPDFMode {
                            Section("PDF Tools") {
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
                                    Label(
                                        showSearchBar ? "Hide PDF Search" : "Search PDF…",
                                        systemImage: "magnifyingglass"
                                    )
                                }

                                Button {
                                    MeekerHaptics.lightTap()
                                    isMarkupActive.toggle()
                                    if isMarkupActive {
                                        showSearchBar = false
                                        pdfController.clearSearch()
                                    }
                                } label: {
                                    Label(
                                        isMarkupActive ? "Finish Pencil Markup" : "Annotate PDF with Pencil",
                                        systemImage: "pencil.tip.crop.circle"
                                    )
                                }
                            }
                        }

                        Section("Tutoring & Study Tools") {
                            if activeVariant.jsonAssetId != nil && activeVariant.isCramSheet != true {
                                Button {
                                    openLiveTutor(problem: outline?.problems.first)
                                } label: {
                                    Label("Live Camera + Voice Tutor", systemImage: "video.bubble.fill")
                                }
                            }

                            Button {
                                MeekerHaptics.lightTap()
                                coachInitialProblemId = outline?.problems.first?.id
                                showCoachSheet = true
                                if outline == nil {
                                    Task { await loadOutline(force: false) }
                                }
                            } label: {
                                Label("Live Tutor Coach / Check Scratch Work", systemImage: "sparkles")
                            }

                            Button {
                                MeekerHaptics.lightTap()
                                showChemistryReference = true
                            } label: {
                                Label("Chemistry Quick Reference", systemImage: "flask.fill")
                            }

                            Button {
                                Task { await launchStudyDeckFromTutorial() }
                            } label: {
                                Label(
                                    isGeneratingStudyDeck ? "Generating Study Deck…" : "Generate Study Deck",
                                    systemImage: "rectangle.on.rectangle.angled"
                                )
                            }
                            .disabled(isGeneratingStudyDeck)

                            if activeVariant.jsonAssetId != nil {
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
                            }
                        }

                        if activeVariant.jsonAssetId != nil {
                            Section("Practice & Layout") {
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
                            }
                        }

                        Section("Share Links") {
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
            .sheet(isPresented: $showChemistryReference) {
                ChemistryReferenceSheet()
                    .presentationDetents([.large])
                    .macSpaciousSheetSizing()
            }
            .sheet(item: Binding(
                get: { shareFileURL.map { IdentifiableURL(url: $0) } },
                set: { if $0 == nil { shareFileURL = nil } }
            )) { wrapped in
                PDFActivityShareSheet(url: wrapped.url)
                    .presentationDetents([.medium, .large])
            }
            .fileExporter(
                isPresented: $showFileExporter,
                document: exportFileDocument,
                contentType: .pdf,
                defaultFilename: exportSuggestedFilename
            ) { result in
                exportFileDocument = nil
                switch result {
                case .success:
                    MeekerHaptics.actionApproved()
                    appModel?.showToast("PDF saved to Files!")
                case .failure(let err):
                    let nsErr = err as NSError
                    if nsErr.domain != NSCocoaErrorDomain || nsErr.code != NSUserCancelledError {
                        MeekerHaptics.warning()
                        appModel?.showToast("Could not save PDF: \(err.localizedDescription)")
                    }
                }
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

                Menu {
                    Button {
                        Task { await shareActivePDF() }
                    } label: {
                        Label(
                            mode == .worksheet ? "Share Worksheet PDF…" : "Share Tutor PDF…",
                            systemImage: "square.and.arrow.up"
                        )
                    }
                    .disabled(isLoadingPDF || isLoadingWorksheet || isRetypesetting || isPreparingExport)
                    Button {
                        Task { await saveActivePDFToFiles() }
                    } label: {
                        Label(
                            mode == .worksheet ? "Save Worksheet PDF to Files…" : "Save Tutor PDF to Files…",
                            systemImage: "folder.badge.plus"
                        )
                    }
                    .disabled(isLoadingPDF || isLoadingWorksheet || isRetypesetting || isPreparingExport)
                    Button {
                        Task { await printActivePDF() }
                    } label: {
                        Label(
                            mode == .worksheet ? "Print Student Worksheet…" : "Print Tutor PDF…",
                            systemImage: "printer"
                        )
                    }
                    .disabled(isLoadingPDF || isLoadingWorksheet || isRetypesetting || isPreparingExport)
                    Divider()
                    driveExportMenuButton
                } label: {
                    HStack(spacing: 5) {
                        if isPreparingExport {
                            ProgressView()
                                .controlSize(.mini)
                                .tint(.white)
                        } else {
                            Image(systemName: "square.and.arrow.up")
                                .font(.caption.weight(.bold))
                        }
                        Text("Export PDF")
                            .font(.caption.weight(.bold))
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 7)
                    .background(TutorialStudioPalette.teal, in: Capsule())
                    .foregroundStyle(.white)
                } primaryAction: {
                    Task { await shareActivePDF() }
                }
                .disabled(isLoadingPDF || isLoadingWorksheet || isRetypesetting || isPreparingExport)
                .accessibilityLabel("Export or Share PDF")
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
                jumpNonce: webJumpNonce,
                onSecurityPolicyFailed: { message in
                    self.htmlURL = nil
                    self.errorMessage = message
                }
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

    private func launchStudyDeckFromTutorial() async {
        guard let appModel, !isGeneratingStudyDeck else { return }
        isGeneratingStudyDeck = true
        MeekerHaptics.lightTap()
        appModel.showToast("Building Study Deck from tutorial…")
        defer { isGeneratingStudyDeck = false }
        let updated = await appModel.generateStudyDeck(
            for: reportId,
            subject: activeVariant.parsedSubject,
            cardCount: 18,
            visualThemeId: activeVariant.visualThemeId,
            instructions: "Create spaced-repetition flashcards covering the worked problems, formulas, ions, and core definitions in \"\(activeVariant.title)\".",
            protocolStandard: nil,
            force: false
        )
        if updated != nil {
            MeekerHaptics.actionApproved()
            appModel.showToast("Study Deck ready from \"\(activeVariant.title)\"!")
        } else {
            MeekerHaptics.warning()
            appModel.showToast("Could not generate Study Deck right now.")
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

    private var suggestedExportPDFFilename: String {
        let baseTitle = activeVariant.title
            .replacingOccurrences(of: #"[/\\:*?"<>|\n\r]+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let stem = baseTitle.isEmpty ? "Meeker Tutorial" : String(baseTitle.prefix(80))
        let suffix = mode == .worksheet ? " - Worksheet" : " - Tutorial"
        let inkTag = hasInkOnActiveDoc ? " (Annotated)" : ""
        return "\(stem)\(suffix)\(inkTag).pdf"
    }

    private func resolveBasePDFURL(for documentKind: TutorialDocumentKind) async -> URL? {
        switch documentKind {
        case .worksheet:
            if worksheetPDFURL == nil {
                await loadWorksheetPDF(force: false)
            }
            return worksheetPDFURL
        case .tutor:
            if pdfURL == nil {
                await loadOrRenderPDF(force: false)
            }
            return pdfURL
        }
    }

    private func readActivePDFData(from baseURL: URL, annotationDocKey: String) -> Data? {
        if let flattenedURL = TutorialAnnotationStore.shared.flattenedAnnotatedPDFURL(
            sourcePDFURL: baseURL,
            reportId: reportId,
            docKey: annotationDocKey
        ) {
            return TutorialPDFExportPolicy.readAndRemoveTemporaryPDF(at: flattenedURL)
        }
        guard let data = try? Data(contentsOf: baseURL), !data.isEmpty else {
            return nil
        }
        return data
    }

    private func resolveActiveExportPDFURL(
        documentKind: TutorialDocumentKind,
        annotationDocKey: String,
        filename: String
    ) async -> URL? {
        guard let baseURL = await resolveBasePDFURL(for: documentKind) else { return nil }
        // Automatically burn Apple Pencil annotations onto the PDF when present!
        let flattenedURL = TutorialAnnotationStore.shared.flattenedAnnotatedPDFURL(
            sourcePDFURL: baseURL,
            reportId: reportId,
            docKey: annotationDocKey
        )
        let resolvedSource = flattenedURL ?? baseURL
        // Copy to a clean human-readable .pdf filename for Share Sheet / AirDrop / Files / Mail
        if let namedCopy = try? TemporaryExport.copy(from: resolvedSource, filename: filename) {
            TutorialPDFExportPolicy.removeTemporaryPDFIfPresent(flattenedURL)
            return namedCopy
        }
        return resolvedSource
    }

    private func shareActivePDF() async {
        guard !isPreparingExport else { return }
        isPreparingExport = true
        defer { isPreparingExport = false }
        let targetDocumentKind = mode.documentKind
        let targetAnnotationDocKey = activeAnnotationDocKey
        let targetFilename = suggestedExportPDFFilename
        guard let url = await resolveActiveExportPDFURL(
            documentKind: targetDocumentKind,
            annotationDocKey: targetAnnotationDocKey,
            filename: targetFilename
        ) else {
            MeekerHaptics.warning()
            appModel?.showToast("Could not prepare PDF for export. Try again in a moment.")
            return
        }
        MeekerHaptics.lightTap()
        shareFileURL = url
    }

    private func saveActivePDFToFiles() async {
        guard !isPreparingExport else { return }
        isPreparingExport = true
        defer { isPreparingExport = false }
        let targetDocumentKind = mode.documentKind
        let targetAnnotationDocKey = activeAnnotationDocKey
        let targetFilename = suggestedExportPDFFilename
        guard let baseURL = await resolveBasePDFURL(for: targetDocumentKind),
              let data = readActivePDFData(from: baseURL, annotationDocKey: targetAnnotationDocKey) else {
            MeekerHaptics.warning()
            appModel?.showToast("Could not load PDF data to save.")
            return
        }
        exportSuggestedFilename = targetFilename
        exportFileDocument = TutorialExportPDFDocument(data: data)
        MeekerHaptics.lightTap()
        showFileExporter = true
    }

    private func printActivePDF() async {
        guard !isPreparingExport else { return }
        isPreparingExport = true
        defer { isPreparingExport = false }

        let targetDocumentKind = mode.documentKind
        let targetAnnotationDocKey = activeAnnotationDocKey
        let targetTitle = activeVariant.title
        let policy = TutorialPDFExportPolicy(
            documentKind: targetDocumentKind,
            hasAnnotations: hasInkOnActiveDoc
        )

        let baseURL = await resolveBasePDFURL(for: targetDocumentKind)
        let pdfData = baseURL.flatMap { readActivePDFData(from: $0, annotationDocKey: targetAnnotationDocKey) }
        let canPrint = pdfData.map { !$0.isEmpty && UIPrintInteractionController.canPrint($0) } ?? false

        switch policy.resolvePrint(
            hasResolvedPDF: baseURL != nil,
            pdfData: pdfData,
            canPrint: canPrint
        ) {
        case .failed(_, let message):
            MeekerHaptics.warning()
            appModel?.showToast(message)
            return
        case .ready(let data):
            MeekerHaptics.lightTap()
            let controller = UIPrintInteractionController.shared
            let info = UIPrintInfo(dictionary: nil)
            info.outputType = .general
            info.jobName = targetDocumentKind == .worksheet ? "\(targetTitle) — Student Worksheet" : targetTitle
            controller.printInfo = info
            controller.printingItem = data
            controller.present(animated: true)
        }
    }

    private func exportToGoogleDrive() async {
        guard let appModel, !isExportingDrive, !isRetypesetting else { return }
        isExportingDrive = true
        defer { isExportingDrive = false }

        let targetVariantId = activeVariant.id
        let targetDocumentKind = mode.documentKind
        let targetAnnotationDocKey = activeAnnotationDocKey
        let policy = TutorialPDFExportPolicy(
            documentKind: targetDocumentKind,
            hasAnnotations: hasInkOnActiveDoc
        )
        let cachedBaseURL = targetDocumentKind == .worksheet ? worksheetPDFURL : pdfURL
        let resolvedBaseURL: URL?
        let flattenedData: Data?

        switch policy.drivePreparationPlan(cachedBasePDFURL: cachedBaseURL) {
        case .uploadUnannotated:
            resolvedBaseURL = nil
            flattenedData = nil
        case .loadBasePDF(let requiredKind):
            let loadedURL = await resolveBasePDFURL(for: requiredKind)
            resolvedBaseURL = loadedURL
            if let loadedURL {
                let flattenedURL = TutorialAnnotationStore.shared.flattenedAnnotatedPDFURL(
                    sourcePDFURL: loadedURL,
                    reportId: reportId,
                    docKey: targetAnnotationDocKey
                )
                flattenedData = TutorialPDFExportPolicy.readAndRemoveTemporaryPDF(at: flattenedURL)
            } else {
                flattenedData = nil
            }
        case .flattenCachedBasePDF(let baseURL):
            resolvedBaseURL = baseURL
            let flattenedURL = TutorialAnnotationStore.shared.flattenedAnnotatedPDFURL(
                sourcePDFURL: baseURL,
                reportId: reportId,
                docKey: targetAnnotationDocKey
            )
            flattenedData = TutorialPDFExportPolicy.readAndRemoveTemporaryPDF(at: flattenedURL)
        }

        let annotatedDataToUpload: Data?
        switch policy.resolveDriveUpload(
            basePDFURL: resolvedBaseURL,
            flattenedPDFData: flattenedData
        ) {
        case .upload(let data):
            annotatedDataToUpload = data
        case .failClosed(let message):
            MeekerHaptics.warning()
            appModel.showToast(message)
            return
        }

        do {
            let link = try await appModel.exportTutorialToGoogleDrive(
                reportId: reportId,
                variantId: targetVariantId,
                documentKind: targetDocumentKind,
                annotatedPdfData: annotatedDataToUpload
            )
            if targetDocumentKind == .worksheet {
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
    let onSecurityPolicyFailed: ((String) -> Void)?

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
        webView.isInspectable = false
        context.coordinator.loadFileIfNeeded(
            fileURL: fileURL,
            reloadToken: reloadToken,
            in: webView,
            onSecurityPolicyFailed: onSecurityPolicyFailed
        )
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        context.coordinator.loadFileIfNeeded(
            fileURL: fileURL,
            reloadToken: reloadToken,
            in: uiView,
            onSecurityPolicyFailed: onSecurityPolicyFailed
        )
        if let anchor = jumpAnchor, context.coordinator.lastJumpNonce != jumpNonce {
            context.coordinator.lastJumpNonce = jumpNonce
            let safeAnchor = anchor.replacingOccurrences(of: #"[^A-Za-z0-9_-]"#, with: "", options: .regularExpression)
            if !safeAnchor.isEmpty {
                uiView.evaluateJavaScript("document.getElementById('\(safeAnchor)')?.scrollIntoView({behavior:'smooth',block:'start'});")
            }
        }
    }

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        coordinator.teardown(webView: uiView)
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        private static var cachedOfflineRuleList: WKContentRuleList?

        var allowedFileURL: URL
        var lastReloadToken: Int
        var lastJumpNonce: Int = 0
        private var hasTriggeredInitialLoad = false
        private var pendingLoadTask: Task<Void, Never>?
        private var onSecurityPolicyFailed: ((String) -> Void)?

        init(allowedFileURL: URL, lastReloadToken: Int) {
            self.allowedFileURL = allowedFileURL
            self.lastReloadToken = lastReloadToken
        }

        func loadFileIfNeeded(
            fileURL: URL,
            reloadToken: Int,
            in webView: WKWebView,
            onSecurityPolicyFailed: ((String) -> Void)?
        ) {
            self.onSecurityPolicyFailed = onSecurityPolicyFailed
            if hasTriggeredInitialLoad && allowedFileURL == fileURL && lastReloadToken == reloadToken {
                return
            }
            hasTriggeredInitialLoad = true
            allowedFileURL = fileURL
            lastReloadToken = reloadToken
            pendingLoadTask?.cancel()
            loadWithOfflineRules(fileURL: fileURL, in: webView, onSecurityPolicyFailed: onSecurityPolicyFailed)
        }

        private func loadWithOfflineRules(
            fileURL: URL,
            in webView: WKWebView,
            onSecurityPolicyFailed: ((String) -> Void)?
        ) {
            let isolatedDir = fileURL.deletingLastPathComponent()
            if let cached = Self.cachedOfflineRuleList {
                webView.configuration.userContentController.removeAllContentRuleLists()
                webView.configuration.userContentController.add(cached)
                webView.loadFileURL(fileURL, allowingReadAccessTo: isolatedDir)
                return
            }
            pendingLoadTask = Task { @MainActor [weak self, weak webView] in
                let ruleList = await Self.compileOfflineRuleList()
                guard !Task.isCancelled,
                      let self,
                      let webView,
                      self.allowedFileURL == fileURL else { return }
                guard let ruleList else {
                    // Fail closed: never execute cached tutorial HTML/JS without egress rules.
                    self.hasTriggeredInitialLoad = false
                    onSecurityPolicyFailed?(
                        "Could not initialize the offline security sandbox for this tutorial. Tap Retry to try again."
                    )
                    return
                }
                Self.cachedOfflineRuleList = ruleList
                webView.configuration.userContentController.removeAllContentRuleLists()
                webView.configuration.userContentController.add(ruleList)
                webView.loadFileURL(fileURL, allowingReadAccessTo: isolatedDir)
            }
        }

        private static func compileOfflineRuleList() async -> WKContentRuleList? {
            guard let store = WKContentRuleListStore.default() else { return nil }
            return await withCheckedContinuation { continuation in
                store.compileContentRuleList(
                    forIdentifier: ParallaxStoryWebPolicy.offlineContentRuleListIdentifier,
                    encodedContentRuleList: ParallaxStoryWebPolicy.offlineContentRuleListJSON
                ) { ruleList, _ in
                    continuation.resume(returning: ruleList)
                }
            }
        }

        func teardown(webView: WKWebView) {
            pendingLoadTask?.cancel()
            pendingLoadTask = nil
            onSecurityPolicyFailed = nil
            webView.stopLoading()
            webView.navigationDelegate = nil
            webView.configuration.userContentController.removeAllContentRuleLists()
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            guard hasTriggeredInitialLoad else { return }
            pendingLoadTask?.cancel()
            loadWithOfflineRules(
                fileURL: allowedFileURL,
                in: webView,
                onSecurityPolicyFailed: onSecurityPolicyFailed
            )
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
            let allowedRoot = allowedFileURL.deletingLastPathComponent()
            guard ParallaxStoryWebPolicy.isAllowedFileNavigation(url: target, bundleRoot: allowedRoot),
                  target.standardizedFileURL.resolvingSymlinksInPath().path
                    == allowedFileURL.standardizedFileURL.resolvingSymlinksInPath().path else {
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }
    }
}

// MARK: - Built-In Offline CHEM 110 Quick Reference Sheet

enum ChemistryReferenceTab: String, CaseIterable, Identifiable, Sendable {
    case periodic
    case ions
    case solubility
    case vsepr

    var id: String { rawValue }

    var label: String {
        switch self {
        case .periodic: return "Periodic"
        case .ions: return "Ions"
        case .solubility: return "Solubility"
        case .vsepr: return "VSEPR"
        }
    }
}

private enum ChemElementCategory: String, Sendable {
    case nonmetal
    case nobleGas
    case alkaliMetal
    case alkalineEarth
    case metalloid
    case halogen
    case transitionMetal
    case postTransition
    case lanthanide
    case actinide

    var displayName: String {
        switch self {
        case .nonmetal: return "Nonmetal"
        case .nobleGas: return "Noble Gas"
        case .alkaliMetal: return "Alkali Metal"
        case .alkalineEarth: return "Alkaline Earth"
        case .metalloid: return "Metalloid"
        case .halogen: return "Halogen"
        case .transitionMetal: return "Transition"
        case .postTransition: return "Post-Trans."
        case .lanthanide: return "Lanthanide"
        case .actinide: return "Actinide"
        }
    }

    var tint: Color {
        switch self {
        case .nonmetal: return MeekerTheme.cobalt
        case .nobleGas: return Color(red: 0.49, green: 0.31, blue: 0.78)
        case .alkaliMetal: return MeekerTheme.coral
        case .alkalineEarth: return MeekerTheme.amber
        case .metalloid: return MeekerTheme.sage
        case .halogen: return TutorialStudioPalette.teal
        case .transitionMetal: return Color(red: 0.36, green: 0.45, blue: 0.54)
        case .postTransition: return MeekerTheme.sheetsGreen
        case .lanthanide: return Color(red: 0.67, green: 0.30, blue: 0.64)
        case .actinide: return Color(red: 0.78, green: 0.25, blue: 0.40)
        }
    }
}

private struct ChemElementEntry: Identifiable, Hashable, Sendable {
    var id: Int { z }
    let z: Int
    let symbol: String
    let name: String
    let atomicMass: Double
    let group: Int
    let period: Int
    let category: ChemElementCategory

    var formattedMass: String {
        if atomicMass == atomicMass.rounded() && (z == 43 || z == 61 || (z >= 84 && z <= 89)) {
            return "(\(Int(atomicMass)))"
        }
        return String(format: "%.4f", atomicMass).replacingOccurrences(of: #"\.?0+$"#, with: "", options: .regularExpression)
    }
}

private struct ChemPolyatomicIon: Identifiable, Hashable, Sendable {
    var id: String { "\(name)::\(asciiFormula)" }
    let name: String
    let formula: String
    let asciiFormula: String
    let charge: String
    let chargeValue: Int
    let category: String
}

private struct ChemSolubilityRule: Identifiable, Hashable, Sendable {
    var id: String { rule }
    let rule: String
    let isSoluble: Bool
    let exceptions: String
}

private struct ChemStrongAcidEntry: Identifiable, Hashable, Sendable {
    var id: String { formula }
    let formula: String
    let name: String
}

private struct ChemVseprGeometry: Identifiable, Hashable, Sendable {
    var id: String { "\(stericNumber)-\(bondingPairs)-\(lonePairs)" }
    let stericNumber: Int
    let bondingPairs: Int
    let lonePairs: Int
    let electronGeometry: String
    let molecularGeometry: String
    let bondAngle: String
    let hybridization: String
    let example: String
}

private struct ChemConstantEntry: Identifiable, Hashable, Sendable {
    var id: String { "\(name)::\(value)" }
    let name: String
    let symbol: String
    let value: String
    let units: String
    let copyValue: String
}

private struct MolarMassPart: Identifiable, Hashable, Sendable {
    var id: String { symbol }
    let symbol: String
    let count: Double
    let atomicMass: Double

    var subtotal: Double { count * atomicMass }
}

private struct MolarMassResult: Sendable {
    let molarMass: Double
    let parts: [MolarMassPart]
}

private struct ChemFormulaPreset: Identifiable, Sendable {
    var id: String { input }
    let display: String
    let input: String
}

private struct ChemChargeFilterOption: Identifiable, Sendable {
    var id: String { label }
    let label: String
    let value: Int?
}

private enum ChemRefData {
    static let coreChem110Symbols: Set<String> = [
        "H", "He", "Li", "Be", "B", "C", "N", "O", "F", "Ne",
        "Na", "Mg", "Al", "Si", "P", "S", "Cl", "Ar", "K", "Ca",
        "Cr", "Mn", "Fe", "Co", "Ni", "Cu", "Zn", "Br", "Ag", "Sn",
        "I", "Ba", "Pt", "Au", "Hg", "Pb"
    ]

    static let formulaPresets: [ChemFormulaPreset] = [
        ChemFormulaPreset(display: "H₂O", input: "H2O"),
        ChemFormulaPreset(display: "NaCl", input: "NaCl"),
        ChemFormulaPreset(display: "H₂SO₄", input: "H2SO4"),
        ChemFormulaPreset(display: "Ca(NO₃)₂", input: "Ca(NO3)2"),
        ChemFormulaPreset(display: "C₆H₁₂O₆", input: "C6H12O6"),
        ChemFormulaPreset(display: "CuSO₄·5H₂O", input: "CuSO4·5H2O")
    ]

    // Complete verified IUPAC atomic masses (Z = 1 through Z = 118) matching cloud/src/services/chemistry-reference.ts
    static let elements: [ChemElementEntry] = [
        ChemElementEntry(z: 1, symbol: "H", name: "Hydrogen", atomicMass: 1.008, group: 1, period: 1, category: .nonmetal),
        ChemElementEntry(z: 2, symbol: "He", name: "Helium", atomicMass: 4.0026, group: 18, period: 1, category: .nobleGas),
        ChemElementEntry(z: 3, symbol: "Li", name: "Lithium", atomicMass: 6.94, group: 1, period: 2, category: .alkaliMetal),
        ChemElementEntry(z: 4, symbol: "Be", name: "Beryllium", atomicMass: 9.0122, group: 2, period: 2, category: .alkalineEarth),
        ChemElementEntry(z: 5, symbol: "B", name: "Boron", atomicMass: 10.81, group: 13, period: 2, category: .metalloid),
        ChemElementEntry(z: 6, symbol: "C", name: "Carbon", atomicMass: 12.011, group: 14, period: 2, category: .nonmetal),
        ChemElementEntry(z: 7, symbol: "N", name: "Nitrogen", atomicMass: 14.007, group: 15, period: 2, category: .nonmetal),
        ChemElementEntry(z: 8, symbol: "O", name: "Oxygen", atomicMass: 15.999, group: 16, period: 2, category: .nonmetal),
        ChemElementEntry(z: 9, symbol: "F", name: "Fluorine", atomicMass: 18.998, group: 17, period: 2, category: .halogen),
        ChemElementEntry(z: 10, symbol: "Ne", name: "Neon", atomicMass: 20.180, group: 18, period: 2, category: .nobleGas),
        ChemElementEntry(z: 11, symbol: "Na", name: "Sodium", atomicMass: 22.990, group: 1, period: 3, category: .alkaliMetal),
        ChemElementEntry(z: 12, symbol: "Mg", name: "Magnesium", atomicMass: 24.305, group: 2, period: 3, category: .alkalineEarth),
        ChemElementEntry(z: 13, symbol: "Al", name: "Aluminum", atomicMass: 26.982, group: 13, period: 3, category: .postTransition),
        ChemElementEntry(z: 14, symbol: "Si", name: "Silicon", atomicMass: 28.085, group: 14, period: 3, category: .metalloid),
        ChemElementEntry(z: 15, symbol: "P", name: "Phosphorus", atomicMass: 30.974, group: 15, period: 3, category: .nonmetal),
        ChemElementEntry(z: 16, symbol: "S", name: "Sulfur", atomicMass: 32.06, group: 16, period: 3, category: .nonmetal),
        ChemElementEntry(z: 17, symbol: "Cl", name: "Chlorine", atomicMass: 35.45, group: 17, period: 3, category: .halogen),
        ChemElementEntry(z: 18, symbol: "Ar", name: "Argon", atomicMass: 39.948, group: 18, period: 3, category: .nobleGas),
        ChemElementEntry(z: 19, symbol: "K", name: "Potassium", atomicMass: 39.098, group: 1, period: 4, category: .alkaliMetal),
        ChemElementEntry(z: 20, symbol: "Ca", name: "Calcium", atomicMass: 40.078, group: 2, period: 4, category: .alkalineEarth),
        ChemElementEntry(z: 21, symbol: "Sc", name: "Scandium", atomicMass: 44.956, group: 3, period: 4, category: .transitionMetal),
        ChemElementEntry(z: 22, symbol: "Ti", name: "Titanium", atomicMass: 47.867, group: 4, period: 4, category: .transitionMetal),
        ChemElementEntry(z: 23, symbol: "V", name: "Vanadium", atomicMass: 50.942, group: 5, period: 4, category: .transitionMetal),
        ChemElementEntry(z: 24, symbol: "Cr", name: "Chromium", atomicMass: 51.996, group: 6, period: 4, category: .transitionMetal),
        ChemElementEntry(z: 25, symbol: "Mn", name: "Manganese", atomicMass: 54.938, group: 7, period: 4, category: .transitionMetal),
        ChemElementEntry(z: 26, symbol: "Fe", name: "Iron", atomicMass: 55.845, group: 8, period: 4, category: .transitionMetal),
        ChemElementEntry(z: 27, symbol: "Co", name: "Cobalt", atomicMass: 58.933, group: 9, period: 4, category: .transitionMetal),
        ChemElementEntry(z: 28, symbol: "Ni", name: "Nickel", atomicMass: 58.693, group: 10, period: 4, category: .transitionMetal),
        ChemElementEntry(z: 29, symbol: "Cu", name: "Copper", atomicMass: 63.546, group: 11, period: 4, category: .transitionMetal),
        ChemElementEntry(z: 30, symbol: "Zn", name: "Zinc", atomicMass: 65.38, group: 12, period: 4, category: .transitionMetal),
        ChemElementEntry(z: 31, symbol: "Ga", name: "Gallium", atomicMass: 69.723, group: 13, period: 4, category: .postTransition),
        ChemElementEntry(z: 32, symbol: "Ge", name: "Germanium", atomicMass: 72.630, group: 14, period: 4, category: .metalloid),
        ChemElementEntry(z: 33, symbol: "As", name: "Arsenic", atomicMass: 74.922, group: 15, period: 4, category: .metalloid),
        ChemElementEntry(z: 34, symbol: "Se", name: "Selenium", atomicMass: 78.971, group: 16, period: 4, category: .nonmetal),
        ChemElementEntry(z: 35, symbol: "Br", name: "Bromine", atomicMass: 79.904, group: 17, period: 4, category: .halogen),
        ChemElementEntry(z: 36, symbol: "Kr", name: "Krypton", atomicMass: 83.798, group: 18, period: 4, category: .nobleGas),
        ChemElementEntry(z: 37, symbol: "Rb", name: "Rubidium", atomicMass: 85.468, group: 1, period: 5, category: .alkaliMetal),
        ChemElementEntry(z: 38, symbol: "Sr", name: "Strontium", atomicMass: 87.62, group: 2, period: 5, category: .alkalineEarth),
        ChemElementEntry(z: 39, symbol: "Y", name: "Yttrium", atomicMass: 88.906, group: 3, period: 5, category: .transitionMetal),
        ChemElementEntry(z: 40, symbol: "Zr", name: "Zirconium", atomicMass: 91.224, group: 4, period: 5, category: .transitionMetal),
        ChemElementEntry(z: 41, symbol: "Nb", name: "Niobium", atomicMass: 92.906, group: 5, period: 5, category: .transitionMetal),
        ChemElementEntry(z: 42, symbol: "Mo", name: "Molybdenum", atomicMass: 95.95, group: 6, period: 5, category: .transitionMetal),
        ChemElementEntry(z: 43, symbol: "Tc", name: "Technetium", atomicMass: 98, group: 7, period: 5, category: .transitionMetal),
        ChemElementEntry(z: 44, symbol: "Ru", name: "Ruthenium", atomicMass: 101.07, group: 8, period: 5, category: .transitionMetal),
        ChemElementEntry(z: 45, symbol: "Rh", name: "Rhodium", atomicMass: 102.91, group: 9, period: 5, category: .transitionMetal),
        ChemElementEntry(z: 46, symbol: "Pd", name: "Palladium", atomicMass: 106.42, group: 10, period: 5, category: .transitionMetal),
        ChemElementEntry(z: 47, symbol: "Ag", name: "Silver", atomicMass: 107.87, group: 11, period: 5, category: .transitionMetal),
        ChemElementEntry(z: 48, symbol: "Cd", name: "Cadmium", atomicMass: 112.41, group: 12, period: 5, category: .transitionMetal),
        ChemElementEntry(z: 49, symbol: "In", name: "Indium", atomicMass: 114.82, group: 13, period: 5, category: .postTransition),
        ChemElementEntry(z: 50, symbol: "Sn", name: "Tin", atomicMass: 118.71, group: 14, period: 5, category: .postTransition),
        ChemElementEntry(z: 51, symbol: "Sb", name: "Antimony", atomicMass: 121.76, group: 15, period: 5, category: .metalloid),
        ChemElementEntry(z: 52, symbol: "Te", name: "Tellurium", atomicMass: 127.60, group: 16, period: 5, category: .metalloid),
        ChemElementEntry(z: 53, symbol: "I", name: "Iodine", atomicMass: 126.90, group: 17, period: 5, category: .halogen),
        ChemElementEntry(z: 54, symbol: "Xe", name: "Xenon", atomicMass: 131.29, group: 18, period: 5, category: .nobleGas),
        ChemElementEntry(z: 55, symbol: "Cs", name: "Cesium", atomicMass: 132.91, group: 1, period: 6, category: .alkaliMetal),
        ChemElementEntry(z: 56, symbol: "Ba", name: "Barium", atomicMass: 137.33, group: 2, period: 6, category: .alkalineEarth),
        ChemElementEntry(z: 57, symbol: "La", name: "Lanthanum", atomicMass: 138.91, group: 3, period: 6, category: .lanthanide),
        ChemElementEntry(z: 58, symbol: "Ce", name: "Cerium", atomicMass: 140.12, group: 3, period: 6, category: .lanthanide),
        ChemElementEntry(z: 59, symbol: "Pr", name: "Praseodymium", atomicMass: 140.91, group: 3, period: 6, category: .lanthanide),
        ChemElementEntry(z: 60, symbol: "Nd", name: "Neodymium", atomicMass: 144.24, group: 3, period: 6, category: .lanthanide),
        ChemElementEntry(z: 61, symbol: "Pm", name: "Promethium", atomicMass: 145, group: 3, period: 6, category: .lanthanide),
        ChemElementEntry(z: 62, symbol: "Sm", name: "Samarium", atomicMass: 150.36, group: 3, period: 6, category: .lanthanide),
        ChemElementEntry(z: 63, symbol: "Eu", name: "Europium", atomicMass: 151.96, group: 3, period: 6, category: .lanthanide),
        ChemElementEntry(z: 64, symbol: "Gd", name: "Gadolinium", atomicMass: 157.25, group: 3, period: 6, category: .lanthanide),
        ChemElementEntry(z: 65, symbol: "Tb", name: "Terbium", atomicMass: 158.93, group: 3, period: 6, category: .lanthanide),
        ChemElementEntry(z: 66, symbol: "Dy", name: "Dysprosium", atomicMass: 162.50, group: 3, period: 6, category: .lanthanide),
        ChemElementEntry(z: 67, symbol: "Ho", name: "Holmium", atomicMass: 164.93, group: 3, period: 6, category: .lanthanide),
        ChemElementEntry(z: 68, symbol: "Er", name: "Erbium", atomicMass: 167.26, group: 3, period: 6, category: .lanthanide),
        ChemElementEntry(z: 69, symbol: "Tm", name: "Thulium", atomicMass: 168.93, group: 3, period: 6, category: .lanthanide),
        ChemElementEntry(z: 70, symbol: "Yb", name: "Ytterbium", atomicMass: 173.05, group: 3, period: 6, category: .lanthanide),
        ChemElementEntry(z: 71, symbol: "Lu", name: "Lutetium", atomicMass: 174.97, group: 3, period: 6, category: .lanthanide),
        ChemElementEntry(z: 72, symbol: "Hf", name: "Hafnium", atomicMass: 178.49, group: 4, period: 6, category: .transitionMetal),
        ChemElementEntry(z: 73, symbol: "Ta", name: "Tantalum", atomicMass: 180.95, group: 5, period: 6, category: .transitionMetal),
        ChemElementEntry(z: 74, symbol: "W", name: "Tungsten", atomicMass: 183.84, group: 6, period: 6, category: .transitionMetal),
        ChemElementEntry(z: 75, symbol: "Re", name: "Rhenium", atomicMass: 186.21, group: 7, period: 6, category: .transitionMetal),
        ChemElementEntry(z: 76, symbol: "Os", name: "Osmium", atomicMass: 190.23, group: 8, period: 6, category: .transitionMetal),
        ChemElementEntry(z: 77, symbol: "Ir", name: "Iridium", atomicMass: 192.22, group: 9, period: 6, category: .transitionMetal),
        ChemElementEntry(z: 78, symbol: "Pt", name: "Platinum", atomicMass: 195.08, group: 10, period: 6, category: .transitionMetal),
        ChemElementEntry(z: 79, symbol: "Au", name: "Gold", atomicMass: 196.97, group: 11, period: 6, category: .transitionMetal),
        ChemElementEntry(z: 80, symbol: "Hg", name: "Mercury", atomicMass: 200.59, group: 12, period: 6, category: .transitionMetal),
        ChemElementEntry(z: 81, symbol: "Tl", name: "Thallium", atomicMass: 204.38, group: 13, period: 6, category: .postTransition),
        ChemElementEntry(z: 82, symbol: "Pb", name: "Lead", atomicMass: 207.2, group: 14, period: 6, category: .postTransition),
        ChemElementEntry(z: 83, symbol: "Bi", name: "Bismuth", atomicMass: 208.98, group: 15, period: 6, category: .postTransition),
        ChemElementEntry(z: 84, symbol: "Po", name: "Polonium", atomicMass: 209, group: 16, period: 6, category: .postTransition),
        ChemElementEntry(z: 85, symbol: "At", name: "Astatine", atomicMass: 210, group: 17, period: 6, category: .metalloid),
        ChemElementEntry(z: 86, symbol: "Rn", name: "Radon", atomicMass: 222, group: 18, period: 6, category: .nobleGas),
        ChemElementEntry(z: 87, symbol: "Fr", name: "Francium", atomicMass: 223, group: 1, period: 7, category: .alkaliMetal),
        ChemElementEntry(z: 88, symbol: "Ra", name: "Radium", atomicMass: 226, group: 2, period: 7, category: .alkalineEarth),
        ChemElementEntry(z: 89, symbol: "Ac", name: "Actinium", atomicMass: 227, group: 3, period: 7, category: .actinide),
        ChemElementEntry(z: 90, symbol: "Th", name: "Thorium", atomicMass: 232.04, group: 3, period: 7, category: .actinide),
        ChemElementEntry(z: 91, symbol: "Pa", name: "Protactinium", atomicMass: 231.04, group: 3, period: 7, category: .actinide),
        ChemElementEntry(z: 92, symbol: "U", name: "Uranium", atomicMass: 238.03, group: 3, period: 7, category: .actinide),
        ChemElementEntry(z: 93, symbol: "Np", name: "Neptunium", atomicMass: 237, group: 3, period: 7, category: .actinide),
        ChemElementEntry(z: 94, symbol: "Pu", name: "Plutonium", atomicMass: 244, group: 3, period: 7, category: .actinide),
        ChemElementEntry(z: 95, symbol: "Am", name: "Americium", atomicMass: 243, group: 3, period: 7, category: .actinide),
        ChemElementEntry(z: 96, symbol: "Cm", name: "Curium", atomicMass: 247, group: 3, period: 7, category: .actinide),
        ChemElementEntry(z: 97, symbol: "Bk", name: "Berkelium", atomicMass: 247, group: 3, period: 7, category: .actinide),
        ChemElementEntry(z: 98, symbol: "Cf", name: "Californium", atomicMass: 251, group: 3, period: 7, category: .actinide),
        ChemElementEntry(z: 99, symbol: "Es", name: "Einsteinium", atomicMass: 252, group: 3, period: 7, category: .actinide),
        ChemElementEntry(z: 100, symbol: "Fm", name: "Fermium", atomicMass: 257, group: 3, period: 7, category: .actinide),
        ChemElementEntry(z: 101, symbol: "Md", name: "Mendelevium", atomicMass: 258, group: 3, period: 7, category: .actinide),
        ChemElementEntry(z: 102, symbol: "No", name: "Nobelium", atomicMass: 259, group: 3, period: 7, category: .actinide),
        ChemElementEntry(z: 103, symbol: "Lr", name: "Lawrencium", atomicMass: 266, group: 3, period: 7, category: .actinide),
        ChemElementEntry(z: 104, symbol: "Rf", name: "Rutherfordium", atomicMass: 267, group: 4, period: 7, category: .transitionMetal),
        ChemElementEntry(z: 105, symbol: "Db", name: "Dubnium", atomicMass: 268, group: 5, period: 7, category: .transitionMetal),
        ChemElementEntry(z: 106, symbol: "Sg", name: "Seaborgium", atomicMass: 269, group: 6, period: 7, category: .transitionMetal),
        ChemElementEntry(z: 107, symbol: "Bh", name: "Bohrium", atomicMass: 270, group: 7, period: 7, category: .transitionMetal),
        ChemElementEntry(z: 108, symbol: "Hs", name: "Hassium", atomicMass: 277, group: 8, period: 7, category: .transitionMetal),
        ChemElementEntry(z: 109, symbol: "Mt", name: "Meitnerium", atomicMass: 278, group: 9, period: 7, category: .transitionMetal),
        ChemElementEntry(z: 110, symbol: "Ds", name: "Darmstadtium", atomicMass: 281, group: 10, period: 7, category: .transitionMetal),
        ChemElementEntry(z: 111, symbol: "Rg", name: "Roentgenium", atomicMass: 282, group: 11, period: 7, category: .transitionMetal),
        ChemElementEntry(z: 112, symbol: "Cn", name: "Copernicium", atomicMass: 285, group: 12, period: 7, category: .transitionMetal),
        ChemElementEntry(z: 113, symbol: "Nh", name: "Nihonium", atomicMass: 286, group: 13, period: 7, category: .postTransition),
        ChemElementEntry(z: 114, symbol: "Fl", name: "Flerovium", atomicMass: 289, group: 14, period: 7, category: .postTransition),
        ChemElementEntry(z: 115, symbol: "Mc", name: "Moscovium", atomicMass: 290, group: 15, period: 7, category: .postTransition),
        ChemElementEntry(z: 116, symbol: "Lv", name: "Livermorium", atomicMass: 293, group: 16, period: 7, category: .postTransition),
        ChemElementEntry(z: 117, symbol: "Ts", name: "Tennessine", atomicMass: 294, group: 17, period: 7, category: .halogen),
        ChemElementEntry(z: 118, symbol: "Og", name: "Oganesson", atomicMass: 294, group: 18, period: 7, category: .nobleGas)
    ]

    static let elementBySymbol: [String: ChemElementEntry] = Dictionary(
        uniqueKeysWithValues: elements.map { ($0.symbol, $0) }
    )

    static let polyatomicIons: [ChemPolyatomicIon] = [
        ChemPolyatomicIon(name: "Ammonium", formula: "NH₄⁺", asciiFormula: "NH4+", charge: "+1", chargeValue: 1, category: "Cation"),
        ChemPolyatomicIon(name: "Hydronium", formula: "H₃O⁺", asciiFormula: "H3O+", charge: "+1", chargeValue: 1, category: "Cation"),
        ChemPolyatomicIon(name: "Hydroxide", formula: "OH⁻", asciiFormula: "OH-", charge: "−1", chargeValue: -1, category: "Oxyanion"),
        ChemPolyatomicIon(name: "Nitrate", formula: "NO₃⁻", asciiFormula: "NO3-", charge: "−1", chargeValue: -1, category: "Nitrogen"),
        ChemPolyatomicIon(name: "Nitrite", formula: "NO₂⁻", asciiFormula: "NO2-", charge: "−1", chargeValue: -1, category: "Nitrogen"),
        ChemPolyatomicIon(name: "Sulfate", formula: "SO₄²⁻", asciiFormula: "SO4^2-", charge: "−2", chargeValue: -2, category: "Sulfur"),
        ChemPolyatomicIon(name: "Sulfite", formula: "SO₃²⁻", asciiFormula: "SO3^2-", charge: "−2", chargeValue: -2, category: "Sulfur"),
        ChemPolyatomicIon(name: "Hydrogen sulfate (Bisulfate)", formula: "HSO₄⁻", asciiFormula: "HSO4-", charge: "−1", chargeValue: -1, category: "Sulfur"),
        ChemPolyatomicIon(name: "Carbonate", formula: "CO₃²⁻", asciiFormula: "CO3^2-", charge: "−2", chargeValue: -2, category: "Carbon"),
        ChemPolyatomicIon(name: "Bicarbonate (Hydrogen carbonate)", formula: "HCO₃⁻", asciiFormula: "HCO3-", charge: "−1", chargeValue: -1, category: "Carbon"),
        ChemPolyatomicIon(name: "Phosphate", formula: "PO₄³⁻", asciiFormula: "PO4^3-", charge: "−3", chargeValue: -3, category: "Phosphorus"),
        ChemPolyatomicIon(name: "Hydrogen phosphate", formula: "HPO₄²⁻", asciiFormula: "HPO4^2-", charge: "−2", chargeValue: -2, category: "Phosphorus"),
        ChemPolyatomicIon(name: "Dihydrogen phosphate", formula: "H₂PO₄⁻", asciiFormula: "H2PO4-", charge: "−1", chargeValue: -1, category: "Phosphorus"),
        ChemPolyatomicIon(name: "Acetate", formula: "C₂H₃O₂⁻ / CH₃COO⁻", asciiFormula: "C2H3O2- CH3COO-", charge: "−1", chargeValue: -1, category: "Organic"),
        ChemPolyatomicIon(name: "Cyanide", formula: "CN⁻", asciiFormula: "CN-", charge: "−1", chargeValue: -1, category: "Carbon"),
        ChemPolyatomicIon(name: "Permanganate", formula: "MnO₄⁻", asciiFormula: "MnO4-", charge: "−1", chargeValue: -1, category: "Transition Metal"),
        ChemPolyatomicIon(name: "Chromate", formula: "CrO₄²⁻", asciiFormula: "CrO4^2-", charge: "−2", chargeValue: -2, category: "Transition Metal"),
        ChemPolyatomicIon(name: "Dichromate", formula: "Cr₂O₇²⁻", asciiFormula: "Cr2O7^2-", charge: "−2", chargeValue: -2, category: "Transition Metal"),
        ChemPolyatomicIon(name: "Perchlorate", formula: "ClO₄⁻", asciiFormula: "ClO4-", charge: "−1", chargeValue: -1, category: "Halogen"),
        ChemPolyatomicIon(name: "Chlorate", formula: "ClO₃⁻", asciiFormula: "ClO3-", charge: "−1", chargeValue: -1, category: "Halogen"),
        ChemPolyatomicIon(name: "Chlorite", formula: "ClO₂⁻", asciiFormula: "ClO2-", charge: "−1", chargeValue: -1, category: "Halogen"),
        ChemPolyatomicIon(name: "Hypochlorite", formula: "ClO⁻", asciiFormula: "ClO-", charge: "−1", chargeValue: -1, category: "Halogen"),
        ChemPolyatomicIon(name: "Oxalate", formula: "C₂O₄²⁻", asciiFormula: "C2O4^2-", charge: "−2", chargeValue: -2, category: "Organic"),
        ChemPolyatomicIon(name: "Peroxide", formula: "O₂²⁻", asciiFormula: "O2^2-", charge: "−2", chargeValue: -2, category: "Oxyanion"),
        ChemPolyatomicIon(name: "Thiosulfate", formula: "S₂O₃²⁻", asciiFormula: "S2O3^2-", charge: "−2", chargeValue: -2, category: "Sulfur"),
        ChemPolyatomicIon(name: "Thiocyanate", formula: "SCN⁻", asciiFormula: "SCN-", charge: "−1", chargeValue: -1, category: "Sulfur"),
        ChemPolyatomicIon(name: "Phosphite", formula: "PO₃³⁻", asciiFormula: "PO3^3-", charge: "−3", chargeValue: -3, category: "Phosphorus"),
        ChemPolyatomicIon(name: "Bromate", formula: "BrO₃⁻", asciiFormula: "BrO3-", charge: "−1", chargeValue: -1, category: "Halogen")
    ]

    static let solubilityRules: [ChemSolubilityRule] = [
        ChemSolubilityRule(
            rule: "Group 1A cations (Li⁺, Na⁺, K⁺, Rb⁺, Cs⁺) and ammonium (NH₄⁺) salts",
            isSoluble: true,
            exceptions: "None"
        ),
        ChemSolubilityRule(
            rule: "Nitrates (NO₃⁻), acetates (C₂H₃O₂⁻ / CH₃COO⁻), and perchlorates (ClO₄⁻)",
            isSoluble: true,
            exceptions: "None (AgC₂H₃O₂ is slightly soluble)"
        ),
        ChemSolubilityRule(
            rule: "Halides (Cl⁻, Br⁻, I⁻)",
            isSoluble: true,
            exceptions: "Ag⁺, Pb²⁺, and Hg₂²⁺ (insoluble)"
        ),
        ChemSolubilityRule(
            rule: "Sulfates (SO₄²⁻)",
            isSoluble: true,
            exceptions: "Ba²⁺, Sr²⁺, Pb²⁺ (insoluble); Ca²⁺, Ag⁺, Hg₂²⁺ (slightly soluble)"
        ),
        ChemSolubilityRule(
            rule: "Carbonates (CO₃²⁻) and phosphates (PO₄³⁻)",
            isSoluble: false,
            exceptions: "Group 1A cations and NH₄⁺ (soluble)"
        ),
        ChemSolubilityRule(
            rule: "Sulfides (S²⁻)",
            isSoluble: false,
            exceptions: "Group 1A cations, NH₄⁺, and Ca²⁺, Sr²⁺, Ba²⁺ (soluble)"
        ),
        ChemSolubilityRule(
            rule: "Hydroxides (OH⁻)",
            isSoluble: false,
            exceptions: "Group 1A cations, NH₄⁺, Ba²⁺, Sr²⁺ (soluble); Ca(OH)₂ (slightly soluble)"
        )
    ]

    static let strongAcids: [ChemStrongAcidEntry] = [
        ChemStrongAcidEntry(formula: "HCl", name: "Hydrochloric"),
        ChemStrongAcidEntry(formula: "HBr", name: "Hydrobromic"),
        ChemStrongAcidEntry(formula: "HI", name: "Hydroiodic"),
        ChemStrongAcidEntry(formula: "HNO₃", name: "Nitric"),
        ChemStrongAcidEntry(formula: "HClO₃", name: "Chloric"),
        ChemStrongAcidEntry(formula: "HClO₄", name: "Perchloric"),
        ChemStrongAcidEntry(formula: "H₂SO₄", name: "Sulfuric (1st H⁺)")
    ]

    static let strongBases: [String] = [
        "LiOH", "NaOH", "KOH", "RbOH", "CsOH", "Ca(OH)₂", "Sr(OH)₂", "Ba(OH)₂"
    ]

    static let vseprGeometries: [ChemVseprGeometry] = [
        ChemVseprGeometry(stericNumber: 2, bondingPairs: 2, lonePairs: 0, electronGeometry: "Linear", molecularGeometry: "Linear", bondAngle: "180°", hybridization: "sp", example: "CO₂, BeCl₂"),
        ChemVseprGeometry(stericNumber: 3, bondingPairs: 3, lonePairs: 0, electronGeometry: "Trigonal Planar", molecularGeometry: "Trigonal Planar", bondAngle: "120°", hybridization: "sp²", example: "BF₃, SO₃"),
        ChemVseprGeometry(stericNumber: 3, bondingPairs: 2, lonePairs: 1, electronGeometry: "Trigonal Planar", molecularGeometry: "Bent", bondAngle: "<120° (~119°)", hybridization: "sp²", example: "SO₂, O₃"),
        ChemVseprGeometry(stericNumber: 4, bondingPairs: 4, lonePairs: 0, electronGeometry: "Tetrahedral", molecularGeometry: "Tetrahedral", bondAngle: "109.5°", hybridization: "sp³", example: "CH₄, NH₄⁺"),
        ChemVseprGeometry(stericNumber: 4, bondingPairs: 3, lonePairs: 1, electronGeometry: "Tetrahedral", molecularGeometry: "Trigonal Pyramidal", bondAngle: "~107°", hybridization: "sp³", example: "NH₃, PCl₃"),
        ChemVseprGeometry(stericNumber: 4, bondingPairs: 2, lonePairs: 2, electronGeometry: "Tetrahedral", molecularGeometry: "Bent", bondAngle: "~104.5°", hybridization: "sp³", example: "H₂O, OF₂"),
        ChemVseprGeometry(stericNumber: 5, bondingPairs: 5, lonePairs: 0, electronGeometry: "Trigonal Bipyramidal", molecularGeometry: "Trigonal Bipyramidal", bondAngle: "90°, 120°", hybridization: "sp³d", example: "PCl₅"),
        ChemVseprGeometry(stericNumber: 5, bondingPairs: 4, lonePairs: 1, electronGeometry: "Trigonal Bipyramidal", molecularGeometry: "Seesaw", bondAngle: "<90°, <120°", hybridization: "sp³d", example: "SF₄"),
        ChemVseprGeometry(stericNumber: 5, bondingPairs: 3, lonePairs: 2, electronGeometry: "Trigonal Bipyramidal", molecularGeometry: "T-shaped", bondAngle: "<90°", hybridization: "sp³d", example: "ClF₃"),
        ChemVseprGeometry(stericNumber: 5, bondingPairs: 2, lonePairs: 3, electronGeometry: "Trigonal Bipyramidal", molecularGeometry: "Linear", bondAngle: "180°", hybridization: "sp³d", example: "XeF₂, I₃⁻"),
        ChemVseprGeometry(stericNumber: 6, bondingPairs: 6, lonePairs: 0, electronGeometry: "Octahedral", molecularGeometry: "Octahedral", bondAngle: "90°", hybridization: "sp³d²", example: "SF₆"),
        ChemVseprGeometry(stericNumber: 6, bondingPairs: 5, lonePairs: 1, electronGeometry: "Octahedral", molecularGeometry: "Square Pyramidal", bondAngle: "<90° (~89°)", hybridization: "sp³d²", example: "BrF₅"),
        ChemVseprGeometry(stericNumber: 6, bondingPairs: 4, lonePairs: 2, electronGeometry: "Octahedral", molecularGeometry: "Square Planar", bondAngle: "90°", hybridization: "sp³d²", example: "XeF₄")
    ]

    static let constants: [ChemConstantEntry] = [
        ChemConstantEntry(name: "Avogadro's number", symbol: "Nₐ", value: "6.02214 × 10²³", units: "mol⁻¹", copyValue: "6.02214e23"),
        ChemConstantEntry(name: "Ideal gas constant (L·atm)", symbol: "R", value: "0.082057", units: "L·atm/(mol·K)", copyValue: "0.082057"),
        ChemConstantEntry(name: "Ideal gas constant (SI energy)", symbol: "R", value: "8.3145", units: "J/(mol·K)", copyValue: "8.3145"),
        ChemConstantEntry(name: "Planck's constant", symbol: "h", value: "6.6261 × 10⁻³⁴", units: "J·s", copyValue: "6.6261e-34"),
        ChemConstantEntry(name: "Speed of light in vacuum", symbol: "c", value: "2.9979 × 10⁸", units: "m/s", copyValue: "2.9979e8"),
        ChemConstantEntry(name: "Rydberg constant (energy)", symbol: "R_H", value: "2.1799 × 10⁻¹⁸", units: "J", copyValue: "2.1799e-18"),
        ChemConstantEntry(name: "Specific heat of liquid water", symbol: "c(H₂O)", value: "4.184", units: "J/(g·°C)", copyValue: "4.184"),
        ChemConstantEntry(name: "Standard Temp & Pressure (STP)", symbol: "STP", value: "0 °C (273.15 K), 1 atm", units: "22.414 L/mol ideal gas", copyValue: "22.414"),
        ChemConstantEntry(name: "Pressure conversions", symbol: "P", value: "1 atm = 760 torr = 760 mmHg = 101.325 kPa", units: "pressure", copyValue: "760"),
        ChemConstantEntry(name: "Kelvin temperature offset", symbol: "T(K)", value: "T(°C) + 273.15", units: "K", copyValue: "273.15")
    ]

    // Deterministic offline formula & hydrate molar mass calculator
    static func calculateMolarMass(_ rawFormula: String) -> MolarMassResult? {
        let cleaned = sanitizeFormula(rawFormula)
        guard !cleaned.isEmpty, cleaned.count <= 120 else { return nil }

        let segments = splitHydrateSegments(cleaned)
        guard !segments.isEmpty, segments.count <= 6 else { return nil }

        var counts: [String: Double] = [:]
        var symbolOrder: [String] = []
        for segment in segments {
            guard let segCounts = parseSegment(segment) else { return nil }
            for (sym, cnt) in segCounts.order {
                if counts[sym] == nil {
                    symbolOrder.append(sym)
                }
                counts[sym, default: 0] += cnt
            }
        }

        guard !symbolOrder.isEmpty else { return nil }
        var total = 0.0
        var parts: [MolarMassPart] = []
        for sym in symbolOrder {
            guard let entry = elementBySymbol[sym], let cnt = counts[sym], cnt > 0 else { return nil }
            total += entry.atomicMass * cnt
            parts.append(MolarMassPart(symbol: sym, count: cnt, atomicMass: entry.atomicMass))
        }
        guard total.isFinite, total > 0 else { return nil }
        return MolarMassResult(molarMass: total, parts: parts)
    }

    private static func sanitizeFormula(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return "" }
        if s.hasPrefix("\\ce{"), s.hasSuffix("}") {
            s = String(s.dropFirst(4).dropLast())
        }
        let subMap: [Character: Character] = [
            "₀": "0", "₁": "1", "₂": "2", "₃": "3", "₄": "4",
            "₅": "5", "₆": "6", "₇": "7", "₈": "8", "₉": "9"
        ]
        s = String(s.compactMap { ch -> Character? in
            if ch.isWhitespace { return nil }
            return subMap[ch] ?? ch
        })
        for suffix in ["(aq)", "(s)", "(l)", "(g)", "(AQ)", "(S)", "(L)", "(G)"] {
            if s.hasSuffix(suffix) {
                s = String(s.dropLast(suffix.count))
                break
            }
        }
        s = s.replacingOccurrences(of: #"\^\{?[0-9]*[+\-−]\}?$"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"[+\-−]+$"#, with: "", options: .regularExpression)
        return s
    }

    private static func splitHydrateSegments(_ formula: String) -> [String] {
        var result: [String] = []
        var current = ""
        var currentHasLetter = false
        for ch in formula {
            if ch == "·" || ch == "•" || ch == "*" {
                if !current.isEmpty { result.append(current) }
                current = ""
                currentHasLetter = false
            } else if ch == "." && currentHasLetter {
                result.append(current)
                current = ""
                currentHasLetter = false
            } else {
                if ch.isASCII && ch.isLetter {
                    currentHasLetter = true
                }
                current.append(ch)
            }
        }
        if !current.isEmpty { result.append(current) }
        return result
    }

    private static func parseSegment(_ segment: String) -> (counts: [String: Double], order: [(String, Double)])? {
        let chars = Array(segment)
        guard !chars.isEmpty else { return nil }
        var idx = 0

        func readNumber() -> Double? {
            let start = idx
            var seenDot = false
            while idx < chars.count {
                let c = chars[idx]
                if c.isASCII && c.isNumber {
                    idx += 1
                } else if c == "." && !seenDot && idx + 1 < chars.count && chars[idx + 1].isASCII && chars[idx + 1].isNumber {
                    seenDot = true
                    idx += 1
                } else {
                    break
                }
            }
            guard idx > start else { return 1.0 }
            guard let val = Double(String(chars[start..<idx])), val.isFinite, val > 0 else { return nil }
            return val
        }

        // Optional leading stoichiometric multiplier (e.g., 5H2O or 0.5H2O)
        let leadingMult: Double
        if chars[0].isASCII && chars[0].isNumber {
            guard let parsed = readNumber(), idx < chars.count else { return nil }
            leadingMult = parsed
        } else {
            leadingMult = 1.0
        }

        struct Frame {
            var counts: [String: Double] = [:]
            var order: [String] = []
            let expectedClose: Character?
        }

        var stack: [Frame] = [Frame(expectedClose: nil)]

        func addCount(_ sym: String, _ amount: Double, to frame: inout Frame) {
            if frame.counts[sym] == nil {
                frame.order.append(sym)
            }
            frame.counts[sym, default: 0] += amount
        }

        while idx < chars.count {
            let c = chars[idx]
            if c == "(" || c == "[" || c == "{" {
                let close: Character = (c == "(") ? ")" : (c == "[" ? "]" : "}")
                stack.append(Frame(expectedClose: close))
                idx += 1
                continue
            }
            if c == ")" || c == "]" || c == "}" {
                guard stack.count > 1, stack[stack.count - 1].expectedClose == c else { return nil }
                let popped = stack.removeLast()
                guard !popped.order.isEmpty else { return nil }
                idx += 1
                guard let mult = readNumber() else { return nil }
                for sym in popped.order {
                    if let amt = popped.counts[sym] {
                        addCount(sym, amt * mult, to: &stack[stack.count - 1])
                    }
                }
                continue
            }
            if c.isASCII && c.isUppercase {
                var sym = String(c)
                idx += 1
                if idx < chars.count && chars[idx].isASCII && chars[idx].isLowercase {
                    sym.append(chars[idx])
                    idx += 1
                }
                guard elementBySymbol[sym] != nil else { return nil }
                guard let mult = readNumber() else { return nil }
                addCount(sym, mult, to: &stack[stack.count - 1])
                continue
            }
            return nil
        }

        guard stack.count == 1, !stack[0].order.isEmpty else { return nil }
        let root = stack[0]
        var scaledCounts: [String: Double] = [:]
        var orderedPairs: [(String, Double)] = []
        for sym in root.order {
            if let amt = root.counts[sym] {
                let finalAmt = amt * leadingMult
                scaledCounts[sym] = finalAmt
                orderedPairs.append((sym, finalAmt))
            }
        }
        return (scaledCounts, orderedPairs)
    }
}

struct ChemistryReferenceSheet: View {
    @Environment(\.dismiss) private var dismiss

    @State private var selectedTab: ChemistryReferenceTab
    @State private var elementQuery: String = ""
    @State private var coreElementsOnly: Bool = false
    @State private var formulaInput: String = ""
    @State private var ionQuery: String = ""
    @State private var ionChargeFilter: Int? = nil
    @State private var copiedBanner: String?

    init(initialTab: ChemistryReferenceTab = .periodic) {
        _selectedTab = State(initialValue: initialTab)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                VStack(spacing: 8) {
                    Picker("Reference Section", selection: $selectedTab) {
                        ForEach(ChemistryReferenceTab.allCases) { tab in
                            Text(tab.label).tag(tab)
                        }
                    }
                    .pickerStyle(.segmented)

                    if let copiedBanner {
                        HStack(spacing: 6) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.caption2.weight(.bold))
                            Text(copiedBanner)
                                .font(.caption2.weight(.semibold))
                        }
                        .foregroundStyle(TutorialStudioPalette.teal)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(TutorialStudioPalette.teal.opacity(0.12), in: Capsule())
                        .transition(.opacity)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(MeekerTheme.cardBackground)

                Divider()

                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        switch selectedTab {
                        case .periodic:
                            ChemPeriodicTabView(
                                formulaInput: $formulaInput,
                                elementQuery: $elementQuery,
                                coreElementsOnly: $coreElementsOnly,
                                onCopy: copyToClipboard
                            )
                        case .ions:
                            ChemPolyatomicIonsTabView(
                                ionQuery: $ionQuery,
                                chargeFilter: $ionChargeFilter,
                                onCopy: copyToClipboard
                            )
                        case .solubility:
                            ChemSolubilityAndAcidsTabView(onCopy: copyToClipboard)
                        case .vsepr:
                            ChemVseprAndConstantsTabView(onCopy: copyToClipboard)
                        }
                    }
                    .padding(14)
                }
                .background(MeekerTheme.groupedBackground)
            }
            .navigationTitle("CHEM 110 Reference")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Label("Offline", systemImage: "bolt.shield.fill")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(TutorialStudioPalette.teal)
                }
            }
            .onChange(of: selectedTab) { _, _ in
                MeekerHaptics.lightTap()
            }
        }
    }

    private func copyToClipboard(_ value: String, label: String) {
        UIPasteboard.general.string = value
        MeekerHaptics.lightTap()
        copiedBanner = "Copied \(label)"
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.8))
            if copiedBanner == "Copied \(label)" {
                copiedBanner = nil
            }
        }
    }
}

// MARK: - Tab 1: Periodic Table & Molar Mass Lookup

private struct ChemPeriodicTabView: View {
    @Binding var formulaInput: String
    @Binding var elementQuery: String
    @Binding var coreElementsOnly: Bool
    let onCopy: (String, String) -> Void

    private var molarMassResult: MolarMassResult? {
        ChemRefData.calculateMolarMass(formulaInput)
    }

    private var filteredElements: [ChemElementEntry] {
        let q = elementQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return ChemRefData.elements.filter { el in
            if q.isEmpty && coreElementsOnly && !ChemRefData.coreChem110Symbols.contains(el.symbol) {
                return false
            }
            guard !q.isEmpty else { return true }
            return el.symbol.lowercased().contains(q)
                || el.name.lowercased().contains(q)
                || String(el.z) == q
                || el.category.displayName.lowercased().contains(q)
                || "group \(el.group)".contains(q)
        }
    }

    var body: some View {
        molarMassCard
        elementSearchCard
        elementGrid
    }

    private var molarMassCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "function")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(TutorialStudioPalette.teal)
                Text("Instant Molar Mass Lookup")
                    .font(.caption.weight(.bold))
                Spacer()
                Text("IUPAC g/mol")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 8) {
                TextField("Formula: e.g. Ca(NO3)2, CuSO4·5H2O", text: $formulaInput)
                    .font(.subheadline.monospaced())
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .meekerPaste()

                if !formulaInput.isEmpty {
                    Button {
                        formulaInput = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear formula")
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 9)
            .background(MeekerTheme.groupedBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(TutorialStudioPalette.teal.opacity(0.28), lineWidth: 1)
            )

            MeekerFlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                ForEach(ChemRefData.formulaPresets) { preset in
                    Button {
                        MeekerHaptics.lightTap()
                        formulaInput = preset.input
                    } label: {
                        Text(preset.display)
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(TutorialStudioPalette.teal.opacity(0.11), in: Capsule())
                            .foregroundStyle(TutorialStudioPalette.teal)
                    }
                    .buttonStyle(.plain)
                }
            }

            let trimmedFormula = formulaInput.trimmingCharacters(in: .whitespacesAndNewlines)
            if let result = molarMassResult {
                let massText = String(format: "%.3f", result.molarMass)
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("\(massText) g/mol")
                            .font(.title3.monospacedDigit().bold())
                            .foregroundStyle(TutorialStudioPalette.teal)
                        Spacer()
                        Button {
                            onCopy(massText, "\(massText) g/mol")
                        } label: {
                            Label("Copy", systemImage: "doc.on.doc")
                                .font(.caption2.weight(.bold))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .background(TutorialStudioPalette.teal, in: Capsule())
                                .foregroundStyle(.white)
                        }
                        .buttonStyle(.plain)
                    }

                    MeekerFlowLayout(horizontalSpacing: 5, verticalSpacing: 5) {
                        ForEach(result.parts) { part in
                            let cntLabel = abs(part.count - part.count.rounded()) < 0.001
                                ? "\(Int(part.count.rounded()))"
                                : String(format: "%.2g", part.count)
                            Text("\(part.symbol): \(cntLabel) × \(String(format: "%.3f", part.atomicMass))")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(MeekerTheme.cardBackground, in: Capsule())
                        }
                    }
                }
                .padding(10)
                .background(TutorialStudioPalette.teal.opacity(0.08), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            } else if !trimmedFormula.isEmpty {
                Text("Check element capitalization (e.g., Ca not ca, Cl not CL) and balanced parentheses.")
                    .font(.caption2)
                    .foregroundStyle(MeekerTheme.coral)
            }
        }
        .padding(13)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .stroke(TutorialStudioPalette.teal.opacity(0.24), lineWidth: 1)
        )
    }

    private var elementSearchCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("Search symbol, name, atomic # or category…", text: $elementQuery)
                    .font(.subheadline)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                if !elementQuery.isEmpty {
                    Button {
                        elementQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 8.5)
            .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .stroke(Color.primary.opacity(0.08), lineWidth: 1)
            )

            HStack(spacing: 8) {
                filterPill(title: "All Z=1–92 (92)", selected: !coreElementsOnly) {
                    coreElementsOnly = false
                }
                filterPill(title: "CHEM 110 Core (36)", selected: coreElementsOnly) {
                    coreElementsOnly = true
                }
                Spacer()
                Text("Tap tile to add")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func filterPill(title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button {
            MeekerHaptics.lightTap()
            action()
        } label: {
            Text(title)
                .font(.caption2.weight(.bold))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    selected ? TutorialStudioPalette.teal : MeekerTheme.cardBackground,
                    in: Capsule()
                )
                .foregroundStyle(selected ? .white : .primary)
                .overlay(
                    Capsule().stroke(Color.primary.opacity(selected ? 0 : 0.08), lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
    }

    private var elementGrid: some View {
        let columns = [GridItem(.adaptive(minimum: 150), spacing: 8)]
        return LazyVGrid(columns: columns, spacing: 8) {
            ForEach(filteredElements) { el in
                ChemElementTileView(
                    element: el,
                    onAppendToFormula: {
                        MeekerHaptics.lightTap()
                        formulaInput += el.symbol
                    },
                    onCopyMass: {
                        onCopy(el.formattedMass, "\(el.symbol) (\(el.formattedMass) g/mol)")
                    }
                )
            }
        }
    }
}

private struct ChemElementTileView: View {
    let element: ChemElementEntry
    let onAppendToFormula: () -> Void
    let onCopyMass: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button(action: onAppendToFormula) {
                HStack(spacing: 8) {
                    VStack(spacing: 1) {
                        Text("\(element.z)")
                            .font(.system(size: 9, weight: .bold).monospacedDigit())
                            .foregroundStyle(element.category.tint)
                        Text(element.symbol)
                            .font(.headline.bold())
                            .foregroundStyle(.primary)
                    }
                    .frame(width: 40, height: 42)
                    .background(element.category.tint.opacity(0.13), in: RoundedRectangle(cornerRadius: 9, style: .continuous))

                    VStack(alignment: .leading, spacing: 2) {
                        Text(element.name)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text("\(element.formattedMass) g/mol")
                            .font(.caption2.monospacedDigit().weight(.bold))
                            .foregroundStyle(TutorialStudioPalette.teal)
                        Text("Grp \(element.group) · \(element.category.displayName)")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button(action: onCopyMass) {
                Image(systemName: "doc.on.doc")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 34)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Copy molar mass of \(element.name)")
        }
        .padding(8)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(element.category.tint.opacity(0.20), lineWidth: 1)
        )
    }
}

// MARK: - Tab 2: Polyatomic Ions (28 Essential CHEM 110 Ions)

private struct ChemPolyatomicIonsTabView: View {
    @Binding var ionQuery: String
    @Binding var chargeFilter: Int?
    let onCopy: (String, String) -> Void

    private static let chargeOptions: [ChemChargeFilterOption] = [
        ChemChargeFilterOption(label: "All (28)", value: nil),
        ChemChargeFilterOption(label: "+1", value: 1),
        ChemChargeFilterOption(label: "−1", value: -1),
        ChemChargeFilterOption(label: "−2", value: -2),
        ChemChargeFilterOption(label: "−3", value: -3)
    ]

    private var filteredIons: [ChemPolyatomicIon] {
        let q = ionQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return ChemRefData.polyatomicIons.filter { ion in
            if let filter = chargeFilter, ion.chargeValue != filter {
                return false
            }
            guard !q.isEmpty else { return true }
            return ion.name.lowercased().contains(q)
                || ion.formula.lowercased().contains(q)
                || ion.asciiFormula.lowercased().contains(q)
                || ion.category.lowercased().contains(q)
        }
    }

    private func chargeColor(for value: Int) -> Color {
        switch value {
        case 1...: return TutorialStudioPalette.teal
        case -1: return MeekerTheme.amber
        case -2: return MeekerTheme.coral
        default: return Color(red: 0.49, green: 0.31, blue: 0.78)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("Search name or formula (e.g. NO3, sulfate, MnO4)…", text: $ionQuery)
                    .font(.subheadline)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                if !ionQuery.isEmpty {
                    Button { ionQuery = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 8.5)
            .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .stroke(Color.primary.opacity(0.08), lineWidth: 1)
            )

            MeekerFlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                ForEach(Self.chargeOptions) { opt in
                    let isSelected = chargeFilter == opt.value
                    Button {
                        MeekerHaptics.lightTap()
                        chargeFilter = opt.value
                    } label: {
                        Text(opt.label)
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(
                                isSelected ? TutorialStudioPalette.teal : MeekerTheme.cardBackground,
                                in: Capsule()
                            )
                            .foregroundStyle(isSelected ? .white : .primary)
                            .overlay(
                                Capsule().stroke(Color.primary.opacity(isSelected ? 0 : 0.08), lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }

            VStack(spacing: 7) {
                ForEach(filteredIons) { ion in
                    let tint = chargeColor(for: ion.chargeValue)
                    Button {
                        onCopy("\(ion.name) (\(ion.formula))", ion.formula)
                    } label: {
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(ion.name)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Text(ion.category)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 6)
                            Text(ion.formula)
                                .font(.subheadline.monospaced().bold())
                                .foregroundStyle(.primary)
                            Text(ion.charge)
                                .font(.caption2.monospacedDigit().weight(.bold))
                                .frame(minWidth: 30)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 4)
                                .background(tint.opacity(0.14), in: Capsule())
                                .foregroundStyle(tint)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(Color.primary.opacity(0.06), lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

// MARK: - Tab 3: Solubility Rules & Strong Acids / Bases

private struct ChemSolubilityAndAcidsTabView: View {
    let onCopy: (String, String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            strongAcidsCard
            strongBasesCard
            solubilityRulesCard
        }
    }

    private var strongAcidsCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Image(systemName: "flame.fill")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(MeekerTheme.coral)
                Text("7 Strong Acids (100% Ionized)")
                    .font(.subheadline.weight(.bold))
            }

            MeekerFlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                ForEach(ChemRefData.strongAcids) { acid in
                    Button {
                        onCopy(acid.formula, acid.formula)
                    } label: {
                        HStack(spacing: 4) {
                            Text(acid.formula)
                                .font(.caption.monospaced().bold())
                            Text("· \(acid.name)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5.5)
                        .background(MeekerTheme.coral.opacity(0.11), in: Capsule())
                        .foregroundStyle(MeekerTheme.coral)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .stroke(MeekerTheme.coral.opacity(0.25), lineWidth: 1)
        )
    }

    private var strongBasesCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Image(systemName: "drop.fill")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(TutorialStudioPalette.teal)
                Text("Strong Bases (Group 1A & Heavy 2A Hydroxides)")
                    .font(.subheadline.weight(.bold))
            }

            MeekerFlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                ForEach(ChemRefData.strongBases, id: \.self) { base in
                    Button {
                        onCopy(base, base)
                    } label: {
                        Text(base)
                            .font(.caption.monospaced().bold())
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5.5)
                            .background(TutorialStudioPalette.teal.opacity(0.12), in: Capsule())
                            .foregroundStyle(TutorialStudioPalette.teal)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .stroke(TutorialStudioPalette.teal.opacity(0.25), lineWidth: 1)
        )
    }

    private var solubilityRulesCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "testtube.2")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(MeekerTheme.cobalt)
                Text("Aqueous Solubility Rules (25 °C)")
                    .font(.subheadline.weight(.bold))
            }

            VStack(spacing: 8) {
                ForEach(ChemRefData.solubilityRules) { item in
                    let badgeColor = item.isSoluble ? MeekerTheme.sage : MeekerTheme.amber
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .top, spacing: 8) {
                            Text(item.isSoluble ? "Soluble" : "Insoluble")
                                .font(.caption2.weight(.bold))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3.5)
                                .background(badgeColor.opacity(0.15), in: Capsule())
                                .foregroundStyle(badgeColor)

                            Text(item.rule)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.primary)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        HStack(alignment: .top, spacing: 6) {
                            Text("Exceptions:")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(item.exceptions == "None" ? .secondary : MeekerTheme.coral)
                            Text(item.exceptions)
                                .font(.caption2)
                                .foregroundStyle(item.exceptions == "None" ? .secondary : .primary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            (item.exceptions == "None" ? Color.primary.opacity(0.04) : MeekerTheme.coral.opacity(0.08)),
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                        )
                    }
                    .padding(10)
                    .background(MeekerTheme.groupedBackground.opacity(0.85), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(Color.primary.opacity(0.06), lineWidth: 1)
                    )
                }
            }
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }
}

// MARK: - Tab 4: VSEPR Geometries (SN 2–6) & Fundamental Constants

private struct ChemVseprAndConstantsTabView: View {
    let onCopy: (String, String) -> Void

    private static let stericNumbers = [2, 3, 4, 5, 6]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            vseprSection
            constantsSection
        }
    }

    private var vseprSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "atom")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(TutorialStudioPalette.teal)
                Text("VSEPR Molecular Geometries (SN 2–6)")
                    .font(.subheadline.weight(.bold))
            }

            ForEach(Self.stericNumbers, id: \.self) { sn in
                let rows = ChemRefData.vseprGeometries.filter { $0.stericNumber == sn }
                if let first = rows.first {
                    VStack(alignment: .leading, spacing: 7) {
                        HStack(spacing: 6) {
                            Text("SN \(sn)")
                                .font(.caption2.monospacedDigit().weight(.bold))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(TutorialStudioPalette.teal, in: Capsule())
                                .foregroundStyle(.white)
                            Text(first.electronGeometry)
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.primary)
                            Spacer()
                            Text(first.hybridization)
                                .font(.caption2.monospaced().weight(.bold))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(MeekerTheme.cobalt.opacity(0.13), in: Capsule())
                                .foregroundStyle(MeekerTheme.cobalt)
                        }

                        ForEach(rows) { geom in
                            HStack(alignment: .center, spacing: 8) {
                                Text("\(geom.bondingPairs) BP · \(geom.lonePairs) LP")
                                    .font(.caption2.monospacedDigit().weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 68, alignment: .leading)

                                VStack(alignment: .leading, spacing: 1.5) {
                                    Text(geom.molecularGeometry)
                                        .font(.caption.weight(.bold))
                                        .foregroundStyle(.primary)
                                    Text("e.g. \(geom.example)")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }

                                Spacer(minLength: 4)

                                Text(geom.bondAngle)
                                    .font(.caption2.monospacedDigit().weight(.semibold))
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3.5)
                                    .background(MeekerTheme.amber.opacity(0.13), in: Capsule())
                                    .foregroundStyle(MeekerTheme.amber)
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 7)
                            .background(MeekerTheme.groupedBackground.opacity(0.85), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        }
                    }
                    .padding(11)
                    .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(Color.primary.opacity(0.08), lineWidth: 1)
                    )
                }
            }
        }
    }

    private var constantsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "number.circle.fill")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(MeekerTheme.cobalt)
                Text("Constants & Unit Conversions")
                    .font(.subheadline.weight(.bold))
                Spacer()
                Text("Tap to copy")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            VStack(spacing: 7) {
                ForEach(ChemRefData.constants) { entry in
                    Button {
                        onCopy(entry.copyValue, "\(entry.symbol) = \(entry.value)")
                    } label: {
                        HStack(alignment: .top, spacing: 10) {
                            Text(entry.symbol)
                                .font(.caption.monospaced().bold())
                                .foregroundStyle(MeekerTheme.cobalt)
                                .frame(minWidth: 48)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 5)
                                .background(MeekerTheme.cobalt.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.name)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Text(entry.value)
                                    .font(.caption.monospacedDigit().weight(.bold))
                                    .foregroundStyle(TutorialStudioPalette.teal)
                                    .fixedSize(horizontal: false, vertical: true)
                                Text(entry.units)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }

                            Spacer(minLength: 4)

                            Image(systemName: "doc.on.doc")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                                .padding(.top, 4)
                        }
                        .padding(10)
                        .background(MeekerTheme.groupedBackground.opacity(0.85), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .stroke(Color.primary.opacity(0.06), lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }
}
