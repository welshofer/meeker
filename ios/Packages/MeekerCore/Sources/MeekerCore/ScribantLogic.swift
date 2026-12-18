import Foundation

// MARK: - Scribant Consent Gate (ported from src/utils/autonomy.ts)

public enum AutonomyGate {
    public static func isAutoExecutable(
        status: ActionItemStatus,
        uncertain: Bool,
        explicitCommand: Bool,
        mode: AutonomyMode,
        allowUncertain: Bool
    ) -> Bool {
        if mode == .manual { return false }
        if status != .pending { return false }
        if mode == .auto { return allowUncertain || !uncertain }
        return explicitCommand && !uncertain
    }

    public static func isAutoExecutable(_ item: ActionItem, mode: AutonomyMode, allowUncertain: Bool) -> Bool {
        isAutoExecutable(
            status: item.status,
            uncertain: item.uncertain,
            explicitCommand: item.explicitCommand,
            mode: mode,
            allowUncertain: allowUncertain
        )
    }
}

// MARK: - Identity-based Re-Plan Merger (ported from src/utils/plan-merge.ts)

public enum PlanMerger {
    private static let filler: Set<String> = [
        "a", "an", "the", "my", "our", "your", "this", "that", "some",
        "it", "to", "of", "for", "and", "on", "at", "in", "with", "about",
    ]

    private static func normalize(_ s: String?) -> String {
        guard let s else { return "" }
        let cleaned = s.lowercased().map { ($0.isLetter || $0.isNumber || $0.isWhitespace) ? $0 : Character(" ") }
        return String(cleaned).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func contentWords(_ normalized: String) -> [String] {
        let all = normalized.split(separator: " ").map(String.init)
        let kept = all.filter { !filler.contains($0) }
        return kept.isEmpty ? all : kept
    }

    public static func isSameishText(_ a: String?, _ b: String?) -> Bool {
        let n1 = normalize(a)
        let n2 = normalize(b)
        if n1.isEmpty || n2.isEmpty { return false }
        if n1 == n2 { return true }
        if n1.count > 15 && n2.count > 15 && (n1.contains(n2) || n2.contains(n1)) { return true }
        let w1 = Set(contentWords(n1))
        let w2 = Set(contentWords(n2))
        let shared = w1.intersection(w2).count
        let union = w1.union(w2).count
        return union > 0 && Double(shared) / Double(union) >= 0.65
    }

    public static func isSameItem(_ a: ActionItem, _ b: ActionItem) -> Bool {
        if a.kind != b.kind { return false }
        if let sa = a.sourceText, let sb = b.sourceText, !sa.isEmpty, !sb.isEmpty, isSameishText(sa, sb) {
            return true
        }
        return isSameishText(a.title, b.title)
    }

    public static func merge(incoming: [ActionItem], previous: [ActionItem]) -> [ActionItem] {
        var carried = Set<String>()
        var merged: [ActionItem] = []

        for item in incoming {
            if let match = previous.first(where: { !carried.contains($0.id) && $0.status.isSettled && isSameItem($0, item) }) {
                carried.insert(match.id)
                var combined = match
                if match.status.isRefinable {
                    combined.title = item.title
                    if !item.notes.isEmpty { combined.notes = item.notes }
                    if let s = item.start { combined.start = s }
                    if let e = item.end { combined.end = e }
                    if let ad = item.allDay { combined.allDay = ad }
                    if let d = item.dueDate, !d.isEmpty { combined.dueDate = d }
                    combined.updatedAt = item.updatedAt
                }
                if !merged.contains(where: { isSameItem($0, combined) }) {
                    merged.append(combined)
                }
            } else {
                var pendingItem = item
                pendingItem.status = .pending
                if !merged.contains(where: { isSameItem($0, pendingItem) }) {
                    merged.append(pendingItem)
                }
            }
        }

        for p in previous where p.status.isSettled && !carried.contains(p.id) {
            if !merged.contains(where: { isSameItem($0, p) }) {
                merged.append(p)
            }
        }

        return merged
    }
}

// MARK: - Proofread Correction Applier (ported from src/utils/transcript.ts)

public enum TranscriptCorrector {
    private static func looseEq(_ a: String, _ b: String) -> Bool {
        let strip: (String) -> String = { s in
            String(s.lowercased().filter { $0.isLetter || $0.isNumber })
        }
        return strip(a) == strip(b)
    }

