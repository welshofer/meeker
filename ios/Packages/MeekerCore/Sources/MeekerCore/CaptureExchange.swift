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
}
