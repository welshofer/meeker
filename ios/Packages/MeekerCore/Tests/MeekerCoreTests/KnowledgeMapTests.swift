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
}
