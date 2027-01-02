import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif
#if canImport(CryptoKit)
import CryptoKit
#endif
#if canImport(ImageIO)
import ImageIO
#endif

public enum ParallaxStoryCacheError: Error, LocalizedError, Equatable, Sendable {
    case emptyHTML
    case invalidLayerFileName(String)
    case emptyLayerData(String)

    public var errorDescription: String? {
        switch self {
        case .emptyHTML:
            return "Parallax story HTML payload is empty."
        case .invalidLayerFileName(let name):
            return "Invalid parallax story layer filename: \(name)"
        case .emptyLayerData(let name):
            return "Parallax story layer payload is empty: \(name)"
        }
    }
}

/// Persistent bounded-LRU local disk cache for 2.5D Parallax Story bundles (`index.html` + `layers/*`).
///
/// Designed so `WKWebView.loadFileURL(indexURL, allowingReadAccessTo: bundleDir)` renders offline
/// at 120 Hz with zero authentication or CORS friction.
///
/// Foundation-only and thread-safe (`Sendable`) so it runs identically across iOS, macOS, and unit tests
/// without conflicting with the iOS app target's UIKit-backed `MeekerMediaCache`.
public final class ParallaxStoryCache: @unchecked Sendable {
    public static let shared = ParallaxStoryCache()
    public static let defaultMaxDiskBytes: Int64 = 150 * 1024 * 1024

    private static let targetHeadroomRatio: Double = 0.80

    public let rootDirectory: URL
    public let maxDiskBytes: Int64

    private let lock = NSLock()

    public init(
        rootDirectory: URL? = nil,
        maxDiskBytes: Int64 = ParallaxStoryCache.defaultMaxDiskBytes
    ) {
        if let rootDirectory {
            self.rootDirectory = rootDirectory
        } else {
            let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.rootDirectory = base.appendingPathComponent("MeekerMediaCache", isDirectory: true)
        }
        self.maxDiskBytes = max(0, maxDiskBytes)
    }

    public var storiesRootDirectory: URL {
        rootDirectory.appendingPathComponent("stories", isDirectory: true)
    }

    public var tutorialsRootDirectory: URL {
        rootDirectory.appendingPathComponent("tutorials", isDirectory: true)
    }

    public var explainersRootDirectory: URL {
        rootDirectory.appendingPathComponent("explainers", isDirectory: true)
    }

    public var slidesRootDirectory: URL {
        rootDirectory.appendingPathComponent("slides", isDirectory: true)
    }

    public var knowledgeMapsRootDirectory: URL {
        rootDirectory.appendingPathComponent("knowledge_maps", isDirectory: true)
    }

    public var allCacheRootDirectories: [URL] {
        [
            storiesRootDirectory,
            tutorialsRootDirectory,
            explainersRootDirectory,
            slidesRootDirectory,
            knowledgeMapsRootDirectory,
        ]
    }

    /// Returns an isolated per-variant directory under `slides/` for offline `WKWebView` sandboxing.
    public func slidesDirectory(reportId: String, variantId: String) -> URL {
        let safeReport = Self.sanitizeDirectorySegment(reportId, fallback: "report")
        let safeVariant = Self.sanitizeDirectorySegment(variantId, fallback: "variant")
        return slidesRootDirectory
            .appendingPathComponent("\(safeReport)_\(safeVariant)", isDirectory: true)
    }

    public func slidesHTMLURL(reportId: String, variantId: String) -> URL {
        slidesDirectory(reportId: reportId, variantId: variantId)
            .appendingPathComponent("index.html", isDirectory: false)
    }

    public func cachedSlidesHTMLURL(reportId: String, variantId: String) -> URL? {
        lock.lock()
        defer { lock.unlock() }
        let url = slidesHTMLURL(reportId: reportId, variantId: variantId)
        guard Self.isNonEmptyRegularFile(at: url) else { return nil }
        Self.touchAccessDate(at: url, date: Date())
        return url
    }

