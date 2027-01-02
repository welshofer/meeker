import Foundation
#if canImport(ImageIO)
import ImageIO
#endif
#if canImport(NaturalLanguage)
import NaturalLanguage
#endif

/// Deterministic lock state machine for Apple LocalAuthentication (Face ID / Touch ID / Optic ID).
public struct BiometricLockPolicy: Equatable, Sendable {
    public var isEnabled: Bool
    public var graceIntervalSeconds: TimeInterval
    public private(set) var isLocked: Bool
    public private(set) var backgroundedAt: Date?
    public private(set) var pendingDeepLink: URL?
    public private(set) var needsAutoPrompt: Bool

    public init(isEnabled: Bool, graceIntervalSeconds: TimeInterval = 5, startLocked: Bool? = nil) {
        self.isEnabled = isEnabled
        self.graceIntervalSeconds = max(0, graceIntervalSeconds)
        let initiallyLocked = startLocked ?? isEnabled
        self.isLocked = initiallyLocked
        self.pendingDeepLink = nil
        self.needsAutoPrompt = initiallyLocked
    }

    public var shouldAllowCommands: Bool {
        !isLocked
    }

    public var requiresAuthenticationToDisable: Bool {
        isEnabled
    }

    public func canDisable(authenticated: Bool, deviceSupportsAuthentication: Bool) -> Bool {
        guard isEnabled else { return true }
        if !deviceSupportsAuthentication {
            return true
        }
        return authenticated
    }

    private mutating func lockIfGraceExpired(at now: Date) {
        guard isEnabled else {
            isLocked = false
            backgroundedAt = nil
            needsAutoPrompt = false
            return
        }
        if let leftAt = backgroundedAt, now.timeIntervalSince(leftAt) >= graceIntervalSeconds {
            isLocked = true
            needsAutoPrompt = true
            backgroundedAt = nil
        }
    }

    /// Returns `url` immediately when unlocked (after checking grace expiry); queues `url` (latest wins) and returns `nil` when locked.
    public mutating func routeOrQueueDeepLink(_ url: URL, at now: Date = Date()) -> URL? {
        lockIfGraceExpired(at: now)
        if isLocked {
            pendingDeepLink = url
            return nil
        }
        return url
    }

    /// Atomically returns and clears any queued deep link once unlocked; returns `nil` while locked.
    public mutating func takePendingDeepLink() -> URL? {
        guard !isLocked else { return nil }
        let pending = pendingDeepLink
        pendingDeepLink = nil
        return pending
    }

    /// Consumes the one-shot auto-prompt flag for the current lock episode so cancelling Face ID
    /// (which triggers an `.inactive -> .active` transition) never re-prompts in a loop.
    public mutating func consumeAutoPromptIfNeeded() -> Bool {
        guard isLocked, needsAutoPrompt else { return false }
        needsAutoPrompt = false
        return true
    }

    public mutating func noteBackgrounded(at now: Date = Date()) {
        guard isEnabled else {
            isLocked = false
            backgroundedAt = nil
            needsAutoPrompt = false
            return
        }
        if backgroundedAt == nil {
            backgroundedAt = now
        }
        if isLocked {
            needsAutoPrompt = true
        }
    }

    public mutating func noteWillEnterForeground(at now: Date = Date()) {
        guard isEnabled else {
            isLocked = false
            backgroundedAt = nil
            needsAutoPrompt = false
            return
        }
        lockIfGraceExpired(at: now)
        backgroundedAt = nil
    }

    public mutating func noteBecameActive(at now: Date = Date()) {
        guard isEnabled else {
            isLocked = false
            backgroundedAt = nil
            needsAutoPrompt = false
            return
        }
        lockIfGraceExpired(at: now)
        backgroundedAt = nil
    }

    public mutating func markUnlocked() {
        isLocked = false
        backgroundedAt = nil
        needsAutoPrompt = false
    }

    /// Evaluates grace expiry and returns `true` only when background mutations (such as
    /// Lock Screen notification quick actions) are permitted under the current lock state.
    public mutating func shouldAllowBackgroundMutation(at now: Date = Date()) -> Bool {
        lockIfGraceExpired(at: now)
        return !isLocked
    }

    /// App-switcher snapshots must always be redacted when biometric lock is enabled so notes
    /// cannot leak during the short background grace window, even if the separate switcher toggle is off.
    public static func shouldHideInAppSwitcher(
        biometricLockEnabled: Bool,
        hideInAppSwitcherPreference: Bool
    ) -> Bool {
        biometricLockEnabled || hideInAppSwitcherPreference
    }

    public mutating func setEnabled(_ enabled: Bool) {
        isEnabled = enabled
        if !enabled {
            isLocked = false
            backgroundedAt = nil
            pendingDeepLink = nil
            needsAutoPrompt = false
        }
    }
}

/// Synchronizes the biometric app-lock preference between the app's standard `UserDefaults`
/// and the shared App Group suite so WidgetKit and Siri App Intents can respect app lock.
public enum BiometricLockPreferenceStore {
    public static let key = "meeker.apple.biometricLockEnabled"

    public static func load(
        standard: UserDefaults = .standard,
        shared: UserDefaults?
    ) -> Bool {
        if let shared, shared.object(forKey: key) != nil {
            return shared.bool(forKey: key)
        }
        let value = standard.bool(forKey: key)
        if let shared, standard.object(forKey: key) != nil {
            shared.set(value, forKey: key)
        }
        return value
    }

    public static func save(
        _ enabled: Bool,
        standard: UserDefaults = .standard,
        shared: UserDefaults?
    ) {
        standard.set(enabled, forKey: key)
        shared?.set(enabled, forKey: key)
    }

    public static func isEnabledInAppGroup(
        suiteName: String = SharedStore.resolvedAppGroupIdentifier()
    ) -> Bool {
        guard let shared = UserDefaults(suiteName: suiteName) else { return false }
        return shared.bool(forKey: key)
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

/// On-device Apple `NaturalLanguage` engine powering offline language detection
/// (`NLLanguageRecognizer`) and named-entity extraction (`NLTagger`) across iOS, iPadOS, and macOS.
public enum AppleNaturalLanguageEngine {
    public static func dominantLanguageCode(for text: String) -> String? {
        let sample = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(1_024))
        guard sample.count >= 8 else { return nil }
        #if canImport(NaturalLanguage)
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(sample)
        guard let lang = recognizer.dominantLanguage, lang != .undetermined else { return nil }
        return lang.rawValue
        #else
        return nil
        #endif
    }

    public static func extractNamedEntities(from text: String, limit: Int = 8) -> [String] {
        let sample = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(2_048))
        guard !sample.isEmpty, limit > 0 else { return [] }
        #if canImport(NaturalLanguage)
        let tagger = NLTagger(tagSchemes: [.nameType])
        tagger.string = sample
        let options: NLTagger.Options = [.omitPunctuation, .omitWhitespace, .joinNames]
        let allowed: Set<NLTag> = [.personalName, .placeName, .organizationName]
        var seen: Set<String> = []
        var entities: [String] = []
        tagger.enumerateTags(in: sample.startIndex..<sample.endIndex, unit: .word, scheme: .nameType, options: options) { tag, range in
            guard let tag, allowed.contains(tag) else { return true }
            let token = String(sample[range]).trimmingCharacters(in: .whitespacesAndNewlines)
            let key = token.lowercased()
            if token.count >= 2 && !seen.contains(key) {
                seen.insert(key)
                entities.append(token)
            }
            return entities.count < limit
        }
        return entities
        #else
        return []
        #endif
    }
}

/// Platform-independent CoreHaptics pattern definitions played on Apple Taptic Engine hardware.
public enum AppleHapticSignature: String, CaseIterable, Sendable, Equatable {
    case voiceStart
    case voiceStop
    case actionApproved
    case focusComplete
    case scheduleConflict