    public static func applyCorrections(
        base: String,
        words: [WordToken],
        corrections: [TranscriptCorrection]
    ) -> String {
        let edits: [(TranscriptCorrection, WordToken)] = corrections.compactMap { c in
            guard c.index >= 0, c.index < words.count else { return nil }
            let w = words[c.index]
            guard looseEq(w.text, c.from) else { return nil }
            return (c, w)
        }.sorted { $0.1.start < $1.1.start }

        var chars = Array(base)
        let baseChars = chars
        var shift = 0

        for (c, w) in edits {
            let leadPunct = c.to.first.map({ !$0.isLetter && !$0.isNumber }) == true
                ? ""
                : String(w.text.prefix { !$0.isLetter && !$0.isNumber })
            let trailPunct = c.to.last.map({ !$0.isLetter && !$0.isNumber }) == true
                ? ""
                : String(w.text.reversed().prefix { !$0.isLetter && !$0.isNumber }.reversed())

            var from = w.start
            var to = w.end
            var replacement = leadPunct + c.to + trailPunct

            if c.to.isEmpty {
                if !leadPunct.isEmpty || !trailPunct.isEmpty { continue }
                if from > 0 && baseChars[from - 1] == " " {
                    from -= 1
                } else if to < baseChars.count && baseChars[to] == " " {
                    to += 1
                }
                replacement = ""
            }

            let adjFrom = from + shift
            let adjTo = to + shift
            guard adjFrom >= 0, adjTo <= chars.count, adjFrom <= adjTo else { continue }
            let repChars = Array(replacement)
            chars.replaceSubrange(adjFrom..<adjTo, with: repChars)
            shift += repChars.count - (to - from)
        }

        return String(chars)
    }
}

// MARK: - Token & Compaction Metrics

public enum TokenMetrics {
    public static func estimateTokens(_ text: String) -> Int {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return 0 }
        let byChars = ceil(Double(trimmed.count) / 3.8)
        let byWords = ceil(Double(trimmed.split(whereSeparator: \.isWhitespace).count) * 1.3)
        return max(1, Int(round((byChars + byWords) / 2.0)))
    }

    public static func computeCompaction(rawText: String, summaryText: String) -> CompactionMetrics {
        let rawTokens = estimateTokens(rawText)
        let compactedTokens = estimateTokens(summaryText)
        let savedTokens = max(0, rawTokens - compactedTokens)
        let ratio = rawTokens > 0 ? min(99.9, (Double(savedTokens) / Double(rawTokens) * 1000).rounded() / 10) : 0
        return CompactionMetrics(rawTokens: rawTokens, compactedTokens: compactedTokens, savedTokens: savedTokens, ratioPercent: ratio)
    }
}

// MARK: - Offline / Sandbox Deterministic Voice-to-Action Parser
// Ensures Meeker works immediately out-of-the-box before deploying Cloud Run, or on airplanes offline!

public enum LocalFallbackParser {
    public struct ParseResult: Sendable {
        public let liveSummary: String
        public let ideasSummary: String
        public let items: [ActionItem]
    }

    public static func inferRecurrence(from text: String) -> RecurrenceRule? {
        let lower = text.lowercased()
        if lower.contains("every weekday") || lower.contains("weekdays") || lower.contains("mon-fri") || lower.contains("monday to friday") {
            return .weekdays
        }
        if lower.contains("every day") || lower.range(of: #"\bdaily\b"#, options: .regularExpression) != nil {
            return .daily
        }
        if lower.contains("every week") || lower.range(of: #"\bweekly\b"#, options: .regularExpression) != nil {
            return .weekly
        }
        if lower.contains("every month") || lower.range(of: #"\bmonthly\b"#, options: .regularExpression) != nil {
            return .monthly
        }
        return nil
    }

    public static func analyze(
        text: String,
        sessionId: String,
        userId: String = "sandbox_user",
        referenceDate: Date = Date()
    ) -> ParseResult {
        let clauses = splitClauses(text)

        var items: [ActionItem] = []
        var summaryLines: [String] = []
        let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue)
        var lastDayScope: CaptureDayQuestion.Scope?