    @discardableResult
    public func writeSlidesHTML(reportId: String, variantId: String, data: Data) throws -> URL {
        guard !data.isEmpty else { throw ParallaxStoryCacheError.emptyHTML }
        lock.lock()
        defer { lock.unlock() }
        let fm = FileManager.default
        let url = slidesHTMLURL(reportId: reportId, variantId: variantId)
        let parentDir = url.deletingLastPathComponent()
        try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)
        try data.write(to: url, options: AppleDataProtection.cacheWriteOptions)
        AppleDataProtection.applyProtection(to: url, excludeFromBackup: true)
        Self.touchAccessDate(at: url, date: Date())
        Self.touchAccessDate(at: parentDir, date: Date())
        evictStoriesIfNeededLocked(preserving: parentDir)
        return url
    }

    /// Returns an isolated per-variant directory under `explainers/` for offline `WKWebView` sandboxing.
    public func explainerDirectory(reportId: String, variantId: String) -> URL {
        let safeReport = Self.sanitizeDirectorySegment(reportId, fallback: "report")
        let safeVariant = Self.sanitizeDirectorySegment(variantId, fallback: "variant")
        return explainersRootDirectory
            .appendingPathComponent("\(safeReport)_\(safeVariant)", isDirectory: true)
    }

    public func explainerHTMLURL(reportId: String, variantId: String) -> URL {
        explainerDirectory(reportId: reportId, variantId: variantId)
            .appendingPathComponent("index.html", isDirectory: false)
    }

    public func cachedExplainerHTMLURL(reportId: String, variantId: String) -> URL? {
        lock.lock()
        defer { lock.unlock() }
        let url = explainerHTMLURL(reportId: reportId, variantId: variantId)
        guard Self.isNonEmptyRegularFile(at: url) else { return nil }
        Self.touchAccessDate(at: url, date: Date())
        return url
    }

    @discardableResult
    public func writeExplainerHTML(reportId: String, variantId: String, data: Data) throws -> URL {
        guard !data.isEmpty else { throw ParallaxStoryCacheError.emptyHTML }
        lock.lock()
        defer { lock.unlock() }
        let fm = FileManager.default
        let url = explainerHTMLURL(reportId: reportId, variantId: variantId)
        let parentDir = url.deletingLastPathComponent()
        try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)
        try data.write(to: url, options: AppleDataProtection.cacheWriteOptions)
        AppleDataProtection.applyProtection(to: url, excludeFromBackup: true)
        Self.touchAccessDate(at: url, date: Date())
        Self.touchAccessDate(at: parentDir, date: Date())
        evictStoriesIfNeededLocked(preserving: parentDir)
        return url
    }

    /// Returns an isolated directory per `(reportId, variantId, ext)` under `tutorials/`
    /// so `WKWebView.loadFileURL(_:allowingReadAccessTo:)` never exposes sibling tutorials,
    /// PDFs, worksheets, or audio files to JavaScript running in a cached tutorial HTML document.
    public func tutorialDirectory(reportId: String, variantId: String, ext: String) -> URL {
        let safeReport = Self.sanitizeDirectorySegment(reportId, fallback: "report")
        let safeVariant = Self.sanitizeDirectorySegment(variantId, fallback: "variant")
        let cleanExt = ext.lowercased().filter { $0.isLetter || $0.isNumber }
        let safeExt = cleanExt.isEmpty ? "dat" : cleanExt
        return tutorialsRootDirectory
            .appendingPathComponent("\(safeReport)_\(safeVariant)", isDirectory: true)
            .appendingPathComponent(safeExt, isDirectory: true)
    }

    public func tutorialFileURL(reportId: String, variantId: String, ext: String) -> URL {
        let cleanExt = ext.lowercased().filter { $0.isLetter || $0.isNumber }
        let safeExt = cleanExt.isEmpty ? "dat" : cleanExt
        return tutorialDirectory(reportId: reportId, variantId: variantId, ext: safeExt)
            .appendingPathComponent("tutorial.\(safeExt)", isDirectory: false)
    }

    public func cachedTutorialFileURL(reportId: String, variantId: String, ext: String) -> URL? {
        lock.lock()
        defer { lock.unlock() }
        let url = tutorialFileURL(reportId: reportId, variantId: variantId, ext: ext)
        guard Self.isNonEmptyRegularFile(at: url) else { return nil }
        Self.touchAccessDate(at: url, date: Date())
        return url
    }

    @discardableResult
    public func writeTutorialFile(reportId: String, variantId: String, ext: String, data: Data) throws -> URL {
        lock.lock()
        defer { lock.unlock() }
        let fm = FileManager.default
        let url = tutorialFileURL(reportId: reportId, variantId: variantId, ext: ext)
        let parentDir = url.deletingLastPathComponent()
        try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)
        try data.write(to: url, options: AppleDataProtection.cacheWriteOptions)
        AppleDataProtection.applyProtection(to: url, excludeFromBackup: true)
        Self.touchAccessDate(at: url, date: Date())
        Self.touchAccessDate(at: parentDir, date: Date())
        let variantBundleDir = parentDir.deletingLastPathComponent()
        Self.touchAccessDate(at: variantBundleDir, date: Date())
        evictStoriesIfNeededLocked(preserving: variantBundleDir)
        return url
    }

    /// Returns an isolated per-variant directory under `knowledge_maps/` for offline `WKWebView` sandboxing.
    public func knowledgeMapDirectory(reportId: String, variantId: String) -> URL {
        let safeReport = Self.sanitizeDirectorySegment(reportId, fallback: "report")
        let safeVariant = Self.sanitizeDirectorySegment(variantId, fallback: "variant")
        return knowledgeMapsRootDirectory
            .appendingPathComponent("\(safeReport)_\(safeVariant)", isDirectory: true)
    }

    public func knowledgeMapHTMLURL(reportId: String, variantId: String) -> URL {
        knowledgeMapDirectory(reportId: reportId, variantId: variantId)
            .appendingPathComponent("index.html", isDirectory: false)
    }

    public func cachedKnowledgeMapHTMLURL(reportId: String, variantId: String) -> URL? {
        lock.lock()
        defer { lock.unlock() }
        let url = knowledgeMapHTMLURL(reportId: reportId, variantId: variantId)
        guard Self.isNonEmptyRegularFile(at: url) else { return nil }
        Self.touchAccessDate(at: url, date: Date())
        return url
    }

    @discardableResult
    public func writeKnowledgeMapHTML(reportId: String, variantId: String, data: Data) throws -> URL {
        guard !data.isEmpty else { throw ParallaxStoryCacheError.emptyHTML }
        lock.lock()
        defer { lock.unlock() }
        let fm = FileManager.default
        let url = knowledgeMapHTMLURL(reportId: reportId, variantId: variantId)
        let parentDir = url.deletingLastPathComponent()
        try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)
        try data.write(to: url, options: AppleDataProtection.cacheWriteOptions)
        AppleDataProtection.applyProtection(to: url, excludeFromBackup: true)
        Self.touchAccessDate(at: url, date: Date())
        Self.touchAccessDate(at: parentDir, date: Date())
        evictStoriesIfNeededLocked(preserving: parentDir)
        return url
    }

    /// Returns the sanitized bundle directory `stories/<safeReportId>_<safeVariantId>/` under `rootDirectory`.
    public func parallaxStoryDirectory(reportId: String, variantId: String) -> URL {
        let safeReport = Self.sanitizeDirectorySegment(reportId, fallback: "report")
        let safeVariant = Self.sanitizeDirectorySegment(variantId, fallback: "variant")
        return storiesRootDirectory.appendingPathComponent("\(safeReport)_\(safeVariant)", isDirectory: true)
    }

    /// Returns the `layers/` subdirectory for a cached 2.5D Parallax Story bundle.
    public func parallaxStoryLayersDirectory(reportId: String, variantId: String) -> URL {
        parallaxStoryDirectory(reportId: reportId, variantId: variantId)
            .appendingPathComponent("layers", isDirectory: true)
    }

    /// Returns the local `index.html` URL ONLY if `index.html` AND every file in `expectedLayerFiles`
    /// exist inside `layers/` and are non-empty. Touches access timestamps on a hit to keep the bundle hot.
    public func cachedParallaxStoryIndexURL(
        reportId: String,
        variantId: String,
        expectedLayerFiles: [String]
    ) -> URL? {
        lock.lock()
        defer { lock.unlock() }

        let bundleDir = parallaxStoryDirectory(reportId: reportId, variantId: variantId)
        let indexURL = bundleDir.appendingPathComponent("index.html", isDirectory: false)
        guard Self.isNonEmptyRegularFile(at: indexURL) else {
            return nil
        }

        let layersDir = bundleDir.appendingPathComponent("layers", isDirectory: true)
        for expected in expectedLayerFiles {
            guard let safeName = Self.sanitizeLayerFileName(expected) else {
                return nil
            }
            let layerURL = layersDir.appendingPathComponent(safeName, isDirectory: false)
            guard Self.isNonEmptyRegularFile(at: layerURL) else {
                return nil
            }
        }

        let now = Date()
        Self.touchAccessDate(at: indexURL, date: now)
        Self.touchAccessDate(at: bundleDir, date: now)
        return indexURL
    }

    /// Atomically writes `layers/<fileName>` and `index.html`, touches access timestamps, enforces
    /// the bounded-LRU disk budget, and returns the local `index.html` URL.
    @discardableResult
    public func writeParallaxStoryBundle(
        reportId: String,
        variantId: String,
        htmlData: Data,
        layers: [(fileName: String, data: Data)]
    ) throws -> URL {
        guard !htmlData.isEmpty else {
            throw ParallaxStoryCacheError.emptyHTML
        }

        var validatedLayers: [(safeName: String, data: Data)] = []
        validatedLayers.reserveCapacity(layers.count)
        for entry in layers {
            guard let safeName = Self.sanitizeLayerFileName(entry.fileName) else {
                throw ParallaxStoryCacheError.invalidLayerFileName(entry.fileName)
            }
            guard !entry.data.isEmpty else {
                throw ParallaxStoryCacheError.emptyLayerData(entry.fileName)
            }
            validatedLayers.append((safeName: safeName, data: entry.data))
        }

        lock.lock()
        defer { lock.unlock() }

        let fm = FileManager.default
        let bundleDir = parallaxStoryDirectory(reportId: reportId, variantId: variantId)
        let layersDir = bundleDir.appendingPathComponent("layers", isDirectory: true)
        try fm.createDirectory(at: layersDir, withIntermediateDirectories: true)

        for layer in validatedLayers {
            let targetURL = layersDir.appendingPathComponent(layer.safeName, isDirectory: false)
            try layer.data.write(to: targetURL, options: AppleDataProtection.cacheWriteOptions)
            AppleDataProtection.applyProtection(to: targetURL, excludeFromBackup: true)
        }

        let indexURL = bundleDir.appendingPathComponent("index.html", isDirectory: false)
        try htmlData.write(to: indexURL, options: AppleDataProtection.cacheWriteOptions)
        AppleDataProtection.applyProtection(to: indexURL, excludeFromBackup: true)

        let now = Date()
        Self.touchAccessDate(at: indexURL, date: now)
        Self.touchAccessDate(at: bundleDir, date: now)

        evictStoriesIfNeededLocked(preserving: bundleDir)
        return indexURL
    }

    /// Deletes a specific cached story bundle directory if present.
    public func removeParallaxStory(reportId: String, variantId: String) {
        lock.lock()
        defer { lock.unlock() }
        let bundleDir = parallaxStoryDirectory(reportId: reportId, variantId: variantId)
        try? FileManager.default.removeItem(at: bundleDir)
    }

    /// Synchronously removes all cached offline studio bundles on disk (stories, tutorials,
    /// explainers, native slides, and knowledge maps) — e.g., on sign-out or account switch.
    public func clearAll() {
        lock.lock()
        defer { lock.unlock() }
        let fm = FileManager.default
        for dir in allCacheRootDirectories {
            guard fm.fileExists(atPath: dir.path) else { continue }
            do {
                try fm.removeItem(at: dir)
            } catch {
                if let entries = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
                    for entry in entries {
                        try? fm.removeItem(at: entry)
                    }
                }
            }
        }
    }

    /// Manually runs the bounded-LRU eviction pass against `maxDiskBytes` across all studio bundle caches.
    public func pruneStoriesIfNeeded() {
        lock.lock()
        defer { lock.unlock() }
        evictStoriesIfNeededLocked(preserving: nil)
    }

    private func evictStoriesIfNeededLocked(preserving protectedDir: URL?) {
        guard maxDiskBytes > 0 else { return }

        let fm = FileManager.default

        struct StoryBundleEntry {
            let directory: URL
            let totalBytes: Int64
            let lastUsedDate: Date
        }

        let protectedPath = protectedDir?.standardizedFileURL.path
        var bundles: [StoryBundleEntry] = []
        var totalBytes: Int64 = 0

        for cacheRoot in allCacheRootDirectories {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: cacheRoot.path, isDirectory: &isDir), isDir.boolValue else {
                continue
            }
            guard let entries = try? fm.contentsOfDirectory(
                at: cacheRoot,
                includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey, .contentAccessDateKey],
                options: [.skipsHiddenFiles]
            ) else {
                continue
            }
            for entryURL in entries {
                guard let values = try? entryURL.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey, .contentAccessDateKey]),
                      values.isDirectory == true else {
                    continue
                }
                let stats = Self.measureBundleDirectory(entryURL, directoryValues: values)
                bundles.append(StoryBundleEntry(
                    directory: entryURL,
                    totalBytes: stats.totalBytes,
                    lastUsedDate: stats.lastUsedDate
                ))
                totalBytes += stats.totalBytes
            }
        }

        guard totalBytes > maxDiskBytes else { return }

        let targetBytes = Int64(Double(maxDiskBytes) * Self.targetHeadroomRatio)
        bundles.sort { lhs, rhs in
            if lhs.lastUsedDate != rhs.lastUsedDate {
                return lhs.lastUsedDate < rhs.lastUsedDate
            }
            return lhs.directory.path < rhs.directory.path
        }

        for bundle in bundles {
            guard totalBytes > targetBytes else { break }
            if let protectedPath, bundle.directory.standardizedFileURL.path == protectedPath {
                continue
            }
            do {
                try fm.removeItem(at: bundle.directory)
                totalBytes = max(0, totalBytes - bundle.totalBytes)
            } catch {
                // Best-effort eviction; continue to next oldest bundle.
            }
        }
    }

    private static func measureBundleDirectory(
        _ directory: URL,
        directoryValues: URLResourceValues
    ) -> (totalBytes: Int64, lastUsedDate: Date) {
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [
            .isRegularFileKey,
            .fileSizeKey,
            .totalFileAllocatedSizeKey,
            .contentAccessDateKey,
            .contentModificationDateKey,
        ]

        var totalBytes: Int64 = 0
        var latestDate = maxDate(directoryValues.contentAccessDate, directoryValues.contentModificationDate) ?? .distantPast

        if let enumerator = fm.enumerator(
            at: directory,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles]
        ) {
            while let item = enumerator.nextObject() as? URL {
                guard let vals = try? item.resourceValues(forKeys: keys),
                      vals.isRegularFile == true else {
                    continue
                }
                let size = max(0, Int64(vals.fileSize ?? vals.totalFileAllocatedSize ?? 0))
                totalBytes += size
                if let fileDate = maxDate(vals.contentAccessDate, vals.contentModificationDate),
                   fileDate > latestDate {
                    latestDate = fileDate
                }
            }
        }
        return (totalBytes, latestDate)
    }

    private static func maxDate(_ lhs: Date?, _ rhs: Date?) -> Date? {
        switch (lhs, rhs) {
        case let (a?, b?): return max(a, b)
        case let (a?, nil): return a
        case let (nil, b?): return b
        case (nil, nil): return nil
        }
    }

    private static func isNonEmptyRegularFile(at url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true,
              let size = values.fileSize,
              size > 0 else {
            return false
        }
        return true
    }

    private static func touchAccessDate(at url: URL, date: Date) {
        try? FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
    }

    private static func sanitizeDirectorySegment(_ raw: String, fallback: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let replaced = trimmed.replacingOccurrences(
            of: #"[^A-Za-z0-9_-]"#,
            with: "-",
            options: .regularExpression
        )
        let collapsed = replaced
            .replacingOccurrences(of: #"-{2,}"#, with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-_"))
        let clamped = String(collapsed.prefix(80))
        return clamped.isEmpty ? fallback : clamped
    }

    private static func sanitizeLayerFileName(_ raw: String) -> String? {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("layers/") {
            trimmed = String(trimmed.dropFirst("layers/".count))
        }
        guard !trimmed.isEmpty,
              !trimmed.contains("/"),
              !trimmed.contains("\\"),
              !trimmed.contains(".."),
              !trimmed.hasPrefix(".") else {
            return nil
        }
        let safe = trimmed.replacingOccurrences(
            of: #"[^A-Za-z0-9._-]"#,
            with: "_",
            options: .regularExpression
        )
        guard !safe.isEmpty, safe != ".", safe != "..", !safe.hasPrefix(".") else {
            return nil
        }
        return safe
    }
}

