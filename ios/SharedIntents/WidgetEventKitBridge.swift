import EventKit
import Foundation
import MeekerCore

/// Zero-prompt, background-queue EventKit reader & mutator shared between the Meeker app,
/// WidgetKit extensions, and interactive AppIntents.
///
/// Never calls `requestFullAccessToEvents` or `requestFullAccessToReminders` so widgets and
/// intents never trigger TCC permission dialogs. Reads live EventKit data when `.fullAccess`
/// is already granted and seamlessly falls back to `DeviceAgendaStore` if needed.
final class WidgetEventKitBridge: @unchecked Sendable {
    static let shared = WidgetEventKitBridge()

    private let queue = DispatchQueue(label: "com.meeker.widget.eventkit", qos: .userInitiated)
    private var _store: EKEventStore?

    private init() {}

    /// Must ONLY be called on `self.queue`.
    private func storeOnQueue() -> EKEventStore {
        if let existing = _store { return existing }
        let created = EKEventStore()
        _store = created
        return created
    }

    static var hasCalendarFullAccess: Bool {
        EKEventStore.authorizationStatus(for: .event) == .fullAccess
    }

    static var hasRemindersFullAccess: Bool {
        EKEventStore.authorizationStatus(for: .reminder) == .fullAccess
    }

    /// Loads a fresh device-local snapshot (Apple Calendar + Apple Reminders) for WidgetKit
    /// and Siri AppIntents, merging live EventKit reads with the device-local App Group cache.
    func loadDeviceAgenda(
        preferences: UserPreferences,
        actions: [ActionItem],
        referenceDate: Date = Date(),
        store: DeviceAgendaStore = .shared
    ) async -> DeviceAgendaSnapshot {
        let cached = store.load()
        var snapshot = cached ?? DeviceAgendaSnapshot(capturedAt: referenceDate)
        var shouldPersist = false

        // 1. Apple Calendar
        if preferences.syncAppleCalendar {
            let calStatus = EKEventStore.authorizationStatus(for: .event)
            switch calStatus {
            case .fullAccess:
                let liveEvents = await fetchCalendarEvents(around: referenceDate)
                snapshot.calendarAuthorized = true
                snapshot.calendarEvents = liveEvents
                snapshot.capturedAt = referenceDate
                shouldPersist = true
            case .denied, .restricted, .writeOnly:
                if snapshot.calendarAuthorized || !snapshot.calendarEvents.isEmpty {
                    snapshot.calendarAuthorized = false
                    snapshot.calendarEvents = []
                    snapshot.capturedAt = referenceDate
                    shouldPersist = true
                }
            case .notDetermined:
                break
            @unknown default:
                break
            }
        }

        // 2. Apple Reminders
        if preferences.syncAppleReminders {
            let remStatus = EKEventStore.authorizationStatus(for: .reminder)
            switch remStatus {
            case .fullAccess:
                let linkedOpenIds = actions.compactMap { item -> String? in
                    guard item.kind == .task, item.status == .created,
                          let appleId = item.appleEventId, !appleId.isEmpty else { return nil }
                    return appleId
                }
                if let live = await fetchRemindersSnapshot(linkedOpenIds: linkedOpenIds, referenceDate: referenceDate) {
                    snapshot.remindersAuthorized = true
                    snapshot.openReminders = live.open
                    snapshot.completedReminders = live.completedToday
                    snapshot.completedLinkedIds = live.completedLinkedIds
                    snapshot.capturedAt = referenceDate
                    shouldPersist = true
                }
            case .denied, .restricted, .writeOnly:
                if snapshot.remindersAuthorized
                    || !snapshot.openReminders.isEmpty
                    || !snapshot.completedReminders.isEmpty
                    || !snapshot.completedLinkedIds.isEmpty {
                    snapshot.remindersAuthorized = false
                    snapshot.openReminders = []
                    snapshot.completedReminders = []
                    snapshot.completedLinkedIds = []
                    snapshot.capturedAt = referenceDate
                    shouldPersist = true
                }
            case .notDetermined:
                break
            @unknown default:
                break
            }
        }

        if shouldPersist {
            store.save(snapshot)
        }
        return snapshot
    }

