import Foundation
import Testing
@testable import MeekerCore

@Suite("Standalone Native Slide Deck v4")
struct NativeSlidesV4Tests {
    @Test("SlidesVariant decodes native asset IDs and supports zero-OAuth decks")
    func nativeSlidesVariantDecodingAndUnifiedArtifacts() throws {
        let json = """
        {
          "id": "sl_native01",
          "slidesId": "native_abc12",
          "slidesUrl": "",
          "title": "Battery Economics 2026",
          "style": "editorial",
          "visualThemeId": "editorial_magazine",
          "visualThemeName": "Editorial Magazine",
          "deckMode": "strategy",
          "slideCount": 11,
          "narrativeArcName": "SCQA Executive Pyramid",
          "storyboardAssetId": "slides-sb-abc12",
          "htmlAssetId": "slides-html-abc12",
          "handoutAssetId": "slides-handout-abc12",
          "pptxAssetId": "slides-pptx-abc12",
          "thumbnailAssetId": "slides-thumb-abc12",
          "syncedToGoogleSlides": false,
          "createdAt": "2026-12-31T00:00:00Z"
        }
        """
        let variant = try JSONDecoder().decode(SlidesVariant.self, from: Data(json.utf8))
        #expect(variant.hasNativeSlides)
        #expect(!variant.isSyncedToGoogleSlides)
        #expect(variant.pptxAssetId == "slides-pptx-abc12")
        #expect(variant.thumbnailAssetId == "slides-thumb-abc12")

        let report = WhitePaperReport(
            id: "wp_slides_native",
            actionItemId: "act_slides_native",
            query: "Battery Economics 2026",
            title: "Battery Economics 2026",
            markdown: "## Summary\nPack costs fell 38%.",
            status: .completed,
            googleSlidesStatus: .completed,
            slidesVariants: [variant]
        )
        #expect(report.hasCompletedGoogleSlides)
        let slideArtifacts = report.unifiedArtifacts().filter { $0.kind == .slides }
        #expect(slideArtifacts.count == 1)
        #expect(slideArtifacts[0].variantId == "sl_native01")
        #expect(slideArtifacts[0].thumbnailAssetId == "slides-thumb-abc12")
        #expect(slideArtifacts[0].externalURL == nil)

        let item = ActionItem(
            id: "act_slides_native",
            kind: .searchQuery,
            title: "Battery Economics 2026",
            googleSlidesStatus: .completed,
            slidesVariantCount: 1
        )
        #expect(item.hasCompletedGoogleSlides)
    }

    @Test("ParallaxStoryCache isolates native slide HTML per variant directory")
    func nativeSlidesCacheIsolation() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("meeker-slides-cache-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let cache = ParallaxStoryCache(rootDirectory: tmp)

        let html = Data("<html><body>Slide 1</body></html>".utf8)
        let urlA = try cache.writeSlidesHTML(reportId: "wp_1", variantId: "sl_a", data: html)
        let urlB = try cache.writeSlidesHTML(reportId: "wp_1", variantId: "sl_b", data: html)

        #expect(urlA != urlB)
        #expect(urlA.deletingLastPathComponent() != urlB.deletingLastPathComponent())
        #expect(cache.cachedSlidesHTMLURL(reportId: "wp_1", variantId: "sl_a") == urlA)
        #expect(ParallaxStoryWebPolicy.isAllowedFileNavigation(url: urlA, bundleRoot: cache.slidesDirectory(reportId: "wp_1", variantId: "sl_a")))
        #expect(!ParallaxStoryWebPolicy.isAllowedFileNavigation(url: urlB, bundleRoot: cache.slidesDirectory(reportId: "wp_1", variantId: "sl_a")))
    }
}
