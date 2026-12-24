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
    private(set) var biometryType: LABiometryType = .none
    @ObservationIgnored private var biometryProbePolicy = BiometryProbePolicy()
    private var deepLinkDispatcher: (@MainActor (URL) -> Void)?
    private var lockStateObserver: (@MainActor (Bool) -> Void)?

    var isEnabled: Bool {
        policy.isEnabled
    }

    var isLocked: Bool {
        policy.isLocked
    }

    var shouldAllowCommands: Bool {
        policy.shouldAllowCommands
    }

    var pendingDeepLink: URL? {
        policy.pendingDeepLink
    }

    var biometryLabel: String {
        switch biometryType {
        case .faceID: return "Face ID"
        case .touchID: return "Touch ID"
        case .opticID: return "Optic ID"
        default: return "Passcode"
        }
    }

    var biometrySymbol: String {
        switch biometryType {
        case .faceID: return "faceid"
        case .touchID: return "touchid"
        case .opticID: return "opticid"
        default: return "lock.fill"
        }
    }

    private func refreshBiometryType(force: Bool = false) {
        guard biometryProbePolicy.shouldProbe(force: force) else { return }
        let context = LAContext()
        var error: NSError?
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
        if biometryType != context.biometryType {
            biometryType = context.biometryType
        }
    }

    private var sharedDefaults: UserDefaults? {
        UserDefaults(suiteName: SharedStore.resolvedAppGroupIdentifier())
    }

    private init() {
        let shared = UserDefaults(suiteName: SharedStore.resolvedAppGroupIdentifier())
        let enabled = BiometricLockPreferenceStore.load(standard: .standard, shared: shared)
        self.policy = BiometricLockPolicy(isEnabled: enabled, graceIntervalSeconds: 5)
        refreshBiometryType()
    }

    func setLockStateObserver(_ observer: @escaping @MainActor (Bool) -> Void) {
        lockStateObserver = observer
        observer(policy.isLocked)
    }

    private func notifyLockStateIfChanged(from previousLocked: Bool) {
        if policy.isLocked != previousLocked {
            lockStateObserver?(policy.isLocked)
        }
    }

    func bindDeepLinkDispatcher(_ dispatcher: @escaping @MainActor (URL) -> Void) {
        deepLinkDispatcher = dispatcher
        drainPendingDeepLinkIfUnlocked()
    }

    /// Dispatches `url` immediately when unlocked (after checking grace expiry),
    /// or queues it in `policy` until authentication succeeds.
    func dispatchOrQueueDeepLink(_ url: URL, fallback: (@MainActor (URL) -> Void)? = nil) {
        let wasLocked = policy.isLocked
        let allowed = policy.routeOrQueueDeepLink(url)
        notifyLockStateIfChanged(from: wasLocked)
        guard let allowed else { return }
        if let dispatcher = deepLinkDispatcher ?? fallback {
            dispatcher(allowed)
        }
    }

    private func drainPendingDeepLinkIfUnlocked() {
        guard let dispatcher = deepLinkDispatcher,
              let pending = policy.takePendingDeepLink() else { return }
        dispatcher(pending)
    }

    private func applyEnabled(_ enabled: Bool) {
        let wasLocked = policy.isLocked
        BiometricLockPreferenceStore.save(enabled, standard: .standard, shared: sharedDefaults)
        policy.setEnabled(enabled)
        lastError = nil
        notifyLockStateIfChanged(from: wasLocked)
    }

    func shouldAllowBackgroundMutation(at now: Date = Date()) -> Bool {
        let wasLocked = policy.isLocked
        let allowed = policy.shouldAllowBackgroundMutation(at: now)
        notifyLockStateIfChanged(from: wasLocked)
        return allowed
    }

    /// Enabling lock takes effect immediately; disabling requires biometric/passcode authentication
    /// whenever the device supports local authentication.
    @discardableResult
    func setEnabledWithAuthentication(_ enabled: Bool) async -> Bool {
        if enabled {
            applyEnabled(true)
            return true
        }
        guard policy.requiresAuthenticationToDisable else {
            applyEnabled(false)
            return true
        }
        guard !isAuthenticating else { return false }
        isAuthenticating = true
        lastError = nil
        defer { isAuthenticating = false }

        let context = LAContext()
        context.localizedCancelTitle = "Cancel"
        var evalError: NSError?
        let authPolicy: LAPolicy = context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &evalError)
            ? .deviceOwnerAuthentication
            : .deviceOwnerAuthenticationWithBiometrics

        let supportsAuth = context.canEvaluatePolicy(authPolicy, error: &evalError)
        biometryType = context.biometryType
        guard supportsAuth else {
            if policy.canDisable(authenticated: false, deviceSupportsAuthentication: false) {
                applyEnabled(false)
                return true
            }
            return false
        }

        do {
            let reason = "Authenticate with \(biometryLabel) to turn off Meeker app lock."
            let ok = try await context.evaluatePolicy(authPolicy, localizedReason: reason)
            if policy.canDisable(authenticated: ok, deviceSupportsAuthentication: true) {
                applyEnabled(false)
                return true
            }
            return false
        } catch {
            lastError = "Authentication required to turn off \(biometryLabel) lock."
            return false
        }
    }

    func noteDidEnterBackground() {
        biometryProbePolicy.noteDidEnterBackground()
        policy.noteBackgrounded()
    }

    func noteWillEnterForeground() {
        refreshBiometryType()
        let wasLocked = policy.isLocked
        policy.noteWillEnterForeground()
        notifyLockStateIfChanged(from: wasLocked)
    }

    func noteBecameActive() {
        refreshBiometryType()
        let wasLocked = policy.isLocked
        policy.noteBecameActive()
        notifyLockStateIfChanged(from: wasLocked)
        if policy.consumeAutoPromptIfNeeded() {
            Task { await authenticate() }
        } else if !policy.isLocked {
            drainPendingDeepLinkIfUnlocked()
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

        let canAuth = context.canEvaluatePolicy(authPolicy, error: &evalError)
        biometryType = context.biometryType
        guard canAuth else {
            // Device has neither biometrics nor passcode configured — unlock safely so user is not trapped.
            let wasLocked = policy.isLocked
            policy.markUnlocked()
            notifyLockStateIfChanged(from: wasLocked)
            drainPendingDeepLinkIfUnlocked()
            return
        }

        do {
            let reason = "Unlock Meeker to view your private notes, projects, and tasks."
            let ok = try await context.evaluatePolicy(authPolicy, localizedReason: reason)
            if ok {
                let wasLocked = policy.isLocked
                policy.markUnlocked()
                notifyLockStateIfChanged(from: wasLocked)
                drainPendingDeepLinkIfUnlocked()
            }
        } catch {
            lastError = "Authentication cancelled. Tap Unlock to try again."
        }
    }
}
