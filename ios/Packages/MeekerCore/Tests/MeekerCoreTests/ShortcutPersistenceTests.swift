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
}
