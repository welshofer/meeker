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

    @Test func corruptJSONIsQuarantinedReadOnlyAndNeverOverwritten() throws {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? manager.removeItem(at: directory) }
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)

        let backend = InMemoryTokenBackend()
        backend.write("existing-token", account: TokenAccount.firebaseIdToken)
        let store = SharedStore(directoryURL: directory, tokenStore: backend)

        // Fresh directory (ENOENT) remains writable on first launch.
        let fresh = store.load()
        #expect(!fresh.isReadOnlySnapshot)
        #expect(!fresh.isCorruptSnapshot)

        let stateURL = directory.appendingPathComponent("meeker-state-v1.json")
        let corruptBytes = Data("{truncated-json-payload-with-user-data".utf8)
        try corruptBytes.write(to: stateURL)

        let loaded = store.load()
        #expect(loaded.isReadOnlySnapshot)
        #expect(loaded.isCorruptSnapshot)

        // Mutations must refuse to overwrite the corrupt file.
        var transformRan = false
        let mutated = store.mutate { state in
            transformRan = true
            state.sessions.append(MeekerSession(id: "overwrite", rawText: "Should not persist"))
        }
        #expect(!transformRan)
        #expect(mutated.isReadOnlySnapshot)
        #expect(mutated.isCorruptSnapshot)
        #expect(try Data(contentsOf: stateURL) == corruptBytes)

        // A quarantine backup file exists beside meeker-state-v1.json with identical corrupt bytes.
        let entries = try manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        let quarantined = entries.filter {
            $0.lastPathComponent.hasPrefix("meeker-state-v1.corrupt-") && $0.pathExtension == "json"
        }
        #expect(quarantined.count == 1)
        #expect(try Data(contentsOf: try #require(quarantined.first)) == corruptBytes)

        // Repeated loads do not spam duplicate quarantine copies for the same corrupt bytes.
        _ = store.load()
        let entriesAfterSecondLoad = try manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        let quarantinedAfterSecondLoad = entriesAfterSecondLoad.filter {
            $0.lastPathComponent.hasPrefix("meeker-state-v1.corrupt-") && $0.pathExtension == "json"
        }
        #expect(quarantinedAfterSecondLoad.count == 1)
        #expect(backend.read(account: TokenAccount.firebaseIdToken) == "existing-token")
    }

    @Test func mutateIfAccountMatchesRejectsAccountSwitchSignOutAndReadOnlyStore() throws {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? manager.removeItem(at: directory) }
        let backend = InMemoryTokenBackend()
        let store = SharedStore(directoryURL: directory, tokenStore: backend)

        let stateA = store.mutate {
            $0.cloudSettings = CloudSettings(
                serverURL: "https://meeker.example.run.app/",
                userId: "user_a",
                firebaseIdToken: "tok_a"
            )
        }
        let keyA = AccountSession.key(for: stateA.cloudSettings)
        #expect(!keyA.isEmpty)

        // Matching account succeeds and writes.
        let accepted = store.mutateIfAccountMatches(expectedAccountKey: keyA) { state in
            state.actionItems.append(ActionItem(id: "a1", kind: .task, title: "User A task"))
        }
        #expect(accepted)
        #expect(store.load().actionItems.map(\.id) == ["a1"])

        // Switching accounts causes writes fenced to User A to be rejected without mutating disk.
        let stateB = store.mutate {
            $0.cloudSettings = CloudSettings(
                serverURL: "https://meeker.example.run.app",
                userId: "user_b",
                firebaseIdToken: "tok_b"
            )
            $0.actionItems = []
        }
        let versionB = stateB.stateVersion
        let rejectedAfterSwitch = store.mutateIfAccountMatches(expectedAccountKey: keyA) { state in
            state.actionItems.append(ActionItem(id: "stale_a", kind: .task, title: "Leaked from A"))
        }
        #expect(!rejectedAfterSwitch)
        let afterReject = store.load()
        #expect(afterReject.stateVersion == versionB)
        #expect(afterReject.actionItems.isEmpty)

        // Signing out rejects User B's previous active key.
        let keyB = AccountSession.key(for: stateB.cloudSettings)
        let signedOut = store.mutate {
            $0.cloudSettings.userId = "sandbox_user"
            $0.cloudSettings.suppressAutoCloudIdentityRestore = true
        }
        let rejectedAfterSignOut = store.mutateIfAccountMatches(expectedAccountKey: keyB) { state in
            state.actionItems.append(ActionItem(id: "stale_b", kind: .task, title: "Leaked after sign-out"))
        }
        #expect(!rejectedAfterSignOut)
        #expect(store.load().stateVersion == signedOut.stateVersion)

        // Corrupt/read-only snapshot also rejects mutateIfAccountMatches.
        let signedOutKey = AccountSession.key(for: signedOut.cloudSettings)
        let stateURL = directory.appendingPathComponent("meeker-state-v1.json")
        try Data("{corrupt".utf8).write(to: stateURL)
        let rejectedOnCorrupt = store.mutateIfAccountMatches(expectedAccountKey: signedOutKey) { state in
            state.actionItems.append(ActionItem(id: "nope", kind: .task, title: "Nope"))
        }
        #expect(!rejectedOnCorrupt)
        #expect(try Data(contentsOf: stateURL) == Data("{corrupt".utf8))
    }

    @Test func recoverFromCorruptSnapshotQuarantinesAndRestoresWritableStore() throws {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? manager.removeItem(at: directory) }
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)

        let store = SharedStore(directoryURL: directory, tokenStore: InMemoryTokenBackend())
        let stateURL = directory.appendingPathComponent("meeker-state-v1.json")
        let corruptBytes = Data("{truncated-corrupt".utf8)
        try corruptBytes.write(to: stateURL)

        let blocked = store.load()
        #expect(blocked.isReadOnlySnapshot)
        #expect(blocked.isCorruptSnapshot)

        let recovered = store.recoverFromCorruptSnapshot()
        #expect(!recovered.isReadOnlySnapshot)
        #expect(!recovered.isCorruptSnapshot)

        // Quarantine copy is preserved beside the newly writable store.
        let entries = try manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        let quarantined = entries.filter {
            $0.lastPathComponent.hasPrefix("meeker-state-v1.corrupt-") && $0.pathExtension == "json"
        }
        #expect(quarantined.count == 1)
        #expect(try Data(contentsOf: try #require(quarantined.first)) == corruptBytes)

        let written = store.mutate { $0.actionItems.append(ActionItem(id: "ok", kind: .task, title: "Recovered")) }
        #expect(!written.isReadOnlySnapshot)
        #expect(store.load().actionItems.map(\.id) == ["ok"])
    }

    @Test func unicodeCaseFoldingCaptionDoesNotCrashAndAudioChunkerRespectsDurationCap() {
        // Turkish capital dotted I (\u{0130}) expands on lowercased() in Swift; must not trap.
        let caption = "Istanbul (\u{0130}stanbul Report)"
        let cleaned = ResearchMarkdownHTMLConverter.sanitizeFigureCaption(caption, sourceNote: "i\u{0307}stanbul report")
        #expect(!cleaned.isEmpty)

        // 75 seconds of 16 kHz mono 16-bit PCM = 2.4 MB (< 6 MB byte cap), must split by 50s duration cap.
        let pcm75s = Data(repeating: 0x01, count: 75 * 16_000 * 2)
        let wav = AudioChunker.makeSyntheticPCM16WAV(sampleRate: 16_000, pcmPayload: pcm75s)
        let chunks = AudioChunker.splitWAV(wav)
        #expect(chunks.count == 2)

        // Duplicate ActionItem IDs must not crash computeDivergentMutationsToPush.
        let dupA = ActionItem(id: "dup1", kind: .task, title: "A", status: .completed, updatedAt: "2026-12-19T00:00:01Z")
        let dupB = ActionItem(id: "dup1", kind: .task, title: "B", status: .completed, updatedAt: "2026-12-19T00:00:02Z")
        let remote = ActionItem(id: "dup1", kind: .task, title: "A", status: .pending, updatedAt: "2026-12-19T00:00:00Z")
        let pushes = ActionSyncMerger.computeDivergentMutationsToPush(merged: [dupA, dupB], remote: [remote])
        #expect(pushes.count == 1)
    }

    @Test func resolvedAppGroupIdentifierSupportsMacCatalystTeamPrefixAndSafeFallbacks() {
        #expect(SharedStore.resolvedAppGroupIdentifier(infoDictionary: nil) == "group.com.meeker.shared")
        #expect(SharedStore.resolvedAppGroupIdentifier(infoDictionary: [
            SharedStore.appGroupInfoKey: "QGNJVQUKK7.group.com.meeker.shared"
        ]) == "QGNJVQUKK7.group.com.meeker.shared")
        // Unexpanded build settings or empty team prefix must fall back safely.
        #expect(SharedStore.resolvedAppGroupIdentifier(infoDictionary: [
            SharedStore.appGroupInfoKey: "$(DEVELOPMENT_TEAM).group.com.meeker.shared"
        ]) == "group.com.meeker.shared")
        #expect(SharedStore.resolvedAppGroupIdentifier(infoDictionary: [
            SharedStore.appGroupInfoKey: ".group.com.meeker.shared"
        ]) == "group.com.meeker.shared")
        #expect(SharedStore.resolvedAppGroupIdentifier(infoDictionary: [
            SharedStore.appGroupInfoKey: "com.attacker.other"
        ]) == "group.com.meeker.shared")
    }
}
