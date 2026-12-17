import Foundation
import Testing
@testable import MeekerCore

struct WidgetRefreshTests {
    private func settings(_ id: String = "alpha") -> CloudSettings {
        CloudSettings(serverURL: "https://timeline.invalid", userId: id, firebaseIdToken: "fixture",
                      firebaseTokenExpiresAtISO: "2099-02-01T00:00:00Z", sandboxMode: false)
    }

    @Test func onlyAnUnchangedSessionCanAdvanceAClaim() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let backend = InMemoryTokenBackend()
        let widget = SharedStore(directoryURL: folder, tokenStore: backend)
        let foreground = SharedStore(directoryURL: folder, tokenStore: backend)
        let file = folder.appendingPathComponent("meeker-state-v1.json")
        foreground.mutate {
            $0.cloudSettings = settings()
            $0.actionItems = [ActionItem(id: "work", userId: "alpha", kind: .task, title: "Original")]
            $0.pendingMutations = [PendingCloudMutation(itemId: "work", kind: .create)]
        }

        let start = widget.load()
        let claim = try #require(widget.applyWidgetRefresh(matching: start) { $0.lastWidgetCloudFetchISO = "claim" })
        #expect(claim.stateVersion == start.stateVersion + 1)
        #expect(foreground.load().lastWidgetCloudFetchISO == "claim")

        func reject(_ expected: SharedStore.PersistedState) throws {
            let bytes = try Data(contentsOf: file)
            let outcome = widget.applyWidgetRefresh(matching: expected) { _ in Issue.record("Accepted stale work") }
            #expect(outcome == nil)
            #expect(try Data(contentsOf: file) == bytes)
        }

        try reject(start)
        foreground.mutate { $0.actionItems[0].title = "Local edit" }
        try reject(claim)
        let edited = widget.load()
        foreground.mutate {
            $0.cloudSettings = settings("beta")
            $0.actionItems[0].userId = "beta"
            $0.actionItems[0].title = "Other account"
            $0.pendingMutations = [PendingCloudMutation(itemId: "work", kind: .update)]
        }
        try reject(edited)
        let replacement = foreground.load()
        #expect(replacement.actionItems.first?.title == "Other account")
        #expect(replacement.pendingMutations.first?.kind == .update)
        foreground.mutate {
            $0.cloudSettings = edited.cloudSettings
            $0.actionItems = edited.actionItems
            $0.pendingMutations = edited.pendingMutations
        }
        try reject(edited)
        var restored = widget.load()
        #expect(restored.cloudSettings == edited.cloudSettings)
        restored.stateVersion = edited.stateVersion
        #expect(!restored.matchesWidgetRefresh(edited)) // The credential namespace also changed.
    }

    @Test func keychainChangeAndLockFailureInvalidateAnOtherwiseIdenticalRevision() throws {
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? manager.removeItem(at: folder) }
        let backend = InMemoryTokenBackend()
        let store = SharedStore(directoryURL: folder, tokenStore: backend)
        store.mutate { $0.cloudSettings = settings() }
        let start = store.load()
        let file = folder.appendingPathComponent("meeker-state-v1.json")
        let bytes = try Data(contentsOf: file)
        backend.write("rotated", account: TokenAccount.firebaseIdToken)
        let rotated = store.load()
        #expect(rotated.stateVersion == start.stateVersion)
        #expect(rotated.cloudSettings.firebaseIdToken == "rotated")
        let rejected = store.applyWidgetRefresh(matching: start) { _ in Issue.record("Reused old token") }
        #expect(rejected == nil)
        #expect(backend.read(account: TokenAccount.firebaseIdToken) == "rotated")

        let lock = folder.appendingPathComponent("meeker-state-v1.lock")
        try manager.removeItem(at: lock)
        try manager.createDirectory(at: lock, withIntermediateDirectories: false)
        let unavailable = store.applyWidgetRefresh(matching: rotated) { _ in Issue.record("Unlocked write") }
        #expect(unavailable == nil)
        #expect(store.load().isReadOnlySnapshot)
        #expect(try Data(contentsOf: file) == bytes)
    }

    @Test func accountChangeAfterPreflightStopsBothRequestTypesBeforeDispatch() async throws {
        final class UnexpectedRequest: URLProtocol, @unchecked Sendable {
            override class func canInit(with request: URLRequest) -> Bool { true }
            override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
            override func startLoading() {
                Issue.record("Stale widget request reached the transport")
                client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            }
            override func stopLoading() {}
        }

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let backend = InMemoryTokenBackend()
        let foreground = SharedStore(directoryURL: folder, tokenStore: backend)
        let widget = SharedStore(directoryURL: folder, tokenStore: backend)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [UnexpectedRequest.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        foreground.mutate { $0.cloudSettings = settings() }
        let snapshot = widget.load()
        let client = MeekerAPIClient(widgetStore: widget, matching: snapshot, session: session)
        #expect(widget.load().matchesWidgetRefresh(snapshot))
        foreground.mutate { $0.cloudSettings = settings("beta") }

        do {
            _ = try await client.fetchActions()
            Issue.record("Fetched actions after a switch")
        } catch is CancellationError {}
        do {
            _ = try await client.approveAction(id: "work")
            Issue.record("Approved after a switch")
        } catch is CancellationError {}
    }

    @Test func requestPreflightChecksIdentityQueueAndExpiry() {
        let original = SharedStore.PersistedState(cloudSettings: settings("sameprefix-first"))
        #expect(original.matchesWidgetRefresh(original))
        var copy = original
        copy.cloudSettings.userId = "sameprefix-second"
        #expect(!copy.matchesWidgetRefresh(original))
        copy = original
        copy.cloudSettings.serverURL += "/replacement"
        #expect(!copy.matchesWidgetRefresh(original))
        copy = original
        copy.pendingMutations = [PendingCloudMutation(itemId: "work", kind: .dismiss)]
        #expect(!copy.matchesWidgetRefresh(original))
        for account in ["sandbox_user", "local", " "] {
            copy.cloudSettings = settings(account)
            #expect(!copy.matchesWidgetRefresh(copy))
        }
        copy = original
        let foreignSubject = Data(#"{"sub":"beta"}"#.utf8).base64EncodedString()
        copy.cloudSettings.firebaseIdToken = "header.\(foreignSubject).signature"
        #expect(!copy.matchesWidgetRefresh(copy))
        copy.cloudSettings.firebaseIdToken = nil
        #expect(!copy.matchesWidgetRefresh(copy))
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        copy = original
        copy.cloudSettings.firebaseTokenExpiresAtISO = ISO8601DateFormatter().string(from: now.addingTimeInterval(300))
        #expect(!copy.matchesWidgetRefresh(copy, now: now))
    }
}
