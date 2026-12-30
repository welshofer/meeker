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

/// Client-side SM-2 spaced-repetition scheduler matching Meeker Cloud's Study Deck Studio formula
/// (`computeSm2Schedule` / `formatSm2IntervalLabel`), used for instant rating-button interval previews
/// and optimistic card progress updates while the server review POST commits.
public enum StudyDeckScheduler: Sendable {
    private static let maxIntervalDays: Double = 180
    private static let daySeconds: TimeInterval = 24 * 60 * 60
    private static let tenMinutesSeconds: TimeInterval = 10 * 60

    @inline(__always)
    private static func roundHalfUp(_ value: Double) -> Double {
        floor(value + 0.5)
    }

    @inline(__always)
    private static func round2(_ value: Double) -> Double {
        roundHalfUp(value * 100.0) / 100.0
    }

    /// Computes the next SM-2 `StudyCardProgress` state for a given review rating.
    public static func nextProgress(
        from prev: StudyCardProgress,
        rating: StudyCardRating,
        now: Date = Date()
    ) -> StudyCardProgress {
        let prevEf = prev.easeFactor.isFinite ? min(3.0, max(1.3, prev.easeFactor)) : 2.5
        let prevReps = max(0, prev.repetitions)
        let prevLapses = max(0, prev.lapses)
        let prevInterval = prev.intervalDays.isFinite ? max(0, prev.intervalDays) : 0

        let easeFactor: Double
        var intervalDays: Double
        let repetitions: Int
        let lapses: Int
        let dueDate: Date

        switch rating {
        case .again:
            repetitions = 0
            lapses = prevLapses + 1
            intervalDays = 0
            easeFactor = round2(max(1.3, prevEf - 0.2))
            dueDate = now.addingTimeInterval(tenMinutesSeconds)

        case .hard:
            if prevReps == 0 {
                intervalDays = 0.5
            } else {
                intervalDays = max(1, roundHalfUp(prevInterval * 1.2))
            }
            repetitions = prevReps + 1
            lapses = prevLapses
            easeFactor = round2(max(1.3, prevEf - 0.15))
            intervalDays = min(maxIntervalDays, intervalDays)
            dueDate = now.addingTimeInterval(roundHalfUp(intervalDays * daySeconds))

        case .good:
            if prevReps == 0 {
                intervalDays = 1
            } else if prevReps == 1 {
                intervalDays = 3
            } else {
                intervalDays = max(1, roundHalfUp(max(1, prevInterval) * prevEf))
            }
            repetitions = prevReps + 1
            lapses = prevLapses
            easeFactor = round2(prevEf)
            intervalDays = min(maxIntervalDays, intervalDays)
            dueDate = now.addingTimeInterval(roundHalfUp(intervalDays * daySeconds))

        case .easy:
            if prevReps == 0 {
                intervalDays = 4
            } else {
                intervalDays = roundHalfUp(max(4, max(1, prevInterval) * prevEf * 1.3))
            }
            repetitions = prevReps + 1
            lapses = prevLapses
            easeFactor = round2(min(3.0, prevEf + 0.15))
            intervalDays = min(maxIntervalDays, intervalDays)
            dueDate = now.addingTimeInterval(roundHalfUp(intervalDays * daySeconds))
        }

        return StudyCardProgress(
            easeFactor: easeFactor,
            intervalDays: intervalDays,
            repetitions: repetitions,
            lapses: lapses,
            dueAt: DateFormatting.isoString(dueDate),
            lastReviewedAt: DateFormatting.isoString(now),
            lastRating: rating
        )
    }

    /// Returns a concise rating-button preview label (e.g. `"10m"`, `"12h"`, `"1d"`, `"3d"`, `"4d"`, `"7d"`, `"3w"`, `"3mo"`).
    public static func nextIntervalLabel(
        for progress: StudyCardProgress,
        rating: StudyCardRating
    ) -> String {
        let projected = nextProgress(from: progress, rating: rating)
        return formatIntervalLabel(projected.intervalDays, isAgain: rating == .again)
    }

    private static func formatIntervalLabel(_ intervalDays: Double, isAgain: Bool) -> String {
        if isAgain || !intervalDays.isFinite || intervalDays <= 0 {
            return "10m"
        }
        if intervalDays < 1 {
            let hours = max(1, Int(roundHalfUp(intervalDays * 24.0)))
            return "\(hours)h"
        }
        if intervalDays < 14 {
            return "\(Int(roundHalfUp(intervalDays)))d"
        }
        if intervalDays < 60 {
            let weeks = max(1, Int(roundHalfUp(intervalDays / 7.0)))
            return "\(weeks)w"
        }
        let months = max(1, Int(roundHalfUp(intervalDays / 30.0)))
        return "\(months)mo"
    }
}
