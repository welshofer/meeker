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

/// Minimal snapshot used by `QuickCaptureWidget` so WidgetKit refreshes read only local
/// `SharedStore` state without triggering EventKit queries, Cloud Run calls, or periodic wakeups.
public struct QuickCaptureWidgetSnapshot: Equatable, Sendable {
    public let autonomyMode: AutonomyMode
    public let suggestionCount: Int

    public init(autonomyMode: AutonomyMode, suggestionCount: Int) {
        self.autonomyMode = autonomyMode
        self.suggestionCount = max(0, suggestionCount)
    }

    public init(state: SharedStore.PersistedState) {
        self.autonomyMode = state.preferences.autonomyMode
        self.suggestionCount = WidgetAgenda.pendingSuggestionCount(in: state.actionItems)
    }

    public static let placeholder = QuickCaptureWidgetSnapshot(
        autonomyMode: .consent,
        suggestionCount: 1
    )
}

/// One read of the shared store (plus optional device-local EventKit snapshot) feeds
/// Siri and all dated WidgetKit entries with the exact same schedule and reminders as Today.
public struct WidgetAgenda: Sendable {
    /// Counts actionable pending suggestions (excluding items with an active background job).
    public static func pendingSuggestionCount(in actionItems: [ActionItem]) -> Int {
        actionItems.lazy.filter { $0.status == .pending && !$0.isAnyBackgroundJobActive }.count
    }
    public struct Event: Identifiable, Sendable, Equatable {
        public let item: ActionItem
        public let start: Date
        public let end: Date
        public let isNative: Bool
        public let nativeEventIdentifier: String?
        public let calendarName: String?
        public let colorHex: String?
        public var id: String { item.id }

        public init(
            item: ActionItem,
            start: Date,
            end: Date,
            isNative: Bool = false,
            nativeEventIdentifier: String? = nil,
            calendarName: String? = nil,
            colorHex: String? = nil
        ) {
            self.item = item
            self.start = start
            self.end = end
            self.isNative = isNative
            self.nativeEventIdentifier = nativeEventIdentifier
            self.calendarName = calendarName
            self.colorHex = colorHex
        }

        public var todayWidgetLink: URL {
            var comps = URLComponents()
            comps.scheme = "meeker"
            comps.host = "today"
            if isNative, let identifier = nativeEventIdentifier, !identifier.isEmpty {
                comps.queryItems = [
                    URLQueryItem(name: "appleEventId", value: identifier),
                    URLQueryItem(name: "eventStart", value: String(Int(start.timeIntervalSince1970))),
                ]
            } else {
                comps.queryItems = [URLQueryItem(name: "id", value: item.id)]
            }
            return comps.url ?? URL(string: "meeker://today")!
        }
    }

    public struct Task: Identifiable, Sendable, Equatable {
        public enum Source: Sendable, Equatable {
            case meeker(ActionItem)
            case apple(AppleReminderItem)
        }

        public let id: String
        public let source: Source
        public let title: String
        public let dueDate: String?
        public let priority: ActionPriority
        public let pinned: Bool
        public let recurrence: RecurrenceRule?
        public let tags: [String]
        public let listName: String?
        public let listColorHex: String?
        public let appleReminderId: String?
        fileprivate let updatedAt: Date

        public var isNativeApple: Bool {
            if case .apple = source { return true }
            return false
        }

        public var canPin: Bool {
            if case .meeker = source { return true }
            return false
        }

        public var meekerItem: ActionItem? {
            if case .meeker(let item) = source { return item }
            return nil
        }

        public var appleReminder: AppleReminderItem? {
            if case .apple(let reminder) = source { return reminder }
            return nil
        }

        public var todayWidgetLink: URL {
            var comps = URLComponents()
            comps.scheme = "meeker"
            comps.host = "today"
            switch source {
            case .meeker(let item):
                comps.queryItems = [URLQueryItem(name: "id", value: item.id)]
            case .apple(let reminder):
                comps.queryItems = [URLQueryItem(name: "appleReminderId", value: reminder.id)]
            }
            return comps.url ?? URL(string: "meeker://today")!
        }

