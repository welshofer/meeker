import Foundation
import Testing
@testable import MeekerCore

@Suite("Interactive Explainer Studio Core Models & Cache")
struct InteractiveExplainerTests {
    @Test("PeerArtifactKind and RequestedArtifactKind round-trip interactive_explainer")
    func artifactKindsRoundTrip() throws {
        #expect(PeerArtifactKind.interactiveExplainer.rawValue == "interactive_explainer")
        #expect(RequestedArtifactKind.interactiveExplainer.rawValue == "interactive_explainer")
        #expect(PeerArtifactKind.interactiveExplainer.displayName == "Interactive Explainer")
        #expect(PeerArtifactKind.interactiveExplainer.shortLabel == "Explainer")

        let variant = InteractiveExplainerVariant(
            id: "exp_demo_1",
            title: "Climate Warming Pathways 2100",
            subtitle: "Emissions & Carbon Price Simulator",
            domain: "climate",
            style: "editorial",
            visualThemeId: "executive_summary",
            visualThemeName: "Executive Summary",
            controlCount: 5,
            visualCount: 4,
            presetCount: 3,
            specAssetId: "exp-exp_demo_1-spec",
            htmlAssetId: "exp-exp_demo_1-html",
            thumbnailAssetId: "exp-exp_demo_1-thumb"
        )
        let report = WhitePaperReport(
            id: "wp_exp_test",
            actionItemId: "act_exp_test",
            query: "Climate warming model",
            title: "Climate Model",
            explainerStatus: WhitePaperExplainerStatus.completed.rawValue,
            explainerProgress: 100,
            explainerTitle: variant.title,
            explainerDomain: variant.domain,
            explainerControlCount: variant.controlCount,
            explainerVisualCount: variant.visualCount,
            explainerActiveVariantId: variant.id,
            explainerVariants: [variant]
        )

        #expect(report.hasInteractiveExplainer)
        #expect(!report.isInteractiveExplainerRunning)
        #expect(report.activeExplainerVariant?.id == variant.id)

        let descriptors = report.unifiedArtifacts()
        let expDesc = descriptors.first { $0.kind == .interactiveExplainer }
        #expect(expDesc != nil)
        #expect(expDesc?.badge == "5 levers")
        #expect(expDesc?.title == "Climate Warming Pathways 2100")

        var item = ActionItem(
            id: "act_exp_test",
            sessionId: "s1",
            kind: .searchQuery,
            title: "Climate Model",
            notes: "",
            status: .completed
        )
        item.applyArtifactMetadata(from: report, isStandaloneBrief: false)
        #expect(item.hasCompletedInteractiveExplainer)
        #expect(item.explainerCount == 1)
        #expect(item.explainerControlCount == 5)
    }

    @Test("CaptureAttachmentIntent detects interactive explainer requests")
    func attachmentIntentDetectsExplainer() {
        let plan = CaptureAttachmentIntent.parse("Turn this PDF into an interactive explainer with climate sliders")
        #expect(plan.artifact == .interactiveExplainer)
        #expect(plan.requestedArtifactKind == .interactiveExplainer)

        let compPlan = CaptureAttachmentIntent.parse("Build a live simulator for our sales compensation plan from this document")
        #expect(compPlan.artifact == .interactiveExplainer)
    }

    @Test("ParallaxStoryCache isolates and caches interactive explainer HTML per variant")
    func explainerCacheIsolatesPerVariant() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("meeker-exp-cache-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let cache = ParallaxStoryCache(rootDirectory: tmp)

        let data1 = Data("<!doctype html><title>v1</title>".utf8)
        let data2 = Data("<!doctype html><title>v2</title>".utf8)
        let url1 = try cache.writeExplainerHTML(reportId: "rep1", variantId: "exp_1", data: data1)
        let url2 = try cache.writeExplainerHTML(reportId: "rep1", variantId: "exp_2", data: data2)

        #expect(url1.deletingLastPathComponent() != url2.deletingLastPathComponent())
        #expect(cache.cachedExplainerHTMLURL(reportId: "rep1", variantId: "exp_1") == url1)
        #expect(ParallaxStoryWebPolicy.isAllowedFileNavigation(
            url: url1,
            bundleRoot: cache.explainerDirectory(reportId: "rep1", variantId: "exp_1")
        ))
        #expect(!ParallaxStoryWebPolicy.isAllowedFileNavigation(
            url: url2,
            bundleRoot: cache.explainerDirectory(reportId: "rep1", variantId: "exp_1")
        ))

        cache.clearAll()
        #expect(cache.cachedExplainerHTMLURL(reportId: "rep1", variantId: "exp_1") == nil)
    }
}
