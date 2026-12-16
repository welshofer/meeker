import AppIntents
import SwiftUI
import WidgetKit

/// iOS 18+ Control Center / Lock Screen / Action Button widget to open the app.
struct QuickCaptureControlWidget: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.meeker.control.quickcapture") {
            ControlWidgetButton(action: OpenCaptureIntent()) {
                Label("Open Meeker", systemImage: "waveform")
            }
        }
        .displayName("Open Meeker")
        .description("Open Meeker from Control Center, the Lock Screen or the Action Button.")
    }
}