    // MARK: - Interactive Widget / Intent Reminder Mutations

    /// Marks an Apple Reminder (native or linked) completed or incomplete directly via EventKit
    /// and updates the device-local App Group cache optimistically.
    func setReminderCompleted(
        identifier: String,
        completed: Bool,
        at date: Date = Date(),
        store: DeviceAgendaStore = .shared
    ) async -> Bool {
        let trimmed = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, Self.hasRemindersFullAccess else { return false }

        let saved: Bool = await withCheckedContinuation { continuation in
            queue.async {
                let ekStore = self.storeOnQueue()
                guard let reminder = ekStore.calendarItem(withIdentifier: trimmed) as? EKReminder else {
                    continuation.resume(returning: false)
                    return
                }
                reminder.isCompleted = completed
                reminder.completionDate = completed ? date : nil
                do {
                    try ekStore.save(reminder, commit: true)
                    continuation.resume(returning: true)
                } catch {
                    continuation.resume(returning: false)
                }
            }
        }
        if saved {
            store.recordReminderCompleted(id: trimmed, completed: completed, at: date)
        }
        return saved
    }

    /// Snoozes a native Apple Reminder by `days` calendar days (advancing overdue reminders from today)
    /// while preserving any existing due time and updating its alarm.
    func snoozeReminder(
        identifier: String,
        byDays days: Int = 1,
        referenceDate: Date = Date(),
        store: DeviceAgendaStore = .shared
    ) async -> (dueDate: String, dueTime: String?)? {
        let trimmed = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, Self.hasRemindersFullAccess else { return nil }

        let result: (dueDate: String, dueTime: String?)? = await withCheckedContinuation { continuation in
            queue.async {
                let ekStore = self.storeOnQueue()
                guard let reminder = ekStore.calendarItem(withIdentifier: trimmed) as? EKReminder else {
                    continuation.resume(returning: nil)
                    return
                }
                let cal = Calendar.current
                let currentDay = Self.extractDueYMD(from: reminder.dueDateComponents)
                let currentTime = Self.extractDueTime(from: reminder.dueDateComponents)
                let combined: String? = if let currentDay, let currentTime {
                    "\(currentDay)T\(currentTime)"
                } else {
                    currentDay
                }
                let deadline = ReminderDeadline(combined, referenceDate: referenceDate, calendar: cal)
                let nextDay = cal.date(byAdding: .day, value: max(1, days), to: deadline.baseDay) ?? deadline.baseDay
                let nextYMD = DateFormatting.ymdString(nextDay)

                Self.applyDue(dueDate: nextYMD, dueTime: currentTime, to: reminder, calendar: cal)
                do {
                    try ekStore.save(reminder, commit: true)
                    continuation.resume(returning: (nextYMD, currentTime))
                } catch {
                    continuation.resume(returning: nil)
                }
            }
        }

        if let result {
            store.recordReminderSnoozed(id: trimmed, dueDate: result.dueDate, dueTime: result.dueTime, at: referenceDate)
        }
        return result
    }

