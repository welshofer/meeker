import Foundation

extension DateFormatting {
    /// A reminder can have a local wall clock without seconds. Leave floating
    /// days and absolute timestamps in their original format.
    static func parseReminderDeadline(_ raw: String) -> Date? {
        parseISO(raw.count == 16 && raw.contains("T") ? raw + ":00" : raw)
    }
}

/// Display a linked reminder once with its Meeker actions and its current Apple list and deadline.
/// The two sources stay separate so an Apple-only item cannot enter the Meeker action store.
public struct PlanReminder: Identifiable, Sendable {
    public enum Source: Sendable {
        case meeker(ActionItem)
        case apple(AppleReminderItem)
    }
    public let source: Source
    public let id: String
    public let title: String
    public let notes: String
    public let listID: String?
    public let listName: String
    public let colorHex: String?
    public let dueDay: String?
    public let date: Date?
    public let timed: Bool
    public let priority: ActionPriority
    public let pinned: Bool
    public let tags: [String]
    private let updatedAt: Date

    private init(source: Source, task: ActionItem?, apple: AppleReminderItem?) {
        self.source = source
        id = task.map { "meeker:\($0.id)" } ?? "apple:\(apple?.id ?? "")"
        title = task?.title ?? apple?.title ?? ""
        notes = task?.notes ?? apple?.notes ?? ""
        listID = apple?.listId ?? task?.suggestedReminderListId
        listName = apple?.listName ?? task?.suggestedReminderListName ?? "Meeker"
        colorHex = apple?.listColorHex
        pinned = task?.pinned == true
        tags = task?.tags ?? []
        priority = task?.effectivePriority ?? apple?.priority ?? .normal
        updatedAt = DateFormatting.parseISO(task?.updatedAt ?? apple?.updatedAt ?? "") ?? .distantPast
        let raw = apple == nil ? task?.dueDate : apple?.dueDate
        dueDay = ReminderDay.dayKey(raw)
        if let raw, let time = apple?.dueTime, !time.isEmpty {
            date = DateFormatting.parseISO("\(raw)T\(time):00")
            timed = true
        } else {
            date = raw.flatMap(DateFormatting.parseReminderDeadline)
            timed = raw?.contains("T") == true
        }
    }

    public static func open(actions: [ActionItem], apple: [AppleReminderItem]) -> [Self] {
        let native = apple.filter { !$0.isCompleted }
        let linked = Dictionary(native.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let tasks = actions.filter { $0.kind == .task && $0.status == .created }
        return tasks.map { item in
            Self(source: .meeker(item), task: item, apple: item.appleEventId.flatMap { linked[$0] })
        } + AppleReminderItem.unlinkedOpen(native, actions: actions).map {
            Self(source: .apple($0), task: nil, apple: $0)
        }
    }

    public func isOverdue(on day: String) -> Bool { dueDay.map { $0 < day } ?? false }

    public func isDue(on day: String, includingOverdue: Bool) -> Bool {
        dueDay == day || (includingOverdue && isOverdue(on: day))
    }

    public func matches(_ query: String, tag: String?) -> Bool {
        let normalized = tags.map { $0.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "#")).lowercased() }
        if let tag, !normalized.contains(tag) { return false }
        guard !query.isEmpty else { return true }
        var text = [title, notes, listName, dueDay ?? "", normalized.map { "#" + $0 }.joined(separator: " ")].joined(separator: " ")
        if case .meeker(let item) = source { text += " " + (item.sourceText ?? "") }
        return query.split(whereSeparator: \.isWhitespace).allSatisfy { text.localizedStandardContains(String($0)) }
    }

    public static func sorted(_ items: [Self], by order: TaskSortOrder) -> [Self] {
        items.sorted { a, b in
            if order == .newest {
                if a.updatedAt != b.updatedAt { return a.updatedAt > b.updatedAt }
            } else {
                if order == .smart {
                    if a.pinned != b.pinned { return a.pinned }
                    if a.priority != b.priority { return a.priority > b.priority }
                }
                if a.date != b.date { return (a.date ?? .distantFuture) < (b.date ?? .distantFuture) }
                if a.priority != b.priority { return a.priority > b.priority }
                if order == .smart && a.updatedAt != b.updatedAt { return a.updatedAt > b.updatedAt }
            }
            return a.title.localizedStandardCompare(b.title) == .orderedAscending
        }
    }

    public static func scopeCounts(in items: [Self], today: String) -> PlanReminderScopeCounts {
        var todayCount = 0
        var overdueCount = 0
        var priorityCount = 0
        var listCounts: [String: Int] = [:]
        listCounts.reserveCapacity(8)
        for item in items {
            if item.isOverdue(on: today) {
                overdueCount += 1
                todayCount += 1
            } else if item.dueDay == today {
                todayCount += 1
            }
            if item.priority >= .high {
                priorityCount += 1
            }
            if let listID = item.listID {
                listCounts[listID, default: 0] += 1
            }
        }
        return PlanReminderScopeCounts(
            today: todayCount,
            open: items.count,
            overdue: overdueCount,
            priority: priorityCount,
            byListID: listCounts
        )
    }
}

public struct PlanReminderScopeCounts: Equatable, Sendable {
    public let today: Int
    public let open: Int
    public let overdue: Int
    public let priority: Int
    public let byListID: [String: Int]

