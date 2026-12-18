import Foundation
import Testing
@testable import MeekerCore

struct LinkedEventDisplayTests {
    @Test(arguments: [true, false])
    func currentCalendarTimingOverridesTheSavedFlag(allDay: Bool) throws {
        let now = try #require(DateFormatting.parseISO("2026-12-18T09:00:00"))
        let day = try #require(Calendar.current.dateInterval(of: .day, for: now))
        let item = ActionItem(
            id: "editable", kind: .calendarEvent, title: "Visit", status: .scheduled,
            start: DateFormatting.isoString(allDay ? now : day.start), allDay: !allDay, appleEventId: "link"
        )
        let linked = CalendarAgendaEvent(
            eventIdentifier: "link", title: "Visit", start: allDay ? day.start : now,
            end: allDay ? day.end : now.addingTimeInterval(3600), allDay: allDay
        )
        let other = CalendarAgendaEvent(
            eventIdentifier: "separate", title: "Coffee", start: day.start, end: day.start.addingTimeInterval(900)
        )
        let events = [linked, other]
        let rows = CalendarAgendaEvent.merge(actions: [item], native: events, in: day)
        let row = try #require(rows.first { $0.id == item.id })
        #expect(row.item == item)
        #expect(row.isBusy == !allDay)
        #expect(row.start == linked.start)
        let plan = DaySchedule(day: now, events: rows)
        #expect(plan.events.first?.id == (allDay ? item.id : other.id))
        #expect(plan.segments.map(\.id) == (allDay ? [other.id] : [other.id, item.id]))

        let question = try #require(CaptureDayQuestion.parse("What’s on my calendar?", referenceDate: now))
        let reply = question.answer(actions: [item], events: events, reminders: [],
                                    calendarAccess: .available, reminderAccess: .disabled)
        #expect(reply.contains("Visit"))
        #expect(reply.contains("All day · Visit") == allDay)
        #expect(!reply.contains("All day · Coffee"))
    }
}
