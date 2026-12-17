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
}
