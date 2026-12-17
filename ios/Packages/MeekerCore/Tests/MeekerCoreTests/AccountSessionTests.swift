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
}
