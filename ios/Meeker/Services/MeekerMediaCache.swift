import Foundation
import ImageIO
import MeekerCore
import UIKit

/// Thread-safe, byte-bounded `UIImage` cache with ImageIO downsampling and off-main-thread
/// pixel decompression (`preparingForDisplay()`). Eliminates synchronous Base64/`UIImage(data:)`
/// decoding inside SwiftUI `init`/`body` and bounds uncompressed bitmap memory against Jetsam kills.
final class DecodedImageCache: @unchecked Sendable {
    static let shared = DecodedImageCache()

    private let cache = NSCache<NSString, UIImage>()
    private let generationLock = NSLock()
    private var cacheGeneration: UInt64 = 0
    private var memoryWarningObserver: NSObjectProtocol?

    private init() {
        cache.name = "com.meeker.decoded.images"
        cache.totalCostLimit = 48 * 1024 * 1024
        cache.countLimit = 64
        memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.removeAll()
        }
    }

    deinit {
        if let observer = memoryWarningObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    private func currentGeneration() -> UInt64 {
        generationLock.withLock { cacheGeneration }
    }

    func cachedImage(forKey key: String) -> UIImage? {
        cache.object(forKey: key as NSString)
    }

    func removeAll() {
        generationLock.withLock {
            cacheGeneration &+= 1
            cache.removeAllObjects()
        }
    }

    /// Synchronously decodes (and optionally downsamples) image bytes into a display-ready `UIImage`.
    /// Call from background tasks (`Task.detached`) — never from SwiftUI `View.body`.
    static func decodeAndPrepare(data: Data, maxPixelDimension: CGFloat? = nil) -> UIImage? {
        guard !data.isEmpty else { return nil }
        if let maxPx = maxPixelDimension, maxPx > 0,
           let cg = ThumbnailDecodePolicy.downsampledCGImage(data: data, maxPixelDimension: Double(maxPx)) {
            let img = UIImage(cgImage: cg)
            return img.preparingForDisplay() ?? img
        }
        guard let img = UIImage(data: data) else { return nil }
        return img.preparingForDisplay() ?? img
    }

    /// Hashes content-fingerprinted key and decodes/downsamples off `@MainActor`, preventing
    /// main-thread SHA-256 stalls and post-sign-out cache repopulation.
    func image(
        namespace: String,
        id: String,
        data: Data,
        maxPixelDimension: Double
    ) async -> UIImage? {
        guard !data.isEmpty else { return nil }
        let generation = currentGeneration()
        let key = ThumbnailDecodePolicy.cacheKey(
            namespace: namespace,
            id: id,
            maxPixelDimension: maxPixelDimension,
            payload: data
        )
        if let existing = cachedImage(forKey: key) {
            return existing
        }
        let decoded = Self.decodeAndPrepare(data: data, maxPixelDimension: CGFloat(maxPixelDimension))
        if let decoded {
            store(decoded, forKey: key, expectedGeneration: generation)
        }
        return decoded
    }

    func image(forKey key: String, data: Data, maxPixelDimension: CGFloat? = nil) async -> UIImage? {
        if let existing = cachedImage(forKey: key) {
            return existing
        }
        let generation = currentGeneration()
        let decoded = await Task.detached(priority: .userInitiated) {
            Self.decodeAndPrepare(data: data, maxPixelDimension: maxPixelDimension)
        }.value
        if let decoded {
            store(decoded, forKey: key, expectedGeneration: generation)
        }
        return decoded
    }

    func image(forKey key: String, base64: String, maxPixelDimension: CGFloat? = nil) async -> UIImage? {
        if let existing = cachedImage(forKey: key) {
            return existing
        }
        let generation = currentGeneration()
        let decoded = await Task.detached(priority: .userInitiated) {
            guard let data = Data(base64Encoded: base64, options: .ignoreUnknownCharacters) else { return nil as UIImage? }
            return Self.decodeAndPrepare(data: data, maxPixelDimension: maxPixelDimension)
        }.value
        if let decoded {
            store(decoded, forKey: key, expectedGeneration: generation)
        }
        return decoded
    }

    private func store(_ image: UIImage, forKey key: String, expectedGeneration: UInt64) {
        let pixelWidth = image.cgImage?.width ?? Int(image.size.width * image.scale)
        let pixelHeight = image.cgImage?.height ?? Int(image.size.height * image.scale)
        let cost = max(1, pixelWidth * pixelHeight * 4)
        generationLock.withLock {
            guard cacheGeneration == expectedGeneration else { return }
            cache.setObject(image, forKey: key as NSString, cost: cost)
        }
    }
}

