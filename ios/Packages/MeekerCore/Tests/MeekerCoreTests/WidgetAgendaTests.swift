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
        let dates = agenda.timeline(from: now, through: now.addingTimeInterval(900)).dates
        #expect(dates.map { $0.timeIntervalSince(now) } == [0, 300, 600, 720])
        #expect(dates.map { agenda.snapshot(at: $0).nextEvent?.id } == ["now", "soon", "later", nil])
        #expect(agenda.visibleTasks(at: now).map(\.title) == ["Real"])
        #expect(agenda.snapshot(at: now).pendingApprovalsCount == 0)
    }

    @Test func ongoingEventsMatchTodayWhenTheEndIsMissingOrInvalid() throws {
        let start = try #require(DateFormatting.parseISO("2026-05-11T10:00:00"))
        let during = start.addingTimeInterval(15 * 60)
        let end = start.addingTimeInterval(30 * 60)
        let next = ActionItem(id: "next", kind: .calendarEvent, title: "Review", status: .scheduled,
                              start: DateFormatting.isoString(end))
        for rawEnd in [nil, "invalid", DateFormatting.isoString(start), DateFormatting.isoString(start.addingTimeInterval(-60))] {
            let item = ActionItem(id: "first", kind: .calendarEvent, title: "Workshop", status: .scheduled,
                                  start: DateFormatting.isoString(start), end: rawEnd)
            let agenda = WidgetAgenda(.init(actionItems: [item, next]))
            let active = try #require(agenda.schedule(at: during).first)
            #expect(active.id == item.id)
            #expect(active.end == CalendarAgendaEvent(item: item).end)
            #expect(WidgetTiming.schedule(active, at: during) == "Now")
            #expect(agenda.snapshot(at: during).nextEvent?.id == item.id)
            #expect(agenda.schedule(at: end).map(\.id) == [next.id])
            #expect(agenda.snapshot(at: end).nextEvent?.id == next.id)
            #expect(agenda.timeline(from: start, through: end).dates == [start, end])
        }
    }

    @Test func shortExplicitEventsStillEndOnTime() throws {
        let start = try #require(DateFormatting.parseISO("2026-05-11T10:00:00"))
        let end = start.addingTimeInterval(60)
        let item = ActionItem(kind: .calendarEvent, title: "Quick call", status: .scheduled,
                              start: DateFormatting.isoString(start), end: DateFormatting.isoString(end))
        let agenda = WidgetAgenda(.init(actionItems: [item]))
        #expect(agenda.schedule(at: start).first?.end == end)
        #expect(agenda.schedule(at: end).isEmpty)
    }

    @Test func midnightReplacesAllDayEventWithNewTasks() throws {
        let midnight = Calendar.current.startOfDay(for: Date())
        let now = midnight.addingTimeInterval(-60)
        let agenda = WidgetAgenda(.init(actionItems: [
            ActionItem(kind: .calendarEvent, title: "Trip", status: .scheduled,
                       start: DateFormatting.ymdString(now), allDay: true),
            ActionItem(kind: .task, title: "Pack", status: .created, dueDate: DateFormatting.ymdString(midnight))
        ]))
        #expect(agenda.timeline(from: now, through: midnight).dates == [now, midnight])
        #expect(agenda.schedule(at: now).count == 1)
        #expect(agenda.schedule(at: midnight).isEmpty)
        #expect(agenda.visibleTasks(at: now).isEmpty)
        #expect(agenda.visibleTasks(at: midnight).count == 1)
    }

    @Test func taskMembershipUsesLocalDaysAndKeepsPins() throws {
        let day = Calendar.current.startOfDay(for: Date())
        let noon = day.addingTimeInterval(12 * 3600)
        let tomorrow = try #require(Calendar.current.date(byAdding: .day, value: 1, to: day))
        func task(_ id: String, _ due: String?) -> ActionItem {
            ActionItem(id: id, kind: .task, title: id, status: .created, dueDate: due)
        }
        var pin = task("pinned", nil)
        pin.pinned = true
        var state = SharedStore.PersistedState(actionItems: [
            task("utc", DateFormatting.isoString(day.addingTimeInterval(22 * 3600))),
            task("local", DateFormatting.localISOString(noon)),
            task("old", DateFormatting.isoString(day.addingTimeInterval(-3600))),
            task("future", DateFormatting.ymdString(tomorrow)),
            pin
        ])
        let today = WidgetAgenda(state)
        #expect(today.visibleTasks(at: noon).map(\.id) == ["pinned", "old", "local", "utc"])
        #expect(today.snapshot(at: noon).overdueTasksCount == 1)
        state.widgetFilter = .all
        #expect(WidgetAgenda(state).visibleTasks(at: noon).count == 5)
    }

    @Test func denseTimelineIsBoundedAndEndsWithCurrentState() {
        let now = Calendar.current.startOfDay(for: Date()).addingTimeInterval(3600)
        let events = (1...27).map { index in
            ActionItem(kind: .calendarEvent, title: "Item \(index)", status: .scheduled,
                       start: DateFormatting.isoString(now.addingTimeInterval(Double(30 * index))),
                       end: DateFormatting.isoString(now.addingTimeInterval(Double(30 * index + 25))))
        }
        let agenda = WidgetAgenda(.init(actionItems: events))
        let horizon = now.addingTimeInterval(900)
        let first = agenda.timeline(from: now, through: horizon)
        #expect(first.dates.count == 48)
        #expect(first.dates.first == now)
        #expect(first.dates.last == first.refresh)
        #expect(first.refresh < horizon)
        let next = agenda.timeline(from: first.refresh, through: horizon)
        #expect(next.dates.first == first.refresh)
        #expect(next.refresh == horizon)
        let dates = first.dates.dropLast() + next.dates
        #expect(dates.count == 55)
        #expect(Array(dates) == Set(dates).sorted())
        #expect(agenda.schedule(at: dates.last ?? now).isEmpty)
    }

    @Test func busyEveningPreservesMidnightAndIntermediateEnds() {
        let midnight = Calendar.current.startOfDay(for: Date())
        let now = midnight.addingTimeInterval(-360)
        let events = [10, 40, 70, 100, 130, 160, 420].map { offset in
            ActionItem(kind: .calendarEvent, title: "Event \(offset)", status: .scheduled,
                       start: DateFormatting.isoString(now.addingTimeInterval(Double(offset))),
                       end: DateFormatting.isoString(now.addingTimeInterval(Double(offset + 20))))
        }
        let task = ActionItem(kind: .task, title: "Pack", status: .created, dueDate: DateFormatting.ymdString(midnight))
        let agenda = WidgetAgenda(.init(actionItems: events + [task]))
        let dates = agenda.timeline(from: now, through: now.addingTimeInterval(900)).dates
        let sixthEnd = now.addingTimeInterval(180)
        #expect(dates.contains(sixthEnd))
        #expect(agenda.schedule(at: sixthEnd).first?.item.title == "Event 420")
        #expect(dates.contains(midnight))
        #expect(agenda.visibleTasks(at: midnight).first?.id == task.id)
    }

    @Test func lockScreenPrimaryItemTracksActiveEventAndFallsBackToTopTask() {
        let now = Date()
        let event = ActionItem(
            id: "evt_soon",
            kind: .calendarEvent,
            title: "Design Review",
            status: .scheduled,
            start: DateFormatting.isoString(now.addingTimeInterval(600)),
            end: DateFormatting.isoString(now.addingTimeInterval(1800))
        )
        let task = ActionItem(id: "tsk_top", kind: .task, title: "Send notes", status: .created)
        let agenda = WidgetAgenda(.init(actionItems: [event, task]))

        #expect(agenda.primaryLockScreenItem(at: now)?.id == "evt_soon")
        #expect(agenda.primaryLockScreenItem(at: now.addingTimeInterval(2400))?.id == "tsk_top")
    }

    @Test func widgetAgendaAppliesActiveAppleFocusFilterToOpenTasks() {
        let now = Date()
        let work = ActionItem(id: "w1", kind: .task, title: "Prep board deck", status: .created, priority: .high, tags: ["work"])
        let personal = ActionItem(id: "p1", kind: .task, title: "Buy apples", status: .created, priority: .normal, tags: ["home"])
        let focus = AppleFocusFilterConfig(tagFilter: "work", highPriorityOnly: true)
        let agenda = WidgetAgenda(.init(actionItems: [work, personal], widgetFilter: .all), focusFilter: focus)

        #expect(agenda.activeFocusBadge == "#work")
        #expect(agenda.visibleTasks(at: now).map(\.id) == ["w1"])
        #expect(WidgetAgenda(.init(actionItems: [work, personal], widgetFilter: .all)).activeFocusBadge == nil)
    }

    @Test func widgetAgendaSupportsEditWidgetPresetsAndCustomTagFiltering() {
        let now = Date()
        let pinned = ActionItem(id: "pin1", kind: .task, title: "Pinned item", status: .created, pinned: true, priority: .normal, tags: ["home"])
        let urgent = ActionItem(id: "urg1", kind: .task, title: "Urgent item", status: .created, pinned: false, priority: .urgent, tags: ["ops"])
        let state = SharedStore.PersistedState(actionItems: [pinned, urgent], widgetFilter: .today)

        let pinnedAgenda = WidgetAgenda(state, preset: .pinnedOnly)
        #expect(pinnedAgenda.activeFocusBadge == "Pinned")
        #expect(pinnedAgenda.visibleTasks(at: now).map(\.id) == ["pin1"])

        let highAgenda = WidgetAgenda(state, preset: .highPriority)
        #expect(highAgenda.activeFocusBadge == "Priority")
        #expect(highAgenda.visibleTasks(at: now).map(\.id) == ["urg1"])

        let taggedAgenda = WidgetAgenda(state, preset: .allOpen, customTag: " #Ops ")
        #expect(taggedAgenda.activeFocusBadge == "#ops")
        #expect(taggedAgenda.visibleTasks(at: now).map(\.id) == ["urg1"])
    }
}
