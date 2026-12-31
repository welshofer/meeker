import Foundation
import Testing
@testable import MeekerCore

@Suite("Study Deck v2 — Occlusion, Course Queue & Export")
struct StudyDeckV2Tests {
    @Test("StudyCardKind.occlusion and StudyOcclusionMask round-trip Codable cleanly")
    func occlusionCardCodable() throws {
        let mask = StudyOcclusionMask(id: "m1", x: 0.15, y: 0.25, w: 0.3, h: 0.12, label: "Mitral Valve")
        let card = StudyCardItem(
            id: "occ_heart_1",
            kind: .occlusion,
            front: "Identify the masked heart structures",
            back: "Mitral Valve separates left atrium and left ventricle",
            imageAssetId: "fig-heart-1",
            occlusionMasks: [mask]
        )
        #expect(StudyCardKind.occlusion.badgeLabel == "Occlusion")
        let encoded = try JSONEncoder().encode(card)
        let decoded = try JSONDecoder().decode(StudyCardItem.self, from: encoded)
        #expect(decoded.kind == .occlusion)
        #expect(decoded.imageAssetId == "fig-heart-1")
        #expect(decoded.occlusionMasks?.count == 1)
        #expect(decoded.occlusionMasks?.first?.label == "Mitral Valve")
    }

    @Test("CourseStudyQueueResponse decodes cross-project course master queue")
    func courseQueueDecoding() throws {
        let json = """
        {
          "collectionName": "CHEM 110",
          "totalCards": 24,
          "totalDue": 7,
          "deckCount": 3,
          "items": [
            {
              "reportId": "wp_1",
              "variantId": "dk_1",
              "deckTitle": "Acid-Base Equilibria",
              "collectionName": "CHEM 110",
              "isDue": true,
              "card": {
                "id": "c1",
                "kind": "formula",
                "front": "Henderson-Hasselbalch equation",
                "back": "pH = pKa + log([A-]/[HA])",
                "progress": {
                  "easeFactor": 2.5,
                  "intervalDays": 1,
                  "repetitions": 1,
                  "lapses": 0,
                  "dueAt": "2026-12-31T00:00:00Z"
                }
              }
            }
          ]
        }
        """
        let decoded = try JSONDecoder().decode(CourseStudyQueueResponse.self, from: Data(json.utf8))
        #expect(decoded.collectionName == "CHEM 110")
        #expect(decoded.totalDue == 7)
        #expect(decoded.deckCount == 3)
        #expect(decoded.items.count == 1)
        #expect(decoded.items.first?.isDue == true)
    }
}
