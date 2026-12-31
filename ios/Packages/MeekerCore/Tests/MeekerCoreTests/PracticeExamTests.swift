import Foundation
import Testing
@testable import MeekerCore

@Suite("Timed Practice Exam & Auto-Graded Diagnostics")
struct PracticeExamTests {
    @Test("PracticeExamVariant metadata, unifiedArtifacts, and ActionItem hydration")
    func variantAndUnifiedDescriptor() {
        #expect(PeerArtifactKind.practiceExam.rawValue == "practice_exam")
        #expect(RequestedArtifactKind.practiceExam.rawValue == "practice_exam")
        #expect(PeerArtifactKind.practiceExam.displayName == "Practice Exam")
        #expect(PeerArtifactKind.practiceExam.shortLabel == "Exam")

        let variant = PracticeExamVariant(
            id: "ex_chem1",
            title: "CHEM 110 Midterm Practice",
            subtitle: "Stoichiometry & Acid-Base",
            mode: "midterm",
            subject: "chemistry",
            questionCount: 12,
            timeLimitMinutes: 45,
            totalPoints: 120,
            passingPercent: 75,
            attemptCount: 2,
            lastScorePercent: 84,
            bestScorePercent: 91,
            specAssetId: "exam-spec-ex_chem1",
            packetAssetId: "exam-packet-ex_chem1",
            answerKeyAssetId: "exam-key-ex_chem1",
            htmlAssetId: "exam-html-ex_chem1",
            thumbnailAssetId: "exam-thumb-ex_chem1"
        )
        #expect(variant.parsedMode == .midterm)

        let report = WhitePaperReport(
            id: "wp_chem",
            userId: "u1",
            actionItemId: "act_chem",
            query: "CHEM 110 Midterm",
            title: "CHEM 110 Midterm",
            abstract: "Exam prep",
            markdown: "## Acid-Base\nStrong acids",
            sources: [],
            assets: [],
            style: .academic,
            status: .completed,
            stageLabel: "Complete",
            progressPercent: 100,
            wordCount: 40,
            estimatedReadMinutes: 1,
            practiceExamStatus: "completed",
            practiceExamQuestionCount: 12,
            practiceExamActiveVariantId: "ex_chem1",
            practiceExamVariants: [variant]
        )
        #expect(report.hasPracticeExam)
        #expect(!report.isPracticeExamRunning)
        #expect(report.activePracticeExamVariant?.id == "ex_chem1")

        let desc = report.unifiedArtifacts().first { $0.kind == .practiceExam }
        #expect(desc != nil)
        #expect(desc?.badge == "Best 91%")

        var item = ActionItem(kind: .searchQuery, title: "CHEM 110")
        item.applyArtifactMetadata(from: report)
        #expect(item.hasCompletedPracticeExam)
        #expect(item.practiceExamCount == 1)
        #expect(item.practiceExamQuestionCount == 12)
    }

    @Test("CaptureAttachmentIntent & ProjectFormat detect practice exam requests")
    func intentParsing() {
        let plan = CaptureAttachmentIntent.parse("Turn these lecture notes into a timed practice exam")
        #expect(plan.artifact == .practiceExam)
        #expect(plan.requestedArtifactKind == .practiceExam)

        let midterm = CaptureAttachmentIntent.parse("Build a mock exam for my midterm next week")
        #expect(midterm.artifact == .practiceExam)

        let pf = ProjectFormat("create a practice exam from this report")
        #expect(pf.target == .practiceExam)
    }
}
