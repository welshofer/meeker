import Foundation

/// Render against the timeline entry. WidgetKit can prepare tomorrow's
/// content today, so a format based on the current wall clock is misleading.
public enum WidgetTiming {
    public struct Deadline: Equatable, Sendable {
        public let text: String
        public let overdue: Bool
    }

    public static func deadline(_ raw: String?, at reference: Date) -> Deadline? {
        guard let raw, let date = DateFormatting.parseReminderDeadline(raw) else { return nil }
        let day = dayName(date, at: reference)
        let label = raw.count == 10 ? day : "\(day) · \(time(date))"
        return Deadline(text: label, overdue: date < Calendar.current.startOfDay(for: reference))
    }

    public static func schedule(_ event: WidgetAgenda.Event, at reference: Date) -> String {
        if event.item.allDay == true {
            return event.start <= reference ? "All day" : "\(dayName(event.start, at: reference)) · All day"
        }
        if event.start <= reference && reference < event.end {
            guard let end = event.item.end.flatMap(DateFormatting.parseISO), end > event.start else {
                return "Now"
            }
            return "Now · Ends \(clock(end, at: reference))"
        }
        return clock(event.start, at: reference)
    }

    private static func clock(_ date: Date, at reference: Date) -> String {
        if Calendar.current.isDate(date, inSameDayAs: reference) { return time(date) }
        return "\(dayName(date, at: reference)) · \(time(date))"
    }

    private static func time(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }

    private static func dayName(_ date: Date, at reference: Date) -> String {
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: reference)
        switch calendar.dateComponents([.day], from: start, to: calendar.startOfDay(for: date)).day {
        case -1: return "Yesterday"
        case 0: return "Today"
        case 1: return "Tomorrow"
        default:
            if calendar.isDate(date, equalTo: reference, toGranularity: .year) {
                return date.formatted(.dateTime.month(.abbreviated).day())
            }
            return date.formatted(.dateTime.year().month(.abbreviated).day())
        }
    }
}

/// Platform rendering profile for WidgetKit surfaces across iOS 18+ Tinted Home Screen,
/// StandBy Night Mode, and macOS Desktop desaturated/vibrant widgets.
public struct WidgetSurfaceProfile: Equatable, Sendable {
    public let isFullColor: Bool
    public let showsBackground: Bool

    public init(isFullColor: Bool, showsBackground: Bool) {
        self.isFullColor = isFullColor
        self.showsBackground = showsBackground
    }

    /// Translucent accented fills replace solid opaque fills in tinted/vibrant modes
    /// so primary CTAs never collapse into washed-out solid blocks.
    public var usesTranslucentAccentFill: Bool { !isFullColor }
    public var primaryFillOpacity: Double { isFullColor ? 1.0 : 0.22 }
    public var secondaryFillOpacity: Double { showsBackground ? (isFullColor ? 0.08 : 0.14) : 0.16 }
    public var usesHighContrastForeground: Bool { !isFullColor || !showsBackground }
}
