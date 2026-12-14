import Foundation
import MeekerCore

/// Persistent local disk + memory cache for White Paper reports and their generated visual assets
/// (Nano Banana PNG/JPEG figures + deterministic SVG charts) so reports render instantaneously
/// and export cleanly offline.
@MainActor
final class WhitePaperAssetCache {
    static let shared = WhitePaperAssetCache()

    private var memoryReports: [String: WhitePaperReport] = [:]
    private var memoryPayloads: [String: WhitePaperAssetPayload] = [:]

    private init() {}

    private var rootDirectory: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("meeker-whitepapers", isDirectory: true)
    }

    private func reportDirectory(reportId: String) -> URL {
        let safe = reportId.replacingOccurrences(of: #"[^A-Za-z0-9_-]"#, with: "", options: .regularExpression)
        return rootDirectory.appendingPathComponent(safe.isEmpty ? "report" : safe, isDirectory: true)
    }

    private func cacheKey(reportId: String, fileName: String) -> String {
        "\(reportId)::\(fileName)"
    }

    func saveReport(_ report: WhitePaperReport) {
        memoryReports[report.id] = report
        let dir = reportDirectory(reportId: report.id)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("report.json")
        if let encoded = try? JSONEncoder().encode(report) {
            try? encoded.write(to: url, options: [.atomic])
        }
    }

    func loadReport(reportId: String) -> WhitePaperReport? {
        if let cached = memoryReports[reportId] { return cached }
        let url = reportDirectory(reportId: reportId).appendingPathComponent("report.json")
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(WhitePaperReport.self, from: data) else {
            return nil
        }
        memoryReports[reportId] = decoded
        return decoded
    }

    func saveAsset(reportId: String, asset: WhitePaperAsset, data: Data, mimeType: String) {
        let payload = WhitePaperAssetPayload(mimeType: mimeType, data: data)
        memoryPayloads[cacheKey(reportId: reportId, fileName: asset.fileName)] = payload
        memoryPayloads[cacheKey(reportId: reportId, fileName: asset.id)] = payload

        let assetsDir = reportDirectory(reportId: reportId).appendingPathComponent("assets", isDirectory: true)
        try? FileManager.default.createDirectory(at: assetsDir, withIntermediateDirectories: true)
        let fileURL = assetsDir.appendingPathComponent(asset.fileName)
        try? data.write(to: fileURL, options: [.atomic])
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
        let fileURL = reportDirectory(reportId: reportId)
            .appendingPathComponent("assets", isDirectory: true)
            .appendingPathComponent(asset.fileName)
        try? FileManager.default.removeItem(at: fileURL)
    }

    func removeReport(reportId: String) {
        memoryReports.removeValue(forKey: reportId)
        let prefix = "\(reportId)::"
        memoryPayloads = memoryPayloads.filter { !$0.key.hasPrefix(prefix) }
        try? FileManager.default.removeItem(at: reportDirectory(reportId: reportId))
    }
}