/// Reusable thread-safe, memory-bounded `Data` cache backed by `NSCache`.
/// Automatically evicts entries under cost/count limits and flushes immediately on
/// `UIApplication.didReceiveMemoryWarningNotification`.
final class BoundedDataCache: @unchecked Sendable {
    private let cache = NSCache<NSString, NSData>()
    private var memoryWarningObserver: NSObjectProtocol?

    init(totalCostLimit: Int, countLimit: Int, name: String? = nil) {
        cache.totalCostLimit = max(0, totalCostLimit)
        cache.countLimit = max(0, countLimit)
        if let name {
            cache.name = name
        }
        memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.removeAll()
        }
    }

    deinit {
        if let observer = memoryWarningObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    func data(forKey key: String) -> Data? {
        cache.object(forKey: key as NSString) as Data?
    }

    func setData(_ data: Data, forKey key: String) {
        cache.setObject(data as NSData, forKey: key as NSString, cost: data.count)
    }

    func removeData(forKey key: String) {
        cache.removeObject(forKey: key as NSString)
    }

    func removeAll() {
        cache.removeAllObjects()
    }
}

/// Centralized bounded-LRU disk cache pruner for Meeker media directories.
///
/// All directory enumeration and file removal runs exclusively off the main thread on a
/// private serial `.utility` queue. Per-directory scheduling is throttled (at most once
/// every 30 seconds, with a trailing coalesced pass for write bursts) to avoid redundant
/// filesystem scans while keeping total disk usage bounded with 20% headroom.
@MainActor
final class MeekerMediaCache {
    static let shared = MeekerMediaCache()

    static let maxVideoDiskBytes: Int64 = 250 * 1024 * 1024
    static let maxInfographicDiskBytes: Int64 = 60 * 1024 * 1024
    static let maxVideoThumbDiskBytes: Int64 = 40 * 1024 * 1024
    static let maxAudioDiskBytes: Int64 = 120 * 1024 * 1024
    static let maxWhitePaperDiskBytes: Int64 = 80 * 1024 * 1024
    static let maxTemporaryExportsDiskBytes: Int64 = 60 * 1024 * 1024
    static let maxTemporaryBackupsDiskBytes: Int64 = 25 * 1024 * 1024

    private static let minPruneInterval: TimeInterval = 30
    private nonisolated static let targetHeadroomRatio: Double = 0.80

    private enum DiskPruneMode: Sendable {
        case flatFiles
        case bundleDirectories
    }

    private let ioQueue = DispatchQueue(label: "com.meeker.mediacache.prune", qos: .utility)
    private var lastPruneScheduledUptime: [String: TimeInterval] = [:]
    private var pendingTrailingPrunes: [String: Task<Void, Never>] = [:]
    private var pendingTrailingProtectedDirectories: [String: URL] = [:]

    private init() {}

    /// Schedules an asynchronous flat file-level LRU disk prune for `directory` if it exceeds `maxBytes`.
    /// Throttled per directory path to at most once every 30 seconds (leading-edge immediate
    /// on first call, plus a single trailing coalesced pass if writes occur during cooldown).
    func scheduleDiskPrune(directory: URL, maxBytes: Int64) {
        scheduleDiskPrune(
            directory: directory,
            maxBytes: maxBytes,
            mode: .flatFiles,
            protectedDirectory: nil
        )
    }

