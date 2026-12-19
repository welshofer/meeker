import Foundation

/// Keep the wire format as a readable transcript. Messages are separated by a blank line.
/// Legacy and speaker transcripts with no matching excerpt keep their actions at the end.
public struct CaptureExchange: Identifiable, Sendable {
    public let id: Int
    public let text: String
    public var items: [ActionItem]

    /// Edits re-evaluate open proposals. Saved actions, running jobs and previous
    /// decisions survive transcript changes. Follow-up turns also keep edited drafts.
    public static func merge(incoming: [ActionItem], previous: [ActionItem], editing: Bool) -> [ActionItem] {
        var unmatched = previous
        var result: [ActionItem] = []
        for candidate in incoming {
            let match = unmatched.firstIndex { $0.id == candidate.id }
                ?? unmatched.firstIndex { PlanMerger.isSameItem($0, candidate) }
            if let match {
                let existing = unmatched.remove(at: match)
                if editing && existing.status == .pending && !existing.isAnyBackgroundJobActive {
                    var revised = candidate
                    revised.id = existing.id
                    revised.createdAt = existing.createdAt
                    result.append(revised)
                } else {
                    result.append(existing)
                }
            } else if !result.contains(where: { PlanMerger.isSameItem($0, candidate) }) {
                result.append(candidate)
            }
        }
        result.append(contentsOf: unmatched.filter { !editing || $0.status != .pending || $0.isAnyBackgroundJobActive })
        return result
    }

    public static func group(text: String, actions: [ActionItem], answered: Set<String> = []) -> [Self] {
        let chunks = text.components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        var exchanges = (chunks.isEmpty ? [""] : chunks).enumerated().map {
            Self(id: $0.offset, text: $0.element, items: [])
        }
        // An earlier action may have no source excerpt. A later read-only reply
        // must not inherit that action just because the question mentions its title.
        let eligible = exchanges.indices.filter { !answered.contains(exchanges[$0].text) }
        for action in actions where action.status != .dismissed {
            let excerpt = action.sourceText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let index = exchanges.lastIndex { !excerpt.isEmpty && $0.text.localizedCaseInsensitiveContains(excerpt) }
                ?? eligible.last { !action.title.isEmpty && exchanges[$0].text.localizedCaseInsensitiveContains(action.title) }
                ?? eligible.last
                ?? (exchanges.count - 1)
            exchanges[index].items.append(action)
        }
        return exchanges
    }
}

public extension ActionItem {
    var needsStartTime: Bool {
        kind == .calendarEvent && (start.flatMap(DateFormatting.parseISO) == nil ||
            (allDay != true && start?.contains("T") != true))
    }

    var hasSchedulingBlocker: Bool {
        guard kind == .calendarEvent else { return false }
        return needsStartTime || !(conflictWarning ?? "").isEmpty
    }

    var canApproveInConversation: Bool {
        status == .pending && !isAnyBackgroundJobActive && !hasSchedulingBlocker
    }
}

public enum CaptureIntent {
    /// Constrain a conversational time change to one unfinished event. An unqualified
    /// hour retains the meridiem of the proposal. Approval is still a separate action.
    public static func retimedEvent(_ text: String, among items: [ActionItem], calendar: Calendar = .current) -> ActionItem? {
        let query = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        guard let match = query.wholeMatch(of: /(?:actually,?\s+)?(?:move|reschedule)\s+(?:the\s+)?(.+?)\s+to\s+(\d{1,2})(?::(\d{2}))?\s*(am|pm)?/),
              let hour = Int(match.2), (0...23).contains(hour) else { return nil }
        let title = String(match.1)
        let candidates = items.filter {
            $0.kind == .calendarEvent && $0.status == .pending && $0.allDay != true &&
            (title == "it" || $0.title.localizedCaseInsensitiveContains(title))
        }
        guard candidates.count == 1, var event = candidates.first,
              let old = event.start.flatMap(DateFormatting.parseISO) else { return nil }
        var h = hour
        if let suffix = match.4 {
            guard (1...12).contains(hour) else { return nil }
            h = hour % 12 + (suffix == "pm" ? 12 : 0)
        } else if (1...11).contains(hour) && calendar.component(.hour, from: old) >= 12 {
            h += 12
        }
        let minute = match.3.flatMap { Int($0) } ?? 0
        guard minute < 60,
              let start = calendar.date(bySettingHour: h, minute: minute, second: 0, of: old) else { return nil }
        let duration = event.end.flatMap(DateFormatting.parseISO)?.timeIntervalSince(old) ?? 1800
        event.start = DateFormatting.localISOString(start)
        event.end = DateFormatting.localISOString(start.addingTimeInterval(max(900, duration)))
        event.sourceText = text
        event.conflictWarning = nil
        event.uncertain = false
        return event
    }

