import Foundation
import Testing
#if canImport(CoreGraphics) && canImport(ImageIO) && canImport(UniformTypeIdentifiers)
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
#endif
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

    @Test func biometricLockPolicyGatesDeepLinksCommandsAndDisableAuthentication() throws {
        let settingsURL = try #require(URL(string: "meeker://settings"))
        let liveURL = try #require(URL(string: "meeker://capture?action=live"))

        var policy = BiometricLockPolicy(isEnabled: true, graceIntervalSeconds: 5)
        #expect(policy.isLocked)
        #expect(!policy.shouldAllowCommands)
        #expect(policy.requiresAuthenticationToDisable)
        #expect(!policy.canDisable(authenticated: false, deviceSupportsAuthentication: true))
        #expect(policy.canDisable(authenticated: true, deviceSupportsAuthentication: true))
        #expect(policy.canDisable(authenticated: false, deviceSupportsAuthentication: false))

        // While locked, deep links queue (latest wins) and are never dispatched or popped.
        #expect(policy.routeOrQueueDeepLink(settingsURL) == nil)
        #expect(policy.pendingDeepLink == settingsURL)
        #expect(policy.takePendingDeepLink() == nil)
        #expect(policy.routeOrQueueDeepLink(liveURL) == nil)
        #expect(policy.pendingDeepLink == liveURL)

        // Unlocking enables commands and yields the queued deep link exactly once.
        policy.markUnlocked()
        #expect(policy.shouldAllowCommands)
        #expect(policy.takePendingDeepLink() == liveURL)
        #expect(policy.takePendingDeepLink() == nil)
        #expect(policy.pendingDeepLink == nil)

        // Once unlocked, deep links pass straight through without queuing.
        #expect(policy.routeOrQueueDeepLink(settingsURL) == settingsURL)
        #expect(policy.pendingDeepLink == nil)

        // Duplicate background callbacks keep the earliest timestamp for grace enforcement.
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        policy.noteBackgrounded(at: t0)
        policy.noteBackgrounded(at: t0.addingTimeInterval(4))
        policy.noteBecameActive(at: t0.addingTimeInterval(6))
        #expect(policy.isLocked)

        // Warm-wake deep link arriving after grace expiry (before noteBecameActive) locks and queues immediately.
        policy.markUnlocked()
        policy.noteBackgrounded(at: t0)
        #expect(policy.routeOrQueueDeepLink(settingsURL, at: t0.addingTimeInterval(10)) == nil)
        #expect(policy.isLocked)
        #expect(policy.pendingDeepLink == settingsURL)
        #expect(policy.needsAutoPrompt)

        // Warm-wake deep link within grace period passes straight through without locking.
        policy.markUnlocked()
        #expect(policy.takePendingDeepLink() == settingsURL)
        policy.noteBackgrounded(at: t0)
        #expect(policy.routeOrQueueDeepLink(liveURL, at: t0.addingTimeInterval(2)) == liveURL)
        #expect(!policy.isLocked)

        // willEnterForeground enforces grace expiry before .foregroundInactive callbacks.
        policy.noteWillEnterForeground(at: t0.addingTimeInterval(10))
        #expect(policy.isLocked)
        #expect(policy.needsAutoPrompt)

        // Auto-prompt fires at most once per lock episode so cancelling CoreAuthUI (.inactive -> .active) never loops.
        let firstPrompt = policy.consumeAutoPromptIfNeeded()
        #expect(firstPrompt)
        let secondPrompt = policy.consumeAutoPromptIfNeeded()
        #expect(!secondPrompt)
        policy.noteBecameActive(at: t0.addingTimeInterval(12))
        #expect(policy.isLocked)
        let afterCancelActive = policy.consumeAutoPromptIfNeeded()
        #expect(!afterCancelActive)

        // Backgrounding while locked and returning re-arms auto-prompt once.
        policy.noteBackgrounded(at: t0.addingTimeInterval(15))
        policy.noteBecameActive(at: t0.addingTimeInterval(16))
        #expect(policy.isLocked)
        let rearmedPrompt = policy.consumeAutoPromptIfNeeded()
        #expect(rearmedPrompt)
        let rearmedRepeat = policy.consumeAutoPromptIfNeeded()
        #expect(!rearmedRepeat)

        // Disabling lock clears pending routes and allows commands.
        #expect(policy.routeOrQueueDeepLink(settingsURL, at: t0.addingTimeInterval(17)) == nil)
        policy.setEnabled(false)
        #expect(!policy.isLocked)
        #expect(policy.shouldAllowCommands)
        #expect(!policy.requiresAuthenticationToDisable)
        #expect(policy.pendingDeepLink == nil)
        #expect(!policy.needsAutoPrompt)
    }

    @Test func biometricLockPolicyBackgroundMutationEnforcesGraceExpiry() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)

        var lockedAtLaunch = BiometricLockPolicy(isEnabled: true, graceIntervalSeconds: 5)
        let allowedAtLaunch = lockedAtLaunch.shouldAllowBackgroundMutation(at: t0)
        #expect(!allowedAtLaunch)

        lockedAtLaunch.markUnlocked()
        let allowedUnlocked = lockedAtLaunch.shouldAllowBackgroundMutation(at: t0)
        #expect(allowedUnlocked)

        // Backgrounding within grace still permits background quick action.
        lockedAtLaunch.noteBackgrounded(at: t0)
        let allowedInGrace = lockedAtLaunch.shouldAllowBackgroundMutation(at: t0.addingTimeInterval(3))
        #expect(allowedInGrace)
        #expect(!lockedAtLaunch.isLocked)

        // Past grace expiry, background quick action is denied and policy transitions to locked.
        let allowedPastGrace = lockedAtLaunch.shouldAllowBackgroundMutation(at: t0.addingTimeInterval(8))
        #expect(!allowedPastGrace)
        #expect(lockedAtLaunch.isLocked)

        // Negative control: disabled biometric lock always permits background mutations.
        var disabled = BiometricLockPolicy(isEnabled: false, graceIntervalSeconds: 5)
        disabled.noteBackgrounded(at: t0)
        let allowedDisabled = disabled.shouldAllowBackgroundMutation(at: t0.addingTimeInterval(120))
        #expect(allowedDisabled)
    }

    @Test func biometricLockPreferenceStoreMirrorsAndMigratesToAppGroup() throws {
        let stdSuite = "meeker.test.biometric.std.\(UUID().uuidString)"
        let sharedSuite = "meeker.test.biometric.shared.\(UUID().uuidString)"
        let standard = try #require(UserDefaults(suiteName: stdSuite))
        let shared = try #require(UserDefaults(suiteName: sharedSuite))
        defer {
            standard.removePersistentDomain(forName: stdSuite)
            shared.removePersistentDomain(forName: sharedSuite)
        }

        // Legacy install: only standard has true -> load migrates into shared.
        standard.set(true, forKey: BiometricLockPreferenceStore.key)
        #expect(!BiometricLockPreferenceStore.isEnabledInAppGroup(suiteName: sharedSuite))
        #expect(BiometricLockPreferenceStore.load(standard: standard, shared: shared) == true)
        #expect(BiometricLockPreferenceStore.isEnabledInAppGroup(suiteName: sharedSuite) == true)

        // Disabling updates both suites so stale true is never revived.
        BiometricLockPreferenceStore.save(false, standard: standard, shared: shared)
        #expect(BiometricLockPreferenceStore.load(standard: standard, shared: shared) == false)
        #expect(BiometricLockPreferenceStore.isEnabledInAppGroup(suiteName: sharedSuite) == false)

        // Negative control: fresh defaults without key report disabled.
        shared.removeObject(forKey: BiometricLockPreferenceStore.key)
        standard.removeObject(forKey: BiometricLockPreferenceStore.key)
        #expect(BiometricLockPreferenceStore.load(standard: standard, shared: shared) == false)
        #expect(BiometricLockPreferenceStore.isEnabledInAppGroup(suiteName: sharedSuite) == false)
    }

    @Test func biometricLockAlwaysEnforcesAppSwitcherRedactionWhenEnabled() {
        #expect(BiometricLockPolicy.shouldHideInAppSwitcher(biometricLockEnabled: true, hideInAppSwitcherPreference: true))
        #expect(BiometricLockPolicy.shouldHideInAppSwitcher(biometricLockEnabled: true, hideInAppSwitcherPreference: false))
        #expect(BiometricLockPolicy.shouldHideInAppSwitcher(biometricLockEnabled: false, hideInAppSwitcherPreference: true))
        // Negative control: disabling both allows user to opt out of switcher redaction.
        #expect(!BiometricLockPolicy.shouldHideInAppSwitcher(biometricLockEnabled: false, hideInAppSwitcherPreference: false))
    }

    @Test func visionOCRFormatterDropsLowConfidenceNoiseAndPreservesReadingOrder() {
        let observations: [AppleVisionOCRFormatter.Observation] = [
            .init(text: "  Whiteboard Notes  ", confidence: 0.94),
            .init(text: "garbled-noise", confidence: 0.12),
            .init(text: "   ", confidence: 0.99),
            .init(text: "Action: Ship macOS TestFlight", confidence: 0.88),
            .init(text: "NaN-sample", confidence: .nan)
        ]
        let formatted = AppleVisionOCRFormatter.format(observations)
        #expect(formatted == "Whiteboard Notes\nAction: Ship macOS TestFlight")
    }

    @Test func naturalLanguageEngineDetectsDominantLanguageAndExtractsEntities() {
        #expect(AppleNaturalLanguageEngine.dominantLanguageCode(for: "hi") == nil)
        let spanish = AppleNaturalLanguageEngine.dominantLanguageCode(
            for: "Buenos días, necesito revisar la agenda de mañana antes de la reunión."
        )
        #expect(spanish == "es")

        let english = AppleNaturalLanguageEngine.dominantLanguageCode(
            for: "Schedule a flight from Seattle to Cupertino for Tim Cook at Apple."
        )
        #expect(english == "en")

        let entities = AppleNaturalLanguageEngine.extractNamedEntities(
            from: "Meet Tim Cook at Apple Park in Cupertino next Tuesday.",
            limit: 6
        )
        #expect(!entities.isEmpty)
    }

    @Test func hapticSignaturesProvideMonotonicBoundedTapticPulses() {
        for signature in AppleHapticSignature.allCases {
            #expect(!signature.pulses.isEmpty)
            var lastTime: TimeInterval = -1
            for pulse in signature.pulses {
                #expect(pulse.relativeTime >= lastTime)
                #expect((0...1).contains(pulse.intensity))
                #expect((0...1).contains(pulse.sharpness))
                lastTime = pulse.relativeTime
            }
        }

        // CoreHaptics playback must honor both user preference and hardware support.
        #expect(AppleHapticSignature.shouldPlay(hapticsEnabled: true, hardwareSupportsHaptics: true))
        // Negative controls: disabled preference or unsupported hardware blocks playback.
        #expect(!AppleHapticSignature.shouldPlay(hapticsEnabled: false, hardwareSupportsHaptics: true))
        #expect(!AppleHapticSignature.shouldPlay(hapticsEnabled: true, hardwareSupportsHaptics: false))
        #expect(!AppleHapticSignature.shouldPlay(hapticsEnabled: false, hardwareSupportsHaptics: false))
    }

    @Test func actionableNotificationCommandsValidateIdentifiersAndItemIDs() {
        #expect(
            AppleNotificationQuickAction.backgroundCommand(
                actionIdentifier: AppleNotificationQuickAction.extendFocus5m.rawValue,
                itemId: nil
            ) == .extendFocus(minutes: 5)
        )
        #expect(
            AppleNotificationQuickAction.backgroundCommand(
                actionIdentifier: AppleNotificationQuickAction.completeTask.rawValue,
                itemId: "act_7"
            ) == .completeTask(itemId: "act_7")
        )
        #expect(
            AppleNotificationQuickAction.backgroundCommand(
                actionIdentifier: AppleNotificationQuickAction.snoozeTaskTomorrow.rawValue,
                itemId: "act_8"
            ) == .snoozeTask(itemId: "act_8")
        )
        #expect(
            AppleNotificationQuickAction.backgroundCommand(
                actionIdentifier: AppleNotificationQuickAction.completeTask.rawValue,
                itemId: "   "
            ) == nil
        )
    }

    @Test func nowPlayingPolicyClampsRatesAndGatesInterruptionAutoResume() {
        #expect(AppleNowPlayingPolicy.clampedRate(1.5) == 1.5)
        #expect(AppleNowPlayingPolicy.clampedRate(.nan) == 1.0)
        #expect(AppleNowPlayingPolicy.clampedRate(-2.0) == 1.0)
        #expect(AppleNowPlayingPolicy.clampedRate(5.0) == 2.0)
        #expect(AppleNowPlayingPolicy.clampedRate(0.1) == 0.5)

        #expect(AppleNowPlayingPolicy.shouldAutoResumeAfterInterruption(pausedByInterruption: true, systemSuggestsResume: true))
        #expect(!AppleNowPlayingPolicy.shouldAutoResumeAfterInterruption(pausedByInterruption: false, systemSuggestsResume: true))
        #expect(!AppleNowPlayingPolicy.shouldAutoResumeAfterInterruption(pausedByInterruption: true, systemSuggestsResume: false))
    }

    @Test func liveAudioInterruptionPolicyResumesOnMuteTapAndGuardsFailedRestarts() {
        let pausedState = LiveAudioInterruptionPolicy.State(
            isInterrupted: true,
            isMuted: true,
            activeToolLabel: LiveAudioInterruptionPolicy.manualResumeBanner
        )

        // When interrupted in an active session, Mute/Unmute triggers engine recovery instead of a plain mute flip.
        #expect(
            LiveAudioInterruptionPolicy.decisionForMuteTap(
                state: pausedState,
                sessionActive: true,
                isAssistantSpeaking: false,
                hasPendingUserSpeech: true
            ) == .attemptInterruptionResume
        )

        // Successful hardware restart clears interruption flag, unmutes on manual resume, and clears the paused banner.
        let resumed = LiveAudioInterruptionPolicy.applyingResumeOutcome(
            to: pausedState,
            engineRunning: true,
            unmuteOnSuccess: true
        )
        #expect(!resumed.isInterrupted)
        #expect(!resumed.isMuted)
        #expect(resumed.activeToolLabel == nil)

        // Auto-resume after .ended(.shouldResume) preserves user's pre-existing mute choice and non-interruption banners.
        let mutedToolState = LiveAudioInterruptionPolicy.State(
            isInterrupted: true,
            isMuted: true,
            activeToolLabel: "Searching Memory Bank..."
        )
        let autoResumed = LiveAudioInterruptionPolicy.applyingResumeOutcome(
            to: mutedToolState,
            engineRunning: true,
            unmuteOnSuccess: false
        )
        #expect(!autoResumed.isInterrupted)
        #expect(autoResumed.isMuted)
        #expect(autoResumed.activeToolLabel == "Searching Memory Bank...")

        // Failed hardware restart keeps isInterrupted == true (preserving SIGABRT guard) and shows manual resume banner.
        let failed = LiveAudioInterruptionPolicy.applyingResumeOutcome(
            to: pausedState,
            engineRunning: false,
            unmuteOnSuccess: true
        )
        #expect(failed.isInterrupted)
        #expect(failed.isMuted)
        #expect(failed.activeToolLabel == LiveAudioInterruptionPolicy.manualResumeBanner)

        // Unmuted pre-call interrupted state also triggers engine recovery and clears interruptedBanner cleanly.
        let unmutedPaused = LiveAudioInterruptionPolicy.State(
            isInterrupted: true,
            isMuted: false,
            activeToolLabel: LiveAudioInterruptionPolicy.interruptedBanner
        )
        #expect(
            LiveAudioInterruptionPolicy.decisionForMuteTap(
                state: unmutedPaused,
                sessionActive: true,
                isAssistantSpeaking: false,
                hasPendingUserSpeech: false
            ) == .attemptInterruptionResume
        )
        let unmutedResumed = LiveAudioInterruptionPolicy.applyingResumeOutcome(
            to: unmutedPaused,
            engineRunning: true,
            unmuteOnSuccess: true
        )
        #expect(!unmutedResumed.isInterrupted)
        #expect(!unmutedResumed.isMuted)
        #expect(unmutedResumed.activeToolLabel == nil)

        // Failed restart from interruptedBanner transitions to manualResumeBanner while keeping isInterrupted == true.
        let failedFromBegan = LiveAudioInterruptionPolicy.applyingResumeOutcome(
            to: unmutedPaused,
            engineRunning: false,
            unmuteOnSuccess: true
        )
        #expect(failedFromBegan.isInterrupted)
        #expect(!failedFromBegan.isMuted)
        #expect(failedFromBegan.activeToolLabel == LiveAudioInterruptionPolicy.manualResumeBanner)

        // Inactive session falls back to plain mute toggle even if interrupted flag was set.
        #expect(
            LiveAudioInterruptionPolicy.decisionForMuteTap(
                state: unmutedPaused,
                sessionActive: false,
                isAssistantSpeaking: false,
                hasPendingUserSpeech: true
            ) == .toggleMute(nextMuted: true, flushUserSpeech: false)
        )

        // Normal (non-interrupted) mute preserves audio_end flush semantics only when muting after user speech.
        let activeListening = LiveAudioInterruptionPolicy.State(isInterrupted: false, isMuted: false, activeToolLabel: nil)
        #expect(
            LiveAudioInterruptionPolicy.decisionForMuteTap(
                state: activeListening,
                sessionActive: true,
                isAssistantSpeaking: false,
                hasPendingUserSpeech: true
            ) == .toggleMute(nextMuted: true, flushUserSpeech: true)
        )
        #expect(
            LiveAudioInterruptionPolicy.decisionForMuteTap(
                state: activeListening,
                sessionActive: true,
                isAssistantSpeaking: true,
                hasPendingUserSpeech: true
            ) == .toggleMute(nextMuted: true, flushUserSpeech: false)
        )
        #expect(
            LiveAudioInterruptionPolicy.decisionForMuteTap(
                state: activeListening,
                sessionActive: true,
                isAssistantSpeaking: false,
                hasPendingUserSpeech: false
            ) == .toggleMute(nextMuted: true, flushUserSpeech: false)
        )
        let busyToolListening = LiveAudioInterruptionPolicy.State(
            isInterrupted: false,
            isMuted: false,
            activeToolLabel: "Checking your calendar..."
        )
        #expect(
            LiveAudioInterruptionPolicy.decisionForMuteTap(
                state: busyToolListening,
                sessionActive: true,
                isAssistantSpeaking: false,
                hasPendingUserSpeech: true
            ) == .toggleMute(nextMuted: true, flushUserSpeech: false)
        )
        let mutedNormal = LiveAudioInterruptionPolicy.State(isInterrupted: false, isMuted: true, activeToolLabel: nil)
        #expect(
            LiveAudioInterruptionPolicy.decisionForMuteTap(
                state: mutedNormal,
                sessionActive: true,
                isAssistantSpeaking: false,
                hasPendingUserSpeech: true
            ) == .toggleMute(nextMuted: false, flushUserSpeech: false)
        )
    }

    @Test func liveCompanionSheetStartGateAllowsOpenStartAndCameraDenialContinuation() {
        var gate = LiveCompanionSheetStartGate()
        #expect(!gate.isDismissed)
        #expect(!gate.closedByAccountBoundary)
        #expect(gate.canStartConnect(taskCancelled: false))
        #expect(gate.shouldHandleSessionCloseOnDisappear)

        // Fresh .task startup while sheet stays open (including after camera.start() returns false on denial).
        gate.prepareForTask()
        #expect(!gate.isDismissed)
        #expect(!gate.closedByAccountBoundary)
        #expect(gate.canStartConnect(taskCancelled: false))
        #expect(gate.shouldHandleSessionCloseOnDisappear)

        // Negative control: task cancellation blocks connection even before markDismissed() runs.
        #expect(!gate.canStartConnect(taskCancelled: true))
        #expect(gate.shouldHandleSessionCloseOnDisappear)
    }

    @Test func liveCompanionSheetStartGateCancelsOnDismissalWhilePreservingDisappearCloseAndTaskReset() {
        var gate = LiveCompanionSheetStartGate()
        gate.prepareForTask()

        // Tapping Back/End or dismissing during camera startup blocks connect while keeping normal session close.
        gate.markDismissed()
        #expect(gate.isDismissed)
        #expect(!gate.closedByAccountBoundary)
        #expect(!gate.canStartConnect(taskCancelled: false))
        #expect(!gate.canStartConnect(taskCancelled: true))
        #expect(gate.shouldHandleSessionCloseOnDisappear)

        // A subsequent .task start on a non-account-boundary gate resets transient dismissal cleanly.
        gate.prepareForTask()
        #expect(!gate.isDismissed)
        #expect(!gate.closedByAccountBoundary)
        #expect(gate.canStartConnect(taskCancelled: false))
        #expect(!gate.canStartConnect(taskCancelled: true))
        #expect(gate.shouldHandleSessionCloseOnDisappear)
    }

    @Test func liveCompanionSheetStartGateKeepsAccountBoundaryStickyAcrossPrepareForTaskAndDisappear() {
        var gate = LiveCompanionSheetStartGate()
        gate.prepareForTask()

        // Account switch / sign-out locks out connection and suppresses handleLiveSessionClosed on disappear.
        gate.markAccountBoundary()
        #expect(gate.closedByAccountBoundary)
        #expect(gate.isDismissed)
        #expect(!gate.canStartConnect(taskCancelled: false))
        #expect(!gate.canStartConnect(taskCancelled: true))
        #expect(!gate.shouldHandleSessionCloseOnDisappear)

        // Follow-up .onDisappear marking dismissed keeps closedByAccountBoundary intact.
        gate.markDismissed()
        #expect(gate.closedByAccountBoundary)
        #expect(!gate.canStartConnect(taskCancelled: false))
        #expect(!gate.shouldHandleSessionCloseOnDisappear)

        // Sticky lock: prepareForTask() must never clear closedByAccountBoundary.
        gate.prepareForTask()
        #expect(gate.closedByAccountBoundary)
        #expect(gate.isDismissed)
        #expect(!gate.canStartConnect(taskCancelled: false))
        #expect(!gate.canStartConnect(taskCancelled: true))
        #expect(!gate.shouldHandleSessionCloseOnDisappear)

        // Explicit account-boundary state still blocks connect even if isDismissed is false.
        let boundaryOnly = LiveCompanionSheetStartGate(isDismissed: false, closedByAccountBoundary: true)
        #expect(!boundaryOnly.canStartConnect(taskCancelled: false))
        #expect(!boundaryOnly.shouldHandleSessionCloseOnDisappear)
    }

    @Test func speechVocabularyBuilderDeduplicatesTrimsBoundsAndGatesOnDeviceRecognition() {
        let longTitle = String(repeating: "a", count: 80)
        let phrases = AppleSpeechVocabularyBuilder.build(
            projectTitles: ["  Meeker Catalyst  ", "meeker catalyst", "Voice Capture", "x", longTitle, "Q4 Roadmap"],
            tags: ["#AppleSilicon", "appleSilicon", "#TestFlight"],
            extraPhrases: ["Meeker", "StandBy"]
        )
        #expect(phrases.first == "Meeker")
        #expect(phrases.contains("Meeker Catalyst"))
        #expect(phrases.contains("Q4 Roadmap"))
        #expect(phrases.contains("AppleSilicon"))
        #expect(phrases.contains("TestFlight"))
        #expect(phrases.contains("StandBy"))
        #expect(!phrases.contains("Voice Capture"))
        #expect(!phrases.contains(longTitle))
        #expect(Set(phrases.map { $0.lowercased() }).count == phrases.count)

        let many = (1...120).map { "Project \($0)" }
        let bounded = AppleSpeechVocabularyBuilder.build(projectTitles: many, tags: [])
        #expect(bounded.count == AppleSpeechVocabularyBuilder.maxContextualStrings)

        #expect(AppleSpeechVocabularyBuilder.shouldRequireOnDeviceRecognition(userPrefersOnDevice: true, hardwareSupported: true))
        #expect(!AppleSpeechVocabularyBuilder.shouldRequireOnDeviceRecognition(userPrefersOnDevice: true, hardwareSupported: false))
        #expect(!AppleSpeechVocabularyBuilder.shouldRequireOnDeviceRecognition(userPrefersOnDevice: false, hardwareSupported: true))
    }

    @Test func applePencilToolStateHonorsDoubleTapAndSqueezePreferences() {
        var state = ApplePencilToolState(initial: .pen)
        #expect(state.handleGesture(preferredAction: .ignore) == .pen)

        state.select(.marker)
        // switchEraser toggles to eraser and restores last ink tool (.marker).
        #expect(state.handleGesture(preferredAction: .switchEraser) == .eraser)
        #expect(state.handleGesture(preferredAction: .switchEraser) == .marker)

        // switchPrevious toggles back and forth between the two most recent tools (.marker <-> .eraser, then .pen <-> .marker).
        state.select(.pen)
        #expect(state.handleGesture(preferredAction: .switchPrevious) == .marker)
        #expect(state.handleGesture(preferredAction: .switchPrevious) == .pen)
    }

    @Test func dataProtectionSetsBackupExclusionOnTransientFiles() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("meeker-dp-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let file = dir.appendingPathComponent("sample.wav")
        try Data("RIFF".utf8).write(to: file, options: AppleDataProtection.cacheWriteOptions)
        let ok = AppleDataProtection.applyProtection(to: file, excludeFromBackup: true)
        #expect(ok)
        let excluded = try file.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup
        #expect(excluded == true)
    }

    @Test func accessibilityRotorBuilderEmitsWaitingImportedAndProposalEntries() {
        let s1 = MeekerSession(id: "sess_1", title: "Weekly Sync", rawText: "Review metrics")
        let s2 = MeekerSession(id: "src_pdf_9", title: "Board Deck", rawText: "Q4 numbers")
        let s3 = MeekerSession(id: "sess_3", title: "Quiet Note", rawText: "No waiting items")

        let waiting = AppleAccessibilityRotorBuilder.waitingSessionEntries(
            sessions: [s1, s2, s3],
            waitingCounts: ["sess_1": 2, "src_pdf_9": 1]
        )
        #expect(waiting == [
            .init(id: "sess_1", label: "Weekly Sync, 2 waiting"),
            .init(id: "src_pdf_9", label: "Board Deck, 1 waiting")
        ])

        let imported = AppleAccessibilityRotorBuilder.importedSourceEntries(sessions: [s1, s2, s3])
        #expect(imported == [.init(id: "src_pdf_9", label: "Board Deck")])

        let items = [
            ActionItem(id: "a1", kind: .task, title: "Send deck", status: .pending),
            ActionItem(id: "a2", kind: .calendarEvent, title: "Board Call", status: .created),
            ActionItem(id: "a3", kind: .task, title: "Ignored", status: .dismissed)
        ]
        let proposals = AppleAccessibilityRotorBuilder.actionProposalEntries(items: items)
        #expect(proposals == [
            .init(id: "a1", label: "Task: Send deck"),
            .init(id: "a2", label: "Event: Board Call")
        ])
    }

    @Test func appleSurfaceStyleHonorsReduceTransparencyAndIncreaseContrastBeforeLiquidGlass() {
        #expect(
            AppleSurfaceStyle.resolve(reduceTransparency: false, highContrast: false, supportsLiquidGlass: true)
            == .liquidGlass
        )
        #expect(
            AppleSurfaceStyle.resolve(reduceTransparency: false, highContrast: false, supportsLiquidGlass: false)
            == .translucentMaterial
        )
        #expect(
            AppleSurfaceStyle.resolve(reduceTransparency: true, highContrast: false, supportsLiquidGlass: true)
            == .highContrastOpaque
        )
        #expect(
            AppleSurfaceStyle.resolve(reduceTransparency: false, highContrast: true, supportsLiquidGlass: true)
            == .highContrastOpaque
        )
    }

    @Test func applePrivacyManifestsDeclareNonTrackingAndAppGroupUserDefaultsReasons() throws {
        let testFile = URL(fileURLWithPath: #filePath)
        // .../ios/Packages/MeekerCore/Tests/MeekerCoreTests/AppleDeviceIntelligenceTests.swift -> .../ios
        let iosRoot = testFile
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        let manifests = [
            iosRoot.appendingPathComponent("Meeker/PrivacyInfo.xcprivacy"),
            iosRoot.appendingPathComponent("MeekerWidgets/PrivacyInfo.xcprivacy"),
        ]
        for url in manifests {
            let data = try Data(contentsOf: url)
            let plist = try #require(
                PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                "Failed to parse privacy manifest at \(url.path)"
            )
            #expect((plist["NSPrivacyTracking"] as? Bool) == false)
            let apiTypes = try #require(plist["NSPrivacyAccessedAPITypes"] as? [[String: Any]])
            let userDefaultsEntry = try #require(
                apiTypes.first { ($0["NSPrivacyAccessedAPIType"] as? String) == "NSPrivacyAccessedAPICategoryUserDefaults" }
            )
            let reasons = Set((userDefaultsEntry["NSPrivacyAccessedAPITypeReasons"] as? [String]) ?? [])
            #expect(reasons.contains("CA92.1"))
            #expect(reasons.contains("1C8F.1"))
        }
    }

    @Test func macCatalystEntitlementsUseCanonicalMacOSKeysAndAppSandbox() throws {
        let testFile = URL(fileURLWithPath: #filePath)
        let iosRoot = testFile
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        let macAppEntitlements = iosRoot.appendingPathComponent("Meeker/MeekerMac.entitlements")
        let macAppPlist = try #require(
            PropertyListSerialization.propertyList(from: try Data(contentsOf: macAppEntitlements), format: nil) as? [String: Any]
        )
        #expect((macAppPlist["com.apple.security.app-sandbox"] as? Bool) == true)
        #expect(macAppPlist["aps-environment"] == nil)
        #expect((macAppPlist["com.apple.developer.aps-environment"] as? String) != nil)
        #expect((macAppPlist["com.apple.security.print"] as? Bool) == true)
        #expect((macAppPlist["com.apple.security.personal-information.calendars"] as? Bool) == true)

        let macWidgetsEntitlements = iosRoot.appendingPathComponent("MeekerWidgets/MeekerWidgetsMac.entitlements")
        let macWidgetsPlist = try #require(
            PropertyListSerialization.propertyList(from: try Data(contentsOf: macWidgetsEntitlements), format: nil) as? [String: Any]
        )
        #expect((macWidgetsPlist["com.apple.security.app-sandbox"] as? Bool) == true)
    }

    @Test func motionPolicyHonorsReduceMotionAndClampsInvalidDurations() {
        #expect(AppleMotionPolicy.shouldAnimate(reduceMotion: false))
        #expect(!AppleMotionPolicy.shouldAnimate(reduceMotion: true))
        #expect(AppleMotionPolicy.effectiveDuration(0.22, reduceMotion: false) == 0.22)

        // Negative controls: Reduce Motion forces 0.0, and negative/zero/non-finite durations clamp to 0.0.
        #expect(AppleMotionPolicy.effectiveDuration(0.35, reduceMotion: true) == 0)
        #expect(AppleMotionPolicy.effectiveDuration(0, reduceMotion: false) == 0)
        #expect(AppleMotionPolicy.effectiveDuration(-0.2, reduceMotion: false) == 0)
        #expect(AppleMotionPolicy.effectiveDuration(.nan, reduceMotion: false) == 0)
        #expect(AppleMotionPolicy.effectiveDuration(.infinity, reduceMotion: false) == 0)
    }

    @Test func surfaceGuideCatalogMatchesShippedAppleControlsAndAdaptsToMacCatalyst() throws {
        let iosEntries = AppleSurfaceGuideCatalog.entries(isMac: false)
        let macEntries = AppleSurfaceGuideCatalog.entries(isMac: true)

        #expect(iosEntries.map(\.id) == ["today", "focus", "quickCapture", "lockScreen", "controlCenter", "focusFilters", "siri"])
        #expect(macEntries.map(\.id) == ["today", "focus", "quickCapture", "focusFilters", "siri"])

        let controlCenter = try #require(iosEntries.first { $0.id == "controlCenter" })
        #expect(controlCenter.instructions.contains("Speak in Meeker"))
        #expect(controlCenter.instructions.contains("Meeker Talk Live"))
        #expect(controlCenter.instructions.contains("Meeker Focus Timer"))

        let siri = try #require(iosEntries.first { $0.id == "siri" })
        #expect(siri.instructions.contains("Start a focus timer in Meeker"))
        #expect(siri.instructions.contains("Pause my Meeker focus timer"))
        #expect(siri.instructions.contains("Talk live with Meeker"))

        // Negative controls: stale 'Open Meeker' never appears, and Mac Catalyst omits iOS-only Lock Screen / Control Center guides.
        let allText = (iosEntries + macEntries).map(\.instructions).joined(separator: "\n")
        #expect(!allText.contains("Open Meeker"))
        #expect(macEntries.first { $0.id == "lockScreen" } == nil)
        #expect(macEntries.first { $0.id == "controlCenter" } == nil)
        let macFocus = try #require(macEntries.first { $0.id == "focusFilters" })
        #expect(macFocus.instructions.contains("System Settings"))
        #expect(!macFocus.instructions.contains("iOS Settings"))
    }

    #if canImport(CoreGraphics) && canImport(ImageIO) && canImport(UniformTypeIdentifiers)
    @Test func visionOrientationExtractsEXIFAndFallsBackSafelyOnInvalidInputs() throws {
        func makeJPEG(exifOrientation: Int?) throws -> Data {
            let colorSpace = CGColorSpaceCreateDeviceRGB()
            let ctx = try #require(CGContext(
                data: nil,
                width: 16,
                height: 12,
                bitsPerComponent: 8,
                bytesPerRow: 16 * 4,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            ))
            ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: 16, height: 12))
            let cg = try #require(ctx.makeImage())

            let out = NSMutableData()
            let dest = try #require(CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil))
            var props: [CFString: Any] = [:]
            if let exifOrientation {
                props[kCGImagePropertyOrientation] = exifOrientation
            }
            CGImageDestinationAddImage(dest, cg, props.isEmpty ? nil : (props as CFDictionary))
            #expect(CGImageDestinationFinalize(dest))
            return out as Data
        }

        // Positive paths: EXIF orientation 6 (.right, portrait camera) and 3 (.down) round-trip accurately.
        let rotatedRight = try makeJPEG(exifOrientation: 6)
        let rotatedDown = try makeJPEG(exifOrientation: 3)
        let upright = try makeJPEG(exifOrientation: nil)
        #expect(AppleVisionOrientation.extractOrientation(from: rotatedRight) == .right)
        #expect(AppleVisionOrientation.extractOrientation(from: rotatedDown) == .down)
        #expect(AppleVisionOrientation.extractOrientation(from: upright) == .up)

        // All 8 valid EXIF raw values map cleanly.
        for raw: UInt32 in 1...8 {
            #expect(AppleVisionOrientation.cgOrientation(fromEXIFRawValue: raw).rawValue == raw)
        }

        // Negative controls: empty, corrupt bytes, nil, 0, 9, and UInt32.max all fall back safely to .up.
        #expect(AppleVisionOrientation.extractOrientation(from: Data()) == .up)
        #expect(AppleVisionOrientation.extractOrientation(from: Data("not-an-image".utf8)) == .up)
        #expect(AppleVisionOrientation.cgOrientation(fromEXIFRawValue: nil) == .up)
        #expect(AppleVisionOrientation.cgOrientation(fromEXIFRawValue: 0) == .up)
        #expect(AppleVisionOrientation.cgOrientation(fromEXIFRawValue: 9) == .up)
        #expect(AppleVisionOrientation.cgOrientation(fromEXIFRawValue: .max) == .up)
    }
    #endif

    @Test func audioBriefSessionPolicyPreventsLoudspeakerLeakAndGuardsAutoResume() {
        let oldDeviceUnavailable = AudioBriefSessionPolicy.oldDeviceUnavailableReasonRawValue

        // Route loss (headphones unplugged): pause AVAudioPlayer paths, stop private on-device speech immediately.
        #expect(AudioBriefSessionPolicy.actionForRouteChange(reasonRawValue: oldDeviceUnavailable, activeKind: .wav, isPlaying: true) == .pause)
        #expect(AudioBriefSessionPolicy.actionForRouteChange(reasonRawValue: oldDeviceUnavailable, activeKind: .reportFile, isPlaying: true) == .pause)
        #expect(AudioBriefSessionPolicy.actionForRouteChange(reasonRawValue: oldDeviceUnavailable, activeKind: .speechSynthesizer, isPlaying: true) == .stop)

        // Negative controls: non-.oldDeviceUnavailable route changes never pause/stop playback across all kinds.
        let nonDisconnectReasons: [UInt?] = [nil, 0, 1, 3, 4, 8]
        for reason in nonDisconnectReasons {
            for kind: AudioBriefSessionPolicy.PlaybackKind in [.wav, .reportFile, .speechSynthesizer] {
                #expect(AudioBriefSessionPolicy.actionForRouteChange(reasonRawValue: reason, activeKind: kind, isPlaying: true) == .none)
            }
        }
        // Negative controls: paused or idle playback takes no action even on .oldDeviceUnavailable.
        #expect(AudioBriefSessionPolicy.actionForRouteChange(reasonRawValue: oldDeviceUnavailable, activeKind: .wav, isPlaying: false) == .none)
        #expect(AudioBriefSessionPolicy.actionForRouteChange(reasonRawValue: oldDeviceUnavailable, activeKind: .speechSynthesizer, isPlaying: false) == .none)
        #expect(AudioBriefSessionPolicy.actionForRouteChange(reasonRawValue: oldDeviceUnavailable, activeKind: .none, isPlaying: true) == .none)

        // Interruption began: remembers auto-resume ONLY when AVAudioPlayer was actively playing.
        let wavBegan = AudioBriefSessionPolicy.actionForInterruptionBegan(activeKind: .wav, isPlaying: true)
        #expect(wavBegan.action == .pause && wavBegan.rememberForAutoResume)
        let reportPausedBegan = AudioBriefSessionPolicy.actionForInterruptionBegan(activeKind: .reportFile, isPlaying: false)
        #expect(reportPausedBegan.action == .none && !reportPausedBegan.rememberForAutoResume)
        let speechBegan = AudioBriefSessionPolicy.actionForInterruptionBegan(activeKind: .speechSynthesizer, isPlaying: true)
        #expect(speechBegan.action == .stop && !speechBegan.rememberForAutoResume)

        // Interruption ended: auto-resumes only wav/reportFile when pausedByInterruption && systemSuggestsResume.
        #expect(AudioBriefSessionPolicy.shouldResumeAfterInterruptionEnded(activeKind: .wav, pausedByInterruption: true, systemSuggestsResume: true))
        #expect(AudioBriefSessionPolicy.shouldResumeAfterInterruptionEnded(activeKind: .reportFile, pausedByInterruption: true, systemSuggestsResume: true))
        #expect(!AudioBriefSessionPolicy.shouldResumeAfterInterruptionEnded(activeKind: .wav, pausedByInterruption: false, systemSuggestsResume: true))
        #expect(!AudioBriefSessionPolicy.shouldResumeAfterInterruptionEnded(activeKind: .wav, pausedByInterruption: true, systemSuggestsResume: false))
        #expect(!AudioBriefSessionPolicy.shouldResumeAfterInterruptionEnded(activeKind: .speechSynthesizer, pausedByInterruption: true, systemSuggestsResume: true))
        #expect(!AudioBriefSessionPolicy.shouldResumeAfterInterruptionEnded(activeKind: .none, pausedByInterruption: true, systemSuggestsResume: true))
    }

    @Test func audioSessionGenerationFenceInvalidatesStaleDeactivationTokens() {
        let fence = AudioSessionGenerationFence()
        let first = fence.advance()
        #expect(fence.isCurrent(first))

        let second = fence.advance()
        #expect(second != first)
        #expect(!fence.isCurrent(first))
        #expect(fence.isCurrent(second))
    }

    @Test func meetingAudioPausePolicyRespectsUserPauseAndPermitsTransientHardwareRetry() {
        // User-paused meeting must NEVER auto-resume on Bluetooth/route rebuild retry.
        #expect(!MeetingAudioPausePolicy.shouldResumeOnRouteRebuildRetry(isRecording: true, isAudioInterrupted: false, userRequestedPause: true))
        #expect(!MeetingAudioPausePolicy.shouldResumeOnRouteRebuildRetry(isRecording: true, isAudioInterrupted: true, userRequestedPause: false))
        #expect(!MeetingAudioPausePolicy.shouldResumeOnRouteRebuildRetry(isRecording: false, isAudioInterrupted: false, userRequestedPause: false))

        // Negative control: transient hardware pause (not user-paused, not interrupted) permits retry resume.
        #expect(MeetingAudioPausePolicy.shouldResumeOnRouteRebuildRetry(isRecording: true, isAudioInterrupted: false, userRequestedPause: false))
    }

    @Test func meetingStartGuardFencesGenerationAccountBoundaryAndTaskCancellation() {
        let initialToken = UUID()
        let switchedToken = UUID()
        let startGuard = MeetingStartGuard(
            sessionGeneration: 7,
            accountBoundaryToken: initialToken
        )

        // (a) Active start: matching generation, matching account boundary token, and not cancelled.
        #expect(
            startGuard.canProceed(
                currentGeneration: 7,
                currentAccountBoundaryToken: initialToken,
                isTaskCancelled: false
            )
        )

        // (b) Negative control: cancelAndCleanup() advanced uploadSessionGeneration.
        #expect(
            !startGuard.canProceed(
                currentGeneration: 8,
                currentAccountBoundaryToken: initialToken,
                isTaskCancelled: false
            )
        )

        // (c) Negative control: account switch or sign-out changed accountBoundaryToken.
        #expect(
            !startGuard.canProceed(
                currentGeneration: 7,
                currentAccountBoundaryToken: switchedToken,
                isTaskCancelled: false
            )
        )

        // (d) Negative control: startup task was cancelled while suspended.
        #expect(
            !startGuard.canProceed(
                currentGeneration: 7,
                currentAccountBoundaryToken: initialToken,
                isTaskCancelled: true
            )
        )

        // Combined invalidations and wrapping generation advance also fail closed.
        #expect(
            !startGuard.canProceed(
                currentGeneration: 8,
                currentAccountBoundaryToken: switchedToken,
                isTaskCancelled: true
            )
        )
        let wrapGuard = MeetingStartGuard(
            sessionGeneration: .max,
            accountBoundaryToken: initialToken
        )
        #expect(
            !wrapGuard.canProceed(
                currentGeneration: UInt64.max &+ 1,
                currentAccountBoundaryToken: initialToken,
                isTaskCancelled: false
            )
        )
    }

    @Test func meetingFinalizationPolicyFencesGenerationAccountBoundaryCancellationAndStateOwnership() {
        let tokenA = UUID()
        let tokenB = UUID()
        let startGuard = MeetingStartGuard(sessionGeneration: 7, accountBoundaryToken: tokenA)
        let policy = MeetingFinalizationPolicy(guard: startGuard)
        #expect(policy == MeetingFinalizationPolicy(sessionGeneration: 7, accountBoundaryToken: tokenA))
        #expect(policy.sessionGeneration == 7)
        #expect(policy.accountBoundaryToken == tokenA)

        // (a) Active state: same generation, same account boundary token, not cancelled.
        let active = policy.evaluate(
            currentGeneration: 7,
            currentAccountBoundaryToken: tokenA,
            isTaskCancelled: false
        )
        #expect(active.canProceed)
        #expect(active.shouldRetryQueuedSegments)
        #expect(active.shouldFinalize)
        #expect(active.shouldApplyResult)
        #expect(active.shouldSurfaceError(isCancellationError: false))
        #expect(!active.shouldSurfaceError(isCancellationError: true))
        #expect(active.shouldClearFinalizing)
        #expect(active.shouldClearUploadWorkerTask)

        // (b) Negative control: cancelAndCleanup() advanced generation from 7 -> 8.
        let advancedGeneration = policy.evaluate(
            currentGeneration: 8,
            currentAccountBoundaryToken: tokenA,
            isTaskCancelled: false
        )
        #expect(!advancedGeneration.canProceed)
        #expect(!advancedGeneration.shouldRetryQueuedSegments)
        #expect(!advancedGeneration.shouldFinalize)
        #expect(!advancedGeneration.shouldApplyResult)
        #expect(!advancedGeneration.shouldSurfaceError(isCancellationError: false))
        #expect(!advancedGeneration.shouldSurfaceError(isCancellationError: true))
        #expect(!advancedGeneration.shouldClearFinalizing)
        #expect(!advancedGeneration.shouldClearUploadWorkerTask)

        // (c) Negative control: sign-out/switch rotated accountBoundaryToken from tokenA -> tokenB.
        // Without generation advance (same generation 7), retry/finalize/apply/error are suppressed
        // while generation-7 state ownership still allows resetting its own isFinalizing/uploadWorkerTask.
        let switchedSameGen = policy.evaluate(
            currentGeneration: 7,
            currentAccountBoundaryToken: tokenB,
            isTaskCancelled: false
        )
        #expect(!switchedSameGen.canProceed)
        #expect(!switchedSameGen.shouldRetryQueuedSegments)
        #expect(!switchedSameGen.shouldFinalize)
        #expect(!switchedSameGen.shouldApplyResult)
        #expect(!switchedSameGen.shouldSurfaceError(isCancellationError: false))
        #expect(switchedSameGen.shouldClearFinalizing)
        #expect(switchedSameGen.shouldClearUploadWorkerTask)

        // With cancelAndCleanup() advancing generation to 8 after account switch, a newer
        // generation's isFinalizing and uploadWorkerTask must never be cleared.
        let switchedNewGen = policy.evaluate(
            currentGeneration: 8,
            currentAccountBoundaryToken: tokenB,
            isTaskCancelled: true
        )
        #expect(!switchedNewGen.canProceed)
        #expect(!switchedNewGen.shouldRetryQueuedSegments)
        #expect(!switchedNewGen.shouldFinalize)
        #expect(!switchedNewGen.shouldApplyResult)
        #expect(!switchedNewGen.shouldSurfaceError(isCancellationError: false))
        #expect(!switchedNewGen.shouldClearFinalizing)
        #expect(!switchedNewGen.shouldClearUploadWorkerTask)

        // (d) Negative control: Task cancellation while suspended.
        let cancelledSameGen = policy.evaluate(
            currentGeneration: 7,
            currentAccountBoundaryToken: tokenA,
            isTaskCancelled: true
        )
        #expect(!cancelledSameGen.canProceed)
        #expect(!cancelledSameGen.shouldRetryQueuedSegments)
        #expect(!cancelledSameGen.shouldFinalize)
        #expect(!cancelledSameGen.shouldApplyResult)
        #expect(!cancelledSameGen.shouldSurfaceError(isCancellationError: false))
        #expect(cancelledSameGen.shouldClearFinalizing)
        #expect(cancelledSameGen.shouldClearUploadWorkerTask)

        let cancelledNewGen = policy.evaluate(
            currentGeneration: 8,
            currentAccountBoundaryToken: tokenA,
            isTaskCancelled: true
        )
        #expect(!cancelledNewGen.canProceed)
        #expect(!cancelledNewGen.shouldRetryQueuedSegments)
        #expect(!cancelledNewGen.shouldFinalize)
        #expect(!cancelledNewGen.shouldApplyResult)
        #expect(!cancelledNewGen.shouldSurfaceError(isCancellationError: false))
        #expect(!cancelledNewGen.shouldClearFinalizing)
        #expect(!cancelledNewGen.shouldClearUploadWorkerTask)

        // Wrapping generation advance also fails closed and refuses to clear newer generation state.
        let wrapPolicy = MeetingFinalizationPolicy(sessionGeneration: .max, accountBoundaryToken: tokenA)
        let wrapped = wrapPolicy.evaluate(
            currentGeneration: UInt64.max &+ 1,
            currentAccountBoundaryToken: tokenA,
            isTaskCancelled: false
        )
        #expect(!wrapped.canProceed)
        #expect(!wrapped.shouldClearFinalizing)
        #expect(!wrapped.shouldClearUploadWorkerTask)

        // Expected account boundary validation for finalizeCloudMeetingSession and MeetingModeSheet.
        #expect(
            MeetingFinalizationPolicy.acceptsAccountBoundary(
                expectedToken: tokenA,
                currentToken: tokenA,
                isTaskCancelled: false
            )
        )
        #expect(
            MeetingFinalizationPolicy.acceptsAccountBoundary(
                expectedToken: nil,
                currentToken: tokenA,
                isTaskCancelled: false
            )
        )
        #expect(
            !MeetingFinalizationPolicy.acceptsAccountBoundary(
                expectedToken: tokenA,
                currentToken: tokenB,
                isTaskCancelled: false
            )
        )
        #expect(
            !MeetingFinalizationPolicy.acceptsAccountBoundary(
                expectedToken: tokenA,
                currentToken: tokenA,
                isTaskCancelled: true
            )
        )
        #expect(
            !MeetingFinalizationPolicy.acceptsAccountBoundary(
                expectedToken: nil,
                currentToken: tokenA,
                isTaskCancelled: true
            )
        )
    }

    @Test func audioPCMLevelMeterComputesBoundedRMSForBothFloat32AndInt16() {
        // Positive Float32 & Int16 mid-level signals produce matching bounded levels above noiseFloor.
        let floats: [Float] = [0.05, -0.05, 0.05, -0.05]
        let floatLevel = floats.withUnsafeBufferPointer { AudioPCMLevelMeter.normalizedRMS(floatSamples: $0) }
        #expect(floatLevel > AudioPCMLevelMeter.noiseFloor && floatLevel < 1.0)
        #expect(abs(floatLevel - 0.45) < 0.01)

        let int16s: [Int16] = [1638, -1638, 1638, -1638] // ~0.05 full-scale
        let int16Level = int16s.withUnsafeBufferPointer { AudioPCMLevelMeter.normalizedRMS(int16Samples: $0) }
        #expect(abs(int16Level - floatLevel) < 0.01)

        // Interleaved 2-channel stride (Ch0 = signal, Ch1 = silent 0) reads exact Ch0 frames without -3dB attenuation.
        let interleavedFloats: [Float] = [0.05, 0.0, -0.05, 0.0, 0.05, 0.0, -0.05, 0.0]
        let interleavedFloatLevel = interleavedFloats.withUnsafeBufferPointer {
            AudioPCMLevelMeter.normalizedRMS(floatSamples: $0, stride: 2)
        }
        #expect(abs(interleavedFloatLevel - floatLevel) < 0.001)

        let interleavedInt16: [Int16] = [1638, 0, -1638, 0, 1638, 0, -1638, 0]
        let interleavedInt16Level = interleavedInt16.withUnsafeBufferPointer {
            AudioPCMLevelMeter.normalizedRMS(int16Samples: $0, stride: 2)
        }
        #expect(abs(interleavedInt16Level - int16Level) < 0.001)

        // Negative controls: empty, silent, NaN, and full-scale Int16.min (-32768) never overflow or produce NaN.
        let emptyFloat = [Float]().withUnsafeBufferPointer { AudioPCMLevelMeter.normalizedRMS(floatSamples: $0) }
        let emptyInt16 = [Int16]().withUnsafeBufferPointer { AudioPCMLevelMeter.normalizedRMS(int16Samples: $0) }
        #expect(emptyFloat == AudioPCMLevelMeter.noiseFloor)
        #expect(emptyInt16 == AudioPCMLevelMeter.noiseFloor)

        let silentInt16: [Int16] = [0, 0, 0, 0]
        #expect(silentInt16.withUnsafeBufferPointer { AudioPCMLevelMeter.normalizedRMS(int16Samples: $0) } == AudioPCMLevelMeter.noiseFloor)

        let minInt16: [Int16] = [Int16.min, Int16.max, Int16.min, Int16.max]
        let clampedInt16 = minInt16.withUnsafeBufferPointer { AudioPCMLevelMeter.normalizedRMS(int16Samples: $0) }
        #expect(clampedInt16 == 1.0)

        let nanFloats: [Float] = [.nan, .infinity, 0.0]
        let nanLevel = nanFloats.withUnsafeBufferPointer { AudioPCMLevelMeter.normalizedRMS(floatSamples: $0) }
        #expect(nanLevel == AudioPCMLevelMeter.noiseFloor)
    }

    @Test func focusCompletionHapticLatchFiresOnceOnLiveFinishAndRearmsOnExtensionOrRestart() {
        var latch = FocusCompletionHapticLatch()

        // Opening while running seeds the latch without buzzing.
        let initialRunning = latch.observe(sessionId: "f1", totalDurationSeconds: 1500, isFinished: false)
        #expect(!initialRunning)
        let stillRunning = latch.observe(sessionId: "f1", totalDurationSeconds: 1500, isFinished: false)
        #expect(!stillRunning)

        // Crossing 00:00 fires exactly once.
        let firstFinish = latch.observe(sessionId: "f1", totalDurationSeconds: 1500, isFinished: true)
        #expect(firstFinish)
        let repeatedRedraw = latch.observe(sessionId: "f1", totalDurationSeconds: 1500, isFinished: true)
        #expect(!repeatedRedraw)

        // Extending by +5 min changes totalDurationSeconds -> re-arms without buzzing, then fires at new 00:00.
        let extendedRunning = latch.observe(sessionId: "f1", totalDurationSeconds: 1800, isFinished: false)
        #expect(!extendedRunning)
        let extendedFinish = latch.observe(sessionId: "f1", totalDurationSeconds: 1800, isFinished: true)
        #expect(extendedFinish)

        // Restarting with a new sessionId re-arms cleanly.
        let restartedRunning = latch.observe(sessionId: "f2", totalDurationSeconds: 900, isFinished: false)
        #expect(!restartedRunning)
        let restartedFinish = latch.observe(sessionId: "f2", totalDurationSeconds: 900, isFinished: true)
        #expect(restartedFinish)

        // Negative control: opening FocusSessionView on an already-finished session never emits a spurious buzz.
        var freshLatch = FocusCompletionHapticLatch()
        let openedAlreadyFinished = freshLatch.observe(sessionId: "f3", totalDurationSeconds: 600, isFinished: true)
        #expect(!openedAlreadyFinished)
        let stayedFinished = freshLatch.observe(sessionId: "f3", totalDurationSeconds: 600, isFinished: true)
        #expect(!stayedFinished)

        // Negative control: reset clears prior observation so next observation re-seeds safely.
        latch.reset()
        let postResetAlreadyFinished = latch.observe(sessionId: "f2", totalDurationSeconds: 900, isFinished: true)
        #expect(!postResetAlreadyFinished)
    }

    @Test func appleHIGMetricsEnforces44PtTouchTargetFloor() {
        #expect(AppleHIGMetrics.minimumTouchTargetPt == 44.0)
        #expect(AppleHIGMetrics.resolvedTargetDimension(44.0) == 44.0)
        #expect(AppleHIGMetrics.resolvedTargetDimension(52.0) == 52.0)
        #expect(AppleHIGMetrics.resolvedTargetDimension(48.0, minimum: 48.0) == 48.0)

        // Negative controls: sub-44, zero, negative, and non-finite dimensions clamp cleanly to 44.0.
        #expect(AppleHIGMetrics.resolvedTargetDimension(24.0) == 44.0)
        #expect(AppleHIGMetrics.resolvedTargetDimension(36.0) == 44.0)
        #expect(AppleHIGMetrics.resolvedTargetDimension(0.0) == 44.0)
        #expect(AppleHIGMetrics.resolvedTargetDimension(-12.0) == 44.0)
        #expect(AppleHIGMetrics.resolvedTargetDimension(.nan) == 44.0)
        #expect(AppleHIGMetrics.resolvedTargetDimension(.infinity) == 44.0)
        #expect(AppleHIGMetrics.resolvedTargetDimension(20.0, minimum: .nan) == 44.0)
        #expect(AppleHIGMetrics.resolvedTargetDimension(20.0, minimum: -10.0) == 44.0)
    }

    @Test func figureZoomPolicyClampsTogglesStepsAndFormatsAccessibilityLabels() {
        #expect(FigureZoomPolicy.clampedScale(1.0) == 1.0)
        #expect(FigureZoomPolicy.clampedScale(2.25) == 2.25)
        #expect(FigureZoomPolicy.toggledDoubleTapScale(from: 1.0) == 2.0)
        #expect(FigureZoomPolicy.toggledDoubleTapScale(from: 2.0) == 1.0)
        #expect(FigureZoomPolicy.steppedScale(from: 1.0, delta: FigureZoomPolicy.stepDelta) == 1.5)
        #expect(FigureZoomPolicy.steppedScale(from: 1.5, delta: -FigureZoomPolicy.stepDelta) == 1.0)
        #expect(FigureZoomPolicy.canReset(scale: 1.1))
        #expect(FigureZoomPolicy.accessibilityZoomLabel(for: 1.0) == "100% zoom")
        #expect(FigureZoomPolicy.accessibilityZoomLabel(for: 2.0) == "200% zoom")

        // Negative controls: NaN, infinity, <= 0, and > maxScale clamp cleanly; <= 1.05 cannot reset.
        #expect(FigureZoomPolicy.clampedScale(.nan) == 1.0)
        #expect(FigureZoomPolicy.clampedScale(.infinity) == 1.0)
        #expect(FigureZoomPolicy.clampedScale(-3.0) == 1.0)
        #expect(FigureZoomPolicy.clampedScale(0.25) == 1.0)
        #expect(FigureZoomPolicy.clampedScale(9.0) == 3.5)
        #expect(!FigureZoomPolicy.canReset(scale: 1.0))
        #expect(!FigureZoomPolicy.canReset(scale: 1.04))
        #expect(FigureZoomPolicy.steppedScale(from: 3.5, delta: 1.0) == 3.5)
        #expect(FigureZoomPolicy.steppedScale(from: 1.0, delta: -1.0) == 1.0)
        #expect(FigureZoomPolicy.steppedScale(from: 2.0, delta: .nan) == 2.0)

        // Bounded pan clamping at 2.0x inside a 400x250 container with 920/500 SVG aspect ratio:
        // fittedWidth = 400, fittedHeight = 400 / 1.84 ≈ 217.39 -> scaled = 800 x 434.78 -> maxX = 200, maxY ≈ 92.39.
        let panned = FigureZoomPolicy.clampedOffset(
            width: 500,
            height: -500,
            scale: 2.0,
            containerWidth: 400,
            containerHeight: 250,
            aspectRatio: 920.0 / 500.0
        )
        #expect(abs(panned.width - 200.0) < 0.01)
        #expect(panned.height < 0 && abs(panned.height + 92.39) < 0.5)

        // Clamps above FigureZoomPolicy.maxScale (3.5x) rather than LightboxZoomGeometry's 4.0x.
        let maxClamped = FigureZoomPolicy.clampedOffset(
            width: 10_000,
            height: 0,
            scale: 9.0,
            containerWidth: 400,
            containerHeight: 400,
            aspectRatio: 1.0
        )
        // At 3.5x on 400x400: scaled = 1400 -> overhang = (1400 - 400) / 2 = 500.
        #expect(abs(maxClamped.width - 500.0) < 0.01)
        #expect(maxClamped.height == 0)

        // Negative controls: <= 1.05x, NaN/infinity, or zero container always return (0, 0).
        let unzoomed = FigureZoomPolicy.clampedOffset(
            width: 80, height: 80, scale: 1.05, containerWidth: 400, containerHeight: 250, aspectRatio: 1.0
        )
        #expect(unzoomed.width == 0 && unzoomed.height == 0)
        let invalidDims = FigureZoomPolicy.clampedOffset(
            width: .nan, height: .infinity, scale: 2.0, containerWidth: 400, containerHeight: 0, aspectRatio: 1.0
        )
        #expect(invalidDims.width == 0 && invalidDims.height == 0)
    }

    @Test func mediaDurationFormatterHandlesSubHourHoursAndInvalidInputs() {
        #expect(MediaDurationFormatter.clockString(seconds: 0) == "00:00")
        #expect(MediaDurationFormatter.clockString(seconds: 65.9) == "01:05")
        #expect(MediaDurationFormatter.clockString(seconds: 3599) == "59:59")
        #expect(MediaDurationFormatter.clockString(seconds: 3600) == "1:00:00")
        #expect(MediaDurationFormatter.clockString(seconds: 3909) == "1:05:09")
        #expect(MediaDurationFormatter.clockString(wholeSeconds: 7325) == "2:02:05")

        // Negative controls: negative, NaN, ±infinity, Int.min/Int.max, and huge finite durations never trap or overflow.
        #expect(MediaDurationFormatter.clockString(seconds: -5) == "00:00")
        #expect(MediaDurationFormatter.clockString(wholeSeconds: -120) == "00:00")
        #expect(MediaDurationFormatter.clockString(wholeSeconds: .min) == "00:00")
        #expect(MediaDurationFormatter.clockString(wholeSeconds: .max) == "99:59:59")
        #expect(MediaDurationFormatter.clockString(seconds: .nan) == "00:00")
        #expect(MediaDurationFormatter.clockString(seconds: .infinity) == "00:00")
        #expect(MediaDurationFormatter.clockString(seconds: -.infinity) == "00:00")
        #expect(MediaDurationFormatter.clockString(seconds: .greatestFiniteMagnitude) == "99:59:59")
    }

    @Test func cadenceBarMetricsScalesProportionallyAndClampsInvalidBounds() {
        #expect(CadenceBarMetrics.barHeight(count: 0, maxCount: 5, minHeight: 6, maxHeight: 40) == 6.0)
        #expect(CadenceBarMetrics.barHeight(count: 5, maxCount: 5, minHeight: 6, maxHeight: 40) == 40.0)
        let small = CadenceBarMetrics.barHeight(count: 1, maxCount: 10, minHeight: 6, maxHeight: 40)
        let medium = CadenceBarMetrics.barHeight(count: 5, maxCount: 10, minHeight: 6, maxHeight: 40)
        #expect(small > 6.0)
        #expect(medium > small)
        #expect(medium < 40.0)

        // Negative controls: negative counts, zero maxCount, count > maxCount, NaN/inverted bounds.
        #expect(CadenceBarMetrics.barHeight(count: -3, maxCount: 5, minHeight: 6, maxHeight: 40) == 6.0)
        #expect(CadenceBarMetrics.barHeight(count: 2, maxCount: 0, minHeight: 6, maxHeight: 40) == 6.0)
        #expect(CadenceBarMetrics.barHeight(count: 20, maxCount: 5, minHeight: 6, maxHeight: 40) == 40.0)
        let sanitized = CadenceBarMetrics.barHeight(count: 1, maxCount: 2, minHeight: .nan, maxHeight: -10)
        #expect(sanitized.isFinite && sanitized >= 6.0 && sanitized <= 40.0)
    }

    @Test func applePlatformCopyAdaptsSettingsTerminologyForMacAndIOS() {
        #expect(ApplePlatformCopy.settingsAppName(isMac: false) == "iOS Settings")
        #expect(ApplePlatformCopy.openSettingsTitle(isMac: false) == "Open iOS Settings")
        #expect(ApplePlatformCopy.openSettingsHint(isMac: false) == "Opens iOS Settings")

        #expect(ApplePlatformCopy.settingsAppName(isMac: true) == "System Settings")
        #expect(ApplePlatformCopy.openSettingsTitle(isMac: true) == "Open System Settings")
        #expect(ApplePlatformCopy.openSettingsHint(isMac: true) == "Opens System Settings")

        // Negative control: Mac copy must never leak "iOS".
        #expect(!ApplePlatformCopy.settingsAppName(isMac: true).contains("iOS"))
        #expect(!ApplePlatformCopy.openSettingsTitle(isMac: true).contains("iOS"))
        #expect(!ApplePlatformCopy.openSettingsHint(isMac: true).contains("iOS"))
    }

    @Test func widgetReloadTargetScopesDynamicWidgetsPrecisely() {
        #expect(WidgetReloadTarget.focusOnly.widgetKinds == [FocusWidgetTimeline.kind])
        #expect(WidgetReloadTarget.todayFilterOnly.widgetKinds == [WidgetReloadTarget.todayHubKind])
        #expect(WidgetReloadTarget.quickCaptureOnly.widgetKinds == [WidgetReloadTarget.quickCaptureKind])
        #expect(
            WidgetReloadTarget.actionsAndBriefing.widgetKinds
                == [WidgetReloadTarget.todayHubKind, WidgetReloadTarget.lockScreenKind]
        )
        #expect(
            WidgetReloadTarget.actionsAndQuickCapture.widgetKinds
                == [WidgetReloadTarget.todayHubKind, WidgetReloadTarget.lockScreenKind, WidgetReloadTarget.quickCaptureKind]
        )
        #expect(
            WidgetReloadTarget.actionsAndFocus.widgetKinds
                == [WidgetReloadTarget.todayHubKind, WidgetReloadTarget.lockScreenKind, FocusWidgetTimeline.kind]
        )
        #expect(
            WidgetReloadTarget.allDynamic.widgetKinds
                == [
                    WidgetReloadTarget.todayHubKind,
                    WidgetReloadTarget.lockScreenKind,
                    FocusWidgetTimeline.kind,
                    WidgetReloadTarget.quickCaptureKind,
                ]
        )

        #expect(
            WidgetReloadTarget.forActionMutation(affectsPendingSuggestions: false, affectsFocusSession: false)
                == .actionsAndBriefing
        )
        #expect(
            WidgetReloadTarget.forActionMutation(affectsPendingSuggestions: true, affectsFocusSession: false)
                == .actionsAndQuickCapture
        )
        #expect(
            WidgetReloadTarget.forActionMutation(affectsPendingSuggestions: false, affectsFocusSession: true)
                == .actionsAndFocus
        )
        #expect(
            WidgetReloadTarget.forActionMutation(affectsPendingSuggestions: true, affectsFocusSession: true)
                == .allDynamic
        )

        // Negative controls: Focus/filter/plain-task mutations do not wake QuickCaptureWidget;
        // autonomy-only mutations do not wake TodayHub, LockScreen, or Focus widgets.
        for target in [WidgetReloadTarget.focusOnly, .todayFilterOnly, .actionsAndBriefing, .actionsAndFocus] {
            #expect(!target.widgetKinds.contains(WidgetReloadTarget.quickCaptureKind))
        }
        #expect(!WidgetReloadTarget.quickCaptureOnly.widgetKinds.contains(WidgetReloadTarget.todayHubKind))
        #expect(!WidgetReloadTarget.quickCaptureOnly.widgetKinds.contains(FocusWidgetTimeline.kind))
    }

    @Test func externalStoreChangeScopeGatesEventKitAndReportWarming() {
        let baseTask = ActionItem(
            id: "act_1",
            sessionId: "s1",
            kind: .task,
            title: "Ship build",
            status: .created
        )
        let completedTask = ActionItem(
            id: "act_1",
            sessionId: "s1",
            kind: .task,
            title: "Ship build",
            status: .completed
        )
        var highPriorityTask = baseTask
        highPriorityTask.priority = .urgent
        var recurringTask = baseTask
        recurringTask.recurrence = .weekly

        var researchGenerating = ActionItem(
            id: "act_r1",
            sessionId: "s1",
            kind: .searchQuery,
            title: "Battery study",
            status: .completed,
            whitePaperId: "wp_1",
            whitePaperStatus: .completed
        )
        researchGenerating.infographicStatus = .rendering
        var researchCompleted = researchGenerating
        researchCompleted.infographicStatus = .completed
        var researchNewVariant = researchCompleted
        researchNewVariant.infographicVariantCount = 2

        let briefOnlyQuery = ActionItem(
            id: "act_r2",
            sessionId: "s1",
            kind: .searchQuery,
            title: "Quick brief query",
            status: .completed
        )

        // Negative control: unchanged or stale diskVersion triggers neither reminders nor report warming.
        let stale = ExternalStoreChangeScope.classify(
            previousVersion: 5,
            diskVersion: 5,
            sameAccount: true,
            previousActions: [baseTask],
            diskActions: [completedTask],
            previousSyncReminders: true,
            diskSyncReminders: true
        )
        #expect(stale == ExternalStoreChangeScope(hasNewerVersion: false, affectsReminders: false, affectsResearchReports: false))

        // Negative control: newer version with identical actions (e.g. Focus timer or widget filter change) skips both.
        let focusOnly = ExternalStoreChangeScope.classify(
            previousVersion: 5,
            diskVersion: 6,
            sameAccount: true,
            previousActions: [baseTask, researchCompleted],
            diskActions: [baseTask, researchCompleted],
            previousSyncReminders: true,
            diskSyncReminders: true
        )
        #expect(focusOnly == ExternalStoreChangeScope(hasNewerVersion: true, affectsReminders: false, affectsResearchReports: false))

        // Positive control: task completion, priority change, or recurrence change affects reminders without report warming.
        let taskMutated = ExternalStoreChangeScope.classify(
            previousVersion: 5,
            diskVersion: 6,
            sameAccount: true,
            previousActions: [baseTask, researchCompleted],
            diskActions: [completedTask, researchCompleted],
            previousSyncReminders: true,
            diskSyncReminders: true
        )
        #expect(taskMutated == ExternalStoreChangeScope(hasNewerVersion: true, affectsReminders: true, affectsResearchReports: false))

        let priorityMutated = ExternalStoreChangeScope.classify(
            previousVersion: 5,
            diskVersion: 6,
            sameAccount: true,
            previousActions: [baseTask],
            diskActions: [highPriorityTask],
            previousSyncReminders: true,
            diskSyncReminders: true
        )
        #expect(priorityMutated == ExternalStoreChangeScope(hasNewerVersion: true, affectsReminders: true, affectsResearchReports: false))

        let recurrenceMutated = ExternalStoreChangeScope.classify(
            previousVersion: 5,
            diskVersion: 6,
            sameAccount: true,
            previousActions: [baseTask],
            diskActions: [recurringTask],
            previousSyncReminders: true,
            diskSyncReminders: true
        )
        #expect(recurrenceMutated == ExternalStoreChangeScope(hasNewerVersion: true, affectsReminders: true, affectsResearchReports: false))

        // Negative control: task mutation while syncAppleReminders is disabled does not trigger EventKit scan.
        let remindersDisabled = ExternalStoreChangeScope.classify(
            previousVersion: 5,
            diskVersion: 6,
            sameAccount: true,
            previousActions: [baseTask],
            diskActions: [completedTask],
            previousSyncReminders: false,
            diskSyncReminders: false
        )
        #expect(remindersDisabled.affectsReminders == false)

        // Positive control: infographic generating -> completed transition triggers report warming without EventKit scan.
        let studioFinished = ExternalStoreChangeScope.classify(
            previousVersion: 5,
            diskVersion: 6,
            sameAccount: true,
            previousActions: [baseTask, researchGenerating],
            diskActions: [baseTask, researchCompleted],
            previousSyncReminders: true,
            diskSyncReminders: true
        )
        #expect(studioFinished == ExternalStoreChangeScope(hasNewerVersion: true, affectsReminders: false, affectsResearchReports: true))

        // Positive control: variant count increment triggers report warming.
        let variantAdded = ExternalStoreChangeScope.classify(
            previousVersion: 5,
            diskVersion: 6,
            sameAccount: true,
            previousActions: [researchCompleted],
            diskActions: [researchNewVariant],
            previousSyncReminders: true,
            diskSyncReminders: true
        )
        #expect(variantAdded.affectsResearchReports == true)

        // Positive control: brief-only searchQuery (whitePaperId == nil) addition triggers report warming.
        let briefAdded = ExternalStoreChangeScope.classify(
            previousVersion: 5,
            diskVersion: 6,
            sameAccount: true,
            previousActions: [baseTask],
            diskActions: [baseTask, briefOnlyQuery],
            previousSyncReminders: true,
            diskSyncReminders: true
        )
        #expect(briefAdded == ExternalStoreChangeScope(hasNewerVersion: true, affectsReminders: false, affectsResearchReports: true))
    }

    @Test func spotlightPurgeGateAndBiometryProbePolicyCoalesceRepeatedWork() {
        var spotlight = SpotlightPurgeGate()
        #expect(spotlight.shouldPurgeOnDisabledSync() == true)
        // Negative control: subsequent persists while disabled do not re-purge.
        #expect(spotlight.shouldPurgeOnDisabledSync() == false)
        #expect(spotlight.shouldPurgeOnDisabledSync() == false)
        spotlight.noteEnabled()
        #expect(spotlight.shouldPurgeOnDisabledSync() == true)

        var biometry = BiometryProbePolicy()
        #expect(biometry.shouldProbe() == true)
        // Negative control: duplicate probe in same foreground cycle (e.g. didBecomeActive after willEnterForeground) skipped.
        #expect(biometry.shouldProbe() == false)
        // Force probe still runs when explicitly requested (e.g. after background return or manual check).
        #expect(biometry.shouldProbe(force: true) == true)
        biometry.noteDidEnterBackground()
        #expect(biometry.shouldProbe() == true)
        #expect(biometry.shouldProbe() == false)
    }

    @Test func parallaxMotionPolicyAndLightboxZoomGeometryClampSafely() {
        // Reduce Motion gates 60Hz parallax gyroscope both initially and at runtime.
        #expect(AppleMotionPolicy.initialParallaxGyroEnabled(reduceMotion: false) == true)
        #expect(AppleMotionPolicy.initialParallaxGyroEnabled(reduceMotion: true) == false)
        #expect(AppleMotionPolicy.effectiveParallaxGyroEnabled(userEnabled: true, reduceMotion: false) == true)
        // Negative controls: Reduce Motion or user-disabled forces gyro off.
        #expect(AppleMotionPolicy.effectiveParallaxGyroEnabled(userEnabled: true, reduceMotion: true) == false)
        #expect(AppleMotionPolicy.effectiveParallaxGyroEnabled(userEnabled: false, reduceMotion: false) == false)

        // Scale clamping & stepping (including NaN/infinity/negative negative controls).
        #expect(LightboxZoomGeometry.clampedScale(2.5) == 2.5)
        #expect(LightboxZoomGeometry.clampedScale(0.2) == 1.0)
        #expect(LightboxZoomGeometry.clampedScale(9.0) == 4.0)
        #expect(LightboxZoomGeometry.clampedScale(.nan) == 1.0)
        #expect(LightboxZoomGeometry.clampedScale(.infinity) == 1.0)
        #expect(LightboxZoomGeometry.clampedScale(-3.0) == 1.0)
        #expect(LightboxZoomGeometry.nextZoomInScale(from: 1.0) == 1.75)
        #expect(LightboxZoomGeometry.nextZoomInScale(from: 3.8) == 4.0)
        #expect(LightboxZoomGeometry.nextZoomOutScale(from: 2.5) == 1.75)
        #expect(LightboxZoomGeometry.nextZoomOutScale(from: 1.5) == 1.0)

        // Portrait poster (aspect 0.5) inside landscape iPad viewport (1000x800) fits at 400x800:
        // At 2.0x zoom -> scaled 800x1600 -> horizontal overflow = 0 (stays centered!), vertical overflow = 400pt.
        let portraitAt2x = LightboxZoomGeometry.clampedOffset(
            width: 300,
            height: 900,
            scale: 2.0,
            containerWidth: 1000,
            containerHeight: 800,
            imageAspectRatio: 0.5
        )
        #expect(portraitAt2x.width == 0)
        #expect(portraitAt2x.height == 400)

        // At 3.0x zoom -> scaled 1200x2400 -> horizontal overflow = 100pt, vertical overflow = 800pt.
        let portraitAt3x = LightboxZoomGeometry.clampedOffset(
            width: -250,
            height: -950,
            scale: 3.0,
            containerWidth: 1000,
            containerHeight: 800,
            imageAspectRatio: 0.5
        )
        #expect(portraitAt3x.width == -100)
        #expect(portraitAt3x.height == -800)

        // Negative controls: 1x zoom, zero container, or non-finite values always return (0, 0).
        let atOneX = LightboxZoomGeometry.clampedOffset(
            width: 120, height: 120, scale: 1.0, containerWidth: 800, containerHeight: 600, imageAspectRatio: 1.0
        )
        #expect(atOneX.width == 0 && atOneX.height == 0)
        let zeroBox = LightboxZoomGeometry.clampedOffset(
            width: 120, height: 120, scale: 3.0, containerWidth: 0, containerHeight: 600, imageAspectRatio: 1.0
        )
        #expect(zeroBox.width == 0 && zeroBox.height == 0)
        let nanOffset = LightboxZoomGeometry.clampedOffset(
            width: .nan, height: .infinity, scale: 3.0, containerWidth: 800, containerHeight: 600, imageAspectRatio: 1.0
        )
        #expect(nanOffset.width == 0 && nanOffset.height == 0)

        // Variant keyboard stepping & boundary negative controls.
        #expect(LightboxZoomGeometry.stepVariantIndex(current: 0, delta: 1, count: 3) == 1)
        #expect(LightboxZoomGeometry.stepVariantIndex(current: 2, delta: -1, count: 3) == 1)
        #expect(LightboxZoomGeometry.stepVariantIndex(current: 0, delta: -1, count: 3) == nil)
        #expect(LightboxZoomGeometry.stepVariantIndex(current: 2, delta: 1, count: 3) == nil)
        #expect(LightboxZoomGeometry.stepVariantIndex(current: 0, delta: 1, count: 1) == nil)
        #expect(LightboxZoomGeometry.stepVariantIndex(current: 1, delta: 0, count: 3) == nil)
    }

    @Test func wrappingRowLayoutPolicyAndSelectionAccessibilityFormatterHandleEdgeCases() {
        // Negative control: empty items produce zero bounds and no placements.
        let empty = WrappingRowLayoutPolicy.layout(itemSizes: [], maxWidth: 300)
        #expect(empty == WrappingRowLayoutPolicy.LayoutResult(totalWidth: 0, totalHeight: 0, placements: []))

        // Multi-row wrapping with variable row heights centers shorter items vertically within their row.
        let wrapped = WrappingRowLayoutPolicy.layout(
            itemSizes: [
                .init(width: 80, height: 20),
                .init(width: 90, height: 24),
                .init(width: 60, height: 20),
            ],
            maxWidth: 200,
            horizontalSpacing: 6,
            verticalSpacing: 8
        )
        // Row 1: 80 + 6 + 90 = 176 (<= 200), height 24 -> item0 y = 2, item1 y = 0.
        // Row 2: 60 (> 200 if appended: 176 + 6 + 60 = 242), y = 24 + 8 = 32, height 20.
        #expect(wrapped.placements.count == 3)
        #expect(wrapped.placements[0] == .init(x: 0, y: 2, width: 80, height: 20))
        #expect(wrapped.placements[1] == .init(x: 86, y: 0, width: 90, height: 24))
        #expect(wrapped.placements[2] == .init(x: 0, y: 32, width: 60, height: 20))
        #expect(wrapped.totalWidth == 176)
        #expect(wrapped.totalHeight == 52)

        // Oversized single item clamps cleanly to maxWidth so AX5 chips never overflow cards.
        let oversized = WrappingRowLayoutPolicy.layout(
            itemSizes: [.init(width: 340, height: 28)],
            maxWidth: 220,
            horizontalSpacing: 6,
            verticalSpacing: 6
        )
        #expect(oversized.totalWidth == 220)
        #expect(oversized.placements.first?.width == 220)

        // Unconstrained (.infinity) width keeps all items on a single row.
        let singleRow = WrappingRowLayoutPolicy.layout(
            itemSizes: [.init(width: 100, height: 20), .init(width: 100, height: 20)],
            maxWidth: .infinity,
            horizontalSpacing: 8,
            verticalSpacing: 6
        )
        #expect(singleRow.totalWidth == 208)
        #expect(singleRow.totalHeight == 20)
        #expect(singleRow.placements[1].y == 0)

        // Negative controls: NaN / negative item dimensions and negative spacing clamp safely to 0.
        let sanitized = WrappingRowLayoutPolicy.layout(
            itemSizes: [.init(width: .nan, height: -5), .init(width: .infinity, height: 18)],
            maxWidth: 150,
            horizontalSpacing: -10,
            verticalSpacing: .nan
        )
        #expect(sanitized.totalWidth.isFinite && sanitized.totalWidth == 0)
        #expect(sanitized.totalHeight.isFinite && sanitized.totalHeight == 18)

        // SelectionAccessibilityFormatter positive & negative controls.
        #expect(
            SelectionAccessibilityFormatter.combinedLabel(title: "Editorial", detail: "Magazine serif layout")
                == "Editorial, Magazine serif layout"
        )
        #expect(SelectionAccessibilityFormatter.combinedLabel(title: "Editorial", detail: nil) == "Editorial")
        #expect(SelectionAccessibilityFormatter.combinedLabel(title: "  Tufte  ", detail: "   \n ") == "Tufte")
        #expect(SelectionAccessibilityFormatter.combinedLabel(title: "   ", detail: "Subtitle only") == "Subtitle only")
    }

    @Test func externalWebURLValidatesHTTPAndHTTPSWithHostAndRejectsNonWebSchemes() {
        // Valid http/https URLs (trimmed, case-insensitive scheme, preserving path/query/fragment).
        let slides = ExternalWebURL.validated("  https://docs.google.com/presentation/d/abc123/edit?usp=sharing#slide=id.p  ")
        #expect(slides?.absoluteString == "https://docs.google.com/presentation/d/abc123/edit?usp=sharing#slide=id.p")

        let upper = ExternalWebURL.validated("HTTPS://Example.COM/r/tok123")
        #expect(upper?.host == "Example.COM")

        let local = ExternalWebURL.validated("http://127.0.0.1:8080/r/tok123")
        #expect(local?.absoluteString == "http://127.0.0.1:8080/r/tok123")

        // URL overload mirrors String validation.
        #expect(ExternalWebURL.validated(URL(string: "https://drive.google.com/file/d/xyz")) != nil)
        #expect(ExternalWebURL.validated(URL(string: "tel:+15551234567")) == nil)
        #expect(ExternalWebURL.validated(nil as URL?) == nil)

        // Negative controls: non-web schemes, hostless URLs, control chars, whitespace, and nil return nil.
        let rejected = [
            "",
            "   \n\t ",
            "tel:+15551234567",
            "sms:5551234",
            "file:///etc/passwd",
            "javascript:alert(1)",
            "shortcuts://run-shortcut?name=Meeker",
            "meeker://capture",
            "data:text/html,<h1>x</h1>",
            "https://",
            "http://",
            "https:///only-path",
            "https://example.com/a\nb",
            "https://example.com/has space",
        ]
        for candidate in rejected {
            #expect(ExternalWebURL.validated(candidate) == nil)
        }
        #expect(ExternalWebURL.validated(nil as String?) == nil)

        // storyShareURL appends /story cleanly and preserves query items while rejecting unsafe schemes.
        #expect(
            ExternalWebURL.storyShareURL(from: "https://meeker.example.com/r/tok123/")?.absoluteString
                == "https://meeker.example.com/r/tok123/story"
        )
        #expect(
            ExternalWebURL.storyShareURL(from: "https://meeker.example.com/r/tok123/story")?.absoluteString
                == "https://meeker.example.com/r/tok123/story"
        )
        #expect(
            ExternalWebURL.storyShareURL(from: "https://meeker.example.com/r/tok123?v=2")?.absoluteString
                == "https://meeker.example.com/r/tok123/story?v=2"
        )
        #expect(ExternalWebURL.storyShareURL(from: "javascript:alert(1)") == nil)
        #expect(ExternalWebURL.storyShareURL(from: "meeker://r/tok123") == nil)
        #expect(ExternalWebURL.storyShareURL(from: "https://") == nil)
    }

    @Test func pendingModalTransitionAndLiveInfographicLightboxResolverWorkDeterministically() {
        // PendingModalTransition fires at most once on consume(), stays nil on manual dismiss, and respects cancel/overwrite.
        var slot = PendingModalTransition<String>()
        let emptyConsume = slot.consume()
        #expect(emptyConsume == nil)

        slot.schedule("openCreator")
        slot.schedule("openShare")
        let firstConsume = slot.consume()
        let secondConsume = slot.consume()
        #expect(firstConsume == "openShare")
        #expect(secondConsume == nil)

        slot.schedule("openRefine")
        slot.cancel()
        let afterCancel = slot.consume()
        #expect(afterCancel == nil)

        // LiveInfographicLightboxResolver reflects live deletions (2 -> 1 -> 0) and drops stale pre-deletion driveUrl.
        let v1 = InfographicVariant(
            id: "v1",
            assetId: "asset_1",
            visualThemeId: "editorial",
            visualThemeName: "Editorial",
            title: "Variant 1",
            driveUrl: "https://drive.google.com/file/d/v1",
            createdAt: "2026-12-25T10:00:00Z"
        )
        let v2 = InfographicVariant(
            id: "v2",
            assetId: "asset_2",
            visualThemeId: "swiss",
            visualThemeName: "Swiss",
            title: "Variant 2",
            driveUrl: "https://drive.google.com/file/d/v2",
            createdAt: "2026-12-25T10:01:00Z"
        )

        var liveReport = WhitePaperReport(id: "wp_1", actionItemId: "act_1", query: "Q", title: "Title")
        liveReport.infographicStatus = .completed
        liveReport.infographicVariants = [v2]
        liveReport.infographicDriveUrl = "https://drive.google.com/file/d/v2"

        let afterFirstDelete = LiveInfographicLightboxResolver.resolve(
            liveReport: liveReport,
            fallbackVariants: [v1, v2],
            fallbackDriveUrl: "https://drive.google.com/file/d/v1"
        )
        #expect(afterFirstDelete.variants == [v2])
        #expect(afterFirstDelete.fallbackDriveUrl == "https://drive.google.com/file/d/v2")

        // Deleting the final variant yields empty variants and nil driveUrl so the lightbox auto-dismisses cleanly.
        liveReport.infographicStatus = nil
        liveReport.infographicVariants = []
        liveReport.infographicAssetId = nil
        liveReport.infographicDriveUrl = nil
        let afterFinalDelete = LiveInfographicLightboxResolver.resolve(
            liveReport: liveReport,
            fallbackVariants: [v1, v2],
            fallbackDriveUrl: "https://drive.google.com/file/d/v1"
        )
        #expect(afterFinalDelete.variants.isEmpty)
        #expect(afterFinalDelete.fallbackDriveUrl == nil)

        // Negative control: temporarily nil liveReport falls back to initial presentation snapshot instead of dismissing.
        let fallback = LiveInfographicLightboxResolver.resolve(
            liveReport: nil,
            fallbackVariants: [v1, v2],
            fallbackDriveUrl: "https://drive.google.com/file/d/v1"
        )
        #expect(fallback.variants == [v1, v2])
        #expect(fallback.fallbackDriveUrl == "https://drive.google.com/file/d/v1")
    }

    @Test func transcriptDraftSyncPolicyProtectsDirtyEditsWhileSyncingUneditedDrafts() {
        // Unedited draft accepts incoming background updates seamlessly.
        let cleanUpdate = TranscriptDraftSyncPolicy.resolveIncomingUpdate(
            draft: "Book flight to Denver",
            baseline: "Book flight to Denver",
            incoming: "Book flight to Denver tomorrow at 9 AM"
        )
        #expect(cleanUpdate.draft == "Book flight to Denver tomorrow at 9 AM")
        #expect(cleanUpdate.hasUnappliedRemoteUpdate == false)

        // Dirty user draft must NEVER be clobbered by background STT or live sync updates.
        let dirtyUpdate = TranscriptDraftSyncPolicy.resolveIncomingUpdate(
            draft: "Book flight to Denver on Friday",
            baseline: "Book flight to Denver",
            incoming: "Book flight to Denver tomorrow at 9 AM"
        )
        #expect(dirtyUpdate.draft == "Book flight to Denver on Friday")
        #expect(dirtyUpdate.hasUnappliedRemoteUpdate == true)

        // Consecutive remote updates while still dirty continue preserving user draft.
        let secondDirtyUpdate = TranscriptDraftSyncPolicy.resolveIncomingUpdate(
            draft: dirtyUpdate.draft,
            baseline: "Book flight to Denver",
            incoming: "Book flight to Denver next week"
        )
        #expect(secondDirtyUpdate.draft == "Book flight to Denver on Friday")
        #expect(secondDirtyUpdate.hasUnappliedRemoteUpdate == true)

        // If incoming bounces back to baseline (A -> B -> A) while draft is dirty, the unapplied-update notice clears cleanly.
        let bouncedBack = TranscriptDraftSyncPolicy.resolveIncomingUpdate(
            draft: "Book flight to Denver on Friday",
            baseline: "Book flight to Denver",
            incoming: "Book flight to Denver"
        )
        #expect(bouncedBack.draft == "Book flight to Denver on Friday")
        #expect(bouncedBack.hasUnappliedRemoteUpdate == false)

        // If incoming matches the user's draft, the unapplied-update notice clears cleanly.
        let matched = TranscriptDraftSyncPolicy.resolveIncomingUpdate(
            draft: "Book flight to Denver on Friday",
            baseline: "Book flight to Denver",
            incoming: "Book flight to Denver on Friday"
        )
        #expect(matched.draft == "Book flight to Denver on Friday")
        #expect(matched.hasUnappliedRemoteUpdate == false)
    }
}
