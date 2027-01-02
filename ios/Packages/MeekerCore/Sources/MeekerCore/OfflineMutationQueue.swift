import Foundation

public enum CloudMutationKind: String, Codable, Hashable, Sendable {
    case create
    case approve
    case complete
    case uncomplete
    case undo
    case dismiss
    case update
}

public struct PendingCloudMutation: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var itemId: String
    public var kind: CloudMutationKind
    public var queuedAt: String
    public var retryCount: Int

    public init(
        id: String = UUID().uuidString,
        itemId: String,
        kind: CloudMutationKind,
        queuedAt: String = DateFormatting.isoString(),
        retryCount: Int = 0
    ) {
        self.id = id
        self.itemId = itemId
        self.kind = kind
        self.queuedAt = queuedAt
        self.retryCount = retryCount
    }
}

/// Deterministic offline outbox coalescing rules so replaying queued mutations never resurrects
/// undone items or wastes duplicate cloud calls.
public enum OfflineMutationQueue {
    public static let maxQueueSize = 100
    public static let maxRetries = 5

    public static func enqueue(_ mutation: PendingCloudMutation, into queue: [PendingCloudMutation]) -> [PendingCloudMutation] {
        var next = queue
        var insertIndex: Int?
        switch mutation.kind {
        case .create:
            // Deduplicate repeated create requests; never override a queued dismiss/undo tombstone for the same item.
            if next.contains(where: { $0.itemId == mutation.itemId && ($0.kind == .dismiss || $0.kind == .undo) }) {
                return next
            }
            next.removeAll { $0.itemId == mutation.itemId && $0.kind == .create }
            insertIndex = next.firstIndex { $0.itemId == mutation.itemId }
        case .dismiss:
            // Dismiss is a monotonic terminal tombstone and supersedes any prior queued mutations for the same item.
            next.removeAll { $0.itemId == mutation.itemId }
        case .undo:
            // Never downgrade an already-queued dismiss tombstone; otherwise undo supersedes prior mutations.
            if next.contains(where: { $0.itemId == mutation.itemId && $0.kind == .dismiss }) {
                return next
            }
            next.removeAll { $0.itemId == mutation.itemId }
        case .update:
            // Never supersede a pending dismiss; keep prior create/approve/undo order and deduplicate older updates.
            if next.contains(where: { $0.itemId == mutation.itemId && $0.kind == .dismiss }) {
                return next
            }
            next.removeAll { $0.itemId == mutation.itemId && $0.kind == .update }
        case .complete, .uncomplete:
            // Never delete or override a queued dismiss/undo tombstone; replace prior completion toggles preserving create/approve.
            if next.contains(where: { $0.itemId == mutation.itemId && ($0.kind == .dismiss || $0.kind == .undo) }) {
                return next
            }
            next.removeAll { $0.itemId == mutation.itemId && ($0.kind == .complete || $0.kind == .uncomplete) }
        case .approve:
            // Never delete or override a queued dismiss/undo tombstone; deduplicate repeated approve requests keeping .create.
            if next.contains(where: { $0.itemId == mutation.itemId && ($0.kind == .dismiss || $0.kind == .undo) }) {
                return next
            }
            next.removeAll { $0.itemId == mutation.itemId && $0.kind == .approve }
        }
        if let insertIndex {
            next.insert(mutation, at: insertIndex)
            let overflow = next.count - maxQueueSize
            if overflow > 0 {
                if overflow <= insertIndex {
                    next.removeFirst(overflow)
                } else {
                    // Evict the oldest pre-existing entries without dropping the newly inserted .create.
                    let afterInsertCount = overflow - insertIndex
                    next.removeSubrange((insertIndex + 1)..<(insertIndex + 1 + afterInsertCount))
                    if insertIndex > 0 {
                        next.removeFirst(insertIndex)
                    }
                }
            }
        } else {
            next.append(mutation)
            if next.count > maxQueueSize {
                next = Array(next.suffix(maxQueueSize))
            }
        }
        return next
    }

    /// Orders `queue` for cloud flush so any `.create` mutation executes ahead of same-item
    /// dependent mutations (including legacy persisted queues) while preserving relative order
    /// across unrelated items.
    public static func orderedForFlush(_ queue: [PendingCloudMutation]) -> [PendingCloudMutation] {
        var ordered: [PendingCloudMutation] = []
        ordered.reserveCapacity(queue.count)
        for mutation in queue {
            if mutation.kind == .create,
               let earliestDependentIndex = ordered.firstIndex(where: {
                   $0.itemId == mutation.itemId && $0.kind != .create
               }) {
                ordered.insert(mutation, at: earliestDependentIndex)
            } else {
                ordered.append(mutation)
            }
        }
        return ordered
    }

    public static func markFailed(_ id: String, in queue: [PendingCloudMutation]) -> [PendingCloudMutation] {
        queue.compactMap { entry in
            guard entry.id == id else { return entry }
            var updated = entry
            updated.retryCount += 1
            return updated.retryCount > maxRetries ? nil : updated
        }
    }

    /// Returns `true` when an HTTP status code represents a permanent client rejection
    /// (4xx other than `401 Unauthorized`, `408 Request Timeout`, and `429 Too Many Requests`)
    /// so queued offline mutations are dropped instead of stuck in an endless retry loop.
    public static func shouldDrop(httpStatusCode: Int) -> Bool {
        (400..<500).contains(httpStatusCode)
            && httpStatusCode != 401
            && httpStatusCode != 408
            && httpStatusCode != 429
    }
}