    /// Schedules an asynchronous bundle-directory LRU disk prune for `directory` if it exceeds `maxBytes`.
    /// Evicts whole immediate report subdirectories (plus any stray top-level regular files) as atomic units
    /// while preserving `protectedDirectory` if provided. Shares the 30-second per-directory coalescing
    /// throttle and 0.80 headroom ratio.
    func scheduleBundleDiskPrune(
        directory: URL,
        maxBytes: Int64,
        protectedDirectory: URL? = nil
    ) {
        scheduleDiskPrune(
            directory: directory,
            maxBytes: maxBytes,
            mode: .bundleDirectories,
            protectedDirectory: protectedDirectory
        )
    }

    private func scheduleDiskPrune(
        directory: URL,
        maxBytes: Int64,
        mode: DiskPruneMode,
        protectedDirectory: URL?
    ) {
        guard maxBytes > 0 else { return }

        let key = directory.standardizedFileURL.path
        let now = ProcessInfo.processInfo.systemUptime

        if let last = lastPruneScheduledUptime[key] {
            let elapsed = now - last
            if elapsed < Self.minPruneInterval {
                if let protectedDirectory {
                    pendingTrailingProtectedDirectories[key] = protectedDirectory
                }
                if pendingTrailingPrunes[key] == nil {
                    let remainingSeconds = max(0.5, Self.minPruneInterval - elapsed)
                    pendingTrailingPrunes[key] = Task { @MainActor [weak self] in
                        try? await Task.sleep(for: .seconds(remainingSeconds))
                        guard let self, !Task.isCancelled else { return }
                        self.pendingTrailingPrunes.removeValue(forKey: key)
                        let trailingProtected = self.pendingTrailingProtectedDirectories.removeValue(forKey: key)
                        self.enqueueDiskPruneNow(
                            directory: directory,
                            key: key,
                            maxBytes: maxBytes,
                            mode: mode,
                            protectedDirectory: trailingProtected
                        )
                    }
                }
                return
            }
        }

        pendingTrailingPrunes.removeValue(forKey: key)?.cancel()
        pendingTrailingProtectedDirectories.removeValue(forKey: key)
        enqueueDiskPruneNow(
            directory: directory,
            key: key,
            maxBytes: maxBytes,
            mode: mode,
            protectedDirectory: protectedDirectory
        )
    }

    /// Schedules background LRU pruning across all known Meeker media cache directories
    /// inside `Caches` and temporary share/backup directories inside `tmp`.
    func pruneAllKnownCachesInBackground() {
        if let cachesDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first {
            let knownFlatCaches: [(folder: String, maxBytes: Int64)] = [
                ("MeekerVideos", Self.maxVideoDiskBytes),
                ("MeekerInfographics", Self.maxInfographicDiskBytes),
                ("MeekerVideoThumbs", Self.maxVideoThumbDiskBytes),
                ("MeekerFullAudio", Self.maxAudioDiskBytes),
                ("MeekerAudioCache", 40 * 1024 * 1024),
            ]
            for entry in knownFlatCaches {
                let dir = cachesDir.appendingPathComponent(entry.folder, isDirectory: true)
                scheduleDiskPrune(directory: dir, maxBytes: entry.maxBytes)
            }
            let whitePapersDir = cachesDir.appendingPathComponent("meeker-whitepapers", isDirectory: true)
            scheduleBundleDiskPrune(directory: whitePapersDir, maxBytes: Self.maxWhitePaperDiskBytes)
        }
        scheduleDiskPrune(
            directory: TemporaryExport.exportsRootDirectory,
            maxBytes: Self.maxTemporaryExportsDiskBytes
        )
        scheduleDiskPrune(
            directory: FileManager.default.temporaryDirectory.appendingPathComponent("MeekerPPTXExports", isDirectory: true),
            maxBytes: Self.maxTemporaryExportsDiskBytes
        )
        scheduleDiskPrune(
            directory: MeekerBackupCodec.backupsRootDirectory,
            maxBytes: Self.maxTemporaryBackupsDiskBytes
        )
        ioQueue.async {
            _ = AccountBoundaryCleanup.purgeTransientAudioFiles(olderThanSeconds: 86_400)
        }
    }

