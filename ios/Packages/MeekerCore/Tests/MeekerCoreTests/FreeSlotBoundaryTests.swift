import Foundation
import Testing
@testable import MeekerCore

struct FreeSlotBoundaryTests {
    @Test func startsOnTheFirstQuarterAtOrAfterTheRequest() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let ten = try #require(DateFormatting.parseISO("2026-01-05T10:00:00Z"))
        func next(_ offset: TimeInterval) -> Date? {
            ScheduleConflictEngine.findNextFreeSlot(
                startingAt: ten.addingTimeInterval(offset), duration: 1800,
                busyBlocks: [], calendar: calendar
            )?.start
        }
        #expect(next(898) == ten.addingTimeInterval(900))
        #expect(next(900) == ten.addingTimeInterval(900))
        #expect(next(900.5) == ten.addingTimeInterval(1800))
        #expect(next(3599) == ten.addingTimeInterval(3600))
        let tomorrow = try #require(DateFormatting.parseISO("2026-01-06T08:00:00Z"))
        #expect(next(9 * 3600 + 1800.5) == tomorrow)
    }

    @Test func offersTheExactGapBetweenTwoMeetings() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let ten = try #require(DateFormatting.parseISO("2026-01-05T10:00:00Z"))
        let blocks = [
            BusyBlock(title: "First", start: ten, end: ten.addingTimeInterval(898)),
            BusyBlock(title: "Second", start: ten.addingTimeInterval(2700), end: ten.addingTimeInterval(3600))
        ]
        let event = ActionItem(kind: .calendarEvent, title: "Review", start: "2026-01-05T10:00:00Z",
                               end: "2026-01-05T10:30:00Z")
        let conflict = ScheduleConflictEngine.detectConflict(for: event, against: blocks, calendar: calendar)
        #expect(conflict?.suggestedStart == ten.addingTimeInterval(900))
        #expect(conflict?.suggestedEnd == ten.addingTimeInterval(2700))
    }
}
