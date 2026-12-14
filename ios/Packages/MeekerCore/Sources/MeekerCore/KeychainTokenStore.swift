import Foundation
import Security

/// Abstract secret storage backend so SharedStore keeps bearer tokens out of plaintext JSON
/// while remaining deterministically testable without touching the host login keychain.
public protocol SecureTokenBackend: Sendable {
    func read(account: String) -> String?
    func write(_ value: String?, account: String)
    func delete(account: String)
}

public enum TokenAccount {
    public static let firebaseIdToken = "meeker.firebase.idToken"
    public static let firebaseRefreshToken = "meeker.firebase.refreshToken"
    public static let googleAccessToken = "meeker.google.accessToken"
    public static let googleRefreshToken = "meeker.google.refreshToken"
}

/// Apple Keychain-backed token store using AfterFirstUnlockThisDeviceOnly protection.
/// When both app and widget entitlements declare `$(AppIdentifierPrefix)com.meeker.shared.tokens`
/// as their first `keychain-access-groups` entry, items stored with `accessGroup == nil` are
/// automatically shared across the app, WidgetKit extension, and Siri App Intents.
public final class KeychainTokenBackend: SecureTokenBackend, @unchecked Sendable {
    public static let sharedAccessGroupSuffix = "com.meeker.shared.tokens"

    private let service: String
    private let explicitAccessGroup: String?
    private let lock = NSLock()
    private var discoveredAccessGroup: String?
    private var didProbeAccessGroup = false
    private var lastKnownValues: [String: String?] = [:]

    public init(service: String = "com.meeker.app.tokens", accessGroup: String? = nil) {
        self.service = service
        self.explicitAccessGroup = accessGroup
    }

    public func read(account: String) -> String? {
        lock.lock()
        defer { lock.unlock() }

        let group = resolveAccessGroupLocked()
        if let group, let found = readLocked(account: account, accessGroup: group) {
            lastKnownValues[account] = .some(found)
            return found
        }
        // Check legacy/unscoped group (e.g. from pre-shared-group builds) and migrate cleanly.
        if let legacy = readLocked(account: account, accessGroup: nil) {
            if let group {
                // Purge all legacy duplicates and store one canonical copy in the shared group.
                _ = SecItemDelete(baseQuery(account: account, accessGroup: nil) as CFDictionary)
                _ = addLocked(legacy, account: account, accessGroup: group)
            }
            lastKnownValues[account] = .some(legacy)
            return legacy
        }
        lastKnownValues[account] = .some(nil)
        return nil
    }

    public func write(_ value: String?, account: String) {
        let normalized: String? = (value?.isEmpty == false) ? value : nil

        lock.lock()
        defer { lock.unlock() }

        // Skip redundant Keychain XPC (SecItemDelete + SecItemAdd) when the token is unchanged.
        if let cached = lastKnownValues[account], cached == normalized {
            return
        }

        guard let normalized else {
            if let group = resolveAccessGroupLocked() {
                _ = SecItemDelete(baseQuery(account: account, accessGroup: group) as CFDictionary)
            }
            _ = SecItemDelete(baseQuery(account: account, accessGroup: nil) as CFDictionary)
            lastKnownValues[account] = .some(nil)
            return
        }

        let group = resolveAccessGroupLocked()
        // Delete ALL existing copies across every accessible group (including legacy app-ID group)
        // so stale expired tokens from older builds can never shadow fresh shared tokens.
        _ = SecItemDelete(baseQuery(account: account, accessGroup: nil) as CFDictionary)
        if let group {
            let status = addLocked(normalized, account: account, accessGroup: group)
            if status == errSecSuccess {
                lastKnownValues[account] = .some(normalized)
                return
            }
            if status != errSecMissingEntitlement {
                // Retry after explicit scoped delete in case of transient duplicate.
                _ = SecItemDelete(baseQuery(account: account, accessGroup: group) as CFDictionary)
                if addLocked(normalized, account: account, accessGroup: group) == errSecSuccess {
                    lastKnownValues[account] = .some(normalized)
                    return
                }
            }
        }
        // Gracefully fall back to default access group in unentitled simulator/test hosts.
        _ = addLocked(normalized, account: account, accessGroup: nil)
        lastKnownValues[account] = .some(normalized)
    }

