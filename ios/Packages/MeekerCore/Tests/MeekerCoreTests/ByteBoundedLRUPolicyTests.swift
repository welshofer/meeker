import Foundation
import Testing
@testable import MeekerCore

@Suite("ByteBoundedLRUPolicyTests")
struct ByteBoundedLRUPolicyTests {
    @Test("Evicts oldest entries when byte budget is exceeded and honors LRU touch order")
    func byteBudgetEvictionAndLRUTouchOrder() {
        var storage: [String: Data] = [:]
        var order: [String] = []

        func insert(_ key: String, bytes: Int) -> [String] {
            storage[key] = Data(repeating: 0xAA, count: bytes)
            ByteBoundedLRUPolicy.touch(key, in: &order)
            return ByteBoundedLRUPolicy.enforceBudget(
                storage: &storage,
                order: &order,
                protectedKeys: [key],
                maxEntries: 10,
                maxBytes: 1_000,
                byteCount: \.count
            )
        }

        #expect(insert("a", bytes: 400).isEmpty)
        #expect(insert("b", bytes: 400).isEmpty)
        // Touch "a" so "b" becomes least-recently-used.
        ByteBoundedLRUPolicy.touch("a", in: &order)
        #expect(order == ["b", "a"])

        // Adding "c" (400B) pushes total to 1200B > 1000B -> evicts "b" first.
        let evicted = insert("c", bytes: 400)
        #expect(evicted == ["b"])
        #expect(Set(storage.keys) == ["a", "c"])
        #expect(order == ["a", "c"])
    }

    @Test("Enforces entry-count ceiling even when total bytes stay under maxBytes")
    func entryCountCeiling() {
        var storage: [String: Data] = [:]
        var order: [String] = []

        for key in ["k1", "k2", "k3", "k4"] {
            storage[key] = Data([1, 2])
            ByteBoundedLRUPolicy.touch(key, in: &order)
            ByteBoundedLRUPolicy.enforceBudget(
                storage: &storage,
                order: &order,
                protectedKeys: [key],
                maxEntries: 2,
                maxBytes: 10_000,
                byteCount: \.count
            )
        }
        #expect(Set(storage.keys) == ["k3", "k4"])
        #expect(order == ["k3", "k4"])
    }

    @Test("Negative control: single oversized protected entry evicts older keys and never self-evicts or loops")
    func oversizedProtectedEntryPreservedAndTerminates() {
        var storage: [String: Data] = [
            "old1": Data(repeating: 1, count: 300),
            "old2": Data(repeating: 2, count: 300),
            "giant": Data(repeating: 3, count: 5_000),
        ]
        var order = ["stale-missing", "old1", "old2", "giant"]

        let evicted = ByteBoundedLRUPolicy.enforceBudget(
            storage: &storage,
            order: &order,
            protectedKeys: ["giant"],
            maxEntries: 5,
            maxBytes: 1_000,
            byteCount: \.count
        )
        #expect(evicted == ["old1", "old2"])
        #expect(Set(storage.keys) == ["giant"])
        #expect(order == ["giant"])
    }

    @Test("Protects alias groups together and handles orphan keys missing from order plus negative limits")
    func aliasGroupProtectionAndOrphanFallback() {
        var storage: [String: Data] = [
            "orphan": Data(repeating: 1, count: 200),
            "aliasA": Data(repeating: 2, count: 600),
            "aliasB": Data(repeating: 2, count: 600),
        ]
        var order = ["aliasA", "aliasB"]

        let evicted = ByteBoundedLRUPolicy.enforceBudget(
            storage: &storage,
            order: &order,
            protectedKeys: ["aliasA", "aliasB"],
            maxEntries: -1,
            maxBytes: -100,
            byteCount: \.count
        )
        #expect(evicted == ["orphan"])
        #expect(Set(storage.keys) == ["aliasA", "aliasB"])
    }
}
