import Foundation
import MeekerCore
import Observation

/// Keep only the fields the reader displays. In particular, never index drafts,
/// cached answers or raw text superseded by a correction.
struct Archive: Sendable {
    struct Entry: Identifiable, Equatable, Hashable, Sendable {
        struct Action: Identifiable, Equatable, Hashable, Sendable {
            let id: Int
            let title: String
            let symbol: String
            let status: String
            let notes: String
            let scheduleLabel: String?
            let tags: [String]
            let answer: String?

            init(
                id: Int,
                title: String,
                symbol: String,
                status: String,
                notes: String = "",
                scheduleLabel: String? = nil,
                tags: [String] = [],
                answer: String? = nil
            ) {
                self.id = id
                self.title = title
                self.symbol = symbol
                self.status = status
                self.notes = notes
                self.scheduleLabel = scheduleLabel
                self.tags = tags
                self.answer = answer
            }

            var searchableFields: [String] {
                var fields: [String] = [title]
                if !notes.isEmpty { fields.append(notes) }
                if let scheduleLabel, !scheduleLabel.isEmpty { fields.append(scheduleLabel) }
                if !tags.isEmpty { fields.append(Self.formattedTags(tags)) }
                if let answer, !answer.isEmpty { fields.append(answer) }
                return fields
            }

            static func formattedTags(_ tags: [String]) -> String {
                var result = ""
                result.reserveCapacity(tags.reduce(0) { $0 + $1.utf8.count + 2 })
                for (index, tag) in tags.enumerated() {
                    if index > 0 { result.append(" ") }
                    result.append("#")
                    result.append(tag)
                }
                return result
            }

            func containsTerm(
                _ term: String,
                onFormatTag: (() -> Void)? = nil
            ) -> Bool {
                if !title.isEmpty && title.localizedStandardContains(term) { return true }
                if !notes.isEmpty && notes.localizedStandardContains(term) { return true }
                if let scheduleLabel, !scheduleLabel.isEmpty,
                   scheduleLabel.localizedStandardContains(term) {
                    return true
                }
                if !tags.isEmpty {
                    let hasHash = term.unicodeScalars.contains("#")
                    if !hasHash {
                        for tag in tags where tag.localizedStandardContains(term) {
                            return true
                        }
                    } else if term.first == "#" {
                        let suffix = term.dropFirst()
                        for tag in tags {
                            if !suffix.isEmpty && !tag.localizedStandardContains(suffix) {
                                continue
                            }
                            onFormatTag?()
                            if "#\(tag)".localizedStandardContains(term) {
                                return true
                            }
                        }
                    } else if term.unicodeScalars.first != "#" {
                        for tag in tags where tag.localizedStandardContains(term) {
                            return true
                        }
                    } else {
                        for tag in tags {
                            onFormatTag?()
                            if "#\(tag)".localizedStandardContains(term) {
                                return true
                            }
                        }
                    }
                }
                if let answer, !answer.isEmpty, answer.localizedStandardContains(term) {
                    return true
                }
                return false
            }

            enum StatusTone: Equatable, Sendable {
                case completed
                case pending
                case active
                case neutral
            }

            var statusTone: StatusTone {
                switch status.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
                case "completed", "done":
                    return .completed
                case "pending", "needs review", "proposed", "waiting":
                    return .pending
                case "scheduled", "open", "created", "in progress", "approved":
                    return .active
                default:
                    return .neutral
                }
            }
        }

        let id: Int
        let title: String
        let date: Date?
        let summary: String
        let transcript: String
        let actions: [Action]

        init(
            id: Int,
            title: String,
            date: Date?,
            summary: String = "",
            transcript: String,
            actions: [Action]
        ) {
            self.id = id
            self.title = title
            self.date = date
            self.summary = summary
            self.transcript = transcript
            self.actions = actions
        }

        struct Statistics: Equatable, Sendable {
            let wordCount: Int
            let estimatedReadingMinutes: Int
            let detectedLanguageName: String?
            let detectedEntities: [String]
            let completedActionCount: Int
            let openActionCount: Int
            let uniqueTags: [String]
        }

        /// Thread-safe bounded LRU cache for `Entry.statistics()` so SwiftUI inspector updates
        /// and note switching avoid repeating `NLTagger`/`NLLanguageRecognizer` work on `@MainActor`.
        final class StatisticsCache: @unchecked Sendable {
            static let shared = StatisticsCache()

            private let lock = NSLock()
            private let maxEntries: Int
            private var storage: [Entry: Statistics] = [:]
            private var order: [Entry] = []

            init(maxEntries: Int = 64) {
                self.maxEntries = max(1, maxEntries)
            }

            func cachedStatistics(for entry: Entry) -> Statistics? {
                lock.withLock {
                    guard let hit = storage[entry] else { return nil }
                    ByteBoundedLRUPolicy.touch(entry, in: &order)
                    return hit
                }
            }