    public struct Pulse: Equatable, Sendable {
        public let relativeTime: TimeInterval
        public let intensity: Float
        public let sharpness: Float

        public init(relativeTime: TimeInterval, intensity: Float, sharpness: Float) {
            self.relativeTime = max(0, relativeTime)
            self.intensity = min(1, max(0, intensity))
            self.sharpness = min(1, max(0, sharpness))
        }
    }

    public var pulses: [Pulse] {
        switch self {
        case .voiceStart:
            return [
                Pulse(relativeTime: 0.0, intensity: 0.55, sharpness: 0.45),
                Pulse(relativeTime: 0.065, intensity: 0.85, sharpness: 0.72),
            ]
        case .voiceStop:
            return [
                Pulse(relativeTime: 0.0, intensity: 0.70, sharpness: 0.55),
                Pulse(relativeTime: 0.08, intensity: 0.35, sharpness: 0.25),
            ]
        case .actionApproved:
            return [
                Pulse(relativeTime: 0.0, intensity: 0.60, sharpness: 0.65),
                Pulse(relativeTime: 0.055, intensity: 0.90, sharpness: 0.80),
            ]
        case .focusComplete:
            return [
                Pulse(relativeTime: 0.0, intensity: 0.55, sharpness: 0.50),
                Pulse(relativeTime: 0.11, intensity: 0.75, sharpness: 0.68),
                Pulse(relativeTime: 0.22, intensity: 0.95, sharpness: 0.85),
            ]
        case .scheduleConflict:
            return [
                Pulse(relativeTime: 0.0, intensity: 0.85, sharpness: 0.90),
                Pulse(relativeTime: 0.09, intensity: 0.85, sharpness: 0.90),
            ]
        }
    }

    /// Gate CoreHaptics playback on both the user's Haptics preference and hardware Taptic capability.
    public static func shouldPlay(hapticsEnabled: Bool, hardwareSupportsHaptics: Bool) -> Bool {
        hapticsEnabled && hardwareSupportsHaptics
    }
}

/// Deterministic one-shot latch so a Focus timer plays `.focusComplete` exactly once
/// when a live countdown crosses `00:00`, never buzzing on initial open of an already-finished
/// timer or repeated SwiftUI redraws, while re-arming if the user extends or restarts the timer.
public struct FocusCompletionHapticLatch: Equatable, Sendable {
    public struct Key: Equatable, Hashable, Sendable {
        public let sessionId: String
        public let totalDurationSeconds: Int

        public init(sessionId: String, totalDurationSeconds: Int) {
            self.sessionId = sessionId
            self.totalDurationSeconds = totalDurationSeconds
        }
    }

    private var lastKey: Key?
    private var lastWasFinished = false

    public init() {}

    /// Records the finished state for `(sessionId, totalDurationSeconds)`.
    /// Returns `true` strictly on a `false -> true` transition for the same key.
    public mutating func observe(
        sessionId: String,
        totalDurationSeconds: Int,
        isFinished: Bool
    ) -> Bool {
        let key = Key(sessionId: sessionId, totalDurationSeconds: totalDurationSeconds)
        if lastKey != key {
            lastKey = key
            lastWasFinished = isFinished
            return false
        }
        let transitionedToFinished = !lastWasFinished && isFinished
        lastWasFinished = isFinished
        return transitionedToFinished
    }

    public mutating func reset() {
        lastKey = nil
        lastWasFinished = false
    }
}

/// Centralized policy for honoring Apple's system-wide Reduce Motion accessibility preference.
public enum AppleMotionPolicy {
    public static func shouldAnimate(reduceMotion: Bool) -> Bool {
        !reduceMotion
    }

    public static func effectiveDuration(_ defaultDuration: Double, reduceMotion: Bool) -> Double {
        guard !reduceMotion, defaultDuration.isFinite, defaultDuration > 0 else {
            return 0
        }
        return defaultDuration
    }

    /// Initial gyroscope tilt state when opening a 2.5D Parallax Story: defaults off when
    /// Reduce Motion is enabled so 60 Hz CoreMotion tilt never starts unexpectedly.
    public static func initialParallaxGyroEnabled(reduceMotion: Bool) -> Bool {
        !reduceMotion
    }

    /// Effective gyroscope tilt state after applying Reduce Motion accessibility preference.
    public static func effectiveParallaxGyroEnabled(userEnabled: Bool, reduceMotion: Bool) -> Bool {
        userEnabled && !reduceMotion
    }
}

/// Pure, aspect-ratio-aware zoom, pan-clamping, and variant-stepping geometry for the fullscreen
/// Infographic Lightbox (matches SwiftUI `.scaledToFit().scaleEffect(scale).offset(offset)`).
public enum LightboxZoomGeometry: Sendable {
    public static let minScale: Double = 1.0
    public static let maxScale: Double = 4.0
    public static let doubleTapScale: Double = 2.25
    public static let zoomStep: Double = 0.75

    public static func clampedScale(_ proposed: Double) -> Double {
        guard proposed.isFinite else { return minScale }
        return min(maxScale, max(minScale, proposed))
    }

    public static func nextZoomInScale(from current: Double) -> Double {
        clampedScale(clampedScale(current) + zoomStep)
    }

    public static func nextZoomOutScale(from current: Double) -> Double {
        let next = clampedScale(current) - zoomStep
        return next <= 1.05 ? minScale : clampedScale(next)
    }

    public static func clampedOffset(
        width: Double,
        height: Double,
        scale: Double,
        containerWidth: Double,
        containerHeight: Double,
        imageAspectRatio: Double? = nil
    ) -> (width: Double, height: Double) {
        let safeScale = clampedScale(scale)
        guard safeScale > minScale,
              containerWidth.isFinite, containerWidth > 0,
              containerHeight.isFinite, containerHeight > 0 else {
            return (0, 0)
        }
        let fittedWidth: Double
        let fittedHeight: Double
        if let aspect = imageAspectRatio, aspect.isFinite, aspect > 0 {
            let containerAspect = containerWidth / containerHeight
            if aspect >= containerAspect {
                fittedWidth = containerWidth
                fittedHeight = containerWidth / aspect
            } else {
                fittedHeight = containerHeight
                fittedWidth = containerHeight * aspect
            }
        } else {
            fittedWidth = containerWidth
            fittedHeight = containerHeight
        }
        let maxX = max(0, (fittedWidth * safeScale - containerWidth) / 2.0)
        let maxY = max(0, (fittedHeight * safeScale - containerHeight) / 2.0)
        let safeW = width.isFinite ? min(maxX, max(-maxX, width)) : 0
        let safeH = height.isFinite ? min(maxY, max(-maxY, height)) : 0
        return (safeW, safeH)
    }

    public static func stepVariantIndex(current: Int, delta: Int, count: Int) -> Int? {
        guard count > 1, delta != 0 else { return nil }
        let clampedCurrent = min(count - 1, max(0, current))
        let target = min(count - 1, max(0, clampedCurrent + delta))
        return target == clampedCurrent ? nil : target
    }
}

/// Pure left-to-right wrapping flow-row layout solver powering `MeekerFlowLayout` for responsive
/// metadata chip rows across compact iPhones, iPads, Macs, and Accessibility Dynamic Type sizes.
public enum WrappingRowLayoutPolicy: Sendable {
    public struct ItemSize: Equatable, Sendable {
        public let width: Double
        public let height: Double

        public init(width: Double, height: Double) {
            self.width = width
            self.height = height
        }
    }

    public struct Placement: Equatable, Sendable {
        public let x: Double
        public let y: Double
        public let width: Double
        public let height: Double

        public init(x: Double, y: Double, width: Double, height: Double) {
            self.x = x
            self.y = y
            self.width = width
            self.height = height
        }
    }

    public struct LayoutResult: Equatable, Sendable {
        public let totalWidth: Double
        public let totalHeight: Double
        public let placements: [Placement]

