import Foundation
import Testing
@testable import MeekerCore

struct DayPlanTests {
    @Test func timelineClipsOvernightAndSeparatesOverlaps() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let day = try #require(calendar.date(from: DateComponents(year: 2026, month: 3, day: 8)))
        func event(_ title: String, _ start: Int, _ end: Int, allDay: Bool = false, busy: Bool = true) -> CalendarAgendaEvent {
            CalendarAgendaEvent(eventIdentifier: title, title: title,
                start: day.addingTimeInterval(Double(start * 3600)),
                end: day.addingTimeInterval(Double(end * 3600)), allDay: allDay, isBusy: busy)
        }
        let events = [
            event("Yesterday", -8, 0), event("Train", -1, 1), event("Birthday", 0, 23, allDay: true),
            event("Meeting", 8, 10), event("Overlapping call", 9, 10), event("Lunch", 10, 11),
            event("Free", 11, 12, busy: false), event("Trip", 18, 25), event("Tomorrow", 23, 24)
        ]
        let plan = DaySchedule(day: day, events: events, calendar: calendar)
        #expect(plan.interval.duration == 23 * 3600)
        #expect(plan.events.map(\.item.title) == ["Birthday", "Train", "Meeting", "Overlapping call", "Lunch", "Free", "Trip"])
        #expect(plan.segments.map(\.lane) == [0, 0, 1, 0, 0, 0])
        #expect(plan.segments.first?.start == 0)
        #expect(plan.segments.last?.end == 1)
        #expect(plan.gaps(after: day).map(\.durationMinutes) == [60, 420])
        #expect(plan.gaps(after: day.addingTimeInterval(12 * 3600)).map(\.durationMinutes) == [359])
        #expect(plan.gaps(after: plan.interval.end).isEmpty)
    }

    @Test func sharedReminderListUsesLinkedDeadlineAndKeepsUnrelatedSameTitle() throws {
        var linked = ActionItem(kind: .task, title: "Send brief", status: .created, dueDate: "2026-12-14")
        linked.appleEventId = "linked"
        let actions = [
            linked, ActionItem(kind: .task, title: "Later", status: .created),
            ActionItem(kind: .task, title: "Suggestion", status: .pending),
            ActionItem(kind: .task, title: "Done", status: .completed, dueDate: "2026-12-15")
        ]
        let apple = [
            AppleReminderItem(id: "linked", title: "Send brief", listId: "work", listName: "Studio", dueDate: "2026-12-16"),
            AppleReminderItem(id: "other", title: "Send brief", listId: "personal", listName: "Personal", dueDate: "2026-12-15", dueTime: "15:30"),
            AppleReminderItem(id: "earlier", title: "Call", listId: "work", listName: "Studio", dueDate: "2026-12-12")
        ]
        let rows = PlanReminder.open(actions: actions, apple: apple)
        #expect(rows.count == 4)
        let today = PlanReminder.sorted(rows.filter { $0.isDue(on: "2026-12-15", includingOverdue: true) }, by: .dueDate)
        #expect(today.map(\.title) == ["Call", "Send brief"])
        #expect(today.last?.date == DateFormatting.parseISO("2026-12-15T15:30:00"))
        #expect(rows.filter { $0.matches("studio brief", tag: nil) }.map(\.id) == ["meeker:\(linked.id)"])
        #expect(rows.filter { $0.isDue(on: "2026-12-16", includingOverdue: false) }.map(\.listID) == ["work"])
        #expect(rows.filter { $0.isDue(on: "2026-12-17", includingOverdue: false) }.isEmpty)
    }

    @Test func scopeCountsMatchIndividualPredicatesAndHandleEmptyNegativeControls() {
        // Negative controls: empty input returns all zeroes and unknown list IDs return 0.
        let emptyCounts = PlanReminder.scopeCounts(in: [], today: "2026-12-24")
        #expect(emptyCounts == PlanReminderScopeCounts(today: 0, open: 0, overdue: 0, priority: 0, byListID: [:]))
        #expect(emptyCounts.count(forListID: "missing") == 0)

        let actions = [
            ActionItem(kind: .task, title: "Overdue Urgent", status: .created, dueDate: "2026-12-20", priority: .urgent),
            ActionItem(kind: .task, title: "Due Today Normal", status: .created, dueDate: "2026-12-24", priority: .normal),
            ActionItem(kind: .task, title: "Future High", status: .created, dueDate: "2026-12-30", priority: .high),
            ActionItem(kind: .task, title: "Unscheduled", status: .created, priority: .low),
        ]
        let apple = [
            AppleReminderItem(id: "r1", title: "Buy milk", listId: "groceries", listName: "Groceries", dueDate: "2026-12-24", priority: .normal),
            AppleReminderItem(id: "r2", title: "Call dentist", listId: "personal", listName: "Personal", dueDate: "2026-12-22", priority: .high),
        ]
        let rows = PlanReminder.open(actions: actions, apple: apple)
        let today = "2026-12-24"
        let counts = PlanReminder.scopeCounts(in: rows, today: today)

        #expect(counts.open == rows.count)
        #expect(counts.today == rows.count { $0.isDue(on: today, includingOverdue: true) })
        #expect(counts.overdue == rows.count { $0.isOverdue(on: today) })
        #expect(counts.priority == rows.count { $0.priority >= .high })
        #expect(counts.count(forListID: "groceries") == 1)
        #expect(counts.count(forListID: "personal") == 1)
        #expect(counts.count(forListID: "nonexistent") == 0)
    }

    @Test func dailyBriefingSpokenScriptAndEstimatedListeningMinutesClampAndCapCorrectly() {
        // Negative controls: minimal/blank brief and non-positive wordsPerMinute clamp safely to >= 1 min.
        let minimal = DailyBriefing(greeting: "", headline: "", focusBullets: [], conflicts: [])
        #expect(minimal.estimatedListeningMinutes() == 1)
        #expect(minimal.estimatedListeningMinutes(wordsPerMinute: 0) == 1)
        #expect(minimal.estimatedListeningMinutes(wordsPerMinute: -50) == 1)

        // Caps spoken script at 4 focus bullets and 2 conflicts, matching playback script contract.
        let longBullet = Array(repeating: "milestone", count: 60).joined(separator: " ")
        let briefing = DailyBriefing(
            greeting: "Good morning",
            headline: "3 events left today",
            focusBullets: [longBullet, longBullet, longBullet, longBullet, "Fifth bullet ignored"],
            conflicts: [
                BriefingConflict(proposedTitle: "Design", conflictingTitle: "Sync", window: "10:00–11:00"),
                BriefingConflict(proposedTitle: "Lunch", conflictingTitle: "Demo", window: "12:00–13:00"),
                BriefingConflict(proposedTitle: "Third", conflictingTitle: "Ignored", window: "14:00–15:00"),
            ]
        )
        let script = briefing.spokenScript()
        #expect(script.contains("Good morning."))
        #expect(script.contains("Here are your key focus points:"))
        #expect(!script.contains("Fifth bullet ignored"))
        #expect(script.contains("Heads up: Design overlaps with Sync."))
        #expect(script.contains("Heads up: Lunch overlaps with Demo."))
        #expect(!script.contains("Third"))
        #expect(briefing.estimatedListeningMinutes(wordsPerMinute: 145) == 2)
    }
}
