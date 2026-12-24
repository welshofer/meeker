import EventKit
import MeekerCore
import SwiftUI

/// Fetch the visible week together. Paging within it needs no trip to EventKit.
/// A different week, store revision or access state invalidates the request.
struct ScheduleWindow<Content: View>: View {
    let model: MeekerAppModel
    let day: Date
    var allDates = false
    let revision: Int
    @ViewBuilder let content: ([CalendarAgendaEvent], Bool, CalendarNotice) -> Content
    @Environment(\.scenePhase) private var phase
    @State private var snapshot: (interval: DateInterval, events: [CalendarAgendaEvent])?
    @State private var changes = 0
    @State private var status = EKEventStore.authorizationStatus(for: .event)

    private struct Request: Equatable {
        let interval: DateInterval
        let enabled: Bool
        let changes: Int
        let revision: Int
    }

    private var interval: DateInterval {
        let calendar = Calendar.current
        if allDates, let start = calendar.date(byAdding: .day, value: -30, to: day),
           let end = calendar.date(byAdding: .day, value: 61, to: day) {
            return DateInterval(start: start, end: end)
        }
        return calendar.dateInterval(of: .weekOfYear, for: day) ?? DaySchedule(day: day, events: []).interval
    }

    var body: some View {
        let enabled = model.preferences.syncAppleCalendar && status == .fullAccess
        let request = Request(interval: interval, enabled: enabled, changes: changes, revision: revision)
        let loaded = enabled && snapshot?.interval == request.interval
        let rows = CalendarAgendaEvent.merge(actions: model.actionItems,
                                             native: loaded ? snapshot?.events ?? [] : [],
                                             in: allDates ? nil : request.interval)
        VStack(alignment: .leading, spacing: 12) {
            if enabled && allDates {
                let last = request.interval.end.addingTimeInterval(-1)
                Text("All Meeker events and Apple Calendar from \(request.interval.start, format: .dateTime.month().day().year()) to \(last, format: .dateTime.month().day().year())")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            content(rows, enabled && !loaded, CalendarNotice(model: model, status: status, refresh: reload))
        }
        .onReceive(NotificationCenter.default.publisher(for: .EKEventStoreChanged)) { _ in reload() }
        .onChange(of: phase) { _, value in if value == .active { reload() } }
        .onAppear { status = EKEventStore.authorizationStatus(for: .event) }
        .task(id: request) {
            guard request.enabled else { snapshot = nil; return }
            let events = await EventKitBridge.shared.calendarEvents(in: request.interval)
            guard !Task.isCancelled else { return }
            guard EventKitBridge.hasCalendarAuthorization else { reload(); return }
            snapshot = (request.interval, events)
            if !allDates, request.interval.contains(Calendar.current.startOfDay(for: Date())) {
                await model.refreshWidgetCalendarSnapshot()
            }
        }
    }

    private func reload() {
        status = EKEventStore.authorizationStatus(for: .event)
        changes += 1
    }

}

struct CalendarNotice: View {
    let model: MeekerAppModel
    let status: EKAuthorizationStatus
    let refresh: () -> Void

    var body: some View {
        if !model.preferences.syncAppleCalendar || status != .fullAccess { access }
    }

    private var access: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(model.preferences.syncAppleCalendar ? "Apple Calendar needs full access" : "Calendar sync is off",
                  systemImage: "calendar.badge.exclamationmark").font(.subheadline.weight(.medium))
            if status == .denied || status == .restricted {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    Link(MeekerPlatform.openSettingsTitle, destination: url)
                        .frame(minHeight: 44)
                }
            } else {
                Button(model.preferences.syncAppleCalendar ? "Connect Apple Calendar" : "Turn on Calendar sync") {
                    Task {
                        if await EventKitBridge.shared.ensureCalendarAccess(), !model.preferences.syncAppleCalendar {
                            model.updatePreferences { $0.syncAppleCalendar = true }
                        }
                        refresh()
                    }
                }
            }
        }
        .font(.subheadline).padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(MeekerTheme.field, in: RoundedRectangle(cornerRadius: 12))
    }
}

