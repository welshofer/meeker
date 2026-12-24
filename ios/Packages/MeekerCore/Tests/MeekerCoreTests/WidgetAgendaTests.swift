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

    @Test func smartStackRelevanceOrdersEventsAndTasksAndHonorsCalendarMask() throws {
        let day = Calendar.current.startOfDay(for: Date())
        let now = day.addingTimeInterval(10 * 3600) // 10:00 AM local
        let yesterday = try #require(Calendar.current.date(byAdding: .day, value: -1, to: day))
        let tomorrow = try #require(Calendar.current.date(byAdding: .day, value: 1, to: day))

        // Negative control 1: empty agenda -> .none
        #expect(WidgetAgenda(.init()).smartStackRelevance(at: now) == .none)

        // Negative control 2: far-future event (>60m away) and tomorrow's all-day event -> .none
        let farAgenda = WidgetAgenda(.init(actionItems: [
            ActionItem(id: "far", kind: .calendarEvent, title: "Afternoon Sync", status: .scheduled,
                       start: DateFormatting.isoString(now.addingTimeInterval(7200)),
                       end: DateFormatting.isoString(now.addingTimeInterval(9000))),
            ActionItem(id: "tmrw_allday", kind: .calendarEvent, title: "Offsite", status: .scheduled,
                       start: DateFormatting.ymdString(tomorrow), allDay: true),
        ]))
        #expect(farAgenda.smartStackRelevance(at: now) == .none)

        // Today all-day (25) < open task (35) < urgent/pinned (55) < upcoming <=60m (65) < overdue (75) < imminent <=20m (90) < active (95)
        let allDayToday = ActionItem(id: "ad", kind: .calendarEvent, title: "Launch Day", status: .scheduled,
                                     start: DateFormatting.ymdString(now), allDay: true)
        let openTask = ActionItem(id: "t1", kind: .task, title: "Review notes", status: .created)
        let pinnedTask = ActionItem(id: "t2", kind: .task, title: "Ship release", status: .created, pinned: true)
        let overdueTask = ActionItem(id: "t3", kind: .task, title: "Pay invoice", status: .created,
                                     dueDate: DateFormatting.ymdString(yesterday))
        let upcomingEvent = ActionItem(id: "e45", kind: .calendarEvent, title: "1:1", status: .scheduled,
                                       start: DateFormatting.isoString(now.addingTimeInterval(2700)),
                                       end: DateFormatting.isoString(now.addingTimeInterval(4500)))
        let imminentEvent = ActionItem(id: "e10", kind: .calendarEvent, title: "Standup", status: .scheduled,
                                       start: DateFormatting.isoString(now.addingTimeInterval(600)),
                                       end: DateFormatting.isoString(now.addingTimeInterval(1800)))
        let activeEvent = ActionItem(id: "eNow", kind: .calendarEvent, title: "Design Critique", status: .scheduled,
                                     start: DateFormatting.isoString(now.addingTimeInterval(-300)),
                                     end: DateFormatting.isoString(now.addingTimeInterval(1500)))

        let rAllDay = WidgetAgenda(.init(actionItems: [allDayToday])).smartStackRelevance(at: now)
        let rOpen = WidgetAgenda(.init(actionItems: [allDayToday, openTask])).smartStackRelevance(at: now)
        let rPinned = WidgetAgenda(.init(actionItems: [openTask, pinnedTask])).smartStackRelevance(at: now)
        let rUpcoming = WidgetAgenda(.init(actionItems: [pinnedTask, upcomingEvent])).smartStackRelevance(at: now)
        let rOverdue = WidgetAgenda(.init(actionItems: [upcomingEvent, overdueTask])).smartStackRelevance(at: now)
        let rImminent = WidgetAgenda(.init(actionItems: [overdueTask, imminentEvent])).smartStackRelevance(at: now)
        let rActive = WidgetAgenda(.init(actionItems: [imminentEvent, activeEvent])).smartStackRelevance(at: now)

        #expect(rAllDay.score == 25)
        #expect(rOpen.score == 35)
        #expect(rPinned.score == 55)
        #expect(rUpcoming.score == 65)
        #expect(rOverdue.score == 75)
        #expect(rImminent.score == 90 && rImminent.duration == 1800)
        #expect(rActive.score == 95 && rActive.duration == 1500)

        // Negative control 3: includeCalendar: false masks active calendar event completely.
        #expect(WidgetAgenda(.init(actionItems: [activeEvent])).smartStackRelevance(at: now, includeCalendar: false) == .none)
        #expect(WidgetAgenda(.init(actionItems: [activeEvent, overdueTask])).smartStackRelevance(at: now, includeCalendar: false).score == 75)
    }

    @Test func taskAccessibilitySummaryFormatsSemanticVoiceOverLabelsAndOmitsDefaultNoise() throws {
        let now = try #require(DateFormatting.parseISO("2026-12-24T12:00:00Z"))
        let urgentPinned = ActionItem(
            id: "t_urg",
            kind: .task,
            title: "Submit quarterly tax",
            status: .created,
            dueDate: "2026-12-23",
            pinned: true,
            priority: .urgent,
            tags: ["finance"],
            recurrence: .monthly
        )
        let highWithList = ActionItem(
            id: "t_high",
            kind: .task,
            title: "Book flights",
            status: .created,
            dueDate: "2026-12-24",
            suggestedReminderListName: "Travel",
            priority: .high
        )
        let normalPlain = ActionItem(
            id: "t_norm",
            kind: .task,
            title: "Water plants",
            status: .created,
            priority: .normal
        )
        let lowBlankMeta = ActionItem(
            id: "t_low",
            kind: .task,
            title: "Organize cables",
            status: .created,
            suggestedReminderListName: "   \n ",
            priority: .low,
            tags: ["  \t "]
        )

        let agenda = WidgetAgenda(.init(actionItems: [urgentPinned, highWithList, normalPlain, lowBlankMeta], widgetFilter: .all))
        let tasks = agenda.visibleAgendaTasks(at: now)
        let urgTask = try #require(tasks.first { $0.id == "t_urg" })
        let highTask = try #require(tasks.first { $0.id == "t_high" })
        let normTask = try #require(tasks.first { $0.id == "t_norm" })
        let lowTask = try #require(tasks.first { $0.id == "t_low" })

        let overdueDue = WidgetTiming.Deadline(text: "Yesterday", overdue: true)
        #expect(
            urgTask.accessibilitySummary(due: overdueDue, includeMetadata: true)
            == "Urgent priority, Pinned, Submit quarterly tax, Overdue, Yesterday, Repeating, Tagged finance"
        )
        #expect(
            urgTask.accessibilitySummary(due: overdueDue, includeMetadata: false)
            == "Urgent priority, Pinned, Submit quarterly tax, Overdue, Yesterday"
        )

        let todayDue = WidgetTiming.Deadline(text: "Today", overdue: false)
        #expect(
            highTask.accessibilitySummary(due: todayDue, includeMetadata: true)
            == "High priority, Book flights, Due Today, List Travel"
        )

        // Negative controls: normal/low priority, unpinned, non-repeating, and blank tag/list/due produce clean title-only summary.
        #expect(normTask.accessibilitySummary(due: nil, includeMetadata: true) == "Water plants")
        #expect(!normTask.accessibilitySummary(due: nil, includeMetadata: true).contains("priority"))
        #expect(!normTask.accessibilitySummary(due: nil, includeMetadata: true).contains("Pinned"))
        #expect(!normTask.accessibilitySummary(due: nil, includeMetadata: true).contains("Repeating"))

        let blankDue = WidgetTiming.Deadline(text: "   \n", overdue: true)
        let lowSummary = lowTask.accessibilitySummary(due: blankDue, includeMetadata: true)
        #expect(lowSummary == "Organize cables")
        #expect(!lowSummary.contains("priority"))
        #expect(!lowSummary.contains("Overdue"))
        #expect(!lowSummary.contains("Tagged"))
        #expect(!lowSummary.contains("List"))
    }

    @Test func quickCaptureWidgetSnapshotCountsOnlyActionablePendingSuggestions() {
        var activeResearch = ActionItem(
            id: "s2",
            kind: .searchQuery,
            title: "Active background research",
            status: .pending
        )
        activeResearch.whitePaperStatus = .researching
        var state = SharedStore.PersistedState(
            actionItems: [
                ActionItem(id: "s1", kind: .task, title: "Pending suggestion", status: .pending),
                activeResearch,
                ActionItem(id: "s3", kind: .task, title: "Already created", status: .created),
                ActionItem(id: "s4", kind: .task, title: "Dismissed", status: .dismissed),
            ]
        )
        state.preferences.autonomyMode = .auto

        let snap = QuickCaptureWidgetSnapshot(state: state)
        #expect(snap.autonomyMode == .auto)
        #expect(snap.suggestionCount == 1)
        #expect(snap.suggestionCount == WidgetAgenda(state).suggestionCount)

        // Negative control: negative direct count clamps cleanly to zero.
        #expect(QuickCaptureWidgetSnapshot(autonomyMode: .manual, suggestionCount: -3).suggestionCount == 0)
    }
}
