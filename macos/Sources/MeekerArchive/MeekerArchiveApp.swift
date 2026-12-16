import AppKit
import SwiftUI
import UniformTypeIdentifiers

@main
struct MeekerArchiveApp: App {
    @State private var reader = ArchiveReader()

    var body: some Scene {
        Window("Meeker Archive", id: "archive") {
            ArchiveWindow(reader: reader)
                .frame(minWidth: 760, minHeight: 480)
                .onOpenURL { url in Task { await reader.open(url) } }
        }
        .defaultSize(width: 1020, height: 700)
        .commands {
            SidebarCommands()
            CommandGroup(replacing: .newItem) {
                Button("Open Backup…") { reader.chooseBackup() }
                    .keyboardShortcut("o")
                Button("Close Backup") { reader.close() }
                    .keyboardShortcut("w", modifiers: [.command, .shift])
                    .disabled(reader.archive == nil && !reader.loading)
            }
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
        Task { await open(url) }
    }
}

struct ArchiveWindow: View {
    @Bindable var reader: ArchiveReader
    @State private var targeted = false
    @FocusState private var searching: Bool

    private var results: [Archive.Entry] {
        reader.archive?.matching(reader.search) ?? []
    }

    var body: some View {
        let rows = results
        NavigationSplitView {
            List(rows, selection: $reader.selection) { entry in
                VStack(alignment: .leading, spacing: 4) {
                    Text(entry.title).font(.headline).lineLimit(2)
                    HStack(spacing: 8) {
                        if let date = entry.date {
                            Text(date, format: .dateTime.month().day().year())
                        }
                        if !entry.actions.isEmpty {
                            Label("\(entry.actions.count)", systemImage: "checklist")
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                .padding(.vertical, 5)
                .tag(entry.id)
            }
            .listStyle(.sidebar)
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
            if let entry = rows.first(where: { $0.id == reader.selection }) {
                TranscriptView(entry: entry)
                    .id(entry.id)
            } else if reader.archive == nil {
                welcome
            } else if rows.isEmpty && !reader.search.isEmpty {
                ContentUnavailableView.search(text: reader.search)
            } else if rows.isEmpty {
                ContentUnavailableView("Empty backup", systemImage: "tray",
                                       description: Text("There are no saved conversations or actions here."))
            } else {
                ContentUnavailableView("Choose a conversation", systemImage: "sidebar.left")
            }
        }
        .tint(.orange)
        .searchable(text: $reader.search, placement: .toolbar, prompt: "Search conversations and actions")
        .searchFocused($searching)
        .onChange(of: reader.search) {
            if !rows.contains(where: { $0.id == reader.selection }) { reader.selection = rows.first?.id }
        }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button("Open Backup", systemImage: "folder") { reader.chooseBackup() }
                    .help("Open a Meeker backup (⌘O)")
            }
            ToolbarItem {
                if reader.loading { ProgressView().controlSize(.small) }
                Button("Find", systemImage: "text.magnifyingglass") { searching = true }
                    .keyboardShortcut("f")
            }
        }
        .overlay {
            if targeted {
                RoundedRectangle(cornerRadius: 12).strokeBorder(Color.orange, lineWidth: 3)
                    .padding(6).allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard urls.count == 1, let url = urls.first, url.isFileURL else { return false }
            Task { await reader.open(url) }
            return true
        } isTargeted: { targeted = $0 }
        .alert("Couldn’t open backup", isPresented: Binding(
            get: { reader.error != nil }, set: { if !$0 { reader.error = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: { Text(reader.error ?? "") }
    }

    private var welcome: some View {
        VStack(spacing: 18) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable().frame(width: 92, height: 92)
                .clipShape(RoundedRectangle(cornerRadius: 21))
                .accessibilityHidden(true)
            Text("Meeker Archive").font(.system(.largeTitle, design: .rounded, weight: .bold))
            Text("Drop a Meeker backup here to browse saved conversations and actions on this Mac.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary).frame(maxWidth: 320)
            Button("Open Backup…") { reader.chooseBackup() }
                .controlSize(.large).buttonStyle(.borderedProminent)
            Label("Read-only · No sign-in required", systemImage: "lock")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(32)
    }
}

private struct TranscriptView: View {
    let entry: Archive.Entry

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let date = entry.date {
                    Text(date, format: .dateTime.weekday(.wide).month().day().year().hour().minute())
                        .font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                }
                Text(entry.title).font(.largeTitle.bold()).textSelection(.enabled)
                if !entry.transcript.isEmpty {
                    Text(entry.transcript)
                        .font(.system(size: 16)).lineSpacing(6)
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    Label("Drag transcript", systemImage: "hand.draw")
                        .font(.callout).foregroundStyle(.secondary)
                        .draggable(entry.transcript) { Label(entry.title, systemImage: "text.quote").padding() }
                }
                if !entry.actions.isEmpty {
                    Divider()
                    Text("Actions").font(.title2.bold())
                    ForEach(entry.actions) { action in
                        HStack(alignment: .firstTextBaseline) {
                            Label(action.title, systemImage: action.symbol).textSelection(.enabled)
                            Spacer(minLength: 20)
                            Text(action.status).font(.callout).foregroundStyle(.secondary)
                        }
                        .draggable(action.title)
                    }
                }
            }
            .frame(maxWidth: 680, alignment: .leading)
            .padding(36)
            .frame(maxWidth: .infinity)
        }
        .toolbar {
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