            func statistics(
                for entry: Entry,
                compute: (Entry) -> Statistics = { $0.statistics() }
            ) -> Statistics {
                if let hit = cachedStatistics(for: entry) {
                    return hit
                }
                let computed = compute(entry)
                lock.withLock {
                    storage[entry] = computed
                    ByteBoundedLRUPolicy.touch(entry, in: &order)
                    ByteBoundedLRUPolicy.enforceBudget(
                        storage: &storage,
                        order: &order,
                        protectedKeys: [entry],
                        maxEntries: maxEntries,
                        maxBytes: Int.max,
                        byteCount: { _ in 0 }
                    )
                }
                return computed
            }

            func removeAll() {
                lock.withLock {
                    storage.removeAll()
                    order.removeAll()
                }
            }
        }

        func statistics() -> Statistics {
            let combined = [title, summary, transcript]
                .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                .joined(separator: "\n")
            let words = combined.split(whereSeparator: \.isWhitespace).count
            let minutes = words == 0 ? 0 : max(1, Int(ceil(Double(words) / 200.0)))
            let langCode = AppleNaturalLanguageEngine.dominantLanguageCode(for: combined)
            let langName = langCode.flatMap { Locale.current.localizedString(forLanguageCode: $0)?.capitalized } ?? langCode
            let entities = AppleNaturalLanguageEngine.extractNamedEntities(from: combined, limit: 8)
            let completed = actions.filter { $0.statusTone == .completed }.count
            let open = actions.count - completed
            var tagSeen = Set<String>()
            var tags: [String] = []
            for action in actions {
                for tag in action.tags where tagSeen.insert(tag.lowercased()).inserted {
                    tags.append(tag)
                }
            }
            return Statistics(
                wordCount: words,
                estimatedReadingMinutes: minutes,
                detectedLanguageName: langName,
                detectedEntities: entities,
                completedActionCount: completed,
                openActionCount: open,
                uniqueTags: tags
            )
        }

        func matches(_ query: String, onFormatTag: (() -> Void)? = nil) -> Bool {
            let terms = Archive.searchTerms(in: query)
            guard !terms.isEmpty else { return true }
            return terms.allSatisfy { containsTerm($0, onFormatTag: onFormatTag) }
        }

        /// Trimmed summary when non-empty and distinct from the trimmed transcript.
        var distinctSummary: String? {
            let trimmedSummary = summary.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedTranscript = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedSummary.isEmpty, trimmedSummary != trimmedTranscript else { return nil }
            return trimmedSummary
        }

        var canCopyTranscript: Bool {
            !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }

        var canExportMarkdown: Bool {
            canCopyTranscript || distinctSummary != nil || !actions.isEmpty
        }

        /// Formats actions into clean Markdown checklist lines (shared by Markdown export and Copy All Actions).
        func actionsChecklistMarkdown() -> String {
            var lines: [String] = []
            for action in actions {
                let done = action.statusTone == .completed
                var itemLine = "- [\(done ? "x" : " ")] \(action.title)"
                var meta: [String] = []
                if let schedule = action.scheduleLabel?.trimmingCharacters(in: .whitespacesAndNewlines), !schedule.isEmpty {
                    meta.append(schedule)
                }
                if !action.tags.isEmpty {
                    meta.append(action.tags.map { "#\($0)" }.joined(separator: " "))
                }
                if !meta.isEmpty {
                    itemLine += " (\(meta.joined(separator: " · ")))"
                }
                lines.append(itemLine)
                let trimmedNotes = action.notes.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmedNotes.isEmpty {
                    lines.append("  \(trimmedNotes)")
                }
            }
            return lines.joined(separator: "\n")
        }

        /// Formats the reviewed note and linked actions into clean Markdown (excluding any hidden drafts or metadata).
        func markdownExport() -> String {
            var lines: [String] = ["# \(title)"]
            if let date {
                lines.append("")
                lines.append("*\(date.formatted(date: .long, time: .shortened))*")
            }
            if let trimmedSummary = distinctSummary {
                lines.append("")
                lines.append("## Summary")
                lines.append("")
                lines.append(trimmedSummary)
            }
            let trimmedTranscript = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedTranscript.isEmpty {
                lines.append("")
                lines.append("## Transcript")
                lines.append("")
                lines.append(trimmedTranscript)
            }
            if !actions.isEmpty {
                lines.append("")
                lines.append("## Actions")
                lines.append("")
                lines.append(actionsChecklistMarkdown())
            }
            return lines.joined(separator: "\n")
        }