        for clause in clauses {
            let lower = clause.lowercased()
            let explicit = lower.contains("add to my") || lower.contains("remind me") ||
                lower.contains("schedule ") || lower.contains("put on my") || lower.contains("look up ") || lower.contains("search for ")
            let uncertain = lower.contains("maybe") || lower.contains("sometime") || lower.contains("might") || lower.contains("probably")

            // Follow-up planning can replay older questions along with the new command.
            lastDayScope = CaptureDayQuestion.parse(clause, following: lastDayScope, referenceDate: referenceDate)?.scope
            if lastDayScope != nil || CaptureIntent.isRecall(clause) { continue }
            let timed = clause.replacingOccurrences(of: #"(?i)\b(\d{1,2}(?::\d{2})?)\s+(am|pm)\b"#,
                                                     with: "$1$2", options: .regularExpression)
            // A bare "at 2" is a proposed afternoon time. Mark it for review.
            var normalized = timed
            let bareClock = timed.firstMatch(of: /(?i)\bat\s+([1-9]|1[0-2])(?=\s|$)/)
            if let bareClock, let hour = Int(bareClock.1) {
                normalized.replaceSubrange(bareClock.range, with: "at \(hour)\(hour < 8 || hour == 12 ? "pm" : "am")")
            }
            let quick = NaturalDateQuickParser.parse(normalized, referenceDate: referenceDate)
            let range = NSRange(clause.startIndex..., in: clause)
            let detectedDate = detector?.firstMatch(in: clause, options: [], range: range)?.date
            let tags: [String]? = quick.tags.isEmpty ? nil : quick.tags
            let strippedShorthand = stripInlineShorthand(clause)

            if lower.hasPrefix("research ") || lower.contains("look up ") || lower.contains("search for ") || lower.contains("i wonder ") || lower.hasSuffix("?") ||
                lower.hasPrefix("what is ") || lower.hasPrefix("where is ") || lower.hasPrefix("best ")
            {
                let cleanedQuery = cleanPrefix(strippedShorthand, prefixes: [
                    "research ", "look up ", "search for ", "find out ", "i wonder ", "can you look up ", "please search for ",
                ])
                items.append(ActionItem(
                    userId: userId,
                    sessionId: sessionId,
                    kind: .searchQuery,
                    title: capitalizeFirst(cleanedQuery),
                    status: .pending,
                    uncertain: uncertain,
                    explicitCommand: explicit,
                    sourceText: clause,
                    tags: tags
                ))
                summaryLines.append("- Research: \(cleanedQuery)")
            } else if !lower.contains("remind me") && isEventClause(lower, hasDate: (quick.dueDate ?? detectedDate) != nil) {
                let day = quick.dueDate ?? detectedDate
                let start = quick.eventStart ?? (lower.contains(" at ") ? detectedDate : nil)
                let durationMinutes = quick.durationMinutes ?? 30
                let end = start.flatMap { Calendar.current.date(byAdding: .minute, value: durationMinutes, to: $0) }
                let title = cleanPrefix(quick.cleanTitle, prefixes: [
                    "book a ", "book an ", "book ", "schedule ", "add to my calendar ", "put on my calendar ", "i have a ", "i have ", "we have ",
                ])
                items.append(ActionItem(
                    userId: userId,
                    sessionId: sessionId,
                    kind: .calendarEvent,
                    title: capitalizeFirst(title),
                    notes: "",
                    status: .pending,
                    start: start.map { DateFormatting.localISOString($0) } ?? day.map { DateFormatting.ymdString($0) },
                    end: end.map { DateFormatting.localISOString($0) },
                    allDay: false,
                    timeZone: TimeZone.current.identifier,
                    uncertain: uncertain || start == nil || bareClock != nil,
                    explicitCommand: explicit,
                    sourceText: clause,
                    tags: tags
                ))
                let timeLabel = start.map(DateFormatting.shortEventString) ?? "Choose a time"
                summaryLines.append("- \(capitalizeFirst(title)) (**\(timeLabel)**)")
            } else if isTaskClause(lower) {
                let title = cleanPrefix(quick.cleanTitle, prefixes: [
                    "remind me to ", "i need to ", "need to ", "don't forget to ", "dont forget to ",
                    "make sure to ", "add ", "i should ", "i have to ", "todo ", "to-do ", "we should ",
                ])
                let resolvedDue = quick.dueDate ?? detectedDate
                let dueYmd = quick.eventStart.map { DateFormatting.localISOString($0) } ?? resolvedDue.map { DateFormatting.ymdString($0) }
                let inferredPriority = quick.priority ?? ActionPriority.infer(from: clause)
                let recurrence = inferRecurrence(from: clause)
                items.append(ActionItem(
                    userId: userId,
                    sessionId: sessionId,
                    kind: .task,
                    title: capitalizeFirst(title),
                    notes: "",
                    status: .pending,
                    dueDate: dueYmd,
                    uncertain: uncertain || bareClock != nil,
                    explicitCommand: explicit,
                    sourceText: clause,
                    priority: inferredPriority == .normal ? nil : inferredPriority,
                    tags: tags,
                    recurrence: recurrence
                ))
                summaryLines.append("- \(capitalizeFirst(title))\(dueYmd.map { " (by **\($0)**)" } ?? "")")
            } else {
                summaryLines.append("- \(capitalizeFirst(clause))")
            }
        }

