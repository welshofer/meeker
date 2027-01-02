import EventKit
import Foundation
import MeekerCore
import UIKit

private struct UncheckedSendableBox<Value>: @unchecked Sendable {
    let value: Value
}

/// Native Apple Calendar & Apple Reminders integration via EventKit.
///
/// All `EKEventStore` initialization and blocking XPC operations (`events(matching:)`,
/// `calendars(for:)`, `defaultCalendarForNewReminders()`, `calendarItem(withIdentifier:)`,
/// `save`, `remove`, `commit`, and reminder fetching/sorting) run exclusively on a dedicated
/// serial background `DispatchQueue` (`com.meeker.eventkit`) so EventKit IPC NEVER stalls
/// `@MainActor` during cold launch or tab transitions.
final class EventKitBridge: @unchecked Sendable {
    static let shared = EventKitBridge()
    static let preferredCalendarKey = "meeker.apple.preferredEventCalendarId"

    private let queue = DispatchQueue(label: "com.meeker.eventkit", qos: .userInitiated)
    private var _store: EKEventStore?
    private var changeObserver: NSObjectProtocol?
    private var changeDebounceWorkItem: DispatchWorkItem?
    private var changeCoalescer = EventStoreChangeCoalescer(windowSeconds: 0.35)

    private init() {}

    /// Must ONLY be called on `self.queue`.
    private func storeOnQueue() -> EKEventStore {
        if let existing = _store { return existing }
        let created = EKEventStore()
        _store = created
        return created
    }

    /// Thread-safe, non-blocking authorization checks that do NOT instantiate `EKEventStore`.
    static var hasCalendarAuthorization: Bool {
        EKEventStore.authorizationStatus(for: .event) == .fullAccess
    }

    static var hasRemindersAuthorization: Bool {
        EKEventStore.authorizationStatus(for: .reminder) == .fullAccess
    }

    var hasCalendarAuthorization: Bool { Self.hasCalendarAuthorization }
    var hasRemindersAuthorization: Bool { Self.hasRemindersAuthorization }

    func ensureCalendarAccess() async -> Bool {
        if Self.hasCalendarAuthorization { return true }
        return await withCheckedContinuation { continuation in
            queue.async {
                let store = self.storeOnQueue()
                store.requestFullAccessToEvents { granted, _ in
                    continuation.resume(returning: granted)
                }
            }
        }
    }

    func ensureRemindersAccess() async -> Bool {
        if Self.hasRemindersAuthorization { return true }
        return await withCheckedContinuation { continuation in
            queue.async {
                let store = self.storeOnQueue()
                store.requestFullAccessToReminders { granted, _ in
                    continuation.resume(returning: granted)
                }
            }
        }
    }

    /// Observes live changes in iOS Calendar & Reminders (including edits made in Apple's native apps
    /// or synced over iCloud from Mac / Watch) so Meeker stays in lockstep automatically.
    /// Registers off the main thread so cold launch never blocks on `EKEventStore()` construction.
    func startObservingStoreChanges(onChange: @escaping @MainActor @Sendable () -> Void) {
        queue.async { [weak self] in
            guard let self else { return }
            if let existing = self.changeObserver {
                NotificationCenter.default.removeObserver(existing)
                self.changeObserver = nil
            }
            self.changeDebounceWorkItem?.cancel()
            self.changeDebounceWorkItem = nil
            let store = self.storeOnQueue()
            self.changeObserver = NotificationCenter.default.addObserver(
                forName: .EKEventStoreChanged,
                object: store,
                queue: nil
            ) { [weak self] _ in
                guard let self else { return }
                self.queue.async { [weak self] in
                    guard let self else { return }
                    let delay = self.changeCoalescer.registerChange(at: ProcessInfo.processInfo.systemUptime)
                    self.changeDebounceWorkItem?.cancel()
                    let work = DispatchWorkItem { [weak self] in
                        self?.changeCoalescer.markFlushed()
                        Task { @MainActor in
                            onChange()
                        }
                    }
                    self.changeDebounceWorkItem = work
                    self.queue.asyncAfter(deadline: .now() + delay, execute: work)
                }
            }
        }
    }

    // MARK: - Apple Calendar Sync & Snapshots

