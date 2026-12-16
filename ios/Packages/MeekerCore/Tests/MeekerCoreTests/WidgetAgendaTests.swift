import Foundation
import Testing
@testable import MeekerCore

struct WidgetAgendaTests {
    @Test func transitionsFollowInstantsAndExcludeSuggestions() throws {
        let now = try #require(DateFormatting.parseISO("2026-01-01T18:00:00Z"))
        func event(_ id: String, _ start: String, _ end: String) -> ActionItem {
            ActionItem(id: id, kind: .calendarEvent, title: id, status: .scheduled, start: start, end: end)
        }
        let agenda = WidgetAgenda(.init(actionItems: [
            event("later", "2026-01-01T10:10:00-08:00", "2026-01-01T18:12:00Z"),
            event("soon", "2026-01-01T18:05:00Z", "2026-01-01T18:10:00Z"),
            event("now", "2026-01-01T17:55:00Z", "2026-01-01T18:05:00Z"),
            ActionItem(kind: .calendarEvent, title: "Pending", start: "2026-01-01T18:02:00Z"),
            ActionItem(kind: .task, title: "Pending"),
            ActionItem(kind: .task, title: "Real", status: .created)
        ]))
        #expect(agenda.schedule(at: now).map(\.id) == ["now", "soon", "later"])
        let dates = agenda.timelineDates(from: now, through: now.addingTimeInterval(900))
        #expect(dates.map { $0.timeIntervalSince(now) } == [0, 300, 600, 720])
        #expect(dates.map { agenda.snapshot(at: $0).nextEvent?.id } == ["now", "soon", "later", nil])
        #expect(agenda.visibleTasks(at: now).map(\.title) == ["Real"])
        #expect(agenda.snapshot(at: now).pendingApprovalsCount == 0)
    }

    @Test func midnightReplacesAllDayEventWithNewTasks() throws {
        let midnight = Calendar.current.startOfDay(for: Date())
        let now = midnight.addingTimeInterval(-60)
        let agenda = WidgetAgenda(.init(actionItems: [
            ActionItem(kind: .calendarEvent, title: "Trip", status: .scheduled,
                       start: DateFormatting.ymdString(now), allDay: true),
            ActionItem(kind: .task, title: "Pack", status: .created, dueDate: DateFormatting.ymdString(midnight))
        ]))
        #expect(agenda.timelineDates(from: now, through: midnight) == [now, midnight])
        #expect(agenda.schedule(at: now).count == 1)
        #expect(agenda.schedule(at: midnight).isEmpty)
        #expect(agenda.visibleTasks(at: now).isEmpty)
        #expect(agenda.visibleTasks(at: midnight).count == 1)
    }
}