        /// Natural VoiceOver description for a widget task row, combining priority, pinned state,
        /// title, optional deadline, recurrence, and tag/list metadata without raw SF Symbol names.
        public func accessibilitySummary(
            due: WidgetTiming.Deadline? = nil,
            includeMetadata: Bool = true
        ) -> String {
            var parts: [String] = []
            switch priority {
            case .urgent:
                parts.append("Urgent priority")
            case .high:
                parts.append("High priority")
            case .normal, .low:
                break
            }
            if pinned {
                parts.append("Pinned")
            }
            let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleanTitle.isEmpty {
                parts.append(cleanTitle)
            }
            if let due {
                let cleanDue = due.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !cleanDue.isEmpty {
                    parts.append(due.overdue ? "Overdue, \(cleanDue)" : "Due \(cleanDue)")
                }
            }
            if includeMetadata {
                if recurrence != nil {
                    parts.append("Repeating")
                }
                if let tag = tags.first?.trimmingCharacters(in: .whitespacesAndNewlines), !tag.isEmpty {
                    parts.append("Tagged \(tag)")
                } else if let list = listName?.trimmingCharacters(in: .whitespacesAndNewlines), !list.isEmpty {
                    parts.append("List \(list)")
                }
            }
            return parts.joined(separator: ", ")
        }

        /// Presentation-only `ActionItem` bridge for legacy snapshot/Siri consumers.
        /// Never written back to `SharedStore.PersistedState`.
        public var snapshotActionItem: ActionItem {
            switch source {
            case .meeker(var item):
                item.dueDate = dueDate
                return item
            case .apple(let reminder):
                return ActionItem(
                    id: id,
                    kind: .task,
                    title: title,
                    notes: reminder.notes,
                    status: .created,
                    dueDate: dueDate,
                    appleEventId: reminder.id,
                    suggestedReminderListId: reminder.listId,
                    suggestedReminderListName: reminder.listName,
                    priority: priority,
                    tags: tags.isEmpty ? nil : tags,
                    createdAt: reminder.updatedAt,
                    updatedAt: reminder.updatedAt
                )
            }
        }
    }

    private let events: [Event]
    private let orderedAgendaTasks: [(task: Task, due: Date?)]
    private let completedMeekerTasks: [ActionItem]
    private let extraCompletedDates: [Date]
    private let preferences: UserPreferences
    public let filter: WidgetFilterMode
    public let suggestionCount: Int
    public let activeFocusBadge: String?
    public let topStudyNudge: StudyReviewNudge?

