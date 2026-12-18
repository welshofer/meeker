import Foundation

/// Ranks passages across a project's brief and sources in the order they are supplied.
public struct ProjectPassageSearch {
    private let keywords: Set<String>
    private var best: [(entry: String, score: Int)] = []

    public init(keywords: Set<String>) {
        self.keywords = keywords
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
                guard let hit = line.range(of: word, options: .caseInsensitive, locale: .current) else { continue }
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
