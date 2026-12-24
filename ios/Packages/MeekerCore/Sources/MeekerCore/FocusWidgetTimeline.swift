import Foundation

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
