import Foundation

/// Pure Apple EventKit & iCalendar (RFC 5545) mapping primitives for MeekerCore.
public struct AppleRecurrenceSpec: Equatable, Sendable {
    public enum Frequency: String, Equatable, Sendable {
        case daily
        case weekly
        case monthly
    }

    public let frequency: Frequency
    public let interval: Int
    /// Gregorian weekday ordinals (1 = Sunday ... 7 = Saturday), non-empty for weekday rules.
    public let weekdays: [Int]
    public let rruleString: String

    public init(rule: RecurrenceRule) {
        switch rule {
        case .daily:
            self.frequency = .daily
            self.interval = 1
            self.weekdays = []
            self.rruleString = "FREQ=DAILY;INTERVAL=1"
        case .weekdays:
            self.frequency = .weekly
            self.interval = 1
            self.weekdays = [2, 3, 4, 5, 6] // Mon-Fri
            self.rruleString = "FREQ=WEEKLY;INTERVAL=1;BYDAY=MO,TU,WE,TH,FR"
        case .weekly:
            self.frequency = .weekly
            self.interval = 1
            self.weekdays = []
            self.rruleString = "FREQ=WEEKLY;INTERVAL=1"
        case .monthly:
            self.frequency = .monthly
            self.interval = 1
            self.weekdays = []
            self.rruleString = "FREQ=MONTHLY;INTERVAL=1"
        }
    }
}

/// Deep-link URLs and default alert offsets attached to native Apple Calendar events & Reminders.
public enum AppleEventKitLinks {
    public static let defaultTimedEventAlertOffsetSeconds: TimeInterval = -900 // 15 min before

    public static func deepLinkURL(forActionId id: String) -> URL? {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var comps = URLComponents()
        comps.scheme = "meeker"
        comps.host = "today"
        comps.queryItems = [URLQueryItem(name: "id", value: trimmed)]
        return comps.url
    }

    public static func defaultAlertOffset(isAllDay: Bool, existingAlarmCount: Int) -> TimeInterval? {
        guard !isAllDay, existingAlarmCount == 0 else { return nil }
        return defaultTimedEventAlertOffsetSeconds
    }
}

public struct AppleCalendarCandidate: Equatable, Sendable, Identifiable {
    public let id: String
    public let title: String
    public let sourceTitle: String
    public let isWritable: Bool
    public let isDefault: Bool
    public let colorHex: String?

    public init(
        id: String,
        title: String,
        sourceTitle: String = "",
        isWritable: Bool,
        isDefault: Bool = false,
        colorHex: String? = nil
    ) {
        self.id = id
        self.title = title
        self.sourceTitle = sourceTitle
        self.isWritable = isWritable
        self.isDefault = isDefault
        self.colorHex = colorHex
    }
}

public enum AppleCalendarSelection {
    /// Resolves the best writable Apple Calendar: preferred ID (if writable) → default calendar (if writable) → first writable calendar.
    public static func selectWritableCalendar(
        from candidates: [AppleCalendarCandidate],
        preferredId: String? = nil
    ) -> AppleCalendarCandidate? {
        let writable = candidates.filter(\.isWritable)
        if let preferredId, !preferredId.isEmpty,
           let match = writable.first(where: { $0.id == preferredId }) {
            return match
        }
        if let def = writable.first(where: \.isDefault) {
            return def
        }
        return writable.first
    }

    public static func sortedWritableCalendars(from candidates: [AppleCalendarCandidate]) -> [AppleCalendarCandidate] {
        candidates
            .filter(\.isWritable)
            .sorted { a, b in
                if a.isDefault != b.isDefault { return a.isDefault }
                let lhs = a.title.localizedCaseInsensitiveCompare(b.title)
                if lhs != .orderedSame { return lhs == .orderedAscending }
                return a.sourceTitle.localizedCaseInsensitiveCompare(b.sourceTitle) == .orderedAscending
            }
    }
}

