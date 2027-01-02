import Foundation
import MeekerCore
import UIKit

private final class CachedPayloadBox: NSObject {
    let payload: WhitePaperAssetPayload

    init(_ payload: WhitePaperAssetPayload) {
        self.payload = payload
    }
}

/// Persistent local disk + memory cache for White Paper reports and their generated visual assets
/// (Nano Banana PNG/JPEG figures + deterministic SVG charts) so reports render instantaneously
/// and export cleanly offline.
///
/// Memory lookups (`memoryReport`) never touch the filesystem so SwiftUI `View.body` stays 0 ms;
/// disk writes and cold-launch report warming run asynchronously on a dedicated serial `.utility` queue.
@MainActor
final class WhitePaperAssetCache {
    static let shared = WhitePaperAssetCache()

    private static let maxMemoryReports = 40
    private static let maxPayloadMemoryBytes = WhitePaperMemoryBudget.diskCachePayloadBytes
    private static let maxPayloadMemoryCount = WhitePaperMemoryBudget.diskCachePayloadEntries

    private var memoryReports: [String: WhitePaperReport] = [:]
    private var reportAccessOrder: [String] = []
    private var missingReportIds = BoundedNegativeLookupCache<String>(
        maxEntries: WhitePaperMemoryBudget.maxMissingReportLookupEntries
    )
    private let payloadCache = NSCache<NSString, CachedPayloadBox>()
    private var payloadKeysByReportId: [String: Set<String>] = [:]
    private var cacheGeneration: Int = 0
    private var nextMutationEpoch: Int = 0
    private var reportMutationEpoch: [String: Int] = [:]
    private var reportRemovalEpoch: [String: Int] = [:]
    private var assetMutationEpoch: [String: Int] = [:]
    private var memoryWarningObserver: NSObjectProtocol?

    private let ioQueue = DispatchQueue(label: "com.meeker.wpcache", qos: .utility)
    private let rootURL: URL

