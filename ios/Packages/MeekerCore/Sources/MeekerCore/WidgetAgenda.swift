import Foundation

/// One read of the shared store feeds both Siri and all dated WidgetKit entries.
public struct WidgetAgenda: Sendable {
    public struct Event: Identifiable, Sendable {
        public let item: ActionItem
        public let start: Date
        public let end: Date
        public var id: String { item.id }
    }

    private let events: [Event]
    private let tasks: [ActionItem]
    private let preferences: UserPreferences
    public let filter: WidgetFilterMode
    public let suggestionCount: Int

    public init(_ state: SharedStore.PersistedState) {
        preferences = state.preferences
        filter = state.widgetFilter == .all ? .all : .today
        suggestionCount = state.actionItems.lazy.filter { $0.status == .pending && !$0.isAnyBackgroundJobActive }.count
        tasks = state.actionItems.filter {
            $0.kind == .task && ($0.status == .created || $0.status == .completed)
        }
        events = state.actionItems.compactMap { item -> Event? in
            guard item.kind == .calendarEvent, item.status == .scheduled,
                  let start = item.start.flatMap(DateFormatting.parseISO) else { return nil }
            let fallback = item.allDay == true
                ? Calendar.current.dateInterval(of: .day, for: start)?.end ?? start
                : start.addingTimeInterval(1)
            let end = item.end.flatMap(DateFormatting.parseISO).flatMap { $0 > start ? $0 : nil }
            return Event(item: item, start: start, end: end ?? fallback)
        }.sorted { $0.start < $1.start }
    }

    public func schedule(at date: Date) -> [Event] {
        let remaining = events.lazy.filter { $0.end > date }
        let active = remaining.filter { $0.start <= date && $0.item.allDay != true }
        let others = remaining.filter { $0.start > date || $0.item.allDay == true }
        return Array((Array(active.prefix(4)) + Array(others.prefix(4))).prefix(4))
    }

    public func snapshot(at date: Date) -> WidgetSnapshot {
        // Pass only the selected event to the general snapshot builder. Its string
        // ordering is unsuitable for a mix of local and offset timestamps.
        var items = tasks
        if let first = schedule(at: date).first { items.append(first.item) }
        return SharedStore.makeWidgetSnapshot(from: .init(actionItems: items, preferences: preferences),
                                              referenceDate: date)
    }

    public func visibleTasks(at date: Date) -> [ActionItem] {
        let today = DateFormatting.ymdString(date)
        return tasks.filter { item in
            guard item.status == .created else { return false }
            guard filter != .all, let due = item.dueDate, !due.isEmpty else { return true }
            return due <= today
        }.sorted { a, b in
            if (a.pinned == true) != (b.pinned == true) { return a.pinned == true }
            if a.effectivePriority != b.effectivePriority { return a.effectivePriority > b.effectivePriority }
            return (a.dueDate ?? "9999") < (b.dueDate ?? "9999")
        }
    }

    public func timelineDates(from now: Date, through horizon: Date) -> [Date] {
        var boundaries: Set<Date> = [now]
        if let midnight = Calendar.current.dateInterval(of: .day, for: now)?.end, midnight <= horizon {
            boundaries.insert(midnight)
        }
        for event in events {
            if event.start > horizon { break }
            for boundary in [event.start, event.end] where boundary > now && boundary <= horizon {
                boundaries.insert(boundary)
            }
        }
        return Array(boundaries.sorted().prefix(12))
    }
}