    public func delete(account: String) {
        lock.lock()
        defer { lock.unlock() }
        if let cached = lastKnownValues[account], cached == nil {
            return
        }
        if let group = resolveAccessGroupLocked() {
            _ = SecItemDelete(baseQuery(account: account, accessGroup: group) as CFDictionary)
        }
        _ = SecItemDelete(baseQuery(account: account, accessGroup: nil) as CFDictionary)
        lastKnownValues[account] = .some(nil)
    }

    /// Discovers the app/extension's canonical shared keychain access group (the first entry
    /// in `keychain-access-groups`, e.g. `<TEAMID>.com.meeker.shared.tokens`) via a one-time
    /// probe item so Meeker.app and MeekerWidgets always read & write the exact same slot.
    private func resolveAccessGroupLocked() -> String? {
        if let explicit = explicitAccessGroup, !explicit.isEmpty {
            return explicit
        }
        if didProbeAccessGroup {
            return discoveredAccessGroup
        }
        didProbeAccessGroup = true
        #if os(iOS)
        let probeQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "\(service).group-probe",
            kSecAttrAccount as String: "probe",
        ]
        _ = SecItemDelete(probeQuery as CFDictionary)
        var addProbe = probeQuery
        addProbe[kSecValueData as String] = Data("1".utf8)
        addProbe[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        addProbe[kSecReturnAttributes as String] = kCFBooleanTrue
        var result: AnyObject?
        let status = SecItemAdd(addProbe as CFDictionary, &result)
        _ = SecItemDelete(probeQuery as CFDictionary)
        if status == errSecSuccess,
           let attrs = result as? [String: Any],
           let group = attrs[kSecAttrAccessGroup as String] as? String,
           !group.isEmpty {
            discoveredAccessGroup = group
        }
        #endif
        return discoveredAccessGroup
    }

    private func readLocked(account: String, accessGroup: String?) -> String? {
        var query = baseQuery(account: account, accessGroup: accessGroup)
        query[kSecReturnData as String] = kCFBooleanTrue
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess,
              let data = result as? Data,
              let string = String(data: data, encoding: .utf8),
              !string.isEmpty else {
            return nil
        }
        return string
    }

    private func addLocked(_ value: String, account: String, accessGroup: String?) -> OSStatus {
        guard let data = value.data(using: .utf8) else { return errSecParam }
        var addQuery = baseQuery(account: account, accessGroup: accessGroup)
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(addQuery as CFDictionary, nil)
    }

    private func baseQuery(account: String, accessGroup: String?) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        if let accessGroup, !accessGroup.isEmpty {
            query[kSecAttrAccessGroup as String] = accessGroup
        }
        return query
    }
}

/// Thread-safe in-memory token store for deterministic unit tests and sandboxed previews.
public final class InMemoryTokenBackend: SecureTokenBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: String] = [:]

    public init() {}

    public func read(account: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return storage[account]
    }

    public func write(_ value: String?, account: String) {
        lock.lock()
        defer { lock.unlock() }
        if let value, !value.isEmpty {
            storage[account] = value
        } else {
            storage.removeValue(forKey: account)
        }
    }

    public func delete(account: String) {
        lock.lock()
        defer { lock.unlock() }
        storage.removeValue(forKey: account)
    }
}

// MARK: - Cross-Device Apple Continuity via iCloud Keychain (kSecAttrSynchronizable)

