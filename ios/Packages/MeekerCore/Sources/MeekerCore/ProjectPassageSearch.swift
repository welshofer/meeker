import Foundation

/// Ranks passages across a project's brief and sources in the order they are supplied.
public struct ProjectPassageSearch {
    private let keywords: Set<String>
    private var best: [(entry: String, score: Int)] = []

    public init(keywords: Set<String>) {
        self.keywords = keywords
    }

    /// Interpret short identifiers before lowercasing erases acronym spelling.
    public static func keywords(in prompt: String) -> Set<String> {
        let ignored: Set<String> = [
            "what", "where", "which", "from", "about", "this", "these", "that", "have", "does", "project",
            "with", "show", "your", "tell", "give", "findings", "summary", "summarize", "sources",
            "is", "it", "the", "and", "are", "how", "why", "who", "for", "can", "you", "did", "was",
            "do", "of", "an", "to", "or", "me", "my", "in", "on", "we"
        ]
        let common: Set<String> = ["ai", "api", "gdp", "ios", "pdf", "sql", "ui", "ux"]
        var terms = Set<String>()
        for raw in prompt.split(whereSeparator: { !$0.isLetter && !$0.isNumber }) {
            let term = raw.lowercased()
            guard term.count > 1, !ignored.contains(term) else { continue }
            if term.count > 3 || common.contains(term) || raw.allSatisfy(\.isUppercase)
                || (raw.contains(where: \.isLetter) && raw.contains(where: \.isNumber)) {
                terms.insert(term)
            }
        }
        return terms
    }

    private func firstHit(_ word: String, in line: String) -> Range<String.Index>? {
        if word.count > 3 {
            return line.range(of: word, options: .caseInsensitive, locale: .current)
        }
        // Search past incidental matches like “ai” in “said” before choosing an excerpt.
        func partOfWord(_ ch: Character) -> Bool { ch.isLetter || ch.isNumber }
        var start = line.startIndex
        while start < line.endIndex,
              let hit = line.range(of: word, options: .caseInsensitive, range: start..<line.endIndex),
              hit.upperBound > start {
            let left = hit.lowerBound == line.startIndex || !partOfWord(line[line.index(before: hit.lowerBound)])
            let right = hit.upperBound == line.endIndex || !partOfWord(line[hit.upperBound])
            if left && right { return hit }
            start = hit.upperBound
        }
        return nil
    }

    public var results: [String] { best.map(\.entry) }

    public mutating func include(_ text: String, source: String) {
        var rest = text[...]
        while !rest.isEmpty {
            let end = rest.firstIndex(where: \.isNewline) ?? rest.endIndex
            let line = rest[..<end].trimmingCharacters(in: .whitespacesAndNewlines)
            rest = rest[end...].dropFirst()
            guard !line.hasPrefix("!["), !line.hasPrefix("|"), line.prefix(20).count == 20 else { continue }

            var score = 0
            var first: Range<String.Index>?
            for word in keywords {
                guard let hit = firstHit(word, in: line) else { continue }
                score += 1
                if hit.lowerBound < (first?.lowerBound ?? line.endIndex) { first = hit }
            }
            guard score > 0 || keywords.isEmpty else { continue }
            // Equal scores keep their source order. Skip even building the excerpt
            // when this line cannot displace a visible result.
            if best.count == 3 && score <= best[2].score { continue }
            let entry = source + "\n" + excerpt(line, matching: first)
            if let duplicate = best.firstIndex(where: { $0.entry == entry }) {
                guard score > best[duplicate].score else { continue }
                best.remove(at: duplicate)
            }
            if best.count == 3 { best.removeLast() }
            let index = best.firstIndex { $0.score < score } ?? best.endIndex
            best.insert((entry, score), at: index)
        }
    }

    private func excerpt(_ line: String, matching first: Range<String.Index>?) -> String {
        var start = line.startIndex
        let prefix = line.prefix(450)
        if let first, first.upperBound > prefix.endIndex {
            start = line.index(first.lowerBound, offsetBy: -100, limitedBy: start) ?? start
        }
        let slice = line[start...].prefix(450)
        return (start == line.startIndex ? "" : "…") + String(slice) + (slice.endIndex < line.endIndex ? "…" : "")
    }
}
