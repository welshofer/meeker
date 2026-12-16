import Foundation

public enum ImmersiveMusic: String, Codable, CaseIterable, Hashable, Sendable, Identifiable {
    case ambient, cinematic, pulse, off
    public var id: String { rawValue }
    public var displayName: String { rawValue.capitalized }
}

public enum ImmersiveLanguage: String, Codable, CaseIterable, Hashable, Sendable, Identifiable {
    case automatic, english, spanish, french, german, italian, portuguese, japanese, hindi, mandarin
    public var id: String { rawValue }
    public var displayName: String { self == .automatic ? "Match source" : rawValue.capitalized }
}

public enum ImmersivePace: String, Codable, CaseIterable, Hashable, Sendable, Identifiable {
    case relaxed, natural, brisk
    public var id: String { rawValue }
    public var displayName: String { rawValue.capitalized }
}

public enum ImmersivePersonality: String, Codable, CaseIterable, Hashable, Sendable, Identifiable {
    case warm, curious, analytical, energetic, calm
    public var id: String { rawValue }
    public var displayName: String { rawValue.capitalized }
}

public enum ImmersiveAccent: String, Codable, CaseIterable, Hashable, Sendable, Identifiable {
    case natural, american, british, australian, indian
    public var id: String { rawValue }
    public var displayName: String { rawValue.capitalized }
}

public struct ImmersiveSpeaker: Codable, Hashable, Sendable {
    public var voiceName: String
    public var personality: ImmersivePersonality
    public var accent: ImmersiveAccent

    public init(voiceName: String, personality: ImmersivePersonality = .warm, accent: ImmersiveAccent = .natural) {
        self.voiceName = voiceName
        self.personality = personality
        self.accent = accent
    }
}

public struct ImmersivePodcastSettings: Codable, Hashable, Sendable {
    public static let instructionLimit = 600

    public var cast: [ImmersiveSpeaker]
    public var music: ImmersiveMusic
    public var effects: Bool
    public var language: ImmersiveLanguage
    public var pace: ImmersivePace
    public var instructions: String?

    public init(
        cast: [ImmersiveSpeaker] = [
            ImmersiveSpeaker(voiceName: "Aoede"),
            ImmersiveSpeaker(voiceName: "Puck", personality: .curious)
        ],
        music: ImmersiveMusic = .ambient,
        effects: Bool = true,
        language: ImmersiveLanguage = .automatic,
        pace: ImmersivePace = .natural,
        instructions: String? = nil
    ) {
        self.cast = cast
        self.music = music
        self.effects = effects
        self.language = language
        self.pace = pace
        self.instructions = instructions
    }

    func validated() throws -> Self {
        let voices = Set(cast.map(\.voiceName))
        guard (2...3).contains(cast.count), voices.count == cast.count,
              voices.isSubset(of: MeekerVoicePreset.curated.map(\.name)) else {
            throw InvalidSettings(message: "Choose two or three different voices for the cast.")
        }
        var settings = self
        let direction = instructions?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard direction.utf16.count <= Self.instructionLimit else {
            throw InvalidSettings(message: "Shorten your podcast instructions to \(Self.instructionLimit) characters.")
        }
        settings.instructions = direction.isEmpty ? nil : direction
        return settings
    }

    private struct InvalidSettings: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }
}

public extension WhitePaperReport {
    var fullAudioCastLabel: String? {
        let voices: [String]
        if fullAudioFormat == .immersive, let cast = fullAudioImmersive?.cast, !cast.isEmpty {
            voices = cast.map(\.voiceName)
        } else {
            voices = [fullAudioVoiceName, fullAudioFormat == .podcast ? fullAudioCohostVoiceName : nil]
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        }
        return voices.isEmpty ? nil : voices.formatted(.list(type: .and, width: .short))
    }
}

/// On-device suggestions use source metadata and short excerpts without uploading a draft.
public struct ImmersiveRecommendation: Hashable, Sendable, Identifiable {
    public var id: PodcastStyle { style }
    public let style: PodcastStyle
    public let music: ImmersiveMusic
    public let pace: ImmersivePace
    public let reason: String

