import SwiftUI
import WidgetKit

@main
struct MeekerWidgetsBundle: WidgetBundle {
    var body: some Widget {
        TodayActionHubWidget()
        QuickCaptureWidget()
        MeekerLockScreenWidget()
        MeekerLiveActivityWidget()
        MeekerFocusLiveActivity()
        QuickCaptureControlWidget()
    }
}
