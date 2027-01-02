import Foundation

/// A scheduled non-all-day interval used for deterministic overlap detection and free-slot search.
public struct BusyBlock: Equatable, Hashable, Sendable {
    public let title: String
    public let start: Date
    public let end: Date
    public let sourceIdentifier: String?

    public init(title: String, start: Date, end: Date, sourceIdentifier: String? = nil) {
        self.title = title
        self.start = start
        self.end = max(end, start.addingTimeInterval(60))
        self.sourceIdentifier = sourceIdentifier
    }
}

public struct ConflictAssessment: Equatable, Sendable {
    public let conflictingTitle: String
    public let warning: String
    public let suggestedStart: Date?
    public let suggestedEnd: Date?

    public init(conflictingTitle: String, warning: String, suggestedStart: Date?, suggestedEnd: Date?) {
        self.conflictingTitle = conflictingTitle
        self.warning = warning
        self.suggestedStart = suggestedStart
        self.suggestedEnd = suggestedEnd
    }
}

public struct FreeFocusGap: Identifiable, Equatable, Sendable {
    public var id: String { "\(Int(start.timeIntervalSince1970))-\(Int(end.timeIntervalSince1970))" }
    public let start: Date
    public let end: Date
    public let durationMinutes: Int
    public let label: String

    public init(start: Date, end: Date, durationMinutes: Int, label: String) {
        self.start = start
        self.end = end
        self.durationMinutes = durationMinutes
        self.label = label
    }
}

public struct AgendaDaySection: Identifiable, Equatable, Sendable {
    public let id: String // YYYY-MM-DD or "unscheduled"
    public let title: String
    public let events: [ActionItem]
    public let freeGaps: [FreeFocusGap]

    public init(id: String, title: String, events: [ActionItem], freeGaps: [FreeFocusGap]) {
        self.id = id
        self.title = title
        self.events = events
        self.freeGaps = freeGaps
    }
}

/// Pure deterministic calendar overlap detector and waking-hours free-slot finder.
public enum ScheduleConflictEngine {
    private final class FormatCache: @unchecked Sendable {
        static let shared = FormatCache()
        let lock = NSLock()
        let timeFmt: DateFormatter = {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "h:mm a"
            return f
        }()
        let headerFmt: DateFormatter = {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "EEE, MMM d"
            return f
        }()

        func formatTime(_ date: Date, calendar: Calendar) -> String {
            lock.lock()
            defer { lock.unlock() }
            if timeFmt.calendar != calendar { timeFmt.calendar = calendar }
            if timeFmt.timeZone != calendar.timeZone { timeFmt.timeZone = calendar.timeZone }
            return timeFmt.string(from: date)
        }

        func formatHeader(_ date: Date, calendar: Calendar) -> String {
            lock.lock()
            defer { lock.unlock() }
            if headerFmt.calendar != calendar { headerFmt.calendar = calendar }
            if headerFmt.timeZone != calendar.timeZone { headerFmt.timeZone = calendar.timeZone }
            return headerFmt.string(from: date)
        }
    }
    /// Extracts active timed calendar blocks from Meeker's action items, optionally excluding one item ID.
    public static func busyBlocks(from items: [ActionItem], excludingId: String? = nil) -> [BusyBlock] {
        items.compactMap { item in
            guard item.kind == .calendarEvent,
                  item.id != excludingId,
                  item.status != .dismissed,
                  item.status != .undone,
                  item.allDay != true,
                  let startStr = item.start,
                  let start = DateFormatting.parseISO(startStr) else {
                return nil
            }
            let end = item.end.flatMap(DateFormatting.parseISO) ?? start.addingTimeInterval(1800)
            return BusyBlock(title: item.title, start: start, end: max(end, start.addingTimeInterval(900)))
        }
    }

    /// Excludes busy blocks whose `sourceIdentifier` matches a non-empty external event identifier.
    /// When `identifier` is `nil` or empty, returns `blocks` unchanged.
    public static func excludingSource(_ blocks: [BusyBlock], identifier: String?) -> [BusyBlock] {
        guard let identifier, !identifier.isEmpty else { return blocks }
        return blocks.filter { $0.sourceIdentifier != identifier }
    }

