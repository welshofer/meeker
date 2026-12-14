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
            .accessibilityLabel("Meeker Voice Capture, \(entry.snapshot.openTasksCount) open tasks, \(entry.snapshot.overdueTasksCount) overdue")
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
                if let evt = entry.snapshot.nextEvent {
                    Text(evt.title)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                    if let label = evt.formattedScheduleLabel {
                        Text(label)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                } else if let task = entry.snapshot.topTasks.first {
                    Text(task.title)
                        .font(.caption.weight(.semibold))
                        .lineLimit(2)
                } else {
                    Text("Tap to capture a thought")
                        .font(.caption)
                }
            }
            .accessibilityElement(children: .combine)
            .widgetURL(URL(string: entry.snapshot.overdueTasksCount > 0 ? "meeker://today?bucket=tasks" : "meeker://today"))

        default:
            if entry.snapshot.overdueTasksCount > 0 {
                Label("Meeker · \(entry.snapshot.overdueTasksCount) overdue · \(entry.snapshot.openTasksCount) open", systemImage: "exclamationmark.circle.fill")
                    .accessibilityLabel("Meeker: \(entry.snapshot.overdueTasksCount) overdue tasks, \(entry.snapshot.openTasksCount) open")
                    .widgetURL(URL(string: "meeker://today?bucket=tasks"))
            } else if let evt = entry.snapshot.nextEvent {
                Label("\(evt.title) · \(entry.snapshot.openTasksCount) tasks", systemImage: "sparkles")
                    .accessibilityLabel("Next event: \(evt.title), \(entry.snapshot.openTasksCount) open tasks")
                    .widgetURL(URL(string: "meeker://today?bucket=events"))
            } else if entry.snapshot.pendingApprovalsCount > 0 {
                Label("Meeker · \(entry.snapshot.pendingApprovalsCount) to review", systemImage: "checklist")
                    .accessibilityLabel("Meeker: \(entry.snapshot.pendingApprovalsCount) pending items to review")
                    .widgetURL(URL(string: "meeker://today?bucket=review"))
            } else {
                Label("Meeker · Tap to capture", systemImage: "mic.fill")
                    .accessibilityLabel("Start Meeker voice capture")
                    .widgetURL(URL(string: "meeker://capture?autostart=true"))
            }
        }
    }
}
