import ImageIO
import MeekerCore
import PDFKit
import PencilKit
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import WebKit
#if canImport(VisionKit) && !targetEnvironment(macCatalyst)
import VisionKit
#endif

// MARK: - Persistent Apple Pencil / Ink Annotation Store (Feature #7)

@MainActor
final class TutorialAnnotationStore {
    static let shared = TutorialAnnotationStore()

    private let baseDirectory: URL

    private init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        baseDirectory = appSupport.appendingPathComponent("MeekerTutorialAnnotations", isDirectory: true)
        try? FileManager.default.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
    }

    private func folderURL(reportId: String, docKey: String) -> URL {
        let safeReport = reportId.replacingOccurrences(of: #"[^A-Za-z0-9_-]"#, with: "_", options: .regularExpression)
        let safeDoc = docKey.replacingOccurrences(of: #"[^A-Za-z0-9_-]"#, with: "_", options: .regularExpression)
        return baseDirectory
            .appendingPathComponent(safeReport, isDirectory: true)
            .appendingPathComponent(safeDoc, isDirectory: true)
    }

    private func fileURL(reportId: String, docKey: String, pageIndex: Int) -> URL {
        folderURL(reportId: reportId, docKey: docKey)
            .appendingPathComponent("page-\(pageIndex).drawing")
    }

    func loadDrawing(reportId: String, docKey: String, pageIndex: Int) -> PKDrawing {
        let url = fileURL(reportId: reportId, docKey: docKey, pageIndex: pageIndex)
        guard let data = try? Data(contentsOf: url),
              let drawing = try? PKDrawing(data: data) else {
            return PKDrawing()
        }
        return drawing
    }

    func saveDrawing(_ drawing: PKDrawing, reportId: String, docKey: String, pageIndex: Int) {
        let folder = folderURL(reportId: reportId, docKey: docKey)
        let url = fileURL(reportId: reportId, docKey: docKey, pageIndex: pageIndex)
        if drawing.strokes.isEmpty {
            try? FileManager.default.removeItem(at: url)
            return
        }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? drawing.dataRepresentation().write(to: url, options: .atomic)
    }

    func hasAnnotations(reportId: String, docKey: String) -> Bool {
        let folder = folderURL(reportId: reportId, docKey: docKey)
        guard let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else {
            return false
        }
        return files.contains { $0.pathExtension == "drawing" }
    }

    func clearAllAnnotations(reportId: String, docKey: String) {
        let folder = folderURL(reportId: reportId, docKey: docKey)
        try? FileManager.default.removeItem(at: folder)
    }

    /// Bakes saved PencilKit drawings seamlessly onto vector PDF pages for Printing, Sharing, or Google Drive export.
    /// Returns nil when no ink strokes exist so the untouched original XeLaTeX PDF can be exported directly.
    func flattenedAnnotatedPDFURL(
        sourcePDFURL: URL,
        reportId: String,
        docKey: String
    ) -> URL? {
        guard hasAnnotations(reportId: reportId, docKey: docKey),
              let doc = PDFDocument(url: sourcePDFURL),
              doc.pageCount > 0 else {
            return nil
        }

        var drawingsByPage: [Int: PKDrawing] = [:]
        for idx in 0..<doc.pageCount {
            let d = loadDrawing(reportId: reportId, docKey: docKey, pageIndex: idx)
            if !d.strokes.isEmpty {
                drawingsByPage[idx] = d
            }
        }
        guard !drawingsByPage.isEmpty else { return nil }

        let safeDoc = docKey.replacingOccurrences(of: #"[^A-Za-z0-9_-]"#, with: "_", options: .regularExpression)
        let outURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("meeker-annotated-\(safeDoc)-\(UUID().uuidString.prefix(6)).pdf")

        let firstBounds = doc.page(at: 0)?.bounds(for: .mediaBox) ?? CGRect(x: 0, y: 0, width: 612, height: 792)
        let renderer = UIGraphicsPDFRenderer(bounds: firstBounds)
        do {
            try renderer.writePDF(to: outURL) { ctx in
                for idx in 0..<doc.pageCount {
                    guard let page = doc.page(at: idx) else { continue }
                    let pageBounds = page.bounds(for: .mediaBox)
                    ctx.beginPage(withBounds: pageBounds, pageInfo: [:])
                    let cg = ctx.cgContext

                    // Render crisp vector PDF page right-side-up in UIKit context
                    cg.saveGState()
                    cg.setFillColor(UIColor.white.cgColor)
                    cg.fill(pageBounds)
                    cg.translateBy(x: 0, y: pageBounds.height)
                    cg.scaleBy(x: 1, y: -1)
                    page.draw(with: .mediaBox, to: cg)
                    cg.restoreGState()

                    // Composite saved Apple Pencil ink on top in UIKit top-left coordinates
                    if let drawing = drawingsByPage[idx] {
                        let inkImage = drawing.image(from: CGRect(origin: .zero, size: pageBounds.size), scale: 2.0)
                        inkImage.draw(in: CGRect(origin: .zero, size: pageBounds.size))
                    }
                }
            }
            return outURL
        } catch {
            return nil
        }
    }

    /// Composites a single PDF/Worksheet page together with its saved PencilKit strokes into a crisp JPEG
    /// ready for one-tap "Check My Ink" AI Step Coach diagnosis against SymPy ground truth.
    func annotatedPageJPEG(
        sourcePDFURL: URL,
        reportId: String,
        docKey: String,
        pageIndex: Int
    ) -> Data? {
        guard let doc = PDFDocument(url: sourcePDFURL),
              pageIndex >= 0, pageIndex < doc.pageCount,
              let page = doc.page(at: pageIndex) else {
            return nil
        }
        let pageBounds = page.bounds(for: .mediaBox)
        let maxDim: CGFloat = 1600
        let scale = min(2.0, maxDim / max(pageBounds.width, pageBounds.height, 1))
        let targetSize = CGSize(
            width: max(1, floor(pageBounds.width * scale)),
            height: max(1, floor(pageBounds.height * scale))
        )
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let rendered = UIGraphicsImageRenderer(size: targetSize, format: format).image { ctx in
            let cg = ctx.cgContext
            cg.setFillColor(UIColor.white.cgColor)
            cg.fill(CGRect(origin: .zero, size: targetSize))

            cg.saveGState()
            cg.translateBy(x: 0, y: targetSize.height)
            cg.scaleBy(x: scale, y: -scale)
            page.draw(with: .mediaBox, to: cg)
            cg.restoreGState()

            let drawing = loadDrawing(reportId: reportId, docKey: docKey, pageIndex: pageIndex)
            if !drawing.strokes.isEmpty {
                let inkImage = drawing.image(from: CGRect(origin: .zero, size: pageBounds.size), scale: scale)
                inkImage.draw(in: CGRect(origin: .zero, size: targetSize))
            }
        }
        return rendered.jpegData(compressionQuality: 0.82)
    }
}

// MARK: - Problem Navigator & Session Mastery Sheet (Features #2, #3 & #5 Launchpad)

struct TutorialProblemNavigatorSheet: View {
    @Environment(\.dismiss) private var dismiss

    let outline: TutorialGuideOutline?
    let isLoading: Bool
    let errorMessage: String?
    let onReload: () -> Void
    let onJumpToProblem: (TutorialGuideProblemOutline) -> Void
    let onUpdateStatus: (TutorialGuideProblemOutline, TutorialProblemMasteryStatus, String?) -> Void
    let onOpenCoach: (TutorialGuideProblemOutline) -> Void
    let onOpenPracticeGenerator: ([String]) -> Void
    var onOpenWeakSpotDrill: (() -> Void)? = nil
    var onOpenLiveTutor: ((TutorialGuideProblemOutline) -> Void)? = nil

    private enum FilterScope: String, CaseIterable, Identifiable {
        case all = "All"
        case weakSpots = "Weak Spots"
        case mastered = "Got It"
        var id: String { rawValue }
    }

    @State private var filter: FilterScope = .all
    @State private var noteTarget: TutorialGuideProblemOutline?
    @State private var draftNote: String = ""

    private var problems: [TutorialGuideProblemOutline] {
        outline?.problems ?? []
    }

    private var weakSpotIds: [String] {
        problems.filter { $0.status.needsPractice }.map(\.id)
    }

    private var filteredProblems: [TutorialGuideProblemOutline] {
        switch filter {
        case .all: return problems
        case .weakSpots: return problems.filter { $0.status.needsPractice }
        case .mastered: return problems.filter { $0.status == .mastered }
        }
    }

    private func color(for status: TutorialProblemMasteryStatus) -> Color {
        switch status {
        case .unreviewed: return .secondary
        case .mastered: return .green
        case .revisit: return .orange
        case .stuck: return .red
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if isLoading && outline == nil {
                    ProgressView("Loading problem outline…")
                        .tint(TutorialStudioPalette.teal)
                } else if let errorMessage, outline == nil {
                    VStack(spacing: 12) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.largeTitle)
                            .foregroundStyle(MeekerTheme.amber)
                        Text(errorMessage)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 24)
                        Button("Try Again", action: onReload)
                            .buttonStyle(.borderedProminent)
                            .tint(TutorialStudioPalette.teal)
                    }
                } else {
                    VStack(spacing: 0) {
                        if let summary = outline?.summary, summary.total > 0 {
                            masteryHeader(summary: summary)
                            Divider()
                        }

                        List {
                            if filteredProblems.isEmpty {
                                ContentUnavailableView(
                                    filter == .weakSpots ? "No weak spots flagged" : "No matching problems",
                                    systemImage: filter == .weakSpots ? "checkmark.seal.fill" : "list.bullet.rectangle",
                                    description: Text(filter == .weakSpots
                                        ? "Mark any tricky problem Revisit or Stuck to build a targeted practice set."
                                        : "Switch filters above to view all problems.")
                                )
                                .listRowBackground(Color.clear)
                            } else {
                                ForEach(filteredProblems) { prob in
                                    problemRow(prob)
                                }
                            }
                        }
                        .listStyle(.insetGrouped)

                        if !problems.isEmpty {
                            Divider()
                            bottomPracticeBar
                        }
                    }
                }
            }
            .navigationTitle("Problems & Mastery")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .alert(
                "Tutor Note — \(noteTarget?.numberLabel ?? "")",
                isPresented: Binding(
                    get: { noteTarget != nil },
                    set: { if !$0 { noteTarget = nil } }
                )
            ) {
                TextField("e.g. Watch negative sign when distributing", text: $draftNote)
                Button("Save") {
                    if let target = noteTarget {
                        let status = target.status == .unreviewed ? .revisit : target.status
                        onUpdateStatus(target, status, draftNote)
                    }
                    noteTarget = nil
                }
                Button("Cancel", role: .cancel) { noteTarget = nil }
            } message: {
                Text("Saved notes sync across your devices and appear next to this problem.")
            }
        }
    }

    private func masteryHeader(summary: TutorialGuideProgressSummary) -> some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                summaryChip(label: "Got It", count: summary.mastered, color: .green)
                summaryChip(label: "Revisit", count: summary.revisit, color: .orange)
                summaryChip(label: "Stuck", count: summary.stuck, color: .red)
                Spacer()
                Text("\(summary.mastered)/\(summary.total)")
                    .font(.caption.monospacedDigit().bold())
                    .foregroundStyle(TutorialStudioPalette.teal)
            }
            Picker("Filter", selection: $filter) {
                ForEach(FilterScope.allCases) { item in
                    let badge: String = {
                        switch item {
                        case .all: return "\(problems.count)"
                        case .weakSpots: return "\(weakSpotIds.count)"
                        case .mastered: return "\(summary.mastered)"
                        }
                    }()
                    Text("\(item.rawValue) (\(badge))").tag(item)
                }
            }
            .pickerStyle(.segmented)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(MeekerTheme.cardBackground)
    }

    private func summaryChip(label: String, count: Int, color: Color) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text("\(count) \(label)")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
        }
    }

    private func problemRow(_ prob: TutorialGuideProblemOutline) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                Button {
                    MeekerHaptics.lightTap()
                    onJumpToProblem(prob)
                    dismiss()
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(prob.numberLabel)
                                .font(.caption.weight(.heavy))
                                .foregroundStyle(TutorialStudioPalette.teal)
                            Text("· \(prob.topicTag)")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Text(prob.shortTitle)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .multilineTextAlignment(.leading)
                        if let note = prob.note, !note.isEmpty {
                            Text(note)
                                .font(.caption)
                                .foregroundStyle(.orange)
                                .lineLimit(2)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if let onOpenLiveTutor {
                    Button {
                        MeekerHaptics.lightTap()
                        dismiss()
                        onOpenLiveTutor(prob)
                    } label: {
                        Image(systemName: "video.bubble.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(width: 34, height: 34)
                            .background(TutorialStudioPalette.teal, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Start Live Camera Tutor for \(prob.numberLabel)")
                }

                Button {
                    MeekerHaptics.lightTap()
                    dismiss()
                    onOpenCoach(prob)
                } label: {
                    Image(systemName: "sparkles")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(TutorialStudioPalette.teal)
                        .frame(width: 34, height: 34)
                        .background(TutorialStudioPalette.teal.opacity(0.12), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Coach or check work for \(prob.numberLabel)")
            }

            HStack(spacing: 6) {
                ForEach([TutorialProblemMasteryStatus.mastered, .revisit, .stuck], id: \.self) { st in
                    let isSelected = prob.status == st
                    let tint = color(for: st)
                    Button {
                        MeekerHaptics.lightTap()
                        let next: TutorialProblemMasteryStatus = isSelected ? .unreviewed : st
                        onUpdateStatus(prob, next, prob.note)
                    } label: {
                        Label(st.label, systemImage: st.iconName)
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(isSelected ? tint : tint.opacity(0.1), in: Capsule())
                            .foregroundStyle(isSelected ? .white : tint)
                    }
                    .buttonStyle(.plain)
                }

                Spacer(minLength: 4)

                Button {
                    draftNote = prob.note ?? ""
                    noteTarget = prob
                } label: {
                    Label(prob.note?.isEmpty == false ? "Edit Note" : "Note", systemImage: "note.text")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 4)
    }

    private var bottomPracticeBar: some View {
        let poolCount = max(
            weakSpotIds.count,
            max(outline?.weakSpotPool?.projectWeakCount ?? 0, outline?.weakSpotPool?.subjectWeakCount ?? 0)
        )
        return HStack(spacing: 8) {
            if let onOpenWeakSpotDrill, poolCount > 0 {
                Button {
                    MeekerHaptics.lightTap()
                    dismiss()
                    onOpenWeakSpotDrill()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "flame.fill")
                        Text("Drill Weak Spots (\(poolCount))")
                            .font(.caption.weight(.bold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .background(Color.orange, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
            }

            Button {
                MeekerHaptics.lightTap()
                dismiss()
                onOpenPracticeGenerator(weakSpotIds)
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "doc.on.doc.fill")
                    Text(weakSpotIds.isEmpty
                         ? "Practice Exam Twin"
                         : "Practice Twin (\(weakSpotIds.count))")
                        .font(.caption.weight(.bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 11)
                .background(TutorialStudioPalette.teal, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(MeekerTheme.cardBackground)
    }
}

// MARK: - Practice Twin Generator Sheet (Feature #3)

struct TutorialPracticeGeneratorSheet: View {
    @Environment(\.dismiss) private var dismiss

    let outline: TutorialGuideOutline?
    let defaultLearnerName: String?
    let defaultCoachingMode: TutorialCoachingMode
    let initialSelectedProblemIds: [String]
    let onLaunch: ([String]?, TutorialPracticeDifficulty, String?, TutorialCoachingMode) async -> Void

    private enum ScopeChoice: String, CaseIterable, Identifiable {
        case weakSpots
        case fullExam
        var id: String { rawValue }
    }

    @State private var scope: ScopeChoice
    @State private var selectedIds: Set<String>
    @State private var difficulty: TutorialPracticeDifficulty = .same
    @State private var learnerName: String
    @State private var coachingMode: TutorialCoachingMode
    @State private var isLaunching = false

    init(
        outline: TutorialGuideOutline?,
        defaultLearnerName: String?,
        defaultCoachingMode: TutorialCoachingMode,
        initialSelectedProblemIds: [String],
        onLaunch: @escaping ([String]?, TutorialPracticeDifficulty, String?, TutorialCoachingMode) async -> Void
    ) {
        self.outline = outline
        self.defaultLearnerName = defaultLearnerName
        self.defaultCoachingMode = defaultCoachingMode
        self.initialSelectedProblemIds = initialSelectedProblemIds
        self.onLaunch = onLaunch
        _scope = State(initialValue: initialSelectedProblemIds.isEmpty ? .fullExam : .weakSpots)
        _selectedIds = State(initialValue: Set(initialSelectedProblemIds))
        _learnerName = State(initialValue: defaultLearnerName ?? "")
        _coachingMode = State(initialValue: defaultCoachingMode)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Practice Scope") {
                    Picker("Problems to Clone", selection: $scope) {
                        Text("Selected / Weak Spots (\(selectedIds.count))").tag(ScopeChoice.weakSpots)
                        Text("Full Exam Twin (\(outline?.problems.count ?? 0))").tag(ScopeChoice.fullExam)
                    }
                    .pickerStyle(.inline)

                    if scope == .weakSpots, let problems = outline?.problems, !problems.isEmpty {
                        ForEach(problems) { prob in
                            Button {
                                if selectedIds.contains(prob.id) {
                                    selectedIds.remove(prob.id)
                                } else {
                                    selectedIds.insert(prob.id)
                                }
                            } label: {
                                HStack {
                                    Image(systemName: selectedIds.contains(prob.id) ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(selectedIds.contains(prob.id) ? TutorialStudioPalette.teal : .secondary)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("\(prob.numberLabel): \(prob.shortTitle)")
                                            .font(.subheadline)
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        Text(prob.topicTag)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if prob.status.needsPractice {
                                        Text(prob.status.label)
                                            .font(.caption2.bold())
                                            .padding(.horizontal, 7)
                                            .padding(.vertical, 2)
                                            .background((prob.status == .stuck ? Color.red : Color.orange).opacity(0.15), in: Capsule())
                                            .foregroundStyle(prob.status == .stuck ? .red : .orange)
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                Section("Difficulty") {
                    Picker("Calibration", selection: $difficulty) {
                        ForEach(TutorialPracticeDifficulty.allCases) { d in
                            Text(d.label).tag(d)
                        }
                    }
                    .pickerStyle(.segmented)
                    Text(difficulty.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section("Output Options") {
                    TextField("Student Name (Optional)", text: $learnerName)
                        .textInputAutocapitalization(.words)
                    Picker("Guide Mode", selection: $coachingMode) {
                        ForEach(TutorialCoachingMode.allCases) { item in
                            Text(item.displayName).tag(item)
                        }
                    }
                }

                Section {
                    Button {
                        Task {
                            isLaunching = true
                            let ids: [String]? = (scope == .weakSpots && !selectedIds.isEmpty)
                                ? Array(selectedIds)
                                : nil
                            let cleanName = learnerName.trimmingCharacters(in: .whitespacesAndNewlines)
                            await onLaunch(ids, difficulty, cleanName.isEmpty ? nil : cleanName, coachingMode)
                            isLaunching = false
                            dismiss()
                        }
                    } label: {
                        HStack {
                            Spacer()
                            if isLaunching {
                                ProgressView()
                            } else {
                                Label("Build Verified Practice Set + Worksheet", systemImage: "sparkles")
                                    .font(.headline)
                            }
                            Spacer()
                        }
                    }
                    .disabled(isLaunching || (scope == .weakSpots && selectedIds.isEmpty))
                    .tint(TutorialStudioPalette.teal)
                } footer: {
                    Text("Generates fresh isomorphic problems verified with Python/SymPy, plus both a worked Solution Key PDF and a clean Student Practice Worksheet PDF.")
                }
            }
            .navigationTitle("Practice Twin Generator")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(isLaunching)
                }
            }
        }
    }
}

// MARK: - Live Step Coach & Scratch-Work Photo Diagnosis Sheet (Feature #5)

struct TutorialCoachSheet: View {
    @Environment(\.dismiss) private var dismiss

    let reportId: String
    let variantId: String
    let outline: TutorialGuideOutline?
    let initialProblemId: String?
    let initialImageData: Data?
    let onCoach: (String, Int?, TutorialCoachMode, String?, Data?, String?) async throws -> TutorialCoachResult
    let onOpenLiveTutor: ((TutorialGuideProblemOutline?) -> Void)?

    @State private var selectedProblemId: String
    @State private var selectedStepNumber: Int?
    @State private var mode: TutorialCoachMode
    @State private var question: String = ""
    @State private var photoItem: PhotosPickerItem?
    @State private var scratchImageData: Data?
    @State private var scratchPreview: UIImage?
    @State private var showCamera = false
    @State private var isRunning = false
    @State private var result: TutorialCoachResult?
    @State private var errorMessage: String?

    init(
        reportId: String,
        variantId: String,
        outline: TutorialGuideOutline?,
        initialProblemId: String?,
        initialImageData: Data? = nil,
        onCoach: @escaping (String, Int?, TutorialCoachMode, String?, Data?, String?) async throws -> TutorialCoachResult,
        onOpenLiveTutor: ((TutorialGuideProblemOutline?) -> Void)? = nil
    ) {
        self.reportId = reportId
        self.variantId = variantId
        self.outline = outline
        self.initialProblemId = initialProblemId
        self.initialImageData = initialImageData
        self.onCoach = onCoach
        self.onOpenLiveTutor = onOpenLiveTutor
        let fallbackId = initialProblemId ?? outline?.problems.first?.id ?? "p1"
        _selectedProblemId = State(initialValue: fallbackId)
        _mode = State(initialValue: initialImageData != nil ? .checkWork : .deeper)
        _scratchImageData = State(initialValue: initialImageData)
        _scratchPreview = State(initialValue: initialImageData.flatMap(UIImage.init(data:)))
    }

    private var selectedProblem: TutorialGuideProblemOutline? {
        outline?.problems.first(where: { $0.id == selectedProblemId }) ?? outline?.problems.first
    }

    private func verdictStyle(_ verdict: String) -> (String, Color, String) {
        switch verdict {
        case "correct": return ("Work Looks Solid!", .green, "checkmark.seal.fill")
        case "almost": return ("Almost There", .orange, "sparkles")
        case "sign_or_arithmetic": return ("Sign / Arithmetic Slip", .orange, "plusminus.circle.fill")
        case "conceptual_gap": return ("Concept Check", .red, "lightbulb.max.fill")
        default: return ("Step Coaching", TutorialStudioPalette.teal, "graduationcap.fill")
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let problems = outline?.problems, !problems.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Problem & Step")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.secondary)

                            Picker("Problem", selection: $selectedProblemId) {
                                ForEach(problems) { p in
                                    Text("\(p.numberLabel): \(p.shortTitle)").tag(p.id)
                                }
                            }
                            .pickerStyle(.menu)
                            .tint(TutorialStudioPalette.teal)
                            .onChange(of: selectedProblemId) { _, _ in
                                selectedStepNumber = nil
                            }

                            if let steps = selectedProblem?.steps, !steps.isEmpty {
                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(spacing: 6) {
                                        stepChip(label: "Whole Problem", stepNumber: nil)
                                        ForEach(steps) { st in
                                            stepChip(label: "Step \(st.stepNumber)", stepNumber: st.stepNumber)
                                        }
                                    }
                                }
                            }
                        }
                        .padding(13)
                        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        Text("Coaching Mode")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.secondary)

                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                            ForEach(TutorialCoachMode.allCases) { item in
                                let active = mode == item
                                Button {
                                    MeekerHaptics.lightTap()
                                    mode = item
                                } label: {
                                    Label(item.label, systemImage: item.iconName)
                                        .font(.caption.weight(.semibold))
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 9)
                                        .background(active ? TutorialStudioPalette.teal : MeekerTheme.groupedBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                        .foregroundStyle(active ? .white : .primary)
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        // Scratch-work photo attachment
                        HStack(spacing: 10) {
                            #if !targetEnvironment(macCatalyst)
                            if UIImagePickerController.isSourceTypeAvailable(.camera) {
                                Button {
                                    mode = .checkWork
                                    showCamera = true
                                } label: {
                                    Label("Snap Scratch Work", systemImage: "camera.fill")
                                        .font(.caption.weight(.semibold))
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 8)
                                        .background(TutorialStudioPalette.teal.opacity(0.13), in: Capsule())
                                        .foregroundStyle(TutorialStudioPalette.teal)
                                }
                                .buttonStyle(.plain)
                            }
                            #endif

                            let pickPhotoTitle = scratchImageData == nil ? "Pick Work Photo" : "Change Photo"
                            PhotosPicker(selection: $photoItem, matching: .images) {
                                Label(pickPhotoTitle, systemImage: "photo.on.rectangle")
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 8)
                                    .background(MeekerTheme.groupedBackground, in: Capsule())
                                    .foregroundStyle(.primary)
                            }

                            if scratchPreview != nil {
                                Button(role: .destructive) {
                                    scratchImageData = nil
                                    scratchPreview = nil
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        if let scratchPreview {
                            Image(uiImage: scratchPreview)
                                .resizable()
                                .scaledToFit()
                                .frame(maxHeight: 160)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }

                        TextField("Optional question (e.g. Why did we flip the inequality sign?)", text: $question, axis: .vertical)
                            .lineLimit(2...4)
                            .font(.subheadline)
                            .padding(10)
                            .background(MeekerTheme.groupedBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                        Button {
                            Task { await runCoach() }
                        } label: {
                            HStack {
                                Spacer()
                                if isRunning {
                                    ProgressView().tint(.white)
                                    Text(scratchImageData != nil ? "Inspecting scratch work…" : "Preparing explanation…")
                                        .font(.subheadline.weight(.semibold))
                                } else {
                                    Label(
                                        scratchImageData != nil ? "Check Student's Work" : "Ask Tutor Coach",
                                        systemImage: "sparkles"
                                    )
                                    .font(.subheadline.weight(.semibold))
                                }
                                Spacer()
                            }
                            .padding(.vertical, 11)
                            .background(TutorialStudioPalette.teal, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .foregroundStyle(.white)
                        }
                        .buttonStyle(.plain)
                        .disabled(isRunning)
                    }
                    .padding(13)
                    .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

                    if let errorMessage {
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .padding(.horizontal, 4)
                    }

                    if let result {
                        let style = verdictStyle(result.verdict)
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(spacing: 8) {
                                Label(style.0, systemImage: style.2)
                                    .font(.caption.weight(.bold))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4)
                                    .background(style.1.opacity(0.14), in: Capsule())
                                    .foregroundStyle(style.1)
                                Spacer()
                                Text(result.numberLabel)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                            }
                            Text(result.headline)
                                .font(.headline)
                                .foregroundStyle(.primary)

                            TutorialInlineMathHTMLView(html: result.renderedHtml)
                                .frame(minHeight: 300)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                            if let onOpenLiveTutor {
                                Button {
                                    MeekerHaptics.lightTap()
                                    let prob = selectedProblem
                                    dismiss()
                                    onOpenLiveTutor(prob)
                                } label: {
                                    Label("Continue in Live Socratic Tutor", systemImage: "video.bubble.fill")
                                        .font(.caption.weight(.bold))
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 9)
                                        .background(TutorialStudioPalette.teal.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                        .foregroundStyle(TutorialStudioPalette.teal)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(13)
                        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                }
                .padding(14)
            }
            .background(MeekerTheme.groupedBackground)
            .navigationTitle("Live Tutor Coach")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .onChange(of: photoItem) { _, item in
                guard let item else { return }
                Task {
                    if let raw = try? await item.loadTransferable(type: Data.self),
                       let img = UIImage(data: raw),
                       let jpeg = Self.compressScratchPhoto(img) {
                        scratchImageData = jpeg
                        scratchPreview = UIImage(data: jpeg)
                        mode = .checkWork
                    }
                }
            }
            #if !targetEnvironment(macCatalyst)
            .fullScreenCover(isPresented: $showCamera) {
                TutorialCameraPicker { image in
                    showCamera = false
                    if let image, let jpeg = Self.compressScratchPhoto(image) {
                        scratchImageData = jpeg
                        scratchPreview = UIImage(data: jpeg)
                        mode = .checkWork
                    }
                }
                .ignoresSafeArea()
            }
            #endif
        }
    }

    private func stepChip(label: String, stepNumber: Int?) -> some View {
        let active = selectedStepNumber == stepNumber
        return Button {
            selectedStepNumber = stepNumber
        } label: {
            Text(label)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(active ? TutorialStudioPalette.teal : MeekerTheme.groupedBackground, in: Capsule())
                .foregroundStyle(active ? .white : .primary)
        }
        .buttonStyle(.plain)
    }

    private func runCoach() async {
        isRunning = true
        errorMessage = nil
        defer { isRunning = false }
        do {
            let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
            let res = try await onCoach(
                selectedProblemId,
                selectedStepNumber,
                scratchImageData != nil ? .checkWork : mode,
                trimmed.isEmpty ? nil : trimmed,
                scratchImageData,
                scratchImageData != nil ? "image/jpeg" : nil
            )
            result = res
            MeekerHaptics.actionApproved()
        } catch {
            errorMessage = error.localizedDescription
            MeekerHaptics.warning()
        }
    }

    private static func compressScratchPhoto(_ image: UIImage) -> Data? {
        let maxDim: CGFloat = 1800
        let size = image.size
        let scale = min(1.0, maxDim / max(size.width, size.height, 1))
        let target = CGSize(width: max(1, floor(size.width * scale)), height: max(1, floor(size.height * scale)))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let resized = UIGraphicsImageRenderer(size: target, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
        return resized.jpegData(compressionQuality: 0.78)
    }
}

@MainActor
private enum TutorialCoachWebKitPool {
    static let nonPersistentStore: WKWebsiteDataStore = .nonPersistent()
    static let localBaseURL = URL(string: "https://tutorial-coach.meeker.invalid/")!
}

private struct TutorialInlineMathHTMLView: UIViewRepresentable {
    let html: String

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        var lastLoadedHTML: String?

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction
        ) async -> WKNavigationActionPolicy {
            guard navigationAction.navigationType == .other,
                  navigationAction.targetFrame?.isMainFrame ?? true else {
                return .cancel
            }
            guard let url = navigationAction.request.url else {
                return .allow
            }
            let allowed = url.absoluteString.lowercased() == "about:blank" || url == TutorialCoachWebKitPool.localBaseURL
            return allowed ? .allow : .cancel
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            if let html = lastLoadedHTML {
                webView.loadHTMLString(html, baseURL: TutorialCoachWebKitPool.localBaseURL)
            }
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = TutorialCoachWebKitPool.nonPersistentStore
        cfg.defaultWebpagePreferences.allowsContentJavaScript = false
        let view = WKWebView(frame: .zero, configuration: cfg)
        view.navigationDelegate = context.coordinator
        view.isOpaque = false
        view.backgroundColor = .clear
        view.scrollView.backgroundColor = .clear
        loadIfNeeded(into: view, coordinator: context.coordinator)
        return view
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        loadIfNeeded(into: uiView, coordinator: context.coordinator)
    }

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        uiView.navigationDelegate = nil
        uiView.stopLoading()
    }

    private func loadIfNeeded(into webView: WKWebView, coordinator: Coordinator) {
        guard coordinator.lastLoadedHTML != html else { return }
        coordinator.lastLoadedHTML = html
        webView.loadHTMLString(html, baseURL: TutorialCoachWebKitPool.localBaseURL)
    }
}

#if !targetEnvironment(macCatalyst)
private struct TutorialCameraPicker: UIViewControllerRepresentable {
    let onFinish: (UIImage?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onFinish: onFinish) }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    final class Coordinator: NSObject, UINavigationControllerDelegate, UIImagePickerControllerDelegate {
        let onFinish: (UIImage?) -> Void
        init(onFinish: @escaping (UIImage?) -> Void) { self.onFinish = onFinish }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            onFinish(nil)
        }

        func imagePickerController(
            _ picker: UIImagePickerController,
            didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
        ) {
            let img = (info[.editedImage] ?? info[.originalImage]) as? UIImage
            onFinish(img)
        }
    }
}
#endif

// MARK: - 1-Tap "Scan Assignment -> Tutorial" Fast Path (Feature #6)

struct TutorialQuickScanSheet: View {
    @Environment(\.dismiss) private var dismiss

    let model: MeekerAppModel
    let onCreated: (ActionItem) -> Void

    @State private var scannedImages: [UIImage] = []
    @State private var pickedPDFData: Data?
    @State private var pickedPDFName: String?
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var showScanner = false
    @State private var showFileImporter = false
    @State private var hasAutoLaunchedScanner = false

    @State private var titleText: String = ""
    @State private var learnerName: String = ""
    @State private var subject: TutorialSubject = .auto
    @State private var coachingMode: TutorialCoachingMode = .tutor
    @State private var instructions: String = ""
    @State private var isSubmitting = false
    @State private var isLoadingAttachment = false
    @State private var attachmentLoadGeneration = 0
    @State private var errorMessage: String?

    nonisolated private static let maxImportFileBytes: Int = 18 * 1024 * 1024
    nonisolated private static let maxScannedPages: Int = 16
    nonisolated private static let maxPagePixelDimension: CGFloat = 2200

    private enum LoadedAttachment: Sendable {
        case pdf(data: Data, name: String)
        case image(UIImage)
    }

    private enum AttachmentLoadError: LocalizedError, Sendable {
        case fileTooLarge(limitMB: Int)
        case emptyFile
        case invalidPDF
        case unreadableImage
        case readFailed(String)

        var errorDescription: String? {
            switch self {
            case .fileTooLarge(let limitMB):
                return "Selected file exceeds the \(limitMB) MB limit. Choose a smaller PDF or compressed image."
            case .emptyFile:
                return "Selected file is empty."
            case .invalidPDF:
                return "Selected PDF appears invalid or corrupted."
            case .unreadableImage:
                return "Could not decode the selected image."
            case .readFailed(let message):
                return "Could not read selected file: \(message)"
            }
        }
    }

    private var hasAttachment: Bool {
        !scannedImages.isEmpty || pickedPDFData != nil
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Assignment Pages") {
                    #if canImport(VisionKit) && !targetEnvironment(macCatalyst)
                    if VNDocumentCameraViewController.isSupported {
                        Button {
                            showScanner = true
                        } label: {
                            Label(
                                scannedImages.isEmpty ? "Scan Assignment Pages (Auto-Deskew)" : "Scan More Pages",
                                systemImage: "doc.viewfinder.fill"
                            )
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(TutorialStudioPalette.teal)
                        }
                    }
                    #endif

                    let photosButtonLabel = scannedImages.isEmpty ? "Choose Assignment Photos" : "Add More Photos"
                    PhotosPicker(selection: $photoItems, maxSelectionCount: 16, selectionBehavior: .ordered, matching: .images) {
                        Label(
                            photosButtonLabel,
                            systemImage: "photo.on.rectangle.angled"
                        )
                    }

                    Button {
                        showFileImporter = true
                    } label: {
                        Label(
                            pickedPDFName.map { "PDF: \($0)" } ?? "Import Assignment PDF",
                            systemImage: "doc.fill"
                        )
                    }

                    if isLoadingAttachment {
                        HStack(spacing: 8) {
                            ProgressView()
                                .controlSize(.small)
                            Text("Preparing assignment attachment…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    if !scannedImages.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 10) {
                                ForEach(Array(scannedImages.enumerated()), id: \.offset) { idx, img in
                                    ZStack(alignment: .topTrailing) {
                                        Image(uiImage: img)
                                            .resizable()
                                            .scaledToFill()
                                            .frame(width: 78, height: 102)
                                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                    .stroke(TutorialStudioPalette.teal.opacity(0.35), lineWidth: 1)
                                            )
                                            .allowsHitTesting(false)
                                            .accessibilityHidden(true)
                                        Button {
                                            guard scannedImages.indices.contains(idx) else { return }
                                            scannedImages.remove(at: idx)
                                        } label: {
                                            Image(systemName: "xmark.circle.fill")
                                                .font(.caption)
                                                .foregroundStyle(.white, .black.opacity(0.75))
                                                .frame(width: 44, height: 44, alignment: .topTrailing)
                                                .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                        .accessibilityLabel("Remove page \(idx + 1)")
                                        .offset(x: 6, y: -6)
                                    }
                                    .padding(.top, 8)
                                    .padding(.trailing, 8)
                                }
                            }
                        }
                        Text("\(scannedImages.count) \(scannedImages.count == 1 ? "page" : "pages") ready — will be combined into a crisp multi-page PDF.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Section("Tutorial Setup") {
                    TextField("Assignment Title (Optional — auto-detected)", text: $titleText)
                    TextField("Student Name (e.g. Alexander)", text: $learnerName)
                        .textInputAutocapitalization(.words)
                    Picker("Coaching Mode", selection: $coachingMode) {
                        ForEach(TutorialCoachingMode.allCases) { item in
                            Text(item.displayName).tag(item)
                        }
                    }
                    Picker("Subject", selection: $subject) {
                        ForEach(TutorialSubject.allCases) { item in
                            Text(item.shortName).tag(item)
                        }
                    }
                    TextField("Optional focus (e.g. Show every factoring step & trig graphs)", text: $instructions, axis: .vertical)
                        .lineLimit(2...4)
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }

                Section {
                    Button {
                        Task { await submitQuickTutorial() }
                    } label: {
                        HStack {
                            Spacer()
                            if isSubmitting {
                                ProgressView()
                                Text("Uploading & Launching Tutorial…")
                                    .font(.headline)
                            } else {
                                Label("Build Tutorial + Student Worksheet", systemImage: "graduationcap.fill")
                                    .font(.headline)
                            }
                            Spacer()
                        }
                    }
                    .disabled(isSubmitting || isLoadingAttachment || !hasAttachment)
                    .tint(TutorialStudioPalette.teal)
                }
            }
            .navigationTitle("Scan to Tutorial")
            .navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled(isSubmitting)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(isSubmitting)
                }
            }
            .onAppear {
                if learnerName.isEmpty {
                    learnerName = model.preferences.defaultTutorialLearnerName ?? ""
                }
                coachingMode = model.preferences.defaultTutorialCoachingMode ?? .tutor
                #if canImport(VisionKit) && !targetEnvironment(macCatalyst)
                if !hasAutoLaunchedScanner && !hasAttachment && VNDocumentCameraViewController.isSupported {
                    hasAutoLaunchedScanner = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                        showScanner = true
                    }
                }
                #endif
            }
            .onChange(of: photoItems) { _, items in
                guard !items.isEmpty else { return }
                let picked = items
                photoItems = []
                attachmentLoadGeneration &+= 1
                let generation = attachmentLoadGeneration
                let remainingSlots = max(0, Self.maxScannedPages - scannedImages.count)
                errorMessage = nil
                isLoadingAttachment = true
                Task {
                    defer {
                        if generation == attachmentLoadGeneration {
                            isLoadingAttachment = false
                        }
                    }
                    guard remainingSlots > 0 else {
                        errorMessage = "You can attach up to \(Self.maxScannedPages) pages per assignment."
                        MeekerHaptics.warning()
                        return
                    }
                    let slice = Array(picked.prefix(remainingSlots))
                    let skippedForCap = picked.count - slice.count
                    var loaded: [UIImage] = []
                    var failedCount = 0
                    for item in slice {
                        guard !Task.isCancelled, generation == attachmentLoadGeneration else { return }
                        guard let rawData = try? await item.loadTransferable(type: Data.self),
                              !rawData.isEmpty,
                              rawData.count <= Self.maxImportFileBytes else {
                            failedCount += 1
                            continue
                        }
                        let downsampled = await Task.detached(priority: .userInitiated) {
                            Self.downsampleImage(from: rawData, maxPixelDimension: Self.maxPagePixelDimension)
                        }.value
                        if let downsampled {
                            loaded.append(downsampled)
                        } else {
                            failedCount += 1
                        }
                    }
                    guard !Task.isCancelled, generation == attachmentLoadGeneration else { return }
                    if !loaded.isEmpty {
                        scannedImages.append(contentsOf: loaded)
                        pickedPDFData = nil
                        pickedPDFName = nil
                        MeekerHaptics.lightTap()
                    }
                    if failedCount > 0 {
                        errorMessage = loaded.isEmpty
                            ? "Could not load selected photo\(picked.count == 1 ? "" : "s"). Try a smaller or standard image."
                            : "Added \(loaded.count) page\(loaded.count == 1 ? "" : "s"); \(failedCount) photo\(failedCount == 1 ? "" : "s") could not be decoded or exceeded 18 MB."
                        MeekerHaptics.warning()
                    } else if skippedForCap > 0 {
                        errorMessage = "Reached the \(Self.maxScannedPages)-page limit; \(skippedForCap) extra photo\(skippedForCap == 1 ? "" : "s") skipped."
                    }
                }
            }
            .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.pdf, .image]) { res in
                switch res {
                case .failure(let error):
                    errorMessage = "Could not open file: \(error.localizedDescription)"
                    MeekerHaptics.warning()
                case .success(let url):
                    attachmentLoadGeneration &+= 1
                    let generation = attachmentLoadGeneration
                    errorMessage = nil
                    isLoadingAttachment = true
                    Task {
                        defer {
                            if generation == attachmentLoadGeneration {
                                isLoadingAttachment = false
                            }
                        }
                        let outcome: Result<LoadedAttachment, Error> = await Task.detached(priority: .userInitiated) {
                            Result { try Self.loadImportedFile(from: url) }
                        }.value
                        guard !Task.isCancelled, generation == attachmentLoadGeneration else { return }
                        switch outcome {
                        case .failure(let error):
                            errorMessage = error.localizedDescription
                            MeekerHaptics.warning()
                        case .success(.pdf(let data, let name)):
                            pickedPDFData = data
                            pickedPDFName = name
                            scannedImages = []
                            MeekerHaptics.lightTap()
                        case .success(.image(let img)):
                            guard scannedImages.count < Self.maxScannedPages else {
                                errorMessage = "You can attach up to \(Self.maxScannedPages) pages per assignment."
                                MeekerHaptics.warning()
                                return
                            }
                            scannedImages.append(img)
                            pickedPDFData = nil
                            pickedPDFName = nil
                            MeekerHaptics.lightTap()
                        }
                    }
                }
            }
            #if canImport(VisionKit) && !targetEnvironment(macCatalyst)
            .fullScreenCover(isPresented: $showScanner) {
                QuickTutorialDocumentScanner { images in
                    showScanner = false
                    guard !images.isEmpty else { return }
                    attachmentLoadGeneration &+= 1
                    let generation = attachmentLoadGeneration
                    let remainingSlots = max(0, Self.maxScannedPages - scannedImages.count)
                    guard remainingSlots > 0 else {
                        errorMessage = "You can attach up to \(Self.maxScannedPages) pages per assignment."
                        MeekerHaptics.warning()
                        return
                    }
                    let slice = Array(images.prefix(remainingSlots))
                    errorMessage = nil
                    isLoadingAttachment = true
                    Task {
                        defer {
                            if generation == attachmentLoadGeneration {
                                isLoadingAttachment = false
                            }
                        }
                        let resized = await Task.detached(priority: .userInitiated) {
                            slice.map { Self.downsampleImage($0, maxPixelDimension: Self.maxPagePixelDimension) }
                        }.value
                        guard !Task.isCancelled, generation == attachmentLoadGeneration else { return }
                        scannedImages.append(contentsOf: resized)
                        pickedPDFData = nil
                        pickedPDFName = nil
                        MeekerHaptics.lightTap()
                    }
                }
                .ignoresSafeArea()
            }
            #endif
        }
    }

    private func submitQuickTutorial() async {
        isSubmitting = true
        errorMessage = nil
        defer { isSubmitting = false }
        do {
            let cleanTitle = titleText.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanNotes = instructions.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanLearner = learnerName.trimmingCharacters(in: .whitespacesAndNewlines)

            let payloadKind: UserSourceKind
            let fileName: String
            let mimeType: String
            let payloadData: Data

            if let pdfData = pickedPDFData {
                payloadKind = .pdf
                fileName = pickedPDFName ?? "assignment.pdf"
                mimeType = "application/pdf"
                payloadData = pdfData
            } else {
                let pages = scannedImages
                let prepared: (UserSourceKind, String, String, Data) = await Task.detached(priority: .userInitiated) {
                    if pages.count == 1, let singleJpeg = Self.compressPageImage(pages[0]) {
                        return (.image, "assignment-page-1.jpg", "image/jpeg", singleJpeg)
                    }
                    return (.pdf, "scanned-assignment.pdf", "application/pdf", Self.assembleMultiPagePDF(from: pages))
                }.value
                payloadKind = prepared.0
                fileName = prepared.1
                mimeType = prepared.2
                payloadData = prepared.3
            }

            let created = try await model.quickScanAssignmentToTutorial(
                kind: payloadKind,
                fileName: fileName,
                mimeType: mimeType,
                data: payloadData,
                title: cleanTitle.isEmpty ? nil : cleanTitle,
                instructions: cleanNotes.isEmpty ? nil : cleanNotes,
                learnerName: cleanLearner.isEmpty ? nil : cleanLearner,
                subject: subject,
                coachingMode: coachingMode
            )
            onCreated(created)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
            MeekerHaptics.warning()
        }
    }

    nonisolated private static func loadImportedFile(from url: URL) throws -> LoadedAttachment {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentTypeKey])
        if let fileSize = values?.fileSize, fileSize > maxImportFileBytes {
            throw AttachmentLoadError.fileTooLarge(limitMB: maxImportFileBytes / (1024 * 1024))
        }

        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw AttachmentLoadError.readFailed(error.localizedDescription)
        }

        guard !data.isEmpty else {
            throw AttachmentLoadError.emptyFile
        }
        if data.count > maxImportFileBytes {
            throw AttachmentLoadError.fileTooLarge(limitMB: maxImportFileBytes / (1024 * 1024))
        }

        let isPDF = values?.contentType?.conforms(to: .pdf) == true
            || url.pathExtension.lowercased() == "pdf"
        if isPDF {
            guard data.count >= 5, data.prefix(5) == Data("%PDF-".utf8) else {
                throw AttachmentLoadError.invalidPDF
            }
            return .pdf(data: data, name: url.lastPathComponent)
        }

        guard let downsampled = downsampleImage(from: data, maxPixelDimension: maxPagePixelDimension) else {
            throw AttachmentLoadError.unreadableImage
        }
        return .image(downsampled)
    }

    nonisolated private static func downsampleImage(from data: Data, maxPixelDimension: CGFloat) -> UIImage? {
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
            return nil
        }
        let thumbnailOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, Int(maxPixelDimension)),
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions as CFDictionary) else {
            return nil
        }
        return UIImage(cgImage: cgImage)
    }

    nonisolated private static func downsampleImage(_ image: UIImage, maxPixelDimension: CGFloat) -> UIImage {
        let pixelWidth = image.size.width * image.scale
        let pixelHeight = image.size.height * image.scale
        let longestSide = max(pixelWidth, pixelHeight, 1)
        guard longestSide > maxPixelDimension else { return image }
        let scale = maxPixelDimension / longestSide
        let target = CGSize(
            width: max(1, floor(pixelWidth * scale)),
            height: max(1, floor(pixelHeight * scale))
        )
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1
        return UIGraphicsImageRenderer(size: target, format: fmt).image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
    }

    nonisolated private static func compressPageImage(_ image: UIImage) -> Data? {
        let maxDim: CGFloat = maxPagePixelDimension
        let scale = min(1.0, maxDim / max(image.size.width, image.size.height, 1))
        let target = CGSize(width: max(1, floor(image.size.width * scale)), height: max(1, floor(image.size.height * scale)))
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1
        let resized = UIGraphicsImageRenderer(size: target, format: fmt).image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
        return resized.jpegData(compressionQuality: 0.80)
    }

    nonisolated private static func assembleMultiPagePDF(from images: [UIImage]) -> Data {
        let letterBounds = CGRect(x: 0, y: 0, width: 612, height: 792)
        let renderer = UIGraphicsPDFRenderer(bounds: letterBounds)
        return renderer.pdfData { ctx in
            for image in images {
                let isLandscape = image.size.width > image.size.height * 1.1
                let pageRect = isLandscape
                    ? CGRect(x: 0, y: 0, width: 792, height: 612)
                    : letterBounds
                ctx.beginPage(withBounds: pageRect, pageInfo: [:])
                let inset = pageRect.insetBy(dx: 18, dy: 18)
                let scale = min(inset.width / max(image.size.width, 1), inset.height / max(image.size.height, 1))
                let drawSize = CGSize(width: image.size.width * scale, height: image.size.height * scale)
                let drawRect = CGRect(
                    x: inset.midX - drawSize.width / 2,
                    y: inset.midY - drawSize.height / 2,
                    width: drawSize.width,
                    height: drawSize.height
                )
                image.draw(in: drawRect)
            }
        }
    }
}

#if canImport(VisionKit) && !targetEnvironment(macCatalyst)
private struct QuickTutorialDocumentScanner: UIViewControllerRepresentable {
    let onComplete: ([UIImage]) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onComplete: onComplete) }

    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let vc = VNDocumentCameraViewController()
        vc.delegate = context.coordinator
        return vc
    }

    func updateUIViewController(_ uiViewController: VNDocumentCameraViewController, context: Context) {}

    final class Coordinator: NSObject, VNDocumentCameraViewControllerDelegate {
        let onComplete: ([UIImage]) -> Void
        init(onComplete: @escaping ([UIImage]) -> Void) { self.onComplete = onComplete }

        func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) {
            onComplete([])
        }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFailWithError error: Error) {
            onComplete([])
        }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan) {
            var pages: [UIImage] = []
            pages.reserveCapacity(scan.pageCount)
            for idx in 0..<scan.pageCount {
                pages.append(scan.imageOfPage(at: idx))
            }
            onComplete(pages)
        }
    }
}
#endif
