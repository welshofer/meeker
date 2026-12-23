import Foundation

/// A presentation-only occurrence. Device events stay out of the action store and sync pipeline.
public struct CalendarAgendaEvent: Identifiable, Hashable, Sendable {
    public private(set) var item: ActionItem
    public var id: String { item.id }
    public var isNative: Bool { eventIdentifier != nil }
    public var nativeEventIdentifier: String? { eventIdentifier }
    public var nativeOccurrenceDate: Date? { occurrenceDate }
    public let calendarName: String?
    public let colorHex: String?
    public let location: String?
    public let start: Date?
    public let end: Date?
    /// A linked occurrence can change in Calendar independently of the editable action.
    public let isAllDay: Bool
    public let isBusy: Bool

    private var eventIdentifier: String?
    private var linkedOccurrence = false
    private let occurrenceDate: Date?

    public init(item: ActionItem, calendar: Calendar = .current) {
        self.item = item
        isAllDay = item.allDay == true
        calendarName = nil
        colorHex = nil
        location = nil
        occurrenceDate = nil
        start = item.start.flatMap(DateFormatting.parseISO)
        if let start {
            if let explicitEnd = item.end.flatMap(DateFormatting.parseISO), explicitEnd > start {
                end = explicitEnd
            } else if isAllDay {
                end = calendar.dateInterval(of: .day, for: start)?.end
            } else {
                end = start.addingTimeInterval(1800)
            }
        } else {
            end = nil
        }
        isBusy = !isAllDay && start != nil
    }

    /// Keep the original occurrence date for detached instances moved in Apple Calendar.
    public init(
        eventIdentifier: String, title: String, start: Date, end: Date, allDay: Bool = false,
        calendarName: String? = nil, colorHex: String? = nil, location: String? = nil,
        notes: String = "", isBusy: Bool = true, occurrenceDate: Date? = nil
    ) {
        self.eventIdentifier = eventIdentifier
        self.occurrenceDate = occurrenceDate
        self.calendarName = calendarName
        self.colorHex = colorHex
        self.location = location
        self.start = start
        self.end = max(start, end)
        isAllDay = allDay
        self.isBusy = isBusy && !allDay && end > start
        let startISO = DateFormatting.isoString(start)
        item = ActionItem(
            id: "calendar:\(eventIdentifier):\((occurrenceDate ?? start).timeIntervalSinceReferenceDate)",
            kind: .calendarEvent, title: title, notes: notes, status: .scheduled,
            start: allDay ? DateFormatting.ymdString(start) : startISO,
            end: allDay ? DateFormatting.ymdString(end) : DateFormatting.isoString(end),
            allDay: allDay, createdAt: startISO, updatedAt: startISO
        )
    }

    public func overlaps(_ interval: DateInterval) -> Bool {
        guard interval.duration > 0, let start, let end, start < interval.end else { return false }
        // An event ending at midnight belongs to the previous day. An instant at midnight
        // (a calendar entry with no duration) belongs to the new day.
        return end > interval.start || start == interval.start
    }

    /// Share the visible time without changing the editable action or copying device-only text.
    public var calendarFileItem: ActionItem? {
        guard !isNative else { return nil }
        guard linkedOccurrence, let start, let end else { return item }
        var copy = item
        copy.start = isAllDay ? DateFormatting.ymdString(start) : DateFormatting.isoString(start)
        copy.end = isAllDay ? DateFormatting.ymdString(end) : DateFormatting.isoString(end)
        copy.allDay = isAllDay
        return copy
    }

    public func matches(_ query: String) -> Bool {
        let terms = query.split(whereSeparator: \.isWhitespace)
        guard !terms.isEmpty else { return true }
        let tags = (item.tags ?? []).map { "#\($0)" }.joined(separator: " ")
        let from = linkedOccurrence ? start.map(DateFormatting.localISOString) : item.start
        let until = linkedOccurrence ? end.map(DateFormatting.localISOString) : item.end
        let fields = [item.title, item.notes, item.sourceText, tags, calendarName, location, from, until]
        let text = fields.compactMap { $0 }.joined(separator: " ")
        return terms.allSatisfy { text.localizedStandardContains(String($0)) }
    }

    /// Match before applying the day or search filter so linked events retain their Meeker
    /// actions even when the time or calendar changed. Titles are never identifiers.
    public static func merge(
        actions: [ActionItem], native: [CalendarAgendaEvent], in interval: DateInterval? = nil,
        query: String = "", calendar: Calendar = .current
    ) -> [CalendarAgendaEvent] {
        var seen = Set<String>()
        let occurrences = native.filter { $0.isNative && seen.insert($0.id).inserted }
        let byIdentifier = Dictionary(grouping: occurrences, by: \.eventIdentifier)
        var linked = Set<String>()
        var rows: [CalendarAgendaEvent] = []
        for item in actions where item.kind == .calendarEvent && item.status == .scheduled {
            let local = CalendarAgendaEvent(item: item, calendar: calendar)
            guard let identifier = item.appleEventId, !identifier.isEmpty,
                  let candidates = byIdentifier[identifier],
                  var match = candidates.first(where: { occurrence in
                      if candidates.count == 1 && occurrence.occurrenceDate == nil { return true }
                      guard let start = local.start else { return false }
                      return occurrence.occurrenceDate == start || occurrence.start == start
                  }) else {
                rows.append(local)
                continue
            }
            guard linked.insert(match.id).inserted else { continue }
            // Retain the original editable action. Calendar-only details never enter that action.
            match.linkedOccurrence = true
            match.item = item
            match.eventIdentifier = nil
            rows.append(match)
        }
        rows.append(contentsOf: occurrences.filter { !linked.contains($0.id) })
        return rows.filter { row in
            (interval.map(row.overlaps) ?? true) && row.matches(query)
        }.sorted { lhs, rhs in
            if lhs.start != rhs.start { return (lhs.start ?? .distantFuture) < (rhs.start ?? .distantFuture) }
            if lhs.isAllDay != rhs.isAllDay { return lhs.isAllDay }
            if lhs.item.title != rhs.item.title { return lhs.item.title < rhs.item.title }
            return lhs.id < rhs.id
        }
    }
}
