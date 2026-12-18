import Foundation
import Testing
@testable import MeekerCore

struct DigestCommitmentTests {
    @Test func suggestionsAreNotCommitments() throws {
        let now = try #require(DateFormatting.parseISO("2026-10-15T12:00:00Z"))
        let items = [
            ActionItem(kind: .task, title: "Approved reminder", status: .created),
            ActionItem(kind: .task, title: "Finished reminder", status: .completed, updatedAt: DateFormatting.isoString(now)),
            ActionItem(kind: .calendarEvent, title: "Confirmed visit", status: .scheduled, start: "2026-10-16T08:30:00Z"),
            ActionItem(kind: .searchQuery, title: "Study", status: .completed, condensedAnswer: "Research result",
                       updatedAt: DateFormatting.isoString(now)),
        ]
        let unconfirmed = [
            ActionItem(kind: .task, title: "Proposed task", status: .pending, priority: .urgent),
            ActionItem(kind: .task, title: "Failed task", status: .failed),
            ActionItem(kind: .calendarEvent, title: "Proposed visit", status: .pending, start: "2026-10-16"),
            ActionItem(kind: .calendarEvent, title: "Failed visit", status: .failed, start: "2026-10-16"),
            ActionItem(kind: .calendarEvent, title: "Missing time", status: .scheduled),
            ActionItem(kind: .calendarEvent, title: "Bad time", status: .scheduled, start: "unknown"),
        ]
        let result = WeeklyDigestBuilder.build(sessions: [], actionItems: items + unconfirmed, referenceDate: now)
        #expect(result.openTasksCount == 1)
        #expect(result.completedTasksCount == 1)
        #expect(result.upcomingEventsCount == 1)
        #expect(result.subtitle.contains("50% task completion"))
        #expect(result.markdownBody.contains("50% completion rate"))
        #expect(result.markdownBody.contains("Research result"))
        for item in items { #expect(result.markdownBody.contains(item.title)) }
        for item in unconfirmed { #expect(!result.markdownBody.contains(item.title)) }
    }
}