/// Deterministic burst-coalescing state machine for rapid iCloud `EKEventStoreChanged` waves.
public struct EventStoreChangeCoalescer: Sendable, Equatable {
    public let windowSeconds: TimeInterval
    public private(set) var lastScheduledAt: TimeInterval?
    public private(set) var coalescedCount: Int = 0

    public init(windowSeconds: TimeInterval = 0.35) {
        self.windowSeconds = max(0.05, windowSeconds)
    }

    /// Returns the delay until the coalesced refresh should fire, incrementing `coalescedCount`
    /// when a prior notification within `windowSeconds` was absorbed.
    public mutating func registerChange(at uptime: TimeInterval) -> TimeInterval {
        if let prev = lastScheduledAt, uptime - prev < windowSeconds {
            coalescedCount += 1
        }
        lastScheduledAt = uptime
        return windowSeconds
    }

    public mutating func markFlushed() {
        lastScheduledAt = nil
    }
}

/// Converts Meeker's ActionItem timing into Apple `EKEvent` dates and timeZone.
/// Specifically converts exclusive RFC 5545 all-day end boundaries into EventKit's
/// inclusive calendar-day `endDate` so 1-day all-day events never spill onto a 2nd day.
public struct AppleEventKitDateSpan: Equatable, Sendable {
    public let startDate: Date
    public let endDate: Date
    public let isAllDay: Bool
    public let timeZone: TimeZone?

    public init(
        startRaw: String?,
        endRaw: String?,
        allDay: Bool,
        timeZoneIdentifier: String? = nil,
        now: Date = Date(),
        calendar: Calendar = .current
    ) {
        self.isAllDay = allDay
        let parsedStart = startRaw.flatMap(DateFormatting.parseISO) ?? now.addingTimeInterval(3600)
        if allDay {
            let startDay = calendar.startOfDay(for: parsedStart)
            self.startDate = startDay
            if let parsedEnd = endRaw.flatMap(DateFormatting.parseISO) {
                let endDay = calendar.startOfDay(for: parsedEnd)
                // If endDay is strictly after startDay (exclusive RFC 5545 boundary like Dec 26 for a Dec 25 event),
                // step back 1 second so EKEvent's inclusive endDate stays on the final intended calendar day.
                if endDay > startDay {
                    self.endDate = endDay.addingTimeInterval(-1)
                } else {
                    self.endDate = calendar.date(byAdding: DateComponents(day: 1, second: -1), to: startDay) ?? startDay
                }
            } else {
                self.endDate = calendar.date(byAdding: DateComponents(day: 1, second: -1), to: startDay) ?? startDay
            }
            self.timeZone = nil
        } else {
            self.startDate = parsedStart
            let parsedEnd = endRaw.flatMap(DateFormatting.parseISO) ?? parsedStart.addingTimeInterval(1800)
            self.endDate = max(parsedEnd, parsedStart.addingTimeInterval(900))
            if let id = timeZoneIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty {
                self.timeZone = TimeZone(identifier: id)
            } else {
                self.timeZone = nil
            }
        }
    }
}

/// Pure reminder due-date & alarm plan shared between `EventKitBridge` and `WidgetEventKitBridge`.
/// Distinguishes cleared, date-only, and timed reminders; preserves location/geofence alarms
/// (`structuredLocation != nil`) while stripping stale absolute-date alarms whenever a due time or
/// due date is cleared or replaced. Returns `nil` for non-empty unparseable `dueDate` inputs so
/// malformed strings never erase an existing reminder schedule.
public struct AppleReminderDueSchedule: Equatable, Sendable {
    public struct AlarmDescriptor: Equatable, Sendable {
        public let hasStructuredLocation: Bool
        public let hasAbsoluteDate: Bool

        public init(hasStructuredLocation: Bool, hasAbsoluteDate: Bool) {
            self.hasStructuredLocation = hasStructuredLocation
            self.hasAbsoluteDate = hasAbsoluteDate
        }
    }

    public let dueDateComponents: DateComponents?
    public let absoluteAlarmDate: Date?

    public var dueYMD: String? {
        guard let comps = dueDateComponents, let y = comps.year, let m = comps.month, let d = comps.day else {
            return nil
        }
        return String(format: "%04d-%02d-%02d", y, m, d)
    }

