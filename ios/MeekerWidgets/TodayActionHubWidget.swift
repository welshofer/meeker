import AppIntents
import MeekerCore
import SwiftUI
import WidgetKit

/// A glance at confirmed tasks and calendar events, with a shortcut into Capture.
struct TodayActionHubWidget: Widget {
    let kind: String = "MeekerTodayHubWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: MeekerTimelineProvider()) { entry in
            TodayActionHubView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Meeker Today")
        .description("See upcoming events, check off tasks and start a voice capture.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .systemExtraLarge])
    }
}

private struct TodayActionHubView: View {
    @Environment(\.widgetFamily) private var family
    let entry: MeekerWidgetEntry

    private var displayedItems: [ActionItem] { entry.tasks }

    private var bucketDeepLink: URL {
        if family == .systemSmall, let item = displayedItems.first { return item.todayWidgetLink }
        return URL(string: "meeker://today")!
    }

    var body: some View {
        Group {
            switch family {
            case .systemSmall:
                smallView
            case .systemMedium:
                mediumView
            case .systemExtraLarge:
                HStack(spacing: 20) {
                    scheduleColumn
                    Divider()
                    largeView
                }
            default:
                largeView
            }
        }
        .widgetURL(bucketDeepLink)
    }

    private var scheduleColumn: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(entry.date, format: .dateTime.weekday(.wide).month().day())
                .font(.title2.bold())
                .widgetAccentable()
            if entry.schedule.isEmpty {
                Label("No upcoming events", systemImage: "calendar.badge.checkmark")
                    .foregroundStyle(.secondary)
            }
            ForEach(entry.schedule) { event in
                Link(destination: event.item.todayWidgetLink) {
                    HStack(spacing: 10) {
                        Capsule().fill(WidgetPalette.cobalt).frame(width: 4, height: 36)
                            .widgetAccentable()
                        VStack(alignment: .leading, spacing: 2) {
                            Text(event.item.title).font(.headline).lineLimit(1).privacySensitive()
                            if event.start <= entry.date && event.item.allDay != true {
                                Text("Now · Ends \(event.end, style: .time)")
                                    .foregroundStyle(WidgetPalette.sage)
                            } else if event.item.allDay == true {
                                Text("All day · \(event.start, style: .date)")
                            } else {
                                Text(event.start, format: .dateTime.month().day().hour().minute())
                            }
                        }
                        .font(.caption.monospacedDigit())
                        .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            Spacer(minLength: 0)
            Link("Open Today", destination: URL(string: "meeker://today")!)
                .font(.subheadline.bold()).foregroundStyle(WidgetPalette.amber)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: - Small Widget

    private var smallView: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Today", systemImage: "calendar")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(WidgetPalette.amber)
                Spacer()
                Link(destination: URL(string: "meeker://capture?autostart=true")!) {
                    Image(systemName: "mic.fill")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(width: 26, height: 26)
                        .background(WidgetPalette.amber, in: Circle())
                }
            }

            if let first = displayedItems.first {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 4) {
                        if first.effectivePriority == .urgent {
                            Image(systemName: "flame.fill")
                                .font(.caption2)
                                .foregroundStyle(.red)
                        } else if first.effectivePriority == .high {
                            Image(systemName: "exclamationmark.circle.fill")
                                .font(.caption2)
                                .foregroundStyle(WidgetPalette.amber)
                        }
                        Text(first.title).privacySensitive()
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(2)
                    }
                    if let sched = first.formattedScheduleLabel {
                        let overdue = first.kind == .task && (ReminderDay.dayKey(first.dueDate).map { $0 < DateFormatting.ymdString(entry.date) } ?? false)
                        Text(overdue ? "Overdue · \(sched)" : sched)
                            .font(.caption2)
                            .foregroundStyle(overdue ? .red : .secondary)
                    }
                }
                Spacer(minLength: 2)
                Button(intent: ToggleTaskCompletionIntent(itemId: first.id)) {
                    Label("Complete", systemImage: "checkmark.circle")
                        .font(.caption2.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(WidgetPalette.sage.opacity(0.18), in: Capsule())
                        .foregroundStyle(WidgetPalette.sage)
                }
                .buttonStyle(.plain)
            } else {
                Spacer()
                Text(entry.filter == .all ? "No open tasks" : "No tasks today")
                    .font(.headline)
                Text("Tap the mic to capture a thought")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: - Medium Widget

    private var mediumView: some View {
        HStack(spacing: 12) {
            // Left summary & quick actions column
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 4) {
                    Image(systemName: "calendar")
                        .foregroundStyle(WidgetPalette.amber)
                    Text("Today")
                        .font(.caption.weight(.bold))
                    if entry.snapshot.overdueTasksCount > 0 {
                        Text("\(entry.snapshot.overdueTasksCount)!")
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.red.opacity(0.18), in: Capsule())
                            .foregroundStyle(.red)
                    }
                }

                Text(entry.date.formatted(.dateTime.weekday(.wide).month().day()))
                    .font(.caption.weight(.semibold))
                    .lineLimit(3)
                    .foregroundStyle(.primary)

                Spacer(minLength: 0)

                HStack(spacing: 6) {
                    Link(destination: URL(string: "meeker://capture?autostart=true")!) {
                        Label("Speak", systemImage: "mic.fill")
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(WidgetPalette.amber, in: Capsule())
                            .foregroundStyle(.white)
                    }

                    Button(intent: CycleWidgetFilterIntent()) {
                        Text(entry.filter.label)
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .background(Color.primary.opacity(0.08), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(maxWidth: 126, maxHeight: .infinity, alignment: .topLeading)

            Divider()

            // Right interactive action rows
            VStack(alignment: .leading, spacing: 7) {
                if displayedItems.isEmpty {
                    Spacer()
                    Text(entry.filter == .all ? "No open tasks" : "No tasks today")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                } else {
                    ForEach(displayedItems.prefix(3)) { item in
                        interactiveRow(item, compact: true)
                    }
                    Spacer(minLength: 0)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    // MARK: - Large Widget

    private var largeView: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Command header bar
            HStack(spacing: 8) {
                Label("Today", systemImage: "calendar")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(WidgetPalette.amber)

                Spacer()

                Button(intent: CycleWidgetFilterIntent()) {
                    Text(entry.filter.label)
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(Color.primary.opacity(0.08), in: Capsule())
                }
                .buttonStyle(.plain)

                Link(destination: URL(string: "meeker://capture?autostart=true")!) {
                    Image(systemName: "mic.fill")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(width: 28, height: 28)
                        .background(WidgetPalette.amber, in: Circle())
                }
            }

            // Next Event Banner
            if family != .systemExtraLarge, let nextEvt = entry.snapshot.nextEvent {
                HStack(spacing: 8) {
                    Link(destination: nextEvt.todayWidgetLink) {
                        HStack(spacing: 8) {
                            Image(systemName: "calendar")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.white)
                                .frame(width: 24, height: 24)
                                .background(WidgetPalette.cobalt, in: RoundedRectangle(cornerRadius: 6))
                            VStack(alignment: .leading, spacing: 1) {
                                Text(nextEvt.title).privacySensitive()
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                if let label = nextEvt.formattedScheduleLabel {
                                    Text(label)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    Spacer()
                }
                .padding(8)
                .background(WidgetPalette.cobalt.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
            }

            // Interactive action list
            VStack(alignment: .leading, spacing: 8) {
                if displayedItems.isEmpty {
                    Text("No tasks in this view. Tap the mic to capture a thought.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.top, 12)
                } else {
                    ForEach(displayedItems.prefix(5)) { item in
                        interactiveRow(item, compact: false)
                    }
                }
            }

            Spacer(minLength: 0)

            let totalTodayTasks = entry.snapshot.openTasksCount + entry.snapshot.completedTodayCount
            VStack(spacing: 5) {
                if totalTodayTasks > 0 {
                    ProgressView(value: Double(entry.snapshot.completedTodayCount), total: Double(totalTodayTasks))
                        .tint(entry.snapshot.completedTodayCount >= totalTodayTasks ? WidgetPalette.sage : WidgetPalette.amber)
                }
                HStack {
                    Text("\(entry.snapshot.openTasksCount) open · \(entry.snapshot.completedTodayCount) done")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if entry.snapshot.overdueTasksCount > 0 {
                        Label("\(entry.snapshot.overdueTasksCount) overdue", systemImage: "exclamationmark.circle.fill")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.red)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func interactiveRow(_ item: ActionItem, compact: Bool) -> some View {
        let isOverdue: Bool = {
            guard item.kind == .task, item.status != .completed, let due = ReminderDay.dayKey(item.dueDate) else { return false }
            return due < DateFormatting.ymdString(entry.date)
        }()

        HStack(spacing: 8) {
            Button(intent: ToggleTaskCompletionIntent(itemId: item.id)) {
                Image(systemName: "circle")
                    .font(.subheadline)
                    .foregroundStyle(isOverdue ? Color.red : WidgetPalette.amber)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Complete \(item.title)")
            .privacySensitive()

            Link(destination: item.todayWidgetLink) {
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 4) {
                        if item.effectivePriority == .urgent {
                            Image(systemName: "flame.fill")
                                .font(.system(size: 9))
                                .foregroundStyle(.red)
                        } else if item.effectivePriority == .high {
                            Image(systemName: "exclamationmark")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(WidgetPalette.amber)
                        }
                        if item.pinned == true {
                            Image(systemName: "pin.fill")
                                .font(.system(size: 8))
                                .foregroundStyle(WidgetPalette.amber)
                        }
                        Text(item.title).privacySensitive()
                            .font(.caption.weight(.medium))
                            .lineLimit(1)
                    }
                    if !compact {
                        HStack(spacing: 5) {
                            if let sub = item.formattedScheduleLabel {
                                Text(isOverdue ? "Overdue · \(sub)" : sub)
                                    .font(.caption2)
                                    .foregroundStyle(isOverdue ? .red : .secondary)
                            }
                            if item.recurrence != nil {
                                Image(systemName: "repeat")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(WidgetPalette.sage)
                            }
                            if let tag = item.tags?.first, !tag.isEmpty {
                                Text("#\(tag)").privacySensitive()
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(WidgetPalette.cobalt)
                            }
                        }
                    }
                }
            }

            Spacer(minLength: 4)

            if !compact {
                Button(intent: SnoozeTaskIntent(itemId: item.id)) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                        .background(Color.primary.opacity(0.06), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Snooze \(item.title) by 1 day")
                .privacySensitive()

                Button(intent: TogglePinActionIntent(itemId: item.id)) {
                    Image(systemName: item.pinned == true ? "pin.fill" : "pin")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(item.pinned == true ? WidgetPalette.amber : .secondary)
                        .frame(width: 22, height: 22)
                        .background(Color.primary.opacity(0.06), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(item.pinned == true ? "Unpin \(item.title)" : "Pin \(item.title)")
                .privacySensitive()
            }
        }
    }
}
