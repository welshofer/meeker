import Foundation

public enum CapturePhase: String, Codable, Sendable, CaseIterable {
    case listening, analyzing, meeting, transcribing, paused, interrupted

    public init(meeting: Bool, analyzing: Bool, paused: Bool = false, interrupted: Bool = false) {
        if !meeting { self = analyzing ? .analyzing : .listening }
        else if interrupted { self = .interrupted }
        else if paused { self = .paused }
        else { self = analyzing ? .transcribing : .meeting }
    }

    public var isMeeting: Bool { self != .listening && self != .analyzing }
    public var suspended: Bool { self == .paused || self == .interrupted }
    public var title: String {
        switch self {
        case .meeting: "Meeting"
        case .transcribing: "Transcribing"
        case .listening: "Listening"
        case .analyzing: "Analyzing"
        case .paused: "Meeting paused"
        case .interrupted: "Audio interrupted"
        }
    }

    /// Distinct silhouettes keep the collapsed activity legible without color.
    public var symbolName: String {
        switch self {
        case .listening: "waveform"
        case .analyzing: "sparkles"
        case .meeting: "person.2.fill"
        case .transcribing: "text.bubble.fill"
        case .paused: "pause.fill"
        case .interrupted: "mic.slash.fill"
        }
    }

    public var compactTitle: String {
        switch self {
        case .paused: "Paused"
        case .interrupted: "Interrupted"
        default: title
        }
    }

    public var destination: URL {
        URL(string: isMeeting ? "meeker://capture" : "meeker://capture?action=stop")!
    }

    /// Limit the encoded payload even for URLs, long identifiers and complex emoji.
    public static func excerpt(_ transcript: String, allowed: Bool) -> (words: Int, text: String) {
        let words = transcript.split(whereSeparator: \.isWhitespace)
        guard allowed else { return (words.count, "") }
        let tail = words.suffix(12).joined(separator: " ")
        var remaining = 480
        var text = ""
        for character in tail.reversed() {
            remaining -= character.utf8.count
            guard remaining >= 0 else { break }
            text.insert(character, at: text.startIndex)
        }
        return (words.count, remaining < 0 ? "…" + text : text)
    }

    /// Rolling staleness horizon so SpringBoard / Dynamic Island never freezes indefinitely
    /// on "Listening…" if iOS terminates the process mid-recording.
    public func staleDate(at now: Date = .now) -> Date {
        now.addingTimeInterval(suspended ? 1_800 : 120)
    }

    /// Guards CoreGraphics Dynamic Island bar geometry against NaN / Infinite audio RMS samples.
    public static func clampedAudioLevel(_ level: Double, suspended: Bool) -> Double {
        guard !suspended, level.isFinite else { return 0 }
        return min(1.0, max(0.05, level))
    }
}

/// The system renders the timer between updates. Move the anchor only when
/// the meeting resumes so meter updates do not reset the fractional second.
public struct MeetingActivityClock: Sendable {
    public private(set) var start: Date?
    public private(set) var frozenSeconds: Int?
    public init() {}

    public mutating func update(elapsed: Int, suspended: Bool, now: Date) {
        if suspended {
            start = nil
            frozenSeconds = elapsed
        } else {
            if start == nil { start = now.addingTimeInterval(-Double(elapsed)) }
            frozenSeconds = nil
        }
    }

    public static func shouldResume(wasPaused: Bool, systemAllows: Bool) -> Bool {
        !wasPaused && systemAllows
    }
}

/// Timing is all the Lock Screen needs. Keep the reminder, title and account
/// out of both the attributes and the changing payload.
public struct FocusActivityState: Codable, Hashable, Sendable {
    public let start: Date
    public let duration: Int
    public let pausedSeconds: Int?

    public init(_ timer: FocusSessionState) {
        start = timer.startedAt
        duration = timer.totalDurationSeconds
        pausedSeconds = timer.pausedRemainingSeconds
    }

