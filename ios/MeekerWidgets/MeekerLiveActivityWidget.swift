#if canImport(ActivityKit) && !targetEnvironment(macCatalyst)
import ActivityKit
import AppIntents
import MeekerCore
import SwiftUI
import WidgetKit

struct MeekerLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: MeekerCaptureAttributes.self) { context in
            CaptureActivityView(context: context)
                .activityBackgroundTint(Color(red: 0.105, green: 0.087, blue: 0.075))
                .activitySystemActionForegroundColor(.white)
                .widgetURL(URL(string: "meeker://capture"))
        } dynamicIsland: { context in
            let panel = CapturePanel(context: context)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { panel.status }
                DynamicIslandExpandedRegion(.trailing) { panel.clock }
                DynamicIslandExpandedRegion(.bottom) { panel.body.padding(.top, 5) }
            } compactLeading: {
                panel.symbol
            } compactTrailing: {
                panel.compactTrailing
            } minimal: {
                panel.symbol
            }
            .keylineTint(panel.accent)
            .widgetURL(URL(string: "meeker://capture"))
        }
        .supplementalActivityFamilies([.small])
    }
}

private struct CaptureActivityView: View {
    @Environment(\.activityFamily) private var family
    let context: ActivityViewContext<MeekerCaptureAttributes>

    var body: some View {
        let panel = CapturePanel(context: context)
        if family == .small {
            panel.small
        } else {
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    panel.status
                    Spacer(minLength: 4)
                    panel.meter
                    panel.clock
                }
                panel.body
            }
            .padding(16)
            .foregroundStyle(.white)
        }
    }
}

private struct CapturePanel: View {
    let context: ActivityViewContext<MeekerCaptureAttributes>
    private var state: MeekerCaptureAttributes.ContentState { context.state }
    private var phase: CapturePhase { state.displayPhase }

    var accent: Color {
        if phase.suspended { return Color(red: 1, green: 0.83, blue: 0.36) }
        if phase.isMeeting { return Color(red: 0.45, green: 0.91, blue: 0.84) }
        return Color(red: 1, green: 0.63, blue: 0.32)
    }

    var symbol: some View {
        Image(systemName: phase.symbolName)
            .foregroundStyle(accent).accessibilityLabel("Meeker, \(phase.title)")
    }

    var status: some View {
        HStack(spacing: 6) {
            symbol.accessibilityHidden(true)
            Text(phase.title).font(.subheadline.bold()).lineLimit(1).minimumScaleFactor(0.8)
        }
        .foregroundStyle(accent)
    }