/// Compact authenticated Google/Firebase identity record synchronized across all of a user's
/// Apple devices via iCloud Keychain (`kSecAttrSynchronizable = true`). Never stores anonymous
/// guest tokens — only verified cross-device cloud accounts so a second iPhone or iPad restores
/// the exact same Firestore memory, conversations, tasks, and white papers automatically on launch.
public struct CloudIdentitySyncRecord: Codable, Equatable, Sendable {
    public var userId: String
    public var userEmail: String?
    public var userDisplayName: String?
    public var firebaseRefreshToken: String
    public var googleRefreshToken: String?
    public var serverURL: String?
    public var updatedAtISO: String

    public init(
        userId: String,
        userEmail: String? = nil,
        userDisplayName: String? = nil,
        firebaseRefreshToken: String,
        googleRefreshToken: String? = nil,
        serverURL: String? = nil,
        updatedAtISO: String = ISO8601DateFormatter().string(from: Date())
    ) {
        self.userId = userId
        self.userEmail = userEmail
        self.userDisplayName = userDisplayName
        self.firebaseRefreshToken = firebaseRefreshToken
        self.googleRefreshToken = googleRefreshToken
        self.serverURL = serverURL
        self.updatedAtISO = updatedAtISO
    }
}

public protocol CloudIdentitySyncBackend: Sendable {
    func read() -> CloudIdentitySyncRecord?
    @discardableResult func write(_ record: CloudIdentitySyncRecord) -> Bool
    func delete()
}

/// iCloud Keychain-backed cross-device identity continuity store.
/// Uses `kSecAttrSynchronizable = kCFBooleanTrue` + `kSecAttrAccessibleAfterFirstUnlock`
/// (required by Apple Keychain for synchronizable items) and gracefully no-ops when iCloud Keychain
/// is unavailable (e.g. Simulator or non-iCloud accounts).
public final class ICloudKeychainIdentitySync: CloudIdentitySyncBackend, @unchecked Sendable {
    public static let shared = ICloudKeychainIdentitySync()

    private let service: String
    private let account: String
    private let lock = NSLock()

    public init(
        service: String = "com.meeker.app.icloud-identity",
        account: String = "meeker.cloud.account.v1"
    ) {
        self.service = service
        self.account = account
    }

    public func read() -> CloudIdentitySyncRecord? {
        #if os(iOS)
        lock.lock()
        defer { lock.unlock() }
        var query = baseQuery()
        query[kSecReturnData as String] = kCFBooleanTrue
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess,
              let data = result as? Data,
              let record = try? JSONDecoder().decode(CloudIdentitySyncRecord.self, from: data),
              !record.userId.isEmpty,
              !record.firebaseRefreshToken.isEmpty else {
            return nil
        }
        return record
        #else
        return nil
        #endif
    }

    @discardableResult
    public func write(_ record: CloudIdentitySyncRecord) -> Bool {
        #if os(iOS)
        guard !record.userId.isEmpty,
              !record.firebaseRefreshToken.isEmpty,
              let data = try? JSONEncoder().encode(record) else {
            return false
        }
        lock.lock()
        defer { lock.unlock() }
        let query = baseQuery()
        _ = SecItemDelete(query as CFDictionary)
        var addQuery = query
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let status = SecItemAdd(addQuery as CFDictionary, nil)
        return status == errSecSuccess
        #else
        return false
        #endif
    }

    public func delete() {
        #if os(iOS)
        lock.lock()
        defer { lock.unlock() }
        _ = SecItemDelete(baseQuery() as CFDictionary)
        #endif
    }

    private func baseQuery() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: kCFBooleanTrue as Any,
        ]
    }
}

public final class InMemoryCloudIdentitySync: CloudIdentitySyncBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var current: CloudIdentitySyncRecord?

    public init(initial: CloudIdentitySyncRecord? = nil) {
        self.current = initial
    }

    public func read() -> CloudIdentitySyncRecord? {
        lock.lock()
        defer { lock.unlock() }
        return current
    }

    @discardableResult
    public func write(_ record: CloudIdentitySyncRecord) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        current = record
        return true
    }

    public func delete() {
        lock.lock()
        defer { lock.unlock() }
        current = nil
    }
}
