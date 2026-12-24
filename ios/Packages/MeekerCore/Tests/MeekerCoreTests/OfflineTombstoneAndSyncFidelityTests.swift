import Foundation
import Testing
@testable import MeekerCore

@Suite("Offline Tombstone Preservation & Sync Fidelity (REL-3)")
struct OfflineTombstoneAndSyncFidelityTests {

    @Test("OfflineMutationQueue preserves queued .dismiss and .undo tombstones against .complete, .uncomplete, .approve, and .undo downgrade")
    func offlineQueuePreservesTerminalTombstones() {
        // 1. Queued .dismiss must survive .complete, .uncomplete, .approve, .undo, .create, .update
        var dismissedQueue = [PendingCloudMutation(id: "d1", itemId: "item-1", kind: .dismiss)]
        for kind: CloudMutationKind in [.complete, .uncomplete, .approve, .undo, .create, .update] {
            dismissedQueue = OfflineMutationQueue.enqueue(
                PendingCloudMutation(id: "try-\(kind.rawValue)", itemId: "item-1", kind: kind),
                into: dismissedQueue
            )
            #expect(dismissedQueue.map(\.id) == ["d1"])
            #expect(dismissedQueue.map(\.kind) == [.dismiss])
        }

        // 2. Queued .undo must survive .complete, .uncomplete, and .approve, while .dismiss supersedes .undo
        var undoneQueue = [PendingCloudMutation(id: "u1", itemId: "item-2", kind: .undo)]
        for kind: CloudMutationKind in [.complete, .uncomplete, .approve] {
            undoneQueue = OfflineMutationQueue.enqueue(
                PendingCloudMutation(id: "try-\(kind.rawValue)", itemId: "item-2", kind: kind),
                into: undoneQueue
            )
            #expect(undoneQueue.map(\.id) == ["u1"])
            #expect(undoneQueue.map(\.kind) == [.undo])
        }
        undoneQueue = OfflineMutationQueue.enqueue(
            PendingCloudMutation(id: "d2", itemId: "item-2", kind: .dismiss),
            into: undoneQueue
        )
        #expect(undoneQueue.map(\.id) == ["d2"])
        #expect(undoneQueue.map(\.kind) == [.dismiss])

        // 3. Negative control: without a tombstone, .create/.approve/.complete/.uncomplete coalesce normally
        var normalQueue: [PendingCloudMutation] = []
        normalQueue = OfflineMutationQueue.enqueue(PendingCloudMutation(id: "n1", itemId: "item-3", kind: .create), into: normalQueue)
        normalQueue = OfflineMutationQueue.enqueue(PendingCloudMutation(id: "n2", itemId: "item-3", kind: .approve), into: normalQueue)
        normalQueue = OfflineMutationQueue.enqueue(PendingCloudMutation(id: "n3", itemId: "item-3", kind: .approve), into: normalQueue)
        normalQueue = OfflineMutationQueue.enqueue(PendingCloudMutation(id: "n4", itemId: "item-3", kind: .complete), into: normalQueue)
        normalQueue = OfflineMutationQueue.enqueue(PendingCloudMutation(id: "n5", itemId: "item-3", kind: .uncomplete), into: normalQueue)
        #expect(normalQueue.map(\.id) == ["n1", "n3", "n5"])
        #expect(normalQueue.map(\.kind) == [.create, .approve, .uncomplete])
    }