        public init(totalWidth: Double, totalHeight: Double, placements: [Placement]) {
            self.totalWidth = totalWidth
            self.totalHeight = totalHeight
            self.placements = placements
        }
    }

    private struct PendingRowItem {
        let x: Double
        let width: Double
        let height: Double
    }

    public static func layout(
        itemSizes: [ItemSize],
        maxWidth: Double,
        horizontalSpacing: Double = 6,
        verticalSpacing: Double = 6
    ) -> LayoutResult {
        guard !itemSizes.isEmpty else {
            return LayoutResult(totalWidth: 0, totalHeight: 0, placements: [])
        }
        let hSpace = (horizontalSpacing.isFinite && horizontalSpacing > 0) ? horizontalSpacing : 0
        let vSpace = (verticalSpacing.isFinite && verticalSpacing > 0) ? verticalSpacing : 0
        let hasFiniteBound = maxWidth.isFinite && maxWidth > 0
        let forceStack = maxWidth.isFinite && maxWidth <= 0

        var placements: [Placement] = []
        placements.reserveCapacity(itemSizes.count)

        var currentRow: [PendingRowItem] = []
        var cursorX: Double = 0
        var cursorY: Double = 0
        var rowHeight: Double = 0
        var maxUsedWidth: Double = 0

        func flushRow(advanceY: Bool) {
            guard !currentRow.isEmpty else { return }
            for item in currentRow {
                let centeredY = cursorY + (rowHeight - item.height) / 2.0
                placements.append(Placement(x: item.x, y: centeredY, width: item.width, height: item.height))
            }
            maxUsedWidth = max(maxUsedWidth, cursorX)
            if advanceY {
                cursorY += rowHeight + vSpace
            }
            currentRow.removeAll(keepingCapacity: true)
            cursorX = 0
            rowHeight = 0
        }

        for raw in itemSizes {
            let safeW = (raw.width.isFinite && raw.width > 0) ? raw.width : 0
            let safeH = (raw.height.isFinite && raw.height > 0) ? raw.height : 0
            let placedW = hasFiniteBound ? min(safeW, maxWidth) : safeW

            let shouldWrap: Bool
            if currentRow.isEmpty {
                shouldWrap = false
            } else if forceStack {
                shouldWrap = true
            } else if hasFiniteBound {
                shouldWrap = (cursorX + hSpace + placedW) > maxWidth
            } else {
                shouldWrap = false
            }

            if shouldWrap {
                flushRow(advanceY: true)
            }

            let itemX = currentRow.isEmpty ? 0 : (cursorX + hSpace)
            currentRow.append(PendingRowItem(x: itemX, width: placedW, height: safeH))
            cursorX = itemX + placedW
            rowHeight = max(rowHeight, safeH)
        }

        let finalHeight = cursorY + rowHeight
        flushRow(advanceY: false)
        return LayoutResult(totalWidth: maxUsedWidth, totalHeight: finalHeight, placements: placements)
    }
}

/// Formats clean VoiceOver labels combining a primary option title with an optional subtitle/tagline
/// without ever emitting dangling separators for blank or whitespace-only inputs.
public enum SelectionAccessibilityFormatter: Sendable {
    public static func combinedLabel(title: String, detail: String? = nil) -> String {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanDetail = (detail ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if cleanTitle.isEmpty { return cleanDetail }
        if cleanDetail.isEmpty { return cleanTitle }
        return "\(cleanTitle), \(cleanDetail)"
    }
}

/// Apple Human Interface Guidelines layout metrics shared across iOS, iPadOS, and Mac Catalyst.
public enum AppleHIGMetrics: Sendable {
    /// Minimum interactive touch target dimension on iOS/iPadOS (44×44 pt per Apple HIG).
    public static let minimumTouchTargetPt: Double = 44.0

    /// Ensures an interactive dimension meets at least `minimum` (clamping sub-minimum, zero,
    /// negative, or non-finite values safely to the HIG floor).
    public static func resolvedTargetDimension(
        _ requested: Double,
        minimum: Double = minimumTouchTargetPt
    ) -> Double {
        let floor = (minimum.isFinite && minimum > 0) ? minimum : minimumTouchTargetPt
        guard requested.isFinite, requested >= floor else {
            return floor
        }
        return requested
    }
}

/// Pure zoom math and VoiceOver formatting for interactive figure lightboxes.
public enum FigureZoomPolicy: Sendable {
    public static let minScale: Double = 1.0
    public static let maxScale: Double = 3.5
    public static let doubleTapZoomScale: Double = 2.0
    public static let stepDelta: Double = 0.5
    public static let resetThreshold: Double = 1.05

    public static func clampedScale(_ raw: Double) -> Double {
        guard raw.isFinite else { return minScale }
        return min(maxScale, max(minScale, raw))
    }

    public static func toggledDoubleTapScale(from current: Double) -> Double {
        clampedScale(current) > 1.1 ? minScale : doubleTapZoomScale
    }

    public static func steppedScale(from current: Double, delta: Double) -> Double {
        guard delta.isFinite else { return clampedScale(current) }
        return clampedScale(clampedScale(current) + delta)
    }

    public static func canReset(scale: Double) -> Bool {
        clampedScale(scale) > resetThreshold
    }

    public static func accessibilityZoomLabel(for scale: Double) -> String {
        let pct = Int((clampedScale(scale) * 100.0).rounded())
        return "\(pct)% zoom"
    }

    /// Clamps a figure lightbox drag offset to the scaled visual overhang within the container,
    /// snapping cleanly to `(0, 0)` whenever the scale is at or below `resetThreshold`.
    public static func clampedOffset(
        width: Double,
        height: Double,
        scale: Double,
        containerWidth: Double,
        containerHeight: Double,
        aspectRatio: Double? = nil
    ) -> (width: Double, height: Double) {
        let safeScale = clampedScale(scale)
        guard canReset(scale: safeScale) else { return (0, 0) }
        return LightboxZoomGeometry.clampedOffset(
            width: width,
            height: height,
            scale: safeScale,
            containerWidth: containerWidth,
            containerHeight: containerHeight,
            imageAspectRatio: aspectRatio
        )
    }
}

/// Deterministic clock formatter for audio playback and live recording elapsed timers.
/// Formats `< 1 hour` as `MM:SS` and `>= 1 hour` as `H:MM:SS` without truncating hours.
public enum MediaDurationFormatter: Sendable {
    public static let maxDisplaySeconds = 359_999 // 99:59:59 ceiling prevents 32-bit %d format overflow

    public static func clockString(seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "00:00" }
        let clamped = min(seconds, Double(maxDisplaySeconds))
        return clockString(wholeSeconds: Int(clamped.rounded(.down)))
    }

    public static func clockString(wholeSeconds: Int) -> String {
        guard wholeSeconds > 0 else { return "00:00" }
        let clamped = min(wholeSeconds, maxDisplaySeconds)
        let hours = clamped / 3600
        let minutes = (clamped % 3600) / 60
        let secs = clamped % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%02d:%02d", minutes, secs)
    }
}

/// Pure proportional bar-height geometry for 7-day Memory activity cadence spark-bars.
public enum CadenceBarMetrics: Sendable {
    public static func barHeight(
        count: Int,
        maxCount: Int,
        minHeight: Double = 6.0,
        maxHeight: Double = 40.0
    ) -> Double {
        let low = (minHeight.isFinite && minHeight >= 0) ? minHeight : 6.0
        let high = (maxHeight.isFinite && maxHeight >= low) ? maxHeight : max(low, 40.0)
        guard count > 0, maxCount > 0 else { return low }
        let ratio = min(1.0, Double(count) / Double(maxCount))
        let activeFloor = low + (high - low) * 0.25
        return activeFloor + (high - activeFloor) * ratio
    }
}

