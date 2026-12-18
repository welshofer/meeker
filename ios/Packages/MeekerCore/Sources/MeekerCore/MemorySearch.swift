import Foundation

/// On-device recall for Memory, Capture and Siri. Only committed transcript
/// text is evidence. A draft, cached answer or generated summary can be stale.
public enum MemorySearch {
    private static let filler: Set<String> = [
        "about", "an", "and", "are", "as", "ask", "at", "be", "by", "can", "could",
        "decide", "did", "do", "does", "for", "from", "had", "has", "have", "how", "in",
        "is", "it", "kind", "know", "many", "me", "meeker", "memory", "my", "of", "on",
        "or", "our", "own", "please", "recall", "remember", "remind", "said", "say",
        "search", "show", "showed", "tell", "that", "the", "this", "to", "told", "type",
        "was", "we", "were", "what", "when", "where", "which", "who", "with", "you", "your"
    ]

    static func keywords(in query: String) -> [String] {
        let words = tokens(query).filter { !filler.contains($0) }
        let specific = words.filter { !["name", "time", "brand"].contains($0) }
        return specific.isEmpty ? words : specific
    }

    private static func tokens(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .split { !$0.isLetter && !$0.isNumber }
            .compactMap { word in
                guard word.count > 1 || word.first?.isNumber == true else { return nil }
                // Check both questions and transcripts before reducing plurals.
                // Otherwise “does” becomes “doe” and matches an unrelated noun.
                guard !filler.contains(String(word)) else { return nil }
                if word.hasSuffix("ves") { return word.dropLast(3) + "f" }
                if word.hasSuffix("fe") { return String(word.dropLast()) }
                if word.count > 4 && word.hasSuffix("ies") { return word.dropLast(3) + "y" }
                if ["sses", "shes", "ches", "xes"].contains(where: word.hasSuffix) { return String(word.dropLast(2)) }
                if word.count > 3 && word.hasSuffix("s") && !["ss", "us", "is"].contains(where: word.hasSuffix) {
                    return String(word.dropLast())
                }
                return String(word)
            }
    }

    public static func matches(query: String, sessions: [MeekerSession], limit: Int = 6) -> [MemoryMatch] {
        let terms = Set(keywords(in: query))
        guard !terms.isEmpty, limit > 0 else { return [] }
        typealias Ranked = (score: Int, edited: Date, updated: Date, match: MemoryMatch)
        let results = sessions.compactMap { session -> Ranked? in
            guard let passage = bestPassage(in: session, terms: terms) else { return nil }
            let author: String
            if session.id.hasPrefix("src_") { author = "Imported source" }
            else if session.id.hasPrefix("project_") { author = "Project message" }
            else if session.id.hasPrefix("sess_live_") { author = "Live conversation" }
            else if session.id.hasPrefix("mtg_") { author = "Meeting" }
            else { author = passage.text.hasPrefix("Meeker:") ? "Meeker" : "You" }
            let match = MemoryMatch(
                text: passage.text, author: author, timestamp: session.updatedAt,
                sessionId: session.id, editedAt: session.memoryEditedAt
            )
            // Offset and fractional timestamps need instant ordering. Keep originals for citations.
            let edited = match.editedAt.flatMap(DateFormatting.parseISO) ?? .distantPast
            let updated = DateFormatting.parseISO(match.timestamp) ?? .distantPast
            return (passage.hits.count, edited, updated, match)
        }
        return results.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            if lhs.edited != rhs.edited { return lhs.edited > rhs.edited }
            if lhs.updated != rhs.updated { return lhs.updated > rhs.updated }
            return lhs.match.id < rhs.match.id
        }.prefix(limit).map(\.match)
    }

    public static func excerptAnswer(_ match: MemoryMatch) -> String {
        let source: String
        switch match.sessionId {
        case let id? where id.hasPrefix("src_"): source = "an imported source"
        case let id? where id.hasPrefix("project_"): source = "a project"
        case let id? where id.hasPrefix("mtg_"): source = "a meeting"
        default: source = "a saved conversation"
        }
        // Server excerpts may include several hundred characters leading up
        // to the subject and its answer in the following turn.
        let quote = String(match.text.prefix(1200)) + (match.text.count > 1200 ? "…" : "")
        return "From \(source)\n“\(quote)”"
    }

    private struct Passage {
        var text: String
        var hits: Set<String>
    }

    private static func bestPassage(in session: MeekerSession, terms: Set<String>) -> Passage? {
        let transcript = session.memoryTranscript
        var best: Passage?
        var prompt: Passage?
        for line in transcript.split(whereSeparator: \.isNewline) {
            let text = line.trimmingCharacters(in: .whitespacesAndNewlines)
            let user = text.hasPrefix("You:")
            let assistant = text.hasPrefix("Meeker:")
            let body = user ? String(text.dropFirst(4)) : (assistant ? String(text.dropFirst(7)) : text)
            var passage = window(in: body, terms: terms)
            if user { passage.text = "You: " + passage.text }
            if assistant { passage.text = "Meeker: " + passage.text }

            // An observation may say “Those are…” with the subject only in
            // the preceding question. Keep that exchange together.
            if assistant, let prompt {
                passage.text = prompt.text + "\n" + passage.text
                passage.hits.formUnion(prompt.hits)
            }
            prompt = user && !passage.hits.isEmpty ? passage : nil
            guard !passage.hits.isEmpty else { continue }
            if (body.hasSuffix("?") || CaptureIntent.isRecall(body)) && !body.contains(/[.!]\s/) { continue }
            if session.captureAnswers?[text] != nil { continue }
            if passage.hits.count >= (best?.hits.count ?? 0) { best = passage }
        }
        return best
    }

    /// Overlap windows so names and objects near a boundary stay together in
    /// long, unpunctuated dictation. Keep original spelling and punctuation.
    private static func window(in text: String, terms: Set<String>) -> Passage {
        let words = text.split(whereSeparator: \.isWhitespace)
        var best = Passage(text: "", hits: [])
        for start in stride(from: 0, to: words.count, by: 28) {
            let end = min(start + 40, words.count)
            let excerpt = words[start..<end].joined(separator: " ")
            let hits = terms.intersection(tokens(excerpt))
            if start == 0 || hits.count > best.hits.count {
                let snippet = (start > 0 ? "… " : "") + excerpt + (end < words.count ? " …" : "")
                best = Passage(text: snippet, hits: hits)
            }
            if end == words.count || hits.count == terms.count { break }
        }
        return best
    }
}