/// Offline security policy for 2.5D Parallax Story `WKWebView` bundles.
///
/// Story bundles render local `index.html` and `layers/*` assets via `loadFileURL` with inline JS.
/// This policy generates a WebKit Content Blocker rule list that blocks network subresource egress
/// (`http`, `https`, `ws`, `wss`, `ftp`) while leaving top-level `document` navigations to
/// `WKNavigationDelegate` so user-tapped external links can still open in Safari.
public enum ParallaxStoryWebPolicy {
    public static let offlineContentRuleListIdentifier = "com.meeker.parallax.offline-egress-v1"

    /// Documented Apple WebKit content-blocker resource types for all non-document subresources.
    public static let blockedSubresourceTypes: [String] = [
        "image",
        "style-sheet",
        "script",
        "font",
        "raw",
        "svg-document",
        "media",
        "popup",
    ]

    /// ASCII regex patterns without `|` alternation for strict WebKit content-blocker compatibility.
    public static let blockedURLFilterPatterns: [String] = [
        "^https?://",
        "^wss?://",
        "^ftp://",
    ]

    public static var offlineContentRuleListJSON: String {
        let typesJSON = blockedSubresourceTypes.map { "\"\($0)\"" }.joined(separator: ",")
        let rules = blockedURLFilterPatterns.map { pattern in
            "{\"trigger\":{\"url-filter\":\"\(pattern)\",\"resource-type\":[\(typesJSON)]},\"action\":{\"type\":\"block\"}}"
        }
        return "[\(rules.joined(separator: ","))]"
    }