/// Platform-aware Apple system terminology so Mac Catalyst never leaks "iOS Settings" copy.
public enum ApplePlatformCopy: Sendable {
    public static func settingsAppName(isMac: Bool) -> String {
        isMac ? "System Settings" : "iOS Settings"
    }

    public static func openSettingsTitle(isMac: Bool) -> String {
        "Open \(settingsAppName(isMac: isMac))"
    }

    public static func openSettingsHint(isMac: Bool) -> String {
        "Opens \(settingsAppName(isMac: isMac))"
    }
}

/// Platform-aware guide entries describing shipped WidgetKit, Control Center, Focus Filter,
/// and Siri App Shortcuts integrations in Settings.
public struct AppleSurfaceGuideEntry: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let icon: String
    public let instructions: String

    public init(id: String, title: String, icon: String, instructions: String) {
        self.id = id
        self.title = title
        self.icon = icon
        self.instructions = instructions
    }
}

public enum AppleSurfaceGuideCatalog {
    public static func entries(isMac: Bool) -> [AppleSurfaceGuideEntry] {
        var result: [AppleSurfaceGuideEntry] = [
            AppleSurfaceGuideEntry(
                id: "today",
                title: "Meeker Today",
                icon: "square.grid.2x2",
                instructions: isMac
                    ? "Click the date and time in the menu bar to open Notification Center, then choose Edit Widgets. Add Meeker Today to your Desktop or Notification Center to check off tasks and filter by scope or tag."
                    : "Touch and hold the Home Screen, choose Edit, then Add Widget. Search for Meeker Today to see upcoming events and check off tasks. Edit the widget to filter by scope or tag, or place it in a Smart Stack so it rises ahead of meetings."
            ),
            AppleSurfaceGuideEntry(
                id: "focus",
                title: "Meeker Focus",
                icon: "timer",
                instructions: isMac
                    ? "Add the Meeker Focus widget to your Desktop or Notification Center to pause, resume, or jump into an active focus sprint."
                    : "Add the Meeker Focus widget to your Home Screen or Lock Screen to pause, resume, or jump into an active focus sprint. Live Activities also track running timers on the Lock Screen and Dynamic Island."
            ),
            AppleSurfaceGuideEntry(
                id: "quickCapture",
                title: "Quick Capture",
                icon: "bolt",
                instructions: isMac
                    ? "Add Meeker’s Quick Capture widget to your Desktop or Notification Center to start voice capture and switch automation between Manual, Consent, and Auto."
                    : "Add Meeker’s Quick Capture widget to start voice recording from your Home Screen and switch automation between Manual, Consent, and Auto."
            ),
        ]

        if !isMac {
            result.append(
                AppleSurfaceGuideEntry(
                    id: "lockScreen",
                    title: "Lock Screen",
                    icon: "iphone",
                    instructions: "Touch and hold your Lock Screen, tap Customize, and select Lock Screen. Add Meeker Lock Screen or Meeker Focus below the clock."
                )
            )
            result.append(
                AppleSurfaceGuideEntry(
                    id: "controlCenter",
                    title: "Control Center & Action Button",
                    icon: "switch.2",
                    instructions: "Open Control Center, touch and hold an empty area, and tap Add a Control. Search for Meeker and choose Speak in Meeker, Meeker Talk Live, or Meeker Focus Timer. You can also assign them to the Lock Screen bottom buttons or iPhone’s Action Button."
                )
            )
        }

        result.append(
            AppleSurfaceGuideEntry(
                id: "focusFilters",
                title: "Focus Filters",
                icon: "moon.fill",
                instructions: isMac
                    ? "Open System Settings → Focus, choose a Focus (such as Work), click Add Filter, and select Meeker to automatically filter Today and widgets by tag or high-priority tasks."
                    : "Open Settings → Focus, choose a Focus (such as Work), tap Add Filter, and select Meeker to automatically filter Today and widgets by tag or high-priority tasks."
            )
        )
        result.append(
            AppleSurfaceGuideEntry(
                id: "siri",
                title: "Siri & Shortcuts",
                icon: "command",
                instructions: "Say “Capture a thought in Meeker”, “Ask Meeker memory”, “Read my Meeker schedule”, “Add a task in Meeker”, “Start a focus timer in Meeker”, “Pause my Meeker focus timer”, or “Talk live with Meeker”."
            )
        )
        return result
    }
}

#if canImport(ImageIO)
/// Extracts and validates EXIF `CGImagePropertyOrientation` metadata for Apple Vision OCR
/// so rotated portrait camera photos, whiteboards, and receipts are analyzed upright.
public enum AppleVisionOrientation {
    public static func cgOrientation(fromEXIFRawValue rawValue: UInt32?) -> CGImagePropertyOrientation {
        guard let rawValue, let orientation = CGImagePropertyOrientation(rawValue: rawValue) else {
            return .up
        }
        return orientation
    }

    public static func extractOrientation(from imageData: Data) -> CGImagePropertyOrientation {
        guard !imageData.isEmpty,
              let source = CGImageSourceCreateWithData(imageData as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
            return .up
        }
        if let topLevel = props[kCGImagePropertyOrientation] as? NSNumber {
            let value = topLevel.intValue
            return value > 0 ? cgOrientation(fromEXIFRawValue: UInt32(value)) : .up
        }
        if let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any],
           let tiffOrientation = tiff[kCGImagePropertyTIFFOrientation] as? NSNumber {
            let value = tiffOrientation.intValue
            return value > 0 ? cgOrientation(fromEXIFRawValue: UInt32(value)) : .up
        }
        return .up
    }
}
#endif

/// Interactive `UNNotificationAction` identifiers handled from iPhone Lock Screen,
/// Apple Watch wrist alerts, iPad, and macOS Notification Center.
public enum AppleNotificationQuickAction: String, CaseIterable, Sendable, Equatable {
    public static let taskReminderCategory = "MEEKER_TASK_REMINDER"

    case extendFocus5m = "MEEKER_FOCUS_EXTEND_5M"
    case completeTask = "MEEKER_TASK_COMPLETE"
    case snoozeTaskTomorrow = "MEEKER_TASK_SNOOZE_TOMORROW"

    public var title: String {
        switch self {
        case .extendFocus5m: "Add 5 min"
        case .completeTask: "Mark Complete"
        case .snoozeTaskTomorrow: "Snooze Tomorrow"
        }
    }

    public var symbol: String {
        switch self {
        case .extendFocus5m: "plus.circle"
        case .completeTask: "checkmark.circle"
        case .snoozeTaskTomorrow: "clock.arrow.circlepath"
        }
    }

    public enum BackgroundCommand: Equatable, Sendable {
        case extendFocus(minutes: Int)
        case completeTask(itemId: String)
        case snoozeTask(itemId: String)
    }

    public static func backgroundCommand(
        actionIdentifier: String,
        itemId: String?
    ) -> BackgroundCommand? {
        guard let action = AppleNotificationQuickAction(rawValue: actionIdentifier) else { return nil }
        switch action {
        case .extendFocus5m:
            return .extendFocus(minutes: 5)
        case .completeTask:
            guard let id = itemId?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty else { return nil }
            return .completeTask(itemId: id)
        case .snoozeTaskTomorrow:
            guard let id = itemId?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty else { return nil }
            return .snoozeTask(itemId: id)
        }
    }
}

/// Pure policy helpers for Apple `MPNowPlayingInfoCenter`, Mac Media Keys, and AirPods interruption recovery.
public enum AppleNowPlayingPolicy {
    public static let supportedRates: [Float] = [0.75, 1.0, 1.25, 1.5, 1.75, 2.0]

    public static func clampedRate(_ requested: Float) -> Float {
        guard requested.isFinite, requested > 0 else { return 1.0 }
        return min(2.0, max(0.5, requested))
    }

    public static func shouldAutoResumeAfterInterruption(
        pausedByInterruption: Bool,
        systemSuggestsResume: Bool
    ) -> Bool {
        pausedByInterruption && systemSuggestsResume
    }
}

