import AppIntents
import MeekerCore
import SwiftUI
import WidgetKit

@main
struct MeekerWidgetsBundle: WidgetBundle {
    var body: some Widget {
        TodayActionHubWidget()
        QuickCaptureWidget()
        #if !targetEnvironment(macCatalyst)
        MeekerLockScreenWidget()
        MeekerLiveActivityWidget()
        MeekerFocusLiveActivity()
        #endif
        FocusTimerWidget()
        #if !targetEnvironment(macCatalyst)
        QuickCaptureControlWidget()
        LiveTalkControlWidget()
        SnapTutorControlWidget()
        FocusTimerControlWidget()
        #endif
    }
}

private struct FocusEntry: TimelineEntry {
    let moment: FocusWidgetTimeline.Moment
    var date: Date { moment.date }
    var relevance: TimelineEntryRelevance? {
        let smartRelevance = moment.smartStackRelevance
        return smartRelevance.score > 0
            ? TimelineEntryRelevance(score: smartRelevance.score, duration: smartRelevance.duration)
            : nil
    }
}

private struct FocusProvider: TimelineProvider {
    func placeholder(in context: Context) -> FocusEntry {
        let now = Date()
        let sample = FocusSessionState(itemId: "preview", itemTitle: "", startedAt: now.addingTimeInterval(-420))
        return FocusEntry(moment: FocusWidgetTimeline(FocusActivityState(sample), now: now).moments[0])
    }

    func getSnapshot(in context: Context, completion: @escaping (FocusEntry) -> Void) {
        if context.isPreview {
            completion(placeholder(in: context))
        } else {
            let clock = FocusWidgetTimeline(SharedStore.shared.focusWidgetTiming())
            completion(FocusEntry(moment: clock.moments[0]))
        }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<FocusEntry>) -> Void) {
        let clock = FocusWidgetTimeline(SharedStore.shared.focusWidgetTiming())
        let entries = clock.moments.map { FocusEntry(moment: $0) }
        completion(Timeline(entries: entries, policy: .after(clock.refreshDate)))
    }
}

private struct FocusTimerWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: FocusWidgetTimeline.kind, provider: FocusProvider()) { entry in
            FocusWidgetFace(moment: entry.moment)
        }
        .configurationDisplayName("Meeker Focus")
        .description("Follow a timer or choose a reminder to focus on. Your reminder title stays in Meeker.")
        #if targetEnvironment(macCatalyst)
        .supportedFamilies([.systemSmall])
        #else
        .supportedFamilies([.systemSmall, .accessoryCircular, .accessoryRectangular, .accessoryInline])
        #endif
    }
}

private struct FocusWidgetFace: View {
    @Environment(\.widgetFamily) private var family
    let moment: FocusWidgetTimeline.Moment

    var body: some View {
        FocusWidgetTile(moment: moment, family: family)
            .containerBackground(.background, for: .widget)
    }
}

private struct FocusWidgetTile: View {
    @Environment(\.redactionReasons) private var redaction
    @Environment(\.colorScheme) private var scheme
    let moment: FocusWidgetTimeline.Moment
    let family: WidgetFamily

    private var compact: Bool { family == .accessoryRectangular }
    private var hidden: Bool { redaction.contains(.privacy) }
    private var accent: Color {
        if compact { return .primary }
        let dark = scheme == .dark
        switch moment.phase {
        case .running: return dark ? Color(red: 1, green: 0.68, blue: 0.40) : Color(red: 0.66, green: 0.24, blue: 0.06)
        case .paused: return dark ? Color(red: 1, green: 0.82, blue: 0.43) : Color(red: 0.52, green: 0.33, blue: 0.01)
        case .finished, nil: return dark ? Color(red: 0.44, green: 0.89, blue: 0.82) : Color(red: 0.01, green: 0.39, blue: 0.38)
        }
    }

    private var title: String {
        switch moment.phase {
        case .running: "Focusing"
        case .paused: "Paused"
        case .finished, nil: "Focus"
        }
    }

