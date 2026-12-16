import Foundation
import Testing
@testable import MeekerCore

struct ReminderDeadlineTests {
    @Test("Snoozing advances from the later of the original day and today, keeping the original time")
    func snoozing() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SharedStore(directoryURL: directory, tokenStore: InMemoryTokenBackend())
        let today = try #require(Calendar.current.date(from: DateComponents(year: 2026, month: 8, day: 21, hour: 16)))
        let examples: [(String?, String)] = [
            ("2026-08-10T08:35:00", "2026-08-24T08:35:00"),
            ("2026-08-22T00:00:00", "2026-08-25T00:00:00"),
            ("2026-08-21T14:15", "2026-08-24T14:15:00"),
            ("2026-08-23", "2026-08-26"),
            (nil, "2026-08-24"),
        ]
        for (original, expected) in examples {
            let item = ActionItem(kind: .task, title: "Pay bill", status: .created, dueDate: original)
            store.mutate { $0.actionItems = [item] }
            let result = store.snoozeTask(itemId: item.id, byDays: 3, referenceDate: today)
            #expect(result?.dueDate == expected)
            #expect(store.load().actionItems.first?.dueDate == expected)
        }
    }

    @Test("Recurring reminders preserve date-only and timed deadlines across weekends and clock changes")
    func spawningRecurringReminder() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let friday = try #require(calendar.date(from: DateComponents(year: 2026, month: 3, day: 6, hour: 17)))
        let examples: [(RecurrenceRule, String, String)] = [
            (.weekdays, "2026-03-06T09:30:00", "2026-03-09T09:30:00"),
            (.weekly, "2026-03-06", "2026-03-13"),
            (.daily, "2026-03-02T18:15:00", "2026-03-07T18:15:00"),
            (.daily, "2026-03-07T02:30:00", "2026-03-08T03:30:00"),
            (.weekly, "2026-03-07T01:00:00Z", "2026-03-13T17:00:00"),
            (.monthly, "2026-03-31T00:00:00", "2026-04-30T00:00:00"),
        ]
        for (rule, original, expected) in examples {
            let item = ActionItem(kind: .task, title: "Standup", status: .completed, dueDate: original, recurrence: rule)
            let next = RecurrenceRule.spawnNextOccurrence(from: item, referenceDate: friday, calendar: calendar)
            #expect(next?.dueDate == expected)
            #expect(next?.recurrence == rule)
        }
    }
}
