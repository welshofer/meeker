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
}
