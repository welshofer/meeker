import Foundation
import Security
import Testing
@testable import MeekerCore

// Synchronous, per-test fixtures. No calls to the user's real credential store.
private final class TestItems: KeychainItems, @unchecked Sendable {
    var storage: [String: Data] = [:]
    var locked = false
    var collide = false
    var denyInsert = false
    var unexpectedGroup = false
    var probes = 0
    var lookups = 0
    var writes = 0
    var removals: [String] = []

    func group(_ query: [String: Any]) -> String? { query[kSecAttrAccessGroup as String] as? String }

    func lookup(_ query: [String: Any]) -> (OSStatus, [String: Any]?) {
        lookups += 1
        if locked && group(query) != nil { return (errSecInteractionNotAllowed, nil) }
        guard let key = group(query) ?? storage.keys.first, let data = storage[key] else {
            return (errSecItemNotFound, nil)
        }
        let returned = unexpectedGroup && key == "shared" ? "other" : key
        return (errSecSuccess, [kSecAttrAccessGroup as String: returned, kSecValueData as String: data])
    }

    func update(_ query: [String: Any], values: [String: Any]) -> OSStatus {
        writes += 1
        if locked { return errSecInteractionNotAllowed }
        guard let key = group(query), storage[key] != nil else { return errSecItemNotFound }
        storage[key] = values[kSecValueData as String] as? Data
        return errSecSuccess
    }

    func add(_ values: [String: Any]) -> OSStatus {
        writes += 1
        guard let key = group(values) else { return errSecParam }
        if denyInsert { return errSecMissingEntitlement }
        if collide {
            storage[key] = Data("concurrent".utf8)
            return errSecDuplicateItem
        }
        if locked { return errSecInteractionNotAllowed }
        storage[key] = values[kSecValueData as String] as? Data
        return errSecSuccess
    }

    func remove(_ query: [String: Any]) -> OSStatus {
        removals.append(group(query) ?? "all")
        if let key = group(query) { storage[key] = nil } else { storage.removeAll() }
        return errSecSuccess
    }

    func store() -> KeychainTokenBackend {
        KeychainTokenBackend(service: "test", accessGroup: "shared", items: self)
    }
}

struct KeychainReplacementTests {
    @Test func failedReplacementLeavesOriginalReadableAndRetryable() {
        let items = TestItems()
        items.storage["shared"] = Data("original".utf8)
        let store = items.store()
        items.locked = true
        store.write("fresh", account: "test")
        #expect(items.writes == 1)
        #expect(items.removals.isEmpty)
        items.locked = false
        #expect(items.store().read(account: "test") == "original")
        store.write("fresh", account: "test")
        store.write("fresh", account: "test")
        #expect(items.writes == 2)
        #expect(items.store().read(account: "test") == "fresh")
    }

    @Test func failedReadNeverRevivesLegacyOrClearsOnUnrelatedSave() {
        let items = TestItems()
        items.storage["legacy"] = Data("old".utf8)
        items.locked = true
        let store = items.store()
        #expect(store.read(account: "test") == nil)
        store.write(nil, account: "test")
        #expect(items.removals.isEmpty)
        items.locked = false
        #expect(store.read(account: "test") == "old")
        #expect(items.removals == ["legacy"])
        #expect(items.store().read(account: "test") == "old")
        store.delete(account: "test")
        #expect(items.storage.isEmpty)
    }

    @Test func insertRaceRetriesReplacementButMigrationRespectsWinner() {
        let items = TestItems()
        items.collide = true
        items.store().write("fresh", account: "test")
        #expect(items.store().read(account: "test") == "fresh")
        items.storage = ["legacy": Data("old".utf8)]
        #expect(items.store().read(account: "test") == "concurrent")
        #expect(items.removals.isEmpty)
    }

    @Test func probeFailureDoesNotBroadenQueriesOrStickForTheProcessLifetime() {
        let items = TestItems()
        items.storage["legacy"] = Data("old".utf8)
        let store = KeychainTokenBackend(service: "test", accessGroup: nil, items: items) { _ in
            items.probes += 1
            return items.probes < 3 ? nil : "shared"
        }
        #expect(store.read(account: "test") == nil)
        store.write("fresh", account: "test")
        #expect(items.lookups == 0 && items.writes == 0 && items.removals.isEmpty)
        #expect(store.read(account: "test") == "old")
        #expect(store.read(account: "test") == "old")
        #expect(items.probes == 3)
        #expect(items.removals == ["legacy"])
    }

