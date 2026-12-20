#if canImport(ActivityKit) && !targetEnvironment(macCatalyst)
import ActivityKit
#endif
import Foundation
import MeekerCore

/// Manages Meeker's Dynamic Island & Lock Screen Live Activity while capturing thoughts.
@MainActor
final class LiveActivityManager {
    static let shared = LiveActivityManager()
    static let previewKey = "meeker.activity.transcriptPreview"
    #if canImport(ActivityKit) && !targetEnvironment(macCatalyst)
    private var clock = MeetingActivityClock()
    private var latestState: MeekerCaptureAttributes.ContentState?
    private var currentActivityId: String?
    private var lastUpdateDate: Date = .distantPast
    private var lastActionsCount: Int = -1
    private var lastPhase: CapturePhase?
    private var updateTask: Task<Void, Never>?

    func start(sessionId: String, meeting: Bool = false) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        end()
        lastUpdateDate = .distantPast
        lastActionsCount = -1
        lastPhase = nil
        clock = MeetingActivityClock()
        let attrs = MeekerCaptureAttributes(sessionId: sessionId, startedAt: Date())
        var state = MeekerCaptureAttributes.ContentState(transcriptPreview: "")
        let initialPhase: CapturePhase = meeting ? .meeting : .listening
        state.phase = initialPhase
        if let activity = try? Activity.request(
            attributes: attrs,
            content: ActivityContent(state: state, staleDate: initialPhase.staleDate()),
            pushType: nil
        ) {
            currentActivityId = activity.id
        }
    }

    /// Ends any orphaned capture Live Activities left behind after a prior process termination.
    func reconcileOrphanedActivities() {
        let activeId = currentActivityId
        Task.detached(priority: .utility) {
            for activity in Activity<MeekerCaptureAttributes>.activities where activity.id != activeId {
                var cleanState = activity.content.state
                cleanState.transcriptPreview = ""
                await activity.end(ActivityContent(state: cleanState, staleDate: nil), dismissalPolicy: .immediate)
            }
        }
    }

    func update(transcript: String, detectedActions: Int, isAnalyzing: Bool, audioLevel: Double,
                meetingSeconds: Int? = nil, paused: Bool = false, interrupted: Bool = false) {
        guard let id = currentActivityId else { return }
        let now = Date()
        let phase = CapturePhase(meeting: meetingSeconds != nil, analyzing: isAnalyzing,
                                 paused: paused, interrupted: interrupted)
        let stateChanged = detectedActions != lastActionsCount || phase != lastPhase
        guard stateChanged || now.timeIntervalSince(lastUpdateDate) >= 0.4 else { return }
        lastUpdateDate = now
        lastActionsCount = detectedActions
        lastPhase = phase

        let preview = CapturePhase.excerpt(
            transcript, allowed: !phase.suspended && UserDefaults.standard.bool(forKey: Self.previewKey)
        )
        var state = MeekerCaptureAttributes.ContentState(
            transcriptPreview: preview.text,
            wordCount: preview.words,
            detectedActionsCount: detectedActions,
            isAnalyzing: isAnalyzing,
            audioLevel: CapturePhase.clampedAudioLevel(audioLevel, suspended: phase.suspended),
            statusPhase: phase.title
        )
        state.phase = phase
        if let seconds = meetingSeconds {
            clock.update(elapsed: seconds, suspended: phase.suspended, now: now)
            state.timerStart = clock.start
            state.elapsedAtPause = clock.frozenSeconds
        }
        publish(state, id: id)
    }

    func clearPreview() {
        guard let id = currentActivityId, var state = latestState else { return }
        state.transcriptPreview = ""
        publish(state, id: id)
    }

    private func publish(_ state: MeekerCaptureAttributes.ContentState, id: String) {
        latestState = state
        let previous = updateTask
        previous?.cancel()
        updateTask = Task.detached { [state, id, previous] in
            await previous?.value
            guard !Task.isCancelled,
                  let activity = Activity<MeekerCaptureAttributes>.activities.first(where: { $0.id == id }) else { return }
            let staleDate = state.displayPhase.staleDate()
            await activity.update(ActivityContent(state: state, staleDate: staleDate))
        }
    }

    func end() {
        guard let id = currentActivityId else { return }
        let previous = updateTask
        previous?.cancel()
        updateTask = nil
        latestState = nil
        currentActivityId = nil
        Task.detached { [id, previous] in
            await previous?.value
            if let activity = Activity<MeekerCaptureAttributes>.activities.first(where: { $0.id == id }) {
                var finalState = activity.content.state
                finalState.transcriptPreview = ""
                await activity.end(ActivityContent(state: finalState, staleDate: nil), dismissalPolicy: .immediate)
            }
        }
    }
    #else
    func start(sessionId: String, meeting: Bool = false) {}
    func reconcileOrphanedActivities() {}
    func update(transcript: String, detectedActions: Int, isAnalyzing: Bool, audioLevel: Double,
                meetingSeconds: Int? = nil, paused: Bool = false, interrupted: Bool = false) {}
    func clearPreview() {}
    func end() {}
    #endif
}

/// Keep Focus independent from recording. Serialize ActivityKit calls across
/// quick pause, restart and end actions, including the first load after a quit.
@MainActor
final class FocusLiveActivityManager {
    static let shared = FocusLiveActivityManager()
    #if canImport(ActivityKit) && !targetEnvironment(macCatalyst)
    private var pending: Task<Void, Never>?

    func reconcile(_ timer: FocusSessionState?, allowStart: Bool = false) {
        let previous = pending
        // Keep non-Sendable Activity handles on the same executor as their
        // asynchronous update and dismissal calls. Only immutable input crosses.
        pending = Task.detached { [previous, timer, allowStart] in
            await previous?.value
            let activities = Activity<MeekerFocusAttributes>.activities.filter {
                $0.activityState == .active || $0.activityState == .stale
            }
            let plan = FocusActivityPlan(
                existing: activities.map { ($0.id, $0.attributes.sessionID, $0.content.state) },
                current: timer, allowStart: allowStart && ActivityAuthorizationInfo().areActivitiesEnabled
            )
            for change in plan.changes {
                switch change {
                case .end(let id):
                    await activities.first(where: { $0.id == id })?.end(nil, dismissalPolicy: .immediate)
                case .update(let id, let state):
                    await activities.first(where: { $0.id == id })?.update(
                        ActivityContent(state: state, staleDate: state.staleDate)
                    )
                case .request(let id, let state):
                    // Activity limits and system settings must never prevent a local timer.
                    _ = try? Activity.request(
                        attributes: MeekerFocusAttributes(sessionID: id),
                        content: ActivityContent(state: state, staleDate: state.staleDate),
                        pushType: nil
                    )
                }
            }
        }
    }
    #else
    func reconcile(_ timer: FocusSessionState?, allowStart: Bool = false) {}
    #endif
}