    /// Returns `true` only when `url` is a `file://` URL whose symlink-resolved standardized path
    /// stays strictly within `bundleRoot`.
    public static func isAllowedFileNavigation(url: URL, bundleRoot: URL) -> Bool {
        guard url.isFileURL else { return false }
        let rootPath = bundleRoot.resolvingSymlinksInPath().standardizedFileURL.path
        let urlPath = url.resolvingSymlinksInPath().standardizedFileURL.path
        let rootPrefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        return urlPath == rootPath || urlPath.hasPrefix(rootPrefix)
    }
}

/// Shared thumbnail sizing, content-fingerprinted cache keying, and non-upscaling `ImageIO`
/// downsampling policy used across Projects, Studio, Parallax, and Memory visual loaders.
public enum ThumbnailDecodePolicy {
    public static let shelfCardMaxPixelDimension: Double = 600
    public static let parallaxCardMaxPixelDimension: Double = 960
    public static let sessionVisualMaxPixelDimension: Double = 1600

    /// Produces a deterministic, content-fingerprinted cache key so identical bytes hit
    /// `DecodedImageCache` in O(1) while regenerated assets with the same ID invalidate automatically.
    public static func cacheKey(
        namespace: String,
        id: String,
        maxPixelDimension: Double,
        payload: Data
    ) -> String {
        let clamped = clampedPixelBound(maxPixelDimension)
        let digestHex = fingerprintHex(for: payload)
        return "\(namespace)::\(id)::px\(clamped)::\(payload.count)::\(digestHex)"
    }

