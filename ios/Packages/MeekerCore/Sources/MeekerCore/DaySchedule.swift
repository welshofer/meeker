import Foundation

/// Values shared by the compact plan, the day timeline and the open-time suggestions.
public struct DaySchedule: Sendable {
    public let interval: DateInterval
    public let events: [CalendarAgendaEvent]
    public let calendar: Calendar

    public init(day: Date, events: [CalendarAgendaEvent], calendar: Calendar = .current) {
        let start = calendar.startOfDay(for: day)
        let interval = calendar.dateInterval(of: .day, for: start) ?? DateInterval(start: start, duration: 0)
        self.calendar = calendar
        self.interval = interval
        let matches = events.filter { $0.overlaps(interval) }
        self.events = matches.filter { $0.item.allDay == true } + matches.filter { $0.item.allDay != true }
    }

    public func gaps(after now: Date) -> [FreeFocusGap] {
        guard now < interval.end else { return [] }
        var busy = events.compactMap { event -> BusyBlock? in
            guard event.isBusy, let start = event.start, let end = event.end else { return nil }
            return BusyBlock(title: event.item.title, start: start, end: end)
        }
        if now >= interval.start {
            let nextMinute = calendar.dateInterval(of: .minute, for: now)?.end ?? now
            busy.append(BusyBlock(title: "", start: interval.start, end: nextMinute))
        }
        return ScheduleConflictEngine.freeGaps(on: interval.start, busyBlocks: busy, minGapMinutes: 45, calendar: calendar)
    }

    public struct Segment: Identifiable, Sendable {
        public let event: CalendarAgendaEvent
        public var id: String { event.id }
        public let start: Double
        public let end: Double
        public let lane: Int
    }

    /// Fractions are elapsed time, so days with a clock change still line up with their hour labels.
    public func fraction(_ date: Date) -> Double {
        guard interval.duration > 0 else { return 0 }
        return min(1, max(0, date.timeIntervalSince(interval.start) / interval.duration))
    }

    public var segments: [Segment] {
        var ends: [Date] = []
        return events.compactMap { event in
            guard event.item.allDay != true, let start = event.start, let end = event.end else { return nil }
            let lane = ends.firstIndex { $0 <= start } ?? ends.count
            if lane == ends.count { ends.append(end) } else { ends[lane] = end }
            return Segment(event: event, start: fraction(start), end: fraction(end), lane: lane)
        }
    }
}