    public init(
        _ state: SharedStore.PersistedState,
        focusFilter: AppleFocusFilterConfig? = nil,
        preset: TodayWidgetPreset = .automatic,
        customTag: String? = nil,
        deviceAgenda: DeviceAgendaSnapshot? = nil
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
        suggestionCount = Self.pendingSuggestionCount(in: state.actionItems)
        topStudyNudge = state.studyNudges.first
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

        // MARK: - Reminders / Tasks (Meeker + Live/Cached Apple Reminders)

        let includeLinkedApple = deviceAgenda != nil
            && state.preferences.syncAppleReminders
            && deviceAgenda?.remindersAuthorized == true
        let includeNativeApple = includeLinkedApple && state.preferences.showAppleRemindersInToday

        let liveOpenApple: [AppleReminderItem] = includeLinkedApple
            ? (deviceAgenda?.openReminders.filter { !$0.isCompleted } ?? [])
            : []
        let linkedAppleById: [String: AppleReminderItem] = Dictionary(
            liveOpenApple.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let completedLinkedIds: Set<String> = includeLinkedApple
            ? (deviceAgenda?.completedLinkedIds ?? [])
            : []
        let completedAppleDatesById: [String: Date] = includeLinkedApple
            ? Dictionary(
                (deviceAgenda?.completedReminders ?? []).map { ($0.id, $0.completionDate) },
                uniquingKeysWith: { first, second in max(first, second) }
            )
            : [:]

        var openRows: [Task] = []
        var doneMeeker: [ActionItem] = []
        var extraDoneDates: [Date] = []
        var countedAppleCompletedIds = Set<String>()

        for item in state.actionItems where item.kind == .task {
            if item.status == .completed {
                doneMeeker.append(item)
                if let appleId = item.appleEventId, !appleId.isEmpty {
                    countedAppleCompletedIds.insert(appleId)
                }
                continue
            }
            guard item.status == .created else { continue }

            // If this linked task was already checked off in Apple Reminders while Meeker
            // was in the background, treat it as completed immediately instead of showing a ghost.
            if let appleId = item.appleEventId, completedLinkedIds.contains(appleId) {
                countedAppleCompletedIds.insert(appleId)
                if let doneDate = completedAppleDatesById[appleId] {
                    extraDoneDates.append(doneDate)
                }
                continue
            }

            let linkedApple = item.appleEventId.flatMap { linkedAppleById[$0] }
            let effectiveDue: String? = if let linkedApple {
                Self.combinedDueDate(for: linkedApple)
            } else {
                item.dueDate
            }
            let effectiveListName = linkedApple?.listName ?? item.suggestedReminderListName
            let normalizedTags = Self.normalizedTags(item.tags ?? [])

            guard Self.matchesFilters(
                priority: item.effectivePriority,
                pinned: item.pinned == true,
                normalizedTags: normalizedTags,
                listName: effectiveListName,
                activeFilter: activeFilter,
                preset: preset,
                requiredTag: requiredTag
            ) else { continue }

            openRows.append(Task(
                id: item.id,
                source: .meeker(item),
                title: item.title,
                dueDate: effectiveDue,
                priority: item.effectivePriority,
                pinned: item.pinned == true,
                recurrence: item.recurrence,
                tags: item.tags ?? [],
                listName: effectiveListName,
                listColorHex: linkedApple?.listColorHex,
                appleReminderId: item.appleEventId,
                updatedAt: DateFormatting.parseISO(item.updatedAt) ?? .distantPast
            ))
        }

        if includeNativeApple {
            let unlinked = AppleReminderItem.unlinkedOpen(liveOpenApple, actions: state.actionItems)
            for reminder in unlinked where !completedLinkedIds.contains(reminder.id) {
                let extractedTags = Self.extractInlineHashtags(from: [reminder.title, reminder.notes])
                let normalizedTags = Self.normalizedTags(extractedTags)

                guard Self.matchesFilters(
                    priority: reminder.priority,
                    pinned: false,
                    normalizedTags: normalizedTags,
                    listName: reminder.listName,
                    activeFilter: activeFilter,
                    preset: preset,
                    requiredTag: requiredTag
                ) else { continue }

                openRows.append(Task(
                    id: "apple:\(reminder.id)",
                    source: .apple(reminder),
                    title: reminder.title,
                    dueDate: Self.combinedDueDate(for: reminder),
                    priority: reminder.priority,
                    pinned: false,
                    recurrence: nil,
                    tags: extractedTags,
                    listName: reminder.listName.isEmpty ? nil : reminder.listName,
                    listColorHex: reminder.listColorHex,
                    appleReminderId: reminder.id,
                    updatedAt: DateFormatting.parseISO(reminder.updatedAt) ?? .distantPast
                ))
            }

            for done in deviceAgenda?.completedReminders ?? [] where !countedAppleCompletedIds.contains(done.id) {
                countedAppleCompletedIds.insert(done.id)
                extraDoneDates.append(done.completionDate)
            }
        }

        completedMeekerTasks = doneMeeker
        extraCompletedDates = extraDoneDates
        orderedAgendaTasks = openRows.map { task in
            (task: task, due: task.dueDate.flatMap(DateFormatting.parseReminderDeadline))
        }.sorted { lhs, rhs in
            let a = lhs.task, b = rhs.task
            if a.pinned != b.pinned { return a.pinned }
            if a.priority != b.priority { return a.priority > b.priority }
            if lhs.due != rhs.due {
                guard let left = lhs.due else { return false }
                guard let right = rhs.due else { return true }
                return left < right
            }
            if a.updatedAt != b.updatedAt { return a.updatedAt > b.updatedAt }
            let titleOrder = a.title.localizedCaseInsensitiveCompare(b.title)
            if titleOrder != .orderedSame { return titleOrder == .orderedAscending }
            return a.id < b.id
        }

        // MARK: - Calendar Events (Meeker + Live/Cached Apple Calendar)

        if let deviceAgenda,
           state.preferences.syncAppleCalendar,
           deviceAgenda.calendarAuthorized {
            let nativeEvents = deviceAgenda.calendarEvents.map { $0.toCalendarAgendaEvent() }
            let mergedRows = CalendarAgendaEvent.merge(actions: state.actionItems, native: nativeEvents)
            events = mergedRows.compactMap { row -> Event? in
                guard let start = row.start, let end = row.end else { return nil }
                let displayItem = row.calendarFileItem ?? row.item
                return Event(
                    item: displayItem,
                    start: start,
                    end: end,
                    isNative: row.isNative,
                    nativeEventIdentifier: row.nativeEventIdentifier,
                    calendarName: row.calendarName,
                    colorHex: row.colorHex
                )
            }.sorted { $0.start < $1.start }
        } else {
            events = state.actionItems.compactMap { item -> Event? in
                guard item.kind == .calendarEvent, item.status == .scheduled else { return nil }
                let event = CalendarAgendaEvent(item: item)
                guard let start = event.start, let end = event.end else { return nil }
                return Event(item: item, start: start, end: end)
            }.sorted { $0.start < $1.start }
        }
    }

    public func schedule(at date: Date) -> [Event] {
        let remaining = events.lazy.filter { $0.end > date }
        let active = remaining.filter { $0.start <= date && $0.item.allDay != true }
        let others = remaining.filter { $0.start > date || $0.item.allDay == true }
        return Array((Array(active.prefix(4)) + Array(others.prefix(4))).prefix(4))
    }

    public func snapshot(at date: Date) -> WidgetSnapshot {
        let cal = Calendar.current
        let todayYmd = DateFormatting.ymdString(date)
        let openSnapshotItems = orderedAgendaTasks.map(\.task.snapshotActionItem)
        let overdueCount = orderedAgendaTasks.count { row in
            guard let day = ReminderDay.dayKey(row.task.dueDate) else { return false }
            return day < todayYmd
        }

        let completedMeekerToday = completedMeekerTasks.count { item in
            if let updated = DateFormatting.parseISO(item.updatedAt) {
                return cal.isDate(updated, inSameDayAs: date)
            }
            return item.updatedAt.hasPrefix(todayYmd)
        }
        let completedExtraToday = extraCompletedDates.count { cal.isDate($0, inSameDayAs: date) }
        let completedToday = completedMeekerToday + completedExtraToday

        let nextEvent = schedule(at: date).first?.item
        let headline: String
        if overdueCount > 0 {
            headline = "\(overdueCount) overdue task\(overdueCount == 1 ? "" : "s") need attention"
        } else if let nextEvent {
            headline = "Next up: \(nextEvent.title)"
        } else if !openSnapshotItems.isEmpty {
            headline = "\(openSnapshotItems.count) open task\(openSnapshotItems.count == 1 ? "" : "s") today"
        } else {
            headline = "All clear — tap to capture a thought"
        }

        return WidgetSnapshot(
            generatedAt: DateFormatting.isoString(date),
            autonomyMode: preferences.autonomyMode,
            allowUncertain: preferences.allowUncertain,
            pendingApprovalsCount: 0,
            openTasksCount: openSnapshotItems.count,
            completedTodayCount: completedToday,
            overdueTasksCount: overdueCount,
            nextEvent: nextEvent,
            topTasks: Array(openSnapshotItems.prefix(6)),
            pendingApprovals: [],
            dailyHeadline: headline,
            recentSessionTitle: nil
        )
    }

    /// Unified open tasks (Meeker + native Apple Reminders) matching the active filter at `date`.
    /// In `.today` mode, native Apple Reminders require a due date today or earlier (matching
    /// Meeker's Today tab and Apple Reminders' Today smart list), while undated Meeker tasks
    /// remain visible so pinned/unscheduled Meeker tasks continue working identically.
    public func visibleAgendaTasks(at date: Date) -> [Task] {
        let tomorrow = Calendar.current.dateInterval(of: .day, for: date)?.end ?? .distantFuture
        return orderedAgendaTasks.compactMap { row in
            if filter != .all {
                if row.task.isNativeApple {
                    guard let due = row.due, due < tomorrow else { return nil }
                } else if let due = row.due, due >= tomorrow {
                    return nil
                }
            }
            return row.task
        }
    }

    public func visibleTasks(at date: Date) -> [ActionItem] {
        visibleAgendaTasks(at: date).map(\.snapshotActionItem)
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
        return visibleAgendaTasks(at: date).first?.snapshotActionItem
            ?? orderedAgendaTasks.first?.task.snapshotActionItem
    }

    public func primaryLockScreenDestination(at date: Date) -> URL? {
        if let firstEvent = schedule(at: date).first {
            return firstEvent.todayWidgetLink
        }
        if let firstTask = visibleAgendaTasks(at: date).first ?? orderedAgendaTasks.first?.task {
            return firstTask.todayWidgetLink
        }
        return nil
    }

    /// Computes Smart Stack relevance at `date`, prioritizing active/imminent timed calendar events
    /// (when `includeCalendar` is true) alongside overdue, urgent/pinned, or open visible tasks.
    /// Returns `.none` when the visible agenda has no timely events or open tasks.
    public func smartStackRelevance(at date: Date, includeCalendar: Bool = true) -> WidgetRelevance {
        var best = WidgetRelevance.none

        if includeCalendar {
            let upcomingHorizon = date.addingTimeInterval(3600)
            for event in events {
                if event.start > upcomingHorizon { break }
                guard event.end > date else { continue }
                let candidate: WidgetRelevance
                if event.item.allDay == true {
                    guard event.start <= date else { continue }
                    candidate = WidgetRelevance(score: 25, duration: min(3600, event.end.timeIntervalSince(date)))
                } else if event.start <= date {
                    candidate = WidgetRelevance(score: 95, duration: min(3600, event.end.timeIntervalSince(date)))
                } else {
                    let untilStart = event.start.timeIntervalSince(date)
                    if untilStart <= 1200 {
                        candidate = WidgetRelevance(
                            score: 90,
                            duration: min(3600, max(untilStart, event.end.timeIntervalSince(date)))
                        )
                    } else {
                        candidate = WidgetRelevance(score: 65, duration: min(1800, untilStart))
                    }
                }
                if candidate.score > best.score || (candidate.score == best.score && candidate.duration > best.duration) {
                    best = candidate
                }
            }
        }

        let visible = visibleAgendaTasks(at: date)
        if !visible.isEmpty {
            let todayYmd = DateFormatting.ymdString(date)
            let hasOverdue = visible.contains { task in
                guard let day = ReminderDay.dayKey(task.dueDate) else { return false }
                return day < todayYmd
            }
            let taskSignal: WidgetRelevance
            if hasOverdue {
                taskSignal = WidgetRelevance(score: 75, duration: 1800)
            } else if visible.contains(where: { $0.priority == .urgent || $0.pinned }) {
                taskSignal = WidgetRelevance(score: 55, duration: 1800)
            } else {
                taskSignal = WidgetRelevance(score: 35, duration: 1800)
            }
            if taskSignal.score > best.score {
                best = taskSignal
            }
        }

        return best
    }

    // MARK: - Helpers

    private static func combinedDueDate(for reminder: AppleReminderItem) -> String? {
        guard let rawDate = reminder.dueDate?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawDate.isEmpty else {
            return nil
        }
        if let rawTime = reminder.dueTime?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawTime.isEmpty,
           !rawDate.contains("T") {
            return "\(rawDate)T\(rawTime)"
        }
        return rawDate
    }

    private static func normalizedTags(_ raw: [String]) -> Set<String> {
        Set(raw.compactMap { tag -> String? in
            let cleaned = tag
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "#"))
                .lowercased()
            return cleaned.isEmpty ? nil : cleaned
        })
    }

    private static func extractInlineHashtags(from texts: [String]) -> [String] {
        var result: [String] = []
        var seen = Set<String>()
        for text in texts where text.contains("#") {
            for token in text.split(whereSeparator: \.isWhitespace) where token.hasPrefix("#") {
                let raw = String(token.dropFirst()).trimmingCharacters(in: .punctuationCharacters)
                let key = raw.lowercased()
                if !raw.isEmpty, seen.insert(key).inserted {
                    result.append(raw)
                }
            }
        }
        return result
    }

    private static func matchesFilters(
        priority: ActionPriority,
        pinned: Bool,
        normalizedTags: Set<String>,
        listName: String?,
        activeFilter: AppleFocusFilterConfig?,
        preset: TodayWidgetPreset,
        requiredTag: String?
    ) -> Bool {
        if preset == .pinnedOnly && !pinned { return false }
        if preset == .highPriority && priority < .high { return false }

        let normalizedList = listName?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let effectiveTags: Set<String> = if let normalizedList, !normalizedList.isEmpty {
            normalizedTags.union([normalizedList])
        } else {
            normalizedTags
        }

        if let activeFilter {
            if activeFilter.highPriorityOnly && priority < .high { return false }
            if let focusTag = activeFilter.tagFilter, !effectiveTags.contains(focusTag) {
                return false
            }
        }
        if let requiredTag, !effectiveTags.contains(requiredTag) {
            return false
        }
        return true
    }
}
