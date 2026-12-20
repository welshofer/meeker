import Foundation
import Testing
@testable import MeekerCore

struct AppleDeviceIntelligenceTests {
    @Test func biometricLockPolicyEnforcesGracePeriodAndUnlocksCleanly() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        var disabled = BiometricLockPolicy(isEnabled: false)
        #expect(!disabled.isLocked)
        disabled.noteBackgrounded(at: t0)
        disabled.noteBecameActive(at: t0.addingTimeInterval(300))
        #expect(!disabled.isLocked)

        var enabled = BiometricLockPolicy(isEnabled: true, graceIntervalSeconds: 5)
        #expect(enabled.isLocked)
        enabled.markUnlocked()
        #expect(!enabled.isLocked)

        // Returning within grace window keeps unlocked.
        enabled.noteBackgrounded(at: t0)
        enabled.noteBecameActive(at: t0.addingTimeInterval(2))
        #expect(!enabled.isLocked)

        // Returning past grace window re-locks.
        enabled.noteBackgrounded(at: t0)
        enabled.noteBecameActive(at: t0.addingTimeInterval(10))
        #expect(enabled.isLocked)

        enabled.setEnabled(false)
        #expect(!enabled.isLocked)
    }
}
