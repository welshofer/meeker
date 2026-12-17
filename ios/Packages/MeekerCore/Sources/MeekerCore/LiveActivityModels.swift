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

#if canImport(ActivityKit) && os(iOS)
import ActivityKit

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
