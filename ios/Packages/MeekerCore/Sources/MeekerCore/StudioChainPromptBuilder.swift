import Foundation

/// Pure, deterministic prompt builders for one-tap Cross-Studio Chaining
/// (e.g., Decision Matrix → Executive Memo / Pitch Deck, Practice Exam → Knowledge Map / Remediation).
public enum StudioChainPromptBuilder: Sendable {
    public struct RankedDecisionOption: Sendable, Equatable {
        public let name: String
        public let score: Double
        public let disqualified: Bool
        public let disqualifiedBy: [String]

        public init(
            name: String,
            score: Double,
            disqualified: Bool,
            disqualifiedBy: [String] = []
        ) {
            self.name = name
            self.score = score
            self.disqualified = disqualified
            self.disqualifiedBy = disqualifiedBy
        }
    }

    /// Builds rich executive instructions for Document Studio (`templateKind: .executiveMemo`)
    /// from the user's LIVE weighted Decision Matrix ranking, criteria weights, and dealbreakers.
    public static func decisionMatrixToMemoInstructions(
        spec: DecisionMatrixSpec,
        rankedOptions: [RankedDecisionOption],
        weightsByCriterion: [String: Double],
        activeDealbreakers: Set<String>
    ) -> String {
        let context = formatDecisionContext(
            spec: spec,
            rankedOptions: rankedOptions,
            weightsByCriterion: weightsByCriterion,
            activeDealbreakers: activeDealbreakers
        )
        return """
        Write an Executive Decision Memo recommending the top-ranked option from this weighted decision analysis.
        Lead with the clear recommendation, score margin, trade-off rationale across the highest-weighted criteria, any disqualified options or dealbreakers, key unknowns to verify before signing off, and an actionable implementation checklist.

        \(context)
        """.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Builds executive presentation instructions for Slides Studio (`deckMode: .strategy`)
    /// from the user's LIVE weighted Decision Matrix ranking.
    public static func decisionMatrixToSlidesInstructions(
        spec: DecisionMatrixSpec,
        rankedOptions: [RankedDecisionOption],
        weightsByCriterion: [String: Double],
        activeDealbreakers: Set<String>
    ) -> String {
        let context = formatDecisionContext(
            spec: spec,
            rankedOptions: rankedOptions,
            weightsByCriterion: weightsByCriterion,
            activeDealbreakers: activeDealbreakers
        )
        return """
        Build an executive strategy pitch deck presenting this decision recommendation.
        Include: (1) decision framing and clear winning recommendation up front, (2) weighted criteria breakdown and option comparison visual, (3) why the winner beats the runner-up and key trade-offs, (4) dealbreakers, risks & unknowns to mitigate, and (5) concrete next steps.

        \(context)
        """.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Returns a deduplicated list of missed / weak topics from a graded Practice Exam attempt,
    /// falling back to the topics of incorrectly answered questions if `result.weakTopics` is empty.
    public static func practiceExamMissedTopics(result: PracticeExamAttemptResult) -> [String] {
        var seen = Set<String>()
        var ordered: [String] = []

        func appendUnique(_ raw: String) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            let key = trimmed.lowercased()
            if seen.insert(key).inserted {
                ordered.append(trimmed)
            }
        }

        for topic in result.weakTopics {
            appendUnique(topic)
        }
        for grade in result.questionGrades where !grade.correct {
            appendUnique(grade.topic)
        }
        for row in result.topicBreakdown where row.percent < 75 {
            appendUnique(row.topic)
        }
        return ordered
    }

    /// Builds targeted Knowledge Map instructions emphasizing the student's missed exam topics and error patterns.
    public static func practiceExamKnowledgeMapInstructions(
        examTitle: String,
        result: PracticeExamAttemptResult,
        missedTopics: [String]
    ) -> String {
        let topicsLine = missedTopics.isEmpty
            ? "the core concepts tested in \(examTitle)"
            : missedTopics.prefix(8).joined(separator: ", ")

        let missedQuestions = result.questionGrades
            .filter { !$0.correct }
            .prefix(6)
            .map { "Q\($0.number) (\($0.topic)): \($0.feedback.prefix(140))" }

        let topErrors = result.errorBreakdown
            .filter { $0.value > 0 }
            .sorted { $0.value > $1.value }
            .prefix(3)
            .map { "\($0.key.replacingOccurrences(of: "_", with: " ")): \($0.value)" }

        var parts: [String] = [
            "Build a diagnostic prerequisite & concept mastery Knowledge Map focused on weak spots from \"\(examTitle)\" (score: \(result.scorePercent)%).",
            "Highlight and prioritize these weak concepts and their prerequisites: \(topicsLine).",
        ]
        if !topErrors.isEmpty {
            parts.append("Recurring error patterns to call out: \(topErrors.joined(separator: "; ")).")
        }
        if !missedQuestions.isEmpty {
            parts.append("Missed question diagnostics:\n" + missedQuestions.map { "- \($0)" }.joined(separator: "\n"))
        }
        return parts.joined(separator: "\n\n")
    }

    /// Builds targeted Practice Exam instructions when drilling a specific Knowledge Map concept node.
    public static func knowledgeMapNodeToExamInstructions(
        nodeLabel: String,
        summary: String,
        masteryStatus: String
    ) -> String {
        let cleanLabel = nodeLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanSummary = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanStatus = masteryStatus.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        let difficultyNote: String
        switch cleanStatus {
        case "stuck":
            difficultyNote = "Start with foundational diagnostic questions to uncover prerequisite gaps before escalating to exam-level application."
        case "revisit":
            difficultyNote = "Focus on common misconceptions, subtle edge cases, and multi-step problems to solidify retention."
        case "mastered":
            difficultyNote = "Use challenging synthesis, transfer, and edge-case questions to stress-test mastery."
        default:
            difficultyNote = "Progress from conceptual checks to applied problem-solving questions."
        }

        var parts = [
            "Generate a focused concept quiz testing \"\(cleanLabel)\" and its immediate prerequisites.",
            difficultyNote,
        ]
        if !cleanSummary.isEmpty {
            parts.append("Concept scope: \(cleanSummary)")
        }
        return parts.joined(separator: "\n\n")
    }

    // MARK: - Private Formatting

    private static func formatDecisionContext(
        spec: DecisionMatrixSpec,
        rankedOptions: [RankedDecisionOption],
        weightsByCriterion: [String: Double],
        activeDealbreakers: Set<String>
    ) -> String {
        let totalWeight = max(1.0, spec.criteria.reduce(0.0) { $0 + (weightsByCriterion[$1.id] ?? $1.weight) })
        let rankedLines = rankedOptions.enumerated().map { idx, entry -> String in
            let scoreText = String(format: "%.1f/100", entry.score)
            if entry.disqualified {
                let reasons = entry.disqualifiedBy.isEmpty ? "dealbreaker" : entry.disqualifiedBy.joined(separator: ", ")
                return "\(idx + 1). \(entry.name) — DISQUALIFIED (\(reasons); raw \(scoreText))"
            }
            return "\(idx + 1). \(entry.name) — \(scoreText)"
        }

        let sortedCriteria = spec.criteria.sorted { lhs, rhs in
            (weightsByCriterion[lhs.id] ?? lhs.weight) > (weightsByCriterion[rhs.id] ?? rhs.weight)
        }
        let criteriaLines = sortedCriteria.prefix(8).map { crit -> String in
            let pct = Int(((weightsByCriterion[crit.id] ?? crit.weight) / totalWeight * 100).rounded())
            let dbTag = activeDealbreakers.contains(crit.id) ? " [DEALBREAKER]" : ""
            return "- \(crit.name): \(pct)% weight\(dbTag)"
        }

        var sections: [String] = [
            "Decision Question: \(spec.decisionQuestion)",
        ]
        if !spec.executiveSummary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            sections.append("Summary: \(spec.executiveSummary)")
        }
        if !rankedLines.isEmpty {
            sections.append("Live Weighted Ranking:\n" + rankedLines.joined(separator: "\n"))
        }
        if !criteriaLines.isEmpty {
            sections.append("Criteria Weights:\n" + criteriaLines.joined(separator: "\n"))
        }
        if !spec.unknowns.isEmpty {
            sections.append("Key Unknowns:\n" + spec.unknowns.prefix(6).map { "- \($0)" }.joined(separator: "\n"))
        }
        if !spec.recommendedActions.isEmpty {
            sections.append("Recommended Next Steps:\n" + spec.recommendedActions.prefix(6).map { "- \($0)" }.joined(separator: "\n"))
        }
        return sections.joined(separator: "\n\n")
    }
}