/// Pure recovery state machine for Live Companion `AVAudioSession` interruptions
/// and Mute/Unmute resume gestures.
public enum LiveAudioInterruptionPolicy {
    public static let interruptedBanner = "Paused for audio interruption"
    public static let manualResumeBanner = "Audio paused — tap Mute/Unmute to resume"

    public struct State: Equatable, Sendable {
        public var isInterrupted: Bool
        public var isMuted: Bool
        public var activeToolLabel: String?

        public init(isInterrupted: Bool = false, isMuted: Bool = false, activeToolLabel: String? = nil) {
            self.isInterrupted = isInterrupted
            self.isMuted = isMuted
            self.activeToolLabel = activeToolLabel
        }
    }

    public enum MuteTapAction: Equatable, Sendable {
        case attemptInterruptionResume
        case toggleMute(nextMuted: Bool, flushUserSpeech: Bool)
    }

    public static func isInterruptionBanner(_ label: String?) -> Bool {
        label == interruptedBanner || label == manualResumeBanner
    }

    public static func decisionForMuteTap(
        state: State,
        sessionActive: Bool,
        isAssistantSpeaking: Bool,
        hasPendingUserSpeech: Bool
    ) -> MuteTapAction {
        if state.isInterrupted && sessionActive {
            return .attemptInterruptionResume
        }
        let nextMuted = !state.isMuted
        let shouldFlush = nextMuted
            && !isAssistantSpeaking
            && state.activeToolLabel == nil
            && hasPendingUserSpeech
        return .toggleMute(nextMuted: nextMuted, flushUserSpeech: shouldFlush)
    }

    public static func applyingResumeOutcome(
        to state: State,
        engineRunning: Bool,
        unmuteOnSuccess: Bool
    ) -> State {
        var next = state
        if engineRunning {
            next.isInterrupted = false
            if unmuteOnSuccess {
                next.isMuted = false
            }
            if isInterruptionBanner(next.activeToolLabel) {
                next.activeToolLabel = nil
            }
        } else {
            next.isInterrupted = true
            next.activeToolLabel = manualResumeBanner
        }
        return next
    }
}

/// Pure lifecycle gate preventing `LiveCompanionSheet` from launching a background microphone
/// and WebSocket session after dismissal, task cancellation, or an account boundary change
/// while camera startup or EventKit snapshot awaits are in flight.
public struct LiveCompanionSheetStartGate: Equatable, Sendable {
    public private(set) var isDismissed: Bool
    public private(set) var closedByAccountBoundary: Bool

    public init(isDismissed: Bool = false, closedByAccountBoundary: Bool = false) {
        self.isDismissed = isDismissed
        self.closedByAccountBoundary = closedByAccountBoundary
    }

    /// Resets transient dismissal state when `.task` starts, while keeping
    /// `closedByAccountBoundary` sticky so a sheet invalidated by sign-out or
    /// account switch can never connect against a new account.
    public mutating func prepareForTask() {
        if !closedByAccountBoundary {
            isDismissed = false
        }
    }

    public mutating func markDismissed() {
        isDismissed = true
    }

    public mutating func markAccountBoundary() {
        closedByAccountBoundary = true
        isDismissed = true
    }

    public func canStartConnect(taskCancelled: Bool) -> Bool {
        !taskCancelled && !isDismissed && !closedByAccountBoundary
    }

    public var shouldHandleSessionCloseOnDisappear: Bool {
        !closedByAccountBoundary
    }
}

/// Builds bounded contextual recognition phrases and on-device privacy flags
/// for Apple's `SFSpeechAudioBufferRecognitionRequest` (Neural Engine dictation).
public enum AppleSpeechVocabularyBuilder {
    public static let maxContextualStrings = 80
    public static let maxPhraseLength = 64

    public static func build(
        projectTitles: [String],
        tags: [String],
        extraPhrases: [String] = []
    ) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []

        func appendCandidate(_ raw: String) {
            guard result.count < maxContextualStrings else { return }
            let collapsed = raw
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            guard collapsed.count >= 2, collapsed.count <= maxPhraseLength else { return }
            let key = collapsed.lowercased()
            guard key != "voice capture", !seen.contains(key) else { return }
            seen.insert(key)
            result.append(collapsed)
        }

        appendCandidate("Meeker")
        for title in projectTitles {
            appendCandidate(title)
        }
        for rawTag in tags {
            let trimmed = rawTag.trimmingCharacters(in: .whitespacesAndNewlines)
            let stripped = trimmed.hasPrefix("#") ? String(trimmed.dropFirst()) : trimmed
            appendCandidate(stripped)
        }
        for phrase in extraPhrases {
            appendCandidate(phrase)
        }
        return result
    }

    public static func shouldRequireOnDeviceRecognition(
        userPrefersOnDevice: Bool,
        hardwareSupported: Bool
    ) -> Bool {
        userPrefersOnDevice && hardwareSupported
    }
}

/// Deterministic state machine for Apple Pencil 2 double-tap and Apple Pencil Pro squeeze tool switching.
public struct ApplePencilToolState: Equatable, Sendable {
    public enum Tool: String, CaseIterable, Equatable, Sendable {
        case pen
        case marker
        case eraser
    }

    public enum PreferredAction: Equatable, Sendable {
        case switchEraser
        case switchPrevious
        case ignore
    }

    public private(set) var current: Tool
    public private(set) var previous: Tool
    public private(set) var lastInkTool: Tool

    public init(initial: Tool = .pen) {
        self.current = initial
        self.previous = initial == .eraser ? .pen : .eraser
        self.lastInkTool = initial == .eraser ? .pen : initial
    }

    public mutating func select(_ next: Tool) {
        guard next != current else { return }
        previous = current
        current = next
        if next != .eraser {
            lastInkTool = next
        }
    }

    @discardableResult
    public mutating func handleGesture(preferredAction: PreferredAction) -> Tool {
        switch preferredAction {
        case .ignore:
            return current
        case .switchEraser:
            if current == .eraser {
                select(lastInkTool)
            } else {
                select(.eraser)
            }
            return current
        case .switchPrevious:
            let target = previous == current ? (current == .eraser ? lastInkTool : .eraser) : previous
            select(target)
            return current
        }
    }
}