    private init() {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.rootURL = base.appendingPathComponent("meeker-whitepapers", isDirectory: true)

        payloadCache.name = "com.meeker.whitepaper.payloads"
        payloadCache.totalCostLimit = Self.maxPayloadMemoryBytes
        payloadCache.countLimit = Self.maxPayloadMemoryCount

        memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleMemoryWarning()
            }
        }
    }

    private func bumpReportMutationEpoch(for reportId: String) {
        nextMutationEpoch &+= 1
        reportMutationEpoch[reportId] = nextMutationEpoch
    }

    private func bumpReportRemovalEpoch(for reportId: String) {
        nextMutationEpoch &+= 1
        reportMutationEpoch[reportId] = nextMutationEpoch
        reportRemovalEpoch[reportId] = nextMutationEpoch
    }

    private func bumpAssetMutationEpoch(forKey key: String) {
        nextMutationEpoch &+= 1
        assetMutationEpoch[key] = nextMutationEpoch
    }

    private func handleMemoryWarning() {
        cacheGeneration &+= 1
        memoryReports.removeAll()
        reportAccessOrder.removeAll()
        missingReportIds.removeAll()
        payloadCache.removeAllObjects()
        payloadKeysByReportId.removeAll()
        reportMutationEpoch.removeAll()
        reportRemovalEpoch.removeAll()
        assetMutationEpoch.removeAll()
    }

    private func storeMemoryReport(_ report: WhitePaperReport) {
        memoryReports[report.id] = report
        missingReportIds.remove(report.id)
        ByteBoundedLRUPolicy.touch(report.id, in: &reportAccessOrder)
        while memoryReports.count > Self.maxMemoryReports, !reportAccessOrder.isEmpty {
            let oldestId = reportAccessOrder.removeFirst()
            memoryReports.removeValue(forKey: oldestId)
        }
    }

    private func storePayload(_ payload: WhitePaperAssetPayload, reportId: String, fileName: String) {
        let key = cacheKey(reportId: reportId, fileName: fileName)
        payloadCache.setObject(
            CachedPayloadBox(payload),
            forKey: key as NSString,
            cost: payload.data.count
        )
        payloadKeysByReportId[reportId, default: []].insert(key)
    }

    private nonisolated static func reportDirectory(rootURL: URL, reportId: String) -> URL {
        let safe = reportId.replacingOccurrences(of: #"[^A-Za-z0-9_-]"#, with: "", options: .regularExpression)
        return rootURL.appendingPathComponent(safe.isEmpty ? "report" : safe, isDirectory: true)
    }

    private nonisolated static func safeAssetFileName(_ raw: String) -> String? {
        guard !raw.isEmpty,
              raw != ".",
              raw != "..",
              !raw.contains("/"),
              !raw.contains("\\"),
              !raw.contains("\0"),
              raw.rangeOfCharacter(from: .controlCharacters) == nil,
              (raw as NSString).lastPathComponent == raw else {
            return nil
        }
        return raw
    }

    private nonisolated static func safeAssetFileURL(
        rootURL: URL,
        reportId: String,
        fileName: String
    ) -> (assetsDir: URL, fileURL: URL)? {
        guard let safeName = safeAssetFileName(fileName) else { return nil }
        let assetsDir = reportDirectory(rootURL: rootURL, reportId: reportId)
            .appendingPathComponent("assets", isDirectory: true)
        let fileURL = assetsDir.appendingPathComponent(safeName, isDirectory: false)
        let dirPath = assetsDir.standardizedFileURL.path
        let dirPrefix = dirPath.hasSuffix("/") ? dirPath : dirPath + "/"
        guard fileURL.standardizedFileURL.path.hasPrefix(dirPrefix) else {
            return nil
        }
        return (assetsDir, fileURL)
    }

    private func reportDirectory(reportId: String) -> URL {
        Self.reportDirectory(rootURL: rootURL, reportId: reportId)
    }

    private func cacheKey(reportId: String, fileName: String) -> String {
        "\(reportId)::\(fileName)"
    }

    /// Pure in-memory lookup safe for SwiftUI `View.body` — promotes LRU recency and never touches the filesystem.
    func memoryReport(reportId: String) -> WhitePaperReport? {
        guard let report = memoryReports[reportId] else { return nil }
        ByteBoundedLRUPolicy.touch(reportId, in: &reportAccessOrder)
        return report
    }

    /// Pure in-memory asset payload lookup safe for SwiftUI `View.body` — never performs filesystem I/O.
    func memoryPayload(reportId: String, fileName: String) -> WhitePaperAssetPayload? {
        guard let safeName = Self.safeAssetFileName(fileName) else { return nil }
        let key = cacheKey(reportId: reportId, fileName: safeName)
        return payloadCache.object(forKey: key as NSString)?.payload
    }

    func saveReport(_ report: WhitePaperReport) {
        bumpReportMutationEpoch(for: report.id)
        storeMemoryReport(report)
        let root = rootURL
        ioQueue.async {
            let dir = Self.reportDirectory(rootURL: root, reportId: report.id)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let url = dir.appendingPathComponent("report.json")
            if let encoded = try? JSONEncoder().encode(report) {
                try? encoded.write(to: url, options: AppleDataProtection.cacheWriteOptions)
                AppleDataProtection.applyProtection(to: url, excludeFromBackup: true)
            }
        }
    }

    private func touchReportDiskRecencyAsync(reportId: String) {
        let url = reportDirectory(reportId: reportId).appendingPathComponent("report.json")
        ioQueue.async {
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        }
    }

    func loadReport(reportId: String) -> WhitePaperReport? {
        if let cached = memoryReport(reportId: reportId) {
            touchReportDiskRecencyAsync(reportId: reportId)
            return cached
        }
        if missingReportIds.contains(reportId) { return nil }
        let url = reportDirectory(reportId: reportId).appendingPathComponent("report.json")
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(WhitePaperReport.self, from: data) else {
            missingReportIds.insert(reportId)
            return nil
        }
        // Touch modification date asynchronously on ioQueue so bundle-level LRU retains actively loaded reports.
        ioQueue.async {
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        }
        storeMemoryReport(decoded)
        return decoded
    }

    /// Loads a cached report from memory or off-main disk I/O (`ioQueue`) without blocking `@MainActor`.
    func loadReportAsync(reportId: String) async -> WhitePaperReport? {
        if let cached = memoryReport(reportId: reportId) {
            touchReportDiskRecencyAsync(reportId: reportId)
            return cached
        }
        if missingReportIds.contains(reportId) { return nil }
        let generation = cacheGeneration
        let startEpoch = reportMutationEpoch[reportId] ?? 0
        let root = rootURL
        let decoded: WhitePaperReport? = await withCheckedContinuation { continuation in
            ioQueue.async {
                let url = Self.reportDirectory(rootURL: root, reportId: reportId)
                    .appendingPathComponent("report.json")
                guard let data = try? Data(contentsOf: url),
                      let report = try? JSONDecoder().decode(WhitePaperReport.self, from: data) else {
                    continuation.resume(returning: nil)
                    return
                }
                try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
                continuation.resume(returning: report)
            }
        }
        guard generation == cacheGeneration else { return nil }
        // If saveReport or removeReport mutated this report while suspended, never resurrect or overwrite.
        if (reportMutationEpoch[reportId] ?? 0) != startEpoch {
            return memoryReport(reportId: reportId)
        }
        guard let decoded else {
            if memoryReports[reportId] == nil {
                missingReportIds.insert(reportId)
            }
            return nil
        }
        storeMemoryReport(decoded)
        return decoded
    }

    /// Warms uncached reports from disk off the main thread in one single batch.
    func warmReportsInBackground(reportIds: [String]) async -> [String: WhitePaperReport] {
        var seen = Set<String>()
        let toLoad = reportIds.filter {
            seen.insert($0).inserted && memoryReports[$0] == nil && !missingReportIds.contains($0)
        }
        guard !toLoad.isEmpty else { return [:] }
        let generation = cacheGeneration
        let startEpochs = toLoad.reduce(into: [String: Int]()) { acc, id in
            acc[id] = reportMutationEpoch[id] ?? 0
        }
        let root = rootURL
        let result: (loaded: [String: WhitePaperReport], missing: [String]) = await withCheckedContinuation { continuation in
            ioQueue.async {
                let decoder = JSONDecoder()
                var loaded: [String: WhitePaperReport] = [:]
                var missing: [String] = []
                for reportId in toLoad {
                    let url = Self.reportDirectory(rootURL: root, reportId: reportId).appendingPathComponent("report.json")
                    if let data = try? Data(contentsOf: url),
                       let decoded = try? decoder.decode(WhitePaperReport.self, from: data) {
                        loaded[reportId] = decoded
                    } else {
                        missing.append(reportId)
                    }
                }
                continuation.resume(returning: (loaded, missing))
            }
        }
        guard generation == cacheGeneration else { return [:] }
        var committed: [String: WhitePaperReport] = [:]
        // Store in reverse input order so newest/top-of-list reports remain retained if count exceeds cap.
        for id in toLoad.reversed() {
            guard (reportMutationEpoch[id] ?? 0) == startEpochs[id] else { continue }
            if let report = result.loaded[id] {
                storeMemoryReport(report)
                committed[id] = report
            }
        }
        for id in result.missing where memoryReports[id] == nil && (reportMutationEpoch[id] ?? 0) == startEpochs[id] {
            missingReportIds.insert(id)
        }
        return committed
    }

    func saveAsset(reportId: String, asset: WhitePaperAsset, data: Data, mimeType: String) {
        guard let safeName = Self.safeAssetFileName(asset.fileName) else { return }
        bumpAssetMutationEpoch(forKey: cacheKey(reportId: reportId, fileName: safeName))
        let payload = WhitePaperAssetPayload(mimeType: mimeType, data: data)
        storePayload(payload, reportId: reportId, fileName: safeName)

        let root = rootURL
        ioQueue.async {
            guard let resolved = Self.safeAssetFileURL(rootURL: root, reportId: reportId, fileName: safeName) else {
                return
            }
            try? FileManager.default.createDirectory(at: resolved.assetsDir, withIntermediateDirectories: true)
            try? data.write(to: resolved.fileURL, options: AppleDataProtection.cacheWriteOptions)
            AppleDataProtection.applyProtection(to: resolved.fileURL, excludeFromBackup: true)
            let reportDir = Self.reportDirectory(rootURL: root, reportId: reportId)
            Task { @MainActor in
                MeekerMediaCache.shared.scheduleBundleDiskPrune(
                    directory: root,
                    maxBytes: MeekerMediaCache.maxWhitePaperDiskBytes,
                    protectedDirectory: reportDir
                )
            }
        }
    }

    func loadAsset(reportId: String, asset: WhitePaperAsset) -> WhitePaperAssetPayload? {
        guard let resolved = Self.safeAssetFileURL(rootURL: rootURL, reportId: reportId, fileName: asset.fileName) else {
            return nil
        }
        let key = cacheKey(reportId: reportId, fileName: asset.fileName)
        if let cached = payloadCache.object(forKey: key as NSString) {
            return cached.payload
        }
        guard let data = try? Data(contentsOf: resolved.fileURL), !data.isEmpty else {
            return nil
        }
        // Touch modification date asynchronously so APFS LRU disk pruning retains actively viewed assets.
        let hitURL = resolved.fileURL
        ioQueue.async {
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: hitURL.path)
        }
        let payload = WhitePaperAssetPayload(mimeType: asset.mimeType, data: data)
        storePayload(payload, reportId: reportId, fileName: asset.fileName)
        return payload
    }

    /// Loads a cached white-paper asset from memory or off-main disk I/O (`ioQueue`) without blocking `@MainActor`.
    func loadAssetAsync(reportId: String, asset: WhitePaperAsset) async -> WhitePaperAssetPayload? {
        guard let resolved = Self.safeAssetFileURL(rootURL: rootURL, reportId: reportId, fileName: asset.fileName) else {
            return nil
        }
        let key = cacheKey(reportId: reportId, fileName: asset.fileName)
        if let cached = payloadCache.object(forKey: key as NSString) {
            return cached.payload
        }
        let generation = cacheGeneration
        let startRemovalEpoch = reportRemovalEpoch[reportId] ?? 0
        let startAssetEpoch = assetMutationEpoch[key] ?? 0
        let fileURL = resolved.fileURL
        let diskData: Data? = await withCheckedContinuation { continuation in
            ioQueue.async {
                guard let data = try? Data(contentsOf: fileURL), !data.isEmpty else {
                    continuation.resume(returning: nil)
                    return
                }
                try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: fileURL.path)
                continuation.resume(returning: data)
            }
        }
        guard generation == cacheGeneration else { return nil }
        if (reportRemovalEpoch[reportId] ?? 0) != startRemovalEpoch {
            return nil
        }
        if (assetMutationEpoch[key] ?? 0) != startAssetEpoch {
            return memoryPayload(reportId: reportId, fileName: asset.fileName)
        }
        guard let diskData else { return nil }
        let payload = WhitePaperAssetPayload(mimeType: asset.mimeType, data: diskData)
        storePayload(payload, reportId: reportId, fileName: asset.fileName)
        return payload
    }

    func cachedPayloads(for report: WhitePaperReport) -> [String: WhitePaperAssetPayload] {
        var map: [String: WhitePaperAssetPayload] = [:]
        for asset in report.assets {
            if let payload = loadAsset(reportId: report.id, asset: asset) {
                map[asset.fileName] = payload
                map[asset.id] = payload
            }
        }
        return map
    }

    /// Loads all locally cached visual assets for `report` asynchronously off `@MainActor`.
    func cachedPayloadsAsync(for report: WhitePaperReport) async -> [String: WhitePaperAssetPayload] {
        var map: [String: WhitePaperAssetPayload] = [:]
        for asset in report.assets {
            if let payload = await loadAssetAsync(reportId: report.id, asset: asset) {
                map[asset.fileName] = payload
                map[asset.id] = payload
            }
        }
        return map
    }

    func invalidateAsset(reportId: String, asset: WhitePaperAsset) {
        let fileKey = cacheKey(reportId: reportId, fileName: asset.fileName)
        bumpAssetMutationEpoch(forKey: fileKey)
        payloadCache.removeObject(forKey: fileKey as NSString)
        payloadKeysByReportId[reportId]?.remove(fileKey)
        let idKey = cacheKey(reportId: reportId, fileName: asset.id)
        if idKey != fileKey {
            bumpAssetMutationEpoch(forKey: idKey)
            payloadCache.removeObject(forKey: idKey as NSString)
            payloadKeysByReportId[reportId]?.remove(idKey)
        }
        if payloadKeysByReportId[reportId]?.isEmpty == true {
            payloadKeysByReportId.removeValue(forKey: reportId)
        }
        let root = rootURL
        let fileName = asset.fileName
        ioQueue.async {
            guard let resolved = Self.safeAssetFileURL(rootURL: root, reportId: reportId, fileName: fileName) else {
                return
            }
            try? FileManager.default.removeItem(at: resolved.fileURL)
        }
    }

    func removeReport(reportId: String) {
        bumpReportRemovalEpoch(for: reportId)
        memoryReports.removeValue(forKey: reportId)
        reportAccessOrder.removeAll { $0 == reportId }
        missingReportIds.insert(reportId)
        if let keys = payloadKeysByReportId.removeValue(forKey: reportId) {
            for key in keys {
                payloadCache.removeObject(forKey: key as NSString)
            }
        }
        let root = rootURL
        ioQueue.async {
            try? FileManager.default.removeItem(at: Self.reportDirectory(rootURL: root, reportId: reportId))
        }
    }

    /// Clears all cached White Paper reports and visual assets from memory and disk (e.g. on sign-out).
    /// Runs disk removal asynchronously on `ioQueue` (after bumping `cacheGeneration`) so `@MainActor`
    /// never blocks with QoS priority inversion.
    func clearAll() {
        cacheGeneration &+= 1
        memoryReports.removeAll()
        reportAccessOrder.removeAll()
        missingReportIds.removeAll()
        payloadCache.removeAllObjects()
        payloadKeysByReportId.removeAll()
        reportMutationEpoch.removeAll()
        reportRemovalEpoch.removeAll()
        assetMutationEpoch.removeAll()
        let root = rootURL
        ioQueue.async {
            try? FileManager.default.removeItem(at: root)
        }
    }
}
