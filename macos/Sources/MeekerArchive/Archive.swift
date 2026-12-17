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

/// Keep indices into the immutable fields that the reader already displays.
/// Only visible sidebar rows need to allocate strings for an excerpt.
struct ArchiveMatch: Sendable {
    enum Source: Sendable {
        case title, note, action
    }

    let source: Source
    private let text: String
    private let range: Range<String.Index>

    init?(_ query: String, in text: String, source: Source) {
        guard let range = text.localizedStandardRange(of: query) else { return nil }
        self.text = text
        self.range = range
        self.source = source
    }

    struct Excerpt {
        let prefix: String
        let match: String
        let suffix: String
    }

    var excerpt: Excerpt {
        func inline(_ part: Substring) -> String {
            String(part.map { $0.isWhitespace ? " " : $0 })
        }
        let before = text[..<range.lowerBound].suffix(24)
        let term = text[range].prefix(44)
        let after = text[range.upperBound...].prefix(48)
        let clipped = term.endIndex < range.upperBound
        return Excerpt(
            prefix: (before.startIndex > text.startIndex ? "…" : "") + inline(before),
            match: inline(term),
            suffix: clipped ? "…" : inline(after) + (after.endIndex < text.endIndex ? "…" : "")
        )
    }
}

/// Serialize searches separately from decoding so an old query can't keep a
/// new file from opening. Check cancellation even within large action lists.
private actor ArchiveSearch {
    struct Page: Sendable {
        var entries: [Archive.Entry] = []
        var matches: [Int: ArchiveMatch] = [:]
    }

    func find(_ query: String, in archive: Archive) -> Page? {
        var page = Page()
        for entry in archive.entries {
            if Task.isCancelled { return nil }
            var match = ArchiveMatch(query, in: entry.title, source: .title)
                ?? ArchiveMatch(query, in: entry.transcript, source: .note)
            if match == nil {
                for action in entry.actions {
                    if Task.isCancelled { return nil }
                    if let hit = ArchiveMatch(query, in: action.title, source: .action) {
                        match = hit
                        break
                    }
                }
            }
            if let match {
                page.entries.append(entry)
                page.matches[entry.id] = match
            }
        }
        return page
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
    let narration: ReadAloud
    var selection: Int? {
        didSet { if oldValue != selection { narration.stop() } }
    }

    init(narration: ReadAloud = ReadAloud()) {
        self.narration = narration
    }

    func toggleNarration(archiveID: UUID, entryID: Int) {
        guard archive?.id == archiveID, selection == entryID,
              let entry = results.first(where: { $0.id == entryID }) else { return }
        narration.toggle(entry.transcript)
    }

    var search = "" {
        didSet {
            if oldValue != search { updateSearch() }
        }
    }
    private let finder = ArchiveSearch()
    private var page = ArchiveSearch.Page()
    private(set) var searchTask: Task<Void, Never>?
    var results: [Archive.Entry] { page.entries }
    var hasQuery: Bool { !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    func match(for entry: Archive.Entry) -> ArchiveMatch? { page.matches[entry.id] }

    private func resetSearch() {
        searchTask?.cancel()
        searchTask = nil
        if !search.isEmpty { search = "" }
        page = ArchiveSearch.Page(entries: archive?.entries ?? [])
        selection = page.entries.first?.id
    }

    private func updateSearch() {
        searchTask?.cancel()
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let archive, !query.isEmpty else {
            searchTask = nil
            page = ArchiveSearch.Page(entries: self.archive?.entries ?? [])
            if selection == nil { selection = page.entries.first?.id }
            return
        }
        // A burst of edits cancels obsolete jobs before they start. Keep the
        // existing selection visible until the complete new page is ready.
        searchTask = Task(priority: .userInitiated) { [weak self, finder] in
            guard !Task.isCancelled, let next = await finder.find(query, in: archive),
                  !Task.isCancelled, let self, self.archive?.id == archive.id else { return }
            let selected = self.selection
            self.page = next
            if !next.entries.contains(where: { $0.id == selected }) {
                self.selection = next.entries.first?.id
            }
            self.searchTask = nil
        }
    }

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
                self.narration.stop()
                self.archive = document
                self.resetSearch()
            case .failure(let issue):
                self.error = issue.localizedDescription
            }
        }
    }

    func close() {
        narration.stop()
        request = UUID()
        worker?.cancel()
        worker = nil
        loading = false
        archive = nil
        resetSearch()
        error = nil
    }
}
