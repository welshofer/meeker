import Foundation
import Testing
@testable import MeekerCore

struct TaskDeadlineOrderTests {
    private func task(_ id: String, _ due: String?) -> ActionItem {
        ActionItem(id: id, kind: .task, title: id, status: .created, dueDate: due)
    }

    @Test func offsetsAgreeAcrossFocusBriefingAndWidget() throws {
        let now = try #require(DateFormatting.parseISO("2026-01-05T16:00:00Z"))
        let tasks = [task("later", "2026-01-05T09:00:00-08:00"), task("first", "2026-01-05T16:30:00Z"),
                     task("undated", nil)]
        let expected = ["first", "later", "undated"]
        for order in [TaskSortOrder.smart, .dueDate] {
            #expect(ActionSyncMerger.sortTasks(tasks, by: order).map(\.id) == expected)
        }

        var state = SharedStore.PersistedState(actionItems: tasks)
        state.widgetFilter = .all
        state.dailyBriefing = DailyBriefing(greeting: "Hi", headline: "Today", focusBullets: [], conflicts: [],
                                            upcomingEvents: [], priorityTasks: [], pendingApprovalsCount: 0)
        SharedStore.pruneDailyBriefing(in: &state, referenceDate: now)
        #expect(state.dailyBriefing?.priorityTasks.map(\.id) == expected)
        let snapshot = SharedStore.makeWidgetSnapshot(from: state, referenceDate: now)
        #expect(snapshot.topTasks.map(\.id) == expected)
        let agenda = WidgetAgenda(state)
        for date in [now, now.addingTimeInterval(3600)] {
            #expect(agenda.visibleTasks(at: date).map(\.id) == expected)
            #expect(agenda.snapshot(at: date).topTasks.map(\.id) == expected)
        }
    }

    @Test func respectsLocalDatesPinPriorityAndTies() {
        var pin = task("pin", nil)
        pin.pinned = true
        var urgent = task("urgent", "2026-01-06")
        urgent.priority = .urgent
        let tasks = [task("noon", "2026-01-05T12:00:00"), urgent, task("morning", "2026-01-05T09:15"), pin]
        #expect(ActionSyncMerger.sortTasks(tasks, by: .smart).map(\.id) == ["pin", "urgent", "morning", "noon"])
        #expect(ActionSyncMerger.sortTasks(tasks, by: .dueDate).map(\.id) == ["morning", "noon", "urgent", "pin"])

        var a = task("A", "2026-01-05T17:00:00Z")
        var b = task("B", "2026-01-05T09:00:00-08:00")
        a.updatedAt = "2026-01-03T00:00:00Z"
        b.updatedAt = "2026-01-04T00:00:00Z"
        #expect(ActionSyncMerger.sortTasks([a, b], by: .smart).first?.id == "B")
        #expect(ActionSyncMerger.sortTasks([b, a], by: .dueDate).first?.id == "A")
        #expect(ActionSyncMerger.sortTasks([a, b], by: .newest).first?.id == "B")
    }
}