    @Test func unavailableMigrationKeepsSourceWithoutReturningIt() {
        let items = TestItems()
        items.storage["legacy"] = Data("old".utf8)
        items.denyInsert = true
        let store = items.store()
        #expect(store.read(account: "test") == nil)
        store.write(nil, account: "test")
        #expect(items.removals.isEmpty)
        items.denyInsert = false
        #expect(store.read(account: "test") == "old")
        #expect(items.removals == ["legacy"])
    }

    @Test func migrationVerifiesTheDestinationGroupBeforeCleaningUp() {
        let items = TestItems()
        items.storage["legacy"] = Data("old".utf8)
        items.unexpectedGroup = true
        let store = items.store()
        #expect(store.read(account: "test") == nil)
        // The new slot exists now, but a direct read must still check its group.
        #expect(items.storage["shared"] != nil)
        #expect(store.read(account: "test") == nil)
        #expect(items.removals.isEmpty)
        store.delete(account: "test")
        #expect(items.removals == ["shared"])
        #expect(items.storage.keys.sorted() == ["legacy"])
    }

    // MARK: - SEC-1: iCloud Keychain Identity Restore Staging & Commit Gate

    private static func makeJWT(payload: [String: Any]) throws -> String {
        let headerData = try JSONSerialization.data(withJSONObject: ["alg": "RS256", "typ": "JWT"])
        let bodyData = try JSONSerialization.data(withJSONObject: payload)
        let b64: (Data) -> String = {
            $0.base64EncodedString()
                .replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
        }
        return "\(b64(headerData)).\(b64(bodyData)).sig"
    }

    @Test("SEC-1: restore staging fails closed on missing, empty, or anonymous sign_in_provider and UID mismatches")
    func icloudRestoreStagingFailsClosedOnProviderAndUserId() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let exp = Int(now.addingTimeInterval(1800).timeIntervalSince1970)
        let current = CloudSettings(
            serverURL: "http://127.0.0.1:8080",
            userId: "anon-guest-1",
            sandboxMode: true
        )
        let session = AccountSession()
        let request = session.request(for: current)
        let synced = CloudIdentitySyncRecord(
            userId: "uid-verified-1",
            userEmail: "alex@example.com",
            userDisplayName: "Alex",
            firebaseRefreshToken: "fb-refresh-synced",
            googleRefreshToken: "g-refresh-synced",
            serverURL: "https://meeker.example.run.app"
        )

        // Negative control cases: nil, missing, empty, whitespace, anonymous, malformed JWTs.
        let missingFirebaseClaimJWT = try Self.makeJWT(payload: ["user_id": "uid-verified-1", "exp": exp])
        let missingProviderJWT = try Self.makeJWT(payload: ["user_id": "uid-verified-1", "exp": exp, "firebase": [:]])
        let emptyProviderJWT = try Self.makeJWT(payload: [
            "user_id": "uid-verified-1",
            "exp": exp,
            "firebase": ["sign_in_provider": ""],
        ])
        let whitespaceProviderJWT = try Self.makeJWT(payload: [
            "user_id": "uid-verified-1",
            "exp": exp,
            "firebase": ["sign_in_provider": "   "],
        ])
        let anonymousJWT = try Self.makeJWT(payload: [
            "user_id": "uid-verified-1",
            "exp": exp,
            "firebase": ["sign_in_provider": "anonymous"],
        ])
        let uppercaseAnonymousJWT = try Self.makeJWT(payload: [
            "user_id": "uid-verified-1",
            "exp": exp,
            "firebase": ["sign_in_provider": "Anonymous"],
        ])
        let jwtSubjectMismatchJWT = try Self.makeJWT(payload: [
            "user_id": "uid-attacker-999",
            "exp": exp,
            "firebase": ["sign_in_provider": "google.com"],
        ])

        for rejectedJWT in [
            missingFirebaseClaimJWT,
            missingProviderJWT,
            emptyProviderJWT,
            whitespaceProviderJWT,
            anonymousJWT,
            uppercaseAnonymousJWT,
            jwtSubjectMismatchJWT,
            "not-a-valid-jwt",
            "",
        ] {
            let result = StagedCloudIdentityRestore.stage(
                current: current,
                request: request,
                initialGoogleRefreshToken: current.googleRefreshToken,
                synced: synced,
                refreshedIdToken: rejectedJWT,
                refreshedRefreshToken: "fb-refresh-new",
                refreshedUserId: synced.userId,
                now: now
            )
            #expect(result == nil)
        }