    /// Detects whether a proposed calendar ActionItem overlaps any busy block, and computes the next free slot.
    public static func detectConflict(
        for item: ActionItem,
        against blocks: [BusyBlock],
        workStartHour: Int = 8,
        workEndHour: Int = 20,
        calendar: Calendar = .current
    ) -> ConflictAssessment? {
        guard item.kind == .calendarEvent,
              item.allDay != true,
              let startStr = item.start,
              let start = DateFormatting.parseISO(startStr) else {
            return nil
        }
        let rawEnd = item.end.flatMap(DateFormatting.parseISO) ?? start.addingTimeInterval(1800)
        let duration = max(900, rawEnd.timeIntervalSince(start))
        let end = start.addingTimeInterval(duration)

        guard let overlap = blocks.first(where: { start < $0.end && end > $0.start }) else {
            return nil
        }

        let suggestion = findNextFreeSlot(
            startingAt: max(start, overlap.end),
            duration: duration,
            busyBlocks: blocks,
            workStartHour: workStartHour,
            workEndHour: workEndHour,
            calendar: calendar
        )

        let warning: String
        if let suggestion {
            warning = "Overlaps \"\(overlap.title)\" · Next free: \(DateFormatting.shortEventString(suggestion.start))"
        } else {
            warning = "Overlaps \"\(overlap.title)\""
        }
        return ConflictAssessment(
            conflictingTitle: overlap.title,
            warning: warning,
            suggestedStart: suggestion?.start,
            suggestedEnd: suggestion?.end
        )
    }

    /// Scans forward in 15-minute increments within [workStartHour, workEndHour) up to 7 days
    /// to locate the earliest non-overlapping slot that fits `duration`.
    public static func findNextFreeSlot(
        startingAt: Date,
        duration: TimeInterval,
        busyBlocks: [BusyBlock],
        workStartHour: Int = 8,
        workEndHour: Int = 20,
        maxDaysAhead: Int = 7,
        calendar: Calendar = .current
    ) -> (start: Date, end: Date)? {
        let clampedDuration = max(900, duration)
        let sortedBlocks = busyBlocks.sorted { $0.start < $1.start }
        var candidate = alignUpTo15Minutes(startingAt, calendar: calendar)
        let horizon = startingAt.addingTimeInterval(Double(max(1, maxDaysAhead)) * 86_400)

        var safetySteps = 0
        while candidate < horizon && safetySteps < 512 {
            safetySteps += 1
            let dayStart = calendar.date(bySettingHour: workStartHour, minute: 0, second: 0, of: candidate) ?? candidate
            let dayEnd = calendar.date(bySettingHour: workEndHour, minute: 0, second: 0, of: candidate) ?? candidate

            if candidate < dayStart {
                candidate = dayStart
            }
            let candidateEnd = candidate.addingTimeInterval(clampedDuration)
            if candidateEnd > dayEnd {
                // Roll over to workStartHour on the next calendar day
                guard let nextDay = calendar.date(byAdding: .day, value: 1, to: dayStart) else { return nil }
                candidate = nextDay
                continue
            }

            if let blocker = sortedBlocks.first(where: { candidate < $0.end && candidateEnd > $0.start }) {
                candidate = alignUpTo15Minutes(blocker.end, calendar: calendar)
                continue
            }

            return (candidate, candidateEnd)
        }
        return nil
    }

