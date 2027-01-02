import Foundation

/// Pure, deterministic prompt builders for one-tap Cross-Studio Chaining
/// (e.g., Decision Matrix → Executive Memo / Pitch Deck, Practice Exam → Knowledge Map / Remediation).
public enum StudioChainPromptBuilder: Sendable {
    /// Shared UTF-16 cap matching cloud Zod schemas (`z.string().max(1200)`) and `.slice(0, 1200)` caps.
    public static let maxInstructionsUTF16Length = 1_200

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
        let preamble = """
        Write an Executive Decision Memo recommending the top-ranked option from this weighted decision analysis.
        Lead with the clear recommendation, score margin, trade-off rationale across the highest-weighted criteria, any disqualified options or dealbreakers, key unknowns to verify before signing off, and an actionable implementation checklist.
        """
        let context = formatDecisionContext(
            spec: spec,
            rankedOptions: rankedOptions,
            weightsByCriterion: weightsByCriterion,
            activeDealbreakers: activeDealbreakers,
            budget: max(0, maxInstructionsUTF16Length - preamble.utf16.count - 2)
        )
        return clampUTF16("\(preamble)\n\n\(context)".trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Builds executive presentation instructions for Slides Studio (`deckMode: .strategy`)
    /// from the user's LIVE weighted Decision Matrix ranking.
    public static func decisionMatrixToSlidesInstructions(
        spec: DecisionMatrixSpec,
        rankedOptions: [RankedDecisionOption],
        weightsByCriterion: [String: Double],
        activeDealbreakers: Set<String>
    ) -> String {
        let preamble = """
        Build an executive strategy pitch deck presenting this decision recommendation.
        Include: (1) decision framing and clear winning recommendation up front, (2) weighted criteria breakdown and option comparison visual, (3) why the winner beats the runner-up and key trade-offs, (4) dealbreakers, risks & unknowns to mitigate, and (5) concrete next steps.
        """
        let context = formatDecisionContext(
            spec: spec,
            rankedOptions: rankedOptions,
            weightsByCriterion: weightsByCriterion,
            activeDealbreakers: activeDealbreakers,
            budget: max(0, maxInstructionsUTF16Length - preamble.utf16.count - 2)
        )
        return clampUTF16("\(preamble)\n\n\(context)".trimmingCharacters(in: .whitespacesAndNewlines))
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

        let missedGrades = Array(result.questionGrades.filter { !$0.correct }.prefix(6))
        let missedQuestions = missedGrades
            .map { "Q\($0.number) (\($0.topic)): \($0.feedback.prefix(140))" }

        let sortedErrors = result.errorBreakdown
            .filter { $0.value > 0 }
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .prefix(3)
        let topErrors = sortedErrors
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
        let full = parts.joined(separator: "\n\n")
        if full.utf16.count <= maxInstructionsUTF16Length { return full }

        let title = truncateUTF16(clean(examTitle), maxUTF16: 120)
        let header = "Build a diagnostic prerequisite & concept mastery Knowledge Map focused on weak spots from \"\(title)\" (score: \(result.scorePercent)%)."
        let errPrefix = "Recurring error patterns to call out: "
        let errItems: [Slot] = sortedErrors.map { ("", clean($0.key.replacingOccurrences(of: "_", with: " ")), ": \($0.value)") }
        let errPart = fitPrefix(errItems, sep: "; ", minBody: 8, budget: 220 - errPrefix.utf16.count - 1).map { "\(errPrefix)\($0)." }

        let topPrefix = "Highlight and prioritize these weak concepts and their prerequisites: "
        let topBudget = max(120, maxInstructionsUTF16Length - header.utf16.count - 2 - (errPart.map { 2 + $0.utf16.count } ?? 0) - (missedGrades.isEmpty ? 0 : 180))
        let topContent = max(0, topBudget - topPrefix.utf16.count - 1)
        let cleanTopics = missedTopics.prefix(8).map(clean).filter { !$0.isEmpty }
        let topBody = cleanTopics.isEmpty
            ? "the core concepts tested in " + truncateUTF16(title, maxUTF16: max(0, topContent - 28))
            : (fitPrefix(cleanTopics.map { ("", $0, "") }, sep: ", ", minBody: 20, budget: topContent) ?? truncateUTF16(cleanTopics[0], maxUTF16: topContent))

        var compact = [header, "\(topPrefix)\(topBody)."]
        if let errPart { compact.append(errPart) }
        let diagHeader = "Missed question diagnostics:"
        let diagBudget = maxInstructionsUTF16Length - compact.joined(separator: "\n\n").utf16.count - 2 - diagHeader.utf16.count - 1
        let diagItems: [Slot] = missedGrades.map { g in
            let fb = clean(String(g.feedback.prefix(140)).replacingOccurrences(of: "\r\n", with: " ").replacingOccurrences(of: "\n", with: " "))
            return ("- Q\(g.number) (\(truncateUTF16(clean(g.topic), maxUTF16: 44))): ", fb, "")
        }
        if let lines = fitPrefix(diagItems, sep: "\n", minBody: 24, budget: diagBudget) { compact.append("\(diagHeader)\n\(lines)") }
        return clampUTF16(compact.joined(separator: "\n\n"))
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
        let full = parts.joined(separator: "\n\n")
        if full.utf16.count <= maxInstructionsUTF16Length { return full }

        let prefix = "Generate a focused concept quiz testing \"", suffix = "\" and its immediate prerequisites."
        let maxLabel = max(0, maxInstructionsUTF16Length - prefix.utf16.count - suffix.utf16.count - 2 - difficultyNote.utf16.count)
        let header = "\(prefix)\(truncateUTF16(cleanLabel, maxUTF16: cleanSummary.isEmpty ? maxLabel : min(160, maxLabel)))\(suffix)"
        var compact = [header, difficultyNote]
        if !cleanSummary.isEmpty {
            let scopePrefix = "Concept scope: "
            let budget = maxInstructionsUTF16Length - header.utf16.count - 2 - difficultyNote.utf16.count - 2 - scopePrefix.utf16.count
            let bounded = truncateUTF16(cleanSummary, maxUTF16: budget)
            if !bounded.isEmpty { compact.append("\(scopePrefix)\(bounded)") }
        }
        return clampUTF16(compact.joined(separator: "\n\n"))
    }

    // MARK: - Grapheme-Safe UTF-16 Budgeting

    /// Truncates `text` to at most `maxUTF16` UTF-16 code units on extended grapheme cluster boundaries.
    static func truncateUTF16(_ text: String, maxUTF16: Int, ellipsis: String = "…") -> String {
        guard maxUTF16 > 0 else { return "" }
        if text.utf16.count <= maxUTF16 { return text }

        let useEllipsis = !ellipsis.isEmpty && maxUTF16 > ellipsis.utf16.count
        let limit = useEllipsis ? maxUTF16 - ellipsis.utf16.count : maxUTF16
        var idx = text.startIndex, used = 0
        while idx < text.endIndex {
            let next = text.index(after: idx)
            let units = text[idx..<next].utf16.count
            if used + units > limit { break }
            used += units; idx = next
        }
        guard idx > text.startIndex else { return "" }

        var slice = text[..<idx]
        if useEllipsis, idx < text.endIndex, !text[idx].isWhitespace,
           let last = slice.last, !last.isWhitespace, let space = slice.lastIndex(where: \.isWhitespace) {
            var snapped = slice[..<space]
            while let ch = snapped.last, ch.isWhitespace || ch.isNewline { snapped = snapped.dropLast() }
            if !snapped.isEmpty, snapped.utf16.count * 10 >= limit * 6 { slice = snapped }
        }
        while let ch = slice.last, ch.isWhitespace || ch.isNewline { slice = slice.dropLast() }
        return slice.isEmpty ? "" : (useEllipsis ? String(slice) + ellipsis : String(slice))
    }

    private typealias Slot = (prefix: String, body: String, suffix: String)

    private static func clean(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }

    private static func clampUTF16(_ text: String) -> String {
        text.utf16.count <= maxInstructionsUTF16Length ? text : truncateUTF16(text, maxUTF16: maxInstructionsUTF16Length)
    }

    private static func fitSlots(_ items: [Slot], sep: String, minBody: Int, budget: Int) -> String? {
        guard !items.isEmpty, budget > 0 else { return nil }
        let fixed = max(0, items.count - 1) * sep.utf16.count + items.reduce(0) { $0 + $1.prefix.utf16.count + $1.suffix.utf16.count }
        let avail = budget - fixed, desired = items.map { $0.body.utf16.count }
        guard avail >= desired.reduce(0, { $0 + min(minBody, $1) }) else { return nil }

        let total = desired.reduce(0, +)
        var caps = total <= avail ? desired : Array(repeating: 0, count: desired.count)
        var rem = total <= avail ? 0 : avail
        while rem > 0 {
            let needy = desired.indices.filter { caps[$0] < desired[$0] }
            guard !needy.isEmpty else { break }
            let share = rem / needy.count
            if share == 0 { for i in needy.prefix(rem) { caps[i] += 1 }; break }
            for i in needy { let add = min(share, desired[i] - caps[i]); caps[i] += add; rem -= add }
        }
        return items.enumerated().map { "\($1.prefix)\(truncateUTF16($1.body, maxUTF16: caps[$0]))\($1.suffix)" }.joined(separator: sep)
    }

    private static func fitPrefix(_ items: [Slot], sep: String, minBody: Int, budget: Int) -> String? {
        for count in stride(from: items.count, through: 1, by: -1) {
            if let fitted = fitSlots(Array(items.prefix(count)), sep: sep, minBody: minBody, budget: budget) { return fitted }
        }
        return nil
    }

    // MARK: - Private Formatting

    private static func formatDecisionContext(
        spec: DecisionMatrixSpec,
        rankedOptions: [RankedDecisionOption],
        weightsByCriterion: [String: Double],
        activeDealbreakers: Set<String>,
        budget: Int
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
        let critSlots: [(slot: Slot, isDB: Bool)] = sortedCriteria.prefix(8).map { crit in
            let pct = Int(((weightsByCriterion[crit.id] ?? crit.weight) / totalWeight * 100).rounded())
            let isDB = activeDealbreakers.contains(crit.id)
            return (("- ", crit.name, ": \(pct)% weight\(isDB ? " [DEALBREAKER]" : "")"), isDB)
        }
        let criteriaLines = critSlots.map { "\($0.slot.prefix)\($0.slot.body)\($0.slot.suffix)" }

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
        let fullContext = sections.joined(separator: "\n\n")
        if fullContext.utf16.count <= budget { return fullContext }

        var compact: [String] = [], rem = budget
        let qCap = (rankedOptions.isEmpty && critSlots.isEmpty) ? max(0, rem - 19) : min(260, max(0, rem - 19))
        let qSection = "Decision Question: \(truncateUTF16(clean(spec.decisionQuestion), maxUTF16: qCap))"
        guard qSection.utf16.count <= rem else { return truncateUTF16(qSection, maxUTF16: rem) }
        compact.append(qSection); rem -= qSection.utf16.count

        let fullRank = rankedLines.isEmpty ? nil : "Live Weighted Ranking:\n" + rankedLines.joined(separator: "\n")
        let fullCrit = criteriaLines.isEmpty ? nil : "Criteria Weights:\n" + criteriaLines.joined(separator: "\n")
        let pool = max(0, rem - (fullRank == nil ? 0 : 2) - (fullCrit == nil ? 0 : 2))
        let rankBudget = min(fullRank?.utf16.count ?? 0, max(pool - (fullCrit?.utf16.count ?? 0), Int((Double(pool) * 0.56).rounded(.down))))
        if let rank = fullRank.flatMap({ $0.utf16.count <= rankBudget ? $0 : nil }) ?? compactRanking(rankedOptions, budget: rankBudget) {
            compact.append(rank); rem -= 2 + rank.utf16.count
        }
        let critBudget = max(0, rem - 2)
        let cleanCrit = critSlots.map { (slot: ($0.slot.prefix, clean($0.slot.body), $0.slot.suffix), isDB: $0.isDB) }
        if let crit = fullCrit.flatMap({ $0.utf16.count <= critBudget ? $0 : nil }) ?? compactCriteria(cleanCrit, budget: critBudget) {
            compact.append(crit); rem -= 2 + crit.utf16.count
        }

        let summary = clean(spec.executiveSummary)
        let unknowns = spec.unknowns.prefix(6).map(clean).filter { !$0.isEmpty }
        let actions = spec.recommendedActions.prefix(6).map(clean).filter { !$0.isEmpty }
        if !summary.isEmpty, rem - 2 >= 29 {
            let maxSec = rem - 2
            let allowance = (summary.utf16.count + 9 <= maxSec) ? maxSec : (((!unknowns.isEmpty || !actions.isEmpty) && rem >= 200) ? Int((Double(maxSec) * 0.6).rounded(.down)) : maxSec)
            let trimmed = truncateUTF16(summary, maxUTF16: max(0, allowance - 9))
            if trimmed.utf16.count >= 16 { compact.append("Summary: \(trimmed)"); rem -= 11 + trimmed.utf16.count }
        }
        for (header, items) in [("Key Unknowns:", unknowns), ("Recommended Next Steps:", actions)] {
            if let sec = compactBullets(header: header, items: items, budget: rem - 2) { compact.append(sec); rem -= 2 + sec.utf16.count }
        }
        return compact.joined(separator: "\n\n")
    }

    private static func compactRanking(_ options: [RankedDecisionOption], budget: Int) -> String? {
        let header = "Live Weighted Ranking:", lineBudget = budget - header.utf16.count - 1
        guard !options.isEmpty, lineBudget > 0 else { return nil }

        func makeSlots(withReasons: Bool) -> [Slot] {
            options.enumerated().map { i, opt in
                let score = String(format: "%.1f/100", opt.score), name = clean(opt.name)
                guard opt.disqualified else { return ("\(i + 1). ", name, " — \(score)") }
                let joined = opt.disqualifiedBy.map(clean).filter { !$0.isEmpty }.joined(separator: ", ")
                let reason = withReasons ? truncateUTF16(joined.isEmpty ? "dealbreaker" : joined, maxUTF16: 28) : ""
                return ("\(i + 1). ", name, reason.isEmpty ? " — DISQUALIFIED (raw \(score))" : " — DISQUALIFIED (\(reason); raw \(score))")
            }
        }
        let base = makeSlots(withReasons: false)
        if let lines = (options.contains(where: \.disqualified) ? fitSlots(makeSlots(withReasons: true), sep: "\n", minBody: 16, budget: lineBudget) : nil)
            ?? fitSlots(base, sep: "\n", minBody: 10, budget: lineBudget) {
            return "\(header)\n\(lines)"
        }
        var order: [Int] = [], seen = Set<Int>()
        for i in [0, 1] + options.indices.filter({ options[$0].disqualified }) + Array(options.indices) where i < options.count && seen.insert(i).inserted { order.append(i) }
        for count in stride(from: order.count - 1, through: 1, by: -1) {
            if let lines = fitSlots(order.prefix(count).sorted().map { base[$0] }, sep: "\n", minBody: 10, budget: lineBudget) { return "\(header)\n\(lines)" }
        }
        let line = fitSlots([base[0]], sep: "\n", minBody: 0, budget: lineBudget) ?? truncateUTF16("\(base[0].prefix)\(base[0].body)\(base[0].suffix)", maxUTF16: lineBudget)
        return line.isEmpty ? nil : "\(header)\n\(line)"
    }

    private static func compactCriteria(_ entries: [(slot: Slot, isDB: Bool)], budget: Int) -> String? {
        let header = "Criteria Weights:", lineBudget = budget - header.utf16.count - 1
        guard !entries.isEmpty, lineBudget > 0 else { return nil }

        let fullLines = entries.map { "\($0.slot.prefix)\($0.slot.body)\($0.slot.suffix)" }
        let essential = [0] + entries.indices.filter { $0 != 0 && entries[$0].isDB }
        let essentialCost = essential.reduce(0) { $0 + fullLines[$1].utf16.count } + max(0, essential.count - 1)
        if essentialCost <= lineBudget {
            var selected = essential, used = essentialCost
            for i in entries.indices where !essential.contains(i) {
                guard used + 1 + fullLines[i].utf16.count <= lineBudget else { break }
                selected.append(i); used += 1 + fullLines[i].utf16.count
            }
            return "\(header)\n" + selected.sorted().map { fullLines[$0] }.joined(separator: "\n")
        }
        for count in stride(from: essential.count, through: 1, by: -1) {
            if let lines = fitSlots(essential.prefix(count).sorted().map { entries[$0].slot }, sep: "\n", minBody: 10, budget: lineBudget) { return "\(header)\n\(lines)" }
        }
        let f = entries[0].slot
        let line = fitSlots([f], sep: "\n", minBody: 0, budget: lineBudget) ?? truncateUTF16("\(f.prefix)\(f.body)\(f.suffix)", maxUTF16: lineBudget)
        return line.isEmpty ? nil : "\(header)\n\(line)"
    }

    private static func compactBullets(header: String, items: [String], budget: Int) -> String? {
        guard !items.isEmpty, budget >= header.utf16.count + 19 else { return nil }
        var lines: [String] = [], used = header.utf16.count
        for item in items {
            let bullet = "- \(item)"
            if used + 1 + bullet.utf16.count <= budget {
                lines.append(bullet); used += 1 + bullet.utf16.count
            } else {
                let avail = budget - used - 3
                if avail >= (lines.isEmpty ? 16 : 24) {
                    let trimmed = truncateUTF16(item, maxUTF16: avail)
                    if trimmed.utf16.count >= 12 { lines.append("- \(trimmed)") }
                }
                break
            }
        }
        return lines.isEmpty ? nil : "\(header)\n" + lines.joined(separator: "\n")
    }
}