struct ScheduleDatePicker: View {
    @Binding var day: Date
    let today: Date
    @State private var choosing = false

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack {
                dateTitle(wide: true)
                Spacer()
                controls
            }
            HStack {
                dateTitle(wide: false)
                Spacer()
                controls
            }
            VStack(alignment: .leading) { dateTitle(wide: false); controls }
        }
    }

    private func dateTitle(wide: Bool) -> some View {
        Button { choosing = true } label: {
            HStack(spacing: 6) {
                if wide {
                    Text(day, format: .dateTime.weekday(.wide).month(.wide).day().year()).font(.title.bold())
                } else {
                    Text(day, format: .dateTime.weekday().month().day()).font(.title3.bold())
                }
                Image(systemName: "chevron.down").font(.caption.bold()).foregroundStyle(MeekerTheme.amber)
            }.fixedSize().frame(minHeight: 44)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Choose day, \(day.formatted(date: .complete, time: .omitted))")
        .popover(isPresented: $choosing) {
            DatePicker("Choose day", selection: $day, displayedComponents: .date)
                .datePickerStyle(.graphical).padding().frame(minWidth: 330)
                .onChange(of: day) { choosing = false }
                .presentationCompactAdaptation(.popover)
        }
    }

    private var controls: some View {
        HStack(spacing: 0) {
            step(-1)
            Button("Today") { day = today }.font(.body.weight(.medium)).frame(minHeight: 44)
            step(1)
        }.fixedSize()
    }

    private func step(_ count: Int) -> some View {
        Button { day = Calendar.current.date(byAdding: .day, value: count, to: day) ?? today } label: {
            Image(systemName: count < 0 ? "chevron.left" : "chevron.right").frame(width: 44, height: 44)
        }.accessibilityLabel(count < 0 ? "Previous day" : "Next day")
    }
}

extension CalendarAgendaEvent {
    var tint: Color { colorHex.map(Color.init(meekerHex:)) ?? MeekerTheme.amber }
}

struct ScheduleWeek: View {
    @Binding var day: Date
    let events: [CalendarAgendaEvent]
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let calendar = Calendar.current
        let first = calendar.dateInterval(of: .weekOfYear, for: day)?.start ?? day
        HStack(spacing: 0) {
            ForEach(0..<7, id: \.self) { index in
                if let date = calendar.date(byAdding: .day, value: index, to: first) {
                    weekday(date, calendar: calendar)
                }
            }
        }
        .padding(.vertical, 6)
        .background(MeekerTheme.field, in: RoundedRectangle(cornerRadius: 16))
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }

    private func weekday(_ date: Date, calendar: Calendar) -> some View {
        let selected = calendar.isDate(date, inSameDayAs: day)
        let isToday = calendar.isDateInToday(date)
        let matches = DaySchedule(day: date, events: events).events
        return Button { day = date } label: {
            VStack(spacing: 3) {
                Text(date, format: .dateTime.weekday(typeSize.isAccessibilitySize ? .narrow : .abbreviated))
                    .font(.caption.weight(.medium)).foregroundStyle(isToday ? MeekerTheme.amber : .secondary)
                Text(date, format: .dateTime.day()).font(.headline)
                    .foregroundStyle(selected ? MeekerTheme.onAccent : Color.primary)
                    .frame(width: 34, height: 34)
                    .background(selected ? MeekerTheme.amber : Color.clear, in: Circle())
                    .overlay { if isToday && !selected { Circle().stroke(MeekerTheme.amber, lineWidth: 1.5) } }
                HStack(spacing: 3) {
                    ForEach(matches.prefix(3)) { event in Circle().fill(event.tint).frame(width: 5, height: 5) }
                }.frame(height: 5)
            }
            .frame(maxWidth: .infinity).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(date.formatted(date: .complete, time: .omitted)), \(matches.count) events")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Proportional, full-day overview. The agenda below provides the accessible detail and controls.
struct DayTimeline: View {
    let plan: DaySchedule
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let segments = plan.segments
        let lanes = max(1, (segments.map(\.lane).max() ?? 0) + 1)
        let height = CGFloat(14 + min(4, lanes - 1) * 10)
        TimelineView(.everyMinute) { context in
            GeometryReader { geo in
                let width = geo.size.width
                let laneHeight = height / CGFloat(lanes)
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: 5).fill(MeekerTheme.field).frame(height: height)
                    ForEach(0..<24, id: \.self) { hour in
                        if let date = plan.calendar.date(bySettingHour: hour, minute: 0, second: 0, of: plan.interval.start) {
                            let x = width * plan.fraction(date)
                            Rectangle().fill(Color.secondary.opacity(0.18)).frame(width: 1, height: height).offset(x: x)
                            if hour % 6 == 0 {
                                Text(date, format: .dateTime.hour()).font(.caption).foregroundStyle(.secondary)
                                    .fixedSize().offset(x: max(0, x - 13), y: height + 6)
                            }
                        }
                    }
                    ForEach(segments) { bar in
                        RoundedRectangle(cornerRadius: min(4, laneHeight / 3))
                            .fill(bar.event.tint.opacity(bar.event.isBusy ? 0.85 : 0.27))
                            .frame(width: max(2, width * (bar.end - bar.start) - 1), height: max(1, laneHeight - 1))
                            .offset(x: width * bar.start, y: CGFloat(bar.lane) * laneHeight)
                    }
                    if context.date >= plan.interval.start && context.date < plan.interval.end {
                        Rectangle().fill(MeekerTheme.amber).frame(width: 2, height: height + 8)
                            .overlay(alignment: .top) { Circle().fill(MeekerTheme.amber).frame(width: 6, height: 6) }
                            .offset(x: width * plan.fraction(context.date), y: -4)
                    }
                }
            }
        }
        .frame(height: height + (typeSize.isAccessibilitySize ? 36 : 24))
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Day timeline")
        .accessibilityValue(plan.events.count == 1 ? "1 event" : "\(plan.events.count) events")
        .accessibilityIdentifier("day.timeline")
    }
}