        func containsTerm(_ term: String, onFormatTag: (() -> Void)? = nil) -> Bool {
            if title.localizedStandardContains(term)
                || summary.localizedStandardContains(term)
                || transcript.localizedStandardContains(term) {
                return true
            }
            return actions.contains { action in
                action.containsTerm(term, onFormatTag: onFormatTag)
            }
        }
    }

    let id = UUID()
    let name: String
    let entries: [Entry]

    static func searchTerms(in query: String) -> [String] {
        var seen = Set<String>()
        var terms: [String] = []
        for part in query.split(whereSeparator: \.isWhitespace) {
            let term = String(part)
            let key = term.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            if seen.insert(key).inserted {
                terms.append(term)
            }
        }
        return terms
    }

    static func highlightRanges(in text: String, query: String, limit: Int = 500) -> [Range<String.Index>] {
        let terms = searchTerms(in: query).sorted { $0.count > $1.count }
        guard !text.isEmpty, !terms.isEmpty, limit > 0 else { return [] }
        var rawRanges: [Range<String.Index>] = []
        for term in terms {
            var cursor = text.startIndex
            while cursor < text.endIndex, rawRanges.count < limit {
                guard let range = text[cursor...].localizedStandardRange(of: term), !range.isEmpty else {
                    break
                }
                rawRanges.append(range)
                cursor = range.upperBound
            }
            if rawRanges.count >= limit { break }
        }
        guard !rawRanges.isEmpty else { return [] }
        rawRanges.sort { lhs, rhs in
            if lhs.lowerBound != rhs.lowerBound { return lhs.lowerBound < rhs.lowerBound }
            return lhs.upperBound > rhs.upperBound
        }
        var merged: [Range<String.Index>] = []
        for range in rawRanges {
            if let last = merged.last, range.lowerBound <= last.upperBound {
                if range.upperBound > last.upperBound {
                    merged[merged.count - 1] = last.lowerBound..<range.upperBound
                }
            } else {
                merged.append(range)
            }
        }
        return merged
    }

    private static func safeSummary(for session: MeekerSession, transcript: String) -> String {
        let primary = session.shareableSummary.trimmingCharacters(in: .whitespacesAndNewlines)
        let ideas = session.ideasSummary.trimmingCharacters(in: .whitespacesAndNewlines)
        let safeIdeas = session.captureAnswers?.values.contains(ideas) == true ? "" : ideas
        let candidate = primary.isEmpty ? safeIdeas : primary
        let trimmedTranscript = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        return candidate == trimmedTranscript ? "" : candidate
    }

    private static func scheduleLabel(for item: ActionItem) -> String? {
        if item.kind == .calendarEvent {
            guard let start = item.start?.trimmingCharacters(in: .whitespacesAndNewlines), !start.isEmpty else {
                return nil
            }
            if let label = item.formattedScheduleLabel?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty {
                return label
            }
            return start
        }
        if let label = item.formattedScheduleLabel?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty {
            return label
        }
        if let due = item.dueDate?.trimmingCharacters(in: .whitespacesAndNewlines), !due.isEmpty {
            return "Due \(due)"
        }
        return nil
    }

    private static func normalizedTags(for item: ActionItem) -> [String] {
        var seen = Set<String>()
        var tags: [String] = []
        for raw in item.tags ?? [] {
            let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "#"))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty, seen.insert(clean.lowercased()).inserted else { continue }
            tags.append(clean)
        }
        return tags
    }

    private static func researchAnswer(for item: ActionItem) -> String? {
        if let detailed = item.detailedAnswer?.trimmingCharacters(in: .whitespacesAndNewlines), !detailed.isEmpty {
            return detailed
        }
        if let condensed = item.condensedAnswer?.trimmingCharacters(in: .whitespacesAndNewlines), !condensed.isEmpty {
            return condensed
        }
        return nil
    }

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
        // A repeated action with large fields should not turn each search
        // into a scan of many times the total input size.
        var actionBytes = ArchiveFile.maximumBytes
        func actions(_ indices: Set<Int>) throws -> [Entry.Action] {
            try indices.sorted().map { index in
                let item = backup.actionItems[index]
                let notes = item.notes.trimmingCharacters(in: .whitespacesAndNewlines)
                let schedule = Self.scheduleLabel(for: item)
                let tags = Self.normalizedTags(for: item)
                let answer = Self.researchAnswer(for: item)
                let cost = item.title.utf8.count
                    + notes.utf8.count
                    + (schedule?.utf8.count ?? 0)
                    + tags.reduce(0) { $0 + $1.utf8.count }
                    + (answer?.utf8.count ?? 0)
                actionBytes -= cost
                guard actionBytes >= 0 else { throw ArchiveFile.Issue.tooManyLinks }
                return Entry.Action(
                    id: index,
                    title: item.title,
                    symbol: item.kind.iconName,
                    status: item.status.rawValue.capitalized,
                    notes: notes,
                    scheduleLabel: schedule,
                    tags: tags,
                    answer: answer
                )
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
            let summary = Self.safeSummary(for: session, transcript: text)
            guard !text.isEmpty || !summary.isEmpty || !links.isEmpty else { continue }
            unlinked.subtract(links)
            rows.append(Entry(
                id: index,
                title: session.title.isEmpty ? "Untitled conversation" : session.title,
                date: DateFormatting.parseISO(session.updatedAt) ?? session.captureDate,
                summary: summary,
                transcript: text,
                actions: try actions(links)
            ))
        }
        rows.sort { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
        if !unlinked.isEmpty {
            rows.append(Entry(id: -1, title: "Other actions", date: nil, transcript: "", actions: try actions(unlinked)))
        }
        entries = rows
    }

    func matching(_ search: String, onFormatTag: (() -> Void)? = nil) -> [Entry] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty ? entries : entries.filter { $0.matches(query, onFormatTag: onFormatTag) }
    }
}

