import AppKit
import SwiftUI
import UniformTypeIdentifiers

@main
struct MeekerArchiveApp: App {
    @State private var reader = ArchiveReader()
    @State private var reading = ReadingPreferences()

    var body: some Scene {
        Window("Meeker Archive", id: "archive") {
            ArchiveWindow(reader: reader, reading: reading)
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
                Button("Close Backup") { reader.close() }
                    .keyboardShortcut("w", modifiers: [.command, .shift])
                    .disabled(reader.archive == nil && !reader.loading)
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
    @Environment(\.colorScheme) private var colorScheme
    @State private var targeted = false
    @FocusState private var searching: Bool

    @ViewBuilder
    private func matchHint(_ match: ArchiveMatch) -> some View {
        let part = match.excerpt
        let symbol = match.source == .action ? "checklist" : "text.alignleft"
        let source = match.source == .action ? "Action" : "Transcript"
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
                        Text(rows.count, format: .number).monospacedDigit().foregroundStyle(.secondary)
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
                TranscriptView(entry: entry, reading: reading, narration: reader.narration) {
                    reader.toggleNarration(archiveID: archiveID, entryID: entry.id)
                }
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

private struct TranscriptView: View {
    let entry: Archive.Entry
    let reading: ReadingPreferences
    let narration: ReadAloud
    let toggleReading: () -> Void
    @State private var previewingPDF = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let date = entry.date {
                    Text(date, format: .dateTime.weekday(.wide).month().day().year().hour().minute())
                        .font(.subheadline.weight(.medium)).foregroundStyle(reading.paper.ink.opacity(0.78))
                }
                Text(entry.title)
                    .font(reading.titleFont)
                    .foregroundStyle(reading.paper.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                if !entry.transcript.isEmpty {
                    Text(entry.transcript)
                        .font(reading.bodyFont).lineSpacing(reading.leading)
                        .foregroundStyle(reading.paper.ink)
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    Label("Drag transcript", systemImage: "hand.draw")
                        .font(.callout.weight(.medium)).foregroundStyle(reading.paper.ink.opacity(0.78))
                        .padding(.horizontal, 12).padding(.vertical, 7)
                        .background(.quaternary, in: Capsule())
                        .draggable(entry.transcript) { Label(entry.title, systemImage: "text.quote").padding() }
                }
                if !entry.actions.isEmpty {
                    Divider()
                    Text("Actions").font(.title2.bold())
                    ForEach(entry.actions) { action in
                        HStack(alignment: .firstTextBaseline) {
                            Label {
                                Text(action.title)
                                    .font(reading.bodyFont)
                                    .foregroundStyle(reading.paper.ink)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .textSelection(.enabled)
                            } icon: {
                                Image(systemName: action.symbol).foregroundStyle(reading.paper.ink.opacity(0.78))
                            }
                            Spacer(minLength: 20)
                            Text(action.status).font(.callout.weight(.medium)).foregroundStyle(reading.paper.ink.opacity(0.78))
                                .fixedSize()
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
            if !entry.transcript.isEmpty {
                ReadAloudBar(narration: narration, toggle: toggleReading)
            }
        }
        .sheet(isPresented: $previewingPDF) { ReadingCopySheet(entry: entry) }
        .toolbar {
            Button("Preview PDF", systemImage: "doc.richtext") {
                narration.stop()
                previewingPDF = true
            }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .help("Preview a PDF of this note and its actions (⇧⌘E)")
            if !entry.transcript.isEmpty {
                Button("Copy Transcript", systemImage: "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(entry.transcript, forType: .string)
                }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .help("Copy transcript (⇧⌘C)")
                ShareLink(item: entry.transcript)
            }
        }
    }
}