struct AgendaLabel: View {
    let event: CalendarAgendaEvent
    let day: Date?
    let compact: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    private var time: some View {
        VStack(alignment: .leading, spacing: 4) {
            if event.isAllDay { Text("All day") }
            else if let start = event.start, let end = event.end {
                if let day, start < day { Text("Continues") }
                else { Text(start, style: .time) }
                if end > start {
                    if Calendar.current.isDate(day ?? start, inSameDayAs: end) {
                        Text(end, style: .time).font(.footnote).foregroundStyle(.secondary)
                    } else {
                        Text(end, format: .dateTime.month().day().hour().minute())
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            } else { Text("—") }
        }.font(.subheadline.weight(.medium)).monospacedDigit()
    }

    var body: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) :
            AnyLayout(HStackLayout(alignment: .top, spacing: 12))
        layout {
            time.frame(width: typeSize.isAccessibilitySize ? nil : 88, alignment: .leading)
            VStack(alignment: .leading, spacing: 5) {
                Text(event.item.title).font(.body.weight(.medium))
                Text([event.calendarName ?? "Meeker", event.location].compactMap { $0 }.joined(separator: " · "))
                    .font(.footnote).foregroundStyle(.secondary)
                if let warning = event.item.conflictWarning {
                    Label(warning, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                } else if !compact && !event.isNative && !event.item.notes.isEmpty {
                    Text(event.item.notes).lineLimit(1).font(.footnote).foregroundStyle(.secondary)
                }
            }
            .padding(.leading, 13)
            .overlay(alignment: .leading) { Capsule().fill(event.tint).frame(width: 4) }
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
    }
}

struct CalendarEventDetails: View {
    let event: CalendarAgendaEvent
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Label { Text(event.calendarName ?? "Apple Calendar") } icon: {
                        Circle().fill(event.tint).frame(width: 10, height: 10)
                    }.font(.subheadline)
                    Text(event.item.title).font(.title.bold())
                    if let start = event.start, let end = event.end {
                        if event.isAllDay {
                            Text("All day · \(start.formatted(date: .long, time: .omitted))")
                            let last = end.addingTimeInterval(-1)
                            if last > start && !Calendar.current.isDate(start, inSameDayAs: last) {
                                Text("Through \(last.formatted(date: .long, time: .omitted))")
                            }
                        } else {
                            Text(start..<end, format: .interval.weekday(.wide).month().day().hour().minute())
                        }
                    }
                    if let place = event.location, !place.isEmpty { Label(place, systemImage: "mappin.and.ellipse") }
                    if !event.item.notes.isEmpty { Divider(); Text(event.item.notes) }
                }.textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(22)
            }
            .background(MeekerTheme.canvas)
            .navigationTitle("Apple Calendar").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
        }
    }
}