    func createOrUpdateCalendarEvent(
        for item: ActionItem,
        preferredCalendarId: String? = nil,
        explicitlyClearedNotes: Bool = false,
        explicitlyClearedRecurrence: Bool = false
    ) async throws -> String {
        guard await ensureCalendarAccess() else {
            throw NSError(domain: "MeekerEventKit", code: 1, userInfo: [NSLocalizedDescriptionKey: "Calendar permission not granted."])
        }
        let targetCalId = preferredCalendarId ?? UserDefaults.standard.string(forKey: Self.preferredCalendarKey)
        return try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do {
                    let store = self.storeOnQueue()
                    let event: EKEvent
                    let isExistingEvent: Bool
                    if let existingId = item.appleEventId, let found = store.event(withIdentifier: existingId) {
                        event = found
                        isExistingEvent = true
                        if event.calendar?.allowsContentModifications != true,
                           let fallback = self.resolveWritableEventCalendarOnQueue(store: store, preferredId: targetCalId) {
                            event.calendar = fallback
                        }
                    } else {
                        event = EKEvent(eventStore: store)
                        isExistingEvent = false
                        guard let writable = self.resolveWritableEventCalendarOnQueue(store: store, preferredId: targetCalId) else {
                            throw NSError(
                                domain: "MeekerEventKit",
                                code: 2,
                                userInfo: [NSLocalizedDescriptionKey: "No writable Apple Calendar is available on this device."]
                            )
                        }
                        event.calendar = writable
                    }

                    event.title = item.title
                    event.notes = AppleEventKitUpdatePolicy.resolvedNotes(
                        incoming: item.notes,
                        existing: event.notes,
                        isExisting: isExistingEvent,
                        explicitlyCleared: explicitlyClearedNotes,
                        emptyFallback: "Captured with Meeker"
                    )
                    let span = AppleEventKitDateSpan(
                        startRaw: item.start,
                        endRaw: item.end,
                        allDay: item.allDay ?? false,
                        timeZoneIdentifier: item.timeZone
                    )
                    event.isAllDay = span.isAllDay
                    event.startDate = span.startDate
                    event.endDate = span.endDate
                    event.timeZone = span.timeZone
                    if let deepLink = AppleEventKitLinks.deepLinkURL(forActionId: item.id) {
                        event.url = deepLink
                    }
                    if let offset = AppleEventKitLinks.defaultAlertOffset(
                        isAllDay: event.isAllDay,
                        existingAlarmCount: event.alarms?.count ?? 0
                    ) {
                        event.addAlarm(EKAlarm(relativeOffset: offset))
                    }
                    Self.applyRecurrence(
                        item.recurrence,
                        to: event,
                        isExisting: isExistingEvent,
                        explicitlyCleared: explicitlyClearedRecurrence
                    )

                    try store.save(event, span: .thisEvent)
                    let identifier = event.eventIdentifier ?? event.calendarItemIdentifier
                    continuation.resume(returning: identifier)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Enumerates all writable Apple Calendars (iCloud, CalDAV, Local) off `@MainActor`.
    func fetchWritableCalendars() async -> [AppleCalendarCandidate] {
        guard Self.hasCalendarAuthorization else { return [] }
        return await withCheckedContinuation { continuation in
            queue.async {
                let store = self.storeOnQueue()
                let defaultId = store.defaultCalendarForNewEvents?.calendarIdentifier
                let candidates = store.calendars(for: .event).map { cal in
                    AppleCalendarCandidate(
                        id: cal.calendarIdentifier,
                        title: cal.title,
                        sourceTitle: cal.source?.title ?? "",
                        isWritable: cal.allowsContentModifications,
                        isDefault: cal.calendarIdentifier == defaultId,
                        colorHex: Self.hexString(from: cal.cgColor)
                    )
                }
                continuation.resume(returning: AppleCalendarSelection.sortedWritableCalendars(from: candidates))
            }
        }
    }

    func removeCalendarEvent(identifier: String) async {
        guard await ensureCalendarAccess() else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async {
                let store = self.storeOnQueue()
                if let event = store.event(withIdentifier: identifier) {
                    try? store.remove(event, span: .thisEvent)
                }
                continuation.resume()
            }
        }
    }

    private static func isVisible(_ event: EKEvent) -> Bool {
        event.status != .canceled && event.attendees?.contains {
            $0.isCurrentUser && $0.participantStatus == .declined
        } != true
    }

    private static func blocksTime(_ event: EKEvent) -> Bool {
        guard let start = event.startDate, let end = event.endDate else { return false }
        return !event.isAllDay && event.availability != .free && end > start
    }

    /// Reads the selected window from every authorized calendar, including expanded recurring
    /// occurrences. Browsing never requests access or adds calendar records to Meeker's store.
    func calendarEvents(in interval: DateInterval) async -> [CalendarAgendaEvent] {
        guard interval.duration > 0, Self.hasCalendarAuthorization, !Task.isCancelled else { return [] }
        return await withCheckedContinuation { continuation in
            queue.async {
                let store = self.storeOnQueue()
                let predicate = store.predicateForEvents(withStart: interval.start, end: interval.end, calendars: nil)
                let rows = store.events(matching: predicate).compactMap { event -> CalendarAgendaEvent? in
                    guard Self.isVisible(event), let start = event.startDate, let end = event.endDate else { return nil }
                    let title = (event.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    let row = CalendarAgendaEvent(
                        eventIdentifier: event.eventIdentifier ?? event.calendarItemIdentifier,
                        title: title.isEmpty ? "Untitled event" : title,
                        start: start, end: end, allDay: event.isAllDay,
                        calendarName: event.calendar?.title ?? "Apple Calendar",
                        colorHex: Self.hexString(from: event.calendar?.cgColor),
                        location: event.location, notes: event.notes ?? "", isBusy: Self.blocksTime(event),
                        occurrenceDate: event.hasRecurrenceRules || event.isDetached ? event.occurrenceDate : nil
                    )
                    return row.overlaps(interval) ? row : nil
                }
                continuation.resume(returning: rows)
            }
        }
    }

    /// Snapshots Apple Calendar occurrences across `[yesterday .. +7 days]` for the
    /// device-local widget cache without ever prompting for Calendar permission.
    func fetchCalendarSnapshotsForWidgets(referenceDate: Date = Date()) async -> [DeviceCalendarEventSnapshot] {
        guard Self.hasCalendarAuthorization, !Task.isCancelled else { return [] }
        let cal = Calendar.current
        let todayStart = cal.startOfDay(for: referenceDate)
        let start = cal.date(byAdding: .day, value: -1, to: todayStart) ?? todayStart
        let end = cal.date(byAdding: .day, value: 8, to: todayStart)
            ?? todayStart.addingTimeInterval(8 * 86_400)
        let events = await calendarEvents(in: DateInterval(start: start, end: end))
        return events.compactMap(DeviceCalendarEventSnapshot.init(agendaEvent:))
            .sorted { $0.start < $1.start }
    }

    /// Deterministic local Apple Calendar conflict detector (off-MainActor).
    func detectLocalConflict(startISO: String?, endISO: String?, allDay: Bool?) async -> String? {
        guard allDay != true,
              Self.hasCalendarAuthorization,
              let startISO, let start = DateFormatting.parseISO(startISO) else { return nil }
        let end = endISO.flatMap(DateFormatting.parseISO) ?? start.addingTimeInterval(1800)
        return await withCheckedContinuation { continuation in
            queue.async {
                let store = self.storeOnQueue()
                let predicate = store.predicateForEvents(withStart: start, end: end, calendars: nil)
                let overlapping = store.events(matching: predicate).filter { Self.blocksTime($0) && Self.isVisible($0) }
                if let first = overlapping.first {
                    continuation.resume(returning: "Overlaps with \"\(first.title ?? "Calendar event")\"")
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    /// Returns timed Apple Calendar events across a window for free-slot calculation (off-MainActor).
    func busyBlocks(from start: Date, to end: Date, excludingIdentifier: String? = nil) async -> [BusyBlock] {
        guard Self.hasCalendarAuthorization, end > start else { return [] }
        return await withCheckedContinuation { continuation in
            queue.async {
                let store = self.storeOnQueue()
                let predicate = store.predicateForEvents(withStart: start, end: end, calendars: nil)
                let blocks = store.events(matching: predicate)
                    .filter { $0.eventIdentifier != excludingIdentifier && Self.blocksTime($0) && Self.isVisible($0) }
                    .map {
                        BusyBlock(
                            title: $0.title ?? "Calendar event",
                            start: $0.startDate,
                            end: $0.endDate,
                            sourceIdentifier: $0.eventIdentifier ?? $0.calendarItemIdentifier
                        )
                    }
                continuation.resume(returning: blocks)
            }
        }
    }

    /// Snapshots ALL real Apple Calendar events (iCloud, Personal, Work, Google, Exchange, subscribed)
    /// across `[yesterday .. +daysAhead]` so Live Companion sees the user's exact device calendar.
    @MainActor
    func fetchUpcomingCalendarSnapshot(
        daysBack: Int = 1,
        daysAhead: Int = 14
    ) async -> (events: [[String: Any]], calendarNames: [String]) {
        guard await ensureCalendarAccess() else {
            return ([], [])
        }
        let boxed: UncheckedSendableBox<(events: [[String: Any]], calendarNames: [String])> = await withCheckedContinuation { continuation in
            queue.async {
                let store = self.storeOnQueue()
                let cal = Calendar.current
                let now = Date()
                let start = cal.startOfDay(for: cal.date(byAdding: .day, value: -daysBack, to: now) ?? now)
                let end = cal.date(byAdding: .day, value: daysAhead + 1, to: cal.startOfDay(for: now))
                    ?? now.addingTimeInterval(Double(daysAhead + 1) * 86_400)

                let allCalendars = store.calendars(for: .event)
                let calendarNames = Array(Set(allCalendars.map { $0.title.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })).sorted()

                let predicate = store.predicateForEvents(withStart: start, end: end, calendars: nil)
                let sorted = store.events(matching: predicate)
                    .filter { Self.isVisible($0) && $0.startDate != nil && $0.endDate != nil }
                    .sorted { ($0.startDate ?? .distantFuture) < ($1.startDate ?? .distantFuture) }
                    .prefix(120)

                let localTimeZone = TimeZone.current
                let serialized: [[String: Any]] = sorted.compactMap { ev in
                    guard let evStart = ev.startDate, let evEnd = ev.endDate else { return nil }
                    let startStr = ev.isAllDay
                        ? DateFormatting.ymdString(evStart)
                        : DateFormatting.rfc3339String(evStart, timeZone: localTimeZone)
                    let endStr = ev.isAllDay
                        ? DateFormatting.ymdString(evEnd)
                        : DateFormatting.rfc3339String(evEnd, timeZone: localTimeZone)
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

                continuation.resume(returning: UncheckedSendableBox(value: (serialized, calendarNames)))
            }
        }
        return boxed.value
    }

    // MARK: - Apple Reminders Full Read & Write (All Lists)

    /// Creates a new native Apple Reminders list (e.g. "Meeker" or "Groceries") in the user's primary Reminders source.
    func createReminderList(named rawTitle: String) async throws -> AppleReminderList {
        guard await ensureRemindersAccess() else {
            throw NSError(domain: "MeekerEventKit", code: 2, userInfo: [NSLocalizedDescriptionKey: "Reminders permission not granted."])
        }
        let title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else {
            throw NSError(domain: "MeekerEventKit", code: 3, userInfo: [NSLocalizedDescriptionKey: "List name cannot be empty."])
        }
        guard !Self.isTodayList(title) else {
            throw NSError(domain: "MeekerEventKit", code: 3, userInfo: [NSLocalizedDescriptionKey: "Today already includes reminders due today or earlier across your lists."])
        }
        return try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do {
                    let store = self.storeOnQueue()
                    let defaultId = store.defaultCalendarForNewReminders()?.calendarIdentifier
                    if let existing = store.calendars(for: .reminder).first(where: { $0.title.caseInsensitiveCompare(title) == .orderedSame }) {
                        continuation.resume(returning: AppleReminderList(
                            id: existing.calendarIdentifier,
                            title: existing.title,
                            colorHex: Self.hexString(from: existing.cgColor),
                            isDefault: existing.calendarIdentifier == defaultId,
                            openCount: 0
                        ))
                        return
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
                    continuation.resume(returning: AppleReminderList(
                        id: newCal.calendarIdentifier,
                        title: newCal.title,
                        colorHex: Self.hexString(from: newCal.cgColor),
                        isDefault: false,
                        openCount: 0
                    ))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Reads all reminders across every Apple Reminders list on the device (and computes live open counts per list)
    /// completely off the main thread.
    func fetchAllReminders(
        includeCompleted: Bool = false,
        promptIfNeeded: Bool = false
    ) async -> (reminders: [AppleReminderItem], lists: [AppleReminderList]) {
        if promptIfNeeded {
            guard await ensureRemindersAccess() else { return ([], []) }
        } else if !Self.hasRemindersAuthorization {
            return ([], [])
        }

        return await withCheckedContinuation { continuation in
            queue.async {
                let store = self.storeOnQueue()
                let calendars = store.calendars(for: .reminder)
                let defaultId = store.defaultCalendarForNewReminders()?.calendarIdentifier
                let calendarMeta: [(id: String, title: String, colorHex: String?, isDefault: Bool)] = calendars.map { cal in
                    (
                        id: cal.calendarIdentifier,
                        title: cal.title.trimmingCharacters(in: .whitespacesAndNewlines),
                        colorHex: Self.hexString(from: cal.cgColor),
                        isDefault: cal.calendarIdentifier == defaultId
                    )
                }
                let predicate: NSPredicate = includeCompleted
                    ? store.predicateForReminders(in: calendars.isEmpty ? nil : calendars)
                    : store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: calendars.isEmpty ? nil : calendars)

                store.fetchReminders(matching: predicate) { ekReminders in
                    // Hop back onto `self.queue` before touching EKReminder/EKCalendar properties so reads
                    // never race concurrent writes on the shared EKEventStore instance.
                    nonisolated(unsafe) let transferred = ekReminders
                    self.queue.async {
                        let rawItems = (transferred ?? []).map(Self.mapReminder)
                        var openCounts: [String: Int] = [:]
                        for item in rawItems where !item.isCompleted {
                            openCounts[item.listId, default: 0] += 1
                        }

                        let lists: [AppleReminderList] = calendarMeta
                            .map { meta in
                                AppleReminderList(
                                    id: meta.id,
                                    title: meta.title,
                                    colorHex: meta.colorHex,
                                    isDefault: meta.isDefault,
                                    openCount: openCounts[meta.id] ?? 0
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

                        continuation.resume(returning: (sortedReminders, lists))
                    }
                }
            }
        }
    }

    /// Batch-checks which linked Apple Reminder IDs have been marked completed in Apple's native
    /// Reminders app — runs in one single background EventKit queue pass with zero MainActor IPC.
    func completedLinkedReminderIds(identifiers: [String]) async -> Set<String> {
        guard Self.hasRemindersAuthorization, !identifiers.isEmpty else { return [] }
        return await withCheckedContinuation { continuation in
            queue.async {
                let store = self.storeOnQueue()
                var completed = Set<String>()
                for id in identifiers {
                    if let reminder = store.calendarItem(withIdentifier: id) as? EKReminder, reminder.isCompleted {
                        completed.insert(id)
                    }
                }
                continuation.resume(returning: completed)
            }
        }
    }

    /// Reads reminders completed today across all lists so widgets can reflect accurate
    /// completed-today counts without ever prompting for Reminders permission.
    func fetchCompletedRemindersToday(referenceDate: Date = Date()) async -> [DeviceCompletedReminder] {
        guard Self.hasRemindersAuthorization else { return [] }
        return await withCheckedContinuation { continuation in
            queue.async {
                let store = self.storeOnQueue()
                let calendars = store.calendars(for: .reminder)
                let cal = Calendar.current
                let dayStart = cal.startOfDay(for: referenceDate)
                let dayEnd = cal.date(byAdding: .day, value: 1, to: dayStart) ?? dayStart.addingTimeInterval(86_400)
                let predicate = store.predicateForCompletedReminders(
                    withCompletionDateStarting: dayStart,
                    ending: dayEnd,
                    calendars: calendars.isEmpty ? nil : calendars
                )
                store.fetchReminders(matching: predicate) { ekReminders in
                    nonisolated(unsafe) let transferred = ekReminders
                    self.queue.async {
                        let records = (transferred ?? []).compactMap { reminder -> DeviceCompletedReminder? in
                            guard reminder.isCompleted else { return nil }
                            let doneAt = reminder.completionDate ?? reminder.lastModifiedDate ?? referenceDate
                            return DeviceCompletedReminder(id: reminder.calendarItemIdentifier, completionDate: doneAt)
                        }.sorted { $0.id < $1.id }
                        continuation.resume(returning: records)
                    }
                }
            }
        }
    }

    /// Snapshots open Apple Reminders + list directory for Gemini Live Voice Companion `/ws/live` start.
    @MainActor
    func fetchRemindersSnapshotForLive(
        defaultListId: String?,
        promptIfNeeded: Bool = true
    ) async -> (reminders: [[String: Any]], lists: [[String: Any]], defaultListName: String?) {
        let (items, lists) = await fetchAllReminders(includeCompleted: false, promptIfNeeded: promptIfNeeded)
        let defaultName = lists.first { $0.id == defaultListId }?.title ?? (lists.isEmpty ? nil : "Today")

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
        listName: String? = nil,
        explicitlyClearedNotes: Bool = false,
        explicitlyClearedRecurrence: Bool = false
    ) async throws -> String {
        guard await ensureRemindersAccess() else {
            throw NSError(domain: "MeekerEventKit", code: 2, userInfo: [NSLocalizedDescriptionKey: "Reminders permission not granted."])
        }
        return try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do {
                    let store = self.storeOnQueue()
                    let reminder: EKReminder
                    let isExistingReminder: Bool
                    if let existingId = item.appleEventId, let found = store.calendarItem(withIdentifier: existingId) as? EKReminder {
                        reminder = found
                        isExistingReminder = true
                        if let listID = item.suggestedReminderListId,
                           let list = store.calendar(withIdentifier: listID),
                           list.allowedEntityTypes.contains(.reminder), list.allowsContentModifications {
                            reminder.calendar = list
                        }
                    } else {
                        reminder = EKReminder(eventStore: store)
                        isExistingReminder = false
                        reminder.calendar = self.resolveReminderCalendarOnQueue(
                            store: store,
                            preferredListId: preferredListId,
                            listName: listName,
                            createIfMissing: false
                        )
                    }

                    reminder.title = item.title
                    reminder.notes = AppleEventKitUpdatePolicy.resolvedNotes(
                        incoming: item.notes,
                        existing: reminder.notes,
                        isExisting: isExistingReminder,
                        explicitlyCleared: explicitlyClearedNotes,
                        emptyFallback: nil
                    )
                    reminder.isCompleted = item.status == .completed
                    reminder.priority = Self.ekPriority(from: item.effectivePriority)
                    let cal = Calendar.current
                    let existingDay = AppleReminderDueSchedule.ymdString(from: reminder.dueDateComponents)
                    let existingTime = AppleReminderDueSchedule.clockString(from: reminder.dueDateComponents)
                    if let schedule = AppleReminderDueSchedule(
                        dueDate: item.dueDate,
                        dueTime: nil,
                        fallbackDueTime: isExistingReminder ? existingTime : nil,
                        calendar: cal
                    ) {
                        if !isExistingReminder || schedule.dueYMD != existingDay || schedule.dueTimeString != existingTime {
                            Self.applySchedule(schedule, to: reminder)
                        }
                    }
                    if let deepLink = AppleEventKitLinks.deepLinkURL(forActionId: item.id) {
                        reminder.url = deepLink
                    }
                    Self.applyRecurrence(
                        item.recurrence,
                        to: reminder,
                        isExisting: isExistingReminder,
                        explicitlyCleared: explicitlyClearedRecurrence
                    )

                    try store.save(reminder, commit: true)
                    continuation.resume(returning: reminder.calendarItemIdentifier)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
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

        return try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do {
                    let store = self.storeOnQueue()
                    let targetCalendar = self.resolveReminderCalendarOnQueue(
                        store: store,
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
                    let day = dueDate ?? (Self.isTodayList(listName) ? DateFormatting.ymdString() : nil)
                    Self.applyDue(dueDate: day, dueTime: dueTime, to: reminder)

                    try store.save(reminder, commit: true)
                    continuation.resume(returning: Self.mapReminder(reminder))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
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

        return try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do {
                    let store = self.storeOnQueue()
                    let targetCalendar = self.resolveReminderCalendarOnQueue(
                        store: store,
                        preferredListId: listId ?? defaultListId,
                        listName: listName,
                        createIfMissing: createListIfMissing
                    )
                    var createdReminders: [EKReminder] = []
                    let defaultDay = Self.isTodayList(listName) ? DateFormatting.ymdString() : nil
                    for entry in cleanItems.prefix(40) {
                        let reminder = EKReminder(eventStore: store)
                        reminder.calendar = targetCalendar
                        reminder.title = entry.title.trimmingCharacters(in: .whitespacesAndNewlines)
                        let cleanNotes = entry.notes.trimmingCharacters(in: .whitespacesAndNewlines)
                        reminder.notes = cleanNotes.isEmpty ? nil : cleanNotes
                        reminder.priority = Self.ekPriority(from: entry.priority)
                        Self.applyDue(dueDate: entry.dueDate ?? defaultDay, dueTime: entry.dueTime, to: reminder)
                        try store.save(reminder, commit: false)
                        createdReminders.append(reminder)
                    }
                    try store.commit()
                    let mapped = createdReminders.map { Self.mapReminder($0) }
                    let resolvedName = targetCalendar?.title.trimmingCharacters(in: .whitespacesAndNewlines)
                        ?? mapped.first?.listName
                        ?? "Reminders"
                    continuation.resume(returning: (mapped, resolvedName))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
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
        return try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do {
                    let store = self.storeOnQueue()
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
                    let moveToToday = Self.isTodayList(listName)
                    if let listName, !moveToToday, !listName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        if let cal = self.resolveReminderCalendarOnQueue(
                            store: store,
                            preferredListId: nil,
                            listName: listName,
                            createIfMissing: createListIfMissing
                        ) {
                            reminder.calendar = cal
                        }
                    } else if let listId, !listId.isEmpty {
                        if let cal = store.calendars(for: .reminder).first(where: { $0.calendarIdentifier == listId }) {
                            reminder.calendar = cal
                        }
                    }
                    // A move to Today changes the date and keeps the physical list.
                    // Keep the original time and alarms on unrelated edits.
                    if dueDate != nil || dueTime != nil || moveToToday {
                        let currentDay = Self.extractDueYMD(from: reminder.dueDateComponents)
                        let currentTime = Self.extractDueTime(from: reminder.dueDateComponents)
                        let day = dueDate ?? (moveToToday ? DateFormatting.ymdString() : currentDay)
                        let time = dueTime ?? currentTime
                        if day != currentDay || time != currentTime {
                            Self.applyDue(dueDate: day, dueTime: time, to: reminder)
                        }
                    }

                    try store.save(reminder, commit: true)
                    continuation.resume(returning: Self.mapReminder(reminder))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    func setReminderCompleted(identifier: String, completed: Bool) async {
        guard await ensureRemindersAccess() else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async {
                let store = self.storeOnQueue()
                if let reminder = store.calendarItem(withIdentifier: identifier) as? EKReminder {
                    reminder.isCompleted = completed
                    try? store.save(reminder, commit: true)
                }
                continuation.resume()
            }
        }
    }

    func removeReminder(identifier: String) async {
        guard await ensureRemindersAccess() else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async {
                let store = self.storeOnQueue()
                if let reminder = store.calendarItem(withIdentifier: identifier) as? EKReminder {
                    try? store.remove(reminder, commit: true)
                }
                continuation.resume()
            }
        }
    }

    func deleteNativeReminder(id: String) async throws {
        guard await ensureRemindersAccess() else {
            throw NSError(domain: "MeekerEventKit", code: 2, userInfo: [NSLocalizedDescriptionKey: "Reminders permission not granted."])
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async {
                do {
                    let store = self.storeOnQueue()
                    if let reminder = store.calendarItem(withIdentifier: id) as? EKReminder {
                        try store.remove(reminder, commit: true)
                    }
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    // MARK: - Live Companion Device Tool RPC Executor

    /// Executes real-time Apple Reminders read/write tools requested by Gemini Live over `/ws/live`.
    @MainActor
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
            let todayYMD = DateFormatting.ymdString()
            if Self.isTodayList(listFilter) {
                filtered = filtered.filter { ReminderDay.isToday($0.dueDate, todayYMD: todayYMD) }
            } else if !listFilter.isEmpty {
                let normFilter = Self.normalizeListName(listFilter)
                let matchedListId = lists
                    .map { (id: $0.id, score: Self.listNameScore(candidate: $0.title, query: normFilter)) }
                    .filter { $0.score > 0 }
                    .sorted { $0.score > $1.score }
                    .first?.id
                if let matchedListId {
                    filtered = filtered.filter { $0.listId == matchedListId }
                } else {
                    filtered = filtered.filter { Self.listNameScore(candidate: $0.listName, query: normFilter) > 0 }
                }
            }
            switch filterDue {
            case "today":
                filtered = filtered.filter { ReminderDay.isToday($0.dueDate, todayYMD: todayYMD) }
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
            guard let match = Self.findBestReminderMatch(
                in: all,
                titleQuery: titleQuery,
                listName: listName,
                preferIncomplete: true,
                strictness: .destructive
            ) else {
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

    // MARK: - Helpers (Queue-Isolated & Pure Static)

    /// Must ONLY be called on `self.queue`.
    private func resolveReminderCalendarOnQueue(
        store: EKEventStore,
        preferredListId: String?,
        listName: String?,
        createIfMissing: Bool
    ) -> EKCalendar? {
        let calendars = store.calendars(for: .reminder)
        if let rawName = listName?.trimmingCharacters(in: .whitespacesAndNewlines), !rawName.isEmpty, !Self.isTodayList(rawName) {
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

    private static func isTodayList(_ name: String?) -> Bool {
        guard let name, !name.isEmpty else { return false }
        return normalizeListName(name) == ReminderDay.todayScope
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
        preferIncomplete: Bool,
        strictness: ReminderMatchStrictness = .standard
    ) -> AppleReminderItem? {
        let candidates = items.map {
            ReminderCandidate(
                id: $0.id,
                title: $0.title,
                listName: $0.listName,
                isCompleted: $0.isCompleted,
                dueDate: $0.dueDate
            )
        }
        guard let matched = ReminderMatcher.bestMatch(
            in: candidates,
            titleQuery: titleQuery,
            listName: listName,
            preferIncomplete: preferIncomplete,
            strictness: strictness
        ) else {
            return nil
        }
        return items.first { $0.id == matched.id }
    }

    private static func mapReminder(_ r: EKReminder) -> AppleReminderItem {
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
            updatedAt: DateFormatting.isoString(modDate)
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
        let cal = Calendar.current
        guard let schedule = AppleReminderDueSchedule(dueDate: dueDate, dueTime: dueTime, calendar: cal) else {
            return
        }
        applySchedule(schedule, to: reminder)
    }

    private static func applySchedule(_ schedule: AppleReminderDueSchedule, to reminder: EKReminder) {
        reminder.dueDateComponents = schedule.dueDateComponents
        let existingAlarms = reminder.alarms ?? []
        let descriptors = existingAlarms.map {
            AppleReminderDueSchedule.AlarmDescriptor(
                hasStructuredLocation: $0.structuredLocation != nil,
                hasAbsoluteDate: $0.absoluteDate != nil
            )
        }
        let retainedIndices = Set(schedule.retainedExistingAlarmIndices(from: descriptors))
        for (index, alarm) in existingAlarms.enumerated() where !retainedIndices.contains(index) {
            reminder.removeAlarm(alarm)
        }
        if let fireDate = schedule.absoluteAlarmDate {
            reminder.addAlarm(EKAlarm(absoluteDate: fireDate))
        }
    }

    private static func extractDueYMD(from comps: DateComponents?) -> String? {
        guard let comps, let y = comps.year, let m = comps.month, let d = comps.day else { return nil }
        return String(format: "%04d-%02d-%02d", y, m, d)
    }

    private static func extractDueTime(from comps: DateComponents?) -> String? {
        guard let comps, let h = comps.hour, let m = comps.minute else { return nil }
        return String(format: "%02d:%02d", h, m)
    }

    private static func actionPriority(from ekPriority: Int) -> ActionPriority {
        switch ekPriority {
        case 1: return .urgent
        case 2...4: return .high
        case 6...9: return .low
        default: return .normal
        }
    }

    private static func ekPriority(from priority: ActionPriority) -> Int {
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

    private func resolveWritableEventCalendarOnQueue(
        store: EKEventStore,
        preferredId: String?
    ) -> EKCalendar? {
        let defaultId = store.defaultCalendarForNewEvents?.calendarIdentifier
        let calendars = store.calendars(for: .event)
        let candidates = calendars.map { cal in
            AppleCalendarCandidate(
                id: cal.calendarIdentifier,
                title: cal.title,
                sourceTitle: cal.source?.title ?? "",
                isWritable: cal.allowsContentModifications,
                isDefault: cal.calendarIdentifier == defaultId,
                colorHex: Self.hexString(from: cal.cgColor)
            )
        }
        guard let selected = AppleCalendarSelection.selectWritableCalendar(from: candidates, preferredId: preferredId) else {
            return nil
        }
        return calendars.first { $0.calendarIdentifier == selected.id }
    }

    private static func applyRecurrence(
        _ rule: RecurrenceRule?,
        to item: EKCalendarItem,
        isExisting: Bool,
        explicitlyCleared: Bool
    ) {
        let hasExistingRules = !(item.recurrenceRules?.isEmpty ?? true)
        let action = AppleEventKitUpdatePolicy.recurrenceAction(
            incoming: rule,
            isExisting: isExisting,
            hasExistingRules: hasExistingRules,
            explicitlyCleared: explicitlyCleared
        )
        switch action {
        case .preserveExisting:
            return
        case .clearAll:
            if let existing = item.recurrenceRules {
                for old in existing { item.removeRecurrenceRule(old) }
            }
            return
        case .replaceWith(let spec):
            if let existing = item.recurrenceRules {
                for old in existing { item.removeRecurrenceRule(old) }
            }
            let freq: EKRecurrenceFrequency = switch spec.frequency {
            case .daily: .daily
            case .weekly: .weekly
            case .monthly: .monthly
            }
            let days: [EKRecurrenceDayOfWeek]? = spec.weekdays.isEmpty ? nil : spec.weekdays.compactMap { ordinal in
                EKWeekday(rawValue: ordinal).map { EKRecurrenceDayOfWeek($0) }
            }
            let ekRule = EKRecurrenceRule(
                recurrenceWith: freq,
                interval: spec.interval,
                daysOfTheWeek: days,
                daysOfTheMonth: nil,
                monthsOfTheYear: nil,
                weeksOfTheYear: nil,
                daysOfTheYear: nil,
                setPositions: nil,
                end: nil
            )
            item.addRecurrenceRule(ekRule)
        }
    }

    private static func hexString(from cgColor: CGColor?) -> String? {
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