/// Keep indices into the immutable fields that the reader already displays.
/// Only visible sidebar rows need to allocate strings for an excerpt.
struct ArchiveMatch: Sendable {
    enum Source: Sendable {
        case title, summary, note, action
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

    init(text: String, range: Range<String.Index>, source: Source) {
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
actor ArchiveSearch {
    struct Page: Sendable {
        var entries: [Archive.Entry] = []
        var matches: [Int: ArchiveMatch] = [:]
    }

    enum MatchOutcome: Sendable {
        case match(ArchiveMatch)
        case noMatch
        case cancelled
    }

    enum ScanField: Equatable, Hashable, Sendable {
        case title
        case summary
        case transcript
        case actionTitle(Int)
        case actionNotes(Int)
        case actionScheduleLabel(Int)
        case actionTags(Int)
        case actionAnswer(Int)
    }

    func find(_ query: String, in archive: Archive) -> Page? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let terms = Archive.searchTerms(in: trimmed)
        guard !terms.isEmpty else { return Page(entries: archive.entries) }
        var page = Page()
        for entry in archive.entries {
            if Task.isCancelled { return nil }
            switch matchEntry(entry, query: trimmed, terms: terms) {
            case .match(let match):
                page.entries.append(entry)
                page.matches[entry.id] = match
            case .noMatch:
                continue
            case .cancelled:
                return nil
            }
        }
        return page
    }

    nonisolated func matchEntry(
        _ entry: Archive.Entry,
        query: String,
        terms: [String],
        isCancelled: () -> Bool = { Task.isCancelled },
        onScan: ((ScanField, String, Bool) -> Void)? = nil,
        onFormatTags: (() -> Void)? = nil
    ) -> MatchOutcome {
        guard !terms.isEmpty else {
            return isCancelled() ? .cancelled : .noMatch
        }
        var matchedTerms = Array(repeating: false, count: terms.count)
        var unmatched = terms.count
        var best: (score: Int, priority: Int, match: ArchiveMatch)?
        let targetExactScore = terms.count == 1 ? 1 : terms.count + 1
        let queryHasHash = terms.contains { $0.unicodeScalars.contains("#") }

        enum FieldResult {
            case continueSearch
            case foundExactMatch
            case cancelled
        }

        func scanRange(
            of needle: String,
            in text: String,
            field: ScanField,
            isExactPhrase: Bool
        ) -> Range<String.Index>? {
            onScan?(field, needle, isExactPhrase)
            return text.localizedStandardRange(of: needle)
        }

        func consider(
            _ text: String,
            field: ScanField,
            source: ArchiveMatch.Source,
            priority: Int
        ) -> FieldResult {
            if isCancelled() { return .cancelled }
            guard !text.isEmpty else { return .continueSearch }

            var fieldHits = 0
            var earliest: Range<String.Index>?
            for (index, term) in terms.enumerated() {
                if index > 0 && isCancelled() { return .cancelled }
                if let range = scanRange(of: term, in: text, field: field, isExactPhrase: false) {
                    fieldHits += 1
                    if !matchedTerms[index] {
                        matchedTerms[index] = true
                        unmatched -= 1
                    }
                    if earliest == nil || range.lowerBound < earliest!.lowerBound {
                        earliest = range
                    }
                }
            }

            if terms.count > 1 && fieldHits == terms.count {
                if isCancelled() { return .cancelled }
                if let exactRange = scanRange(of: query, in: text, field: field, isExactPhrase: true) {
                    let candidate = ArchiveMatch(text: text, range: exactRange, source: source)
                    if best == nil || targetExactScore > best!.score
                        || (targetExactScore == best!.score && priority < best!.priority) {
                        best = (targetExactScore, priority, candidate)
                    }
                    return best!.score == targetExactScore ? .foundExactMatch : .continueSearch
                }
            }

            if fieldHits > 0, let earliest {
                let candidate = ArchiveMatch(text: text, range: earliest, source: source)
                if best == nil || fieldHits > best!.score
                    || (fieldHits == best!.score && priority < best!.priority) {
                    best = (fieldHits, priority, candidate)
                }
            }
            return (unmatched == 0 && (best?.score ?? 0) >= targetExactScore)
                ? .foundExactMatch
                : .continueSearch
        }

        func considerTags(_ tags: [String], actionIndex: Int) -> FieldResult {
            if isCancelled() { return .cancelled }
            guard !tags.isEmpty else { return .continueSearch }
            let field = ScanField.actionTags(actionIndex)

            var hitTermIndex: Int?
            var hitTagIndex = 0
            var hitLowerDelta = 0
            var hitUpperDelta = 0
            var hitIncludesHash = false
            var hitSingleHashTag: String?
            var checkedAny = false

            outer: for (termIndex, term) in terms.enumerated() {
                let termHasHash = queryHasHash && term.unicodeScalars.contains("#")
                for (tagIndex, tag) in tags.enumerated() {
                    if checkedAny && isCancelled() { return .cancelled }
                    checkedAny = true

                    if !termHasHash {
                        if let range = scanRange(of: term, in: tag, field: field, isExactPhrase: false) {
                            hitTermIndex = termIndex
                            hitTagIndex = tagIndex
                            hitLowerDelta = tag.utf8.distance(from: tag.startIndex, to: range.lowerBound)
                            hitUpperDelta = tag.utf8.distance(from: tag.startIndex, to: range.upperBound)
                            hitIncludesHash = false
                            break outer
                        }
                    } else if term.first == "#" {
                        onScan?(field, term, false)
                        let suffix = term.dropFirst()
                        if !suffix.isEmpty && !tag.localizedStandardContains(suffix) {
                            continue
                        }
                        let hashTag = "#\(tag)"
                        if let range = hashTag.localizedStandardRange(of: term) {
                            hitTermIndex = termIndex
                            hitTagIndex = tagIndex
                            hitLowerDelta = hashTag.utf8.distance(from: hashTag.startIndex, to: range.lowerBound)
                            hitUpperDelta = hashTag.utf8.distance(from: hashTag.startIndex, to: range.upperBound)
                            hitIncludesHash = true
                            hitSingleHashTag = hashTag
                            break outer
                        }
                    } else if term.unicodeScalars.first != "#" {
                        if let range = scanRange(of: term, in: tag, field: field, isExactPhrase: false) {
                            hitTermIndex = termIndex
                            hitTagIndex = tagIndex
                            hitLowerDelta = tag.utf8.distance(from: tag.startIndex, to: range.lowerBound)
                            hitUpperDelta = tag.utf8.distance(from: tag.startIndex, to: range.upperBound)
                            hitIncludesHash = false
                            break outer
                        }
                    } else {
                        let hashTag = "#\(tag)"
                        if let range = scanRange(of: term, in: hashTag, field: field, isExactPhrase: false) {
                            hitTermIndex = termIndex
                            hitTagIndex = tagIndex
                            hitLowerDelta = hashTag.utf8.distance(from: hashTag.startIndex, to: range.lowerBound)
                            hitUpperDelta = hashTag.utf8.distance(from: hashTag.startIndex, to: range.upperBound)
                            hitIncludesHash = true
                            hitSingleHashTag = hashTag
                            break outer
                        }
                    }
                }
            }

            guard let startTermIndex = hitTermIndex else {
                return .continueSearch
            }

            if isCancelled() { return .cancelled }
            onFormatTags?()
            let formatted: String
            let hitBaseUTF8Offset: Int
            if tags.count == 1, hitIncludesHash, let single = hitSingleHashTag {
                formatted = single
                hitBaseUTF8Offset = 0
            } else {
                var built = ""
                built.reserveCapacity(tags.reduce(0) { $0 + $1.utf8.count + 2 })
                var offset = 0
                for (tagIndex, tag) in tags.enumerated() {
                    if tagIndex > 0 { built.append(" ") }
                    let hashStartOffset = built.utf8.count
                    built.append("#")
                    let tagStartOffset = built.utf8.count
                    if tagIndex == hitTagIndex {
                        offset = hitIncludesHash ? hashStartOffset : tagStartOffset
                    }
                    built.append(tag)
                }
                formatted = built
                hitBaseUTF8Offset = offset
            }

            let mappedLower = formatted.utf8.index(formatted.startIndex, offsetBy: hitBaseUTF8Offset + hitLowerDelta)
            let mappedUpper = formatted.utf8.index(formatted.startIndex, offsetBy: hitBaseUTF8Offset + hitUpperDelta)
            var earliest: Range<String.Index>? = mappedLower..<mappedUpper

            var fieldHits = 1
            if !matchedTerms[startTermIndex] {
                matchedTerms[startTermIndex] = true
                unmatched -= 1
            }

            if startTermIndex + 1 < terms.count {
                for index in (startTermIndex + 1)..<terms.count {
                    if isCancelled() { return .cancelled }
                    if let range = scanRange(of: terms[index], in: formatted, field: field, isExactPhrase: false) {
                        fieldHits += 1
                        if !matchedTerms[index] {
                            matchedTerms[index] = true
                            unmatched -= 1
                        }
                        if earliest == nil || range.lowerBound < earliest!.lowerBound {
                            earliest = range
                        }
                    }
                }
            }

            if terms.count > 1 && fieldHits == terms.count {
                if isCancelled() { return .cancelled }
                if let exactRange = scanRange(of: query, in: formatted, field: field, isExactPhrase: true) {
                    let candidate = ArchiveMatch(text: formatted, range: exactRange, source: .action)
                    if best == nil || targetExactScore > best!.score
                        || (targetExactScore == best!.score && 3 < best!.priority) {
                        best = (targetExactScore, 3, candidate)
                    }
                    return best!.score == targetExactScore ? .foundExactMatch : .continueSearch
                }
            }

            if let earliest {
                let candidate = ArchiveMatch(text: formatted, range: earliest, source: .action)
                if best == nil || fieldHits > best!.score
                    || (fieldHits == best!.score && 3 < best!.priority) {
                    best = (fieldHits, 3, candidate)
                }
            }
            return (unmatched == 0 && (best?.score ?? 0) >= targetExactScore)
                ? .foundExactMatch
                : .continueSearch
        }

        switch consider(entry.title, field: .title, source: .title, priority: 0) {
        case .foundExactMatch: return best.map { .match($0.match) } ?? .noMatch
        case .cancelled: return .cancelled
        case .continueSearch: break
        }
        switch consider(entry.summary, field: .summary, source: .summary, priority: 1) {
        case .foundExactMatch: return best.map { .match($0.match) } ?? .noMatch
        case .cancelled: return .cancelled
        case .continueSearch: break
        }
        switch consider(entry.transcript, field: .transcript, source: .note, priority: 2) {
        case .foundExactMatch: return best.map { .match($0.match) } ?? .noMatch
        case .cancelled: return .cancelled
        case .continueSearch: break
        }
        for (actionIndex, action) in entry.actions.enumerated() {
            switch consider(action.title, field: .actionTitle(actionIndex), source: .action, priority: 3) {
            case .foundExactMatch: return best.map { .match($0.match) } ?? .noMatch
            case .cancelled: return .cancelled
            case .continueSearch: break
            }
            if !action.notes.isEmpty {
                switch consider(action.notes, field: .actionNotes(actionIndex), source: .action, priority: 3) {
                case .foundExactMatch: return best.map { .match($0.match) } ?? .noMatch
                case .cancelled: return .cancelled
                case .continueSearch: break
                }
            }
            if let scheduleLabel = action.scheduleLabel, !scheduleLabel.isEmpty {
                switch consider(scheduleLabel, field: .actionScheduleLabel(actionIndex), source: .action, priority: 3) {
                case .foundExactMatch: return best.map { .match($0.match) } ?? .noMatch
                case .cancelled: return .cancelled
                case .continueSearch: break
                }
            }
            if !action.tags.isEmpty {
                switch considerTags(action.tags, actionIndex: actionIndex) {
                case .foundExactMatch: return best.map { .match($0.match) } ?? .noMatch
                case .cancelled: return .cancelled
                case .continueSearch: break
                }
            }
            if let answer = action.answer, !answer.isEmpty {
                switch consider(answer, field: .actionAnswer(actionIndex), source: .action, priority: 3) {
                case .foundExactMatch: return best.map { .match($0.match) } ?? .noMatch
                case .cancelled: return .cancelled
                case .continueSearch: break
                }
            }
        }
        return unmatched == 0 ? (best.map { .match($0.match) } ?? .noMatch) : .noMatch
    }
}

/// JSON decoding is synchronous. Serialize it off the main actor so rapid
/// replacement opens cannot keep multiple large decodes running in parallel.
private actor ArchiveLoader {
    func load(_ url: URL) throws -> Archive { try Archive(url: url) }
}

/// Bounded, read-only LRU history of recently opened local Meeker JSON backups.
/// Persists app-scoped read-only security-scoped bookmarks so `File > Open Recent`
/// and Welcome recents remain readable across sandboxed relaunches, with a raw-path
/// fallback when running unsandboxed (for example, CLI unit tests with synthetic paths).
struct RecentBackupsStore {
    static let maxItems = 8
    static let bookmarksKey = "archive.recentBackupBookmarks"
    static let legacyPathsKey = "archive.recentBackupPaths"

