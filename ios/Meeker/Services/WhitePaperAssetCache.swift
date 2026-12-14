import Foundation
import MeekerCore

/// Persistent local disk + memory cache for White Paper reports and their generated visual assets
/// (Nano Banana PNG/JPEG figures + deterministic SVG charts) so reports render instantaneously
/// and export cleanly offline.
///
/// Memory lookups (`memoryReport`) never touch the filesystem so SwiftUI `View.body` stays 0 ms;
/// disk writes and cold-launch report warming run asynchronously on a dedicated serial `.utility` queue.
@MainActor
final class WhitePaperAssetCache {
    static let shared = WhitePaperAssetCache()

    private var memoryReports: [String: WhitePaperReport] = [:]
    private var missingReportIds: Set<String> = []
    private var memoryPayloads: [String: WhitePaperAssetPayload] = [:]

    private let ioQueue = DispatchQueue(label: "com.meeker.wpcache", qos: .utility)
    private let rootURL: URL

    private init() {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.rootURL = base.appendingPathComponent("meeker-whitepapers", isDirectory: true)
    }

    private nonisolated static func reportDirectory(rootURL: URL, reportId: String) -> URL {
        let safe = reportId.replacingOccurrences(of: #"[^A-Za-z0-9_-]"#, with: "", options: .regularExpression)
        return rootURL.appendingPathComponent(safe.isEmpty ? "report" : safe, isDirectory: true)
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
        memoryReports[report.id] = report
        missingReportIds.remove(report.id)
        let root = rootURL
        ioQueue.async {
            let dir = Self.reportDirectory(rootURL: root, reportId: report.id)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let url = dir.appendingPathComponent("report.json")
            if let encoded = try? JSONEncoder().encode(report) {
                try? encoded.write(to: url, options: [.atomic])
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
        memoryReports[reportId] = decoded
        return decoded
    }

    /// Warms uncached reports from disk off the main thread in one single batch.
    func warmReportsInBackground(reportIds: [String]) async -> [String: WhitePaperReport] {
        let toLoad = reportIds.filter { memoryReports[$0] == nil && !missingReportIds.contains($0) }
        guard !toLoad.isEmpty else { return [:] }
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
        for (id, report) in result.loaded {
            memoryReports[id] = report
            missingReportIds.remove(id)
        }
        for id in result.missing where memoryReports[id] == nil {
            missingReportIds.insert(id)
        }
        return result.loaded
    }

    func saveAsset(reportId: String, asset: WhitePaperAsset, data: Data, mimeType: String) {
        let payload = WhitePaperAssetPayload(mimeType: mimeType, data: data)
        memoryPayloads[cacheKey(reportId: reportId, fileName: asset.fileName)] = payload
        memoryPayloads[cacheKey(reportId: reportId, fileName: asset.id)] = payload

        let root = rootURL
        let fileName = asset.fileName
        ioQueue.async {
            let assetsDir = Self.reportDirectory(rootURL: root, reportId: reportId).appendingPathComponent("assets", isDirectory: true)
            try? FileManager.default.createDirectory(at: assetsDir, withIntermediateDirectories: true)
            let fileURL = assetsDir.appendingPathComponent(fileName)
            try? data.write(to: fileURL, options: [.atomic])
        }
    }

    func loadAsset(reportId: String, asset: WhitePaperAsset) -> WhitePaperAssetPayload? {
        if let mem = memoryPayloads[cacheKey(reportId: reportId, fileName: asset.fileName)] {
            return mem
        }
        let fileURL = reportDirectory(reportId: reportId)
            .appendingPathComponent("assets", isDirectory: true)
            .appendingPathComponent(asset.fileName)
        guard let data = try? Data(contentsOf: fileURL), !data.isEmpty else {
            return nil
        }
        let payload = WhitePaperAssetPayload(mimeType: asset.mimeType, data: data)
        memoryPayloads[cacheKey(reportId: reportId, fileName: asset.fileName)] = payload
        memoryPayloads[cacheKey(reportId: reportId, fileName: asset.id)] = payload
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
        memoryPayloads.removeValue(forKey: cacheKey(reportId: reportId, fileName: asset.fileName))
        memoryPayloads.removeValue(forKey: cacheKey(reportId: reportId, fileName: asset.id))
        let root = rootURL
        let fileName = asset.fileName
        ioQueue.async {
            let fileURL = Self.reportDirectory(rootURL: root, reportId: reportId)
                .appendingPathComponent("assets", isDirectory: true)
                .appendingPathComponent(fileName)
            try? FileManager.default.removeItem(at: fileURL)
        }
    }

    func removeReport(reportId: String) {
        memoryReports.removeValue(forKey: reportId)
        missingReportIds.insert(reportId)
        let prefix = "\(reportId)::"
        memoryPayloads = memoryPayloads.filter { !$0.key.hasPrefix(prefix) }
        let root = rootURL
        ioQueue.async {
            try? FileManager.default.removeItem(at: Self.reportDirectory(rootURL: root, reportId: reportId))
        }
    }
}
