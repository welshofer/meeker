import Foundation

/// Day membership is independent of the physical list that stores a reminder.
public enum ReminderDay {
    public static let todayScope = "today"

    public static func dayKey(_ dueDate: String?) -> String? {
        guard let dueDate, dueDate.count >= 10 else { return nil }
        // Floating dates and wall times already use the local day. Convert absolute
        // timestamps before comparing so a late evening reminder stays on that day.
        let clock = dueDate.dropFirst(10)
        if clock.contains(where: { "Z+-".contains($0) }) {
            guard let instant = DateFormatting.parseISO(dueDate) else { return nil }
            return DateFormatting.ymdString(instant)
        }
        let day = String(dueDate.prefix(10))
        guard DateFormatting.parseISO(day) != nil else { return nil }
        return day
    }

    public static func isToday(_ dueDate: String?, todayYMD: String = DateFormatting.ymdString()) -> Bool {
        guard let day = dayKey(dueDate) else { return false }
        return day <= todayYMD
    }
}

public extension UserPreferences {
    /// A missing or unavailable list ID opens Today. Its reminders are still
    /// saved to an actual Apple list, using the system default when available.
    func defaultReminderScope(in lists: [AppleReminderList]) -> String {
        guard let id = appleRemindersDefaultListId, lists.contains(where: { $0.id == id }) else {
            return ReminderDay.todayScope
        }
        return id
    }

    func defaultAppleReminderList(in lists: [AppleReminderList]) -> AppleReminderList? {
        lists.first { $0.id == appleRemindersDefaultListId }
            ?? lists.first(where: \.isDefault)
            ?? lists.first
    }
}

public extension AppleReminderItem {
    /// Multiple reminders can have the same title, even on the same day.
    /// Only a confirmed task linked to this EventKit item represents the same reminder.
    static func unlinkedOpen(_ reminders: [Self], actions: [ActionItem]) -> [Self] {
        let linked = Set(actions.compactMap { item in
            item.kind == .task && item.status.isDone ? item.appleEventId : nil
        })
        return reminders.filter { !$0.isCompleted && !linked.contains($0.id) }
    }
}
