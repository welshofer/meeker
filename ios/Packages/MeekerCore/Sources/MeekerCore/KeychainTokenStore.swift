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

// Keep status handling testable without ever touching the login Keychain in tests.
protocol KeychainItems: Sendable {
    func lookup(_ query: [String: Any]) -> (OSStatus, [String: Any]?)
    func update(_ query: [String: Any], values: [String: Any]) -> OSStatus
    func add(_ values: [String: Any]) -> OSStatus
    func remove(_ query: [String: Any]) -> OSStatus
}

struct SystemKeychainItems: KeychainItems {
    func lookup(_ query: [String: Any]) -> (OSStatus, [String: Any]?) {
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        return (status, result as? [String: Any])
    }

    func update(_ query: [String: Any], values: [String: Any]) -> OSStatus {
        SecItemUpdate(query as CFDictionary, values as CFDictionary)
    }

    func add(_ values: [String: Any]) -> OSStatus { SecItemAdd(values as CFDictionary, nil) }
    func remove(_ query: [String: Any]) -> OSStatus { SecItemDelete(query as CFDictionary) }
}

extension KeychainItems {
    func replace(_ query: [String: Any], data: Data, accessibility: CFString) -> OSStatus {
        let values: [String: Any] = [kSecValueData as String: data, kSecAttrAccessible as String: accessibility]
        let status = update(query, values: values)
        guard status == errSecItemNotFound else { return status }
        let inserted = add(query.merging(values) { _, value in value })
        // The app and the extension can both see the same initial miss.
        return inserted == errSecDuplicateItem ? update(query, values: values) : inserted
    }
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
    private let groupProbe: (@Sendable (String) -> String?)?
    private var lastKnownValues: [String: String?] = [:]

    private let items: any KeychainItems

    public convenience init(service: String = "com.meeker.app.tokens", accessGroup: String? = nil) {
        #if os(iOS)
        self.init(service: service, accessGroup: accessGroup, items: SystemKeychainItems(),
                  groupProbe: Self.probeAccessGroup)
        #else
        self.init(service: service, accessGroup: accessGroup, items: SystemKeychainItems())
        #endif
    }

    init(service: String, accessGroup: String?, items: any KeychainItems,
         groupProbe: (@Sendable (String) -> String?)? = nil) {
        self.groupProbe = groupProbe
        self.items = items
        self.service = service
        self.explicitAccessGroup = accessGroup
    }

    public func read(account: String) -> String? {
        lock.lock()
        defer { lock.unlock() }

        let group = resolveAccessGroupLocked()
        guard group != nil || groupProbe == nil else {
            // A locked first launch is not permission to search other groups.
            lastKnownValues[account] = .some(nil)
            return nil
        }
        let current = readLocked(account: account, accessGroup: group)
        // Do not let a locked device or a missing entitlement revive a stale
        // credential from another group. A routine save writes all four slots.
        guard current.status == errSecItemNotFound, let group else {
            lastKnownValues[account] = .some(current.value)
            return current.value
        }
        let legacy = readLocked(account: account, accessGroup: nil)
        guard let value = legacy.value else {
            lastKnownValues[account] = .some(nil)
            return nil
        }
        // The unscoped lookup can also return the shared item after a race.
        guard legacy.group != group else {
            lastKnownValues[account] = .some(value)
            return value
        }
        var destination = baseQuery(account: account, accessGroup: group)
        destination[kSecValueData as String] = Data(value.utf8)
        destination[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = items.add(destination)
        if status == errSecSuccess || status == errSecDuplicateItem {
            let verified = readLocked(account: account, accessGroup: group)
            if let shared = verified.value {
                if status == errSecSuccess, shared == value, let oldGroup = legacy.group, !oldGroup.isEmpty {
                    _ = items.remove(baseQuery(account: account, accessGroup: oldGroup))
                }
                lastKnownValues[account] = .some(shared)
                return shared
            }
            lastKnownValues[account] = .some(nil)
            return nil
        }
        // A failed add must neither disclose the legacy value to a client
        // without the destination entitlement nor let a routine save erase it.
        lastKnownValues[account] = .some(nil)
        return nil
    }

    public func write(_ value: String?, account: String) {
        let normalized = value?.isEmpty == false ? value : nil
        lock.lock()
        defer { lock.unlock() }
        if let cached = lastKnownValues[account], cached == normalized { return }
        let group = resolveAccessGroupLocked()
        guard group != nil || groupProbe == nil else { return }
        guard let normalized else {
            deleteLocked(account: account)
            return
        }
        let query = baseQuery(account: account, accessGroup: group)
        let status = items.replace(query, data: Data(normalized.utf8),
                                   accessibility: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly)
        if status == errSecSuccess {
            lastKnownValues[account] = .some(normalized)
        } else {
            lastKnownValues.removeValue(forKey: account)
        }
    }

    public func delete(account: String) {
        lock.lock()
        defer { lock.unlock() }
        deleteLocked(account: account)
    }

    private func deleteLocked(account: String) {
        // App-level sign-out clears current and legacy slots. Explicitly
        // scoped backends must never delete from other access groups.
        let status = items.remove(baseQuery(account: account, accessGroup: explicitAccessGroup))
        if status == errSecSuccess || status == errSecItemNotFound {
            lastKnownValues[account] = .some(nil)
        } else {
            lastKnownValues.removeValue(forKey: account)
        }
    }

    private func resolveAccessGroupLocked() -> String? {
        if let group = explicitAccessGroup, !group.isEmpty { return group }
        if let discoveredAccessGroup { return discoveredAccessGroup }
        guard let group = groupProbe?(service), !group.isEmpty else { return nil }
        discoveredAccessGroup = group
        return group
    }

    #if os(iOS)
    /// The first entitled access group is shared with WidgetKit. Use a unique
    /// probe so simultaneous launches cannot remove each other's probe items.
    private static func probeAccessGroup(service: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "\(service).group-probe",
            kSecAttrAccount as String: UUID().uuidString,
        ]
        var probe = query
        probe[kSecValueData as String] = Data("1".utf8)
        probe[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        probe[kSecReturnAttributes as String] = true
        var result: AnyObject?
        guard SecItemAdd(probe as CFDictionary, &result) == errSecSuccess else { return nil }
        defer { _ = SecItemDelete(query as CFDictionary) }
        return (result as? [String: Any])?[kSecAttrAccessGroup as String] as? String
    }
    #endif

    private func readLocked(account: String, accessGroup: String?) -> (status: OSStatus, value: String?, group: String?) {
        var query = baseQuery(account: account, accessGroup: accessGroup)
        query[kSecReturnAttributes as String] = true
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        let (status, result) = items.lookup(query)
        guard status == errSecSuccess, let data = result?[kSecValueData as String] as? Data,
              let string = String(data: data, encoding: .utf8), !string.isEmpty else {
            return (status, nil, nil)
        }
        let actualGroup = result?[kSecAttrAccessGroup as String] as? String
        if let accessGroup, actualGroup != accessGroup { return (errSecMissingEntitlement, nil, nil) }
        return (status, string, actualGroup)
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
        // Sign-out cancels the pending mirror before acquiring this same lock.
        guard !Task.isCancelled else { return false }
        return SystemKeychainItems().replace(baseQuery(), data: data,
                                             accessibility: kSecAttrAccessibleAfterFirstUnlock) == errSecSuccess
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
