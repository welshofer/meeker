import Foundation
#if canImport(NaturalLanguage)
import NaturalLanguage
#endif

/// Deterministic lock state machine for Apple LocalAuthentication (Face ID / Touch ID / Optic ID).
public struct BiometricLockPolicy: Equatable, Sendable {
    public var isEnabled: Bool
    public var graceIntervalSeconds: TimeInterval
    public private(set) var isLocked: Bool
    public private(set) var backgroundedAt: Date?

    public init(isEnabled: Bool, graceIntervalSeconds: TimeInterval = 5, startLocked: Bool? = nil) {
        self.isEnabled = isEnabled
        self.graceIntervalSeconds = max(0, graceIntervalSeconds)
        self.isLocked = startLocked ?? isEnabled
    }

    public mutating func noteBackgrounded(at now: Date = Date()) {
        guard isEnabled else {
            isLocked = false
            backgroundedAt = nil
            return
        }
        backgroundedAt = now
    }

    public mutating func noteBecameActive(at now: Date = Date()) {
        guard isEnabled else {
            isLocked = false
            backgroundedAt = nil
            return
        }
        if let leftAt = backgroundedAt, now.timeIntervalSince(leftAt) >= graceIntervalSeconds {
            isLocked = true
        }
        backgroundedAt = nil
    }

    public mutating func markUnlocked() {
        isLocked = false
        backgroundedAt = nil
    }

    public mutating func setEnabled(_ enabled: Bool) {
        isEnabled = enabled
        if !enabled {
            isLocked = false
            backgroundedAt = nil
        }
    }
}

/// Formats and filters on-device Apple Vision `VNRecognizeTextRequest` line observations.
public enum AppleVisionOCRFormatter {
    public struct Observation: Equatable, Sendable {
        public let text: String
        public let confidence: Float

        public init(text: String, confidence: Float) {
            self.text = text
            self.confidence = confidence
        }
    }

    public static let minimumConfidence: Float = 0.25
    public static let maxCharacters = 24_000

    public static func format(_ observations: [Observation]) -> String {
        let lines = observations.compactMap { obs -> String? in
            guard obs.confidence.isFinite, obs.confidence >= minimumConfidence else { return nil }
            let trimmed = obs.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        guard !lines.isEmpty else { return "" }
        let joined = lines.joined(separator: "\n")
        if joined.count <= maxCharacters {
            return joined
        }
        return String(joined.prefix(maxCharacters))
    }
}
