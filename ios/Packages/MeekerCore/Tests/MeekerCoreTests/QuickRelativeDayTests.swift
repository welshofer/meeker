import Foundation
import Testing
@testable import MeekerCore

struct QuickRelativeDayTests {
    @Test func twoLocalDaysAcrossClockChanges() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        for (month, day) in [(3, 7), (10, 31)] {
            let now = try #require(calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: 16)))
            let target = try #require(calendar.date(byAdding: .day, value: 2, to: calendar.startOfDay(for: now)))
            let clock = try #require(calendar.date(bySettingHour: 9, minute: 30, second: 0, of: target))
            func parse(_ text: String, apple: Bool = false) -> ParsedQuickAdd {
                NaturalDateQuickParser.parse(text, referenceDate: now, calendar: calendar, extractTags: !apple)
            }
            let task = parse("Call the day after tomorrow at 9:30 am #home !high")
            #expect(task.dueDate == target)
            #expect(task.eventStart == clock)
            #expect(task.cleanTitle == "Call")
            #expect(task.tags == ["home"])
            #expect(task.priority == .high)
            let list = parse("Pack #東京 DAY AFTER TOMORROW, 9:30am", apple: true)
            #expect(list.cleanTitle == "Pack #東京")
            #expect(list.eventStart == clock)
            #expect(parse("Visit for the day after tomorrow").cleanTitle == "Visit")
            #expect(parse("Visit tomorrow").dueDate == calendar.date(byAdding: .day, value: 1,
                                                                       to: calendar.startOfDay(for: now)))
            #expect(parse("Review the day after launch").cleanTitle == "Review the day after launch")
        }
    }
}
