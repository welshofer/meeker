import Foundation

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