    public init(today: Int, open: Int, overdue: Int, priority: Int, byListID: [String: Int]) {
        self.today = today
        self.open = open
        self.overdue = overdue
        self.priority = priority
        self.byListID = byListID
    }

    public func count(forListID id: String) -> Int {
        byListID[id] ?? 0
    }
}

public enum ReminderMatchStrictness: Sendable, Equatable {
    case standard
    case destructive
}

public struct ReminderCandidate: Equatable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let listName: String
    public let isCompleted: Bool
    public let dueDate: String?

    public init(id: String, title: String, listName: String, isCompleted: Bool, dueDate: String?) {
        self.id = id
        self.title = title
        self.listName = listName
        self.isCompleted = isCompleted
        self.dueDate = dueDate
    }
}

public enum ReminderMatcher {
    public typealias ReminderCandidate = MeekerCore.ReminderCandidate

    private static let stopWords: Set<String> = [
        "to", "for", "the", "my", "in", "on", "at", "of", "and", "or",
        "by", "with", "from", "a", "an", "is", "be", "do", "it",
        "this", "that", "me", "up", "out",
    ]

    private static func isTodayListName(_ raw: String) -> Bool {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lower == "today"
            || lower == "today's"
            || lower == "today\u{2019}s"
            || lower == "due today"
    }

    private static func meaningfulTokens(in text: String) -> Set<String> {
        let words = text
            .lowercased()
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)
        return Set(words.filter { $0.count >= 2 && !stopWords.contains($0) })
    }

    public static func bestMatch(
        in items: [ReminderCandidate],
        titleQuery: String,
        listName: String?,
        preferIncomplete: Bool,
        strictness: ReminderMatchStrictness = .standard,
        todayYMD: String? = nil
    ) -> ReminderCandidate? {
        let q = titleQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return nil }

        var pool = items
        if let rawList = listName?.trimmingCharacters(in: .whitespacesAndNewlines), !rawList.isEmpty {
            if isTodayListName(rawList) {
                let today = todayYMD ?? DateFormatting.ymdString()
                pool = items.filter { ReminderDay.isToday($0.dueDate, todayYMD: today) }
                guard !pool.isEmpty else { return nil }
            } else {
                let lf = rawList.lowercased()
                pool = items.filter {
                    let t = $0.listName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    return !t.isEmpty && (t == lf || t.contains(lf) || lf.contains(t))
                }
                guard !pool.isEmpty else { return nil }
            }
        }

        if preferIncomplete {
            let openOnly = pool.filter { !$0.isCompleted }
            if !openOnly.isEmpty { pool = openOnly }
        }

        // 1. Exact title match wins immediately.
        if let exact = pool.first(where: { $0.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == q }) {
            return exact
        }

        // 2. Substring match only when query is >= 4 chars (or exact single-word title) AND unique.
        let qMeaningful = meaningfulTokens(in: q)
        let substrMatches = pool.filter { item in
            let t = item.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !t.isEmpty else { return false }
            let isSingleWordTitle = !t.contains(where: \.isWhitespace)
            if q.count >= 4 {
                if t.contains(q) { return true }
                if t.count >= 4 && q.contains(t) { return true }
                if isSingleWordTitle && t.count >= 2 && !stopWords.contains(t) && qMeaningful.contains(t) {
                    return true
                }
                return false
            } else {
                return isSingleWordTitle && !stopWords.contains(q) && q.count >= 2 && (t == q || (q.count >= 3 && t.contains(q)))
            }
        }
        if substrMatches.count == 1 {
            return substrMatches[0]
        }
        if substrMatches.count > 1, strictness == .destructive {
            return nil
        }

        // 3. Stop-word-filtered token overlap with coverage & ambiguity checks.
        guard !qMeaningful.isEmpty else { return nil }

        struct ScoredCandidate {
            let item: ReminderCandidate
            let overlap: Int
            let coverage: Double
            let titleCoverage: Double
        }

        let minCoverage = strictness == .destructive ? 0.75 : 0.6
        let scored: [ScoredCandidate] = pool.compactMap { item in
            let tTokens = meaningfulTokens(in: item.title)
            guard !tTokens.isEmpty else { return nil }
            let overlap = qMeaningful.intersection(tTokens).count
            guard overlap > 0 else { return nil }
            let coverage = Double(overlap) / Double(qMeaningful.count)
            guard coverage >= minCoverage else { return nil }
            if strictness == .destructive && qMeaningful.count >= 2 && overlap < 2 {
                return nil
            }
            let titleCoverage = Double(overlap) / Double(tTokens.count)
            return ScoredCandidate(item: item, overlap: overlap, coverage: coverage, titleCoverage: titleCoverage)
        }.sorted { lhs, rhs in
            if lhs.overlap != rhs.overlap { return lhs.overlap > rhs.overlap }
            if lhs.coverage != rhs.coverage { return lhs.coverage > rhs.coverage }
            return lhs.titleCoverage > rhs.titleCoverage
        }

        guard let best = scored.first else { return nil }
        let hasTopTie = scored.count > 1 && scored[1].overlap == best.overlap && scored[1].coverage == best.coverage

        switch strictness {
        case .destructive:
            return hasTopTie ? nil : best.item
        case .standard:
            if best.overlap == 1 && hasTopTie {
                return nil
            }
            return best.item
        }
    }
}
