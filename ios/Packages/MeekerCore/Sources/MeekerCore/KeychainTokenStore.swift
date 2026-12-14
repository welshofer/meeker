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

    public init(service: String = "com.meeker.app.tokens", accessGroup: String? = nil) {
        self.service = service
        self.explicitAccessGroup = accessGroup
    }

    public func read(account: String) -> String? {
        lock.lock()
        defer { lock.unlock() }

        let group = resolveAccessGroupLocked()
        if let group, let found = readLocked(account: account, accessGroup: group) {
            return found
        }
        // Check legacy/unscoped group (e.g. from pre-shared-group builds) and migrate cleanly.
        if let legacy = readLocked(account: account, accessGroup: nil) {
            if let group {
                // Purge all legacy duplicates and store one canonical copy in the shared group.
                _ = SecItemDelete(baseQuery(account: account, accessGroup: nil) as CFDictionary)
                _ = addLocked(legacy, account: account, accessGroup: group)
            }
            return legacy
        }
        return nil
    }

    public func write(_ value: String?, account: String) {
        guard let value, !value.isEmpty else {
            delete(account: account)
            return
        }

        lock.lock()
        defer { lock.unlock() }

        let group = resolveAccessGroupLocked()
        // Delete ALL existing copies across every accessible group (including legacy app-ID group)
        // so stale expired tokens from older builds can never shadow fresh shared tokens.
        _ = SecItemDelete(baseQuery(account: account, accessGroup: nil) as CFDictionary)
        if let group {
            let status = addLocked(value, account: account, accessGroup: group)
            if status == errSecSuccess {
                return
            }
            if status != errSecMissingEntitlement {
                // Retry after explicit scoped delete in case of transient duplicate.
                _ = SecItemDelete(baseQuery(account: account, accessGroup: group) as CFDictionary)
                if addLocked(value, account: account, accessGroup: group) == errSecSuccess {
                    return
                }
            }
        }
        // Gracefully fall back to default access group in unentitled simulator/test hosts.
        _ = addLocked(value, account: account, accessGroup: nil)
    }

    public func delete(account: String) {
        lock.lock()
        defer { lock.unlock() }
        if let group = resolveAccessGroupLocked() {
            _ = SecItemDelete(baseQuery(account: account, accessGroup: group) as CFDictionary)
        }
        _ = SecItemDelete(baseQuery(account: account, accessGroup: nil) as CFDictionary)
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
