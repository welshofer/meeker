import Foundation
import Testing
@testable import MeekerCore

@Suite("Studio Chaining & Folder Attachment Loading")
struct StudioChainPromptBuilderTests {
    @Test("Decision Matrix chaining preserves live weighted ranking, dealbreakers, and criteria weights")
    func decisionMatrixChainingPrompts() {
        let spec = DecisionMatrixSpec(
            title: "Cloud Database Selection",
            subtitle: "Multi-region OLTP comparison",
            decisionQuestion: "Which managed database should back Meeker v4?",
            executiveSummary: "Spanner leads on global consistency; Cloud SQL wins on unit cost.",
            options: [
                DecisionOption(id: "opt_spanner", name: "Cloud Spanner", tagline: "Globally distributed", summary: "Global strong consistency", pros: ["Zero-downtime scale"], cons: ["Higher base cost"]),
                DecisionOption(id: "opt_sql", name: "Cloud SQL Postgres", tagline: "Managed PostgreSQL", summary: "Familiar SQL", pros: ["Low cost"], cons: ["Single primary region"]),
            ],
            criteria: [
                DecisionCriterion(id: "crit_rel", name: "Multi-Region Reliability", weight: 50, direction: "higher_better", description: "Active-active failover", isDealbreaker: true),
                DecisionCriterion(id: "crit_cost", name: "Monthly Cost", weight: 30, direction: "lower_better", description: "Predictable burn", isDealbreaker: false),
                DecisionCriterion(id: "crit_eco", name: "Postgres Ecosystem", weight: 20, direction: "higher_better", description: "Driver maturity", isDealbreaker: false),
            ],
            cells: [],
            dealbreakers: [],
            unknowns: ["Confirm committed-use discount pricing"],
            recommendedActions: ["Run 48-hour failover drill"]
        )

        let ranked = [
            StudioChainPromptBuilder.RankedDecisionOption(name: "Cloud Spanner", score: 88.4, disqualified: false),
            StudioChainPromptBuilder.RankedDecisionOption(name: "Cloud SQL Postgres", score: 71.2, disqualified: true, disqualifiedBy: ["Multi-Region Reliability"]),
        ]
        let weights: [String: Double] = ["crit_rel": 60, "crit_cost": 20, "crit_eco": 20]
        let dealbreakers: Set<String> = ["crit_rel"]

        let memoPrompt = StudioChainPromptBuilder.decisionMatrixToMemoInstructions(
            spec: spec,
            rankedOptions: ranked,
            weightsByCriterion: weights,
            activeDealbreakers: dealbreakers
        )
        #expect(memoPrompt.contains("Executive Decision Memo"))
        #expect(memoPrompt.contains("1. Cloud Spanner — 88.4/100"))
        #expect(memoPrompt.contains("2. Cloud SQL Postgres — DISQUALIFIED (Multi-Region Reliability; raw 71.2/100)"))
        #expect(memoPrompt.contains("Multi-Region Reliability: 60% weight [DEALBREAKER]"))
        #expect(memoPrompt.contains("Confirm committed-use discount pricing"))
        #expect(memoPrompt.contains("Run 48-hour failover drill"))

        let slidesPrompt = StudioChainPromptBuilder.decisionMatrixToSlidesInstructions(
            spec: spec,
            rankedOptions: ranked,
            weightsByCriterion: weights,
            activeDealbreakers: dealbreakers
        )
        #expect(slidesPrompt.contains("executive strategy pitch deck"))
        #expect(slidesPrompt.contains("Cloud Spanner"))
        #expect(slidesPrompt.contains("Which managed database should back Meeker v4?"))
    }

