import AppKit
import SwiftUI
import UniformTypeIdentifiers

@main
struct MeekerArchiveApp: App {
    @State private var reader = ArchiveReader()
    @State private var reading = ReadingPreferences()
    @State private var showingInspector = false

    var body: some Scene {
        Window("Meeker Archive", id: "archive") {
            ArchiveWindow(reader: reader, reading: reading, showingInspector: $showingInspector)
                .preferredColorScheme(reading.paper.scheme)
                .frame(minWidth: 760, minHeight: 480)
                .onOpenURL { url in reader.open(url) }
                .onDisappear { reader.close() }
        }
        .defaultSize(width: 1020, height: 700)
        .commands {
            SidebarCommands()
            CommandGroup(after: .toolbar) {
                Divider()
                Button(showingInspector ? "Hide Note Inspector" : "Show Note Inspector") {
                    showingInspector.toggle()
                }
                .keyboardShortcut("i", modifiers: [.option, .command])
                .disabled(reader.selectedEntry == nil)
                Divider()
                Button("Previous Conversation") {
                    reader.selectAdjacentEntry(offset: -1)
                }
                .keyboardShortcut(.upArrow, modifiers: [.option, .command])
                .disabled(reader.results.count < 2)
                Button("Next Conversation") {
                    reader.selectAdjacentEntry(offset: 1)
                }
                .keyboardShortcut(.downArrow, modifiers: [.option, .command])
                .disabled(reader.results.count < 2)
                Divider()
                Button("Larger Text") { reading.setSize(reading.pointSize + 1) }
                    .keyboardShortcut("+")
                    .disabled(!reading.canIncrease)
                Button("Smaller Text") { reading.setSize(reading.pointSize - 1) }
                    .keyboardShortcut("-")
                    .disabled(!reading.canDecrease)
                Button("Actual Text Size") { reading.setSize(ReadingPreferences.defaultSize) }
                    .keyboardShortcut("0")
                    .disabled(reading.pointSize == ReadingPreferences.defaultSize)
            }
            CommandGroup(replacing: .newItem) {
                Button("Open Backup…") { reader.chooseBackup() }
                    .keyboardShortcut("o")
                Menu("Open Recent") {
                    if reader.recentBackups.isEmpty {
                        Text("No Recent Backups")
                    } else {
                        ForEach(reader.recentBackups, id: \.path) { url in
                            Button(url.lastPathComponent) {
                                reader.open(url)
                            }
                        }
                        Divider()
                        Button("Clear Menu") {
                            reader.clearRecentBackups()
                            NSDocumentController.shared.clearRecentDocuments(nil)
                        }
                    }
                }
                Button("Reveal in Finder") {
                    if let url = reader.currentURL {
                        let scoped = url.startAccessingSecurityScopedResource()
                        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    }
                }
                .disabled(reader.currentURL == nil)
                Button("Close Backup") { reader.close() }
                    .keyboardShortcut("w", modifiers: [.command, .shift])
                    .disabled(reader.archive == nil && !reader.loading)
            }
            CommandGroup(replacing: .printItem) {
                Button("Print…") {
                    guard let entry = reader.selectedEntry else { return }
                    reader.printEntry(entry)
                }
                .keyboardShortcut("p", modifiers: .command)
                .disabled(reader.selectedEntry == nil)
            }
        }

        Settings {
            ReadingSettings(reading: reading)
        }
    }
}

@MainActor
private extension ArchiveReader {
    func chooseBackup() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.prompt = "Open Backup"
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        open(url)
    }
}

struct ArchiveWindow: View {
    @Bindable var reader: ArchiveReader
    let reading: ReadingPreferences
    @Binding var showingInspector: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var targeted = false
    @FocusState private var searching: Bool