    @Test("ActionSyncMerger.reconcileSyncedSessionItems detects and pushes newer local metadata & recurrence edits")
    func reconcilePreservesNewerLocalMetadataAndRecurrence() {
        let baseServer = ActionItem(
            id: "act_meta_1",
            sessionId: "sess_meta",
            kind: .calendarEvent,
            title: "Architecture Review",
            notes: "Weekly sync",
            status: .scheduled,
            start: "2026-12-26T10:00:00",
            end: "2026-12-26T11:00:00",
            timeZone: "UTC",
            conflictWarning: "Overlaps standup",
            pinned: false,
            priority: .normal,
            tags: ["eng"],
            recurrence: .weekly,
            updatedAt: "2026-12-24T10:00:00Z"
        )

        // Newer local edits ONLY metadata + recurrence (title/notes/start/end/dueDate/allDay are identical)
        var newerLocal = baseServer
        newerLocal.timeZone = "America/Los_Angeles"
        newerLocal.priority = .urgent
        newerLocal.tags = ["eng", "launch"]
        newerLocal.pinned = true
        newerLocal.recurrence = .monthly
        newerLocal.conflictWarning = nil
        newerLocal.updatedAt = "2026-12-24T10:05:00Z"

        let rec = ActionSyncMerger.reconcileSyncedSessionItems(
            serverItems: [baseServer],
            localSessionItems: [newerLocal]
        )
        let merged = rec.merged.first { $0.id == "act_meta_1" }
        #expect(merged?.timeZone == "America/Los_Angeles")
        #expect(merged?.priority == .urgent)
        #expect(merged?.tags == ["eng", "launch"])
        #expect(merged?.pinned == true)
        #expect(merged?.recurrence == .monthly)
        #expect(merged?.conflictWarning == nil)
        #expect(rec.mutationsToPush.map(\.id) == ["act_meta_1"])
        #expect(rec.mutationsToPush.first?.recurrence == .monthly)

        // Also verify recurrence-only edit when other fields match
        var recurrenceOnlyLocal = baseServer
        recurrenceOnlyLocal.recurrence = .daily
        recurrenceOnlyLocal.updatedAt = "2026-12-24T10:06:00Z"
        let recOnly = ActionSyncMerger.reconcileSyncedSessionItems(
            serverItems: [baseServer],
            localSessionItems: [recurrenceOnlyLocal]
        )
        #expect(recOnly.merged.first?.recurrence == .daily)
        #expect(recOnly.mutationsToPush.map(\.id) == ["act_meta_1"])

        // Also verify completed local task preserves newer metadata edits
        let serverTask = ActionItem(
            id: "act_task_1",
            sessionId: "sess_meta",
            kind: .task,
            title: "Submit build",
            status: .pending,
            pinned: false,
            priority: .normal,
            tags: ["release"],
            recurrence: .weekly,
            updatedAt: "2026-12-24T10:00:00Z"
        )
        var completedLocal = serverTask
        completedLocal.status = .completed
        completedLocal.priority = .high
        completedLocal.tags = ["release", "testflight"]
        completedLocal.pinned = true
        completedLocal.recurrence = .monthly
        completedLocal.updatedAt = "2026-12-24T10:07:00Z"
        let recCompleted = ActionSyncMerger.reconcileSyncedSessionItems(
            serverItems: [serverTask],
            localSessionItems: [completedLocal]
        )
        #expect(recCompleted.merged.first?.status == .completed)
        #expect(recCompleted.merged.first?.priority == .high)
        #expect(recCompleted.merged.first?.tags == ["release", "testflight"])
        #expect(recCompleted.merged.first?.pinned == true)
        #expect(recCompleted.merged.first?.recurrence == .monthly)

        // Negative control: when serverItem is newer, server metadata wins without emitting mutationsToPush
        var newerServer = baseServer
        newerServer.priority = .high
        newerServer.recurrence = .daily
        newerServer.updatedAt = "2026-12-24T12:00:00Z"
        var olderLocal = baseServer
        olderLocal.appleEventId = "ek_arch_1"
        olderLocal.updatedAt = "2026-12-24T11:00:00Z"
        let recServerWins = ActionSyncMerger.reconcileSyncedSessionItems(
            serverItems: [newerServer],
            localSessionItems: [olderLocal]
        )
        #expect(recServerWins.merged.first?.priority == .high)
        #expect(recServerWins.merged.first?.recurrence == .daily)
        #expect(recServerWins.mutationsToPush.isEmpty)
        #expect(recServerWins.appleItemsToUpdate.map(\.id) == ["act_meta_1"])
    }
}
