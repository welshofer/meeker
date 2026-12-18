import Foundation
import Testing
@testable import MeekerCore

struct BriefingSelectionTests {
    @Test func currentCommitmentsSurviveTheFiveRowLimit() throws {
        let now = try #require(DateFormatting.parseISO("2026-01-05T09:00:00Z"))
        let suggestions = (0..<6).map {
            ActionItem(kind: .calendarEvent, title: "Suggestion \($0)", status: .pending, start: "2026-01-05T09:02:00Z")
        }
        let expired = ActionItem(kind: .calendarEvent, title: "Ended", status: .scheduled,
                                 start: "2026-01-05T07:00:00Z", end: "2026-01-05T09:00:00Z")
        let live = ActionItem(kind: .calendarEvent, title: "In progress", status: .scheduled,
                              start: "2026-01-05T08:00:00Z", end: "2026-01-05T09:05:00Z")
        let later = ActionItem(kind: .calendarEvent, title: "Later", status: .scheduled, start: "2026-01-05T09:45:00Z")
        let next = ActionItem(kind: .calendarEvent, title: "Next", status: .scheduled, start: "2026-01-05T10:30:00+01:00")
        let proposal = ActionItem(kind: .task, title: "Proposed", status: .pending, dueDate: "2025-01-01")
        let tasks = [proposal, ActionItem(kind: .task, title: "Current", status: .created),
                     ActionItem(kind: .task, title: "Done", status: .completed),
                     ActionItem(kind: .task, title: "Failed", status: .failed)]
        var state = SharedStore.PersistedState(actionItems: suggestions + [later, next, expired, live] + tasks)
        state.dailyBriefing = DailyBriefing(greeting: "Hi", headline: "Up next: Ended",
            focusBullets: ["Schedule: Ended", "Focus: Proposed", "Take a break"], conflicts: [],
            upcomingEvents: [expired], priorityTasks: [proposal], pendingApprovalsCount: 0)
        SharedStore.pruneDailyBriefing(in: &state, referenceDate: now)
        let result = try #require(state.dailyBriefing)
        #expect(result.upcomingEvents.map(\.title) == ["In progress", "Next", "Later"])
        #expect(result.priorityTasks.map(\.title) == ["Current"])
        #expect(result.pendingApprovalsCount == 7)
        #expect(!result.headline.contains("Ended"))
        #expect(!result.headline.contains("overdue"))
        #expect(result.focusBullets == ["Take a break"])
    }

    @Test func aPreviouslyLiveAppointmentDropsOutAtItsEnd() throws {
        let now = try #require(DateFormatting.parseISO("2026-01-05T09:00:00Z"))
        let item = ActionItem(kind: .calendarEvent, title: "AI", status: .scheduled, start: "2026-01-05T08:30:00Z")
        let next = ActionItem(kind: .calendarEvent, title: "Review", status: .scheduled, start: "2026-01-05T09:30:00Z")
        let items = [next, item, ActionItem(kind: .calendarEvent, title: "No date", status: .scheduled)]
        let before = SharedStore.briefingSelection(from: items, at: now.addingTimeInterval(-1))
        #expect(before.events.map(\.title) == ["AI", "Review"])
        var state = SharedStore.PersistedState(actionItems: items, dailyBriefing: DailyBriefing(
            headline: "Up next: AI", focusBullets: ["Schedule: AI"], upcomingEvents: before.events
        ))
        SharedStore.pruneDailyBriefing(in: &state, referenceDate: now)
        #expect(state.dailyBriefing?.headline == "Up next: Review")
        #expect(state.dailyBriefing?.focusBullets == ["Schedule: Review"])
    }
}