/// Hardware-backed Apple Data Protection & iCloud Backup exclusion helpers for transient audio and caches.
public enum AppleDataProtection {
    public static var cacheWriteOptions: Data.WritingOptions {
        #if os(iOS) || os(tvOS) || os(watchOS) || os(visionOS) || targetEnvironment(macCatalyst)
        return [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        #else
        return [.atomic]
        #endif
    }

    @discardableResult
    public static func applyProtection(to url: URL, excludeFromBackup: Bool = true) -> Bool {
        var succeeded = true
        #if os(iOS) || os(tvOS) || os(watchOS) || os(visionOS) || targetEnvironment(macCatalyst)
        do {
            try FileManager.default.setAttributes(
                [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                ofItemAtPath: url.path
            )
        } catch {
            succeeded = false
        }
        #endif
        if excludeFromBackup {
            var mutableURL = url
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            do {
                try mutableURL.setResourceValues(values)
            } catch {
                succeeded = false
            }
        }
        return succeeded
    }
}

/// Builds concise, deterministic entries for SwiftUI `.accessibilityRotor` custom VoiceOver rotors.
public enum AppleAccessibilityRotorBuilder {
    public struct Entry: Identifiable, Equatable, Sendable {
        public let id: String
        public let label: String

        public init(id: String, label: String) {
            self.id = id
            self.label = label
        }
    }

    public static func waitingSessionEntries(
        sessions: [MeekerSession],
        waitingCounts: [String: Int]
    ) -> [Entry] {
        sessions.compactMap { session in
            let count = waitingCounts[session.id] ?? 0
            guard count > 0 else { return nil }
            let cleanTitle = session.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let name = cleanTitle.isEmpty ? "Conversation" : cleanTitle
            let suffix = count == 1 ? "1 waiting" : "\(count) waiting"
            return Entry(id: session.id, label: "\(name), \(suffix)")
        }
    }

    public static func importedSourceEntries(sessions: [MeekerSession]) -> [Entry] {
        sessions.compactMap { session in
            guard session.id.hasPrefix("src_") else { return nil }
            let cleanTitle = session.title.trimmingCharacters(in: .whitespacesAndNewlines)
            return Entry(id: session.id, label: cleanTitle.isEmpty ? "Imported source" : cleanTitle)
        }
    }

    public static func actionProposalEntries(items: [ActionItem]) -> [Entry] {
        items.compactMap { item in
            guard item.status != .dismissed && item.status != .undone else { return nil }
            let cleanTitle = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanTitle.isEmpty else { return nil }
            return Entry(id: item.id, label: "\(item.kind.displayName): \(cleanTitle)")
        }
    }
}

/// Resolves adaptive Apple floating chrome treatment (Liquid Glass on iOS/macOS 26+,
/// translucent system materials on iOS 18+/macOS 15+, and high-contrast opaque fills
/// whenever Reduce Transparency or Increase Contrast is enabled).
public enum AppleSurfaceStyle: String, Equatable, Sendable {
    case liquidGlass
    case translucentMaterial
    case highContrastOpaque

    public static func resolve(
        reduceTransparency: Bool,
        highContrast: Bool,
        supportsLiquidGlass: Bool
    ) -> AppleSurfaceStyle {
        if reduceTransparency || highContrast {
            return .highContrastOpaque
        }
        return supportsLiquidGlass ? .liquidGlass : .translucentMaterial
    }
}

/// Pure, testable route-loss and interruption policy for `AudioBriefPlayer` across WAV briefs,
/// local report audiobooks, and private on-device `AVSpeechSynthesizer` briefings.
public enum AudioBriefSessionPolicy {
    public enum PlaybackKind: Equatable, Sendable {
        case none
        case wav
        case reportFile
        case speechSynthesizer
    }

    public enum SessionAction: Equatable, Sendable {
        case none
        case pause
        case stop
    }

    /// Raw value of `AVAudioSession.RouteChangeReason.oldDeviceUnavailable` (`2`).
    public static let oldDeviceUnavailableReasonRawValue: UInt = 2

    /// Prevents private audio from leaking out of device loudspeakers when headphones disconnect
    /// (`.oldDeviceUnavailable`), while ignoring unrelated route changes such as new devices or
    /// category transitions.
    public static func actionForRouteChange(
        reasonRawValue: UInt?,
        activeKind: PlaybackKind,
        isPlaying: Bool
    ) -> SessionAction {
        guard reasonRawValue == oldDeviceUnavailableReasonRawValue, isPlaying else { return .none }
        switch activeKind {
        case .none:
            return .none
        case .wav, .reportFile:
            return .pause
        case .speechSynthesizer:
            return .stop
        }
    }

    public static func actionForInterruptionBegan(
        activeKind: PlaybackKind,
        isPlaying: Bool
    ) -> (action: SessionAction, rememberForAutoResume: Bool) {
        switch activeKind {
        case .none:
            return (.none, false)
        case .wav, .reportFile:
            return isPlaying ? (.pause, true) : (.none, false)
        case .speechSynthesizer:
            return isPlaying ? (.stop, false) : (.none, false)
        }
    }

    public static func shouldResumeAfterInterruptionEnded(
        activeKind: PlaybackKind,
        pausedByInterruption: Bool,
        systemSuggestsResume: Bool
    ) -> Bool {
        switch activeKind {
        case .wav, .reportFile:
            return AppleNowPlayingPolicy.shouldAutoResumeAfterInterruption(
                pausedByInterruption: pausedByInterruption,
                systemSuggestsResume: systemSuggestsResume
            )
        case .none, .speechSynthesizer:
            return false
        }
    }
}

/// Lock-protected monotonic generation counter fencing off-MainActor `AVAudioSession` deactivations
/// against subsequent activations so a delayed background `setActive(false)` never silences new playback.
public final class AudioSessionGenerationFence: @unchecked Sendable {
    /// Shared fence & serial deactivation queue for `.playAndRecord` / `.spokenAudio` capture
    /// engines (`SpeechCaptureEngine` and `MeetingCaptureEngine`) so an off-main deactivation
    /// from one engine can never race an activation from the other.
    public static let sharedSpokenCapture = AudioSessionGenerationFence()
    public static let spokenCaptureDeactivationQueue = DispatchQueue(
        label: "com.meeker.spokencapture.audiosession",
        qos: .userInitiated
    )

    private let lock = NSLock()
    private var generation: UInt64 = 0

    public init() {}

    @discardableResult
    public func advance() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        generation &+= 1
        return generation
    }

    public func isCurrent(_ token: UInt64) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return generation == token
    }
}

/// Deterministic pause/resume guard for `MeetingCaptureEngine` Bluetooth & route-change recovery.
public enum MeetingAudioPausePolicy {
    /// Returns `true` only when a meeting is actively recording, not externally interrupted,
    /// and NOT explicitly paused by the user. Allows a transient hardware-error pause
    /// (`userRequestedPause == false`) to recover automatically on retry without ever
    /// un-pausing a user-paused meeting.
    public static func shouldResumeOnRouteRebuildRetry(
        isRecording: Bool,
        isAudioInterrupted: Bool,
        userRequestedPause: Bool
    ) -> Bool {
        isRecording && !isAudioInterrupted && !userRequestedPause
    }
}

/// Pure startup guard fencing `MeetingCaptureEngine.startMeeting` across async suspension points
/// against cancellation, `cancelAndCleanup()` session-generation advances, and account switches.
public struct MeetingStartGuard: Equatable, Sendable {
    public let sessionGeneration: UInt64
    public let accountBoundaryToken: UUID

    public init(sessionGeneration: UInt64, accountBoundaryToken: UUID) {
        self.sessionGeneration = sessionGeneration
        self.accountBoundaryToken = accountBoundaryToken
    }

    public func canProceed(
        currentGeneration: UInt64,
        currentAccountBoundaryToken: UUID,
        isTaskCancelled: Bool
    ) -> Bool {
        !isTaskCancelled
            && currentGeneration == sessionGeneration
            && currentAccountBoundaryToken == accountBoundaryToken
    }
}

/// Pure finalization guard and outcome policy fencing `MeetingCaptureEngine.finishAndSynthesize`
/// across async suspension points (`uploadWorkerTask`, `retryFailedChunks`, and cloud finalization)
/// against cancellation, `cancelAndCleanup()` session-generation advances, and account switches.
public struct MeetingFinalizationPolicy: Equatable, Sendable {
    public struct Evaluation: Equatable, Sendable {
        public let canProceed: Bool
        public let shouldClearFinalizing: Bool
        public let shouldClearUploadWorkerTask: Bool

        public init(
            canProceed: Bool,
            shouldClearFinalizing: Bool,
            shouldClearUploadWorkerTask: Bool
        ) {
            self.canProceed = canProceed
            self.shouldClearFinalizing = shouldClearFinalizing
            self.shouldClearUploadWorkerTask = shouldClearUploadWorkerTask
        }

        public var shouldRetryQueuedSegments: Bool { canProceed }
        public var shouldFinalize: Bool { canProceed }
        public var shouldApplyResult: Bool { canProceed }

        public func shouldSurfaceError(isCancellationError: Bool = false) -> Bool {
            canProceed && !isCancellationError
        }
    }

    public let startGuard: MeetingStartGuard

    public init(guard startGuard: MeetingStartGuard) {
        self.startGuard = startGuard
    }