    public var dueTimeString: String? {
        guard let comps = dueDateComponents, let h = comps.hour, let m = comps.minute else {
            return nil
        }
        return String(format: "%02d:%02d", h, m)
    }

    /// Extracts a canonical `"YYYY-MM-DD"` date string from existing `EKReminder.dueDateComponents`,
    /// returning `nil` when year/month/day are missing or out of range.
    public static func ymdString(from components: DateComponents?) -> String? {
        guard let comps = components,
              let y = comps.year, (1...9999).contains(y),
              let m = comps.month, (1...12).contains(m),
              let d = comps.day, (1...31).contains(d) else {
            return nil
        }
        return String(format: "%04d-%02d-%02d", y, m, d)
    }

    /// Extracts a canonical `"HH:MM"` clock string from existing `EKReminder.dueDateComponents`,
    /// returning `nil` when the reminder has no valid clock time.
    public static func clockString(from components: DateComponents?) -> String? {
        guard let comps = components,
              let h = comps.hour, (0...23).contains(h),
              let m = comps.minute, (0...59).contains(m) else {
            return nil
        }
        return String(format: "%02d:%02d", h, m)
    }

    public init?(
        dueDate: String?,
        dueTime: String?,
        fallbackDueTime: String? = nil,
        calendar: Calendar = .current
    ) {
        let trimmedDate = dueDate?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmedDate.isEmpty {
            self.dueDateComponents = nil
            self.absoluteAlarmDate = nil
            return
        }

        var comps: DateComponents
        var parsedEmbeddedTime: (hour: Int, minute: Int)?

        if let tIndex = trimmedDate.firstIndex(where: { $0 == "T" || $0 == "t" }) {
            let datePart = String(trimmedDate[..<tIndex])
            let timePart = String(trimmedDate[trimmedDate.index(after: tIndex)...])
            let hasExplicitTimeZone = timePart.contains("Z")
                || timePart.contains("z")
                || timePart.contains("+")
                || timePart.contains("-")

            if hasExplicitTimeZone {
                guard let parsed = DateFormatting.parseISO(trimmedDate) else {
                    return nil
                }
                comps = calendar.dateComponents([.year, .month, .day], from: parsed)
                let tc = calendar.dateComponents([.hour, .minute], from: parsed)
                if let h = tc.hour, let m = tc.minute {
                    parsedEmbeddedTime = (h, m)
                }
            } else {
                guard let validDay = Self.parseFloatingDateComponents(datePart, calendar: calendar),
                      let validClock = Self.parseClock(timePart) else {
                    return nil
                }
                comps = validDay
                parsedEmbeddedTime = validClock
            }
        } else {
            guard let validDay = Self.parseFloatingDateComponents(trimmedDate, calendar: calendar) else {
                return nil
            }
            comps = validDay
        }

        if let rawTime = dueTime {
            let trimmedTime = rawTime.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedTime.isEmpty, let explicit = Self.parseClock(trimmedTime) {
                comps.hour = explicit.hour
                comps.minute = explicit.minute
            }
        } else if let embedded = parsedEmbeddedTime {
            comps.hour = embedded.hour
            comps.minute = embedded.minute
        } else if let rawFallback = fallbackDueTime {
            let trimmedFallback = rawFallback.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedFallback.isEmpty, let preserved = Self.parseClock(trimmedFallback) {
                comps.hour = preserved.hour
                comps.minute = preserved.minute
            }
        }

        self.dueDateComponents = comps
        if comps.hour != nil, let fireDate = calendar.date(from: comps) {
            self.absoluteAlarmDate = fireDate
        } else {
            self.absoluteAlarmDate = nil
        }
    }

