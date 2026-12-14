import EventKit
import Foundation
import MeekerCore
import UIKit

/// Native Apple Calendar & Apple Reminders integration via EventKit.
/// Provides full two-way read/write access to all Apple Reminders lists (create, list, complete,
/// reschedule, move between lists, delete, and live `EKEventStoreChanged` observation) as well as
/// Apple Calendar schedule snapshots and event sync.
@MainActor
final class EventKitBridge {
    static let shared = EventKitBridge()
    private let store = EKEventStore()
    private var changeObserver: NSObjectProtocol?

    var hasCalendarAuthorization: Bool {
        EKEventStore.authorizationStatus(for: .event) == .fullAccess
    }

    var hasRemindersAuthorization: Bool {
        EKEventStore.authorizationStatus(for: .reminder) == .fullAccess
    }

    func ensureCalendarAccess() async -> Bool {
        let status = EKEventStore.authorizationStatus(for: .event)
        if status == .fullAccess { return true }
        return await withCheckedContinuation { continuation in
            Self.startRequestCalendarAccess(store: store) { granted in
                continuation.resume(returning: granted)
            }
        }
    }

    func ensureRemindersAccess() async -> Bool {
        let status = EKEventStore.authorizationStatus(for: .reminder)
        if status == .fullAccess { return true }
        return await withCheckedContinuation { continuation in
            Self.startRequestRemindersAccess(store: store) { granted in
                continuation.resume(returning: granted)
            }
        }
    }

    /// Observes live changes in iOS Calendar & Reminders (including edits made in Apple's native apps
    /// or synced over iCloud from Mac / Watch) so Meeker stays in lockstep automatically.
    func startObservingStoreChanges(onChange: @escaping @MainActor () -> Void) {
        if let existing = changeObserver {
            NotificationCenter.default.removeObserver(existing)
        }
        changeObserver = NotificationCenter.default.addObserver(
            forName: .EKEventStoreChanged,
            object: store,
            queue: .main
        ) { _ in
            Task { @MainActor in
                onChange()
            }
        }
    }

    // MARK: - Apple Calendar Sync & Snapshots

    func createOrUpdateCalendarEvent(for item: ActionItem) async throws -> String {
        guard await ensureCalendarAccess() else {
            throw NSError(domain: "MeekerEventKit", code: 1, userInfo: [NSLocalizedDescriptionKey: "Calendar permission not granted."])
        }
        let event: EKEvent
        if let existingId = item.appleEventId, let found = store.event(withIdentifier: existingId) {
            event = found
        } else {
            event = EKEvent(eventStore: store)
            event.calendar = store.defaultCalendarForNewEvents
        }

        event.title = item.title
        event.notes = item.notes.isEmpty ? "Captured with Meeker" : item.notes
        let start = item.start.flatMap(DateFormatting.parseISO) ?? Date().addingTimeInterval(3600)
        let end = item.end.flatMap(DateFormatting.parseISO) ?? start.addingTimeInterval(1800)
        event.isAllDay = item.allDay ?? false
        event.startDate = start
        event.endDate = max(end, start.addingTimeInterval(event.isAllDay ? 0 : 900))

        try store.save(event, span: .thisEvent)
        return event.eventIdentifier
    }

    func removeCalendarEvent(identifier: String) async {
        guard await ensureCalendarAccess(),
              let event = store.event(withIdentifier: identifier) else { return }
        try? store.remove(event, span: .thisEvent)
    }

