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