    @ViewBuilder
    private func matchHint(_ match: ArchiveMatch) -> some View {
        let part = match.excerpt
        let (symbol, source): (String, String) = switch match.source {
        case .title, .note: ("text.alignleft", "Transcript")
        case .summary: ("text.quote", "Summary")
        case .action: ("checklist", "Action")
        }
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: symbol).imageScale(.small).accessibilityHidden(true)
            Text("\(part.prefix)\(Text(part.match).bold())\(part.suffix)")
                .lineLimit(2)
        }
        .font(.callout)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(source) match. \(part.prefix)\(part.match)\(part.suffix)")
    }

    var body: some View {
        Group {
            if reader.archive == nil {
                welcome
            } else {
                browser
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .overlay {
            if targeted {
                RoundedRectangle(cornerRadius: 12).strokeBorder(Color.orange, lineWidth: 3)
                    .padding(6).allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard urls.count == 1, let url = urls.first, url.isFileURL,
                  url.pathExtension.lowercased() == "json" else { return false }
            reader.open(url)
            return true
        } isTargeted: { targeted = $0 }
        .alert("Couldn’t open backup", isPresented: Binding(
            get: { reader.error != nil }, set: { if !$0 { reader.error = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: { Text(reader.error ?? "") }
        .onChange(of: reader.currentURL) { _, url in
            if let url {
                NSDocumentController.shared.noteNewRecentDocumentURL(url)
            }
        }
        .background(
            ArchiveWindowProxyBridge(
                representedURL: reader.currentURL,
                title: reader.archive?.name ?? "Meeker Archive",
                subtitle: reader.archive.map { count in
                    let n = count.entries.count
                    return n == 1 ? "1 conversation" : "\(n) conversations"
                } ?? ""
            )
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        )
    }

    private var browser: some View {
        let rows = reader.results
        let selected = reader.selection
        return NavigationSplitView {
            List(rows, selection: $reader.selection) { entry in
                VStack(alignment: .leading, spacing: 4) {
                    let hit = reader.match(for: entry)
                    if let hit, hit.source == .title {
                        let part = hit.excerpt
                        Text("\(part.prefix)\(Text(part.match).underline())\(part.suffix)")
                            .font(.headline).lineLimit(2)
                            .accessibilityLabel(entry.title)
                    } else {
                        Text(entry.title).font(.headline).lineLimit(2)
                        if let hit { matchHint(hit) }
                    }
                    HStack(spacing: 8) {
                        if let date = entry.date {
                            Text(date, format: .dateTime.month().day().year())
                        }
                        if !entry.actions.isEmpty {
                            Label("\(entry.actions.count)", systemImage: "checklist")
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(colorScheme == .dark ? Color.white.opacity(0.82) : Color.secondary)
                }
                .foregroundStyle(colorScheme == .dark ? Color.white : Color.primary)
                .padding(.vertical, 6)
                .tag(entry.id)
                .contextMenu {
                    if entry.canExportMarkdown {
                        Button("Copy Markdown", systemImage: "doc.plaintext") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(entry.markdownExport(), forType: .string)
                        }
                    }
                    if entry.canCopyTranscript {
                        Button("Copy Transcript", systemImage: "doc.on.doc") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(entry.transcript, forType: .string)
                        }
                    }
                    if entry.canExportMarkdown || entry.canCopyTranscript {
                        Divider()
                    }
                    Button("Print…", systemImage: "printer") {
                        reader.printEntry(entry)
                    }
                }
            }
            .listStyle(.inset)
            .safeAreaInset(edge: .top, spacing: 0) {
                HStack {
                    if reader.searchTask != nil {
                        Text("Searching…").font(.headline)
                        Spacer()
                        ProgressView().controlSize(.small)
                    } else {
                        Text(reader.hasQuery ? "Results" : "Archive").font(.headline)
                        Spacer()
                        Text(rows.count, format: .number)
                            .monospacedDigit()
                            .contentTransition(reduceMotion ? .identity : .numericText())
                            .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: rows.count)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 12)
                .background(.bar)
                .accessibilityElement(children: .combine)
            }
            .navigationSplitViewColumnWidth(min: 220, ideal: 280, max: 400)
            .safeAreaInset(edge: .bottom) {
                if let archive = reader.archive {
                    Label(archive.name, systemImage: "doc.text")
                        .font(.caption).lineLimit(1).truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12).background(.bar)
                }
            }
        } detail: {
            if let archiveID = reader.archive?.id, let entry = rows.first(where: { $0.id == selected }) {
                TranscriptView(
                    entry: entry,
                    reading: reading,
                    narration: reader.narration,
                    searchQuery: reader.search,
                    toggleReading: {
                        reader.toggleNarration(archiveID: archiveID, entryID: entry.id)
                    },
                    printEntry: {
                        reader.printEntry(entry)
                    },
                    cancelPendingPrint: {
                        reader.cancelPendingPrint()
                    }
                )
                .id(entry.id)
                .id(archiveID)
            } else if reader.searchTask != nil {
                ProgressView("Searching…")
            } else if rows.isEmpty && reader.hasQuery {
                ContentUnavailableView.search(text: reader.search)
            } else if rows.isEmpty {
                ContentUnavailableView("Empty backup", systemImage: "tray",
                                       description: Text("There are no saved conversations or actions here."))
            } else {
                ContentUnavailableView("Choose a conversation", systemImage: "sidebar.left")
            }
        }
        .searchable(text: $reader.search, placement: .toolbar, prompt: "Search conversations and actions")
        .searchFocused($searching)
        .inspector(isPresented: $showingInspector) {
            NoteInspectorView(entry: reader.selectedEntry)
                .inspectorColumnWidth(min: 230, ideal: 270, max: 340)
        }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button("Open Backup", systemImage: "folder") { reader.chooseBackup() }
                    .help("Open a Meeker backup (⌘O)")
            }
            ToolbarItem {
                if reader.loading { ProgressView().controlSize(.small) }
                SettingsLink {
                    Label("Reading Settings", systemImage: "textformat.size")
                }
                .help("Reading settings (⌘,)")
                Button("Find", systemImage: "text.magnifyingglass") { searching = true }
                    .keyboardShortcut("f")
                Button("Inspector", systemImage: "sidebar.right") { showingInspector.toggle() }
                    .help("Toggle Note Inspector (⌥⌘I)")
                    .disabled(reader.selectedEntry == nil)
            }
        }
    }

    private var welcome: some View {
        VStack(spacing: 18) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable().frame(width: 92, height: 92)
                .clipShape(RoundedRectangle(cornerRadius: 21))
                .accessibilityHidden(true)
            Text("Meeker Archive").font(.system(.largeTitle, design: .rounded, weight: .bold))
            Text("Drop a Meeker backup here to read your conversations and actions on this Mac.")
                .font(.title3).frame(maxWidth: 360)
            if reader.loading {
                ProgressView("Opening backup…").controlSize(.small)
            } else {
                Button("Open Backup…") { reader.chooseBackup() }
                    .controlSize(.large).buttonStyle(.borderedProminent)
                if !reader.recentBackups.isEmpty {
                    VStack(spacing: 4) {
                        Text("Recent backups").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        ForEach(reader.recentBackups.prefix(3), id: \.path) { url in
                            Button {
                                reader.open(url)
                            } label: {
                                Label(url.lastPathComponent, systemImage: "clock.arrow.circlepath")
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            .buttonStyle(.link)
                        }
                    }
                    .padding(.top, 4)
                }
            }
            Label("Read-only · No sign-in required", systemImage: "lock")
                .foregroundStyle(.secondary)
            Divider().frame(maxWidth: 320)
            VStack(spacing: 6) {
                Text("On iPhone or iPad, open Meeker and choose").foregroundStyle(.secondary)
                Text("Settings › Sync & storage › Export backup · JSON").fontWeight(.medium)
            }
            .font(.callout)
        }
        .multilineTextAlignment(.center)
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            RadialGradient(colors: [Color.orange.opacity(0.10), .clear],
                           center: UnitPoint(x: 0.5, y: 0.28), startRadius: 12, endRadius: 320)
        }
    }
}

enum TranscriptHighlighting {
    static func searchHighlighted(
        _ content: String,
        query: String,
        highlightColor: Color
    ) -> AttributedString {
        var attributed = AttributedString(content)
        let ranges = Archive.highlightRanges(in: content, query: query)
        for range in ranges {
            guard let lower = AttributedString.Index(range.lowerBound, within: attributed),
                  let upper = AttributedString.Index(range.upperBound, within: attributed) else { continue }
            attributed[lower..<upper].backgroundColor = highlightColor
        }
        return attributed
    }

    static func applyingSpokenRange(
        _ spokenRange: NSRange?,
        to base: AttributedString,
        in content: String,
        spokenColor: Color
    ) -> AttributedString {
        guard let spokenRange,
              spokenRange.location != NSNotFound,
              spokenRange.location >= 0,
              spokenRange.length > 0,
              let swiftRange = Range(spokenRange, in: content),
              base.unicodeScalars.elementsEqual(content.unicodeScalars) else {
            return base
        }
        var attributed = base
        guard let lower = AttributedString.Index(swiftRange.lowerBound, within: attributed),
              let upper = AttributedString.Index(swiftRange.upperBound, within: attributed) else {
            return base
        }
        attributed[lower..<upper].backgroundColor = spokenColor
        return attributed
    }

    static func attributed(
        _ content: String,
        query: String,
        highlightColor: Color,
        spokenRange: NSRange? = nil,
        spokenColor: Color? = nil
    ) -> AttributedString {
        let base = searchHighlighted(content, query: query, highlightColor: highlightColor)
        guard let spokenColor else { return base }
        return applyingSpokenRange(spokenRange, to: base, in: content, spokenColor: spokenColor)
    }
}

/// Isolates high-frequency `ReadAloud.spokenRange` word ticks to the transcript body alone
/// and reuses cached search-highlighted `AttributedString` so title, summary, actions, and
/// inspector never rebuild or rescan search ranges on every spoken word.
private struct SpokenTranscriptText: View {
    private struct BaseKey: Equatable {
        let transcript: String
        let searchQuery: String
        let paper: ReadingPreferences.Paper
        let colorScheme: ColorScheme
        let highlightColor: Color
    }

    @MainActor
    private final class BaseCache {
        var entry: (key: BaseKey, attributed: AttributedString)?
    }

    let transcript: String
    let searchQuery: String
    let paper: ReadingPreferences.Paper
    let colorScheme: ColorScheme
    let highlightColor: Color
    let bodyFont: Font
    let leading: CGFloat
    let ink: Color
    let narration: ReadAloud

    @State private var baseCache = BaseCache()

    private var currentBaseKey: BaseKey {
        BaseKey(
            transcript: transcript,
            searchQuery: searchQuery,
            paper: paper,
            colorScheme: colorScheme,
            highlightColor: highlightColor
        )
    }

    private var renderedTranscript: Text {
        let spoken = narration.spokenRange
        let hasQuery = !Archive.searchTerms(in: searchQuery).isEmpty
        if !hasQuery && spoken == nil {
            baseCache.entry = nil
            return Text(transcript)
        }
        let key = currentBaseKey
        let base: AttributedString
        if let cached = baseCache.entry, cached.key == key {
            base = cached.attributed
        } else {
            let built = hasQuery
                ? TranscriptHighlighting.searchHighlighted(
                    transcript,
                    query: searchQuery,
                    highlightColor: highlightColor
                )
                : AttributedString(transcript)
            baseCache.entry = (key, built)
            base = built
        }
        let finalAttributed = TranscriptHighlighting.applyingSpokenRange(
            spoken,
            to: base,
            in: transcript,
            spokenColor: Color.accentColor.opacity(0.32)
        )
        return Text(finalAttributed)
    }

    var body: some View {
        renderedTranscript
            .font(bodyFont).lineSpacing(leading)
            .foregroundStyle(ink)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct MetadataFlow: Layout {
    var spacing: CGFloat = 8
    var lineSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineHeight: CGFloat = 0
        var measuredWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > maxWidth {
                x = 0
                y += lineHeight + lineSpacing
                lineHeight = 0
            }
            measuredWidth = max(measuredWidth, x + size.width)
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
        return CGSize(width: measuredWidth, height: y + lineHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var lineHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                x = bounds.minX
                y += lineHeight + lineSpacing
                lineHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
    }
}

private struct TranscriptView: View {
    private enum CopyFeedbackTarget: Equatable {
        case transcript
        case markdown
    }

    let entry: Archive.Entry
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let reading: ReadingPreferences
    let narration: ReadAloud
    let searchQuery: String
    let toggleReading: () -> Void
    let printEntry: () -> Void
    let cancelPendingPrint: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @State private var previewingPDF = false
    @State private var copiedTarget: CopyFeedbackTarget?
    @State private var copyResetTask: Task<Void, Never>?

    private var hasDistinctSummary: Bool {
        entry.distinctSummary != nil
    }

    private func statusTint(for tone: Archive.Entry.Action.StatusTone) -> Color {
        let darkSurface: Bool = switch reading.paper {
        case .midnight: true
        case .paper: false
        case .system: colorScheme == .dark
        }
        switch tone {
        case .completed:
            return darkSurface
                ? Color(red: 0.31, green: 0.85, blue: 0.56)
                : Color(red: 0.04, green: 0.42, blue: 0.22)
        case .pending:
            return darkSurface
                ? Color(red: 0.96, green: 0.71, blue: 0.23)
                : Color(red: 0.55, green: 0.28, blue: 0.00)
        case .active:
            return darkSurface
                ? Color(red: 0.42, green: 0.69, blue: 1.00)
                : Color(red: 0.09, green: 0.33, blue: 0.66)
        case .neutral:
            return reading.paper.ink.opacity(0.78)
        }
    }

    private var highlightBackground: Color {
        switch reading.paper {
        case .system:
            colorScheme == .dark ? Color.yellow.opacity(0.28) : Color.yellow.opacity(0.38)
        case .paper:
            Color.orange.opacity(0.24)
        case .midnight:
            Color.yellow.opacity(0.28)
        }
    }

    private func renderedText(_ content: String) -> Text {
        guard !Archive.searchTerms(in: searchQuery).isEmpty else {
            return Text(content)
        }
        return Text(TranscriptHighlighting.searchHighlighted(
            content,
            query: searchQuery,
            highlightColor: highlightBackground
        ))
    }

    private func copyToPasteboard(_ text: String, target: CopyFeedbackTarget) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copyResetTask?.cancel()
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.15)) { copiedTarget = target }
        copyResetTask = Task {
            try? await Task.sleep(for: .milliseconds(1_800))
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { copiedTarget = nil }
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let date = entry.date {
                    Text(date, format: .dateTime.weekday(.wide).month().day().year().hour().minute())
                        .font(.subheadline.weight(.medium)).foregroundStyle(reading.paper.ink.opacity(0.78))
                }
                renderedText(entry.title)
                    .font(reading.titleFont)
                    .foregroundStyle(reading.paper.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                if hasDistinctSummary {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Summary")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(reading.paper.ink.opacity(0.72))
                        renderedText(entry.summary)
                            .font(reading.bodyFont).lineSpacing(reading.leading)
                            .foregroundStyle(reading.paper.ink)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(reading.paper.ink.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
                    .overlay {
                        RoundedRectangle(cornerRadius: 10)
                            .strokeBorder(reading.paper.ink.opacity(0.12), lineWidth: 1)
                    }
                }
                if entry.canCopyTranscript {
                    SpokenTranscriptText(
                        transcript: entry.transcript,
                        searchQuery: searchQuery,
                        paper: reading.paper,
                        colorScheme: colorScheme,
                        highlightColor: highlightBackground,
                        bodyFont: reading.bodyFont,
                        leading: reading.leading,
                        ink: reading.paper.ink,
                        narration: narration
                    )
                    Label("Drag transcript", systemImage: "hand.draw")
                        .font(.callout.weight(.medium)).foregroundStyle(reading.paper.ink.opacity(0.78))
                        .padding(.horizontal, 12).padding(.vertical, 7)
                        .background(.quaternary, in: Capsule())
                        .draggable(entry.transcript) { Label(entry.title, systemImage: "text.quote").padding() }
                }
                if !entry.actions.isEmpty {
                    Divider()
                    Text("Actions")
                        .font(.title2.bold())
                        .foregroundStyle(reading.paper.ink)
                    ForEach(entry.actions) { action in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(alignment: .firstTextBaseline) {
                                Label {
                                    renderedText(action.title)
                                        .font(reading.bodyFont)
                                        .foregroundStyle(reading.paper.ink)
                                        .fixedSize(horizontal: false, vertical: true)
                                        .textSelection(.enabled)
                                } icon: {
                                    Image(systemName: action.symbol).foregroundStyle(reading.paper.ink.opacity(0.78))
                                }
                                Spacer(minLength: 20)
                                let tint = statusTint(for: action.statusTone)
                                Text(action.status)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(tint)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 3)
                                    .background(tint.opacity(0.14), in: Capsule())
                                    .fixedSize()
                            }
                            if action.scheduleLabel != nil || !action.tags.isEmpty {
                                MetadataFlow {
                                    if let schedule = action.scheduleLabel {
                                        Label {
                                            renderedText(schedule)
                                        } icon: {
                                            Image(systemName: "calendar")
                                        }
                                        .font(.callout.weight(.medium))
                                        .foregroundStyle(reading.paper.ink.opacity(0.78))
                                    }
                                    ForEach(action.tags, id: \.self) { tag in
                                        renderedText("#\(tag)")
                                            .font(.caption.weight(.medium))
                                            .foregroundStyle(reading.paper.ink.opacity(0.84))
                                            .padding(.horizontal, 8).padding(.vertical, 2)
                                            .background(reading.paper.ink.opacity(0.08), in: Capsule())
                                    }
                                }
                                .padding(.leading, 26)
                            }
                            if !action.notes.isEmpty {
                                renderedText(action.notes)
                                    .font(reading.bodyFont).lineSpacing(reading.leading)
                                    .foregroundStyle(reading.paper.ink.opacity(0.82))
                                    .fixedSize(horizontal: false, vertical: true)
                                    .textSelection(.enabled)
                                    .padding(.leading, 26)
                            }
                            if let answer = action.answer {
                                renderedText(answer)
                                    .font(reading.bodyFont).lineSpacing(reading.leading)
                                    .foregroundStyle(reading.paper.ink)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .textSelection(.enabled)
                                    .padding(12)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(reading.paper.ink.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
                                    .padding(.leading, 26)
                            }
                        }
                        .draggable(action.title)
                    }
                }
            }
            .frame(maxWidth: reading.width.points, alignment: .leading)
            .padding(36)
            .frame(maxWidth: .infinity)
        }
        .background(reading.paper.background)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if entry.canCopyTranscript {
                ReadAloudBar(narration: narration, toggle: toggleReading)
            }
        }
        .sheet(isPresented: $previewingPDF) { ReadingCopySheet(entry: entry) }
        .onChange(of: entry.id) {
            copyResetTask?.cancel()
            copyResetTask = nil
            copiedTarget = nil
        }
        .onDisappear {
            copyResetTask?.cancel()
            copyResetTask = nil
            copiedTarget = nil
        }
        .toolbar {
            Button("Print", systemImage: "printer") {
                printEntry()
            }
            .help("Print this note (⌘P)")
            Button("Preview PDF", systemImage: "doc.richtext") {
                cancelPendingPrint()
                narration.stop()
                previewingPDF = true
            }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .help("Preview a PDF of this note and its actions (⇧⌘E)")
            if entry.canCopyTranscript {
                Button(
                    copiedTarget == .transcript ? "Copied" : "Copy Transcript",
                    systemImage: copiedTarget == .transcript ? "checkmark" : "doc.on.doc"
                ) {
                    copyToPasteboard(entry.transcript, target: .transcript)
                }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .help("Copy transcript (⇧⌘C)")
            }
            if entry.canExportMarkdown {
                Button(
                    copiedTarget == .markdown ? "Copied" : "Copy Markdown",
                    systemImage: copiedTarget == .markdown ? "checkmark" : "doc.plaintext"
                ) {
                    copyToPasteboard(entry.markdownExport(), target: .markdown)
                }
                .keyboardShortcut("m", modifiers: [.command, .shift])
                .help("Copy note and actions as Markdown (⇧⌘M)")
                ShareLink(item: entry.markdownExport(), preview: SharePreview(entry.title, image: Image(systemName: "doc.plaintext")))
            }
        }
    }
}

