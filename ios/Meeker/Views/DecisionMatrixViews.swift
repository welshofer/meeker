import MeekerCore
import SwiftUI
import UIKit

// MARK: - Presentation & Palette

struct DecisionMatrixPresentation: Identifiable, Sendable, Hashable {
    let reportId: String
    let variant: DecisionMatrixVariant

    var id: String { "\(reportId)::\(variant.id)" }
}

enum DecisionMatrixPalette {
    /// Warm bronze-gold accent distinct from White Paper amber and Slides gold.
    static let accent = Color(red: 0.68, green: 0.38, blue: 0.08)
}

private struct DecisionMatrixShareFile: Identifiable {
    let id = UUID()
    let url: URL
}

private struct DecisionCellDetailSelection: Identifiable {
    let id = UUID()
    let optionName: String
    let criterionName: String
    let cell: DecisionCell
}

// MARK: - Native Interactive Weighted Decision Matrix Workbench Sheet

struct DecisionMatrixWorkbenchSheet: View {
    @Environment(MeekerAppModel.self) private var appModel: MeekerAppModel?
    @Environment(\.dismiss) private var dismiss

    let reportId: String
    let variant: DecisionMatrixVariant
    let onShareLink: (() -> Void)?

    @State private var payload: DecisionMatrixPayloadResponse?
    @State private var loadError: String?
    @State private var isLoading = true

    @State private var weightsByCriterion: [String: Double] = [:]
    @State private var activeDealbreakers: Set<String> = []
    @State private var selectedCellDetail: DecisionCellDetailSelection?
    @State private var isCommittingActions = false
    @State private var isExportingMemo = false
    @State private var activeChainTarget: String?
    @State private var shareFile: DecisionMatrixShareFile?
    @State private var alertMessage: String?

