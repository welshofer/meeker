import SwiftUI
import MeekerCore

// MARK: - Quality Telemetry Badges & Inspectors (Feature #5 & #4b)

struct VisualQaPillBadge: View {
    let qa: VisualQaSummary
    var compact: Bool = false
    var onTap: (() -> Void)? = nil

    private var tint: Color {
        if qa.score >= 88 { return MeekerTheme.sage }
        if qa.score >= 78 { return TutorialStudioPalette.teal }
        return Color.orange
    }

    private var iconName: String {
        qa.needsPolish ? "wand.and.stars" : "checkmark.seal.fill"
    }

    private var text: String {
        if compact {
            return "QA \(qa.score)"
        }
        return qa.needsPolish ? "Polish \(qa.score)/100" : "PaperViz \(qa.score)"
    }

    var body: some View {
        let pill = HStack(spacing: 4) {
            Image(systemName: iconName)
                .font(.caption2.weight(.bold))
            Text(text)
                .font(.caption2.monospacedDigit().weight(.bold))
                .lineLimit(1)
        }
        .foregroundStyle(tint)
        .padding(.horizontal, compact ? 6.5 : 8)
        .padding(.vertical, compact ? 2.5 : 3.5)
        .background(tint.opacity(0.13), in: Capsule())
        .overlay(
            Capsule()
                .stroke(tint.opacity(qa.needsPolish ? 0.45 : 0.22), lineWidth: 0.75)
        )

        if let onTap {
            Button {
                MeekerHaptics.lightTap()
                onTap()
            } label: {
                pill
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Inspect visual quality score \(qa.score) out of 100")
        } else {
            pill
        }
    }
}

struct MathVerificationPillBadge: View {
    let mathQa: TutorialMathVerificationSummary?
    let verifiedFallback: Bool
    var onTap: (() -> Void)? = nil

    private var isVerified: Bool {
        mathQa?.verified ?? verifiedFallback
    }

    private var labelText: String {
        if let mathQa, mathQa.verified {
            return mathQa.shortBadgeLabel
        }
        return "Verified"
    }

    var body: some View {
        if isVerified {
            let pill = HStack(spacing: 4) {
                Image(systemName: "checkmark.seal.fill")
                    .font(.caption2.weight(.bold))
                Text(labelText)
                    .font(.caption2.monospacedDigit().weight(.bold))
                    .lineLimit(1)
            }
            .foregroundStyle(TutorialStudioPalette.teal)
            .padding(.horizontal, 8)
            .padding(.vertical, 3.5)
            .background(TutorialStudioPalette.teal.opacity(0.13), in: Capsule())

            if let onTap {
                Button {
                    MeekerHaptics.lightTap()
                    onTap()
                } label: {
                    pill
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Inspect math verification summary")
            } else {
                pill
            }
        }
    }
}

// MARK: - Reusable 4-Dimension PaperViz Rubric Card

struct VisualQaRubricCard: View {
    let title: String
    let qa: VisualQaSummary
    var compact: Bool = false

    private var scoreTint: Color {
        if qa.score >= 88 { return MeekerTheme.sage }
        if qa.score >= 78 { return TutorialStudioPalette.teal }
        return Color.orange
    }