    struct Entry: Codable, Equatable {
        let bookmarkData: Data?
        let path: String
    }

    private let defaults: UserDefaults
    private let isSandboxed: Bool

    init(
        defaults: UserDefaults = .standard,
        isSandboxed: Bool = ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil
    ) {
        self.defaults = defaults
        self.isSandboxed = isSandboxed
    }

    private static func isValidBackupURL(_ url: URL) -> Bool {
        url.isFileURL
            && ["", "localhost"].contains(url.host?.lowercased() ?? "")
            && url.pathExtension.lowercased() == "json"
            && !url.path.utf8.contains(0)
    }

    private static func canonicalPath(for url: URL) -> String {
        url.standardizedFileURL.resolvingSymlinksInPath().path
    }

    private func createBookmark(for url: URL) -> Data? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        if let scopedData = try? url.bookmarkData(
            options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        ) {
            return scopedData
        }
        guard !isSandboxed else { return nil }
        return try? url.bookmarkData(
            options: [],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
    }

    private func resolveBookmark(_ data: Data) -> (url: URL, refreshedData: Data?)? {
        var isStale = false
        let resolved: URL
        if let scopedURL = try? URL(
            resolvingBookmarkData: data,
            options: .withSecurityScope,
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        ) {
            resolved = scopedURL
        } else if !isSandboxed,
                  let plainURL = try? URL(
                      resolvingBookmarkData: data,
                      options: [],
                      relativeTo: nil,
                      bookmarkDataIsStale: &isStale
                  ) {
            resolved = plainURL
        } else {
            return nil
        }

        // Keep `resolved` unmodified so its security-scope token remains attached.
        let scoped = resolved.startAccessingSecurityScopedResource()
        defer { if scoped { resolved.stopAccessingSecurityScopedResource() } }
        guard Self.isValidBackupURL(resolved),
              FileManager.default.fileExists(atPath: resolved.path) else {
            return nil
        }
        if let values = try? resolved.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey]),
           values.isSymbolicLink == true || values.isRegularFile == false {
            return nil
        }
        let refreshed = isStale ? createBookmark(for: resolved) : nil
        return (resolved, refreshed)
    }