    @Test("Practice Exam missed topic extraction falls back to incorrect question grades and low-mastery topics")
    func practiceExamMissedTopicsAndKnowledgeMapPrompt() {
        let result = PracticeExamAttemptResult(
            attemptId: "att_1",
            variantId: "exam_v1",
            submittedAt: "2026-12-31T00:00:00Z",
            elapsedSeconds: 1200,
            scorePoints: 6,
            totalPoints: 10,
            scorePercent: 60,
            passed: false,
            questionGrades: [
                PracticeExamQuestionGrade(questionId: "q1", number: 1, topic: "Gas Laws", kind: "numeric", pointsEarned: 4, pointsPossible: 4, correct: true, errorCategory: "none", feedback: "Exact!", modelAnswer: "2.4 atm", explanation: "PV=nRT"),
                PracticeExamQuestionGrade(questionId: "q2", number: 2, topic: "Limiting Reactant", kind: "short_answer", pointsEarned: 0, pointsPossible: 3, correct: false, errorCategory: "conceptual_gap", feedback: "Forgot molar ratio before comparing grams.", modelAnswer: "0.45 mol", explanation: "Divide by stoichiometric coefficient."),
                PracticeExamQuestionGrade(questionId: "q3", number: 3, topic: "Acid-Base Equilibria", kind: "numeric", pointsEarned: 1, pointsPossible: 3, correct: false, errorCategory: "sign_error", feedback: "Inverted Henderson-Hasselbalch ratio.", modelAnswer: "pH 4.92", explanation: "pH = pKa + log([A-]/[HA])."),
            ],
            topicBreakdown: [
                PracticeExamTopicBreakdown(topic: "Gas Laws", earned: 4, possible: 4, percent: 100),
                PracticeExamTopicBreakdown(topic: "Acid-Base Equilibria", earned: 1, possible: 3, percent: 33),
            ],
            errorBreakdown: ["conceptual_gap": 2, "sign_error": 1],
            weakTopics: [],
            summaryFeedback: "Review stoichiometry and acid-base equilibria."
        )

        let missed = StudioChainPromptBuilder.practiceExamMissedTopics(result: result)
        #expect(missed == ["Limiting Reactant", "Acid-Base Equilibria"])

        let kmapPrompt = StudioChainPromptBuilder.practiceExamKnowledgeMapInstructions(
            examTitle: "CHEM 110 Midterm",
            result: result,
            missedTopics: missed
        )
        #expect(kmapPrompt.contains("CHEM 110 Midterm"))
        #expect(kmapPrompt.contains("Limiting Reactant, Acid-Base Equilibria"))
        #expect(kmapPrompt.contains("conceptual gap: 2"))
        #expect(kmapPrompt.contains("Q2 (Limiting Reactant)"))
    }

