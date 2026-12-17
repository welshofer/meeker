import Foundation

/// Verbatim excerpts from an existing project brief. No generated facts or stored grades.
public struct ProjectStudyCard: Hashable, Sendable {
    public enum Source: String, Sendable {
        case summary = "Summary"
        case finding = "Finding"
        case metric = "Key figure"
    }

    public let source: Source
    public let prompt: String
    public let answer: String

    public static func deck(
        title: String,
        summary: String,
        findings: [(heading: String?, detail: String)],
        metrics: [WhitePaperMetric]
    ) -> [Self] {
        var cards: [Self] = []
        var prompts = Set<String>()
        var answers = Set<String>()

        // Skip oversized excerpts instead of losing qualifications by truncating a fact.
        func clean(_ raw: String?, limit: Int) -> String? {
            guard let raw, raw.utf8.prefix(4097).count <= 4096 else { return nil }
            let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return !text.isEmpty && text.count <= limit ? text : nil
        }

        func append(_ source: Source, prompt: String?, answer: String) {
            let answerKey = answer.lowercased()
            let question: String
            if let prompt, !prompt.lowercased().contains(answerKey), !prompts.contains(prompt.lowercased()) {
                question = prompt
            } else {
                guard source != .metric else { return }
                let words = answer.split(whereSeparator: \.isWhitespace)
                guard words.count >= 4 else { return }
                let lead = words.prefix(min(6, words.count / 2)).joined(separator: " ")
                question = "Finish this thought\n“\(lead) …”"
            }
            guard !prompts.contains(question.lowercased()) else { return }
            if source != .metric && !answers.insert(answerKey).inserted { return }
            prompts.insert(question.lowercased())
            cards.append(Self(source: source, prompt: question, answer: answer))
        }

        if let text = clean(summary, limit: 600) {
            let cue = clean(title, limit: 100).map { "What’s the main point of “\($0)”?" }
            append(.summary, prompt: cue ?? "What’s the main point of this project?", answer: text)
        }
        for finding in findings.prefix(6) {
            guard let text = clean(finding.detail, limit: 600) else { continue }
            let cue = clean(finding.heading, limit: 100).map { "What did you learn about “\($0)”?" }
            append(.finding, prompt: cue, answer: text)
        }
        for metric in metrics.prefix(5) {
            guard let label = clean(metric.label, limit: 100),
                  let value = clean(metric.value, limit: 120),
                  !label.lowercased().contains(value.lowercased()) else { continue }
            var answer = value
            if let note = metric.note, !note.isEmpty {
                guard let context = clean(note, limit: 400) else { continue }
                answer += "\n\(context)"
            }
            append(.metric, prompt: "What figure does the brief give for “\(label)”?", answer: answer)
        }
        return cards
    }
}

/// A round owns its original cards even if the project is refreshed in the background.
public struct ProjectStudySession: Sendable, Identifiable {
    public let id = UUID()
    private let original: [ProjectStudyCard]
    private var round: [ProjectStudyCard]
    private var missed: [ProjectStudyCard] = []
    public private(set) var graded = 0
    public private(set) var revealed = false
    public var count: Int { round.count }
    public var retryCount: Int { missed.count }
    public var current: ProjectStudyCard? { graded < count ? round[graded] : nil }

    public init?(cards: [ProjectStudyCard]) {
        guard !cards.isEmpty else { return nil }
        original = cards
        round = cards
    }

    public mutating func reveal() {
        guard current != nil else { return }
        revealed = true
    }

    public mutating func grade(remembered: Bool) {
        guard revealed, let current else { return }
        if !remembered { missed.append(current) }
        graded += 1
        revealed = false
    }

    public mutating func retryMissed() {
        guard current == nil, !missed.isEmpty else { return }
        round = missed
        reset()
    }

    public mutating func restart() {
        round = original
        reset()
    }

    private mutating func reset() {
        missed = []
        graded = 0
        revealed = false
    }
}
