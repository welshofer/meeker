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
    private var lastAnalyzing: Bool = false

    func start(sessionId: String) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        end()
        lastUpdateDate = .distantPast
        lastActionsCount = -1
        lastAnalyzing = false
        let attrs = MeekerCaptureAttributes(sessionId: sessionId, startedAt: Date())
        let state = MeekerCaptureAttributes.ContentState()
        if let activity = try? Activity.request(
            attributes: attrs,
            content: ActivityContent(state: state, staleDate: nil),
            pushType: nil
        ) {
            currentActivityId = activity.id
        }
    }

    func update(transcript: String, detectedActions: Int, isAnalyzing: Bool, audioLevel: Double) {
        guard let id = currentActivityId else { return }
        let now = Date()
        let stateChanged = detectedActions != lastActionsCount || isAnalyzing != lastAnalyzing
        guard stateChanged || now.timeIntervalSince(lastUpdateDate) >= 0.4 else { return }
        lastUpdateDate = now
        lastActionsCount = detectedActions
        lastAnalyzing = isAnalyzing

        let words = transcript.split(whereSeparator: \.isWhitespace)
        let preview = words.suffix(12).joined(separator: " ")
        let phase = isAnalyzing ? "Analyzing" : "Listening"
        let state = MeekerCaptureAttributes.ContentState(
            transcriptPreview: preview.isEmpty ? "Listening..." : preview,
            wordCount: words.count,
            detectedActionsCount: detectedActions,
            isAnalyzing: isAnalyzing,
            audioLevel: min(1.0, max(0.05, audioLevel)),
            statusPhase: phase
        )
        Task.detached {
            if let activity = Activity<MeekerCaptureAttributes>.activities.first(where: { $0.id == id }) {
                await activity.update(ActivityContent(state: state, staleDate: nil))
            }
        }
    }

    func end() {
        guard let id = currentActivityId else { return }
        currentActivityId = nil
        Task.detached {
            if let activity = Activity<MeekerCaptureAttributes>.activities.first(where: { $0.id == id }) {
                let finalState = activity.content.state
                await activity.end(ActivityContent(state: finalState, staleDate: nil), dismissalPolicy: .immediate)
            }
        }
    }
}