    private static func clampedPixelBound(_ value: Double) -> Int {
        guard value.isFinite, value > 0 else { return 1 }
        return max(1, Int(min(value.rounded(.up), Double(Int32.max))))
    }

    private static func fingerprintHex(for data: Data) -> String {
        #if canImport(CryptoKit)
        let digest = SHA256.hash(data: data)
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
        #else
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in data {
            hash ^= UInt64(byte)
            hash = hash &* 1_099_511_628_211
        }
        return String(format: "%016llx", hash)
        #endif
    }

    #if canImport(ImageIO) && canImport(CoreGraphics)
    /// Decodes `data` into a `CGImage` bounded to `maxPixelDimension` via `ImageIO` thumbnailing
    /// without decoding a full-resolution RGBA bitmap first and without upscaling smaller images.
    public static func downsampledCGImage(data: Data, maxPixelDimension: Double) -> CGImage? {
        guard !data.isEmpty, maxPixelDimension.isFinite, maxPixelDimension > 0 else {
            return nil
        }
        let sourceOpts: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOpts as CFDictionary) else {
            return nil
        }
        let requestedMaxPx = clampedPixelBound(maxPixelDimension)
        var effectiveMaxPx = requestedMaxPx
        if let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let width = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
           let height = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue {
            let nativeMax = max(width, height)
            if nativeMax > 0, nativeMax < Double(requestedMaxPx) {
                effectiveMaxPx = clampedPixelBound(nativeMax)
            }
        }
        let thumbOpts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: effectiveMaxPx,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOpts as CFDictionary)
    }
    #endif
}