    /// Mirrors an already-computed Meeker `dueDate` string (`YYYY-MM-DD` or ISO timestamp)
    /// onto a linked `EKReminder` after `SnoozeTaskIntent`.
    func syncLinkedReminderDueDate(
        identifier: String,
        rawDueDate: String?,
        at date: Date = Date(),
        store: DeviceAgendaStore = .shared
    ) async -> Bool {
        let trimmed = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, Self.hasRemindersFullAccess else { return false }

        let updated: (dueDate: String?, dueTime: String?)? = await withCheckedContinuation { continuation in
            queue.async {
                let ekStore = self.storeOnQueue()
                guard let reminder = ekStore.calendarItem(withIdentifier: trimmed) as? EKReminder else {
                    continuation.resume(returning: nil)
                    return
                }
                let cal = Calendar.current
                let existingDay = AppleReminderDueSchedule.ymdString(from: reminder.dueDateComponents)
                let existingTime = AppleReminderDueSchedule.clockString(from: reminder.dueDateComponents)
                guard let schedule = AppleReminderDueSchedule(
                    dueDate: rawDueDate,
                    dueTime: nil,
                    fallbackDueTime: existingTime,
                    calendar: cal
                ) else {
                    continuation.resume(returning: nil)
                    return
                }
                if schedule.dueYMD != existingDay || schedule.dueTimeString != existingTime {
                    Self.applySchedule(schedule, to: reminder)
                    do {
                        try ekStore.save(reminder, commit: true)
                    } catch {
                        continuation.resume(returning: nil)
                        return
                    }
                }
                continuation.resume(returning: (schedule.dueYMD, schedule.dueTimeString))
            }
        }

        if let updated, let dueDate = updated.dueDate {
            store.recordReminderSnoozed(id: trimmed, dueDate: dueDate, dueTime: updated.dueTime, at: date)
        }
        return updated != nil
    }

    // MARK: - Private EventKit Queries