        // Mismatched refreshedUserId must fail closed even with a valid Google provider JWT.
        let validGoogleJWT = try Self.makeJWT(payload: [
            "user_id": "uid-verified-1",
            "exp": exp,
            "firebase": ["sign_in_provider": "google.com"],
        ])
        #expect(StagedCloudIdentityRestore.stage(
            current: current,
            request: request,
            initialGoogleRefreshToken: current.googleRefreshToken,
            synced: synced,
            refreshedIdToken: validGoogleJWT,
            refreshedRefreshToken: "fb-refresh-new",
            refreshedUserId: "uid-different",
            now: now
        ) == nil)

        // Positive control: matching UID + verified "google.com" provider succeeds.
        let staged = try #require(StagedCloudIdentityRestore.stage(
            current: current,
            request: request,
            initialGoogleRefreshToken: current.googleRefreshToken,
            synced: synced,
            refreshedIdToken: validGoogleJWT,
            refreshedRefreshToken: "fb-refresh-new",
            refreshedUserId: synced.userId,
            now: now
        ))
        #expect(staged.stagedSettings.userId == "uid-verified-1")
        #expect(staged.stagedSettings.firebaseIdToken == validGoogleJWT)
        #expect(staged.stagedSettings.firebaseRefreshToken == "fb-refresh-new")
        #expect(staged.stagedSettings.userEmail == "alex@example.com")
        #expect(staged.stagedSettings.userDisplayName == "Alex")
        #expect(staged.stagedSettings.sandboxMode == false)
        #expect(staged.stagedSettings.suppressAutoCloudIdentityRestore == false)
        #expect(staged.stagedSettings.serverURL == "https://meeker.example.run.app")
    }

    @Test("SEC-1: restore staging derives firebaseTokenExpiresAtISO from JWT exp with 55-minute fallback")
    func icloudRestoreStagingDerivesExpiryFromJWTExpWithFallback() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let expDate = now.addingTimeInterval(1200)
        let fallbackDate = now.addingTimeInterval(55 * 60)
        let current = CloudSettings(userId: "anon-guest-1")
        let session = AccountSession()
        let request = session.request(for: current)
        let synced = CloudIdentitySyncRecord(
            userId: "uid-exp-test",
            firebaseRefreshToken: "fb-refresh-synced"
        )

        let jwtWithExp = try Self.makeJWT(payload: [
            "user_id": "uid-exp-test",
            "exp": Int(expDate.timeIntervalSince1970),
            "firebase": ["sign_in_provider": "google.com"],
        ])
        let stagedWithExp = try #require(StagedCloudIdentityRestore.stage(
            current: current,
            request: request,
            initialGoogleRefreshToken: current.googleRefreshToken,
            synced: synced,
            refreshedIdToken: jwtWithExp,
            refreshedRefreshToken: "fb-refresh-new",
            refreshedUserId: "uid-exp-test",
            now: now
        ))
        #expect(stagedWithExp.stagedSettings.firebaseTokenExpiresAtISO == DateFormatting.isoString(expDate))
        #expect(stagedWithExp.stagedSettings.firebaseTokenExpiresAtISO != DateFormatting.isoString(fallbackDate))

        let jwtWithoutExp = try Self.makeJWT(payload: [
            "user_id": "uid-exp-test",
            "firebase": ["sign_in_provider": "google.com"],
        ])
        #expect(CloudSettings.decodeJWTExpiration(jwtWithoutExp) == nil)
        let stagedWithoutExp = try #require(StagedCloudIdentityRestore.stage(
            current: current,
            request: request,
            initialGoogleRefreshToken: current.googleRefreshToken,
            synced: synced,
            refreshedIdToken: jwtWithoutExp,
            refreshedRefreshToken: "fb-refresh-new",
            refreshedUserId: "uid-exp-test",
            now: now
        ))
        #expect(stagedWithoutExp.stagedSettings.firebaseTokenExpiresAtISO == DateFormatting.isoString(fallbackDate))
    }

    @Test("SEC-1: restore staging accepts only strict HTTPS non-loopback serverURLs and replaces only empty or loopback URLs")
    func icloudRestoreStagingServerURLValidationAndReplacement() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let validJWT = try Self.makeJWT(payload: [
            "user_id": "uid-url-test",
            "exp": Int(now.addingTimeInterval(1800).timeIntervalSince1970),
            "firebase": ["sign_in_provider": "google.com"],
        ])
        let session = AccountSession()

        let invalidSyncedURLs: [String] = [
            "http://127.0.0.1:9999",
            "http://example.com",
            "file:///tmp/x",
            "https://meeker.example.run.app ",
            " https://meeker.example.run.app",
            "https://meeker.example.run.app/a b",
            "https://meeker.example.run.app\nX-Injected: 1",
            "https://meeker.example.run.app\r\n",
            "https://meeker.example.run.app\t",
            "https://meeker.example.run.app\u{0000}",
            "https://meeker.example.run.app\u{001F}",
            "https://",
            "https:///path",
            "https://127.0.0.1:9999",
            "https://localhost:8443",
            "https://[::1]:8443",
            "https://user:pass@meeker.example.run.app",
            "https://meeker.example.run.app?redirect=1",
            "https://meeker.example.run.app#frag",
        ]

        // All invalid synced URLs must be ignored for both empty and loopback current URLs.
        for currentURL in ["", "http://127.0.0.1:8080"] {
            let current = CloudSettings(serverURL: currentURL, userId: "anon-guest-1")
            let request = session.request(for: current)
            for candidate in invalidSyncedURLs {
                let synced = CloudIdentitySyncRecord(
                    userId: "uid-url-test",
                    firebaseRefreshToken: "fb-refresh",
                    serverURL: candidate
                )
                let staged = try #require(StagedCloudIdentityRestore.stage(
                    current: current,
                    request: request,
                    initialGoogleRefreshToken: current.googleRefreshToken,
                    synced: synced,
                    refreshedIdToken: validJWT,
                    refreshedRefreshToken: "fb-refresh-new",
                    refreshedUserId: "uid-url-test",
                    now: now
                ))
                #expect(staged.stagedSettings.serverURL == currentURL)
            }
        }

        // Valid control replaces empty and loopback current URLs...
        let validSynced = CloudIdentitySyncRecord(
            userId: "uid-url-test",
            firebaseRefreshToken: "fb-refresh",
            serverURL: "https://meeker.example.run.app"
        )
        for replaceableCurrent in ["", "   ", "http://127.0.0.1:8080", "http://localhost:8080", "http://[::1]:8080"] {
            let current = CloudSettings(serverURL: replaceableCurrent, userId: "anon-guest-1")
            let request = session.request(for: current)
            let staged = try #require(StagedCloudIdentityRestore.stage(
                current: current,
                request: request,
                initialGoogleRefreshToken: current.googleRefreshToken,
                synced: validSynced,
                refreshedIdToken: validJWT,
                refreshedRefreshToken: "fb-refresh-new",
                refreshedUserId: "uid-url-test",
                now: now
            ))
            #expect(staged.stagedSettings.serverURL == "https://meeker.example.run.app")
        }

        // ...but NEVER overwrites an existing non-loopback HTTPS URL (even one containing "localhost" as a subdomain).
        for preservedCurrent in ["https://existing.meeker.run.app", "https://localhost.example.com"] {
            let current = CloudSettings(serverURL: preservedCurrent, userId: "anon-guest-1")
            let request = session.request(for: current)
            let staged = try #require(StagedCloudIdentityRestore.stage(
                current: current,
                request: request,
                initialGoogleRefreshToken: current.googleRefreshToken,
                synced: validSynced,
                refreshedIdToken: validJWT,
                refreshedRefreshToken: "fb-refresh-new",
                refreshedUserId: "uid-url-test",
                now: now
            ))
            #expect(staged.stagedSettings.serverURL == preservedCurrent)
        }
    }

    @Test("SEC-1: atomic commit gate blocks stale/suppressed/mutated sessions and preserves fallback Google refresh retention")
    func icloudRestoreCommitGateAndAtomicStaging() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let validJWT = try Self.makeJWT(payload: [
            "user_id": "uid-atomic-1",
            "exp": Int(now.addingTimeInterval(2400).timeIntervalSince1970),
            "firebase": ["sign_in_provider": "google.com"],
        ])
        let initial = CloudSettings(
            serverURL: "http://127.0.0.1:8080",
            userId: "anon-guest-1",
            firebaseIdToken: "anon-jwt",
            firebaseRefreshToken: "anon-refresh",
            googleAccessToken: "stale-google-access",
            googleRefreshToken: "initial-g-refresh",
            googleTokenExpiresAtISO: "2026-01-01T00:00:00Z",
            sandboxMode: true,
            suppressAutoCloudIdentityRestore: false
        )
        let synced = CloudIdentitySyncRecord(
            userId: "uid-atomic-1",
            userEmail: "alex@example.com",
            userDisplayName: "Alex",
            firebaseRefreshToken: "fb-refresh-synced",
            googleRefreshToken: "synced-g-refresh",
            serverURL: "https://meeker.example.run.app"
        )

        let session = AccountSession()
        let request = session.request(for: initial)
        let baseStaged = try #require(StagedCloudIdentityRestore.stage(
            current: initial,
            request: request,
            initialGoogleRefreshToken: initial.googleRefreshToken,
            synced: synced,
            refreshedIdToken: validJWT,
            refreshedRefreshToken: "fb-refresh-rotated",
            refreshedUserId: "uid-atomic-1",
            now: now
        ))

        // Transient Google refresh failure still clears stale cross-UID access token while retaining synced googleRefreshToken.
        #expect(baseStaged.stagedSettings.googleRefreshToken == "synced-g-refresh")
        #expect(baseStaged.stagedSettings.googleAccessToken == nil)
        #expect(baseStaged.stagedSettings.googleTokenExpiresAtISO == nil)

        // Applying refreshed Google access token updates only the staged copy.
        let staged = baseStaged.applyingGoogleAccessToken(
            .init(accessToken: "ya29.fresh", expiresIn: 3600),
            now: now
        )
        #expect(staged.stagedSettings.googleAccessToken == "ya29.fresh")
        #expect(staged.stagedSettings.googleTokenExpiresAtISO == DateFormatting.isoString(now.addingTimeInterval(3540)))

        // Baseline: unchanged live settings pass the commit gate.
        #expect(staged.canCommit(in: initial, session: session))

        // 1. Invalidated AccountSession blocks commit and leaves live settings untouched.
        var invalidatedSession = session
        invalidatedSession.invalidate()
        var liveAfterInvalidation = initial
        if staged.canCommit(in: liveAfterInvalidation, session: invalidatedSession) {
            liveAfterInvalidation = staged.stagedSettings
        }
        #expect(!staged.canCommit(in: liveAfterInvalidation, session: invalidatedSession))
        #expect(liveAfterInvalidation == initial)

        // 2. suppressAutoCloudIdentityRestore flipping true blocks commit with zero leaked fields.
        var liveSuppressed = initial
        liveSuppressed.suppressAutoCloudIdentityRestore = true
        let suppressedSnapshot = liveSuppressed
        if staged.canCommit(in: liveSuppressed, session: session) {
            liveSuppressed = staged.stagedSettings
        }
        #expect(!staged.canCommit(in: liveSuppressed, session: session))
        #expect(liveSuppressed == suppressedSnapshot)

        // 3. Concurrent googleRefreshToken change blocks commit with zero leaked fields.
        var liveChangedGoogleRefresh = initial
        liveChangedGoogleRefresh.googleRefreshToken = "external-g-refresh"
        let changedRefreshSnapshot = liveChangedGoogleRefresh
        if staged.canCommit(in: liveChangedGoogleRefresh, session: session) {
            liveChangedGoogleRefresh = staged.stagedSettings
        }
        #expect(!staged.canCommit(in: liveChangedGoogleRefresh, session: session))
        #expect(liveChangedGoogleRefresh == changedRefreshSnapshot)

        // 4. Concurrent userId or serverURL change blocks commit.
        var liveChangedUser = initial
        liveChangedUser.userId = "someone-else"
        #expect(!staged.canCommit(in: liveChangedUser, session: session))

        var liveChangedServer = initial
        liveChangedServer.serverURL = "https://other.example.run.app"
        #expect(!staged.canCommit(in: liveChangedServer, session: session))

        // 5. Cancelled Task blocks commit.
        let cancelledCanCommit = await Task { [staged, initial, session] in
            withUnsafeCurrentTask { $0?.cancel() }
            return staged.canCommit(in: initial, session: session)
        }.value
        #expect(!cancelledCanCommit)

        // 6. Clean post-await commit applies staged settings atomically.
        var liveClean = initial
        if staged.canCommit(in: liveClean, session: session) {
            liveClean = staged.stagedSettings
        }
        #expect(liveClean == staged.stagedSettings)
        #expect(liveClean.userId == "uid-atomic-1")
        #expect(liveClean.firebaseIdToken == validJWT)
        #expect(liveClean.serverURL == "https://meeker.example.run.app")
        #expect(liveClean.googleRefreshToken == "synced-g-refresh")
        #expect(liveClean.googleAccessToken == "ya29.fresh")
    }
}
