import Foundation

/// Collects asynchronous external drag-and-drop URL resolutions for a fixed
/// number of provider slots and emits surviving URLs once in original provider
/// order when every slot has settled.
public struct ExternalDropBatchCollector: Equatable, Sendable {
    private enum Slot: Equatable, Sendable {
        case pending
        case resolved(URL?)
    }

    public let totalCount: Int
    private var slots: [Slot]
    private var settledCount: Int
    public private(set) var hasCompleted: Bool

    public init(totalCount: Int) {
        let clampedCount = max(0, totalCount)
        self.totalCount = clampedCount
        self.slots = Array(repeating: .pending, count: clampedCount)
        self.settledCount = 0
        self.hasCompleted = clampedCount == 0
    }

    /// Number of provider slots still waiting to settle.
    public var remainingCount: Int {
        totalCount - settledCount
    }

    /// Records the resolution for the provider slot at `index` (`nil` when that
    /// provider failed to load).
    ///
    /// Duplicate settlements for an already-settled index, out-of-range indices,
    /// and calls after completion are ignored and return `nil`.
    ///
    /// - Returns: The ordered array of non-nil URLs exactly once when the final
    ///   unsettled slot finishes (empty when every slot failed), or `nil` while
    ///   slots remain pending or the call was ignored.
    @discardableResult
    public mutating func resolve(index: Int, url: URL?) -> [URL]? {
        guard !hasCompleted else { return nil }
        guard slots.indices.contains(index) else { return nil }
        guard case .pending = slots[index] else { return nil }

        slots[index] = .resolved(url)
        settledCount += 1

        guard settledCount == totalCount else { return nil }
        hasCompleted = true
        return slots.compactMap { slot in
            guard case .resolved(let resolvedURL) = slot else { return nil }
            return resolvedURL
        }
    }
}
