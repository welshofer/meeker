import Foundation
import LocalAuthentication
import MeekerCore
import Observation

/// Manages optional Face ID / Touch ID / Optic ID privacy lock backed by Apple LocalAuthentication.
@MainActor
@Observable
final class BiometricLockManager {
    static let shared = BiometricLockManager()
    static let preferenceKey = "meeker.apple.biometricLockEnabled"

    private(set) var policy: BiometricLockPolicy
    private(set) var isAuthenticating = false
    private(set) var lastError: String?

    var isEnabled: Bool {
        policy.isEnabled
    }

    var isLocked: Bool {
        policy.isLocked
    }

    var biometryLabel: String {
        let context = LAContext()
        var error: NSError?
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
        switch context.biometryType {
        case .faceID: return "Face ID"
        case .touchID: return "Touch ID"
        case .opticID: return "Optic ID"
        default: return "Passcode"
        }
    }

    var biometrySymbol: String {
        let context = LAContext()
        var error: NSError?
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
        switch context.biometryType {
        case .faceID: return "faceid"
        case .touchID: return "touchid"
        case .opticID: return "opticid"
        default: return "lock.fill"
        }
    }

    private init() {
        let enabled = UserDefaults.standard.bool(forKey: Self.preferenceKey)
        self.policy = BiometricLockPolicy(isEnabled: enabled, graceIntervalSeconds: 5)
    }

    func setEnabled(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: Self.preferenceKey)
        policy.setEnabled(enabled)
        lastError = nil
    }

    func noteDidEnterBackground() {
        policy.noteBackgrounded()
    }

    func noteBecameActive() {
        policy.noteBecameActive()
        if policy.isLocked {
            Task { await authenticate() }
        }
    }

    func authenticate() async {
        guard policy.isLocked, !isAuthenticating else { return }
        isAuthenticating = true
        lastError = nil
        defer { isAuthenticating = false }

        let context = LAContext()
        context.localizedCancelTitle = "Cancel"
        var evalError: NSError?
        let authPolicy: LAPolicy = context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &evalError)
            ? .deviceOwnerAuthentication
            : .deviceOwnerAuthenticationWithBiometrics

        guard context.canEvaluatePolicy(authPolicy, error: &evalError) else {
            // Device has neither biometrics nor passcode configured — unlock safely so user is not trapped.
            policy.markUnlocked()
            return
        }

        do {
            let reason = "Unlock Meeker to view your private notes, projects, and tasks."
            let ok = try await context.evaluatePolicy(authPolicy, localizedReason: reason)
            if ok {
                policy.markUnlocked()
            }
        } catch {
            lastError = "Authentication cancelled. Tap Unlock to try again."
        }
    }
}
