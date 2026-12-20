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
}
