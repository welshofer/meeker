public extension ActionItem {
    var awaitingResponse: Bool { status == .pending && !isAnyBackgroundJobActive }
}

/// An index for archive badges. Store only IDs and counts so
/// scrolling a long history never retains another copy of its action payloads.
public struct MemoryWaitingIndex: Sendable {
    private var bySession: [String: Int] = [:]
    private var ownersByAction: [String: [String]] = [:]

    public init(actions: some Sequence<ActionItem>) {
        for item in actions where item.awaitingResponse {
            bySession[item.sessionId, default: 0] += 1
            ownersByAction[item.id, default: []].append(item.sessionId)
        }
    }

    public func count(for session: MeekerSession) -> Int {
        var count = bySession[session.id, default: 0]
        // Older imports can link a session to actions owned by another ID.
        // The two relationships are a union, including when link IDs repeat.
        for id in Set(session.actionItemIds) {
            guard let owners = ownersByAction[id] else { continue }
            for owner in owners where owner != session.id { count += 1 }
        }
        return count
    }
}
