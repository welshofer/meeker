import ActivityKit
import Foundation
import MeekerCore

/// Manages Meeker's Dynamic Island & Lock Screen Live Activity while capturing thoughts.
@MainActor
final class LiveActivityManager {
    static let shared = LiveActivityManager()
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
        let attrs = MeekerCaptureAttributes(sessionId: sessionId, startedAt: Date())
        var state = MeekerCaptureAttributes.ContentState(transcriptPreview: "")
        state.phase = meeting ? .meeting : .listening
        if let activity = try? Activity.request(
            attributes: attrs,
            content: ActivityContent(state: state, staleDate: nil),
            pushType: nil
        ) {
            currentActivityId = activity.id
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

        let preview = CapturePhase.excerpt(transcript)
        var state = MeekerCaptureAttributes.ContentState(
            transcriptPreview: preview.text,
            wordCount: preview.words,
            detectedActionsCount: detectedActions,
            isAnalyzing: isAnalyzing,
            audioLevel: phase.suspended ? 0 : min(1, max(0.05, audioLevel)),
            statusPhase: phase.title
        )
        state.phase = phase
        if let seconds = meetingSeconds {
            state.timerStart = now.addingTimeInterval(-Double(seconds))
            if phase.suspended { state.elapsedAtPause = seconds }
        }
        updateTask?.cancel()
        updateTask = Task.detached { [state] in
            guard !Task.isCancelled,
                  let activity = Activity<MeekerCaptureAttributes>.activities.first(where: { $0.id == id }) else { return }
            await activity.update(ActivityContent(state: state, staleDate: nil))
        }
    }

    func end() {
        guard let id = currentActivityId else { return }
        updateTask?.cancel()
        updateTask = nil
        currentActivityId = nil
        Task.detached {
            if let activity = Activity<MeekerCaptureAttributes>.activities.first(where: { $0.id == id }) {
                let finalState = activity.content.state
                await activity.end(ActivityContent(state: finalState, staleDate: nil), dismissalPolicy: .immediate)
            }
        }
    }
}
