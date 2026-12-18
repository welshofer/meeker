import Foundation

public struct MemoryTopic: Identifiable, Hashable, Sendable {
    public let id: String
    public let label: String
    public let sessionCount: Int
    public let mentions: Int

    public init(id: String, label: String, sessionCount: Int, mentions: Int) {
        self.id = id
        self.label = label
        self.sessionCount = sessionCount
        self.mentions = mentions
    }
}

public struct DailyCadencePoint: Identifiable, Hashable, Sendable {
    public let id: String // YYYY-MM-DD
    public let shortLabel: String
    public let count: Int

    public init(id: String, shortLabel: String, count: Int) {
        self.id = id
        self.shortLabel = shortLabel
        self.count = count
    }
}

/// Deterministic Second Brain topic extraction, capture cadence analytics, and full archive Markdown formatting.
public enum MemoryTopicExtractor {
    private static let stopWords: Set<String> = [
        "about", "above", "after", "again", "against", "almost", "also", "always", "another",
        "around", "because", "been", "before", "being", "between", "both", "could", "does",
        "doing", "done", "down", "during", "each", "either", "every", "first", "from", "going",
        "gonna", "have", "having", "here", "into", "just", "keep", "know", "like", "look",
        "make", "many", "maybe", "meeker", "more", "most", "much", "must", "need", "next",
        "note", "notes", "only", "other", "over", "really", "remind", "reminder", "right",
        "said", "same", "schedule", "session", "should", "since", "some", "something", "still",
        "such", "sure", "take", "talk", "than", "that", "their", "them", "then", "there",
        "these", "they", "thing", "things", "think", "this", "those", "through", "time",
        "today", "tomorrow", "under", "until", "very", "voice", "want", "week", "were",
        "what", "when", "where", "which", "while", "will", "with", "would", "your", "yourself",
        "capture", "captured", "ideas", "summary", "action", "actions", "task", "tasks",
        "call", "email", "send", "check", "find", "quick", "start", "before", "after",
    ]

    private static let preservedAcronyms: Set<String> = [
        "ai", "api", "adk", "aws", "gcp", "ios", "llm", "mcp", "okr", "pdf", "pr", "qa", "sql", "ui", "ux",
    ]

    /// Extracts recurring topics ranked by unique session count, then mention score, then alphabetically.
    public static func extractTopTopics(from sessions: [MeekerSession], limit: Int = 8) -> [MemoryTopic] {
        guard !sessions.isEmpty, limit > 0 else { return [] }

        var sessionHits: [String: Set<String>] = [:]
        var mentionScores: [String: Int] = [:]
        var displayCounts: [String: [String: Int]] = [:]

        for session in sessions {
            let weightedSegments: [(String, Int)] = [
                (session.title, 2),
                (session.ideasSummary, 2),
                (session.shareableSummary, 1),
                (session.memoryTranscript, 1),
            ]
            for (segment, weight) in weightedSegments {
                for rawToken in tokenize(segment) {
                    let key = rawToken.lowercased()
                    guard isEligibleTopic(key) else { continue }
                    sessionHits[key, default: []].insert(session.id)
                    mentionScores[key, default: 0] += weight
                    displayCounts[key, default: [:]][canonicalLabel(for: rawToken, key: key), default: 0] += 1
                }
            }
        }

        let ranked = sessionHits.keys.compactMap { key -> MemoryTopic? in
            let sCount = sessionHits[key]?.count ?? 0
            let score = mentionScores[key] ?? 0
            // Require either >=2 mentions or multi-session appearance when we have multiple sessions
            if sessions.count > 1 && sCount == 1 && score < 2 {
                return nil
            }
            let bestLabel = displayCounts[key]?
                .sorted { lhs, rhs in
                    if lhs.value != rhs.value { return lhs.value > rhs.value }
                    return lhs.key < rhs.key
                }
                .first?.key ?? key.capitalized
            return MemoryTopic(id: key, label: bestLabel, sessionCount: sCount, mentions: score)
        }
        .sorted { lhs, rhs in
            if lhs.sessionCount != rhs.sessionCount { return lhs.sessionCount > rhs.sessionCount }
            if lhs.mentions != rhs.mentions { return lhs.mentions > rhs.mentions }
            return lhs.id < rhs.id
        }

        return Array(ranked.prefix(limit))
    }

