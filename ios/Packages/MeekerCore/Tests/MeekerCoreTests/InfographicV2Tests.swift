import Foundation
import Testing
@testable import MeekerCore

@Suite("Hybrid Vector-Native Infographic v2")
struct InfographicV2Tests {
    @Test("InfographicVariant decodes hybrid_vector, carouselAssetIds, svgAssetId, and planAssetId cleanly")
    func decodesHybridVectorAndCarouselVariant() throws {
        let json = """
        {
          "id": "var_vec01",
          "assetId": "infographic-var_vec01",
          "orientation": "portrait",
          "format": "carousel",
          "renderMode": "hybrid_vector",
          "svgAssetId": "infographic-svg-var_vec01",
          "carouselAssetIds": [
            "infographic-card-var_vec01-1",
            "infographic-card-var_vec01-2",
            "infographic-card-var_vec01-3",
            "infographic-card-var_vec01-4",
            "infographic-card-var_vec01-5"
          ],
          "planAssetId": "infographic-plan-var_vec01",
          "style": "editorial",
          "visualThemeId": "editorial_magazine",
          "visualThemeName": "Editorial Magazine",
          "title": "Grid Storage 2026",
          "caption": "5-Card Swipeable Brief",
          "createdAt": "2026-12-31T00:00:00Z"
        }
        """
        let variant = try JSONDecoder().decode(InfographicVariant.self, from: Data(json.utf8))
        #expect(variant.isHybridVector)
        #expect(variant.isCarousel)
        #expect(variant.carouselAssetIds?.count == 5)
        #expect(variant.svgAssetId == "infographic-svg-var_vec01")
        #expect(variant.planAssetId == "infographic-plan-var_vec01")
        #expect(variant.effectiveFormat == .carousel)
    }

    @Test("InfographicPlanPayload round-trips structured sections for inline copy editing")
    func planPayloadRoundTrip() throws {
        let plan = InfographicPlanPayload(
            title: "Battery Cost Curve",
            subtitle: "Turnkey LFP prices hit record lows",
            sections: [
                InfographicSectionPlan(
                    heading: "Pack Pricing",
                    stat: "$89/kWh",
                    statLabel: "2026 global average",
                    bullets: ["Down 38% in 24 months", "Gigafactory oversupply"]
                )
            ],
            footerSourceLine: "Sources: BNEF, IEA"
        )
        let data = try JSONEncoder().encode(plan)
        let decoded = try JSONDecoder().decode(InfographicPlanPayload.self, from: data)
        #expect(decoded.title == "Battery Cost Curve")
        #expect(decoded.sections.count == 1)
        #expect(decoded.sections[0].stat == "$89/kWh")
        #expect(decoded.sections[0].bullets.count == 2)
    }
}
