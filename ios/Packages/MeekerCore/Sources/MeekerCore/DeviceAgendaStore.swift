#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation

/// Presentation-only serializable mirror of an Apple Calendar (`EKEvent`) occurrence
/// stored strictly inside the device-local App Group cache for WidgetKit & AppIntents.
/// Never enters `SharedStore.PersistedState.actionItems`, cloud sync, or backups.
public struct DeviceCalendarEventSnapshot: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var eventIdentifier: String
    public var title: String
    public var start: Date
    public var end: Date
    public var isAllDay: Bool
    public var calendarName: String?
    public var colorHex: String?
    public var location: String?
    public var notes: String
    public var isBusy: Bool
    public var occurrenceDate: Date?

    public var id: String {
        "calendar:\(eventIdentifier):\((occurrenceDate ?? start).timeIntervalSinceReferenceDate)"
    }

    public init(
        eventIdentifier: String,
        title: String,
        start: Date,
        end: Date,
        isAllDay: Bool = false,
        calendarName: String? = nil,
        colorHex: String? = nil,
        location: String? = nil,
        notes: String = "",
        isBusy: Bool = true,
        occurrenceDate: Date? = nil
    ) {
        self.eventIdentifier = eventIdentifier
        self.title = title
        self.start = start
        self.end = max(start, end)
        self.isAllDay = isAllDay
        self.calendarName = calendarName
        self.colorHex = colorHex
        self.location = location
        self.notes = notes
        self.isBusy = isBusy
        self.occurrenceDate = occurrenceDate
    }

    public init?(agendaEvent: CalendarAgendaEvent) {
        guard let identifier = agendaEvent.nativeEventIdentifier,
              let start = agendaEvent.start,
              let end = agendaEvent.end else {
            return nil
        }
        self.init(
            eventIdentifier: identifier,
            title: agendaEvent.item.title,
            start: start,
            end: end,
            isAllDay: agendaEvent.isAllDay,
            calendarName: agendaEvent.calendarName,
            colorHex: agendaEvent.colorHex,
            location: agendaEvent.location,
            notes: agendaEvent.item.notes,
            isBusy: agendaEvent.isBusy,
            occurrenceDate: agendaEvent.nativeOccurrenceDate
        )
    }

    public func toCalendarAgendaEvent() -> CalendarAgendaEvent {
        CalendarAgendaEvent(
            eventIdentifier: eventIdentifier,
            title: title,
            start: start,
            end: end,
            allDay: isAllDay,
            calendarName: calendarName,
            colorHex: colorHex,
            location: location,
            notes: notes,
            isBusy: isBusy,
            occurrenceDate: occurrenceDate
        )
    }
}

/// Lightweight record of a native Apple Reminder completed on a given timestamp,
/// allowing WidgetKit timelines to count completed-today progress accurately and
/// automatically roll over to zero at local midnight.
public struct DeviceCompletedReminder: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var completionDate: Date

    public init(id: String, completionDate: Date) {
        self.id = id
        self.completionDate = completionDate
    }
}

/// Device-only EventKit snapshot (Apple Calendar + Apple Reminders) kept strictly
/// separate from Meeker's account-scoped `SharedStore.PersistedState`.
public struct DeviceAgendaSnapshot: Codable, Equatable, Sendable {
    public var calendarEvents: [DeviceCalendarEventSnapshot]
    public var openReminders: [AppleReminderItem]
    public var completedReminders: [DeviceCompletedReminder]
    public var completedLinkedIds: Set<String>
    public var calendarAuthorized: Bool
    public var remindersAuthorized: Bool
    public var capturedAt: Date

    public init(
        calendarEvents: [DeviceCalendarEventSnapshot] = [],
        openReminders: [AppleReminderItem] = [],
        completedReminders: [DeviceCompletedReminder] = [],
        completedLinkedIds: Set<String> = [],
        calendarAuthorized: Bool = false,
        remindersAuthorized: Bool = false,
        capturedAt: Date = Date()
    ) {
        self.calendarEvents = calendarEvents
        self.openReminders = openReminders
        self.completedReminders = completedReminders
        self.completedLinkedIds = completedLinkedIds
        self.calendarAuthorized = calendarAuthorized
        self.remindersAuthorized = remindersAuthorized
        self.capturedAt = capturedAt
    }

