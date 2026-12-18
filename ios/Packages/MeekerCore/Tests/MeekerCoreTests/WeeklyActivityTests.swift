import Foundation
import Testing
@testable import MeekerCore

struct WeeklyActivityTests {
    @Test func sevenCalendarDaysAcrossTheSpringClockChange() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let reference = try #require(DateFormatting.parseISO("2026-03-11T12:00:00-07:00"))
        let first = "2026-03-05T00:00:00-08:00"
        let last = "2026-03-11T23:59:59-07:00"
        let next = "2026-03-12T00:00:00-07:00"
        let dates = [first, last, next, "2026-03-04T23:59:59-08:00"]
        let sessions = dates.map { MeekerSession(id: $0, title: $0, rawText: "Capture", createdAt: $0, updatedAt: $0) }
        let wins = dates.map { ActionItem(kind: .task, title: $0, status: .completed, updatedAt: $0) }
        let source = GroundingSource(uri: "https://example.org/field", title: "Field notes")
        let briefs = (dates + ["", "unknown", "2026-03-15"]).map {
            ActionItem(kind: .searchQuery, title: "Brief " + $0, status: .completed,
                       condensedAnswer: "  \n", detailedAnswer: "  Current detail  ",
                       sources: [source], createdAt: $0, updatedAt: $0)
        }
        let floating = ActionItem(kind: .task, title: "First day", status: .completed, updatedAt: "2026-03-05")
        let result = WeeklyDigestBuilder.build(sessions: sessions, actionItems: wins + briefs + [floating],
                                               referenceDate: reference, calendar: calendar)
        #expect(result.sessionsCount == 2)
        #expect(result.completedTasksCount == 3)
        #expect(result.researchBriefsCount == 2)
        #expect(result.sources == [source])
        #expect(result.markdownBody.contains("First day"))
        #expect(result.markdownBody.contains("Brief " + last + "\nCurrent detail"))
        #expect(!result.markdownBody.contains(next))
        #expect(!result.markdownBody.contains("unknown"))
        #expect(!result.markdownBody.contains(dates[3]))
    }

    @Test func openTasksAndFutureBookingsSortByInstant() throws {
        let now = try #require(DateFormatting.parseISO("2026-03-11T12:00:00Z"))
        let early = "2026-04-15T10:00:00+04:00"
        let late = "2026-04-15T08:00:00-04:00"
        let items = [
            ActionItem(kind: .task, title: "Later task", status: .created, dueDate: late),
            ActionItem(kind: .task, title: "First task", status: .created, dueDate: early),
            ActionItem(kind: .calendarEvent, title: "Later visit", status: .scheduled, start: late),
            ActionItem(kind: .calendarEvent, title: "First visit", status: .scheduled, start: early)
        ]
        let result = WeeklyDigestBuilder.build(sessions: [], actionItems: items, referenceDate: now)
        #expect(result.openTasksCount == 2)
        #expect(result.upcomingEventsCount == 2)
        for kind in ["task", "visit"] {
            let first = try #require(result.markdownBody.range(of: "First " + kind))
            let later = try #require(result.markdownBody.range(of: "Later " + kind))
            #expect(first.lowerBound < later.lowerBound)
        }
    }
}