    private func decodeStoredEntries() -> (entries: [Entry], migratedLegacy: Bool) {
        if let data = defaults.data(forKey: Self.bookmarksKey),
           let decoded = try? JSONDecoder().decode([Entry].self, from: data) {
            return (decoded, false)
        }
        if let legacy = defaults.stringArray(forKey: Self.legacyPathsKey), !legacy.isEmpty {
            return (legacy.map { Entry(bookmarkData: nil, path: $0) }, true)
        }
        return ([], false)
    }

    private func persist(_ entries: [Entry]) {
        if entries.isEmpty {
            defaults.removeObject(forKey: Self.bookmarksKey)
        } else if let encoded = try? JSONEncoder().encode(entries) {
            defaults.set(encoded, forKey: Self.bookmarksKey)
        }
        defaults.removeObject(forKey: Self.legacyPathsKey)
    }

    private func resolveStoredEntries() -> (urls: [URL], entries: [Entry], mutated: Bool) {
        let (stored, migratedLegacy) = decodeStoredEntries()
        var mutated = migratedLegacy
        var seen = Set<String>()
        var urls: [URL] = []
        var kept: [Entry] = []

        for entry in stored {
            if let data = entry.bookmarkData {
                guard let resolved = resolveBookmark(data) else {
                    mutated = true
                    continue
                }
                let key = Self.canonicalPath(for: resolved.url)
                guard seen.insert(key).inserted else {
                    mutated = true
                    continue
                }
                if resolved.refreshedData != nil {
                    mutated = true
                }
                urls.append(resolved.url)
                kept.append(Entry(bookmarkData: resolved.refreshedData ?? data, path: resolved.url.path))
            } else {
                guard !isSandboxed else {
                    mutated = true
                    continue
                }
                let url = URL(fileURLWithPath: entry.path).standardizedFileURL
                guard Self.isValidBackupURL(url) else {
                    mutated = true
                    continue
                }
                let key = Self.canonicalPath(for: url)
                guard seen.insert(key).inserted else {
                    mutated = true
                    continue
                }
                urls.append(url)
                kept.append(Entry(bookmarkData: nil, path: url.path))
            }
            if urls.count >= Self.maxItems {
                if stored.count > kept.count {
                    mutated = true
                }
                break
            }
        }
        return (urls, kept, mutated)
    }