    /// Compares all widget-visible data while ignoring `capturedAt` timestamps so
    /// identical refreshes do not trigger unnecessary WidgetKit timeline reloads.
    public func hasSameContent(as other: Self) -> Bool {
        calendarAuthorized == other.calendarAuthorized
            && remindersAuthorized == other.remindersAuthorized
            && calendarEvents == other.calendarEvents
            && openReminders == other.openReminders
            && completedReminders == other.completedReminders
            && completedLinkedIds == other.completedLinkedIds
    }
}

/// Cross-process device-local App Group cache for Apple Calendar & Apple Reminders.
/// Isolated from `meeker-state-v1.json` so EventKit refreshes never mutate
/// `SharedStore.PersistedState.stateVersion`, account credentials, or cloud sync state.
public final class DeviceAgendaStore: @unchecked Sendable {
    public static let shared = DeviceAgendaStore()
    public static let maxCachedReminders = 500
    public static let maxCachedCalendarEvents = 160

    private let fileURL: URL
    private let lockFileURL: URL
    private let lock = NSLock()
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    public init(directoryURL: URL? = nil) {
        let baseDir: URL
        let groupId = SharedStore.resolvedAppGroupIdentifier()
        if let directoryURL {
            baseDir = directoryURL
        } else if let groupURL = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupId)
                    ?? (groupId != SharedStore.appGroupIdentifier
                        ? FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: SharedStore.appGroupIdentifier)
                        : nil) {
            baseDir = groupURL
        } else {
            baseDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
        }
        try? FileManager.default.createDirectory(at: baseDir, withIntermediateDirectories: true)
        self.fileURL = baseDir.appendingPathComponent("meeker-device-agenda-v1.json")
        self.lockFileURL = baseDir.appendingPathComponent("meeker-device-agenda-v1.lock")
    }

    private func withCrossProcessLock<T>(_ body: () -> T, fallback: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        let fd = SharedStore.retryInterrupted { open(lockFileURL.path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600) }
        guard fd >= 0 else { return fallback() }
        defer { close(fd) }
        guard SharedStore.retryInterrupted({ flock(fd, LOCK_EX) }) == 0 else { return fallback() }
        defer { _ = flock(fd, LOCK_UN) }
        return body()
    }

    public func load() -> DeviceAgendaSnapshot? {
        withCrossProcessLock({
            readUnlocked()
        }, fallback: {
            readUnlocked()
        })
    }

    @discardableResult
    public func save(_ snapshot: DeviceAgendaSnapshot) -> Bool {
        let bounded = Self.boundedSnapshot(snapshot)
        return withCrossProcessLock({
            let previous = readUnlocked()
            if let previous, previous.hasSameContent(as: bounded) {
                return false
            }
            return writeUnlocked(bounded)
        }, fallback: {
            false
        })
    }

    @discardableResult
    public func updateCalendar(
        events: [DeviceCalendarEventSnapshot],
        authorized: Bool,
        capturedAt: Date = Date()
    ) -> Bool {
        mutate { snapshot in
            snapshot.calendarAuthorized = authorized
            snapshot.calendarEvents = authorized ? Self.boundedEvents(events) : []
            snapshot.capturedAt = capturedAt
        }
    }

    @discardableResult
    public func updateReminders(
        open: [AppleReminderItem],
        completedToday: [DeviceCompletedReminder],
        completedLinkedIds: Set<String> = [],
        authorized: Bool,
        capturedAt: Date = Date()
    ) -> Bool {
        mutate { snapshot in
            snapshot.remindersAuthorized = authorized
            if authorized {
                snapshot.openReminders = Self.boundedReminders(open)
                snapshot.completedReminders = completedToday
                snapshot.completedLinkedIds = completedLinkedIds
            } else {
                snapshot.openReminders = []
                snapshot.completedReminders = []
                snapshot.completedLinkedIds = []
            }
            snapshot.capturedAt = capturedAt
        }
    }

    /// Optimistically reflects an interactive widget completion/uncompletion right away
    /// so immediate WidgetKit reloads reflect the toggle without waiting on EventKit indexing.
    @discardableResult
    public func recordReminderCompleted(
        id: String,
        completed: Bool,
        at date: Date = Date()
    ) -> Bool {
        guard !id.isEmpty else { return false }
        return mutate { snapshot in
            if completed {
                snapshot.openReminders.removeAll { $0.id == id }
                snapshot.completedLinkedIds.insert(id)
                snapshot.completedReminders.removeAll { $0.id == id }
                snapshot.completedReminders.append(DeviceCompletedReminder(id: id, completionDate: date))
            } else {
                snapshot.completedLinkedIds.remove(id)
                snapshot.completedReminders.removeAll { $0.id == id }
            }
            snapshot.capturedAt = date
        }
    }

    /// Optimistically reflects an interactive widget snooze right away.
    @discardableResult
    public func recordReminderSnoozed(
        id: String,
        dueDate: String,
        dueTime: String? = nil,
        at date: Date = Date()
    ) -> Bool {
        guard !id.isEmpty else { return false }
        return mutate { snapshot in
            guard let idx = snapshot.openReminders.firstIndex(where: { $0.id == id }) else { return }
            snapshot.openReminders[idx].dueDate = dueDate
            if let dueTime {
                snapshot.openReminders[idx].dueTime = dueTime.isEmpty ? nil : dueTime
            }
            snapshot.openReminders[idx].updatedAt = DateFormatting.isoString(date)
            snapshot.capturedAt = date
        }
    }

    @discardableResult
    private func mutate(_ transform: (inout DeviceAgendaSnapshot) -> Void) -> Bool {
        withCrossProcessLock({
            let previous = readUnlocked()
            var next = previous ?? DeviceAgendaSnapshot()
            transform(&next)
            next = Self.boundedSnapshot(next)
            if let previous, previous.hasSameContent(as: next) {
                return false
            }
            return writeUnlocked(next)
        }, fallback: {
            false
        })
    }

    private func readUnlocked() -> DeviceAgendaSnapshot? {
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        return try? decoder.decode(DeviceAgendaSnapshot.self, from: data)
    }

    @discardableResult
    private func writeUnlocked(_ snapshot: DeviceAgendaSnapshot) -> Bool {
        do {
            let data = try encoder.encode(snapshot)
            try data.write(to: fileURL, options: AppleDataProtection.cacheWriteOptions)
            AppleDataProtection.applyProtection(to: fileURL, excludeFromBackup: true)
            return true
        } catch {
            return false
        }
    }

    /// Prioritize dated reminders so overdue and today items are never evicted by
    /// large undated lists (e.g. groceries or reading lists).
    private static func boundedReminders(_ reminders: [AppleReminderItem]) -> [AppleReminderItem] {
        let open = reminders.filter { !$0.isCompleted }
        guard open.count > maxCachedReminders else { return open }
        let dated = open.filter { ($0.dueDate ?? "").isEmpty == false }
        if dated.count >= maxCachedReminders {
            return Array(dated.prefix(maxCachedReminders))
        }
        let undated = open.filter { ($0.dueDate ?? "").isEmpty }
        return dated + undated.prefix(maxCachedReminders - dated.count)
    }

    private static func boundedEvents(_ events: [DeviceCalendarEventSnapshot]) -> [DeviceCalendarEventSnapshot] {
        guard events.count > maxCachedCalendarEvents else { return events }
        return Array(events.sorted { $0.start < $1.start }.prefix(maxCachedCalendarEvents))
    }

    private static func boundedSnapshot(_ snapshot: DeviceAgendaSnapshot) -> DeviceAgendaSnapshot {
        var copy = snapshot
        copy.openReminders = boundedReminders(snapshot.openReminders)
        copy.calendarEvents = boundedEvents(snapshot.calendarEvents)
        return copy
    }
}