    private var roundsLabel: String {
        if let count = qa.auditedCount, count > 1 {
            return "\(count) visuals · up to \(qa.rounds) \(qa.rounds == 1 ? "round" : "rounds")"
        }
        return qa.rounds <= 1 ? "Passed Round 1" : "\(qa.rounds) Critic rounds"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 8 : 12) {
            HStack(alignment: .center, spacing: 10) {
                ZStack {
                    Circle()
                        .stroke(scoreTint.opacity(0.2), lineWidth: compact ? 4 : 5)
                    Circle()
                        .trim(from: 0, to: CGFloat(max(0, min(100, qa.score))) / 100.0)
                        .stroke(scoreTint, style: StrokeStyle(lineWidth: compact ? 4 : 5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    Text("\(qa.score)")
                        .font(compact ? .caption.monospacedDigit().bold() : .subheadline.monospacedDigit().bold())
                        .foregroundStyle(scoreTint)
                }
                .frame(width: compact ? 38 : 48, height: compact ? 38 : 48)

                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(compact ? .caption.weight(.bold) : .subheadline.weight(.bold))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                    HStack(spacing: 6) {
                        Text(qa.tierLabel)
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(scoreTint)
                        Text("· \(roundsLabel)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    if let arch = qa.archetypeDisplayName {
                        Text("Archetype: \(arch)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 4)
            }

            if let rubric = qa.rubric {
                VStack(spacing: compact ? 5 : 7) {
                    rubricRow(label: "Faithfulness", score: rubric.faithfulness, tint: scoreTint)
                    rubricRow(label: "Readability", score: rubric.readability, tint: scoreTint)
                    rubricRow(label: "Layout & Space", score: rubric.layout, tint: scoreTint)
                    rubricRow(label: "Aesthetics", score: rubric.aesthetics, tint: scoreTint)
                }
            }

            if let defects = qa.defects, !defects.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("CRITIC NOTES")
                        .font(.caption2.weight(.bold))
                        .tracking(0.6)
                        .foregroundStyle(.secondary)
                    ForEach(Array(defects.prefix(4).enumerated()), id: \.offset) { _, note in
                        HStack(alignment: .top, spacing: 6) {
                            Image(systemName: "info.circle.fill")
                                .font(.caption2)
                                .foregroundStyle(.orange)
                                .padding(.top, 2)
                            Text(note)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(.top, 2)
            }
        }
        .padding(compact ? 12 : 14)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(scoreTint.opacity(qa.needsPolish ? 0.35 : 0.14), lineWidth: 1)
        )
    }

    private func rubricRow(label: String, score: Int, tint: Color) -> some View {
        let clamped = max(0, min(25, score))
        let ratio = CGFloat(clamped) / 25.0
        let barColor: Color = clamped >= 22 ? MeekerTheme.sage : (clamped >= 18 ? tint : .orange)
        return HStack(spacing: 8) {
            Text(label)
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
                .frame(width: 96, alignment: .leading)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.08))
                    Capsule()
                        .fill(barColor)
                        .frame(width: max(4, geo.size.width * ratio))
                }
            }
            .frame(height: 6)
            Text("\(clamped)/25")
                .font(.caption2.monospacedDigit().weight(.semibold))
                .foregroundStyle(.primary.opacity(0.8))
                .frame(width: 34, alignment: .trailing)
        }
    }
}

// MARK: - Generic Visual QA Inspector Sheet (Infographics, Slides, Video, Parallax)

struct VisualQaInspectorSheet: View {
    @Environment(\.dismiss) private var dismiss

    let title: String
    let subtitle: String?
    let qa: VisualQaSummary
    var polishActionLabel: String? = nil
    var onPolish: ((String?) async -> Void)? = nil

    @State private var customDirection = ""
    @State private var isPolishing = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }

                    VisualQaRubricCard(title: title, qa: qa)

                    if let onPolish {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Re-polish with PaperViz Critic")
                                .font(.subheadline.weight(.bold))
                            Text("Optionally guide the Stylist & Vision Critic (e.g., larger labels, cleaner whitespace, simpler icons).")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            TextField("Optional visual direction…", text: $customDirection, axis: .vertical)
                                .lineLimit(2...4)
                                .padding(10)
                                .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                            Button {
                                isPolishing = true
                                let dir = customDirection.trimmingCharacters(in: .whitespacesAndNewlines)
                                Task {
                                    await onPolish(dir.isEmpty ? nil : dir)
                                    isPolishing = false
                                    dismiss()
                                }
                            } label: {
                                HStack(spacing: 8) {
                                    if isPolishing {
                                        ProgressView().tint(.white)
                                    } else {
                                        Image(systemName: "wand.and.stars")
                                    }
                                    Text(isPolishing ? "Polishing Visual…" : (polishActionLabel ?? "Re-polish Visual"))
                                        .font(.subheadline.weight(.bold))
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 11)
                                .background(qa.needsPolish ? Color.orange : TutorialStudioPalette.teal, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .foregroundStyle(.white)
                            }
                            .buttonStyle(.plain)
                            .disabled(isPolishing)
                        }
                        .padding(14)
                        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                }
                .padding(16)
            }
            .background(MeekerTheme.groupedBackground)
            .navigationTitle("PaperViz Quality Report")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

// MARK: - Tutorial Quality & Diagram Polish Inspector (Features #4b & #5)

struct TutorialQualityInspectorSheet: View {
    @Environment(\.dismiss) private var dismiss

    let variant: TutorialVariant
    let outline: TutorialGuideOutline?
    let onRegenerateDiagram: (_ diagram: TutorialDiagramQaEntry, _ direction: String?) async throws -> Void

    @State private var activePolishDiagramId: String?
    @State private var polishDirectionText: String = ""
    @State private var regeneratingDiagramId: String?
    @State private var errorMessage: String?

    private var effectiveMathQa: TutorialMathVerificationSummary? {
        outline?.mathQa ?? variant.mathQa
    }

    private var effectiveVisualQa: VisualQaSummary? {
        outline?.visualQa ?? variant.visualQa
    }

    private var diagrams: [TutorialDiagramQaEntry] {
        outline?.diagrams ?? []
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    mathVerificationCard

                    if let visualQa = effectiveVisualQa {
                        VisualQaRubricCard(title: "Overall Tutorial Visual QA", qa: visualQa)
                    }

                    if !diagrams.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("CONCEPTUAL DIAGRAMS (\(diagrams.count))")
                                .font(.caption2.weight(.bold))
                                .tracking(0.8)
                                .foregroundStyle(.secondary)

                            ForEach(diagrams) { diag in
                                diagramCard(diag)
                            }
                        }
                    }