private struct NoteInspectorView: View {
    let entry: Archive.Entry?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var computedStats: (entry: Archive.Entry, stats: Archive.Entry.Statistics)?
    @State private var copiedActions = false
    @State private var copyActionsResetTask: Task<Void, Never>?

    private var displayedStats: Archive.Entry.Statistics? {
        guard let entry else { return nil }
        if let cached = computedStats, cached.entry == entry {
            return cached.stats
        }
        return Archive.Entry.StatisticsCache.shared.cachedStatistics(for: entry)
    }

    var body: some View {
        Group {
            if let entry {
                Form {
                    if let stats = displayedStats {
                        Section("Document") {
                            LabeledContent("Words") {
                                Text(stats.wordCount.formatted()).monospacedDigit()
                            }
                            LabeledContent("Reading time") {
                                Text(stats.estimatedReadingMinutes == 0 ? "—" : "\(stats.estimatedReadingMinutes) min")
                                    .monospacedDigit()
                            }
                            if let lang = stats.detectedLanguageName {
                                LabeledContent("Language", value: lang)
                            }
                            if let date = entry.date {
                                LabeledContent("Updated", value: date.formatted(date: .abbreviated, time: .shortened))
                            }
                        }
                        Section("Actions") {
                            LabeledContent("Open") {
                                Text(stats.openActionCount.formatted()).monospacedDigit()
                            }
                            LabeledContent("Completed") {
                                Text(stats.completedActionCount.formatted()).monospacedDigit()
                            }
                            if !entry.actions.isEmpty {
                                Button(
                                    copiedActions ? "Copied Actions" : "Copy All Actions",
                                    systemImage: copiedActions ? "checkmark" : "checklist"
                                ) {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(entry.actionsChecklistMarkdown(), forType: .string)
                                    copyActionsResetTask?.cancel()
                                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.15)) {
                                        copiedActions = true
                                    }
                                    copyActionsResetTask = Task {
                                        try? await Task.sleep(for: .milliseconds(1_800))
                                        guard !Task.isCancelled else { return }
                                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                                            copiedActions = false
                                        }
                                    }
                                }
                            }
                        }
                        if !stats.detectedEntities.isEmpty {
                            Section("Detected Topics & Names") {
                                MetadataFlow {
                                    ForEach(stats.detectedEntities, id: \.self) { entity in
                                        Text(entity)
                                            .font(.caption.weight(.medium))
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 3)
                                            .background(.quaternary, in: Capsule())
                                    }
                                }
                            }
                        }
                        if !stats.uniqueTags.isEmpty {
                            Section("Tags") {
                                MetadataFlow {
                                    ForEach(stats.uniqueTags, id: \.self) { tag in
                                        Text("#\(tag)")
                                            .font(.caption.weight(.medium))
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 3)
                                            .background(Color.accentColor.opacity(0.14), in: Capsule())
                                    }
                                }
                            }
                        }
                    } else {
                        Section("Document") {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small)
                                Text("Analyzing note…")
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .formStyle(.grouped)
            } else {
                ContentUnavailableView("No Selection", systemImage: "sidebar.right",
                                       description: Text("Choose a conversation to inspect its details."))
            }
        }
        .task(id: entry) {
            guard let entry else {
                computedStats = nil
                return
            }
            if let hit = Archive.Entry.StatisticsCache.shared.cachedStatistics(for: entry) {
                computedStats = (entry, hit)
                return
            }
            let resolved = await Task.detached(priority: .userInitiated) {
                Archive.Entry.StatisticsCache.shared.statistics(for: entry)
            }.value
            guard !Task.isCancelled else { return }
            computedStats = (entry, resolved)
        }
        .onChange(of: entry) {
            copyActionsResetTask?.cancel()
            copyActionsResetTask = nil
            copiedActions = false
        }
        .onDisappear {
            copyActionsResetTask?.cancel()
            copyActionsResetTask = nil
            copiedActions = false
        }
    }
}

/// Binds native macOS `NSWindow.representedURL` proxy icon, title, and subtitle to the opened backup.
private struct ArchiveWindowProxyBridge: NSViewRepresentable {
    let representedURL: URL?
    let title: String
    let subtitle: String

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            apply(to: view.window)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async {
            apply(to: nsView.window)
        }
    }

    @MainActor
    private func apply(to window: NSWindow?) {
        guard let window else { return }
        window.title = title
        window.subtitle = subtitle
        window.representedURL = representedURL
    }
}
