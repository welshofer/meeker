import Foundation

/// Resolves the format to review. Creating the artifact still requires confirmation.
public struct ProjectFormat: Sendable {
    public let words: [String]
    public let isRevision: Bool
    public let target: PeerArtifactKind?

    private static let formats: [(PeerArtifactKind, Set<String>)] = [
        (.slides, ["slides", "slide", "deck", "presentation"]),
        (.whitePaper, ["paper", "report"]), (.googleDoc, ["document", "doc"]),
        (.googleSheet, ["workbook", "spreadsheet", "sheet"]), (.infographic, ["infographic", "poster"]),
        (.video, ["video", "film"]), (.audio, ["audio", "podcast", "audiobook"]), (.parallaxStory, ["story"]),
        (.interactiveExplainer, ["explainer", "simulator", "simulation", "interactive", "model"]),
        (.knowledgeMap, ["map", "graph", "mindmap", "prerequisites", "conceptmap"]),
        (.practiceExam, ["exam", "midterm", "mock", "test", "assessment", "quiz"]),
        (.decisionMatrix, ["decision", "matrix", "tradeoff", "tradeoffs", "rubric", "scorecard"]),
        (.tutorial, ["tutorial", "tutorials", "tutor", "walkthrough", "studyguide"])
    ]

    private static let creationVerbs: Set<String> = [
        "make", "create", "generate", "build", "write", "produce", "draft",
        "turn", "design", "prepare", "add", "convert", "transform", "tutor"
    ]

    private static func firstFormat(in words: ArraySlice<String>) -> PeerArtifactKind? {
        for word in words {
            if let match = formats.first(where: { $0.1.contains(word) }) { return match.0 }
        }
        return nil
    }

    public init(_ prompt: String) {
        words = prompt.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        let tokens = Set(words)
        isRevision = !tokens.isDisjoint(with: ["update", "revise", "edit", "change", "replace", "shorten", "refine", "rewrite"])
        let create = words.firstIndex(where: Self.creationVerbs.contains)
        let asking = ["how", "what", "where", "why", "when", "which", "who"].contains(words.first ?? "")
            || (["can", "could", "should", "would", "do"].contains(words.first ?? "")
                && ["i", "we"].contains(words.dropFirst().first ?? ""))
        guard !asking, create != nil || isRevision else {
            target = nil
            return
        }
        // “Into” names the destination. Only interpret “to” after a conversion verb,
        // so directions like “update the deck to mention the report” stay revisions.
        if let into = words.firstIndex(of: "into"),
           let output = Self.firstFormat(in: words[(into + 1)...]) {
            target = output
            return
        }
        if let verb = words.firstIndex(where: { ["convert", "transform", "turn"].contains($0) }),
           let to = words[verb...].firstIndex(of: "to"),
           let output = Self.firstFormat(in: words[(to + 1)...]) {
            target = output
            return
        }
        // Both “make a video from slides” and “from slides, make a video”
        // name the output after the creation verb, outside the source phrase.
        if let create, let from = words.firstIndex(of: "from"),
           let output = Self.firstFormat(in: create < from ? words[create..<from] : words[create...]) {
            target = output
            return
        }
        if prompt.localizedCaseInsensitiveContains("immersive podcast")
            || prompt.localizedCaseInsensitiveContains("immersive audio") {
            target = .audio
        } else {
            target = Self.formats.first(where: { !tokens.isDisjoint(with: $0.1) })?.0
        }
    }
}