    func load() -> [URL] {
        let resolved = resolveStoredEntries()
        if resolved.mutated {
            persist(resolved.entries)
        }
        return resolved.urls
    }

    func storedEntries() -> [Entry] {
        decodeStoredEntries().entries
    }

    @discardableResult
    func record(_ url: URL) -> [URL] {
        guard Self.isValidBackupURL(url) else { return load() }
        let bookmarkData = createBookmark(for: url)
        let existing = resolveStoredEntries()
        if isSandboxed && bookmarkData == nil {
            if existing.mutated {
                persist(existing.entries)
            }
            return existing.urls
        }

        let targetKey = Self.canonicalPath(for: url)
        var urls: [URL] = [url]
        var entries: [Entry] = [Entry(bookmarkData: bookmarkData, path: url.standardizedFileURL.path)]

        for (existingURL, existingEntry) in zip(existing.urls, existing.entries) {
            guard Self.canonicalPath(for: existingURL) != targetKey else { continue }
            urls.append(existingURL)
            entries.append(existingEntry)
            if urls.count >= Self.maxItems { break }
        }
        persist(entries)
        return urls
    }

    @discardableResult
    func clear() -> [URL] {
        defaults.removeObject(forKey: Self.bookmarksKey)
        defaults.removeObject(forKey: Self.legacyPathsKey)
        return []
    }
}

