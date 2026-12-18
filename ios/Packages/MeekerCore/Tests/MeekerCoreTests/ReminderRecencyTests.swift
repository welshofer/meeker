import Testing
@testable import MeekerCore

struct ReminderRecencyTests {
    private func task(_ id: String, _ edit: String) -> ActionItem {
        var item = ActionItem(id: id, kind: .task, title: id, status: .created)
        item.updatedAt = edit
        return item
    }

    @Test func editsAreInstantsInBothLists() {
        let older = task("Older", "2026-01-05T11:00:00+03:00")
        let newer = task("Newer", "2026-01-05T09:30:00Z")
        let unknown = task("Unknown", "missing")
        let tasks = [unknown, older, newer]
        let apple = AppleReminderItem(id: "apple", title: "Middle", listId: "l", listName: "Home",
                                      updatedAt: "2026-01-05T01:00:00-08:00")
        let rows = PlanReminder.open(actions: tasks, apple: [apple])
        for order in [TaskSortOrder.newest, .smart] {
            #expect(ActionSyncMerger.sortTasks(tasks, by: order).map(\.id) == ["Newer", "Older", "Unknown"])
            #expect(PlanReminder.sorted(rows, by: order).map(\.title) == ["Newer", "Middle", "Older", "Unknown"])
        }
    }

    @Test func equivalentInstantsUseExistingTieBreakers() {
        var z = task("Zulu", "2026-01-05T11:00:00+01:00")
        var a = task("Alpha", "2026-01-05T10:00:00Z")
        z.createdAt = "2026-01-04T11:00:00+03:00"
        a.createdAt = "2026-01-04T09:30:00Z"
        let rows = PlanReminder.open(actions: [z, a], apple: [])
        for order in [TaskSortOrder.newest, .smart] {
            #expect(PlanReminder.sorted(rows, by: order).map(\.title) == ["Alpha", "Zulu"])
        }
        #expect(ActionSyncMerger.sortTasks([z, a], by: .newest).first?.id == a.id)
        #expect(ActionSyncMerger.sortTasks([a, z], by: .smart).first?.id == a.id)
        #expect(ActionSyncMerger.sortTasks([z, a], by: .smart).first?.id == z.id)
    }
}
