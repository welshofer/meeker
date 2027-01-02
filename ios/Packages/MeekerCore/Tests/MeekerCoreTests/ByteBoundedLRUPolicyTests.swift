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

        let emptyListResult = ByteBoundedLRUPolicy.pruneBundleDirectories(in: [], maxBytes: 1_024)
        #expect(emptyListResult == ByteBoundedLRUPolicy.DiskBundlePruneResult(initialTotalBytes: 0, remainingBytes: 0, evictedURLs: []))
    }

    @Test("Multi-root LRU enforces one shared budget across all five studio roots, deduplicates canonical roots, skips symlinked roots, and evicts stray top-level files")
    func multiRootSharedBudgetDeduplicationSymlinkRootsAndStrayFiles() throws {
        let fm = FileManager.default
        let base = try makeTempCacheRoot("multi-root-shared")
        let outside = try makeTempCacheRoot("multi-root-outside")
        defer {
            try? fm.removeItem(at: base)
            try? fm.removeItem(at: outside)
        }

        let cache = ParallaxStoryCache(rootDirectory: base, maxDiskBytes: ParallaxStoryCache.defaultMaxDiskBytes)
        for root in cache.allCacheRootDirectories {
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
        }

        let now = Date()
        let tMinus20d = now.addingTimeInterval(-20 * 86_400)
        let tMinus9d = now.addingTimeInterval(-9 * 86_400)
        let tMinus7d = now.addingTimeInterval(-7 * 86_400)
        let tMinus5d = now.addingTimeInterval(-5 * 86_400)
        let tMinus3d = now.addingTimeInterval(-3 * 86_400)
        let kb = 1_024

        // External target behind a symlinked root URL; must never be counted or modified.
        let externalStudio = outside.appendingPathComponent("externalStudio", isDirectory: true)
        let externalHuge = externalStudio.appendingPathComponent("extBundle/huge.bin")
        try writeSizedFile(40 * kb, byte: 0x91, to: externalHuge, timestamp: tMinus20d)
        let symlinkStudio = base.appendingPathComponent("symlinkStudio", isDirectory: false)
        try fm.createSymbolicLink(at: symlinkStudio, withDestinationURL: externalStudio)
        let symlinkStudioDirURL = base.appendingPathComponent("symlinkStudio", isDirectory: true)
        let symlinkStudioDotURL = symlinkStudioDirURL.appendingPathComponent(".", isDirectory: true)

        // Symlinked ancestor pointing to `base` to create canonical-duplicate root spellings.
        let aliasBase = outside.appendingPathComponent("aliasBase", isDirectory: false)
        try fm.createSymbolicLink(at: aliasBase, withDestinationURL: base)

        // Populate all five studio roots with real countable bundles + one stray top-level regular file (20 KB total).
        let oldStoryDir = cache.storiesRootDirectory.appendingPathComponent("wp_1_story", isDirectory: true)
        try writeSizedFile(4 * kb, byte: 0x11, to: oldStoryDir.appendingPathComponent("index.html"), timestamp: tMinus9d)
        try setFileTimestamps(tMinus9d, at: oldStoryDir)

        let strayExplainerFile = cache.explainersRootDirectory.appendingPathComponent("stray.tmp")
        try writeSizedFile(4 * kb, byte: 0x12, to: strayExplainerFile, timestamp: tMinus7d)

        let oldTutDir = cache.tutorialsRootDirectory.appendingPathComponent("wp_1_tut", isDirectory: true)
        let oldTutSubdir = oldTutDir.appendingPathComponent("html", isDirectory: true)
        try writeSizedFile(4 * kb, byte: 0x13, to: oldTutSubdir.appendingPathComponent("tutorial.html"), timestamp: tMinus5d)
        try setFileTimestamps(tMinus5d, at: oldTutSubdir)
        try setFileTimestamps(tMinus5d, at: oldTutDir)

        let midSlidesDir = cache.slidesRootDirectory.appendingPathComponent("wp_1_slides", isDirectory: true)
        try writeSizedFile(4 * kb, byte: 0x14, to: midSlidesDir.appendingPathComponent("index.html"), timestamp: tMinus3d)
        try setFileTimestamps(tMinus3d, at: midSlidesDir)

        let freshMapDir = cache.knowledgeMapsRootDirectory.appendingPathComponent("wp_1_kmap", isDirectory: true)
        try writeSizedFile(4 * kb, byte: 0x15, to: freshMapDir.appendingPathComponent("index.html"), timestamp: now)
        try setFileTimestamps(now, at: freshMapDir)

        // Supply duplicate root spellings (trailing slash, dot, symlinked ancestor) plus symlinked & missing roots.
        let roots: [URL] = [
            cache.storiesRootDirectory,
            URL(fileURLWithPath: cache.storiesRootDirectory.path + "/", isDirectory: true),
            aliasBase.appendingPathComponent("stories", isDirectory: true),
            cache.tutorialsRootDirectory,
            cache.explainersRootDirectory,
            cache.explainersRootDirectory.appendingPathComponent(".", isDirectory: true),
            cache.slidesRootDirectory,
            cache.knowledgeMapsRootDirectory,
            symlinkStudioDirURL,
            symlinkStudioDotURL,
            base.appendingPathComponent("nonexistent_root", isDirectory: true),
        ]

        // Shared cap: 15 KB, 0.80 headroom target = 12 KB.
        // Without root deduplication or symlink-root skipping, initialTotalBytes would exceed 20 KB
        // and externalHuge (40 KB at tMinus20d) or duplicates would break accounting/eviction.
        let result = ByteBoundedLRUPolicy.pruneBundleDirectories(
            in: roots,
            maxBytes: Int64(15 * kb),
            targetHeadroomRatio: 0.80
        )

        #expect(result.initialTotalBytes == Int64(20 * kb))
        #expect(result.remainingBytes == Int64(12 * kb))
        #expect(result.remainingBytes <= Int64(12 * kb))
        #expect(result.evictedURLs.map(\.lastPathComponent) == ["wp_1_story", "stray.tmp"])

        #expect(!fm.fileExists(atPath: oldStoryDir.path))
        #expect(!fm.fileExists(atPath: strayExplainerFile.path))
        #expect(fm.fileExists(atPath: oldTutDir.path))
        #expect(fm.fileExists(atPath: midSlidesDir.path))
        #expect(fm.fileExists(atPath: freshMapDir.path))

        // Symlinked root and external target remain completely untouched.
        #expect((try? symlinkStudio.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true)
        #expect(fm.fileExists(atPath: externalHuge.path))
    }

    @Test("Multi-root LRU honors symlink-resolved protectedDirectory even when oversized alone; unprotected negative control evicts it")
    func multiRootProtectedDirectoryAcrossSymlinkedPaths() throws {
        let fm = FileManager.default
        let base = try makeTempCacheRoot("multi-root-protected")
        let outside = try makeTempCacheRoot("multi-root-protected-links")
        defer {
            try? fm.removeItem(at: base)
            try? fm.removeItem(at: outside)
        }

        let cache = ParallaxStoryCache(rootDirectory: base)
        let stories = cache.storiesRootDirectory
        let explainers = cache.explainersRootDirectory
        let slides = cache.slidesRootDirectory
        for root in [stories, explainers, slides] {
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
        }

        let now = Date()
        let tMinus10d = now.addingTimeInterval(-10 * 86_400)
        let tMinus5d = now.addingTimeInterval(-5 * 86_400)
        let tMinus2d = now.addingTimeInterval(-2 * 86_400)
        let kb = 1_024

        // Oversized (14 KB > 10 KB cap) AND oldest bundle under stories/.
        let oversizedProtectedDir = stories.appendingPathComponent("wp_giant_v1", isDirectory: true)
        try writeSizedFile(14 * kb, byte: 0x61, to: oversizedProtectedDir.appendingPathComponent("index.html"), timestamp: tMinus10d)
        try setFileTimestamps(tMinus10d, at: oversizedProtectedDir)

        let explainerSibling = explainers.appendingPathComponent("wp_exp_v1", isDirectory: true)
        try writeSizedFile(4 * kb, byte: 0x62, to: explainerSibling.appendingPathComponent("index.html"), timestamp: tMinus5d)
        try setFileTimestamps(tMinus5d, at: explainerSibling)

        let slidesSibling = slides.appendingPathComponent("wp_slides_v1", isDirectory: true)
        try writeSizedFile(4 * kb, byte: 0x63, to: slidesSibling.appendingPathComponent("index.html"), timestamp: tMinus2d)
        try setFileTimestamps(tMinus2d, at: slidesSibling)

        // Direct symlink pointing to the protected bundle directory.
        let directProtectedLink = outside.appendingPathComponent("directProtectedLink", isDirectory: false)
        try fm.createSymbolicLink(at: directProtectedLink, withDestinationURL: oversizedProtectedDir)

        let firstResult = ByteBoundedLRUPolicy.pruneBundleDirectories(
            in: [stories, explainers, slides],
            maxBytes: Int64(10 * kb),
            targetHeadroomRatio: 0.80,
            protectedDirectory: directProtectedLink
        )

        #expect(firstResult.initialTotalBytes == Int64(22 * kb))
        #expect(firstResult.remainingBytes == Int64(14 * kb))
        #expect(firstResult.evictedURLs.map(\.lastPathComponent) == ["wp_exp_v1", "wp_slides_v1"])
        #expect(fm.fileExists(atPath: oversizedProtectedDir.path))
        #expect(!fm.fileExists(atPath: explainerSibling.path))
        #expect(!fm.fileExists(atPath: slidesSibling.path))

        // Also match protectedDirectory via a symlinked ancestor path with trailing slash.
        let aliasBase = outside.appendingPathComponent("aliasBase", isDirectory: false)
        try fm.createSymbolicLink(at: aliasBase, withDestinationURL: base)
        let anotherSibling = explainers.appendingPathComponent("wp_exp_v2", isDirectory: true)
        try writeSizedFile(4 * kb, byte: 0x64, to: anotherSibling.appendingPathComponent("index.html"), timestamp: now)
        try setFileTimestamps(now, at: anotherSibling)

        let ancestorProtectedURL = URL(
            fileURLWithPath: aliasBase.appendingPathComponent("stories/wp_giant_v1").path + "/",
            isDirectory: true
        )
        let secondResult = ByteBoundedLRUPolicy.pruneBundleDirectories(
            in: [stories, explainers, slides],
            maxBytes: Int64(10 * kb),
            targetHeadroomRatio: 0.80,
            protectedDirectory: ancestorProtectedURL
        )

        #expect(secondResult.initialTotalBytes == Int64(18 * kb))
        #expect(secondResult.remainingBytes == Int64(14 * kb))
        #expect(secondResult.evictedURLs.map(\.lastPathComponent) == ["wp_exp_v2"])
        #expect(fm.fileExists(atPath: oversizedProtectedDir.path))

        // Negative control: without protectedDirectory, oversized bundle is evicted cleanly.
        let unprotectedResult = ByteBoundedLRUPolicy.pruneBundleDirectories(
            in: [stories, explainers, slides],
            maxBytes: Int64(10 * kb),
            targetHeadroomRatio: 0.80,
            protectedDirectory: nil
        )
        #expect(unprotectedResult.evictedURLs.map(\.lastPathComponent) == ["wp_giant_v1"])
        #expect(unprotectedResult.remainingBytes == 0)
        #expect(!fm.fileExists(atPath: oversizedProtectedDir.path))
    }

    @Test("ParallaxStoryCache integration: ignores top-level and nested symlinks, evicts stray files and oldest real bundle across studios, and protects active tutorial variantBundleDir")
    func parallaxStoryCacheMultiRootSymlinkSafetyAndIntegration() throws {
        let fm = FileManager.default
        let cacheRoot = try makeTempCacheRoot("parallax-cache-integration")
        let outside = try makeTempCacheRoot("parallax-cache-external")
        defer {
            try? fm.removeItem(at: cacheRoot)
            try? fm.removeItem(at: outside)
        }

        #expect(ParallaxStoryCache.defaultMaxDiskBytes == 150 * 1024 * 1024)

        let now = Date()
        let tMinus20d = now.addingTimeInterval(-20 * 86_400)
        let tMinus6d = now.addingTimeInterval(-6 * 86_400)
        let tMinus5d = now.addingTimeInterval(-5 * 86_400)
        let kb = 1_024

        // External 20 KB symlink targets backdated older than every real cache bundle.
        let externalFile = outside.appendingPathComponent("external_20kb.bin")
        try writeSizedFile(20 * kb, byte: 0xA1, to: externalFile, timestamp: tMinus20d)
        let externalDir = outside.appendingPathComponent("external_dir", isDirectory: true)
        let externalDirPayload = externalDir.appendingPathComponent("big_20kb.bin")
        try writeSizedFile(20 * kb, byte: 0xA2, to: externalDirPayload, timestamp: tMinus20d)

        let cache = ParallaxStoryCache(rootDirectory: cacheRoot, maxDiskBytes: Int64(12 * kb))

        // 1. Write an older real explainer bundle (5 KB) and backdate it to tMinus5d.
        let oldExplainerURL = try cache.writeExplainerHTML(
            reportId: "wp_old",
            variantId: "e1",
            data: Data(repeating: 0x21, count: 5 * kb)
        )
        let oldExplainerDir = oldExplainerURL.deletingLastPathComponent()
        try setFileTimestamps(tMinus5d, at: oldExplainerURL)
        try setFileTimestamps(tMinus5d, at: oldExplainerDir)

        // 2. Plant top-level symlinks (file + directory) inside studio cache roots pointing to 20 KB external targets.
        let topFileSymlink = cache.explainersRootDirectory.appendingPathComponent("symlink_old_file.html")
        try fm.createSymbolicLink(at: topFileSymlink, withDestinationURL: externalFile)
        try fm.createDirectory(at: cache.storiesRootDirectory, withIntermediateDirectories: true)
        let topDirSymlink = cache.storiesRootDirectory.appendingPathComponent("symlink_old_bundle")
        try fm.createSymbolicLink(at: topDirSymlink, withDestinationURL: externalDir)

        // 3. Plant a stray top-level regular file (2 KB, tMinus6d — older than oldExplainerDir) inside slides/.
        try fm.createDirectory(at: cache.slidesRootDirectory, withIntermediateDirectories: true)
        let straySlideFile = cache.slidesRootDirectory.appendingPathComponent("stray_slide.tmp")
        try writeSizedFile(2 * kb, byte: 0x22, to: straySlideFile, timestamp: tMinus6d)

        // 4. Write a fresh 5 KB parallax story bundle (total real bytes = 5 + 2 + 5 = 12 KB == maxDiskBytes).
        // Under the pre-unification implementation that followed symlinks, the 20 KB symlink targets would push
        // total bytes past 12 KB here and prematurely evict oldExplainerDir (or remove symlinks).
        let freshStoryURL = try cache.writeParallaxStoryBundle(
            reportId: "wp_fresh",
            variantId: "s1",
            htmlData: Data(repeating: 0x23, count: 3 * kb),
            layers: [(fileName: "bg.png", data: Data(repeating: 0x24, count: 2 * kb))]
        )
        #expect(fm.fileExists(atPath: oldExplainerURL.path))
        #expect(fm.fileExists(atPath: straySlideFile.path))

        // Plant nested file, directory, and dangling symlinks inside the fresh story's layers/ directory.
        let freshLayersDir = cache.parallaxStoryLayersDirectory(reportId: "wp_fresh", variantId: "s1")
        let nestedFileLink = freshLayersDir.appendingPathComponent("linked_20kb.png")
        try fm.createSymbolicLink(at: nestedFileLink, withDestinationURL: externalFile)
        let nestedDirLink = freshLayersDir.appendingPathComponent("linked_dir")
        try fm.createSymbolicLink(at: nestedDirLink, withDestinationURL: externalDir)
        let nestedDanglingLink = freshLayersDir.appendingPathComponent("dangling.png")
        try fm.createSymbolicLink(atPath: nestedDanglingLink.path, withDestinationPath: "/nonexistent/meeker-parallax-target")

        // 5. Write a 3 KB knowledge map bundle -> real bytes reach 15 KB > 12 KB (target = 9.6 KB).
        // Eviction must remove straySlideFile (2 KB, tMinus6d -> 13 KB) and oldExplainerDir (5 KB, tMinus5d -> 8 KB <= 9.6 KB),
        // while ignoring all symlinks and preserving freshStory + newMap + external targets.
        let newMapURL = try cache.writeKnowledgeMapHTML(
            reportId: "wp_new",
            variantId: "k1",
            data: Data(repeating: 0x25, count: 3 * kb)
        )

        #expect(!fm.fileExists(atPath: straySlideFile.path))
        #expect(!fm.fileExists(atPath: oldExplainerDir.path))
        #expect(fm.fileExists(atPath: freshStoryURL.path))
        #expect(fm.fileExists(atPath: newMapURL.path))

        // Verify exact real-byte accounting (5 KB freshStory + 3 KB newMap = 8 KB; 0 bytes from symlinks).
        let auditResult = ByteBoundedLRUPolicy.pruneBundleDirectories(
            in: cache.allCacheRootDirectories,
            maxBytes: Int64(12 * kb),
            targetHeadroomRatio: 0.80
        )
        #expect(auditResult.initialTotalBytes == Int64(8 * kb))
        #expect(auditResult.remainingBytes == Int64(8 * kb))
        #expect(auditResult.evictedURLs.isEmpty)

        // All symlinks and external targets must remain completely untouched.
        #expect((try? topFileSymlink.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true)
        #expect((try? topDirSymlink.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true)
        #expect((try? nestedFileLink.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true)
        #expect((try? nestedDirLink.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true)
        #expect((try? nestedDanglingLink.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true)
        #expect(fm.fileExists(atPath: externalFile.path))
        #expect(fm.fileExists(atPath: externalDirPayload.path))

        // 6. Writing an oversized tutorial (14 KB > 12 KB) must protect its variantBundleDir while evicting older studio bundles.
        let oversizedTutURL = try cache.writeTutorialFile(
            reportId: "wp_tut",
            variantId: "t1",
            ext: "html",
            data: Data(repeating: 0x26, count: 14 * kb)
        )
        #expect(fm.fileExists(atPath: oversizedTutURL.path))
        #expect(cache.cachedTutorialFileURL(reportId: "wp_tut", variantId: "t1", ext: "html")?.standardizedFileURL == oversizedTutURL.standardizedFileURL)
        #expect(!fm.fileExists(atPath: freshStoryURL.path))
        #expect(!fm.fileExists(atPath: newMapURL.path))
    }
}
