import Foundation

/// Immutable, deterministic Pomodoro / focus sprint timer state for executing a Meeker task.
public struct FocusSessionState: Equatable, Sendable, Identifiable {
    /// Upper bound for any focus sprint (24 hours), safely below `FocusCheckpoint`'s `Int32.max` limit.
    public static let maxDurationSeconds = 24 * 60 * 60

    public let id: UUID
    public let itemId: String
    public let itemTitle: String
    public let totalDurationSeconds: Int
    public let startedAt: Date
    public let pausedRemainingSeconds: Int?
    public let alertEnabled: Bool

    public init(
        itemId: String,
        itemTitle: String,
        durationSeconds: Int = 25 * 60,
        startedAt: Date = Date(),
        pausedRemainingSeconds: Int? = nil,
        id: UUID = UUID(),
        alertEnabled: Bool = false
    ) {
        let clampedTotal = min(Self.maxDurationSeconds, max(60, durationSeconds))
        self.id = id
        self.itemId = itemId
        self.itemTitle = itemTitle
        self.totalDurationSeconds = clampedTotal
        self.startedAt = startedAt
        self.pausedRemainingSeconds = pausedRemainingSeconds.map { min(clampedTotal, max(0, $0)) }
        self.alertEnabled = alertEnabled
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
        if rem >= 3600 {
            let hours = rem / 3600
            let minutes = (rem % 3600) / 60
            let seconds = rem % 60
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%02d:%02d", rem / 60, rem % 60)
    }

    public func withFinishAlert(_ enabled: Bool) -> FocusSessionState {
        FocusSessionState(
            itemId: itemId, itemTitle: itemTitle, durationSeconds: totalDurationSeconds,
            startedAt: startedAt, pausedRemainingSeconds: pausedRemainingSeconds, id: id, alertEnabled: enabled
        )
    }

    public func paused(at now: Date = Date()) -> FocusSessionState {
        guard !isPaused else { return self }
        return FocusSessionState(
            itemId: itemId,
            itemTitle: itemTitle,
            durationSeconds: totalDurationSeconds,
            startedAt: startedAt,
            pausedRemainingSeconds: remainingSeconds(at: now),
            id: id, alertEnabled: alertEnabled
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
            pausedRemainingSeconds: nil,
            id: id, alertEnabled: alertEnabled
        )
    }

    public func extended(bySeconds extra: Int, at now: Date = Date()) -> FocusSessionState {
        let remainingRoom = max(0, Self.maxDurationSeconds - totalDurationSeconds)
        let appliedExtra = min(max(60, extra), remainingRoom)
        guard appliedExtra > 0 else { return self }
        let newTotal = totalDurationSeconds + appliedExtra
        if let paused = pausedRemainingSeconds {
            let nextPaused = min(newTotal, max(0, paused) + appliedExtra)
            return FocusSessionState(
                itemId: itemId,
                itemTitle: itemTitle,
                durationSeconds: newTotal,
                startedAt: startedAt,
                pausedRemainingSeconds: nextPaused,
                id: id, alertEnabled: alertEnabled
            )
        }
        let rem = remainingSeconds(at: now)
        let nextRemaining = min(newTotal, rem + appliedExtra)
        let elapsed = max(0, newTotal - nextRemaining)
        return FocusSessionState(
            itemId: itemId,
            itemTitle: itemTitle,
            durationSeconds: newTotal,
            startedAt: now.addingTimeInterval(-TimeInterval(elapsed)),
            pausedRemainingSeconds: nil,
            id: id, alertEnabled: alertEnabled
        )
    }
}

/// Local timing metadata. Resolve the title from the current reminder so a
/// rename takes effect immediately and a removed reminder cannot reappear.
public struct FocusCheckpoint: Codable, Equatable, Sendable {
    public let id: UUID
    private let accountID: String
    private let itemID: String
    private let startedAt: Date
    private let duration: Int
    private let pausedSeconds: Int?
    private let alertEnabled: Bool?

    public init(_ session: FocusSessionState, accountID: String) {
        id = session.id
        self.accountID = accountID
        itemID = session.itemId
        startedAt = session.startedAt
        duration = session.totalDurationSeconds
        pausedSeconds = session.pausedRemainingSeconds
        // Keep disabled checkpoints equivalent to records written before this field existed.
        alertEnabled = session.alertEnabled ? true : nil
    }

    public func restore(accountID current: String, actions: [ActionItem]) -> FocusSessionState? {
        guard current == accountID, !itemID.isEmpty, !accountID.isEmpty,
              (60...Int(Int32.max)).contains(duration),
              (Date.distantPast...Date.distantFuture).contains(startedAt),
              pausedSeconds.map({ (0...duration).contains($0) }) ?? true else { return nil }
        var matches = actions.lazy.filter { $0.id == itemID }.makeIterator()
        guard let task = matches.next(), matches.next() == nil,
              task.kind == .task, task.status == .created,
              task.userId == current || task.userId == "local" else { return nil }
        return FocusSessionState(
            itemId: itemID, itemTitle: task.title, durationSeconds: duration,
            startedAt: startedAt, pausedRemainingSeconds: pausedSeconds, id: id, alertEnabled: alertEnabled ?? false
        )
    }
}
