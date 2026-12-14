import Foundation

/// Immutable, deterministic Pomodoro / focus sprint timer state for executing a Meeker task.
public struct FocusSessionState: Equatable, Sendable {
    public let itemId: String
    public let itemTitle: String
    public let totalDurationSeconds: Int
    public let startedAt: Date
    public let pausedRemainingSeconds: Int?

    public init(
        itemId: String,
        itemTitle: String,
        durationSeconds: Int = 25 * 60,
        startedAt: Date = Date(),
        pausedRemainingSeconds: Int? = nil
    ) {
        self.itemId = itemId
        self.itemTitle = itemTitle
        self.totalDurationSeconds = max(60, durationSeconds)
        self.startedAt = startedAt
        self.pausedRemainingSeconds = pausedRemainingSeconds
    }

    public var isPaused: Bool {
        pausedRemainingSeconds != nil
    }

    public func remainingSeconds(at now: Date = Date()) -> Int {
        if let paused = pausedRemainingSeconds {
            return max(0, paused)
        }
        let elapsed = max(0, Int(now.timeIntervalSince(startedAt)))
        return max(0, totalDurationSeconds - elapsed)
    }

    public func isFinished(at now: Date = Date()) -> Bool {
        remainingSeconds(at: now) == 0
    }

    public func progress(at now: Date = Date()) -> Double {
        let rem = remainingSeconds(at: now)
        guard totalDurationSeconds > 0 else { return 1.0 }
        let ratio = 1.0 - (Double(rem) / Double(totalDurationSeconds))
        return min(1.0, max(0.0, ratio))
    }

    public func formattedRemaining(at now: Date = Date()) -> String {
        let rem = remainingSeconds(at: now)
        return String(format: "%02d:%02d", rem / 60, rem % 60)
    }

    public func paused(at now: Date = Date()) -> FocusSessionState {
        guard !isPaused else { return self }
        return FocusSessionState(
            itemId: itemId,
            itemTitle: itemTitle,
            durationSeconds: totalDurationSeconds,
            startedAt: startedAt,
            pausedRemainingSeconds: remainingSeconds(at: now)
        )
    }

    public func resumed(at now: Date = Date()) -> FocusSessionState {
        guard let rem = pausedRemainingSeconds else { return self }
        let elapsed = max(0, totalDurationSeconds - rem)
        return FocusSessionState(
            itemId: itemId,
            itemTitle: itemTitle,
            durationSeconds: totalDurationSeconds,
            startedAt: now.addingTimeInterval(-TimeInterval(elapsed)),
            pausedRemainingSeconds: nil
        )
    }

    public func extended(bySeconds extra: Int, at now: Date = Date()) -> FocusSessionState {
        let clampedExtra = max(60, extra)
        if let paused = pausedRemainingSeconds {
            return FocusSessionState(
                itemId: itemId,
                itemTitle: itemTitle,
                durationSeconds: totalDurationSeconds + clampedExtra,
                startedAt: startedAt,
                pausedRemainingSeconds: paused + clampedExtra
            )
        }
        let rem = remainingSeconds(at: now)
        let newTotal = totalDurationSeconds + clampedExtra
        let elapsed = max(0, newTotal - (rem + clampedExtra))
        return FocusSessionState(
            itemId: itemId,
            itemTitle: itemTitle,
            durationSeconds: newTotal,
            startedAt: now.addingTimeInterval(-TimeInterval(elapsed)),
            pausedRemainingSeconds: nil
        )
    }
}
