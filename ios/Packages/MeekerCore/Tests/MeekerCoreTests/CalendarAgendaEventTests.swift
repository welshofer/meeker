import Foundation
import Testing
@testable import MeekerCore

struct CalendarAgendaEventTests {
    @Test("Paging finds occurrences on either side of the selected day and respects the exclusive end")
    func pageDays() throws {
        let calendar = Calendar.current
        let start = try #require(DateFormatting.parseISO("2026-12-18"))
        let day = try #require(calendar.dateInterval(of: .day, for: start))
        let tomorrow = try #require(calendar.dateInterval(of: .day, for: day.end))
        let overnight = CalendarAgendaEvent(
            eventIdentifier: "trip", title: "Trip", start: start.addingTimeInterval(-3600),
            end: start.addingTimeInterval(3600)
        )
        let holiday = CalendarAgendaEvent(
            eventIdentifier: "holiday", title: "Holiday", start: start, end: tomorrow.end, allDay: true
        )
        let midnight = CalendarAgendaEvent(
            eventIdentifier: "deadline", title: "Deadline", start: day.end, end: day.end
        )
        let past = CalendarAgendaEvent(
            eventIdentifier: "past", title: "Yesterday", start: start.addingTimeInterval(-600), end: start
        )
        let native = [midnight, holiday, past, overnight]
        #expect(CalendarAgendaEvent.merge(actions: [], native: native, in: day) == [overnight, holiday])
        #expect(CalendarAgendaEvent.merge(actions: [], native: native, in: tomorrow) == [holiday, midnight])
        #expect(!holiday.isBusy)
        #expect(!midnight.isBusy)
        #expect(overnight.isBusy)
        #expect(!holiday.overlaps(DateInterval(start: tomorrow.end, duration: 3600)))
    }

    @Test("An exact link preserves Meeker editing and calendar display data without merging unrelated titles")
    func linkedOccurrence() throws {
        let start = try #require(DateFormatting.parseISO("2026-12-18T09:00:00"))
        let item = ActionItem(
            kind: .calendarEvent, title: "Check in", status: .scheduled,
            start: DateFormatting.isoString(start), appleEventId: "linked", tags: ["work"]
        )
        let device = CalendarAgendaEvent(
            eventIdentifier: "linked", title: item.title, start: start, end: start.addingTimeInterval(1800),
            calendarName: "Team", colorHex: "#123456", location: "Lounge", notes: "Only on device", isBusy: false
        )
        let other = CalendarAgendaEvent(
            eventIdentifier: "other", title: item.title, start: start, end: start.addingTimeInterval(1800),
            calendarName: "Family", notes: "Café"
        )
        let rows = CalendarAgendaEvent.merge(actions: [item], native: [device, other, device])
        #expect(rows.count == 2)
        let linked = try #require(rows.first { !$0.isNative })
        #expect(linked.item == item)
        #expect(linked.colorHex == "#123456")
        #expect(!linked.isBusy)
        #expect(linked.matches("LOUNGE #work team"))
        #expect(!linked.matches("Family"))
        #expect(CalendarAgendaEvent.merge(actions: [item], native: [device, other], query: "Family café") == [other])
    }

    @Test("A detached instance matches the original date without hiding the rest of the series")
    func recurring() throws {
        let start = try #require(DateFormatting.parseISO("2026-12-18T09:00:00"))
        let next = try #require(DateFormatting.parseISO("2026-12-19T09:00:00"))
        let item = ActionItem(
            kind: .calendarEvent, title: "Review", status: .scheduled,
            start: DateFormatting.isoString(start), appleEventId: "series"
        )
        let moved = CalendarAgendaEvent(
            eventIdentifier: "series", title: item.title, start: start.addingTimeInterval(3600),
            end: start.addingTimeInterval(5400), occurrenceDate: start
        )
        let nextOccurrence = CalendarAgendaEvent(
            eventIdentifier: "series", title: item.title, start: next,
            end: next.addingTimeInterval(1800), occurrenceDate: next
        )
        let rows = CalendarAgendaEvent.merge(actions: [item], native: [nextOccurrence, moved])
        #expect(rows.map(\.id) == [item.id, nextOccurrence.id])
        #expect(rows.first?.start == moved.start)
        let nextDay = try #require(Calendar.current.dateInterval(of: .day, for: next))
        #expect(CalendarAgendaEvent.merge(actions: [item], native: [nextOccurrence], in: nextDay) == [nextOccurrence])
    }

    @Test("Meeker-only fallback excludes proposals, keeps unscheduled items in All and respects the local DST day")
    func meekerOnly() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let event = ActionItem(
            kind: .calendarEvent, title: "Day off", status: .scheduled, start: "2026-03-08T08:00:00Z", allDay: true
        )
        let unscheduled = ActionItem(kind: .calendarEvent, title: "Missing date", status: .scheduled)
        let pending = ActionItem(kind: .calendarEvent, title: "Not approved", start: event.start)
        let task = ActionItem(kind: .task, title: "Reminder", status: .created)
        let actions = [unscheduled, pending, task, event]
        let rows = CalendarAgendaEvent.merge(actions: actions, native: [], calendar: calendar)
        #expect(rows.map(\.item) == [event, unscheduled])
        let first = try #require(rows.first)
        let start = try #require(first.start)
        let end = try #require(first.end)
        #expect(end.timeIntervalSince(start) == 23 * 3600)
        let day = DateInterval(start: start, end: end)
        #expect(CalendarAgendaEvent.merge(actions: actions, native: [], in: day, calendar: calendar) == [first])
    }
}
