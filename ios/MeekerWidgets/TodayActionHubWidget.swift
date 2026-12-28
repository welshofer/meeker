import AppIntents
import MeekerCore
import SwiftUI
import WidgetKit

/// A glance at confirmed tasks and calendar events, with a shortcut into Capture.
struct TodayActionHubWidget: Widget {
    let kind: String = "MeekerTodayHubWidget"

    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: kind,
            intent: TodayWidgetConfigurationIntent.self,
            provider: MeekerConfigurableTimelineProvider()
        ) { entry in
            TodayActionHubView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Meeker Today")
        .description("See upcoming events, check off tasks, customize by tag or priority, and start a voice capture.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .systemExtraLarge])
    }
}

private struct TodayActionHubView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorScheme) private var appearance
    @Environment(\.widgetRenderingMode) private var renderingMode
    @Environment(\.showsWidgetContainerBackground) private var showsBackground
    let entry: MeekerWidgetEntry

    private var surface: WidgetSurfaceProfile {
        WidgetSurfaceProfile(isFullColor: renderingMode == .fullColor, showsBackground: showsBackground)
    }

    private var ink: Color { appearance == .dark ? .orange : WidgetPalette.amber }
    private var detail: Color { appearance == .dark ? Color(white: 0.79) : Color(white: 0.34) }
    private var positive: Color { appearance == .dark ? .mint : Color(red: 0.02, green: 0.37, blue: 0.26) }
    private var warning: Color {
        appearance == .dark ? Color(red: 1, green: 0.57, blue: 0.49) : Color(red: 0.67, green: 0.13, blue: 0.10)
    }

    private var displayedItems: [WidgetAgenda.Task] { entry.agendaTasks }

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

    private var microphone: some View {
        Link(destination: URL(string: "meeker://capture?autostart=true")!) {
            Image(systemName: "mic.fill")
                .font(.caption.weight(.bold))
                .foregroundStyle(surface.usesTranslucentAccentFill ? Color.primary : Color.white)
                .frame(width: 30, height: 30)
                .background(WidgetPalette.amber.opacity(surface.primaryFillOpacity), in: Circle())
                .overlay {
                    if surface.usesTranslucentAccentFill {
                        Circle().strokeBorder(.primary.opacity(0.35), lineWidth: 1)
                    }
                }
                .widgetAccentable()
        }
        .accessibilityLabel("Capture a thought")
    }

    private var filterButton: some View {
        Button(intent: CycleWidgetFilterIntent()) {
            HStack(spacing: 3) {
                Image(systemName: "line.3.horizontal.decrease").imageScale(.small)
                Text(entry.filter.label)
            }
            .font(.caption.weight(.semibold))
            .lineLimit(1).minimumScaleFactor(0.8)
            .padding(.horizontal, 7)
            .frame(minHeight: 30)
            .background(Color.primary.opacity(0.08), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Showing \(entry.filter.label)")
        .accessibilityHint(entry.filter == .today ? "Show all tasks" : "Show today’s tasks")
    }

    private var heading: some View {
        HStack(spacing: 5) {
            Label(family == .systemSmall ? entry.filter.label : "Tasks", systemImage: "checklist")
                .font(.caption.bold())
                .foregroundStyle(ink)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .widgetAccentable()
            if let badge = entry.focusBadge, family != .systemSmall {
                Label(badge, systemImage: "moon.fill")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.primary.opacity(0.08), in: Capsule())
                    .lineLimit(1)
                    .widgetAccentable()
            }
        }
    }

    private var scheduleColumn: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(entry.date, format: .dateTime.weekday(.wide).month().day())
                .font(.title2.bold())
                .lineLimit(1).minimumScaleFactor(0.75)
                .widgetAccentable()
            if entry.schedule.isEmpty {
                Label("No upcoming events", systemImage: "calendar.badge.checkmark")
                    .foregroundStyle(detail)
                Spacer(minLength: 0)
            } else {
                ViewThatFits(in: .vertical) {
                    events(limit: 4)
                    events(limit: 3)
                    events(limit: 2)
                    events(limit: 1)
                }
                .frame(maxHeight: .infinity, alignment: .topLeading)
            }
            Link("Open Today", destination: URL(string: "meeker://today")!)
                .font(.subheadline.bold()).foregroundStyle(ink)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func events(limit: Int) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(entry.schedule.prefix(limit)) { event in
                eventLink(event, banner: false)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func eventLink(_ event: WidgetAgenda.Event, banner: Bool) -> some View {
        let active = event.start <= entry.date && event.item.allDay != true
        let tint = event.colorHex.flatMap(WidgetPalette.color(hex:)) ?? WidgetPalette.cobalt
        return Link(destination: event.todayWidgetLink) {
            HStack(spacing: 9) {
                if banner {
                    Image(systemName: "calendar")
                        .font(.caption.bold())
                        .foregroundStyle(.white)
                        .frame(width: 26, height: 26)
                        .background(tint, in: RoundedRectangle(cornerRadius: 7))
                } else {
                    Capsule().fill(active ? positive : tint)
                        .frame(width: 4, height: 36).widgetAccentable()
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(event.item.title)
                        .font(banner ? .caption.weight(.semibold) : .headline)
                        .foregroundStyle(.primary)
                    Text(WidgetTiming.schedule(event, at: entry.date))
                        .font(banner ? .caption2.monospacedDigit() : .caption.monospacedDigit())
                        .foregroundStyle(active ? positive : detail)
                        .minimumScaleFactor(0.84)
                }
                .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.plain)
        .privacySensitive()
    }

    private var smallView: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 4) {
                heading
                Spacer(minLength: 0)
                microphone
            }
            if let first = displayedItems.first {
                let due = WidgetTiming.deadline(first.dueDate, at: entry.date)
                VStack(alignment: .leading, spacing: 2) {
                    taskTitle(first, small: true)
                    if let due {
                        dueLabel(due)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(first.accessibilitySummary(due: due, includeMetadata: false))
                .privacySensitive()
                Spacer(minLength: 0)
                completeButton(for: first) {
                    Label("Complete", systemImage: "checkmark.circle")
                        .font(.caption2.weight(.semibold))
                        .lineLimit(1).minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity, minHeight: 30)
                        .background(WidgetPalette.sage.opacity(0.15), in: Capsule())
                        .foregroundStyle(positive)
                }
                .accessibilityLabel("Complete \(first.title)")
                .privacySensitive()
            } else {
                Spacer(minLength: 0)
                emptyMessage
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var emptyMessage: some View {
        Text(entry.filter == .all ? "No open tasks" : "No tasks today")
            .font(.subheadline.weight(.semibold))
            .lineLimit(2)
    }

    private var mediumView: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 6) {
                heading
                Text(entry.date, format: .dateTime.month(.abbreviated).day())
                    .font(.subheadline.bold()).lineLimit(1).minimumScaleFactor(0.8)
                if entry.snapshot.overdueTasksCount > 0 {
                    Text("\(entry.snapshot.overdueTasksCount) overdue")
                        .font(.caption2.bold())
                        .foregroundStyle(warning)
                        .lineLimit(1).minimumScaleFactor(0.8)
                        .privacySensitive()
                }
                Spacer(minLength: 0)
                HStack(spacing: 6) {
                    microphone
                    filterButton
                }
            }
            .frame(width: typeSize > .large ? 116 : 104, alignment: .leading)
            Divider()
            if displayedItems.isEmpty {
                emptyMessage.frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ViewThatFits(in: .vertical) {
                    tasks(limit: 3, compact: true)
                    tasks(limit: 2, compact: true)
                    tasks(limit: 1, compact: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var largeView: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                heading
                Spacer()
                filterButton
                microphone
            }
            if family != .systemExtraLarge, entry.showCalendarBanner, let event = entry.schedule.first {
                eventLink(event, banner: true)
                    .padding(7)
                    .background(WidgetPalette.cobalt.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
            }
            if let nudge = entry.topStudyNudge,
               let url = URL(string: "meeker://projects?id=\(nudge.actionItemId)") {
                Link(destination: url) {
                    HStack(spacing: 6) {
                        Image(systemName: "graduationcap.fill")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.teal)
                            .widgetAccentable()
                        VStack(alignment: .leading, spacing: 1) {
                            Text(nudge.collectionName ?? nudge.projectTitle)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.primary)
                            Text(nudge.headline)
                                .font(.caption2)
                                .foregroundStyle(detail)
                        }
                        .lineLimit(1)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(detail)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(Color.teal.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)
                .privacySensitive()
            }
            if displayedItems.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: entry.snapshot.completedTodayCount > 0 ? "checkmark.seal.fill" : "sun.max")
                        .font(.title)
                        .foregroundStyle(positive)
                        .accessibilityHidden(true)
                    emptyMessage
                    if entry.filter == .today && entry.snapshot.openTasksCount > 0 {
                        Text("Choose All to see later tasks.")
                            .font(.caption).foregroundStyle(detail)
                    }
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .privacySensitive()
            } else {
                ViewThatFits(in: .vertical) {
                    tasks(limit: 5)
                    tasks(limit: 4)
                    tasks(limit: 3)
                    tasks(limit: 2)
                    tasks(limit: 1)
                }
                .frame(maxHeight: .infinity, alignment: .topLeading)
            }
            progress
        }
    }

    private var progress: some View {
        let count = entry.filter == .today ? entry.visibleTaskCount : entry.snapshot.openTasksCount
        let done = entry.snapshot.completedTodayCount
        let overdue = entry.snapshot.overdueTasksCount
        let countLabel = (entry.filter == .today && entry.visibleTaskCount != entry.snapshot.openTasksCount)
            ? "\(count) today"
            : "\(count) open"
        return VStack(spacing: 4) {
            if count + done > 0 {
                ProgressView(value: Double(done), total: Double(count + done))
                    .tint(count == 0 ? positive : ink)
            }
            HStack {
                Text("\(countLabel) · \(done) done").foregroundStyle(detail)
                Spacer(minLength: 2)
                if overdue > 0 {
                    Label("\(overdue) overdue", systemImage: "exclamationmark.circle.fill")
                        .fontWeight(.semibold)
                        .foregroundStyle(warning)
                }
            }
            .font(.caption2).lineLimit(1).minimumScaleFactor(0.8)
        }
        .privacySensitive()
    }

    @ViewBuilder
    private func completeButton<LabelView: View>(
        for item: WidgetAgenda.Task,
        @ViewBuilder label: () -> LabelView
    ) -> some View {
        if item.isNativeApple, let reminderId = item.appleReminderId {
            Button(intent: ToggleAppleReminderCompletionIntent(reminderId: reminderId), label: label)
                .buttonStyle(.plain)
        } else {
            Button(intent: ToggleTaskCompletionIntent(itemId: item.id), label: label)
                .buttonStyle(.plain)
        }
    }

    @ViewBuilder
    private func snoozeButton<LabelView: View>(
        for item: WidgetAgenda.Task,
        @ViewBuilder label: () -> LabelView
    ) -> some View {
        if item.isNativeApple, let reminderId = item.appleReminderId {
            Button(intent: SnoozeAppleReminderIntent(reminderId: reminderId), label: label)
                .buttonStyle(.plain)
        } else {
            Button(intent: SnoozeTaskIntent(itemId: item.id), label: label)
                .buttonStyle(.plain)
        }
    }

    private func tasks(limit: Int, compact: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: compact ? 5 : 6) {
            ForEach(displayedItems.prefix(limit)) { item in
                interactiveRow(item, compact: compact)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func taskTitle(_ item: WidgetAgenda.Task, small: Bool = false) -> some View {
        HStack(spacing: 4) {
            if item.priority == .urgent {
                Image(systemName: "flame.fill")
                    .font(.caption2)
                    .foregroundStyle(warning)
                    .accessibilityLabel("Urgent priority")
            } else if item.priority == .high {
                Image(systemName: "exclamationmark")
                    .font(.caption2.bold())
                    .foregroundStyle(ink)
                    .accessibilityLabel("High priority")
            }
            if item.pinned && (!small || typeSize <= .large) {
                Image(systemName: "pin.fill")
                    .font(.caption2)
                    .foregroundStyle(ink)
                    .accessibilityLabel("Pinned")
            }
            Text(item.title)
                .font(small ? .subheadline.weight(.semibold) : .caption.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(small && typeSize <= .large ? 2 : 1)
                .minimumScaleFactor(0.8)
        }
    }

    private func dueLabel(_ due: WidgetTiming.Deadline) -> some View {
        HStack(spacing: 3) {
            if due.overdue { Image(systemName: "exclamationmark.circle.fill") }
            Text(due.text).lineLimit(1).minimumScaleFactor(0.84)
        }
        .font(.caption2.monospacedDigit())
        .foregroundStyle(due.overdue ? warning : detail)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(due.overdue ? "Overdue, \(due.text)" : "Due \(due.text)")
    }

    private func interactiveRow(_ item: WidgetAgenda.Task, compact: Bool) -> some View {
        let due = WidgetTiming.deadline(item.dueDate, at: entry.date)
        let circleTint = item.listColorHex.flatMap(WidgetPalette.color(hex:)) ?? (due?.overdue == true ? warning : ink)
        return HStack(spacing: 6) {
            completeButton(for: item) {
                Image(systemName: "circle")
                    .font(.body)
                    .frame(width: 26, height: 30)
                    .foregroundStyle(circleTint)
            }
            .accessibilityLabel("Complete \(item.title)")

            Link(destination: item.todayWidgetLink) {
                VStack(alignment: .leading, spacing: 1) {
                    taskTitle(item)
                    if !compact {
                        HStack(spacing: 5) {
                            if let due { dueLabel(due).layoutPriority(1) }
                            if item.recurrence != nil {
                                Image(systemName: "repeat")
                                    .font(.caption2)
                                    .foregroundStyle(positive)
                                    .accessibilityLabel("Repeating")
                            }
                            if let tag = item.tags.first, !tag.isEmpty {
                                Text("#\(tag)").font(.caption2).foregroundStyle(detail).lineLimit(1)
                            } else if let listName = item.listName, !listName.isEmpty {
                                Text(due == nil ? listName : "· \(listName)")
                                    .font(.caption2)
                                    .foregroundStyle(detail)
                                    .lineLimit(1)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .accessibilityElement(children: .ignore)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(item.accessibilitySummary(due: due, includeMetadata: !compact))

            if !compact {
                snoozeButton(for: item) {
                    Image(systemName: "clock.arrow.circlepath")
                        .foregroundStyle(detail)
                        .frame(width: 28, height: 28)
                        .background(Color.primary.opacity(0.06), in: Circle())
                }
                .accessibilityLabel("Snooze \(item.title) by 1 day")
                if item.canPin {
                    Button(intent: TogglePinActionIntent(itemId: item.id)) {
                        Image(systemName: item.pinned ? "pin.fill" : "pin")
                            .foregroundStyle(item.pinned ? ink : detail)
                            .frame(width: 28, height: 28)
                            .background(Color.primary.opacity(0.06), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(item.pinned ? "Unpin \(item.title)" : "Pin \(item.title)")
                }
            }
        }
        .font(.caption.weight(.semibold))
        .privacySensitive()
    }
}
