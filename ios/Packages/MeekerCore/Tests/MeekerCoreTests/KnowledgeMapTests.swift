import Foundation
import Testing
@testable import MeekerCore

@Suite("Interactive Knowledge Map & Prerequisite Graph")
struct KnowledgeMapTests {
    @Test("KnowledgeMapVariant metadata, unifiedArtifacts, and ActionItem hydration")
    func variantAndUnifiedDescriptor() {
        #expect(PeerArtifactKind.knowledgeMap.rawValue == "knowledge_map")
        #expect(RequestedArtifactKind.knowledgeMap.rawValue == "knowledge_map")
        #expect(PeerArtifactKind.knowledgeMap.displayName == "Knowledge Map")
        #expect(PeerArtifactKind.knowledgeMap.shortLabel == "Map")

        let variant = KnowledgeMapVariant(
            id: "km_orgo1",
            title: "Organic Chemistry Reaction Map",
            subtitle: "SN1/SN2/E1/E2 prerequisite graph",
            mode: "concept_prerequisite",
            style: "editorial",
            visualThemeId: "editorial_magazine",
            visualThemeName: "Editorial Magazine",
            nodeCount: 14,
            edgeCount: 19,
            clusterCount: 4,
            specAssetId: "kmap-spec-km_orgo1",
            svgAssetId: "kmap-svg-km_orgo1",
            htmlAssetId: "kmap-html-km_orgo1",
            thumbnailAssetId: "kmap-thumb-km_orgo1",
            createdAt: "2026-12-31T10:00:00Z",
            updatedAt: "2026-12-31T10:00:00Z"
        )
        #expect(variant.parsedMode == .conceptPrerequisite)

        let report = WhitePaperReport(
            id: "wp_orgo",
            userId: "u1",
            actionItemId: "act_orgo",
            query: "Organic chemistry mechanisms",
            title: "Organic Chemistry Mechanisms",
            abstract: "Mechanisms",
            markdown: "## SN2\nBackside attack",
            sources: [],
            assets: [],
            style: .editorial,
            status: .completed,
            stageLabel: "Complete",
            progressPercent: 100,
            wordCount: 50,
            estimatedReadMinutes: 1,
            knowledgeMapStatus: "completed",
            knowledgeMapNodeCount: 14,
            knowledgeMapEdgeCount: 19,
            knowledgeMapActiveVariantId: "km_orgo1",
            knowledgeMapVariants: [variant]
        )
        #expect(report.hasKnowledgeMap)
        #expect(!report.isKnowledgeMapRunning)
        #expect(report.activeKnowledgeMapVariant?.id == "km_orgo1")

        let kmDesc = report.unifiedArtifacts().first { $0.kind == .knowledgeMap }
        #expect(kmDesc != nil)
        #expect(kmDesc?.badge == "14 nodes")
        #expect(kmDesc?.subtitle.contains("Prerequisites") == true)

        var item = ActionItem(kind: .searchQuery, title: "Orgo")
        item.applyArtifactMetadata(from: report)
        #expect(item.hasCompletedKnowledgeMap)
        #expect(item.knowledgeMapCount == 1)
        #expect(item.knowledgeMapNodeCount == 14)
    }

    @Test("CaptureAttachmentIntent & ProjectFormat detect knowledge map requests")
    func intentParsing() {
        let plan = CaptureAttachmentIntent.parse("Build a prerequisite graph from these lecture slides")
        #expect(plan.artifact == .knowledgeMap)
        #expect(plan.requestedArtifactKind == .knowledgeMap)

        let causalPlan = CaptureAttachmentIntent.parse("Create a causal argument map of the evidence")
        #expect(causalPlan.artifact == .knowledgeMap)

        let pf = ProjectFormat("make a concept map from this report")
        #expect(pf.target == .knowledgeMap)
    }

    @Test("ParallaxStoryCache isolates per-variant Knowledge Map HTML files")
    func cacheIsolation() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("meeker-kmap-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let cache = ParallaxStoryCache(rootDirectory: tempRoot)
        let html = Data("<html><body>Map</body></html>".utf8)
        let url = try cache.writeKnowledgeMapHTML(reportId: "wp_1", variantId: "km_a", data: html)
        #expect(cache.cachedKnowledgeMapHTMLURL(reportId: "wp_1", variantId: "km_a") == url)
        #expect(cache.cachedKnowledgeMapHTMLURL(reportId: "wp_1", variantId: "km_b") == nil)
        let dir = cache.knowledgeMapDirectory(reportId: "wp_1", variantId: "km_a")
        #expect(ParallaxStoryWebPolicy.isAllowedFileNavigation(url: url, bundleRoot: dir))
    }

    @Test("ParallaxStoryCache clearAll wipes all 5 studio roots and LRU enforces budget across non-story studios")
    func clearAllAndCrossStudioLRU() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("meeker-cache-all5-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let cache = ParallaxStoryCache(rootDirectory: tempRoot, maxDiskBytes: 2_200)
        let payload = Data(repeating: 0x41, count: 900)

        _ = try cache.writeSlidesHTML(reportId: "wp_1", variantId: "s1", data: payload)
        _ = try cache.writeExplainerHTML(reportId: "wp_1", variantId: "e1", data: payload)
        _ = try cache.writeKnowledgeMapHTML(reportId: "wp_1", variantId: "k1", data: payload)
        // Third write pushed total > 2,200 bytes; oldest bundle should be LRU-evicted while newest survives
        #expect(cache.cachedKnowledgeMapHTMLURL(reportId: "wp_1", variantId: "k1") != nil)
        let survivingCount = [
            cache.cachedSlidesHTMLURL(reportId: "wp_1", variantId: "s1"),
            cache.cachedExplainerHTMLURL(reportId: "wp_1", variantId: "e1"),
            cache.cachedKnowledgeMapHTMLURL(reportId: "wp_1", variantId: "k1"),
        ].compactMap { $0 }.count
        #expect(survivingCount <= 2)

        // Populate all 5 cache roots and verify clearAll() wipes every single one on sign-out
        let bigCache = ParallaxStoryCache(rootDirectory: tempRoot, maxDiskBytes: 10 * 1024 * 1024)
        _ = try bigCache.writeParallaxStoryBundle(
            reportId: "wp_2",
            variantId: "p1",
            htmlData: Data("<html>story</html>".utf8),
            layers: [(fileName: "s1.jpg", data: Data(repeating: 0x55, count: 64))]
        )
        _ = try bigCache.writeTutorialFile(reportId: "wp_2", variantId: "t1", ext: "html", data: Data("<html>tut</html>".utf8))
        _ = try bigCache.writeExplainerHTML(reportId: "wp_2", variantId: "e2", data: Data("<html>exp</html>".utf8))
        _ = try bigCache.writeSlidesHTML(reportId: "wp_2", variantId: "s2", data: Data("<html>slides</html>".utf8))
        _ = try bigCache.writeKnowledgeMapHTML(reportId: "wp_2", variantId: "k2", data: Data("<html>kmap</html>".utf8))

        bigCache.clearAll()
        for root in bigCache.allCacheRootDirectories {
            #expect(!FileManager.default.fileExists(atPath: root.path))
        }
    }
}
