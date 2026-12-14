import AppIntents
import MeekerCore
import SwiftUI
import WidgetKit

/// Interactive Home Screen Action Hub (Small, Medium, Large).
/// Users can check off tasks, approve pending AI-extracted items, switch Review/Today/All filters,
/// cycle Autonomy Mode, or launch instant voice capture straight from the Home Screen.
struct TodayActionHubWidget: Widget {
    let kind: String = "MeekerTodayHubWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: MeekerTimelineProvider()) { entry in
            TodayActionHubView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Meeker Action Hub")
        .description("Approve captured actions, check off tasks, and launch instant voice brain dumps.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

private struct TodayActionHubView: View {
    @Environment(\.widgetFamily) private var family
    let entry: MeekerWidgetEntry

    private var displayedItems: [ActionItem] {
        switch entry.filter {
        case .pending:
            return entry.snapshot.pendingApprovals.isEmpty ? entry.snapshot.topTasks : entry.snapshot.pendingApprovals
        case .today:
            return entry.snapshot.topTasks
        case .all:
            return entry.allItems.filter { $0.status != .completed }
        }
    }

    private var bucketDeepLink: URL {
        switch entry.filter {
        case .pending:
            return URL(string: "meeker://today?bucket=review")!
        case .today:
            return URL(string: "meeker://today?bucket=tasks")!
        case .all:
            return URL(string: "meeker://today")!
        }
    }

    var body: some View {
        Group {
            switch family {
            case .systemSmall:
                smallView
            case .systemMedium:
                mediumView
            default:
                largeView
            }
        }
        .widgetURL(bucketDeepLink)
    }

    // MARK: - Small Widget

    private var smallView: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Meeker", systemImage: "sparkles")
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
                        Text(first.title)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(2)
                    }
                    if let sched = first.formattedScheduleLabel {
                        let overdue = first.kind == .task && (first.dueDate.map { $0 < DateFormatting.ymdString(entry.date) } ?? false)
                        Text(overdue ? "Overdue · \(sched)" : sched)
                            .font(.caption2)
                            .foregroundStyle(overdue ? .red : .secondary)
                    }
                }
                Spacer(minLength: 2)
                if first.kind == .task && first.status != .pending {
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
                    Button(intent: ApproveActionIntent(itemId: first.id)) {
                        Label(first.kind == .calendarEvent ? "Schedule" : "Approve", systemImage: "checkmark")
                            .font(.caption2.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .background(WidgetPalette.amber, in: Capsule())
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                }
            } else {
                Spacer()
                Text("All clear")
                    .font(.headline)
                Text("Tap mic to capture a thought")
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
                    Image(systemName: "sparkles")
                        .foregroundStyle(WidgetPalette.amber)
                    Text("Meeker")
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

                Text(entry.snapshot.dailyHeadline)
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
                    Text("No \(entry.filter.label.lowercased()) items")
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
                Label("Meeker", systemImage: "sparkles")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(WidgetPalette.amber)

                Spacer()

                Button(intent: CycleAutonomyModeIntent()) {
                    Label(entry.snapshot.autonomyMode.displayName, systemImage: entry.snapshot.autonomyMode.iconName)
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(WidgetPalette.amber.opacity(0.14), in: Capsule())
                        .foregroundStyle(WidgetPalette.amber)
                }
                .buttonStyle(.plain)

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
            if let nextEvt = entry.snapshot.nextEvent {
                HStack(spacing: 8) {
                    Link(destination: URL(string: "meeker://today?bucket=events")!) {
                        HStack(spacing: 8) {
                            Image(systemName: "calendar")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.white)
                                .frame(width: 24, height: 24)
                                .background(WidgetPalette.cobalt, in: RoundedRectangle(cornerRadius: 6))
                            VStack(alignment: .leading, spacing: 1) {
                                Text(nextEvt.title)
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
                    if nextEvt.status == .pending {
                        Button(intent: ApproveActionIntent(itemId: nextEvt.id)) {
                            Text("Book")
                                .font(.caption2.weight(.bold))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(WidgetPalette.cobalt, in: Capsule())
                                .foregroundStyle(.white)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(8)
                .background(WidgetPalette.cobalt.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
            }

            // Interactive action list
            VStack(alignment: .leading, spacing: 8) {
                if displayedItems.isEmpty {
                    Text("Everything is organized. Tap the mic to capture your next thought.")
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
                    Text("\(entry.snapshot.pendingApprovalsCount) review · \(entry.snapshot.openTasksCount) open · \(entry.snapshot.completedTodayCount) done")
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
            guard item.kind == .task, item.status != .completed, let due = item.dueDate, !due.isEmpty else { return false }
            return due < DateFormatting.ymdString(entry.date)
        }()

        HStack(spacing: 8) {
            if item.kind == .task {
                Button(intent: ToggleTaskCompletionIntent(itemId: item.id)) {
                    Image(systemName: item.status == .completed ? "checkmark.circle.fill" : "circle")
                        .font(.subheadline)
                        .foregroundStyle(item.status == .completed ? WidgetPalette.sage : (isOverdue ? .red : WidgetPalette.amber))
                }
                .buttonStyle(.plain)
            } else {
                Image(systemName: item.kind.iconName)
                    .font(.caption)
                    .foregroundStyle(item.kind == .calendarEvent ? WidgetPalette.cobalt : WidgetPalette.amber)
                    .frame(width: 18)
            }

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
                    Text(item.title)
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
                            Text("#\(tag)")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(WidgetPalette.cobalt)
                        }
                    }
                }
            }

            Spacer(minLength: 4)

            if !compact && item.kind == .task && item.status != .completed {
                Button(intent: SnoozeTaskIntent(itemId: item.id)) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                        .background(Color.primary.opacity(0.06), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Snooze \(item.title) by 1 day")

                Button(intent: TogglePinActionIntent(itemId: item.id)) {
                    Image(systemName: item.pinned == true ? "pin.fill" : "pin")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(item.pinned == true ? WidgetPalette.amber : .secondary)
                        .frame(width: 22, height: 22)
                        .background(Color.primary.opacity(0.06), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(item.pinned == true ? "Unpin \(item.title)" : "Pin \(item.title)")
            }

            if item.status == .pending {
                Button(intent: ApproveActionIntent(itemId: item.id)) {
                    Image(systemName: "checkmark")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(width: 22, height: 22)
                        .background(WidgetPalette.sage, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Approve \(item.title)")
            }
        }
    }
}
