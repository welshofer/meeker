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
        (.video, ["video", "film"]), (.audio, ["audio", "podcast", "audiobook"]), (.parallaxStory, ["story"])
    ]

    public init(_ prompt: String) {
        words = prompt.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        let tokens = Set(words)
        isRevision = !tokens.isDisjoint(with: ["update", "revise", "edit", "change", "replace", "shorten", "refine", "rewrite"])
        let create = !tokens.isDisjoint(with: ["make", "create", "generate", "build", "write", "produce", "draft",
                                               "turn", "design", "prepare", "add", "convert", "transform"])
        let asking = ["how", "what", "where", "why", "when", "which", "who"].contains(words.first ?? "")
            || (["can", "could", "should", "would", "do"].contains(words.first ?? "")
                && ["i", "we"].contains(words.dropFirst().first ?? ""))
        guard !asking, create || isRevision else {
            target = nil
            return
        }
        // The first format after “into” takes precedence over the input and any
        // later reference material, even with a count or adjectives in between.
        if let into = words.firstIndex(of: "into") {
            for word in words.suffix(from: into + 1) {
                if let match = Self.formats.first(where: { $0.1.contains(word) }) {
                    target = match.0
                    return
                }
            }
        }
        if prompt.localizedCaseInsensitiveContains("immersive podcast")
            || prompt.localizedCaseInsensitiveContains("immersive audio") {
            target = .audio
        } else {
            target = Self.formats.first(where: { !tokens.isDisjoint(with: $0.1) })?.0
        }
    }
}