    private static func parseFloatingDateComponents(_ raw: String, calendar: Calendar) -> DateComponents? {
        let parts = raw.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3,
              parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              parts.allSatisfy({ $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }),
              let year = Int(parts[0]),
              let month = Int(parts[1]), (1...12).contains(month),
              let day = Int(parts[2]), (1...31).contains(day) else {
            return nil
        }
        var comps = DateComponents()
        comps.year = year
        comps.month = month
        comps.day = day
        // Round-trip against the target calendar to reject impossible dates (e.g. 2026-02-31)
        // without depending on TimeZone.current.
        guard let probe = calendar.date(from: comps) else { return nil }
        let check = calendar.dateComponents([.year, .month, .day], from: probe)
        guard check.year == year, check.month == month, check.day == day else { return nil }
        return comps
    }

    private static func parseClock(_ raw: String) -> (hour: Int, minute: Int)? {
        // Strip optional fractional seconds (e.g. "09:15:00.250")
        let whole: Substring
        if let dot = raw.firstIndex(of: ".") {
            let frac = raw[raw.index(after: dot)...]
            guard !frac.isEmpty, frac.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
            whole = raw[..<dot]
        } else {
            whole = raw[...]
        }
        let parts = whole.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2 || parts.count == 3,
              parts.allSatisfy({ $0.count == 2 && $0.allSatisfy({ $0.isASCII && $0.isNumber }) }),
              let hour = Int(parts[0]), (0...23).contains(hour),
              let minute = Int(parts[1]), (0...59).contains(minute) else {
            return nil
        }
        if parts.count == 3 {
            guard let second = Int(parts[2]), (0...59).contains(second) else { return nil }
        }
        return (hour, minute)
    }

    /// Returns the indices of existing alarms that should remain on the `EKReminder`.
    /// - Geofence alarms (`hasStructuredLocation`) are always retained.
    /// - Absolute-date alarms without a geofence are always stripped (stale if time/date cleared,
    ///   replaced by `absoluteAlarmDate` if timed).
    /// - Non-absolute, non-geofence alarms (e.g., relative offsets) are retained while a due date
    ///   remains set, and stripped when `dueDateComponents == nil`.
    public func retainedExistingAlarmIndices(from existing: [AlarmDescriptor]) -> [Int] {
        existing.enumerated().compactMap { index, alarm in
            if alarm.hasStructuredLocation {
                return index
            }
            if alarm.hasAbsoluteDate {
                return nil
            }
            return dueDateComponents != nil ? index : nil
        }
    }
}

/// Thread-safe one-shot completion gate for racing bounded EventKit callbacks against a timeout.
public final class OneShotGate: @unchecked Sendable {
    private let lock = NSLock()
    private var resolved = false

    public init() {}

    public var isResolved: Bool {
        lock.lock()
        defer { lock.unlock() }
        return resolved
    }

    public func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !resolved else { return false }
        resolved = true
        return true
    }
}

/// Pure merge policy governing updates to existing linked Apple Calendar events and Apple Reminders.
/// Prevents routine Meeker title/schedule syncs from silently erasing native EventKit notes or
/// non-Meeker recurrence rules (e.g., biweekly, yearly, or custom Nth-weekday rules) while still
/// honoring explicit user clears and non-empty Meeker edits.
public enum AppleEventKitUpdatePolicy: Sendable {
    public enum RecurrenceUpdateAction: Equatable, Sendable {
        case preserveExisting
        case clearAll
        case replaceWith(AppleRecurrenceSpec)
    }

    public static func resolvedNotes(
        incoming: String,
        existing: String?,
        isExisting: Bool,
        explicitlyCleared: Bool = false,
        emptyFallback: String? = nil
    ) -> String? {
        if !incoming.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return incoming
        }
        if explicitlyCleared {
            return nil
        }
        if isExisting {
            return existing
        }
        return emptyFallback
    }

    public static func recurrenceAction(
        incoming: RecurrenceRule?,
        isExisting: Bool,
        hasExistingRules: Bool,
        explicitlyCleared: Bool = false
    ) -> RecurrenceUpdateAction {
        if let incoming {
            return .replaceWith(AppleRecurrenceSpec(rule: incoming))
        }
        if explicitlyCleared {
            return .clearAll
        }
        if isExisting && hasExistingRules {
            return .preserveExisting
        }
        return .clearAll
    }
}