/// Pure LRU + byte-budget eviction helper shared across Meeker's in-memory and disk media caches.
///
/// For in-memory caches, tracks access recency (`order`, oldest at index 0) alongside exact byte counts
/// and evicts oldest entries until both `maxEntries` and `maxBytes` are satisfied while never evicting
/// any key in `protectedKeys` (so a freshly fetched asset or active poll stays resident).
///
/// For bundle-structured disk caches (such as `meeker-whitepapers`), evicts whole immediate report
/// subdirectories (plus any stray top-level regular files) as atomic units by bundle recency.
public enum ByteBoundedLRUPolicy {
    public static let defaultDiskHeadroomRatio: Double = 0.80

    public struct DiskBundlePruneResult: Equatable, Sendable {
        public let initialTotalBytes: Int64
        public let remainingBytes: Int64
        public let evictedURLs: [URL]

        public init(initialTotalBytes: Int64, remainingBytes: Int64, evictedURLs: [URL]) {
            self.initialTotalBytes = initialTotalBytes
            self.remainingBytes = remainingBytes
            self.evictedURLs = evictedURLs
        }
    }

    /// Marks `key` as most-recently-used in `order` (oldest at index 0, newest at end).
    public static func touch<Key: Hashable>(_ key: Key, in order: inout [Key]) {
        if let idx = order.firstIndex(of: key) {
            if idx == order.count - 1 { return }
            order.remove(at: idx)
        }
        order.append(key)
    }

    /// Prunes stale keys from `order` and evicts oldest unprotected entries from `storage` until
    /// `storage.count <= maxEntries` and total measured bytes `<= maxBytes`.
    /// Returns the evicted keys in eviction order.
    @discardableResult
    public static func enforceBudget<Key: Hashable, Value>(
        storage: inout [Key: Value],
        order: inout [Key],
        protectedKeys: Set<Key>,
        maxEntries: Int,
        maxBytes: Int,
        byteCount: (Value) -> Int
    ) -> [Key] {
        let safeMaxEntries = max(0, maxEntries)
        let safeMaxBytes = max(0, maxBytes)

        order.removeAll { storage[$0] == nil }

        var totalBytes = storage.values.reduce(into: 0) { sum, value in
            sum += max(0, byteCount(value))
        }
        var evicted: [Key] = []

        while storage.count > safeMaxEntries || totalBytes > safeMaxBytes {
            if let victimIdx = order.firstIndex(where: { !protectedKeys.contains($0) }) {
                let victim = order.remove(at: victimIdx)
                if let removed = storage.removeValue(forKey: victim) {
                    totalBytes = max(0, totalBytes - max(0, byteCount(removed)))
                    evicted.append(victim)
                }
            } else if let orphan = storage.keys.first(where: { !protectedKeys.contains($0) }) {
                if let removed = storage.removeValue(forKey: orphan) {
                    totalBytes = max(0, totalBytes - max(0, byteCount(removed)))
                    evicted.append(orphan)
                }
            } else {
                break
            }
        }
        return evicted
    }

