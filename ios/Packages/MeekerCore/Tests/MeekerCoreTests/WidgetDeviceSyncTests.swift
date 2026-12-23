import Foundation
import Testing
@testable import MeekerCore

struct WidgetDeviceSyncTests {
    @Test func widgetIncludesNativeAppleRemindersAndCalendarEventsMatchingToday() throws {
        let cal = Calendar.current
        let todayStart = cal.startOfDay(for: try #require(DateFormatting.parseISO("2026-12-20T00:00:00")))
        let now = todayStart.addingTimeInterval(14 * 3600 + 20 * 60) // 2:20 PM
        let activityStart = todayStart.addingTimeInterval(13 * 3600) // 1:00 PM
        let activityEnd = todayStart.addingTimeInterval(15 * 3600) // 3:00 PM
        let photosStart = todayStart.addingTimeInterval(15 * 3600) // 3:00 PM
        let photosEnd = todayStart.addingTimeInterval(17 * 3600) // 5:00 PM

        let device = DeviceAgendaSnapshot(
            calendarEvents: [
                DeviceCalendarEventSnapshot(
                    eventIdentifier: "ek-evt-1",
                    title: "Activity",
                    start: activityStart,
                    end: activityEnd,
                    calendarName: "Welshofer",
                    colorHex: "#D93025"
                ),
                DeviceCalendarEventSnapshot(
                    eventIdentifier: "ek-evt-2",
                    title: "Photos",
                    start: photosStart,
                    end: photosEnd,
                    calendarName: "Welshofer",
                    colorHex: "#D93025"
                ),
            ],
            openReminders: [
                AppleReminderItem(
                    id: "ek-rem-1",
                    title: "Kitchen plans",
                    listId: "zivot",
                    listName: "Život",
                    listColorHex: "#1A73E8",
                    dueDate: "2026-08-26",
                    dueTime: "17:00"
                ),
                AppleReminderItem(
                    id: "ek-rem-2",
                    title: "Refresh Litter Box",
                    listId: "haus",
                    listName: "Haus",
                    listColorHex: "#E53935",
                    dueDate: "2026-12-12"
                ),
                AppleReminderItem(
                    id: "ek-rem-3",
                    title: "Laundry (90)",
                    listId: "zivot",
                    listName: "Život",
                    listColorHex: "#1A73E8",
                    dueDate: "2026-12-20",
                    dueTime: "18:00"
                ),
                AppleReminderItem(
                    id: "ek-rem-future",
                    title: "Renew registration",
                    listId: "haus",
                    listName: "Haus",
                    dueDate: "2026-12-28"
                ),
                AppleReminderItem(
                    id: "ek-rem-undated",
                    title: "Buy paper towels",
                    listId: "haus",
                    listName: "Haus"
                ),
            ],
            completedReminders: [
                DeviceCompletedReminder(id: "ek-rem-done", completionDate: todayStart.addingTimeInterval(9 * 3600)),
            ],
            calendarAuthorized: true,
            remindersAuthorized: true,
            capturedAt: now
        )

        var state = SharedStore.PersistedState(actionItems: [], widgetFilter: .today)
        let todayAgenda = WidgetAgenda(state, deviceAgenda: device)

        // Calendar banner and timeline pick up native Apple Calendar occurrences.
        let schedule = todayAgenda.schedule(at: now)
        #expect(schedule.map(\.item.title) == ["Activity", "Photos"])
        #expect(schedule.first?.isNative == true)
        #expect(schedule.first?.colorHex == "#D93025")
        #expect(schedule.first?.todayWidgetLink.absoluteString.contains("appleEventId=ek-evt-1") == true)
        #expect(WidgetTiming.schedule(try #require(schedule.first), at: now).hasPrefix("Now · Ends "))

        // Today filter includes overdue + due-today Apple Reminders, excluding future and undated Apple items.
        let visibleToday = todayAgenda.visibleAgendaTasks(at: now)
        #expect(visibleToday.map(\.title) == ["Kitchen plans", "Refresh Litter Box", "Laundry (90)"])
        #expect(visibleToday.allSatisfy { $0.isNativeApple })
        #expect(visibleToday.allSatisfy { !$0.canPin })
        #expect(visibleToday.first?.dueDate == "2026-08-26T17:00")
        #expect(visibleToday.first?.listName == "Život")
        #expect(visibleToday.first?.todayWidgetLink.absoluteString == "meeker://today?appleReminderId=ek-rem-1")

        let snap = todayAgenda.snapshot(at: now)
        #expect(snap.openTasksCount == 5)
        #expect(snap.overdueTasksCount == 2)
        #expect(snap.completedTodayCount == 1)
        #expect(snap.nextEvent?.title == "Activity")

        // Midnight rollover drops yesterday's completed Apple Reminders to 0.
        let tomorrow = try #require(cal.date(byAdding: .day, value: 1, to: todayStart))
        #expect(todayAgenda.snapshot(at: tomorrow).completedTodayCount == 0)
        #expect(todayAgenda.snapshot(at: tomorrow).overdueTasksCount == 3)

        // Switching filter to All reveals future and undated Apple Reminders too.
        state.widgetFilter = .all
        let allAgenda = WidgetAgenda(state, deviceAgenda: device)
        #expect(allAgenda.visibleAgendaTasks(at: now).count == 5)
    }

    @Test func linkedMeekerItemsDeduplicateUseLiveAppleTimingAndHideCompletedGhosts() throws {
        let cal = Calendar.current
        let todayStart = cal.startOfDay(for: try #require(DateFormatting.parseISO("2026-12-20T00:00:00")))
        let now = todayStart.addingTimeInterval(10 * 3600)

        var linkedTask = ActionItem(
            id: "act_linked",
            kind: .task,
            title: "Send brief",
            status: .created,
            dueDate: "2026-12-19",
            appleEventId: "ek-linked-open"
        )
        linkedTask.pinned = true

        let ghostCompletedInApple = ActionItem(
            id: "act_ghost",
            kind: .task,
            title: "Checked off in Reminders app",
            status: .created,
            dueDate: "2026-12-20",
            appleEventId: "ek-linked-done"
        )

        let alreadyCompletedBoth = ActionItem(
            id: "act_both_done",
            kind: .task,
            title: "Already synced done",
            status: .completed,
            dueDate: "2026-12-20",
            appleEventId: "ek-both-done",
            updatedAt: DateFormatting.isoString(todayStart.addingTimeInterval(8 * 3600))
        )

        let linkedEvent = ActionItem(
            id: "evt_linked",
            kind: .calendarEvent,
            title: "Standup",
            status: .scheduled,
            start: DateFormatting.isoString(todayStart.addingTimeInterval(11 * 3600)),
            end: DateFormatting.isoString(todayStart.addingTimeInterval(11 * 3600 + 1800)),
            appleEventId: "ek-evt-linked"
        )

        let movedStart = todayStart.addingTimeInterval(14 * 3600)
        let movedEnd = todayStart.addingTimeInterval(14 * 3600 + 1800)

        let device = DeviceAgendaSnapshot(
            calendarEvents: [
                DeviceCalendarEventSnapshot(
                    eventIdentifier: "ek-evt-linked",
                    title: "Standup",
                    start: movedStart,
                    end: movedEnd,
                    calendarName: "Work",
                    colorHex: "#007AFF"
                ),
            ],
            openReminders: [
                // Moved from Dec 19 to Dec 22 in Apple Reminders
                AppleReminderItem(
                    id: "ek-linked-open",
                    title: "Send brief",
                    listId: "work",
                    listName: "Work",
                    listColorHex: "#34C759",
                    dueDate: "2026-12-22",
                    dueTime: "09:30"
                ),
                // Same title, different EventKit ID — must stay visible!
                AppleReminderItem(
                    id: "ek-unlinked-same-title",
                    title: "Send brief",
                    listId: "personal",
                    listName: "Personal",
                    dueDate: "2026-12-20"
                ),
            ],
            completedReminders: [
                DeviceCompletedReminder(id: "ek-linked-done", completionDate: todayStart.addingTimeInterval(9 * 3600)),
                DeviceCompletedReminder(id: "ek-both-done", completionDate: todayStart.addingTimeInterval(8 * 3600)),
            ],
            completedLinkedIds: ["ek-linked-done"],
            calendarAuthorized: true,
            remindersAuthorized: true,
            capturedAt: now
        )

        let state = SharedStore.PersistedState(
            actionItems: [linkedTask, ghostCompletedInApple, alreadyCompletedBoth, linkedEvent],
            widgetFilter: .all
        )
        let agenda = WidgetAgenda(state, deviceAgenda: device)

        // Linked open task appears once with Meeker identity + live Apple due date/list, ghost is gone, unlinked kept.
        let tasks = agenda.visibleAgendaTasks(at: now)
        #expect(tasks.map(\.id) == ["act_linked", "apple:ek-unlinked-same-title"])
        #expect(tasks.first?.dueDate == "2026-12-22T09:30")
        #expect(tasks.first?.listName == "Work")
        #expect(tasks.first?.canPin == true)
        #expect(tasks.first?.todayWidgetLink.absoluteString == "meeker://today?id=act_linked")

        // Completed count deduplicates `ek-both-done` and includes `ek-linked-done` -> 2 total, not 3!
        #expect(agenda.snapshot(at: now).completedTodayCount == 2)

        // Linked calendar event appears once using moved Apple Calendar start/end while keeping Meeker link!
        let schedule = agenda.schedule(at: now)
        #expect(schedule.count == 1)
        #expect(schedule.first?.id == "evt_linked")
        #expect(schedule.first?.start == movedStart)
        #expect(schedule.first?.end == movedEnd)
        #expect(schedule.first?.isNative == false)
        #expect(schedule.first?.todayWidgetLink.absoluteString == "meeker://today?id=evt_linked")
    }

    @Test func widgetRespectsSyncPreferencesAndListTagFilters() throws {
        let todayStart = Calendar.current.startOfDay(for: try #require(DateFormatting.parseISO("2026-12-20T00:00:00")))
        let now = todayStart.addingTimeInterval(10 * 3600)

        let device = DeviceAgendaSnapshot(
            calendarEvents: [
                DeviceCalendarEventSnapshot(
                    eventIdentifier: "ek-1",
                    title: "Dentist",
                    start: todayStart.addingTimeInterval(11 * 3600),
                    end: todayStart.addingTimeInterval(12 * 3600)
                ),
            ],
            openReminders: [
                AppleReminderItem(id: "r1", title: "Replace HVAC", listId: "haus", listName: "Haus", dueDate: "2026-12-20", priority: .high),
                AppleReminderItem(id: "r2", title: "Laundry", listId: "zivot", listName: "Život", dueDate: "2026-12-20", priority: .normal),
            ],
            calendarAuthorized: true,
            remindersAuthorized: true,
            capturedAt: now
        )

        var prefs = UserPreferences(syncAppleCalendar: false, syncAppleReminders: true, showAppleRemindersInToday: false)
        let hiddenState = SharedStore.PersistedState(actionItems: [], preferences: prefs, widgetFilter: .today)
        let hiddenAgenda = WidgetAgenda(hiddenState, deviceAgenda: device)
        #expect(hiddenAgenda.schedule(at: now).isEmpty)
        #expect(hiddenAgenda.visibleAgendaTasks(at: now).isEmpty)

        prefs.syncAppleCalendar = true
        prefs.showAppleRemindersInToday = true
        let enabledState = SharedStore.PersistedState(actionItems: [], preferences: prefs, widgetFilter: .today)

        let highOnly = WidgetAgenda(enabledState, preset: .highPriority, deviceAgenda: device)
        #expect(highOnly.visibleAgendaTasks(at: now).map(\.title) == ["Replace HVAC"])

        let pinnedOnly = WidgetAgenda(enabledState, preset: .pinnedOnly, deviceAgenda: device)
        #expect(pinnedOnly.visibleAgendaTasks(at: now).isEmpty)

        let hausOnly = WidgetAgenda(enabledState, customTag: "#Haus", deviceAgenda: device)
        #expect(hausOnly.visibleAgendaTasks(at: now).map(\.title) == ["Replace HVAC"])
    }

    @Test func deviceAgendaStorePersistsDeduplicatesAndAppliesOptimisticMutations() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = DeviceAgendaStore(directoryURL: dir)
        let shared = SharedStore(directoryURL: dir, tokenStore: InMemoryTokenBackend())
        let now = try #require(DateFormatting.parseISO("2026-12-20T14:20:00Z"))

        let reminder = AppleReminderItem(
            id: "rem-1",
            title: "Laundry (90)",
            listId: "zivot",
            listName: "Život",
            dueDate: "2026-12-20",
            dueTime: "18:00"
        )
        let initialVersion = shared.load().stateVersion

        #expect(store.updateReminders(open: [reminder], completedToday: [], authorized: true, capturedAt: now) == true)
        // Identical content with a newer capturedAt must NOT report a change (avoids WidgetKit reload spam).
        #expect(store.updateReminders(open: [reminder], completedToday: [], authorized: true, capturedAt: now.addingTimeInterval(60)) == false)
        // Isolated from SharedStore.PersistedState!
        #expect(shared.load().stateVersion == initialVersion)
        #expect(shared.load().actionItems.isEmpty)

        // Optimistic snooze updates due date while preserving time.
        #expect(store.recordReminderSnoozed(id: "rem-1", dueDate: "2026-12-21", dueTime: "18:00", at: now) == true)
        #expect(store.load()?.openReminders.first?.dueDate == "2026-12-21")
        #expect(store.load()?.openReminders.first?.dueTime == "18:00")

        // Optimistic completion removes open reminder and records completion timestamp.
        #expect(store.recordReminderCompleted(id: "rem-1", completed: true, at: now) == true)
        let afterDone = try #require(store.load())
        #expect(afterDone.openReminders.isEmpty)
        #expect(afterDone.completedLinkedIds.contains("rem-1"))
        #expect(afterDone.completedReminders.map(\.id) == ["rem-1"])
    }
}
