import Foundation
import Testing
@testable import MeekerCore

struct QuickAddClockTests {
    @Test func spacedMeridiemMatchesAttachedClock() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 10)))
        func parse(_ text: String) -> ParsedQuickAdd {
            NaturalDateQuickParser.parse(text, referenceDate: now, calendar: calendar)
        }

        for (clock, hour, minute) in [("3 pm", 15, 0), ("9:30 PM", 21, 30), ("12 am", 0, 0), ("12 pm", 12, 0)] {
            let result = parse("Call tomorrow at \(clock), 45m #home !high")
            let attached = clock.replacingOccurrences(of: " ", with: "")
            #expect(result == parse("Call tomorrow at \(attached), 45m #home !high"))
            #expect(result.cleanTitle == "Call")
            #expect(result.eventStart == calendar.date(from: DateComponents(
                year: 2026, month: 12, day: 14, hour: hour, minute: minute)))
        }
        #expect(parse("Leave at 9 am") == parse("Leave at 9am"))
        #expect(parse("Leave at 14:30").eventStart == parse("Leave at 2:30 pm").eventStart)
    }

    @Test func preservesOrdinaryWordsAndInvalidHours() {
        for title in ["I am ready", "Email the PM", "Review 13 pm", "Check 3:90 am"] {
            let result = NaturalDateQuickParser.parse(title)
            #expect(result.cleanTitle == title)
            #expect(result.eventStart == nil)
        }
    }
}
