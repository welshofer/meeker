import MeekerCore
import PencilKit
import SwiftUI
import UIKit

// MARK: - Presentation & Palette

struct PracticeExamPresentation: Identifiable, Sendable, Hashable {
    let reportId: String
    let variant: PracticeExamVariant

    var id: String { "\(reportId)::\(variant.id)" }
}

enum PracticeExamPalette {
    /// Crisp academic crimson distinct from Tutorial teal, Knowledge Map indigo, and Explainer emerald.
    static let accent = Color(red: 0.76, green: 0.17, blue: 0.21)
}

private struct PracticeExamShareFile: Identifiable {
    let id = UUID()
    let url: URL
}

// MARK: - Inline PencilKit Scratchpad for Free-Response Exam Items

private struct ExamInkCanvasView: UIViewRepresentable {
    @Binding var drawing: PKDrawing

    func makeCoordinator() -> Coordinator { Coordinator(drawing: $drawing) }

    func makeUIView(context: Context) -> PKCanvasView {
        let canvas = PKCanvasView()
        canvas.drawingPolicy = .anyInput
        canvas.backgroundColor = .white
        canvas.isOpaque = true
        canvas.tool = PKInkingTool(.pen, color: .black, width: 2.5)
        canvas.drawing = drawing
        canvas.delegate = context.coordinator
        return canvas
    }

    func updateUIView(_ uiView: PKCanvasView, context: Context) {
        if uiView.drawing.dataRepresentation() != drawing.dataRepresentation() {
            uiView.drawing = drawing
        }
    }

    final class Coordinator: NSObject, PKCanvasViewDelegate {
        @Binding var drawing: PKDrawing
        init(drawing: Binding<PKDrawing>) { _drawing = drawing }
        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
            drawing = canvasView.drawing
        }
    }
}

// MARK: - Timed Practice Exam & Auto-Graded Diagnostics Sheet

struct PracticeExamRunnerSheet: View {
    @Environment(MeekerAppModel.self) private var appModel: MeekerAppModel?
    @Environment(\.dismiss) private var dismiss

    let reportId: String
    let variant: PracticeExamVariant
    let onShareLink: (() -> Void)?

    @State private var payload: PracticeExamPayloadResponse?
    @State private var loadError: String?
    @State private var isLoading = true

    @State private var currentIndex: Int = 0
    @State private var selectedChoices: [String: Int] = [:]
    @State private var textAnswers: [String: String] = [:]
    @State private var inkDrawings: [String: PKDrawing] = [:]
    @State private var flaggedIds: Set<String> = []
    @State private var timerState = PracticeExamTimerState()
    @State private var activeResult: PracticeExamAttemptResult?
    @State private var showingSubmitConfirm = false

    @State private var isExporting = false
    @State private var activeRemediationTarget: String?
    @State private var shareFile: PracticeExamShareFile?
    @State private var showChemistryReference = false
    @State private var alertMessage: String?
    @State private var alertOffersRetrySubmit = false

    init(
        reportId: String,
        variant: PracticeExamVariant,
        onShareLink: (() -> Void)? = nil
    ) {
        self.reportId = reportId
        self.variant = variant
        self.onShareLink = onShareLink
    }

