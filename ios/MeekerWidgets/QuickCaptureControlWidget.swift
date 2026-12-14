import AppIntents
import SwiftUI
import WidgetKit

/// iOS 18+ Control Center / Lock Screen / Action Button widget for 1-tap voice capture.
struct QuickCaptureControlWidget: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.meeker.control.quickcapture") {
            ControlWidgetButton(action: OpenCaptureIntent()) {
                Label("Voice Dump", systemImage: "mic.fill")
            }
        }
        .displayName("Meeker Voice Capture")
        .description("Launch an instant Meeker brain dump from Control Center, Lock Screen, or the Action Button.")
    }
}
