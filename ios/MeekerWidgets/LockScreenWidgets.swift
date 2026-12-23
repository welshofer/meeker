import MeekerCore
import SwiftUI
import WidgetKit

/// Lock Screen Accessory Widgets (Circular, Rectangular, Inline).
struct MeekerLockScreenWidget: Widget {
    let kind: String = "MeekerLockScreenWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: MeekerTimelineProvider()) { entry in
            LockScreenWidgetView(entry: entry)
                .containerBackground(.clear, for: .widget)
        }
        .configurationDisplayName("Meeker Lock Screen")
        .description("1-tap voice capture and next agenda item right on your Lock Screen.")
        .supportedFamilies([.accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}

private struct LockScreenWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: MeekerWidgetEntry

    var body: some View {
        switch family {
        case .accessoryCircular:
            let total = max(1, entry.snapshot.openTasksCount + entry.snapshot.completedTodayCount)
            let progress = Double(entry.snapshot.completedTodayCount) / Double(total)
            Gauge(value: progress) {
                Image(systemName: "mic.fill")
            } currentValueLabel: {
                Image(systemName: entry.snapshot.overdueTasksCount > 0 ? "exclamationmark.circle.fill" : "mic.fill")
                    .font(.body.weight(.semibold))
            }
            .gaugeStyle(.accessoryCircularCapacity)
            .widgetAccentable()
            .accessibilityLabel("Meeker Voice Capture, \(entry.snapshot.openTasksCount) open tasks, \(entry.snapshot.overdueTasksCount) overdue")
            .privacySensitive()
            .widgetURL(URL(string: "meeker://capture?autostart=true"))

        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Image(systemName: "sparkles")
                    Text("MEEKER")
                        .font(.caption2.weight(.bold))
                    Spacer()
                    if entry.snapshot.overdueTasksCount > 0 {
                        Text("\(entry.snapshot.overdueTasksCount) overdue")
                            .font(.caption2.weight(.bold))
                    } else {
                        Text("\(entry.snapshot.openTasksCount) open")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .widgetAccentable()
                if let event = entry.schedule.first {
                    Text(event.item.title).privacySensitive()
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                    Text(WidgetTiming.schedule(event, at: entry.date))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .privacySensitive()
                } else if let task = entry.agendaTasks.first {
                    Text(task.title).privacySensitive()
                        .font(.caption.weight(.semibold))
                        .lineLimit(2)
                } else if let task = entry.snapshot.topTasks.first {
                    Text(task.title).privacySensitive()
                        .font(.caption.weight(.semibold))
                        .lineLimit(2)
                } else {
                    Text("Tap to speak")
                        .font(.caption)
                }
            }
            .accessibilityElement(children: .combine)
            .privacySensitive()
            .widgetURL(entry.primaryLockScreenDestination ?? URL(string: "meeker://capture?autostart=true"))

        default:
            if entry.snapshot.overdueTasksCount > 0 {
                Label("Meeker · \(entry.snapshot.overdueTasksCount) overdue · \(entry.snapshot.openTasksCount) open", systemImage: "exclamationmark.circle.fill")
                    .accessibilityLabel("Meeker: \(entry.snapshot.overdueTasksCount) overdue tasks, \(entry.snapshot.openTasksCount) open")
                    .privacySensitive()
                    .widgetURL(URL(string: "meeker://today?bucket=tasks"))
            } else if let event = entry.schedule.first {
                Label("\(event.item.title) · \(entry.snapshot.openTasksCount) tasks", systemImage: "sparkles")
                    .accessibilityLabel("Next event: \(event.item.title), \(entry.snapshot.openTasksCount) open tasks")
                    .privacySensitive()
                    .widgetURL(event.todayWidgetLink)
            } else {
                Label("Meeker · Tap to speak", systemImage: "mic.fill")
                    .accessibilityLabel("Start Meeker voice capture")
                    .widgetURL(URL(string: "meeker://capture?autostart=true"))
            }
        }
    }
}
