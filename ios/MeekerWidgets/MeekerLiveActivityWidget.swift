import ActivityKit
import MeekerCore
import SwiftUI
import WidgetKit

/// Dynamic Island & Lock Screen Live Activity shown during an active voice brain dump.
struct MeekerLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: MeekerCaptureAttributes.self) { context in
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("Meeker \(context.state.statusPhase)", systemImage: context.state.isAnalyzing ? "sparkles" : "waveform")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(WidgetPalette.amber)
                    Spacer()
                    liveLevelBars(level: context.state.audioLevel)
                    Text(context.attributes.startedAt, style: .timer)
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.secondary)
                }

                Text(context.state.transcriptPreview.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                     ? "Listening for thoughts…"
                     : context.state.transcriptPreview)
                    .font(.subheadline)
                    .lineLimit(2)

                HStack {
                    Label("\(context.state.wordCount) words", systemImage: "text.alignleft")
                    Label("\(context.state.detectedActionsCount) actions", systemImage: "bolt.fill")
                        .foregroundStyle(WidgetPalette.sage)
                    Spacer()
                    Link(destination: URL(string: "meeker://capture?action=stop")!) {
                        Label("Stop", systemImage: "stop.fill")
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(Color.red.opacity(0.85), in: Capsule())
                            .foregroundStyle(.white)
                    }
                    .accessibilityLabel("Stop voice recording")
                }
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
            }
            .padding(14)
            .activityBackgroundTint(Color(red: 0.14, green: 0.13, blue: 0.12))
            .activitySystemActionForegroundColor(.white)
            .widgetURL(URL(string: "meeker://capture"))
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label(context.state.statusPhase, systemImage: context.state.isAnalyzing ? "sparkles" : "mic.fill")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(WidgetPalette.amber)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    HStack(spacing: 6) {
                        liveLevelBars(level: context.state.audioLevel)
                        Text(context.attributes.startedAt, style: .timer)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(context.state.transcriptPreview.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                             ? "Listening for thoughts…"
                             : context.state.transcriptPreview)
                            .font(.caption)
                            .lineLimit(2)
                        HStack {
                            Text("\(context.state.wordCount) words")
                            Label("\(context.state.detectedActionsCount) extracted", systemImage: "sparkles")
                                .foregroundStyle(WidgetPalette.amber)
                            Spacer()
                            Link(destination: URL(string: "meeker://capture?action=stop")!) {
                                Label("Stop", systemImage: "stop.fill")
                                    .font(.caption2.weight(.bold))
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 3)
                                    .background(Color.red.opacity(0.85), in: Capsule())
                                    .foregroundStyle(.white)
                            }
                            .accessibilityLabel("Stop voice recording")
                        }
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                    }
                }
            } compactLeading: {
                Image(systemName: context.state.isAnalyzing ? "sparkles" : "waveform")
                    .foregroundStyle(WidgetPalette.amber)
                    .accessibilityLabel("Meeker \(context.state.statusPhase)")
            } compactTrailing: {
                Text("\(context.state.detectedActionsCount)")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(WidgetPalette.sage)
                    .accessibilityLabel("\(context.state.detectedActionsCount) extracted actions")
            } minimal: {
                Image(systemName: "mic.fill")
                    .foregroundStyle(WidgetPalette.amber)
                    .accessibilityLabel("Meeker recording active")
            }
            .widgetURL(URL(string: "meeker://capture"))
        }
    }

    private func liveLevelBars(level: Double) -> some View {
        let clamped = min(1.0, max(0.1, level))
        let scales: [Double] = [0.45, 0.85, 1.0, 0.72, 0.5]
        return HStack(spacing: 2) {
            ForEach(0..<scales.count, id: \.self) { idx in
                Capsule()
                    .fill(WidgetPalette.amber)
                    .frame(width: 2.5, height: max(4, CGFloat(clamped * scales[idx]) * 14))
            }
        }
        .frame(height: 14)
        .accessibilityHidden(true)
    }
}
