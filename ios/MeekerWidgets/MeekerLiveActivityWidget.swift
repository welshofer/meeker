import ActivityKit
import MeekerCore
import SwiftUI
import WidgetKit

struct MeekerLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: MeekerCaptureAttributes.self) { context in
            let panel = CapturePanel(context: context)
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
                panel.meter
            } minimal: {
                panel.symbol
            }
            .keylineTint(panel.accent)
            .widgetURL(URL(string: "meeker://capture"))
        }
    }
}

private struct CapturePanel: View {
    let context: ActivityViewContext<MeekerCaptureAttributes>
    private var state: MeekerCaptureAttributes.ContentState { context.state }
    private var phase: CapturePhase { state.displayPhase }

    var accent: Color {
        phase.suspended ? .yellow : Color(red: 1, green: 0.63, blue: 0.32)
    }

    var symbol: some View {
        Image(systemName: phase.suspended ? "pause.fill" : (state.isAnalyzing ? "sparkles" : "waveform"))
            .foregroundStyle(accent).accessibilityLabel("Meeker, \(phase.title)")
    }

    var status: some View {
        HStack(spacing: 6) {
            symbol.accessibilityHidden(true)
            Text(phase.title).font(.subheadline.bold()).lineLimit(1).minimumScaleFactor(0.8)
        }
        .foregroundStyle(accent)
    }

    var clock: some View {
        Group {
            if let seconds = state.elapsedAtPause {
                Text(Duration.seconds(seconds), format: .time(pattern: .minuteSecond))
            } else {
                Text(state.timerStart ?? context.attributes.startedAt, style: .timer)
                    .multilineTextAlignment(.trailing)
            }
        }
        .font(.system(.headline, design: .rounded, weight: .semibold).monospacedDigit())
        .frame(width: 88, alignment: .trailing)
        .lineLimit(1).minimumScaleFactor(0.75)
        .foregroundStyle(.white)
    }

    var meter: some View {
        let heights = [6.0, 12, 18, 10, 15, 8, 4]
        return HStack(spacing: 2) {
            ForEach(heights.indices, id: \.self) { index in
                Capsule().fill(accent.gradient)
                    .frame(width: 2, height: 3 + heights[index] * state.audioLevel)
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
