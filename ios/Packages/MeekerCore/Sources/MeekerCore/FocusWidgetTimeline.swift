import Foundation

/// Pure WidgetKit Smart Stack relevance metadata (score clamped to `0...100`, non-negative finite `duration`).
public struct WidgetRelevance: Equatable, Sendable {
    public static let none = WidgetRelevance(score: 0, duration: 0)

    public let score: Float
    public let duration: TimeInterval

    public init(score: Float, duration: TimeInterval) {
        let safeScore = score.isFinite ? min(100, max(0, score)) : 0
        let safeDuration = duration.isFinite ? max(0, duration) : 0
        self.score = safeScore
        self.duration = safeScore > 0 ? safeDuration : 0
    }
}

/// Only the clock crosses into WidgetKit. The system animates between the
/// current entry and the finish line without waking the extension every second.
public struct FocusWidgetTimeline: Sendable {
    public static let kind = "MeekerFocusWidget"
    public static let controlKind = "com.meeker.control.focustimer"

    public struct Moment: Equatable, Sendable {
        public let date: Date
        public let timing: FocusActivityState?

        public var phase: FocusActivityState.Phase? {
            timing?.phase(stale: false, at: date)
        }

        public var destination: URL {
            timing == nil ? URL(string: "meeker://today?bucket=tasks")! : FocusActivityState.destination
        }

        public var completionFraction: Double {
            guard let timing, timing.duration > 0 else { return 0 }
            switch phase {
            case .finished:
                return 1
            case .paused:
                let remaining = Double(timing.pausedSeconds ?? 0)
                return min(1, max(0, (Double(timing.duration) - remaining) / Double(timing.duration)))
            case .running:
                let elapsed = date.timeIntervalSince(timing.interval.lowerBound)
                return min(1, max(0, elapsed / Double(timing.duration)))
            case nil:
                return 0
            }
        }

        public var inlineStatus: String {
            switch phase {
            case .running: "Focusing"
            case .paused: "Focus paused"
            case .finished: "Focus complete"
            case nil: "Meeker Focus"
            }
        }

        /// Smart Stack priority for this Focus timeline moment.
        /// Running sprints take top priority for their remaining duration; recently completed
        /// sprints stay surfaced for a 10-minute wrap-up window; idle or stale timers decay to zero.
        public var smartStackRelevance: WidgetRelevance {
            guard let timing else { return .none }
            switch phase {
            case .running:
                let remaining = max(0, timing.interval.upperBound.timeIntervalSince(date))
                guard remaining > 0 else { return .none }
                return WidgetRelevance(score: 100, duration: remaining)
            case .paused:
                return WidgetRelevance(score: 55, duration: 1800)
            case .finished:
                guard timing.pausedSeconds == nil else { return .none }
                let elapsedSinceFinish = date.timeIntervalSince(timing.interval.upperBound)
                guard elapsedSinceFinish >= 0 else { return .none }
                let remainingWindow = 600 - elapsedSinceFinish
                guard remainingWindow > 0 else { return .none }
                return WidgetRelevance(score: 80, duration: remainingWindow)
            case nil:
                return .none
            }
        }
    }

    public let moments: [Moment]
    public let refreshDate: Date

    public init(_ timing: FocusActivityState?, now: Date = .now) {
        let first = Moment(date: now, timing: timing)
        if let finish = timing?.staleDate, finish > now {
            moments = [first, Moment(date: finish, timing: timing)]
        } else {
            moments = [first]
        }
        // The app requests a targeted reload on timer edits. Periodically
        // recheck local state in case a reload was missed or throttled.
        refreshDate = now.addingTimeInterval(timing == nil ? 3600 : 1800)
    }
}