    public var interval: ClosedRange<Date> {
        start...start.addingTimeInterval(Double(max(0, duration)))
    }

    public var staleDate: Date? { pausedSeconds == nil ? interval.upperBound : nil }
    public static let destination = URL(string: "meeker://today?bucket=focus")!

    /// Whether Live Activity / WidgetKit timers need an hours column (`H:MM:SS`) instead of `MM:SS`.
    public var usesHours: Bool {
        if let pausedSeconds {
            return pausedSeconds >= 3600
        }
        return duration >= 3600
    }

    /// Bounded `0...1` completion ratio for paused or finished linear `ProgressView` rendering.
    public var clampedPausedProgress: Double {
        guard duration > 0 else { return 1.0 }
        let remaining = min(duration, max(0, pausedSeconds ?? 0))
        let ratio = Double(duration - remaining) / Double(duration)
        return min(1.0, max(0.0, ratio))
    }

    public enum Phase: Equatable, Sendable { case running, paused, finished }

    public func phase(stale: Bool, at now: Date = .now) -> Phase {
        if let pausedSeconds { return pausedSeconds > 0 ? .paused : .finished }
        return stale || now >= interval.upperBound ? .finished : .running
    }
}

/// Reconcile the extension's list with the app's one saved timer. A missing
/// activity can mean the person dismissed it. Only an explicit start may
/// request a new one, never restoration or an edit to an existing timer.
public struct FocusActivityPlan: Equatable, Sendable {
    public enum Change: Equatable, Sendable {
        case end(String)
        case update(String, FocusActivityState)
        case request(UUID, FocusActivityState)
    }

    public let changes: [Change]

    public init(
        existing: [(id: String, session: UUID, state: FocusActivityState)],
        current: FocusSessionState?, allowStart: Bool, now: Date = .now
    ) {
        var commands: [Change] = []
        var keptID: String?
        for activity in existing {
            guard let current, activity.session == current.id, keptID == nil else {
                commands.append(.end(activity.id))
                continue
            }
            keptID = activity.id
            let next = FocusActivityState(current)
            if activity.state != next { commands.append(.update(activity.id, next)) }
        }
        if keptID == nil, allowStart, let current, !current.isFinished(at: now) {
            commands.append(.request(current.id, FocusActivityState(current)))
        }
        changes = commands
    }
}

#if canImport(ActivityKit) && os(iOS)
import ActivityKit

public struct MeekerFocusAttributes: ActivityAttributes, Sendable {
    public typealias ContentState = FocusActivityState
    public let sessionID: UUID
    public init(sessionID: UUID) { self.sessionID = sessionID }
}

/// Live Activity & Dynamic Island state shown while Meeker is capturing spoken thoughts.
public struct MeekerCaptureAttributes: ActivityAttributes, Sendable {
    public struct ContentState: Codable, Hashable, Sendable {
        public var transcriptPreview: String
        public var wordCount: Int
        public var detectedActionsCount: Int
        public var isAnalyzing: Bool
        public var audioLevel: Double
        public var statusPhase: String
        public var phase: CapturePhase?
        public var elapsedAtPause: Int?
        public var timerStart: Date?

        public var displayPhase: CapturePhase {
            phase ?? (isAnalyzing ? .analyzing : .listening)
        }

        public init(
            transcriptPreview: String = "Listening...",
            wordCount: Int = 0,
            detectedActionsCount: Int = 0,
            isAnalyzing: Bool = false,
            audioLevel: Double = 0.25,
            statusPhase: String = "Listening"
        ) {
            self.transcriptPreview = transcriptPreview
            self.wordCount = wordCount
            self.detectedActionsCount = detectedActionsCount
            self.isAnalyzing = isAnalyzing
            self.audioLevel = audioLevel
            self.statusPhase = statusPhase
        }
    }

    public var sessionId: String
    public var startedAt: Date

    public init(sessionId: String, startedAt: Date = Date()) {
        self.sessionId = sessionId
        self.startedAt = startedAt
    }
}
#endif
