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

    @Test("BoundedNegativeLookupCache caps missing-lookup keys and refreshes LRU order")
    func boundedNegativeLookupCacheEvictionAndRecency() {
        var cache = BoundedNegativeLookupCache<String>(maxEntries: 3)
        cache.insert("r1")
        cache.insert("r2")
        cache.insert("r3")
        // Re-inserting r1 refreshes its recency so r2 becomes the eviction victim.
        cache.insert("r1")
        cache.insert("r4")

        #expect(cache.count == 3)
        #expect(cache.contains("r1"))
        #expect(!cache.contains("r2"))
        #expect(cache.contains("r3"))
        #expect(cache.contains("r4"))

        cache.remove("r3")
        #expect(cache.count == 2)
        #expect(!cache.contains("r3"))

        cache.removeAll()
        #expect(cache.isEmpty)
    }

    @Test("Negative control: BoundedNegativeLookupCache clamps maxEntries <= 0 and 300-entry stress caps at 256; WhitePaperMemoryBudget totals 48 MiB")
    func boundedNegativeLookupCacheNegativeControlsAndBudget() {
        var disabled = BoundedNegativeLookupCache<String>(maxEntries: -5)
        disabled.insert("missing-1")
        #expect(disabled.isEmpty)
        #expect(!disabled.contains("missing-1"))

        var defaultCache = BoundedNegativeLookupCache<String>()
        for i in 0..<300 {
            defaultCache.insert("wp_\(i)")
        }
        #expect(defaultCache.count == WhitePaperMemoryBudget.maxMissingReportLookupEntries)
        #expect(!defaultCache.contains("wp_0"))
        #expect(!defaultCache.contains("wp_43"))
        #expect(defaultCache.contains("wp_44"))
        #expect(defaultCache.contains("wp_299"))

        #expect(WhitePaperMemoryBudget.combinedPeakPayloadBytes == 48 * 1024 * 1024)
        #expect(
            WhitePaperMemoryBudget.appModelPayloadBytes + WhitePaperMemoryBudget.diskCachePayloadBytes
                == WhitePaperMemoryBudget.combinedPeakPayloadBytes
        )
    }

    private func makeTempCacheRoot(_ suffix: String) throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("meeker-bundle-lru-\(suffix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func setFileTimestamps(_ date: Date, at url: URL) throws {
        var values = URLResourceValues()
        values.contentModificationDate = date
        values.contentAccessDate = date
        var mutableURL = url
        try mutableURL.setResourceValues(values)
    }

    private func writeSizedFile(_ bytes: Int, byte: UInt8 = 0x5A, to url: URL, timestamp: Date) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: byte, count: bytes).write(to: url)
        try setFileTimestamps(timestamp, at: url)
    }

    @Test("Bundle-directory LRU evicts whole stale reportB while preserving reportA with old report.json and fresh asset")
    func bundleDirectoryLRUEvictsWholeStaleBundle() throws {
        let fm = FileManager.default
        let root = try makeTempCacheRoot("whole-bundle")
        defer { try? fm.removeItem(at: root) }

        let now = Date()
        let tMinus10d = now.addingTimeInterval(-10 * 86_400)
        let tMinus5d = now.addingTimeInterval(-5 * 86_400)
        let tMinus3d = now.addingTimeInterval(-3 * 86_400)

        let kb = 1_024
        let reportADir = root.appendingPathComponent("reportA", isDirectory: true)
        let reportAJSON = reportADir.appendingPathComponent("report.json")
        let reportAAssets = reportADir.appendingPathComponent("assets", isDirectory: true)
        let reportAFig = reportAAssets.appendingPathComponent("fig1.png")

        try writeSizedFile(4 * kb, byte: 0x11, to: reportAJSON, timestamp: tMinus10d)
        try writeSizedFile(6 * kb, byte: 0x12, to: reportAFig, timestamp: now)
        try setFileTimestamps(tMinus10d, at: reportAAssets)
        try setFileTimestamps(tMinus10d, at: reportADir)

        let reportBDir = root.appendingPathComponent("reportB", isDirectory: true)
        let reportBJSON = reportBDir.appendingPathComponent("report.json")
        let reportBAssets = reportBDir.appendingPathComponent("assets", isDirectory: true)
        let reportBFig = reportBAssets.appendingPathComponent("fig2.png")

        try writeSizedFile(4 * kb, byte: 0x21, to: reportBJSON, timestamp: tMinus3d)
        try writeSizedFile(6 * kb, byte: 0x22, to: reportBFig, timestamp: tMinus5d)
        try setFileTimestamps(tMinus5d, at: reportBAssets)
        try setFileTimestamps(tMinus3d, at: reportBDir)

        let result = ByteBoundedLRUPolicy.pruneBundleDirectories(
            in: root,
            maxBytes: Int64(15 * kb),
            targetHeadroomRatio: 0.80
        )

        #expect(result.initialTotalBytes == Int64(20 * kb))
        #expect(result.remainingBytes == Int64(10 * kb))
        #expect(result.remainingBytes <= Int64(12 * kb))
        #expect(result.evictedURLs.map(\.lastPathComponent) == ["reportB"])

        #expect(!fm.fileExists(atPath: reportBDir.path))
        #expect(!fm.fileExists(atPath: reportBJSON.path))
        #expect(!fm.fileExists(atPath: reportBFig.path))

        #expect(fm.fileExists(atPath: reportADir.path))
        #expect(fm.fileExists(atPath: reportAJSON.path))
        #expect(fm.fileExists(atPath: reportAFig.path))
        #expect((try Data(contentsOf: reportAJSON)).count == 4 * kb)
        #expect((try Data(contentsOf: reportAFig)).count == 6 * kb)

        // Second pass when already under cap must be a no-op.
        let second = ByteBoundedLRUPolicy.pruneBundleDirectories(
            in: root,
            maxBytes: Int64(15 * kb),
            targetHeadroomRatio: 0.80
        )
        #expect(second.initialTotalBytes == Int64(10 * kb))
        #expect(second.remainingBytes == Int64(10 * kb))
        #expect(second.evictedURLs.isEmpty)
        #expect(fm.fileExists(atPath: reportAJSON.path))
    }

    @Test("Text-only report recency: touching report.json modificationDate keeps reopened text report hot; untouched negative control evicts it")
    func bundleDirectoryLRUTextOnlyReportRecencyAndNegativeControl() throws {
        let fm = FileManager.default
        let now = Date()
        let tMinus10d = now.addingTimeInterval(-10 * 86_400)
        let tMinus2d = now.addingTimeInterval(-2 * 86_400)
        let kb = 1_024

        // Positive case: old text-only reportA has report.json modificationDate refreshed on load hit.
        let touchedRoot = try makeTempCacheRoot("text-only-touched")
        defer { try? fm.removeItem(at: touchedRoot) }

        let hotDir = touchedRoot.appendingPathComponent("textHot", isDirectory: true)
        let hotJSON = hotDir.appendingPathComponent("report.json")
        try writeSizedFile(6 * kb, byte: 0x31, to: hotJSON, timestamp: tMinus10d)
        try setFileTimestamps(tMinus10d, at: hotDir)

        let unreadDir = touchedRoot.appendingPathComponent("textUnread", isDirectory: true)
        let unreadJSON = unreadDir.appendingPathComponent("report.json")
        try writeSizedFile(6 * kb, byte: 0x32, to: unreadJSON, timestamp: tMinus2d)
        try setFileTimestamps(tMinus2d, at: unreadDir)

        // Simulate WhitePaperAssetCache.loadReport / loadReportAsync modificationDate refresh.
        try fm.setAttributes([.modificationDate: now], ofItemAtPath: hotJSON.path)

        let touchedResult = ByteBoundedLRUPolicy.pruneBundleDirectories(
            in: touchedRoot,
            maxBytes: Int64(10 * kb),
            targetHeadroomRatio: 0.80
        )
        #expect(touchedResult.evictedURLs.map(\.lastPathComponent) == ["textUnread"])
        #expect(touchedResult.remainingBytes == Int64(6 * kb))
        #expect(fm.fileExists(atPath: hotJSON.path))
        #expect(!fm.fileExists(atPath: unreadDir.path))

        // Negative control: omitting the modificationDate refresh leaves old text report evicted ahead of newer unread report.
        let untouchedRoot = try makeTempCacheRoot("text-only-untouched")
        defer { try? fm.removeItem(at: untouchedRoot) }

        let staleDir = untouchedRoot.appendingPathComponent("textStale", isDirectory: true)
        let staleJSON = staleDir.appendingPathComponent("report.json")
        try writeSizedFile(6 * kb, byte: 0x41, to: staleJSON, timestamp: tMinus10d)
        try setFileTimestamps(tMinus10d, at: staleDir)

        let newerDir = untouchedRoot.appendingPathComponent("textNewer", isDirectory: true)
        let newerJSON = newerDir.appendingPathComponent("report.json")
        try writeSizedFile(6 * kb, byte: 0x42, to: newerJSON, timestamp: tMinus2d)
        try setFileTimestamps(tMinus2d, at: newerDir)

        let untouchedResult = ByteBoundedLRUPolicy.pruneBundleDirectories(
            in: untouchedRoot,
            maxBytes: Int64(10 * kb),
            targetHeadroomRatio: 0.80
        )
        #expect(untouchedResult.evictedURLs.map(\.lastPathComponent) == ["textStale"])
        #expect(!fm.fileExists(atPath: staleDir.path))
        #expect(fm.fileExists(atPath: newerJSON.path))
    }

    @Test("Oversized protectedDirectory is never self-evicted while older sibling is removed; removing guard evicts it")
    func bundleDirectoryLRUProtectedDirectoryAndNegativeControl() throws {
        let fm = FileManager.default
        let root = try makeTempCacheRoot("protected-dir")
        defer { try? fm.removeItem(at: root) }

        let now = Date()
        let tMinus10d = now.addingTimeInterval(-10 * 86_400)
        let tMinus2d = now.addingTimeInterval(-2 * 86_400)
        let kb = 1_024

        // reportA exceeds maxBytes (10 KB) on its own AND is older than reportB.
        let reportADir = root.appendingPathComponent("reportA", isDirectory: true)
        let reportAJSON = reportADir.appendingPathComponent("report.json")
        let reportAFig = reportADir.appendingPathComponent("assets/big.png")
        try writeSizedFile(4 * kb, byte: 0x51, to: reportAJSON, timestamp: tMinus10d)
        try writeSizedFile(12 * kb, byte: 0x52, to: reportAFig, timestamp: tMinus10d)
        try setFileTimestamps(tMinus10d, at: reportADir.appendingPathComponent("assets", isDirectory: true))
        try setFileTimestamps(tMinus10d, at: reportADir)

        let reportBDir = root.appendingPathComponent("reportB", isDirectory: true)
        let reportBJSON = reportBDir.appendingPathComponent("report.json")
        try writeSizedFile(6 * kb, byte: 0x53, to: reportBJSON, timestamp: tMinus2d)
        try setFileTimestamps(tMinus2d, at: reportBDir)

        let protectedWithSlash = URL(fileURLWithPath: reportADir.path + "/", isDirectory: true)
        let protectedResult = ByteBoundedLRUPolicy.pruneBundleDirectories(
            in: root,
            maxBytes: Int64(10 * kb),
            targetHeadroomRatio: 0.80,
            protectedDirectory: protectedWithSlash
        )

        #expect(protectedResult.initialTotalBytes == Int64(22 * kb))
        #expect(protectedResult.remainingBytes == Int64(16 * kb))
        #expect(protectedResult.evictedURLs.map(\.lastPathComponent) == ["reportB"])
        #expect(!fm.fileExists(atPath: reportBDir.path))
        #expect(fm.fileExists(atPath: reportAJSON.path))
        #expect(fm.fileExists(atPath: reportAFig.path))

        // Negative control: without protectedDirectory, oversized reportA is evicted cleanly.
        let unprotectedResult = ByteBoundedLRUPolicy.pruneBundleDirectories(
            in: root,
            maxBytes: Int64(10 * kb),
            targetHeadroomRatio: 0.80,
            protectedDirectory: nil
        )
        #expect(unprotectedResult.evictedURLs.map(\.lastPathComponent) == ["reportA"])
        #expect(unprotectedResult.remainingBytes == 0)
        #expect(!fm.fileExists(atPath: reportADir.path))
    }

    @Test("Bundle-directory LRU skips symlinks and hidden files while accounting for and evicting stray top-level files")
    func bundleDirectoryLRUSymlinksHiddenAndStrayTopLevelFiles() throws {
        let fm = FileManager.default
        let root = try makeTempCacheRoot("symlinks-stray")
        let outside = try makeTempCacheRoot("outside-targets")
        defer {
            try? fm.removeItem(at: root)
            try? fm.removeItem(at: outside)
        }

        let now = Date()
        let tMinus20d = now.addingTimeInterval(-20 * 86_400)
        let tMinus5d = now.addingTimeInterval(-5 * 86_400)
        let tMinus2d = now.addingTimeInterval(-2 * 86_400)
        let kb = 1_024

        // External symlink targets that must never be counted or deleted.
        let externalDir = outside.appendingPathComponent("externalDir", isDirectory: true)
        let externalBig = externalDir.appendingPathComponent("huge.bin")
        try writeSizedFile(20 * kb, byte: 0x71, to: externalBig, timestamp: tMinus20d)
        let externalFile = outside.appendingPathComponent("external.bin")
        try writeSizedFile(20 * kb, byte: 0x72, to: externalFile, timestamp: tMinus20d)

        let topDirLink = root.appendingPathComponent("symlinkDir")
        try fm.createSymbolicLink(at: topDirLink, withDestinationURL: externalDir)
        let topFileLink = root.appendingPathComponent("symlinkFile")
        try fm.createSymbolicLink(at: topFileLink, withDestinationURL: externalFile)

        // Hidden top-level file and directory must be skipped.
        let hiddenFile = root.appendingPathComponent(".DS_Store")
        try writeSizedFile(20 * kb, byte: 0x73, to: hiddenFile, timestamp: tMinus20d)
        let hiddenDirFile = root.appendingPathComponent(".hiddenBundle/payload.bin")
        try writeSizedFile(20 * kb, byte: 0x74, to: hiddenDirFile, timestamp: tMinus20d)

        // Hot report containing nested file symlink, directory symlink, and broken symlink (none should affect size or recency).
        let reportHotDir = root.appendingPathComponent("reportHot", isDirectory: true)
        let reportHotJSON = reportHotDir.appendingPathComponent("report.json")
        try writeSizedFile(6 * kb, byte: 0x75, to: reportHotJSON, timestamp: now)
        let reportHotAssets = reportHotDir.appendingPathComponent("assets", isDirectory: true)
        try fm.createDirectory(at: reportHotAssets, withIntermediateDirectories: true)
        try fm.createSymbolicLink(
            at: reportHotAssets.appendingPathComponent("linked.bin"),
            withDestinationURL: externalFile
        )
        try fm.createSymbolicLink(
            at: reportHotAssets.appendingPathComponent("linkedDir"),
            withDestinationURL: externalDir
        )
        try fm.createSymbolicLink(
            atPath: reportHotAssets.appendingPathComponent("dangling.bin").path,
            withDestinationPath: "/nonexistent/meeker-symlink-target"
        )

        // Stray top-level regular file (oldest real cache entry) must be counted and evicted without leaking quota.
        let strayFile = root.appendingPathComponent("stray.tmp")
        try writeSizedFile(8 * kb, byte: 0x76, to: strayFile, timestamp: tMinus5d)

        // Mid-age report bundle.
        let reportMidDir = root.appendingPathComponent("reportMid", isDirectory: true)
        let reportMidJSON = reportMidDir.appendingPathComponent("report.json")
        try writeSizedFile(4 * kb, byte: 0x77, to: reportMidJSON, timestamp: tMinus2d)
        try setFileTimestamps(tMinus2d, at: reportMidDir)

        // Total real countable bytes: 6 KB (reportHot) + 8 KB (stray.tmp) + 4 KB (reportMid) = 18 KB.
        // maxBytes = 12 KB, target = 9.6 KB -> evicts stray.tmp (10 KB remaining > 9.6 KB), then reportMid (6 KB <= 9.6 KB).
        let result = ByteBoundedLRUPolicy.pruneBundleDirectories(
            in: root,
            maxBytes: Int64(12 * kb),
            targetHeadroomRatio: 0.80
        )

        #expect(result.initialTotalBytes == Int64(18 * kb))
        #expect(result.remainingBytes == Int64(6 * kb))
        #expect(result.evictedURLs.map(\.lastPathComponent) == ["stray.tmp", "reportMid"])

        #expect(!fm.fileExists(atPath: strayFile.path))
        #expect(!fm.fileExists(atPath: reportMidDir.path))
        #expect(fm.fileExists(atPath: reportHotJSON.path))

        // Symlinks, their targets, and hidden entries must remain completely untouched.
        #expect((try? topDirLink.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true)
        #expect((try? topFileLink.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true)
        #expect(fm.fileExists(atPath: externalBig.path))
        #expect(fm.fileExists(atPath: externalFile.path))
        #expect(fm.fileExists(atPath: hiddenFile.path))
        #expect(fm.fileExists(atPath: hiddenDirFile.path))

        // Symlinked root itself must be a safe no-op.
        let rootSymlink = outside.appendingPathComponent("rootLink")
        try fm.createSymbolicLink(at: rootSymlink, withDestinationURL: root)
        let symlinkRootResult = ByteBoundedLRUPolicy.pruneBundleDirectories(
            in: rootSymlink,
            maxBytes: 1,
            targetHeadroomRatio: 0.80
        )
        #expect(symlinkRootResult.evictedURLs.isEmpty)
        #expect(fm.fileExists(atPath: reportHotJSON.path))
    }

    @Test("Bundle-directory LRU treats maxBytes <= 0, missing root, and regular-file root as safe no-ops")
    func bundleDirectoryLRUNoOpsForInvalidLimitsAndMissingRoot() throws {
        let fm = FileManager.default
        let root = try makeTempCacheRoot("no-ops")
        defer { try? fm.removeItem(at: root) }

        let reportJSON = root.appendingPathComponent("reportA/report.json")
        try writeSizedFile(4_096, byte: 0x88, to: reportJSON, timestamp: Date())

        let zeroResult = ByteBoundedLRUPolicy.pruneBundleDirectories(in: root, maxBytes: 0)
        #expect(zeroResult == ByteBoundedLRUPolicy.DiskBundlePruneResult(initialTotalBytes: 0, remainingBytes: 0, evictedURLs: []))
        #expect(fm.fileExists(atPath: reportJSON.path))

        let negativeResult = ByteBoundedLRUPolicy.pruneBundleDirectories(in: root, maxBytes: -1_024)
        #expect(negativeResult == ByteBoundedLRUPolicy.DiskBundlePruneResult(initialTotalBytes: 0, remainingBytes: 0, evictedURLs: []))
        #expect(fm.fileExists(atPath: reportJSON.path))

        let missingRoot = root.appendingPathComponent("does-not-exist", isDirectory: true)
        let missingResult = ByteBoundedLRUPolicy.pruneBundleDirectories(in: missingRoot, maxBytes: 1_024)
        #expect(missingResult == ByteBoundedLRUPolicy.DiskBundlePruneResult(initialTotalBytes: 0, remainingBytes: 0, evictedURLs: []))

        let fileRootResult = ByteBoundedLRUPolicy.pruneBundleDirectories(in: reportJSON, maxBytes: 1_024)
        #expect(fileRootResult == ByteBoundedLRUPolicy.DiskBundlePruneResult(initialTotalBytes: 0, remainingBytes: 0, evictedURLs: []))
        #expect(fm.fileExists(atPath: reportJSON.path))
    }
}
