import Foundation

/// Per-widget scope selected through Apple's Edit Widget (`AppIntentConfiguration`) sheet.
public enum TodayWidgetPreset: String, CaseIterable, Codable, Sendable, Equatable {
    case automatic
    case today
    case allOpen
    case pinnedOnly
    case highPriority

    public var badgeLabel: String? {
        switch self {
        case .automatic, .today, .allOpen: nil
        case .pinnedOnly: "Pinned"
        case .highPriority: "Priority"
        }
    }
}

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
    private let orderedOpenTasks: [(item: ActionItem, due: Date?)]
    private let preferences: UserPreferences
    public let filter: WidgetFilterMode
    public let suggestionCount: Int
    public let activeFocusBadge: String?

    public init(
        _ state: SharedStore.PersistedState,
        focusFilter: AppleFocusFilterConfig? = nil,
        preset: TodayWidgetPreset = .automatic,
        customTag: String? = nil
    ) {
        preferences = state.preferences
        switch preset {
        case .automatic:
            filter = state.widgetFilter == .all ? .all : .today
        case .today:
            filter = .today
        case .allOpen, .pinnedOnly, .highPriority:
            filter = .all
        }
        suggestionCount = state.actionItems.lazy.filter { $0.status == .pending && !$0.isAnyBackgroundJobActive }.count
        let activeFilter = (focusFilter?.isActive == true) ? focusFilter : nil
        let cleanTag = customTag?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "#"))
            .lowercased()
        let requiredTag = (cleanTag?.isEmpty == false) ? cleanTag : nil

        if let requiredTag {
            activeFocusBadge = "#\(requiredTag)"
        } else if let presetBadge = preset.badgeLabel {
            activeFocusBadge = presetBadge
        } else if let activeFilter {
            if let tag = activeFilter.tagFilter {
                activeFocusBadge = "#\(tag)"
            } else if activeFilter.highPriorityOnly {
                activeFocusBadge = "Priority"
            } else {
                activeFocusBadge = "Focus"
            }
        } else {
            activeFocusBadge = nil
        }

        tasks = state.actionItems.filter { item in
            guard item.kind == .task && (item.status == .created || item.status == .completed) else { return false }
            if item.status == .created {
                if let activeFilter, !activeFilter.matches(item) { return false }
                if preset == .pinnedOnly, item.pinned != true { return false }
                if preset == .highPriority, item.effectivePriority < .high { return false }
                if let requiredTag {
                    let tags = (item.tags ?? []).map {
                        $0.trimmingCharacters(in: .whitespacesAndNewlines)
                            .trimmingCharacters(in: CharacterSet(charactersIn: "#"))
                            .lowercased()
                    }
                    if !tags.contains(requiredTag) { return false }
                }
            }
            return true
        }
        orderedOpenTasks = ActionSyncMerger.tasksByDeadline(tasks.filter { $0.status == .created }, smart: true)
        events = state.actionItems.compactMap { item -> Event? in
            guard item.kind == .calendarEvent, item.status == .scheduled else { return nil }
            let event = CalendarAgendaEvent(item: item)
            guard let start = event.start, let end = event.end else { return nil }
            return Event(item: item, start: start, end: end)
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
                                              referenceDate: date, orderedOpenTasks: orderedOpenTasks.map(\.item))
    }

    public func visibleTasks(at date: Date) -> [ActionItem] {
        let tomorrow = Calendar.current.dateInterval(of: .day, for: date)?.end ?? .distantFuture
        return orderedOpenTasks.compactMap { row in
            if filter != .all, let due = row.due, due >= tomorrow { return nil }
            return row.item
        }
    }

    public func timeline(from now: Date, through horizon: Date) -> (dates: [Date], refresh: Date) {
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
        // Keep a contiguous window. If it fills, ask for a new timeline at
        // the last represented boundary instead of skipping intermediate states.
        let ordered = boundaries.sorted()
        let dates = Array(ordered.prefix(48))
        let refresh = ordered.count > dates.count ? (dates.last ?? now) : horizon
        return (dates, refresh)
    }

    /// Resolves the single authoritative item displayed and deep-linked by the Lock Screen
    /// widget at `date` so label and tap destination never drift across timeline entries.
    public func primaryLockScreenItem(at date: Date) -> ActionItem? {
        if let firstEvent = schedule(at: date).first {
            return firstEvent.item
        }
        return visibleTasks(at: date).first ?? orderedOpenTasks.first?.item
    }
}
