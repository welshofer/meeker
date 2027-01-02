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

    private func assertBoundedValidUnicode(_ prompt: String, maxUTF16: Int = StudioChainPromptBuilder.maxInstructionsUTF16Length) {
        #expect(prompt.utf16.count <= maxUTF16)
        #expect(!prompt.unicodeScalars.contains("\u{FFFD}"))
        var iter = prompt.utf16.makeIterator()
        var codec = UTF16()
        var scalars: [Unicode.Scalar] = []
        loop: while true {
            switch codec.decode(&iter) {
            case .scalarValue(let s): scalars.append(s)
            case .emptyInput: break loop
            case .error: Issue.record("Invalid UTF-16 surrogate pair in bounded prompt"); break loop
            }
        }
        #expect(String(String.UnicodeScalarView(scalars)) == prompt)
        #expect(String(decoding: Data(prompt.utf8), as: UTF8.self) == prompt)
    }

    @Test("Decision Matrix chaining bounds fallback, typical 5-option, and max-size 7x8 specs to 1,200 UTF-16 code units")
    func decisionMatrixChainingRespectsUTF16Budget() {
        let memoHead = "Write an Executive Decision Memo recommending the top-ranked option from this weighted decision analysis."
        let slidesHead = "Build an executive strategy pitch deck presenting this decision recommendation."

        // 1. Fallback spec (3 options, 4 criteria, 1 unknown, 3 actions — 1,278 memo / 1,286 slides on baseline)
        let fallbackSpec = DecisionMatrixSpec(
            title: "Enterprise Platform Architecture Modernization — Decision Matrix",
            subtitle: "Weighted multi-criteria trade-off analysis",
            decisionQuestion: "Which path best satisfies the core goals and constraints in \"Enterprise Platform Architecture Modernization\"?",
            executiveSummary: "Weighted comparison evaluating cost efficiency, speed, capability ceiling, and operational risk across three candidate rollout paths.",
            options: [
                DecisionOption(id: "a", name: "Option A — Phased Core Rollout", tagline: "", summary: "", pros: [], cons: []),
                DecisionOption(id: "b", name: "Option B — Full Platform Build", tagline: "", summary: "", pros: [], cons: []),
                DecisionOption(id: "c", name: "Option C — Managed Partner Hybrid", tagline: "", summary: "", pros: [], cons: []),
            ],
            criteria: [
                DecisionCriterion(id: "c1", name: "Total Cost Efficiency", weight: 30, direction: "lower_better", description: nil, isDealbreaker: false),
                DecisionCriterion(id: "c2", name: "Time to Impact", weight: 25, direction: "higher_better", description: nil, isDealbreaker: false),
                DecisionCriterion(id: "c3", name: "Capability & Scale", weight: 25, direction: "higher_better", description: nil, isDealbreaker: false),
                DecisionCriterion(id: "c4", name: "Operational Risk & Compliance", weight: 20, direction: "pass_fail", description: nil, isDealbreaker: true),
            ],
            cells: [],
            dealbreakers: ["Operational Risk & Compliance"],
            unknowns: ["Confirm final vendor pricing quotes and team bandwidth before locking commitment."],
            recommendedActions: [
                "Validate final cost assumptions for Option A — Phased Core Rollout",
                "Confirm compliance sign-off on dealbreaker constraints",
                "Schedule stakeholder decision review with 1-page Decision Memo",
            ]
        )
        let fallbackRanked = [
            StudioChainPromptBuilder.RankedDecisionOption(name: "Option A — Phased Core Rollout", score: 81.8, disqualified: false),
            StudioChainPromptBuilder.RankedDecisionOption(name: "Option C — Managed Partner Hybrid", score: 76.4, disqualified: false),
            StudioChainPromptBuilder.RankedDecisionOption(name: "Option B — Full Platform Build", score: 67.0, disqualified: false),
        ]
        for (prompt, head) in [
            (StudioChainPromptBuilder.decisionMatrixToMemoInstructions(spec: fallbackSpec, rankedOptions: fallbackRanked, weightsByCriterion: ["c1": 30, "c2": 25, "c3": 25, "c4": 20], activeDealbreakers: ["c4"]), memoHead),
            (StudioChainPromptBuilder.decisionMatrixToSlidesInstructions(spec: fallbackSpec, rankedOptions: fallbackRanked, weightsByCriterion: ["c1": 30, "c2": 25, "c3": 25, "c4": 20], activeDealbreakers: ["c4"]), slidesHead),
        ] {
            assertBoundedValidUnicode(prompt)
            #expect(prompt.hasPrefix(head))
            #expect(prompt.contains(fallbackSpec.decisionQuestion))
            #expect(prompt.contains("81.8/100") && prompt.contains("76.4/100") && prompt.contains("67.0/100"))
            #expect(prompt.contains("Total Cost Efficiency: 30% weight"))
            #expect(prompt.contains("Operational Risk & Compliance: 20% weight [DEALBREAKER]"))
            #expect(prompt.contains("Summary:") && prompt.contains("Key Unknowns:"))
        }

        // 2. Typical 5-option / 6-criterion matrix (2,006 memo / 2,014 slides on baseline)
        let typicalCriteria = [
            ("k1", "P99 Streaming Latency", 28.0, false), ("k2", "Unit Cost per Million Tokens", 24.0, false),
            ("k3", "Autoscaling Burst Headroom", 18.0, false), ("k4", "Operational Simplicity", 12.0, false),
            ("k5", "Model Portability & Lock-In", 10.0, false), ("k6", "Regional Data Residency & SOC2", 8.0, true),
        ].map { DecisionCriterion(id: $0.0, name: $0.1, weight: $0.2, direction: $0.3 ? "pass_fail" : "higher_better", description: nil, isDealbreaker: $0.3) }
        let typicalSpec = DecisionMatrixSpec(
            title: "Inference Runtime",
            subtitle: "",
            decisionQuestion: "Which inference hosting platform should serve real-time Meeker Studio requests in 2027?",
            executiveSummary: "Dedicated GPU clusters minimize p99 latency under peak traffic while serverless lowers idle spend; single-region providers fail residency.",
            options: (1...5).map { DecisionOption(id: "o\($0)", name: "Runtime \($0)", tagline: "", summary: "", pros: [], cons: []) },
            criteria: typicalCriteria,
            cells: [],
            dealbreakers: ["Regional Data Residency & SOC2"],
            unknowns: ["Verify Q2 committed-use GPU reservation discounts.", "Benchmark cold-start latency after image layering.", "Confirm burst quota timelines."],
            recommendedActions: ["Run 7-day shadow replay.", "Lock SOC2 residency addendum.", "Finalize rollback runbook."]
        )
        let typicalRanked = [
            StudioChainPromptBuilder.RankedDecisionOption(name: "Cloud Run GPU Multi-Region", score: 87.6, disqualified: false),
            StudioChainPromptBuilder.RankedDecisionOption(name: "Vertex AI Dedicated Endpoints", score: 83.2, disqualified: false),
            StudioChainPromptBuilder.RankedDecisionOption(name: "GKE Autopilot Inference Pool", score: 79.5, disqualified: false),
            StudioChainPromptBuilder.RankedDecisionOption(name: "Self-Hosted Bare-Metal Colocation", score: 64.1, disqualified: false),
            StudioChainPromptBuilder.RankedDecisionOption(name: "Managed Third-Party Serverless", score: 77.8, disqualified: true, disqualifiedBy: ["Regional Data Residency & SOC2"]),
        ]
        let typicalWeights = Dictionary(uniqueKeysWithValues: typicalCriteria.map { ($0.id, $0.weight) })
        for (prompt, head) in [
            (StudioChainPromptBuilder.decisionMatrixToMemoInstructions(spec: typicalSpec, rankedOptions: typicalRanked, weightsByCriterion: typicalWeights, activeDealbreakers: ["k6"]), memoHead),
            (StudioChainPromptBuilder.decisionMatrixToSlidesInstructions(spec: typicalSpec, rankedOptions: typicalRanked, weightsByCriterion: typicalWeights, activeDealbreakers: ["k6"]), slidesHead),
        ] {
            assertBoundedValidUnicode(prompt)
            #expect(prompt.hasPrefix(head))
            #expect(prompt.contains(typicalSpec.decisionQuestion))
            for s in ["87.6/100", "83.2/100", "79.5/100", "64.1/100", "77.8/100", "DISQUALIFIED"] { #expect(prompt.contains(s)) }
            #expect(prompt.contains("P99 Streaming Latency: 28% weight"))
            #expect(prompt.contains("Regional Data Residency & SOC2: 8% weight [DEALBREAKER]"))
        }

        // 3. Max-size normalized matrix (7x64 options, 8x56 criteria, 260q, 500s, 6 unknowns, 6 actions)
        let maxQ = String(("Which multi-region transactional storage and analytics architecture best balances global write latency, five-nines failover guarantees, predictable five-year total cost of ownership, regulatory data residency, and engineering migration velocity across all units?").prefix(260))
        #expect(maxQ.count == 260)
        let maxSummary = String(String(repeating: "Comprehensive architectural resilience, total cost, migration effort, and regulatory readiness comparison. ", count: 6).prefix(500))
        let maxOptNames = (1...7).map { String(("Option \($0) Enterprise Multi-Region Distributed Storage Platform " + String(repeating: "X", count: 64)).prefix(64)) }
        let maxCritNames = [
            "Global Active-Active Availability & Five-Nines SLA Tier!",
            "Predictable Five-Year Total Cost Of Ownership & License!",
            "Peak Write Throughput & P99 Tail Latency Under Failover!",
            "Zero-Downtime Schema Migration & Rollback Engineering Ux",
            "SQL Ecosystem Compatibility & Standard Driver Maturity!!",
            "Observability, Query Diagnostics & Incident Response SLA",
            "Multi-Cloud Portability & Open-Standard Export Readiness",
            "Strict Sovereign Data Residency & Zero-Trust Compliance!",
        ].map { String($0.prefix(56)) }
        let maxWeightsList: [Double] = [24, 18, 15, 12, 10, 8, 7, 6]
        let maxCriteria = maxCritNames.indices.map { i in
            DecisionCriterion(id: "mc\(i + 1)", name: maxCritNames[i], weight: maxWeightsList[i], direction: i == 7 ? "pass_fail" : "higher_better", description: nil, isDealbreaker: i == 7)
        }
        let maxSpec = DecisionMatrixSpec(
            title: "Global Storage",
            subtitle: "",
            decisionQuestion: maxQ,
            executiveSummary: maxSummary,
            options: maxOptNames.enumerated().map { DecisionOption(id: "mo\($0)", name: $1, tagline: "", summary: "", pros: [], cons: []) },
            criteria: maxCriteria,
            cells: [],
            dealbreakers: [maxCritNames[7]],
            unknowns: (1...6).map { "Unknown \($0): Confirm vendor multi-region failover SLA credit terms and discount schedules." },
            recommendedActions: (1...6).map { "Action \($0): Complete benchmark validation milestone and security review packet." }
        )
        let maxScores: [Double] = [91.4, 86.7, 81.2, 76.8, 72.3, 68.5, 64.9]
        let maxRanked = maxOptNames.enumerated().map { i, n in
            StudioChainPromptBuilder.RankedDecisionOption(name: n, score: maxScores[i], disqualified: i >= 5, disqualifiedBy: i >= 5 ? [maxCritNames[7]] : [])
        }
        let maxWeights = Dictionary(uniqueKeysWithValues: maxCriteria.map { ($0.id, $0.weight) })
        for (prompt, head) in [
            (StudioChainPromptBuilder.decisionMatrixToMemoInstructions(spec: maxSpec, rankedOptions: maxRanked, weightsByCriterion: maxWeights, activeDealbreakers: ["mc8"]), memoHead),
            (StudioChainPromptBuilder.decisionMatrixToSlidesInstructions(spec: maxSpec, rankedOptions: maxRanked, weightsByCriterion: maxWeights, activeDealbreakers: ["mc8"]), slidesHead),
        ] {
            assertBoundedValidUnicode(prompt)
            #expect(prompt.hasPrefix(head))
            #expect(prompt.contains(maxQ))
            for s in ["91.4/100", "86.7/100", "81.2/100", "76.8/100", "72.3/100", "68.5/100", "64.9/100", "DISQUALIFIED"] { #expect(prompt.contains(s)) }
            #expect(prompt.contains(maxCritNames[0]))
            #expect(prompt.contains(maxCritNames[7]))
            #expect(prompt.contains("[DEALBREAKER]"))
        }

        // Multi-dealbreaker + unnormalized 12-option stress check
        let stressRanked = (1...12).map { i in
            StudioChainPromptBuilder.RankedDecisionOption(name: "Stress Option \(i) " + String(repeating: "Z", count: 50), score: Double(95 - i * 3), disqualified: i >= 11, disqualifiedBy: i >= 11 ? [maxCritNames[7]] : [])
        }
        let stressSlides = StudioChainPromptBuilder.decisionMatrixToSlidesInstructions(spec: maxSpec, rankedOptions: stressRanked, weightsByCriterion: maxWeights, activeDealbreakers: ["mc1", "mc5", "mc7", "mc8"])
        assertBoundedValidUnicode(stressSlides)
        #expect(stressSlides.hasPrefix(slidesHead) && stressSlides.contains("92.0/100") && stressSlides.contains("DISQUALIFIED") && stressSlides.contains("[DEALBREAKER]"))
    }

    @Test("Practice Exam Knowledge Map prompt bounds 6-missed-question diagnostics to 1,200 UTF-16 code units")
    func practiceExamKnowledgeMapSixMissedQuestionsBounded() {
        let missedTopics = [
            "Thermodynamic Spontaneity", "Electrochemical Cell Potentials",
            "Nernst Equation Non-Standard", "Acid-Base Buffer Capacity",
            "Titration Equivalence Curves", "Reaction Rate Laws & Order",
            "Arrhenius Activation Energy", "Le Chatelier Pressure Shifts",
        ]
        let feedback140 = "Applied standard-state cell potential without adjusting for non-unit ion concentrations or inverting the reaction quotient logarithm term!!!"
        #expect(feedback140.count == 140)
        let grades = (1...6).map { n in
            PracticeExamQuestionGrade(
                questionId: "q\(n)", number: n, topic: missedTopics[n - 1], kind: "numeric",
                pointsEarned: 0, pointsPossible: 5, correct: false,
                errorCategory: n <= 3 ? "conceptual_gap" : (n <= 5 ? "sign_error" : "unit_conversion"),
                feedback: feedback140, modelAnswer: "1.18 V", explanation: "Use E = E0 - (RT/nF) ln Q."
            )
        }
        let result = PracticeExamAttemptResult(
            attemptId: "att_6", variantId: "v2", submittedAt: "2027-01-02T00:00:00Z", elapsedSeconds: 2400,
            scorePoints: 20, totalPoints: 50, scorePercent: 40, passed: false,
            questionGrades: grades, topicBreakdown: [],
            errorBreakdown: ["conceptual_gap": 3, "sign_error": 2, "unit_conversion": 1],
            weakTopics: missedTopics, summaryFeedback: "Review electrochemistry."
        )

        let prompt = StudioChainPromptBuilder.practiceExamKnowledgeMapInstructions(examTitle: "CHEM 202 Midterm", result: result, missedTopics: missedTopics)
        assertBoundedValidUnicode(prompt)
        #expect(prompt.contains("CHEM 202 Midterm") && prompt.contains("(score: 40%)"))
        for topic in missedTopics { #expect(prompt.contains(topic)) }
        #expect(prompt.contains("conceptual gap: 3") && prompt.contains("sign error: 2") && prompt.contains("unit conversion: 1"))
        let diagLines = prompt.components(separatedBy: "\n").filter { $0.hasPrefix("- Q") }
        #expect(diagLines.count == 6)
        for (i, line) in diagLines.enumerated() {
            #expect(line.hasPrefix("- Q\(i + 1) (\(missedTopics[i])): "))
            #expect(line.hasSuffix("…") || line.contains(feedback140))
        }
    }

    @Test("Knowledge Map node drill and all builders stay UTF-16 bounded and grapheme-safe on oversized and non-BMP emoji inputs")
    func oversizedAndNonBMPEmojiInputsBoundedAndGraphemeSafe() {
        let asciiSummary = String(repeating: "Detailed explanation of Nernst potentials, Gibbs free energy, and galvanic equilibria. ", count: 19)
        #expect(asciiSummary.utf16.count > 1_500)
        let asciiStuck = StudioChainPromptBuilder.knowledgeMapNodeToExamInstructions(nodeLabel: "Electrochemical Potentials", summary: asciiSummary, masteryStatus: "stuck")
        assertBoundedValidUnicode(asciiStuck)
        #expect(asciiStuck.contains("Electrochemical Potentials") && asciiStuck.contains("foundational diagnostic questions") && asciiStuck.contains("Concept scope:"))

        // 700 non-BMP emojis: Swift count == 700 < 1,200, but UTF-16 == 1,400 > 1,200
        let emoji700 = String(repeating: "🧪", count: 700)
        #expect(emoji700.count == 700 && emoji700.utf16.count == 1_400)
        let emojiMastered = StudioChainPromptBuilder.knowledgeMapNodeToExamInstructions(nodeLabel: "Organic Synthesis 🧪", summary: emoji700, masteryStatus: "mastered")
        assertBoundedValidUnicode(emojiMastered)
        #expect(emojiMastered.contains("stress-test mastery") && emojiMastered.contains("Concept scope: 🧪"))

        // Multi-scalar ZWJ, skin-tone, regional flag, and combining-mark clusters never split
        let scientist = "👩🏽‍🔬", family = "👨‍👩‍👧‍👦", flag = "🇺🇸", accent = "e\u{0301}"
        let revisit = StudioChainPromptBuilder.knowledgeMapNodeToExamInstructions(
            nodeLabel: String(repeating: "\(scientist)\(flag)", count: 120),
            summary: String(repeating: "\(family)\(accent)🧪", count: 120),
            masteryStatus: "revisit"
        )
        assertBoundedValidUnicode(revisit)
        #expect(revisit.contains("solidify retention"))
        for ch in revisit {
            let s = Array(ch.unicodeScalars)
            if s.contains("\u{200D}") { #expect(ch == Character(scientist) || ch == Character(family)) }
            if s.contains("\u{1F3FD}") { #expect(ch == Character(scientist)) }
            if s.contains("\u{1F1FA}") || s.contains("\u{1F1F8}") { #expect(ch == Character(flag)) }
        }

        // Direct grapheme-safe truncation checks
        #expect(StudioChainPromptBuilder.truncateUTF16("🧪🧪🧪🧪🧪", maxUTF16: 5) == "🧪🧪…")
        #expect(StudioChainPromptBuilder.truncateUTF16(family + family, maxUTF16: 12) == "\(family)…")
        #expect(StudioChainPromptBuilder.truncateUTF16(family, maxUTF16: 5) == "")
        #expect(StudioChainPromptBuilder.truncateUTF16(flag + flag, maxUTF16: 5) == "\(flag)…")
        #expect(StudioChainPromptBuilder.truncateUTF16(String(repeating: accent, count: 10), maxUTF16: 7) == "\(accent)\(accent)\(accent)…")
        #expect(StudioChainPromptBuilder.truncateUTF16("Hello world from Meeker", maxUTF16: 16) == "Hello world…")

        // Non-BMP emoji inputs through Decision Matrix and Practice Exam builders
        let emojiSpec = DecisionMatrixSpec(
            title: "Emoji", subtitle: "",
            decisionQuestion: String(repeating: "🚀", count: 300),
            executiveSummary: String(repeating: family, count: 100),
            options: [DecisionOption(id: "e1", name: String(repeating: "🧪", count: 100), tagline: "", summary: "", pros: [], cons: [])],
            criteria: [DecisionCriterion(id: "ec1", name: String(repeating: flag, count: 50), weight: 100, direction: "pass_fail", description: nil, isDealbreaker: true)],
            cells: [], dealbreakers: [], unknowns: [String(repeating: "🧪", count: 200)], recommendedActions: []
        )
        let emojiMemo = StudioChainPromptBuilder.decisionMatrixToMemoInstructions(
            spec: emojiSpec,
            rankedOptions: [StudioChainPromptBuilder.RankedDecisionOption(name: emojiSpec.options[0].name, score: 90.0, disqualified: true, disqualifiedBy: [emojiSpec.criteria[0].name])],
            weightsByCriterion: ["ec1": 100],
            activeDealbreakers: ["ec1"]
        )
        assertBoundedValidUnicode(emojiMemo)
        #expect(emojiMemo.contains("DISQUALIFIED") && emojiMemo.contains("[DEALBREAKER]"))

        let emojiExam = PracticeExamAttemptResult(
            attemptId: "e", variantId: "v", submittedAt: "2027-01-02T00:00:00Z", elapsedSeconds: 600,
            scorePoints: 4, totalPoints: 10, scorePercent: 40, passed: false,
            questionGrades: (1...6).map { PracticeExamQuestionGrade(questionId: "q\($0)", number: $0, topic: "T\($0) \(flag)", kind: "numeric", pointsEarned: 0, pointsPossible: 2, correct: false, errorCategory: "conceptual_gap", feedback: String(repeating: "🧪", count: 140), modelAnswer: "", explanation: "") },
            topicBreakdown: [], errorBreakdown: ["conceptual_gap": 6],
            weakTopics: (1...8).map { "W\($0) " + String(repeating: "🧪", count: 30) }, summaryFeedback: ""
        )
        let emojiExamPrompt = StudioChainPromptBuilder.practiceExamKnowledgeMapInstructions(examTitle: String(repeating: "🔬", count: 200), result: emojiExam, missedTopics: emojiExam.weakTopics)
        assertBoundedValidUnicode(emojiExamPrompt)
        #expect(emojiExamPrompt.contains("(score: 40%)") && emojiExamPrompt.contains("conceptual gap: 6"))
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

    @Test("CaptureAttachmentIntent parses multi-artifact prompts in mention order without compound overlap false positives")
    func multiArtifactCaptureAttachmentParsing() {
        let dual = CaptureAttachmentIntent.parse("create a slide deck and a practice exam from this pdf")
        #expect(dual.artifacts == [.slides, .practiceExam])
        #expect(dual.artifact == .slides)
        #expect(dual.composerBadgeLabel == "New project · Slides + Practice Exam")

        let triple = CaptureAttachmentIntent.parse("turn these notes into an 8-slide pitch deck, flashcards, and an immersive podcast")
        #expect(triple.artifacts == [.slides, .studyDeck, .audio])
        #expect(triple.slideCount == 8)
        #expect(triple.slideDeckMode == .strategy)
        #expect(triple.audioFormat == .immersive)
        #expect(triple.composerBadgeLabel == "New project · 8-slide deck + Study Deck +1")

        // Compound phrases ("study deck", "lab report") must NOT also trigger generic words ("deck", "report")
        let studyOnly = CaptureAttachmentIntent.parse("create a study deck from this pdf")
        #expect(studyOnly.artifacts == [.studyDeck])

        let labOnly = CaptureAttachmentIntent.parse("draft a lab report from these notes")
        #expect(labOnly.artifacts == [.googleDoc])
        #expect(labOnly.documentTemplate == .labReport)
    }

    @Test("QuickSwitcherEngine ranks commands, projects, and studio artifacts cleanly and preserves quick-switcher route context")
    func quickSwitcherSearchAndRoute() {
        #expect(AppleCommandRoute.parse(AppleCommandRoute.openQuickSwitcher.url) == .openQuickSwitcher)
        #expect(AppleCommandRoute.openQuickSwitcher.clearsPresentedContext == false)

        var project = ActionItem(
            id: "act_q4",
            userId: "u1",
            sessionId: "s1",
            kind: .searchQuery,
            title: "Q4 Battery Roadmap",
            status: .created,
            uncertain: false,
            explicitCommand: true,
            createdAt: "2026-12-30T00:00:00Z",
            updatedAt: "2026-12-31T10:00:00Z"
        )
        project.whitePaperId = "wp_q4"
        project.googleSlidesStatus = .completed
        project.practiceExamStatus = "authoring"
        let session = MeekerSession(
            id: "sess_1",
            userId: "u1",
            title: "Lab Safety Debrief",
            rawText: "Check fume hood airflow before titration.",
            createdAt: "2026-12-30T00:00:00Z",
            updatedAt: "2026-12-31T09:00:00Z"
        )

        let emptyResults = QuickSwitcherEngine.search(
            query: "",
            actionItems: [project],
            reportsById: [:],
            sessions: [session]
        )
        #expect(emptyResults.first?.id == "proj:act_q4")
        #expect(emptyResults.first?.badge == "1 running")

        let slidesResults = QuickSwitcherEngine.search(
            query: "slides battery",
            actionItems: [project],
            reportsById: [:],
            sessions: [session]
        )
        #expect(slidesResults.contains { $0.destination == .project(itemId: "act_q4", openArtifactsTab: true) })

        let liveResults = QuickSwitcherEngine.search(
            query: "live",
            actionItems: [project],
            reportsById: [:],
            sessions: [session]
        )
        #expect(liveResults.first?.destination == .command(.openLiveCompanion))
    }

    @Test("QuickSwitcherEngine breaks equal-score ties by category priority, alphabetical commands, newest updatedAt, and item id")
    func quickSwitcherTieBreakOrdering() {
        let subprojects = ActionItem(
            id: "act_subprojects",
            userId: "u1",
            sessionId: "s1",
            kind: .searchQuery,
            title: "Subprojects",
            status: .created,
            uncertain: false,
            explicitCommand: true,
            createdAt: "2026-12-30T00:00:00Z",
            updatedAt: "2026-12-31T14:00:00Z"
        )
        let oliverNotes = ActionItem(
            id: "act_oliver",
            userId: "u1",
            sessionId: "s1",
            kind: .searchQuery,
            title: "Oliver's Notes",
            status: .created,
            uncertain: false,
            explicitCommand: true,
            createdAt: "2026-12-30T00:00:00Z",
            updatedAt: "2026-12-31T15:00:00Z"
        )
        var q4Battery = ActionItem(
            id: "act_q4_battery",
            userId: "u1",
            sessionId: "s1",
            kind: .searchQuery,
            title: "Q4 Battery",
            status: .created,
            uncertain: false,
            explicitCommand: true,
            createdAt: "2026-12-30T00:00:00Z",
            updatedAt: "2026-12-31T10:00:00Z"
        )
        q4Battery.googleSlidesStatus = .completed

        var atlasProject = ActionItem(
            id: "act_atlas",
            userId: "u1",
            sessionId: "s1",
            kind: .searchQuery,
            title: "Atlas",
            status: .created,
            uncertain: false,
            explicitCommand: true,
            createdAt: "2026-12-30T00:00:00Z",
            updatedAt: "2026-12-31T01:00:00Z"
        )
        atlasProject.condensedAnswer = "p_p_t_x"

        let q4Alpha = ActionItem(
            id: "act_q4_z_alpha",
            userId: "u1",
            sessionId: "s1",
            kind: .searchQuery,
            title: "Q4 Alpha",
            status: .created,
            uncertain: false,
            explicitCommand: true,
            createdAt: "2026-12-30T00:00:00Z",
            updatedAt: "2026-12-31T12:00:00Z"
        )
        let q4Beta = ActionItem(
            id: "act_q4_a_beta",
            userId: "u1",
            sessionId: "s1",
            kind: .searchQuery,
            title: "Q4 Beta",
            status: .created,
            uncertain: false,
            explicitCommand: true,
            createdAt: "2026-12-30T00:00:00Z",
            updatedAt: "2026-12-31T08:00:00Z"
        )
        let q4SameTimeB = ActionItem(
            id: "act_q4_tie_b",
            userId: "u1",
            sessionId: "s1",
            kind: .searchQuery,
            title: "Q4 Delta",
            status: .created,
            uncertain: false,
            explicitCommand: true,
            createdAt: "2026-12-30T00:00:00Z",
            updatedAt: "2026-12-31T06:00:00Z"
        )
        let q4SameTimeA = ActionItem(
            id: "act_q4_tie_a",
            userId: "u1",
            sessionId: "s1",
            kind: .searchQuery,
            title: "Q4 Echo",
            status: .created,
            uncertain: false,
            explicitCommand: true,
            createdAt: "2026-12-30T00:00:00Z",
            updatedAt: "2026-12-31T06:00:00Z"
        )

        let deckSession = MeekerSession(
            id: "sess_deck",
            userId: "u1",
            title: "Deck Review",
            rawText: "Walk through slides before board meeting.",
            createdAt: "2026-12-30T00:00:00Z",
            updatedAt: "2026-12-31T16:00:00Z"
        )
        let deckSessionMid = MeekerSession(
            id: "sess_c",
            userId: "u1",
            title: "Deck Prep",
            rawText: "Outline notes.",
            createdAt: "2026-12-30T00:00:00Z",
            updatedAt: "2026-12-31T07:00:00Z"
        )
        let deckSessionTieB = MeekerSession(
            id: "sess_b",
            userId: "u1",
            title: "Deck Notes B",
            rawText: "Older tie B.",
            createdAt: "2026-12-30T00:00:00Z",
            updatedAt: "2026-12-31T05:00:00Z"
        )
        let deckSessionTieA = MeekerSession(
            id: "sess_a",
            userId: "u1",
            title: "Deck Notes A",
            rawText: "Older tie A.",
            createdAt: "2026-12-30T00:00:00Z",
            updatedAt: "2026-12-31T05:00:00Z"
        )

        let allProjects = [
            subprojects,
            oliverNotes,
            q4Battery,
            atlasProject,
            q4Beta,
            q4Alpha,
            q4SameTimeB,
            q4SameTimeA,
        ]
        let allSessions = [deckSessionTieB, deckSessionTieA, deckSessionMid, deckSession]

        // 1. Command (0) beats Project (1) on equal score 95 ("Go to Projects" vs "Subprojects", "Talk Live" vs "Oliver's Notes").
        let projectsResults = QuickSwitcherEngine.search(
            query: "projects",
            actionItems: allProjects,
            reportsById: [:],
            sessions: allSessions
        )
        let cmdProjectsIdx = projectsResults.firstIndex { $0.id == "cmd:projects" }
        let projSubprojectsIdx = projectsResults.firstIndex { $0.id == "proj:act_subprojects" }
        #expect(cmdProjectsIdx != nil)
        #expect(projSubprojectsIdx != nil)
        #expect(cmdProjectsIdx! < projSubprojectsIdx!)

        let liveResults = QuickSwitcherEngine.search(
            query: "live",
            actionItems: allProjects,
            reportsById: [:],
            sessions: allSessions
        )
        let cmdLiveIdx = liveResults.firstIndex { $0.id == "cmd:liveCompanion" }
        let projOliverIdx = liveResults.firstIndex { $0.id == "proj:act_oliver" }
        #expect(cmdLiveIdx != nil)
        #expect(projOliverIdx != nil)
        #expect(cmdLiveIdx! < projOliverIdx!)

        // 2. Project (1) beats Artifact (2) on equal score 45 (secondary subsequence 10+35 vs keyword hit 30+15).
        let pptxResults = QuickSwitcherEngine.search(
            query: "pptx",
            actionItems: allProjects,
            reportsById: [:],
            sessions: allSessions
        )
        let projAtlasIdx = pptxResults.firstIndex { $0.id == "proj:act_atlas" }
        let artSlidesIdx = pptxResults.firstIndex { $0.id == "art:act_q4_battery:slides" }
        #expect(projAtlasIdx != nil)
        #expect(artSlidesIdx != nil)
        #expect(projAtlasIdx! < artSlidesIdx!)

        // 3. Artifact (2) beats Session (3) on equal score 90 ("Slides Deck — Q4 Battery" vs "Deck Review"),
        // and tied sessions sort newest updatedAt first with deterministic item.id ascending fallback.
        let deckResults = QuickSwitcherEngine.search(
            query: "deck",
            actionItems: allProjects,
            reportsById: [:],
            sessions: allSessions
        )
        let deckArtifactIdx = deckResults.firstIndex { $0.id == "art:act_q4_battery:slides" }
        let deckSessionIdx = deckResults.firstIndex { $0.id == "sess:sess_deck" }
        let deckMidIdx = deckResults.firstIndex { $0.id == "sess:sess_c" }
        let deckTieAIdx = deckResults.firstIndex { $0.id == "sess:sess_a" }
        let deckTieBIdx = deckResults.firstIndex { $0.id == "sess:sess_b" }
        #expect(deckArtifactIdx != nil)
        #expect(deckSessionIdx != nil)
        #expect(deckMidIdx != nil)
        #expect(deckTieAIdx != nil)
        #expect(deckTieBIdx != nil)
        #expect(deckArtifactIdx! < deckSessionIdx!)
        #expect(deckSessionIdx! < deckMidIdx!)
        #expect(deckMidIdx! < deckTieAIdx!)
        #expect(deckTieAIdx! < deckTieBIdx!)

        // 4. Tied commands sort alphabetically A -> Z ("Go to Projects" ahead of "Go to Today" on "go", both 110).
        let goResults = QuickSwitcherEngine.search(
            query: "go",
            actionItems: allProjects,
            reportsById: [:],
            sessions: allSessions
        )
        let goProjectsIdx = goResults.firstIndex { $0.id == "cmd:projects" }
        let goTodayIdx = goResults.firstIndex { $0.id == "cmd:today" }
        #expect(goProjectsIdx != nil)
        #expect(goTodayIdx != nil)
        #expect(goProjectsIdx! < goTodayIdx!)

        // 5. Tied projects sort descending by updatedAt ("Q4 Alpha" ahead of "Q4 Beta"),
        // with deterministic item.id ascending fallback when updatedAt is also equal.
        let q4Results = QuickSwitcherEngine.search(
            query: "q4",
            actionItems: allProjects,
            reportsById: [:],
            sessions: allSessions
        )
        let alphaIdx = q4Results.firstIndex { $0.id == "proj:act_q4_z_alpha" }
        let betaIdx = q4Results.firstIndex { $0.id == "proj:act_q4_a_beta" }
        let tieAIdx = q4Results.firstIndex { $0.id == "proj:act_q4_tie_a" }
        let tieBIdx = q4Results.firstIndex { $0.id == "proj:act_q4_tie_b" }
        #expect(alphaIdx != nil)
        #expect(betaIdx != nil)
        #expect(tieAIdx != nil)
        #expect(tieBIdx != nil)
        #expect(alphaIdx! < betaIdx!)
        #expect(betaIdx! < tieAIdx!)
        #expect(tieAIdx! < tieBIdx!)
    }

    @Test("QuickSwitcherEngine indexes Document Studio googleDoc artifacts, badges, and template-scoped keywords")
    func quickSwitcherGoogleDocArtifactIndexing() {
        var projectA = ActionItem(
            id: "act_doc_a",
            userId: "u1",
            sessionId: "s1",
            kind: .searchQuery,
            title: "Northstar Strategy",
            status: .created,
            uncertain: false,
            explicitCommand: true,
            createdAt: "2026-12-30T00:00:00Z",
            updatedAt: "2026-12-31T12:00:00Z"
        )
        projectA.whitePaperId = "wp_doc_a"
        projectA.googleDocUrl = "https://docs.google.com/document/d/doc_a"

        var projectB = ActionItem(
            id: "act_doc_b",
            userId: "u1",
            sessionId: "s1",
            kind: .searchQuery,
            title: "Titration Analysis",
            status: .created,
            uncertain: false,
            explicitCommand: true,
            createdAt: "2026-12-30T00:00:00Z",
            updatedAt: "2026-12-31T11:00:00Z"
        )
        projectB.whitePaperId = "wp_doc_b"

        var projectC = ActionItem(
            id: "act_doc_c",
            userId: "u1",
            sessionId: "s1",
            kind: .searchQuery,
            title: "Count Only Plan",
            status: .created,
            uncertain: false,
            explicitCommand: true,
            createdAt: "2026-12-30T00:00:00Z",
            updatedAt: "2026-12-31T10:00:00Z"
        )
        projectC.googleDocVariantCount = 1

        let projectD = ActionItem(
            id: "act_no_doc",
            userId: "u1",
            sessionId: "s1",
            kind: .searchQuery,
            title: "Plain Research",
            status: .created,
            uncertain: false,
            explicitCommand: true,
            createdAt: "2026-12-30T00:00:00Z",
            updatedAt: "2026-12-31T09:00:00Z"
        )

        let execMemoVariant = GoogleDocVariant(
            id: "gd_exec",
            title: "Northstar Decision Memo",
            style: .consulting,
            visualThemeId: "consulting_clean",
            visualThemeName: "Boardroom",
            templateKind: "executive_memo",
            docxAssetId: "doc-gd_exec-docx",
            syncedToGoogleDocs: false
        )
        let labReportVariant = GoogleDocVariant(
            id: "gd_lab",
            title: "Titration Lab Report",
            style: .editorial,
            visualThemeId: "editorial",
            visualThemeName: "Editorial",
            templateKind: "lab_report",
            docxAssetId: "doc-gd_lab-docx",
            syncedToGoogleDocs: false
        )

        // Use .failed so neither report registers a White Paper artifact and googleDoc is the sole artifact.
        let reportA = WhitePaperReport(
            id: "wp_doc_a",
            userId: "u1",
            actionItemId: "act_doc_a",
            query: "Northstar strategy",
            title: "Northstar Strategy",
            status: .failed,
            googleDocVariants: [execMemoVariant]
        )
        let reportB = WhitePaperReport(
            id: "wp_doc_b",
            userId: "u1",
            actionItemId: "act_doc_b",
            query: "Titration analysis",
            title: "Titration Analysis",
            status: .failed,
            googleDocVariants: [labReportVariant]
        )

        let items = [projectA, projectB, projectC, projectD]
        let reportsById = ["wp_doc_a": reportA, "wp_doc_b": reportB]

        // 1. Empty-query defaults: projects with googleDoc show "1 artifact" badge; project without artifacts has nil badge.
        let emptyDefaults = QuickSwitcherEngine.search(
            query: "",
            actionItems: items,
            reportsById: reportsById,
            sessions: []
        )
        #expect(emptyDefaults.first { $0.id == "proj:act_doc_a" }?.badge == "1 artifact")
        #expect(emptyDefaults.first { $0.id == "proj:act_doc_b" }?.badge == "1 artifact")
        #expect(emptyDefaults.first { $0.id == "proj:act_doc_c" }?.badge == "1 artifact")
        #expect(emptyDefaults.first { $0.id == "proj:act_no_doc" }?.badge == nil)

        // ActionItem-only metadata (unhydrated reportsById) still reports badge for googleDocUrl & googleDocVariantCount.
        let unhydratedDefaults = QuickSwitcherEngine.search(
            query: "",
            actionItems: items,
            reportsById: [:],
            sessions: []
        )
        #expect(unhydratedDefaults.first { $0.id == "proj:act_doc_a" }?.badge == "1 artifact")
        #expect(unhydratedDefaults.first { $0.id == "proj:act_doc_c" }?.badge == "1 artifact")
        #expect(unhydratedDefaults.first { $0.id == "proj:act_doc_b" }?.badge == nil)

        // 2. Query "doc" returns googleDoc artifacts for A, B, and C with .project(..., openArtifactsTab: true) destination.
        let docResults = QuickSwitcherEngine.search(
            query: "doc",
            actionItems: items,
            reportsById: reportsById,
            sessions: []
        )
        let docA = docResults.first { $0.id == "art:act_doc_a:googleDoc" }
        let docB = docResults.first { $0.id == "art:act_doc_b:googleDoc" }
        let docC = docResults.first { $0.id == "art:act_doc_c:googleDoc" }
        #expect(docA != nil)
        #expect(docB != nil)
        #expect(docC != nil)
        #expect(!docResults.contains { $0.id == "art:act_no_doc:googleDoc" })
        #expect(docA?.title == "Document — Northstar Strategy")
        #expect(docA?.iconName == "doc.text.fill")
        #expect(docA?.subtitle == "Ready in Artifacts")
        #expect(docA?.badge == nil)
        #expect(docA?.destination == .project(itemId: "act_doc_a", openArtifactsTab: true))
        #expect(docB?.destination == .project(itemId: "act_doc_b", openArtifactsTab: true))
        #expect(docC?.destination == .project(itemId: "act_doc_c", openArtifactsTab: true))

        // Recency tie-break among equal-score googleDoc artifacts orders A (12:00) -> B (11:00) -> C (10:00).
        let docAIdx = docResults.firstIndex { $0.id == "art:act_doc_a:googleDoc" }!
        let docBIdx = docResults.firstIndex { $0.id == "art:act_doc_b:googleDoc" }!
        let docCIdx = docResults.firstIndex { $0.id == "art:act_doc_c:googleDoc" }!
        #expect(docAIdx < docBIdx)
        #expect(docBIdx < docCIdx)

        // 3. Variant-scoped template keywords ("executive memo" / "exec memo" match A only; "lab report" matches B only).
        let execMemoResults = QuickSwitcherEngine.search(
            query: "executive memo",
            actionItems: items,
            reportsById: reportsById,
            sessions: []
        )
        #expect(execMemoResults.contains {
            $0.id == "art:act_doc_a:googleDoc"
                && $0.destination == .project(itemId: "act_doc_a", openArtifactsTab: true)
        })
        #expect(!execMemoResults.contains { $0.id == "art:act_doc_b:googleDoc" })
        #expect(!execMemoResults.contains { $0.id == "art:act_doc_c:googleDoc" })

        let execShortResults = QuickSwitcherEngine.search(
            query: "exec memo",
            actionItems: items,
            reportsById: reportsById,
            sessions: []
        )
        #expect(execShortResults.contains { $0.id == "art:act_doc_a:googleDoc" })
        #expect(!execShortResults.contains { $0.id == "art:act_doc_b:googleDoc" })

        let labResults = QuickSwitcherEngine.search(
            query: "lab report",
            actionItems: items,
            reportsById: reportsById,
            sessions: []
        )
        #expect(labResults.contains {
            $0.id == "art:act_doc_b:googleDoc"
                && $0.destination == .project(itemId: "act_doc_b", openArtifactsTab: true)
        })
        #expect(!labResults.contains { $0.id == "art:act_doc_a:googleDoc" })

        // Base keyword "docx" matches all three googleDoc artifacts.
        let docxResults = QuickSwitcherEngine.search(
            query: "docx",
            actionItems: items,
            reportsById: reportsById,
            sessions: []
        )
        #expect(docxResults.contains { $0.id == "art:act_doc_a:googleDoc" })
        #expect(docxResults.contains { $0.id == "art:act_doc_b:googleDoc" })
        #expect(docxResults.contains { $0.id == "art:act_doc_c:googleDoc" })
    }

    @Test("QuickSwitcherEngine clamps and steps selection indices safely across empty, negative, and dynamically shrunk results")
    func quickSwitcherSelectionClampingAndStepping() {
        // Empty / non-positive counts always clamp and step to 0.
        #expect(QuickSwitcherEngine.clampedIndex(0, count: 0) == 0)
        #expect(QuickSwitcherEngine.clampedIndex(7, count: 0) == 0)
        #expect(QuickSwitcherEngine.clampedIndex(-2, count: 0) == 0)
        #expect(QuickSwitcherEngine.clampedIndex(1, count: -3) == 0)
        #expect(QuickSwitcherEngine.steppedIndex(current: 0, delta: 1, count: 0) == 0)
        #expect(QuickSwitcherEngine.steppedIndex(current: 7, delta: -1, count: 0) == 0)
        #expect(QuickSwitcherEngine.steppedIndex(current: 2, delta: 1, count: -1) == 0)

        // Single-item list always stays at index 0.
        #expect(QuickSwitcherEngine.clampedIndex(5, count: 1) == 0)
        #expect(QuickSwitcherEngine.steppedIndex(current: 0, delta: 1, count: 1) == 0)
        #expect(QuickSwitcherEngine.steppedIndex(current: 0, delta: -1, count: 1) == 0)

        // Negative current clamps to 0 before stepping.
        #expect(QuickSwitcherEngine.clampedIndex(-5, count: 3) == 0)
        #expect(QuickSwitcherEngine.steppedIndex(current: -5, delta: 1, count: 3) == 1)
        #expect(QuickSwitcherEngine.steppedIndex(current: -5, delta: -1, count: 3) == 2)

        // Live sync shrinks items.count from 10 to 3 while selectedIndex == 7:
        // clampedIndex -> 2, Down wraps 2 -> 0 (not naive (7+1)%3 == 2),
        // Up moves 2 -> 1 (not naive (7-1+3)%3 == 0).
        #expect(QuickSwitcherEngine.clampedIndex(7, count: 3) == 2)
        #expect(QuickSwitcherEngine.steppedIndex(current: 7, delta: 1, count: 3) == 0)
        #expect(QuickSwitcherEngine.steppedIndex(current: 7, delta: -1, count: 3) == 1)

        // Normal wrapping in both directions and large negative deltas.
        #expect(QuickSwitcherEngine.steppedIndex(current: 0, delta: 1, count: 3) == 1)
        #expect(QuickSwitcherEngine.steppedIndex(current: 1, delta: 1, count: 3) == 2)
        #expect(QuickSwitcherEngine.steppedIndex(current: 2, delta: 1, count: 3) == 0)
        #expect(QuickSwitcherEngine.steppedIndex(current: 0, delta: -1, count: 3) == 2)
        #expect(QuickSwitcherEngine.steppedIndex(current: 2, delta: -1, count: 3) == 1)
        #expect(QuickSwitcherEngine.steppedIndex(current: 1, delta: -5, count: 3) == 2)
        #expect(QuickSwitcherEngine.steppedIndex(current: 7, delta: 0, count: 3) == 2)
    }

    @Test("QuickSwitcherPresentationPlan resolves root, Settings, and Project modal handoffs deterministically")
    func quickSwitcherPresentationPlanAndHandoffChaining() {
        // Active presenter resolution.
        #expect(QuickSwitcherPresenter.active(showingSettings: false, presentedProjectId: nil) == .root)
        #expect(QuickSwitcherPresenter.active(showingSettings: false, presentedProjectId: "   ") == .root)
        #expect(QuickSwitcherPresenter.active(showingSettings: true, presentedProjectId: nil) == .settings)
        #expect(QuickSwitcherPresenter.active(showingSettings: false, presentedProjectId: "act_1") == .project(itemId: "act_1"))

        let settingsDest = QuickSwitcherDestination.command(.openSettings)
        let project1Brief = QuickSwitcherDestination.project(itemId: "act_1", openArtifactsTab: false)
        let project1Artifacts = QuickSwitcherDestination.project(itemId: "act_1", openArtifactsTab: true)
        let project2Brief = QuickSwitcherDestination.project(itemId: "act_2", openArtifactsTab: false)
        let project2Artifacts = QuickSwitcherDestination.project(itemId: "act_2", openArtifactsTab: true)
        let focusDest = QuickSwitcherDestination.command(.toggleFocusTimer)
        let liveDest = QuickSwitcherDestination.command(.openLiveCompanion)
        let todayDest = QuickSwitcherDestination.command(.openToday)
        let sessionDest = QuickSwitcherDestination.session(sessionId: "sess_9")

        // 1. Root presenter: always defers destination launch until QuickSwitcher onDismiss fires
        // (never mutates sibling .sheet / .fullScreenCover synchronously); self-command is dismissOnly.
        #expect(QuickSwitcherPresentationPlan.resolve(destination: settingsDest, activePresenter: .root) == .deferUntilDismiss(settingsDest))
        #expect(QuickSwitcherPresentationPlan.resolve(destination: project1Brief, activePresenter: .root) == .deferUntilDismiss(project1Brief))
        #expect(QuickSwitcherPresentationPlan.resolve(destination: project1Artifacts, activePresenter: .root) == .deferUntilDismiss(project1Artifacts))
        #expect(QuickSwitcherPresentationPlan.resolve(destination: .syncNow, activePresenter: .root) == .deferUntilDismiss(.syncNow))
        #expect(QuickSwitcherPresentationPlan.resolve(destination: focusDest, activePresenter: .root) == .deferUntilDismiss(focusDest))
        #expect(QuickSwitcherPresentationPlan.resolve(destination: liveDest, activePresenter: .root) == .deferUntilDismiss(liveDest))
        #expect(QuickSwitcherPresentationPlan.resolve(destination: todayDest, activePresenter: .root) == .deferUntilDismiss(todayDest))
        #expect(QuickSwitcherPresentationPlan.resolve(destination: sessionDest, activePresenter: .root) == .deferUntilDismiss(sessionDest))
        #expect(QuickSwitcherPresentationPlan.resolve(destination: .command(.openQuickSwitcher), activePresenter: .root) == .dismissOnly)

        // 2. Settings presenter: Open Settings is a no-op; Sync/Focus stay in Settings;
        // projects, navigation, capture overlays, and sessions chain via dismissPresenterThenRun.
        #expect(QuickSwitcherPresentationPlan.resolve(destination: settingsDest, activePresenter: .settings) == .dismissOnly)
        #expect(QuickSwitcherPresentationPlan.resolve(destination: .command(.openQuickSwitcher), activePresenter: .settings) == .dismissOnly)
        #expect(QuickSwitcherPresentationPlan.resolve(destination: .syncNow, activePresenter: .settings) == .deferUntilDismiss(.syncNow))
        #expect(QuickSwitcherPresentationPlan.resolve(destination: focusDest, activePresenter: .settings) == .deferUntilDismiss(focusDest))
        #expect(QuickSwitcherPresentationPlan.resolve(destination: project1Brief, activePresenter: .settings) == .dismissPresenterThenRun(project1Brief))
        #expect(QuickSwitcherPresentationPlan.resolve(destination: project1Artifacts, activePresenter: .settings) == .dismissPresenterThenRun(project1Artifacts))
        #expect(QuickSwitcherPresentationPlan.resolve(destination: liveDest, activePresenter: .settings) == .dismissPresenterThenRun(liveDest))
        #expect(QuickSwitcherPresentationPlan.resolve(destination: todayDest, activePresenter: .settings) == .dismissPresenterThenRun(todayDest))
        #expect(QuickSwitcherPresentationPlan.resolve(destination: sessionDest, activePresenter: .settings) == .dismissPresenterThenRun(sessionDest))

        // 3. Project presenter: selecting the same project (default tab) is a no-op; selecting an
        // artifact tab on the same project or switching to a different project/Settings/tab/session
        // chains via dismissPresenterThenRun; Sync and Focus preserve the open Project.
        let activeProject = QuickSwitcherPresenter.project(itemId: "act_1")
        #expect(QuickSwitcherPresentationPlan.resolve(destination: project1Brief, activePresenter: activeProject) == .dismissOnly)
        #expect(QuickSwitcherPresentationPlan.resolve(destination: project1Artifacts, activePresenter: activeProject) == .dismissPresenterThenRun(project1Artifacts))
        #expect(QuickSwitcherPresentationPlan.resolve(destination: project2Brief, activePresenter: activeProject) == .dismissPresenterThenRun(project2Brief))
        #expect(QuickSwitcherPresentationPlan.resolve(destination: project2Artifacts, activePresenter: activeProject) == .dismissPresenterThenRun(project2Artifacts))
        #expect(QuickSwitcherPresentationPlan.resolve(destination: settingsDest, activePresenter: activeProject) == .dismissPresenterThenRun(settingsDest))
        #expect(QuickSwitcherPresentationPlan.resolve(destination: .syncNow, activePresenter: activeProject) == .deferUntilDismiss(.syncNow))
        #expect(QuickSwitcherPresentationPlan.resolve(destination: focusDest, activePresenter: activeProject) == .deferUntilDismiss(focusDest))
        #expect(QuickSwitcherPresentationPlan.resolve(destination: liveDest, activePresenter: activeProject) == .dismissPresenterThenRun(liveDest))
        #expect(QuickSwitcherPresentationPlan.resolve(destination: todayDest, activePresenter: activeProject) == .dismissPresenterThenRun(todayDest))
        #expect(QuickSwitcherPresentationPlan.resolve(destination: sessionDest, activePresenter: activeProject) == .dismissPresenterThenRun(sessionDest))
        #expect(QuickSwitcherPresentationPlan.resolve(destination: .command(.openQuickSwitcher), activePresenter: activeProject) == .dismissOnly)

        // 4. PendingModalTransition chaining: Esc leaves slot nil; cross-modal handoff consumes
        // exactly once per dismiss boundary; account-boundary cancel drops any queued follow-up.
        var quickSwitcherSlot = PendingModalTransition<QuickSwitcherPresentationPlan>()
        var settingsDismissSlot = PendingModalTransition<QuickSwitcherDestination>()

        // Esc cancel -> nothing scheduled.
        #expect(quickSwitcherSlot.consume() == nil)
        #expect(settingsDismissSlot.consume() == nil)

        // Settings -> Project handoff chain.
        let chainPlan = QuickSwitcherPresentationPlan.resolve(destination: project2Artifacts, activePresenter: .settings)
        quickSwitcherSlot.schedule(chainPlan)
        if case .dismissPresenterThenRun(let nextDest) = quickSwitcherSlot.consume() {
            settingsDismissSlot.schedule(nextDest)
        }
        #expect(quickSwitcherSlot.consume() == nil)
        #expect(settingsDismissSlot.consume() == project2Artifacts)
        #expect(settingsDismissSlot.consume() == nil)

        // Account boundary cancels queued root-modal follow-up before onDismiss fires.
        quickSwitcherSlot.schedule(.deferUntilDismiss(settingsDest))
        settingsDismissSlot.schedule(project1Brief)
        quickSwitcherSlot.cancel()
        settingsDismissSlot.cancel()
        #expect(quickSwitcherSlot.consume() == nil)
        #expect(settingsDismissSlot.consume() == nil)
    }

    @Test("Warm-sync conditional endpoints short-circuit 304 and cancelStudioJob posts cancellation payload")
    func warmSyncETagsAndCancelStudioJob() async throws {
        final class WarmSyncAndCancelStub: URLProtocol, @unchecked Sendable {
            private static let lock = NSLock()
            nonisolated(unsafe) static var cancelBodies: [String] = []

            static func reset() {
                lock.lock()
                defer { lock.unlock() }
                cancelBodies = []
            }

            override class func canInit(with request: URLRequest) -> Bool { true }
            override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

            override func startLoading() {
                let url = request.url!
                let path = url.path
                let inm = request.value(forHTTPHeaderField: "If-None-Match")

                if request.httpMethod == "POST", path == "/api/research/reports/wp_c1/cancel" {
                    var bodyData = request.httpBody ?? Data()
                    if bodyData.isEmpty, let stream = request.httpBodyStream {
                        stream.open()
                        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
                        defer { buffer.deallocate(); stream.close() }
                        while stream.hasBytesAvailable {
                            let read = stream.read(buffer, maxLength: 4096)
                            if read > 0 { bodyData.append(buffer, count: read) } else { break }
                        }
                    }
                    Self.lock.lock()
                    Self.cancelBodies.append(String(data: bodyData, encoding: .utf8) ?? "")
                    Self.lock.unlock()

                    let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
                    client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                    client?.urlProtocol(self, didLoad: Data(#"{"ok":true,"cancelled":true,"report":null}"#.utf8))
                    client?.urlProtocolDidFinishLoading(self)
                    return
                }

                let etagMap: [String: (etag: String, body: String)] = [
                    "/api/research/reports": (#"W/"rep-1""#, #"{"reports":[]}"#),
                    "/api/sessions": (#"W/"ses-1""#, #"{"sessions":[]}"#),
                    "/api/preferences": (#"W/"prf-1""#, #"{"userId":"u1"}"#),
                ]
                guard let entry = etagMap[path] else {
                    let resp = HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!
                    client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                    client?.urlProtocolDidFinishLoading(self)
                    return
                }
                if inm == entry.etag {
                    let resp = HTTPURLResponse(url: url, statusCode: 304, httpVersion: nil, headerFields: ["ETag": entry.etag])!
                    client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                    client?.urlProtocolDidFinishLoading(self)
                    return
                }
                let resp = HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: ["Content-Type": "application/json", "ETag": entry.etag]
                )!
                client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: Data(entry.body.utf8))
                client?.urlProtocolDidFinishLoading(self)
            }

            override func stopLoading() {}
        }

        WarmSyncAndCancelStub.reset()
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [WarmSyncAndCancelStub.self]
        let client = MeekerAPIClient(
            settings: CloudSettings(serverURL: "https://meeker.example.run.app", firebaseIdToken: "tok", sandboxMode: false),
            session: URLSession(configuration: cfg)
        )

        let r1 = try await client.fetchWhitePaperReportsConditional(limit: 50, ifNoneMatch: nil)
        #expect(r1.notModified == false)
        #expect(r1.etag == #"W/"rep-1""#)
        let r2 = try await client.fetchWhitePaperReportsConditional(limit: 50, ifNoneMatch: r1.etag)
        #expect(r2.notModified == true)
        #expect(r2.reports == nil)

        let s1 = try await client.fetchSessionsConditional(limit: 100, ifNoneMatch: nil)
        #expect(s1.etag == #"W/"ses-1""#)
        let s2 = try await client.fetchSessionsConditional(limit: 100, ifNoneMatch: s1.etag)
        #expect(s2.notModified == true)

        let p1 = try await client.fetchPreferencesConditional(ifNoneMatch: nil)
        #expect(p1.etag == #"W/"prf-1""#)
        let p2 = try await client.fetchPreferencesConditional(ifNoneMatch: p1.etag)
        #expect(p2.notModified == true)

        let cancelRes = try await client.cancelStudioJob(reportId: "wp_c1", kind: "video", actionItemId: "act_1")
        #expect(cancelRes.ok == true)
        #expect(cancelRes.cancelled == true)
        #expect(WarmSyncAndCancelStub.cancelBodies.first?.contains("\"video\"") == true)
    }
}
