import Foundation
import Testing
@testable import MeekerCore

struct DigestHeadingTests {
    @Test func takeawayDaysUseTheActivityThatQualifiedForTheReport() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let now = try #require(DateFormatting.parseISO("2026-03-11T17:00:00Z"))
        let sessions = [
            MeekerSession(id: "first", title: "Opening", rawText: "Call", createdAt: "2026-03-05", updatedAt: ""),
            MeekerSession(id: "last", title: "Closing", rawText: "Trip", createdAt: "2025-12-01",
                          updatedAt: "2026-03-12T06:30:00Z"),
            MeekerSession(id: "middle", title: "Visit", rawText: "Walk", updatedAt: "2026-03-08"),
            MeekerSession(id: "next", title: "Excluded", rawText: "Drive", updatedAt: "2026-03-12T07:00:00Z")
        ]
        let result = WeeklyDigestBuilder.build(sessions: sessions, actionItems: [], referenceDate: now, calendar: calendar)
        let headings = result.markdownBody.components(separatedBy: "\n").filter { $0.hasPrefix("### ") }
        #expect(result.sessionsCount == 3)
        #expect(headings == ["### Closing *(2026-03-11)*", "### Visit *(2026-03-08)*", "### Opening *(2026-03-05)*"])
        #expect(result.subtitle.contains("2026-03-05 to 2026-03-11"))
    }
}