    private func enqueueDiskPruneNow(
        directory: URL,
        key: String,
        maxBytes: Int64,
        mode: DiskPruneMode,
        protectedDirectory: URL?
    ) {
        lastPruneScheduledUptime[key] = ProcessInfo.processInfo.systemUptime
        ioQueue.async {
            switch mode {
            case .flatFiles:
                Self.pruneDirectoryOnIOQueue(directory: directory, maxBytes: maxBytes)
            case .bundleDirectories:
                _ = ByteBoundedLRUPolicy.pruneBundleDirectories(
                    in: directory,
                    maxBytes: maxBytes,
                    targetHeadroomRatio: Self.targetHeadroomRatio,
                    protectedDirectory: protectedDirectory
                )
            }
        }
    }

    private nonisolated static func pruneDirectoryOnIOQueue(directory: URL, maxBytes: Int64) {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: directory.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            return
        }

        let resourceKeys: Set<URLResourceKey> = [
            .isRegularFileKey,
            .isDirectoryKey,
            .fileSizeKey,
            .totalFileAllocatedSizeKey,
            .contentAccessDateKey,
            .contentModificationDateKey,
        ]

        guard let enumerator = fm.enumerator(
            at: directory,
            includingPropertiesForKeys: Array(resourceKeys),
            options: [.skipsHiddenFiles]
        ) else {
            return
        }

        struct CachedFileEntry {
            let url: URL
            let size: Int64
            let lastUsedDate: Date
        }

        var files: [CachedFileEntry] = []
        var subdirectories: [URL] = []
        var totalBytes: Int64 = 0

        while let item = enumerator.nextObject() as? URL {
            guard let values = try? item.resourceValues(forKeys: resourceKeys) else {
                continue
            }
            if values.isDirectory == true {
                subdirectories.append(item)
                continue
            }
            guard values.isRegularFile == true else { continue }

            let fileSize = max(0, Int64(values.fileSize ?? values.totalFileAllocatedSize ?? 0))
            let lastUsedDate: Date
            if let accessDate = values.contentAccessDate, let modDate = values.contentModificationDate {
                lastUsedDate = max(accessDate, modDate)
            } else {
                lastUsedDate = values.contentAccessDate ?? values.contentModificationDate ?? .distantPast
            }

            files.append(CachedFileEntry(url: item, size: fileSize, lastUsedDate: lastUsedDate))
            totalBytes += fileSize
        }

        guard totalBytes > maxBytes else { return }

        let targetBytes = Int64(Double(maxBytes) * Self.targetHeadroomRatio)
        files.sort { $0.lastUsedDate < $1.lastUsedDate }

        for entry in files {
            guard totalBytes > targetBytes else { break }
            do {
                try fm.removeItem(at: entry.url)
                totalBytes = max(0, totalBytes - entry.size)
            } catch {
                // Entry may have been deleted concurrently or temporarily locked; continue pruning.
            }
        }

        // Remove empty subdirectories deepest-first (never removing the root cache directory itself).
        let sortedSubdirectories = subdirectories.sorted {
            $0.pathComponents.count > $1.pathComponents.count
        }
        for dirURL in sortedSubdirectories {
            if let contents = try? fm.contentsOfDirectory(atPath: dirURL.path), contents.isEmpty {
                try? fm.removeItem(at: dirURL)
            }
        }
    }
}