    private var symbol: String {
        switch moment.phase {
        case .running: "timer"
        case .paused: "pause.fill"
        case .finished: "bell.fill"
        case nil: "scope"
        }
    }

    private var heading: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).accessibilityHidden(true)
            Text(title)
        }
        .font(compact ? .caption.bold() : .subheadline.bold())
        .lineLimit(1).minimumScaleFactor(0.7)
        .foregroundStyle(accent)
        .widgetAccentable()
    }

    @ViewBuilder
    private func countdown(_ timing: FocusActivityState) -> some View {
        Group {
            if let seconds = timing.pausedSeconds {
                Text(
                    Duration.seconds(max(0, seconds)),
                    format: .time(pattern: timing.usesHours ? .hourMinuteSecond : .minuteSecond)
                )
            } else {
                Text(timerInterval: timing.interval, countsDown: true, showsHours: timing.usesHours)
                    .multilineTextAlignment(.leading)
            }
        }
        .font(.system(compact ? .title3 : .largeTitle, design: .rounded, weight: .semibold).monospacedDigit())
        .lineLimit(1).minimumScaleFactor(0.52)
        .frame(maxWidth: .infinity, alignment: .leading)

        Group {
            if timing.pausedSeconds != nil {
                ProgressView(value: timing.clampedPausedProgress)
            } else {
                ProgressView(timerInterval: timing.interval, countsDown: false)
            }
        }
        .progressViewStyle(.linear).labelsHidden().tint(accent)
        .accessibilityHidden(true)
        if !compact {
            HStack(spacing: 6) {
                Button(intent: ToggleFocusTimerIntent()) {
                    Label(timing.pausedSeconds == nil ? "Pause" : "Resume",
                          systemImage: timing.pausedSeconds == nil ? "pause.fill" : "play.fill")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(accent.opacity(0.18), in: Capsule())
                        .foregroundStyle(accent)
                }
                .buttonStyle(.plain)
                Spacer(minLength: 0)
                if timing.pausedSeconds == nil {
                    Text(timing.interval.upperBound, style: .time)
                        .font(.caption2.monospacedDigit().weight(.medium))
                        .foregroundStyle(.primary.opacity(0.72))
                }
            }
            .lineLimit(1).minimumScaleFactor(0.7)
        }
    }

    private var prompt: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(moment.timing == nil ? "Choose a reminder" : "Time’s up")
                .font(.system(compact ? .subheadline : .title3, design: .rounded, weight: .semibold))
                .lineLimit(2).minimumScaleFactor(0.72)
            if !compact {
                HStack(spacing: 4) {
                    Text(moment.timing == nil ? "Open list" : "Open timer")
                    Image(systemName: "arrow.up.right").accessibilityHidden(true)
                }
                .font(.caption.weight(.medium)).foregroundStyle(accent)
                .lineLimit(1).minimumScaleFactor(0.72)
            }
        }
    }

    var body: some View {
        Group {
            if family == .accessoryCircular {
                Gauge(value: moment.completionFraction) {
                    Image(systemName: symbol)
                } currentValueLabel: {
                    Image(systemName: symbol).font(.caption.bold())
                }
                .gaugeStyle(.accessoryCircularCapacity)
                .widgetAccentable()
                .privacySensitive()
            } else if family == .accessoryInline {
                Label(moment.inlineStatus, systemImage: symbol)
                    .privacySensitive()
            } else if hidden {
                Label("Meeker Focus", systemImage: "timer")
                    .font(.caption.bold())
            } else {
                VStack(alignment: .leading, spacing: compact ? 2 : 7) {
                    heading
                    if !compact { Spacer(minLength: 0) }
                    if let timing = moment.timing, moment.phase != .finished {
                        countdown(timing)
                    } else {
                        prompt
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .privacySensitive()
            }
        }
        .dynamicTypeSize(...(compact ? DynamicTypeSize.large : .xxLarge))
        .widgetURL(hidden ? FocusActivityState.destination : moment.destination)
    }
}
