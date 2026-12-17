import Foundation

/// Only the clock crosses into WidgetKit. The system animates between the
/// current entry and the finish line without waking the extension every second.
public struct FocusWidgetTimeline: Sendable {
    public static let kind = "MeekerFocusWidget"

    public struct Moment: Equatable, Sendable {
        public let date: Date
        public let timing: FocusActivityState?

        public var phase: FocusActivityState.Phase? {
            timing?.phase(stale: false, at: date)
        }

        public var destination: URL {
            timing == nil ? URL(string: "meeker://today?bucket=tasks")! : FocusActivityState.destination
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