    /// Deterministic local Apple Calendar conflict detector for newly extracted events.
    func detectLocalConflict(startISO: String?, endISO: String?, allDay: Bool?) -> String? {
        guard allDay != true,
              EKEventStore.authorizationStatus(for: .event) == .fullAccess,
              let startISO, let start = DateFormatting.parseISO(startISO) else { return nil }
        let end = endISO.flatMap(DateFormatting.parseISO) ?? start.addingTimeInterval(1800)
        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: nil)
        let overlapping = store.events(matching: predicate).filter { !$0.isAllDay }
        if let first = overlapping.first {
            return "Overlaps with \"\(first.title ?? "Calendar event")\""
        }
        return nil
    }

    /// Returns timed Apple Calendar events across a window for free-slot calculation.
    func busyBlocks(from start: Date, to end: Date, excludingIdentifier: String? = nil) -> [BusyBlock] {
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess, end > start else { return [] }
        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: nil)
        return store.events(matching: predicate)
            .filter { !$0.isAllDay && $0.eventIdentifier != excludingIdentifier }
            .map { BusyBlock(title: $0.title ?? "Calendar event", start: $0.startDate, end: $0.endDate) }
    }

    /// Snapshots ALL real Apple Calendar events (iCloud, Personal, Work, Google, Exchange, subscribed)
    /// across `[yesterday .. +daysAhead]` so Live Co-Pilot sees the user's exact device calendar.
    func fetchUpcomingCalendarSnapshot(
        daysBack: Int = 1,
        daysAhead: Int = 14
    ) async -> (events: [[String: Any]], calendarNames: [String]) {
        guard await ensureCalendarAccess() else {
            return ([], [])
        }
        let cal = Calendar.current
        let now = Date()
        let start = cal.startOfDay(for: cal.date(byAdding: .day, value: -daysBack, to: now) ?? now)
        let end = cal.date(byAdding: .day, value: daysAhead + 1, to: cal.startOfDay(for: now))
            ?? now.addingTimeInterval(Double(daysAhead + 1) * 86_400)

        let allCalendars = store.calendars(for: .event)
        let calendarNames = Array(Set(allCalendars.map { $0.title.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })).sorted()

        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: nil)
        let sorted = store.events(matching: predicate)
            .sorted { $0.startDate < $1.startDate }
            .prefix(120)

        let rfc3339Formatter = ISO8601DateFormatter()
        rfc3339Formatter.timeZone = TimeZone.current
        rfc3339Formatter.formatOptions = [.withInternetDateTime]

        let serialized: [[String: Any]] = sorted.map { ev in
            let startStr = ev.isAllDay
                ? DateFormatting.ymdString(ev.startDate)
                : rfc3339Formatter.string(from: ev.startDate)
            let endStr = ev.isAllDay
                ? DateFormatting.ymdString(ev.endDate)
                : rfc3339Formatter.string(from: ev.endDate)
            var dict: [String: Any] = [
                "title": (ev.title ?? "Untitled Event").trimmingCharacters(in: .whitespacesAndNewlines),
                "start": startStr,
                "end": endStr,
                "allDay": ev.isAllDay,
                "calendarName": ev.calendar?.title ?? "Apple Calendar",
                "source": "Apple Calendar",
            ]
            if let loc = ev.location?.trimmingCharacters(in: .whitespacesAndNewlines), !loc.isEmpty {
                dict["location"] = String(loc.prefix(120))
            }
            return dict
        }

        return (serialized, calendarNames)
    }

    // MARK: - Apple Reminders Full Read & Write (All Lists)

    func fetchReminderLists(promptIfNeeded: Bool = false) async -> [AppleReminderList] {
        if promptIfNeeded {
            guard await ensureRemindersAccess() else { return [] }
        } else if !hasRemindersAuthorization {
            return []
        }
        let defaultId = store.defaultCalendarForNewReminders()?.calendarIdentifier
        return store.calendars(for: .reminder)
            .map { cal in
                AppleReminderList(
                    id: cal.calendarIdentifier,
                    title: cal.title.trimmingCharacters(in: .whitespacesAndNewlines),
                    colorHex: Self.hexString(from: cal.cgColor),
                    isDefault: cal.calendarIdentifier == defaultId,
                    openCount: 0
                )
            }
            .sorted { lhs, rhs in
                if lhs.isDefault != rhs.isDefault { return lhs.isDefault }
                return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
            }
    }

    /// Creates a new native Apple Reminders list (e.g. "Meeker" or "Groceries") in the user's primary Reminders source.
    func createReminderList(named rawTitle: String) async throws -> AppleReminderList {
        guard await ensureRemindersAccess() else {
            throw NSError(domain: "MeekerEventKit", code: 2, userInfo: [NSLocalizedDescriptionKey: "Reminders permission not granted."])
        }
        let title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else {
            throw NSError(domain: "MeekerEventKit", code: 3, userInfo: [NSLocalizedDescriptionKey: "List name cannot be empty."])
        }
        if let existing = store.calendars(for: .reminder).first(where: { $0.title.caseInsensitiveCompare(title) == .orderedSame }) {
            return AppleReminderList(
                id: existing.calendarIdentifier,
                title: existing.title,
                colorHex: Self.hexString(from: existing.cgColor),
                isDefault: existing.calendarIdentifier == store.defaultCalendarForNewReminders()?.calendarIdentifier,
                openCount: 0
            )
        }

        let newCal = EKCalendar(for: .reminder, eventStore: store)
        newCal.title = title
        if let defaultSource = store.defaultCalendarForNewReminders()?.source {
            newCal.source = defaultSource
        } else if let icloud = store.sources.first(where: { $0.sourceType == .calDAV }) {
            newCal.source = icloud
        } else if let local = store.sources.first(where: { $0.sourceType == .local }) {
            newCal.source = local
        } else if let first = store.sources.first {
            newCal.source = first
        }
        try store.saveCalendar(newCal, commit: true)
        return AppleReminderList(
            id: newCal.calendarIdentifier,
            title: newCal.title,
            colorHex: Self.hexString(from: newCal.cgColor),
            isDefault: false,
            openCount: 0
        )
    }

    /// Reads all reminders across every Apple Reminders list on the device (and computes live open counts per list).
    func fetchAllReminders(
        includeCompleted: Bool = false,
        promptIfNeeded: Bool = false
    ) async -> (reminders: [AppleReminderItem], lists: [AppleReminderList]) {
        if promptIfNeeded {
            guard await ensureRemindersAccess() else { return ([], []) }
        } else if !hasRemindersAuthorization {
            return ([], [])
        }

        let calendars = store.calendars(for: .reminder)
        let defaultId = store.defaultCalendarForNewReminders()?.calendarIdentifier
        let predicate: NSPredicate = includeCompleted
            ? store.predicateForReminders(in: calendars.isEmpty ? nil : calendars)
            : store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: calendars.isEmpty ? nil : calendars)

        let rawItems: [AppleReminderItem] = await withCheckedContinuation { continuation in
            Self.startFetchReminders(store: store, predicate: predicate) { mapped in
                continuation.resume(returning: mapped)
            }
        }

        var openCounts: [String: Int] = [:]
        for item in rawItems where !item.isCompleted {
            openCounts[item.listId, default: 0] += 1
        }

        let lists: [AppleReminderList] = calendars
            .map { cal in
                AppleReminderList(
                    id: cal.calendarIdentifier,
                    title: cal.title.trimmingCharacters(in: .whitespacesAndNewlines),
                    colorHex: Self.hexString(from: cal.cgColor),
                    isDefault: cal.calendarIdentifier == defaultId,
                    openCount: openCounts[cal.calendarIdentifier] ?? 0
                )
            }
            .sorted { lhs, rhs in
                if lhs.isDefault != rhs.isDefault { return lhs.isDefault }
                return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
            }

        let sortedReminders = rawItems.sorted { lhs, rhs in
            if lhs.isCompleted != rhs.isCompleted { return !lhs.isCompleted }
            if lhs.priority != rhs.priority { return lhs.priority > rhs.priority }
            let da = lhs.dueDate ?? "9999-99-99"
            let db = rhs.dueDate ?? "9999-99-99"
            if da != db { return da < db }
            return lhs.updatedAt > rhs.updatedAt
        }

        return (sortedReminders, lists)
    }

    /// Snapshots open Apple Reminders + list directory for Gemini Live Voice Co-Pilot `/ws/live` start.
    func fetchRemindersSnapshotForLive(
        defaultListId: String?,
        promptIfNeeded: Bool = true
    ) async -> (reminders: [[String: Any]], lists: [[String: Any]], defaultListName: String?) {
        let (items, lists) = await fetchAllReminders(includeCompleted: false, promptIfNeeded: promptIfNeeded)
        let defaultName: String? = {
            if let defaultListId, let match = lists.first(where: { $0.id == defaultListId }) {
                return match.title
            }
            return lists.first(where: { $0.isDefault })?.title ?? lists.first?.title
        }()

        let serializedReminders: [[String: Any]] = items.prefix(150).map { Self.serializeReminder($0) }
        let serializedLists: [[String: Any]] = lists.map { list in
            [
                "id": list.id,
                "title": list.title,
                "isDefault": list.isDefault,
                "openCount": list.openCount,
            ]
        }
        return (serializedReminders, serializedLists, defaultName)
    }

    func createOrUpdateReminder(
        for item: ActionItem,
        preferredListId: String? = nil,
        listName: String? = nil
    ) async throws -> String {
        guard await ensureRemindersAccess() else {
            throw NSError(domain: "MeekerEventKit", code: 2, userInfo: [NSLocalizedDescriptionKey: "Reminders permission not granted."])
        }
        let reminder: EKReminder
        if let existingId = item.appleEventId, let found = store.calendarItem(withIdentifier: existingId) as? EKReminder {
            reminder = found
        } else {
            reminder = EKReminder(eventStore: store)
            reminder.calendar = resolveReminderCalendar(
                preferredListId: preferredListId,
                listName: listName,
                createIfMissing: false
            )
        }

        reminder.title = item.title
        reminder.notes = item.notes.isEmpty ? nil : item.notes
        reminder.isCompleted = item.status == .completed
        reminder.priority = Self.ekPriority(from: item.effectivePriority)
        if let dueStr = item.dueDate, let dueDate = DateFormatting.parseISO(dueStr) {
            reminder.dueDateComponents = Calendar.current.dateComponents([.year, .month, .day], from: dueDate)
        } else {
            reminder.dueDateComponents = nil
        }

        try store.save(reminder, commit: true)
        return reminder.calendarItemIdentifier
    }

    func createNativeReminder(
        title: String,
        notes: String = "",
        dueDate: String? = nil,
        dueTime: String? = nil,
        priority: ActionPriority = .normal,
        listId: String? = nil,
        listName: String? = nil,
        defaultListId: String? = nil,
        createListIfMissing: Bool = false
    ) async throws -> AppleReminderItem {
        guard await ensureRemindersAccess() else {
            throw NSError(domain: "MeekerEventKit", code: 2, userInfo: [NSLocalizedDescriptionKey: "Reminders permission not granted."])
        }
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty else {
            throw NSError(domain: "MeekerEventKit", code: 3, userInfo: [NSLocalizedDescriptionKey: "Reminder title cannot be empty."])
        }

        let targetCalendar = resolveReminderCalendar(
            preferredListId: listId ?? defaultListId,
            listName: listName,
            createIfMissing: createListIfMissing
        )
        let reminder = EKReminder(eventStore: store)
        reminder.calendar = targetCalendar
        reminder.title = cleanTitle
        let cleanNotes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        reminder.notes = cleanNotes.isEmpty ? nil : cleanNotes
        reminder.priority = Self.ekPriority(from: priority)
        Self.applyDue(dueDate: dueDate, dueTime: dueTime, to: reminder)

        try store.save(reminder, commit: true)
        return Self.mapReminder(reminder)
    }

    /// Creates multiple native Apple Reminders in a single atomic EventKit commit (ideal for
    /// recipe ingredients or checklists like "add that to my Trader Joe's grocery list").
    func createNativeRemindersBatch(
        items: [(title: String, notes: String, dueDate: String?, dueTime: String?, priority: ActionPriority)],
        listId: String? = nil,
        listName: String? = nil,
        defaultListId: String? = nil,
        createListIfMissing: Bool = true
    ) async throws -> (created: [AppleReminderItem], listName: String) {
        guard await ensureRemindersAccess() else {
            throw NSError(domain: "MeekerEventKit", code: 2, userInfo: [NSLocalizedDescriptionKey: "Reminders permission not granted."])
        }
        let cleanItems = items.filter { !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !cleanItems.isEmpty else {
            throw NSError(domain: "MeekerEventKit", code: 3, userInfo: [NSLocalizedDescriptionKey: "No reminder items provided."])
        }

        let targetCalendar = resolveReminderCalendar(
            preferredListId: listId ?? defaultListId,
            listName: listName,
            createIfMissing: createListIfMissing
        )
        var createdReminders: [EKReminder] = []
        for entry in cleanItems.prefix(40) {
            let reminder = EKReminder(eventStore: store)
            reminder.calendar = targetCalendar
            reminder.title = entry.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanNotes = entry.notes.trimmingCharacters(in: .whitespacesAndNewlines)
            reminder.notes = cleanNotes.isEmpty ? nil : cleanNotes
            reminder.priority = Self.ekPriority(from: entry.priority)
            Self.applyDue(dueDate: entry.dueDate, dueTime: entry.dueTime, to: reminder)
            try store.save(reminder, commit: false)
            createdReminders.append(reminder)
        }
        try store.commit()
        let mapped = createdReminders.map { Self.mapReminder($0) }
        let resolvedName = targetCalendar?.title.trimmingCharacters(in: .whitespacesAndNewlines)
            ?? mapped.first?.listName
            ?? "Reminders"
        return (mapped, resolvedName)
    }

    func updateNativeReminder(
        id: String,
        title: String? = nil,
        notes: String? = nil,
        dueDate: String?? = nil,
        dueTime: String?? = nil,
        priority: ActionPriority? = nil,
        listId: String? = nil,
        listName: String? = nil,
        isCompleted: Bool? = nil,
        createListIfMissing: Bool = false
    ) async throws -> AppleReminderItem {
        guard await ensureRemindersAccess() else {
            throw NSError(domain: "MeekerEventKit", code: 2, userInfo: [NSLocalizedDescriptionKey: "Reminders permission not granted."])
        }
        guard let reminder = store.calendarItem(withIdentifier: id) as? EKReminder else {
            throw NSError(domain: "MeekerEventKit", code: 4, userInfo: [NSLocalizedDescriptionKey: "Reminder not found."])
        }

        if let title {
            let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { reminder.title = trimmed }
        }
        if let notes {
            let trimmed = notes.trimmingCharacters(in: .whitespacesAndNewlines)
            reminder.notes = trimmed.isEmpty ? nil : trimmed
        }
        if let priority {
            reminder.priority = Self.ekPriority(from: priority)
        }
        if let isCompleted {
            reminder.isCompleted = isCompleted
        }
        if let listName, !listName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if let cal = resolveReminderCalendar(preferredListId: nil, listName: listName, createIfMissing: createListIfMissing) {
                reminder.calendar = cal
            }
        } else if let listId, !listId.isEmpty {
            if let cal = store.calendars(for: .reminder).first(where: { $0.calendarIdentifier == listId }) {
                reminder.calendar = cal
            }
        }
        if let dueDateOpt = dueDate {
            let timeVal: String? = dueTime ?? Self.extractDueTime(from: reminder.dueDateComponents)
            Self.applyDue(dueDate: dueDateOpt, dueTime: timeVal, to: reminder)
        } else if let dueTimeOpt = dueTime {
            let dateVal = Self.extractDueYMD(from: reminder.dueDateComponents)
            Self.applyDue(dueDate: dateVal, dueTime: dueTimeOpt, to: reminder)
        }

        try store.save(reminder, commit: true)
        return Self.mapReminder(reminder)
    }

    func setReminderCompleted(identifier: String, completed: Bool) async {
        guard await ensureRemindersAccess(),
              let reminder = store.calendarItem(withIdentifier: identifier) as? EKReminder else { return }
        reminder.isCompleted = completed
        try? store.save(reminder, commit: true)
    }

    func removeReminder(identifier: String) async {
        guard await ensureRemindersAccess(),
              let reminder = store.calendarItem(withIdentifier: identifier) as? EKReminder else { return }
        try? store.remove(reminder, commit: true)
    }

    func deleteNativeReminder(id: String) async throws {
        guard await ensureRemindersAccess() else {
            throw NSError(domain: "MeekerEventKit", code: 2, userInfo: [NSLocalizedDescriptionKey: "Reminders permission not granted."])
        }
        guard let reminder = store.calendarItem(withIdentifier: id) as? EKReminder else { return }
        try store.remove(reminder, commit: true)
    }

    /// Inspects a linked `EKReminder` for two-way status sync without prompting.
    func linkedReminderStatus(identifier: String) -> (exists: Bool, isCompleted: Bool) {
        guard hasRemindersAuthorization else { return (true, false) }
        guard let reminder = store.calendarItem(withIdentifier: identifier) as? EKReminder else {
            return (false, false)
        }
        return (true, reminder.isCompleted)
    }

    // MARK: - Live Co-Pilot Device Tool RPC Executor

    /// Executes real-time Apple Reminders read/write tools requested by Gemini Live over `/ws/live`.
    func executeLiveReminderTool(
        name: String,
        args: [String: Any],
        defaultListId: String?
    ) async -> [String: Any] {
        let granted = await ensureRemindersAccess()
        guard granted else {
            return [
                "status": "permission_denied",
                "error": "Apple Reminders access is not granted. Enable Reminders permission in iOS Settings → Meeker.",
            ]
        }

        switch name {
        case "list_apple_reminders":
            let listFilter = (args["list_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let query = (args["query"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
            let filterDue = (args["filter_due"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? "all"
            let includeCompleted = (args["include_completed"] as? Bool) ?? false
            let (all, lists) = await fetchAllReminders(includeCompleted: includeCompleted, promptIfNeeded: false)

            var filtered = all
            if !listFilter.isEmpty {
                if let matchedCal = resolveReminderCalendar(preferredListId: nil, listName: listFilter, createIfMissing: false) {
                    filtered = filtered.filter { $0.listId == matchedCal.calendarIdentifier }
                } else {
                    let normFilter = Self.normalizeListName(listFilter)
                    filtered = filtered.filter { Self.listNameScore(candidate: $0.listName, query: normFilter) > 0 }
                }
            }
            let todayYMD = DateFormatting.ymdString()
            switch filterDue {
            case "today":
                filtered = filtered.filter { item in
                    if Self.normalizeListName(item.listName) == "today" { return true }
                    guard let d = item.dueDate, !d.isEmpty else { return false }
                    return String(d.prefix(10)) <= todayYMD
                }
            case "overdue":
                filtered = filtered.filter { item in
                    guard let d = item.dueDate, !d.isEmpty else { return false }
                    return String(d.prefix(10)) < todayYMD
                }
            case "upcoming":
                filtered = filtered.filter { item in
                    guard let d = item.dueDate, !d.isEmpty else { return false }
                    return String(d.prefix(10)) >= todayYMD
                }
            default:
                break
            }
            if !query.isEmpty {
                filtered = filtered.filter {
                    $0.title.lowercased().contains(query) || $0.notes.lowercased().contains(query)
                }
            }
            return [
                "status": "ok",
                "count": filtered.count,
                "lists": lists.map { ["title": $0.title, "isDefault": $0.isDefault, "openCount": $0.openCount] },
                "reminders": filtered.prefix(80).map { Self.serializeReminder($0) },
            ]

        case "create_apple_reminders":
            let listName = (args["list_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let createListIfMissing = (args["create_list_if_missing"] as? Bool) ?? true
            let rawItems = (args["items"] as? [[String: Any]]) ?? []
            var parsed: [(title: String, notes: String, dueDate: String?, dueTime: String?, priority: ActionPriority)] = []
            for entry in rawItems.prefix(40) {
                let title = (entry["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                guard !title.isEmpty else { continue }
                let notes = (entry["notes"] as? String) ?? ""
                let dueDate = (entry["due_date"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let dueTime = (entry["due_time"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let priority = Self.parsePriority(entry["priority"] as? String)
                parsed.append((
                    title: title,
                    notes: notes,
                    dueDate: (dueDate?.isEmpty == false) ? dueDate : nil,
                    dueTime: (dueTime?.isEmpty == false) ? dueTime : nil,
                    priority: priority
                ))
            }
            // Also accept plain string arrays if the model passes ["milk", "eggs"]
            if parsed.isEmpty, let stringTitles = args["items"] as? [String] {
                for rawTitle in stringTitles.prefix(40) {
                    let clean = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !clean.isEmpty {
                        parsed.append((title: clean, notes: "", dueDate: nil, dueTime: nil, priority: .normal))
                    }
                }
            }
            guard !parsed.isEmpty else {
                return ["status": "error", "error": "Provide at least one reminder item in items[]."]
            }
            do {
                let batch = try await createNativeRemindersBatch(
                    items: parsed,
                    listName: (listName?.isEmpty == false) ? listName : nil,
                    defaultListId: defaultListId,
                    createListIfMissing: createListIfMissing
                )
                return [
                    "status": "created",
                    "count": batch.created.count,
                    "listName": batch.listName,
                    "titles": batch.created.map(\.title),
                    "reminders": batch.created.map { Self.serializeReminder($0) },
                ]
            } catch {
                return ["status": "error", "error": error.localizedDescription]
            }

        case "create_apple_reminder":
            let title = (args["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !title.isEmpty else {
                return ["status": "error", "error": "Missing reminder title."]
            }
            let notes = (args["notes"] as? String) ?? ""
            let dueDate = (args["due_date"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let dueTime = (args["due_time"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let listName = (args["list_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let createListIfMissing = (args["create_list_if_missing"] as? Bool) ?? true
            let priority = Self.parsePriority(args["priority"] as? String)
            do {
                let created = try await createNativeReminder(
                    title: title,
                    notes: notes,
                    dueDate: (dueDate?.isEmpty == false) ? dueDate : nil,
                    dueTime: (dueTime?.isEmpty == false) ? dueTime : nil,
                    priority: priority,
                    listName: (listName?.isEmpty == false) ? listName : nil,
                    defaultListId: defaultListId,
                    createListIfMissing: createListIfMissing
                )
                return [
                    "status": "created",
                    "id": created.id,
                    "title": created.title,
                    "listName": created.listName,
                    "dueDate": created.dueDate ?? "",
                    "dueTime": created.dueTime ?? "",
                    "priority": created.priority.rawValue,
                ]
            } catch {
                return ["status": "error", "error": error.localizedDescription]
            }

        case "complete_apple_reminder":
            let titleQuery = (args["title_query"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let listName = (args["list_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let completed = (args["completed"] as? Bool) ?? true
            guard !titleQuery.isEmpty else {
                return ["status": "error", "error": "Missing title_query."]
            }
            let (all, _) = await fetchAllReminders(includeCompleted: !completed, promptIfNeeded: false)
            guard let match = Self.findBestReminderMatch(in: all, titleQuery: titleQuery, listName: listName, preferIncomplete: completed) else {
                return ["status": "not_found", "message": "No Apple Reminder matched \"\(titleQuery)\"."]
            }
            do {
                let updated = try await updateNativeReminder(id: match.id, isCompleted: completed)
                return [
                    "status": completed ? "completed" : "reopened",
                    "id": updated.id,
                    "title": updated.title,
                    "listName": updated.listName,
                    "isCompleted": updated.isCompleted,
                ]
            } catch {
                return ["status": "error", "error": error.localizedDescription]
            }

        case "update_apple_reminder":
            let titleQuery = (args["title_query"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let listName = (args["list_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !titleQuery.isEmpty else {
                return ["status": "error", "error": "Missing title_query."]
            }
            let (all, _) = await fetchAllReminders(includeCompleted: false, promptIfNeeded: false)
            guard let match = Self.findBestReminderMatch(in: all, titleQuery: titleQuery, listName: listName, preferIncomplete: true) else {
                return ["status": "not_found", "message": "No open Apple Reminder matched \"\(titleQuery)\"."]
            }
            let newTitle = (args["new_title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let newNotes = args["notes"] as? String
            let dueDateArg = args["due_date"] as? String
            let dueTimeArg = args["due_time"] as? String
            let moveToList = (args["move_to_list"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let prioArg = (args["priority"] as? String).map { Self.parsePriority($0) }
            let dueDateOpt: String?? = dueDateArg.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
            let dueTimeOpt: String?? = dueTimeArg.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
            do {
                let updated = try await updateNativeReminder(
                    id: match.id,
                    title: (newTitle?.isEmpty == false) ? newTitle : nil,
                    notes: newNotes,
                    dueDate: dueDateOpt,
                    dueTime: dueTimeOpt,
                    priority: prioArg,
                    listName: (moveToList?.isEmpty == false) ? moveToList : nil,
                    createListIfMissing: true
                )
                return [
                    "status": "updated",
                    "id": updated.id,
                    "title": updated.title,
                    "listName": updated.listName,
                    "dueDate": updated.dueDate ?? "",
                    "dueTime": updated.dueTime ?? "",
                    "priority": updated.priority.rawValue,
                ]
            } catch {
                return ["status": "error", "error": error.localizedDescription]
            }

        case "delete_apple_reminder":
            let titleQuery = (args["title_query"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let listName = (args["list_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !titleQuery.isEmpty else {
                return ["status": "error", "error": "Missing title_query."]
            }
            let (all, _) = await fetchAllReminders(includeCompleted: false, promptIfNeeded: false)
            guard let match = Self.findBestReminderMatch(in: all, titleQuery: titleQuery, listName: listName, preferIncomplete: true) else {
                return ["status": "not_found", "message": "No open Apple Reminder matched \"\(titleQuery)\"."]
            }
            do {
                try await deleteNativeReminder(id: match.id)
                return [
                    "status": "deleted",
                    "id": match.id,
                    "title": match.title,
                    "listName": match.listName,
                ]
            } catch {
                return ["status": "error", "error": error.localizedDescription]
            }

        default:
            return ["status": "error", "error": "Unsupported device tool: \(name)"]
        }
    }

    // MARK: - Helpers

    private func resolveReminderCalendar(
        preferredListId: String?,
        listName: String?,
        createIfMissing: Bool
    ) -> EKCalendar? {
        let calendars = store.calendars(for: .reminder)
        if let rawName = listName?.trimmingCharacters(in: .whitespacesAndNewlines), !rawName.isEmpty {
            let normQuery = Self.normalizeListName(rawName)
            let scored = calendars
                .map { (cal: $0, score: Self.listNameScore(candidate: $0.title, query: normQuery)) }
                .filter { $0.score > 0 }
                .sorted { $0.score > $1.score }
            if let best = scored.first?.cal {
                return best
            }
            if createIfMissing {
                let newCal = EKCalendar(for: .reminder, eventStore: store)
                // Strip trailing generic words like " list" when creating a brand new list
                let cleanNewTitle = rawName.replacingOccurrences(
                    of: #"\s+(?:reminders?|tasks?|list)$"#,
                    with: "",
                    options: [.regularExpression, .caseInsensitive]
                ).trimmingCharacters(in: .whitespacesAndNewlines)
                newCal.title = cleanNewTitle.isEmpty ? rawName : cleanNewTitle
                if let src = store.defaultCalendarForNewReminders()?.source
                    ?? store.sources.first(where: { $0.sourceType == .calDAV })
                    ?? store.sources.first(where: { $0.sourceType == .local })
                    ?? store.sources.first {
                    newCal.source = src
                    if (try? store.saveCalendar(newCal, commit: true)) != nil {
                        return newCal
                    }
                }
            }
        }
        if let preferredListId, !preferredListId.isEmpty,
           let match = calendars.first(where: { $0.calendarIdentifier == preferredListId }) {
            return match
        }
        return store.defaultCalendarForNewReminders() ?? calendars.first
    }

    /// Normalizes Apple Reminders list names so curly apostrophes (`Trader Joe’s`), straight apostrophes
    /// (`Trader Joe's`), and spoken suffixes (`Trader Joe's grocery list`) match cleanly without creating duplicates.
    private static func normalizeListName(_ raw: String) -> String {
        let folded = raw
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "‘", with: "'")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return folded
            .replacingOccurrences(of: #"\b(my|the)\b"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s+(reminders?|tasks?|list)$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func listNameScore(candidate rawCandidate: String, query normQuery: String) -> Int {
        guard !normQuery.isEmpty else { return 0 }
        let normCand = normalizeListName(rawCandidate)
        guard !normCand.isEmpty else { return 0 }
        if normCand == normQuery { return 100 }
        let stripPunct: (String) -> String = { s in
            String(s.filter { $0.isLetter || $0.isNumber || $0.isWhitespace })
                .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let pCand = stripPunct(normCand)
        let pQuery = stripPunct(normQuery)
        if pCand == pQuery { return 95 }
        if pCand.contains(pQuery) || pQuery.contains(pCand) { return 80 }

        let genericWords: Set<String> = ["grocery", "groceries", "shopping", "market", "store", "todo", "todos", "to", "do", "items", "tasks", "reminders", "list"]
        let candTokens = Set(pCand.split(separator: " ").map(String.init).filter { $0.count >= 2 })
        let queryTokens = Set(pQuery.split(separator: " ").map(String.init).filter { $0.count >= 2 })
        let shared = candTokens.intersection(queryTokens)
        guard !shared.isEmpty else { return 0 }
        let distinctiveShared = shared.filter { !genericWords.contains($0) }
        if !distinctiveShared.isEmpty {
            return 60 + distinctiveShared.count * 10
        }
        return shared.count * 15
    }

    private static func findBestReminderMatch(
        in items: [AppleReminderItem],
        titleQuery: String,
        listName: String?,
        preferIncomplete: Bool
    ) -> AppleReminderItem? {
        let q = titleQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return nil }

        var pool = items
        if let listName, !listName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let lf = listName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let scoped = items.filter {
                let t = $0.listName.lowercased()
                return t == lf || t.contains(lf) || lf.contains(t)
            }
            if !scoped.isEmpty { pool = scoped }
        }
        if preferIncomplete {
            let openOnly = pool.filter { !$0.isCompleted }
            if !openOnly.isEmpty { pool = openOnly }
        }

        if let exact = pool.first(where: { $0.title.lowercased() == q }) { return exact }
        if let substr = pool.first(where: { $0.title.lowercased().contains(q) || q.contains($0.title.lowercased()) }) { return substr }

        let qTokens = Set(q.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init).filter { $0.count >= 2 })
        guard !qTokens.isEmpty else { return nil }
        return pool
            .map { item -> (item: AppleReminderItem, score: Int) in
                let tTokens = Set(item.title.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
                return (item, qTokens.intersection(tTokens).count)
            }
            .filter { $0.score > 0 }
            .sorted { $0.score > $1.score }
            .first?.item
    }

    private nonisolated static func startRequestCalendarAccess(
        store: EKEventStore,
        completion: @escaping @Sendable (Bool) -> Void
    ) {
        store.requestFullAccessToEvents { granted, _ in
            completion(granted)
        }
    }

    private nonisolated static func startRequestRemindersAccess(
        store: EKEventStore,
        completion: @escaping @Sendable (Bool) -> Void
    ) {
        store.requestFullAccessToReminders { granted, _ in
            completion(granted)
        }
    }

    /// Invokes `EKEventStore.fetchReminders` from a `nonisolated` synchronous frame so the
    /// Objective-C completion block does NOT inherit `@MainActor` isolation (EventKit invokes it on
    /// `com.apple.eventkit.reminders.search`, which otherwise trips Swift 6's main-queue assert).
    private nonisolated static func startFetchReminders(
        store: EKEventStore,
        predicate: NSPredicate,
        completion: @escaping @Sendable ([AppleReminderItem]) -> Void
    ) {
        store.fetchReminders(matching: predicate) { ekReminders in
            let mapped = (ekReminders ?? []).map(Self.mapReminder)
            completion(mapped)
        }
    }

    private nonisolated static func mapReminder(_ r: EKReminder) -> AppleReminderItem {
        let dueYMD = extractDueYMD(from: r.dueDateComponents)
        let dueTime = extractDueTime(from: r.dueDateComponents)
        let modDate = r.lastModifiedDate ?? r.creationDate ?? Date()
        return AppleReminderItem(
            id: r.calendarItemIdentifier,
            title: (r.title ?? "Untitled Reminder").trimmingCharacters(in: .whitespacesAndNewlines),
            notes: (r.notes ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
            listId: r.calendar?.calendarIdentifier ?? "default",
            listName: (r.calendar?.title ?? "Reminders").trimmingCharacters(in: .whitespacesAndNewlines),
            listColorHex: hexString(from: r.calendar?.cgColor),
            isCompleted: r.isCompleted,
            dueDate: dueYMD,
            dueTime: dueTime,
            priority: actionPriority(from: r.priority),
            updatedAt: ISO8601DateFormatter().string(from: modDate)
        )
    }

    private static func serializeReminder(_ item: AppleReminderItem) -> [String: Any] {
        var dict: [String: Any] = [
            "id": item.id,
            "title": item.title,
            "listId": item.listId,
            "listName": item.listName,
            "isCompleted": item.isCompleted,
            "priority": item.priority.rawValue,
        ]
        if !item.notes.isEmpty { dict["notes"] = String(item.notes.prefix(240)) }
        if let dueDate = item.dueDate, !dueDate.isEmpty { dict["dueDate"] = dueDate }
        if let dueTime = item.dueTime, !dueTime.isEmpty { dict["dueTime"] = dueTime }
        return dict
    }

    private static func applyDue(dueDate: String?, dueTime: String?, to reminder: EKReminder) {
        guard let dueDate = dueDate?.trimmingCharacters(in: .whitespacesAndNewlines), !dueDate.isEmpty else {
            reminder.dueDateComponents = nil
            reminder.alarms = nil
            return
        }
        let cal = Calendar.current
        guard let parsed = DateFormatting.parseISO(dueDate) else { return }
        var comps = cal.dateComponents([.year, .month, .day], from: parsed)
        if let dueTime = dueTime?.trimmingCharacters(in: .whitespacesAndNewlines), !dueTime.isEmpty {
            let parts = dueTime.split(separator: ":").compactMap { Int($0) }
            if parts.count >= 2, (0...23).contains(parts[0]), (0...59).contains(parts[1]) {
                comps.hour = parts[0]
                comps.minute = parts[1]
            }
        }
        reminder.dueDateComponents = comps
        if comps.hour != nil, let fireDate = cal.date(from: comps) {
            reminder.alarms = [EKAlarm(absoluteDate: fireDate)]
        }
    }

    private nonisolated static func extractDueYMD(from comps: DateComponents?) -> String? {
        guard let comps, let y = comps.year, let m = comps.month, let d = comps.day else { return nil }
        return String(format: "%04d-%02d-%02d", y, m, d)
    }

    private nonisolated static func extractDueTime(from comps: DateComponents?) -> String? {
        guard let comps, let h = comps.hour, let m = comps.minute else { return nil }
        return String(format: "%02d:%02d", h, m)
    }

    private nonisolated static func actionPriority(from ekPriority: Int) -> ActionPriority {
        switch ekPriority {
        case 1: return .urgent
        case 2...4: return .high
        case 6...9: return .low
        default: return .normal
        }
    }

    private nonisolated static func ekPriority(from priority: ActionPriority) -> Int {
        switch priority {
        case .urgent: return 1
        case .high: return 3
        case .normal: return 0
        case .low: return 9
        }
    }

    private static func parsePriority(_ raw: String?) -> ActionPriority {
        switch (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "urgent": return .urgent
        case "high": return .high
        case "low": return .low
        default: return .normal
        }
    }

    private nonisolated static func hexString(from cgColor: CGColor?) -> String? {
        guard let cgColor else { return nil }
        let srgb = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let converted = cgColor.converted(to: srgb, intent: .defaultIntent, options: nil) ?? cgColor
        guard let comps = converted.components, comps.count >= 3 else { return nil }
        let r = max(0, min(1, comps[0]))
        let g = max(0, min(1, comps[1]))
        let b = max(0, min(1, comps[2]))
        return String(format: "#%02X%02X%02X", Int(round(r * 255)), Int(round(g * 255)), Int(round(b * 255)))
    }
}