@MainActor @Observable
final class ArchiveReader {
    private(set) var archive: Archive?
    private(set) var currentURL: URL?
    private(set) var recentBackups: [URL]
    private(set) var loading = false
    let narration: ReadAloud
    private let recentStore: RecentBackupsStore
    private let renderPrintCopy: ReadingCopy.PrintRenderer
    private let presentPrintCopy: ReadingCopy.PrintPresenter
    private let presentPrintError: ReadingCopy.PrintErrorPresenter
    private var printTicket = UUID()
    private(set) var printTask: Task<Void, Never>?
    var selection: Int? {
        didSet {
            if oldValue != selection {
                narration.stop()
                cancelPendingPrint()
            }
        }
    }

    init(
        narration: ReadAloud = ReadAloud(),
        defaults: UserDefaults = .standard,
        renderPrintCopy: @escaping ReadingCopy.PrintRenderer = { try await ReadingCopy.make(for: $0) },
        presentPrintCopy: @escaping ReadingCopy.PrintPresenter = { copy, title in
            try ReadingCopy.presentPrintOperation(for: copy, title: title)
        },
        presentPrintError: @escaping ReadingCopy.PrintErrorPresenter = { error in
            ReadingCopy.presentPrintError(error)
        }
    ) {
        self.narration = narration
        self.recentStore = RecentBackupsStore(defaults: defaults)
        self.recentBackups = recentStore.load()
        self.renderPrintCopy = renderPrintCopy
        self.presentPrintCopy = presentPrintCopy
        self.presentPrintError = presentPrintError
    }

    func cancelPendingPrint() {
        printTicket = UUID()
        printTask?.cancel()
        printTask = nil
    }

    @discardableResult
    func printEntry(_ entry: Archive.Entry) -> Task<Void, Never> {
        narration.stop()
        printTask?.cancel()
        let ticket = UUID()
        let archiveID = archive?.id
        printTicket = ticket
        let task = ReadingCopy.printEntry(
            entry,
            isCurrent: { [weak self] in
                guard let self else { return false }
                return self.printTicket == ticket && self.archive?.id == archiveID
            },
            render: renderPrintCopy,
            present: presentPrintCopy,
            presentError: presentPrintError,
            onComplete: { [weak self] in
                guard let self, self.printTicket == ticket else { return }
                self.printTask = nil
            }
        )
        printTask = task
        return task
    }

    func clearRecentBackups() {
        recentBackups = recentStore.clear()
    }

    var selectedEntry: Archive.Entry? {
        guard let selection else { return nil }
        return results.first(where: { $0.id == selection })
    }

    @discardableResult
    func selectAdjacentEntry(offset: Int) -> Int? {
        guard !results.isEmpty, offset != 0 else { return selection }
        guard let current = selection,
              let currentIndex = results.firstIndex(where: { $0.id == current }) else {
            selection = offset > 0 ? results.first?.id : results.last?.id
            return selection
        }
        let targetIndex = min(results.count - 1, max(0, currentIndex + offset))
        selection = results[targetIndex].id
        return selection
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
                self.cancelPendingPrint()
                self.narration.stop()
                Archive.Entry.StatisticsCache.shared.removeAll()
                self.archive = document
                self.currentURL = url
                self.recentBackups = self.recentStore.record(url)
                self.resetSearch()
            case .failure(let issue):
                self.error = issue.localizedDescription
                if let cocoa = issue as? CocoaError, cocoa.code == .fileReadNoSuchFile {
                    self.recentBackups = self.recentStore.load()
                }
            }
        }
    }

    func close() {
        cancelPendingPrint()
        narration.stop()
        Archive.Entry.StatisticsCache.shared.removeAll()
        request = UUID()
        worker?.cancel()
        worker = nil
        loading = false
        archive = nil
        currentURL = nil
        resetSearch()
        error = nil
    }
}