    public init(sessionGeneration: UInt64, accountBoundaryToken: UUID) {
        self.startGuard = MeetingStartGuard(
            sessionGeneration: sessionGeneration,
            accountBoundaryToken: accountBoundaryToken
        )
    }

    public var sessionGeneration: UInt64 {
        startGuard.sessionGeneration
    }

    public var accountBoundaryToken: UUID {
        startGuard.accountBoundaryToken
    }

    public func ownsGeneration(_ currentGeneration: UInt64) -> Bool {
        currentGeneration == startGuard.sessionGeneration
    }

    public func evaluate(
        currentGeneration: UInt64,
        currentAccountBoundaryToken: UUID,
        isTaskCancelled: Bool
    ) -> Evaluation {
        let sameGeneration = ownsGeneration(currentGeneration)
        let active = startGuard.canProceed(
            currentGeneration: currentGeneration,
            currentAccountBoundaryToken: currentAccountBoundaryToken,
            isTaskCancelled: isTaskCancelled
        )
        return Evaluation(
            canProceed: active,
            shouldClearFinalizing: sameGeneration,
            shouldClearUploadWorkerTask: sameGeneration
        )
    }

    /// Validates an optional caller-captured `accountBoundaryToken` against the current account
    /// boundary before and after an async cloud finalization call.
    public static func acceptsAccountBoundary(
        expectedToken: UUID?,
        currentToken: UUID,
        isTaskCancelled: Bool
    ) -> Bool {
        guard !isTaskCancelled else { return false }
        if let expectedToken {
            return expectedToken == currentToken
        }
        return true
    }
}

/// Pure, bounded RMS audio meter supporting both Float32 and Int16 CoreAudio PCM hardware routes.
public enum AudioPCMLevelMeter {
    public static let noiseFloor: Double = 0.06
    public static let defaultGain: Double = 9.0

    public static func normalizedRMS(
        floatSamples: UnsafeBufferPointer<Float>,
        stride: Int = 1,
        gain: Double = defaultGain
    ) -> Double {
        guard !floatSamples.isEmpty else { return noiseFloor }
        let step = max(1, stride)
        var sum: Double = 0
        var visited = 0
        var index = 0
        while index < floatSamples.count {
            let sample = floatSamples[index]
            if sample.isFinite {
                let d = Double(sample)
                sum += d * d
            }
            visited += 1
            index += step
        }
        guard visited > 0 else { return noiseFloor }
        let rms = sqrt(sum / Double(visited)) * gain
        return rms.isFinite ? min(1.0, max(noiseFloor, rms)) : noiseFloor
    }

    public static func normalizedRMS(
        int16Samples: UnsafeBufferPointer<Int16>,
        stride: Int = 1,
        gain: Double = defaultGain
    ) -> Double {
        guard !int16Samples.isEmpty else { return noiseFloor }
        let step = max(1, stride)
        let scale = 1.0 / 32768.0
        var sum: Double = 0
        var visited = 0
        var index = 0
        while index < int16Samples.count {
            let normalized = Double(int16Samples[index]) * scale
            sum += normalized * normalized
            visited += 1
            index += step
        }
        guard visited > 0 else { return noiseFloor }
        let rms = sqrt(sum / Double(visited)) * gain
        return rms.isFinite ? min(1.0, max(noiseFloor, rms)) : noiseFloor
    }
}

/// Targeted WidgetKit timeline reload scopes so interactive intents and notifications only reload
/// widgets affected by a given mutation (saving WidgetKit reload budget without leaving dynamic
/// widgets such as `MeekerQuickCaptureWidget` or `MeekerFocusWidget` stale).
public enum WidgetReloadTarget: Equatable, Sendable {
    public static let todayHubKind = "MeekerTodayHubWidget"
    public static let lockScreenKind = "MeekerLockScreenWidget"
    public static let focusKind = FocusWidgetTimeline.kind
    public static let quickCaptureKind = "MeekerQuickCaptureWidget"

    case focusOnly
    case todayFilterOnly
    case quickCaptureOnly
    case actionsAndBriefing
    case actionsAndQuickCapture
    case actionsAndFocus
    case allDynamic

    public var widgetKinds: [String] {
        switch self {
        case .focusOnly:
            return [Self.focusKind]
        case .todayFilterOnly:
            return [Self.todayHubKind]
        case .quickCaptureOnly:
            return [Self.quickCaptureKind]
        case .actionsAndBriefing:
            return [Self.todayHubKind, Self.lockScreenKind]
        case .actionsAndQuickCapture:
            return [Self.todayHubKind, Self.lockScreenKind, Self.quickCaptureKind]
        case .actionsAndFocus:
            return [Self.todayHubKind, Self.lockScreenKind, Self.focusKind]
        case .allDynamic:
            return [Self.todayHubKind, Self.lockScreenKind, Self.focusKind, Self.quickCaptureKind]
        }
    }

    /// Selects the minimal widget reload set for an action/task mutation based on whether
    /// pending suggestion counts (`MeekerQuickCaptureWidget`) or the active Focus sprint
    /// (`MeekerFocusWidget`) were affected.
    public static func forActionMutation(
        affectsPendingSuggestions: Bool,
        affectsFocusSession: Bool
    ) -> WidgetReloadTarget {
        switch (affectsPendingSuggestions, affectsFocusSession) {
        case (false, false): return .actionsAndBriefing
        case (true, false): return .actionsAndQuickCapture
        case (false, true): return .actionsAndFocus
        case (true, true): return .allDynamic
        }
    }
}

/// Classifies an external App Group store update (Darwin notification from Widget, Siri,
/// Control Center, or Notification quick action) so the main app skips expensive EventKit scans
/// and redundant report cache warming when only unrelated state (e.g. Focus timer or widget filter)
/// changed.
public struct ExternalStoreChangeScope: Equatable, Sendable {
    public let hasNewerVersion: Bool
    public let affectsReminders: Bool
    public let affectsResearchReports: Bool

    public init(hasNewerVersion: Bool, affectsReminders: Bool, affectsResearchReports: Bool) {
        self.hasNewerVersion = hasNewerVersion
        self.affectsReminders = affectsReminders
        self.affectsResearchReports = affectsResearchReports
    }

    private struct TaskSignature: Equatable {
        let id: String
        let status: ActionItemStatus
        let title: String
        let dueDate: String?
        let appleEventId: String?
        let notes: String
        let priority: ActionPriority
        let recurrence: RecurrenceRule?
    }

    private struct ResearchSignature: Equatable {
        let id: String
        let status: ActionItemStatus
        let whitePaperId: String?
        let whitePaperStatus: WhitePaperJobStatus?
        let googleSlidesStatus: WhitePaperSlidesStatus?
        let slidesVariantCount: Int?
        let googleSheetStatus: WhitePaperSheetStatus?
        let infographicStatus: WhitePaperInfographicStatus?
        let infographicVariantCount: Int?
        let videoStatus: WhitePaperVideoStatus?
        let videoVariantCount: Int?
        let googleDocVariantCount: Int?
        let parallaxStoryStatus: String?
        let parallaxStoryCount: Int?
        let tutorialStatus: String?
        let tutorialCount: Int?
        let fullAudioStatus: WhitePaperAudioStatus?
    }

    private static func taskSignatures(_ items: [ActionItem]) -> [String: TaskSignature] {
        var result: [String: TaskSignature] = [:]
        for item in items where item.kind == .task {
            result[item.id] = TaskSignature(
                id: item.id,
                status: item.status,
                title: item.title,
                dueDate: item.dueDate,
                appleEventId: item.appleEventId,
                notes: item.notes,
                priority: item.effectivePriority,
                recurrence: item.recurrence
            )
        }
        return result
    }

