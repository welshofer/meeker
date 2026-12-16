import Foundation
import MeekerCore
import Observation

/// Keep only the fields the reader displays. In particular, never index drafts,
/// cached answers or raw text superseded by a correction.
struct Archive: Sendable {
    struct Entry: Identifiable, Sendable {
        struct Action: Identifiable, Sendable {
            let id: Int
            let title: String
            let symbol: String
            let status: String
        }

        let id: Int
        let title: String
        let date: Date?
        let transcript: String
        let actions: [Action]

        func matches(_ query: String) -> Bool {
            title.localizedStandardContains(query) || transcript.localizedStandardContains(query)
                || actions.contains { $0.title.localizedStandardContains(query) }
        }
    }

    let name: String
    let entries: [Entry]

    init(url: URL) throws {
        guard url.isFileURL else { throw CocoaError(.fileReadUnsupportedScheme) }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw CocoaError(.fileReadUnsupportedScheme)
        }
        let backup = try MeekerBackupCodec.decode(Data(contentsOf: url, options: .mappedIfSafe))
        guard backup.app == "Meeker" else {
            throw MeekerBackupError.invalidPayload("Choose a backup exported by Meeker.")
        }
        name = url.lastPathComponent
        // Use source offsets as identity. Even repeated IDs from legacy exports
        // remain distinct, while a dual-linked action appears only once.
        var byOwner: [String: [Int]] = [:]
        var byID: [String: [Int]] = [:]
        for (index, item) in backup.actionItems.enumerated() where item.status != .dismissed && item.status != .undone {
            byOwner[item.sessionId, default: []].append(index)
            byID[item.id, default: []].append(index)
        }
        func actions(_ indices: Set<Int>) -> [Entry.Action] {
            indices.sorted().map { index in
                let item = backup.actionItems[index]
                return Entry.Action(id: index, title: item.title, symbol: item.kind.iconName,
                                    status: item.status.rawValue.capitalized)
            }
        }
        var unlinked = Set(byOwner.values.joined())
        var rows: [Entry] = []
        for (index, session) in backup.sessions.enumerated() {
            var links = Set(byOwner[session.id] ?? [])
            for id in session.actionItemIds { links.formUnion(byID[id] ?? []) }
            let text = session.memoryTranscript
            guard !text.isEmpty || !links.isEmpty else { continue }
            unlinked.subtract(links)
            rows.append(Entry(id: index, title: session.title.isEmpty ? "Untitled conversation" : session.title,
                              date: DateFormatting.parseISO(session.updatedAt), transcript: text, actions: actions(links)))
        }
        rows.sort { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
        if !unlinked.isEmpty {
            rows.append(Entry(id: -1, title: "Other actions", date: nil, transcript: "", actions: actions(unlinked)))
        }
        entries = rows
    }

    func matching(_ search: String) -> [Entry] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty ? entries : entries.filter { $0.matches(query) }
    }
}

@MainActor @Observable
final class ArchiveReader {
    private(set) var archive: Archive?
    private(set) var loading = false
    var selection: Int?
    var search = ""
    var error: String?
    private var request = UUID()

    func open(_ url: URL) async {
        let ticket = UUID()
        request = ticket
        loading = true
        error = nil
        defer { if request == ticket { loading = false } }
        do {
            let document = try await Task.detached(priority: .userInitiated) { try Archive(url: url) }.value
            guard request == ticket, !Task.isCancelled else { return }
            archive = document
            search = ""
            selection = document.entries.first?.id
        } catch {
            guard request == ticket, !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
    }

    func close() {
        request = UUID()
        loading = false
        archive = nil
        selection = nil
        search = ""
        error = nil
    }
}