    var body: some View {
        NavigationStack {
            Group {
                if isLoading {
                    VStack(spacing: 14) {
                        ZStack {
                            Circle()
                                .fill(PracticeExamPalette.accent.opacity(0.14))
                                .frame(width: 68, height: 68)
                            Image(systemName: "timer.square")
                                .font(.system(size: 28, weight: .semibold))
                                .foregroundStyle(PracticeExamPalette.accent)
                        }
                        Text("Preparing Practice Exam…")
                            .font(.headline.weight(.semibold))
                        Text(variant.title)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 24)
                        ProgressView()
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let loadError {
                    VStack(spacing: 14) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 32))
                            .foregroundStyle(MeekerTheme.coral)
                        Text("Could Not Load Exam")
                            .font(.headline.weight(.bold))
                        Text(loadError)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 24)
                        Button("Retry") {
                            Task { await loadExam() }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(PracticeExamPalette.accent)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let result = activeResult, let spec = payload?.spec {
                    resultsDashboard(result: result, spec: spec)
                } else if let spec = payload?.spec, !spec.questions.isEmpty {
                    examRunnerBody(spec: spec)
                }
            }
            .background(MeekerTheme.groupedBackground.ignoresSafeArea())
            .navigationTitle(variant.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if variant.parsedSubject == .chemistry || variant.parsedSubject == .stem {
                        Button {
                            MeekerHaptics.lightTap()
                            showChemistryReference = true
                        } label: {
                            Image(systemName: "flask.fill")
                                .foregroundStyle(TutorialStudioPalette.teal)
                        }
                        .accessibilityLabel("Chemistry Quick Reference")
                    }
                    if activeResult == nil, payload != nil {
                        Text(formattedClock(timerState.remainingSeconds))
                            .font(.caption.monospacedDigit().weight(.bold))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(
                                (timerState.remainingSeconds <= 120 ? MeekerTheme.coral : PracticeExamPalette.accent).opacity(0.15),
                                in: Capsule()
                            )
                            .foregroundStyle(timerState.remainingSeconds <= 120 ? MeekerTheme.coral : PracticeExamPalette.accent)
                    }
                    Menu {
                        Button {
                            Task { await exportPrintablePDF(isAnswerKey: false) }
                        } label: {
                            Label("Export Exam Packet PDF", systemImage: "doc.text")
                        }
                        Button {
                            Task { await exportPrintablePDF(isAnswerKey: true) }
                        } label: {
                            Label("Export Answer Key PDF", systemImage: "checkmark.seal")
                        }
                        if activeResult != nil {
                            Divider()
                            Button {
                                resetForRetake()
                            } label: {
                                Label("Retake Timed Exam", systemImage: "arrow.counterclockwise")
                            }
                        } else if let last = payload?.attempts.last {
                            Divider()
                            Button {
                                timerState.markCompleted()
                                showingSubmitConfirm = false
                                alertMessage = nil
                                alertOffersRetrySubmit = false
                                activeResult = last
                            } label: {
                                Label("View Last Diagnostic (\(last.scorePercent)%)", systemImage: "chart.bar.doc.horizontal")
                            }
                        }
                        if let onShareLink {
                            Divider()
                            Button {
                                MeekerHaptics.lightTap()
                                onShareLink()
                            } label: {
                                Label("Share Web Exam Link", systemImage: "link")
                            }
                        }
                    } label: {
                        if isExporting {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "ellipsis.circle")
                        }
                    }
                    .disabled(isExporting)
                }
            }
            .alert("Submit Practice Exam?", isPresented: $showingSubmitConfirm) {
                Button("Keep Working", role: .cancel) {}
                Button("Submit & Grade") {
                    requestSubmission()
                }
            } message: {
                let total = payload?.spec.questions.count ?? 0
                let answered = answeredCount
                Text("You answered \(answered) of \(total) questions. Your work will be auto-graded with topic and error-type diagnostics.")
            }
            .alert("Notice", isPresented: Binding(
                get: { alertMessage != nil },
                set: {
                    if !$0 {
                        alertMessage = nil
                        alertOffersRetrySubmit = false
                    }
                }
            )) {
                if alertOffersRetrySubmit && timerState.lastSubmitFailedAtExpiry {
                    Button("Retry Submit") {
                        alertMessage = nil
                        alertOffersRetrySubmit = false
                        requestSubmission()
                    }
                }
                Button("OK", role: .cancel) {}
            } message: {
                Text(alertMessage ?? "")
            }
            .sheet(item: $shareFile) { wrapped in
                PDFActivityShareSheet(url: wrapped.url)
                    .presentationDetents([.medium, .large])
            }
            .sheet(isPresented: $showChemistryReference) {
                ChemistryReferenceSheet()
            }
            .task(id: "\(reportId)|\(variant.id)") {
                await loadExam()
            }
            .task(id: timerState.isRunning) {
                guard timerState.isRunning else { return }
                while timerState.isRunning && !Task.isCancelled {
                    do {
                        try await Task.sleep(for: .seconds(1))
                    } catch {
                        break
                    }
                    guard timerState.isRunning && !Task.isCancelled else { break }
                    if timerState.tick() {
                        requestSubmission()
                        break
                    }
                }
            }
            .task(id: timerState.submitNonce) {
                let nonce = timerState.submitNonce
                guard nonce > 0, timerState.isSubmitting else { return }
                await submitExam(for: nonce)
            }
        }
    }

    private var answeredCount: Int {
        guard let questions = payload?.spec.questions else { return 0 }
        return questions.filter { isQuestionAnswered($0) }.count
    }

    private func isQuestionAnswered(_ q: PracticeExamQuestion) -> Bool {
        if selectedChoices[q.id] != nil { return true }
        if let txt = textAnswers[q.id]?.trimmingCharacters(in: .whitespacesAndNewlines), !txt.isEmpty {
            return true
        }
        if let draw = inkDrawings[q.id], !draw.strokes.isEmpty {
            return true
        }
        return false
    }

    @ViewBuilder
    private func examRunnerBody(spec: PracticeExamSpec) -> some View {
        let safeIdx = min(max(0, currentIndex), spec.questions.count - 1)
        let q = spec.questions[safeIdx]

        VStack(spacing: 0) {
            // Question jump grid
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 7) {
                    ForEach(Array(spec.questions.enumerated()), id: \.element.id) { idx, item in
                        let isCur = idx == safeIdx
                        let answered = isQuestionAnswered(item)
                        let flagged = flaggedIds.contains(item.id)
                        Button {
                            MeekerHaptics.lightTap()
                            currentIndex = idx
                        } label: {
                            HStack(spacing: 3) {
                                Text("\(item.number)")
                                    .font(.caption.weight(.bold))
                                if flagged {
                                    Image(systemName: "flag.fill")
                                        .font(.system(size: 8))
                                }
                            }
                            .frame(minWidth: 32, minHeight: 30)
                            .padding(.horizontal, 6)
                            .background(
                                isCur
                                    ? PracticeExamPalette.accent
                                    : (answered ? PracticeExamPalette.accent.opacity(0.18) : MeekerTheme.cardBackground),
                                in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                            )
                            .foregroundStyle(isCur ? .white : (answered ? PracticeExamPalette.accent : .primary))
                            .overlay(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .stroke(flagged ? MeekerTheme.amber : Color.clear, lineWidth: 1.5)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }
            .background(MeekerTheme.cardBackground)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Text("QUESTION \(q.number) OF \(spec.questions.count)")
                            .font(.caption2.weight(.heavy))
                            .foregroundStyle(PracticeExamPalette.accent)
                        Spacer()
                        Text("\(q.topic) · \(q.points) pts")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Button {
                            MeekerHaptics.lightTap()
                            if flaggedIds.contains(q.id) {
                                flaggedIds.remove(q.id)
                            } else {
                                flaggedIds.insert(q.id)
                            }
                        } label: {
                            Image(systemName: flaggedIds.contains(q.id) ? "flag.fill" : "flag")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(flaggedIds.contains(q.id) ? MeekerTheme.amber : .secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Flag question for review")
                    }

                    Text(q.prompt)
                        .font(.body.weight(.medium))
                        .fixedSize(horizontal: false, vertical: true)

                    if let latex = q.promptLatex, !latex.isEmpty {
                        MathDisplayBlockView(latex: latex)
                            .padding(.vertical, 4)
                    }

                    questionResponseInput(for: q)
                }
                .padding(18)
                .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .padding(16)
            }

            Divider()

            HStack(spacing: 10) {
                Button {
                    MeekerHaptics.lightTap()
                    currentIndex = max(0, safeIdx - 1)
                } label: {
                    Label("Prev", systemImage: "chevron.left")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(MeekerTheme.cardBackground, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(safeIdx == 0)

                Spacer()

                if safeIdx < spec.questions.count - 1 {
                    Button {
                        MeekerHaptics.lightTap()
                        currentIndex = min(spec.questions.count - 1, safeIdx + 1)
                    } label: {
                        Label("Next", systemImage: "chevron.right")
                            .font(.subheadline.weight(.bold))
                            .padding(.horizontal, 18)
                            .padding(.vertical, 10)
                            .background(PracticeExamPalette.accent, in: Capsule())
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    MeekerHaptics.lightTap()
                    showingSubmitConfirm = true
                } label: {
                    Group {
                        if timerState.isSubmitting {
                            ProgressView().tint(.white)
                        } else {
                            Text("Grade Exam")
                                .font(.subheadline.weight(.bold))
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(MeekerTheme.sheetsGreen, in: Capsule())
                    .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .disabled(timerState.isSubmitting)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(.ultraThinMaterial)
        }
    }

    @ViewBuilder
    private func questionResponseInput(for q: PracticeExamQuestion) -> some View {
        let letters = ["A", "B", "C", "D", "E", "F"]
        if let choices = q.choices, !choices.isEmpty {
            VStack(spacing: 9) {
                ForEach(Array(choices.enumerated()), id: \.offset) { idx, option in
                    let isSelected = selectedChoices[q.id] == idx
                    Button {
                        MeekerHaptics.lightTap()
                        selectedChoices[q.id] = idx
                    } label: {
                        HStack(alignment: .top, spacing: 10) {
                            Text(idx < letters.count ? letters[idx] : "\(idx + 1)")
                                .font(.caption.weight(.heavy))
                                .frame(width: 24, height: 24)
                                .background(
                                    isSelected ? PracticeExamPalette.accent : MeekerTheme.groupedBackground,
                                    in: Circle()
                                )
                                .foregroundStyle(isSelected ? .white : .primary)
                            Text(option)
                                .font(.subheadline)
                                .foregroundStyle(.primary)
                                .multilineTextAlignment(.leading)
                            Spacer(minLength: 0)
                        }
                        .padding(12)
                        .background(
                            isSelected ? PracticeExamPalette.accent.opacity(0.10) : MeekerTheme.groupedBackground,
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(isSelected ? PracticeExamPalette.accent : Color.clear, lineWidth: 1.5)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        } else if q.kind == .numericSymbolic {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    TextField(
                        "Enter numeric value (e.g. 0.500 or 6.02e23)",
                        text: Binding(
                            get: { textAnswers[q.id] ?? "" },
                            set: { textAnswers[q.id] = $0 }
                        )
                    )
                    .font(.body.monospaced())
                    .textFieldStyle(.roundedBorder)
                    .keyboardType(.numbersAndPunctuation)
                    if let unit = q.unit, !unit.isEmpty {
                        Text(unit)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                }
                if let sf = q.requiredSigFigs {
                    Text("Report to \(sf) significant figures.")
                        .font(.caption2)
                        .foregroundStyle(MeekerTheme.amber)
                }
            }
        } else if q.kind == .balancedEquation {
            let quickTokens = [" → ", " ⇌ ", "(s)", "(l)", "(g)", "(aq)", "2+", "2-", "e-"]
            VStack(alignment: .leading, spacing: 10) {
                TextField(
                    "e.g. 2 Fe(s) + 3 Cl2(g) -> 2 FeCl3(s)",
                    text: Binding(
                        get: { textAnswers[q.id] ?? "" },
                        set: { textAnswers[q.id] = $0 }
                    )
                )
                .font(.body.monospaced())
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(quickTokens, id: \.self) { tok in
                            Button {
                                MeekerHaptics.lightTap()
                                textAnswers[q.id] = (textAnswers[q.id] ?? "") + tok
                            } label: {
                                Text(tok.trimmingCharacters(in: .whitespaces))
                                    .font(.caption.monospaced().weight(.semibold))
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 5)
                                    .background(TutorialStudioPalette.teal.opacity(0.14), in: Capsule())
                                    .foregroundStyle(TutorialStudioPalette.teal)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                Text("Enter smallest whole-number coefficients. Both atoms and net charge are verified automatically.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        } else if q.kind == .freeResponseInk {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Handwritten Scratchpad (Apple Pencil or Finger)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Clear Ink") {
                        inkDrawings[q.id] = PKDrawing()
                    }
                    .font(.caption.weight(.semibold))
                }
                ExamInkCanvasView(
                    drawing: Binding(
                        get: { inkDrawings[q.id] ?? PKDrawing() },
                        set: { inkDrawings[q.id] = $0 }
                    )
                )
                .frame(height: 220)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                )

                TextField(
                    "Optional typed summary or final conclusion…",
                    text: Binding(
                        get: { textAnswers[q.id] ?? "" },
                        set: { textAnswers[q.id] = $0 }
                    ),
                    axis: .vertical
                )
                .lineLimit(2...4)
                .textFieldStyle(.roundedBorder)
            }
        } else {
            TextEditor(
                text: Binding(
                    get: { textAnswers[q.id] ?? "" },
                    set: { textAnswers[q.id] = $0 }
                )
            )
            .frame(minHeight: 110)
            .padding(6)
            .background(MeekerTheme.groupedBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    @ViewBuilder
    private func resultsDashboard(result: PracticeExamAttemptResult, spec: PracticeExamSpec) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // Score Hero Card
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(result.passed ? "EXAM PASSED" : "DIAGNOSTIC REVIEW NEEDED")
                                .font(.caption2.weight(.heavy))
                                .foregroundStyle(result.passed ? MeekerTheme.sheetsGreen : PracticeExamPalette.accent)
                            Text("\(result.scorePercent)%")
                                .font(.system(size: 40, weight: .black, design: .rounded))
                            Text("\(result.scorePoints) / \(result.totalPoints) pts · \(formattedClock(result.elapsedSeconds)) elapsed")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: result.passed ? "checkmark.seal.fill" : "chart.line.uptrend.xyaxis")
                            .font(.system(size: 44))
                            .foregroundStyle(result.passed ? MeekerTheme.sheetsGreen : PracticeExamPalette.accent)
                    }
                    Text(result.summaryFeedback)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)

                    let missedTopics = StudioChainPromptBuilder.practiceExamMissedTopics(result: result)
                    if !missedTopics.isEmpty {
                        VStack(spacing: 8) {
                            HStack(spacing: 10) {
                                Button {
                                    Task { await triggerRemediation(target: "study_deck") }
                                } label: {
                                    HStack(spacing: 6) {
                                        if activeRemediationTarget == "study_deck" {
                                            ProgressView().controlSize(.small).tint(.white)
                                        } else {
                                            Image(systemName: "rectangle.on.rectangle.angled")
                                        }
                                        Text("Drill Weak Flashcards")
                                            .font(.caption.weight(.bold))
                                    }
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 10)
                                    .background(PeerArtifactPalette.studyDeckAccent, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                    .foregroundStyle(.white)
                                }
                                .buttonStyle(.plain)
                                .disabled(activeRemediationTarget != nil)

                                Button {
                                    Task { await triggerRemediation(target: "tutorial") }
                                } label: {
                                    HStack(spacing: 6) {
                                        if activeRemediationTarget == "tutorial" {
                                            ProgressView().controlSize(.small).tint(.white)
                                        } else {
                                            Image(systemName: "graduationcap.fill")
                                        }
                                        Text("Weak-Spot Tutorial")
                                            .font(.caption.weight(.bold))
                                    }
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 10)
                                    .background(TutorialStudioPalette.teal, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                    .foregroundStyle(.white)
                                }
                                .buttonStyle(.plain)
                                .disabled(activeRemediationTarget != nil)
                            }

                            Button {
                                Task { await chainToKnowledgeMap(result: result, missedTopics: missedTopics) }
                            } label: {
                                HStack(spacing: 6) {
                                    if activeRemediationTarget == "knowledge_map" {
                                        ProgressView().controlSize(.small).tint(.white)
                                    } else {
                                        Image(systemName: "point.3.connected.trianglepath.dotted")
                                    }
                                    Text("Map Weak Concepts in Knowledge Map")
                                        .font(.caption.weight(.bold))
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                                .background(KnowledgeMapPalette.accent, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .foregroundStyle(.white)
                            }
                            .buttonStyle(.plain)
                            .disabled(activeRemediationTarget != nil)
                        }
                        .padding(.top, 4)
                    }
                }
                .padding(16)
                .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))

                // Topic Mastery Breakdown
                VStack(alignment: .leading, spacing: 10) {
                    Text("Topic Diagnostics")
                        .font(.headline.weight(.bold))
                    ForEach(result.topicBreakdown) { row in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(row.topic)
                                    .font(.caption.weight(.semibold))
                                Spacer()
                                Text("\(row.percent)% (\(row.earned)/\(row.possible))")
                                    .font(.caption.monospacedDigit().weight(.bold))
                                    .foregroundStyle(row.percent >= 75 ? MeekerTheme.sheetsGreen : PracticeExamPalette.accent)
                            }
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    Capsule().fill(MeekerTheme.groupedBackground)
                                    Capsule()
                                        .fill(row.percent >= 75 ? MeekerTheme.sheetsGreen : PracticeExamPalette.accent)
                                        .frame(width: max(6, geo.size.width * CGFloat(row.percent) / 100.0))
                                }
                            }
                            .frame(height: 8)
                        }
                    }
                }
                .padding(16)
                .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))

                // Error Taxonomy
                let nonZeroErrors = result.errorBreakdown.filter { $0.value > 0 }.sorted { $0.value > $1.value }
                if !nonZeroErrors.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Error Taxonomy")
                            .font(.headline.weight(.bold))
                        HStack(spacing: 8) {
                            ForEach(nonZeroErrors, id: \.key) { cat, count in
                                Text("\(cat.replacingOccurrences(of: "_", with: " ").capitalized): \(count)")
                                    .font(.caption.weight(.bold))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(PracticeExamPalette.accent.opacity(0.14), in: Capsule())
                                    .foregroundStyle(PracticeExamPalette.accent)
                            }
                        }
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }

                // Item-by-Item Review
                VStack(alignment: .leading, spacing: 10) {
                    Text("Question-by-Question Review")
                        .font(.headline.weight(.bold))
                    ForEach(result.questionGrades) { g in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Image(systemName: g.correct ? "checkmark.circle.fill" : "xmark.circle.fill")
                                    .foregroundStyle(g.correct ? MeekerTheme.sheetsGreen : PracticeExamPalette.accent)
                                Text("Q\(g.number) · \(g.topic)")
                                    .font(.subheadline.weight(.bold))
                                Spacer()
                                Text("\(g.pointsEarned)/\(g.pointsPossible) pts")
                                    .font(.caption.monospacedDigit().weight(.bold))
                                    .foregroundStyle(.secondary)
                            }
                            Text(g.feedback)
                                .font(.caption)
                                .foregroundStyle(.primary)
                            Text("Model Answer: \(g.modelAnswer)")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                        .padding(12)
                        .background(MeekerTheme.groupedBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                }
                .padding(16)
                .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .padding(16)
        }
    }

    private func formattedClock(_ totalSeconds: Int) -> String {
        let clamped = max(0, totalSeconds)
        let mins = clamped / 60
        let secs = clamped % 60
        return String(format: "%d:%02d", mins, secs)
    }

    private func presentAlert(_ message: String, offerRetrySubmit: Bool = false) {
        alertOffersRetrySubmit = offerRetrySubmit
        alertMessage = message
    }

    private func requestSubmission() {
        if timerState.beginSubmission() {
            showingSubmitConfirm = false
        }
    }

    private func loadExam() async {
        guard let appModel else {
            timerState.prepareForLoad()
            loadError = "App model unavailable."
            isLoading = false
            return
        }
        timerState.prepareForLoad()
        activeResult = nil
        alertMessage = nil
        alertOffersRetrySubmit = false
        showingSubmitConfirm = false
        isLoading = true
        loadError = nil
        do {
            let loaded = try await appModel.fetchPracticeExamPayload(reportId: reportId, variantId: variant.id)
            payload = loaded
            timerState.start(timeLimitMinutes: loaded.spec.timeLimitMinutes)
            isLoading = false
        } catch {
            loadError = error.localizedDescription
            isLoading = false
        }
    }

    private func resetForRetake() {
        selectedChoices = [:]
        textAnswers = [:]
        inkDrawings = [:]
        flaggedIds = []
        currentIndex = 0
        activeResult = nil
        alertMessage = nil
        alertOffersRetrySubmit = false
        showingSubmitConfirm = false
        timerState.reset(timeLimitMinutes: payload?.spec.timeLimitMinutes ?? variant.timeLimitMinutes)
    }

    private func submitExam(for nonce: Int) async {
        guard let appModel, let spec = payload?.spec else {
            if timerState.failSubmission(nonce: nonce) {
                let reason = appModel == nil ? "App model unavailable." : "Exam data unavailable."
                presentAlert(
                    "Could not submit exam: \(reason)",
                    offerRetrySubmit: timerState.lastSubmitFailedAtExpiry
                )
            }
            return
        }
        let elapsed = timerState.elapsedSeconds
        let answers: [PracticeExamAttemptAnswer] = spec.questions.map { q in
            var inkB64: String? = nil
            if let drawing = inkDrawings[q.id], !drawing.strokes.isEmpty {
                let bounds = drawing.bounds.insetBy(dx: -16, dy: -16)
                let rect = bounds.isEmpty ? CGRect(x: 0, y: 0, width: 640, height: 320) : bounds
                let img = drawing.image(from: rect, scale: 1.5)
                inkB64 = img.pngData()?.base64EncodedString()
            }
            return PracticeExamAttemptAnswer(
                questionId: q.id,
                selectedChoiceIndex: selectedChoices[q.id],
                textAnswer: textAnswers[q.id],
                inkImageBase64: inkB64,
                flagged: flaggedIds.contains(q.id)
            )
        }
        do {
            let graded = try await appModel.submitPracticeExamAttempt(
                reportId: reportId,
                variantId: variant.id,
                answers: answers,
                elapsedSeconds: elapsed
            )
            guard !Task.isCancelled else {
                timerState.cancelSubmission(nonce: nonce)
                return
            }
            guard timerState.completeSubmission(nonce: nonce) else {
                return
            }
            activeResult = graded.result
            MeekerHaptics.actionApproved()
        } catch {
            if Task.isCancelled {
                timerState.cancelSubmission(nonce: nonce)
                return
            }
            if timerState.failSubmission(nonce: nonce) {
                presentAlert(
                    "Could not submit exam: \(error.localizedDescription)",
                    offerRetrySubmit: timerState.lastSubmitFailedAtExpiry
                )
            }
        }
    }

    private func triggerRemediation(target: String) async {
        guard let appModel else { return }
        activeRemediationTarget = target
        defer { activeRemediationTarget = nil }
        do {
            let res = try await appModel.remediatePracticeExam(
                reportId: reportId,
                variantId: variant.id,
                target: target
            )
            MeekerHaptics.actionApproved()
            let dest = target == "tutorial" ? "Targeted Tutorial" : "Weak-Spot Study Deck"
            presentAlert("Started \(dest) focusing on \(res.weakTopics.joined(separator: ", ")). Check Studio shortly!")
        } catch {
            presentAlert("Could not launch remediation: \(error.localizedDescription)")
        }
    }

    private func chainToKnowledgeMap(
        result: PracticeExamAttemptResult,
        missedTopics: [String]
    ) async {
        guard let appModel else { return }
        activeRemediationTarget = "knowledge_map"
        defer { activeRemediationTarget = nil }
        let instructions = StudioChainPromptBuilder.practiceExamKnowledgeMapInstructions(
            examTitle: variant.title,
            result: result,
            missedTopics: missedTopics
        )
        let rep = await appModel.generateKnowledgeMap(
            for: reportId,
            instructions: instructions,
            force: true
        )
        if rep != nil {
            MeekerHaptics.actionApproved()
            let preview = missedTopics.prefix(3).joined(separator: ", ")
            presentAlert("Started Diagnostic Knowledge Map focusing on \(preview). Check Studio shortly!")
        }
    }

    private func exportPrintablePDF(isAnswerKey: Bool) async {
        guard let appModel else { return }
        isExporting = true
        defer { isExporting = false }
        do {
            let data = isAnswerKey
                ? try await appModel.downloadPracticeExamAnswerKeyHTML(reportId: reportId, variantId: variant.id)
                : try await appModel.downloadPracticeExamPacketHTML(reportId: reportId, variantId: variant.id)
            let html = String(decoding: data, as: UTF8.self)
            let pdfURL = try await ResearchPDFExporter.exportRawHTMLToPDF(
                html: html,
                documentTitle: isAnswerKey ? "\(variant.title) — Answer Key" : "\(variant.title) — Exam Packet",
                headerLabel: isAnswerKey ? "Answer Key & Rubric" : "Practice Exam Packet"
            )
            shareFile = PracticeExamShareFile(url: pdfURL)
        } catch {
            presentAlert("Export failed: \(error.localizedDescription)")
        }
    }
}