    public static func isRecall(_ text: String) -> Bool {
        let q = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased().replacingOccurrences(of: "’", with: "'")
        // Only route personal questions to Memory. Keep requests to save a
        // fact ("remember that…"), reminders and web research in Capture.
        if q.prefixMatch(of: /(?:ask memory|search memory|recall|do you remember|remind me (?:what|who|where|when|which)|tell me about (?:my|our))\b/) != nil {
            return true
        }
        if q.prefixMatch(of: /(?:when|what time) (?:is|was) the\b|(?:what|who|where|when|which) did (?:i|we)\b/) != nil {
            return true
        }
        if q.prefixMatch(of: /(?:what|who|when|where|which)(?:'s| (?:time )?(?:is|was|are|were)) (?:the names? of )?(?:my|our)\b/) != nil {
            return true
        }
        return q.prefixMatch(of: /(?:what|which|how many)\b.*\b(?:do|did) (?:i|we) (?:have|own|show|buy|choose|use|say|tell|decide)\b/) != nil
    }

    public static func keywords(in question: String) -> [String] {
        MemorySearch.keywords(in: question)
    }

    public enum DirectAssistantMode: String, Codable, Hashable, Sendable {
        case math
        case visual
        case chat
    }

    /// Classifies typed Capture turns that should be answered directly inline (step-by-step MathML,
    /// Nano Banana graphs/charts/images, or conversational replies) instead of creating fake Research Projects.
    /// Returns `nil` when the turn requests calendar events, tasks/reminders, or explicit multi-source research / Studio deliverables.
    public static func directAssistantMode(_ text: String, hasPriorMath: Bool = false) -> DirectAssistantMode? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased().replacingOccurrences(of: "’", with: "'")

        let isStudioOrResearchDeliverable = lower.range(
            of: #"\b(?:google\s+slides?|slide\s*deck|make\s+(?:\d+\s+|six\s+|ten\s+)?slides\b|white\s*paper|google\s+sheet|spreadsheet|infographic|video\s+overview|explainer\s+video|parallax\s+story|deep\s+dive|research\b|investigate\b|look\s+up\b)\b"#,
            options: .regularExpression
        ) != nil

        // 1. Graphing, charting, plotting, or image generation ("Now graph it", "Now chart it", "Plot y = sin(x)").
        if !isStudioOrResearchDeliverable,
           lower.range(
            of: #"\b(?:graph|chart|plot|visualize|visualise|sketch\s+(?:the\s+)?(?:graph|curve|parabola|function)|draw\s+(?:the\s+)?(?:graph|curve|parabola|function|chart|plot|diagram|picture|image|illustration)|generate\s+(?:an?\s+)?(?:image|picture|photo|illustration|diagram|chart|graph)|create\s+(?:an?\s+)?(?:image|picture|illustration|diagram|chart|graph)|render\s+(?:an?\s+)?(?:image|picture|graph|chart)|turn\s+(?:this|it|that)\s+into\s+(?:manga|anime|cartoon|black\s+and\s+white|sketch|watercolor|pixel\s+art))\b"#,
            options: .regularExpression
           ) != nil {
            return .visual
        }

        // 2. Explicit Calendar, Reminder/Task, or Research/Project requests stay in the Action Planner.
        if isStudioOrResearchDeliverable
            || lower.range(
                of: #"\b(?:remind\s+me|add\s+(?:a\s+)?(?:reminder|task|todo|to-do|event)|schedule\b|book\s+(?:a|an|my|the)\b|put\s+(?:this|that|it)\s+on\s+my\s+calendar|on\s+my\s+(?:calendar|to-?do)|reschedule\b|don't\s+forget\s+to\b|i\s+need\s+to\b|remember\s+that\b)\b"#,
                options: .regularExpression
            ) != nil {
            return nil
        }

        // 3. Explicit math solving, calculus, algebra, or equations ("Solve y=x^2-8x+15", "Integral of sin(x) dx").
        if lower.range(
            of: #"\b(?:solve|factor|factorize|integrate|differentiate|derive|simplify|expand|evaluate|compute|calculate|quadratic|polynomial|inequality|matrix|eigenvalue|determinant|discriminant|integral|derivative)\b"#,
            options: .regularExpression
        ) != nil
            || trimmed.range(
                of: #"(?:[A-Za-z]\s*=\s*[^=\n]*[+\-*/^]|[A-Za-z]\^\d|\d+\s*[A-Za-z]\s*[+\-]|\\(?:int|frac|sqrt|sum|lim|sin|cos|tan|log|ln)\b|\b(?:sin|cos|tan|log|ln|sqrt)\s*\([^)]+\)|\d+\s*[\^+\-*/×÷]\s*\d+\s*=)"#,
                options: .regularExpression
            ) != nil {
            return .math
        }

        // 4. Math follow-up immediately after a solved equation ("show the vertex", "check the roots").
        if hasPriorMath,
           lower.range(
            of: #"\b(?:vertex|roots?|zeros?|intercepts?|discriminant|step\s+by\s+step|quadratic\s+formula|complete\s+the\s+square|verify|check\s+the\s+(?:answer|roots|solution))\b"#,
            options: .regularExpression
           ) != nil {
            return .math
        }

        // 5. Direct conversational questions or chat prompts (rather than turning them into fake Projects).
        if trimmed.hasSuffix("?")
            || lower.range(
                of: #"^(?:why|how|what|explain|can\s+you|could\s+you|would\s+you|tell\s+me|help\s+me|show\s+me|summarize|translate|rewrite|draft|write\s+(?:me\s+)?a\b|hi\b|hello\b|hey\b|thanks\b|thank\s+you\b)"#,
                options: .regularExpression
            ) != nil {
            return .chat
        }

        return nil
    }
}
