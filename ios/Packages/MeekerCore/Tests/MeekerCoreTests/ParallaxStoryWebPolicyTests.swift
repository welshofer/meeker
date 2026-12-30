import Foundation
import Testing
#if canImport(WebKit)
import WebKit
#endif
@testable import MeekerCore

@Suite("ParallaxStoryWebPolicy")
struct ParallaxStoryWebPolicyTests {
    private static let validWebKitResourceTypes: Set<String> = [
        "document",
        "image",
        "style-sheet",
        "script",
        "font",
        "raw",
        "svg-document",
        "media",
        "popup",
    ]

    @Test("Offline content blocker JSON is valid WebKit schema, blocks network schemes, and preserves document links")
    func offlineRuleListValidAndBlocksNetworkEgress() throws {
        let data = try #require(ParallaxStoryWebPolicy.offlineContentRuleListJSON.data(using: .utf8))
        let rules = try #require(try JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        #expect(rules.count == ParallaxStoryWebPolicy.blockedURLFilterPatterns.count)
        #expect(rules.count >= 3)

        var compiledFilters: [NSRegularExpression] = []
        for rule in rules {
            let trigger = try #require(rule["trigger"] as? [String: Any])
            let action = try #require(rule["action"] as? [String: Any])
            let filter = try #require(trigger["url-filter"] as? String)
            let resourceTypes = try #require(trigger["resource-type"] as? [String])

            #expect(action["type"] as? String == "block")
            #expect(!filter.contains("|"), "WebKit content-blocker regex does not support '|' alternation")
            #expect(!resourceTypes.isEmpty)
            #expect(!resourceTypes.contains("document"), "Top-level document links must reach decidePolicyFor")
            for rt in resourceTypes {
                #expect(Self.validWebKitResourceTypes.contains(rt), "Unsupported WebKit resource-type: \(rt)")
            }
            #expect(resourceTypes.contains("raw"))
            #expect(resourceTypes.contains("script"))
            #expect(resourceTypes.contains("image"))

            compiledFilters.append(try NSRegularExpression(pattern: filter, options: [.caseInsensitive]))
        }

        let blockedSamples = [
            "https://evil.example/beacon?token=abc",
            "http://192.168.1.1/lan-probe",
            "http://localhost:8080/internal",
            "wss://evil.example/socket",
            "ws://127.0.0.1:9000/stream",
            "ftp://files.example/payload",
        ]
        for sample in blockedSamples {
            let range = NSRange(sample.startIndex..<sample.endIndex, in: sample)
            let matched = compiledFilters.contains { $0.firstMatch(in: sample, range: range) != nil }
            #expect(matched, "Expected network egress URL to be blocked: \(sample)")
        }

        // Negative control: local bundle file:// assets must never match network-block filters
        let localSamples = [
            "file:///var/mobile/Containers/Data/Application/123/Library/Caches/MeekerMediaCache/stories/r_v/index.html",
            "file:///tmp/bundle/layers/layer-01.png",
        ]
        for sample in localSamples {
            let range = NSRange(sample.startIndex..<sample.endIndex, in: sample)
            let matched = compiledFilters.contains { $0.firstMatch(in: sample, range: range) != nil }
            #expect(!matched, "Local bundle file URL must remain allowed: \(sample)")
        }
    }

    @Test("File navigation policy allows files inside bundleRoot and blocks traversal and symlink escapes")
    func fileNavigationContainmentAndSymlinkEscape() throws {
        let fm = FileManager.default
        let tempBase = fm.temporaryDirectory.appendingPathComponent("meeker-parallax-policy-\(UUID().uuidString)", isDirectory: true)
        let bundleRoot = tempBase.appendingPathComponent("story_bundle", isDirectory: true)
        let layersDir = bundleRoot.appendingPathComponent("layers", isDirectory: true)
        let outsideDir = tempBase.appendingPathComponent("outside", isDirectory: true)
        try fm.createDirectory(at: layersDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: outsideDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempBase) }

        let indexURL = bundleRoot.appendingPathComponent("index.html")
        let layerURL = layersDir.appendingPathComponent("hero.png")
        let secretURL = outsideDir.appendingPathComponent("secret.json")
        let escapeSymlink = layersDir.appendingPathComponent("escape.png")
        try Data("ok".utf8).write(to: indexURL)
        try Data("png".utf8).write(to: layerURL)
        try Data("secret".utf8).write(to: secretURL)
        try fm.createSymbolicLink(at: escapeSymlink, withDestinationURL: secretURL)

        #expect(ParallaxStoryWebPolicy.isAllowedFileNavigation(url: indexURL, bundleRoot: bundleRoot))
        #expect(ParallaxStoryWebPolicy.isAllowedFileNavigation(url: layerURL, bundleRoot: bundleRoot))