    /// Keep speech, action counts and transport links off mirrored surfaces.
    var small: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
                symbol.accessibilityHidden(true)
                Text(phase.compactTitle)
                    .lineLimit(1).minimumScaleFactor(0.7)
                    .accessibilityLabel(phase.title)
            }
            .font(.subheadline.bold())
            .foregroundStyle(accent)
            HStack(spacing: 4) {
                elapsed(trailing: false)
                Spacer(minLength: 0)
                meter
            }
        }
        .padding(.horizontal, 8)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    @ViewBuilder var compactTrailing: some View {
        if let seconds = state.elapsedAtPause {
            frozenTime(seconds)
                .font(.caption2.bold().monospacedDigit())
                .lineLimit(1).minimumScaleFactor(0.65)
                .frame(maxWidth: 44)
                .foregroundStyle(accent)
        } else {
            meter
        }
    }

    private func frozenTime(_ seconds: Int) -> Text {
        Text(Duration.seconds(seconds), format: .time(pattern: seconds >= 3600 ? .hourMinuteSecond : .minuteSecond))
    }

    var clock: some View { elapsed(trailing: true) }

    private func elapsed(trailing: Bool) -> some View {
        Group {
            if let seconds = state.elapsedAtPause {
                frozenTime(seconds)
            } else {
                Text(state.timerStart ?? context.attributes.startedAt, style: .timer)
                    .multilineTextAlignment(trailing ? .trailing : .leading)
            }
        }
        .font(.system(.headline, design: .rounded, weight: .semibold).monospacedDigit())
        .frame(width: 88, alignment: trailing ? .trailing : .leading)
        .lineLimit(1).minimumScaleFactor(0.75)
        .foregroundStyle(.white)
    }

    @ViewBuilder var meter: some View {
        if !phase.suspended { bars }
    }

    private var bars: some View {
        let heights = [6.0, 12, 18, 10, 15, 8, 4]
        let safeLevel = CapturePhase.clampedAudioLevel(state.audioLevel, suspended: phase.suspended)
        return HStack(spacing: 2) {
            ForEach(heights.indices, id: \.self) { index in
                Capsule().fill(accent.gradient)
                    .frame(width: 2, height: 3 + heights[index] * safeLevel)
            }
        }
        .frame(height: 21)
        .accessibilityHidden(true)
    }

    private var message: String {
        if phase == .interrupted { return "Open Meeker to check your audio." }
        if phase == .paused { return "Resume when you’re ready." }
        if !state.transcriptPreview.isEmpty { return state.transcriptPreview }
        return phase.isMeeting ? "Recording meeting…" : "Listening for thoughts…"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(message)
                .font(.subheadline).lineLimit(2).privacySensitive()
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 12) {
                if !phase.isMeeting {
                    Label(state.wordCount == 1 ? "1 word" : "\(state.wordCount) words", systemImage: "text.alignleft")
                }
                Label(state.detectedActionsCount == 1 ? "1 action" : "\(state.detectedActionsCount) actions",
                      systemImage: "bolt.fill")
                Spacer(minLength: 0)
                Link(destination: phase.destination) {
                    Label(phase.isMeeting ? "Open" : "Stop", systemImage: phase.isMeeting ? "arrow.up.right" : "stop.fill")
                        .padding(.horizontal, 13).padding(.vertical, 8)
                        .foregroundStyle(.black)
                        .background(accent, in: Capsule())
                }
                .accessibilityLabel(phase.isMeeting ? "Open meeting" : "Stop voice recording")
            }
            .font(.caption.weight(.semibold).monospacedDigit())
            .foregroundStyle(.white.opacity(0.82))
            .lineLimit(1).minimumScaleFactor(0.8)
        }
        .foregroundStyle(.white)
    }
}

struct MeekerFocusLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: MeekerFocusAttributes.self) { context in
            FocusLockScreen(state: context.state, stale: context.isStale)
                .activityBackgroundTint(Color(red: 0.08, green: 0.073, blue: 0.07))
                .activitySystemActionForegroundColor(.white)
                .widgetURL(FocusActivityState.destination)
        } dynamicIsland: { context in
            let ribbon = FocusRibbon(state: context.state, stale: context.isStale)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { ribbon.status }
                DynamicIslandExpandedRegion(.trailing) { ribbon.clock }
                DynamicIslandExpandedRegion(.bottom) { ribbon.detail.padding(.top, 6) }
            } compactLeading: {
                ribbon.symbol
            } compactTrailing: {
                ribbon.compact
            } minimal: {
                ribbon.symbol
            }
            .keylineTint(ribbon.accent)
            .widgetURL(FocusActivityState.destination)
        }
        .supplementalActivityFamilies([.small])
    }
}

private struct FocusLockScreen: View {
    @Environment(\.activityFamily) private var family
    let state: FocusActivityState
    let stale: Bool

    var body: some View {
        let ribbon = FocusRibbon(state: state, stale: stale)
        if family == .small { ribbon.small } else { ribbon }
    }
}

private struct FocusRibbon: View {
    let state: FocusActivityState
    let stale: Bool

    private var phase: FocusActivityState.Phase { state.phase(stale: stale) }

