import Foundation

/// Tracks in-flight Studio job cancellation requests for `StudioLiveProgressStrip`.
///
/// Guarantees:
/// - Duplicate cancel taps for the same job ID are suppressed while a request is in flight.
/// - Calling `finish(_:)` (in a `defer` block) always clears the in-flight state when the async
///   cancel completes (including network failures, unresolvable report IDs, or already-finished jobs).
/// - Calling `prune(activeJobIds:)` clears stale IDs when jobs leave the active list so a later
///   retry reusing the same deterministic job ID starts with Cancel immediately usable.
public struct StudioJobCancellationState: Equatable, Sendable {
    public private(set) var cancellingJobIds: Set<String>

    public init(cancellingJobIds: Set<String> = []) {
        self.cancellingJobIds = cancellingJobIds.filter { !$0.isEmpty }
    }

    /// Returns `true` while a cancellation request for `jobId` is actively in flight.
    public func isCancelling(_ jobId: String) -> Bool {
        cancellingJobIds.contains(jobId)
    }

    /// Marks `jobId` as cancelling if no cancellation request is already in flight for it.
    /// Returns `true` when this call acquired the in-flight slot; `false` for empty IDs or duplicates.
    @discardableResult
    public mutating func begin(_ jobId: String) -> Bool {
        guard !jobId.isEmpty else { return false }
        return cancellingJobIds.insert(jobId).inserted
    }

    /// Releases the in-flight cancellation slot for `jobId`.
    public mutating func finish(_ jobId: String) {
        cancellingJobIds.remove(jobId)
    }

    /// Drops any tracked job IDs that are no longer present in `activeJobIds`.
    public mutating func prune(activeJobIds: [String]) {
        guard !cancellingJobIds.isEmpty else { return }
        if activeJobIds.isEmpty {
            cancellingJobIds.removeAll()
            return
        }
        cancellingJobIds.formIntersection(activeJobIds)
    }
}