    private static func researchSignatures(_ items: [ActionItem]) -> [String: ResearchSignature] {
        var result: [String: ResearchSignature] = [:]
        for item in items where item.kind == .searchQuery {
            result[item.id] = ResearchSignature(
                id: item.id,
                status: item.status,
                whitePaperId: item.whitePaperId,
                whitePaperStatus: item.whitePaperStatus,
                googleSlidesStatus: item.googleSlidesStatus,
                slidesVariantCount: item.slidesVariantCount,
                googleSheetStatus: item.googleSheetStatus,
                infographicStatus: item.infographicStatus,
                infographicVariantCount: item.infographicVariantCount,
                videoStatus: item.videoStatus,
                videoVariantCount: item.videoVariantCount,
                googleDocVariantCount: item.googleDocVariantCount,
                parallaxStoryStatus: item.parallaxStoryStatus,
                parallaxStoryCount: item.parallaxStoryCount,
                tutorialStatus: item.tutorialStatus,
                tutorialCount: item.tutorialCount,
                fullAudioStatus: item.fullAudioStatus
            )
        }
        return result
    }

    public static func classify(
        previousVersion: Int,
        diskVersion: Int,
        sameAccount: Bool,
        previousActions: [ActionItem],
        diskActions: [ActionItem],
        previousSyncReminders: Bool,
        diskSyncReminders: Bool
    ) -> ExternalStoreChangeScope {
        guard diskVersion > previousVersion else {
            return ExternalStoreChangeScope(
                hasNewerVersion: false,
                affectsReminders: false,
                affectsResearchReports: false
            )
        }
        if !sameAccount {
            return ExternalStoreChangeScope(
                hasNewerVersion: true,
                affectsReminders: diskSyncReminders,
                affectsResearchReports: true
            )
        }
        let remindersChanged = (previousSyncReminders != diskSyncReminders)
            || (taskSignatures(previousActions) != taskSignatures(diskActions))
        let reportsChanged = researchSignatures(previousActions) != researchSignatures(diskActions)
        return ExternalStoreChangeScope(
            hasNewerVersion: true,
            affectsReminders: remindersChanged && diskSyncReminders,
            affectsResearchReports: reportsChanged
        )
    }
}

/// Prevents disabled CoreSpotlight indexing from firing redundant `deleteAllSearchableItems()`
/// IPCs on every persistence write while preserving immediate purge on disable and reset on re-enable.
public struct SpotlightPurgeGate: Equatable, Sendable {
    public private(set) var hasPurgedWhileDisabled: Bool

    public init(hasPurgedWhileDisabled: Bool = false) {
        self.hasPurgedWhileDisabled = hasPurgedWhileDisabled
    }

    /// Returns `true` once when Spotlight is disabled and hasn't been purged yet in this disabled span.
    public mutating func shouldPurgeOnDisabledSync() -> Bool {
        guard !hasPurgedWhileDisabled else { return false }
        hasPurgedWhileDisabled = true
        return true
    }

    public mutating func notePurged() {
        hasPurgedWhileDisabled = true
    }

    public mutating func noteEnabled() {
        hasPurgedWhileDisabled = false
    }
}

/// Coalesces synchronous `LAContext.canEvaluatePolicy` biometry-type probes to once per
/// foreground cycle (reset on background entry), avoiding back-to-back `coreauthd` IPC across
/// `willEnterForeground` and `didBecomeActive` without ever caching an `LAContext` for auth prompts.
public struct BiometryProbePolicy: Equatable, Sendable {
    public private(set) var hasProbedInCurrentForegroundCycle: Bool

    public init(hasProbedInCurrentForegroundCycle: Bool = false) {
        self.hasProbedInCurrentForegroundCycle = hasProbedInCurrentForegroundCycle
    }

    public mutating func shouldProbe(force: Bool = false) -> Bool {
        if force || !hasProbedInCurrentForegroundCycle {
            hasProbedInCurrentForegroundCycle = true
            return true
        }
        return false
    }

    public mutating func noteDidEnterBackground() {
        hasProbedInCurrentForegroundCycle = false
    }
}

/// Validates server- or model-sourced external web URLs (`http`/`https` with a non-empty host
/// and no embedded control characters) before passing them to SwiftUI `Link(destination:)` or share sheets.
public enum ExternalWebURL {
    public static func validated(_ raw: String?) -> URL? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard !trimmed.unicodeScalars.contains(where: {
            $0.value <= 0x20 || $0.value == 0x7F || CharacterSet.whitespacesAndNewlines.contains($0)
        }) else {
            return nil
        }
        guard let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host,
              !host.isEmpty,
              let url = components.url else {
            return nil
        }
        return url
    }

    public static func validated(_ url: URL?) -> URL? {
        guard let url else { return nil }
        return validated(url.absoluteString)
    }

    /// Derives a validated `/story` web-reader URL from a base share URL without mangling query items.
    public static func storyShareURL(from baseShareUrl: String?) -> URL? {
        guard let base = validated(baseShareUrl),
              var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else {
            return nil
        }
        var path = components.path
        while path.hasSuffix("/") {
            path.removeLast()
        }
        if !path.hasSuffix("/story") {
            path += "/story"
        }
        components.path = path
        return validated(components.url)
    }
}

/// Deterministic single-slot follow-up handoff for chained SwiftUI `.sheet` / `.fullScreenCover`
/// dismissals, replacing fragile `Task.sleep` transition delays.
public struct PendingModalTransition<Action> {
    public private(set) var pending: Action?

    public init(pending: Action? = nil) {
        self.pending = pending
    }

    public mutating func schedule(_ action: Action) {
        pending = action
    }

    public mutating func consume() -> Action? {
        defer { pending = nil }
        return pending
    }

    public mutating func cancel() {
        pending = nil
    }
}

extension PendingModalTransition: Equatable where Action: Equatable {}
extension PendingModalTransition: Sendable where Action: Sendable {}

/// Resolves live infographic variants and fallback Drive URL for an open lightbox from the active
/// `WhitePaperReport` store, falling back to the initial presentation snapshot only when the report
/// is temporarily absent from memory.
public enum LiveInfographicLightboxResolver {
    public struct Resolved: Equatable, Sendable {
        public let variants: [InfographicVariant]
        public let fallbackDriveUrl: String?

        public init(variants: [InfographicVariant], fallbackDriveUrl: String?) {
            self.variants = variants
            self.fallbackDriveUrl = fallbackDriveUrl
        }
    }

    public static func resolve(
        liveReport: WhitePaperReport?,
        fallbackVariants: [InfographicVariant],
        fallbackDriveUrl: String?
    ) -> Resolved {
        guard let liveReport else {
            return Resolved(variants: fallbackVariants, fallbackDriveUrl: fallbackDriveUrl)
        }
        return Resolved(
            variants: liveReport.resolvedInfographicVariants,
            fallbackDriveUrl: liveReport.infographicDriveUrl
        )
    }
}

/// Guards an open transcript editor draft against silent clobbering by background
/// transcription or live-sync updates once the user has begun typing edits.
public enum TranscriptDraftSyncPolicy: Sendable {
    public struct SyncResult: Equatable, Sendable {
        public let draft: String
        public let hasUnappliedRemoteUpdate: Bool

        public init(draft: String, hasUnappliedRemoteUpdate: Bool) {
            self.draft = draft
            self.hasUnappliedRemoteUpdate = hasUnappliedRemoteUpdate
        }
    }

    /// Resolves an incoming transcript update (`incoming`) against the editor's current `draft`
    /// and the `baseline` transcript it was last synced from.
    public static func resolveIncomingUpdate(
        draft: String,
        baseline: String,
        incoming: String
    ) -> SyncResult {
        if draft == incoming {
            return SyncResult(draft: draft, hasUnappliedRemoteUpdate: false)
        }
        if draft == baseline {
            return SyncResult(draft: incoming, hasUnappliedRemoteUpdate: false)
        }
        if incoming == baseline {
            return SyncResult(draft: draft, hasUnappliedRemoteUpdate: false)
        }
        return SyncResult(draft: draft, hasUnappliedRemoteUpdate: true)
    }
}