    /// Evicts oldest immediate report bundle subdirectories (and any stray top-level regular files)
    /// under `directory` as atomic units whenever total regular-file bytes exceed `maxBytes`,
    /// pruning down to `Int64(Double(maxBytes) * targetHeadroomRatio)`.
    ///
    /// - Skips hidden entries and symbolic links at both the top level and inside bundle subtrees
    ///   without following symlink targets or counting their bytes.
    /// - Measures each immediate subdirectory by total non-hidden regular descendant file bytes and
    ///   the maximum `contentAccessDate` / `contentModificationDate` across the directory and its
    ///   non-hidden, non-symlink descendants.
    /// - Never evicts `protectedDirectory` (matched by symlink-resolved standardized path), even if
    ///   it exceeds `maxBytes` on its own.
    @discardableResult
    public static func pruneBundleDirectories(
        in directory: URL,
        maxBytes: Int64,
        targetHeadroomRatio: Double = defaultDiskHeadroomRatio,
        protectedDirectory: URL? = nil
    ) -> DiskBundlePruneResult {
        guard maxBytes > 0 else {
            return DiskBundlePruneResult(initialTotalBytes: 0, remainingBytes: 0, evictedURLs: [])
        }

        let fm = FileManager.default
        guard (try? directory.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true else {
            return DiskBundlePruneResult(initialTotalBytes: 0, remainingBytes: 0, evictedURLs: [])
        }
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: directory.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            return DiskBundlePruneResult(initialTotalBytes: 0, remainingBytes: 0, evictedURLs: [])
        }

        let resourceKeys: Set<URLResourceKey> = [
            .isSymbolicLinkKey,
            .isDirectoryKey,
            .isRegularFileKey,
            .fileSizeKey,
            .totalFileAllocatedSizeKey,
            .contentAccessDateKey,
            .contentModificationDateKey,
        ]

        guard let topLevelEntries = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: Array(resourceKeys),
            options: [.skipsHiddenFiles]
        ) else {
            return DiskBundlePruneResult(initialTotalBytes: 0, remainingBytes: 0, evictedURLs: [])
        }

        struct EvictionUnit {
            let url: URL
            let resolvedPath: String
            let isDirectory: Bool
            let totalBytes: Int64
            let lastUsedDate: Date
        }

        var units: [EvictionUnit] = []
        units.reserveCapacity(topLevelEntries.count)
        var totalBytes: Int64 = 0

        for entryURL in topLevelEntries {
            guard let values = try? entryURL.resourceValues(forKeys: resourceKeys) else {
                continue
            }
            guard values.isSymbolicLink != true else { continue }

            let resolvedPath = entryURL.resolvingSymlinksInPath().standardizedFileURL.path
            if values.isDirectory == true {
                let stats = measureBundleSubtree(
                    entryURL,
                    directoryValues: values,
                    resourceKeys: resourceKeys,
                    fileManager: fm
                )
                units.append(EvictionUnit(
                    url: entryURL,
                    resolvedPath: resolvedPath,
                    isDirectory: true,
                    totalBytes: stats.totalBytes,
                    lastUsedDate: stats.lastUsedDate
                ))
                totalBytes = saturatingAdd(totalBytes, stats.totalBytes)
            } else if values.isRegularFile == true {
                let size = max(0, Int64(values.fileSize ?? values.totalFileAllocatedSize ?? 0))
                let lastUsedDate = latestDate(values.contentAccessDate, values.contentModificationDate) ?? .distantPast
                units.append(EvictionUnit(
                    url: entryURL,
                    resolvedPath: resolvedPath,
                    isDirectory: false,
                    totalBytes: size,
                    lastUsedDate: lastUsedDate
                ))
                totalBytes = saturatingAdd(totalBytes, size)
            }
        }

        let initialTotalBytes = totalBytes
        guard totalBytes > maxBytes else {
            return DiskBundlePruneResult(
                initialTotalBytes: initialTotalBytes,
                remainingBytes: totalBytes,
                evictedURLs: []
            )
        }

        let clampedRatio: Double
        if targetHeadroomRatio.isFinite {
            clampedRatio = min(1.0, max(0.0, targetHeadroomRatio))
        } else {
            clampedRatio = defaultDiskHeadroomRatio
        }
        let targetBytes: Int64
        if clampedRatio >= 1.0 {
            targetBytes = maxBytes
        } else if clampedRatio <= 0.0 {
            targetBytes = 0
        } else {
            targetBytes = min(maxBytes, max(0, Int64(Double(maxBytes) * clampedRatio)))
        }

        let protectedPath = protectedDirectory?.resolvingSymlinksInPath().standardizedFileURL.path