    private func fetchCalendarEvents(around referenceDate: Date) async -> [DeviceCalendarEventSnapshot] {
        await withCheckedContinuation { continuation in
            queue.async {
                let ekStore = self.storeOnQueue()
                let cal = Calendar.current
                let todayStart = cal.startOfDay(for: referenceDate)
                let start = cal.date(byAdding: .day, value: -1, to: todayStart) ?? todayStart
                let end = cal.date(byAdding: .day, value: 8, to: todayStart)
                    ?? todayStart.addingTimeInterval(8 * 86_400)
                let interval = DateInterval(start: start, end: end)
                let predicate = ekStore.predicateForEvents(withStart: start, end: end, calendars: nil)
                let rows = ekStore.events(matching: predicate).compactMap { event -> DeviceCalendarEventSnapshot? in
                    guard Self.isVisible(event), let evStart = event.startDate, let evEnd = event.endDate else { return nil }
                    let title = (event.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    let snapshot = DeviceCalendarEventSnapshot(
                        eventIdentifier: event.eventIdentifier ?? event.calendarItemIdentifier,
                        title: title.isEmpty ? "Untitled event" : title,
                        start: evStart,
                        end: evEnd,
                        isAllDay: event.isAllDay,
                        calendarName: event.calendar?.title ?? "Apple Calendar",
                        colorHex: Self.hexString(from: event.calendar?.cgColor),
                        location: event.location,
                        notes: event.notes ?? "",
                        isBusy: Self.blocksTime(event),
                        occurrenceDate: event.hasRecurrenceRules || event.isDetached ? event.occurrenceDate : nil
                    )
                    return snapshot.toCalendarAgendaEvent().overlaps(interval) ? snapshot : nil
                }
                .sorted { $0.start < $1.start }
                continuation.resume(returning: Array(rows.prefix(DeviceAgendaStore.maxCachedCalendarEvents)))
            }
        }
    }

    private struct RemindersFetchResult: Sendable {
        let open: [AppleReminderItem]
        let completedToday: [DeviceCompletedReminder]
        let completedLinkedIds: Set<String>
    }

    private func fetchRemindersSnapshot(
        linkedOpenIds: [String],
        referenceDate: Date
    ) async -> RemindersFetchResult? {
        await withCheckedContinuation { continuation in
            let gate = OneShotGate()
            // Schedule the 1.5s timeout on a separate global queue so a slow/blocked serial
            // EventKit queue can never starve timeout resolution.
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 1.5) {
                if gate.claim() {
                    continuation.resume(returning: nil)
                }
            }
            queue.async {
                guard !gate.isResolved else { return }
                let ekStore = self.storeOnQueue()
                let calendars = ekStore.calendars(for: .reminder)
                let targetCalendars: [EKCalendar]? = calendars.isEmpty ? nil : calendars
                let openPredicate = ekStore.predicateForIncompleteReminders(
                    withDueDateStarting: nil,
                    ending: nil,
                    calendars: targetCalendars
                )

                let cal = Calendar.current
                let dayStart = cal.startOfDay(for: referenceDate)
                let dayEnd = cal.date(byAdding: .day, value: 1, to: dayStart) ?? dayStart.addingTimeInterval(86_400)

                // Check linked open Meeker tasks synchronously on queue first.
                var completedLinked = Set<String>()
                var linkedDoneRecords: [DeviceCompletedReminder] = []
                for id in linkedOpenIds {
                    guard !gate.isResolved else { return }
                    if let reminder = ekStore.calendarItem(withIdentifier: id) as? EKReminder, reminder.isCompleted {
                        completedLinked.insert(id)
                        if let doneDate = reminder.completionDate {
                            linkedDoneRecords.append(DeviceCompletedReminder(id: id, completionDate: doneDate))
                        }
                    }
                }
                guard !gate.isResolved else { return }
                let immutableCompletedLinked = completedLinked
                let immutableLinkedDone = linkedDoneRecords

                ekStore.fetchReminders(matching: openPredicate) { ekOpen in
                    guard !gate.isResolved else { return }
                    nonisolated(unsafe) let openBox = ekOpen
                    self.queue.async {
                        guard !gate.isResolved else { return }
                        let openItems = (openBox ?? []).map(Self.mapReminder)
                        guard !gate.isResolved else { return }
                        let storeForDone = self.storeOnQueue()
                        let doneCalendars = storeForDone.calendars(for: .reminder)
                        let completedPredicate = storeForDone.predicateForCompletedReminders(
                            withCompletionDateStarting: dayStart,
                            ending: dayEnd,
                            calendars: doneCalendars.isEmpty ? nil : doneCalendars
                        )
                        storeForDone.fetchReminders(matching: completedPredicate) { ekDone in
                            guard !gate.isResolved else { return }
                            nonisolated(unsafe) let doneBox = ekDone
                            self.queue.async {
                                guard !gate.isResolved else { return }
                                var doneById: [String: Date] = [:]
                                for rec in immutableLinkedDone {
                                    doneById[rec.id] = rec.completionDate
                                }
                                for reminder in doneBox ?? [] where reminder.isCompleted {
                                    let doneDate = reminder.completionDate ?? reminder.lastModifiedDate ?? referenceDate
                                    doneById[reminder.calendarItemIdentifier] = doneDate
                                }
                                let completedToday = doneById
                                    .map { DeviceCompletedReminder(id: $0.key, completionDate: $0.value) }
                                    .sorted { $0.id < $1.id }
                                if gate.claim() {
                                    continuation.resume(returning: RemindersFetchResult(
                                        open: openItems,
                                        completedToday: completedToday,
                                        completedLinkedIds: immutableCompletedLinked
                                    ))
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - EventKit Mapping Helpers (matching EventKitBridge)

    private static func isVisible(_ event: EKEvent) -> Bool {
        event.status != .canceled && event.attendees?.contains {
            $0.isCurrentUser && $0.participantStatus == .declined
        } != true
    }

    private static func blocksTime(_ event: EKEvent) -> Bool {
        guard let start = event.startDate, let end = event.endDate else { return false }
        return !event.isAllDay && event.availability != .free && end > start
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

    private static func applyDue(
        dueDate: String?,
        dueTime: String?,
        to reminder: EKReminder,
        calendar: Calendar
    ) {
        guard let schedule = AppleReminderDueSchedule(dueDate: dueDate, dueTime: dueTime, calendar: calendar) else {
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
