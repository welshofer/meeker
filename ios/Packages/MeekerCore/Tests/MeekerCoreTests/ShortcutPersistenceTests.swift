import Foundation
import Testing
@testable import MeekerCore

struct ShortcutPersistenceTests {
    @Test func failedWriteAndReadCannotReportASaveAndRetryPersistsOnce() throws {
        let files = FileManager.default
        let dir = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: dir) }
        let backend = InMemoryTokenBackend()
        let store = SharedStore(directoryURL: dir, tokenStore: backend)
        let initial = store.load()
        let lock = dir.appendingPathComponent("meeker-state-v1.lock")
        try files.removeItem(at: lock)
        try files.createDirectory(at: lock, withIntermediateDirectories: false)
        let item = ActionItem(id: "task", kind: .task, title: "Buy seeds")
        let create = PendingCloudMutation(itemId: item.id, kind: .create)
        func save(from expected: SharedStore.PersistedState) -> SharedStore.PersistedState? {
            store.applyShortcut(matching: expected) { state in
                state.actionItems.insert(item, at: 0)
                state.pendingMutations = OfflineMutationQueue.enqueue(create, into: state.pendingMutations)
            }
        }
        let unreadable = store.load()
        #expect(unreadable.isReadOnlySnapshot)
        #expect(save(from: initial) == nil)
        try files.removeItem(at: lock)
        #expect(save(from: unreadable) == nil)
        #expect(store.load().actionItems.isEmpty)
        #expect(store.load().pendingMutations.isEmpty)

        let fresh = store.load()
        store.mutate { $0.sessions.append(MeekerSession(id: "other", rawText: "Keep this")) }
        #expect(save(from: fresh) != nil)
        let reopened = SharedStore(directoryURL: dir, tokenStore: backend).load()
        #expect(reopened.actionItems == [item])
        #expect(reopened.pendingMutations == [create])
        #expect(reopened.sessions.first?.id == "other")
    }

    @Test func accountChangesAndSignInAgainRejectOldCaptures() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SharedStore(directoryURL: dir, tokenStore: InMemoryTokenBackend())
        let first = store.mutate { $0.cloudSettings.userId = "first" }
        func staleSave() -> SharedStore.PersistedState? {
            store.applyShortcut(matching: first) { state in
                state.sessions.append(MeekerSession(id: "stale", rawText: "Private thought"))
            }
        }
        store.mutate { $0.cloudSettings.userId = "second" }
        #expect(staleSave() == nil)
        store.mutate {
            $0.cloudSettings.userId = "sandbox_user"
            $0.cloudSettings.suppressAutoCloudIdentityRestore = true
        }
        #expect(staleSave() == nil)
        let current = store.mutate {
            $0.cloudSettings.suppressAutoCloudIdentityRestore = false
            $0.cloudSettings.userId = "first"
        }
        #expect(staleSave() == nil)
        #expect(store.load().stateVersion == current.stateVersion)
        #expect(store.load().sessions.isEmpty)
        let accepted = store.applyShortcut(matching: current) {
            $0.sessions.append(MeekerSession(id: "fresh", rawText: "Fresh capture"))
        }
        #expect(accepted != nil)
        #expect(store.load().sessions.map(\.id) == ["fresh"])
    }

    @Test func offlineSiriCaptureSurvivesAuthoritativeWidgetMergeWhileSyncedDeletionsPrune() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SharedStore(directoryURL: dir, tokenStore: InMemoryTokenBackend())

        let syncedDeletedTask = ActionItem(
            id: "act_synced_deleted",
            userId: "user_1",
            sessionId: "sess_synced",
            kind: .task,
            title: "Old cloud task deleted remotely",
            status: .created
        )
        let crossAccountGhost = ActionItem(
            id: "act_other_uid",
            userId: "user_other",
            sessionId: "sess_other_unsynced",
            kind: .task,
            title: "Stale other account task",
            status: .pending
        )
        var otherSession = MeekerSession(
            id: "sess_other_unsynced",
            userId: "user_other",
            title: "Other account",
            rawText: "Other account draft"
        )
        otherSession.pendingMemorySync = true

        let baseline = store.mutate { s in
            s.cloudSettings.userId = "user_1"
            s.actionItems = [syncedDeletedTask, crossAccountGhost]
            s.sessions = [
                MeekerSession(id: "sess_synced", userId: "user_1", title: "Synced", rawText: "Synced session"),
                otherSession,
            ]
        }

        // Simulate CaptureThoughtIntent offline fallback: parse items, enqueue .create mutations,
        // mark session pendingMemorySync = true, and stamp lastLocalMutationAtISO.
        let siriSessionId = "siri_offline_1"
        let parsed = LocalFallbackParser.analyze(
            text: "Remind me to buy oat milk tomorrow",
            sessionId: siriSessionId,
            userId: baseline.cloudSettings.userId
        )
        #expect(!parsed.items.isEmpty)
        let savedAtISO = DateFormatting.isoString()
        let saved = store.applyShortcut(matching: baseline) { s in
            s.actionItems.insert(contentsOf: parsed.items, at: 0)
            for item in parsed.items {
                s.pendingMutations = OfflineMutationQueue.enqueue(
                    PendingCloudMutation(itemId: item.id, kind: .create),
                    into: s.pendingMutations
                )
            }
            var session = MeekerSession(
                id: siriSessionId,
                userId: baseline.cloudSettings.userId,
                title: "Remind me to buy oat milk tomorrow",
                rawText: "Remind me to buy oat milk tomorrow",
                liveSummary: parsed.liveSummary,
                ideasSummary: parsed.ideasSummary,
                actionItemIds: parsed.items.map(\.id),
                createdAt: savedAtISO,
                updatedAt: savedAtISO
            )
            session.pendingMemorySync = true
            s.sessions.insert(session, at: 0)
            s.lastLocalMutationAtISO = savedAtISO
        }
        #expect(saved != nil)

        let persisted = store.load()
        #expect(persisted.lastLocalMutationAtISO == savedAtISO)
        for item in parsed.items {
            #expect(persisted.pendingMutations.contains { $0.itemId == item.id && $0.kind == .create })
        }

        // Mirror MeekerTimelineProvider.refreshFromCloudIfAvailable authoritative remote merge
        // returning an empty remote action list before the app foregrounds.
        let protectedSessionIds = Set(persisted.sessions.filter {
            $0.userId == persisted.cloudSettings.userId
                && ($0.composerDraft != nil || $0.captureAnswers != nil || $0.pendingMemorySync == true)
        }.map(\.id))
        let merged = ActionSyncMerger.mergeActions(
            local: persisted.actionItems,
            remote: [],
            pendingMutations: persisted.pendingMutations,
            authoritativeRemote: true,
            protectedSessionIds: protectedSessionIds
        )
        let mergedIds = Set(merged.map(\.id))
        for item in parsed.items {
            #expect(mergedIds.contains(item.id))
        }
        #expect(!mergedIds.contains(syncedDeletedTask.id))
        #expect(!mergedIds.contains(crossAccountGhost.id))

        // Even if pendingMutations were drained/absent while pendingMemorySync is still true,
        // protectedSessionIds preserves the offline Siri items while still pruning synced deletions.
        let mergedViaSessionProtection = ActionSyncMerger.mergeActions(
            local: persisted.actionItems,
            remote: [],
            pendingMutations: [],
            authoritativeRemote: true,
            protectedSessionIds: protectedSessionIds
        )
        let sessionProtectedIds = Set(mergedViaSessionProtection.map(\.id))
        for item in parsed.items {
            #expect(sessionProtectedIds.contains(item.id))
        }
        #expect(!sessionProtectedIds.contains(syncedDeletedTask.id))
        #expect(!sessionProtectedIds.contains(crossAccountGhost.id))
    }
}