        units.sort { lhs, rhs in
            if lhs.lastUsedDate != rhs.lastUsedDate {
                return lhs.lastUsedDate < rhs.lastUsedDate
            }
            return lhs.resolvedPath < rhs.resolvedPath
        }

        var evictedURLs: [URL] = []
        for unit in units {
            guard totalBytes > targetBytes else { break }
            if unit.isDirectory, let protectedPath, unit.resolvedPath == protectedPath {
                continue
            }
            do {
                try fm.removeItem(at: unit.url)
                totalBytes = max(0, totalBytes - unit.totalBytes)
                evictedURLs.append(unit.url)
            } catch {
                // Entry may have been deleted concurrently or temporarily locked; continue pruning.
            }
        }

        return DiskBundlePruneResult(
            initialTotalBytes: initialTotalBytes,
            remainingBytes: totalBytes,
            evictedURLs: evictedURLs
        )
    }

    private static func measureBundleSubtree(
        _ directory: URL,
        directoryValues: URLResourceValues,
        resourceKeys: Set<URLResourceKey>,
        fileManager: FileManager
    ) -> (totalBytes: Int64, lastUsedDate: Date) {
        var bundleBytes: Int64 = 0
        var lastUsedDate = latestDate(
            directoryValues.contentAccessDate,
            directoryValues.contentModificationDate
        ) ?? .distantPast

        if let enumerator = fileManager.enumerator(
            at: directory,
            includingPropertiesForKeys: Array(resourceKeys),
            options: [.skipsHiddenFiles]
        ) {
            while let item = enumerator.nextObject() as? URL {
                guard let itemValues = try? item.resourceValues(forKeys: resourceKeys) else {
                    continue
                }
                if itemValues.isSymbolicLink == true {
                    enumerator.skipDescendants()
                    continue
                }
                if itemValues.isDirectory == true {
                    if let dirDate = latestDate(itemValues.contentAccessDate, itemValues.contentModificationDate),
                       dirDate > lastUsedDate {
                        lastUsedDate = dirDate
                    }
                    continue
                }
                guard itemValues.isRegularFile == true else { continue }
                let size = max(0, Int64(itemValues.fileSize ?? itemValues.totalFileAllocatedSize ?? 0))
                bundleBytes = saturatingAdd(bundleBytes, size)
                if let fileDate = latestDate(itemValues.contentAccessDate, itemValues.contentModificationDate),
                   fileDate > lastUsedDate {
                    lastUsedDate = fileDate
                }
            }
        }

        return (bundleBytes, lastUsedDate)
    }

    private static func latestDate(_ lhs: Date?, _ rhs: Date?) -> Date? {
        switch (lhs, rhs) {
        case let (a?, b?): return max(a, b)
        case let (a?, nil): return a
        case let (nil, b?): return b
        case (nil, nil): return nil
        }
    }

    private static func saturatingAdd(_ lhs: Int64, _ rhs: Int64) -> Int64 {
        let (sum, overflow) = lhs.addingReportingOverflow(rhs)
        return overflow ? Int64.max : sum
    }
}

/// Unified RAM ceiling constants shared between `MeekerAppModel` and `WhitePaperAssetCache`
/// so dual-layer visual payload caching stays strictly within a 48 MiB combined peak ceiling.
public enum WhitePaperMemoryBudget {
    public static let appModelPayloadBytes = 24 * 1024 * 1024
    public static let appModelPayloadEntries = 36
    public static let diskCachePayloadBytes = 24 * 1024 * 1024
    public static let diskCachePayloadEntries = 48
    public static let combinedPeakPayloadBytes = appModelPayloadBytes + diskCachePayloadBytes
    public static let maxMissingReportLookupEntries = 256
}

/// Bounded LRU set for negative disk-lookup caches (such as missing report IDs) so long sessions
/// never leak unbounded keys in memory.
public struct BoundedNegativeLookupCache<Key: Hashable & Sendable>: Sendable {
    public let maxEntries: Int
    private var members: Set<Key> = []
    private var order: [Key] = []

    public init(maxEntries: Int = WhitePaperMemoryBudget.maxMissingReportLookupEntries) {
        self.maxEntries = max(0, maxEntries)
    }

    public var count: Int { members.count }
    public var isEmpty: Bool { members.isEmpty }

    public func contains(_ key: Key) -> Bool {
        members.contains(key)
    }

    public mutating func insert(_ key: Key) {
        guard maxEntries > 0 else { return }
        if members.contains(key) {
            ByteBoundedLRUPolicy.touch(key, in: &order)
            return
        }
        members.insert(key)
        order.append(key)
        while members.count > maxEntries, !order.isEmpty {
            let oldest = order.removeFirst()
            members.remove(oldest)
        }
    }

    public mutating func remove(_ key: Key) {
        guard members.remove(key) != nil else { return }
        order.removeAll { $0 == key }
    }

    public mutating func removeAll() {
        members.removeAll()
        order.removeAll()
    }
}
