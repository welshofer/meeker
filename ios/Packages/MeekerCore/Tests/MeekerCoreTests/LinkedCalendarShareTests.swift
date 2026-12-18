import Foundation
import Testing
@testable import MeekerCore

struct LinkedCalendarShareTests {
    @Test(arguments: [true, false])
    func movedOccurrenceKeepsOnlyMeekerContent(allDay: Bool) throws {
        let start = try #require(DateFormatting.parseISO(allDay ? "2026-12-21" : "2026-12-21T11:00:00Z"))
        let end = allDay ? try #require(Calendar.current.date(byAdding: .day, value: 2, to: start))
                         : start.addingTimeInterval(3600)
        let saved = ActionItem(id: "work", kind: .calendarEvent, title: "Review", notes: "Shared notes",
                               status: .scheduled, start: "2026-12-14T09:00:00Z", allDay: !allDay, appleEventId: "privateID")
        let linked = CalendarAgendaEvent(eventIdentifier: "privateID", title: "Private title", start: start, end: end,
                                         allDay: allDay, location: "Private venue", notes: "Private note")
        let other = CalendarAgendaEvent(eventIdentifier: "other", title: "Private meeting", start: start, end: end)
        let rows = CalendarAgendaEvent.merge(actions: [saved], native: [linked, other])
        let row = try #require(rows.first { !$0.isNative })
        #expect(row.item == saved)
        #expect(row.matches(DateFormatting.ymdString(start)))
        #expect(!row.matches("2026-12-14"))
        let items = rows.compactMap(\.calendarFileItem)
        #expect(items.count == 1)
        #expect(CalendarAgendaEvent(item: saved).calendarFileItem == saved)
        #expect(other.calendarFileItem == nil)
        #expect(row.calendarFileItem == items.first)
        let file = ICSExporter.exportCalendar(events: items)
        #expect(file.contains("UID:work@meeker.app"))
        #expect(file.contains("SUMMARY:Review"))
        #expect(file.contains("DESCRIPTION:Shared notes"))
        #expect(!file.localizedCaseInsensitiveContains("private"))
        #expect(file.contains(allDay ? "DTSTART;VALUE=DATE:20261221" : "DTSTART:20261221T110000Z"))
        #expect(file.contains(allDay ? "DTEND;VALUE=DATE:20261223" : "DTEND:20261221T120000Z"))
        #expect(row.item == saved)
    }
}
