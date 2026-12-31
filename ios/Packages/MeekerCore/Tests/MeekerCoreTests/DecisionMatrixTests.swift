import Foundation
import Testing
@testable import MeekerCore

@Suite("Weighted Decision Matrix & Trade-Off Workbench")
struct DecisionMatrixTests {
    @Test("DecisionMatrixVariant metadata, unifiedArtifacts, and ActionItem hydration")
    func variantAndUnifiedDescriptor() {
        #expect(PeerArtifactKind.allCases.count == 14)
        #expect(PeerArtifactKind.decisionMatrix.rawValue == "decision_matrix")
        #expect(RequestedArtifactKind.decisionMatrix.rawValue == "decision_matrix")
        #expect(PeerArtifactKind.decisionMatrix.displayName == "Decision Matrix")
        #expect(PeerArtifactKind.decisionMatrix.shortLabel == "Decision")

        let variant = DecisionMatrixVariant(
            id: "dm_db1",
            title: "Cloud Database Selection",
            subtitle: "Firestore vs Cloud SQL vs Spanner",
            decisionQuestion: "Which database maximizes reliability per dollar?",
            optionCount: 3,
            criterionCount: 5,
            winnerName: "Cloud SQL",
            specAssetId: "dec-spec-dm_db1",
            memoAssetId: "dec-memo-dm_db1",
            htmlAssetId: "dec-html-dm_db1",
            thumbnailAssetId: "dec-thumb-dm_db1"
        )

        let report = WhitePaperReport(
            id: "wp_db",
            userId: "u1",
            actionItemId: "act_db",
            query: "Compare Cloud Databases",
            title: "Cloud Database Selection",
            abstract: "Database comparison",
            markdown: "## Trade-Offs\nCost vs global scale",
            sources: [],
            assets: [],
            style: .consulting,
            status: .completed,
            stageLabel: "Complete",
            progressPercent: 100,
            wordCount: 30,
            estimatedReadMinutes: 1,
            decisionMatrixStatus: "completed",
            decisionMatrixOptionCount: 3,
            decisionMatrixWinnerName: "Cloud SQL",
            decisionMatrixActiveVariantId: "dm_db1",
            decisionMatrixVariants: [variant]
        )
        #expect(report.hasDecisionMatrix)
        #expect(!report.isDecisionMatrixRunning)
        #expect(report.activeDecisionMatrixVariant?.id == "dm_db1")

        let desc = report.unifiedArtifacts().first { $0.kind == .decisionMatrix }
        #expect(desc != nil)
        #expect(desc?.badge.contains("Cloud SQL") == true)

        var item = ActionItem(kind: .searchQuery, title: "DB Selection")
        item.applyArtifactMetadata(from: report)
        #expect(item.hasCompletedDecisionMatrix)
        #expect(item.decisionMatrixCount == 1)
        #expect(item.decisionMatrixOptionCount == 3)
    }

    @Test("CaptureAttachmentIntent & ProjectFormat detect decision matrix requests")
    func intentParsing() {
        let plan = CaptureAttachmentIntent.parse("Turn these vendor proposals into a weighted decision matrix")
        #expect(plan.artifact == .decisionMatrix)
        #expect(plan.requestedArtifactKind == .decisionMatrix)

        let pf = ProjectFormat("build a trade-off decision matrix from this report")
        #expect(pf.target == .decisionMatrix)
    }
}