    init(
        reportId: String,
        variant: DecisionMatrixVariant,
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
                                .fill(DecisionMatrixPalette.accent.opacity(0.15))
                                .frame(width: 68, height: 68)
                            Image(systemName: "scale.3d")
                                .font(.system(size: 28, weight: .semibold))
                                .foregroundStyle(DecisionMatrixPalette.accent)
                        }
                        Text("Loading Decision Workbench…")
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
                        Text("Could Not Open Decision Matrix")
                            .font(.headline.weight(.bold))
                        Text(loadError)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 24)
                        Button("Retry") {
                            Task { await loadMatrix() }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(DecisionMatrixPalette.accent)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let spec = payload?.spec {
                    workbenchBody(spec: spec)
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
                    Menu {
                        Button {
                            Task { await exportDecisionMemoPDF() }
                        } label: {
                            Label("Export 1-Page Decision Memo PDF", systemImage: "doc.richtext")
                        }
                        Button {
                            resetWeights()
                        } label: {
                            Label("Reset Default Weights", systemImage: "arrow.counterclockwise")
                        }
                        if let onShareLink {
                            Divider()
                            Button {
                                MeekerHaptics.lightTap()
                                onShareLink()
                            } label: {
                                Label("Share Interactive Web Matrix", systemImage: "link")
                            }
                        }
                    } label: {
                        if isExportingMemo {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "square.and.arrow.up")
                        }
                    }
                    .disabled(isExportingMemo)
                }
            }
            .sheet(item: $selectedCellDetail) { detail in
                NavigationStack {
                    List {
                        Section("Score & Metric") {
                            LabeledContent("Option", value: detail.optionName)
                            LabeledContent("Criterion", value: detail.criterionName)
                            LabeledContent("Value", value: detail.cell.displayValue)
                            LabeledContent("Normalized Score", value: String(format: "%.1f / 10", detail.cell.score))
                            LabeledContent("Confidence", value: detail.cell.confidence.capitalized)
                        }
                        Section("Grounded Evidence") {
                            Text(detail.cell.note)
                                .font(.body)
                            if let src = detail.cell.sourceRef, !src.isEmpty {
                                Label(src, systemImage: "book.closed")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .navigationTitle("Cell Evidence")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Close") { selectedCellDetail = nil }
                        }
                    }
                }
                .presentationDetents([.medium])
            }
            .sheet(item: $shareFile) { wrapped in
                PDFActivityShareSheet(url: wrapped.url)
                    .presentationDetents([.medium, .large])
            }
            .alert("Decision Workbench", isPresented: Binding(
                get: { alertMessage != nil },
                set: { if !$0 { alertMessage = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(alertMessage ?? "")
            }
            .task(id: "\(reportId)|\(variant.id)") {
                await loadMatrix()
            }
        }
    }

    // MARK: - Live On-Device Weighted Scoring & Sensitivity Flip

    private func liveRankedOptions(for spec: DecisionMatrixSpec) -> [(option: DecisionOption, score: Double, disqualified: Bool, disqualifiedBy: [String])] {
        let cellMap = Dictionary(uniqueKeysWithValues: spec.cells.map { ("\($0.optionId)::\($0.criterionId)", $0) })
        let totalWeight = max(1.0, spec.criteria.reduce(0.0) { $0 + (weightsByCriterion[$1.id] ?? $1.weight) })

        let scored = spec.options.map { opt -> (option: DecisionOption, score: Double, disqualified: Bool, disqualifiedBy: [String]) in
            var weighted = 0.0
            var dq: [String] = []
            for crit in spec.criteria {
                let w = (weightsByCriterion[crit.id] ?? crit.weight) / totalWeight
                let cell = cellMap["\(opt.id)::\(crit.id)"]
                let s = max(0, min(10, cell?.score ?? 5))
                weighted += (s * 10.0) * w
                if activeDealbreakers.contains(crit.id) {
                    if (crit.direction == "pass_fail" && cell?.passed == false) || (cell != nil && cell!.score < 4.0) {
                        dq.append(crit.name)
                    }
                }
            }
            return (opt, (weighted * 10).rounded() / 10, !dq.isEmpty, dq)
        }
        return scored.sorted { lhs, rhs in
            if lhs.disqualified != rhs.disqualified { return !lhs.disqualified }
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.option.name < rhs.option.name
        }
    }

    @ViewBuilder
    private func workbenchBody(spec: DecisionMatrixSpec) -> some View {
        let ranked = liveRankedOptions(for: spec)
        let cellMap = Dictionary(uniqueKeysWithValues: spec.cells.map { ("\($0.optionId)::\($0.criterionId)", $0) })
        let totalWeight = max(1.0, spec.criteria.reduce(0.0) { $0 + (weightsByCriterion[$1.id] ?? $1.weight) })

        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // Question & Executive Summary
                VStack(alignment: .leading, spacing: 6) {
                    Text("DECISION QUESTION")
                        .font(.caption2.weight(.heavy))
                        .foregroundStyle(DecisionMatrixPalette.accent)
                    Text(spec.decisionQuestion)
                        .font(.headline.weight(.bold))
                    Text(spec.executiveSummary)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))

                // Live Ranking Bars
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("Live Option Ranking")
                            .font(.headline.weight(.bold))
                        Spacer()
                        if ranked.count >= 2 && !ranked[0].disqualified && !ranked[1].disqualified {
                            let margin = max(0, ranked[0].score - ranked[1].score)
                            Text(String(format: "+%.1f pt lead", margin))
                                .font(.caption.weight(.bold))
                                .foregroundStyle(DecisionMatrixPalette.accent)
                        }
                    }

                    ForEach(Array(ranked.enumerated()), id: \.element.option.id) { idx, row in
                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                Text("#\(idx + 1)")
                                    .font(.caption.weight(.black))
                                    .foregroundStyle(idx == 0 && !row.disqualified ? DecisionMatrixPalette.accent : .secondary)
                                Text(row.option.name)
                                    .font(.subheadline.weight(.bold))
                                    .strikethrough(row.disqualified)
                                Spacer()
                                Text(String(format: "%.1f", row.score))
                                    .font(.subheadline.monospacedDigit().weight(.heavy))
                                    .foregroundStyle(row.disqualified ? MeekerTheme.coral : (idx == 0 ? DecisionMatrixPalette.accent : .primary))
                            }
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    Capsule().fill(MeekerTheme.groupedBackground)
                                    Capsule()
                                        .fill(row.disqualified ? MeekerTheme.coral.opacity(0.45) : (idx == 0 ? DecisionMatrixPalette.accent : Color.secondary.opacity(0.55)))
                                        .frame(width: max(8, geo.size.width * CGFloat(min(100, max(0, row.score))) / 100.0))
                                        .animation(.snappy(duration: 0.2), value: row.score)
                                }
                            }
                            .frame(height: 10)
                            if row.disqualified {
                                Text("Filtered by dealbreaker: \(row.disqualifiedBy.joined(separator: ", "))")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(MeekerTheme.coral)
                            }
                        }
                    }

                    if let flip = payload?.evaluation.topFlip {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "arrow.triangle.swap")
                                .foregroundStyle(MeekerTheme.amber)
                                .padding(.top, 2)
                            Text(flip.explanation)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(MeekerTheme.amber.opacity(0.11), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                }
                .padding(16)
                .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))

                // Interactive Weight Sliders & Dealbreaker Toggles
                VStack(alignment: .leading, spacing: 12) {
                    Text("Criterion Weights & Dealbreakers")
                        .font(.headline.weight(.bold))
                    ForEach(spec.criteria) { crit in
                        let rawW = weightsByCriterion[crit.id] ?? crit.weight
                        let sharePct = Int(((rawW / totalWeight) * 100).rounded())
                        let isDB = activeDealbreakers.contains(crit.id)
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(crit.name)
                                    .font(.subheadline.weight(.semibold))
                                Spacer()
                                Button {
                                    MeekerHaptics.lightTap()
                                    if isDB { activeDealbreakers.remove(crit.id) } else { activeDealbreakers.insert(crit.id) }
                                } label: {
                                    Text(isDB ? "Dealbreaker ON" : "Dealbreaker")
                                        .font(.caption2.weight(.bold))
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3)
                                        .background(isDB ? MeekerTheme.coral.opacity(0.16) : MeekerTheme.groupedBackground, in: Capsule())
                                        .foregroundStyle(isDB ? MeekerTheme.coral : .secondary)
                                }
                                .buttonStyle(.plain)
                                Text("\(sharePct)%")
                                    .font(.caption.monospacedDigit().weight(.bold))
                                    .foregroundStyle(DecisionMatrixPalette.accent)
                                    .frame(width: 36, alignment: .trailing)
                            }
                            Slider(
                                value: Binding(
                                    get: { weightsByCriterion[crit.id] ?? crit.weight },
                                    set: { weightsByCriterion[crit.id] = $0 }
                                ),
                                in: 0...100,
                                step: 5
                            )
                            .tint(DecisionMatrixPalette.accent)
                        }
                    }
                }
                .padding(16)
                .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))

                // Side-by-Side Comparison Grid (tap any cell for grounded citation popover)
                VStack(alignment: .leading, spacing: 10) {
                    Text("Evidence Matrix (Tap any cell for citations)")
                        .font(.headline.weight(.bold))
                    ScrollView(.horizontal, showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 8) {
                                Text("Criterion")
                                    .font(.caption.weight(.bold))
                                    .frame(width: 130, alignment: .leading)
                                ForEach(spec.options) { opt in
                                    Text(opt.name)
                                        .font(.caption.weight(.bold))
                                        .lineLimit(2)
                                        .frame(width: 132, alignment: .leading)
                                }
                            }
                            .padding(.bottom, 4)
                            Divider()
                            ForEach(spec.criteria) { crit in
                                HStack(alignment: .top, spacing: 8) {
                                    Text(crit.name)
                                        .font(.caption.weight(.semibold))
                                        .frame(width: 130, alignment: .leading)
                                    ForEach(spec.options) { opt in
                                        let cell = cellMap["\(opt.id)::\(crit.id)"]
                                        Button {
                                            if let cell {
                                                MeekerHaptics.lightTap()
                                                selectedCellDetail = DecisionCellDetailSelection(
                                                    optionName: opt.name,
                                                    criterionName: crit.name,
                                                    cell: cell
                                                )
                                            }
                                        } label: {
                                            VStack(alignment: .leading, spacing: 3) {
                                                Text(cell?.displayValue ?? "—")
                                                    .font(.caption.weight(.bold))
                                                    .foregroundStyle(.primary)
                                                    .lineLimit(1)
                                                Text(String(format: "%.1f/10", cell?.score ?? 5))
                                                    .font(.caption2.monospacedDigit().weight(.semibold))
                                                    .foregroundStyle(scoreColor(cell?.score ?? 5))
                                            }
                                            .padding(8)
                                            .frame(width: 132, alignment: .leading)
                                            .background(MeekerTheme.groupedBackground, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(16)
                .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))

                // Unknowns & Commit Actions to Today
                if !spec.unknowns.isEmpty || !spec.recommendedActions.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        if !spec.unknowns.isEmpty {
                            Text("Key Unknowns to Verify")
                                .font(.headline.weight(.bold))
                            ForEach(spec.unknowns, id: \.self) { unk in
                                Label(unk, systemImage: "questionmark.circle")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        if !spec.recommendedActions.isEmpty {
                            Divider()
                            Text("Recommended Next Steps")
                                .font(.headline.weight(.bold))
                            ForEach(spec.recommendedActions, id: \.self) { act in
                                Label(act, systemImage: "checkmark.circle")
                                    .font(.caption)
                            }
                            Button {
                                Task { await commitActionsToToday() }
                            } label: {
                                HStack {
                                    if isCommittingActions {
                                        ProgressView().tint(.white)
                                    } else {
                                        Image(systemName: "checklist.checked")
                                        Text("Commit \(spec.recommendedActions.count) Actions to Today")
                                            .font(.subheadline.weight(.bold))
                                    }
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(DecisionMatrixPalette.accent, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .foregroundStyle(.white)
                            }
                            .buttonStyle(.plain)
                            .disabled(isCommittingActions)
                        }
                    }
                    .padding(16)
                    .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }

                // Cross-Studio Chaining (Live Weighted Verdict -> Executive Memo or Pitch Deck)
                VStack(alignment: .leading, spacing: 10) {
                    Text("Chain to Next Studio")
                        .font(.headline.weight(.bold))
                    Text("Carry your live weighted ranking, dealbreakers, and criteria trade-offs straight into Document Studio or Slides Studio.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 10) {
                        Button {
                            Task { await chainToExecutiveMemo(spec: spec, ranked: ranked) }
                        } label: {
                            HStack(spacing: 6) {
                                if activeChainTarget == "memo" {
                                    ProgressView().controlSize(.small).tint(.white)
                                } else {
                                    Image(systemName: "doc.richtext.fill")
                                }
                                Text("Executive Memo")
                                    .font(.caption.weight(.bold))
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 11)
                            .background(PeerArtifactPalette.accent(for: .googleDoc), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .foregroundStyle(.white)
                        }
                        .buttonStyle(.plain)
                        .disabled(activeChainTarget != nil)

                        Button {
                            Task { await chainToPitchDeck(spec: spec, ranked: ranked) }
                        } label: {
                            HStack(spacing: 6) {
                                if activeChainTarget == "slides" {
                                    ProgressView().controlSize(.small).tint(.white)
                                } else {
                                    Image(systemName: "rectangle.stack.fill")
                                }
                                Text("Pitch Deck")
                                    .font(.caption.weight(.bold))
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 11)
                            .background(PeerArtifactPalette.accent(for: .slides), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .foregroundStyle(.white)
                        }
                        .buttonStyle(.plain)
                        .disabled(activeChainTarget != nil)
                    }
                }
                .padding(16)
                .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .padding(16)
        }
    }

    private func scoreColor(_ score: Double) -> Color {
        if score >= 8 { return MeekerTheme.sheetsGreen }
        if score >= 5.5 { return DecisionMatrixPalette.accent }
        return MeekerTheme.coral
    }

    private func loadMatrix() async {
        guard let appModel else {
            loadError = "App model unavailable."
            isLoading = false
            return
        }
        isLoading = true
        loadError = nil
        do {
            let loaded = try await appModel.fetchDecisionMatrixPayload(reportId: reportId, variantId: variant.id)
            payload = loaded
            weightsByCriterion = Dictionary(uniqueKeysWithValues: loaded.spec.criteria.map { ($0.id, $0.weight) })
            activeDealbreakers = Set(loaded.spec.criteria.filter { $0.isDealbreaker == true }.map(\.id))
            isLoading = false
        } catch {
            loadError = error.localizedDescription
            isLoading = false
        }
    }

    private func resetWeights() {
        guard let spec = payload?.spec else { return }
        weightsByCriterion = Dictionary(uniqueKeysWithValues: spec.criteria.map { ($0.id, $0.weight) })
        activeDealbreakers = Set(spec.criteria.filter { $0.isDealbreaker == true }.map(\.id))
    }

    private func commitActionsToToday() async {
        guard let appModel, let spec = payload?.spec else { return }
        isCommittingActions = true
        defer { isCommittingActions = false }
        do {
            let res = try await appModel.commitDecisionMatrixActions(
                reportId: reportId,
                variantId: variant.id,
                selectedActions: spec.recommendedActions
            )
            MeekerHaptics.actionApproved()
            alertMessage = "Added \(res.createdCount) action items to your Today queue!"
        } catch {
            alertMessage = "Could not commit actions: \(error.localizedDescription)"
        }
    }

    private func exportDecisionMemoPDF() async {
        guard let appModel else { return }
        isExportingMemo = true
        defer { isExportingMemo = false }
        do {
            let data = try await appModel.downloadDecisionMatrixMemoHTML(reportId: reportId, variantId: variant.id)
            let html = String(decoding: data, as: UTF8.self)
            let pdfURL = try await ResearchPDFExporter.exportRawHTMLToPDF(
                html: html,
                documentTitle: "\(variant.title) — Decision Memo",
                headerLabel: "Executive Decision Memo"
            )
            shareFile = DecisionMatrixShareFile(url: pdfURL)
        } catch {
            alertMessage = "Export failed: \(error.localizedDescription)"
        }
    }

    private func chainToExecutiveMemo(
        spec: DecisionMatrixSpec,
        ranked: [(option: DecisionOption, score: Double, disqualified: Bool, disqualifiedBy: [String])]
    ) async {
        guard let appModel else { return }
        guard let report = appModel.whitePaperReports[reportId] else {
            alertMessage = "Project report is still loading. Try again in a moment."
            return
        }
        activeChainTarget = "memo"
        defer { activeChainTarget = nil }
        let mapped = ranked.map {
            StudioChainPromptBuilder.RankedDecisionOption(
                name: $0.option.name,
                score: $0.score,
                disqualified: $0.disqualified,
                disqualifiedBy: $0.disqualifiedBy
            )
        }
        let instructions = StudioChainPromptBuilder.decisionMatrixToMemoInstructions(
            spec: spec,
            rankedOptions: mapped,
            weightsByCriterion: weightsByCriterion,
            activeDealbreakers: activeDealbreakers
        )
        do {
            _ = try await appModel.exportWhitePaperToGoogleDocs(
                report: report,
                templateKind: .executiveMemo,
                instructions: instructions
            )
            MeekerHaptics.actionApproved()
            let winner = ranked.first(where: { !$0.disqualified })?.option.name ?? variant.winnerName ?? "top option"
            alertMessage = "Executive Memo drafted for \"\(winner)\" in Document Studio!"
        } catch {
            alertMessage = "Could not draft Executive Memo: \(error.localizedDescription)"
        }
    }

    private func chainToPitchDeck(
        spec: DecisionMatrixSpec,
        ranked: [(option: DecisionOption, score: Double, disqualified: Bool, disqualifiedBy: [String])]
    ) async {
        guard let appModel else { return }
        guard let report = appModel.whitePaperReports[reportId] else {
            alertMessage = "Project report is still loading. Try again in a moment."
            return
        }
        guard let item = appModel.actionItems.first(where: {
            $0.id == report.actionItemId || $0.whitePaperId == report.id
        }) else {
            alertMessage = "Open this project from Projects to build a pitch deck."
            return
        }
        activeChainTarget = "slides"
        defer { activeChainTarget = nil }
        let mapped = ranked.map {
            StudioChainPromptBuilder.RankedDecisionOption(
                name: $0.option.name,
                score: $0.score,
                disqualified: $0.disqualified,
                disqualifiedBy: $0.disqualifiedBy
            )
        }
        let instructions = StudioChainPromptBuilder.decisionMatrixToSlidesInstructions(
            spec: spec,
            rankedOptions: mapped,
            weightsByCriterion: weightsByCriterion,
            activeDealbreakers: activeDealbreakers
        )
        do {
            try await appModel.startGoogleSlidesDeck(
                for: item,
                report: report,
                createNewVariant: true,
                deckMode: .strategy,
                instructions: instructions,
                force: true
            )
            MeekerHaptics.actionApproved()
            let winner = ranked.first(where: { !$0.disqualified })?.option.name ?? variant.winnerName ?? "top option"
            alertMessage = "Started Strategy Pitch Deck for \"\(winner)\" in Slides Studio!"
        } catch {
            alertMessage = "Could not start Pitch Deck: \(error.localizedDescription)"
        }
    }
}