    var accent: Color {
        switch phase {
        case .running: Color(red: 1.0, green: 0.65, blue: 0.36)
        case .paused: Color(red: 1.0, green: 0.83, blue: 0.42)
        case .finished: Color(red: 0.45, green: 0.91, blue: 0.84)
        }
    }

    private var title: String {
        switch phase {
        case .running: "Focusing"
        case .paused: "Paused"
        case .finished: "Time’s up"
        }
    }

    private var icon: String {
        switch phase {
        case .running: "timer"
        case .paused: "pause.fill"
        case .finished: "bell.fill"
        }
    }

    var symbol: some View {
        Image(systemName: icon).foregroundStyle(accent)
            .accessibilityLabel("Meeker Focus, \(title)")
    }

    var status: some View {
        HStack(spacing: 7) {
            symbol.accessibilityHidden(true)
            Text(title).lineLimit(1).minimumScaleFactor(0.72)
        }
        .font(.headline)
        .foregroundStyle(accent)
        .accessibilityLabel("Meeker Focus, \(title)")
    }

    @ViewBuilder private var time: some View {
        if phase == .running {
            Text(timerInterval: state.interval, countsDown: true, showsHours: state.usesHours)
                .multilineTextAlignment(.trailing)
        } else {
            Text(
                Duration.seconds(max(0, state.pausedSeconds ?? 0)),
                format: .time(pattern: state.usesHours ? .hourMinuteSecond : .minuteSecond)
            )
        }
    }

    var clock: some View {
        time.font(.system(.title, design: .rounded, weight: .semibold).monospacedDigit())
            .lineLimit(1).minimumScaleFactor(0.58)
            .foregroundStyle(.white)
            .frame(width: 108, alignment: .trailing)
    }

    var compact: some View {
        time.font(.system(.caption, design: .rounded, weight: .semibold).monospacedDigit())
            .lineLimit(1).minimumScaleFactor(0.62)
            .foregroundStyle(accent)
            .frame(width: state.usesHours ? 56 : 44, alignment: .trailing)
    }

    @ViewBuilder private var progress: some View {
        Group {
            if phase == .running {
                ProgressView(timerInterval: state.interval, countsDown: false)
            } else {
                ProgressView(value: state.clampedPausedProgress)
            }
        }
        .progressViewStyle(.linear).labelsHidden()
        .tint(accent)
        .accessibilityHidden(true)
    }

    var detail: some View {
        VStack(spacing: 9) {
            progress
            HStack(spacing: 8) {
                if phase != .finished {
                    Button(intent: ToggleFocusTimerIntent()) {
                        Label(phase == .paused ? "Resume" : "Pause", systemImage: phase == .paused ? "play.fill" : "pause.fill")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .foregroundStyle(.black)
                            .background(accent, in: Capsule())
                    }
                    .buttonStyle(.plain)

                    Button(intent: ExtendFocusTimerIntent(minutes: 5)) {
                        Text("+5m")
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .foregroundStyle(.white)
                            .background(.white.opacity(0.16), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
                Spacer(minLength: 4)
                switch phase {
                case .running:
                    Text("Ends \(state.interval.upperBound, style: .time)")
                case .paused:
                    Text("Paused")
                case .finished:
                    Text("Open to finish")
                }
                Image(systemName: "arrow.up.right").accessibilityHidden(true)
            }
            .font(.subheadline.weight(.medium))
            .lineLimit(1).minimumScaleFactor(0.72)
            .foregroundStyle(.white.opacity(0.82))
        }
    }

    var small: some View {
        VStack(spacing: 5) {
            HStack(spacing: 3) {
                symbol
                Text(title).font(.caption.bold()).foregroundStyle(.white)
                    .lineLimit(1).minimumScaleFactor(0.7)
                    .accessibilityHidden(true)
                Spacer(minLength: 1)
                compact
            }
            progress
        }
        .padding(.horizontal, 8)
        .dynamicTypeSize(...DynamicTypeSize.large)
    }

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 6) {
                status
                Spacer(minLength: 4)
                clock
            }
            detail
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }
}
#endif