    @Test("CaptureStagedAttachmentLoader.loadMany expands dropped folders of supported files in sorted order up to cap")
    func loadManyExpandsDroppedFolder() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("meeker-folder-drop-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let pdfBytes = Data("%PDF-1.7\n1 0 obj <<>> endobj\n%%EOF".utf8)
        try pdfBytes.write(to: dir.appendingPathComponent("02_lecture.pdf"))
        try Data("# Week 1 Notes\nKey takeaways.".utf8).write(to: dir.appendingPathComponent("01_notes.md"))
        try Data("ignored binary".utf8).write(to: dir.appendingPathComponent("archive.zip"))
        try Data("hidden".utf8).write(to: dir.appendingPathComponent(".DS_Store"))

        let loaded = try CaptureStagedAttachmentLoader.loadMany(from: dir, maxCount: 4)
        #expect(loaded.count == 2)
        #expect(loaded[0].fileName == "01_notes.md")
        #expect(loaded[0].kind == .markdown)
        #expect(loaded[1].fileName == "02_lecture.pdf")
        #expect(loaded[1].kind == .pdf)

        // Single-file `load(from:)` still rejects directories to preserve strict API contract
        #expect(throws: CaptureAttachmentValidationError.directoryNotSupported(fileName: dir.lastPathComponent)) {
            _ = try CaptureStagedAttachmentLoader.load(from: dir)
        }
    }

    @Test("Knowledge Map node quiz prompt adapts difficulty guidance to node mastery status")
    func knowledgeMapNodeToExamInstructionsAdaptsToMastery() {
        let stuck = StudioChainPromptBuilder.knowledgeMapNodeToExamInstructions(
            nodeLabel: "Electrochemical Potentials",
            summary: "Nernst equation and cell spontaneity under non-standard conditions.",
            masteryStatus: "stuck"
        )
        #expect(stuck.contains("Electrochemical Potentials"))
        #expect(stuck.contains("foundational diagnostic questions"))
        #expect(stuck.contains("Nernst equation"))

        let mastered = StudioChainPromptBuilder.knowledgeMapNodeToExamInstructions(
            nodeLabel: "Electrochemical Potentials",
            summary: "",
            masteryStatus: "mastered"
        )
        #expect(mastered.contains("stress-test mastery"))
        #expect(!mastered.contains("Concept scope:"))
    }

    @Test("MeekerAPIClient.fetchWhitePaperReportConditional captures ETag on 200 and short-circuits 304 without JSON decode")
    func apiClientConditionalWhitePaperReportETag() async throws {
        final class ReportETagStubProtocol: URLProtocol, @unchecked Sendable {
            private static let lock = NSLock()
            nonisolated(unsafe) static var records: [(path: String, ifNoneMatch: String?)] = []
            nonisolated(unsafe) static var currentETag = #"W/"wp-v1-etag""#
            nonisolated(unsafe) static var stageLabel = "Planning slides"

            static func reset() {
                lock.lock()
                defer { lock.unlock() }
                records = []
                currentETag = #"W/"wp-v1-etag""#
                stageLabel = "Planning slides"
            }

            override class func canInit(with request: URLRequest) -> Bool { true }
            override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

            override func startLoading() {
                let url = request.url ?? URL(string: "https://meeker.example.run.app/api/research/reports/wp_etag_1")!
                let inm = request.value(forHTTPHeaderField: "If-None-Match")

                Self.lock.lock()
                Self.records.append((url.path, inm))
                let etag = Self.currentETag
                let stage = Self.stageLabel
                Self.lock.unlock()

                if inm == etag {
                    let resp = HTTPURLResponse(
                        url: url,
                        statusCode: 304,
                        httpVersion: nil,
                        headerFields: ["ETag": etag]
                    )!
                    client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                    client?.urlProtocolDidFinishLoading(self)
                    return
                }

                let json = """
                {"report":{"id":"wp_etag_1","userId":"u1","actionItemId":"act_1","query":"Battery chemistry","title":"Battery Chemistry","abstract":"Overview","markdown":"# Battery Chemistry","sources":[],"assets":[],"style":"editorial","engine":"gemini","status":"completed","stageLabel":"\(stage)","progressPercent":100,"wordCount":120,"estimatedReadMinutes":1,"createdAt":"2026-12-31T00:00:00Z","updatedAt":"2026-12-31T00:01:00Z"}}
                """
                let resp = HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: [
                        "Content-Type": "application/json",
                        "ETag": etag,
                    ]
                )!
                client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: Data(json.utf8))
                client?.urlProtocolDidFinishLoading(self)
            }

            override func stopLoading() {}
        }

        ReportETagStubProtocol.reset()
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [ReportETagStubProtocol.self]
        let client = MeekerAPIClient(
            settings: CloudSettings(serverURL: "https://meeker.example.run.app", firebaseIdToken: "tok", sandboxMode: false),
            session: URLSession(configuration: cfg)
        )

        // 1. Initial fetch: 200 OK with ETag
        let first = try await client.fetchWhitePaperReportConditional(reportId: "wp_etag_1", ifNoneMatch: nil)
        #expect(first.notModified == false)
        #expect(first.etag == #"W/"wp-v1-etag""#)
        #expect(first.report?.id == "wp_etag_1")
        #expect(first.report?.stageLabel == "Planning slides")

        // 2. Unchanged poll: 304 Not Modified with nil report & preserved ETag
        let second = try await client.fetchWhitePaperReportConditional(reportId: "wp_etag_1", ifNoneMatch: first.etag)
        #expect(second.notModified == true)
        #expect(second.report == nil)
        #expect(second.etag == #"W/"wp-v1-etag""#)

        // 3. Server updates report -> new ETag returns 200 OK with fresh payload
        ReportETagStubProtocol.currentETag = #"W/"wp-v2-etag""#
        ReportETagStubProtocol.stageLabel = "Complete"
        let third = try await client.fetchWhitePaperReportConditional(reportId: "wp_etag_1", ifNoneMatch: second.etag)
        #expect(third.notModified == false)
        #expect(third.etag == #"W/"wp-v2-etag""#)
        #expect(third.report?.stageLabel == "Complete")
        #expect(ReportETagStubProtocol.records.count == 3)
        #expect(ReportETagStubProtocol.records[0].ifNoneMatch == nil)
        #expect(ReportETagStubProtocol.records[1].ifNoneMatch == #"W/"wp-v1-etag""#)
        #expect(ReportETagStubProtocol.records[2].ifNoneMatch == #"W/"wp-v1-etag""#)
    }
}