    public static func suggestions(for report: borrowing WhitePaperReport) -> [Self] {
        // Give titles and the original question more weight than incidental mentions in the body.
        let attachments = report.userSources ?? []
        let titles = attachments.prefix(12).map(\.title) + report.sources.prefix(20).map(\.title)
            + [report.title, report.subtitle ?? "", report.query]
        var excerpts = [report.abstract, String(report.markdown.prefix(6_000))]
        for source in attachments.prefix(12) {
            excerpts.append(source.summary)
            excerpts.append(String(source.extractedExcerpt.prefix(800)))
        }
        func words(_ field: String) -> Set<String> {
            Set(field.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init))
        }
        func topic(_ title: String) -> String {
            let line = title.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            guard !line.isEmpty else { return "this topic" }
            return "“\(line.prefix(48))\(line.count > 48 ? "…" : "")”"
        }
        let titleWords = titles.map(words)
        let headlines = Set(titleWords.joined())
        let text = excerpts.joined(separator: " ")
        let body = words(text)
        // These signals work even when a source uses a different language from the editor.
        let questions = text.lazy.filter { $0 == "?" || $0 == "？" }.prefix(3).count
        let years = body.compactMap { $0.count == 4 ? Int($0) : nil }.filter { (1000...2099).contains($0) }
        let timeline = years.count >= 3
        let mainTopic = topic(report.title)
        var candidates: [(score: Int, recommendation: Self)] = []
        func add(_ style: PodcastStyle, _ music: ImmersiveMusic, _ pace: ImmersivePace,
                 _ terms: Set<String>, bonus: Int = 0, reason: (String) -> String) {
            let score = 4 * headlines.intersection(terms).count + body.intersection(terms).count + bonus
            guard score > 0 else { return }
            let match = titleWords.firstIndex { !$0.isDisjoint(with: terms) }
            let subject = match.map { topic(titles[$0]) } ?? mainTopic
            candidates.append((score, Self(style: style, music: music, pace: pace, reason: reason(subject))))
        }

        add(.debate, .pulse, .natural,
            ["vs", "versus", "compare", "comparison", "debate", "tradeoffs", "controversy", "alternatives", "pros", "cons"]) {
            "Weigh the alternatives in \($0) and test the evidence for each."
        }
        add(.interview, .ambient, .natural,
            ["interview", "interviews", "transcript", "questions", "faq", "testimony", "conversation"],
            bonus: questions >= 3 ? 2 : (attachments.contains { $0.kind == .youtube } ? 1 : 0)) {
            "Use questions and answers to explore the key points in \($0)."
        }
        add(.storytelling, .cinematic, .relaxed,
            ["history", "historical", "timeline", "journey", "evolution", "origins", "biography", "memoir", "chronology"],
            bonus: timeline ? 1 : 0) {
            if timeline, let first = years.min(), let last = years.max() {
                return "Trace the changes from \(first) to \(last) in \($0)."
            }
            return "Follow the turning points in \($0) in chronological order."
        }
        let metricCount = report.keyMetrics?.count ?? 0
        add(.newscast, .pulse, .brisk,
            ["news", "update", "weekly", "quarterly", "earnings", "forecast", "markets", "briefing"],
            bonus: metricCount > 1 ? 2 : 0) {
            metricCount > 1 ? "Lead with the report’s \(metricCount) key figures and explain what they mean."
                : "Turn \($0) into a quick briefing on recent developments."
        }
        add(.educational, .ambient, .relaxed,
            ["study", "lesson", "vocabulary", "textbook", "guide", "tutorial", "research", "experiment", "methods", "lecture"],
            bonus: report.style == .academic || report.style == .technical ? 2 : 0) {
            "Break down the concepts in \($0) with pauses for review."
        }

        let count = report.sources.count + attachments.count
        candidates.append((0, Self(style: .conversational, music: .ambient, pace: .natural,
            reason: count > 1 ? "Connect ideas across your \(count) sources in a back-and-forth discussion."
                : "Have the hosts discuss the main idea in \(mainTopic).")))
        if candidates.count == 1 {
            candidates.append((0, Self(style: .educational, music: .ambient, pace: .relaxed,
                reason: "Take the topic one step at a time, with a recap of the main points.")))
        }
        return candidates.sorted { $0.score > $1.score }.prefix(2).map(\.recommendation)
    }
}