        let liveSummary = summaryLines.joined(separator: "\n")
        let ideas = summaryLines.prefix(3).joined(separator: "\n")
        return ParseResult(liveSummary: liveSummary, ideasSummary: ideas, items: items)
    }

    /// Splits text into clauses on newlines, sentence-ending punctuation (without breaking `!urgent`/`!high` shorthand), and commas introducing another command.
    private static func splitClauses(_ text: String) -> [String] {
        let normalized = text.replacingOccurrences(of: "\n", with: ". ")
        var chunks: [String] = []
        var current = ""
        let chars = Array(normalized)
        for idx in chars.indices {
            let ch = chars[idx]
            let isSentenceBreak: Bool
            if ch == "." || ch == "?" {
                let nextIsSpaceOrEnd = (idx + 1 == chars.count) || chars[idx + 1].isWhitespace
                isSentenceBreak = nextIsSpaceOrEnd
            } else if ch == "!" {
                // Keep shorthand tokens like "!urgent", "!high", "!low", "!p1" intact when "!" precedes a letter/digit.
                let nextIsWord = (idx + 1 < chars.count) && (chars[idx + 1].isLetter || chars[idx + 1].isNumber || chars[idx + 1] == "!")
                isSentenceBreak = !nextIsWord
            } else {
                isSentenceBreak = false
            }

            if isSentenceBreak {
                if ch == "?" { current.append(ch) }
                chunks.append(current)
                current = ""
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty { chunks.append(current) }

        // A serial comma can introduce the last noun in a list. Only split
        // before a new command. Original newlines were consumed above.
        let command = #"book|schedule|remind me|research|look up|search for"#
        let task = #"buy|email|call|send|renew|finish|pay|clean|water|order|pick up|follow up|review|prepare|fix|submit|make sure|todo|to-do|(?:i )?(?:need to|have to)|(?:i|we) should|don'?t forget|add to my|put on my"#
        let boundary = #"(?i),\s+(?:(?:and\s+)?(?=(?:\#(command))\s)|and\s+(?=(?:\#(task))\s))"#
        return chunks
            .flatMap {
                $0.replacingOccurrences(of: boundary, with: "\n", options: .regularExpression)
                    .components(separatedBy: "\n")
            }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count >= 4 }
    }

    private static func stripInlineShorthand(_ text: String) -> String {
        let tokens = text.split(whereSeparator: \.isWhitespace).map(String.init)
        let filtered = tokens.filter { tok in
            let lower = tok.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ",.;"))
            if tok.hasPrefix("#") && tok.count > 1 { return false }
            if ["!urgent", "!high", "!low", "!p1", "!p2", "!p4", "!!!", "!!"].contains(lower) { return false }
            return true
        }
        let joined = filtered.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        return joined.isEmpty ? text : joined
    }

    private static func isEventClause(_ lower: String, hasDate: Bool) -> Bool {
        let keywords = ["meeting", "dentist", "doctor", "dinner", "lunch", "coffee", "call with", "flight", "appointment", "sync", "schedule ", "calendar", "birthday", "party"]
        if keywords.contains(where: { lower.contains($0) }) { return true }
        return hasDate && (lower.hasPrefix("book ") || lower.contains(" at ") || lower.contains(" pm") || lower.contains(" am"))
    }

    private static func isTaskClause(_ lower: String) -> Bool {
        let keywords = ["remind me", "need to", "have to", "don't forget", "dont forget", "buy ", "email ", "call ", "send ", "renew ", "finish ", "pay ", "clean ", "water ", "book ", "order ", "pick up", "follow up", "review ", "prepare ", "fix ", "submit ", "make sure", "todo", "to-do"]
        return keywords.contains(where: { lower.contains($0) })
    }

    private static func cleanPrefix(_ text: String, prefixes: [String]) -> String {
        var result = text.trimmingCharacters(in: .whitespacesAndNewlines)
        for p in prefixes {
            if result.lowercased().hasPrefix(p) {
                result = String(result.dropFirst(p.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                break
            }
        }
        return result.isEmpty ? text : result
    }

    private static func capitalizeFirst(_ s: String) -> String {
        guard let first = s.first else { return s }
        return first.uppercased() + s.dropFirst()
    }
}
