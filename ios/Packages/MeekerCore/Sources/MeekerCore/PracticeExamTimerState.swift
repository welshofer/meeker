import Foundation

/// Pure, deterministic state machine governing timed practice exam countdown,
/// decoupled submission triggering, failure recovery, and duplicate/post-completion guards.
public struct PracticeExamTimerState: Equatable, Sendable {
    public static let minimumTimeLimitSeconds = 60

    public private(set) var remainingSeconds: Int
    public private(set) var elapsedSeconds: Int
    public private(set) var isRunning: Bool
    public private(set) var isSubmitting: Bool
    public private(set) var isCompleted: Bool
    public private(set) var submitNonce: Int
    public private(set) var lastSubmitFailedAtExpiry: Bool

    public init(
        remainingSeconds: Int = 2700,
        elapsedSeconds: Int = 0,
        isRunning: Bool = false,
        isSubmitting: Bool = false,
        isCompleted: Bool = false,
        submitNonce: Int = 0,
        lastSubmitFailedAtExpiry: Bool = false
    ) {
        self.remainingSeconds = max(0, remainingSeconds)
        self.elapsedSeconds = max(0, elapsedSeconds)
        self.isRunning = isRunning
        self.isSubmitting = isSubmitting
        self.isCompleted = isCompleted
        self.submitNonce = max(0, submitNonce)
        self.lastSubmitFailedAtExpiry = lastSubmitFailedAtExpiry
    }

    public init(timeLimitMinutes: Int, startImmediately: Bool = true) {
        self.remainingSeconds = Self.durationSeconds(forTimeLimitMinutes: timeLimitMinutes)
        self.elapsedSeconds = 0
        self.isRunning = startImmediately
        self.isSubmitting = false
        self.isCompleted = false
        self.submitNonce = 0
        self.lastSubmitFailedAtExpiry = false
    }

    public static func durationSeconds(forTimeLimitMinutes minutes: Int) -> Int {
        guard minutes > 0 else { return minimumTimeLimitSeconds }
        let (seconds, overflow) = minutes.multipliedReportingOverflow(by: 60)
        if overflow { return Int.max }
        return max(minimumTimeLimitSeconds, seconds)
    }

    /// Whether a new submission can currently be started.
    public var canSubmit: Bool {
        !isSubmitting && !isCompleted
    }

    /// Stops any active countdown or stale flags while loading an exam payload.
    /// Keeps `submitNonce` monotonic so any superseded in-flight submission cannot collide.
    public mutating func prepareForLoad() {
        isRunning = false
        isSubmitting = false
        isCompleted = false
        lastSubmitFailedAtExpiry = false
    }

    /// Starts the timer for a freshly loaded exam attempt.
    /// Keeps `submitNonce` monotonic across exam reloads.
    public mutating func start(timeLimitMinutes: Int) {
        remainingSeconds = Self.durationSeconds(forTimeLimitMinutes: timeLimitMinutes)
        elapsedSeconds = 0
        isRunning = true
        isSubmitting = false
        isCompleted = false
        lastSubmitFailedAtExpiry = false
    }

    /// Resets the timer and clears completion/retry state for a retake.
    /// Keeps `submitNonce` monotonic so an earlier attempt's nonce can never collide.
    public mutating func reset(timeLimitMinutes: Int) {
        start(timeLimitMinutes: timeLimitMinutes)
    }

    /// Advances the countdown by one second while running.
    /// Returns `true` when the countdown hits `0` and auto-submission should be triggered.
    @discardableResult
    public mutating func tick() -> Bool {
        guard isRunning, !isSubmitting, !isCompleted else { return false }
        if remainingSeconds == 0 {
            isRunning = false
            return true
        }
        elapsedSeconds += 1
        remainingSeconds -= 1
        if remainingSeconds == 0 {
            isRunning = false
            return true
        }
        return false
    }

    /// Atomically begins a submission attempt if not already submitting or completed.
    /// Stops the timer, marks `isSubmitting`, clears `lastSubmitFailedAtExpiry`, and increments `submitNonce`.
    /// Returns `true` if a new submission was started; `false` if suppressed as duplicate/post-completion.
    @discardableResult
    public mutating func beginSubmission() -> Bool {
        guard !isSubmitting, !isCompleted else { return false }
        isRunning = false
        isSubmitting = true
        lastSubmitFailedAtExpiry = false
        submitNonce += 1
        return true
    }

    /// Completes an active submission. When `nonce` is supplied, ignores stale completions.
    /// Returns `true` if the exam transitioned to completed.
    @discardableResult
    public mutating func completeSubmission(nonce: Int? = nil) -> Bool {
        guard isSubmitting, !isCompleted else { return false }
        if let nonce, nonce != submitNonce { return false }
        isRunning = false
        isSubmitting = false
        isCompleted = true
        lastSubmitFailedAtExpiry = false
        return true
    }

    /// Recovers from a non-cancellation submission failure.
    /// Resumes `isRunning = true` when `remainingSeconds > 0`, or sets `lastSubmitFailedAtExpiry = true` at `0:00`.
    /// Returns `true` if an active matching submission transitioned to failed.
    @discardableResult
    public mutating func failSubmission(nonce: Int? = nil) -> Bool {
        guard isSubmitting, !isCompleted else { return false }
        if let nonce, nonce != submitNonce { return false }
        isSubmitting = false
        if remainingSeconds > 0 {
            isRunning = true
            lastSubmitFailedAtExpiry = false
        } else {
            isRunning = false
            lastSubmitFailedAtExpiry = true
        }
        return true
    }

    /// Clears an active submission whose task itself was cancelled (e.g. sheet dismissal),
    /// without restarting the timer or presenting expiry retry state.
    /// Returns `true` if an active matching submission was cancelled.
    @discardableResult
    public mutating func cancelSubmission(nonce: Int? = nil) -> Bool {
        guard isSubmitting, !isCompleted else { return false }
        if let nonce, nonce != submitNonce { return false }
        isSubmitting = false
        isRunning = false
        return true
    }

    /// Marks the exam completed directly (e.g. when the user opens a prior diagnostic),
    /// stopping the countdown, clearing stale retry state, and invalidating any in-flight submission.
    public mutating func markCompleted() {
        isRunning = false
        isSubmitting = false
        isCompleted = true
        lastSubmitFailedAtExpiry = false
    }
}