    /// Computes daily session counts across the last 7 local days (oldest first, ending on referenceDate).
    public static func sevenDayCadence(
        from sessions: [MeekerSession],
        referenceDate: Date = Date(),
        calendar: Calendar = .current
    ) -> [DailyCadencePoint] {
        var countsByYMD: [String: Int] = [:]
        for session in sessions {
            let ymd: String
            if let parsed = DateFormatting.parseISO(session.updatedAt) ?? DateFormatting.parseISO(session.createdAt) {
                ymd = ymdString(parsed, calendar: calendar)
            } else {
                ymd = String(session.updatedAt.prefix(10))
            }
            if ymd.count == 10 {
                countsByYMD[ymd, default: 0] += 1
            }
        }

        let weekdayFmt = DateFormatter()
        weekdayFmt.calendar = calendar
        weekdayFmt.timeZone = calendar.timeZone
        weekdayFmt.locale = Locale(identifier: "en_US_POSIX")
        weekdayFmt.dateFormat = "E"

        let startOfToday = calendar.startOfDay(for: referenceDate)
        return (0..<7).reversed().compactMap { offset -> DailyCadencePoint? in
            guard let day = calendar.date(byAdding: .day, value: -offset, to: startOfToday) else { return nil }
            let ymd = ymdString(day, calendar: calendar)
            let short = String(weekdayFmt.string(from: day).prefix(3))
            return DailyCadencePoint(id: ymd, shortLabel: short, count: countsByYMD[ymd] ?? 0)
        }
    }

    private static func ymdString(_ date: Date, calendar: Calendar) -> String {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", comps.year ?? 0, comps.month ?? 0, comps.day ?? 0)
    }

    /// Store offsets so legacy actions with the same ID remain distinct.
    /// A row linked both directly and by ID should still appear only once.
    struct ArchiveActionIndex {
        private var bySession: [String: [Int]] = [:]
        private var byID: [String: [Int]] = [:]

        init(actions: some Sequence<ActionItem>) {
            for (offset, item) in actions.enumerated() {
                bySession[item.sessionId, default: []].append(offset)
                byID[item.id, default: []].append(offset)
            }
        }

        func offsets(for session: MeekerSession) -> [Int] {
            let owned = bySession[session.id] ?? []
            guard !session.actionItemIds.isEmpty else { return owned }
            var matches = Set(owned)
            for id in Set(session.actionItemIds) {
                if let linked = byID[id] { matches.formUnion(linked) }
            }
            return matches.sorted()
        }
    }

    /// Exports the entire Second Brain archive as a clean, self-contained Markdown document.
    public static func formatFullArchiveMarkdown(
        sessions: [MeekerSession],
        actionItems: [ActionItem],
        exportedAt: Date = Date()
    ) -> String {
        // Stored analytics can still describe the transcript before a correction.
        let totalWords = sessions.reduce(0) { $0 + MarkdownExporter.wordCount($1.memoryTranscript) }
        let openActions = actionItems.count {
            $0.status != .completed && $0.status != .dismissed && $0.status != .undone
        }
        var parts: [String] = [
            "# Meeker Second Brain Archive",
            "*Exported \(DateFormatting.ymdString(exportedAt)) · \(sessions.count) sessions · \(totalWords) words · \(openActions) open actions*",
        ]

        let topics = extractTopTopics(from: sessions, limit: 8)
        if !topics.isEmpty {
            let topicLine = topics.map { "`\($0.label)` (\($0.sessionCount))" }.joined(separator: " · ")
            parts.append("**Top Themes:** \(topicLine)")
        }

        if sessions.isEmpty {
            parts.append("_No archived voice sessions yet._")
            return parts.joined(separator: "\n\n")
        }

        let index = ArchiveActionIndex(actions: actionItems)
        let sorted = sessions.sorted { $0.updatedAt > $1.updatedAt }
        for session in sorted {
            let linked = index.offsets(for: session).map { actionItems[$0] }
            let block = MarkdownExporter.formatSession(
                title: session.title,
                transcript: session.memoryTranscript,
                liveSummary: session.shareableSummary,
                ideasSummary: session.ideasSummary,
                actionItems: linked,
                exportedAt: DateFormatting.parseISO(session.updatedAt) ?? exportedAt
            )
            parts.append("---\n\n\(block)")
        }

        return parts.joined(separator: "\n\n")
    }

    private static func tokenize(_ text: String) -> [String] {
        text.components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }

    private static func isEligibleTopic(_ key: String) -> Bool {
        guard !stopWords.contains(key) else { return false }
        if key.allSatisfy(\.isNumber) { return false }
        if preservedAcronyms.contains(key) { return true }
        return key.count >= 4
    }

    private static func canonicalLabel(for raw: String, key: String) -> String {
        if preservedAcronyms.contains(key) {
            return key == "ios" ? "iOS" : key.uppercased()
        }
        if raw.count >= 2 && raw == raw.uppercased() && raw.count <= 5 {
            return raw
        }
        return key.prefix(1).uppercased() + key.dropFirst()
    }
}