                    if let errorMessage, !errorMessage.isEmpty {
                        Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
                .padding(16)
            }
            .background(MeekerTheme.groupedBackground)
            .navigationTitle("Verification & Quality")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var mathVerificationCard: some View {
        let verified = effectiveMathQa?.verified ?? variant.verifiedMath
        let tint: Color = verified ? MeekerTheme.sage : .secondary
        let engineLabel: String = {
            if let mq = effectiveMathQa {
                if mq.codeExecutionUsed || mq.engine == "python_sympy" {
                    return "Python / SymPy Symbolic Engine"
                }
                if mq.engine == "algebraic_review" {
                    return "Structured Academic Verification"
                }
            }
            return verified ? "Independent Verification" : "Standard Authoring"
        }()

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: verified ? "checkmark.seal.fill" : "doc.text.magnifyingglass")
                    .font(.title3)
                    .foregroundStyle(tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verified ? "Solutions Verified" : "Verification Status")
                        .font(.subheadline.weight(.bold))
                    Text(engineLabel)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if let mq = effectiveMathQa, mq.totalProblemCount > 0 {
                    Text("\(mq.verifiedProblemCount)/\(mq.totalProblemCount)")
                        .font(.subheadline.monospacedDigit().bold())
                        .foregroundStyle(tint)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(tint.opacity(0.12), in: Capsule())
                }
            }

            if let summary = effectiveMathQa?.summary, !summary.isEmpty {
                Text(summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(tint.opacity(0.22), lineWidth: 1)
        )
    }

    private func diagramCard(_ diag: TutorialDiagramQaEntry) -> some View {
        let isExpanded = activePolishDiagramId == diag.id
        let isBusy = regeneratingDiagramId == diag.id
        return VStack(alignment: .leading, spacing: 10) {
            VisualQaRubricCard(
                title: "\(diag.problemNumberLabel) · \(diag.title)",
                qa: diag.qa,
                compact: true
            )

            if isExpanded {
                VStack(alignment: .leading, spacing: 8) {
                    TextField("Optional direction (e.g. larger labels, clearer arrows)…", text: $polishDirectionText, axis: .vertical)
                        .lineLimit(2...3)
                        .padding(9)
                        .background(MeekerTheme.groupedBackground, in: RoundedRectangle(cornerRadius: 9, style: .continuous))

                    HStack(spacing: 8) {
                        Button("Cancel") {
                            activePolishDiagramId = nil
                            polishDirectionText = ""
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)

                        Spacer()

                        Button {
                            regeneratingDiagramId = diag.id
                            errorMessage = nil
                            let dir = polishDirectionText.trimmingCharacters(in: .whitespacesAndNewlines)
                            Task {
                                do {
                                    try await onRegenerateDiagram(diag, dir.isEmpty ? nil : dir)
                                    activePolishDiagramId = nil
                                    polishDirectionText = ""
                                } catch {
                                    errorMessage = error.localizedDescription
                                }
                                regeneratingDiagramId = nil
                            }
                        } label: {
                            HStack(spacing: 6) {
                                if isBusy {
                                    ProgressView().controlSize(.mini).tint(.white)
                                } else {
                                    Image(systemName: "wand.and.stars")
                                }
                                Text(isBusy ? "Redrawing & Re-typesetting…" : "Run PaperViz Redraw")
                                    .font(.caption.weight(.bold))
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(TutorialStudioPalette.teal, in: Capsule())
                            .foregroundStyle(.white)
                        }
                        .buttonStyle(.plain)
                        .disabled(isBusy)
                    }
                }
                .padding(.horizontal, 4)
            } else {
                Button {
                    MeekerHaptics.lightTap()
                    activePolishDiagramId = diag.id
                    polishDirectionText = ""
                } label: {
                    Label(
                        diag.qa.needsPolish ? "Re-polish Diagram (Recommended)" : "Redraw / Polish Diagram",
                        systemImage: "wand.and.stars"
                    )
                    .font(.caption.weight(.bold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .background(
                        (diag.qa.needsPolish ? Color.orange : TutorialStudioPalette.teal).opacity(0.14),
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                    )
                    .foregroundStyle(diag.qa.needsPolish ? Color.orange : TutorialStudioPalette.teal)
                }
                .buttonStyle(.plain)
                .disabled(regeneratingDiagramId != nil)
            }
        }
    }
}

// MARK: - Spaced-Repetition Weak-Spot Drill Sheet (Feature #3)

struct TutorialWeakSpotDrillSheet: View {
    @Environment(\.dismiss) private var dismiss

    let subjectName: String
    let pool: TutorialWeakSpotPoolSummary
    let defaultLearnerName: String?
    let defaultCoachingMode: TutorialCoachingMode
    let onLaunch: (
        _ scope: TutorialWeakSpotDrillScope,
        _ maxProblems: Int,
        _ difficulty: TutorialPracticeDifficulty,
        _ learnerName: String?,
        _ coachingMode: TutorialCoachingMode
    ) async throws -> Void

    @State private var scope: TutorialWeakSpotDrillScope
    @State private var maxProblems: Int = 6
    @State private var difficulty: TutorialPracticeDifficulty = .same
    @State private var learnerName: String
    @State private var coachingMode: TutorialCoachingMode
    @State private var isLaunching = false
    @State private var errorMessage: String?

    init(
        subjectName: String,
        pool: TutorialWeakSpotPoolSummary,
        defaultLearnerName: String?,
        defaultCoachingMode: TutorialCoachingMode,
        onLaunch: @escaping (
            TutorialWeakSpotDrillScope,
            Int,
            TutorialPracticeDifficulty,
            String?,
            TutorialCoachingMode
        ) async throws -> Void
    ) {
        self.subjectName = subjectName
        self.pool = pool
        self.defaultLearnerName = defaultLearnerName
        self.defaultCoachingMode = defaultCoachingMode
        self.onLaunch = onLaunch
        let initialScope: TutorialWeakSpotDrillScope =
            pool.variantWeakCount > 0
                ? (pool.projectWeakCount > pool.variantWeakCount ? .project : .variant)
                : (pool.projectWeakCount > 0 ? .project : .subject)
        _scope = State(initialValue: initialScope)
        _learnerName = State(initialValue: defaultLearnerName ?? "")
        _coachingMode = State(initialValue: defaultCoachingMode)
    }

    private func count(for candidateScope: TutorialWeakSpotDrillScope) -> Int {
        switch candidateScope {
        case .variant: return pool.variantWeakCount
        case .project: return pool.projectWeakCount
        case .subject: return pool.subjectWeakCount
        }
    }

    private var activePoolCount: Int {
        count(for: scope)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 12) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(Color.orange.opacity(0.14))
                                .frame(width: 44, height: 44)
                            Image(systemName: "flame.fill")
                                .font(.title3)
                                .foregroundStyle(.orange)
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Spaced-Repetition Mini-Exam")
                                .font(.subheadline.weight(.bold))
                            Text("Prioritizes Stuck items first and surfaces older Revisit topics using a forgetting-curve order — with fresh SymPy-verified numbers and a clean student worksheet.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section("Weak-Spot Pool") {
                    Picker("Source Scope", selection: $scope) {
                        Text("This Tutorial (\(pool.variantWeakCount))").tag(TutorialWeakSpotDrillScope.variant)
                        Text("This Project (\(pool.projectWeakCount))").tag(TutorialWeakSpotDrillScope.project)
                        Text("All \(subjectName) Tutorials (\(pool.subjectWeakCount))").tag(TutorialWeakSpotDrillScope.subject)
                    }
                    .pickerStyle(.inline)

                    if activePoolCount == 0 {
                        Label(
                            "No Stuck or Revisit items in this scope yet. Flag tricky problems in Problems & Mastery first.",
                            systemImage: "info.circle"
                        )
                        .font(.caption)
                        .foregroundStyle(.orange)
                    }
                }

                Section("Drill Length & Difficulty") {
                    Picker("Target Session", selection: $maxProblems) {
                        Text("Quick 10 min (up to 4)").tag(4)
                        Text("Focused 15 min (up to 6)").tag(6)
                        Text("Deep 25 min (up to 8)").tag(8)
                    }
                    .pickerStyle(.segmented)

                    Picker("Difficulty", selection: $difficulty) {
                        ForEach(TutorialPracticeDifficulty.allCases) { item in
                            Text(item.label).tag(item)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                Section("Coaching Options") {
                    Picker("Mode", selection: $coachingMode) {
                        ForEach(TutorialCoachingMode.allCases) { item in
                            Text(item.displayName).tag(item)
                        }
                    }
                    TextField("Learner Name (optional)", text: $learnerName)
                        .textInputAutocapitalization(.words)
                        .autocorrectionDisabled()
                }

                if let errorMessage, !errorMessage.isEmpty {
                    Section {
                        Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(MeekerTheme.coral)
                            .accessibilityIdentifier("weakSpotDrillError")
                    }
                }

                Section {
                    Button {
                        guard !isLaunching else { return }
                        errorMessage = nil
                        isLaunching = true
                        let trimmed = learnerName.trimmingCharacters(in: .whitespacesAndNewlines)
                        Task {
                            defer { isLaunching = false }
                            do {
                                try await onLaunch(
                                    scope,
                                    maxProblems,
                                    difficulty,
                                    trimmed.isEmpty ? nil : trimmed,
                                    coachingMode
                                )
                                dismiss()
                            } catch {
                                MeekerHaptics.warning()
                                errorMessage = "Weak-spot drill failed: \(error.localizedDescription)"
                            }
                        }
                    } label: {
                        HStack {
                            Spacer()
                            if isLaunching {
                                ProgressView().tint(.white)
                            } else {
                                Image(systemName: "flame.fill")
                            }
                            Text(isLaunching
                                ? "Launching Weak-Spot Drill…"
                                : "Build \(min(maxProblems, max(1, activePoolCount)))-Problem Weak-Spot Drill")
                                .font(.headline)
                            Spacer()
                        }
                    }
                    .listRowBackground(activePoolCount > 0 ? Color.orange : Color.secondary.opacity(0.35))
                    .foregroundStyle(.white)
                    .disabled(isLaunching || activePoolCount == 0)
                }
            }
            .navigationTitle("Drill Weak Spots")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .presentationDetents([.large])
    }
}

// MARK: - Course Mastery Hub Card (Wave 2, Feature #3)

struct IdentifiableLiveTutorContext: Identifiable {
    let context: LiveTutorialContext
    var id: String { "\(context.reportId)::\(context.variantId ?? "active")::\(context.problemId ?? "p0")" }
}

struct WorkspaceCourseMasteryCard: View {
    @Environment(MeekerAppModel.self) private var appModel: MeekerAppModel?

    let reportId: String
    let projectTitle: String

    @State private var showDrillSheet = false
    @State private var liveTutorContext: LiveTutorialContext?
    @State private var isLaunchingCramSheet = false
    @State private var cramSheetError: String?

    private var report: WhitePaperReport? {
        appModel?.whitePaperReports[reportId]
    }

    private var snapshot: ProjectTutorialMasterySnapshot? {
        report?.tutorialMasterySnapshot()
    }

    var body: some View {
        if let snap = snapshot {
            VStack(alignment: .leading, spacing: 11) {
                HStack(alignment: .center, spacing: 8) {
                    Image(systemName: "graduationcap.fill")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(width: 30, height: 30)
                        .background(TutorialStudioPalette.teal, in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                    VStack(alignment: .leading, spacing: 1.5) {
                        Text(snap.learnerName.map { "\($0)’s Course Mastery" } ?? "Course Mastery Hub")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.primary)
                        Text("\(snap.tutorialCount) \(snap.tutorialCount == 1 ? "tutorial" : "tutorials") · \(snap.mastered)/\(snap.totalProblems) Got It")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 4)

                    Text("\(snap.readinessPercent)%")
                        .font(.subheadline.monospacedDigit().bold())
                        .foregroundStyle(snap.readinessPercent >= 80 ? MeekerTheme.sage : TutorialStudioPalette.teal)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(TutorialStudioPalette.teal.opacity(0.12), in: Capsule())
                }

                // Segmented Mastery Progress Bar
                GeometryReader { geo in
                    let total = max(1, snap.totalProblems)
                    let mW = geo.size.width * CGFloat(snap.mastered) / CGFloat(total)
                    let rW = geo.size.width * CGFloat(snap.revisit) / CGFloat(total)
                    let sW = geo.size.width * CGFloat(snap.stuck) / CGFloat(total)
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.primary.opacity(0.08))
                        HStack(spacing: 1) {
                            if mW > 0 { Rectangle().fill(MeekerTheme.sage).frame(width: mW) }
                            if rW > 0 { Rectangle().fill(Color.orange).frame(width: rW) }
                            if sW > 0 { Rectangle().fill(Color.red).frame(width: sW) }
                        }
                        .clipShape(Capsule())
                    }
                }
                .frame(height: 8)

                HStack(spacing: 10) {
                    legendDot(color: MeekerTheme.sage, text: "\(snap.mastered) Got It")
                    legendDot(color: .orange, text: "\(snap.revisit) Revisit")
                    legendDot(color: .red, text: "\(snap.stuck) Stuck")
                    Spacer()
                }

                // Synced student check-in notes from Student Study Portal
                if !snap.flaggedNotes.isEmpty {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(snap.flaggedNotes.prefix(2)) { noteItem in
                            HStack(alignment: .top, spacing: 6) {
                                Image(systemName: noteItem.status == .stuck ? "exclamationmark.bubble.fill" : "text.bubble.fill")
                                    .font(.caption2)
                                    .foregroundStyle(noteItem.status == .stuck ? .red : .orange)
                                    .padding(.top, 2)
                                Text("\(noteItem.problemId.uppercased()): \(noteItem.note)")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }

                // Quick-Launch Study Actions
                HStack(spacing: 8) {
                    Button {
                        MeekerHaptics.lightTap()
                        showDrillSheet = true
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "flame.fill")
                            Text(snap.weakSpotCount > 0 ? "Drill (\(snap.weakSpotCount))" : "Drill")
                                .lineLimit(1)
                        }
                        .font(.caption.weight(.bold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8.5)
                        .background(
                            (snap.weakSpotCount > 0 ? Color.orange : Color.secondary).opacity(snap.weakSpotCount > 0 ? 0.16 : 0.1),
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                        )
                        .foregroundStyle(snap.weakSpotCount > 0 ? Color.orange : Color.secondary)
                    }
                    .buttonStyle(.plain)
                    .disabled(snap.weakSpotCount == 0)

                    Button {
                        guard !isLaunchingCramSheet else { return }
                        MeekerHaptics.lightTap()
                        cramSheetError = nil
                        isLaunchingCramSheet = true
                        Task {
                            defer { isLaunchingCramSheet = false }
                            guard let appModel else {
                                MeekerHaptics.warning()
                                cramSheetError = "Cram sheet failed: App model unavailable."
                                return
                            }
                            do {
                                _ = try await appModel.generateTutorialExamCramSheet(
                                    reportId: reportId,
                                    scope: "project",
                                    learnerName: snap.learnerName
                                )
                                MeekerHaptics.actionApproved()
                            } catch {
                                MeekerHaptics.warning()
                                let message = "Cram sheet failed: \(error.localizedDescription)"
                                cramSheetError = message
                                appModel.showToast(message)
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            if isLaunchingCramSheet {
                                ProgressView().controlSize(.mini)
                            } else {
                                Image(systemName: "doc.plaintext.fill")
                            }
                            Text(snap.hasCramSheet ? "Update Cram" : "Cram Sheet")
                                .lineLimit(1)
                        }
                        .font(.caption.weight(.bold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8.5)
                        .background(TutorialStudioPalette.teal.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .foregroundStyle(TutorialStudioPalette.teal)
                    }
                    .buttonStyle(.plain)
                    .disabled(isLaunchingCramSheet)

                    Button {
                        MeekerHaptics.lightTap()
                        liveTutorContext = LiveTutorialContext(
                            reportId: reportId,
                            variantId: snap.latestVariantId,
                            problemId: nil,
                            tutorialTitle: projectTitle,
                            autoStartCamera: true
                        )
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "video.bubble.fill")
                            Text("Live Tutor")
                                .lineLimit(1)
                        }
                        .font(.caption.weight(.bold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8.5)
                        .background(TutorialStudioPalette.teal, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                }

                if let cramSheetError, !cramSheetError.isEmpty {
                    Label(cramSheetError, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption2)
                        .foregroundStyle(MeekerTheme.coral)
                        .accessibilityIdentifier("cramSheetError")
                }
            }
            .padding(14)
            .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(TutorialStudioPalette.teal.opacity(0.24), lineWidth: 1)
            )
            .sheet(isPresented: $showDrillSheet) {
                let pool = TutorialWeakSpotPoolSummary(
                    variantWeakCount: snap.weakSpotCount,
                    projectWeakCount: snap.weakSpotCount,
                    subjectWeakCount: snap.weakSpotCount,
                    stuckCount: snap.stuck,
                    revisitCount: snap.revisit
                )
                TutorialWeakSpotDrillSheet(
                    subjectName: snap.primarySubject.shortName,
                    pool: pool,
                    defaultLearnerName: snap.learnerName,
                    defaultCoachingMode: .tutor
                ) { scope, maxProblems, difficulty, learner, coaching in
                    guard let appModel else { throw URLError(.unknown) }
                    _ = try await appModel.generateTutorialWeakSpotsDrill(
                        reportId: reportId,
                        variantId: snap.latestVariantId,
                        scope: scope,
                        maxProblems: maxProblems,
                        difficulty: difficulty,
                        learnerName: learner,
                        coachingMode: coaching
                    )
                    MeekerHaptics.actionApproved()
                }
            }
            .fullScreenCover(item: Binding(
                get: { liveTutorContext.map { IdentifiableLiveTutorContext(context: $0) } },
                set: { if $0 == nil { liveTutorContext = nil } }
            )) { wrapped in
                if let appModel {
                    LiveCompanionSheet(model: appModel, tutorialContext: wrapped.context)
                }
            }
        }
    }

    private func legendDot(color: Color, text: String) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 6.5, height: 6.5)
            Text(text)
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - Course / Collection & Exam Countdown Sheet (Pillar 2)

struct ProjectCourseCollectionSheet: View {
    @Environment(\.dismiss) private var dismiss

    let item: ActionItem
    let existingCollections: [String]
    let onSave: (String?, String?, String?) -> Void

    @State private var collectionName: String
    @State private var hasTargetDate: Bool
    @State private var targetDate: Date
    @State private var targetDateLabel: String

    init(
        item: ActionItem,
        existingCollections: [String],
        onSave: @escaping (String?, String?, String?) -> Void
    ) {
        self.item = item
        self.existingCollections = existingCollections
        self.onSave = onSave
        _collectionName = State(initialValue: item.collectionName ?? "")
        if let raw = item.targetDate, let parsed = Self.parseYMD(raw) {
            _hasTargetDate = State(initialValue: true)
            _targetDate = State(initialValue: parsed)
        } else {
            _hasTargetDate = State(initialValue: false)
            _targetDate = State(initialValue: Calendar.current.date(byAdding: .day, value: 7, to: Date()) ?? Date())
        }
        _targetDateLabel = State(initialValue: item.targetDateLabel ?? "Final Exam")
    }

    private static func parseYMD(_ raw: String) -> Date? {
        let parts = raw.prefix(10).split(separator: "-")
        guard parts.count == 3, let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]) else { return nil }
        return Calendar.current.date(from: DateComponents(year: y, month: m, day: d))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Course or Collection") {
                    TextField("e.g. Math 22, Physics 101, Q1 Roadmap", text: $collectionName)
                        .textInputAutocapitalization(.words)
                    if !existingCollections.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(existingCollections, id: \.self) { name in
                                    Button(name) {
                                        MeekerHaptics.lightTap()
                                        collectionName = name
                                    }
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(
                                        (collectionName.caseInsensitiveCompare(name) == .orderedSame
                                         ? TutorialStudioPalette.teal : Color.primary.opacity(0.08)),
                                        in: Capsule()
                                    )
                                    .foregroundStyle(collectionName.caseInsensitiveCompare(name) == .orderedSame ? .white : .primary)
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }

                Section("Target Date / Exam Countdown") {
                    Toggle("Track Target Date", isOn: $hasTargetDate)
                        .tint(TutorialStudioPalette.teal)
                    if hasTargetDate {
                        TextField("Label (e.g. Final Exam, Midterm, Launch)", text: $targetDateLabel)
                            .textInputAutocapitalization(.words)
                        DatePicker("Target Date", selection: $targetDate, displayedComponents: .date)
                    }
                }

                if item.collectionName != nil || item.targetDate != nil {
                    Section {
                        Button("Clear Course & Target Date", role: .destructive) {
                            onSave(nil, nil, nil)
                            dismiss()
                        }
                    }
                }
            }
            .navigationTitle("Course & Target Date")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let ymd = hasTargetDate ? DateFormatting.ymdString(targetDate) : nil
                        let label = hasTargetDate ? targetDateLabel.trimmingCharacters(in: .whitespacesAndNewlines) : nil
                        onSave(collectionName.trimmingCharacters(in: .whitespacesAndNewlines), ymd, label)
                        MeekerHaptics.actionApproved()
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

// MARK: - Today Proactive Study Sprint Card (Pillar 4)

struct TodayStudySprintCard: View {
    @Bindable var model: MeekerAppModel
    let nudge: StudyReviewNudge

    @State private var liveTutorContext: LiveTutorialContext?
    @State private var isLoadingAudio = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(TutorialStudioPalette.teal.opacity(0.14))
                        .frame(width: 36, height: 36)
                    Image(systemName: "graduationcap.fill")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(TutorialStudioPalette.teal)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(nudge.collectionName ?? nudge.projectTitle)
                        .font(.subheadline.weight(.bold))
                        .lineLimit(1)
                    Text(nudge.headline)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                if nudge.readinessPercent > 0 {
                    Text("\(nudge.readinessPercent)%")
                        .font(.caption.monospacedDigit().bold())
                        .foregroundStyle(TutorialStudioPalette.teal)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(TutorialStudioPalette.teal.opacity(0.12), in: Capsule())
                }
            }

            if let note = nudge.topStudentNote, !note.isEmpty {
                HStack(spacing: 5) {
                    Image(systemName: "exclamationmark.bubble.fill")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                    Text("Flagged: \(note)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            HStack(spacing: 8) {
                Button {
                    MeekerHaptics.lightTap()
                    if let target = model.actionItems.first(where: { $0.id == nudge.actionItemId }) {
                        model.openProject(target)
                    }
                } label: {
                    Label("Open Project", systemImage: "folder.fill")
                        .font(.caption.weight(.bold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .foregroundStyle(.primary)
                }
                .buttonStyle(.plain)

                if let rid = nudge.reportId,
                   let variant = model.whitePaperReports[rid]?.tutorialVariants?.first(where: { $0.id == nudge.latestVariantId }) {
                    Button {
                        MeekerHaptics.lightTap()
                        Task {
                            isLoadingAudio = true
                            defer { isLoadingAudio = false }
                            AudioBriefPlayer.shared.togglePlayFile(
                                id: "tutorial-audio-\(variant.id)",
                                loadLocalFile: {
                                    try await model.prepareLocalTutorialAudioWalkthrough(
                                        reportId: rid,
                                        variant: variant,
                                        focusWeakSpots: true
                                    )
                                }
                            )
                        }
                    } label: {
                        HStack(spacing: 4) {
                            if isLoadingAudio {
                                ProgressView().controlSize(.mini)
                            } else {
                                Image(systemName: "headphones")
                            }
                            Text("Audio")
                        }
                        .font(.caption.weight(.bold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(MeekerTheme.amber.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .foregroundStyle(MeekerTheme.amber)
                    }
                    .buttonStyle(.plain)
                    .disabled(isLoadingAudio)
                }

                if let rid = nudge.reportId {
                    Button {
                        MeekerHaptics.lightTap()
                        liveTutorContext = LiveTutorialContext(
                            reportId: rid,
                            variantId: nudge.latestVariantId,
                            problemId: nil,
                            tutorialTitle: nudge.projectTitle,
                            autoStartCamera: true
                        )
                    } label: {
                        Label("Live Tutor", systemImage: "video.bubble.fill")
                            .font(.caption.weight(.bold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .background(TutorialStudioPalette.teal, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(13)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .stroke(TutorialStudioPalette.teal.opacity(0.22), lineWidth: 1)
        )
        .fullScreenCover(item: Binding(
            get: { liveTutorContext.map { IdentifiableLiveTutorContext(context: $0) } },
            set: { if $0 == nil { liveTutorContext = nil } }
        )) { wrapped in
            LiveCompanionSheet(model: model, tutorialContext: wrapped.context)
        }
    }
}

// MARK: - Cross-Platform File & URL Drop Helper (Pillar 5)

enum MeekerDropReceiver {
    @MainActor
    final class BatchCoordinator {
        private var collector: ExternalDropBatchCollector
        private let onURLs: @MainActor ([URL]) -> Void

        init(totalCount: Int, onURLs: @escaping @MainActor ([URL]) -> Void) {
            self.collector = ExternalDropBatchCollector(totalCount: totalCount)
            self.onURLs = onURLs
        }

        func resolve(index: Int, url: URL?) {
            guard let batch = collector.resolve(index: index, url: url), !batch.isEmpty else {
                return
            }
            onURLs(batch)
        }
    }

    static func directURLTypeIdentifier(for provider: NSItemProvider) -> String? {
        if provider.hasItemConformingToTypeIdentifier("public.file-url") {
            return "public.file-url"
        }
        if provider.hasItemConformingToTypeIdentifier("public.url") {
            return "public.url"
        }
        return nil
    }

    static func decodeDroppedURL(from item: NSSecureCoding?) -> URL? {
        if let url = item as? URL {
            return url
        }
        if let nsurl = item as? NSURL {
            return nsurl as URL
        }
        if let data = item as? Data {
            if let str = String(data: data, encoding: .utf8)?
                .replacingOccurrences(of: "\u{0000}", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines),
               !str.isEmpty,
               let parsed = URL(string: str) {
                return parsed
            }
            if let direct = URL(dataRepresentation: data, relativeTo: nil), direct.isFileURL {
                return direct
            }
        }
        if let str = item as? String {
            let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, let parsed = URL(string: trimmed) {
                return parsed
            }
        }
        return nil
    }

    @MainActor
    static func loadDirectURL(
        from provider: NSItemProvider,
        typeIdentifier: String,
        index: Int,
        coordinator: BatchCoordinator
    ) {
        provider.loadItem(forTypeIdentifier: typeIdentifier, options: nil) { item, _ in
            let resolvedURL = Self.decodeDroppedURL(from: item)
            Task { @MainActor in
                coordinator.resolve(index: index, url: resolvedURL)
            }
        }
    }

    @MainActor
    static func handleDrop(
        providers: [NSItemProvider],
        onURLs: @escaping @MainActor ([URL]) -> Void
    ) -> Bool {
        let supported: [(provider: NSItemProvider, typeIdentifier: String)] = providers.compactMap { provider in
            guard let typeIdentifier = directURLTypeIdentifier(for: provider) else {
                return nil
            }
            return (provider, typeIdentifier)
        }
        let batch = Array(supported.prefix(CaptureStagedAttachment.maxAttachments))
        guard !batch.isEmpty else { return false }

        let coordinator = BatchCoordinator(totalCount: batch.count, onURLs: onURLs)
        for (index, entry) in batch.enumerated() {
            loadDirectURL(
                from: entry.provider,
                typeIdentifier: entry.typeIdentifier,
                index: index,
                coordinator: coordinator
            )
        }
        return true
    }
}
