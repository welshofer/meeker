import Foundation
import Testing
@testable import MeekerCore

struct ReminderDayTests {
    @Test("Today includes overdue and due-today reminders from every list, including the end of the day")
    func membership() throws {
        let day = "2026-12-15"
        let cases: [(String?, Bool)] = [
            (nil, false), ("", false), ("not-a-date", false),
            ("2026-12-14", true), (day, true), ("2026-12-15T23:59", true),
            ("2026-12-16", false), ("2026-12-16T00:00:00", false)
        ]
        for (due, included) in cases {
            #expect(ReminderDay.isToday(due, todayYMD: day) == included)
        }
        let lateEvening = try #require(DateFormatting.parseISO("2026-12-15T23:30:00"))
        #expect(ReminderDay.dayKey(DateFormatting.isoString(lateEvening)) == day)
    }

    @Test("Today opens by default and never replaces the physical Apple list used for storage")
    func defaultList() throws {
        let work = AppleReminderList(id: "work", title: "Work")
        let personal = AppleReminderList(id: "personal", title: "Personal", isDefault: true)
        let lists = [work, personal]
        var preferences = try JSONDecoder().decode(UserPreferences.self, from: Data("{}".utf8))
        #expect(preferences.defaultReminderScope(in: lists) == "today")
        #expect(preferences.defaultAppleReminderList(in: lists) == personal)

        preferences.appleRemindersDefaultListId = work.id
        #expect(preferences.defaultReminderScope(in: lists) == work.id)
        #expect(preferences.defaultAppleReminderList(in: lists) == work)
        #expect(preferences.defaultReminderScope(in: [personal]) == "today")
        #expect(preferences.defaultAppleReminderList(in: [personal]) == personal)
        #expect(preferences.defaultAppleReminderList(in: []) == nil)
    }

    @Test("Selecting Today after a named list explicitly clears the old cloud preference")
    func preferencesPatch() throws {
        var preferences = UserPreferences(appleRemindersDefaultListId: "personal")
        let encoder = JSONEncoder()
        let named = try encoder.encode(MeekerAPIClient.PreferencesPatch(preferences: preferences))
        #expect(try JSONDecoder().decode(UserPreferences.self, from: named) == preferences)
        preferences.appleRemindersDefaultListId = nil
        let today = try encoder.encode(MeekerAPIClient.PreferencesPatch(preferences: preferences))
        let fields = try #require(JSONSerialization.jsonObject(with: today) as? [String: Any])
        #expect(fields["appleRemindersDefaultListId"] is NSNull)
        #expect(try JSONDecoder().decode(UserPreferences.self, from: today) == preferences)
    }

    @Test("A same-title reminder stays visible unless its own EventKit ID is linked to a confirmed task")
    func linkedReminders() {
        let reminders = [
            AppleReminderItem(id: "a", title: "Review", listId: "1", listName: "Work", dueDate: "2026-12-14"),
            AppleReminderItem(id: "b", title: "Review", listId: "2", listName: "Personal", dueDate: "2026-12-15"),
            AppleReminderItem(id: "c", title: "Review", listId: "1", listName: "Work", isCompleted: true),
            AppleReminderItem(id: "d", title: "Review", listId: "3", listName: "Today", dueDate: "2026-12-16")
        ]
        let tasks = [
            ActionItem(kind: .task, title: "Review", status: .created, appleEventId: "a"),
            ActionItem(kind: .task, title: "Review", status: .pending, appleEventId: "b")
        ]
        let open = AppleReminderItem.unlinkedOpen(reminders, actions: tasks)
        #expect(open.map(\.id) == ["b", "d"])
        #expect(open.filter { ReminderDay.isToday($0.dueDate, todayYMD: "2026-12-15") }.map(\.id) == ["b"])
    }
}
