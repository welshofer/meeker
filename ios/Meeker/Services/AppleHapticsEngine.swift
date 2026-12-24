#if canImport(CoreHaptics) && !targetEnvironment(macCatalyst)
import CoreHaptics
#endif
import Foundation
import MeekerCore

/// Plays custom Apple CoreHaptics Taptic Engine signatures on supported iPhones
/// while gracefully skipping on iPads and Macs without haptic actuators.
@MainActor
final class AppleHapticsEngine {
    static let shared = AppleHapticsEngine()

    #if canImport(CoreHaptics) && !targetEnvironment(macCatalyst)
    private var engine: CHHapticEngine?
    private var supportsHaptics: Bool { CHHapticEngine.capabilitiesForHardware().supportsHaptics }

    func play(_ signature: AppleHapticSignature) {
        guard AppleHapticSignature.shouldPlay(
            hapticsEnabled: MeekerHaptics.isEnabled,
            hardwareSupportsHaptics: supportsHaptics
        ) else {
            if !MeekerHaptics.isEnabled { stopEngine() }
            return
        }
        do {
            let hapticEngine = try prepareEngineIfNeeded()
            let events = signature.pulses.map { pulse in
                CHHapticEvent(
                    eventType: .hapticTransient,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: pulse.intensity),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: pulse.sharpness)
                    ],
                    relativeTime: pulse.relativeTime
                )
            }
            let pattern = try CHHapticPattern(events: events, parameters: [])
            let player = try hapticEngine.makePlayer(with: pattern)
            try player.start(atTime: CHHapticTimeImmediate)
        } catch {
            engine = nil
        }
    }

    func stopEngine() {
        engine?.stop(completionHandler: nil)
        engine = nil
    }

    private func prepareEngineIfNeeded() throws -> CHHapticEngine {
        if let existing = engine {
            try? existing.start()
            return existing
        }
        let created = try CHHapticEngine()
        created.isAutoShutdownEnabled = true
        created.resetHandler = { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard AppleHapticSignature.shouldPlay(
                    hapticsEnabled: MeekerHaptics.isEnabled,
                    hardwareSupportsHaptics: self.supportsHaptics
                ) else {
                    self.stopEngine()
                    return
                }
                try? self.engine?.start()
            }
        }
        created.stoppedHandler = { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.engine = nil
            }
        }
        try created.start()
        engine = created
        return created
    }
    #else
    func play(_ signature: AppleHapticSignature) {}
    func stopEngine() {}
    #endif
}
