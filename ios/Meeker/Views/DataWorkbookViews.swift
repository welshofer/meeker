import MeekerCore
import SwiftUI

struct DataWorkbookPresentation: Identifiable, Hashable, Sendable {
    var id: String { "\(reportId)-\(variant.id)" }
    let reportId: String
    let variant: SheetVariant
}

struct DataWorkbookViewerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(MeekerAppModel.self) private var appModel

    let reportId: String
    let variant: SheetVariant
    var onShareLink: (() -> Void)? = nil

    @State private var liveVariant: SheetVariant
    @State private var spec: WorkbookSpecPayload?
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var selectedTabIndex = 0
    @State private var searchText = ""
    @State private var sortColumnIndex: Int? = nil
    @State private var sortAscending = true
    @State private var assumptionValues: [String: Double] = [:]
    @State private var isExporting = false
    @State private var isSyncingToGoogle = false
    @State private var shareFileURL: URL?

    init(
        reportId: String,
        variant: SheetVariant,
        onShareLink: (() -> Void)? = nil
    ) {
        self.reportId = reportId
        self.variant = variant
        self.onShareLink = onShareLink
        _liveVariant = State(initialValue: variant)
    }

    var body: some View {
        NavigationStack {
            Group {
                if isLoading {
                    VStack(spacing: 14) {
                        ProgressView()
                            .controlSize(.large)
                        Text("Loading Data Workbook...")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let spec {
                    workbookContent(spec)
                } else {
                    ContentUnavailableView {
                        Label("Data Workbook Unavailable", systemImage: "tablecells")
                    } description: {
                        Text(errorMessage ?? "Could not load the structured workbook data.")
                    } actions: {
                        Button("Try Again") {
                            Task { await loadWorkbook() }
                        }
                        .buttonStyle(.borderedProminent)
                        if let url = ExternalWebURL.validated(liveVariant.sheetUrl) {
                            Button("Open in Google Sheets") {
                                openURL(url)
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                }
            }
            .background(MeekerTheme.groupedBackground.ignoresSafeArea())
            .navigationTitle(spec?.title ?? liveVariant.title)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    if let spec {
                        exportMenu(spec)
                    }
                }
            }
            .sheet(item: Binding(
                get: { shareFileURL.map { IdentifiableURL(url: $0) } },
                set: { if $0 == nil { shareFileURL = nil } }
            )) { wrapped in
                PDFActivityShareSheet(url: wrapped.url)
                    .presentationDetents([.medium, .large])
            }
            .task {
                await loadWorkbook()
            }
        }
    }

    @ViewBuilder
    private func exportMenu(_ spec: WorkbookSpecPayload) -> some View {
        Menu {
            Button {
                Task { await exportFile(format: "xlsx", title: spec.title) }
            } label: {
                Label("Export Excel (.xlsx)", systemImage: "doc.fill")
            }
            .disabled(isExporting)

            Button {
                Task { await exportFile(format: "csv", title: spec.title) }
            } label: {
                Label("Export Active Tab (.csv)", systemImage: "tablecells")
            }
            .disabled(isExporting)

            Divider()

            if let url = ExternalWebURL.validated(liveVariant.sheetUrl) {
                Button {
                    openURL(url)
                } label: {
                    Label("Open in Google Sheets", systemImage: "arrow.up.right.square")
                }
                Button {
                    Task { await syncToGoogleSheets() }
                } label: {
                    Label("Re-Sync to Google Sheets", systemImage: "arrow.triangle.2.circlepath")
                }
                .disabled(isSyncingToGoogle)
            } else {
                Button {
                    Task { await syncToGoogleSheets() }
                } label: {
                    Label("Sync to Google Sheets", systemImage: "icloud.and.arrow.up")
                }
                .disabled(isSyncingToGoogle)
            }

            if let onShareLink {
                Divider()
                Button {
                    onShareLink()
                } label: {
                    Label("Share Web Explorer", systemImage: "link")
                }
            }
        } label: {
            if isExporting || isSyncingToGoogle {
                ProgressView()
                    .controlSize(.small)
            } else {
                Label("Export", systemImage: "square.and.arrow.up")
            }
        }
    }

    @ViewBuilder
    private func workbookContent(_ spec: WorkbookSpecPayload) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                heroCard(spec)
                kpiStrip(spec)
                if let assumptions = spec.assumptions, !assumptions.isEmpty {
                    whatIfCard(assumptions)
                }
                tabbedTableCard(spec)
                if !spec.keyTakeaways.isEmpty {
                    takeawaysCard(spec.keyTakeaways)
                }
            }
            .padding(16)
        }
    }

    private func heroCard(_ spec: WorkbookSpecPayload) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("NATIVE DATA WORKBOOK")
                        .font(.caption2.weight(.bold))
                        .tracking(0.8)
                        .foregroundStyle(MeekerTheme.sheetsGreen)
                    Text(spec.title)
                        .font(.title3.weight(.bold))
                    if !spec.subtitle.isEmpty {
                        Text(spec.subtitle)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 8)
                if let url = ExternalWebURL.validated(liveVariant.sheetUrl) {
                    Button {
                        openURL(url)
                    } label: {
                        Label("Sheets", systemImage: "arrow.up.right")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .tint(MeekerTheme.sheetsGreen)
                } else {
                    Button {
                        Task { await syncToGoogleSheets() }
                    } label: {
                        if isSyncingToGoogle {
                            ProgressView().controlSize(.mini)
                        } else {
                            Label("Sync to Sheets", systemImage: "icloud.and.arrow.up")
                                .font(.caption.weight(.semibold))
                        }
                    }
                    .buttonStyle(.bordered)
                    .tint(MeekerTheme.sheetsGreen)
                    .disabled(isSyncingToGoogle)
                }
            }
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(MeekerTheme.cardBackground)
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(MeekerTheme.sheetsGreen.opacity(0.22), lineWidth: 1)
                )
        )
    }

    private func kpiStrip(_ spec: WorkbookSpecPayload) -> some View {
        let items = computeKpis(for: spec)
        return LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 150), spacing: 10)],
            spacing: 10
        ) {
            ForEach(items, id: \.label) { item in
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.label.uppercased())
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Text(item.value)
                        .font(.title3.weight(.bold).monospacedDigit())
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(MeekerTheme.cardBackground)
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(Color.secondary.opacity(0.16), lineWidth: 1)
                        )
                )
            }
        }
    }

    private func whatIfCard(_ assumptions: [WorkbookAssumption]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("What-If Sensitivity Model", systemImage: "slider.horizontal.3")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(MeekerTheme.sheetsGreen)
                Spacer()
                Button("Reset Baseline") {
                    for a in assumptions {
                        assumptionValues[a.id] = a.value
                    }
                    MeekerHaptics.lightTap()
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(MeekerTheme.sheetsGreen)
            }

            ForEach(assumptions) { a in
                let binding = Binding<Double>(
                    get: { assumptionValues[a.id] ?? a.value },
                    set: { assumptionValues[a.id] = $0 }
                )
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(a.label)
                            .font(.subheadline.weight(.medium))
                        Spacer()
                        Text(formatAssumptionValue(binding.wrappedValue, unit: a.unit))
                            .font(.subheadline.weight(.bold).monospacedDigit())
                            .foregroundStyle(MeekerTheme.sheetsGreen)
                    }
                    Slider(
                        value: binding,
                        in: a.min ... max(a.min + max(a.step, 0.01), a.max),
                        step: max(a.step, 0.0001)
                    )
                    .tint(MeekerTheme.sheetsGreen)
                    if let detail = a.description ?? a.appliesToColumn.map({ "Scales \($0)" }) {
                        Text(detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(10)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(MeekerTheme.groupedBackground)
                )
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(MeekerTheme.cardBackground)
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(MeekerTheme.sheetsGreen.opacity(0.25), lineWidth: 1)
                )
        )
    }

    private func tabbedTableCard(_ spec: WorkbookSpecPayload) -> some View {
        let sourcesTabIndex = spec.tabs.count
        return VStack(alignment: .leading, spacing: 12) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Array(spec.tabs.enumerated()), id: \.offset) { idx, tab in
                        tabChip(title: tab.title, isSelected: selectedTabIndex == idx) {
                            selectedTabIndex = idx
                            sortColumnIndex = nil
                        }
                    }
                    tabChip(
                        title: "Verified Sources (\(spec.sources.count))",
                        isSelected: selectedTabIndex == sourcesTabIndex
                    ) {
                        selectedTabIndex = sourcesTabIndex
                        sortColumnIndex = nil
                    }
                }
            }

            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Filter rows...", text: $searchText)
                    .textFieldStyle(.plain)
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(MeekerTheme.groupedBackground)
            )

            if selectedTabIndex == sourcesTabIndex {
                sourcesList(spec.sources)
            } else if spec.tabs.indices.contains(selectedTabIndex) {
                dataTable(tab: spec.tabs[selectedTabIndex], assumptions: spec.assumptions ?? [])
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(MeekerTheme.cardBackground)
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(Color.secondary.opacity(0.16), lineWidth: 1)
                )
        )
    }

    private func tabChip(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(
                    Capsule()
                        .fill(isSelected ? MeekerTheme.sheetsGreen : MeekerTheme.groupedBackground)
                )
                .foregroundStyle(isSelected ? Color.white : Color.primary)
        }
        .buttonStyle(.plain)
    }

    private func dataTable(tab: SheetTabSpec, assumptions: [WorkbookAssumption]) -> some View {
        let computedRows = computeAdjustedRows(tab: tab, assumptions: assumptions)
        let needle = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered: [[ComputedCell]] = needle.isEmpty
            ? computedRows
            : computedRows.filter { row in
                row.contains { $0.displayText.lowercased().contains(needle) }
            }

        let sorted: [[ComputedCell]] = {
            guard let colIdx = sortColumnIndex, tab.columns.indices.contains(colIdx) else { return filtered }
            return filtered.sorted { lhs, rhs in
                let a = lhs[colIdx]
                let b = rhs[colIdx]
                let cmp: Bool
                if let na = a.numeric, let nb = b.numeric {
                    cmp = na < nb
                } else {
                    cmp = a.displayText.localizedStandardCompare(b.displayText) == .orderedAscending
                }
                return sortAscending ? cmp : !cmp
            }
        }()

        let maxMagnitudeByCol: [Double] = tab.columns.indices.map { idx in
            guard tab.columns[idx].kind.isNumeric else { return 0 }
            return sorted.compactMap { $0[idx].numeric }.map(abs).max() ?? 0
        }

        return ScrollView(.horizontal, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 0) {
                tableHeaderRow(columns: tab.columns)
                ForEach(Array(sorted.enumerated()), id: \.offset) { rIdx, row in
                    tableBodyRow(
                        rowIndex: rIdx,
                        row: row,
                        columns: tab.columns,
                        maxMagnitudeByCol: maxMagnitudeByCol
                    )
                    Divider()
                }
                if sorted.count >= 2 && tab.columns.contains(where: { $0.kind.isNumeric }) {
                    tableFooterRow(sorted: sorted, columns: tab.columns)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(Color.secondary.opacity(0.18), lineWidth: 1)
            )
        }
    }

    private func tableHeaderRow(columns: [SheetColumnSpec]) -> some View {
        HStack(spacing: 0) {
            ForEach(Array(columns.enumerated()), id: \.offset) { idx, col in
                Button {
                    if sortColumnIndex == idx {
                        sortAscending.toggle()
                    } else {
                        sortColumnIndex = idx
                        sortAscending = true
                    }
                } label: {
                    HStack(spacing: 4) {
                        if col.kind.isNumeric { Spacer(minLength: 2) }
                        Text(col.header)
                            .font(.caption.weight(.bold))
                            .lineLimit(2)
                        if sortColumnIndex == idx {
                            Image(systemName: sortAscending ? "chevron.up" : "chevron.down")
                                .font(.caption2.weight(.bold))
                        }
                        if !col.kind.isNumeric { Spacer(minLength: 2) }
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 9)
                    .frame(width: columnWidth(for: col, index: idx), alignment: col.kind.isNumeric ? .trailing : .leading)
                }
                .buttonStyle(.plain)
            }
        }
        .background(MeekerTheme.sheetsGreen)
    }

    private func tableBodyRow(
        rowIndex: Int,
        row: [ComputedCell],
        columns: [SheetColumnSpec],
        maxMagnitudeByCol: [Double]
    ) -> some View {
        HStack(spacing: 0) {
            ForEach(Array(columns.enumerated()), id: \.offset) { cIdx, col in
                tableDataCell(
                    cell: row[cIdx],
                    col: col,
                    colIndex: cIdx,
                    maxMagnitude: maxMagnitudeByCol[cIdx]
                )
            }
        }
        .background(rowIndex % 2 == 1 ? MeekerTheme.groupedBackground.opacity(0.65) : Color.clear)
    }

    @ViewBuilder
    private func tableDataCell(
        cell: ComputedCell,
        col: SheetColumnSpec,
        colIndex: Int,
        maxMagnitude: Double
    ) -> some View {
        let width = columnWidth(for: col, index: colIndex)
        if col.kind.isNumeric, let num = cell.numeric {
            HStack(spacing: 6) {
                Spacer(minLength: 2)
                Text(cell.displayText)
                    .font(.caption.monospacedDigit())
                    .lineLimit(1)
                if maxMagnitude > 0 {
                    let frac = min(1.0, max(0.05, abs(num) / maxMagnitude))
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.secondary.opacity(0.18))
                        Capsule()
                            .fill(MeekerTheme.sheetsGreen)
                            .frame(width: 34 * frac)
                    }
                    .frame(width: 34, height: 5)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(width: width, alignment: .trailing)
        } else {
            Text(cell.displayText)
                .font(.caption)
                .lineLimit(3)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(width: width, alignment: .leading)
        }
    }

    private func tableFooterRow(sorted: [[ComputedCell]], columns: [SheetColumnSpec]) -> some View {
        HStack(spacing: 0) {
            ForEach(Array(columns.enumerated()), id: \.offset) { cIdx, col in
                Text(footerSummaryText(sorted: sorted, colIndex: cIdx, col: col))
                    .font(.caption.weight(.bold).monospacedDigit())
                    .padding(.horizontal, 10)
                    .padding(.vertical, 9)
                    .frame(width: columnWidth(for: col, index: cIdx), alignment: col.kind.isNumeric ? .trailing : .leading)
            }
        }
        .background(MeekerTheme.sheetsGreen.opacity(0.10))
    }

    private func footerSummaryText(sorted: [[ComputedCell]], colIndex: Int, col: SheetColumnSpec) -> String {
        if colIndex == 0 { return "Summary / Avg" }
        guard col.kind.isNumeric else { return "" }
        let nums = sorted.compactMap { $0[colIndex].numeric }
        guard !nums.isEmpty else { return "" }
        let total = nums.reduce(0, +)
        let metric = col.summaryOp == "sum" ? total : (total / Double(nums.count))
        return formatNumber(metric, kind: col.kind)
    }

    private func sourcesList(_ sources: [GroundingSource]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if sources.isEmpty {
                Text("No external web sources listed for this workbook.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(Array(sources.enumerated()), id: \.offset) { idx, source in
                    HStack(alignment: .top, spacing: 10) {
                        Text("\(idx + 1).")
                            .font(.caption.weight(.bold).monospacedDigit())
                            .foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(source.title.isEmpty ? source.uri : source.title)
                                .font(.subheadline.weight(.medium))
                            if let url = ExternalWebURL.validated(source.uri) {
                                Button(source.uri) { openURL(url) }
                                    .font(.caption)
                                    .foregroundStyle(MeekerTheme.sheetsGreen)
                                    .lineLimit(1)
                            } else {
                                Text(source.uri)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                    if idx < sources.count - 1 { Divider() }
                }
            }
        }
    }

    private func takeawaysCard(_ takeaways: [String]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("KEY TAKEAWAYS")
                .font(.caption2.weight(.bold))
                .tracking(0.8)
                .foregroundStyle(.secondary)
            ForEach(Array(takeaways.enumerated()), id: \.offset) { idx, line in
                HStack(alignment: .top, spacing: 8) {
                    Text("\(idx + 1).")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(MeekerTheme.sheetsGreen)
                    Text(line)
                        .font(.subheadline)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(MeekerTheme.cardBackground)
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(Color.secondary.opacity(0.16), lineWidth: 1)
                )
        )
    }

    private struct ComputedCell {
        let displayText: String
        let numeric: Double?
    }

    private func scaleFactor(for header: String, assumptions: [WorkbookAssumption]) -> Double {
        let norm = header.lowercased()
        var factor = 1.0
        for a in assumptions {
            guard let target = a.appliesToColumn?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                  !target.isEmpty,
                  norm.contains(target) || target.contains(norm),
                  a.value != 0 else { continue }
            let current = assumptionValues[a.id] ?? a.value
            factor *= (current / a.value)
        }
        return factor
    }

    private func computeAdjustedRows(tab: SheetTabSpec, assumptions: [WorkbookAssumption]) -> [[ComputedCell]] {
        tab.rows.map { row in
            tab.columns.enumerated().map { idx, col in
                let raw: WorkbookCellValue = row.indices.contains(idx) ? row[idx] : .null
                if col.kind.isNumeric, let baseNum = raw.numericValue(for: col.kind) {
                    let adjusted = baseNum * scaleFactor(for: col.header, assumptions: assumptions)
                    return ComputedCell(displayText: formatNumber(adjusted, kind: col.kind), numeric: adjusted)
                }
                return ComputedCell(displayText: raw.stringValue, numeric: nil)
            }
        }
    }

    private func computeKpis(for spec: WorkbookSpecPayload) -> [(label: String, value: String)] {
        var out: [(String, String)] = [("Data Tabs", "\(spec.tabs.count)")]
        guard let primary = spec.tabs.first else { return out }
        let rows = computeAdjustedRows(tab: primary, assumptions: spec.assumptions ?? [])
        out.append(("Rows", "\(rows.count)"))
        var added = 0
        for (idx, col) in primary.columns.enumerated() where col.kind.isNumeric && added < 3 {
            let nums = rows.compactMap { $0[idx].numeric }
            guard !nums.isEmpty else { continue }
            let sum = nums.reduce(0, +)
            let metric = col.summaryOp == "sum" ? sum : (sum / Double(nums.count))
            let prefix = col.summaryOp == "sum" ? "Total " : "Avg "
            out.append((prefix + col.header, formatNumber(metric, kind: col.kind)))
            added += 1
        }
        return out
    }

    private func columnWidth(for col: SheetColumnSpec, index: Int) -> CGFloat {
        if index == 0 { return 165 }
        return col.kind.isNumeric ? 148 : 155
    }

    private func formatNumber(_ value: Double, kind: SheetColumnKind) -> String {
        let formatter = NumberFormatter()
        switch kind {
        case .currency:
            formatter.numberStyle = .currency
            formatter.currencyCode = "USD"
            formatter.maximumFractionDigits = 0
            return formatter.string(from: NSNumber(value: value)) ?? String(format: "$%.0f", value)
        case .percent:
            return String(format: "%.1f%%", value * 100.0)
        default:
            formatter.numberStyle = .decimal
            formatter.maximumFractionDigits = 2
            return formatter.string(from: NSNumber(value: value)) ?? String(format: "%.2f", value)
        }
    }

    private func formatAssumptionValue(_ value: Double, unit: String?) -> String {
        let num = value.truncatingRemainder(dividingBy: 1) == 0 ? String(Int(value.rounded())) : String(format: "%.2f", value)
        if let unit, !unit.isEmpty {
            return "\(num) \(unit)"
        }
        return num
    }

    private func loadWorkbook() async {
        isLoading = true
        errorMessage = nil
        do {
            let response = try await appModel.fetchWorkbookSpec(
                reportId: reportId,
                variantId: liveVariant.id
            )
            liveVariant = response.variant
            spec = response.spec
            var defaults: [String: Double] = [:]
            for a in response.spec.assumptions ?? [] {
                defaults[a.id] = a.value
            }
            assumptionValues = defaults
            isLoading = false
        } catch {
            errorMessage = error.localizedDescription
            isLoading = false
        }
    }

    private func exportFile(format: String, title: String) async {
        isExporting = true
        defer { isExporting = false }
        do {
            let tabIdx = min(max(0, selectedTabIndex), max(0, (spec?.tabs.count ?? 1) - 1))
            let url = try await appModel.exportWorkbookFile(
                reportId: reportId,
                title: title,
                format: format,
                variantId: liveVariant.id,
                tabIndex: tabIdx
            )
            shareFileURL = url
            MeekerHaptics.actionApproved()
        } catch {
            MeekerHaptics.warning()
            appModel.showToast("Export failed: \(error.localizedDescription)")
        }
    }

    private func syncToGoogleSheets() async {
        isSyncingToGoogle = true
        defer { isSyncingToGoogle = false }
        do {
            let synced = try await appModel.syncWorkbookToGoogleSheets(
                reportId: reportId,
                variantId: liveVariant.id
            )
            liveVariant = synced.variant
        } catch {
            MeekerHaptics.warning()
            appModel.showToast("Google Sheets sync: \(error.localizedDescription)")
        }
    }
}
