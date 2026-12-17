import Foundation

/// A transport snapshot intentionally has no title, file URL, transcript or
/// report identifier. The session ID is local to one playback attempt.
public struct ReportPlayback: Equatable, Sendable {
    public static let title = "Meeker audio"
    public static let skipInterval: TimeInterval = 15

    public let sessionID: UUID
    public let duration: TimeInterval
    public let elapsed: TimeInterval
    public let rate: Double

    public init(sessionID: UUID, duration: TimeInterval, elapsed: TimeInterval, rate: Double, playing: Bool) {
        self.sessionID = sessionID
        self.duration = duration.isFinite ? max(0, duration) : 0
        self.elapsed = elapsed.isFinite ? min(self.duration, max(0, elapsed)) : 0
        self.rate = playing ? (rate.isFinite && rate > 0 ? rate : 1) : 0
    }

    public enum Command: Equatable, Sendable {
        case play, pause, toggle, forward, backward, stop
        case seek(TimeInterval)
    }

    /// Accept only the session that installed the handler. A delayed toggle
    /// from an accessory must never start playback of its replacement.
    public func resolve(_ input: Command, from session: UUID) -> Command? {
        guard session == sessionID else { return nil }
        switch input {
        case .toggle: return rate > 0 ? .pause : .play
        case .forward: return .seek(min(duration, elapsed + Self.skipInterval))
        case .backward: return .seek(max(0, elapsed - Self.skipInterval))
        case .seek(let time): return time.isFinite ? .seek(max(0, min(duration, time))) : nil
        case .play, .pause, .stop: return input
        }
    }
}