    /// Computes merged open focus windows (>= `minGapMinutes`) within working hours on a single day.
    public static func freeGaps(
        on day: Date,
        busyBlocks: [BusyBlock],
        workStartHour: Int = 8,
        workEndHour: Int = 20,
        minGapMinutes: Int = 30,
        calendar: Calendar = .current
    ) -> [FreeFocusGap] {
        guard let windowStart = calendar.date(bySettingHour: workStartHour, minute: 0, second: 0, of: day),
              let windowEnd = calendar.date(bySettingHour: workEndHour, minute: 0, second: 0, of: day),
              windowEnd > windowStart else {
            return []
        }

        // Clamp blocks to working window and merge overlapping intervals.
        let clipped = busyBlocks
            .compactMap { block -> (Date, Date)? in
                let s = max(block.start, windowStart)
                let e = min(block.end, windowEnd)
                return e > s ? (s, e) : nil
            }
            .sorted { $0.0 < $1.0 }

        var merged: [(Date, Date)] = []
        for interval in clipped {
            if let last = merged.last, interval.0 <= last.1 {
                merged[merged.count - 1] = (last.0, max(last.1, interval.1))
            } else {
                merged.append(interval)
            }
        }

        let minSeconds = TimeInterval(max(15, minGapMinutes) * 60)
        var gaps: [FreeFocusGap] = []
        var cursor = windowStart

        func appendGap(from s: Date, to e: Date) {
            let secs = e.timeIntervalSince(s)
            guard secs >= minSeconds else { return }
            let mins = Int((secs / 60).rounded())
            let durStr = mins >= 60
                ? (mins % 60 == 0 ? "\(mins / 60)h" : "\(mins / 60)h \(mins % 60)m")
                : "\(mins)m"
            let startLabel = FormatCache.shared.formatTime(s, calendar: calendar)
            let endLabel = FormatCache.shared.formatTime(e, calendar: calendar)
            let label = "\(durStr) open · \(startLabel) – \(endLabel)"
            gaps.append(FreeFocusGap(start: s, end: e, durationMinutes: mins, label: label))
        }

        for (s, e) in merged {
            if s > cursor {
                appendGap(from: cursor, to: s)
            }
            cursor = max(cursor, e)
        }
        if cursor < windowEnd {
            appendGap(from: cursor, to: windowEnd)
        }
        return gaps
    }

    /// Groups calendar ActionItems into chronological day sections ("Today", "Tomorrow", weekday) with focus gaps.
    public static func groupAgendaByDay(
        events: [ActionItem],
        referenceDate: Date = Date(),
        workStartHour: Int = 8,
        workEndHour: Int = 20,
        minGapMinutes: Int = 45,
        calendar: Calendar = .current
    ) -> [AgendaDaySection] {
        let todayStart = calendar.startOfDay(for: referenceDate)
        let tomorrowStart = calendar.date(byAdding: .day, value: 1, to: todayStart) ?? todayStart

        var grouped: [String: (day: Date?, items: [ActionItem])] = [:]
        for item in events {
            if let startStr = item.start, let date = DateFormatting.parseISO(startStr) {
                let day = calendar.startOfDay(for: date)
                let comps = calendar.dateComponents([.year, .month, .day], from: day)
                let key = String(format: "%04d-%02d-%02d", comps.year ?? 0, comps.month ?? 0, comps.day ?? 0)
                var bucket = grouped[key] ?? (day, [])
                bucket.items.append(item)
                grouped[key] = bucket
            } else {
                var bucket = grouped["unscheduled"] ?? (nil, [])
                bucket.items.append(item)
                grouped["unscheduled"] = bucket
            }
        }

        return grouped.keys.sorted().map { key in
            let entry = grouped[key]!
            let sortedItems = entry.items.sorted { ($0.start ?? "9999") < ($1.start ?? "9999") }
            guard let day = entry.day else {
                return AgendaDaySection(id: key, title: "Unscheduled", events: sortedItems, freeGaps: [])
            }
            let title: String
            if calendar.isDate(day, inSameDayAs: todayStart) {
                title = "Today"
            } else if calendar.isDate(day, inSameDayAs: tomorrowStart) {
                title = "Tomorrow"
            } else {
                title = FormatCache.shared.formatHeader(day, calendar: calendar)
            }
            let dayBlocks = busyBlocks(from: sortedItems)
            let gaps = dayBlocks.isEmpty ? [] : freeGaps(
                on: day,
                busyBlocks: dayBlocks,
                workStartHour: workStartHour,
                workEndHour: workEndHour,
                minGapMinutes: minGapMinutes,
                calendar: calendar
            )
            return AgendaDaySection(id: key, title: title, events: sortedItems, freeGaps: gaps)
        }
    }

    private static func alignUpTo15Minutes(_ date: Date, calendar: Calendar) -> Date {
        // Setting seconds to zero can advance to the next minute before rounding.
        guard let minuteStart = calendar.dateInterval(of: .minute, for: date)?.start else { return date }
        let remainder = calendar.component(.minute, from: minuteStart) % 15
        if remainder == 0 && date == minuteStart { return date }
        return calendar.date(byAdding: .minute, value: 15 - remainder, to: minuteStart) ?? date
    }
}
