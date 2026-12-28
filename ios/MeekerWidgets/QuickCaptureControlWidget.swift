#if !targetEnvironment(macCatalyst)
import AppIntents
import MeekerCore
import SwiftUI
import WidgetKit

/// iOS 18+ Control Center / Lock Screen / iPhone Action Button widget to start voice capture immediately.
struct QuickCaptureControlWidget: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.meeker.control.quickcapture") {
            ControlWidgetButton(action: StartVoiceCaptureIntent()) {
                Label("Speak Thought", systemImage: "mic.fill")
            }
        }
        .displayName("Speak in Meeker")
        .description("Start voice capture directly from Control Center, the Lock Screen, or the Action Button.")
    }
}

/// iOS 18+ Control Center / Lock Screen / Action Button widget to launch Talk Live voice & camera.
struct LiveTalkControlWidget: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.meeker.control.livetalk") {
            ControlWidgetButton(action: StartLiveTalkIntent()) {
                Label("Talk Live", systemImage: "waveform")
            }
        }
        .displayName("Meeker Talk Live")
        .description("Open a live voice and camera session in Meeker.")
    }
}

/// iOS 18+ Control Center / Lock Screen / Action Button widget for instant Snap & Tutor camera capture.
struct SnapTutorControlWidget: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.meeker.control.snaptutor") {
            ControlWidgetButton(action: StartSnapTutorIntent()) {
                Label("Snap & Tutor", systemImage: "graduationcap.fill")
            }
        }
        .displayName("Snap & Tutor")
        .description("Launch Meeker Live Camera immediately to snap a problem and start tutoring.")
    }
}

private struct FocusControlValueProvider: ControlValueProvider {
    var previewValue: Bool { false }

    func currentValue() async throws -> Bool {
        guard let timing = SharedStore.shared.focusWidgetTiming() else { return false }
        return timing.pausedSeconds == nil && timing.interval.upperBound > Date()
    }
}

/// iOS 18+ Control Center toggle for Meeker Focus timer without opening the app.
struct FocusTimerControlWidget: ControlWidget {
    static let kind = FocusWidgetTimeline.controlKind

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind, provider: FocusControlValueProvider()) { isRunning in
            ControlWidgetToggle(
                "Meeker Focus",
                isOn: isRunning,
                action: SetFocusRunningControlIntent()
            ) { running in
                Label(running ? "Focusing" : "Focus", systemImage: running ? "timer" : "scope")
            }
            .tint(.orange)
        }
        .displayName("Meeker Focus Timer")
        .description("Start, pause, or resume your Meeker Focus sprint right from Control Center.")
    }
}
#endif
