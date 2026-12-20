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
