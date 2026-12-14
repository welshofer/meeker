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
        queuedAt: String = ISO8601DateFormatter().string(from: Date()),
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
        switch mutation.kind {
        case .create:
            // Deduplicate repeated create requests; never override a queued dismiss for the same item.
            if next.contains(where: { $0.itemId == mutation.itemId && $0.kind == .dismiss }) {
                return next
            }
            next.removeAll { $0.itemId == mutation.itemId && $0.kind == .create }
        case .undo, .dismiss:
            // Undo or dismiss supersedes any prior queued mutations for the same item.
            next.removeAll { $0.itemId == mutation.itemId }
        case .update:
            // Never supersede a pending dismiss; keep prior create/approve/undo order and deduplicate older updates.
            if next.contains(where: { $0.itemId == mutation.itemId && $0.kind == .dismiss }) {
                return next
            }
            next.removeAll { $0.itemId == mutation.itemId && $0.kind == .update }
        case .complete, .uncomplete:
            // Replace prior completion toggles for the same item, preserving an earlier create/approve if present.
            next.removeAll { $0.itemId == mutation.itemId && ($0.kind == .complete || $0.kind == .uncomplete || $0.kind == .undo || $0.kind == .dismiss) }
        case .approve:
            // Deduplicate repeated approve requests for the same item and supersede prior undo/dismiss, keeping .create if present.
            next.removeAll { $0.itemId == mutation.itemId && ($0.kind == .approve || $0.kind == .undo || $0.kind == .dismiss) }
        }
        next.append(mutation)
        if next.count > maxQueueSize {
            next = Array(next.suffix(maxQueueSize))
        }
        return next
    }

    public static func markFailed(_ id: String, in queue: [PendingCloudMutation]) -> [PendingCloudMutation] {
        queue.compactMap { entry in
            guard entry.id == id else { return entry }
            var updated = entry
            updated.retryCount += 1
            return updated.retryCount > maxRetries ? nil : updated
        }
    }
}
