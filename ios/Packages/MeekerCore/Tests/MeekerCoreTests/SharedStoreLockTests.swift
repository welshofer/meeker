import Darwin
import Foundation
import Testing
@testable import MeekerCore

private struct ForbiddenCredentials: SecureTokenBackend {
    func read(account: String) -> String? {
        Issue.record("An unlocked transaction must not hydrate or migrate credentials")
        return nil
    }
    func write(_ value: String?, account: String) { Issue.record("Unlocked credential write") }
    func delete(account: String) { Issue.record("Unlocked credential deletion") }
}

// Emulate existing readable slots with a temporarily unwritable Keychain.
private struct ReadOnlyCredentials: SecureTokenBackend {
    let source: InMemoryTokenBackend
    func read(account: String) -> String? { source.read(account: account) }
    func write(_ value: String?, account: String) {}
    func delete(account: String) {}
}

struct SharedStoreLockTests {
    @Test func interruptedAccountReplacementCannotReopenPreviousCredentials() {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? manager.removeItem(at: directory) }
        let backend = InMemoryTokenBackend()
        let store = SharedStore(directoryURL: directory, tokenStore: backend)
        store.mutate { $0.cloudSettings = CloudSettings(userId: "one", firebaseIdToken: "original") }
        let blocked = SharedStore(directoryURL: directory, tokenStore: ReadOnlyCredentials(source: backend))
        #expect(blocked.load().cloudSettings.firebaseIdToken == "original")
        blocked.mutate { $0.cloudSettings = CloudSettings(userId: "two", firebaseIdToken: "replacement") }
        let fresh = store.load().cloudSettings
        #expect(fresh.userId == "two")
        #expect(fresh.firebaseIdToken == nil)
        #expect(backend.read(account: TokenAccount.firebaseIdToken) == "original")
        store.mutate { $0.cloudSettings.firebaseIdToken = "replacement" }
        #expect(store.load().cloudSettings.firebaseIdToken == "replacement")
    }

    @Test func interruptedSyscallsRetryButPermanentErrorsReturn() {
        var attempts = 0
        let fd = SharedStore.retryInterrupted {
            attempts += 1
            if attempts == 1 { errno = EINTR; return -1 }
            return 12
        }
        #expect(fd == 12 && attempts == 2)
        let denied = SharedStore.retryInterrupted {
            attempts += 1
            errno = EACCES
            return -1
        }
        #expect(denied == -1 && attempts == 3)
    }

    @Test func unavailableLockSkipsTheEntireTransactionIncludingLegacyMigration() throws {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? manager.removeItem(at: directory) }
        let store = SharedStore(directoryURL: directory, tokenStore: ForbiddenCredentials())
        let lock = directory.appendingPathComponent("meeker-state-v1.lock")
        let file = directory.appendingPathComponent("meeker-state-v1.json")
        try manager.createDirectory(at: lock, withIntermediateDirectories: false)
        let task = ActionItem(id: "sketch", kind: .task, title: "Sketch the garden")
        var snapshot = SharedStore.PersistedState(actionItems: [task], widgetFilter: .all, stateVersion: 28)
        snapshot.preferences.autonomyMode = .manual
        snapshot.cloudSettings = CloudSettings(userId: "fixture", firebaseIdToken: "first", firebaseRefreshToken: "second",
                                              googleAccessToken: "third", googleRefreshToken: "fourth")
        let raw = try JSONEncoder().encode(snapshot)
        try raw.write(to: file)
        let visible = store.load()
        #expect(visible.isReadOnlySnapshot)
        #expect(visible.cloudSettings.firebaseIdToken == nil && visible.cloudSettings.firebaseRefreshToken == nil)
        #expect(visible.cloudSettings.googleAccessToken == nil && visible.cloudSettings.googleRefreshToken == nil)
        #expect(visible.actionItems.first?.title == task.title)
        let result = store.mutate { _ in Issue.record("Mutation ran without a lock") }
        #expect(result.isReadOnlySnapshot && result.stateVersion == 28)
        #expect(store.seedStarterDataIfNeeded().isReadOnlySnapshot)
        #expect(store.toggleTaskCompletion(itemId: task.id) == nil)
        #expect(store.togglePin(itemId: task.id) == nil)
        #expect(store.dismissActionLocally(itemId: task.id) == nil)
        #expect(store.snoozeTask(itemId: task.id) == nil)
        #expect(store.approveActionLocally(itemId: task.id) == nil)
        #expect(store.cycleWidgetFilter() == .all)
        #expect(store.cycleAutonomyMode() == .manual)
        #expect(try Data(contentsOf: file) == raw)

        try manager.removeItem(at: lock)
        let backend = InMemoryTokenBackend()
        let restored = SharedStore(directoryURL: directory, tokenStore: backend)
        let writable = restored.load()
        #expect(!writable.isReadOnlySnapshot)
        #expect(writable.cloudSettings.firebaseIdToken == "first")
        #expect(backend.read(account: TokenAccount.googleRefreshToken) == "fourth")
        let cleaned = try JSONDecoder().decode(SharedStore.PersistedState.self, from: Data(contentsOf: file))
        #expect(cleaned.cloudSettings.firebaseIdToken == nil && cleaned.cloudSettings.googleRefreshToken == nil)
        #expect(restored.toggleTaskCompletion(itemId: task.id)?.status == .completed)
        #expect(restored.load().stateVersion == 29)
    }

    @Test func failedWriteDoesNotDeleteTheActiveCredentialSlots() throws {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? manager.removeItem(at: directory) }
        let backend = InMemoryTokenBackend()
        let store = SharedStore(directoryURL: directory, tokenStore: backend)
        let file = directory.appendingPathComponent("meeker-state-v1.json")
        let original = directory.appendingPathComponent("prior.json")
        let first = store.mutate { $0.cloudSettings = CloudSettings(userId: "one", firebaseIdToken: "existing") }
        #expect(!first.isReadOnlySnapshot)
        let denied = store.mutate { state in
            do {
                try manager.moveItem(at: file, to: original)
                try manager.createDirectory(at: file, withIntermediateDirectories: false)
            } catch { Issue.record("Unable to simulate a failed write") }
            state.cloudSettings = CloudSettings(suppressAutoCloudIdentityRestore: true)
        }
        #expect(denied.isReadOnlySnapshot)
        #expect(backend.read(account: TokenAccount.firebaseIdToken) == "existing")
        #expect(store.load().isReadOnlySnapshot)
        try manager.removeItem(at: file)
        try manager.moveItem(at: original, to: file)
        #expect(store.load().cloudSettings.firebaseIdToken == "existing")
        let saved = store.mutate { $0.cloudSettings = CloudSettings(suppressAutoCloudIdentityRestore: true) }
        #expect(!saved.isReadOnlySnapshot && saved.stateVersion == first.stateVersion + 1)
        #expect(backend.read(account: TokenAccount.firebaseIdToken) == nil)
    }

    @Test func separateInstancesSerializeEdits() async {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? manager.removeItem(at: directory) }
        let backend = InMemoryTokenBackend()
        await withTaskGroup(of: Void.self) { group in
            for index in 1...24 {
                group.addTask {
                    let instance = SharedStore(directoryURL: directory, tokenStore: backend)
                    let row = ActionItem(kind: .task, title: String(index))
                    let saved = instance.mutate { $0.actionItems.append(row) }
                    #expect(!saved.isReadOnlySnapshot)
                }
            }
        }
        let result = SharedStore(directoryURL: directory, tokenStore: backend).load()
        #expect(result.stateVersion == 24)
        #expect(Set(result.actionItems.map(\.title)) == Set((1...24).map { String($0) }))
    }
}
