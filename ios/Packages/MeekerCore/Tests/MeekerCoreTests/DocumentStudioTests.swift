import Foundation
import Testing
@testable import MeekerCore

@Suite("Purpose-Built Document Studio")
struct DocumentStudioTests {
    @Test("All 6 purpose-built document templates decode and expose metadata")
    func documentTemplateKinds() throws {
        #expect(DocumentTemplateKind.allCases.count == 6)
        for kind in DocumentTemplateKind.allCases {
            #expect(!kind.displayName.isEmpty)
            #expect(!kind.shortName.isEmpty)
            #expect(!kind.tagline.isEmpty)
            #expect(!kind.systemImage.isEmpty)
            let encoded = try JSONEncoder().encode(kind)
            let decoded = try JSONDecoder().decode(DocumentTemplateKind.self, from: encoded)
            #expect(decoded == kind)
        }
    }

    @Test("GoogleDocVariant supports native zero-OAuth .docx documents without docUrl")
    func nativeDocumentVariantWithoutGoogleUrl() throws {
        let json = """
        {
          "id": "doc_exec1",
          "docId": "",
          "docUrl": "",
          "title": "Q3 Battery Coating Decision Memo",
          "style": "consulting",
          "visualThemeId": "consulting_clean",
          "visualThemeName": "Boardroom",
          "templateKind": "executive_memo",
          "markdownAssetId": "doc-doc_exec1-md",
          "htmlAssetId": "doc-doc_exec1-html",
          "docxAssetId": "doc-doc_exec1-docx",
          "wordCount": 740,
          "syncedToGoogleDocs": false,
          "createdAt": "2026-12-31T00:00:00Z"
        }
        """
        let variant = try JSONDecoder().decode(GoogleDocVariant.self, from: Data(json.utf8))
        #expect(variant.parsedTemplateKind == .executiveMemo)
        #expect(variant.hasNativeDocument == true)
        #expect(variant.isSyncedToGoogleDocs == false)
        #expect(variant.wordCount == 740)

        let report = WhitePaperReport(
            id: "wp_doc_test",
            userId: "u1",
            actionItemId: "act1",
            query: "Battery coating",
            title: "Battery Coating Research",
            abstract: "Summary",
            markdown: "# Body",
            status: .completed,
            googleDocVariants: [variant]
        )
        let descriptors = report.unifiedArtifacts().filter { $0.kind == .googleDoc }
        #expect(descriptors.count == 1)
        #expect(descriptors[0].variantId == "doc_exec1")
        #expect(descriptors[0].badge == "Exec Memo")
        #expect(descriptors[0].externalURL == nil)
        #expect(descriptors[0].subtitle.contains("740 words"))
        #expect(descriptors[0].subtitle.contains("Native .docx"))
    }

    @Test("ActionItem and ReportShareLinkInfo support native doc variant count and includeDoc")
    func actionItemAndShareLinkDocSupport() throws {
        var item = ActionItem(
            id: "act_doc",
            userId: "u1",
            sessionId: "s1",
            kind: .searchQuery,
            title: "PRD Draft",
            googleDocVariantCount: 1
        )
        #expect(item.hasCompletedGoogleDoc == true)
        item.googleDocVariantCount = 0
        #expect(item.hasCompletedGoogleDoc == false)

        let link = ReportShareLinkInfo(
            token: "tok",
            reportId: "wp1",
            createdAt: "2026-12-31T00:00:00Z",
            expiresAt: "2027-01-14T00:00:00Z",
            includeDoc: true
        )
        let decoded = try JSONDecoder().decode(ReportShareLinkInfo.self, from: try JSONEncoder().encode(link))
        #expect(decoded.includeDoc == true)
    }
}
