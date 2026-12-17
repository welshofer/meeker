import Foundation

/// Immutable, deterministic Pomodoro / focus sprint timer state for executing a Meeker task.
public struct FocusSessionState: Equatable, Sendable, Identifiable {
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
        self.id = id
        self.itemId = itemId
        self.itemTitle = itemTitle
        self.totalDurationSeconds = max(60, durationSeconds)
        self.startedAt = startedAt
        self.pausedRemainingSeconds = pausedRemainingSeconds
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
        let clampedExtra = max(60, extra)
        if let paused = pausedRemainingSeconds {
            return FocusSessionState(
                itemId: itemId,
                itemTitle: itemTitle,
                durationSeconds: totalDurationSeconds + clampedExtra,
                startedAt: startedAt,
                pausedRemainingSeconds: paused + clampedExtra,
                id: id, alertEnabled: alertEnabled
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
