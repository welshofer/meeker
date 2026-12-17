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

    let id = UUID()
    let name: String
    let entries: [Entry]

    init(url: URL) throws {
        let snapshot = try ArchiveFile.read(url)
        try Task.checkCancellation()
        let backup = try MeekerBackupCodec.decode(snapshot)
        try Task.checkCancellation()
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
        // A repeated action with a long title should not turn each search
        // into a scan of many times the total input size.
        var titleBytes = ArchiveFile.maximumBytes
        func actions(_ indices: Set<Int>) throws -> [Entry.Action] {
            try indices.sorted().map { index in
                let item = backup.actionItems[index]
                titleBytes -= item.title.utf8.count
                guard titleBytes >= 0 else { throw ArchiveFile.Issue.tooManyLinks }
                return Entry.Action(id: index, title: item.title, symbol: item.kind.iconName,
                                    status: item.status.rawValue.capitalized)
            }
        }
        // Repeated legacy IDs can multiply a small input into millions of
        // rows. Bound the work before expanding either kind of reference.
        var remaining = 150_000
        func charged(_ indices: [Int]) throws -> [Int] {
            guard indices.count <= remaining else { throw ArchiveFile.Issue.tooManyLinks }
            remaining -= indices.count
            return indices
        }
        var unlinked = Set(byOwner.values.joined())
        var rows: [Entry] = []
        for (index, session) in backup.sessions.enumerated() {
            try Task.checkCancellation()
            var links = Set(try charged(byOwner[session.id] ?? []))
            for id in Set(session.actionItemIds) {
                links.formUnion(try charged(byID[id] ?? []))
            }
            let text = session.memoryTranscript
            guard !text.isEmpty || !links.isEmpty else { continue }
            unlinked.subtract(links)
            rows.append(Entry(id: index, title: session.title.isEmpty ? "Untitled conversation" : session.title,
                              date: DateFormatting.parseISO(session.updatedAt), transcript: text, actions: try actions(links)))
        }
        rows.sort { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
        if !unlinked.isEmpty {
            rows.append(Entry(id: -1, title: "Other actions", date: nil, transcript: "", actions: try actions(unlinked)))
        }
        entries = rows
    }

    func matching(_ search: String) -> [Entry] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty ? entries : entries.filter { $0.matches(query) }
    }
}

/// JSON decoding is synchronous. Serialize it off the main actor so rapid
/// replacement opens cannot keep multiple large decodes running in parallel.
private actor ArchiveLoader {
    func load(_ url: URL) throws -> Archive { try Archive(url: url) }
}

@MainActor @Observable
final class ArchiveReader {
    private(set) var archive: Archive?
    private(set) var loading = false
    var selection: Int?
    var search = ""
    var error: String?
    private var request = UUID()

    private let loader = ArchiveLoader()
    private var worker: Task<Archive, Error>?

    /// Register the request synchronously. Close or a later Open can then
    /// invalidate it even before the loader has started.
    @discardableResult
    func open(_ url: URL) -> Task<Void, Never> {
        worker?.cancel()
        let ticket = UUID()
        request = ticket
        loading = true
        error = nil
        let job = Task(priority: .userInitiated) { [loader] in try await loader.load(url) }
        worker = job
        return Task { [weak self] in
            let result = await withTaskCancellationHandler {
                await job.result
            } onCancel: {
                job.cancel()
            }
            guard let self, self.request == ticket else { return }
            self.loading = false
            self.worker = nil
            guard !Task.isCancelled else { return }
            switch result {
            case .success(let document):
                self.archive = document
                self.search = ""
                self.selection = document.entries.first?.id
            case .failure(let issue):
                self.error = issue.localizedDescription
            }
        }
    }

    func close() {
        request = UUID()
        worker?.cancel()
        worker = nil
        loading = false
        archive = nil
        selection = nil
        search = ""
        error = nil
    }
}
