import Foundation
import Testing
@testable import MeekerCore

private final class StickyCredentials: SecureTokenBackend, @unchecked Sendable {
    let storage = InMemoryTokenBackend()
    func read(account: String) -> String? { storage.read(account: account) }
    func write(_ value: String?, account: String) {
        if let value { storage.write(value, account: account) }
    }
    func delete(account: String) {} // Simulate a failed Keychain deletion.
}

struct AccountSessionTests {
    @Test func delayedCredentialResponseCannotSurviveSignOutAndReentry() async {
        var session = AccountSession()
        var settings = CloudSettings(userId: "first")
        let request = session.request(for: settings)
        #expect(session.accepts(request, in: settings))
        let delayed = Task { await Task.yield(); return request }
        settings.userId = "second"
        #expect(!session.accepts(request, in: settings))
        settings.userId = "first"
        session.invalidate()
        let old = await delayed.value
        #expect(!session.accepts(old, in: settings))
        let current = session.request(for: settings)
        #expect(session.accepts(current, in: settings))
        settings.serverURL = "https://example.invalid"
        #expect(!session.accepts(current, in: settings))
    }

    @Test func cancelledCredentialRequestIsIgnored() async {
        let session = AccountSession()
        let settings = CloudSettings()
        let request = session.request(for: settings)
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return session.accepts(request, in: settings)
        }
        let accepted = await cancelled.value
        #expect(!accepted)
    }

    @Test func staleSlotsStayIsolatedAfterLogoutEvenWhenRemovalFails() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let backend = StickyCredentials()
        func open() -> SharedStore { SharedStore(directoryURL: dir, tokenStore: backend) }
        open().mutate {
            $0.cloudSettings = CloudSettings(userId: "first", firebaseIdToken: "old-id",
                firebaseRefreshToken: "old-refresh", googleAccessToken: "old-google", googleRefreshToken: "old-key")
        }
        #expect(open().load().cloudSettings.googleRefreshToken == "old-key")
        let signedOut = open().mutate {
            $0.cloudSettings.userId = "sandbox_user"
            $0.cloudSettings.suppressAutoCloudIdentityRestore = true
        }
        #expect(backend.read(account: TokenAccount.googleRefreshToken) == "old-key")
        #expect(signedOut.cloudSettings.googleAccessToken == nil)
        let loaded = open().load().cloudSettings
        #expect(loaded.googleRefreshToken == nil && loaded.googleAccessToken == nil)
        #expect(loaded.firebaseRefreshToken == nil && loaded.firebaseIdToken == nil)

        open().mutate {
            $0.cloudSettings = CloudSettings(userId: "anonymous", firebaseIdToken: "guest-id",
                firebaseRefreshToken: "guest-key", suppressAutoCloudIdentityRestore: true)
        }
        let guest = open().load().cloudSettings
        #expect(guest.firebaseRefreshToken == "guest-key")
        #expect(guest.googleRefreshToken == nil)
        open().mutate {
            $0.cloudSettings = CloudSettings(userId: "second", firebaseIdToken: "new-id",
                firebaseRefreshToken: "new-firebase", googleAccessToken: "new-access", googleRefreshToken: "new-key")
        }
        let current = open().load().cloudSettings
        #expect(current.googleRefreshToken == "new-key")
        #expect(current.firebaseIdToken == "new-id")
        let json = try String(contentsOf: dir.appendingPathComponent("meeker-state-v1.json"), encoding: .utf8)
        #expect(!json.contains("old-key") && !json.contains("new-key") && !json.contains("new-firebase"))
    }

    @Test func signedOutLegacyFileCannotReintroduceTokens() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let backend = InMemoryTokenBackend()
        let store = SharedStore(directoryURL: dir, tokenStore: backend)
        let legacy = SharedStore.PersistedState(cloudSettings: CloudSettings(
            googleRefreshToken: "legacy-secret", suppressAutoCloudIdentityRestore: true))
        let url = dir.appendingPathComponent("meeker-state-v1.json")
        try JSONEncoder().encode(legacy).write(to: url)
        #expect(store.load().cloudSettings.googleRefreshToken == nil)
        #expect(backend.read(account: TokenAccount.googleRefreshToken) == nil)
        let scrubbed = try String(contentsOf: url, encoding: .utf8)
        #expect(!scrubbed.contains("legacy-secret"))
    }

    @Test func accountBoundaryCleanupPurgesOnlyMeekerTransientAudioAndGuardsReadOnlySignOut() throws {
        #expect(!AccountBoundaryCleanup.shouldPurgeAccountSurfaces(isReadOnlySnapshot: true))
        #expect(AccountBoundaryCleanup.shouldPurgeAccountSurfaces(isReadOnlySnapshot: false))

        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("meeker-audio-cleanup-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }

        let captureWav = dir.appendingPathComponent("meeker_capture_abc123.wav")
        let meetingWav = dir.appendingPathComponent("meeker_mtg_chunk_01.WAV")
        let unrelatedWav = dir.appendingPathComponent("user_recording.wav")
        let unrelatedJson = dir.appendingPathComponent("meeker_capture_notes.json")
        let nestedDir = dir.appendingPathComponent("meeker_capture_subdir.wav", isDirectory: true)
        let symlinkWav = dir.appendingPathComponent("meeker_capture_symlink.wav")

        try Data("pcm".utf8).write(to: captureWav)
        try Data("pcm".utf8).write(to: meetingWav)
        try Data("keep".utf8).write(to: unrelatedWav)
        try Data("{}".utf8).write(to: unrelatedJson)
        try fm.createDirectory(at: nestedDir, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: symlinkWav, withDestinationURL: unrelatedWav)

        let removed = AccountBoundaryCleanup.purgeTransientAudioFiles(in: dir, fileManager: fm)
        #expect(removed == 2)
        #expect(!fm.fileExists(atPath: captureWav.path))
        #expect(!fm.fileExists(atPath: meetingWav.path))

        // Negative controls: unrelated WAVs, non-WAV files, symlinks, and directories remain untouched
        #expect(fm.fileExists(atPath: unrelatedWav.path))
        #expect(fm.fileExists(atPath: unrelatedJson.path))
        #expect(fm.fileExists(atPath: nestedDir.path))
        #expect(fm.fileExists(atPath: symlinkWav.path))
    }

    @Test func orphanAudioPruningRemovesOnlyStaleMeekerWavsAndPreservesActiveOrUnrelatedFiles() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("meeker-audio-orphan-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }

        let now = Date(timeIntervalSince1970: 1_800_100_000)
        let staleDate = now.addingTimeInterval(-90_000) // 25h old (> 24h)
        let freshDate = now.addingTimeInterval(-300)    // 5m old (< 24h)

        let staleMeeting = dir.appendingPathComponent("meeker_mtg_chunk_old.wav")
        let staleCapture = dir.appendingPathComponent("meeker_capture_old.wav")
        let freshMeeting = dir.appendingPathComponent("meeker_mtg_chunk_active.wav")
        let staleUnrelated = dir.appendingPathComponent("user_recording.wav")
        let staleSymlink = dir.appendingPathComponent("meeker_mtg_chunk_link.wav")

        for url in [staleMeeting, staleCapture, freshMeeting, staleUnrelated] {
            try Data("pcm".utf8).write(to: url)
        }
        try fm.createSymbolicLink(at: staleSymlink, withDestinationURL: staleUnrelated)

        try fm.setAttributes([.modificationDate: staleDate], ofItemAtPath: staleMeeting.path)
        try fm.setAttributes([.modificationDate: staleDate], ofItemAtPath: staleCapture.path)
        try fm.setAttributes([.modificationDate: freshDate], ofItemAtPath: freshMeeting.path)
        try fm.setAttributes([.modificationDate: staleDate], ofItemAtPath: staleUnrelated.path)

        // Negative control: invalid/non-finite age thresholds must never delete anything.
        #expect(AccountBoundaryCleanup.purgeTransientAudioFiles(in: dir, olderThanSeconds: .nan, now: now, fileManager: fm) == 0)
        #expect(AccountBoundaryCleanup.purgeTransientAudioFiles(in: dir, olderThanSeconds: -10, now: now, fileManager: fm) == 0)

        let pruned = AccountBoundaryCleanup.purgeTransientAudioFiles(
            in: dir,
            olderThanSeconds: 86_400,
            now: now,
            fileManager: fm
        )
        #expect(pruned == 2)
        #expect(!fm.fileExists(atPath: staleMeeting.path))
        #expect(!fm.fileExists(atPath: staleCapture.path))

        // Negative controls: active <24h chunk, stale unrelated WAV, and symlink remain intact.
        #expect(fm.fileExists(atPath: freshMeeting.path))
        #expect(fm.fileExists(atPath: staleUnrelated.path))
        #expect(fm.fileExists(atPath: staleSymlink.path))
    }

    @Test func matchesAllowsSameAccountCancellationWhileAcceptsRejectsIt() async {
        var session = AccountSession()
        var settings = CloudSettings(serverURL: "https://example.invalid", userId: "acct-a")
        let request = session.request(for: settings)

        let sameAccountCancelled = Task { [session, settings] in
            withUnsafeCurrentTask { $0?.cancel() }
            return (
                matches: session.matches(request, in: settings),
                accepts: session.accepts(request, in: settings)
            )
        }
        let sameAccountResult = await sameAccountCancelled.value
        #expect(sameAccountResult.matches)
        #expect(!sameAccountResult.accepts)

        settings.userId = "acct-b"
        #expect(!session.matches(request, in: settings))

        settings.userId = "acct-a"
        settings.serverURL = "https://other.invalid"
        #expect(!session.matches(request, in: settings))

        settings.serverURL = "https://example.invalid"
        session.invalidate()
        #expect(!session.matches(request, in: settings))
    }

    @Test func optimisticStudioRollbackBlockedAcrossAccountBoundaries() {
        var session = AccountSession()
        var settings = CloudSettings(serverURL: "https://example.invalid", userId: "acct-a")
        let request = session.request(for: settings)

        // Baseline: unchanged session with active item allows rollback.
        #expect(AccountBoundaryCleanup.shouldRollbackOptimisticStudioMutation(
            session: session,
            request: request,
            settings: settings,
            previousItemID: "item-1",
            currentItemStatus: .pending
        ))

        // Changed userId blocks rollback even if generation has not yet invalidated.
        var switchedUser = settings
        switchedUser.userId = "acct-b"
        #expect(!AccountBoundaryCleanup.shouldRollbackOptimisticStudioMutation(
            session: session,
            request: request,
            settings: switchedUser,
            previousItemID: "item-1",
            currentItemStatus: .pending
        ))

        // Changed serverURL blocks rollback.
        var switchedServer = settings
        switchedServer.serverURL = "https://other.invalid"
        #expect(!AccountBoundaryCleanup.shouldRollbackOptimisticStudioMutation(
            session: session,
            request: request,
            settings: switchedServer,
            previousItemID: "item-1",
            currentItemStatus: .pending
        ))

        // Invalidated generation on sign-out blocks rollback.
        session.invalidate()
        settings.userId = "sandbox_user"
        #expect(!AccountBoundaryCleanup.shouldRollbackOptimisticStudioMutation(
            session: session,
            request: request,
            settings: settings,
            previousItemID: "item-1",
            currentItemStatus: .pending
        ))

        // Re-signing in as the same user after invalidate still has a new generation and blocks rollback.
        settings.userId = "acct-a"
        #expect(!AccountBoundaryCleanup.shouldRollbackOptimisticStudioMutation(
            session: session,
            request: request,
            settings: settings,
            previousItemID: "item-1",
            currentItemStatus: .pending
        ))
    }

    @Test func optimisticStudioRollbackBlockedForDismissedUndoneOrPurgedItems() {
        let session = AccountSession()
        let settings = CloudSettings(serverURL: "https://example.invalid", userId: "acct-a")
        let request = session.request(for: settings)

        #expect(!AccountBoundaryCleanup.shouldRollbackOptimisticStudioMutation(
            session: session,
            request: request,
            settings: settings,
            previousItemID: "item-1",
            currentItemStatus: .dismissed
        ))
        #expect(!AccountBoundaryCleanup.shouldRollbackOptimisticStudioMutation(
            session: session,
            request: request,
            settings: settings,
            previousItemID: "item-1",
            currentItemStatus: .undone
        ))
        #expect(!AccountBoundaryCleanup.shouldRollbackOptimisticStudioMutation(
            session: session,
            request: request,
            settings: settings,
            previousItemID: "item-1",
            currentItemStatus: nil
        ))

        // Even when previousItemID is nil, an explicit .dismissed/.undone tombstone blocks rollback.
        #expect(!AccountBoundaryCleanup.shouldRollbackOptimisticStudioMutation(
            session: session,
            request: request,
            settings: settings,
            previousItemID: nil,
            currentItemStatus: .dismissed
        ))
        #expect(!AccountBoundaryCleanup.shouldRollbackOptimisticStudioMutation(
            session: session,
            request: request,
            settings: settings,
            previousItemID: nil,
            currentItemStatus: .undone
        ))
    }

    @Test func optimisticStudioRollbackAllowedForSameAccountActiveItemsReportOnlyAndCancelledTask() async {
        let session = AccountSession()
        let settings = CloudSettings(serverURL: "https://example.invalid", userId: "acct-a")
        let request = session.request(for: settings)

        for activeStatus: ActionItemStatus in [.pending, .scheduled, .created, .completed, .failed] {
            #expect(AccountBoundaryCleanup.shouldRollbackOptimisticStudioMutation(
                session: session,
                request: request,
                settings: settings,
                previousItemID: "item-1",
                currentItemStatus: activeStatus
            ))
        }

        // Report-only optimistic update (no previously existing ActionItem).
        #expect(AccountBoundaryCleanup.shouldRollbackOptimisticStudioMutation(
            session: session,
            request: request,
            settings: settings,
            previousItemID: nil,
            currentItemStatus: nil
        ))

        // Cancelled task on the same unchanged AccountSession still allows rollback while accepts() stays false.
        let cancelledDecision = await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            let accepts = session.accepts(request, in: settings)
            let matches = session.matches(request, in: settings)
            let activeRollback = AccountBoundaryCleanup.shouldRollbackOptimisticStudioMutation(
                session: session,
                request: request,
                settings: settings,
                previousItemID: "item-1",
                currentItemStatus: .pending
            )
            let reportOnlyRollback = AccountBoundaryCleanup.shouldRollbackOptimisticStudioMutation(
                session: session,
                request: request,
                settings: settings,
                previousItemID: nil,
                currentItemStatus: nil
            )
            return (accepts: accepts, matches: matches, activeRollback: activeRollback, reportOnlyRollback: reportOnlyRollback)
        }.value

        #expect(!cancelledDecision.accepts)
        #expect(cancelledDecision.matches)
        #expect(cancelledDecision.activeRollback)
        #expect(cancelledDecision.reportOnlyRollback)
    }
}
