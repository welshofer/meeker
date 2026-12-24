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
    private static let maxPayloadMemoryBytes = 48 * 1024 * 1024
    private static let maxPayloadMemoryCount = 80

    private var memoryReports: [String: WhitePaperReport] = [:]
    private var reportAccessOrder: [String] = []
    private var missingReportIds: Set<String> = []
    private let payloadCache = NSCache<NSString, CachedPayloadBox>()
    private var payloadKeysByReportId: [String: Set<String>] = [:]
    private var cacheGeneration: Int = 0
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

    private func handleMemoryWarning() {
        memoryReports.removeAll()
        reportAccessOrder.removeAll()
        payloadCache.removeAllObjects()
        payloadKeysByReportId.removeAll()
    }

    private func storeMemoryReport(_ report: WhitePaperReport) {
        memoryReports[report.id] = report
        missingReportIds.remove(report.id)
        if let existingIdx = reportAccessOrder.firstIndex(of: report.id) {
            reportAccessOrder.remove(at: existingIdx)
        }
        reportAccessOrder.append(report.id)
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

    /// Pure in-memory lookup safe for SwiftUI `View.body` — never performs filesystem I/O.
    func memoryReport(reportId: String) -> WhitePaperReport? {
        memoryReports[reportId]
    }

    func saveReport(_ report: WhitePaperReport) {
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

    func loadReport(reportId: String) -> WhitePaperReport? {
        if let cached = memoryReports[reportId] { return cached }
        if missingReportIds.contains(reportId) { return nil }
        let url = reportDirectory(reportId: reportId).appendingPathComponent("report.json")
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(WhitePaperReport.self, from: data) else {
            missingReportIds.insert(reportId)
            return nil
        }
        storeMemoryReport(decoded)
        return decoded
    }

    /// Warms uncached reports from disk off the main thread in one single batch.
    func warmReportsInBackground(reportIds: [String]) async -> [String: WhitePaperReport] {
        let toLoad = reportIds.filter { memoryReports[$0] == nil && !missingReportIds.contains($0) }
        guard !toLoad.isEmpty else { return [:] }
        let generation = cacheGeneration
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
        // Store in reverse input order so newest/top-of-list reports remain retained if count exceeds cap.
        for id in toLoad.reversed() {
            if let report = result.loaded[id] {
                storeMemoryReport(report)
            }
        }
        for id in result.missing where memoryReports[id] == nil {
            missingReportIds.insert(id)
        }
        return result.loaded
    }

    func saveAsset(reportId: String, asset: WhitePaperAsset, data: Data, mimeType: String) {
        guard let safeName = Self.safeAssetFileName(asset.fileName) else { return }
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
            Task { @MainActor in
                MeekerMediaCache.shared.scheduleDiskPrune(
                    directory: root,
                    maxBytes: MeekerMediaCache.maxWhitePaperDiskBytes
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
        guard generation == cacheGeneration, let diskData else { return nil }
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

    func invalidateAsset(reportId: String, asset: WhitePaperAsset) {
        let fileKey = cacheKey(reportId: reportId, fileName: asset.fileName)
        payloadCache.removeObject(forKey: fileKey as NSString)
        payloadKeysByReportId[reportId]?.remove(fileKey)
        let idKey = cacheKey(reportId: reportId, fileName: asset.id)
        if idKey != fileKey {
            payloadCache.removeObject(forKey: idKey as NSString)
            payloadKeysByReportId[reportId]?.remove(idKey)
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
        cacheGeneration += 1
        memoryReports.removeAll()
        reportAccessOrder.removeAll()
        missingReportIds.removeAll()
        payloadCache.removeAllObjects()
        payloadKeysByReportId.removeAll()
        let root = rootURL
        ioQueue.async {
            try? FileManager.default.removeItem(at: root)
        }
    }
}