        // Negative controls: traversal, sibling directory, symlink escape, and non-file URL
        let traversalURL = bundleRoot.appendingPathComponent("../outside/secret.json")
        #expect(!ParallaxStoryWebPolicy.isAllowedFileNavigation(url: traversalURL, bundleRoot: bundleRoot))
        #expect(!ParallaxStoryWebPolicy.isAllowedFileNavigation(url: secretURL, bundleRoot: bundleRoot))
        #expect(!ParallaxStoryWebPolicy.isAllowedFileNavigation(url: escapeSymlink, bundleRoot: bundleRoot))
        #expect(!ParallaxStoryWebPolicy.isAllowedFileNavigation(
            url: URL(string: "https://example.com/index.html")!,
            bundleRoot: bundleRoot
        ))
    }

    #if canImport(WebKit)
    @Test("Real WebKit WKContentRuleListStore compiles offlineContentRuleListJSON and rejects invalid syntax")
    @MainActor
    func realWebKitContentRuleListCompilation() async throws {
        let fm = FileManager.default
        let tempStoreDir = fm.temporaryDirectory.appendingPathComponent("meeker-wk-rules-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempStoreDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempStoreDir) }

        let store = try #require(WKContentRuleListStore(url: tempStoreDir))
        let compiled: WKContentRuleList? = try await withCheckedThrowingContinuation { continuation in
            store.compileContentRuleList(
                forIdentifier: ParallaxStoryWebPolicy.offlineContentRuleListIdentifier,
                encodedContentRuleList: ParallaxStoryWebPolicy.offlineContentRuleListJSON
            ) { ruleList, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: ruleList)
                }
            }
        }
        #expect(compiled != nil)

        // Negative control 1: WebKit's URLFilterParser must reject '|' alternation syntax
        let invalidAlternationJSON = """
        [{"trigger":{"url-filter":"^(https?|ftp)://","resource-type":["raw"]},"action":{"type":"block"}}]
        """
        let altRejected: Bool = await withCheckedContinuation { continuation in
            store.compileContentRuleList(
                forIdentifier: "neg-alternation",
                encodedContentRuleList: invalidAlternationJSON
            ) { ruleList, error in
                continuation.resume(returning: ruleList == nil && error != nil)
            }
        }
        #expect(altRejected, "WebKit must reject unsupported '|' alternation in url-filter")

        // Negative control 2: WebKit must reject bogus/unknown resource-type names
        let invalidResourceTypeJSON = """
        [{"trigger":{"url-filter":"^https?://","resource-type":["not-a-valid-webkit-type"]},"action":{"type":"block"}}]
        """
        let typeRejected: Bool = await withCheckedContinuation { continuation in
            store.compileContentRuleList(
                forIdentifier: "neg-resource-type",
                encodedContentRuleList: invalidResourceTypeJSON
            ) { ruleList, error in
                continuation.resume(returning: ruleList == nil && error != nil)
            }
        }
        #expect(typeRejected, "WebKit must reject unknown resource-type values")
    }
    #endif

    @Test("ParallaxStoryCache marks written story index and layer files excluded from iCloud backup")
    func parallaxStoryBundleAppliesBackupExclusion() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("meeker-parallax-prot-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }

        let cache = ParallaxStoryCache(rootDirectory: root, maxDiskBytes: 10 * 1024 * 1024)
        let indexURL = try cache.writeParallaxStoryBundle(
            reportId: "rep-1",
            variantId: "var-1",
            htmlData: Data("<html><body>story</body></html>".utf8),
            layers: [(fileName: "hero.png", data: Data([0x89, 0x50, 0x4E, 0x47]))]
        )
        let layerURL = indexURL.deletingLastPathComponent()
            .appendingPathComponent("layers", isDirectory: true)
            .appendingPathComponent("hero.png")

        let indexValues = try indexURL.resourceValues(forKeys: [.isExcludedFromBackupKey])
        let layerValues = try layerURL.resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(indexValues.isExcludedFromBackup == true)
        #expect(layerValues.isExcludedFromBackup == true)
    }

    @Test("Tutorial cache isolates each variant and extension in its own directory for WebView read-access scoping")
    func tutorialFilesAreIsolatedPerVariantAndExtension() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("meeker-tut-iso-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }

        let cache = ParallaxStoryCache(rootDirectory: root, maxDiskBytes: 10 * 1024 * 1024)
        let htmlA = try cache.writeTutorialFile(
            reportId: "rep-a",
            variantId: "var-1",
            ext: "html",
            data: Data("<html><body>A</body></html>".utf8)
        )
        let pdfA = try cache.writeTutorialFile(
            reportId: "rep-a",
            variantId: "var-1",
            ext: "pdf",
            data: Data("%PDF-1.7".utf8)
        )
        let htmlB = try cache.writeTutorialFile(
            reportId: "rep-b",
            variantId: "var-2",
            ext: "html",
            data: Data("<html><body>B</body></html>".utf8)
        )

        let dirA = htmlA.deletingLastPathComponent().standardizedFileURL
        let dirPdfA = pdfA.deletingLastPathComponent().standardizedFileURL
        let dirB = htmlB.deletingLastPathComponent().standardizedFileURL

        #expect(dirA != cache.tutorialsRootDirectory.standardizedFileURL)
        #expect(dirA != dirPdfA, "HTML and PDF sharing report/variant IDs must still live in separate directories")
        #expect(dirA != dirB, "Tutorials from different reports must not share a parent directory")
        #expect(ParallaxStoryWebPolicy.isAllowedFileNavigation(url: htmlA, bundleRoot: dirA))
        #expect(!ParallaxStoryWebPolicy.isAllowedFileNavigation(url: pdfA, bundleRoot: dirA))
        #expect(!ParallaxStoryWebPolicy.isAllowedFileNavigation(url: htmlB, bundleRoot: dirA))
        #expect(cache.cachedTutorialFileURL(reportId: "rep-a", variantId: "var-1", ext: "html") == htmlA)

        let htmlValues = try htmlA.resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(htmlValues.isExcludedFromBackup == true)

        cache.clearAll()
        #expect(cache.cachedTutorialFileURL(reportId: "rep-a", variantId: "var-1", ext: "html") == nil)
    }
}
